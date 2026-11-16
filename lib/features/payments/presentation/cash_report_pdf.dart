import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../../core/utils/formatters.dart';
import '../domain/payment.dart' show kPayMethods, kPayMethodLabels;

/// Печать / экспорт ДНЕВНОГО ОТЧЁТА КАССЫ «Цадмир» (приход по способам оплаты,
/// возвраты, изъятия, расходы по категориям и остаток «В кассе»).
///
/// Строит чистый одностраничный PDF на кириллическом шрифте
/// (fonts/GolosText.ttf, см. pubspec) и открывает системный диалог
/// печати/сохранения через [Printing.layoutPdf] (превью + печать + сохранение в
/// файл, в т.ч. в вебе). Стиль повторяет бланк журнала анализов.

/// Бренд-цвета (совпадают с прочими бланками центра).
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

/// Денежная сумма → строка с разделением разрядов и валютой (KGS «сом»).
String _som(num v) => formatMoney(v.toString());

/// Печатает / экспортирует дневной отчёт кассы.
///
/// [dateLabel] — человекочитаемая дата (`дд.мм.гггг`); [incomeByMethod] — приход
/// по способам оплаты (ключи [kPayMethods]); [refunds] / [withdrawals] — суммы
/// возвратов и изъятий за день; [expensesByCategory] — расходы по категориям;
/// [grossIncome] — валовый приход за день; [inDrawer] — остаток «В кассе».
/// Печатный отчёт кассы за день (или за открытую смену).
///
/// ПОЧЕМУ ДВЕ ТАБЛИЦЫ, А НЕ ОДНА. Раньше итоги стояли одной таблицей:
/// «Приход − Возвраты − Изъятия − Расходы» со знаками минус и выделенной
/// строкой «В кассе». Выглядело как вычитание, но не было им: первые четыре
/// строки — оборот по ВСЕМ способам оплаты, а «В кассе» — только наличные
/// плюс остаток на начало смены. Строки не складывались в показанный итог, и
/// кассир, сверяющий ящик по такой бумаге, получал необъяснимое расхождение.
///
/// Теперь отдельно оборот (все способы) и отдельно наличный ящик, где
/// арифметика действительно закрывается:
/// `остаток на начало + наличный приход − наличные возвраты − изъятия
/// − наличные расходы = в кассе`.
Future<void> printCashDayReport({
  required String dateLabel,
  required Map<String, num> incomeByMethod,
  required num refunds,
  required num withdrawals,
  required Map<String, num> expensesByCategory,
  required num inDrawer,
  required num grossIncome,
  required num opening,
  required num cashIncome,
  required num cashRefunds,
  required num cashExpenses,
  required bool hasOpenShift,
  required List<String> missingSources,
  required PdfBrand brand,
}) async {
  final font = await _loadCyrillic();
  final theme = pw.ThemeData.withFont(base: font, bold: font, italic: font);
  final doc = pw.Document();

  final expensesTotal = expensesByCategory.values.fold<num>(0, (s, v) => s + v);

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          _header(brand, dateLabel),
          pw.SizedBox(height: 16),
          _sectionTitle('Приход по способам оплаты'),
          pw.SizedBox(height: 6),
          for (final m in kPayMethods)
            _kvRow(kPayMethodLabels[m] ?? m, _som(incomeByMethod[m] ?? 0)),
          pw.Divider(color: PdfColor.fromInt(_line), height: 14),
          _kvRow('Приход всего', _som(grossIncome), bold: true),
          pw.SizedBox(height: 20),
          if (missingSources.isNotEmpty) ...[
            pw.Container(
              padding: const pw.EdgeInsets.all(8),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromInt(0xFFFDECEC),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Text(
                'ДАННЫЕ НЕПОЛНЫЕ: не загрузились '
                '${missingSources.join(', ')}. Суммы ниже занижены — по этой '
                'бумаге кассу сверять нельзя.',
                style: pw.TextStyle(
                  fontSize: 10,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColor.fromInt(0xFF9A1414),
                ),
              ),
            ),
            pw.SizedBox(height: 14),
          ],
          _sectionTitle('Оборот (все способы оплаты)'),
          pw.SizedBox(height: 6),
          _turnoverTable(
            grossIncome: grossIncome,
            refunds: refunds,
            expenses: expensesTotal,
          ),
          pw.SizedBox(height: 20),
          _sectionTitle('Наличные в ящике'),
          pw.SizedBox(height: 6),
          _drawerTable(
            opening: opening,
            cashIncome: cashIncome,
            cashRefunds: cashRefunds,
            withdrawals: withdrawals,
            cashExpenses: cashExpenses,
            inDrawer: inDrawer,
            hasOpenShift: hasOpenShift,
          ),
          if (expensesByCategory.isNotEmpty) ...[
            pw.SizedBox(height: 20),
            _sectionTitle('Расходы по категориям'),
            pw.SizedBox(height: 6),
            for (final e in expensesByCategory.entries)
              _kvRow(e.key, _som(e.value)),
            pw.Divider(color: PdfColor.fromInt(_line), height: 14),
            _kvRow('Итого расходов', _som(expensesTotal), bold: true),
          ],
          pw.SizedBox(height: 28),
          _signature(),
        ],
      ),
    ),
  );

  await Printing.layoutPdf(
    onLayout: (format) async => doc.save(),
    name: 'Отчёт_кассы_${_todayIso()}',
  );
}

/// Шапка отчёта: клиника, заголовок «Отчёт кассы», дата.
pw.Widget _header(PdfBrand brand, String dateLabel) {
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pdfBrandHeader(brand),
      pw.SizedBox(height: 10),
      pw.Center(
        child: pw.Text(
          'Отчёт кассы',
          style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Text(
        'За $dateLabel',
        style: pw.TextStyle(fontSize: 11, color: PdfColor.fromInt(_sub)),
      ),
    ],
  );
}

/// Заголовок раздела (тёмно-бирюзовый).
pw.Widget _sectionTitle(String text) => pw.Text(
  text,
  style: pw.TextStyle(
    fontSize: 12.5,
    fontWeight: pw.FontWeight.bold,
    color: PdfColor.fromInt(_teal),
  ),
);

/// Строка «ключ — значение» (значение справа, опционально жирным).
pw.Widget _kvRow(String label, String value, {bool bold = false}) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          label,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            color: PdfColor.fromInt(bold ? 0xFF12201E : _sub),
          ),
        ),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
      ],
    ),
  );
}

/// Итоговая таблица дня: Приход / Возвраты / Изъятия / Расходы / В кассе.
/// «В кассе» выделено бирюзовым фоном и жирным.
/// Оборот за период по ВСЕМ способам оплаты. Денежного остатка не выводит —
/// он считается только по наличным и живёт в [_drawerTable].
pw.Widget _turnoverTable({
  required num grossIncome,
  required num refunds,
  required num expenses,
}) => _table(<({String label, String value, bool highlight})>[
  (label: 'Приход', value: _som(grossIncome), highlight: false),
  (label: 'Возвраты', value: '− ${_som(refunds)}', highlight: false),
  (label: 'Расходы', value: '− ${_som(expenses)}', highlight: false),
  (
    label: 'Оборот за вычетом возвратов и расходов',
    value: _som(grossIncome - refunds - expenses),
    highlight: true,
  ),
]);

/// Наличный ящик. Эта цепочка СХОДИТСЯ: каждая строка — наличные, и итог
/// получается их сложением, а не смешением способов оплаты.
pw.Widget _drawerTable({
  required num opening,
  required num cashIncome,
  required num cashRefunds,
  required num withdrawals,
  required num cashExpenses,
  required num inDrawer,
  required bool hasOpenShift,
}) => _table(<({String label, String value, bool highlight})>[
  if (hasOpenShift)
    (label: 'Остаток на начало смены', value: _som(opening), highlight: false),
  (label: 'Приход наличными', value: _som(cashIncome), highlight: false),
  (
    label: 'Возвраты наличными',
    value: '− ${_som(cashRefunds)}',
    highlight: false,
  ),
  (label: 'Изъятия', value: '− ${_som(withdrawals)}', highlight: false),
  (
    label: 'Расходы наличными',
    value: '− ${_som(cashExpenses)}',
    highlight: false,
  ),
  (
    // Без открытой смены остатка на начало нет, и это НЕ остаток в ящике, а
    // движение наличных за день: та же оговорка, что на экране кассы.
    label: hasOpenShift ? 'В кассе' : 'Движение наличных за день',
    value: _som(inDrawer),
    highlight: true,
  ),
]);

pw.Widget _table(List<({String label, String value, bool highlight})> rows) {
  pw.TableRow row(String label, String value, {bool highlight = false}) {
    final style = pw.TextStyle(
      fontSize: 11,
      fontWeight: highlight ? pw.FontWeight.bold : pw.FontWeight.normal,
      color: PdfColor.fromInt(highlight ? _teal : 0xFF12201E),
    );
    final deco = highlight
        ? pw.BoxDecoration(color: PdfColor.fromInt(_tealBg))
        : null;
    return pw.TableRow(
      decoration: deco,
      children: [
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: pw.Text(label, style: style),
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: pw.Text(value, textAlign: pw.TextAlign.right, style: style),
        ),
      ],
    );
  }

  return pw.Table(
    border: pw.TableBorder.all(color: PdfColor.fromInt(_line), width: .5),
    columnWidths: const {0: pw.FlexColumnWidth(3), 1: pw.FlexColumnWidth(2)},
    children: [
      for (final r in rows) row(r.label, r.value, highlight: r.highlight),
    ],
  );
}

/// Подпись кассира + дата печати (в конце отчёта).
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
            'Подпись кассира: ____________________',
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
