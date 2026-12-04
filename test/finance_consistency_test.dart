import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/audit/data/audit_repository.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart'
    show KpiSourceState;
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_income_direction.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

/// Сторож СОВПАДЕНИЯ: одна выборка документов — и отчёты, и «Обзор», и
/// касса, и снимок смены дают одни и те же числа.
///
/// ЗАЧЕМ. В этом проекте одна величина уже считалась в разных местах
/// по-разному: средний чек — тремя формулами, график выручки не сходился с
/// карточкой «сегодня», а двойной вычет возвратов нашёлся только тестом. Если
/// отчёт «Доходы» разойдётся с карточкой «Поступило», бухгалтер перестанет
/// верить обоим. Здесь проверено: итоги отчётов 1, 3, 4, 6, 7, 8 (и прочих) =
/// FinanceLedger.totals = CashSummary смены = ShiftReport.compute, а сумма
/// строк каждого отчёта = его итоговой строке.

// ── Неделя 01.12–07.12.2026, «сегодня» — 07.12 18:00 ───────────────────────

final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _item(String service, num price, {String? svc, String? doc}) =>
    PaymentItem(
      service: service,
      price: price,
      serviceId: svc,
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
  String? patient,
  String? invoiceId,
  String? shiftId,
  String? refundShiftId,
  int? refundDay,
  num? refundedAmount,
  String by = 'k1',
  String? overrideReason,
  int hour = 12,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: patient,
  patientName: patient == null ? '' : 'Пациент $patient',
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
  createdAt: _at(day, hour),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
  refundedBy: refundDay == null ? null : by,
  refundReason: refundDay == null ? null : 'Отказ',
  overrideReason: overrideReason,
);

// Платежи. s1 — 01.12 08:00 → 03.12 20:00 (закрыта), s2 — открыта 07.12.
final List<Payment> _payments = <Payment>[
  // Долг с частичной оплатой: счёт I1 на 5000, оплачено 2000.
  _pay('P1', 1, 2000, patient: 'A', invoiceId: 'I1', shiftId: 's1'),
  // Смешанная оплата: 500 наличными + 1000 картой.
  _pay(
    'P2',
    2,
    1500,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 500, kPayCard: 1000},
    patient: 'B',
    shiftId: 's1',
    items: <PaymentItem>[
      _item('Фиброскан', 1000, svc: 'fib', doc: 'd1'),
      _item('Консультация', 500, svc: 'cons', doc: 'd2'),
    ],
  ),
  _pay(
    'P3',
    2,
    800,
    patient: 'C',
    shiftId: 's1',
    items: <PaymentItem>[
      const PaymentItem(
        service: 'ОАК',
        price: 1000,
        serviceId: 'oak',
        discount: 200,
      ),
    ],
  ),
  // Старый полный возврат: статус без refunded_amount, вернули 03.12.
  _pay(
    'P4',
    1,
    600,
    status: kPayRefunded,
    patient: 'D',
    shiftId: 's1',
    refundShiftId: 's1',
    refundDay: 3,
    items: <PaymentItem>[_item('Консультация', 600, svc: 'cons', doc: 'd2')],
  ),
  // Частичный возврат новой схемы: 500 из 2000 картой.
  _pay(
    'P5',
    3,
    2000,
    method: kPayCard,
    patient: 'E',
    shiftId: 's1',
    refundedAmount: 500,
    items: <PaymentItem>[_item('Пакет', 2000, svc: 'pack', doc: 'd1')],
  ),
  // Открытая смена сегодня: наличные и перевод; по P6 — частичный возврат.
  _pay(
    'P6',
    7,
    1200,
    patient: 'F',
    shiftId: 's2',
    refundedAmount: 200,
    by: 'k2',
    items: <PaymentItem>[_item('Консультация', 1200, svc: 'cons', doc: 'd2')],
  ),
  _pay(
    'P7',
    7,
    700,
    method: kPayTransfer,
    patient: 'G',
    shiftId: 's2',
    by: 'k2',
    items: <PaymentItem>[_item('УЗИ', 700, svc: 'uzi', doc: 'd1')],
  ),
  // Исключение «без смены» (cash.override) 06.12 — касса была закрыта.
  _pay(
    'P8',
    6,
    400,
    patient: 'H',
    by: 'k2',
    overrideReason: 'Касса закрыта, срочный приём',
    items: <PaymentItem>[_item('Консультация', 400, svc: 'cons', doc: 'd2')],
  ),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 500,
    amounts: const MethodAmounts(card: 500),
    reason: 'Часть пакета не оказана',
    refundDay: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 14),
  ),
  PaymentRefund(
    id: 'R2',
    clinicId: 'c1',
    paymentId: 'P6',
    amount: 200,
    amounts: const MethodAmounts(cash: 200),
    reason: 'Скидка постоянному пациенту',
    refundDay: _d(7),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(7, 14),
  ),
];

Invoice _inv(
  String id,
  int day,
  num total, {
  String status = kInvoiceOpen,
  String patient = 'A',
  String? shiftId,
}) => Invoice(
  id: id,
  clinicId: 'c1',
  patientId: patient,
  patientName: 'Пациент $patient',
  items: <PaymentItem>[_item('Фиброскан', total, svc: 'fib', doc: 'd1')],
  total: total,
  status: status,
  day: _d(day),
  shiftId: shiftId,
  createdBy: 'k1',
  createdAt: _at(day, 10),
  cancelReason: status == kInvoiceCancelled ? 'Ошибка оформления' : null,
);

final List<Invoice> _invoices = <Invoice>[
  _inv('I1', 1, 5000, shiftId: 's1'),
  _inv('I2', 7, 1200, patient: 'F', shiftId: 's2'),
  _inv('I3', 2, 700, status: kInvoiceCancelled, shiftId: 's1'),
];

CashExpense _exp(
  String id,
  int day,
  num amount, {
  String method = kPayCash,
  String category = 'Хозтовары',
  String? shiftId,
  bool voided = false,
}) => CashExpense(
  id: id,
  clinicId: 'c1',
  amount: amount,
  category: category,
  method: method,
  day: _d(day),
  shiftId: shiftId,
  createdBy: 'k1',
  createdAt: _at(day, 15),
  voided: voided,
  voidReason: voided ? 'Введён дважды по ошибке' : null,
);

final List<CashExpense> _expenses = <CashExpense>[
  _exp('E1', 2, 100, shiftId: 's1'),
  // Сторно: ошибочный расход погашен.
  _exp('E2', 2, 999, category: 'Аренда', shiftId: 's1', voided: true),
  _exp('E3', 7, 250, method: kPayCard, shiftId: 's2'),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 300,
    reason: 'Инкассация',
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 16),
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
  // Корректировка открытой смены в плюс.
  CashAdjustment(
    id: 'A2',
    clinicId: 'c1',
    type: kAdjCorrectionIn,
    amount: 50,
    method: kPayCash,
    reason: 'Найдена купюра под лотком',
    day: _d(7),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(7, 16),
  ),
  // Поправка ЗАКРЫТОЙ смены s1 бухгалтером 05.12.
  CashAdjustment(
    id: 'A3',
    clinicId: 'c1',
    type: kAdjCorrectionOut,
    amount: 70,
    method: kPayCash,
    reason: 'Не проведён расход на воду 02.12',
    day: _d(5),
    targetShiftId: 's1',
    createdBy: 'buh',
    createdAt: _at(5, 11),
  ),
];

Visit _visit(String id, int day, String patient, num? price) => Visit(
  id: id,
  patientId: patient,
  mrn: 'M-$patient',
  patientName: 'Пациент $patient',
  birthYear: 1980,
  serviceName: 'Консультация',
  servicePrice: price,
  status: kVisitAwaitingPayment,
  day: _d(day),
);

CashShift _shift(
  String id, {
  required DateTime opened,
  DateTime? closed,
  num opening = 0,
  num? counted,
  num? difference,
  ShiftReport? report,
}) => CashShift(
  id: id,
  day: DateRange.iso(opened),
  openedAt: opened,
  openedBy: 'k1',
  closedAt: closed,
  closedBy: closed == null ? null : 'k1',
  openingAmount: opening,
  countedAmount: counted,
  expectedAmount: report?.expectedCash,
  difference: difference,
  status: closed == null ? kShiftOpen : kShiftClosed,
  report: report,
);

List<Payment> get _refunded => _payments.where((p) => p.isRefunded).toList();

/// Отчёт s1 по документам — тем, что касса считает при закрытии.
ShiftReport _s1Report({num? counted}) => ShiftReport.compute(
  shift: _shift('s1', opened: _at(1, 8), closed: _at(3, 20), opening: 1000),
  payments: _payments,
  refundedPayments: _refunded,
  refunds: _refunds,
  expenses: _expenses,
  withdrawals: _withdrawals,
  adjustments: _adjustments,
  invoices: _invoices,
  counted: counted,
);

/// Снимок s1 — ЛИТЕРАЛОМ, как его сохранила при закрытии прежняя версия
/// приложения (поле `report` документа смены), числа посчитаны руками:
/// наличные 2000 (P1) + 500 (P2) + 800 (P3) + 600 (P4) = 3900, картой
/// 1000 (P2) + 2000 (P5) = 3000; возвраты 600 наличными (P4) + 500 картой
/// (R1); расход 100 (E2 погашен); изъятие 300; внесение 500; ожидалось
/// 1000 + 3900 − 600 − 100 − 300 + 500 = 4400; пересчитано 4380.
///
/// Раньше снимок получался из `_s1Report()` — той же функцией по тем же
/// документам, что и пересчёт ledger, и «снимок = пересчёт» сходилось по
/// построению (M7): тест не мог поймать ни расхождения формулы, ни потери
/// документа одним из путей загрузки.
final ShiftReport _s1Snapshot = ShiftReport.fromMap(<String, dynamic>{
  'v': 1,
  'opening': 1000,
  'income': <String, dynamic>{
    'cash': 3900,
    'card': 3000,
    'transfer': 0,
    'total': 6900,
    'count': 5,
  },
  'refunds': <String, dynamic>{
    'cash': 600,
    'card': 500,
    'transfer': 0,
    'total': 1100,
    'count': 2,
  },
  'expenses': <String, dynamic>{
    'cash': 100,
    'card': 0,
    'transfer': 0,
    'total': 100,
    'count': 1,
  },
  'withdrawals': <String, dynamic>{'total': 300, 'count': 1},
  'deposits': <String, dynamic>{'total': 500, 'count': 1},
  'adjustments': <String, dynamic>{'in': 0, 'out': 0, 'count': 0},
  'expected_cash': 4400,
  'counted': 4380,
  'difference': -20,
  'debt_issued': 5000,
  'debt_collected': 2000,
})!;
final CashShift _s1 = _shift(
  's1',
  opened: _at(1, 8),
  closed: _at(3, 20),
  opening: 1000,
  counted: 4380,
  difference: _s1Snapshot.difference,
  report: _s1Snapshot,
);
final CashShift _s2 = _shift('s2', opened: _at(7, 8), opening: 2000);

LedgerInput _input() => LedgerInput(
  range: _week,
  today: _today,
  payments: _payments,
  refundedPayments: _refunded,
  refunds: _refunds,
  invoices: _invoices,
  expenses: _expenses,
  withdrawals: _withdrawals,
  adjustments: _adjustments,
  shifts: <CashShift>[_s1, _s2],
  openShift: _s2,
  visits: <Visit>[_visit('V1', 5, 'J', 1500), _visit('V2', 6, 'K', null)],
  receivables: ReceivablesSnapshot(
    invoices: _invoices.where((i) => !i.isCancelled).toList(),
    payments: _payments.where((p) => p.invoiceId != null).toList(),
    awaitingVisits: <Visit>[
      _visit('V1', 5, 'J', 1500),
      _visit('V2', 6, 'K', null),
    ],
  ),
  staffNames: const <String, String>{
    'k1': 'Кассир Первая',
    'k2': 'Кассир Вторая',
    'buh': 'Главбух',
  },
  clinicNames: const <String, String>{'c1': 'Цадмир'},
);

ReportContext _ctx() {
  final input = _input();
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 07.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
    // Прайс с направлениями: сверки «сумма строк = итог» и выгрузка ниже
    // проходят и по разрезу «Доходы → По направлениям» с настоящими
    // строками. «uzi» в прайсе нет — строка «Услуга не найдена».
    directions: const DirectionSources(
      catalog: KpiSourceState.loaded,
      serviceReferrals: <String, String?>{
        'fib': 'fibroscan',
        'cons': 'consultation',
        'oak': 'analyses',
        'pack': null,
      },
      kindsState: KpiSourceState.loaded,
    ),
    audit: AuditPage(
      entries: <AuditEntry>[
        AuditEntry(
          id: 'a1',
          module: 'payments',
          entity: 'payment',
          entityId: 'P2',
          action: 'create',
          summary: 'Оплата 1500',
          createdBy: 'k1',
          createdByName: 'Кассир Первая',
          createdAt: _at(2),
        ),
        AuditEntry(
          id: 'a2',
          module: 'patients',
          entity: 'patient',
          action: 'update',
          createdBy: 'k1',
          createdAt: _at(2, 13),
        ),
        AuditEntry(
          id: 'a3',
          module: 'visits',
          entity: 'visit',
          action: 'mark_paid',
          createdBy: 'k2',
          createdAt: _at(7, 9),
        ),
      ],
      truncated: false,
    ),
  );
}

ReportTable _table(
  ReportDefinition def, [
  Map<String, String?> filters = const <String, String?>{},
  ReportViewState view = const ReportViewState(),
]) => buildReportTable(buildReport(def, _ctx(), filters), view);

num? _total(ReportTable t, String key) => t.totals[key];

/// Сумма строк колонки вручную: без погашенных, неприменимое пропускается.
num _rowsSum(ReportTable t, String key) {
  num s = 0;
  for (final r in t.rows) {
    if (r.voided || !r.applies(key)) continue;
    final v = r[key];
    if (v is num) s += v;
  }
  return s;
}

// ── Документы «как в Firestore» — для путей загрузки (M7) ──────────────────

Map<String, dynamic> _payMap(Payment p) => <String, dynamic>{
  'id': p.id,
  'clinic_id': p.clinicId,
  'patient_id': p.patientId,
  'patient_name': p.patientName,
  'items': <Map<String, dynamic>>[for (final i in p.items) i.toMap()],
  'total': p.total,
  'method': p.method,
  'splits': p.splits,
  'status': p.status,
  'day': p.day,
  'invoice_id': p.invoiceId,
  'shift_id': p.shiftId,
  'refund_shift_id': p.refundShiftId,
  'refund_day': p.refundDay,
  'refunded_amount': p.refundedAmount,
  'created_by': p.createdBy,
  'created_at': p.createdAt,
  'refunded_at': p.refundedAt,
  'refunded_by': p.refundedBy,
  'refund_reason': p.refundReason,
  'override_reason': p.overrideReason,
};

Map<String, dynamic> _refundMap(PaymentRefund r) => <String, dynamic>{
  ...r.toMap(),
  'id': r.id,
  'created_at': r.createdAt,
};

Map<String, dynamic> _invoiceMap(Invoice i) => <String, dynamic>{
  'id': i.id,
  'clinic_id': i.clinicId,
  'patient_id': i.patientId,
  'patient_name': i.patientName,
  'items': <Map<String, dynamic>>[for (final x in i.items) x.toMap()],
  'total': i.total,
  'status': i.status,
  'day': i.day,
  'shift_id': i.shiftId,
  'created_by': i.createdBy,
  'created_at': i.createdAt,
  'cancel_reason': i.cancelReason,
};

Map<String, dynamic> _expenseMap(CashExpense e) => <String, dynamic>{
  'id': e.id,
  'clinic_id': e.clinicId,
  'amount': e.amount,
  'category': e.category,
  'method': e.method,
  'day': e.day,
  'shift_id': e.shiftId,
  'created_by': e.createdBy,
  'created_at': e.createdAt,
  'voided': e.voided,
  'void_reason': e.voidReason,
};

Map<String, dynamic> _withdrawalMap(CashWithdrawal w) => <String, dynamic>{
  'id': w.id,
  'clinic_id': w.clinicId,
  'amount': w.amount,
  'reason': w.reason,
  'day': w.day,
  'shift_id': w.shiftId,
  'created_by': w.createdBy,
  'created_at': w.createdAt,
};

Map<String, dynamic> _adjustmentMap(CashAdjustment a) => <String, dynamic>{
  ...a.toMap(),
  'id': a.id,
  'created_at': a.createdAt,
};

Map<String, dynamic> _shiftMap(CashShift s, {ShiftReport? report}) =>
    <String, dynamic>{
      'id': s.id,
      'clinic_id': 'c1',
      'day': s.day,
      'opened_at': s.openedAt,
      'opened_by': s.openedBy,
      'opening_amount': s.openingAmount,
      'closed_at': s.closedAt,
      'closed_by': s.closedBy,
      'counted_amount': s.countedAmount,
      'expected_amount': report?.expectedCash,
      'difference': s.difference,
      'status': s.status,
      'report': report?.toMap(),
    };

void main() {
  final ctx = _ctx();
  final t = ctx.totals;

  test('фикстура: показатели ledger такие, как посчитано руками', () {
    expect(t.receivedTotal, 9200);
    expect(
      t.received,
      const MethodAmounts(cash: 5500, card: 3000, transfer: 700),
    );
    expect(t.refundsTotal, 1300);
    expect(t.refunds, const MethodAmounts(cash: 800, card: 500));
    expect(t.expensesTotal, 350);
    expect(t.withdrawals, 300);
    expect(t.deposits, 500);
    expect(t.correctionsIn, 50);
    expect(t.correctionsOut, 70);
    expect(t.accrued, 7200 + 6200);
    expect(t.debtCollected, 2000);
    // 5500 − 800 − 300 − 100 + 500 + 50 (поправка закрытой смены — нет).
    expect(t.cashMovement, 4850);
    // s2: 2000 + 1200 − 200 + 50.
    expect(t.cashOnHand, 3050);
    expect(t.receivablesTotal, 3000 + 1200 + 1500);
  });

  group('1. Доходы = ledger', () {
    for (final view in <String>['day', 'week', 'month']) {
      test('разрез $view: начислено, поступило, возвраты, чистыми', () {
        final r = _table(kReportIncome, <String, String?>{'view': view});
        expect(_total(r, 'accrued'), t.accrued);
        expect(_total(r, 'invoiced'), t.accruedInvoices);
        expect(_total(r, 'received'), t.receivedTotal);
        expect(_total(r, 'debt'), t.debtCollected);
        expect(_total(r, 'refunds'), t.refundsTotal);
        expect(_total(r, 'net'), t.netReceipts);
        expect(_total(r, 'checks'), t.paymentsCount);
      });
    }
    test('по услугам: начислено и возвраты сходятся с итогом', () {
      final r = _table(kReportIncome, <String, String?>{'view': 'service'});
      expect(_total(r, 'accrued'), t.accrued);
      expect(_total(r, 'refunds'), t.refundsTotal);
    });
    test('по направлениям: начислено и возвраты сходятся с итогом', () {
      final r = _table(kReportIncome, <String, String?>{
        'view': kIncomeViewDirection,
      });
      expect(r.rows, isNotEmpty);
      expect(_total(r, 'accrued'), t.accrued);
      expect(_total(r, 'refunds'), t.refundsTotal);
    });
    test('фильтр кассира берёт только его операции', () {
      final r = _table(kReportIncome, <String, String?>{'staff': 'k2'});
      // P6 1200 + P7 700 + P8 400 — все приняты вторым кассиром.
      expect(_total(r, 'received'), 2300);
      expect(_total(r, 'refunds'), 200);
    });
  });

  group('2. Расходы = ledger; сторно — отдельно и не в итогах', () {
    for (final view in <String>['category', 'day', 'list']) {
      test('разрез $view', () {
        final r = _table(kReportExpenses, <String, String?>{'view': view});
        expect(_total(r, 'amount'), t.expensesTotal);
        if (view == 'list') {
          expect(r.totals.voidedCount, 1);
          expect(r.rows.where((x) => x.voided).single.id, 'E2');
        } else {
          expect(_total(r, 'voided'), 999);
          expect(_total(r, 'cash'), t.expenses!.cash);
        }
      });
    }
  });

  group('3. Движение денежных средств = ledger', () {
    test('по способам', () {
      final r = _table(kReportCashflow);
      expect(_total(r, 'received'), t.receivedTotal);
      expect(_total(r, 'refunds'), t.refundsTotal);
      expect(_total(r, 'expenses'), t.expensesTotal);
      expect(_total(r, 'withdrawals'), t.withdrawals);
      expect(_total(r, 'deposits'), t.deposits);
      expect(
        _total(r, 'corrections')! + _total(r, 'postClose')!,
        t.correctionsIn! - t.correctionsOut!,
      );
      final cash = r.rows.firstWhere((x) => x.id == kPayCash);
      // Сальдо наличных = движение наличных в ящиках = формула кассы.
      expect(cash['saldo'], t.cashMovement);
      expect(cash['received'], t.received!.cash);
      expect(cash['refunds'], t.refunds!.cash);
    });
    test('по дням', () {
      final r = _table(kReportCashflow, <String, String?>{'view': 'day'});
      expect(_total(r, 'received'), t.receivedTotal);
      expect(_total(r, 'refunds'), t.refundsTotal);
      expect(_total(r, 'saldoCash'), t.cashMovement);
    });
    test('по дням с отбором «Наличные» — только наличная доля', () {
      final r = _table(kReportCashflow, <String, String?>{
        'view': 'day',
        'method': kPayCash,
      });
      expect(_total(r, 'received'), t.received!.cash);
      expect(_total(r, 'saldo'), t.cashMovement);
    });
  });

  group('4. Кассовый отчёт = ledger = CashSummary = ShiftReport', () {
    test('по дням: движение = движение наличных ledger', () {
      final r = _table(kReportCashbook, <String, String?>{'view': 'day'});
      expect(_total(r, 'saldo'), t.cashMovement);
      expect(_total(r, 'received'), t.received!.cash);
      expect(_total(r, 'refunds'), t.refunds!.cash);
      expect(_total(r, 'expenses'), t.expenses!.cash);
      expect(_total(r, 'postClose'), -70);
    });
    test('по сменам: итоги те же, остатки — как у кассы и снимка', () {
      final r = _table(kReportCashbook);
      expect(_total(r, 'saldo'), t.cashMovement);
      expect(_total(r, 'received'), t.received!.cash);

      final s1 = r.rows.firstWhere((x) => x.id == 's1');
      final kassa = CashSummary.forShift(
        shift: _s1,
        payments: _payments,
        refunds: _refunded,
        withdrawals: _withdrawals,
        expenses: _expenses,
        refundDocs: _refunds,
        adjustments: _adjustments,
        invoices: _invoices,
      );
      expect(s1['closing'], _s1Report().expectedCash);
      expect(s1['closing'], kassa.inDrawer);
      expect(s1['closing'], _s1Snapshot.expectedCash);
      expect(s1['closing'], 4400);
      expect(s1['opening'], 1000);
      expect(s1['difference'], -20);
      expect(s1['postClose'], -70);

      // Открытая смена: остаток на конец = «Остаток наличных» = касса.
      final s2 = r.rows.firstWhere((x) => x.id == 's2');
      final now = CashSummary.of(
        shift: _s2,
        payments: _payments,
        refunds: _refunded,
        withdrawals: _withdrawals,
        expenses: _expenses,
        refundDocs: _refunds,
        adjustments: _adjustments,
      );
      expect(s2['closing'], t.cashOnHand);
      expect(s2['closing'], now.inDrawer);

      // Операция вне смены (исключение) — своей строкой, без остатков.
      final none = r.rows.firstWhere((x) => x.id == '~none');
      expect(none['received'], 400);
      expect(none['opening'], isNull);
      expect(none['closing'], isNull);
    });
  });

  test('5. По каждой смене: поступления = ledger, снимок = пересчёт', () {
    final r = _table(kReportShifts);
    expect(_total(r, 'received'), t.receivedTotal);
    final s1 = r.rows.firstWhere((x) => x.id == 's1');
    expect(s1['stored'], _s1Snapshot.expectedCash);
    expect(s1['recomputed'], _s1Report().expectedCash);
    expect(s1['drift'], 0);
    expect(s1['postClose'], -70);
  });

  test('6. По способам оплаты = ledger', () {
    final r = _table(kReportMethods);
    expect(_total(r, 'received'), t.receivedTotal);
    expect(_total(r, 'refunds'), t.refundsTotal);
    expect(_total(r, 'net'), t.netReceipts);
    for (final m in kPayMethods) {
      final row = r.rows.firstWhere((x) => x.id == m);
      expect(row['received'], t.received!.of(m), reason: m);
      expect(row['refunds'], t.refunds!.of(m), reason: m);
    }
  });

  test('7. Возвраты = ledger; полный, частичный и старая схема', () {
    final r = _table(kReportRefunds);
    expect(_total(r, 'amount'), t.refundsTotal);
    final kinds = <String, Object?>{for (final x in r.rows) x.id: x['kind']};
    // Старый возврат ссылается на сам платёж — документа возврата нет.
    expect(kinds['payments/P4'], 'Полный (старая схема)');
    expect(kinds['payment_refunds/R1'], 'Частичный');
    expect(kinds['payment_refunds/R2'], 'Частичный');
    final partial = _table(kReportRefunds, <String, String?>{
      'kind': 'partial',
    });
    expect(_total(partial, 'amount'), 700);
    final card = _table(kReportRefunds, <String, String?>{'method': kPayCard});
    expect(_total(card, 'amount'), t.refunds!.card);
  });

  test('8. Дебиторка = ledger; приём без цены — итог «не менее»', () {
    final r = _table(kReportReceivables);
    expect(_total(r, 'due'), t.receivablesTotal);
    expect(r.totals.isPartial('due'), isTrue);
    final i1 = r.rows.firstWhere((x) => x.id == 'invoices/I1');
    expect(i1['paid'], 2000);
    expect(i1['due'], 3000);
    expect(i1['ageDays'], 6);
    final v2 = r.rows.firstWhere((x) => x.id == 'visits/V2');
    expect(v2['due'], isNull);
    final onlyInvoices = _table(kReportReceivables, <String, String?>{
      'kind': 'invoice',
    });
    expect(_total(onlyInvoices, 'due'), t.receivables!.invoicesDue);
  });

  test('9–10. По врачам и по услугам: начислено и возвраты = ledger', () {
    for (final def in <ReportDefinition>[kReportPerformers, kReportServices]) {
      final r = _table(def);
      expect(_total(r, 'accrued'), t.accrued, reason: def.id);
      expect(_total(r, 'refunds'), t.refundsTotal, reason: def.id);
    }
  });

  test('9–10. Перекрёстный отбор: врач в услугах, услуга во врачах', () {
    // Консультации — у врача d2: P2 500 + P4 600 + P6 1200 + P8 400.
    final cons = _table(kReportPerformers, <String, String?>{'cross': 'cons'});
    expect(cons.rows.single.id, 'd2');
    expect(_total(cons, 'accrued'), 2700);
    // Старый возврат P4 — весь чек, его строку известно точно.
    expect(_total(cons, 'refunds'), 600);
    // Врач d1 по услугам: фиброскан 1000 + счета 5000 и 1200, пакет, УЗИ.
    final d1 = _table(kReportServices, <String, String?>{'cross': 'd1'});
    expect(_total(d1, 'accrued'), 1000 + 5000 + 1200 + 2000 + 700);
    final fib = d1.rows.firstWhere((r) => r.id == 'fib');
    expect(fib['qty'], 3);
    expect(fib['accrued'], 7200);
  });

  test('11. По клиникам = ledger', () {
    final r = _table(kReportClinics);
    expect(_total(r, 'received'), t.receivedTotal);
    expect(_total(r, 'accrued'), t.accrued);
    expect(_total(r, 'result'), t.result);
    expect(r.rows.single['cash'], t.cashOnHand);
  });

  test('12. По кассирам = ledger', () {
    final r = _table(kReportCashiers);
    expect(_total(r, 'received'), t.receivedTotal);
    expect(_total(r, 'cash'), t.received!.cash);
    expect(_total(r, 'refunds'), t.refundsTotal);
    expect(_total(r, 'expenses'), t.expensesTotal);
    expect(_total(r, 'withdrawals'), t.withdrawals);
    expect(_total(r, 'deposits'), t.deposits);
  });

  test('13. Реестр: приход, расход и счета = ledger; погашенное вне итога', () {
    final r = _table(kReportRegistry);
    expect(
      _total(r, 'inflow'),
      t.receivedTotal! + t.deposits! + t.correctionsIn!,
    );
    expect(
      _total(r, 'outflow'),
      t.refundsTotal! + t.expensesTotal! + t.withdrawals! + t.correctionsOut!,
    );
    expect(_total(r, 'debt'), t.accruedInvoices);
    // Неприменимые колонки не делают итог «неполным».
    expect(r.totals.partial, isEmpty);
    expect(r.totals.voidedCount, 2); // сторно E2 и аннулированный I3
    final sales = _table(kReportRegistry, <String, String?>{'type': 'sale'});
    expect(_total(sales, 'amount'), t.receivedTotal! - t.debtCollected!);
  });

  test('14. Аудит: только финансовые записи, фильтры работают', () {
    final r = _table(kReportAudit);
    expect(r.rows.map((x) => x.id).toSet(), <String>{'a1', 'a3'});
    final byStaff = _table(kReportAudit, <String, String?>{'staff': 'k2'});
    expect(byStaff.rows.single.id, 'a3');
  });

  group('сумма строк каждого отчёта = итоговой строке', () {
    for (final def in kFinanceReports) {
      final filters = def.filtersOf(ctx);
      final variants = <Map<String, String?>>[
        const <String, String?>{},
        for (final f in filters)
          if (f.isChoice)
            for (final o in f.options) <String, String?>{f.key: o.value},
      ];
      for (final v in variants) {
        test('${def.fullTitle} $v', () {
          final data = buildReport(def, ctx, v);
          final table = buildReportTable(data, const ReportViewState());
          for (final c in table.columns.where((c) => c.summable)) {
            final total = table.totals[c.key];
            if (total == null) continue;
            expect(
              total,
              moreOrLessEquals(
                _rowsSum(table, c.key).toDouble(),
                epsilon: .005,
              ),
              reason: c.key,
            );
          }
          // С группировкой подытоги складываются в итог.
          final g = table.columns.where((c) => c.groupable).firstOrNull;
          if (g == null) return;
          final grouped = buildReportTable(
            data,
            ReportViewState(groupKey: g.key),
          );
          for (final c in grouped.columns.where((c) => c.summable)) {
            final subs = grouped.lines
                .where((l) => l.kind == ReportLineKind.subtotal)
                .fold<num>(0, (s, l) => s + (l.totals![c.key] ?? 0));
            expect(
              subs,
              moreOrLessEquals(
                (grouped.totals[c.key] ?? 0).toDouble(),
                epsilon: .005,
              ),
              reason: '${g.key}/${c.key}',
            );
          }
        });
      }
    }
  });

  test('каждый из 15 отчётов выгружается в Excel и PDF', () async {
    final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
    final font = pw.Font.ttf(ByteData.view(bytes.buffer));
    for (final def in kFinanceReports) {
      final data = buildReport(def, ctx);
      final g = data.columns.where((c) => c.groupable).firstOrNull;
      final table = buildReportTable(data, ReportViewState(groupKey: g?.key));
      final meta = ReportExportMeta(
        title: def.fullTitle,
        clinic: 'Цадмир',
        period: '01.12.2026 – 07.12.2026',
        generatedAt: _today,
        generatedBy: 'Главбух',
        warnings: data.warnings,
        notes: data.notes,
        summary: data.summary,
      );
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, meta));
      expect(book.tables.keys.toSet(), <String>{
        safeSheetName(def.fullTitle),
        kReportParamsSheet,
      }, reason: def.id);
      final pdf = await buildReportPdf(
        table: table,
        meta: meta,
        brand: PdfBrand.fallback,
        font: font,
      );
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-', reason: def.id);
    }
  });

  group('M7: два пути загрузки — «Финансы» по периоду, карточка по ссылке', () {
    // Сегодня — 10.12: неделя 01–07.12 уже в прошлом, и бухгалтер 09.12
    // вносит ещё одну поправку закрытой смены s1 — ПОСЛЕ конца периода.
    final today = DateTime(2026, 12, 10, 12);
    final a4 = CashAdjustment(
      id: 'A4',
      clinicId: 'c1',
      type: kAdjCorrectionIn,
      amount: 30,
      method: kPayCash,
      reason: 'Найдена купюра в сейфе после сверки',
      day: _d(9),
      targetShiftId: 's1',
      createdBy: 'buh',
      createdAt: _at(9, 11),
    );
    final allAdjustments = <CashAdjustment>[..._adjustments, a4];

    bool inWeek(String? day) => day != null && _week.containsIso(day);
    RawSection sec(Iterable<Map<String, dynamic>> maps) => RawSection(<RawDoc>[
      for (final m in maps) (id: m['id'] as String, data: m),
    ]);

    // «Финансы»: выборки как в FinanceRepository.readClinic — по дню
    // документа в периоде; поправки закрытых смен — дочиткой по
    // target_shift_id.
    final closedIds = <String>{
      for (final s in <CashShift>[_s1, _s2])
        if (s.isClosed) s.id,
    };
    final raw = ClinicRaw(
      clinicId: 'c1',
      clinicName: 'Цадмир',
      payments: sec(<Map<String, dynamic>>[
        for (final p in _payments)
          if (inWeek(p.day)) _payMap(p),
      ]),
      refundedPayments: sec(<Map<String, dynamic>>[
        for (final p in _payments)
          if (inWeek(p.refundDay)) _payMap(p),
      ]),
      refunds: sec(<Map<String, dynamic>>[
        for (final r in _refunds)
          if (inWeek(r.refundDay)) _refundMap(r),
      ]),
      invoices: sec(<Map<String, dynamic>>[
        for (final i in _invoices)
          if (inWeek(i.day)) _invoiceMap(i),
      ]),
      expenses: sec(<Map<String, dynamic>>[
        for (final e in _expenses)
          if (inWeek(e.day)) _expenseMap(e),
      ]),
      withdrawals: sec(<Map<String, dynamic>>[
        for (final w in _withdrawals)
          if (inWeek(w.day)) _withdrawalMap(w),
      ]),
      adjustments: sec(<Map<String, dynamic>>[
        for (final a in allAdjustments)
          if (inWeek(a.day)) _adjustmentMap(a),
      ]),
      shifts: sec(<Map<String, dynamic>>[
        _shiftMap(_s1, report: _s1Snapshot),
        _shiftMap(_s2),
      ]),
      postCloseAdjustments: sec(<Map<String, dynamic>>[
        for (final a in allAdjustments)
          if (closedIds.contains(a.targetShiftId)) _adjustmentMap(a),
      ]),
      receivables: null,
    );
    final load = buildClinicLoad(raw, range: _week, today: today);
    final ledger = FinanceLedger.compute(load.input);
    final line = ledger.shiftLines.firstWhere((l) => l.key == 's1');

    // Карточка смены: документы ПО ССЫЛКЕ на смену (как
    // CashRegisterRepository.loadShiftDocs): shift_id / refund_shift_id /
    // target_shift_id — без оглядки на дни периода.
    ShiftDocs cardDocs() => ShiftDocs(
      payments: <Payment>[
        for (final p in _payments)
          if (p.shiftId == 's1') Payment.fromMap(_payMap(p)),
      ],
      refundedPayments: <Payment>[
        for (final p in _payments)
          if (p.refundShiftId == 's1' && p.isLegacyRefund)
            Payment.fromMap(_payMap(p)),
      ],
      refunds: <PaymentRefund>[
        for (final r in _refunds)
          if (r.shiftId == 's1') PaymentRefund.fromMap(_refundMap(r)),
      ],
      expenses: <CashExpense>[
        for (final e in _expenses)
          if (e.shiftId == 's1') CashExpense.fromMap(_expenseMap(e)),
      ],
      withdrawals: <CashWithdrawal>[
        for (final w in _withdrawals)
          if (w.shiftId == 's1') CashWithdrawal.fromMap(_withdrawalMap(w)),
      ],
      adjustments: <CashAdjustment>[
        for (final a in allAdjustments)
          if (a.shiftId == 's1') CashAdjustment.fromMap(_adjustmentMap(a)),
      ],
      invoices: <Invoice>[
        for (final i in _invoices)
          if (i.shiftId == 's1') Invoice.fromMap(_invoiceMap(i)),
      ],
    );
    final cardPostClose = postCloseCorrections('s1', <CashAdjustment>[
      for (final a in allAdjustments)
        if (a.targetShiftId == 's1') CashAdjustment.fromMap(_adjustmentMap(a)),
    ]);

    test('снимок-литерал = пересчёт ledger = пересчёт карточки', () {
      final s1 = load.input.shifts.firstWhere((s) => s.id == 's1');
      expect(s1.report!.expectedCash, 4400);
      expect(line.recomputed!.expectedCash, 4400);
      expect(cardDocs().reportFor(s1).expectedCash, 4400);
      expect(line.drift, 0);
      expect(line.hasDrift, isFalse);
      // Формула кассы воспроизводит сохранённый снимок, а не саму себя.
      final recomputed = _s1Report(counted: 4380).toMap();
      final literal = _s1Snapshot.toMap();
      for (final k in <String>[
        'opening',
        'income',
        'refunds',
        'expenses',
        'withdrawals',
        'deposits',
        'adjustments',
        'expected_cash',
        'counted',
        'difference',
        'debt_issued',
        'debt_collected',
      ]) {
        expect(recomputed[k], literal[k], reason: k);
      }
    });

    test('поправка после конца периода — у смены в «Финансах», как в '
        'карточке', () {
      // Карточка: −70 (A3, 05.12) + 30 (A4, 09.12) = −40.
      expect(cardPostClose.count, 2);
      expect(cardPostClose.inAmount - cardPostClose.outAmount, -40);
      // «Финансы» за неделю 01–07.12: поправка A4 от 09.12 в выборку по
      // дням периода не попадает — раньше у s1 стояло −70 (только A3).
      expect(line.postCloseKnown, isTrue);
      expect(line.postCloseCount, cardPostClose.count);
      expect(line.knownPostCloseNet, -40);
      // Отчёт 5 «По каждой смене» берёт то же число.
      final ctx = ReportContext(
        ledger: ledger,
        input: load.input,
        periodLabel: '01.12.2026 – 07.12.2026',
        today: today,
        clinicLabel: 'Цадмир',
        audit: AuditPage(entries: const <AuditEntry>[], truncated: false),
      );
      final r5 = buildReportTable(
        buildReport(kReportShifts, ctx, const <String, String?>{}),
        const ReportViewState(),
      );
      final row = r5.rows.firstWhere((x) => x.id == 's1');
      expect(row['postClose'], -40);
      expect(row['stored'], 4400);
      expect(row['drift'], 0);
      // В корректировки недели A4 (09.12) не входит: в них только A2 (+50)
      // и A3 (−70), внесённые в периоде.
      expect(ledger.totals.correctionsIn, 50);
      expect(ledger.totals.correctionsOut, 70);
    });
  });

  test('сбой раздела — колонка «—», а не ноль, и предупреждение словами', () {
    final input = _input();
    final failed = LedgerInput(
      range: input.range,
      today: input.today,
      payments: input.payments,
      refundedPayments: input.refundedPayments,
      refunds: input.refunds,
      invoices: input.invoices,
      expenses: const <CashExpense>[],
      withdrawals: input.withdrawals,
      adjustments: input.adjustments,
      shifts: input.shifts,
      openShift: input.openShift,
      completeness: const LedgerCompleteness(failed: <String>{kSecExpenses}),
    );
    final c = ReportContext(
      ledger: FinanceLedger.compute(failed),
      input: failed,
      periodLabel: 'неделя',
      today: _today,
    );
    final data = buildReport(kReportCashflow, c);
    final table = buildReportTable(data, const ReportViewState());
    expect(table.totals['expenses'], isNull);
    expect(table.totals['saldo'], isNull);
    expect(table.totals['received'], t.receivedTotal);
    expect(data.failedSections, contains('Расходы'));
    expect(data.warnings.any((w) => w.contains('НЕ ноль')), isTrue);
  });
}
