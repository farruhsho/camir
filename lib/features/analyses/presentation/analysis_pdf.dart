import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../../core/pdf/pdf_signature.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_value.dart';
import '../domain/analysis_result_view.dart';

/// Печать / экспорт бланка результата анализа (задача 8).
///
/// Строит одностраничный PDF на кириллическом шрифте (fonts/GolosText.ttf,
/// см. pubspec) и открывает системный диалог печати/сохранения через
/// [Printing.layoutPdf] (превью + печать + сохранение в файл, в т.ч. в вебе).

/// Кэш загруженного шрифта — грузим TTF из ассетов один раз на сессию.
pw.Font? _cyrillicFont;

Future<pw.Font> _loadCyrillic() async {
  final cached = _cyrillicFont;
  if (cached != null) return cached;
  final data = await rootBundle.load('fonts/GolosText.ttf');
  final font = pw.Font.ttf(data);
  _cyrillicFont = font;
  return font;
}

/// ISO `YYYY-MM-DD…` → `ДД.ММ.ГГГГ`; иначе как есть.
String _dmy(String raw) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
  return m == null ? raw : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// Печатает / экспортирует бланк одного результата. [type] — привязанный вид
/// анализа из справочника (для единицы, референса и заключения); может быть
/// `null` для «свободного»/легаси-типа — тогда единица/референс/заключение
/// опускаются.
Future<void> printAnalysisRecord(
  AnalysisRecord record,
  AnalysisType? type, {
  required PdfBrand brand,
  String? documentNumber,
  String? specialistName,
  String? specialistPosition,
  String? signaturePng,
}) async {
  final font = await _loadCyrillic();
  final doc = pw.Document();
  final theme = pw.ThemeData.withFont(base: font, bold: font, italic: font);

  final resultText = resultWithUnit(record.result, type);
  final reference = referenceRange(type);
  final flag = resultFlag(record.result, type);
  final hasResult = (record.result ?? '').trim().isNotEmpty;

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      build: (context) {
        return pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            // Шапка клиники (реквизиты активного арендатора, не хардкод).
            pdfBrandHeader(brand),
            pw.SizedBox(height: 14),
            pw.Center(
              child: pw.Text(
                'Результат лабораторного исследования',
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
            pw.SizedBox(height: 18),

            // Данные пациента.
            _row('Пациент (ФИО):', record.fullName),
            _row('Год рождения:', record.birthYear.toString()),
            if ((record.phone ?? '').trim().isNotEmpty)
              _row('Телефон:', record.phone!.trim()),
            pw.SizedBox(height: 10),

            // Данные анализа.
            _row('Вид анализа:', record.analysisType),
            _row('Дата анализа:', _dmy(record.date)),

            // ПАНЕЛЬ печатается таблицей: показатель · результат · норма ·
            // отклонение. Референс и флаг берутся из СНИМКА, сохранённого при
            // выпуске, а не пересчитываются от текущего справочника — бланк
            // обязан оставаться таким же, каким его выдали пациенту.
            if (record.isPanel) ...[
              pw.SizedBox(height: 6),
              _panelTable(record.results),
              if (record.hasCritical) ...[
                pw.SizedBox(height: 8),
                pw.Text(
                  'Обнаружены критические значения — требуется срочная '
                  'консультация врача.',
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColor.fromInt(0xFFC0392B),
                  ),
                ),
              ],
            ] else ...[
              _row(
                'Результат:',
                hasResult ? resultText : 'ожидается',
                strong: hasResult,
              ),
              if (reference.isNotEmpty) _row('Референс (норма):', reference),
              if (flag.isNotEmpty) _row('Заключение:', flag, strong: true),
            ],

            pw.Spacer(),
            pdfSignatureBlock(
              brand: brand,
              specialistName: specialistName,
              specialistPosition: specialistPosition,
              signaturePng: signaturePng,
              documentNumber: documentNumber,
              printedDateLabel: _dmy(_todayIso()),
            ),
          ],
        );
      },
    ),
  );

  final safeName = record.fullName.trim().replaceAll(RegExp(r'\s+'), '_');
  await Printing.layoutPdf(
    onLayout: (format) async => doc.save(),
    name: 'Анализ_${record.analysisType}_$safeName',
  );
}

/// Таблица показателей панели.
///
/// Отклонения выделяются: обычное — жирным, критическое — красным, чтобы
/// врач видел их на бумаге так же быстро, как на экране.
pw.Widget _panelTable(List<AnalysisValue> values) {
  const sub = PdfColor.fromInt(0xFF5C6F6A);
  const line = PdfColor.fromInt(0xFFD8E2DF);
  const red = PdfColor.fromInt(0xFFC0392B);

  pw.Widget cell(
    String text, {
    bool bold = false,
    PdfColor? color,
    pw.TextAlign align = pw.TextAlign.left,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 4, horizontal: 6),
    child: pw.Text(
      text,
      textAlign: align,
      style: pw.TextStyle(
        fontSize: 10,
        color: color,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    ),
  );

  return pw.Table(
    border: pw.TableBorder.all(color: line, width: 0.5),
    columnWidths: <int, pw.TableColumnWidth>{
      0: const pw.FlexColumnWidth(4),
      1: const pw.FlexColumnWidth(2),
      2: const pw.FlexColumnWidth(2),
      3: const pw.FlexColumnWidth(2),
    },
    children: [
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFEAF4F2)),
        children: [
          cell('Показатель', bold: true),
          cell('Результат', bold: true),
          cell('Норма', bold: true),
          cell('Отклонение', bold: true),
        ],
      ),
      for (final v in values)
        pw.TableRow(
          children: [
            cell(v.name),
            cell(
              v.display,
              bold: v.isAbnormal,
              color: v.isCritical ? red : null,
            ),
            cell(v.refLabel ?? '—', color: sub),
            cell(
              v.flagLabel.isEmpty ? '—' : v.flagLabel,
              bold: v.isAbnormal,
              color: v.isCritical ? red : (v.isAbnormal ? null : sub),
            ),
          ],
        ),
    ],
  );
}

pw.Widget _row(String label, String value, {bool strong = false}) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 4),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.SizedBox(
          width: 150,
          child: pw.Text(
            label,
            style: pw.TextStyle(
              fontSize: 12,
              color: PdfColor.fromInt(0xFF5C6F6A),
            ),
          ),
        ),
        pw.Expanded(
          child: pw.Text(
            value,
            style: pw.TextStyle(
              fontSize: 12,
              fontWeight: strong ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        ),
      ],
    ),
  );
}

String _todayIso() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
