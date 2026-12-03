import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/dashboard/domain/dashboard_money.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:flutter_test/flutter_test.dart';

// «Касса = аналитика = отчёты» (задание владельца, п. 7) — на ОДНОЙ выборке
// документов.
//
// Касса считает сводку смены (`CashSummary` поверх `ShiftReport`), «Финансы»
// — `FinanceLedger`, дашборд и старый модуль «Отчёты» раньше считали каждый
// своей формулой. Теперь дашборд и отчёты обязаны брать числа из того же
// расчёта, и этот тест держит это: стоит кому-то из них снова завести свою
// сумму (вычесть возврат ещё раз, забыть частичный возврат, внесение или
// погашенный расход), и одна из сверок ниже покраснеет.

// Неделя 01.12–07.12.2026, «сейчас» — 07.12 18:00. Смена s1 открыта сегодня в
// 08:00 с остатком 1500; вчерашняя смена s0 закрыта.
final DateTime _now = DateTime(2026, 12, 7, 18);
final DateRange _week = dashboardWindow(_now);
String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

final CashShift _s0 = CashShift(
  id: 's0',
  day: _d(6),
  openedAt: _at(6, 8),
  closedAt: _at(6, 20),
  openingAmount: 1000,
  status: kShiftClosed,
);
final CashShift _s1 = CashShift(
  id: 's1',
  day: _d(7),
  openedAt: _at(7, 8),
  openingAmount: 1500,
  status: kShiftOpen,
);

PaymentItem _item(String service, num price, {String? id, String? doc}) =>
    PaymentItem(
      service: service,
      price: price,
      serviceId: id,
      performerId: doc,
      performerName: doc == null ? null : 'Врач $doc',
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
  required String shiftId,
  int? refundDay,
  String? refundShiftId,
  num? refundedAmount,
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
  createdBy: 'k1',
  createdAt: _at(day, 10),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
);

// ── Документы ──────────────────────────────────────────────────────────────

final List<Payment> _payments = <Payment>[
  // Вчера, закрытая смена s0: в графике недели есть, в «сегодня» — нет.
  _pay(
    'Y1',
    6,
    800,
    shiftId: 's0',
    patientId: 'A',
    items: [_item('ОАК', 800, id: 'svc-oak', doc: 'lab')],
  ),
  // Сегодня, смена s1.
  _pay(
    'P1',
    7,
    1000,
    shiftId: 's1',
    patientId: 'B',
    items: [_item('Консультация', 1000, id: 'svc-cons', doc: 'd1')],
  ),
  // Частичный возврат 500 из 2000 по новой схеме (документ R1).
  _pay(
    'P2',
    7,
    2000,
    method: kPayCard,
    shiftId: 's1',
    patientId: 'C',
    refundedAmount: 500,
    items: [_item('Пакет', 2000, id: 'svc-pack', doc: 'd1')],
  ),
  // Смешанная оплата.
  _pay(
    'P3',
    7,
    1500,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 500, kPayCard: 1000},
    shiftId: 's1',
    patientId: 'D',
    items: [
      _item('Фиброскан', 1000, id: 'svc-fib', doc: 'd2'),
      _item('ОАК', 500, id: 'svc-oak', doc: 'lab'),
    ],
  ),
  // Оплата долга по счёту I1 — в поступлениях, но не в начислении.
  _pay('P4', 7, 3000, shiftId: 's1', patientId: 'E', invoiceId: 'I1'),
  // Полный возврат по новой схеме (документ R2 + статус на платеже).
  _pay(
    'P5',
    7,
    600,
    status: kPayRefunded,
    shiftId: 's1',
    refundDay: 7,
    refundedAmount: 600,
    items: [_item('ОАК', 600, id: 'svc-oak', doc: 'lab')],
  ),
  // Вчерашний платёж, возвращённый сегодня старой схемой (без
  // refunded_amount) в смене s1.
  _pay(
    'Y2',
    6,
    400,
    status: kPayRefunded,
    shiftId: 's0',
    refundShiftId: 's1',
    refundDay: 7,
    patientId: 'F',
    items: [_item('Консультация', 400, id: 'svc-cons', doc: 'd1')],
  ),
];

final List<PaymentRefund> _refundDocs = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P2',
    amount: 500,
    amounts: const MethodAmounts(card: 500),
    reason: 'Отказ от части пакета',
    refundDay: _d(7),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(7, 14),
  ),
  PaymentRefund(
    id: 'R2',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 600,
    amounts: const MethodAmounts(cash: 600),
    reason: 'Ошибка кассира',
    refundDay: _d(7),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(7, 15),
  ),
];

final List<CashExpense> _expenses = <CashExpense>[
  CashExpense(
    id: 'E0',
    clinicId: 'c1',
    amount: 150,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(6),
    shiftId: 's0',
    createdAt: _at(6, 15),
  ),
  CashExpense(
    id: 'E1',
    clinicId: 'c1',
    amount: 200,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(7),
    shiftId: 's1',
    createdAt: _at(7, 15),
  ),
  // Погашенный (сторно): видно перечёркнутым, в расчёт не входит нигде.
  CashExpense(
    id: 'E2',
    clinicId: 'c1',
    amount: 900,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(7),
    shiftId: 's1',
    createdAt: _at(7, 16),
    voided: true,
    voidReason: 'Введён дважды по ошибке',
  ),
  CashExpense(
    id: 'E3',
    clinicId: 'c1',
    amount: 100,
    category: 'Связь',
    method: kPayTransfer,
    day: _d(7),
    shiftId: 's1',
    createdAt: _at(7, 16),
  ),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 300,
    reason: 'Инкассация',
    day: _d(7),
    shiftId: 's1',
    createdAt: _at(7, 17),
  ),
];

final List<CashAdjustment> _adjustments = <CashAdjustment>[
  CashAdjustment(
    id: 'DEP',
    clinicId: 'c1',
    type: kAdjDeposit,
    amount: 1000,
    method: kPayCash,
    reason: 'Размен',
    day: _d(7),
    shiftId: 's1',
    createdAt: _at(7, 9),
  ),
];

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'E',
    patientName: 'Пациент E',
    items: <PaymentItem>[_item('Курс ПВТ', 5000, id: 'svc-pvt')],
    total: 5000,
    status: kInvoiceOpen,
    day: _d(5),
    createdAt: _at(5),
  ),
];

/// Вход единого расчёта — так его собирает загрузчик «Финансов» для окна
/// дашборда (неделя до сегодня, открытая смена — по замку кассы).
LedgerInput _input({CashShift? openShift}) => LedgerInput(
  range: _week,
  today: _now,
  payments: _payments,
  refundedPayments: _payments.where((p) => p.isRefunded).toList(),
  refunds: _refundDocs,
  invoices: _invoices,
  expenses: _expenses,
  withdrawals: _withdrawals,
  adjustments: _adjustments,
  shifts: <CashShift>[_s0, _s1],
  openShift: openShift,
);

/// Что видит касса: документы СЕГОДНЯШНЕГО дня (как подписки
/// `todayPaymentsProvider`, `todayRefundsProvider`, `todayRefundDocsProvider`
/// и т. д., из которых собирает сводку `currentCashSummaryProvider`).
CashSummary _cash({CashShift? shift}) {
  final today = _d(7);
  return CashSummary.of(
    shift: shift,
    payments: _payments.where((p) => p.day == today).toList(),
    refunds: _payments.where((p) => p.refundDay == today).toList(),
    withdrawals: _withdrawals.where((w) => w.day == today).toList(),
    expenses: _expenses.where((e) => e.day == today).toList(),
    refundDocs: _refundDocs.where((r) => r.refundDay == today).toList(),
    adjustments: _adjustments.where((a) => a.day == today).toList(),
    invoices: _invoices.where((i) => i.day == today).toList(),
  );
}

void main() {
  group('Дашборд = единый расчёт = касса (открытая смена)', () {
    final money = dashboardMoneyOf(_input(openShift: _s1), now: _now);
    final cash = _cash(shift: _s1);
    final day = FinanceLedger.compute(
      LedgerInput(
        range: DateRange.day(_now),
        today: _now,
        payments: _payments,
        refundedPayments: _payments.where((p) => p.isRefunded).toList(),
        refunds: _refundDocs,
        invoices: _invoices,
        expenses: _expenses,
        withdrawals: _withdrawals,
        adjustments: _adjustments,
      ),
    ).totals;

    test('поступило сегодня: дашборд = «Финансы» за день = касса', () {
      // 1000 + 2000 + 1500 + 3000 + 600 — все платежи дня, включая оплату
      // долга и позже возвращённый.
      expect(money.receivedToday, 8100);
      expect(money.receivedToday, day.receivedTotal);
      expect(money.receivedToday, cash.grossIncome);
    });

    test('возвраты сегодня — частичный, полный и старой схемы, по разу', () {
      // R1 500 (частичный) + R2 600 (полный, новая схема) + Y2 400 (старая).
      expect(money.refundsToday, 1500);
      expect(money.refundsToday, day.refundsTotal);
      expect(money.refundsToday, cash.refunds);
      expect(money.netToday, 8100 - 1500);
    });

    test('по способам — одна разбивка', () {
      expect(
        money.receivedByMethodToday!.toBreakdown(),
        day.received!.toBreakdown(),
      );
      expect(money.receivedByMethodToday!.toBreakdown(), cash.incomeByMethod);
    });

    test('платежей и средний чек — одно определение', () {
      expect(money.paymentsCountToday, cash.paymentsCount);
      expect(money.averageCheckToday, day.averageCheck);
      expect(money.averageCheckToday, cash.averageCheckOrNull);
    });

    test('«В кассе» на дашборде = «В кассе» у кассира', () {
      // 1500 + наличные (1000 + 500 + 3000 + 600) − возвраты наличными
      // (600 + 400) − изъятие 300 − расход наличными 200 + внесение 1000.
      // Погашенный расход 900 в остаток не входит.
      expect(cash.inDrawer, 6100);
      expect(money.hasOpenShift, isTrue);
      expect(money.cashOnHand, cash.inDrawer);
    });

    test('график недели: столбец «сегодня» = карточка «сегодня»', () {
      final days = money.days;
      expect(days.length, 7);
      expect(days.last.key, _d(7));
      expect(days.last.received, money.receivedToday);
      // Сумма столбцов = поступило за неделю — ничего не теряется.
      expect(
        days.fold<num>(0, (s, b) => s + (b.received ?? 0)),
        money.week.totals.receivedTotal,
      );
      expect(money.week.totals.receivedTotal, 8100 + 800 + 400);
    });
  });

  group('Без открытой смены: «наличные за день» = касса без смены', () {
    test('движение наличных дашборда = дневной срез кассы', () {
      final money = dashboardMoneyOf(_input(), now: _now);
      final cash = _cash();
      expect(money.hasOpenShift, isFalse);
      expect(money.cashOnHand, isNull, reason: 'остатка без смены нет');
      expect(money.cashMovementToday, cash.inDrawer);
      expect(money.receivedToday, cash.grossIncome);
      expect(money.cashState, CashState.closed);
    });

    test('касса не прочиталась — состояние НЕИЗВЕСТНО, а не «не открыта»', () {
      // M2: раньше сбой чтения кассы давал hasOpenShift = false, и дашборд
      // ставил на место остатка движение наличных за день с подписью «смена
      // не открыта» — незнание выдавалось за факт.
      final money = dashboardMoneyOf(
        LedgerInput(
          range: _week,
          today: _now,
          payments: _payments,
          cashStateUnknown: true,
        ),
        now: _now,
      );
      expect(money.cashState, CashState.unknown);
      expect(money.hasOpenShift, isFalse);
      expect(money.cashOnHand, isNull);
    });
  });

  group('Старый модуль «Отчёты» = единый расчёт', () {
    final input = _input(openShift: _s1);
    final ledger = FinanceLedger.compute(input);
    final r = buildPeriodReport(range: _week, money: input, visits: const []);

    test('итоги отчёта — показатели ledger, без своей формулы', () {
      final t = ledger.totals;
      expect(r.received, t.receivedTotal);
      expect(r.refunds, t.refundsTotal);
      expect(r.expenses, t.expensesTotal);
      expect(r.result, t.result);
      expect(r.accrued, t.accrued);
      expect(r.paymentsCount, t.paymentsCount);
      expect(r.averageCheck, t.averageCheck);
      expect(r.debtCollected, t.debtCollected);
    });

    test('видимая арифметика сходится', () {
      // Неделя: поступило 8900 (+ Y2 400, созданный вчера) — возвраты 1500 —
      // расходы 450 (150 + 200 + 100; погашенный 900 не входит).
      expect(r.received, 9300);
      expect(r.refunds, 1500);
      expect(r.expenses, 450);
      expect(r.result, 9300 - 1500 - 450);
    });

    test('разрезы отчёта сходятся с итогами', () {
      expect(r.byService.fold<num>(0, (s, l) => s + l.amount!), r.accrued);
      expect(
        r.expensesByCategory.fold<num>(0, (s, l) => s + l.amount!),
        r.expenses,
      );
      // Возвраты по услугам + «без разбивки» = все возвраты периода.
      expect(
        r.byService.fold<num>(0, (s, l) => s + (l.refunds ?? 0)),
        r.refunds,
      );
    });

    test('отчёт за сегодня = дашборд «сегодня»', () {
      final money = dashboardMoneyOf(input, now: _now);
      final today = buildPeriodReport(
        range: DateRange.day(_now),
        money: input,
        visits: const [],
      );
      expect(today.received, money.receivedToday);
      expect(today.refunds, money.refundsToday);
      expect(today.paymentsCount, money.paymentsCountToday);
      expect(today.averageCheck, money.averageCheckToday);
    });
  });

  group('Сбой раздела — слова, а не 0', () {
    test('не загрузились платежи — поступлений и графика нет', () {
      final input = LedgerInput(
        range: _week,
        today: _now,
        refunds: _refundDocs,
        expenses: _expenses,
        completeness: const LedgerCompleteness(failed: {kSecPayments}),
      );
      final money = dashboardMoneyOf(input, now: _now);
      expect(money.receivedToday, isNull);
      expect(money.paymentsCountToday, isNull);
      expect(money.averageCheckToday, isNull);
      expect(money.failedToday(LedgerMetric.received), isTrue);
      expect(money.days.every((b) => b.received == null), isTrue);
      expect(money.warnings, isNotEmpty);
      // Расходы при этом посчитаны: сбой одного раздела не гасит остальные.
      expect(money.today.totals.expensesTotal, 300);
    });
  });
}
