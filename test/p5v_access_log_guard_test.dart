import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож журнала доступа (фаза 5в, ТЗ 7 «5в — готово, когда»; ревью Ч8).
///
/// ЗАЧЕМ. Журнал доступа к медданным ведёт ПРИЛОЖЕНИЕ: печать или выгрузка,
/// дописанная завтра мимо него, прошла бы `flutter analyze` и все тесты, а
/// в журнале клиники не оставила бы следа — ровно то, что ревью ТЗ нашло в
/// главных печатях (результат анализа, фиброскан). Поэтому каждый вызов
/// `Printing.*` и `exportRowsToXlsx` в медицинских модулях:
/// * либо стоит в функции, которая сама пишет журнал доступа;
/// * либо в списке исключений [_exempt] с причиной. Исключение «печатает
///   вызывающий» перечисляет вызывающих, и сторож проверяет КАЖДОГО
///   вызывающего в `lib`: он обязан писать журнал или сам быть в списке.
///
/// Сторож проверен поломкой (группа «проверка поломкой»): убрать запись
/// журнала у печати результата, добавить печать в медицинский модуль,
/// добавить нового вызывающего печать извещения — каждое он называет.

/// Медицинские модули: всё, где печатается или выгружается то, что
/// касается пациента.
const List<String> _medicalDirs = <String>[
  'lib/features/analyses',
  'lib/features/analysis_types',
  'lib/features/attachments',
  'lib/features/encounters',
  'lib/features/fibroscan',
  'lib/features/fibroscan_refs',
  'lib/features/followup',
  'lib/features/lab_docs',
  'lib/features/lab_refs',
  'lib/features/lab_work',
  'lib/features/notices',
  'lib/features/orders',
  'lib/features/patients',
  'lib/features/referrals',
  'lib/features/reports',
  'lib/features/therapy',
  'lib/features/visit_journal',
  'lib/features/visits',
];

/// Исключение: [why] — причина; [loggedBy] — функции (`путь::имя`), через
/// которые печать доходит до человека и которые пишут журнал; [reaches] —
/// имена, вызов которых значит «печатает» (сама функция и её обёртки).
/// Пустой [loggedBy] — печать без медданных пациента (только [why]).
class _Exempt {
  const _Exempt(
    this.why, {
    this.loggedBy = const <String>[],
    this.reaches = const <String>[],
  });

  final String why;
  final List<String> loggedBy;
  final List<String> reaches;
}

const String _an = 'lib/features/analyses/presentation';
const String _fs = 'lib/features/fibroscan/presentation';
const String _lb = 'lib/features/lab_docs/presentation/lab_blank_print.dart';

const Map<String, _Exempt> _exempt = <String, _Exempt>{
  '$_an/analysis_pdf.dart::printAnalysisRecord': _Exempt(
    'PDF результата; журнал пишет вызывающий — в том числе у черновика',
    loggedBy: <String>['$_an/analyses_screen.dart::_analysisPrinter'],
    reaches: <String>['printAnalysisRecord'],
  ),
  '$_an/analyses_journal_pdf.dart::printAnalysesJournal': _Exempt(
    'PDF журнала анализов; журнал (по записи на пациента) пишет вызывающий',
    loggedBy: <String>['$_an/analyses_screen.dart::_generateJournal'],
    reaches: <String>['printAnalysesJournal'],
  ),
  '$_fs/fibroscan_pdf.dart::printFibroscanReport': _Exempt(
    'PDF заключения фиброскана; журнал пишет вызывающий',
    loggedBy: <String>['$_fs/fibroscan_screen.dart::_reportPrinter'],
    reaches: <String>['printFibroscanReport'],
  ),
  '$_fs/fibroscan_journal_pdf.dart::printFibroscanJournal': _Exempt(
    'PDF журнала фиброскана; журнал пишет вызывающий',
    loggedBy: <String>['$_fs/fibroscan_screen.dart::_exportJournal'],
    reaches: <String>['printFibroscanJournal'],
  ),
  '$_fs/fibroscan_screen.dart::_exportJournalXlsx': _Exempt(
    'Excel журнала фиброскана; журнал пишет вызывающий',
    loggedBy: <String>['$_fs/fibroscan_screen.dart::_exportJournal'],
    reaches: <String>['_exportJournalXlsx'],
  ),
  'lib/features/notices/presentation/notice_pdf.dart::printEmergencyNotice':
      _Exempt(
        'PDF экстренного извещения; журнал пишет вызывающий',
        loggedBy: <String>[
          'lib/features/notices/presentation/notices_screen.dart::_print',
        ],
        reaches: <String>['printEmergencyNotice'],
      ),
  '$_lb::_layout': _Exempt(
    'окно печати бланка лаборатории; журнал пишет каждый путь выдачи',
    loggedBy: <String>['$_lb::_print', '$_lb::_duplicateOf'],
    reaches: <String>['_layout', '_render'],
  ),
  'lib/features/lab_work/presentation/lab_direction_pdf.dart::printLabDirection':
      _Exempt(
        'направление на забор: перечень назначенного для пробирок, без '
        'результатов; печатается на шаге забора, не выдаётся из системы',
      ),
  'lib/features/orders/presentation/specimen_label_pdf.dart::printSpecimenLabels':
      _Exempt(
        'этикетка пробирки: ФИО и штрихкод, без результатов; клеится на '
        'пробирку внутри лаборатории',
      ),
  'lib/features/reports/presentation/reports_screen.dart::_export': _Exempt(
    'сводный отчёт: количества и суммы, без пациентов; выгрузку пишет '
    'журнал изменений (module reports)',
  ),
};

// ---------------------------------------------------------------------------
// Разбор исходника: функция (или член класса), внутри которой стоит место.
// ---------------------------------------------------------------------------

/// Исходник без комментариев `//…` (длина строк та же — позиции верны).
String _noComments(String src) => src
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((l) {
      final i = l.indexOf('//');
      return i < 0 ? l : l.substring(0, i).padRight(l.length);
    })
    .join('\n');

class _Unit {
  const _Unit(this.start, this.end, this.name);

  final int start;
  final int end;
  final String name;
}

/// Куски на одной глубине скобок в [from, to): кусок кончается `;` на этой
/// глубине или `}`, возвращающей на неё. Фигурные скобки внутри круглых на
/// этой глубине — именованные параметры заголовка (`{required …}`), не
/// тело: их не считаем.
List<(int, int)> _chunks(String s, int from, int to) {
  final out = <(int, int)>[];
  var depth = 0;
  var parens = 0;
  var start = from;
  for (var i = from; i < to; i++) {
    final c = s[i];
    if (depth == 0 && c == '(') {
      parens++;
      continue;
    }
    if (depth == 0 && c == ')') {
      if (parens > 0) parens--;
      continue;
    }
    if (depth == 0 && parens > 0) continue;
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) {
        out.add((start, i + 1));
        start = i + 1;
      }
    } else if (c == ';' && depth == 0) {
      out.add((start, i + 1));
      start = i + 1;
    }
  }
  if (start < to) out.add((start, to));
  return out;
}

String _header(String s, int a, int b) {
  final text = s.substring(a, b);
  var cut = text.length;
  for (final m in <String>['{', '=>']) {
    final i = text.indexOf(m);
    if (i >= 0 && i < cut) cut = i;
  }
  return text.substring(0, cut);
}

String _nameOf(String header) {
  for (final m in RegExp(r'(\w+)\s*(?:<[^()]*>)?\s*\(').allMatches(header)) {
    final n = m.group(1)!;
    if (n != 'Function') return n;
  }
  return '?';
}

/// Функция верхнего уровня или член класса, внутри которой стоит [at].
_Unit _unitAt(String s, int at) {
  for (final (a, b) in _chunks(s, 0, s.length)) {
    if (at < a || at >= b) continue;
    final h = _header(s, a, b);
    if (RegExp(r'\b(class|mixin|extension|enum)\b').hasMatch(h)) {
      final open = s.indexOf('{', a);
      for (final (ma, mb) in _chunks(s, open + 1, b - 1)) {
        if (at >= ma && at < mb) {
          return _Unit(ma, mb, _nameOf(_header(s, ma, mb)));
        }
      }
    }
    return _Unit(a, b, _nameOf(h));
  }
  return const _Unit(0, 0, '?');
}

/// Все функции и члены классов файла.
List<_Unit> _units(String s) {
  final out = <_Unit>[];
  for (final (a, b) in _chunks(s, 0, s.length)) {
    final h = _header(s, a, b);
    if (RegExp(r'\b(class|mixin|extension|enum)\b').hasMatch(h)) {
      final open = s.indexOf('{', a);
      if (open < 0 || open >= b) continue;
      for (final (ma, mb) in _chunks(s, open + 1, b - 1)) {
        out.add(_Unit(ma, mb, _nameOf(_header(s, ma, mb))));
      }
    } else {
      out.add(_Unit(a, b, _nameOf(h)));
    }
  }
  return out;
}

final RegExp _accessCall = RegExp(
  r'(?:\b_?accessLog|accessLogRepositoryProvider\))\s*\.\s*(?:log|logExport)\s*\(',
);

/// Пишет ли кусок [unit] файла [s] журнал доступа: прямо или через
/// обёртку `_log`, которая сама его пишет.
bool _logsAccess(String s, _Unit unit) {
  final body = s.substring(unit.start, unit.end);
  if (_accessCall.hasMatch(body)) return true;
  if (RegExp(r'\b_log\(').hasMatch(body)) {
    for (final u in _units(s)) {
      if (u.name == '_log' &&
          _accessCall.hasMatch(s.substring(u.start, u.end))) {
        return true;
      }
    }
  }
  return false;
}

final RegExp _printCall = RegExp(
  r'\bPrinting\s*\.\s*\w+\s*\(|\bexportRowsToXlsx\s*\(',
);

/// Нарушения сторожа в наборе исходников [sources] (путь → текст).
List<String> _accessLogGuardProblems(
  Map<String, String> sources, {
  Map<String, _Exempt> exempt = _exempt,
}) {
  final clean = <String, String>{
    for (final e in sources.entries) e.key: _noComments(e.value),
  };
  final problems = <String>[];
  final usedExempt = <String>{};
  for (final e in clean.entries) {
    if (!_medicalDirs.any((d) => e.key.startsWith('$d/'))) continue;
    final s = e.value;
    for (final m in _printCall.allMatches(s)) {
      final unit = _unitAt(s, m.start);
      final key = '${e.key}::${unit.name}';
      if (_logsAccess(s, unit)) continue;
      final ex = exempt[key];
      if (ex == null) {
        final line = s.substring(0, m.start).split('\n').length;
        problems.add(
          '$key (строка $line): печать или выгрузка без журнала '
          'доступа и без исключения',
        );
        continue;
      }
      usedExempt.add(key);
    }
  }
  // Исключения «журнал пишет вызывающий»: каждый вызывающий в lib.
  for (final x in exempt.entries) {
    if (!usedExempt.contains(x.key)) continue;
    final ex = x.value;
    if (ex.loggedBy.isEmpty) continue;
    final privateFile = x.key.split('::').first;
    for (final f in clean.entries) {
      final private = ex.reaches.every((r) => r.startsWith('_'));
      if (private && f.key != privateFile) continue;
      final s = f.value;
      for (final u in _units(s)) {
        if (ex.reaches.contains(u.name)) continue; // сама функция и обёртки
        final body = s.substring(u.start, u.end);
        final calls = ex.reaches.any(
          (r) => RegExp('(?<![\\w.])${RegExp.escape(r)}\\s*\\(').hasMatch(body),
        );
        if (!calls) continue;
        final where = '${f.key}::${u.name}';
        if (!ex.loggedBy.contains(where)) {
          problems.add(
            '$where вызывает ${ex.reaches.first} — его нет в '
            'loggedBy исключения ${x.key}',
          );
        } else if (!_logsAccess(s, u)) {
          problems.add(
            '$where печатает (${ex.reaches.first}) без журнала '
            'доступа',
          );
        }
      }
    }
    for (final w in ex.loggedBy) {
      final path = w.split('::').first;
      final name = w.split('::').last;
      final s = clean[path];
      if (s == null || !_units(s).any((u) => u.name == name)) {
        problems.add('${x.key}: вызывающий $w не найден');
      }
    }
  }
  return problems..sort();
}

Map<String, String> _libSources() => <String, String>{
  for (final e in Directory('lib').listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart'))
      e.path.replaceAll(r'\', '/'): e.readAsStringSync(),
};

void main() {
  final lib = _libSources();

  test('каждая печать и выгрузка в медицинских модулях — через журнал '
      'доступа или исключение с причиной', () {
    final problems = _accessLogGuardProblems(lib);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('разбор видит все известные места печати (не пустой проход)', () {
    var calls = 0;
    for (final e in lib.entries) {
      if (!_medicalDirs.any((d) => e.key.startsWith('$d/'))) continue;
      calls += _printCall.allMatches(_noComments(e.value)).length;
    }
    // 8 вызовов Printing.* и 3 exportRowsToXlsx на 08.12.2026.
    expect(calls, greaterThanOrEqualTo(11));
    // Имена функций разбираются верно на настоящем коде.
    final an = _noComments(lib['$_an/analyses_screen.dart']!);
    final at = an.indexOf('printAnalysisRecord(');
    expect(_unitAt(an, at).name, '_analysisPrinter');
    final fs = _noComments(lib['$_fs/fibroscan_screen.dart']!);
    expect(
      _unitAt(fs, fs.indexOf('exportRowsToXlsx(')).name,
      '_exportJournalXlsx',
    );
    final lb = _noComments(lib[_lb]!);
    expect(_unitAt(lb, lb.indexOf('Printing.layoutPdf')).name, '_layout');
  });

  test('у каждого исключения есть причина, и мёртвых исключений нет', () {
    final live = <String>{};
    for (final e in lib.entries) {
      final s = _noComments(e.value);
      for (final m in _printCall.allMatches(s)) {
        live.add('${e.key}::${_unitAt(s, m.start).name}');
      }
    }
    for (final x in _exempt.entries) {
      expect(x.value.why.trim(), isNotEmpty, reason: x.key);
      expect(live, contains(x.key), reason: 'мёртвое исключение ${x.key}');
    }
  });

  group('проверка поломкой', () {
    test('печать результата без записи журнала — названа', () {
      const path = '$_an/analyses_screen.dart';
      final real = lib[path]!.replaceAll('\r\n', '\n');
      final at = real.indexOf('accessLog.log(');
      expect(at, greaterThan(0), reason: 'якорь не найден');
      final broken = real.replaceFirst('accessLog.log(', 'accessLogX.ignore(');
      final found = _accessLogGuardProblems(<String, String>{
        ...lib,
        path: broken,
      });
      expect(
        found.where((p) => p.contains('_analysisPrinter')),
        isNotEmpty,
        reason: found.join('\n'),
      );
    });

    test('новая печать в медицинском модуле — названа', () {
      const path = 'lib/features/patients/presentation/zz_broken.dart';
      final found = _accessLogGuardProblems(<String, String>{
        ...lib,
        path: '''
Future<void> printCard(Uint8List bytes) async {
  await Printing.layoutPdf(onLayout: (_) async => bytes);
}
''',
      });
      expect(found.single, contains('$path::printCard'));
    });

    test('новый вызывающий печать извещения без журнала — назван', () {
      const path = 'lib/features/notices/presentation/zz_more.dart';
      final found = _accessLogGuardProblems(<String, String>{
        ...lib,
        path: '''
class X {
  Future<void> again(EmergencyNotice n) async {
    await printEmergencyNotice(n, brand: brand);
  }
}
''',
      });
      expect(found.single, contains('$path::again'));
    });

    test('выгрузка журнала фиброскана без записи — названа', () {
      const path = '$_fs/fibroscan_screen.dart';
      final real = lib[path]!.replaceAll('\r\n', '\n');
      final broken = real.replaceFirst(
        'await accessLog.logExport(',
        'await accessLog.skip(',
      );
      expect(broken, isNot(real), reason: 'якорь не найден');
      final found = _accessLogGuardProblems(<String, String>{
        ...lib,
        path: broken,
      });
      expect(
        found.where((p) => p.contains('_exportJournal ')).length +
            found.where((p) => p.contains('::_exportJournal')).length,
        greaterThan(0),
        reason: found.join('\n'),
      );
    });
  });
}
