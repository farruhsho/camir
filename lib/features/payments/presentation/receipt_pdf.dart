/// Вёрстка чека: лента 80 мм, лента 58 мм, лист A4.
///
/// КАК ЭТО ПЕЧАТАЕТСЯ В БРАУЗЕРЕ (проверено по исходникам `printing` 5.14,
/// `printing_web.dart`). `Printing.layoutPdf` на вебе НЕ передаёт формат
/// принтеру: готовый PDF кладётся в скрытый iframe, и вызывается его
/// `print()` — дальше печатает просмотрщик PDF браузера, а размер бумаги
/// берётся из СТРАНИЦЫ PDF. Параметр `format` браузер не видит. Поэтому
/// натуральную ширину задаёт сама страница:
///  * ширина страницы = ширина ленты (80 или 58 мм), а не печатная зона:
///    при «Поля: нет» и масштабе 100 % страница ложится на ленту один к
///    одному, без растяжения и без белого поля сбоку;
///  * текст — внутри печатной зоны термоголовки (72 мм у ленты 80 мм,
///    48 мм у 58 мм): внутренние поля 4 и 5 мм по бокам. Даже если окно
///    печати оставит «вписать в печатную область», чек уменьшится на
///    десятую часть, но не обрежется;
///  * высота — по содержимому (`pw.Page` с бесконечной высотой сам
///    подгоняет страницу), иначе термопринтер прогонял бы пустую ленту до
///    высоты формата. Снизу — запас под нож отрезчика.
///
/// Копии — отдельные страницы: драйвер ленточного принтера отрезает чек по
/// концу страницы, и каждая копия выходит отдельным чеком.
///
/// Цвет — только чёрный: термолента цвета не печатает, а серый драйвер
/// превращает в растр, который читается хуже.
library;

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../../core/storage/workstation_prefs.dart';
import '../domain/receipt.dart';
import 'cash_ui_logic.dart' show cashMoney;

/// Строка «подпись — значение» (суммы — справа).
class ReceiptPair {
  const ReceiptPair(
    this.label,
    this.value, {
    this.strong = false,
    this.indent = false,
  });

  final String label;
  final String value;
  final bool strong;
  final bool indent;
}

/// Строка услуги, уже в словах.
class ReceiptItemText {
  const ReceiptItemText({
    required this.name,
    required this.qtyPrice,
    required this.sum,
    this.discount,
  });

  final String name;

  /// «2 × 1 500 сом».
  final String qtyPrice;

  /// Сумма строки после скидки.
  final String sum;

  /// «−300 сом» или `null`, если скидки нет.
  final String? discount;
}

/// Чек словами — одна функция на все три формата, чтобы содержание чека не
/// расходилось между лентой и листом. Её же проверяют тесты: сжатый PDF
/// словами не прочитать.
class ReceiptText {
  const ReceiptText({
    required this.header,
    required this.title,
    required this.meta,
    required this.items,
    required this.totals,
    required this.payment,
    required this.notes,
    required this.footer,
    this.sampleBanner,
    this.refundBanner,
    this.license,
  });

  /// Название клиники, специальность, адрес, телефон — что заполнено.
  final List<String> header;
  final String title;

  /// «ОБРАЗЕЦ…» — у пробной печати.
  final String? sampleBanner;

  /// «ВОЗВРАЩЁН полностью / частично…» — у возвращённого платежа.
  final String? refundBanner;
  final List<ReceiptPair> meta;
  final List<ReceiptItemText> items;
  final List<ReceiptPair> totals;
  final List<ReceiptPair> payment;
  final List<String> notes;

  /// Полный id платежа (и возврата) — мелко внизу.
  final List<String> footer;
  final String? license;

  /// Весь текст чека подряд — для проверок.
  List<String> get allText => <String>[
    ...header,
    ?sampleBanner,
    title,
    ?refundBanner,
    for (final m in meta) '${m.label}: ${m.value}',
    for (final i in items) ...<String>[
      i.name,
      i.qtyPrice,
      i.sum,
      if (i.discount != null) 'скидка ${i.discount}',
    ],
    for (final t in totals) '${t.label}: ${t.value}',
    for (final p in payment) '${p.label}: ${p.value}',
    ...notes,
    ...footer,
    ?license,
  ];
}

/// Пометка о пробной печати.
const String kReceiptSampleBanner = 'ОБРАЗЕЦ — НЕ ЯВЛЯЕТСЯ ЧЕКОМ';

/// Наша бумага — не фискальный документ, при любом модуле ККМ: фискальный
/// чек печатает только сам кассовый аппарат.
const String kReceiptNotFiscal = 'Не является фискальным чеком';

/// Чек словами.
ReceiptText receiptText(ReceiptDoc d, PdfBrand brand) {
  // Реквизиты и e-mail — из настроек клиники (фаза 1 «Ибн Сина»); у
  // клиники без настроек их нет, и шапка чека остаётся прежней.
  final header = <String>[
    brand.title,
    if (brand.subtitle.trim().isNotEmpty) brand.subtitle.trim(),
    if (brand.requisitesLine.isNotEmpty) brand.requisitesLine,
    if ((brand.address ?? '').trim().isNotEmpty) brand.address!.trim(),
    if ((brand.phone ?? '').trim().isNotEmpty) 'Тел.: ${brand.phone!.trim()}',
    if ((brand.email ?? '').trim().isNotEmpty) 'E-mail: ${brand.email!.trim()}',
  ];

  String? refundBanner;
  final rs = d.refundState;
  if (!d.isRefund && rs != null) {
    // Переносы — явные: перенос по ширине на ленте 58 мм рвал сумму
    // («оплачено 4 / 500 сом»), а неразрывный пробел библиотека PDF
    // считает обычным.
    refundBanner = rs.full
        ? 'ВОЗВРАЩЁН полностью:\n${cashMoney(rs.refunded)}'
        : 'ВОЗВРАЩЁН частично:\n${cashMoney(rs.refunded)} из '
              '${cashMoney(rs.total)},\nоплачено ${cashMoney(rs.retained)}';
  }

  final meta = <ReceiptPair>[
    if (d.isRefund) ...<ReceiptPair>[
      ReceiptPair('Возврат по чеку №', d.shortNo),
      ReceiptPair('Чек от', receiptMoment(d.paymentAt, d.paymentDay ?? '')),
      ReceiptPair('Дата возврата', receiptMoment(d.at, d.day)),
    ] else ...<ReceiptPair>[
      ReceiptPair('Чек №', d.shortNo),
      ReceiptPair('Дата', receiptMoment(d.at, d.day)),
    ],
    ReceiptPair('Кассир', d.cashier),
    ReceiptPair(
      'Пациент',
      d.patientName.trim().isEmpty ? 'без карты' : d.patientName.trim(),
    ),
    if ((d.mrn ?? '').trim().isNotEmpty) ReceiptPair('Карта №', d.mrn!.trim()),
  ];

  final items = <ReceiptItemText>[
    for (final l in d.lines)
      ReceiptItemText(
        name: l.name.trim().isEmpty ? 'Услуга без названия' : l.name.trim(),
        qtyPrice: '${l.qty} × ${cashMoney(l.price)}',
        sum: cashMoney(l.subtotal),
        discount: l.hasDiscount ? '−${cashMoney(l.discount)}' : null,
      ),
  ];

  final totals = <ReceiptPair>[
    if (d.isRefund) ...<ReceiptPair>[
      if (d.paymentTotal != null)
        ReceiptPair('Сумма чека', cashMoney(d.paymentTotal!)),
      ReceiptPair('Возвращено', cashMoney(d.total), strong: true),
    ] else ...<ReceiptPair>[
      if (d.hasDiscount) ...<ReceiptPair>[
        ReceiptPair('Сумма без скидки', cashMoney(d.grossTotal)),
        ReceiptPair('Скидка', '−${cashMoney(d.discountTotal)}'),
      ],
      ReceiptPair('К оплате', cashMoney(d.total), strong: true),
    ],
  ];

  final verb = d.isRefund ? 'Возвращено' : 'Оплачено';
  final parts = d.amounts.toBreakdown();
  final payment = <ReceiptPair>[
    if (parts.length == 1)
      ReceiptPair(
        '$verb: ${receiptMethodLabel(parts.keys.single)}',
        cashMoney(parts.values.single),
      )
    else if (parts.isEmpty)
      ReceiptPair(verb, cashMoney(0))
    else ...<ReceiptPair>[
      ReceiptPair(
        d.isRefund ? 'Возврат несколькими способами' : 'Оплата смешанная',
        '',
      ),
      for (final e in parts.entries)
        ReceiptPair(
          receiptMethodLabel(e.key),
          cashMoney(e.value),
          indent: true,
        ),
    ],
  ];

  final notes = <String>[
    if (d.debtPayment && !d.isRefund) 'Оплата долга по счёту',
    // Часть посещения (K2): остаток — счётом в «Долгах».
    if (!d.isRefund && d.visitDebtNote != null) d.visitDebtNote!,
    if (d.sample) 'Пробная печать: данные выдуманы' else kReceiptNotFiscal,
    if (d.hasFiscal)
      d.isRefund
          ? 'Чек ККМ возврата № ${d.fiscalNumber!.trim()}'
          : 'Чек ККМ № ${d.fiscalNumber!.trim()}',
    // Строка внизу чека из настроек клиники — последней из пояснений.
    if ((brand.receiptFooter ?? '').trim().isNotEmpty)
      brand.receiptFooter!.trim(),
  ];

  final footer = <String>[
    if (!d.sample) 'ID платежа: ${d.paymentId}',
    if (!d.sample && d.refundId != null) 'ID возврата: ${d.refundId}',
  ];

  final lic = brand.licenseNo?.trim();
  return ReceiptText(
    header: header,
    title: d.isRefund ? 'ЧЕК ВОЗВРАТА' : 'ЧЕК ОБ ОПЛАТЕ',
    sampleBanner: d.sample ? kReceiptSampleBanner : null,
    refundBanner: refundBanner,
    meta: meta,
    items: items,
    totals: totals,
    payment: payment,
    notes: notes,
    footer: footer,
    license: (lic == null || lic.isEmpty) ? null : 'Лицензия № $lic',
  );
}

/// Имя файла / задания печати.
String receiptFileName(ReceiptDoc d) {
  if (d.sample) return 'Образец_чека';
  return d.isRefund ? 'Чек_возврата_${d.shortNo}' : 'Чек_${d.shortNo}';
}

// ─────────────────────────────────────────────────────────────────────────────
// Геометрия
// ─────────────────────────────────────────────────────────────────────────────

/// Ширина ленты и поля внутри неё (мм): печатная зона термоголовки —
/// 72 мм у ленты 80 мм и 48 мм у ленты 58 мм.
const double _mm = PdfPageFormat.mm;

/// Формат страницы для [paper]. У ленты высота бесконечна — `pw.Page`
/// подгонит её под содержимое.
PdfPageFormat receiptPageFormat(ReceiptPaper paper) => switch (paper) {
  ReceiptPaper.roll80 => const PdfPageFormat(
    80 * _mm,
    double.infinity,
    marginLeft: 4 * _mm,
    marginRight: 4 * _mm,
    marginTop: 3 * _mm,
    marginBottom: 10 * _mm,
  ),
  ReceiptPaper.roll58 => const PdfPageFormat(
    58 * _mm,
    double.infinity,
    marginLeft: 5 * _mm,
    marginRight: 5 * _mm,
    marginTop: 3 * _mm,
    marginBottom: 10 * _mm,
  ),
  ReceiptPaper.a4 => PdfPageFormat.a4.copyWith(
    marginLeft: 20 * _mm,
    marginRight: 15 * _mm,
    marginTop: 15 * _mm,
    marginBottom: 15 * _mm,
  ),
};

/// Собранный чек: байты PDF и формат первой страницы (у ленты — уже с
/// высотой по содержимому).
class ReceiptPdf {
  const ReceiptPdf({required this.bytes, required this.pages});

  final Uint8List bytes;

  /// Форматы всех страниц (по одной на копию у ленты).
  final List<PdfPageFormat> pages;

  PdfPageFormat get firstPage => pages.first;
}

/// Собирает PDF чека.
///
/// [font] — кириллический шрифт (`loadPdfCyrillicFont`); встроенные шрифты
/// PDF кириллицы не знают и печатают квадраты.
Future<ReceiptPdf> buildReceiptPdf(
  ReceiptDoc d, {
  required PdfBrand brand,
  required pw.Font font,
  ReceiptPaper paper = ReceiptPaper.roll80,
  int copies = 1,
}) async {
  final text = receiptText(d, brand);
  final doc = pw.Document(
    title: receiptFileName(d),
    theme: pw.ThemeData.withFont(
      base: font,
      bold: font,
      italic: font,
      boldItalic: font,
    ),
  );
  final n = copies < 1 ? 1 : (copies > 2 ? 2 : copies);
  final format = receiptPageFormat(paper);
  for (var i = 0; i < n; i++) {
    if (paper == ReceiptPaper.a4) {
      doc.addPage(
        pw.MultiPage(pageFormat: format, build: (_) => _a4Body(text, brand)),
      );
    } else {
      final style = paper == ReceiptPaper.roll58
          ? const _RollStyle(base: 7.6, small: 6.4, title: 10, total: 10)
          : const _RollStyle(base: 8.6, small: 7, title: 11.5, total: 11.5);
      doc.addPage(
        pw.Page(
          pageFormat: format,
          build: (_) =>
              _rollBody(text, style, logo: pdfLogoBytes(brand.logoPng)),
        ),
      );
    }
  }
  final bytes = await doc.save();
  return ReceiptPdf(
    bytes: bytes,
    pages: <PdfPageFormat>[
      for (final p in doc.document.pdfPageList.pages) p.pageFormat,
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Лента
// ─────────────────────────────────────────────────────────────────────────────

class _RollStyle {
  const _RollStyle({
    required this.base,
    required this.small,
    required this.title,
    required this.total,
  });

  final double base;
  final double small;
  final double title;
  final double total;
}

const PdfColor _ink = PdfColors.black;

/// [logo] — логотип клиники из её настроек (`null` — не задан или не
/// картинка): над шапкой, по центру.
pw.Widget _rollBody(ReceiptText t, _RollStyle s, {Uint8List? logo}) {
  final base = pw.TextStyle(fontSize: s.base, color: _ink);
  final small = pw.TextStyle(fontSize: s.small, color: _ink);
  final strong = pw.TextStyle(
    fontSize: s.total,
    color: _ink,
    fontWeight: pw.FontWeight.bold,
  );

  pw.Widget divider() => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Divider(
      height: 1,
      thickness: 0.6,
      color: _ink,
      borderStyle: pw.BorderStyle.dashed,
    ),
  );

  pw.Widget pair(ReceiptPair p) => pw.Padding(
    padding: pw.EdgeInsets.only(top: 1.2, left: p.indent ? 8 : 0),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        pw.Expanded(child: pw.Text(p.label, style: p.strong ? strong : base)),
        if (p.value.isNotEmpty) ...[
          pw.SizedBox(width: 4),
          pw.Text(
            p.value,
            textAlign: pw.TextAlign.right,
            style: p.strong ? strong : base,
          ),
        ],
      ],
    ),
  );

  pw.Widget boxed(String text) => pw.Container(
    margin: const pw.EdgeInsets.symmetric(vertical: 3),
    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
    decoration: pw.BoxDecoration(border: pw.Border.all(color: _ink, width: 1)),
    child: pw.Text(
      text,
      textAlign: pw.TextAlign.center,
      style: pw.TextStyle(fontSize: s.base + 0.6, color: _ink),
    ),
  );

  return pw.Column(
    mainAxisSize: pw.MainAxisSize.min,
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      if (logo != null)
        pw.Center(
          child: pw.Container(
            height: 36,
            margin: const pw.EdgeInsets.only(bottom: 3),
            child: pw.Image(pw.MemoryImage(logo), fit: pw.BoxFit.contain),
          ),
        ),
      for (var i = 0; i < t.header.length; i++)
        pw.Text(
          t.header[i],
          textAlign: pw.TextAlign.center,
          style: i == 0
              ? pw.TextStyle(fontSize: s.title - 0.5, color: _ink)
              : small,
        ),
      divider(),
      if (t.sampleBanner != null) boxed(t.sampleBanner!),
      pw.Text(
        t.title,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(fontSize: s.title, color: _ink),
      ),
      if (t.refundBanner != null) boxed(t.refundBanner!),
      pw.SizedBox(height: 3),
      // Подпись и значение одной строкой с переносом: ФИО на узкой ленте
      // длиннее строки, а столбик «подпись слева — значение справа» его
      // обрезал бы.
      for (final m in t.meta)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 1),
          child: pw.Text('${m.label}: ${m.value}', style: base),
        ),
      if (t.items.isNotEmpty) ...[
        divider(),
        for (final it in t.items)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 2.5),
            child: pw.Column(
              mainAxisSize: pw.MainAxisSize.min,
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                // Название — отдельной строкой во всю ширину и с переносом:
                // длинная услуга на ленте 58 мм не помещается рядом с суммой.
                pw.Text(it.name, style: base),
                pair(ReceiptPair('   ${it.qtyPrice}', it.sum)),
                if (it.discount != null)
                  pair(ReceiptPair('   скидка', it.discount!)),
              ],
            ),
          ),
      ],
      divider(),
      for (final p in t.totals) pair(p),
      pw.SizedBox(height: 2),
      for (final p in t.payment) pair(p),
      divider(),
      for (final n in t.notes)
        pw.Text(n, textAlign: pw.TextAlign.center, style: base),
      if (t.sampleBanner != null) boxed(t.sampleBanner!),
      if (t.footer.isNotEmpty || t.license != null) pw.SizedBox(height: 3),
      for (final f in t.footer)
        pw.Text(f, textAlign: pw.TextAlign.center, style: small),
      if (t.license != null)
        pw.Text(t.license!, textAlign: pw.TextAlign.center, style: small),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Лист A4
// ─────────────────────────────────────────────────────────────────────────────

List<pw.Widget> _a4Body(ReceiptText t, PdfBrand brand) {
  const base = pw.TextStyle(fontSize: 10.5, color: _ink);
  const small = pw.TextStyle(fontSize: 8.5, color: _ink);
  const head = pw.TextStyle(fontSize: 9.5, color: _ink);
  final strong = pw.TextStyle(
    fontSize: 12.5,
    color: _ink,
    fontWeight: pw.FontWeight.bold,
  );

  pw.Widget banner(String text) => pw.Container(
    margin: const pw.EdgeInsets.only(top: 8),
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: _ink, width: 1.2),
    ),
    child: pw.Text(
      // На листе места хватает — одной строкой.
      text.replaceAll('\n', ' '),
      textAlign: pw.TextAlign.center,
      style: const pw.TextStyle(fontSize: 12.5, color: _ink),
    ),
  );

  pw.Widget pairRow(ReceiptPair p) => pw.Padding(
    padding: pw.EdgeInsets.only(top: 2, left: p.indent ? 14 : 0),
    child: pw.Row(
      children: [
        pw.Expanded(child: pw.Text(p.label, style: p.strong ? strong : base)),
        if (p.value.isNotEmpty)
          pw.Text(
            p.value,
            textAlign: pw.TextAlign.right,
            style: p.strong ? strong : base,
          ),
      ],
    ),
  );

  pw.Widget cell(String s, {bool right = false, pw.TextStyle? style}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: pw.Text(
          s,
          textAlign: right ? pw.TextAlign.right : pw.TextAlign.left,
          style: style ?? base,
        ),
      );

  return <pw.Widget>[
    pdfBrandHeader(brand),
    if (t.sampleBanner != null) banner(t.sampleBanner!),
    pw.SizedBox(height: 10),
    pw.Text(
      t.title,
      textAlign: pw.TextAlign.center,
      style: const pw.TextStyle(fontSize: 15, color: _ink),
    ),
    if (t.refundBanner != null) banner(t.refundBanner!),
    pw.SizedBox(height: 8),
    for (final m in t.meta)
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 2),
        child: pw.Text('${m.label}: ${m.value}', style: base),
      ),
    if (t.items.isNotEmpty) ...[
      pw.SizedBox(height: 10),
      pw.Table(
        border: pw.TableBorder.all(color: _ink, width: 0.5),
        columnWidths: const <int, pw.TableColumnWidth>{
          0: pw.FixedColumnWidth(22),
          1: pw.FlexColumnWidth(5),
          2: pw.FlexColumnWidth(2.2),
          3: pw.FlexColumnWidth(1.6),
          4: pw.FlexColumnWidth(1.8),
        },
        children: [
          pw.TableRow(
            children: [
              cell('№', style: head),
              cell('Услуга', style: head),
              cell('Кол-во × цена', style: head, right: true),
              cell('Скидка', style: head, right: true),
              cell('Сумма', style: head, right: true),
            ],
          ),
          for (var i = 0; i < t.items.length; i++)
            pw.TableRow(
              children: [
                cell('${i + 1}'),
                cell(t.items[i].name),
                cell(t.items[i].qtyPrice, right: true),
                cell(t.items[i].discount ?? '—', right: true),
                cell(t.items[i].sum, right: true),
              ],
            ),
        ],
      ),
    ],
    pw.SizedBox(height: 10),
    pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.SizedBox(
        width: 260,
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            for (final p in t.totals) pairRow(p),
            pw.SizedBox(height: 6),
            for (final p in t.payment) pairRow(p),
          ],
        ),
      ),
    ),
    pw.SizedBox(height: 14),
    for (final n in t.notes) pw.Text(n, style: base),
    if (t.sampleBanner != null) banner(t.sampleBanner!),
    pw.SizedBox(height: 10),
    for (final f in t.footer) pw.Text(f, style: small),
    if (t.license != null) pw.Text(t.license!, style: small),
  ];
}
