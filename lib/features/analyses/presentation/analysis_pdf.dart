import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../../core/pdf/pdf_signature.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Печать / экспорт бланка результата анализа (задача 8).
///
/// Строит одностраничный PDF на кириллическом шрифте (fonts/GolosText.ttf,
/// см. pubspec) и открывает системный диалог печати/сохранения через
/// [Printing.layoutPdf] (превью + печать + сохранение в файл, в т.ч. в вебе).
///
/// Содержание бланка собирает чистая функция [analysisPdfContent], вёрстку —
/// [buildAnalysisPdf]. Раньше всё было в одной функции печати, и проверить,
/// ЧТО попадает на бумагу (например, что черновая норма с бумажного бланка
/// не печатается), можно было только глазами.

/// Водяной знак черновика — бланк по шаблону без утверждённой версии норм.
const String kAnalysisDraftWatermark =
    'ЧЕРНОВИК: единицы и нормы не утверждены';

/// Подпись внизу чернового бланка вместо номера и подписи специалиста.
const String kAnalysisDraftFooter =
    'Внутренний черновик лаборатории: без номера, не для выдачи пациенту. '
    'Нормы и отклонения не печатаются, пока версия норм не утверждена.';

/// Кэш загруженного шрифта — грузим TTF из ассетов один раз на сессию.
pw.Font? _cyrillicFont;

Future<pw.Font> _loadCyrillic() async {
  final cached = _cyrillicFont;
  if (cached != null) return cached;
  await loadPdfBoldFont();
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

/// Печатается ли запись ТОЛЬКО черновиком (L6 фазы 2).
///
/// Клиника с «Лабораторным процессом» и результат без утверждённой версии
/// норм шаблона — или запись, внесённая там же «без утверждённых норм»
/// (даже если модуль потом выключили). Номерной бланк пациенту с единицами,
/// переписанными с бумаги, где они заведомо неверны (HUMA FIA), выдавать
/// нельзя: лаборатория выдаёт бумажный бланк, а этот — внутренняя печать.
bool analysisPrintsAsDraft(AnalysisRecord r, {required bool labWorkflow}) =>
    analysisNormsUnapproved(r, labWorkflow: labWorkflow);

/// Строка «подпись: значение» бланка.
class AnalysisPdfRow {
  const AnalysisPdfRow(this.label, this.value, {this.strong = false});

  final String label;
  final String value;
  final bool strong;
}

/// Строка таблицы показателей панели.
class AnalysisPdfPanelRow {
  const AnalysisPdfPanelRow({
    required this.name,
    required this.result,
    required this.norm,
    required this.flag,
    this.abnormal = false,
    this.critical = false,
  });

  final String name;
  final String result;
  final String norm;
  final String flag;
  final bool abnormal;
  final bool critical;
}

/// Что печатается на бланке одного результата — без вёрстки.
class AnalysisPdfContent {
  const AnalysisPdfContent({
    required this.draft,
    required this.patientRows,
    required this.analysisRows,
    required this.isPanel,
    this.panel = const <AnalysisPdfPanelRow>[],
    this.resultRows = const <AnalysisPdfRow>[],
    this.criticalNote,
    this.notes = const <String>[],
    this.documentNumber,
    required this.fileName,
  });

  /// Черновик: водяной знак, без номера, без норм и отклонений.
  final bool draft;
  final List<AnalysisPdfRow> patientRows;
  final List<AnalysisPdfRow> analysisRows;
  final bool isPanel;

  /// Таблица панели. В черновике колонок «Норма» и «Отклонение» нет вовсе.
  final List<AnalysisPdfPanelRow> panel;

  /// Строки одиночного результата: результат, норма, заключение.
  final List<AnalysisPdfRow> resultRows;
  final String? criticalNote;

  /// Пояснения под результатом (почему нет нормы или оценки).
  final List<String> notes;

  /// Номер бланка; у черновика `null` ВСЕГДА, даже если вызвавший его
  /// передал: номер нумерует выданные пациенту бланки, а черновик не выдаётся.
  final String? documentNumber;
  final String fileName;

  static const String title = 'Результат лабораторного исследования';

  /// Весь текст бланка — для проверки, что на бумагу не попало лишнего.
  List<String> get allText => <String>[
    title,
    if (draft) kAnalysisDraftWatermark,
    for (final r in [...patientRows, ...analysisRows, ...resultRows]) ...[
      r.label,
      r.value,
    ],
    if (isPanel) ...[
      'Показатель',
      'Результат',
      if (!draft) ...['Норма', 'Отклонение'],
      for (final p in panel) ...[
        p.name,
        p.result,
        if (!draft) ...[p.norm, p.flag],
      ],
    ],
    ?criticalNote,
    ...notes,
    if (draft) kAnalysisDraftFooter,
    if (!draft && documentNumber != null) 'Бланк № $documentNumber',
  ];
}

/// Собирает содержание бланка.
///
/// [labWorkflow] — у клиники СЕССИИ включён «Лабораторный процесс». Нормы и
/// флаги на бланке — только из снимка в самой записи (у панели — у каждого
/// значения, у одиночного — [AnalysisRecord.resultValue]), сделанного по
/// утверждённой версии норм. Черновые нормы справочника, и тем более
/// напечатанные на бумажном бланке (`paper_label`), на бланк не попадают.
/// Без модуля — как раньше: панель из снимка, одиночный по справочнику.
AnalysisPdfContent analysisPdfContent(
  AnalysisRecord record,
  AnalysisType? type, {
  required bool labWorkflow,
  String? documentNumber,
}) {
  final draft = analysisPrintsAsDraft(record, labWorkflow: labWorkflow);
  final patientRows = <AnalysisPdfRow>[
    AnalysisPdfRow('Пациент (ФИО):', record.fullName),
    AnalysisPdfRow('Год рождения:', record.birthYear.toString()),
    if ((record.phone ?? '').trim().isNotEmpty)
      AnalysisPdfRow('Телефон:', record.phone!.trim()),
  ];
  final analysisRows = <AnalysisPdfRow>[
    AnalysisPdfRow('Вид анализа:', record.analysisType),
    AnalysisPdfRow('Дата анализа:', _dmy(record.date)),
  ];
  final safeName = record.fullName.trim().replaceAll(RegExp(r'\s+'), '_');
  final fileName = [
    if (draft) 'ЧЕРНОВИК',
    'Анализ_${record.analysisType}_$safeName',
  ].join('_');

  if (record.isPanel) {
    return AnalysisPdfContent(
      draft: draft,
      patientRows: patientRows,
      analysisRows: analysisRows,
      isPanel: true,
      panel: [
        for (final v in record.results)
          AnalysisPdfPanelRow(
            name: v.name,
            result: v.display,
            // В черновике нормы и флага нет по построению (их не пишет ввод),
            // но и колонку не печатаем: пустая колонка «Норма» на бланке
            // читается как «нормы нет у этого показателя».
            norm: draft ? '' : (v.refLabel ?? '—'),
            flag: draft
                ? ''
                : (v.flagLabel.isNotEmpty ? v.flagLabel : (v.flagNote ?? '—')),
            abnormal: !draft && v.isAbnormal,
            critical: !draft && v.isCritical,
          ),
      ],
      criticalNote: !draft && record.hasCritical
          ? 'Обнаружены критические значения — требуется срочная '
                'консультация врача.'
          : null,
      notes: [
        if (draft)
          'Референсные значения не утверждены: нормы и отклонения не '
              'печатаются, единицы — черновые.',
      ],
      documentNumber: draft ? null : documentNumber,
      fileName: fileName,
    );
  }

  final view = singleResultView(record, type, labWorkflow: labWorkflow);
  final hasResult = (record.result ?? '').trim().isNotEmpty;
  return AnalysisPdfContent(
    draft: draft,
    patientRows: patientRows,
    analysisRows: analysisRows,
    isPanel: false,
    resultRows: [
      AnalysisPdfRow(
        'Результат:',
        hasResult ? view.text : 'ожидается',
        strong: hasResult,
      ),
      if (!draft && view.reference.isNotEmpty)
        AnalysisPdfRow('Референс (норма):', view.reference),
      if (!draft && view.flag.isNotEmpty)
        AnalysisPdfRow('Заключение:', view.flag, strong: true),
    ],
    notes: [
      if (draft)
        'Референсные значения не утверждены: нормы и отклонения не '
            'печатаются, единицы — черновые.'
      else if (hasResult && view.flag.isEmpty && view.note != null)
        'Оценка нормы: ${view.note}',
    ],
    documentNumber: draft ? null : documentNumber,
    fileName: fileName,
  );
}

/// Вёрстка бланка по готовому содержанию [c].
Future<Uint8List> buildAnalysisPdf(
  AnalysisPdfContent c, {
  required PdfBrand brand,
  required pw.Font font,
  String? specialistName,
  String? specialistPosition,
  String? signaturePng,
  required String printedDateLabel,
}) async {
  final doc = pw.Document();
  final theme = pdfThemeWith(font);

  pw.Widget page(pw.Context context) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      // Шапка клиники (реквизиты активного арендатора, не хардкод).
      pdfBrandHeader(brand),
      pw.SizedBox(height: 14),
      pw.Center(
        child: pw.Text(
          AnalysisPdfContent.title,
          style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
        ),
      ),
      if (c.draft) ...[
        pw.SizedBox(height: 6),
        // Знак ещё и строкой под заголовком: диагональная надпись бледная и
        // на ксерокопии пропадает, а строка останется.
        pw.Center(
          child: pw.Text(
            kAnalysisDraftWatermark,
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromInt(0xFFC0392B),
            ),
          ),
        ),
      ],
      pw.SizedBox(height: 18),

      // Данные пациента.
      for (final r in c.patientRows) _row(r.label, r.value, strong: r.strong),
      pw.SizedBox(height: 10),

      // Данные анализа.
      for (final r in c.analysisRows) _row(r.label, r.value, strong: r.strong),

      // ПАНЕЛЬ печатается таблицей: показатель · результат · норма ·
      // отклонение. Референс и флаг берутся из СНИМКА, сохранённого при
      // выпуске, а не пересчитываются от текущего справочника — бланк
      // обязан оставаться таким же, каким его выдали пациенту.
      if (c.isPanel) ...[
        pw.SizedBox(height: 6),
        _panelTable(c.panel, withNorms: !c.draft),
        if (c.criticalNote != null) ...[
          pw.SizedBox(height: 8),
          pw.Text(
            c.criticalNote!,
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromInt(0xFFC0392B),
            ),
          ),
        ],
      ] else
        for (final r in c.resultRows) _row(r.label, r.value, strong: r.strong),
      for (final n in c.notes) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          n,
          style: pw.TextStyle(
            fontSize: 10,
            color: PdfColor.fromInt(0xFF5C6F6A),
          ),
        ),
      ],

      pw.Spacer(),
      if (c.draft)
        // Ни номера, ни подписи, ни QR: подписанный «черновик» с номером
        // выглядел бы выданным документом.
        pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Divider(color: PdfColor.fromInt(0xFFE4EAE7)),
            pw.Text(
              kAnalysisDraftFooter,
              style: pw.TextStyle(
                fontSize: 9,
                color: PdfColor.fromInt(0xFFC0392B),
              ),
            ),
            pw.Text(
              'Дата печати: $printedDateLabel',
              style: pw.TextStyle(
                fontSize: 9,
                color: PdfColor.fromInt(0xFF5C6F6A),
              ),
            ),
          ],
        )
      else
        pdfSignatureBlock(
          brand: brand,
          specialistName: specialistName,
          specialistPosition: specialistPosition,
          signaturePng: signaturePng,
          documentNumber: c.documentNumber,
          printedDateLabel: printedDateLabel,
        ),
    ],
  );

  doc.addPage(
    c.draft
        ? pw.Page(
            pageTheme: pw.PageTheme(
              pageFormat: PdfPageFormat.a4,
              theme: theme,
              // ПОД текстом: знак поверх таблицы закрыл бы значения.
              buildBackground: (context) => pw.Watermark.text(
                kAnalysisDraftWatermark,
                style: pw.TextStyle(
                  color: PdfColor.fromInt(0xFFF6D5D1),
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
            build: page,
          )
        : pw.Page(pageFormat: PdfPageFormat.a4, theme: theme, build: page),
  );
  return doc.save();
}

/// Печатает / экспортирует бланк одного результата. [type] — привязанный вид
/// анализа из справочника (для единицы, референса и заключения одиночного
/// результата клиники без «Лабораторного процесса»); может быть `null` для
/// «свободного»/легаси-типа — тогда единица/референс/заключение опускаются.
///
/// [labWorkflow] — у клиники включён «Лабораторный процесс» (см.
/// [analysisPdfContent], [analysisPrintsAsDraft]). Черновику номер не нужен:
/// вызывающий его и не берёт, а переданный — не печатается.
Future<void> printAnalysisRecord(
  AnalysisRecord record,
  AnalysisType? type, {
  required PdfBrand brand,
  required bool labWorkflow,
  String? documentNumber,
  String? specialistName,
  String? specialistPosition,
  String? signaturePng,
}) async {
  final content = analysisPdfContent(
    record,
    type,
    labWorkflow: labWorkflow,
    documentNumber: documentNumber,
  );
  final bytes = await buildAnalysisPdf(
    content,
    brand: brand,
    font: await _loadCyrillic(),
    specialistName: specialistName,
    specialistPosition: specialistPosition,
    signaturePng: signaturePng,
    printedDateLabel: _dmy(_todayIso()),
  );
  await Printing.layoutPdf(
    onLayout: (format) async => bytes,
    name: content.fileName,
  );
}

/// Таблица показателей панели.
///
/// Отклонения выделяются: обычное — жирным, критическое — красным, чтобы
/// врач видел их на бумаге так же быстро, как на экране. [withNorms] `false`
/// — черновик: колонок «Норма» и «Отклонение» нет.
pw.Widget _panelTable(
  List<AnalysisPdfPanelRow> rows, {
  required bool withNorms,
}) {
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
      if (withNorms) ...{
        2: const pw.FlexColumnWidth(2),
        3: const pw.FlexColumnWidth(2),
      },
    },
    children: [
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFEAF4F2)),
        children: [
          cell('Показатель', bold: true),
          cell('Результат', bold: true),
          if (withNorms) ...[
            cell('Норма', bold: true),
            cell('Отклонение', bold: true),
          ],
        ],
      ),
      for (final v in rows)
        pw.TableRow(
          children: [
            cell(v.name),
            cell(v.result, bold: v.abnormal, color: v.critical ? red : null),
            if (withNorms) ...[
              cell(v.norm, color: sub),
              cell(
                v.flag,
                bold: v.abnormal,
                color: v.critical ? red : (v.abnormal ? null : sub),
              ),
            ],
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
