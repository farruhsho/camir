// Сторож: норма «как напечатано на бумаге» (`paper_label`) не уходит за
// пределы справочника и экрана утверждения норм.
//
// ЗАЧЕМ. `paper_label` — подсказка утверждающему специалисту, а НЕ норма:
// на бумажных бланках лаборатории ошибки в единицах и нормах (единицы
// HUMA FIA скопированы с коагулограммы, колонка норм почечных съехала на
// строку). Правило владельца — «не придумывать нормы», и норма с бумаги не
// должна появиться ни на экране ввода результата, ни в просмотре, ни в
// одном PDF или выгрузке. Тесты печати и ввода проверяют это на шести
// бланках; этот сторож ловит ЗАВТРАШНЮЮ утечку — новый экран, отчёт или
// выгрузку, которые прочитали бы поле, — до того, как она попадёт к
// пациенту.
//
// Читать поле можно только справочнику (там оно заводится и правится) и
// экрану утверждения норм (там оно — подсказка утверждающему).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Где поле читать МОЖНО.
const List<String> _allowedDirs = <String>[
  'lib/features/analysis_types/',
  'lib/features/lab_refs/',
];

/// Ссылка на поле в КОДЕ (не в комментарии): свойство `paperLabel` или
/// ключ документа `paper_label`. `clearPaperLabel` (сброс поля) — не
/// чтение: регулярка требует границу слова перед `paperLabel`.
final RegExp _use = RegExp(r"\bpaperLabel\b|paper_label");

/// Код файла без комментариев `//` и `///` (до конца строки). Строки с
/// `//` внутри литерала (URL) в Dart-коде проекта у этого поля не
/// встречаются; блочных комментариев проект не пишет.
String _code(String src) => src
    .split('\n')
    .map((l) {
      final i = l.indexOf('//');
      return i < 0 ? l : l.substring(0, i);
    })
    .join('\n');

/// Файлы `lib/`, КОД которых ссылается на поле.
Map<String, List<int>> _usages() {
  final out = <String, List<int>>{};
  for (final f in Directory('lib').listSync(recursive: true)) {
    if (f is! File || !f.path.endsWith('.dart')) continue;
    final path = f.path.replaceAll('\\', '/');
    final lines = _code(f.readAsStringSync()).split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (_use.hasMatch(lines[i])) (out[path] ??= <int>[]).add(i + 1);
    }
  }
  return out;
}

void main() {
  test('норма с бумаги читается только справочником и экраном утверждения', () {
    final usages = _usages();
    // Сторож, который ничего не нашёл, ничего и не проверяет: поле заведено
    // в модели показателя — там оно обязано найтись.
    expect(
      usages.keys.any((p) => p.endsWith('analysis_component.dart')),
      isTrue,
      reason: 'разбор не нашёл даже модель показателя — сторож слеп',
    );
    final leaks = <String>[
      for (final e in usages.entries)
        if (!_allowedDirs.any(e.key.startsWith))
          '${e.key}: строки ${e.value.join(', ')}',
    ];
    expect(
      leaks,
      isEmpty,
      reason:
          'paper_label — подсказка утверждающему, а не норма. Экран ввода, '
          'просмотр результата, печать и выгрузки берут норму только из '
          'снимка утверждённой версии (AnalysisValue.refLabel).',
    );
  });

  test('комментарий о поле — не утечка, код — утечка', () {
    expect(_use.hasMatch(_code('/// не показывает `paper_label`')), isFalse);
    expect(_use.hasMatch(_code('final x = c.paperLabel; // норма')), isTrue);
    expect(_use.hasMatch(_code("m['paper_label']")), isTrue);
    expect(_use.hasMatch(_code('c.copyWith(clearPaperLabel: true)')), isFalse);
  });
}
