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
      final fields = <String>{...q.equalities, ...q.ranges, ...q.orders};
      if (fields.length < 2) continue;
      final covered = (declared[q.collection] ?? const <Set<String>>[]).any(
        (idx) => idx.containsAll(fields),
      );
      if (!covered) {
        problems.add(
          '${q.where}\n'
          '    коллекция: ${q.collection}\n'
          '    поля запроса: ${fields.join(' + ')}\n'
          '    объявлено для коллекции: '
          '${(declared[q.collection] ?? const <Set<String>>[]).map((s) => s.join('+')).join(' | ')}',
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
  final List<String> orders;

  /// `файл:строка` — чтобы из сообщения теста можно было сразу перейти к месту.
  final String where;
}

Map<String, List<Set<String>>> _declaredIndexes() {
  final raw = File('firestore.indexes.json').readAsStringSync();
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final out = <String, List<Set<String>>>{};
  for (final i in (json['indexes'] as List).cast<Map<String, dynamic>>()) {
    final group = i['collectionGroup'] as String;
    final fields = (i['fields'] as List)
        .cast<Map<String, dynamic>>()
        .map((f) => f['fieldPath'] as String)
        .toSet();
    (out[group] ??= <Set<String>>[]).add(fields);
  }
  return out;
}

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
  final eq = RegExp(r"\.where\(\s*'([a-z_]+)'\s*,\s*isEqualTo");
  final range = RegExp(r"\.where\(\s*'([a-z_]+)'\s*,\s*is(?:Greater|Less)");
  final order = RegExp(r"\.orderBy\(\s*'([a-z_]+)'[^)]*\)");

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
          orders: order.allMatches(body).map((x) => x.group(1)!).toList(),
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
