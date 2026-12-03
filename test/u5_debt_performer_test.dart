import 'dart:io';
import 'dart:math';

import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель U, волна 5, RV-CASHIER-3. Услуги, оплаченные через «Долги»,
// никогда не попадали в выработку врача: счёт создавался без исполнителя
// (выбор «Кто оказал услуги» перед «В долг» молча отбрасывался), а оплата
// долга шла одной безымянной строкой. Врач со ставкой 30 % за фиброскан на
// 5000, оплаченный долгом в две части, недополучал 1500 сом — и исправить
// это было нечем: начисление за период делается один раз.

const _label = 'Оплата по счёту от 01.12.2026';

Invoice _invoice(List<PaymentItem> items) => Invoice(
  id: 'inv1',
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  status: kInvoiceOpen,
  day: '2026-12-01',
);

Payment _pay(
  String id,
  List<PaymentItem> items, {
  String? invoiceId,
  num? refunded,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: kPayPaid,
  day: '2026-12-02',
  invoiceId: invoiceId,
  refundedAmount: refunded,
);

num _sum(List<PaymentItem> items) =>
    items.fold<num>(0, (s, i) => s + i.subtotal);

void main() {
  group('withPerformer — «Кто оказал услуги» для чека и счёта', () {
    const items = <PaymentItem>[
      PaymentItem(service: 'Фиброскан', price: 5000, serviceId: 's1'),
      PaymentItem(service: 'Приём', price: 1500, qty: 2, discount: 300),
    ];

    test('исполнитель проставляется всем строкам, суммы не меняются', () {
      final out = withPerformer(
        items,
        performerId: 'doc',
        performerName: 'Асанова',
      );
      expect(out.map((i) => i.performerId), everyElement('doc'));
      expect(out.map((i) => i.performerName), everyElement('Асанова'));
      expect(_sum(out), _sum(items));
      expect(out[0].serviceId, 's1');
      expect(out[1].discount, 300);
      expect(out[1].qty, 2);
    });

    test('зеркало: без выбора — строки как есть, исполнителя не угадываем', () {
      final out = withPerformer(items, performerId: null);
      expect(out.map((i) => i.performerId), everyElement(isNull));
      expect(_sum(out), _sum(items));
    });

    test('ФИО прежнего исполнителя не остаётся при новом id', () {
      final out = withPerformer(const <PaymentItem>[
        PaymentItem(
          service: 'Приём',
          price: 100,
          performerId: 'old',
          performerName: 'Прежний',
        ),
      ], performerId: 'new');
      expect(out.single.performerId, 'new');
      expect(out.single.performerName, isNull);
    });
  });

  group('invoicePaymentItems — оплата долга по строкам счёта', () {
    test('сценарий находки: один врач, две части по 2500 — обе его', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(
          service: 'Фиброскан',
          price: 5000,
          performerId: 'doc',
          performerName: 'Асанова',
        ),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 2500,
        label: _label,
      );
      expect(part, hasLength(1));
      expect(part.single.performerId, 'doc');
      expect(part.single.performerName, 'Асанова');
      expect(part.single.subtotal, 2500);
      expect(part.single.service, contains('Фиброскан'));
      expect(part.single.service, startsWith(_label));

      // Выработка: обе оплаты — врачу, 30 % от 5000 = 1500.
      final e = earningsByPerformer(
        payments: <Payment>[
          _pay('p1', part, invoiceId: 'inv1'),
          _pay('p2', part, invoiceId: 'inv1'),
        ],
        rateOf: (_) => 30,
      ).single;
      expect(e.revenue, 5000);
      expect(e.accrued, 1500);
      // Две части одного фиброскана — не две услуги.
      expect(e.itemsCount, 0);
      expect(e.debtPayments, 2);
      final un = unassignedRevenue(<Payment>[
        _pay('p1', part, invoiceId: 'inv1'),
      ]);
      expect(un.revenue, 0);
      expect(un.checks, 0);
    });

    test('два врача: доля каждого пропорциональна его строке', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Фиброскан', price: 3000, performerId: 'a'),
        PaymentItem(service: 'Приём', price: 2000, performerId: 'b'),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 2500,
        label: _label,
      );
      expect(part.map((i) => i.performerId), <String>['a', 'b']);
      expect(part.map((i) => i.subtotal), <num>[1500, 1000]);
    });

    test(
      'сумма долей равна сумме оплаты ТОЧНО (правила сверяют paid_amount)',
      () {
        final inv = _invoice(const <PaymentItem>[
          PaymentItem(service: 'А', price: 1000, performerId: 'a'),
          PaymentItem(service: 'Б', price: 1000, performerId: 'b'),
          PaymentItem(service: 'В', price: 1000, performerId: 'c'),
        ]);
        final part = invoicePaymentItems(
          invoice: inv,
          amount: 1000,
          label: _label,
        );
        // 333 + 333 + 333 = 999; остаток — в крупнейшую (при равных — первую).
        expect(part.map((i) => i.subtotal), <num>[334, 333, 333]);
        expect(_sum(part) == 1000, isTrue);
      },
    );

    test('свойство: целая оплата — точная сумма, без отрицательных долей', () {
      final rnd = Random(42);
      for (var n = 0; n < 500; n++) {
        final lines = <PaymentItem>[
          for (var k = 0; k < 1 + rnd.nextInt(5); k++)
            PaymentItem(
              service: 'У$k',
              price: 50 + rnd.nextInt(20000),
              qty: 1 + rnd.nextInt(3),
              discount: rnd.nextBool() ? rnd.nextInt(40) : 0,
              performerId: rnd.nextInt(4) == 0 ? null : 'd${rnd.nextInt(3)}',
            ),
        ];
        if (lines.every((l) => l.performerId == null)) continue;
        final inv = _invoice(lines);
        final amount = 1 + rnd.nextInt(inv.total.toInt());
        final part = invoicePaymentItems(
          invoice: inv,
          amount: amount,
          label: _label,
        );
        expect(_sum(part) == amount, isTrue, reason: '$amount ≠ ${_sum(part)}');
        expect(part.every((i) => i.subtotal > 0), isTrue);
        expect(
          part.every((i) => i.subtotal == i.subtotal.roundToDouble()),
          isTrue,
        );
      }
    });

    test('сумма с тыйынами — доли в тыйынах, сумма в пределах полтыйына', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'А', price: 600, performerId: 'a'),
        PaymentItem(service: 'Б', price: 400, performerId: 'b'),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 100.55,
        label: _label,
      );
      expect((_sum(part) - 100.55).abs() < 0.005, isTrue);
      for (final i in part) {
        expect(
          ((i.subtotal * 100) - (i.subtotal * 100).round()).abs() < 1e-6,
          isTrue,
        );
      }
    });

    test('строка без исполнителя остаётся без исполнителя', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Фиброскан', price: 4000, performerId: 'a'),
        PaymentItem(service: 'Анализ', price: 1000),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 5000,
        label: _label,
      );
      expect(part.map((i) => i.performerId), <String?>['a', null]);
      final un = unassignedRevenue(<Payment>[
        _pay('p1', part, invoiceId: 'inv1'),
      ]);
      expect(un.revenue, 1000);
      expect(un.debtRevenue, 1000);
      expect(un.debtChecks, 1);
    });

    test('строка со скидкой 100 % доли не получает', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Приём', price: 1000, performerId: 'a'),
        PaymentItem(
          service: 'Консультация',
          price: 500,
          discount: 500,
          performerId: 'b',
        ),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 600,
        label: _label,
      );
      expect(part.single.performerId, 'a');
      expect(part.single.subtotal, 600);
    });

    test('зеркало: старый счёт без исполнителя — одна строка, как раньше', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Фиброскан', price: 3000),
        PaymentItem(service: 'Приём', price: 2000),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 2500,
        label: _label,
      );
      expect(part, hasLength(1));
      expect(part.single.service, _label);
      expect(part.single.subtotal, 2500);
      expect(part.single.performerId, isNull);
    });

    test('зеркало: счёт без строк — одна строка на всю сумму', () {
      final inv = _invoice(const <PaymentItem>[]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 700,
        label: _label,
      );
      expect(part.single.service, _label);
      expect(part.single.subtotal, 700);
    });
  });

  group('выработка на долях: частичные возвраты', () {
    test('частичный возврат доли — пропорционально, как у прямой продажи', () {
      final inv = _invoice(const <PaymentItem>[
        PaymentItem(service: 'Фиброскан', price: 3000, performerId: 'a'),
        PaymentItem(service: 'Приём', price: 2000, performerId: 'b'),
      ]);
      final part = invoicePaymentItems(
        invoice: inv,
        amount: 2500,
        label: _label,
      );
      final e = earningsByPerformer(
        payments: <Payment>[_pay('p1', part, invoiceId: 'inv1', refunded: 500)],
        rateOf: (_) => 10,
      );
      final byId = {for (final x in e) x.performerId: x};
      expect(byId['a']!.revenue, 1200);
      expect(byId['b']!.revenue, 800);
      expect(byId['a']!.partialRefundChecks, 1);
      expect(byId['b']!.debtPayments, 1);
    });

    test('полностью возвращённая оплата долга в выработку не идёт', () {
      final part = invoicePaymentItems(
        invoice: _invoice(const <PaymentItem>[
          PaymentItem(service: 'Фиброскан', price: 5000, performerId: 'a'),
        ]),
        amount: 2500,
        label: _label,
      );
      final e = earningsByPerformer(
        payments: <Payment>[
          _pay('p1', part, invoiceId: 'inv1', refunded: 2500),
        ],
        rateOf: (_) => 10,
      );
      expect(e, isEmpty);
    });

    test('зеркало: прямая продажа по-прежнему считает услуги', () {
      final e = earningsByPerformer(
        payments: <Payment>[
          _pay('p1', const <PaymentItem>[
            PaymentItem(service: 'Приём', price: 500, qty: 2, performerId: 'a'),
          ]),
        ],
        rateOf: (_) => 10,
      ).single;
      expect(e.itemsCount, 2);
      expect(e.debtPayments, 0);
      expect(e.revenue, 1000);
    });
  });

  group('«Выработка»: честный текст о выручке без исполнителя', () {
    String money(num v) => '$v сом';

    test('все без исполнителя — оплаты долгов: не «не был выбран»', () {
      final t = unassignedRevenueNote(
        revenue: 5000,
        checks: 2,
        debtRevenue: 5000,
        debtChecks: 2,
        money: money,
      );
      expect(t, contains('оплаты долгов по счетам, где специалист не указан'));
      expect(t, isNot(contains('не был выбран')));
    });

    test('смесь: названа доля долгов и остальное', () {
      final t = unassignedRevenueNote(
        revenue: 7000,
        checks: 3,
        debtRevenue: 5000,
        debtChecks: 2,
        money: money,
      );
      expect(t, contains('5000 сом в 2 чеках'));
      expect(t, contains('оплаты долгов по счетам, где специалист не указан'));
      expect(t, contains('не был выбран'));
    });

    test('разбивка неизвестна — названы обе причины', () {
      final t = unassignedRevenueNote(revenue: 100, checks: 1, money: money);
      expect(t, contains('не был выбран при оплате'));
      expect(t, contains('не указан в счёте'));
    });

    test('зеркало: долгов нет — прежняя причина', () {
      final t = unassignedRevenueNote(
        revenue: 100,
        checks: 1,
        debtRevenue: 0,
        debtChecks: 0,
        money: money,
      );
      expect(t, contains('при оплате специалист не был выбран'));
      expect(t, isNot(contains('оплаты долгов по счетам')));
    });

    test('прямая продажа без исполнителя — не долг', () {
      final un = unassignedRevenue(<Payment>[
        _pay('p1', const <PaymentItem>[PaymentItem(service: 'А', price: 300)]),
        _pay('p2', const <PaymentItem>[
          PaymentItem(service: _label, price: 200),
        ], invoiceId: 'inv1'),
      ]);
      expect(un.revenue, 500);
      expect(un.checks, 2);
      expect(un.debtRevenue, 200);
      expect(un.debtChecks, 1);
    });
  });

  group('сторож: экраны пользуются этим', () {
    String src(String p) => File(p).readAsStringSync();

    test('«В долг» передаёт строки с исполнителем', () {
      final s = src('lib/features/payments/presentation/payments_screen.dart');
      final at = s.indexOf('Future<void> _invoice()');
      expect(at, isNonNegative);
      final body = s.substring(at, s.indexOf('Future<void> _save()', at));
      expect(body, contains('items: _itemsWithPerformer()'));
      expect(body, isNot(contains('items: _items,')));
      // «Провести» — тем же помощником.
      final save = s.substring(s.indexOf('Future<void> _save()'));
      expect(save, contains('_itemsWithPerformer()'));
    });

    test('оплата долга раскладывается по строкам счёта', () {
      final s = src('lib/features/payments/presentation/debts_screen.dart');
      expect(s, contains('items: invoicePaymentItems('));
      expect(s, contains('invoice: fresh.invoice'));
    });

    test('«Выработка» не винит кассу в долгах', () {
      final s = src('lib/features/payroll/presentation/payroll_screen.dart');
      expect(s, contains('unassignedRevenueNote('));
      expect(s, isNot(contains("'никому не зачтена — при оплате специалист")));
      expect(s, contains('e.debtPayments'));
    });
  });
}
