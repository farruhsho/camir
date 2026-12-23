import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../domain/lab_revision.dart' show SupersededChains;
import '../domain/result_status.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Печать / экспорт ЖУРНАЛА анализов за период (в дополнение к бланку одного
/// результата из [analysis_pdf.dart]).
///
/// Строит табличный PDF на кириллическом шрифте (fonts/GolosText.ttf, см.
/// pubspec) и открывает системный диалог печати/сохранения через
/// [Printing.layoutPdf] (превью + печать + сохранение в файл, в т.ч. в вебе).
/// Используется [pw.MultiPage], поэтому длинный список автоматически разбивается
/// на страницы; шапка с итогом — на первой странице, подпись — в конце.

/// Бренд-цвета (совпадают с бланком одного результата).
const _teal = 0xFF0B7468;
const _tealBg = 0xFFEAF5F3;
const _sub = 0xFF5C6F6A;
const _muted = 0xFF8C9C97;
const _line = 0xFFE4EAE7;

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

String _todayIso() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// Печатает / экспортирует журнал анализов за период.
///
/// [records] — уже отфильтрованные и отсортированные записи (свежие сверху);
/// [types] — справочник видов анализов для разрешения единицы и оценки нормы
/// (может быть пустым — тогда единица/флаг опускаются); [periodLabel] —
/// человекочитаемая подпись периода (например «за 19.07.2026» или
/// «за период 12.07.2026 – 19.07.2026»). [labWorkflow] — у клиники включён
/// «Лабораторный процесс»: флаг одиночного результата берётся только из
/// снимка утверждённой нормы в записи (см. [journalResultCell]).
Future<void> printAnalysesJournal({
  required List<AnalysisRecord> records,
  required List<AnalysisType> types,
  required String periodLabel,
  required PdfBrand brand,
  required bool labWorkflow,
}) async {
  final font = await _loadCyrillic();
  final doc = pw.Document();
  final theme = pdfThemeWith(font);

  const headers = <String>['Дата', 'ФИО', 'Г.р.', 'Вид анализа', 'Результат'];
  // Чем кончается ряд редакций заменённых (ревью D3): «ЗАМЕНЁН» ряда «не
  // этого пациента» — с этой припиской.
  final chains = SupersededChains.of(records);
  final data = <List<String>>[];
  for (final r in records) {
    data.add(<String>[
      _dmy(r.date),
      r.fullName,
      r.birthYear.toString(),
      r.analysisType,
      journalResultCell(
        r,
        findAnalysisTypeFor(types, r),
        labWorkflow: labWorkflow,
        chains: chains,
      ),
    ]);
  }

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      header: (context) => pdfLabPageHeader(brand, context),
      footer: (context) => pw.Container(
        alignment: pw.Alignment.centerRight,
        margin: const pw.EdgeInsets.only(top: 8),
        child: pw.Text(
          'Стр. ${context.pageNumber} из ${context.pagesCount}',
          style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(_muted)),
        ),
      ),
      build: (context) => [
        _header(brand, periodLabel, records.length),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          headers: headers,
          data: data,
          border: pw.TableBorder.all(color: PdfColor.fromInt(_line), width: .5),
          headerStyle: pw.TextStyle(
            fontSize: 10.5,
            fontWeight: pw.FontWeight.bold,
            color: PdfColor.fromInt(_teal),
          ),
          headerDecoration: pw.BoxDecoration(color: PdfColor.fromInt(_tealBg)),
          cellStyle: const pw.TextStyle(fontSize: 10),
          cellPadding: const pw.EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 5,
          ),
          headerAlignment: pw.Alignment.centerLeft,
          cellAlignment: pw.Alignment.centerLeft,
          cellAlignments: const {
            0: pw.Alignment.centerLeft,
            2: pw.Alignment.center,
          },
          columnWidths: const {
            0: pw.FlexColumnWidth(1.5),
            1: pw.FlexColumnWidth(3),
            2: pw.FlexColumnWidth(1),
            3: pw.FlexColumnWidth(2.6),
            4: pw.FlexColumnWidth(2.6),
          },
        ),
        pw.SizedBox(height: 28),
        _signature(),
      ],
    ),
  );

  await Printing.layoutPdf(
    onLayout: (format) async => doc.save(),
    name: 'Журнал_анализов_${_todayIso()}',
  );
}

/// Пометка записи, выбывшей из учёта, для журнала и выгрузки: погашена (с
/// причиной) или заменена редакцией (фаза 4). `null` — запись действующая.
///
/// Заменённая — как погашенная: журнал уходит из системы, и исправленное
/// значение не должно читаться рядом с исправлением как второе
/// действующее. Значение заменённой в ячейку не идёт (как у погашенной);
/// выгрузка в Excel, где значение стоит рядом с пометкой, собирает его из
/// [AnalysisRecord.withoutRetirementMarks].
///
/// Погашенная как «результат не этого пациента» (D3) несёт категорию:
/// выгрузка уходит из системы, и врач, читающий её без экрана, должен
/// видеть, что значение принадлежит другому пациенту, а не просто
/// «ошибочно». У записей без категории (все записи «Цадмир») — прежняя
/// строка байт в байт.
///
/// Заменённая, чей ряд редакций кончается гашением «результат не этого
/// пациента», — с припиской об этом ([chains], ревью D3): иначе прежнее
/// значение под «ЗАМЕНЁН» читалось бы как значение этого пациента,
/// исправленное позже. [chains] не передан — пометка прежняя.
String? journalRetiredMark(
  AnalysisRecord r, {
  SupersededChains chains = SupersededChains.none,
}) {
  if (r.voided) {
    final kind = r.wrongPatientVoid ? ' ($kWrongPatientShort)' : '';
    return 'ПОГАШЕНО$kind${r.voidReason != null ? ': ${r.voidReason}' : ''}';
  }
  if (r.isSuperseded) {
    return 'ЗАМЕНЁН РЕДАКЦИЕЙ ${r.replacedByRevisionNo}${chains.note(r)}';
  }
  return null;
}

/// Ячейка «Результат» журнала (PDF и выгрузка Excel — одна функция).
///
/// У панели результат — в показателях, строки `result` у неё нет: без этой
/// ветки выполненный ОАК печатался в журнал как «ожидается». Погашенная и
/// заменённая редакцией запись помечаются словами ([journalRetiredMark]):
/// журнал уходит из системы, и недействительный результат не должен
/// выглядеть действующим. Запись без утверждённых норм (клиника с
/// «Лабораторным процессом») несёт пометку об этом: журнал читают без
/// экрана, и отсутствие флага не должно читаться как «норма». Редакция
/// (исправление) названа номером: рядом в журнале может стоять заменённая.
String journalResultCell(
  AnalysisRecord r,
  AnalysisType? type, {
  required bool labWorkflow,
  SupersededChains chains = SupersededChains.none,
}) {
  final retired = journalRetiredMark(r, chains: chains);
  if (retired != null) return retired;
  // Без утверждённых норм — без флагов (даже записанных) и с пометкой:
  // одно правило с печатью (analysisNormsUnapproved).
  final unapproved = analysisNormsUnapproved(r, labWorkflow: labWorkflow);
  final shown = withoutUnapprovedNorms(r, labWorkflow: labWorkflow);
  final panel = shown.isPanel ? shown.panelLine : null;
  final String text;
  if (panel != null) {
    text = panel;
  } else if (r.hasResult) {
    final view = singleResultView(r, type, labWorkflow: labWorkflow);
    // Нет заключения по причине («оценка невозможна: пол не указан») —
    // причина едет в журнал вместе со значением, как у показателя панели
    // (panelLine). Пометку «не утверждены» добавляет строка ниже — второй
    // раз её не пишем.
    final note = view.note?.trim() ?? '';
    text = view.flag.isNotEmpty
        ? '${view.text} (${view.flag})'
        : (note.isNotEmpty && !unapproved ? '${view.text} ($note)' : view.text);
  } else {
    text = 'ожидается';
  }
  final withNorms = unapproved && r.hasResult
      ? '$text — $kNormsNotApprovedText'
      : text;
  // Статус результата (фаза 3): журнал уходит из системы, и черновик или
  // непроверенный результат в нём не должен выглядеть выданным. Только у
  // записей со статусом — строки «Цадмир» и записей до модуля прежние.
  final withStatus = r.statusTracked && !r.isApproved
      ? '$withNorms — НЕ УТВЕРЖДЁН (${resultStatusLabel(r)})'
      : withNorms;
  return r.isRevision ? '$withStatus — РЕДАКЦИЯ ${r.revisionNo}' : withStatus;
}

/// Шапка журнала: клиника, заголовок, период и итоговое количество.
pw.Widget _header(PdfBrand brand, String periodLabel, int total) {
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      ...pdfLabBodyHeader(brand),
      pw.SizedBox(height: 10),
      pw.Center(
        child: pw.Text(
          'Журнал анализов',
          style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'Период: $periodLabel',
            style: pw.TextStyle(fontSize: 11, color: PdfColor.fromInt(_sub)),
          ),
          pw.Text(
            'Всего записей: $total',
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromInt(_sub),
            ),
          ),
        ],
      ),
    ],
  );
}

/// Подпись специалиста + дата печати (в конце журнала).
pw.Widget _signature() {
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Divider(color: PdfColor.fromInt(_line)),
      pw.SizedBox(height: 8),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'Подпись специалиста: ____________________',
            style: const pw.TextStyle(fontSize: 11),
          ),
          pw.Text(
            'Дата печати: ${_dmy(_todayIso())}',
            style: pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(_muted)),
          ),
        ],
      ),
    ],
  );
}
