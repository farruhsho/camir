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
/// ДРУГОМУ полю либо фильтр ДИАПАЗОНА/НЕРАВЕНСТВА (`>=`, `<=`, `>`, `<`, `!=`,
/// `not-in`) по другому полю. Фильтр неравенства без `orderBy` по своему полю
/// Firestore сортирует этим полем ПО ВОЗРАСТАНИЮ — и индекс `(… , поле DESC)`
/// такой запрос НЕ обслуживает: прод 06.12 ответил «The query requires an
/// index» на `analyses`/`fibroscan` `where(clinic_id ==) + where(created_at
/// >=)` при объявленном `(clinic_id, created_at DESC)`.
///
/// ПРО САМ СТОРОЖ. Его первая версия узнавала только цепочки, начинающиеся с
/// `_col`/`_ref`/`collection('…')`, и МОЛЧАЛА на репозиториях с другими
/// геттерами — `_movements`, `_shifts`, `_withdrawals`. Проверено прямо: индекс
/// убрали, тест остался зелёным. Сторож, который ловит часть случаев, опаснее
/// отсутствующего — он даёт спокойствие, за которое никто не платил. Поэтому
/// имена геттеров коллекций теперь ВЫЧИСЛЯЮТСЯ из кода, а не перечисляются, и
/// сам сторож проверяется тем же приёмом: убрать индекс и убедиться, что тест
/// падает.
///
/// Вторая версия читала цепочку регулярным выражением «до ближайшей `;`». Три
/// счётчика дашборда стоят внутри одного `Future.wait([...]);` — и сторож
/// склеил их в ОДИН запрос к `patients` (первая коллекция в тексте), у
/// которого индекс `(clinic_id, created_at ASC)` есть. Запросы к `analyses` и
/// `fibroscan` он не видел вовсе, а на проде они падали как минимум с 03.12: у обеих
/// клиник на дашборде висела красная плашка «Не загрузилось: счётчики
/// пациентов и исследований» и прочерки. Теперь цепочка читается по скобкам —
/// ровно до конца вызовов `.where/.orderBy/.limit/.count/.get…`, — а отдельный
/// тест требует, чтобы КАЖДЫЙ `.where('…')`/`.orderBy('…')` в `lib` оказался
/// внутри разобранного запроса: место, которое сторож не прочитал, — это
/// провал теста, а не тишина.
///
/// ДВА ИЗВЕСТНЫХ ИСКЛЮЧЕНИЯ, где сторож пока МОЛЧИТ (проверено независимой
/// проверкой 06.12.2026 пробами в копии дерева; в `lib` сегодня ни одного
/// такого места нет):
///  * геттер или `late final`-поле, в котором УЖЕ есть фильтры
///    (`Query get _active => _db.collection('analyses').where('voided', …)`):
///    его фильтры не попадают в требуемый индекс;
///  * запрос, записанный ДВОЙНЫМИ кавычками целиком
///    (`collection("patients").where("clinic_id", …)`).
/// Пишите такие запросы иначе или сначала научите сторож их читать — и
/// проверьте его поломкой.
void main() {
  test('каждый запрос, которому нужен составной индекс, его имеет', () {
    final declared = _declaredIndexes();
    final queries = _scanLib().queries;

    // Пустой (или подозрительно короткий) список запросов означал бы, что
    // разбор сломался и сторож ничего не проверяет. Молча «пройти» в этом
    // случае — худшее из возможных поведений.
    expect(
      queries.length,
      greaterThan(100),
      reason:
          'Разбор запросов нашёл почти ничего — скорее всего сломался сам '
          'сторож, а не код. Смотрите _collectionGetters и _readLinks.',
    );

    final problems = <String>[];
    for (final q in queries) {
      final need = _need(q);
      if (need == null) continue;

      // Неявную сортировку называем словами: «DESC-индекс же есть» — первое,
      // что подумает читатель, глядя на такой провал.
      final implicit = q.ranges.toSet().where(
        (r) => !q.clauses.any((c) => c.kind == 'order' && c.path == r),
      );
      final shape =
          '    равенства: ${need.equalities.join(', ')}\n'
          '${need.arrays.isEmpty ? '' : '    array-contains: ${need.arrays.join(', ')}\n'}'
          '    сортировка: '
          '${need.sorts.map((s) => '${s.path} ${s.desc ? 'DESC' : 'ASC'}').join(' → ')}'
          '${implicit.isEmpty ? '' : ' (неравенство по ${implicit.join(', ')} без orderBy по нему — неявно ASC)'}\n';
      final col = q.collection;
      if (col == null) {
        problems.add(
          '${q.where}\n'
          '    коллекция не определена (имя вычисляется в коде), а запросу '
          'нужен составной индекс:\n$shape',
        );
        continue;
      }
      final indexes = declared[col] ?? const <List<_IndexField>>[];
      if (!indexes.any((idx) => _indexServes(idx, need))) {
        problems.add(
          '${q.where}\n'
          '    коллекция: $col\n'
          '$shape'
          '    объявлено: '
          '${indexes.map((idx) => idx.map((f) => '${f.path}${f.contains ? '[]' : (f.desc ? '↓' : '↑')}').join('+')).join(' | ')}',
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

  test('каждый фильтр и сортировка Firestore в lib попали в разбор', () {
    // Сторож, который не прочитал запрос, о нём молчит — а молчание выглядит
    // как «индекс есть». Поэтому каждое место `.where(…)` Firestore (поле
    // строкой, `FieldPath`, `Filter` или любое поле с именованным оператором
    // `isEqualTo:`/`isLessThan:`/…) и каждый `.orderBy(…)` в `lib` (вне
    // комментариев) обязаны лежать внутри цепочки, которую сторож разобрал
    // целиком. Новая форма записи запроса, которую разбор не понимает, валит
    // ЭТОТ тест, а не проходит мимо первого.
    final scan = _scanLib();
    if (Platform.environment['INDEX_GUARD_REPORT'] == '1') {
      // ignore: avoid_print
      print(scan.report());
    }
    expect(
      scan.unparsed,
      isEmpty,
      reason:
          'Сторож индексов не разобрал эти места — их запросы не проверены '
          'против firestore.indexes.json. Научите разбор этой форме записи '
          '(или перепишите запрос одной цепочкой от геттера коллекции):\n\n'
          '${scan.unparsed.join('\n')}',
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

/// Одно звено условия запроса.
///
/// [kind]: `eq` — равенство (`isEqualTo`, `whereIn`, `isNull: true`);
/// `array` — `arrayContains`/`arrayContainsAny`; `range` — диапазон или
/// неравенство (`>`, `>=`, `<`, `<=`, `!=`, `not-in`, `isNull: false`);
/// `order` — `orderBy`.
typedef _Clause = ({String kind, String path, bool desc});

/// Один разобранный запрос.
class _Query {
  _Query({
    required this.collection,
    required this.clauses,
    required this.where,
  });

  /// `null` — имя коллекции вычисляется в коде (`collection(name)`).
  final String? collection;
  final List<_Clause> clauses;

  /// `файл:строка` — чтобы из сообщения теста можно было сразу перейти к месту.
  final String where;

  Iterable<String> _paths(String kind) =>
      clauses.where((c) => c.kind == kind).map((c) => c.path);

  List<String> get ranges => _paths('range').toList();
}

/// Требование запроса к составному индексу.
typedef _Need = ({
  Set<String> equalities,
  Set<String> arrays,
  List<({String path, bool desc})> sorts,
});

/// Какой составной индекс нужен запросу; `null` — не нужен.
///
/// Порядок полей — как в ошибке прода: равенства, затем сортировка. Поле
/// неравенства без `orderBy` по нему Firestore сортирует неявно ПО
/// ВОЗРАСТАНИЮ и требует в индексе сразу после явных сортировок (несколько
/// таких полей — в лексикографическом порядке пути).
_Need? _need(_Query q) {
  // Последний `orderBy(__name__)` ПО ВОЗРАСТАНИЮ — неявный хвост любого
  // индекса, отдельного поля он не требует: переиндексация карт идёт курсором
  // по `FieldPath.documentId` на одиночном индексе `clinic_id`. Обратный
  // порядок на проде не проверялся — его сторож не прощает.
  final orders = <({String path, bool desc})>[
    for (final c in q.clauses)
      if (c.kind == 'order') (path: c.path, desc: c.desc),
  ];
  if (orders.isNotEmpty &&
      orders.last.path == '__name__' &&
      !orders.last.desc) {
    orders.removeLast();
  }

  // Поле диапазона встречается дважды (`>=` и `<=`) — в индексе оно одно.
  final implicit =
      q.ranges.toSet().where((r) => !orders.any((o) => o.path == r)).toList()
        ..sort();
  final sorts = <({String path, bool desc})>[
    ...orders,
    for (final r in implicit) (path: r, desc: false),
  ];
  // Только равенства (и array-contains) Firestore обслуживает слиянием
  // одиночных индексов: составной не нужен, и требовать его — ложная тревога.
  if (sorts.isEmpty) return null;

  final equalities = q._paths('eq').toSet()
    ..removeWhere((e) => sorts.any((s) => s.path == e));
  final arrays = q._paths('array').toSet();
  if (equalities.length + arrays.length + sorts.length < 2) return null;
  return (equalities: equalities, arrays: arrays, sorts: sorts);
}

/// Поле объявленного индекса.
typedef _IndexField = ({String path, bool desc, bool contains});

/// Объявленные индексы: ПОСЛЕДОВАТЕЛЬНОСТЬ полей с направлениями.
///
/// Набора полей недостаточно. Firestore применяет составной индекс, только
/// если направления сортировки совпадают целиком ЛИБО обращены целиком.
/// Индекс `(clinic_id ASC, day ASC, created_at DESC)` не обслуживает запрос
/// `orderBy(day DESC).orderBy(created_at DESC)` — а первая версия сторожа
/// сравнивала множества и выдавала зелёный на двух реально отсутствующих
/// индексах: отчёт за период и журнал приёмов не открылись бы в проде вовсе.
Map<String, List<List<_IndexField>>> _declaredIndexes() {
  final raw = File('firestore.indexes.json').readAsStringSync();
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final out = <String, List<List<_IndexField>>>{};
  for (final i in (json['indexes'] as List).cast<Map<String, dynamic>>()) {
    final group = i['collectionGroup'] as String;
    final fields = (i['fields'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (f) => (
            path: f['fieldPath'] as String,
            desc: (f['order'] as String?) == 'DESCENDING',
            contains: (f['arrayConfig'] as String?) == 'CONTAINS',
          ),
        )
        .toList();
    (out[group] ??= <List<_IndexField>>[]).add(fields);
  }
  return out;
}

/// Обслуживает ли объявленный индекс этот запрос.
///
/// Правило: сначала поля РАВЕНСТВА и array-contains (в любом порядке; поле
/// array-contains — с `arrayConfig: CONTAINS`), затем поля сортировки —
/// строго в порядке `orderBy` и с ТЕМИ ЖЕ направлениями.
///
/// ОБРАЩЕНИЕ НАПРАВЛЕНИЙ НЕ ДОПУСКАЕТСЯ. Прежняя версия считала, что индекс
/// `(clinic_id, day ↑)` обслужит и `orderBy(day ↓)`, — и выдавала зелёный.
/// Проверка на проде 17.11 показала FAILED_PRECONDITION ровно на таком запросе:
/// смены за период и подсказка остатка на начало не работали, а на них
/// держится закрытие смены прошлого дня. Правило сторожа — то, что
/// подтверждено продом, а не то, что кажется разумным.
bool _indexServes(List<_IndexField> index, _Need need) {
  final headLength = need.equalities.length + need.arrays.length;
  if (index.length < headLength + need.sorts.length) return false;
  final head = index.take(headLength).toList();
  final headPaths = head.map((f) => f.path).toSet();
  if (!_sameSet(headPaths, {...need.equalities, ...need.arrays})) return false;
  for (final f in head) {
    if (f.contains != need.arrays.contains(f.path)) return false;
  }

  final tail = index.skip(headLength).take(need.sorts.length).toList();
  for (var i = 0; i < need.sorts.length; i++) {
    if (tail[i].contains ||
        tail[i].path != need.sorts[i].path ||
        tail[i].desc != need.sorts[i].desc) {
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

/// Методы, из которых состоит цепочка запроса. Всё прочее (`.map`, `.then`,
/// `.docs`, `.doc`) цепочку заканчивает.
const _queryMethods = <String>{
  'where',
  'orderBy',
  'limit',
  'limitToLast',
  'startAt',
  'startAfter',
  'startAtDocument',
  'startAfterDocument',
  'endAt',
  'endBefore',
  'endAtDocument',
  'endBeforeDocument',
  'count',
  'aggregate',
  'get',
  'snapshots',
  'withConverter',
};

/// Звено цепочки: имя метода, текст аргументов и позиция имени в файле.
typedef _Link = ({String name, String args, int at});

/// Результат обхода `lib`.
class _Scan {
  final queries = <_Query>[];

  /// Места, которые разбор не прочитал (`файл:строка — почему`).
  final unparsed = <String>[];
  var whereSites = 0;
  var orderSites = 0;
  var coveredWhere = 0;
  var coveredOrder = 0;
  var chains = 0;
  var viaVariable = 0;
  var dynamicCollection = 0;

  String report() =>
      'Сторож индексов: цепочек разобрано $chains (из них через локальную '
      'переменную $viaVariable, с вычисляемым именем коллекции '
      '$dynamicCollection), запросов к проверке ${queries.length}; '
      '.where(…) Firestore в lib: $coveredWhere из $whereSites; '
      '.orderBy(…): $coveredOrder из $orderSites; '
      'не разобрано мест: ${unparsed.length}';
}

_Scan? _cachedScan;

/// Все запросы `lib`, разобранные по скобкам.
///
/// Разбор текстовый, а не через анализатор: цель — поймать забытый индекс, а
/// не построить точную модель кода. Ложное срабатывание здесь дешевле
/// пропуска, потому что лечится добавлением индекса, который всё равно не
/// помешает. Но ПРОПУСК не допускается: каждое место фильтра или сортировки
/// обязано попасть в разобранную цепочку (см. второй тест).
///
/// Цепочка начинается с `collection('…')`, `collection(имя)`, с геттера
/// коллекции либо с локальной переменной запроса. Переменные понимаются в
/// форме, которая в `lib` есть: `Query<…> q = _x.where(…);` →
/// `if (…) q = q.where(…);` → `q.orderBy(…).get()`. Условное дописывание
/// проверяется в обоих вариантах — с ним и без него. Переменная-ПАРАМЕТР
/// (`Query<…> q` в списке аргументов) — неизвестный запрос: если к нему
/// дописывают фильтр или сортировку, место попадает в «не разобрано».
_Scan _scanLib() {
  if (_cachedScan != null) return _cachedScan!;
  final scan = _Scan();
  final dynamicCall = RegExp(r'collection\(\s*([A-Za-z_]\w*)\s*\)');
  // Имя, за которым `.` (начало цепочки) или `;` (`Query<…> q = _staff;` —
  // заготовка без условий, к которой условия дописывают потом).
  final ident = RegExp(r'(?<![\w$.])([A-Za-z_]\w*)(?=\s*[.;])');
  final param = RegExp(
    r'(?:Query|CollectionReference)<[^;{}()]*?>\s+([A-Za-z_]\w*)\s*([,;)}])',
  );
  final whereSite = RegExp('\\.where\\($_firestoreWhereHead');
  final orderSite = RegExp(r'\.orderBy\(');

  for (final f in _dartFiles(Directory('lib'))) {
    final path = f.path.replaceAll(r'\', '/');
    final src = _blankComments(f.readAsStringSync());
    String at(int pos) => '$path:${src.substring(0, pos).split('\n').length}';

    final getters = _collectionGetters(src);
    final direct = _collectionCall
        .allMatches(src)
        .map((m) => m.group(1)!)
        .toSet();
    // Репозиторий почти всегда работает с одной коллекцией; когда их больше,
    // полагаться на «единственную» нельзя, и остаются только геттеры.
    final fallback = direct.length == 1 ? direct.single : null;

    // События файла по порядку: начала цепочек и объявления переменных-
    // параметров (они «забывают» одноимённую переменную из прошлого метода).
    final events =
        <({int at, int end, String kind, String? col, String? name})>[
          for (final m in _collectionCall.allMatches(src))
            (at: m.start, end: m.end, kind: 'col', col: m.group(1), name: null),
          for (final m in dynamicCall.allMatches(src))
            (at: m.start, end: m.end, kind: 'dyn', col: null, name: null),
          for (final m in ident.allMatches(src))
            (at: m.start, end: m.end, kind: 'id', col: null, name: m.group(1)),
          for (final m in param.allMatches(src))
            (
              at: m.start,
              end: m.end,
              kind: m.group(2) == ';' ? 'decl' : 'param',
              col: null,
              name: m.group(1),
            ),
        ]..sort((a, b) => a.at.compareTo(b.at));

    // Текущая переменная по имени и ВСЕ переменные файла: одноимённая `q`
    // следующего метода вытесняет прежнюю из карты, но прежняя всё равно
    // должна быть проверена.
    final vars = <String, _Var>{};
    final allVars = <_Var>[];
    _Var fresh(String name) {
      final v = _Var();
      allVars.add(v);
      return vars[name] = v;
    }

    // Места, проверенные сторожем, и места, о которых уже сказано в
    // «не разобрано» (чтобы одно место не называлось дважды).
    final covered = <int>{};
    final reported = <int>{};

    for (final e in events) {
      if (e.kind == 'param') {
        vars[e.name!] = _Var.unknown();
        continue;
      }
      if (e.kind == 'decl') {
        fresh(e.name!);
        continue;
      }

      final r = _readLinks(src, e.end);
      final fsSites = r.links.where(_isFirestoreClause).toList();

      // База цепочки: варианты (коллекция + уже наложенные условия).
      List<({String? col, List<_Clause> clauses})>? bases;
      String? via;
      if (e.kind == 'col') {
        bases = [(col: e.col, clauses: const <_Clause>[])];
      } else if (e.kind == 'dyn') {
        bases = [(col: null, clauses: const <_Clause>[])];
      } else {
        final name = e.name!;
        final getter =
            getters[name] ??
            ((name == '_col' || name == '_ref') ? fallback : null);
        final v = vars[name];
        if (getter != null) {
          bases = [(col: getter, clauses: const <_Clause>[])];
        } else if (v != null) {
          if (v.unknown || v.alts.isEmpty) {
            if (fsSites.isNotEmpty) {
              reported.addAll(fsSites.map((l) => l.at));
              scan.unparsed.add(
                '${at(e.at)} — к запросу-параметру `$name` дописаны '
                'фильтр или сортировка; исходный запрос собран в другом месте',
              );
            }
            continue;
          }
          bases = v.variants();
          via = name;
        } else {
          if (fsSites.isNotEmpty) {
            reported.addAll(fsSites.map((l) => l.at));
            scan.unparsed.add(
              '${at(e.at)} — цепочка от `$name`: не геттер коллекции и не '
              'известная переменная запроса',
            );
          }
          continue;
        }
      }

      final own = <_Clause>[];
      var opaque = false;
      for (final l in r.links) {
        if (l.name != 'where' && l.name != 'orderBy') continue;
        final c = l.name == 'where' ? _parseWhere(l.args) : _parseOrder(l.args);
        if (c == null) {
          opaque = true;
          scan.unparsed.add(
            '${at(l.at)} — не понят аргумент .${l.name}(${l.args.trim()})',
          );
        } else {
          own.addAll(c);
        }
      }
      if (opaque) {
        reported.addAll(fsSites.map((l) => l.at));
        continue;
      }
      for (final l in fsSites) {
        covered.add(l.at);
      }

      // Присваивание переменной: `q = <цепочка>;` — это не выполнение
      // запроса, а его заготовка; проверяется там, где её выполняют.
      final assigned = _assignedName(src, e.at);
      final next = _skipTrivia(src, r.end);
      final endsStatement = next < src.length && src[next] == ';';
      final last = r.links.isEmpty ? null : r.links.last.name;
      final isBuilder =
          assigned != null &&
          endsStatement &&
          !const {'get', 'snapshots', 'count', 'aggregate'}.contains(last);

      if (r.links.isEmpty && !isBuilder) continue;
      // `final _staff = …collection('staff');` — это сам геттер коллекции.
      if (isBuilder && getters.containsKey(assigned.name)) continue;
      scan.chains++;
      if (e.kind == 'dyn') scan.dynamicCollection++;

      if (isBuilder) {
        final name = assigned.name;
        if (via == name) {
          // `q = q.where(…)` — условное дописывание к уже собранному.
          vars[name]!.optional.add(own);
        } else {
          final old = vars[name];
          final v = assigned.declares || old == null || old.unknown
              ? fresh(name)
              : old;
          for (final b in bases) {
            v.alts.add((col: b.col, clauses: [...b.clauses, ...own]));
          }
          v.defs.add(at(e.at));
          if (via != null) vars[via]!.used = true;
        }
        continue;
      }

      if (via != null) {
        vars[via]!.used = true;
        scan.viaVariable++;
      }
      for (final b in bases) {
        scan.queries.add(
          _Query(
            collection: b.col,
            clauses: [...b.clauses, ...own],
            where: via == null
                ? at(e.at)
                : '${at(e.at)} (запрос `$via` собран в ${vars[via]!.defs.join(', ')})',
          ),
        );
      }
    }

    // Заготовка, которую нигде не дополнили цепочкой, выполняется где-то
    // в другом месте (`_page(q, …)`) — проверяем её как есть.
    for (final v in allVars) {
      if (v.used) continue;
      for (final b in v.variants()) {
        scan.queries.add(
          _Query(
            collection: b.col,
            clauses: b.clauses,
            where: v.defs.join(', '),
          ),
        );
      }
    }

    for (final m in whereSite.allMatches(src)) {
      scan.whereSites++;
      if (covered.contains(m.start + 1)) {
        scan.coveredWhere++;
      } else if (!reported.contains(m.start + 1)) {
        scan.unparsed.add('${at(m.start)} — .where вне разобранной цепочки');
      }
    }
    for (final m in orderSite.allMatches(src)) {
      scan.orderSites++;
      if (covered.contains(m.start + 1)) {
        scan.coveredOrder++;
      } else if (!reported.contains(m.start + 1)) {
        scan.unparsed.add('${at(m.start)} — .orderBy вне разобранной цепочки');
      }
    }
  }
  return _cachedScan = scan;
}

/// Локальная переменная запроса.
class _Var {
  _Var() : unknown = false;
  _Var.unknown() : unknown = true;

  /// Параметр метода: что в нём лежит, видно только в месте вызова.
  final bool unknown;

  /// Альтернативные присваивания (`if … q = A; else q = B;`).
  final alts = <({String? col, List<_Clause> clauses})>[];

  /// Условные дописывания `q = q.where(…)`.
  final optional = <List<_Clause>>[];
  final defs = <String>[];
  var used = false;

  /// Все варианты запроса: каждое присваивание × каждое подмножество условных
  /// дописываний (они под `if`, и выполняется любое их сочетание).
  List<({String? col, List<_Clause> clauses})> variants() {
    final out = <({String? col, List<_Clause> clauses})>[];
    for (final a in alts) {
      for (var mask = 0; mask < (1 << optional.length); mask++) {
        out.add((
          col: a.col,
          clauses: [
            ...a.clauses,
            for (var i = 0; i < optional.length; i++)
              if (mask & (1 << i) != 0) ...optional[i],
          ],
        ));
      }
    }
    return out;
  }
}

/// Имя переменной, которой присваивается выражение, начинающееся в [pos]:
/// `q = …`, `final q = …`, `Query<…> q = …`.
///
/// `==`, `>=`, `!=`, `=>` сюда не попадают: имя обязано стоять ВПЛОТНУЮ
/// перед единственным `=`. Начало выражения ищется назад через
/// `_db.`/`FirebaseFirestore.instance.` — иначе `final q = _db.collection(…)`
/// выглядел бы выполнением запроса, а не его заготовкой.
({String name, bool declares})? _assignedName(String src, int pos) {
  final from = pos > 300 ? pos - 300 : 0;
  final window = src.substring(from, pos);
  final receiver = RegExp(r'(?:[A-Za-z_]\w*\s*\.\s*)+$').firstMatch(window);
  final head = receiver == null ? window : window.substring(0, receiver.start);
  final m = RegExp(
    r'(?:(\bfinal|\bvar|\blate|>)\s+)?([A-Za-z_]\w*)\s*=\s*$',
  ).firstMatch(head);
  if (m == null) return null;
  return (name: m.group(2)!, declares: m.group(1) != null);
}

/// Начало аргументов `.where(`, по которому видно запрос Firestore, а не
/// `Iterable.where`: поле строкой, `FieldPath`, составной `Filter` — или ЛЮБОЕ
/// первое выражение, за которым идёт именованный оператор Firestore.
/// Последнее — чтобы `.where(kField, isEqualTo: …)` с полем-константой не
/// выпал из счёта мест молча: такой аргумент разбор не понимает, и место
/// обязано попасть в «не разобрано», а не исчезнуть.
const _firestoreWhereHead =
    r"\s*(?:'|FieldPath\b|Filter\b|[A-Za-z_][\w.]*\s*,\s*"
    r'(?:isEqualTo|isNotEqualTo|isLessThanOrEqualTo|isLessThan|'
    r'isGreaterThanOrEqualTo|isGreaterThan|arrayContainsAny|arrayContains|'
    r'whereNotIn|whereIn|isNull)\s*:)';

/// Звено — условие Firestore. Любой `.orderBy(` — Firestore: у коллекций
/// Dart такого метода нет.
bool _isFirestoreClause(_Link l) =>
    l.name == 'orderBy' ||
    (l.name == 'where' && RegExp('^$_firestoreWhereHead').hasMatch(l.args));

final _fieldArg = RegExp(
  r"^\s*(?:'([A-Za-z_][\w.]*)'|FieldPath\.documentId)\s*(?:,|$)",
);

/// `.where(…)` → условия; `null` — форма не понята.
List<_Clause>? _parseWhere(String args) {
  final m = _fieldArg.firstMatch(args);
  if (m == null) return null;
  final path = m.group(1) ?? '__name__';
  final rest = args.substring(m.end);
  final ops = RegExp(
    r'(?<![\w.])(isEqualTo|isNotEqualTo|isLessThanOrEqualTo|isLessThan|'
    r'isGreaterThanOrEqualTo|isGreaterThan|arrayContainsAny|arrayContains|'
    r'whereNotIn|whereIn|isNull)\s*:\s*(\w*)',
  ).allMatches(rest).toList();
  if (ops.isEmpty) return null;
  final out = <_Clause>[];
  for (final o in ops) {
    final kind = switch (o.group(1)!) {
      'isEqualTo' || 'whereIn' => 'eq',
      'arrayContains' || 'arrayContainsAny' => 'array',
      // `isNull: false` — это `!= null`, то есть неравенство.
      'isNull' => switch (o.group(2)) {
        'true' => 'eq',
        'false' => 'range',
        _ => null,
      },
      _ => 'range',
    };
    if (kind == null) return null;
    out.add((kind: kind, path: path, desc: false));
  }
  return out;
}

/// `.orderBy(…)` → условие; `null` — форма не понята.
List<_Clause>? _parseOrder(String args) {
  final m = _fieldArg.firstMatch(args);
  if (m == null) return null;
  final rest = args.substring(m.end);
  final d = RegExp(r'descending\s*:\s*(\w+)').firstMatch(rest);
  if (d != null && d.group(1) != 'true' && d.group(1) != 'false') return null;
  return [
    (
      kind: 'order',
      path: m.group(1) ?? '__name__',
      desc: d?.group(1) == 'true',
    ),
  ];
}

/// Звенья `.метод(…)` начиная с [i]: с учётом вложенных скобок и строк.
///
/// Именно скобки, а не «до `;`»: запрос, переданный аргументом
/// (`_safeCount(_db.collection('analyses').where(…))` внутри `Future.wait`),
/// кончается закрывающей скобкой вызова, а не точкой с запятой.
({List<_Link> links, int end}) _readLinks(String s, int i) {
  final links = <_Link>[];
  final name = RegExp(r'[A-Za-z_]\w*');
  while (true) {
    var j = _skipTrivia(s, i);
    if (j >= s.length || s[j] != '.' || s.startsWith('..', j)) break;
    j = _skipTrivia(s, j + 1);
    final m = name.matchAsPrefix(s, j);
    if (m == null || !_queryMethods.contains(m.group(0))) break;
    final open = _skipTrivia(s, m.end);
    if (open >= s.length || s[open] != '(') break;
    final close = _skipBalanced(s, open);
    if (close < 0) break;
    links.add((
      name: m.group(0)!,
      args: s.substring(open + 1, close - 1),
      at: j,
    ));
    i = close;
  }
  return (links: links, end: i);
}

int _skipTrivia(String s, int i) {
  while (i < s.length && ' \n\r\t'.contains(s[i])) {
    i++;
  }
  return i;
}

/// [i] стоит на открывающей скобке; возвращает позицию за парной ей.
int _skipBalanced(String s, int i) {
  var depth = 0;
  while (i < s.length) {
    final ch = s[i];
    if (ch == "'" || ch == '"') {
      i = _skipString(s, i);
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') {
      depth++;
    } else if (ch == ')' || ch == ']' || ch == '}') {
      depth--;
      if (depth == 0) return i + 1;
    }
    i++;
  }
  return -1;
}

/// [i] стоит на кавычке; возвращает позицию за концом строки (с учётом
/// `${…}`, экранирования, сырых и тройных строк).
int _skipString(String s, int i) {
  final q = s[i];
  final triple = s.startsWith(q * 3, i);
  final raw = i > 0 && s[i - 1] == 'r';
  i += triple ? 3 : 1;
  while (i < s.length) {
    if (!raw && s[i] == r'\') {
      i += 2;
      continue;
    }
    if (!raw && s.startsWith(r'${', i)) {
      final e = _skipBalanced(s, i + 1);
      if (e < 0) return s.length;
      i = e;
      continue;
    }
    if (triple ? s.startsWith(q * 3, i) : s[i] == q) {
      return i + (triple ? 3 : 1);
    }
    i++;
  }
  return i;
}

/// Исходник с комментариями, заменёнными пробелами (переводы строк и длина
/// сохраняются — номера строк в сообщениях остаются верными).
///
/// Иначе пример запроса в doc-комментарии (`clinic_scope.dart`) считался бы
/// неразобранным местом, а закомментированный старый запрос — живым.
String _blankComments(String s) {
  final b = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final ch = s[i];
    if (ch == "'" || ch == '"') {
      final e = _skipString(s, i);
      b.write(s.substring(i, e));
      i = e;
    } else if (s.startsWith('//', i)) {
      final nl = s.indexOf('\n', i);
      final e = nl < 0 ? s.length : nl;
      b.write(' ' * (e - i));
      i = e;
    } else if (s.startsWith('/*', i)) {
      final close = s.indexOf('*/', i + 2);
      final e = close < 0 ? s.length : close + 2;
      b.write(s.substring(i, e).replaceAll(RegExp(r'[^\n]'), ' '));
      i = e;
    } else {
      b.write(ch);
      i++;
    }
  }
  return b.toString();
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
