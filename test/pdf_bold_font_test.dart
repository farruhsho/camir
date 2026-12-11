// Жирное начертание в PDF (сверка 09.12.2026): «Отклонения выделены
// жирным» на бланке анализа должно выполняться.
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_fonts.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
