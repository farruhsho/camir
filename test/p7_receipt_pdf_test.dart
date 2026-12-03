import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/payments/presentation/receipt_pdf.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

// Исполнитель P, волна 7: чек пациенту после оплаты.
//
// Раньше после оплаты чек был только на экране: пациент уходил без бумаги,
// а клиника без ККМ не могла выдать вообще никакого документа об оплате.
// Здесь — содержание чека (одна функция на три формата) и сама вёрстка:
// лента 80 и 58 мм в натуральную ширину и высотой по содержимому, A4.

const _brand = PdfBrand(
  title: 'Медицинский центр «Цадмир»',
  subtitle: 'Гепатология',
  address: 'Бишкек, ул. Токтогула, 1',
  phone: '+996 555 000 000',
  licenseNo: 'ЛО-123',
);

/// 03.12.2026 14:35 по Бишкеку = 08:35 UTC.
final _at = DateTime.utc(2026, 12, 3, 8, 35);

Payment _payment({
  String id = 'abcDEF123xyz789',
  List<PaymentItem> items = const <PaymentItem>[
    PaymentItem(service: 'Приём гепатолога', price: 1000),
  ],
  num? total,
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  num? refundedAmount,
  String? fiscalNumber,
  String? fiscalRefundNumber,
  String? overrideReason,
  String? refundReason,
  DateTime? refundedAt,
  String? refundDay,
  String? invoiceId,
}) => Payment(
  id: id,
  patientName: 'Асанова Айгуль Бакытовна',
  mrn: '000123',
  items: items,
  total: total ?? items.fold<num>(0, (s, i) => s + i.subtotal),
  method: method,
  splits: splits,
  status: status,
  day: '2026-12-03',
  createdAt: _at,
  createdBy: 'u1',
  refundedAmount: refundedAmount,
  fiscalNumber: fiscalNumber,
  fiscalRefundNumber: fiscalRefundNumber,
  overrideReason: overrideReason,
  refundReason: refundReason,
  refundedAt: refundedAt,
  refundDay: refundDay,
  invoiceId: invoiceId,
);

List<String> _text(ReceiptDoc d) => receiptText(d, _brand).allText;

bool _mentionsKkm(ReceiptDoc d) => _text(d).any((t) => t.contains('ККМ'));

pw.Font _font() {
  final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
  return pw.Font.ttf(ByteData.view(bytes.buffer));
}

/// Собирает PDF и ловит предупреждения библиотеки: встроенный шрифт без
/// кириллицы печатает «has no Unicode support» и рисует квадраты.
Future<(ReceiptPdf, List<String>)> _build(
  ReceiptDoc d, {
  ReceiptPaper paper = ReceiptPaper.roll80,
  int copies = 1,
}) async {
  final printed = <String>[];
  final pdf = await runZoned(
    () => buildReceiptPdf(
      d,
      brand: _brand,
      font: _font(),
      paper: paper,
      copies: copies,
    ),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => printed.add(line),
    ),
  );
  return (pdf, printed);
}

double _mmOf(double points) => points / PdfPageFormat.mm;

void main() {
  group('содержание чека', () {
    test('шапка, номер от id платежа, время по Бишкеку, кассир, пациент', () {
      final d = receiptOfPayment(_payment(), kkmOn: false, cashier: 'Иванова');
      final t = receiptText(d, _brand);
      expect(t.header, contains('Медицинский центр «Цадмир»'));
      expect(t.header, contains('Бишкек, ул. Токтогула, 1'));
      expect(t.header, contains('Тел.: +996 555 000 000'));
      expect(t.title, 'ЧЕК ОБ ОПЛАТЕ');
      final all = t.allText;
      // Номер — хвост id, не выдуманная сквозная нумерация; полный id внизу.
      expect(all, contains('Чек №: XYZ789'));
      expect(all, contains('ID платежа: abcDEF123xyz789'));
      expect(all, contains('Дата: 03.12.2026 14:35'));
      expect(all, contains('Кассир: Иванова'));
      expect(all, contains('Пациент: Асанова Айгуль Бакытовна'));
      expect(all, contains('Карта №: 000123'));
      expect(all, contains('К оплате: ${cashMoney(1000)}'));
      expect(all, contains('Оплачено: Наличные: ${cashMoney(1000)}'));
      expect(t.license, 'Лицензия № ЛО-123');
    });

    test(
      'время по Бишкеку, а не по часам устройства; нет момента — словами',
      () {
        expect(
          receiptMoment(DateTime.utc(2026, 12, 3, 20, 5), ''),
          '04.12.2026 02:05',
        );
        expect(
          receiptMoment(null, '2026-12-03'),
          '03.12.2026 (время не записано)',
        );
        expect(receiptMoment(null, ''), 'дата не записана');
        expect(receiptShortNo('ab'), 'AB');
        expect(receiptShortNo(''), '—');
      },
    );

    test(
      'модуль ККМ выключен — «Не является фискальным чеком», о ККМ ни слова',
      () {
        // Номер ККМ мог остаться у платежа с тех пор, как модуль был включён:
        // на чеке клиники без аппарата он всё равно не печатается.
        final d = receiptOfPayment(
          _payment(fiscalNumber: '000777'),
          kkmOn: false,
          cashier: 'Иванова',
        );
        expect(_text(d), contains(kReceiptNotFiscal));
        expect(_mentionsKkm(d), isFalse);
      },
    );

    test('зеркало: модуль ККМ включён и номер привязан — «Чек ККМ № …»', () {
      final d = receiptOfPayment(
        _payment(fiscalNumber: ' 000777 '),
        kkmOn: true,
        cashier: 'Иванова',
      );
      expect(_text(d), contains('Чек ККМ № 000777'));
      // Сама бумага программы фискальным чеком не становится.
      expect(_text(d), contains(kReceiptNotFiscal));
    });

    test('модуль включён, номера нет — номера и не выдумываем', () {
      final d = receiptOfPayment(_payment(), kkmOn: true, cashier: 'Иванова');
      expect(_mentionsKkm(d), isFalse);
      expect(_text(d), contains(kReceiptNotFiscal));
    });

    test('скидка: по строке, сумма без скидки, скидка, к оплате', () {
      final d = receiptOfPayment(
        _payment(
          items: const <PaymentItem>[
            PaymentItem(
              service: 'Фиброскан',
              price: 1500,
              qty: 2,
              discount: 300,
            ),
            PaymentItem(service: 'Приём', price: 800),
          ],
        ),
        kkmOn: false,
        cashier: 'Иванова',
      );
      final t = receiptText(d, _brand);
      final fib = t.items.first;
      expect(fib.qtyPrice, '2 × ${cashMoney(1500)}');
      expect(fib.discount, '−${cashMoney(300)}');
      expect(fib.sum, cashMoney(2700));
      expect(t.items.last.discount, isNull);
      expect(t.allText, contains('Сумма без скидки: ${cashMoney(3800)}'));
      expect(t.allText, contains('Скидка: −${cashMoney(300)}'));
      expect(t.allText, contains('К оплате: ${cashMoney(3500)}'));
    });

    test('без скидки строки «Скидка» нет', () {
      final d = receiptOfPayment(_payment(), kkmOn: false, cashier: 'Иванова');
      expect(_text(d).where((s) => s.startsWith('Скидка')), isEmpty);
      expect(_text(d).where((s) => s.startsWith('Сумма без скидки')), isEmpty);
    });

    test('смешанная оплата — разбивка по способам', () {
      final d = receiptOfPayment(
        _payment(
          items: const <PaymentItem>[PaymentItem(service: 'УЗИ', price: 1000)],
          method: kPayMixed,
          splits: const <String, num>{kPayCash: 400, kPayCard: 600},
        ),
        kkmOn: false,
        cashier: 'Иванова',
      );
      final all = _text(d);
      expect(all, contains('Оплата смешанная: '));
      expect(all, contains('Наличные: ${cashMoney(400)}'));
      expect(all, contains('Карта: ${cashMoney(600)}'));
    });

    test('возвращён частично — пометка, а не действующий чек', () {
      final d = receiptOfPayment(
        _payment(refundedAmount: 300),
        kkmOn: false,
        cashier: 'Иванова',
      );
      expect(
        receiptText(d, _brand).refundBanner,
        'ВОЗВРАЩЁН частично:\n${cashMoney(300)} из ${cashMoney(1000)},\n'
        'оплачено ${cashMoney(700)}',
      );
    });

    test('возвращён полностью — новая и старая схема', () {
      final fresh = receiptOfPayment(
        _payment(refundedAmount: 1000, status: kPayRefunded),
        kkmOn: false,
        cashier: 'Иванова',
      );
      expect(
        receiptText(fresh, _brand).refundBanner,
        'ВОЗВРАЩЁН полностью:\n${cashMoney(1000)}',
      );
      final legacy = receiptOfPayment(
        _payment(status: kPayRefunded),
        kkmOn: false,
        cashier: 'Иванова',
      );
      expect(
        receiptText(legacy, _brand).refundBanner,
        'ВОЗВРАЩЁН полностью:\n${cashMoney(1000)}',
      );
      // Действующий — без пометки.
      final paid = receiptOfPayment(_payment(), kkmOn: false, cashier: 'И');
      expect(receiptText(paid, _brand).refundBanner, isNull);
    });

    test(
      'исключение «без смены»: чек обычный, причина пациенту не печатается',
      () {
        final d = receiptOfPayment(
          _payment(overrideReason: 'ККМ сломана, смену не открыть'),
          kkmOn: false,
          cashier: 'Иванова',
        );
        expect(_text(d).join(' '), isNot(contains('ККМ сломана')));
        expect(_text(d).join(' '), isNot(contains('без смены')));
        expect(receiptText(d, _brand).title, 'ЧЕК ОБ ОПЛАТЕ');
      },
    );

    test('оплата долга — подписана', () {
      final d = receiptOfPayment(
        _payment(invoiceId: 'inv1'),
        kkmOn: false,
        cashier: 'Иванова',
      );
      expect(_text(d), contains('Оплата долга по счёту'));
    });

    test(
      'чек возврата (новая схема): сумма и способы, причина не печатается',
      () {
        final p = _payment(
          items: const <PaymentItem>[PaymentItem(service: 'УЗИ', price: 1000)],
          method: kPayMixed,
          splits: const <String, num>{kPayCash: 400, kPayCard: 600},
          refundedAmount: 300,
        );
        final r = PaymentRefund(
          id: 'refund0001',
          paymentId: p.id,
          amount: 300,
          amounts: const MethodAmounts(cash: 300),
          reason: 'Пациент передумал',
          refundDay: '2026-12-04',
          createdAt: DateTime.utc(2026, 12, 4, 4, 0),
          createdBy: 'u2',
        );
        final d = receiptOfRefund(
          p,
          refund: r,
          kkmOn: false,
          cashier: 'Петрова',
        );
        final t = receiptText(d, _brand);
        expect(t.title, 'ЧЕК ВОЗВРАТА');
        expect(t.refundBanner, isNull);
        expect(t.items, isEmpty);
        expect(
          t.allText,
          contains('Возврат по чеку №: ${receiptShortNo(p.id)}'),
        );
        expect(t.allText, contains('Чек от: 03.12.2026 14:35'));
        expect(t.allText, contains('Дата возврата: 04.12.2026 10:00'));
        expect(t.allText, contains('Кассир: Петрова'));
        expect(t.allText, contains('Сумма чека: ${cashMoney(1000)}'));
        expect(t.allText, contains('Возвращено: ${cashMoney(300)}'));
        expect(t.allText, contains('Возвращено: Наличные: ${cashMoney(300)}'));
        expect(t.allText, contains('ID возврата: refund0001'));
        expect(t.allText.join(' '), isNot(contains('передумал')));
        expect(_mentionsKkm(d), isFalse);
      },
    );

    test(
      'чек возврата старой схемы: вся сумма, номер ККМ возврата при модуле',
      () {
        final p = _payment(
          status: kPayRefunded,
          refundedAt: DateTime.utc(2026, 12, 3, 10, 0),
          refundDay: '2026-12-03',
          fiscalRefundNumber: 'В-15',
        );
        final on = receiptOfRefund(p, kkmOn: true, cashier: 'Петрова');
        expect(_text(on), contains('Возвращено: ${cashMoney(1000)}'));
        expect(_text(on), contains('Чек ККМ возврата № В-15'));
        expect(_text(on), contains('Дата возврата: 03.12.2026 16:00'));
        final off = receiptOfRefund(p, kkmOn: false, cashier: 'Петрова');
        expect(_mentionsKkm(off), isFalse);
      },
    );

    test('образец — помечен ОБРАЗЕЦ и не выдаёт себя за чек', () {
      final d = sampleReceipt(kkmOn: false, now: _at);
      final t = receiptText(d, _brand);
      expect(t.sampleBanner, kReceiptSampleBanner);
      expect(t.allText, isNot(contains(kReceiptNotFiscal)));
      expect(t.footer, isEmpty);
      // Числа образца сходятся сами с собой: строки = итог = разбивка.
      expect(d.lines.fold<num>(0, (s, l) => s + l.subtotal), d.total);
      expect(d.amounts.total, d.total);
    });
  });

  group('вёрстка PDF', () {
    test(
      'лента 80 мм: ширина 80, текст в печатной зоне 72, высота по содержимому',
      () async {
        final d = receiptOfPayment(
          _payment(),
          kkmOn: false,
          cashier: 'Иванова',
        );
        final (pdf, printed) = await _build(d);
        expect(String.fromCharCodes(pdf.bytes.take(5)), '%PDF-');
        final page = pdf.firstPage;
        expect(_mmOf(page.width), closeTo(80, 0.01));
        expect(_mmOf(page.availableWidth), closeTo(72, 0.01));
        // Короткий чек — короткая лента, а не метр пустой бумаги.
        expect(page.height.isFinite, isTrue);
        expect(_mmOf(page.height), lessThan(200));
        expect(_mmOf(page.height), greaterThan(60));
        // Кириллица — своим шрифтом: встроенный печатал бы квадраты.
        expect(printed.where((l) => l.contains('Unicode')), isEmpty);
      },
    );

    test(
      'лента 58 мм: печатная зона 48 мм; длинные названия переносятся',
      () async {
        final short = receiptOfPayment(_payment(), kkmOn: false, cashier: 'И');
        final long = receiptOfPayment(
          _payment(
            items: <PaymentItem>[
              for (var i = 0; i < 6; i++)
                PaymentItem(
                  service:
                      'Комплексное ультразвуковое исследование органов брюшной '
                      'полости с эластографией печени, позиция $i',
                  price: 2500,
                  discount: i.isEven ? 250 : 0,
                ),
            ],
          ),
          kkmOn: false,
          cashier: 'Иванова',
        );
        final (a, printedA) = await _build(short, paper: ReceiptPaper.roll58);
        final (b, printedB) = await _build(long, paper: ReceiptPaper.roll58);
        expect(_mmOf(a.firstPage.width), closeTo(58, 0.01));
        expect(_mmOf(a.firstPage.availableWidth), closeTo(48, 0.01));
        // Лента удлиняется с содержимым — ничего не обрезано по высоте.
        expect(b.firstPage.height, greaterThan(a.firstPage.height + 100));
        expect(
          [...printedA, ...printedB].where((l) => l.contains('Unicode')),
          isEmpty,
        );
      },
    );

    test(
      'A4: лист A4, длинный чек — на нескольких страницах без сбоя',
      () async {
        final many = receiptOfPayment(
          _payment(
            items: <PaymentItem>[
              for (var i = 0; i < 80; i++)
                PaymentItem(service: 'Анализ крови № $i', price: 300 + i),
            ],
          ),
          kkmOn: true,
          cashier: 'Иванова',
        );
        final (pdf, printed) = await _build(many, paper: ReceiptPaper.a4);
        expect(_mmOf(pdf.firstPage.width), closeTo(210, 0.5));
        expect(_mmOf(pdf.firstPage.height), closeTo(297, 0.5));
        expect(pdf.pages.length, greaterThan(1));
        expect(printed.where((l) => l.contains('Unicode')), isEmpty);
      },
    );

    test(
      'две копии — две страницы (драйвер ленты режет по странице)',
      () async {
        final d = receiptOfPayment(_payment(), kkmOn: false, cashier: 'И');
        final (one, _) = await _build(d);
        final (two, _) = await _build(d, copies: 2);
        expect(one.pages, hasLength(1));
        expect(two.pages, hasLength(2));
        expect(two.pages[1].height, two.pages[0].height);
      },
    );

    test('все виды чека собираются во всех форматах', () async {
      final p = _payment(
        method: kPayMixed,
        splits: const <String, num>{kPayCash: 400, kPayCard: 600},
        refundedAmount: 300,
        fiscalNumber: '1',
      );
      final r = PaymentRefund(
        id: 'r1',
        paymentId: p.id,
        amount: 300,
        amounts: const MethodAmounts(cash: 300),
        reason: 'x',
        refundDay: '2026-12-03',
      );
      final docs = <ReceiptDoc>[
        receiptOfPayment(p, kkmOn: true, cashier: 'И'),
        receiptOfRefund(p, refund: r, kkmOn: true, cashier: 'И'),
        sampleReceipt(kkmOn: false, now: _at),
      ];
      for (final d in docs) {
        for (final paper in ReceiptPaper.values) {
          final (pdf, printed) = await _build(d, paper: paper);
          expect(pdf.bytes.length, greaterThan(1000), reason: '$paper');
          expect(printed.where((l) => l.contains('Unicode')), isEmpty);
        }
      }
    });

    test('имя файла: чек, чек возврата, образец', () {
      final p = _payment();
      expect(
        receiptFileName(receiptOfPayment(p, kkmOn: false, cashier: 'И')),
        'Чек_${receiptShortNo(p.id)}',
      );
      expect(
        receiptFileName(
          receiptOfRefund(
            _payment(status: kPayRefunded),
            kkmOn: false,
            cashier: 'И',
          ),
        ),
        'Чек_возврата_${receiptShortNo(p.id)}',
      );
      expect(receiptFileName(sampleReceipt(kkmOn: false)), 'Образец_чека');
    });
  });
}
