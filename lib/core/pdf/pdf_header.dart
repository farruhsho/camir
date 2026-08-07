import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'pdf_brand.dart';

/// Фирменные цвета печатных бланков (совпадают с темой «Clinic OS»).
const int kPdfTeal = 0xFF0B7468;
const int kPdfSub = 0xFF5C6F6A;

/// Шапка печатного бланка: название клиники, специальность, контакты и
/// разделитель. Одна на все шесть PDF-модулей — раньше каждый рисовал свою с
/// захардкоженным названием «Медицинский центр «Цадмир»» и подписью
/// «Гематологический центр» (см. [PdfBrand]).
///
/// Отступ ПОСЛЕ шапки каждый бланк задаёт сам — вёрстка у них немного разная.
pw.Widget pdfBrandHeader(PdfBrand brand) {
  final contacts = brand.contactLine;
  return pw.Column(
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
      if (contacts.isNotEmpty) ...[
        pw.SizedBox(height: 2),
        pw.Text(
          contacts,
          style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(kPdfSub)),
        ),
      ],
      pw.SizedBox(height: 4),
      pw.Divider(thickness: 1, color: PdfColor.fromInt(kPdfTeal)),
    ],
  );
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
