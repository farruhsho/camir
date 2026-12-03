import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

// ── Неделя 01.12–07.12.2026, «сегодня» — 07.12 ─────────────────────────────

final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _item(
  String service,
  num price, {
  String? serviceId,
  String? performer,
  num discount = 0,
}) => PaymentItem(
  service: service,
  price: price,
  serviceId: serviceId,
  performerId: performer,
  performerName: performer == null ? null : 'Врач $performer',
  discount: discount,
);

Payment _pay(
  String id,
  int day,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  List<PaymentItem>? items,
  String status = kPayPaid,
  String? patientId,
  String? invoiceId,
  String? shiftId,
  String? refundShiftId,
  int? refundDay,
  num? refundedAmount,
  String by = 'k1',
  String? refundedBy,
  String? overrideReason,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: patientId,
  patientName: patientId == null ? 'Без карты' : 'Пациент $patientId',
  items: items ?? <PaymentItem>[_item('Оплата по счёту', total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: _d(day),
  invoiceId: invoiceId,
  shiftId: shiftId,
  refundShiftId: refundShiftId,
  refundDay: refundDay == null ? null : _d(refundDay),
  refundedAmount: refundedAmount,
  createdBy: by,
  createdAt: _at(day),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
  refundedBy: refundedBy,
  overrideReason: overrideReason,
);

PaymentRefund _refund(
  String id,
  String paymentId,
  int day,
  MethodAmounts a, {
  String shiftId = 's1',
  String by = 'k1',
}) => PaymentRefund(
  id: id,
  clinicId: 'c1',
  paymentId: paymentId,
  amount: a.total,
  amounts: a,
  reason: 'Отказ от услуги',
  refundDay: _d(day),
  shiftId: shiftId,
  createdBy: by,
  createdAt: _at(day, 14),
);

Invoice _inv(
  String id,
  int day,
  List<PaymentItem> items, {
  String status = kInvoiceOpen,
  String? patientId,
  String? shiftId,
}) => Invoice(
  id: id,
  clinicId: 'c1',
  patientId: patientId,
  patientName: 'Пациент $patientId',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  status: status,
  day: _d(day),
  shiftId: shiftId,
  createdBy: 'k1',
  createdAt: _at(day, 10),
  cancelReason: status == kInvoiceCancelled ? 'Ошибка оформления' : null,
);

CashExpense _exp(
  String id,
  int day,
  num amount, {
  String method = kPayCash,
  String category = 'Хозтовары',
  String? shiftId,
  bool voided = false,
  String by = 'k1',
}) => CashExpense(
  id: id,
  clinicId: 'c1',
  amount: amount,
  category: category,
  method: method,
  day: _d(day),
  shiftId: shiftId,
  createdBy: by,
  createdAt: _at(day, 15),
  voided: voided,
  voidReason: voided ? 'Введён дважды по ошибке' : null,
);

Visit _visit(String id, int day, String patientId, String status, num? price) =>
    Visit(
      id: id,
      patientId: patientId,
      mrn: 'M-$patientId',
      patientName: 'Пациент $patientId',
      birthYear: 1980,
      servicePrice: price,
      status: status,
      day: _d(day),
    );

// ── Сценарий недели ──────────────────────────────────────────────────────────
// Смены: s1 — 01.12 08:00 → 03.12 20:00 (закрыта), s2 — 04.12 08:00 →
// 05.12 20:00 (закрыта), s3 — открыта 07.12 08:00.

final List<Payment> _payments = <Payment>[
  // Частичная оплата долга по счёту I1 (5000): 2000 наличными, потом 3000
  // картой — счёт погашен.
  _pay('P1', 1, 2000, patientId: 'A', invoiceId: 'I1', shiftId: 's1'),
  _pay(
    'P2',
    3,
    3000,
    method: kPayCard,
    patientId: 'A',
    invoiceId: 'I1',
    shiftId: 's1',
  ),
  // Скидка: ОАК 1000 − 200.
  _pay(
    'P3',
    2,
    800,
    patientId: 'B',
    shiftId: 's1',
    items: <PaymentItem>[
      _item(
        'ОАК',
        1000,
        serviceId: 'svc-oak',
        performer: 'lab-1',
        discount: 200,
      ),
    ],
  ),
  // Смешанная оплата.
  _pay(
    'P4',
    2,
    1500,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 500, kPayCard: 1000},
    patientId: 'C',
    shiftId: 's1',
    items: <PaymentItem>[
      _item('Фиброскан', 1000, serviceId: 'svc-fib', performer: 'doc-1'),
      _item('Консультация', 500, serviceId: 'svc-cons', performer: 'doc-2'),
    ],
  ),
  // Старый полный возврат (без refunded_amount) 04.12 в смене s2.
  _pay(
    'P5',
    2,
    600,
    status: kPayRefunded,
    patientId: 'B',
    shiftId: 's1',
    refundShiftId: 's2',
    refundDay: 4,
    refundedBy: 'k2',
    items: <PaymentItem>[
      _item('Консультация', 600, serviceId: 'svc-cons', performer: 'doc-2'),
    ],
  ),
  // Частичный возврат по новой схеме: 500 из 2000.
  _pay(
    'P6',
    3,
    2000,
    method: kPayCard,
    patientId: 'D',
    shiftId: 's1',
    refundedAmount: 500,
    items: <PaymentItem>[
      _item('Пакет', 2000, serviceId: 'svc-pack', performer: 'doc-1'),
    ],
  ),
  // Полный возврат по новой схеме: документ + статус на платеже.
  _pay(
    'P7',
    3,
    300,
    status: kPayRefunded,
    shiftId: 's1',
    refundDay: 3,
    refundedAmount: 300,
    items: <PaymentItem>[
      _item('ОАК', 300, serviceId: 'svc-oak', performer: 'lab-1'),
    ],
  ),
  // Исключение «без смены» по праву cash.override.
  _pay(
    'P8',
    6,
    400,
    patientId: 'E',
    by: 'k2',
    overrideReason: 'Касса закрыта, срочный приём',
    items: <PaymentItem>[
      _item('Консультация', 400, serviceId: 'svc-cons', performer: 'doc-2'),
    ],
  ),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  _refund('R1', 'P6', 3, const MethodAmounts(card: 500)),
  _refund('R2', 'P7', 3, const MethodAmounts(cash: 300)),
];

final List<Invoice> _invoices = <Invoice>[
  _inv(
    'I1',
    1,
    <PaymentItem>[
      _item('Фиброскан', 5000, serviceId: 'svc-fib', performer: 'doc-1'),
    ],
    status: kInvoicePaid,
    patientId: 'A',
    shiftId: 's1',
  ),
  _inv(
    'I2',
    4,
    <PaymentItem>[
      _item('Консультация', 1200, serviceId: 'svc-cons', performer: 'doc-2'),
    ],
    patientId: 'F',
    shiftId: 's2',
  ),
  _inv(
    'I3',
    4,
    <PaymentItem>[_item('ОАК', 700, serviceId: 'svc-oak')],
    status: kInvoiceCancelled,
    patientId: 'G',
    shiftId: 's2',
  ),
];

final List<CashExpense> _expenses = <CashExpense>[
  _exp('E1', 2, 100, shiftId: 's1'),
  // Сторно: ошибочный расход погашен.
  _exp('E2', 2, 999, category: 'Аренда', shiftId: 's1', voided: true),
  _exp(
    'E3',
    5,
    250,
    method: kPayCard,
    category: 'хозтовары',
    shiftId: 's2',
    by: 'k2',
  ),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 200,
    reason: 'Инкассация',
    day: _d(2),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(2, 16),
  ),
];

final List<CashAdjustment> _adjustments = <CashAdjustment>[
  // Внесение размена.
  CashAdjustment(
    id: 'A1',
    clinicId: 'c1',
    type: kAdjDeposit,
    amount: 500,
    method: kPayCash,
    reason: 'Размен',
    day: _d(1),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(1, 9),
  ),
  // Корректировка ЗАКРЫТОЙ смены s1 бухгалтером 05.12.
  CashAdjustment(
    id: 'A2',
    clinicId: 'c1',
    type: kAdjCorrectionOut,
    amount: 50,
    method: kPayCash,
    reason: 'Не проведён расход на воду 02.12',
    day: _d(5),
    shiftId: 's2',
    targetShiftId: 's1',
    createdBy: 'buh',
    createdAt: _at(5, 11),
  ),
];

CashShift _shift(
  String id, {
  required DateTime opened,
  DateTime? closed,
  num opening = 0,
  num? counted,
  num? expected,
  ShiftReport? report,
}) => CashShift(
  id: id,
  day: DateRange.iso(opened),
  openedAt: opened,
  closedAt: closed,
  openingAmount: opening,
  countedAmount: counted,
  expectedAmount: expected,
  status: closed == null ? kShiftOpen : kShiftClosed,
  report: report,
);

/// Снимок s1, каким его записала касса при закрытии 03.12.
ShiftReport _s1Snapshot() => ShiftReport.compute(
  shift: _shift('s1', opened: _at(1, 8), closed: _at(3, 20), opening: 1000),
  payments: _payments,
  refundedPayments: _payments.where((p) => p.isRefunded).toList(),
  refunds: _refunds,
  expenses: _expenses,
  withdrawals: _withdrawals,
  adjustments: _adjustments,
  invoices: _invoices,
  counted: 5100,
);

final CashShift _s1 = _shift(
  's1',
  opened: _at(1, 8),
  closed: _at(3, 20),
  opening: 1000,
  counted: 5100,
  report: _s1Snapshot(),
);
final CashShift _s2 = _shift(
  's2',
  opened: _at(4, 8),
  closed: _at(5, 20),
  opening: 4800,
  counted: 4200,
  expected: 4200,
);
final CashShift _s3 = _shift('s3', opened: _at(7, 8), opening: 2500);

FinanceLedger _ledger({
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => FinanceLedger.compute(
  LedgerInput(
    range: _week,
    today: _today,
    payments: _payments,
    // Выборка по refund_day: старый возврат P5 и полный новый P7.
    refundedPayments: _payments.where((p) => p.isRefunded).toList(),
    refunds: _refunds,
    invoices: _invoices,
    expenses: _expenses,
    withdrawals: _withdrawals,
    adjustments: _adjustments,
    shifts: <CashShift>[_s1, _s2, _s3],
    openShift: _s3,
    visits: <Visit>[
      _visit('V1', 5, 'F', kVisitAwaitingPayment, 1500),
      _visit('V2', 6, 'A', kVisitAwaitingPayment, null),
      _visit('V3', 6, 'G', kVisitCancelled, 900),
    ],
    receivables: ReceivablesSnapshot(
      invoices: _invoices,
      payments: _payments.where((p) => p.invoiceId != null).toList(),
      awaitingVisits: <Visit>[
        _visit('V1', 5, 'F', kVisitAwaitingPayment, 1500),
        _visit('V2', 6, 'A', kVisitAwaitingPayment, null),
      ],
    ),
    staffNames: const <String, String>{'k1': 'Кассир 1', 'k2': 'Кассир 2'},
    clinicNames: const <String, String>{'c1': 'Цадмир'},
    completeness: completeness,
  ),
);

num _sum(Iterable<num?> xs) => xs.fold<num>(0, (s, x) => s + (x ?? 0));

void main() {
  group('Показатели §3 на типовой неделе', () {
    final l = _ledger();
    final t = l.totals;

    test('поступило — все платежи по дню платежа, по способам', () {
      expect(t.receivedTotal, 10600);
      expect(t.received, const MethodAmounts(cash: 4600, card: 6000));
      expect(t.paymentsCount, 8);
      expect(t.debtCollected, 5000);
    });

    test('начислено: прямые продажи + счета; оплата долга не удваивает', () {
      // I1 начислен счётом (5000). Его оплаты P1+P2 (5000) — это деньги, а не
      // второе начисление. Аннулированный I3 не начислен вовсе.
      expect(t.accruedInvoices, 5000 + 1200);
      expect(t.accruedDirect, 800 + 1500 + 600 + 2000 + 300 + 400);
      expect(t.accrued, 11800);
    });

    test('скидка — начислено после скидки', () {
      final oak = l
          .buckets(LedgerGroup.service)
          .firstWhere((b) => b.key == 'svc-oak');
      expect(oak.accrued, 800 + 300, reason: 'ОАК 1000 − 200 и ОАК 300');
    });

    test(
      'возвраты: старый полный, новый частичный, новый полный — по разу',
      () {
        expect(t.refundsTotal, 600 + 500 + 300);
        expect(t.refunds, const MethodAmounts(cash: 900, card: 500));
        expect(t.refundsCount, 3);
      },
    );

    test('чистые поступления, расходы (сторно не в счёт), результат', () {
      expect(t.netReceipts, 9200);
      expect(t.expensesTotal, 350, reason: 'погашенный E2 на 999 выбыл');
      expect(t.expenses, const MethodAmounts(cash: 100, card: 250));
      expect(t.expensesCount, 2);
      expect(t.result, 8850);
    });

    test('изъятия, внесения, корректировки и движение наличных', () {
      expect(t.withdrawals, 200);
      expect(t.deposits, 500);
      expect(t.correctionsIn, 0);
      expect(t.correctionsOut, 50);
      // Поправка закрытой смены ящик не трогает: 4600 − 900 − 200 − 100 + 500.
      expect(t.cashMovement, 3900);
    });

    test('средний чек — только прямые продажи', () {
      expect(t.directSalesCount, 6);
      expect(t.averageCheck, closeTo(5600 / 6, 0.0001));
    });

    test('пациенты — уникальные, отменённый приём и аноним не в счёт', () {
      expect(t.patients, 6, reason: 'A, B, C, D, E и F из приёма');
      expect(t.anonymousChecks, 1);
    });

    test('оплачено и не оплачено услуг', () {
      // P3 (1) + P4 (2) + P6 (1, вернули часть) + P8 (1); P5 и P7 вернули целиком.
      expect(t.paidServicesCount, 5);
      expect(t.paidServicesAmount, 800 + 1500 + 2000 + 400);
      // I2 (1 услуга) + два приёма «ждёт оплаты».
      expect(t.unpaidServicesCount, 3);
    });

    test('дебиторка — арифметика счетов + приёмы, без цены — словами', () {
      final r = t.receivables!;
      expect(r.invoicesDue, 1200, reason: 'I1 погашен, I3 аннулирован');
      expect(r.visitsDue, 1500);
      expect(r.unpricedVisits, 1);
      expect(r.isExact, isFalse);
      expect(t.receivablesTotal, 2700);
      expect(l.warnings.any((w) => w.contains('без цены')), isTrue);
    });

    test('дебиторка на дату — до второй оплаты долг по I1 был 3000', () {
      final r = receivablesOf(
        ReceivablesSnapshot(
          invoices: _invoices,
          payments: _payments.where((p) => p.invoiceId != null).toList(),
        ),
        asOfIso: _d(2),
      );
      expect(r.invoicesDue, 3000);
      expect(r.debts.single.invoice.id, 'I1');
    });

    test('остаток наличных — открытая смена по той же формуле', () {
      expect(t.cashOnHand, 2500);
    });

    test('операция вне смены по исключению помечена', () {
      expect(t.overrideCount, 1);
      final op = l.operations.firstWhere((o) => o.docId == 'P8');
      expect(op.isOverride, isTrue);
      expect(op.shiftId, isNull);
    });
  });

  group('Разрезы складываются в итоги', () {
    final l = _ledger();
    final t = l.totals;

    test('по дням — все дни до «сегодня», пустой день — ноль', () {
      final days = l.buckets(LedgerGroup.day);
      expect(days.map((b) => b.key), <String>[
        for (var d = 1; d <= 7; d++) _d(d),
      ]);
      expect(_sum(days.map((b) => b.received)), t.receivedTotal);
      expect(_sum(days.map((b) => b.refunds)), t.refundsTotal);
      expect(_sum(days.map((b) => b.expenses)), t.expensesTotal);
      expect(_sum(days.map((b) => b.accrued)), t.accrued);
      final d2 = days[1];
      expect(d2.received, 800 + 1500 + 600);
      expect(d2.patients, 2, reason: 'B и C');
      expect(days[6].received, 0, reason: '07.12 без операций — ноль');
    });

    test('будущие дни не рисуются нулями', () {
      final l2 = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
          today: _today,
          payments: _payments,
        ),
      );
      expect(l2.buckets(LedgerGroup.day).length, 7);
      expect(l2.buckets(LedgerGroup.month).single.label, 'декабрь 2026');
    });

    test('по неделям, месяцам, годам — та же сумма', () {
      for (final g in <LedgerGroup>[
        LedgerGroup.week,
        LedgerGroup.month,
        LedgerGroup.year,
      ]) {
        expect(_sum(l.buckets(g).map((b) => b.received)), 10600, reason: '$g');
      }
      final weeks = l.buckets(LedgerGroup.week);
      expect(weeks.map((b) => b.key), <String>['2026-11-30', '2026-12-07']);
      expect(weeks.first.patients, 6);
    });

    test('по способам', () {
      final m = {for (final b in l.buckets(LedgerGroup.method)) b.key: b};
      expect(m[kPayCash]!.received, 4600);
      expect(m[kPayCard]!.received, 6000);
      expect(m[kPayCash]!.refunds, 900);
      expect(m[kPayCard]!.expenses, 250);
      expect(m[kPayCard]!.accrued, isNull, reason: 'начисление не деньги');
    });

    test(
      'по услугам: начисление сходится, возвраты — точно или «без разбивки»',
      () {
        final s = {for (final b in l.buckets(LedgerGroup.service)) b.key: b};
        expect(s['svc-fib']!.accrued, 6000);
        expect(s['svc-cons']!.accrued, 500 + 600 + 400 + 1200);
        expect(s['svc-pack']!.accrued, 2000);
        expect(_sum(s.values.map((b) => b.accrued)), t.accrued);
        expect(s['svc-cons']!.refunds, 600, reason: 'старый полный возврат P5');
        expect(
          s['svc-oak']!.refunds,
          300,
          reason: 'полный возврат P7 одним документом',
        );
        expect(s[kUnallocatedRefundKey]!.refunds, 500, reason: 'частичный P6');
        expect(_sum(s.values.map((b) => b.refunds)), t.refundsTotal);
        expect(s['svc-fib']!.received, isNull);
        expect(s['svc-cons']!.qty, 4);
      },
    );

    test('по исполнителям', () {
      final p = {for (final b in l.buckets(LedgerGroup.performer)) b.key: b};
      expect(p['doc-1']!.accrued, 1000 + 2000 + 5000);
      expect(p['doc-2']!.accrued, 2700);
      expect(p['lab-1']!.accrued, 1100);
      expect(p['doc-1']!.label, 'Врач doc-1');
    });

    test('по кассирам', () {
      final c = {for (final b in l.buckets(LedgerGroup.cashier)) b.key: b};
      expect(c['k1']!.received, 10200);
      expect(c['k1']!.refunds, 800);
      expect(c['k2']!.received, 400);
      expect(c['k2']!.refunds, 600, reason: 'старый возврат оформил k2');
      expect(c['k2']!.expenses, 250);
      expect(c['k1']!.label, 'Кассир 1');
    });

    test('по клиникам', () {
      final c = l.buckets(LedgerGroup.clinic).single;
      expect(c.label, 'Цадмир');
      expect(c.received, 10600);
      expect(c.accrued, 11800);
      expect(c.result, 8850);
    });

    test('по статьям — без учёта регистра, сторно не в сумме', () {
      final e = {
        for (final b in l.buckets(LedgerGroup.expenseCategory)) b.key: b,
      };
      expect(e['хозтовары']!.expenses, 350);
      expect(e['хозтовары']!.label, 'Хозтовары');
      expect(e['аренда']!.expenses, 0);
      expect(e['аренда']!.operations, 1, reason: 'погашенный виден');
    });
  });

  group('Расшифровка = столбец', () {
    final l = _ledger();

    test('день: операции и итоги, погашенное видно', () {
      final d = l.drill(LedgerGroup.day, _d(2));
      expect(d.title, '02.12.2026');
      expect(d.received, 2900);
      expect(d.expenses, 100);
      expect(d.withdrawals, 200);
      expect(d.voidedCount, 1);
      expect(d.operations.map((o) => o.docId).toSet(), <String>{
        'P3',
        'P4',
        'P5',
        'E1',
        'E2',
        'W1',
      });
    });

    test('каждая расшифровка дня равна своему столбцу', () {
      for (final b in l.buckets(LedgerGroup.day)) {
        final d = l.drill(LedgerGroup.day, b.key);
        expect(d.received, b.received, reason: b.key);
        expect(d.refunds, b.refunds, reason: b.key);
        expect(d.expenses, b.expenses, reason: b.key);
        expect(d.accrued, b.accrued, reason: b.key);
      }
    });

    test('способ: смешанный платёж — своей долей', () {
      final d = l.drill(LedgerGroup.method, kPayCard);
      expect(d.received, 6000);
      final p4 = d.operations.firstWhere((o) => o.docId == 'P4');
      expect(p4.effectiveAmount, 1000);
      expect(p4.amount, 1500);
      expect(p4.methodLabel, 'Карта');
    });

    test('услуга: строки чеков и счетов', () {
      final d = l.drill(LedgerGroup.service, 'svc-cons');
      expect(d.accrued, 2700);
      expect(d.refunds, 600);
      expect(d.title, 'Консультация');
    });

    test('у операции есть ссылка на документ, пациент и автор', () {
      final r = l.operations.firstWhere((o) => o.docId == 'R1');
      expect(r.collection, 'payment_refunds');
      expect(r.paymentId, 'P6');
      expect(r.patientName, 'Пациент D');
      expect(r.by, 'k1');
      final legacy = l.operations.firstWhere(
        (o) => o.type == LedgerOpType.refund && o.legacy,
      );
      expect(legacy.collection, 'payments');
      expect(legacy.docId, 'P5');
    });
  });

  group('Смены: снимок, пересчёт, поправка после закрытия', () {
    final l = _ledger();
    final lines = {for (final s in l.shiftLines) s.key: s};

    test('закрытая смена: пересчёт сходится со снимком', () {
      final s1 = lines['s1']!;
      expect(s1.partial, isFalse);
      expect(s1.recomputed!.expectedCash, 5100);
      expect(s1.snapshot!.expectedCash, 5100);
      expect(s1.drift, 0);
      expect(s1.hasDrift, isFalse);
    });

    test('поправка закрытой смены — рядом со снимком, а не в нём', () {
      final s1 = lines['s1']!;
      expect(s1.postCloseOut, 50);
      expect(s1.postCloseNet, -50);
      expect(s1.snapshot!.expectedCash, 5100, reason: 'снимок не меняется');
      // И ящик следующей смены поправка не тронула.
      expect(lines['s2']!.recomputed!.adjustmentsOut, 0);
    });

    test('смена старше снимка сравнивается с expected_amount', () {
      final s2 = lines['s2']!;
      expect(s2.snapshot, isNull);
      expect(s2.storedExpected, 4200);
      expect(s2.recomputed!.refunds.cash, 600, reason: 'старый возврат P5');
      expect(s2.drift, 0);
    });

    test('операции вне смены — отдельной строкой, не пропадают', () {
      final outside = lines['']!;
      expect(outside.shift, isNull);
      expect(outside.label, 'Вне смены');
      expect(outside.bucket!.received, 400);
    });

    test('сторно расхода после закрытия видно как расхождение снимка', () {
      // Расход E1 погасили уже после закрытия s1: снимок заморожен, пересчёт
      // его больше не вычитает.
      final voidedLater = <CashExpense>[
        _exp('E1', 2, 100, shiftId: 's1', voided: true),
        ..._expenses.where((e) => e.id != 'E1'),
      ];
      final l2 = FinanceLedger.compute(
        LedgerInput(
          range: _week,
          today: _today,
          payments: _payments,
          refundedPayments: _payments.where((p) => p.isRefunded).toList(),
          refunds: _refunds,
          invoices: _invoices,
          expenses: voidedLater,
          withdrawals: _withdrawals,
          adjustments: _adjustments,
          shifts: <CashShift>[_s1],
        ),
      );
      final s1 = l2.shiftLines.firstWhere((s) => s.key == 's1');
      expect(s1.drift, 100);
      expect(s1.hasDrift, isTrue);
    });
  });

  group('Неполнота проходит до результата', () {
    test('не загрузились расходы — расходы и результат не посчитаны', () {
      final l = _ledger(
        completeness: const LedgerCompleteness(failed: <String>{kSecExpenses}),
      );
      expect(l.totals.expenses, isNull);
      expect(l.totals.result, isNull);
      expect(l.totals.receivedTotal, 10600, reason: 'платежи-то загружены');
      expect(l.isFailed(LedgerMetric.result), isTrue);
      expect(l.isFailed(LedgerMetric.received), isFalse);
      expect(l.buckets(LedgerGroup.day).first.expenses, isNull);
      expect(l.warnings.any((w) => w.contains('НЕ ноль')), isTrue);
    });

    test('усечены платежи — значение есть, но помечено «не меньше»', () {
      final l = _ledger(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      expect(l.totals.receivedTotal, 10600);
      expect(l.isPartial(LedgerMetric.received), isTrue);
      expect(l.isPartial(LedgerMetric.result), isTrue);
      expect(l.isPartial(LedgerMetric.expenses), isFalse);
      expect(l.warnings.any((w) => w.contains('потолок выборки')), isTrue);
    });

    test('нечитаемые документы — сказано, сколько', () {
      final l = _ledger(
        completeness: const LedgerCompleteness(
          unreadable: <String, int>{kSecRefunds: 2},
        ),
      );
      expect(l.isPartial(LedgerMetric.refunds), isTrue);
      expect(
        l.warnings.any((w) => w.contains('«Возвраты»') && w.contains('2')),
        isTrue,
      );
      expect(l.completeness.isComplete, isFalse);
    });

    test('не загрузилась задолженность — null, а не ноль долгов', () {
      final l = _ledger(
        completeness: const LedgerCompleteness(
          failed: <String>{kSecReceivables},
        ),
      );
      expect(l.totals.receivables, isNull);
      expect(l.totals.unpaidServicesCount, isNull);
    });

    test('открытая смена шире периода — остаток не выдумывается', () {
      final l = FinanceLedger.compute(
        LedgerInput(
          range: DateRange.day(DateTime(2026, 12, 8)),
          today: DateTime(2026, 12, 8, 10),
          openShift: _s3,
        ),
      );
      expect(l.totals.cashOnHand, isNull);
      expect(l.warnings.any((w) => w.contains('Остаток наличных')), isTrue);
    });

    test('возврат без даты не теряется молча', () {
      final noDay = Payment(
        id: 'PX',
        patientName: 'X',
        items: const <PaymentItem>[],
        total: 100,
        method: kPayCash,
        status: kPayRefunded,
        day: _d(1),
      );
      final l = FinanceLedger.compute(
        LedgerInput(range: _week, today: _today, refundedPayments: [noDay]),
      );
      expect(l.totals.refundsTotal, 0);
      expect(l.warnings.any((w) => w.contains('без даты')), isTrue);
    });
  });

  group('Сравнение периодов', () {
    test('дельта и проценты; рост с нуля процентом не выражается', () {
      expect(const LedgerDelta(1200, 1000).absolute, 200);
      expect(const LedgerDelta(1200, 1000).percent, closeTo(20, 1e-9));
      expect(const LedgerDelta(500, 0).percent, isNull);
      expect(const LedgerDelta(null, 1000).absolute, isNull);
      expect(const LedgerDelta(800, -1000).percent, closeTo(180, 1e-9));
    });

    test('сравнение двух ledger по показателю', () {
      final cur = _ledger();
      final prev = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2026, 11, 24), DateTime(2026, 11, 30)),
          today: _today,
        ),
      );
      final d = cur.delta(LedgerMetric.received, prev);
      expect(d.current, 10600);
      expect(d.previous, 0);
      expect(d.percent, isNull);
      expect(
        cur.delta(LedgerMetric.averageCheck, prev).absolute,
        isNull,
        reason: 'в прошлом периоде чеков не было — средний чек не 0',
      );
    });
  });

  group('Касса = ledger за день', () {
    // Один день, одна открытая смена, все операции в ней. Касса (экран),
    // снимок закрытия и «Финансы» обязаны показать одни и те же числа.
    final shift = _shift('d', opened: _at(2, 8), opening: 1500);
    final pays = <Payment>[
      _pay(
        'a',
        2,
        1000,
        shiftId: 'd',
        patientId: 'A',
        items: [_item('ОАК', 1000, serviceId: 'svc-oak')],
      ),
      _pay(
        'b',
        2,
        700,
        method: kPayCard,
        shiftId: 'd',
        patientId: 'B',
        items: [_item('Консультация', 700, serviceId: 'svc-cons')],
      ),
      _pay(
        'c',
        2,
        900,
        method: kPayMixed,
        splits: <String, num>{kPayCash: 400, kPayTransfer: 500},
        shiftId: 'd',
        patientId: 'C',
        items: [_item('Фиброскан', 900, serviceId: 'svc-fib')],
      ),
      _pay('debt', 2, 300, shiftId: 'd', patientId: 'D', invoiceId: 'I9'),
      _pay(
        'old',
        2,
        200,
        status: kPayRefunded,
        shiftId: 'd',
        refundShiftId: 'd',
        refundDay: 2,
        patientId: 'E',
        items: [_item('ОАК', 200, serviceId: 'svc-oak')],
      ),
    ];
    final docs = <PaymentRefund>[
      _refund('rb', 'b', 2, const MethodAmounts(card: 100), shiftId: 'd'),
    ];
    final exps = <CashExpense>[
      _exp('e1', 2, 120, shiftId: 'd'),
      _exp('e2', 2, 80, method: kPayTransfer, shiftId: 'd'),
      _exp('e3', 2, 500, shiftId: 'd', voided: true),
    ];
    final wds = <CashWithdrawal>[
      CashWithdrawal(
        id: 'w',
        amount: 300,
        day: _d(2),
        shiftId: 'd',
        createdAt: _at(2, 17),
      ),
    ];
    final adjs = <CashAdjustment>[
      CashAdjustment(
        id: 'dep',
        type: kAdjDeposit,
        amount: 1000,
        method: kPayCash,
        reason: 'Размен',
        day: _d(2),
        shiftId: 'd',
        createdAt: _at(2, 9),
      ),
    ];

    final cash = CashSummary.of(
      shift: shift,
      payments: pays,
      refunds: pays.where((p) => p.isRefunded).toList(),
      withdrawals: wds,
      expenses: exps,
      refundDocs: docs,
      adjustments: adjs,
    );
    final ledger = FinanceLedger.compute(
      LedgerInput(
        range: DateRange.day(DateTime(2026, 12, 2)),
        today: DateTime(2026, 12, 2, 20),
        payments: pays,
        refundedPayments: pays.where((p) => p.isRefunded).toList(),
        refunds: docs,
        expenses: exps,
        withdrawals: wds,
        adjustments: adjs,
        shifts: <CashShift>[shift],
        openShift: shift,
      ),
    );
    final t = ledger.totals;

    test('поступило, возвраты, расходы, результат — одни и те же', () {
      expect(t.receivedTotal, cash.grossIncome);
      expect(t.refundsTotal, cash.refunds);
      expect(t.expensesTotal, cash.expenses);
      expect(t.result, cash.net);
      expect(t.paymentsCount, cash.paymentsCount);
      expect(t.withdrawals, cash.withdrawals);
      expect(t.deposits, cash.deposits);
    });

    test('по способам — одни и те же', () {
      expect(t.received!.toBreakdown(), cash.incomeByMethod);
      expect(t.refunds!.toBreakdown(), cash.refundsByMethod);
    });

    test('остаток наличных: касса = «Финансы» = снимок', () {
      // 1500 + (1000 + 400 + 300 + 200) − 200 − 300 − 120 + 1000
      expect(cash.inDrawer, 3780);
      expect(t.cashOnHand, cash.inDrawer);
      final snap = ShiftReport.compute(
        shift: shift,
        payments: pays,
        refundedPayments: pays.where((p) => p.isRefunded).toList(),
        refunds: docs,
        expenses: exps,
        withdrawals: wds,
        adjustments: adjs,
      );
      expect(snap.expectedCash, cash.inDrawer);
      final line = ledger.shiftLines.firstWhere((s) => s.key == 'd');
      expect(line.recomputed!.expectedCash, cash.inDrawer);
    });

    test('средний чек — одно определение', () {
      expect(t.averageCheck, cash.averageCheckOrNull);
    });

    test('дневной срез без смены: движение наличных совпадает', () {
      final day = CashSummary.of(
        payments: pays,
        refunds: pays.where((p) => p.isRefunded).toList(),
        withdrawals: wds,
        expenses: exps,
        refundDocs: docs,
        adjustments: adjs,
      );
      expect(t.cashMovement, day.inDrawer);
      expect(day.inDrawer, cash.inDrawer - shift.openingAmount);
    });
  });
}
