import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/widgets/pay_method_selector.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart'
    show kMoneyDecimalsMessage;
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_pay_options.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/reception/presentation/reception_pay_options.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

// Фаза 4б «Ибн Сина», K5 и K2: скидка, оплата несколькими способами и
// (за выключателем) часть оплаты в окне оплаты Регистратуры.
//
// Главное для живой клиники: у «Цадмир (основная)» (модуля lab_reception
// нет) и пока клиника сессии неизвестна окно — прежнее, и платёж уходит
// ровно прежним: тот же способ, те же строки, без разбивки и основания.

/// Регистратор с правом оплаты И правом скидки (`payments.discount`).
const _withDiscount = AuthUser(
  id: 'u1',
  email: 'r@c.kg',
  fullName: 'Ресепшен',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'visits.create',
    'visits.read',
    'visits.update',
    'payments.read',
    'payments.create',
    'payments.discount',
    'services.read',
  ],
);

/// «Ибн Сина»: все модули, в том числе lab_reception и «Долги».
Clinic _ibnSina({
  String id = kClinicId,
  String receptionPayment = kReceptionPayCashier,
}) => Clinic(
  id: id,
  name: 'Ибн Сина',
  type: 'hepatology',
  subtitle: 'Лаборатория',
  modules: kAllModules.toSet(),
  receptionPayment: receptionPayment,
);

const _lab = ReferralKind(id: 'c1__lab', key: 'lab', name: 'Анализы');

const _labServices = <ServiceItem>[
  ServiceItem(id: 's-oak', name: 'ОАК', price: 300, referral: 'lab'),
  ServiceItem(id: 's-glu', name: 'Глюкоза крови', price: 200, referral: 'lab'),
];

/// Неоплаченное посещение из двух анализов (300 + 200), записанное в смену.
const _multi = Visit(
  id: 'v-multi',
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceName: 'ОАК, Глюкоза крови',
  servicePrice: 500,
  status: kVisitAwaitingPayment,
  queueNumber: 3,
  day: '2026-12-03',
  registerId: 'reg1',
  items: <VisitItem>[
    VisitItem(serviceId: 's-oak', name: 'ОАК', price: 300),
    VisitItem(serviceId: 's-glu', name: 'Глюкоза крови', price: 200),
  ],
);

/// Прежний приём «Цадмир» с одной услугой.
const _single = Visit(
  id: 'v-old',
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceId: 'svc-fib',
  serviceName: 'Фиброскан',
  servicePrice: 2500,
  status: kVisitAwaitingPayment,
  day: '2026-12-03',
  registerId: 'reg1',
);

/// Платежи, которые запоминают ещё и разбивку и основание скидки.
class _Payments extends FakePayments {
  final full = <Map<String, Object?>>[];

  @override
  Future<Payment> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    required String method,
    Map<String, num>? splits,
    String? note,
    String? fiscalNumber,
    String? discountReason,
    String? invoiceId,
    String? paymentId,
    String? overrideReason,
    void Function(Object error)? onRejectedLater,
    VisitDebt? visitDebt,
  }) {
    full.add(<String, Object?>{
      'method': method,
      'splits': splits,
      'discount_reason': discountReason,
      'items': items,
      'visit_debt': visitDebt,
    });
    return super.create(
      patientId: patientId,
      patientName: patientName,
      mrn: mrn,
      visitId: visitId,
      items: items,
      method: method,
      splits: splits,
      note: note,
      fiscalNumber: fiscalNumber,
      discountReason: discountReason,
      invoiceId: invoiceId,
      paymentId: paymentId,
      overrideReason: overrideReason,
      onRejectedLater: onRejectedLater,
    );
  }
}

PaymentItem _line(String id, String name, num price, {int qty = 1}) =>
    PaymentItem(serviceId: id, service: name, price: price, qty: qty);

num _sum(Iterable<PaymentItem> l, num Function(PaymentItem) f) =>
    l.fold<num>(0, (s, i) => s + f(i));

void main() {
  group('K2 — сторож выключателя', () {
    test('kVisitPartialPaymentEnabled включён интеграцией фазы 4б: замер '
        'правил — «да», пакет «платёж + счёт + посещение» подключён', () {
      // Включил интегратор по замеру (docs/ibn_sina/budget.md, «Фаза 4б»:
      // ни один прежний денежный путь запаса не потерял) вместе с пакетом
      // записи (PaymentsRepository.create, visitDebt). Выключить — править
      // этот тест сознательно.
      expect(kVisitPartialPaymentEnabled, isTrue);
    });

    test('без выключателя переключателя нет ни при каких условиях', () {
      for (final multi in <bool>[true, false]) {
        for (final debts in <bool>[true, false]) {
          for (final pid in <String?>['pat1', null, ' ']) {
            expect(
              visitPartialPaymentAvailable(
                enabled: false,
                multi: multi,
                debtsOn: debts,
                patientId: pid,
              ),
              isFalse,
            );
          }
        }
      }
    });

    test('с выключателем — только lab_reception + «Долги» + карта', () {
      bool on({bool multi = true, bool debts = true, String? pid = 'pat1'}) =>
          visitPartialPaymentAvailable(
            enabled: true,
            multi: multi,
            debtsOn: debts,
            patientId: pid,
          );
      expect(on(), isTrue);
      expect(on(multi: false), isFalse, reason: '«Цадмир» — без модуля');
      expect(on(debts: false), isFalse, reason: 'долг — это счёт');
      expect(on(pid: null), isFalse, reason: 'долг без карты некому');
      expect(on(pid: '  '), isFalse);
    });

    test('частичная оплата: платёж — часть, остаток — строки счёта; '
        'вместе — ровно цена', () {
      final r = visitPayRequest(
        <PaymentItem>[_line('a', 'ОАК', 300), _line('b', 'Глюкоза', 200)],
        method: kPayCash,
        options: const ReceptionPayOptions(payNow: 350),
      );
      expect(r.total, 350);
      expect(r.method, kPayCash);
      expect(r.debt, isNotNull);
      expect(_sum(r.debt!, (i) => i.subtotal), 150);
      expect(
        _sum(r.items, (i) => i.gross) + _sum(r.debt!, (i) => i.subtotal),
        500,
      );
      // Без части — остатка нет (вся «Цадмир»).
      final full = visitPayRequest(<PaymentItem>[
        _line('a', 'ОАК', 300),
      ], method: kPayCash);
      expect(full.debt, isNull);
    });

    test('часть не больше нуля или не меньше суммы — отказ словами, не '
        '«меньший платёж»', () {
      for (final now in <num>[0, 500, 600]) {
        expect(
          () => visitPayRequest(
            <PaymentItem>[_line('a', 'ОАК', 300), _line('b', 'Глюкоза', 200)],
            method: kPayCash,
            options: ReceptionPayOptions(payNow: now),
          ),
          throwsA(
            isA<PaymentException>().having(
              (e) => e.message,
              'message',
              kPayPartialBad,
            ),
          ),
          reason: '$now',
        );
      }
    });
  });

  group('«оплата при регистрации»: скидка и способы — через окно', () {
    test('только payNow с отметкой уходит в окно; остальное — как было', () {
      expect(
        registrationPayModeFor(RegistrationPayment.payNow, viaWindow: true),
        RegistrationPayment.viaQueue,
      );
      for (final m in RegistrationPayment.values) {
        expect(registrationPayModeFor(m, viaWindow: false), m);
      }
      expect(
        registrationPayModeFor(RegistrationPayment.byCashier, viaWindow: true),
        RegistrationPayment.byCashier,
        reason: 'без права оплаты окна нет — оплату примет кассир',
      );
      expect(
        registrationPayModeFor(RegistrationPayment.viaQueue, viaWindow: true),
        RegistrationPayment.viaQueue,
      );
    });
  });

  group('скидка по строкам', () {
    test('поровну не делится — сумма долей ровно скидка, в целых сомах', () {
      final items = <PaymentItem>[
        _line('a', 'А', 300),
        _line('b', 'Б', 300),
        _line('c', 'В', 300),
      ];
      final out = spreadVisitDiscount(items, 100);
      expect(out.map((i) => i.discount), <num>[34, 33, 33]);
      expect(_sum(out, (i) => i.discount), 100);
      expect(_sum(out, (i) => i.gross), 900, reason: 'до скидки — как было');
      for (var k = 0; k < out.length; k++) {
        expect(out[k].serviceId, items[k].serviceId);
        expect(out[k].discount <= out[k].gross, isTrue);
      }
    });

    test('пропорционально стоимости; тыйыны — только если они есть', () {
      final out = spreadVisitDiscount(<PaymentItem>[
        _line('a', 'А', 300),
        _line('b', 'Б', 200),
      ], 10.5);
      expect(out.map((i) => i.discount), <num>[6.3, 4.2]);
      expect(_sum(out, (i) => i.subtotal), closeTo(489.5, 0.001));
    });

    test('строка с количеством: доля — от строки целиком', () {
      final out = spreadVisitDiscount(<PaymentItem>[
        _line('a', 'А', 100),
        _line('b', 'Б', 200, qty: 2),
      ], 50);
      expect(out.map((i) => i.discount), <num>[10, 40]);
    });

    test('без скидки — те же строки; отрицательная или больше итога — нет', () {
      final items = <PaymentItem>[_line('a', 'А', 300)];
      expect(spreadVisitDiscount(items, 0).single, same(items.single));
      expect(() => spreadVisitDiscount(items, -1), throwsArgumentError);
      expect(() => spreadVisitDiscount(items, 301), throwsArgumentError);
    });

    test('процент — до сома, как в «Кассе»', () {
      expect(discountFromPercent(1150, 10), 115);
      expect(discountFromPercent(350, 33), 116);
      expect(discountFromPercent(500, 100), 500);
    });
  });

  group('платёж приёма из окна (visitPayRequest)', () {
    test('без опций — ровно прежний платёж («Цадмир»)', () {
      final items = <PaymentItem>[_line('svc-fib', 'Фиброскан', 2500)];
      for (final m in kPayMethods) {
        for (final o in <ReceptionPayOptions?>[
          null,
          const ReceptionPayOptions(),
        ]) {
          final r = visitPayRequest(items, method: m, options: o);
          expect(r.items.single, same(items.single));
          expect(r.method, m);
          expect(r.splits, isNull);
          expect(r.discountReason, isNull);
          expect(r.total, 2500);
        }
      }
    });

    test('скидка + разбивка: строки со скидкой, mixed, основание', () {
      final r = visitPayRequest(
        <PaymentItem>[_line('a', 'ОАК', 300), _line('b', 'Глюкоза', 200)],
        method: kPayCard,
        options: const ReceptionPayOptions(
          discount: 50,
          discountReason: '  пенсионеру ',
          splits: <String, num>{kPayCash: 200, kPayCard: 250},
        ),
      );
      expect(r.items.map((i) => i.discount), <num>[30, 20]);
      expect(r.total, 450);
      expect(r.method, kPayMixed);
      expect(r.splits, <String, num>{kPayCash: 200, kPayCard: 250});
      expect(r.discountReason, 'пенсионеру');
      // Та же проверка, что в PaymentsRepository.create и в правилах.
      expect(
        validateDiscounts(items: r.items, reason: r.discountReason),
        isNull,
      );
    });

    test('разбивка не сходится с суммой после скидки — отказ до записи', () {
      expect(
        () => visitPayRequest(
          <PaymentItem>[_line('a', 'ОАК', 500)],
          method: kPayCash,
          options: const ReceptionPayOptions(
            discount: 50,
            discountReason: 'акция',
            splits: <String, num>{kPayCash: 250, kPayCard: 250},
          ),
        ),
        throwsA(isA<PaymentException>()),
      );
    });
  });

  group('K2: план «платёж частью + счёт на остаток»', () {
    final lines = <PaymentItem>[
      _line('s-oak', 'ОАК', 300),
      _line('s-glu', 'Глюкоза крови', 200, qty: 2),
      _line('s-alt', 'АЛТ', 200),
    ];

    test('строки по порядку целиком, одна делится; платёж + счёт = цена', () {
      final p = planVisitPartialPayment(lines, payNow: 500);
      expect(p.paymentItems.map((i) => i.service), <String>[
        'ОАК',
        'Глюкоза крови (часть)',
      ]);
      expect(p.invoiceItems.map((i) => i.service), <String>[
        'Глюкоза крови (часть)',
        'АЛТ',
      ]);
      expect(p.paymentItems[1].serviceId, 's-glu');
      expect(p.invoiceItems[0].serviceId, 's-glu');
      expect(p.payNow, 500);
      expect(p.debt, 400);
      expect(p.grossTotal, 900);
    });

    test('скидка — в платеже: сейчас + долг + скидка = цена', () {
      final p = planVisitPartialPayment(lines, payNow: 500, discount: 100);
      expect(p.payNow, closeTo(500, 0.001));
      expect(_sum(p.paymentItems, (i) => i.discount), 100);
      expect(_sum(p.invoiceItems, (i) => i.discount), 0);
      expect(p.debt, 300);
      expect(p.grossTotal, 900);
    });

    test('не часть (0, всё или больше) — отказ', () {
      expect(
        () => planVisitPartialPayment(lines, payNow: 0),
        throwsArgumentError,
      );
      expect(
        () => planVisitPartialPayment(lines, payNow: 900),
        throwsArgumentError,
      );
      expect(
        () => planVisitPartialPayment(lines, payNow: 850, discount: 50),
        throwsArgumentError,
      );
    });
  });

  group('черновик окна (ReceptionPayDraft)', () {
    const base = ReceptionPayDraft(
      gross: 1150,
      method: kPayCard,
      canDiscount: true,
    );

    test('ничего не набрано — оплата всей суммы прежним способом', () {
      expect(base.problem, isNull);
      expect(base.dueNow, 1150);
      expect(base.effectiveMethod, kPayCard);
      final o = base.toOptions();
      expect(o.discount, 0);
      expect(o.discountReason, isNull);
      expect(o.splits, isNull);
      expect(o.payNow, isNull);
    });

    test('без права скидки набранная скидка не действует', () {
      const d = ReceptionPayDraft(
        gross: 1150,
        method: kPayCash,
        canDiscount: false,
        discountText: '100',
      );
      expect(d.discount, 0);
      expect(d.dueTotal, 1150);
      expect(d.problem, isNull);
    });

    test('скидка без основания не проводится — словами', () {
      final d = base.copyWith(discountText: '100');
      expect(d.discount, 100);
      expect(d.dueTotal, 1050);
      expect(d.problem, kPayDiscountNoReason);
      expect(d.copyWith(reasonText: ' пе ').problem, kPayDiscountNoReason);
      final ok = d.copyWith(reasonText: 'пенсионеру');
      expect(ok.problem, isNull);
      expect(ok.toOptions().discount, 100);
      expect(ok.toOptions().discountReason, 'пенсионеру');
    });

    test('процентом — до сома; больше 100 % и вся сумма — отказ', () {
      final p = base.copyWith(
        discountMode: DiscountInput.percent,
        discountText: '10',
        reasonText: 'акция',
      );
      expect(p.discount, 115);
      expect(p.dueTotal, 1035);
      expect(p.problem, isNull);
      expect(p.copyWith(discountText: '150').problem, kPayPercentBad);
      expect(p.copyWith(discountText: '100').problem, kPayDiscountTooBig);
      expect(
        base.copyWith(discountText: '1150', reasonText: 'акция').problem,
        kPayDiscountTooBig,
      );
      expect(base.copyWith(discountText: '-5').problem, kPayDiscountBad);
      expect(base.copyWith(discountText: 'abc').problem, kPayDiscountBad);
      expect(
        base.copyWith(discountText: '10,555', reasonText: 'акция').problem,
        kMoneyDecimalsMessage,
      );
    });

    test('несколькими способами: должны точно покрыть сумму после скидки', () {
      final d = base.copyWith(
        discountText: '115',
        reasonText: 'акция',
        splitOn: true,
        cashText: '500',
        cardText: '535',
      );
      expect(d.problem, isNull);
      expect(d.toOptions().splits, <String, num>{kPayCash: 500, kPayCard: 535});
      expect(d.copyWith(cardText: '500').problem, kPaySplitNotBalanced);
      expect(
        d.copyWith(cashText: '', cardText: '').problem,
        kPaySplitNotBalanced,
      );
      // Одна часть — оплата одним способом, без разбивки.
      final one = d.copyWith(cashText: '', cardText: '', transferText: '1035');
      expect(one.problem, isNull);
      expect(one.toOptions().splits, isNull);
      expect(one.effectiveMethod, kPayTransfer);
    });

    test('часть оплаты без разрешения игнорируется', () {
      final d = base.copyWith(partialOn: true, payNowText: '400');
      expect(d.dueNow, 1150);
      expect(d.debt, 0);
      expect(d.toOptions().payNow, isNull);
    });

    test('часть оплаты с разрешением: сейчас и в долг', () {
      const p = ReceptionPayDraft(
        gross: 1150,
        method: kPayCash,
        canDiscount: false,
        partialAllowed: true,
        partialOn: true,
        payNowText: '400',
      );
      expect(p.problem, isNull);
      expect(p.dueNow, 400);
      expect(p.debt, 750);
      expect(p.toOptions().payNow, 400);
      expect(p.copyWith(payNowText: '1150').problem, kPayPartialBad);
      expect(p.copyWith(payNowText: '').problem, kPayPartialBad);
      expect(p.copyWith(payNowText: '0').problem, kPayPartialBad);
    });

    test('подпись кнопки: без опций — прежняя «Оплатить · цена»', () {
      final sum = formatMoney('1150');
      expect(
        receptionPayButtonLabel(null, sum: sum, override: false),
        'Оплатить · $sum',
      );
      expect(
        receptionPayButtonLabel(null, sum: sum, override: true),
        'Оплатить исключением · $sum',
      );
      expect(
        receptionPayButtonLabel(base, sum: sum, override: false),
        'Оплатить · $sum',
      );
      expect(
        receptionPayButtonLabel(
          base.copyWith(discountText: '115'),
          sum: sum,
          override: false,
        ),
        'Оплатить · ${formatMoney('1035')}',
      );
    });

    // Интеграция фазы 4б: скидка не читается — сумма неизвестна. Раньше
    // подпись подставляла полную цену (её не возьмут), а разбивка писала
    // «Распределено X / 0 сом» и «Перебор!» — ноль вместо «не знаем».
    test(
      'скидка не читается — подпись «сумма не читается», не полная цена',
      () {
        final sum = formatMoney('1150');
        final bad = base.copyWith(discountText: '10,555');
        expect(bad.dueNow, isNull);
        expect(
          receptionPayButtonLabel(bad, sum: sum, override: false),
          'Оплатить · сумма не читается',
        );
      },
    );
  });

  group('окно оплаты: сумма не читается — словами, не нулём', () {
    testWidgets('разбивка: «… / сумма не читается», без «Перебор!», '
        'нетронутые суммы не стираются', (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReceptionPayOptionsSection(
                initial: receptionPayDraft(
                  gross: 500,
                  method: kPayCash,
                  canDiscount: true,
                ),
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('reception-pay-split')));
      await tester.pumpAndSettle();
      String cash() => tester
          .widget<TextField>(find.byKey(const Key('reception-pay-cash')))
          .controller!
          .text;
      expect(cash(), '500');
      await tester.enterText(
        find.byKey(const Key('reception-pay-discount')),
        '10,555',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('reception-pay-distributed')))
            .data,
        endsWith('/ сумма не читается'),
      );
      expect(find.text('Перебор!'), findsNothing);
      expect(cash(), '500');
    });
  });

  group('окно оплаты Регистратуры', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    Future<_Payments> open(
      WidgetTester tester, {
      required Clinic? clinic,
      required Visit visit,
      AuthUser user = _withDiscount,
      String lastMethod = kPayCash,
    }) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final payments = _Payments();
      // «Оплатить» на плитке очереди: к этому моменту документ клиники
      // загружен. Окно из Журнала (payVisit) открывается микрозадачей до
      // первого ответа документа — там опции закрыты «при неизвестности»,
      // и тест «чужая клиника» прошёл бы по НЕ той причине.
      await tester.pumpWidget(
        receptionApp(
          user: user,
          clinic: clinic,
          visits: FakeVisits(),
          payments: payments,
          prefill: null,
          queue: <Visit>[visit],
          lastMethod: lastMethod,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Оплатить'));
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsOneWidget);
      return payments;
    }

    Future<void> type(WidgetTester tester, String key, String text) async {
      final f = find.byKey(Key(key));
      await tester.ensureVisible(f);
      await tester.enterText(f, text);
      await tester.pumpAndSettle();
    }

    FilledButton payButton(WidgetTester tester) => tester.widget<FilledButton>(
      find.ancestor(
        of: find.textContaining('Оплатить'),
        matching: find.byType(FilledButton),
      ),
    );

    testWidgets('«Цадмир» (без lab_reception): окно прежнее даже у держателя '
        'скидки; платёж — прежний', (tester) async {
      final payments = await open(
        tester,
        clinic: testClinic(),
        visit: _single,
        lastMethod: kPayCard,
      );
      expect(find.byKey(const Key('reception-pay-options')), findsNothing);
      expect(find.text(kPaySplitToggleLabel), findsNothing);
      expect(find.byKey(const Key('reception-pay-discount')), findsNothing);
      expect(find.text(kPayPartialToggleLabel), findsNothing);
      expect(find.byType(PayMethodSelector), findsOneWidget);
      await tester.tap(find.text('Оплатить · ${formatMoney('2500')}'));
      await tester.pumpAndSettle();
      final call = payments.full.single;
      expect(call['method'], kPayCard);
      expect(call['splits'], isNull);
      expect(call['discount_reason'], isNull);
      final items = call['items']! as List<PaymentItem>;
      expect(items.single.serviceId, 'svc-fib');
      expect(items.single.price, 2500);
      expect(items.single.discount, 0);
    });

    testWidgets('lab_reception, но документ ЧУЖОЙ клиники (владелец только '
        'что переключился) — окно прежнее', (tester) async {
      await open(
        tester,
        clinic: _ibnSina(id: 'c-other'),
        visit: _multi,
      );
      expect(find.byKey(const Key('reception-pay-options')), findsNothing);
      expect(find.byType(PayMethodSelector), findsOneWidget);
    });

    testWidgets('«Ибн Сина»: скидка 10 % — без основания не оплатить; с ним — '
        'платёж со скидкой по строкам и основанием', (tester) async {
      final payments = await open(tester, clinic: _ibnSina(), visit: _multi);
      expect(find.byKey(const Key('reception-pay-options')), findsOneWidget);
      await tester.tap(find.text('−10%'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const Key('reception-pay-due'))).data,
        formatMoney('450'),
      );
      expect(find.text('Оплатить · ${formatMoney('450')}'), findsOneWidget);
      expect(payButton(tester).onPressed, isNull);
      expect(find.text(kPayDiscountNoReason), findsOneWidget);

      await type(tester, 'reception-pay-discount-reason', 'пенсионеру');
      expect(payButton(tester).onPressed, isNotNull);
      await tester.tap(find.text('Оплатить · ${formatMoney('450')}'));
      await tester.pumpAndSettle();

      final call = payments.full.single;
      expect(call['discount_reason'], 'пенсионеру');
      expect(call['method'], kPayCash);
      expect(call['splits'], isNull);
      final items = call['items']! as List<PaymentItem>;
      expect(items.map((i) => i.serviceId), <String>['s-oak', 's-glu']);
      expect(items.map((i) => i.discount), <num>[30, 20]);
      expect(_sum(items, (i) => i.gross), 500, reason: 'gross_total = цена');
      expect(_sum(items, (i) => i.subtotal), 450);
    });

    testWidgets('без права payments.discount поля скидки нет; способы — есть', (
      tester,
    ) async {
      await open(
        tester,
        clinic: _ibnSina(),
        visit: _multi,
        user: kRegistrarWithPay,
      );
      expect(find.byKey(const Key('reception-pay-options')), findsOneWidget);
      expect(find.byKey(const Key('reception-pay-discount')), findsNothing);
      expect(find.text('−10%'), findsNothing);
      expect(find.text(kPaySplitToggleLabel), findsOneWidget);
    });

    testWidgets('несколькими способами: наличные 200 — остаток 300 на карту; '
        'платёж mixed с разбивкой', (tester) async {
      final payments = await open(
        tester,
        clinic: _ibnSina(),
        visit: _multi,
        user: kRegistrarWithPay,
      );
      await tester.tap(find.text(kPaySplitToggleLabel));
      await tester.pumpAndSettle();
      // Вся сумма — в способе окна (наличные), пока не правили.
      expect(find.byType(PayMethodSelector), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('reception-pay-cash')))
            .controller!
            .text,
        '500',
      );
      await type(tester, 'reception-pay-cash', '200');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('reception-pay-card')))
            .controller!
            .text,
        '300',
      );
      expect(payButton(tester).onPressed, isNotNull);
      await type(tester, 'reception-pay-card', '100');
      expect(payButton(tester).onPressed, isNull);
      expect(find.text(kPaySplitNotBalanced), findsOneWidget);
      await type(tester, 'reception-pay-card', '300');
      await tester.tap(find.text('Оплатить · ${formatMoney('500')}'));
      await tester.pumpAndSettle();
      final call = payments.full.single;
      expect(call['method'], kPayMixed);
      expect(call['splits'], <String, num>{kPayCash: 200, kPayCard: 300});
      expect(call['discount_reason'], isNull);
    });

    testWidgets('K2: строки + «Долги» + карта — «часть сейчас»; платёж '
        'части и остаток в долг уходят ОДНИМ вызовом create', (tester) async {
      final c = _ibnSina();
      expect(c.has(kModDebts), isTrue);
      final payments = await open(tester, clinic: c, visit: _multi);
      expect(find.byKey(const Key('reception-pay-partial')), findsOneWidget);
      await tester.ensureVisible(find.text(kPayPartialToggleLabel));
      await tester.tap(find.text(kPayPartialToggleLabel));
      await tester.pumpAndSettle();
      await type(tester, 'reception-pay-partial-now', '350');
      await tester.tap(find.text('Оплатить часть · ${formatMoney('350')}'));
      await tester.pumpAndSettle();
      final call = payments.full.single;
      final items = call['items']! as List<PaymentItem>;
      final debt = call['visit_debt']! as VisitDebt;
      expect(_sum(items, (i) => i.subtotal), 350);
      expect(debt.total, 150);
      expect(_sum(items, (i) => i.gross) + debt.total, 500);
    });

    testWidgets('K2: посещение без карты пациента — части нет (долг некому '
        'предъявить)', (tester) async {
      const noCard = Visit(
        id: 'v-nocard',
        mrn: '',
        patientName: 'Без карты',
        birthYear: 1980,
        serviceName: 'ОАК, Глюкоза крови',
        servicePrice: 500,
        status: kVisitAwaitingPayment,
        queueNumber: 4,
        day: '2026-12-03',
        registerId: 'reg1',
        items: <VisitItem>[
          VisitItem(serviceId: 's-oak', name: 'ОАК', price: 300),
          VisitItem(serviceId: 's-glu', name: 'Глюкоза крови', price: 200),
        ],
      );
      await open(tester, clinic: _ibnSina(), visit: noCard);
      expect(find.byKey(const Key('reception-pay-options')), findsOneWidget);
      expect(find.byKey(const Key('reception-pay-partial')), findsNothing);
    });
  });

  group('форма «Оплата при регистрации»', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    Finder mainButton() => find.byType(GradientButton);

    Future<void> press(WidgetTester tester) async {
      await tester.ensureVisible(mainButton());
      await tester.pumpAndSettle();
      await tester.tap(mainButton());
      await tester.pumpAndSettle();
    }

    void tall(WidgetTester tester) {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('«Цадмир»: отметки нет — оплата тем же нажатием, как было', (
      tester,
    ) async {
      tall(tester);
      final payments = _Payments();
      await tester.pumpWidget(
        receptionApp(
          user: _withDiscount,
          clinic: testClinic(receptionPayment: kReceptionPayAtRegistration),
          visits: FakeVisits(),
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      await pickReferral(tester, 'Консультация');
      await pickService(tester, 'Консультация гепатолога');
      expect(
        find.byKey(const Key('reception-pay-at-registration')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('reception-pay-in-window')), findsNothing);
      expect(find.text(kPayInWindowLabel), findsNothing);
      await press(tester);
      expect(find.text('Оплата приёма'), findsNothing);
      final call = payments.full.single;
      expect(call['splits'], isNull);
      expect(call['discount_reason'], isNull);
    });

    testWidgets('«Ибн Сина»: с отметкой — запись, затем окно со скидкой; '
        'у следующего пациента отметка снята', (tester) async {
      tall(tester);
      final visits = FakeVisits();
      final payments = _Payments();
      await tester.pumpWidget(
        receptionApp(
          user: _withDiscount,
          clinic: _ibnSina(receptionPayment: kReceptionPayAtRegistration),
          visits: visits,
          payments: payments,
          kinds: const <ReferralKind>[_lab],
          services: _labServices,
        ),
      );
      await tester.pumpAndSettle();
      for (final id in <String>['s-oak', 's-glu']) {
        await tester.tap(find.byKey(Key('service-pick-$id')));
        await tester.pumpAndSettle();
      }
      final toggle = find.byKey(const Key('reception-pay-in-window'));
      await tester.ensureVisible(toggle);
      // До отметки — «тем же нажатием» и «Зарегистрировать и оплатить».
      expect(find.text(kRegisterAndPayLabel), findsOneWidget);
      expect(find.text(kPayInWindowBoxText), findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text(kPayInWindowNote), findsOneWidget);
      // Интеграция фазы 4б: с отметкой форма не обещает оплату «тем же
      // нажатием» — ни строкой блока, ни подписью кнопки.
      expect(find.text(kPayInWindowBoxText), findsOneWidget);
      expect(find.textContaining('тем же нажатием'), findsNothing);
      expect(find.text(kRegisterThenPayWindowLabel), findsOneWidget);
      expect(find.text(kRegisterAndPayLabel), findsNothing);
      await press(tester);

      // Приём записан, денег тем же нажатием не взяли — открылось окно.
      expect(visits.created, hasLength(1));
      expect(payments.full, isEmpty);
      expect(find.text('Оплата приёма'), findsOneWidget);
      expect(find.byKey(const Key('reception-pay-options')), findsOneWidget);
      await tester.tap(find.text('−10%'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('reception-pay-discount-reason')),
        'сотруднику',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Оплатить · ${formatMoney('450')}'));
      await tester.pumpAndSettle();
      final call = payments.full.single;
      expect(call['discount_reason'], 'сотруднику');
      final items = call['items']! as List<PaymentItem>;
      expect(_sum(items, (i) => i.subtotal), 450);
      expect(_sum(items, (i) => i.gross), 500);

      // Отметка — о ЭТОМ пациенте: форма сброшена, у следующего она снята,
      // и его платят тем же нажатием.
      // Окно «Чек»: у клиники с «ККМ» — «Позже», без неё — «Закрыть».
      final later = find.text('Позже');
      await tester.tap(
        later.evaluate().isNotEmpty ? later.last : find.text('Закрыть').last,
      );
      await tester.pumpAndSettle();
      for (final id in <String>['s-oak', 's-glu']) {
        await tester.tap(find.byKey(Key('service-pick-$id')));
        await tester.pumpAndSettle();
      }
      final again = tester.widget<CheckboxListTile>(
        find.byKey(const Key('reception-pay-in-window')),
      );
      expect(again.value, isFalse);
    });
  });

  group('поля окна при включённой части (K2, выключатель — параметром)', () {
    /// Секция и последний черновик, который она отдала окну.
    Future<ValueNotifier<ReceptionPayDraft>> pump(
      WidgetTester tester, {
      required bool partialAllowed,
    }) async {
      final c = ValueNotifier<ReceptionPayDraft>(
        receptionPayDraft(
          gross: 500,
          method: kPayCash,
          canDiscount: false,
          partialAllowed: partialAllowed,
        ),
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 420,
                child: ReceptionPayOptionsSection(
                  initial: c.value,
                  onChanged: (d) => c.value = d,
                ),
              ),
            ),
          ),
        ),
      );
      return c;
    }

    testWidgets('не разрешено — переключателя нет', (tester) async {
      await pump(tester, partialAllowed: false);
      expect(find.text(kPayPartialToggleLabel), findsNothing);
    });

    testWidgets('разрешено — «сейчас» и «в долг» словами, кнопка «часть»', (
      tester,
    ) async {
      final c = await pump(tester, partialAllowed: true);
      await tester.tap(find.text(kPayPartialToggleLabel));
      await tester.pumpAndSettle();
      expect(c.value.problem, kPayPartialBad);
      await tester.enterText(
        find.byKey(const Key('reception-pay-partial-now')),
        '200',
      );
      await tester.pumpAndSettle();
      expect(c.value.problem, isNull);
      expect(
        find.text(
          'В долг: ${formatMoney('300')} — счётом на пациента, оплата в '
          '«Долгах»',
        ),
        findsOneWidget,
      );
      expect(
        receptionPayButtonLabel(
          c.value,
          sum: formatMoney('500'),
          override: false,
        ),
        'Оплатить часть · ${formatMoney('200')}',
      );
      expect(c.value.toOptions().payNow, 200);
    });
  });
}
