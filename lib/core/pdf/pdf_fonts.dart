import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/widgets.dart' as pw;

/// Кириллический шрифт печатных бланков (fonts/GolosText.ttf из pubspec).
///
/// Встроенные шрифты PDF (Helvetica и др.) кириллицы не содержат: без
/// своего шрифта бланк печатается пустыми квадратами. Каждый PDF-модуль
/// раньше держал свою копию этой загрузки; новые бланки берут её отсюда.
///
/// Шрифт грузится из ассетов один раз за сессию.
pw.Font? _cyrillic;

Future<pw.Font> loadPdfCyrillicFont() async {
  final cached = _cyrillic;
  if (cached != null) return cached;
  final data = await rootBundle.load('fonts/GolosText.ttf');
  return _cyrillic = pw.Font.ttf(data);
}
