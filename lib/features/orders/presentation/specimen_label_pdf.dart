import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../domain/lab_order.dart';
import '../domain/specimen_code.dart';

/// Печать этикеток на пробирки — лабораторный мост, этап 1.
///
/// ПОЧЕМУ БЕЗ НОВЫХ ЗАВИСИМОСТЕЙ. `package:pdf/widgets.dart` реэкспортирует
/// пакет `barcode`, поэтому Code128 доступен «из коробки» — тянуть отдельную
/// библиотеку штрихкодов не нужно.
///
/// ЧТО НА ЭТИКЕТКЕ И ЧЕГО НА НЕЙ НЕТ. Пробирка проходит через руки нескольких
/// человек и лежит в открытом штативе, поэтому на наклейку идёт ТОЛЬКО то, без
/// чего пробу можно перепутать: ФИО, номер карты, вид исследования, дата и код.
/// Диагноза, кода МКБ и любых клинических данных здесь нет и быть не должно —
/// этикетка не медицинский документ и не защищена ничем, кроме стенки
/// лаборатории.

/// Размер термоэтикетки. 58×40 мм — самый ходовой рулон у настольных
/// термопринтеров; на нём помещается штрихкод читаемой плотности и три строки
/// текста.
const double kLabelWidthMm = 58;
const double kLabelHeightMm = 40;

pw.Font? _cyrillicFont;

Future<pw.Font> _loadCyrillic() async {
  final cached = _cyrillicFont;
  if (cached != null) return cached;
  final data = await rootBundle.load('fonts/GolosText.ttf');
  final font = pw.Font.ttf(data);
  _cyrillicFont = font;
  return font;
}

String _dmy(String raw) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
  return m == null ? raw : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// Печатает этикетки для [orders] — по одной странице (наклейке) на заказ.
///
/// Пачкой, а не по одной: у пациента на приёме обычно 2–4 пробирки на разные
/// исследования, и печатать их по одной значит гарантированно перепутать,
/// какая наклейка к какой пробирке.
Future<void> printSpecimenLabels(List<LabOrder> orders) async {
  if (orders.isEmpty) return;
  final font = await _loadCyrillic();
  final doc = pw.Document();
  final format = PdfPageFormat(
    kLabelWidthMm * PdfPageFormat.mm,
    kLabelHeightMm * PdfPageFormat.mm,
    marginAll: 2 * PdfPageFormat.mm,
  );

  for (final o in orders) {
    doc.addPage(
      pw.Page(
        pageFormat: format,
        theme: pw.ThemeData.withFont(base: font, bold: font, italic: font),
        build: (_) => _label(o),
      ),
    );
  }

  await Printing.layoutPdf(
    onLayout: (_) => doc.save(),
    name: orders.length == 1
        ? 'Этикетка_${specimenEyeTag(orders.single.id)}'
        : 'Этикетки_${orders.length}',
  );
}

pw.Widget _label(LabOrder o) {
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    mainAxisSize: pw.MainAxisSize.max,
    children: [
      // Cito — первым, что видит глаз: срочность решает порядок работы, а не
      // мелкая пометка где-то сбоку.
      if (o.isCito)
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 1),
          color: PdfColors.black,
          child: pw.Text(
            'CITO',
            style: pw.TextStyle(
              color: PdfColors.white,
              fontSize: 8,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ),
      pw.Text(
        o.patientName,
        maxLines: 1,
        overflow: pw.TextOverflow.clip,
        style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
      ),
      pw.SizedBox(height: 1),
      pw.Text(
        [if (o.mrn != null) '№ ${o.mrn}', _dmy(o.day)].join('   '),
        style: const pw.TextStyle(fontSize: 7),
      ),
      pw.SizedBox(height: 1),
      pw.Text(
        o.analysisTypeName,
        maxLines: 2,
        overflow: pw.TextOverflow.clip,
        style: const pw.TextStyle(fontSize: 7.5),
      ),
      pw.Spacer(),
      // Штрихкод — авторитетный идентификатор; текст под ним нужен, чтобы
      // сверить пробирку глазами, когда сканер недоступен.
      pw.SizedBox(
        height: 26,
        child: pw.BarcodeWidget(
          barcode: pw.Barcode.code128(),
          data: specimenCode(o.id),
          drawText: false,
        ),
      ),
      pw.SizedBox(height: 1),
      pw.Text(
        specimenEyeTag(o.id),
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: pw.FontWeight.bold,
          letterSpacing: 1,
        ),
      ),
    ],
  );
}
