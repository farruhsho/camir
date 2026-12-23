import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'clinic_letterhead.dart';
import 'pdf_brand.dart';
import 'pdf_signature.dart' show decodeFacsimile, printableImage;

/// Фирменные цвета печатных бланков (совпадают с темой «Clinic OS»).
const int kPdfTeal = 0xFF0B7468;
const int kPdfSub = 0xFF5C6F6A;

/// Строки шапки бланка, сверху вниз: название, специальность, реквизиты
/// (юрлицо · ИНН), контакты (адрес · телефон · e-mail). Пустых строк нет.
///
/// Отдельной функцией — чтобы проверять без вёрстки PDF: у клиники без
/// настроек шапка обязана остаться ровно прежней (название, специальность,
/// контакты), а реквизиты одной клиники — не появиться у другой.
List<String> pdfBrandHeaderLines(PdfBrand brand) => <String>[
  brand.title,
  if (brand.subtitle.isNotEmpty) brand.subtitle,
  if (brand.requisitesLine.isNotEmpty) brand.requisitesLine,
  if (brand.contactLine.isNotEmpty) brand.contactLine,
];

/// Шапка печатного бланка: логотип (если задан в настройках клиники),
/// название клиники, специальность, реквизиты, контакты и разделитель. Одна
/// на все PDF-модули — раньше каждый рисовал свою с захардкоженным
/// названием «Медицинский центр «Цадмир»» и подписью «Гематологический
/// центр» (см. [PdfBrand]).
///
/// Отступ ПОСЛЕ шапки каждый бланк задаёт сам — вёрстка у них немного разная.
pw.Widget pdfBrandHeader(PdfBrand brand) {
  final contacts = brand.contactLine;
  final requisites = brand.requisitesLine;
  // Битая картинка не роняет бланк: печатается без логотипа.
  final logo = pdfLogoBytes(brand.logoPng);
  final text = pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Text(
        brand.title,
        style: pw.TextStyle(
          fontSize: 18,
          fontWeight: pw.FontWeight.bold,
          color: PdfColor.fromInt(kPdfTeal),
        ),
      ),
      if (brand.subtitle.isNotEmpty) ...[
        pw.SizedBox(height: 2),
        pw.Text(
          brand.subtitle,
          style: pw.TextStyle(fontSize: 11, color: PdfColor.fromInt(kPdfSub)),
        ),
      ],
      if (requisites.isNotEmpty) ...[
        pw.SizedBox(height: 2),
        pw.Text(
          requisites,
          style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(kPdfSub)),
        ),
      ],
      if (contacts.isNotEmpty) ...[
        pw.SizedBox(height: 2),
        pw.Text(
          contacts,
          style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(kPdfSub)),
        ),
      ],
    ],
  );
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      if (logo == null)
        text
      else
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.Container(
              width: 56,
              height: 56,
              margin: const pw.EdgeInsets.only(right: 10),
              child: pw.Image(pw.MemoryImage(logo), fit: pw.BoxFit.contain),
            ),
            pw.Expanded(child: text),
          ],
        ),
      pw.SizedBox(height: 4),
      pw.Divider(thickness: 1, color: PdfColor.fromInt(kPdfTeal)),
    ],
  );
}

// ─────────────────────── общая шапка анализов ─────────────────────────────

/// Цвета фирменной шапки ОсОО «Зеленый Мир».
const int kLetterheadName = 0xFF3A521B;
const int kLetterheadRule = 0xFF466221;

/// Логотип — 24 мм, линия под шапкой — 0,6 мм (размеры задал владелец).
const double kLetterheadLogoSize = 24 * PdfPageFormat.mm;
const double kLetterheadRuleWidth = 0.6 * PdfPageFormat.mm;

/// Строка почты и строка телефона; без телефона — `null`.
String letterheadEmailLine(ClinicLetterhead l) => 'Эл. почта: ${l.email}';
String? letterheadPhoneLine(PdfBrand brand) {
  final p = brand.phone?.trim() ?? '';
  return p.isEmpty ? null : 'Тел.: $p';
}

/// Строки шапки АНАЛИЗА сверху вниз — то, что рисует [pdfLabHeader].
List<String> pdfLabHeaderLines(PdfBrand brand) {
  final l = brand.letterhead;
  if (l == null) return pdfBrandHeaderLines(brand);
  return <String>[
    l.legalForm,
    l.name,
    l.address,
    letterheadEmailLine(l),
    ?letterheadPhoneLine(brand),
  ];
}

/// Общая шапка всех анализов: бланк результата, одиночный анализ, журнал,
/// направление, фиброскан. У клиники без фирменной шапки — прежняя
/// [pdfBrandHeader].
pw.Widget pdfLabHeader(PdfBrand brand) {
  final l = brand.letterhead;
  if (l == null) return pdfBrandHeader(brand);
  const small = pw.TextStyle(
    fontSize: 8.5,
    color: PdfColor.fromInt(0xFF3F4A38),
  );
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.SvgImage(
            svg: l.logoSvg,
            width: kLetterheadLogoSize,
            height: kLetterheadLogoSize,
          ),
          pw.SizedBox(width: 12),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(l.legalForm, style: small),
                pw.Text(
                  l.name,
                  style: pw.TextStyle(
                    fontSize: 22,
                    fontWeight: pw.FontWeight.bold,
                    color: const PdfColor.fromInt(kLetterheadName),
                  ),
                ),
                pw.Text(l.address, style: small),
                pw.Text(letterheadEmailLine(l), style: small),
                // Место под телефон: строка держит высоту и пока номера нет,
                // чтобы с его появлением бланк не «поехал».
                pw.Text(letterheadPhoneLine(brand) ?? ' ', style: small),
              ],
            ),
          ),
        ],
      ),
      pw.SizedBox(height: 5),
      pw.Container(
        height: kLetterheadRuleWidth,
        color: const PdfColor.fromInt(kLetterheadRule),
      ),
    ],
  );
}

/// Шапка анализа в НАЧАЛЕ содержания `MultiPage`. У клиники с фирменной
/// шапкой пусто: её на каждой странице печатает [pdfLabPageHeader].
List<pw.Widget> pdfLabBodyHeader(PdfBrand brand) =>
    brand.letterhead == null ? [pdfBrandHeader(brand)] : const [];

/// Колонтитул `MultiPage` анализа: фирменная шапка на КАЖДОЙ странице, а со
/// второй — ещё и [continuation] (чей это лист). У клиники без фирменной
/// шапки — только [continuation], как и раньше.
pw.Widget pdfLabPageHeader(
  PdfBrand brand,
  pw.Context context, {
  pw.Widget? continuation,
}) {
  final next = context.pageNumber == 1 ? null : continuation;
  if (brand.letterhead == null) return next ?? pw.SizedBox();
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [pdfLabHeader(brand), pw.SizedBox(height: 6), ?next],
  );
}

/// Анализ на листе A4. У клиники без фирменной шапки — одна страница, как
/// раньше; с фирменной — столько, сколько нужно, и шапка на каждой: длинная
/// панель под высокой шапкой на одной странице обрезалась бы снизу вместе с
/// подписью.
///
/// [body] — содержание под шапкой, [continuation] — чей это лист (со второй
/// страницы).
pw.Page pdfLabSheet(
  PdfBrand brand, {
  required pw.ThemeData theme,
  required List<pw.Widget> Function(pw.Context context) body,
  required String continuation,
  pw.BuildCallback? background,
}) {
  final pageTheme = pw.PageTheme(
    pageFormat: PdfPageFormat.a4,
    theme: theme,
    buildBackground: background,
  );
  if (brand.letterhead == null) {
    return pw.Page(
      pageTheme: pageTheme,
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [pdfBrandHeader(brand), ...body(context)],
      ),
    );
  }
  const note = pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(kPdfSub));
  return pw.MultiPage(
    pageTheme: pageTheme,
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    header: (context) => pdfLabPageHeader(
      brand,
      context,
      continuation: pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 6),
        child: pw.Text(continuation, style: note),
      ),
    ),
    // Строка занимает место и на единственной странице: при раскладке первой
    // страницы их всегда «одна», и место под номер, не занятое сразу, потом
    // досталось бы таблице — номер лёг бы поверх последней строки.
    footer: (context) => pw.Container(
      alignment: pw.Alignment.centerRight,
      margin: const pw.EdgeInsets.only(top: 6),
      child: pw.Text(
        context.pagesCount == 1
            ? ' '
            : 'Стр. ${context.pageNumber} из ${context.pagesCount}',
        style: note,
      ),
    ),
    build: body,
  );
}

/// Байты логотипа, если это PNG или JPEG, который PDF сможет нарисовать;
/// иначе `null`.
///
/// Не просто base64: строка, которая декодируется, но картинкой не
/// является (вписана руками, обрезана), уронила бы вёрстку ВСЕГО бланка —
/// и чек не напечатался бы из-за логотипа. Сначала подпись формата в
/// первых байтах (логотип — только PNG или JPEG), затем полная
/// расшифровка ([printableImage]); что не прошло — печатается без логотипа.
Uint8List? pdfLogoBytes(String? base64) {
  final bytes = decodeFacsimile(base64);
  if (bytes == null || bytes.length < 4) return null;
  final png =
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;
  final jpeg = bytes[0] == 0xFF && bytes[1] == 0xD8;
  if (!png && !jpeg) return null;
  return printableImage(base64);
}

/// Подвал бланка с номером лицензии — печатается, только если он заведён.
/// Возвращает `null`, когда печатать нечего (вызывающий просто не добавляет).
pw.Widget? pdfLicenseFooter(PdfBrand brand) {
  final lic = brand.licenseNo;
  if (lic == null || lic.isEmpty) return null;
  return pw.Text(
    'Лицензия на медицинскую деятельность № $lic',
    style: pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(kPdfSub)),
  );
}
