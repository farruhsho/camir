import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож «каждый запрос к данным клиники фильтрует по `clinic_id`».
///
/// ЗАЧЕМ ТЕСТ. До второй живой клиники («Ибн Сина», docs/ibn_sina/PLAN.md
/// §2.2, п. 2) изоляция держалась на том, что автор каждого нового запроса
/// не забудет `.where('clinic_id', isEqualTo: …)`. Забывание при этом ничем
/// не наказывалось до прода, причём по-разному для разных людей:
///
/// * у сотрудника клиники правила отклоняют запрос без фильтра ЦЕЛИКОМ
///   (`sameClinic()` не доказуем для всей выборки) — экран падает громко;
/// * у ВЛАДЕЛЬЦА ПЛАТФОРМЫ правила читают как `sameClinic() || isPlatform()`,
///   и тот же запрос молча возвращает документы ВСЕХ клиник. Отчёт или
///   дашборд показывает сумму «Цадмир + Ибн Сина» как выручку одной клиники,
///   и ни одна проверка этого не замечает: цифра правдоподобна.
///
/// Поэтому здесь падающая сборка: тест сам находит в `lib` все запросы к
/// коллекциям и требует фильтр клиники в самой цепочке запроса — либо явное
/// исключение с причиной.
///
/// КАК РАЗБИРАЕТСЯ КОД. Текстом, а не анализатором, но не регулярным
/// выражением «до точки с запятой», как у сторожа индексов: тот склеивает два
/// запроса внутри одного `Future.wait([...])`, и запрос без фильтра спрятался
/// бы за соседним с фильтром. Здесь комментарии вычищаются (пример запроса в
/// документации не должен ни считаться, ни заслонять настоящий), а от каждой
/// ссылки на коллекцию цепочка вызовов читается со сбалансированными
/// скобками — каждая ссылка проверяется отдельно, даже вложенная в аргумент
/// другого запроса.
///
/// ПРО САМ СТОРОЖ. Сторож проверяется тем, что он охраняет: в
/// `сторож узнаёт запрос без фильтра` — образцы, на которых он ОБЯЗАН
/// покраснеть, а пустой разбор (подозрительно мало запросов) роняет тест так
/// же, как найденная дыра.
///
/// СОГЛАШЕНИЕ, КОТОРОЕ ОТСЮДА СЛЕДУЕТ. Фильтр клиники ставится в ту же
/// цепочку, с которой начинается запрос (`_col.where('clinic_id', …)…`), а не
/// дописывается позже к переменной `q`. Цепочку от переменной сторож не
/// видит; запрос, собранный из голой коллекции через переменную, он
/// распознаёт как «голую ссылку» и требует разбора руками (см. исключения).
void main() {
  test('каждый запрос к коллекции клиники фильтрует по clinic_id', () {
    final scan = _scanLib();

    // Пустой или подозрительно короткий список означал бы, что разбор
    // сломался и сторож ничего не проверяет. На 03.12.2026 запросов 162.
    expect(
      scan.queries,
      greaterThan(100),
      reason:
          'Разбор нашёл почти ничего — скорее всего сломался сам сторож, а не '
          'код. Смотрите _collectionRefs и _walkCalls.',
    );

    final problems = scan.unfiltered
        .where((f) => _exceptionFor(f) == null)
        .map((f) => f.describe())
        .toList();
    expect(
      problems,
      isEmpty,
      reason:
          'Эти запросы идут БЕЗ фильтра клиники. Сотруднику правила откажут '
          'целиком, а владельцу платформы они молча вернут документы ВСЕХ '
          'клиник — и экран покажет их сумму как данные одной.\n'
          'Добавьте первым звеном цепочки '
          ".where('clinic_id', isEqualTo: ClinicScope.current) — либо, если "
          'запрос НАМЕРЕННО кросс-клиничный, строку в _crossClinic этого '
          'теста с причиной:\n\n${problems.join('\n\n')}',
    );
  });

  test('каждая голая ссылка на коллекцию разобрана', () {
    // Голая ссылка — коллекция, у которой в этом месте нет ни одного вызова:
    // её передают аргументом или кладут в переменную. Что с ней сделают
    // дальше, текстом не увидеть: `Query q = _staff;` с условным `where`
    // ниже — ровно так устроен кросс-клиничный список сотрудников у
    // владельца. Поэтому каждая такая ссылка либо уходит в помощник, который
    // только пишет ([_writeOnlyHelpers]), либо стоит в исключениях.
    final scan = _scanLib();
    final problems = scan.bare
        .where((f) => _exceptionFor(f) == null)
        .map((f) => f.describe())
        .toList();
    expect(
      problems,
      isEmpty,
      reason:
          'Сторож не видит, какой запрос строится из этих ссылок. Добавьте '
          'фильтр клиники в саму цепочку, либо — если ссылка только пишет '
          '(как addConfirmed) — помощник в _writeOnlyHelpers, либо исключение '
          'в _crossClinic с причиной:\n\n${problems.join('\n\n')}',
    );
  });

  test('в исключениях нет мёртвых строк', () {
    // Исключение, которое больше ничего не покрывает, — это заготовленная
    // дыра: следующий запрос без фильтра в том же файле пройдёт под ним
    // молча. Поэтому исключение обязано совпадать хотя бы с одной находкой.
    final scan = _scanLib();
    final found = <_Finding>[...scan.unfiltered, ...scan.bare];
    final deadQueries = _crossClinic
        .where((e) => !found.any((f) => e.covers(f)))
        .map((e) => '${e.file}: ${e.snippet}')
        .toList();
    final deadCollections = _unscopedCollections.keys
        .where((c) => !scan.collections.contains(c))
        .toList();
    expect(deadQueries, isEmpty, reason: 'Ничего не покрывают: $deadQueries');
    expect(
      deadCollections,
      isEmpty,
      reason: 'Этих коллекций в lib больше нет: $deadCollections',
    );
  });

  test('«сегодня» у приёмов, визитов врача и назначений — по Бишкеку', () {
    // День приёма (`visits.day`), врачебного приёма и назначения пишется
    // бишкекским днём (clinicTodayIso, docs/ibn_sina/PLAN.md, фаза 0). Запрос
    // «за сегодня», посчитанный по поясу устройства, на компьютере с чужим
    // поясом около полуночи искал бы СОСЕДНИЙ день — так раньше и было у
    // табло кабинетов и дашборда, пока у регистратуры день был свой. Новый
    // такой запрос сторож не пропустит.
    final problems = <String>[];
    var checked = 0;
    for (final e in Directory('lib').listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final file = e.path.replaceAll(r'\', '/');
      final found = _deviceDayQueries(file, e.readAsStringSync());
      checked += found.checked;
      problems.addAll(found.problems);
    }
    // Запросы по дню к приёмам есть как минимум у регистратуры, табло и
    // дашборда; ноль значит, что сломался разбор, а не что их нет.
    expect(checked, greaterThanOrEqualTo(3), reason: 'разбор ничего не нашёл');
    expect(
      problems,
      isEmpty,
      reason:
          'Эти запросы к приёмам/визитам врача/назначениям берут «сегодня» '
          'не по Бишкеку. Используйте clinicTodayIso() '
          '(lib/core/auth/clinic_types.dart) или VisitRepository.todayIso():'
          '\n\n${problems.join('\n\n')}',
    );

    // Самопроверка: на образце сторож обязан покраснеть ровно на одном
    // запросе — том, где день взят с часов устройства.
    final sample = _deviceDayQueries('lib/sample_day.dart', _sampleDay);
    expect(sample.checked, 4);
    expect(sample.problems, hasLength(1));
    expect(sample.problems.single, contains('_isoToday()'));
  });

  test('у сторожа нет слепых пятен: каждое обращение к базе ему понятно', () {
    // Найдено проверкой фазы 0: формы, которые сторож НЕ узнавал, он не
    // считал ни ошибкой, ни запросом — молча пропускал, и порог «>100
    // запросов» этого не ловил. Сторож должен отказывать закрыто: всё, что
    // он не умеет разобрать, — красное, пока его не научат.
    final problems = <String>[];
    for (final e in Directory('lib').listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      problems.addAll(
        _blindSpots(e.path.replaceAll(r'\', '/'), e.readAsStringSync()),
      );
    }
    expect(
      problems,
      isEmpty,
      reason:
          'Эти обращения к Firestore сторож клиники разобрать не может. '
          "Пишите collection('имя') литералом в том же файле, где строится "
          'запрос, через приватный геттер (get _col => …):\n\n'
          '${problems.join('\n')}',
    );

    // Самопроверка: каждая слепая форма образца — находка.
    final sample = _blindSpots('lib/sample_blind.dart', _sampleBlind);
    expect(sample, hasLength(5), reason: sample.join('\n'));
    for (final what in <String>[
      'collectionGroup',
      'kVisits',
      'get col',
      "doc('visits/",
      'doc("payments/',
    ]) {
      expect(sample.any((p) => p.contains(what)), isTrue, reason: what);
    }
  });

  test('геттер за обёрткой 5ж platformMedDb — тоже держатель коллекции', () {
    // Медицинские репозитории (5ж) берут коллекцию через platformMedDb(_db):
    // без этого распознавания запрос `_col.get()` без фильтра клиники
    // выпал бы из проверки молча.
    const code = '''
  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('patients');
  Future<void> run() async { await _col.limit(5).get(); }
''';
    final uses = _collectionRefs(code).where((r) => !r.definition).toList();
    expect(uses, hasLength(1));
    expect(uses.single.collection, 'patients');
    expect(uses.single.calls.map((c) => c.name), contains('get'));
  });

  test('сторож узнаёт запрос без фильтра (самопроверка на образцах)', () {
    // Образцы — ровно те формы, на которых текстовые сторожа уже молчали:
    // запрос рядом с другим в Future.wait, многострочная цепочка, `count()`,
    // интерполяция с кавычками внутри строки, пример в комментарии.
    final scan = _scanSource('lib/sample.dart', _sample);
    final bad = scan.unfiltered.map((f) => f.lineText).toList();
    expect(
      bad,
      unorderedEquals(<String>[
        "_db.collection('payments').where('day', isEqualTo: '\${m['x']}').get(),",
        'final live = _col',
        'final n = await _col.count().get();',
        'final dq = await _db.collection("lab2_orders").get();',
      ]),
    );
    expect(scan.queries, 7, reason: 'ok×3 (одна — в Future.wait) + bad×4');
    expect(
      scan.bare.map((f) => f.lineText),
      <String>['Query<Map<String, dynamic>> q = _col;'],
      reason: 'addConfirmed(_col, …) только пишет; голая q = _col — нет',
    );
  });
}

// ─────────────────────────────── исключения ───────────────────────────────

/// Коллекции, у документов которых НЕТ `clinic_id`, — и почему.
///
/// Любое добавление сюда несёт объяснение, иначе исключение станет способом
/// заглушить тест.
const Map<String, String> _unscopedCollections = <String, String>{
  'clinics':
      'реестр арендаторов: документ И ЕСТЬ клиника, поля clinic_id у него '
      'нет. Весь список читает только владелец платформы (правило '
      '`clinics`: id == myClinic() || isPlatform()); сотрудник читает свою '
      'клинику по id, запросом — никогда.',
};

/// Помощники, которые получают коллекцию только чтобы ЗАПИСАТЬ в неё.
///
/// `addConfirmed` (`lib/core/utils/server_ack.dart`) берёт `col.doc()` и
/// пишет документ — запроса там нет, фильтровать нечего.
const Set<String> _writeOnlyHelpers = <String>{'addConfirmed'};

/// Запросы, НАМЕРЕННО идущие без фильтра клиники: файл, кусок строки, где
/// начинается запрос, и причина.
///
/// Ключ — текст строки, а не номер: номер уезжает от любой правки выше, а
/// исключение «весь файл» спрятало бы и следующий запрос без фильтра в нём.
const List<_Exception> _crossClinic = <_Exception>[
  _Exception(
    file: 'lib/features/staff/data/staff_repository.dart',
    snippet: 'Query<Map<String, dynamic>> query = _staff;',
    reason:
        'список «Сотрудники» у владельца платформы '
        '(ClinicScope.isPlatformAdmin) намеренно без фильтра — реестр '
        'сотрудников ВСЕХ клиник; правило staff отдаёт все профили только '
        'платформенному админу. У остальных фильтр клиники ставится в '
        'следующей строке (StaffRepository.list).',
  ),
  _Exception(
    file: 'lib/features/staff/data/staff_repository.dart',
    snippet: 'await _ownLoginEvents',
    reason:
        'СВОЯ история входов (StaffRepository.myLoginHistory, «Моя подпись», '
        'фаза 5в): where uid == свой. Правило login_events отдаёт сотруднику '
        'только его записи (resource.data.uid == request.auth.uid), так что '
        'чужих клиник запрос не вернёт; фильтр клиники лишний и спрятал бы '
        'от владельца платформы его входы, пока он смотрит чужую клинику. '
        'История сотрудника у администратора (loginHistory) — с clinic_id.',
  ),
];

class _Exception {
  const _Exception({
    required this.file,
    required this.snippet,
    required this.reason,
  });

  final String file;
  final String snippet;
  final String reason;

  bool covers(_Finding f) => f.file == file && f.lineText.contains(snippet);
}

_Exception? _exceptionFor(_Finding f) {
  for (final e in _crossClinic) {
    if (e.covers(f)) return e;
  }
  return null;
}

// ─────────────────────────── день «сегодня» ───────────────────────────────

/// Коллекции, чей `day` — бишкекский день (`clinicTodayIso`).
///
/// НЕ денежные документы: их день — местный день устройства НАМЕРЕННО
/// (`localTodayIso` в `cash_docs.dart`, согласован с окнами правил).
const Set<String> _clinicDayCollections = <String>{
  'visits',
  'encounters',
  'orders',
};

/// Значение дня, которое считается бишкекским «сегодня».
///
/// Голое `todayIso()` — статик репозитория приёмов/визитов врача/назначений;
/// он принимается, только если в ЭТОМ файле объявлен как делегат
/// `clinicTodayIso` (что он бишкекский около полуночи, проверяет
/// `test/clinic_today_test.dart`).
bool _isClinicToday(String expr, String code) {
  final e = expr.trim();
  if (RegExp(r'^clinicTodayIso\(\s*\)$').hasMatch(e)) return true;
  if (RegExp(
    r'^(?:VisitRepository|EncountersRepository|OrdersRepository)'
    r'\.todayIso\(\s*\)$',
  ).hasMatch(e)) {
    return true;
  }
  return e == 'todayIso()' &&
      code.contains('todayIso([DateTime? now]) => clinicTodayIso(now)');
}

({int checked, List<String> problems}) _deviceDayQueries(
  String file,
  String source,
) {
  final code = _blankComments(source);
  final problems = <String>[];
  var checked = 0;
  final dayArg = RegExp(
    r'''^\s*['"]day['"]\s*,\s*isEqualTo\s*:\s*(.+?)\s*,?\s*$''',
    dotAll: true,
  );
  for (final r in _collectionRefs(code)) {
    if (r.definition || !_clinicDayCollections.contains(r.collection)) {
      continue;
    }
    for (final c in r.calls.where((c) => c.name == 'where')) {
      final m = dayArg.firstMatch(c.args);
      if (m == null) continue;
      checked++;
      var expr = m.group(1)!;
      // Переменная — смотрим, чем её проинициализировали выше по файлу.
      // Без инициализатора это параметр (выбранная пользователем дата), а не
      // «сегодня», и сторожу до неё дела нет.
      if (RegExp(r'^\w+$').hasMatch(expr)) {
        final decl = RegExp(
          '(?:final|var|String)\\s+$expr\\s*=\\s*([^;]+);',
        ).allMatches(code.substring(0, r.start));
        if (decl.isEmpty) continue;
        expr = decl.last.group(1)!;
      }
      final aboutToday =
          expr.contains('DateTime.now') ||
          RegExp('today', caseSensitive: false).hasMatch(expr);
      if (!aboutToday || _isClinicToday(expr, code)) continue;
      final line = '\n'.allMatches(code.substring(0, r.start)).length + 1;
      problems.add('$file:$line  [${r.collection}] day = ${expr.trim()}');
    }
  }
  return (checked: checked, problems: problems);
}

const String _sampleDay = r"""
class SampleBoard {
  CollectionReference<Map<String, dynamic>> get _visits =>
      _db.collection('visits');

  Stream<void> ok1() {
    final today = clinicTodayIso();
    return _visits
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: today)
        .snapshots();
  }

  Future<void> ok2(String day) => _visits
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: day)
      .get();

  Future<void> ok3() => _visits
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: VisitRepository.todayIso())
      .get();

  Stream<void> bad() {
    final today = _isoToday();
    return _visits
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: today)
        .snapshots();
  }

  // Денежный день — местный НАМЕРЕННО, сторож его не трогает:
  Future<void> money() => _db
      .collection('payments')
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: _isoToday())
      .get();
}
""";

// ─────────────────────────────── разбор кода ──────────────────────────────

/// Вызовы, с которых начинается ЗАПРОС (а не работа с одним документом).
///
/// `.doc(id)` правила проверяют по самому документу (`sameClinic()`), там
/// фильтр не нужен и невозможен; `.add(…)` — запись.
const Set<String> _queryMethods = <String>{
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
  'get',
  'snapshots',
  'count',
  'aggregate',
};

final _clinicFilter = RegExp(r'''^\s*['"]clinic_id['"]\s*,\s*isEqualTo\s*:''');

class _Finding {
  _Finding({
    required this.file,
    required this.line,
    required this.lineText,
    required this.collection,
    required this.chain,
  });

  final String file;
  final int line;

  /// Строка, на которой начинается ссылка на коллекцию, без отступа.
  final String lineText;
  final String collection;
  final String chain;

  String describe() => '$file:$line  [$collection]$chain\n    $lineText';
}

class _Scan {
  int queries = 0;
  final unfiltered = <_Finding>[];
  final bare = <_Finding>[];
  final collections = <String>{};
}

_Scan _scanLib() {
  final total = _Scan();
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final s = _scanSource(e.path.replaceAll(r'\', '/'), e.readAsStringSync());
    total.queries += s.queries;
    total.unfiltered.addAll(s.unfiltered);
    total.bare.addAll(s.bare);
    total.collections.addAll(s.collections);
  }
  return total;
}

_Scan _scanSource(String file, String source) {
  final scan = _Scan();
  final code = _blankComments(source);
  final lines = code.split('\n');
  for (final r in _collectionRefs(code)) {
    scan.collections.add(r.collection);
    final line = '\n'.allMatches(code.substring(0, r.start)).length + 1;
    final calls = r.calls.skipWhile((c) => c.name == 'withConverter').toList();
    _Finding finding() => _Finding(
      file: file,
      line: line,
      lineText: lines[line - 1].trim(),
      collection: r.collection,
      chain: calls.map((c) => '.${c.name}()').join(),
    );
    if (r.definition) continue;
    if (calls.isEmpty) {
      final helper = _enclosingCall(code, r.start);
      if (helper != null && _writeOnlyHelpers.contains(helper)) continue;
      if (_unscopedCollections.containsKey(r.collection)) continue;
      scan.bare.add(finding());
      continue;
    }
    if (!_queryMethods.contains(calls.first.name)) continue;
    scan.queries++;
    if (_unscopedCollections.containsKey(r.collection)) continue;
    final filtered = calls.any(
      (c) => c.name == 'where' && _clinicFilter.hasMatch(c.args),
    );
    if (!filtered) scan.unfiltered.add(finding());
  }
  return scan;
}

class _Call {
  _Call(this.name, this.args);
  final String name;
  final String args;
}

class _Ref {
  _Ref(this.collection, this.start, this.calls, {this.definition = false});
  final String collection;
  final int start;
  final List<_Call> calls;

  /// Сама строка объявления геттера/переменной: `get _col => …collection('x');`.
  final bool definition;
}

/// `collection('x')` / `collection("x")` с именем-литералом. Двойные кавычки
/// и цифры в имени первая версия не узнавала — такой запрос молча выпадал
/// из проверки (найдено проверкой фазы 0).
final _literalCollection = RegExp(r"""collection\((['"])([a-z0-9_]+)\1\)""");

/// Все ссылки на коллекции: прямые `collection('x')` и имена, за которыми
/// стоит голая коллекция.
///
/// Обёртка 5ж `platformMedDb(_db)` (отказ владельцу без разрешения клиники
/// ДО запроса) — часть объявления, как и `_db`.
///
/// Имена ВЫЧИСЛЯЮТСЯ из файла (`get _col => _db.collection('visits');`,
/// `final col = …collection('x');`), а не перечисляются: на перечислении
/// (`_col`/`_ref`) сторож индексов и промолчал на половине репозиториев.
List<_Ref> _collectionRefs(String code) {
  final holders = <String, String>{};
  final definitions = <(int, int)>[];
  for (final re in <RegExp>[
    RegExp(
      r"""get\s+(\w+)\s*=>\s*(?:[\w.\s]|platformMedDb\(\w+\))*?collection\((['"])([a-z0-9_]+)\2\)\s*;""",
    ),
    RegExp(
      r"""(\w+)\s*=\s*(?:[\w.\s]|platformMedDb\(\w+\))*?collection\((['"])([a-z0-9_]+)\2\)\s*;""",
    ),
  ]) {
    for (final m in re.allMatches(code)) {
      holders[m.group(1)!] = m.group(3)!;
      definitions.add((m.start, m.end));
    }
  }
  bool inDefinition(int pos) =>
      definitions.any((d) => pos >= d.$1 && pos < d.$2);

  final out = <_Ref>[];
  for (final m in _literalCollection.allMatches(code)) {
    out.add(
      _Ref(
        m.group(2)!,
        m.start,
        _walkCalls(code, m.end),
        definition: inDefinition(m.start),
      ),
    );
  }
  if (holders.isNotEmpty) {
    final names = holders.keys.map(RegExp.escape).join('|');
    final use = RegExp('(?<![\\w\$])($names)(?![\\w\$])');
    for (final m in use.allMatches(code)) {
      // Само объявление (`get _col =>`, `_col =`) — не использование.
      final after = code.substring(m.end).trimLeft();
      final declares =
          after.startsWith('=>') ||
          (after.startsWith('=') && !after.startsWith('=='));
      out.add(
        _Ref(
          holders[m.group(1)!]!,
          m.start,
          _walkCalls(code, m.end),
          definition: declares,
        ),
      );
    }
  }
  return out;
}

/// Цепочка `.имя(аргументы)` от позиции [pos] — со сбалансированными
/// скобками, поэтому вложенный запрос остаётся внутри аргумента, а не
/// приклеивается к соседнему.
List<_Call> _walkCalls(String code, int pos) {
  final calls = <_Call>[];
  final ident = RegExp(r'[A-Za-z_]\w*');
  var i = pos;
  while (true) {
    i = _skipWs(code, i);
    if (i >= code.length || code[i] != '.') break;
    if (i + 1 < code.length && code[i + 1] == '.') break; // каскад
    final id = ident.matchAsPrefix(code, _skipWs(code, i + 1));
    if (id == null) break;
    i = _skipWs(code, id.end);
    if (i < code.length && code[i] == '<') {
      final close = _matchClose(code, i, '<', '>');
      if (close < 0) break;
      i = _skipWs(code, close + 1);
    }
    // Свойство (`.docs`, `.length`) заканчивает цепочку вызовов.
    if (i >= code.length || code[i] != '(') break;
    final close = _matchClose(code, i, '(', ')');
    if (close < 0) break;
    calls.add(_Call(id.group(0)!, code.substring(i + 1, close)));
    i = close + 1;
  }
  return calls;
}

/// Имя функции, в аргументах которой стоит позиция [pos], либо `null`.
String? _enclosingCall(String code, int pos) {
  var depth = 0;
  for (var i = pos - 1; i >= 0; i--) {
    final ch = code[i];
    if (ch == ')' || ch == ']' || ch == '}') depth++;
    if (ch == '(' || ch == '[' || ch == '{') {
      if (depth == 0) {
        if (ch != '(') return null;
        final before = code.substring(0, i).trimRight();
        final m = RegExp(r'(\w+)$').firstMatch(before);
        return m?.group(1);
      }
      depth--;
    }
    if (depth == 0 && ch == ';') return null;
  }
  return null;
}

int _skipWs(String s, int i) {
  while (i < s.length && ' \n\r\t'.contains(s[i])) {
    i++;
  }
  return i;
}

/// Парная закрывающая скобка; строковые литералы пропускаются целиком.
int _matchClose(String s, int open, String o, String c) {
  var depth = 0;
  var i = open;
  while (i < s.length) {
    final ch = s[i];
    if (ch == "'" || ch == '"') {
      i = _skipString(s, i);
      continue;
    }
    if (ch == o) depth++;
    if (ch == c) {
      depth--;
      if (depth == 0) return i;
    }
    i++;
  }
  return -1;
}

int _skipString(String s, int i) {
  final q = s[i];
  final raw = i > 0 && s[i - 1] == 'r';
  final delim = s.startsWith(q * 3, i) ? q * 3 : q;
  i += delim.length;
  while (i < s.length) {
    if (s.startsWith(delim, i)) return i + delim.length;
    if (!raw && s[i] == r'\') {
      i += 2;
      continue;
    }
    if (!raw && s.startsWith(r'${', i)) {
      final close = _matchClose(s, i + 1, '{', '}');
      i = close < 0 ? s.length : close + 1;
      continue;
    }
    i++;
  }
  return i;
}

/// Текст с комментариями, заменёнными пробелами (переводы строк остаются —
/// номера строк в сообщениях верны). Строки не трогаются: в них `'clinic_id'`.
///
/// Нужен настоящий разбор строк с интерполяцией: `'${m['x']}'` иначе
/// «закрылся» бы на внутренней кавычке, и `//` в URL внутри строки стёр бы
/// полстроки кода.
String _blankComments(String s) {
  final out = StringBuffer();
  final stack = <_Mode>[_Mode.code()];
  final identChar = RegExp(r'[A-Za-z0-9_$]');
  var i = 0;
  while (i < s.length) {
    final m = stack.last;
    final ch = s[i];
    final next = i + 1 < s.length ? s[i + 1] : '';
    if (m.delim == null) {
      if (ch == '/' && next == '/') {
        while (i < s.length && s[i] != '\n') {
          out.write(' ');
          i++;
        }
        continue;
      }
      if (ch == '/' && next == '*') {
        var depth = 0;
        while (i < s.length) {
          if (s.startsWith('/*', i)) {
            depth++;
            out.write('  ');
            i += 2;
          } else if (s.startsWith('*/', i)) {
            depth--;
            out.write('  ');
            i += 2;
            if (depth == 0) break;
          } else {
            out.write(s[i] == '\n' ? '\n' : ' ');
            i++;
          }
        }
        continue;
      }
      if (ch == '{') {
        m.depth++;
      } else if (ch == '}') {
        if (m.depth == 0 && stack.length > 1) {
          stack.removeLast(); // конец интерполяции `${…}`
          out.write(ch);
          i++;
          continue;
        }
        m.depth--;
      }
      var j = i;
      var raw = false;
      if (ch == 'r' &&
          (next == "'" || next == '"') &&
          (i == 0 || !identChar.hasMatch(s[i - 1]))) {
        raw = true;
        j = i + 1;
      }
      final q = s[j];
      if (q == "'" || q == '"') {
        final delim = s.startsWith(q * 3, j) ? q * 3 : q;
        out.write(s.substring(i, j + delim.length));
        i = j + delim.length;
        stack.add(_Mode.string(delim, raw: raw));
        continue;
      }
      out.write(ch);
      i++;
      continue;
    }
    if (s.startsWith(m.delim!, i)) {
      out.write(m.delim);
      i += m.delim!.length;
      stack.removeLast();
      continue;
    }
    if (!m.raw && ch == r'\') {
      out.write(s.substring(i, i + 2 > s.length ? s.length : i + 2));
      i += 2;
      continue;
    }
    if (!m.raw && ch == r'$' && next == '{') {
      out.write(r'${');
      i += 2;
      stack.add(_Mode.code());
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

class _Mode {
  _Mode.code() : delim = null, raw = false;
  _Mode.string(this.delim, {required this.raw});

  /// `null` — код; иначе разделитель строки (`'`, `"`, `'''`, `"""`).
  final String? delim;
  final bool raw;
  int depth = 0;
}

/// Образец для самопроверки. Сырая строка: `${…}` здесь — текст, а не
/// интерполяция теста.
const String _sample = r"""
class SampleRepository {
  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('visits');

  // Пример в комментарии не считается: _col.where('day', isEqualTo: d).get();
  /* и в блочном тоже: _db.collection('payments').get(); */

  Future<void> run() async {
    final ok = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: 'http://x//y')
        .get();
    final both = await Future.wait([
      _col.where('clinic_id', isEqualTo: c).get(),
      _db.collection('payments').where('day', isEqualTo: '${m['x']}').get(),
    ]);
    final doc = await _col.doc(id).get();
    final live = _col
        .orderBy('day')
        .limit(5)
        .snapshots();
    final n = await _col.count().get();
    final m2 = await _db
        .collection('patients')
        .where('mrn', isEqualTo: x)
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .count()
        .get();
    Query<Map<String, dynamic>> q = _col;
    await addConfirmed(_col, <String, dynamic>{'a': 1}, what: 'x');
    // Двойные кавычки и цифры в имени — тот же запрос, его тоже видно.
    final dq = await _db.collection("lab2_orders").get();
  }
}
""";

/// Слепые для сторожа формы: каждая — находка [_blindSpots].
const String _sampleBlind = r"""
class SampleBlind {
  // В комментарии не считается: _db.collectionGroup('visits').get();
  CollectionReference<Map<String, dynamic>> get col =>
      _db.collection('visits');

  Future<void> run() async {
    await _db.collectionGroup('visits').get();
    await _db.collection(kVisits).get();
    // Имя не литералом, но фильтр клиники в той же цепочке — понятно.
    await _db.collection(name).where('clinic_id', isEqualTo: c).limit(5).get();
    await _db.collection(name).doc(id).get();
    await _db.collection('patients').get();
    await _db.doc('visits/v1').get();
    await _db.doc("payments/p1").get();
    await _db.collection('patients').doc(id).get();
  }
}
""";

/// Обращения к Firestore, которые сторож клиники не умеет разобрать.
///
/// * `collectionGroup(…)` — запрос сразу по всем подколлекциям с этим
///   именем; фильтр клиники в нём сторож не ищет.
/// * `collection(<не литерал>)` без фильтра клиники в той же цепочке — имя
///   коллекции известно только во время работы, и чья она, не проверить
///   (с фильтром `clinic_id` в той же цепочке — понятно и так).
/// * публичный геттер с коллекцией (`get col => …collection('x')`) — им
///   пользуются из ДРУГИХ файлов (`repo.col.where(…)`), а имена-держатели
///   сторож вычисляет в пределах одного файла.
/// * `.doc('коллекция/id')` путём — ссылка на коллекцию мимо `collection(…)`.
List<String> _blindSpots(String file, String source) {
  final code = _blankComments(source);
  final out = <String>[];
  int lineOf(int pos) => '\n'.allMatches(code.substring(0, pos)).length + 1;
  for (final m in RegExp(r'\bcollectionGroup\s*\(').allMatches(code)) {
    out.add('$file:${lineOf(m.start)}  collectionGroup(…)');
  }
  for (final m in RegExp(r'\.collection\s*\(([^)]*)\)').allMatches(code)) {
    final arg = m.group(1)!.trim();
    if (RegExp(r"""^(['"])[a-z0-9_]+\1$""").hasMatch(arg)) continue;
    // Имя не литералом, но цепочка видна прямо здесь: запрос с фильтром
    // клиники (общий читатель отчётов: collection(name).where('clinic_id',
    // …) в ветке claude/reports-charts) или работа с одним документом
    // (.doc/.add) — сторожу понятно и так.
    final calls = _walkCalls(
      code,
      m.end,
    ).skipWhile((c) => c.name == 'withConverter').toList();
    final understood =
        calls.isNotEmpty &&
        (!_queryMethods.contains(calls.first.name) ||
            calls.any(
              (c) => c.name == 'where' && _clinicFilter.hasMatch(c.args),
            ));
    if (understood) continue;
    out.add(
      '$file:${lineOf(m.start)}  collection($arg) — имя не литералом и без '
      'фильтра клиники в той же цепочке',
    );
  }
  for (final m in RegExp(
    r"""get\s+([A-Za-z]\w*)\s*=>\s*(?:[\w.\s]|platformMedDb\(\w+\))*?collection\(""",
  ).allMatches(code)) {
    out.add(
      '$file:${lineOf(m.start)}  get ${m.group(1)} — публичный геттер '
      'коллекции (используется из других файлов, сторож их не свяжет)',
    );
  }
  for (final m in RegExp(r"""\.doc\(\s*(['"])[a-z0-9_]+/""").allMatches(code)) {
    out.add('$file:${lineOf(m.start)}  ${m.group(0)}… — документ путём');
  }
  return out;
}
