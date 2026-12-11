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

/// Жирное начертание (fonts/GolosText-Bold.ttf).
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ ФАЙЛ (сверка 09.12.2026). GolosText.ttf — ПЕРЕМЕННЫЙ
/// шрифт (ось wght 400–900), а пакет `pdf` осей не понимает и всегда берёт
/// обычное начертание. Все PDF проекта передавали один и тот же шрифт и как
/// обычный, и как жирный, — и «Отклонения выделены жирным» на бланке анализа
/// не выполнялось. GolosText-Bold.ttf — статический экземпляр того же шрифта
/// при wght = 700 (fontTools varLib.instancer, лицензия OFL 1.1 это
/// разрешает), с тем же набором знаков.
pw.Font? _bold;

Future<pw.Font> loadPdfCyrillicFont() async {
  await loadPdfBoldFont();
  final cached = _cyrillic;
  if (cached != null) return cached;
  final data = await rootBundle.load('fonts/GolosText.ttf');
  return _cyrillic = pw.Font.ttf(data);
}

/// Грузит жирное начертание один раз за сессию. `null` — ассет не
/// загрузился: PDF печатается обычным начертанием, как раньше, а не падает.
Future<pw.Font?> loadPdfBoldFont() async {
  final cached = _bold;
  if (cached != null) return cached;
  try {
    final data = await rootBundle.load('fonts/GolosText-Bold.ttf');
    return _bold = pw.Font.ttf(data);
  } catch (_) {
    return null;
  }
}

/// Жирное начертание для темы PDF: загруженное [loadPdfBoldFont] или, если
/// его нет, [base] (прежнее поведение).
pw.Font pdfBoldFor(pw.Font base) => _bold ?? base;

/// Тема PDF с настоящим жирным начертанием.
pw.ThemeData pdfThemeWith(pw.Font base) => pw.ThemeData.withFont(
  base: base,
  bold: pdfBoldFor(base),
  italic: base,
  boldItalic: pdfBoldFor(base),
);
