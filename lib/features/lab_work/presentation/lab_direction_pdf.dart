import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_fonts.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../orders/domain/lab_order.dart';
import '../../orders/presentation/specimen_label_pdf.dart'
    show SpecimenLabelStyle;
import '../domain/lab_queue.dart';

/// «Направление в лабораторию» — лист, который едет вместе с пробирками
/// (фаза 3 «Ибн Сина», PLAN «Фаза 3»: «печатаются направление и этикетки с
/// номером исследования»).
///
/// ЧТО НА НЁМ. Пациент (ФИО, номер карты), день посещения и список анализов
/// посещения с номером исследования у каждого и тем, кто и когда взял
/// материал. Результатов, норм и диагноза здесь нет и быть не должно: это
/// не бланк результата, а сопроводительный лист — он лежит у штатива.
///
/// Анализ без номера (материал ещё не взят или назначение отменено)
/// печатается со словами, а не пустой клеткой: пустая клетка читалась бы как
/// «номер забыли вписать от руки».

/// Строка направления: анализ, номер исследования, статус.
class LabDirectionRow {
  const LabDirectionRow({
    required this.analysis,
    required this.studyNo,
    required this.status,
  });

  final String analysis;
  final String studyNo;
  final String status;
}

/// Строки направления по назначениям группы [g] (отменённые — в конце, со
/// статусом «Отменено»; по ним материал не берут).
List<LabDirectionRow> labDirectionRows(
  LabVisitGroup g,
  SpecimenLabelStyle style,
) {
  final live = g.orders.where((o) => o.status != kOrderCancelled);
  final cancelled = g.orders.where((o) => o.status == kOrderCancelled);
  return <LabDirectionRow>[
    for (final o in [...live, ...cancelled])
      LabDirectionRow(
        analysis: o.analysisTypeName,
        studyNo: studyNoLabel(o, style),
        status: o.status == kOrderCancelled
            ? 'Отменено${o.cancelReason == null ? '' : ': ${o.cancelReason}'}'
            : o.statusLabel,
      ),
  ];
}

/// Что печатать в направлении посещения: группа [g] из вкладки и, если
/// удалось прочитать, ВСЕ назначения этого посещения [all].
///
/// ЗАЧЕМ. Вкладка «Материал взят» отдаёт только взятые назначения, и
/// направление молча теряло ещё не взятые и отменённые: из пяти анализов
/// посещения на листе было три, и лист об этом не говорил (найдено
/// проверкой интеграции фазы 3). Теперь печатаются все назначения
/// посещения; если их прочитать не удалось ([all] `null`) — те, что есть, и
/// [LabDirectionContent.note] словами о том, что лист неполный.
class LabDirectionContent {
  const LabDirectionContent(this.group, this.note);
  final LabVisitGroup group;
  final String? note;
}

/// С какого рабочего места печатается направление: от этого зависит, что
/// честно сказать о группе, когда прочие назначения не прочитаны.
enum LabDirectionSource {
  /// «Лаборатория → Взятие»: группа — анализы со взятым материалом.
  collection,

  /// Регистратура: группа — назначения посещения из сегодняшнего потока
  /// Регистратуры (материал по ним обычно ещё не взят).
  reception,
}

LabDirectionContent labDirectionContent(
  LabVisitGroup g,
  List<LabOrder>? all, {
  LabDirectionSource source = LabDirectionSource.collection,
}) {
  if (g.visitId == null) return LabDirectionContent(g, null);
  if (all == null) {
    final n = g.orders.length;
    final what = switch (source) {
      LabDirectionSource.collection =>
        'Здесь — только анализы со взятым материалом ($n).',
      LabDirectionSource.reception =>
        'Здесь — только назначения, известные Регистратуре ($n).',
    };
    return LabDirectionContent(
      g,
      'Направление неполное: прочие назначения этого посещения не прочитаны. '
      '$what',
    );
  }
  final mine = <LabOrder>[
    for (final o in all)
      if (o.visitId == g.visitId) o,
  ];
  // Порядок вкладки сохраняется для известных, остальные — следом.
  final known = {for (final o in g.orders) o.id};
  final ordered = <LabOrder>[
    ...g.orders,
    for (final o in mine)
      if (!known.contains(o.id)) o,
  ];
  return LabDirectionContent(
    LabVisitGroup(
      key: g.key,
      visitId: g.visitId,
      patientId: g.patientId,
      patientName: g.patientName,
      mrn: g.mrn,
      day: g.day,
      orders: ordered,
    ),
    null,
  );
}

/// Кто брал материал по группе: ФИО из назначений (без повторов); пусто —
/// «не отмечено», а не пустая строка.
String labDirectionCollectors(LabVisitGroup g) {
  final names = <String>{
    for (final o in g.orders)
      if (o.collectedByName != null) o.collectedByName!,
  };
  return names.isEmpty ? 'не отмечено' : names.join(', ');
}

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// PDF направления.
Future<Uint8List> buildLabDirectionPdf({
  required PdfBrand brand,
  required LabVisitGroup group,
  required SpecimenLabelStyle style,
  String? note,
}) async {
  final font = await loadPdfCyrillicFont();
  final doc = pw.Document();
  final rows = labDirectionRows(group, style);
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      theme: pdfThemeWith(font),
      header: (context) => pdfLabPageHeader(brand, context),
      build: (_) => [
        ...pdfLabBodyHeader(brand),
        pw.SizedBox(height: 14),
        pw.Text(
          'Направление в лабораторию',
          style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 10),
        pw.Text('Пациент: ${group.patientName}'),
        if (group.mrn != null) pw.Text('№ карты: ${group.mrn}'),
        pw.Text('День посещения: ${_dmy(group.day)}'),
        if (note != null) ...[
          pw.SizedBox(height: 8),
          pw.Text(note, style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        ],
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: const ['№', 'Анализ', '№ исследования', 'Статус'],
          data: [
            for (var i = 0; i < rows.length; i++)
              ['${i + 1}', rows[i].analysis, rows[i].studyNo, rows[i].status],
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          cellStyle: const pw.TextStyle(fontSize: 10),
          columnWidths: const {
            0: pw.FixedColumnWidth(24),
            1: pw.FlexColumnWidth(3),
            2: pw.FlexColumnWidth(2),
            3: pw.FlexColumnWidth(2),
          },
        ),
        pw.SizedBox(height: 14),
        pw.Text('Материал взял(а): ${labDirectionCollectors(group)}'),
        pw.SizedBox(height: 24),
        pw.Text('Подпись: ______________________'),
      ],
    ),
  );
  return doc.save();
}

/// Печать направления (окно печати браузера).
Future<void> printLabDirection({
  required PdfBrand brand,
  required LabVisitGroup group,
  required SpecimenLabelStyle style,
  String? note,
}) async {
  final bytes = await buildLabDirectionPdf(
    brand: brand,
    group: group,
    style: style,
    note: note,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: 'Направление_${group.patientName.replaceAll(' ', '_')}',
  );
}
