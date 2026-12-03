import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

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
