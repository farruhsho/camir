// Ревью фазы 4б: частичная оплата посещения (K2) делит одну строку на
// «(часть)» в платеже и «(часть)» в счёте. Без пометки части:
//  * отчёты «По услугам», «По направлениям» и 15 «Прибыльность услуг»
//    считали эту услугу оказанной ДВАЖДЫ (1 + 1) — «Услуг» и расходники по
//    нормам вдвое больше, маржа занижена;
//  * отчёт 16 «Отклонение цены от прайса» называл цену части «Цена
//    отличается» при КАЖДОЙ частичной оплате, а строки, ушедшие в счёт, не
//    сверял вовсе (оплаченное посещение он пропускает, счета не читает).
// Пометка — `PaymentItem.partUnits`: часть в платеже несёт количество
// строки, часть в счёте — 0. «Цадмир» частей не имеет — у неё всё прежнее.

import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_price_deviation.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reception/domain/reception_pay_options.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);
final DateTime _today = DateTime(2026, 12, 20, 12);
const _day = '2026-12-04';

/// Строки посещения в форме платежа (цены — из прайса): ОАК 300,
/// Глюкоза 200, Коагулограмма 500.
const List<PaymentItem> _lines = <PaymentItem>[
  PaymentItem(service: 'ОАК', price: 300, serviceId: 'oak'),
  PaymentItem(service: 'Глюкоза', price: 200, serviceId: 'glu'),
  PaymentItem(service: 'Коагулограмма', price: 500, serviceId: 'coag'),
];

/// Пациент платит 400 из 1000: ОАК целиком, Глюкоза — 100 в платеже и 100
/// в счёте, Коагулограмма — в счёте.
final VisitPartialPlan _plan = planVisitPartialPayment(_lines, payNow: 400);

Payment _payment() => Payment(
  id: 'pay1',
  clinicId: 'ibn',
  patientId: 'pat1',
  patientName: 'Асанова Айгуль',
  visitId: 'v1',
  items: _plan.paymentItems,
  total: _plan.payNow,
  method: kPayCash,
  status: kPayPaid,
  note: visitDebtNote(_plan.debt),
  day: _day,
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, 4, 10),
);

Invoice _invoice() => Invoice(
  id: 'pay1__debt',
  clinicId: 'ibn',
  patientId: 'pat1',
  patientName: 'Асанова Айгуль',
  visitId: 'v1',
  items: _plan.invoiceItems,
  total: _plan.debt,
  status: kInvoiceOpen,
  day: _day,
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, 4, 10),
  paidAmount: 0,
);

/// Посещение, оплаченное частью: строки — снимок прайса, ссылки на платёж и
/// счёт. [coagPrice] — цена Коагулограммы в строке посещения (500 — как в
/// прайсе).
Visit _visit({num coagPrice = 500}) => Visit(
  id: 'v1',
  patientId: 'pat1',
  mrn: '0001',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  status: kVisitPaid,
  queueNumber: 7,
  day: _day,
  servicePrice: 500 + coagPrice,
  paymentId: 'pay1',
  invoiceId: 'pay1__debt',
  items: <VisitItem>[
    const VisitItem(serviceId: 'oak', name: 'ОАК', price: 300),
    const VisitItem(serviceId: 'glu', name: 'Глюкоза', price: 200),
    VisitItem(serviceId: 'coag', name: 'Коагулограмма', price: coagPrice),
  ],
);

LedgerInput _input({List<Visit> visits = const <Visit>[]}) => LedgerInput(
  range: _range,
  today: _today,
  payments: <Payment>[_payment()],
  invoices: <Invoice>[_invoice()],
  visits: visits,
  staffNames: const <String, String>{'k1': 'Кассир'},
  clinicNames: const <String, String>{'ibn': 'Ибн Сина'},
);

const ServiceKpiSources _catalog = ServiceKpiSources(
  catalog: KpiSourceState.loaded,
  servicePrices: <String, num?>{'oak': 300, 'glu': 200, 'coag': 500},
  serviceActive: <String, bool>{'oak': true, 'glu': true, 'coag': true},
);

ReportData _r16(LedgerInput input, [Map<String, String?> f = const {}]) =>
    buildReport(
      kReportPriceDeviation,
      ReportContext(
        ledger: FinanceLedger.compute(input),
        input: input,
        periodLabel: periodLabel(_range, bare: true),
        today: _today,
        clinicLabel: 'Ибн Сина',
        serviceKpi: _catalog,
      ),
      f,
    );

void main() {
  group('пометка частей', () {
    test('часть в платеже несёт количество строки, часть в счёте — 0', () {
      final pay = _plan.paymentItems.firstWhere((i) => i.serviceId == 'glu');
      final debt = _plan.invoiceItems.firstWhere((i) => i.serviceId == 'glu');
      expect(pay.isPart, isTrue);
      expect(pay.units, 1);
      expect(debt.isPart, isTrue);
      expect(debt.units, 0);
      // Целые строки не помечены — и у «Цадмир» строк с пометкой нет.
      final oak = _plan.paymentItems.firstWhere((i) => i.serviceId == 'oak');
      expect(oak.isPart, isFalse);
      expect(oak.toMap().containsKey('part_units'), isFalse);
      expect(_lines.every((i) => !i.toMap().containsKey('part_units')), isTrue);
    });

    test('ключ part_units пишется и читается; строка 2 шт. — 2 единицы', () {
      const two = <PaymentItem>[
        PaymentItem(service: 'Ревмотесты', price: 900, qty: 2, serviceId: 'r'),
      ];
      final p = planVisitPartialPayment(two, payNow: 1000);
      final pay = p.paymentItems.single;
      final debt = p.invoiceItems.single;
      expect(pay.toMap()['part_units'], 2);
      expect(debt.toMap()['part_units'], 0);
      expect(PaymentItem.fromMap(pay.toMap()).units, 2);
      expect(PaymentItem.fromMap(debt.toMap()).units, 0);
      // Скидка по строкам и исполнитель пометку не теряют.
      expect(spreadVisitDiscount(<PaymentItem>[pay], 100).single.units, 2);
      expect(
        withPerformer(<PaymentItem>[pay], performerId: 'd1').single.units,
        2,
      );
    });
  });

  group('отчёты: разделённая строка — одна услуга', () {
    test('«Прибыльность услуг» (оказано): Глюкоза — 1, а не 2; деньги — '
        'вся строка', () {
      final lines = serviceLinesOf(FinanceLedger.compute(_input()).operations);
      expect(lines['glu']!.qty, 1);
      expect(lines['oak']!.qty, 1);
      expect(lines['coag']!.qty, 1);
      expect(lines['glu']!.lines.fold<num>(0, (s, l) => s + l.amount), 200);
    });

    test('«По услугам» (отчёт 10): «Услуг» по Глюкозе — 1', () {
      final buckets = FinanceLedger.compute(
        _input(),
      ).buckets(LedgerGroup.service);
      final glu = buckets.firstWhere((b) => b.key == 'glu');
      expect(glu.qty, 1);
      expect(glu.accrued, 200);
    });
  });

  group('отчёт 16: посещение, оплаченное частью', () {
    test('цена части — не «отклонение»; строки посещения сверены все', () {
      final d = _r16(_input(visits: <Visit>[_visit()]), const <String, String?>{
        'show': 'all',
      });
      expect(
        d.rows.any((r) => '${r.values['service']}'.contains('(часть)')),
        isFalse,
      );
      expect(
        d.rows.any((r) => r.values['state'] == 'Цена отличается'),
        isFalse,
      );
      expect(d.rows.map((r) => r.id), <String>[
        'visits/v1#0',
        'visits/v1#1',
        'visits/v1#2',
      ]);
      expect(d.rows.first.values['source'], kPriceSourceLabels['visit_part']);
      expect(d.notes.any((n) => n.contains('оплаченный частью')), isTrue);
    });

    test('строка, ушедшая в счёт, с неверной ценой — названа отклонением', () {
      final d = _r16(_input(visits: <Visit>[_visit(coagPrice: 450)]));
      final coag = d.rows.firstWhere((r) => r.id == 'visits/v1#2');
      expect(coag.values['state'], 'Цена отличается');
      expect(coag.values['diffTotal'], -50);
    });

    test('фильтр «Приём без чека» — прежние два варианта (у «Цадмир» '
        'фильтр не меняется), строки части — среди приёмов', () {
      final f = kReportPriceDeviation
          .filtersOf(
            ReportContext(
              ledger: FinanceLedger.compute(_input()),
              input: _input(),
              periodLabel: periodLabel(_range, bare: true),
              today: _today,
              clinicLabel: 'Ибн Сина',
              serviceKpi: _catalog,
            ),
          )
          .firstWhere((f) => f.key == 'source');
      expect(f.options.map((o) => o.value), <String>['payment', 'visit']);
      final onlyVisits = _r16(
        _input(visits: <Visit>[_visit(coagPrice: 450)]),
        const <String, String?>{'source': 'visit'},
      );
      expect(onlyVisits.rows.map((r) => r.id), <String>['visits/v1#2']);
      final onlyPayments = _r16(
        _input(visits: <Visit>[_visit(coagPrice: 450)]),
        const <String, String?>{'source': 'payment', 'show': 'all'},
      );
      expect(onlyPayments.rows, isEmpty);
    });
  });
}
