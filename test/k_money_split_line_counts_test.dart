// Перепроверка фазы 4б «Ибн Сина» (группа MONEY): частичная оплата
// посещения (K2) делит строку «Ревмотесты 2 × 900» на «Ревмотесты (часть)»
// в платеже (одна строка, qty 1, `part_units` 2) и «Ревмотесты (часть)» в
// счёте на остаток (qty 1, `part_units` 0). «Оказано» такой строки — все её
// единицы на части в платеже и ноль на части в счёте
// (`PaymentItem.units`).
//
// Что держит этот файл:
//  * счётчики, читающие только платежи («Оплачено услуг», база маржи и
//    расходников периода, «услуг» выработки врача), считали строку «2 шт.»
//    ОДНОЙ услугой — по qty части в платеже. Расходники по нормам в отчёте
//    за период выходили вдвое меньше, маржа — завышенной;
//  * «Не оплачено услуг» считало qty части в счёте, хотя услуга уже вся
//    сосчитана в «Оплачено услуг» частью в платеже, — одна услуга
//    оказывалась сразу и оплаченной, и неоплаченной;
//  * «По направлениям», пары «врач × услуга» и перекрёстный отбор «По
//    услугам» / «По врачам» считают units — без этого теста возврат к qty
//    не ловил ни один из 480 тестов отчётов;
//  * отчёт 16 в отборе «Строки: Чек» не сверяет чеки части и говорит об
//    этом словами по ПЛАТЕЖАМ, а не по приёмам (их может не быть).
// У «Цадмир» частей нет: units == qty, и все её числа — прежние.

import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_income_direction.dart';
import 'package:cadmir/features/finance/reports/report_price_deviation.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:cadmir/features/reception/domain/reception_pay_options.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);
final DateTime _today = DateTime(2026, 12, 20, 12);
const _day = '2026-12-04';

/// Строки посещения: ОАК 300 и Ревмотесты [qty] × 900, исполнитель d1.
List<PaymentItem> _lines(int qty) => <PaymentItem>[
  const PaymentItem(
    service: 'ОАК',
    price: 300,
    serviceId: 'oak',
    performerId: 'd1',
    performerName: 'Врач Д.',
  ),
  PaymentItem(
    service: 'Ревмотесты',
    price: 900,
    qty: qty,
    serviceId: 'r',
    performerId: 'd1',
    performerName: 'Врач Д.',
  ),
];

/// «Ибн Сина»: платят 700 — ОАК целиком и 400 за Ревмотесты; остаток
/// Ревмотестов — счётом в долг тем же пакетом.
({Payment payment, Invoice invoice}) _split(int qty) {
  final plan = planVisitPartialPayment(_lines(qty), payNow: 700);
  return (
    payment: Payment(
      id: 'pay1',
      clinicId: 'ibn',
      patientId: 'pat1',
      patientName: 'Асанова Айгуль',
      visitId: 'v1',
      items: plan.paymentItems,
      total: plan.payNow,
      method: kPayCash,
      status: kPayPaid,
      note: visitDebtNote(plan.debt),
      day: _day,
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, 4, 10),
    ),
    invoice: Invoice(
      id: 'pay1__debt',
      clinicId: 'ibn',
      patientId: 'pat1',
      patientName: 'Асанова Айгуль',
      visitId: 'v1',
      items: plan.invoiceItems,
      total: plan.debt,
      status: kInvoiceOpen,
      day: _day,
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, 4, 10),
      paidAmount: 0,
    ),
  );
}

/// «Цадмир»: те же строки одним обычным платежом — частей нет.
Payment _whole(int qty) => Payment(
  id: 'payW',
  clinicId: 'default',
  patientId: 'pat2',
  patientName: 'Иванов Иван',
  visitId: 'vW',
  items: _lines(qty),
  total: 300 + 900 * qty,
  method: kPayCash,
  status: kPayPaid,
  day: _day,
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, 4, 11),
);

/// «Цадмир»: обычный счёт в долг с теми же строками.
Invoice _wholeInvoice(int qty) => Invoice(
  id: 'invW',
  clinicId: 'default',
  patientId: 'pat2',
  patientName: 'Иванов Иван',
  items: _lines(qty),
  total: 300 + 900 * qty,
  status: kInvoiceOpen,
  day: _day,
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, 4, 11),
  paidAmount: 0,
);

/// Σ qty строк — так эти счётчики считали до фазы 4б (и считают у
/// «Цадмир»).
int _qtySum(Iterable<PaymentItem> items) =>
    items.fold<int>(0, (s, i) => s + i.qty);

LedgerInput _input({
  List<Payment> payments = const <Payment>[],
  List<Invoice> invoices = const <Invoice>[],
  List<Visit> visits = const <Visit>[],
  ReceivablesSnapshot? receivables,
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => LedgerInput(
  range: _range,
  today: _today,
  payments: payments,
  invoices: invoices,
  visits: visits,
  receivables: receivables,
  completeness: completeness,
  staffNames: const <String, String>{'k1': 'Кассир'},
  clinicNames: const <String, String>{'ibn': 'Ибн Сина', 'default': 'Цадмир'},
);

ReportContext _ctx(LedgerInput input) => ReportContext(
  ledger: FinanceLedger.compute(input),
  input: input,
  periodLabel: periodLabel(_range, bare: true),
  today: _today,
  clinicLabel: 'Ибн Сина',
  serviceKpi: const ServiceKpiSources(
    catalog: KpiSourceState.loaded,
    servicePrices: <String, num?>{'oak': 300, 'r': 900},
    serviceActive: <String, bool>{'oak': true, 'r': true},
  ),
  directions: const DirectionSources(
    catalog: KpiSourceState.loaded,
    serviceReferrals: <String, String?>{'oak': 'analyses', 'r': 'rheum'},
    kinds: <ReferralKind>[
      ReferralKind(id: 'ibn__analyses', key: 'analyses', name: 'Анализы'),
      ReferralKind(id: 'ibn__rheum', key: 'rheum', name: 'Ревматология'),
    ],
    kindsState: KpiSourceState.loaded,
  ),
);

ReportRow _row(ReportData d, String id) =>
    d.rows.firstWhere((r) => r.id == id, orElse: () => fail('нет строки $id'));

/// Расходник по норме Ревмотестов: 1 пробирка по 50 сом на услугу.
const List<ServiceMaterial> _norms = <ServiceMaterial>[
  ServiceMaterial(
    id: 'm1',
    serviceId: 'r',
    productId: 'tube',
    productName: 'Пробирка',
    qtyPerService: 1,
  ),
];

void main() {
  group('счётчики по платежам: строка «2 шт.», разделённая оплатой, — две '
      'услуги', () {
    final s = _split(2);

    test('части помечены: в платеже 2 единицы, в счёте 0', () {
      final pay = s.payment.items.firstWhere((i) => i.serviceId == 'r');
      final debt = s.invoice.items.single;
      expect((pay.qty, pay.units), (1, 2));
      expect((debt.qty, debt.units), (1, 0));
    });

    test('«Оплачено услуг»: ОАК 1 + Ревмотесты 2 = 3 (было 2)', () {
      final t = FinanceLedger.compute(
        _input(payments: <Payment>[s.payment], invoices: <Invoice>[s.invoice]),
      ).totals;
      expect(t.paidServicesCount, 3);
      expect(t.paidServicesAmount, 700);
    });

    test('база маржи отчёта за период: Ревмотесты оказаны 2 раза — '
        'расходники по нормам 2 × 50 (было 1 × 50)', () {
      final input = _input(
        payments: <Payment>[s.payment],
        invoices: <Invoice>[s.invoice],
      );
      final r = renderedServicesOf(input).firstWhere((x) => x.serviceId == 'r');
      expect(r.count, 2);
      expect(r.revenue, 400);
      final m = buildPeriodReport(
        range: _range,
        money: input,
        visits: const <Visit>[],
        materials: _norms,
        unitCostOf: (_) => 50,
      ).margins.firstWhere((x) => x.serviceId == 'r');
      expect(m.count, 2);
      expect(m.totalCost, 100);
      expect(m.margin, 300);
    });

    test('выработка врача: «услуг» 3 (было 2); деньги — только взятое', () {
      final e = earningsByPerformer(
        payments: <Payment>[s.payment],
        rateOf: (_) => 10,
      ).single;
      expect(e.itemsCount, 3);
      expect(e.revenue, 700);
    });
  });

  group('«Не оплачено услуг»: часть в счёте — не вторая услуга', () {
    test('Ибн Сина: оплачено 3 + не оплачено 0 = 3 услуги посещения; долг '
        '— вся сумма счёта', () {
      final s = _split(2);
      final t = FinanceLedger.compute(
        _input(
          payments: <Payment>[s.payment],
          invoices: <Invoice>[s.invoice],
          receivables: ReceivablesSnapshot(invoices: <Invoice>[s.invoice]),
        ),
      ).totals;
      expect(t.paidServicesCount, 3);
      expect(t.unpaidServicesCount, 0);
      expect(t.unpaidServicesAmount, 1400);
      // Одна услуга не бывает сразу оплаченной и неоплаченной: сумма —
      // ровно единицы посещения.
      expect(t.paidServicesCount! + t.unpaidServicesCount!, _qtySum(_lines(2)));
    });

    test('частью в счёте весь долг — услуга сосчитана один раз', () {
      final s = _split(2);
      final r = receivablesOf(
        ReceivablesSnapshot(invoices: <Invoice>[s.invoice]),
      );
      expect(r.invoicesCount, 1);
      expect(r.invoicesDue, 1400);
      expect(r.invoiceLines, 0);
      expect(r.partLines, 1);
    });

    test('карточка «Не оплачено услуг» называет остаток частей словами, а '
        'не только «0» рядом с долгом', () {
      final s = _split(2);
      final r = receivablesOf(
        ReceivablesSnapshot(invoices: <Invoice>[s.invoice]),
      );
      final text = unpaidServicesNoteText(
        asOf: '04.12.2026',
        amount: 1400,
        partLines: r.partLines,
      );
      expect(text, contains('остаток за частично оплаченные услуги (1)'));
      expect(text, contains('«Оплачено услуг»'));
      expect(text, startsWith('на 04.12.2026 · '));
    });
  });

  group('«Цадмир»: обычный платёж с количеством — числа прежние', () {
    test('«Оплачено услуг», база маржи, выработка — Σ qty, как до фазы 4б', () {
      final p = _whole(2);
      final input = _input(payments: <Payment>[p]);
      final t = FinanceLedger.compute(input).totals;
      expect(_qtySum(p.items), 3);
      expect(t.paidServicesCount, _qtySum(p.items));
      expect(t.paidServicesAmount, 2100);
      final r = renderedServicesOf(input).firstWhere((x) => x.serviceId == 'r');
      expect(r.count, 2);
      final m = buildPeriodReport(
        range: _range,
        money: input,
        visits: const <Visit>[],
        materials: _norms,
        unitCostOf: (_) => 50,
      ).margins.firstWhere((x) => x.serviceId == 'r');
      expect(m.totalCost, 100);
      final e = earningsByPerformer(
        payments: <Payment>[p],
        rateOf: (_) => 10,
      ).single;
      expect(e.itemsCount, _qtySum(p.items));
      // Строки «Цадмир» не помечены — units у них и есть qty.
      expect(p.items.every((i) => !i.isPart && i.units == i.qty), isTrue);
    });

    test('«Не оплачено услуг» по обычному счёту — Σ qty его строк', () {
      final inv = _wholeInvoice(2);
      final t = FinanceLedger.compute(
        _input(
          invoices: <Invoice>[inv],
          receivables: ReceivablesSnapshot(invoices: <Invoice>[inv]),
        ),
      ).totals;
      expect(t.unpaidServicesCount, _qtySum(inv.items));
      expect(t.unpaidServicesCount, 3);
      expect(t.unpaidServicesAmount, 2100);
      // Подпись карточки — прежняя: частей у «Цадмир» нет.
      final r = receivablesOf(ReceivablesSnapshot(invoices: <Invoice>[inv]));
      expect(r.partLines, 0);
      final text = unpaidServicesNoteText(
        asOf: '04.12.2026',
        amount: 2100,
        partLines: r.partLines,
      );
      expect(text, isNot(contains('частично')));
      expect(text, startsWith('на 04.12.2026 · '));
    });
  });

  // Ревмотесты 3 × 900: часть в платеже 3 единицы, часть в счёте 0. По qty
  // (1 + 1) вышло бы 2 — так видно, что разрез считает units (у строки
  // «2 шт.» 1 + 1 случайно совпало бы с 2).
  group('отчёты по платежам и счетам: units, а не qty', () {
    final s = _split(3);
    final input = _input(
      payments: <Payment>[s.payment],
      invoices: <Invoice>[s.invoice],
    );
    final ctx = _ctx(input);

    test('«Доходы → По направлениям»: Ревматология — 3 услуги', () {
      final d = buildReport(kReportIncome, ctx, const <String, String?>{
        'view': kIncomeViewDirection,
      });
      final rheum = _row(d, 'rheum');
      expect(rheum['qty'], 3);
      expect(rheum['accrued'], 2700);
      expect(_row(d, 'analyses')['qty'], 1);
    });

    test('«По услугам», разрез «Услуга × врач»: Ревмотесты × Врач Д. — 3', () {
      final d = buildReport(kReportServices, ctx, const <String, String?>{
        'view': 'cross',
      });
      expect(_row(d, 'r|d1')['qty'], 3);
      expect(_row(d, 'r|d1')['accrued'], 2700);
    });

    test('«По врачам», разрез «Врач × услуга»: Врач Д. × Ревмотесты — 3', () {
      final d = buildReport(kReportPerformers, ctx, const <String, String?>{
        'view': 'cross',
      });
      expect(_row(d, 'd1|r')['qty'], 3);
      expect(_row(d, 'd1|oak')['qty'], 1);
    });

    test('«По услугам» с отбором «Врач»: Ревмотесты — 3', () {
      final d = buildReport(kReportServices, ctx, const <String, String?>{
        'cross': 'd1',
      });
      expect(_row(d, 'r')['qty'], 3);
      expect(_row(d, 'r')['accrued'], 2700);
    });

    test('«По врачам» с отбором «Услуга»: Врач Д. по Ревмотестам — 3', () {
      final d = buildReport(kReportPerformers, ctx, const <String, String?>{
        'cross': 'r',
      });
      expect(_row(d, 'd1')['qty'], 3);
      expect(_row(d, 'd1')['accrued'], 2700);
    });

    test('«Цадмир»: обычный платёж 3 шт. — во всех разрезах 3, как было', () {
      final w = _ctx(_input(payments: <Payment>[_whole(3)]));
      expect(
        _row(
          buildReport(kReportIncome, w, const <String, String?>{
            'view': kIncomeViewDirection,
          }),
          'rheum',
        )['qty'],
        3,
      );
      expect(
        _row(
          buildReport(kReportServices, w, const <String, String?>{
            'view': 'cross',
          }),
          'r|d1',
        )['qty'],
        3,
      );
      expect(
        _row(
          buildReport(kReportPerformers, w, const <String, String?>{
            'cross': 'r',
          }),
          'd1',
        )['qty'],
        3,
      );
      expect(
        _row(
          buildReport(kReportServices, w, const <String, String?>{
            'cross': 'd1',
          }),
          'r',
        )['qty'],
        3,
      );
    });
  });

  group('отчёт 16: чек части приёма пропущен — сказано по платежам', () {
    final s = _split(2);

    /// Посещение, оплаченное частью: ссылки на платёж и счёт.
    final visit = Visit(
      id: 'v1',
      patientId: 'pat1',
      mrn: '0001',
      patientName: 'Асанова Айгуль',
      birthYear: 1980,
      status: kVisitPaid,
      queueNumber: 7,
      day: _day,
      servicePrice: 2100,
      paymentId: 'pay1',
      invoiceId: 'pay1__debt',
      items: const <VisitItem>[
        VisitItem(serviceId: 'oak', name: 'ОАК', price: 300),
        VisitItem(serviceId: 'r', name: 'Ревмотесты', price: 900, qty: 2),
      ],
    );

    ReportData r16({
      String? source,
      bool visitsFailed = false,
      List<Payment>? payments,
      List<Visit>? visits,
    }) {
      final input = _input(
        payments: payments ?? <Payment>[s.payment],
        invoices: <Invoice>[s.invoice],
        visits: visitsFailed ? const <Visit>[] : (visits ?? <Visit>[visit]),
        completeness: LedgerCompleteness(
          failed: visitsFailed ? const <String>{kSecVisits} : const <String>{},
        ),
      );
      return buildReport(kReportPriceDeviation, _ctx(input), <String, String?>{
        'source': source,
        'show': 'all',
      });
    }

    bool claimsChecked(ReportData d) => <String>[
      ...d.notes,
      ...d.warnings,
    ].any((n) => n.contains('сверен по своим строкам'));

    test('«Строки: Чек» — не сверялись здесь, где сверяются; не «сверен»', () {
      final d = r16(source: kPriceSourcePayment);
      expect(d.rows, isEmpty);
      expect(claimsChecked(d), isFalse);
      final note = d.notes.singleWhere((n) => n.contains('Чеков части приёма'));
      expect(note, contains(': 1 '));
      expect(note, contains('не сверялись'));
      expect(note, contains('«Все»'));
      expect(note, contains('«Приём без чека»'));
    });

    test(
      '«Строки: Чек», «Приёмы» не загрузились — пропуск всё равно назван',
      () {
        final d = r16(source: kPriceSourcePayment, visitsFailed: true);
        expect(claimsChecked(d), isFalse);
        expect(
          d.notes.where((n) => n.contains('Чеков части приёма')),
          hasLength(1),
        );
      },
    );

    test('«Все»: приём части сверен по своим строкам — это и сказано', () {
      final d = r16();
      expect(d.rows.map((r) => r.id), <String>['visits/v1#0', 'visits/v1#1']);
      expect(claimsChecked(d), isTrue);
      expect(
        <String>[
          ...d.notes,
          ...d.warnings,
        ].where((n) => n.contains('не сверены')),
        isEmpty,
      );
    });

    test('«Все», «Приёмы» не загрузились — чек части назван несверенным, '
        'а не пропущен молча', () {
      final d = r16(visitsFailed: true);
      expect(d.rows, isEmpty);
      expect(claimsChecked(d), isFalse);
      final w = d.warnings.singleWhere((n) => n.contains('Чеков части приёма'));
      expect(w, contains(': 1 '));
      expect(w, contains('«Приёмы» не загрузились'));
      expect(w, contains('НЕ значит, что отклонений нет'));
    });

    test('«Все», приём части не в выборке (другой день) — тоже назван', () {
      final input = _input(
        payments: <Payment>[s.payment],
        invoices: <Invoice>[s.invoice],
      );
      final d = buildReport(
        kReportPriceDeviation,
        _ctx(input),
        const <String, String?>{'show': 'all'},
      );
      expect(claimsChecked(d), isFalse);
      final w = d.warnings.singleWhere((n) => n.contains('Чеков части приёма'));
      expect(w, contains(': 1 '));
      expect(w, contains('не сверены'));
    });

    test('«Цадмир»: обычный чек — о частях ни слова, строки чека сверены', () {
      for (final source in <String?>[null, kPriceSourcePayment]) {
        final d = r16(
          source: source,
          payments: <Payment>[_whole(2)],
          visits: const <Visit>[],
        );
        expect(
          <String>[...d.notes, ...d.warnings].where(
            (n) => n.contains('Чеков части') || n.contains('оплаченный частью'),
          ),
          isEmpty,
          reason: '$source',
        );
        expect(
          d.rows.where((r) => r.id.startsWith('payments/payW#')),
          hasLength(2),
          reason: '$source',
        );
      }
    });
  });
}
