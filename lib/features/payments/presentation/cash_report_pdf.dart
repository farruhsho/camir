import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/export/xlsx_export.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../finance/domain/shift_report.dart';
import 'cash_ui_logic.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Печать и выгрузка ОТЧЁТА СМЕНЫ кассы (и дневного среза без смены).
///
/// ЗАЧЕМ ОДИН ОТЧЁТ ВМЕСТО ДНЕВНОГО. Раньше печатался «отчёт кассы за
/// день»: суммы собирались экраном из выборок «за сегодня», без внесений,
/// корректировок и частичных возвратов, а закрытую смену перепечатать было
/// нельзя вовсе — её состав не сохранялся. Теперь бумага строится из
/// `ShiftReport`: у закрытой смены — из СНИМКА закрытия (без пересчёта), у
/// открытой — промежуточный по той же формуле. Строки — те же, что на
/// экране (`shiftReportRows`), поэтому бумага и экран не расходятся.
///
/// Неполнота данных, поправки после закрытия и расхождение снимка с
/// пересчётом едут В БУМАГУ: отчёт уходит из системы и сверяется уже без
/// экрана с предупреждением.

/// Бренд-цвета (совпадают с прочими бланками центра).
const _teal = 0xFF0B7468;
const _tealBg = 0xFFEAF5F3;
const _sub = 0xFF5C6F6A;
const _muted = 0xFF8C9C97;
const _line = 0xFFE4EAE7;
const _red = 0xFF9A1414;
const _redBg = 0xFFFDECEC;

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

/// Поправка закрытой смены — строкой в отчёте.
class CashReportAdjustmentLine {
  const CashReportAdjustmentLine({
    required this.date,
    required this.type,
    required this.signedAmount,
    required this.method,
    required this.reason,
  });

  /// «03.12.2026 14:20».
  final String date;

  /// «Корректировка в ящик» и т.п.
  final String type;
  final num signedAmount;
  final String method;
  final String reason;
}

/// Всё, что печатается вокруг чисел отчёта.
class CashReportMeta {
  const CashReportMeta({
    required this.title,
    required this.periodLine,
    required this.fileName,
    this.hasShift = true,
    this.source,
    this.cashier,
    this.closedBy,
    this.openingReason,
    this.differenceReason,
    this.postClose = const <CashReportAdjustmentLine>[],
    this.postCloseLabel,
    this.drift,
    this.warnings = const <String>[],
  });

  /// «Отчёт смены кассы», «Движение кассы за день».
  final String title;

  /// «Смена 03.12.2026 · открыта 09:12 · закрыта 18:40».
  final String periodLine;

  /// Имя файла без расширения.
  final String fileName;

  /// `false` — дневной срез без смены.
  final bool hasShift;

  /// Откуда числа: «Снимок закрытия», «Пересчёт по операциям (снимка нет)»,
  /// «Промежуточный отчёт: смена открыта».
  final String? source;

  /// Кто открыл смену и кто закрыл.
  final String? cashier;
  final String? closedBy;

  final String? openingReason;
  final String? differenceReason;

  /// Поправки после закрытия — рядом со снимком, а не внутри него.
  final List<CashReportAdjustmentLine> postClose;
  final String? postCloseLabel;

  /// Расхождение снимка с пересчётом — словами.
  final String? drift;

  /// Неполнота данных — словами (красной плашкой в начале бумаги).
  final List<String> warnings;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _nowLabel() {
  final d = DateTime.now();
  return '${_two(d.day)}.${_two(d.month)}.${d.year} '
      '${_two(d.hour)}:${_two(d.minute)}';
}

/// Строки Excel: показатель · сумма · количество. Суммы цепочки наличных —
/// СО ЗНАКОМ: сложив их, бухгалтер получит ожидаемый остаток (число в
/// файле — числовая ячейка, а не текст «− 300 сом»).
List<List<Object?>> cashReportXlsxRows(ShiftReport report, CashReportMeta m) {
  final out = <List<Object?>>[];
  for (final r in shiftReportRows(report, hasShift: m.hasShift)) {
    if (r.isSection) {
      out.add(<Object?>[r.label.toUpperCase(), null, null]);
      continue;
    }
    final v = r.value;
    out.add(<Object?>[
      r.indent ? '  ${r.label}' : r.label,
      r.text ?? (v == null ? null : (r.sign < 0 ? -v : v)),
      r.count,
    ]);
  }
  if (m.postClose.isNotEmpty) {
    out.add(<Object?>['ПОПРАВКИ ПОСЛЕ ЗАКРЫТИЯ', null, null]);
    for (final p in m.postClose) {
      out.add(<Object?>[
        '${p.date} · ${p.type} · ${p.method} · ${p.reason}',
        p.signedAmount,
        null,
      ]);
    }
    if (m.postCloseLabel != null) {
      out.add(<Object?>[m.postCloseLabel, null, null]);
    }
  }
  if (m.drift != null) out.add(<Object?>[m.drift, null, null]);
  if (m.openingReason != null) {
    out.add(<Object?>['Причина остатка на начало: ${m.openingReason}']);
  }
  if (m.differenceReason != null) {
    out.add(<Object?>['Объяснение расхождения: ${m.differenceReason}']);
  }
  return out;
}

/// Заголовок файла Excel: неполнота — прямо в заголовке, иначе таблицу
/// откроют без экрана с плашкой и сверят кассу по неполным числам.
String cashReportXlsxTitle(CashReportMeta m) {
  final base = '${m.title} · ${m.periodLine}';
  final src = m.source == null ? '' : ' · ${m.source}';
  if (m.warnings.isEmpty) return '$base$src';
  return '$base$src — ДАННЫЕ НЕПОЛНЫЕ: ${m.warnings.join('; ')}. Сверять '
      'кассу по этому файлу нельзя';
}

/// Выгрузка отчёта в Excel.
Future<void> exportCashReportXlsx({
  required ShiftReport report,
  required CashReportMeta meta,
}) => exportRowsToXlsx(
  fileName: meta.fileName,
  sheetName: 'Отчёт',
  title: cashReportXlsxTitle(meta),
  headers: const <String>['Показатель', 'Сумма, сом', 'Кол-во'],
  rows: cashReportXlsxRows(report, meta),
);

/// Печать отчёта (PDF: превью, печать, сохранение — и в вебе).
Future<void> printCashReport({
  required ShiftReport report,
  required CashReportMeta meta,
  required PdfBrand brand,
}) async {
  final font = await _loadCyrillic();
  final theme = pdfThemeWith(font);
  final doc = pw.Document();
  final rows = shiftReportRows(report, hasShift: meta.hasShift);
  final license = pdfLicenseFooter(brand);

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      margin: const pw.EdgeInsets.fromLTRB(36, 32, 36, 32),
      footer: (ctx) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            '${meta.title} · ${meta.periodLine}',
            style: pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(_muted)),
          ),
          pw.Text(
            'Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
            style: pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(_muted)),
          ),
        ],
      ),
      build: (ctx) => <pw.Widget>[
        pdfBrandHeader(brand),
        pw.SizedBox(height: 10),
        pw.Center(
          child: pw.Text(
            meta.title,
            style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
          ),
        ),
        pw.SizedBox(height: 6),
        _meta(meta.periodLine),
        if (meta.cashier != null)
          _meta('Кассир (открыл смену): ${meta.cashier}'),
        if (meta.closedBy != null) _meta('Закрыл смену: ${meta.closedBy}'),
        if (meta.source != null) _meta('Источник чисел: ${meta.source}'),
        if (meta.warnings.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          _alert(
            'ДАННЫЕ НЕПОЛНЫЕ: ${meta.warnings.join('; ')}. По этой бумаге '
            'кассу сверять нельзя.',
          ),
        ],
        if (meta.drift != null) ...[
          pw.SizedBox(height: 8),
          _alert(meta.drift!),
        ],
        pw.SizedBox(height: 12),
        _table(rows),
        if (meta.openingReason != null) ...[
          pw.SizedBox(height: 8),
          _meta('Причина остатка на начало: ${meta.openingReason}'),
        ],
        if (meta.differenceReason != null) ...[
          pw.SizedBox(height: 4),
          _meta('Объяснение расхождения: ${meta.differenceReason}'),
        ],
        if (meta.postClose.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _sectionTitle('Поправки после закрытия (снимок не меняется)'),
          pw.SizedBox(height: 4),
          for (final p in meta.postClose)
            _kv(
              '${p.date} · ${p.type} · ${p.method} · ${p.reason}',
              cashMoneySigned(p.signedAmount),
            ),
          if (meta.postCloseLabel != null) ...[
            pw.SizedBox(height: 4),
            _kv(meta.postCloseLabel!, '', bold: true),
          ],
        ],
        pw.SizedBox(height: 28),
        _signatures(),
        if (license != null) ...[pw.SizedBox(height: 10), license],
      ],
    ),
  );

  await Printing.layoutPdf(
    onLayout: (format) async => doc.save(),
    name: meta.fileName,
  );
}

pw.Widget _meta(String text) => pw.Padding(
  padding: const pw.EdgeInsets.only(top: 2),
  child: pw.Text(
    text,
    style: pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(_sub)),
  ),
);

pw.Widget _alert(String text) => pw.Container(
  padding: const pw.EdgeInsets.all(8),
  decoration: pw.BoxDecoration(
    color: PdfColor.fromInt(_redBg),
    borderRadius: pw.BorderRadius.circular(4),
  ),
  child: pw.Text(
    text,
    style: pw.TextStyle(
      fontSize: 9.5,
      fontWeight: pw.FontWeight.bold,
      color: PdfColor.fromInt(_red),
    ),
  ),
);

pw.Widget _sectionTitle(String text) => pw.Text(
  text,
  style: pw.TextStyle(
    fontSize: 11.5,
    fontWeight: pw.FontWeight.bold,
    color: PdfColor.fromInt(_teal),
  ),
);

pw.Widget _kv(String label, String value, {bool bold = false}) => pw.Padding(
  padding: const pw.EdgeInsets.symmetric(vertical: 2),
  child: pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Expanded(
        child: pw.Text(
          label,
          style: pw.TextStyle(
            fontSize: 9.5,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
      ),
      pw.SizedBox(width: 10),
      pw.Text(
        value,
        style: pw.TextStyle(
          fontSize: 9.5,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    ],
  ),
);

/// Таблица отчёта: разделы — заголовками, итоги — жирным, «Ожидаемый
/// остаток» и «Расхождение» — бирюзовой заливкой.
pw.Widget _table(List<CashReportRow> rows) {
  pw.TableRow row(CashReportRow r) {
    final section = r.kind == CashReportRowKind.section;
    final strong =
        r.kind == CashReportRowKind.highlight ||
        r.kind == CashReportRowKind.subtotal ||
        section;
    final style = pw.TextStyle(
      fontSize: section ? 10.5 : 10,
      fontWeight: strong ? pw.FontWeight.bold : pw.FontWeight.normal,
      color: PdfColor.fromInt(
        section || r.kind == CashReportRowKind.highlight ? _teal : 0xFF12201E,
      ),
    );
    final count = cashReportCountText(r);
    final label =
        '${r.indent ? '    ' : ''}${r.label}'
        '${count == null ? '' : ' ($count)'}';
    return pw.TableRow(
      decoration: r.kind == CashReportRowKind.highlight
          ? pw.BoxDecoration(color: PdfColor.fromInt(_tealBg))
          : null,
      children: [
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: pw.Text(label, style: style),
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: pw.Text(
            section ? '' : cashReportValueText(r),
            textAlign: pw.TextAlign.right,
            style: style,
          ),
        ),
      ],
    );
  }

  return pw.Table(
    border: pw.TableBorder.all(color: PdfColor.fromInt(_line), width: .5),
    columnWidths: const {0: pw.FlexColumnWidth(3), 1: pw.FlexColumnWidth(2)},
    children: [for (final r in rows) row(r)],
  );
}

/// Подписи: сдал (кассир) и принял, дата печати.
pw.Widget _signatures() => pw.Column(
  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
  children: [
    pw.Divider(color: PdfColor.fromInt(_line)),
    pw.SizedBox(height: 10),
    pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          'Сдал (кассир): ____________________',
          style: const pw.TextStyle(fontSize: 10.5),
        ),
        pw.Text(
          'Принял: ____________________',
          style: const pw.TextStyle(fontSize: 10.5),
        ),
      ],
    ),
    pw.SizedBox(height: 8),
    pw.Text(
      'Дата печати: ${_nowLabel()}',
      style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(_muted)),
    ),
  ],
);
