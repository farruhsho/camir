// Жирное начертание в PDF (сверка 09.12.2026): «Отклонения выделены
// жирным» на бланке анализа должно выполняться.
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_fonts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('жирное начертание — отдельный шрифт, а не обычный', () async {
    final bold = await loadPdfBoldFont();
    expect(bold, isNotNull, reason: 'fonts/GolosText-Bold.ttf в ассетах');
    final base = await loadPdfCyrillicFont();
    expect(identical(pdfBoldFor(base), base), isFalse);
    final theme = pdfThemeWith(base);
    expect(identical(theme.defaultTextStyle.fontBold, base), isFalse);
  });

  test('ни один PDF не подставляет обычный шрифт вместо жирного', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (RegExp(r'bold:\s*font\b').hasMatch(f.readAsStringSync())) {
        offenders.add(f.path);
      }
    }
    expect(offenders, isEmpty);
  });

  test('в шрифтах бланка есть все знаки каталога анализов', () async {
    // «×10⁹/л» печаталось квадратом: девятки-индекса в шрифте не было.
    final texts = <String>[
      '⁰¹²³⁴⁵⁶⁷⁸⁹',
      for (final f in <String>[
        'lib/features/analysis_types/domain/cbc_panel.dart',
        'lib/features/analysis_types/domain/lab_blank_simple_catalog.dart',
      ])
        File(f).readAsStringSync().replaceAll(RegExp(r'\s'), ''),
    ];
    final context = pw.Context(document: PdfDocument());
    for (final font in <pw.Font>[
      await loadPdfCyrillicFont(),
      (await loadPdfBoldFont())!,
    ]) {
      final pdfFont = font.getFont(context);
      final missing = <String>{
        for (final r in texts.join().runes)
          if (!pdfFont.isRuneSupported(r)) String.fromCharCode(r),
      };
      expect(missing, isEmpty);
    }
  });
}
