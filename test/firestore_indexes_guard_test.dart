import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож составных индексов Firestore.
///
/// ЗАЧЕМ ТЕСТ. Запрос, которому нужен составной индекс, а индекса нет, падает с
/// `failed-precondition` — но ТОЛЬКО на реальном Firestore. Локальный эмулятор
/// индексы не требует и обслуживает что угодно, поэтому дефект проходит все
/// проверки и обнаруживается у клиники: экран просто не открывается.
///
/// Так и случилось с журналом экстренных извещений ф.058/у (`where('clinic_id')
/// + orderBy('detected_at')`) и с себестоимостью в отчёте за период
/// (`where('clinic_id') + where('date' >=) + where('date' <=)`). Журнал
/// открывают, чтобы уложиться в 12-часовой срок подачи; раздел себестоимости
/// просто исчезал из отчёта, потому что ошибку глотал `catch`.
///
/// Правило Firestore, которое здесь закодировано: несколько фильтров
/// РАВЕНСТВА обслуживаются слиянием одиночных индексов и составного не
/// требуют. Составной нужен, когда к равенству добавляется сортировка по
/// ДРУГОМУ полю либо фильтр ДИАПАЗОНА (`>=`, `<=`, `>`, `<`) по другому полю.
///
/// ПРО САМ СТОРОЖ. Его первая версия узнавала только цепочки, начинающиеся с
/// `_col`/`_ref`/`collection('…')`, и МОЛЧАЛА на репозиториях с другими
/// геттерами — `_movements`, `_shifts`, `_withdrawals`. Проверено прямо: индекс
/// убрали, тест остался зелёным. Сторож, который ловит часть случаев, опаснее
/// отсутствующего — он даёт спокойствие, за которое никто не платил. Поэтому
/// имена геттеров коллекций теперь ВЫЧИСЛЯЮТСЯ из кода, а не перечисляются, и
/// сам сторож проверяется тем же приёмом: убрать индекс и убедиться, что тест
/// падает.
void main() {
  test('каждый запрос, которому нужен составной индекс, его имеет', () {
    final declared = _declaredIndexes();
    final queries = _queriesNeedingComposite();

    // Пустой (или подозрительно короткий) список запросов означал бы, что
    // разбор сломался и сторож ничего не проверяет. Молча «пройти» в этом
    // случае — худшее из возможных поведений.
    expect(
      queries.length,
      greaterThan(10),
      reason:
          'Разбор запросов нашёл почти ничего — скорее всего сломался сам '
          'сторож, а не код. Смотрите _collectionGetters и сборку цепочки.',
    );

    final problems = <String>[];
    for (final q in queries) {
      // Поле диапазона, по которому нет `orderBy`, Firestore сортирует им же
      // неявно и требует в индексе сразу после равенств.
      // Поле диапазона встречается дважды (`>=` и `<=`) — в индексе оно одно.
      final rangeFields = q.ranges.toSet();
      final sorts = <({String path, bool desc})>[
        ...q.orders,
        for (final r in rangeFields)
          if (!q.orders.any((o) => o.path == r)) (path: r, desc: false),
      ];
      final equalities = q.equalities.toSet()
        ..removeWhere((e) => sorts.any((s2) => s2.path == e));
      if (equalities.length + sorts.length < 2) continue;

      final indexes =
          declared[q.collection] ?? const <List<({String path, bool desc})>>[];
      final covered = indexes.any(
        (idx) => _indexServes(idx, equalities, sorts),
      );
      if (!covered) {
        problems.add(
          '${q.where}\n'
          '    коллекция: ${q.collection}\n'
          '    равенства: ${equalities.join(', ')}\n'
          '    сортировка: '
          '${sorts.map((s2) => '${s2.path} ${s2.desc ? 'DESC' : 'ASC'}').join(' → ')}\n'
          '    объявлено: '
          '${indexes.map((idx) => idx.map((f) => '${f.path}${f.desc ? '↓' : '↑'}').join('+')).join(' | ')}',
        );
      }
    }

    expect(
      problems,
      isEmpty,
      reason:
          'Эти запросы упадут на реальном Firestore с failed-precondition, '
          'хотя локально на эмуляторе проходят. Добавьте составные индексы в '
          'firestore.indexes.json:\n\n${problems.join('\n\n')}',
    );
  });

  test('в объявленных индексах нет мёртвых коллекций', () {
    // Индекс стоит денег и места. Коллекция, которой больше нет в коде, — след
    // удалённой функции; её индекс лучше убрать, чем держать «на всякий».
    final used = _collectionsInCode();
    final dead =
        _declaredIndexes().keys
            .where((c) => !used.contains(c) && !_knownAbsent.contains(c))
            .toList()
          ..sort();
    expect(
      dead,
      isEmpty,
      reason:
          'Индексы объявлены для коллекций, которых нет в lib: $dead. '
          'Либо коллекцию переименовали, либо индекс остался от удалённой '
          'функции. Во втором случае добавьте имя в _knownAbsent с '
          'объяснением.',
    );
  });
}

/// Коллекции, индексы которых объявлены намеренно, хотя в `lib` их нет.
///
/// Пустой список — осознанное состояние. Любое добавление сюда несёт
/// объяснение, иначе исключение станет способом заглушить тест.
const Set<String> _knownAbsent = <String>{};

/// Один разобранный запрос.
class _Query {
  _Query({
    required this.collection,
    required this.equalities,
    required this.ranges,
    required this.orders,
    required this.where,
  });

  final String collection;
  final List<String> equalities;
  final List<String> ranges;

  /// Поля сортировки в порядке `orderBy`, с направлением.
  final List<({String path, bool desc})> orders;

  /// `файл:строка` — чтобы из сообщения теста можно было сразу перейти к месту.
  final String where;
}

/// Объявленные индексы: ПОСЛЕДОВАТЕЛЬНОСТЬ полей с направлениями.
///
/// Набора полей недостаточно. Firestore применяет составной индекс, только
/// если направления сортировки совпадают целиком ЛИБО обращены целиком.
/// Индекс `(clinic_id ASC, day ASC, created_at DESC)` не обслуживает запрос
/// `orderBy(day DESC).orderBy(created_at DESC)` — а первая версия сторожа
/// сравнивала множества и выдавала зелёный на двух реально отсутствующих
/// индексах: отчёт за период и журнал приёмов не открылись бы в проде вовсе.
Map<String, List<List<({String path, bool desc})>>> _declaredIndexes() {
  final raw = File('firestore.indexes.json').readAsStringSync();
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final out = <String, List<List<({String path, bool desc})>>>{};
  for (final i in (json['indexes'] as List).cast<Map<String, dynamic>>()) {
    final group = i['collectionGroup'] as String;
    final fields = (i['fields'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (f) => (
            path: f['fieldPath'] as String,
            desc: (f['order'] as String?) == 'DESCENDING',
          ),
        )
        .toList();
    (out[group] ??= <List<({String path, bool desc})>>[]).add(fields);
  }
  return out;
}

/// Обслуживает ли объявленный индекс этот запрос.
///
/// Правило: сначала поля РАВЕНСТВА (в любом порядке), затем поля сортировки —
/// строго в порядке `orderBy` и с ТЕМИ ЖЕ направлениями.
///
/// ОБРАЩЕНИЕ НАПРАВЛЕНИЙ НЕ ДОПУСКАЕТСЯ. Прежняя версия считала, что индекс
/// `(clinic_id, day ↑)` обслужит и `orderBy(day ↓)`, — и выдавала зелёный.
/// Проверка на проде 17.11 показала FAILED_PRECONDITION ровно на таком запросе:
/// смены за период и подсказка остатка на начало не работали, а на них
/// держится закрытие смены прошлого дня. Правило сторожа — то, что
/// подтверждено продом, а не то, что кажется разумным.
bool _indexServes(
  List<({String path, bool desc})> index,
  Set<String> equalities,
  List<({String path, bool desc})> sorts,
) {
  if (index.length < equalities.length + sorts.length) return false;
  final head = index.take(equalities.length).map((f) => f.path).toSet();
  if (!_sameSet(head, equalities)) return false;

  final tail = index.skip(equalities.length).take(sorts.length).toList();
  for (var i = 0; i < sorts.length; i++) {
    if (tail[i].path != sorts[i].path || tail[i].desc != sorts[i].desc) {
      return false;
    }
  }
  return true;
}

bool _sameSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

final _collectionCall = RegExp(r"collection\('([a-z_]+)'\)");

/// Геттеры и поля, за которыми стоит конкретная коллекция.
///
/// Репозитории пишут по-разному: `get _col => _db.collection('patients')`,
/// `get _movements => _db.collection('stock_movements')`,
/// `final _staff = ...collection('staff')`. Карта «имя → коллекция» строится из
/// самого файла, а не угадывается списком — именно на угадывании первая версия
/// сторожа и промолчала.
Map<String, String> _collectionGetters(String src) {
  final out = <String, String>{};
  final patterns = <RegExp>[
    RegExp(r"get\s+(_\w+)\s*=>[^;]*?collection\('([a-z_]+)'\)", dotAll: true),
    RegExp(
      r"(?:final|late final)\s+(_\w+)\s*=[^;]*?collection\('([a-z_]+)'\)",
      dotAll: true,
    ),
  ];
  for (final re in patterns) {
    for (final m in re.allMatches(src)) {
      out[m.group(1)!] = m.group(2)!;
    }
  }
  return out;
}

/// Цепочки запросов, которым нужен составной индекс: есть `orderBy` ЛИБО
/// фильтр диапазона.
///
/// Разбор текстовый, а не через анализатор: цель — поймать забытый индекс, а не
/// построить точную модель кода. Ложное срабатывание здесь дешевле пропуска,
/// потому что лечится добавлением индекса, который всё равно не помешает.
List<_Query> _queriesNeedingComposite() {
  // whereIn / arrayContains / arrayContainsAny Firestore трактует для индекса
  // ТАК ЖЕ, как равенство. Сторож их не видел, и запросы рабочего списка
  // лаборатории и поиска пациента проходили мимо проверки целиком.
  final eq = RegExp(
    r"\.where\(\s*'([a-z_]+)'\s*,\s*(?:isEqualTo|whereIn|arrayContains)",
  );
  final range = RegExp(r"\.where\(\s*'([a-z_]+)'\s*,\s*is(?:Greater|Less)");
  final order = RegExp(r"\.orderBy\(\s*'([a-z_]+)'([^)]*)\)");

  final out = <_Query>[];
  for (final f in _dartFiles(Directory('lib'))) {
    final src = f.readAsStringSync();
    final getters = _collectionGetters(src);
    final direct = _collectionCall
        .allMatches(src)
        .map((m) => m.group(1)!)
        .toSet();
    // Репозиторий почти всегда работает с одной коллекцией; когда их больше,
    // полагаться на «единственную» нельзя, и остаются только геттеры.
    final fallback = direct.length == 1 ? direct.single : null;

    // Цепочка может начинаться с любого известного геттера, с прямого
    // `collection('…')` или с локальной переменной `q`, собранной из них.
    final starts = <String>{
      ...getters.keys,
      '_col',
      '_ref',
      'q',
    }.map(RegExp.escape).join('|');
    final chain = RegExp(
      "(?:($starts)|collection\\('([a-z_]+)'\\))"
      r"((?:\s*\.\s*(?:where|orderBy|limit|startAt|startAfter|endAt|count|get)\s*\([^;]*?)+);",
      dotAll: true,
    );

    for (final m in chain.allMatches(src)) {
      final body = m.group(3)!;
      final hasOrder = body.contains('.orderBy(');
      final hasRange = range.hasMatch(body);
      if (!hasOrder && !hasRange) continue;

      final starter = m.group(1);
      final col = m.group(2) ?? getters[starter] ?? fallback;
      if (col == null) continue;

      final line = src.substring(0, m.start).split('\n').length;
      out.add(
        _Query(
          collection: col,
          equalities: eq.allMatches(body).map((x) => x.group(1)!).toList(),
          ranges: range.allMatches(body).map((x) => x.group(1)!).toList(),
          orders: order
              .allMatches(body)
              .map(
                (x) => (
                  path: x.group(1)!,
                  desc: (x.group(2) ?? '').contains('descending: true'),
                ),
              )
              .toList(),
          where: '${f.path.replaceAll(r'\', '/')}:$line',
        ),
      );
    }
  }
  return out;
}

Set<String> _collectionsInCode() {
  final out = <String>{};
  for (final f in _dartFiles(Directory('lib'))) {
    out.addAll(
      _collectionCall.allMatches(f.readAsStringSync()).map((m) => m.group(1)!),
    );
  }
  return out;
}

Iterable<File> _dartFiles(Directory dir) sync* {
  for (final e in dir.listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart')) yield e;
  }
}
