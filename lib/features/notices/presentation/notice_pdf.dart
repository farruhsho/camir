import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../domain/emergency_notice.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Печать бланка ф. 058/у — экстренного извещения.
///
/// ⚠️ БЛАНК ТРЕБУЕТ СВЕРКИ. Порядок и состав граф взяты из стандартной формы
/// 058/у, действующей в странах СНГ. Точный действующий бланк Кыргызской
/// Республики должен подтвердить юрист клиники: если он отличается, править
/// нужно ЗДЕСЬ — доменная модель от вёрстки бланка не зависит.
///
/// Незаполненные графы печатаются ПУСТЫМИ со строкой для руки, а не
/// пропускаются: бланк сдают в бумажном виде, и недостающее дописывают ручкой.
/// Схлопнуть пустую графу значило бы отдать бланк, в котором нечего дописать.
Future<void> printEmergencyNotice(
  EmergencyNotice n, {
  required PdfBrand brand,
}) async {
  await loadPdfBoldFont();
  final data = await rootBundle.load('fonts/GolosText.ttf');
  final font = pw.Font.ttf(data);
  final doc = pw.Document();

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      theme: pdfThemeWith(font),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Text(
            brand.title,
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
          ),
          if (brand.address != null)
            pw.Text(brand.address!, style: const pw.TextStyle(fontSize: 8)),
          pw.SizedBox(height: 4),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              'Форма № 058/у',
              style: const pw.TextStyle(fontSize: 8),
            ),
          ),
          pw.SizedBox(height: 10),
          pw.Center(
            child: pw.Text(
              'ЭКСТРЕННОЕ ИЗВЕЩЕНИЕ',
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.Center(
            child: pw.Text(
              'об инфекционном заболевании, пищевом, остром профессиональном '
              'отравлении, необычной реакции на прививку',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 8),
            ),
          ),
          pw.SizedBox(height: 14),
          _row('1. Диагноз', '${n.diagnosis} (${n.icdCode})'),
          _row('2. Фамилия, имя, отчество', n.patientName),
          _row('3. Пол', _sexLabel(n.sex)),
          _row(
            '4. Возраст (год рождения)',
            n.birthYear == null ? '' : '${n.birthYear}',
          ),
          _row('5. Адрес', n.address ?? ''),
          _row('6. Место работы, учёбы', n.workplace ?? ''),
          _row('7. Дата заболевания', _dmy(n.illnessOnsetIso)),
          _row('8. Дата первичного обращения', _dmy(n.firstVisitIso)),
          _row('9. Дата установления диагноза', _dmyTime(n.detectedAt)),
          _row('10. Место госпитализации', ''),
          _row(
            '11. Проведённые первичные противоэпидемические мероприятия',
            n.measures ?? '',
            tall: true,
          ),
          _row(
            '12. Дата и час первичной сигнализации',
            n.sentAt == null ? '' : _dmyTime(n.sentAt!),
          ),
          _row('13. Куда сообщено', n.sentToName ?? ''),
          _row('14. Регистрационный номер', n.registrationNo ?? ''),
          pw.SizedBox(height: 18),
          pw.Row(
            children: [
              pw.Expanded(
                child: pw.Text(
                  'Подпись пославшего извещение: '
                  '${n.doctorName ?? '________________'}',
                  style: const pw.TextStyle(fontSize: 9),
                ),
              ),
              pw.Text(
                '_________________',
                style: const pw.TextStyle(fontSize: 9),
              ),
            ],
          ),
          pw.SizedBox(height: 10),
          // Срок печатаем на бланке: он и есть суть этой формы, и человек,
          // держащий лист в руках, должен видеть, до какого часа его сдать.
          pw.Text(
            'Срок подачи: до ${_dmyTime(n.dueAt)} '
            '(12 часов с момента установления диагноза)',
            style: pw.TextStyle(
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
              color: n.sentLate ? PdfColors.red900 : PdfColors.grey700,
            ),
          ),
        ],
      ),
    ),
  );

  await Printing.layoutPdf(
    onLayout: (_) => doc.save(),
    name: 'Извещение_058у_${n.patientName}',
  );
}

/// Строка бланка: подпись графы и место под значение.
///
/// Значение подчёркивается всегда, даже когда пусто — бланк дозаполняют ручкой.
pw.Widget _row(String label, String value, {bool tall = false}) => pw.Padding(
  padding: const pw.EdgeInsets.only(bottom: 8),
  child: pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Text(label, style: const pw.TextStyle(fontSize: 8.5)),
      pw.Container(
        height: tall ? 30 : 15,
        alignment: pw.Alignment.bottomLeft,
        decoration: const pw.BoxDecoration(
          border: pw.Border(bottom: pw.BorderSide(width: 0.7)),
        ),
        child: pw.Text(value, style: const pw.TextStyle(fontSize: 10)),
      ),
    ],
  ),
);

String _sexLabel(String? sex) => switch (sex) {
  'male' => 'мужской',
  'female' => 'женский',
  _ => '',
};

String _dmy(String? iso) {
  if (iso == null) return '';
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

String _dmyTime(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.${d.year} '
    '${d.hour.toString().padLeft(2, '0')}:'
    '${d.minute.toString().padLeft(2, '0')}';
