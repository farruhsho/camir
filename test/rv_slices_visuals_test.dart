import 'package:cadmir/core/charts/chart_tone.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/audit/data/audit_repository.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_slices.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

/// Наглядная часть отчётов 9–14 (по врачам, по услугам, по клиникам, по
/// кассирам, реестр, аудит): полосы, клетки и столбцы берут числа только
/// из таблицы отчёта — их сумма равна «Итого» во всех разрезах; сбой
/// раздела — «не посчитано» словами, а не ноль; одна клиника и один кассир
/// — плитки, а не график из одной полосы; погашенное в графики не входит;
/// усечённый журнал штрихует непрочитанные дни.

// Период 01.12–10.12.2026, «сегодня» — 07.12 15:00: три дня впереди.
final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 10),
);
final DateTime _today = DateTime(2026, 12, 7, 15);
const String _todayIso = '2026-12-07';

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _item(String svc, num price, {String? doc}) => PaymentItem(
  service: 'Услуга $svc',
  price: price,
  serviceId: svc,
  performerId: doc,
  performerName: doc == null ? null : 'Врач $doc',
);

Payment _pay(
  String id,
  int day,
  num total, {
  String clinic = 'c1',
  String method = kPayCash,
  Map<String, num>? splits,
  required List<PaymentItem> items,
  String status = kPayPaid,
  String? invoiceId,
  String? shiftId,
  num? refundedAmount,
  int? refundDay,
  String by = 'k1',
}) => Payment(
  id: id,
  clinicId: clinic,
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: items,
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: _d(day),
  invoiceId: invoiceId,
  shiftId: shiftId,
  refundShiftId: refundDay == null ? null : shiftId,
  refundDay: refundDay == null ? null : _d(refundDay),
  refundedAmount: refundedAmount,
  createdBy: by,
  createdAt: _at(day),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
  refundedBy: refundDay == null ? null : by,
  refundReason: refundDay == null ? null : 'Отказ',
);

final List<Payment> _payments = <Payment>[
  _pay(
    'P1',
    1,
    1500,
    shiftId: 's1',
    items: <PaymentItem>[
      _item('fib', 1000, doc: 'd1'),
      _item('cons', 500, doc: 'd2'),
    ],
  ),
  // Сумма чека больше суммы строк: 100 — «не разложено» / «без
  // исполнителя».
  _pay(
    'P2',
    2,
    900,
    shiftId: 's1',
    items: <PaymentItem>[_item('cons', 800, doc: 'd2')],
  ),
  _pay(
    'P3',
    2,
    3200,
    method: kPayCard,
    by: 'k2',
    shiftId: 's1',
    items: <PaymentItem>[_item('hcv', 3200, doc: 'd3')],
  ),
  // Старый полный возврат 05.12: возврат относится к услуге.
  _pay(
    'P4',
    3,
    600,
    status: kPayRefunded,
    refundDay: 5,
    by: 'k2',
    shiftId: 's1',
    items: <PaymentItem>[_item('uzi', 600, doc: 'd3')],
  ),
  // Частичный возврат новой схемы (R1): «Возвраты без разбивки».
  _pay(
    'P5',
    3,
    1200,
    method: kPayCard,
    refundedAmount: 300,
    shiftId: 's1',
    items: <PaymentItem>[_item('pack', 1200, doc: 'd1')],
  ),
  // 04.12 — операций нет.
  _pay(
    'P6',
    5,
    1000,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 400, kPayTransfer: 600},
    by: 'k2',
    shiftId: 's2',
    items: <PaymentItem>[_item('fib', 1000, doc: 'd1')],
  ),
  // Строка без врача.
  _pay('P7', 6, 700, shiftId: 's2', items: <PaymentItem>[_item('bio', 700)]),
  // Пять мелких услуг — хвост для «Прочих» на тепловой карте.
  _pay(
    'P8',
    7,
    500,
    by: 'k2',
    shiftId: 's2',
    items: <PaymentItem>[
      _item('a1', 100, doc: 'd1'),
      _item('a2', 100, doc: 'd2'),
      _item('a3', 100, doc: 'd3'),
      _item('a4', 100, doc: 'd1'),
      _item('a5', 100, doc: 'd2'),
    ],
  ),
  // Оплата долга по счёту I1 переводом.
  _pay(
    'P9',
    6,
    2000,
    method: kPayTransfer,
    invoiceId: 'I1',
    shiftId: 's2',
    items: <PaymentItem>[_item('fib', 2000, doc: 'd1')],
  ),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 300,
    amounts: const MethodAmounts(card: 300),
    reason: 'Часть пакета не оказана',
    refundDay: _d(6),
    shiftId: 's2',
    createdBy: 'k1',
    createdAt: _at(6, 14),
  ),
];

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'pI1',
    patientName: 'Пациент I1',
    items: <PaymentItem>[_item('fib', 5000, doc: 'd1')],
    total: 5000,
    status: kInvoiceOpen,
    day: _d(1),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(1, 10),
  ),
  // Аннулированный счёт: в начисленное не входит, в реестре — погашен.
  Invoice(
    id: 'I2',
    clinicId: 'c1',
    patientId: 'pI2',
    patientName: 'Пациент I2',
    items: <PaymentItem>[_item('uzi', 700, doc: 'd3')],
    total: 700,
    status: kInvoiceCancelled,
    cancelReason: 'Ошибка',
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k2',
    createdAt: _at(3, 10),
  ),
];

final List<CashExpense> _expenses = <CashExpense>[
  CashExpense(
    id: 'E1',
    clinicId: 'c1',
    amount: 150,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 15),
  ),
  CashExpense(
    id: 'E2',
    clinicId: 'c1',
    amount: 999,
    category: 'Аренда',
    method: kPayCash,
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 16),
    voided: true,
    voidReason: 'Введён дважды',
  ),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 200,
    reason: 'Инкассация',
    day: _d(5),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(5, 16),
  ),
];

final List<CashAdjustment> _adjustments = <CashAdjustment>[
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
];

CashShift _shift(String id, int day, {int? closeDay, String by = 'k1'}) =>
    CashShift(
      id: id,
      day: _d(day),
      openedAt: _at(day, 8),
      openedBy: by,
      closedAt: closeDay == null ? null : _at(closeDay, 20),
      closedBy: closeDay == null ? null : by,
      openingAmount: 0,
      status: closeDay == null ? kShiftOpen : kShiftClosed,
    );

final CashShift _s1 = _shift('s1', 1, closeDay: 4);
final CashShift _s2 = _shift('s2', 5, by: 'k2');

AuditEntry _audit(
  String id,
  String module,
  String action,
  int day, {
  String by = 'k1',
  String? name = 'Кассир Первая',
  int hour = 12,
}) => AuditEntry(
  id: id,
  module: module,
  entity: 'payment',
  action: action,
  summary: '$module $action',
  createdBy: by,
  createdByName: name,
  createdAt: _at(day, hour),
);

ReportContext _ctx({
  LedgerCompleteness completeness = const LedgerCompleteness(),
  List<Payment>? payments,
  List<PaymentRefund>? refunds,
  List<Invoice>? invoices,
  List<CashExpense>? expenses,
  List<CashAdjustment>? adjustments,
  List<CashWithdrawal>? withdrawals,
  AuditPage? audit,
}) {
  final pays = payments ?? _payments;
  final input = LedgerInput(
    range: _range,
    today: _today,
    payments: pays,
    refundedPayments: pays.where((p) => p.isRefunded).toList(),
    refunds: refunds ?? _refunds,
    invoices: invoices ?? _invoices,
    expenses: expenses ?? _expenses,
    withdrawals: withdrawals ?? _withdrawals,
    adjustments: adjustments ?? _adjustments,
    shifts: <CashShift>[_s1, _s2],
    openShift: _s2,
    staffNames: const <String, String>{
      'k1': 'Кассир Первая',
      'k2': 'Кассир Вторая',
    },
    clinicNames: const <String, String>{'c1': 'Цадмир'},
    completeness: completeness,
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 10.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
    audit: audit ?? const AuditPage(entries: <AuditEntry>[], truncated: false),
  );
}

/// Владелец, «все клиники»: три филиала.
ReportContext _multiCtx() {
  final pays = <Payment>[
    ..._payments,
    _pay(
      'Q1',
      2,
      4000,
      clinic: 'c2',
      by: 'k3',
      items: <PaymentItem>[_item('fib', 4000, doc: 'd4')],
    ),
    _pay(
      'Q2',
      5,
      2500,
      clinic: 'c2',
      method: kPayCard,
      by: 'k3',
      items: <PaymentItem>[_item('cons', 2500, doc: 'd4')],
    ),
    _pay(
      'Q3',
      6,
      800,
      clinic: 'c3',
      by: 'k3',
      items: <PaymentItem>[_item('uzi', 800, doc: 'd5')],
    ),
  ];
  final input = LedgerInput(
    range: _range,
    today: _today,
    payments: pays,
    refundedPayments: pays.where((p) => p.isRefunded).toList(),
    refunds: _refunds,
    invoices: _invoices,
    expenses: <CashExpense>[
      ..._expenses,
      CashExpense(
        id: 'E9',
        clinicId: 'c2',
        amount: 1000,
        category: 'Аренда',
        method: kPayCash,
        day: _d(4),
        createdBy: 'k3',
        createdAt: _at(4, 15),
      ),
    ],
    withdrawals: _withdrawals,
    adjustments: _adjustments,
    shifts: <CashShift>[_s1, _s2],
    staffNames: const <String, String>{
      'k1': 'Кассир Первая',
      'k2': 'Кассир Вторая',
      'k3': 'Кассир Ошская',
    },
    clinicNames: const <String, String>{
      'c1': 'Цадмир',
      'c2': 'Цадмир — Ош',
      'c3': 'Цадмир — Каракол',
    },
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 10.12.2026',
    today: _today,
    clinicLabel: 'Все клиники (3)',
    multiClinic: true,
    cashOnHandByClinic: const <String, num?>{
      'c1': 1200,
      'c2': 3000,
      'c3': null,
    },
  );
}

ReportVisual _visual(String id, ReportVisualInput input) =>
    reportVisualFor(id)!.build(input)!;

ReportFigureSpec _stat(ReportVisual v, String label) =>
    v.stats.firstWhere((s) => s.label == label);

void main() {
  test('реестр: шесть отчётов-разрезов и журналов, без прошлого периода', () {
    for (final id in <String>[
      'performers',
      'services',
      'clinics',
      'cashiers',
      'registry',
      'audit',
    ]) {
      final e = reportVisualFor(id);
      expect(e, isNotNull, reason: id);
      expect(kSliceVisuals.keys, contains(id));
      expect(e!.usesPrevious, isFalse, reason: id);
    }
  });

  // ── 9–10. По врачам и по услугам ──────────────────────────────────────────
  group('по врачам и по услугам: суммы = «Итого»', () {
    for (final def in <ReportDefinition>[kReportPerformers, kReportServices]) {
      test('${def.id}: рейтинг «Сумма» и «Кол-во»', () {
        final input = visualInputFor(def, _ctx());
        final v = _visual(def.id, input);
        final t = input.table;
        final sum = variantOf(v, '${def.id}-rank', 'Сумма').spec as RankedSpec;
        final qty = variantOf(v, '${def.id}-rank', 'Кол-во').spec as RankedSpec;
        expectChartMatchesTotals(sum, t.totals, const <String, List<String>>{
          'accrued': <String>['accrued'],
        }, reason: def.id);
        expectChartMatchesTotals(qty, t.totals, const <String, List<String>>{
          'qty': <String>['qty'],
        }, reason: def.id);
        // Остатки — не в рейтинге: «Возвраты без разбивки» в начисленное не
        // входят, «без исполнителя / не разложено» — входят.
        expect(
          sum.items.map((e) => e.label),
          isNot(contains('Возвраты без разбивки')),
        );
        final unalloc = sum.residual.firstWhere(
          (r) => r.label == 'Возвраты без разбивки',
        );
        expect(unalloc.inTotal, isFalse);
        expect(unalloc.value, 300);
        expect(
          sum.residual.where((r) => r.inTotal).map((r) => r.label),
          contains(
            def.id == 'performers'
                ? 'Без исполнителя'
                : 'Не разложено по прайсу',
          ),
        );
        // Рейтинг — по убыванию начисленного.
        final values = <num>[for (final e in sum.items) e.value!];
        expect(
          values,
          orderedEquals(List<num>.of(values)..sort((a, b) => b.compareTo(a))),
        );
        // Главная цифра и плитки — итоги таблицы.
        expect(v.hero!.value, t.totals['accrued']);
        expect(_stat(v, 'Услуг оказано').value, t.totals['qty']);
        expect(_stat(v, 'Возвраты').value, t.totals['refunds']);
        expect(_stat(v, 'Возвраты').sub, contains('без разбивки 300'));
        expect(_stat(v, 'За вычетом возвратов').value, t.totals['net']);
        // Группы ABC — разделителем перед первой строкой группы.
        expect(sum.dividers, isNotEmpty);
        expect(sum.dividers.first.$1, 0);
        expect(sum.dividers.first.$2, startsWith('A — '));
      });

      test('${def.id}: «Врач × услуга» — сумма клеток = «Итого»', () {
        final input = visualInputFor(
          def,
          _ctx(),
          filters: const <String, String?>{'view': 'cross'},
        );
        final v = _visual(def.id, input);
        final t = input.table;
        final sum = variantOf(v, '${def.id}-cross', 'Сумма').spec as HeatSpec;
        final qty = variantOf(v, '${def.id}-cross', 'Кол-во').spec as HeatSpec;
        expectChartMatchesTotals(sum, t.totals, const <String, List<String>>{
          'accrued': <String>['accrued'],
        }, reason: def.id);
        expectChartMatchesTotals(qty, t.totals, const <String, List<String>>{
          'qty': <String>['qty'],
        }, reason: def.id);
        expect(sum.cells.length, sum.rows.length);
        for (final r in sum.cells) {
          expect(r.length, sum.columns.length);
        }
        expect(v.hero!.value, t.totals['accrued']);
      });
    }

    test('по врачам × услуга: хвост услуг — колонкой «Прочие (N)»', () {
      final input = visualInputFor(
        kReportPerformers,
        _ctx(),
        filters: const <String, String?>{'view': 'cross'},
      );
      final heat =
          variantOf(
                _visual('performers', input),
                'performers-cross',
                'Сумма',
              ).spec
              as HeatSpec;
      expect(heat.columns.where((c) => c.startsWith('Прочие (')), hasLength(1));
      // Пустая клетка — «услуг не было» (null), а не ноль.
      expect(heat.cells.expand((r) => r).where((c) => c == null), isNotEmpty);
    });

    test('по услугам: средняя цена — из колонки отчёта, текстом', () {
      final input = visualInputFor(kReportServices, _ctx());
      final sum =
          variantOf(_visual('services', input), 'services-rank', 'Сумма').spec
              as RankedSpec;
      final cons = sum.items.firstWhere((e) => e.label == 'Услуга cons');
      expect(cons.note, contains('ср. цена 650'));
    });

    test('поиск: суммы графика = итог найденных строк', () {
      final input = visualInputFor(kReportServices, _ctx(), query: 'fib');
      final v = _visual('services', input);
      final sum = variantOf(v, 'services-rank', 'Сумма').spec as RankedSpec;
      expectChartMatchesTotals(
        sum,
        input.table.totals,
        const <String, List<String>>{
          'accrued': <String>['accrued'],
        },
      );
      expect(sum.items, hasLength(1));
      expect(
        variantOf(v, 'services-rank', 'Сумма').notes.map((n) => n.text),
        contains(startsWith('Поиск «fib»')),
      );
    });
  });

  group('по врачам: сбой раздела — «не посчитано», а не ноль', () {
    test('«Платежи» не загрузились: рейтинг — сообщение, плитки — null', () {
      final input = visualInputFor(
        kReportPerformers,
        _ctx(
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
      );
      final v = _visual('performers', input);
      final sum = variantOf(v, 'performers-rank', 'Сумма');
      final qty = variantOf(v, 'performers-rank', 'Кол-во');
      expect(sum.problem?.kind, ReportProblemKind.failed);
      expect(sum.problem?.message, contains('«Платежи»'));
      // Количество рядом с «не посчитано» в плитке — противоречие: тоже
      // сообщение, а не полосы.
      expect(qty.problem?.kind, ReportProblemKind.failed);
      expect(v.hero!.value, isNull);
      expect(_stat(v, 'Услуг оказано').value, isNull);
      expect(
        sum.notes.where((n) => n.kind == ReportNoteKind.failed),
        isNotEmpty,
      );
      // Суммы графика согласованы с таблицей и тогда.
      expectChartMatchesTotals(
        sum.spec,
        input.table.totals,
        const <String, List<String>>{
          'accrued': <String>['accrued'],
        },
      );
    });

    test('«Возвраты» не загрузились: начислено рисуется, возвраты «—»', () {
      final input = visualInputFor(
        kReportPerformers,
        _ctx(
          completeness: const LedgerCompleteness(failed: <String>{kSecRefunds}),
        ),
      );
      final v = _visual('performers', input);
      final sum = variantOf(v, 'performers-rank', 'Сумма');
      expect(sum.problem, isNull);
      expect(_stat(v, 'Возвраты').value, isNull);
      expect(_stat(v, 'За вычетом возвратов').value, isNull);
      final spec = sum.spec as RankedSpec;
      expect(
        spec.residual
            .firstWhere((r) => r.label == 'Возвраты без разбивки')
            .value,
        isNull,
      );
      expect(
        sum.notes.map((n) => n.text),
        contains(contains('«Возвраты» не загрузились')),
      );
    });

    test('«Платежи» прочитаны не все: плитка «не менее»', () {
      final input = visualInputFor(
        kReportServices,
        _ctx(
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
      );
      final v = _visual('services', input);
      expect(v.hero!.partial, isTrue);
      expect(
        variantOf(v, 'services-rank', 'Сумма').notes.map((n) => n.kind),
        contains(ReportNoteKind.partial),
      );
    });
  });

  // ── 11. По клиникам ───────────────────────────────────────────────────────
  group('по клиникам', () {
    test('одна клиника: плитки, графика из одной полосы нет', () {
      final input = visualInputFor(kReportClinics, _ctx());
      final v = _visual('clinics', input);
      final t = input.table;
      expect(v.charts, isEmpty);
      expect(v.hero!.label, 'Результат');
      expect(v.hero!.value, t.totals['result']);
      expect(v.hero!.signed, isTrue);
      expect(_stat(v, 'Поступило').value, t.totals['received']);
      expect(_stat(v, 'Поступило').sub, contains('начислено'));
      expect(_stat(v, 'Расходы').value, t.totals['expenses']);
      expect(_stat(v, 'Остаток наличных').value, input.liveRows.first['cash']);
      expect(v.stats.length, lessThanOrEqualTo(4));
    });

    test('одна клиника × способ: полоса из частей = «Поступило»', () {
      final input = visualInputFor(
        kReportClinics,
        _ctx(),
        filters: const <String, String?>{'view': 'method'},
      );
      final v = _visual('clinics', input);
      final seg =
          variantOf(v, 'clinics-methods', 'Поступило').spec as SegmentsSpec;
      expectChartMatchesTotals(seg, input.table.totals, <String, List<String>>{
        'received': <String>[for (final s in seg.segments) s.key],
      });
      expect(
        seg.segments.map((s) => s.key),
        containsAll(<String>[kPayCash, kPayCard, kPayTransfer]),
      );
    });

    test('одна клиника × день: поступления над нулём, расходы под', () {
      final input = visualInputFor(
        kReportClinics,
        _ctx(),
        filters: const <String, String?>{'view': 'day'},
      );
      final v = _visual('clinics', input);
      final spec =
          variantOf(v, 'clinics-days', 'Поступило').spec as TimeColumnsSpec;
      expectChartMatchesTotals(
        spec,
        input.table.totals,
        const <String, List<String>>{
          'received': <String>['received'],
          'refunds': <String>['refunds'],
          'expenses': <String>['expenses'],
        },
      );
      expectNoFutureSlots(spec, _todayIso);
      // 04.12 без операций при полных данных — ноль, а не «—».
      final d4 = spec.slots.firstWhere((s) => s.key == _d(4));
      expect(d4.above, <num?>[0]);
    });

    test('несколько клиник: рейтинг, клиника × способ, клиника × день', () {
      final ctx = _multiCtx();
      final rank = visualInputFor(kReportClinics, ctx);
      final v = _visual('clinics', rank);
      final spec = variantOf(v, 'clinics-rank', 'Поступило').spec as RankedSpec;
      expectChartMatchesTotals(
        spec,
        rank.table.totals,
        const <String, List<String>>{
          'received': <String>['received'],
        },
      );
      expect(spec.items.first.label, 'Цадмир');
      expect(
        spec.items.first.note,
        contains('остаток наличных ${reportMoney(1200)}'),
      );
      final exp = variantOf(v, 'clinics-rank', 'Расходы').spec as RankedSpec;
      expectChartMatchesTotals(
        exp,
        rank.table.totals,
        const <String, List<String>>{
          'expenses': <String>['expenses'],
        },
      );
      // Остатки разных клиник плиткой не складываются.
      expect(v.stats.map((s) => s.label), isNot(contains('Остаток наличных')));

      final method = visualInputFor(
        kReportClinics,
        ctx,
        filters: const <String, String?>{'view': 'method'},
      );
      final heat =
          variantOf(
                _visual('clinics', method),
                'clinics-methods',
                'Поступило',
              ).spec
              as HeatSpec;
      expectChartMatchesTotals(
        heat,
        method.table.totals,
        const <String, List<String>>{
          'received': <String>['received'],
        },
      );
      expect(heat.rows, hasLength(3));

      final day = visualInputFor(
        kReportClinics,
        ctx,
        filters: const <String, String?>{'view': 'day'},
      );
      final days =
          variantOf(_visual('clinics', day), 'clinics-days', 'Поступило').spec
              as TimeColumnsSpec;
      expectChartMatchesTotals(days, day.table.totals, <String, List<String>>{
        'received': <String>[for (final s in days.above) s.key],
      });
      expect(days.above, hasLength(3));
      expectNoFutureSlots(days, _todayIso);
    });

    test('клиника × способ без строк — слова, а не пропавший график', () {
      final searched = visualInputFor(
        kReportClinics,
        _ctx(),
        filters: const <String, String?>{'view': 'method'},
        query: 'нет-такого',
      );
      expect(searched.table.rowCount, 0);
      final p = variantOf(
        _visual('clinics', searched),
        'clinics-methods',
        'Поступило',
      ).problem;
      expect(p?.kind, ReportProblemKind.empty);
      expect(p?.title, contains('По запросу'));

      // «Платежи» не загрузились, отбор «Оплаты»: строк нет из-за сбоя —
      // «не посчитано», а не «операций нет» и не пустое место.
      final failed = visualInputFor(
        kReportClinics,
        _ctx(
          payments: const <Payment>[],
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
        filters: const <String, String?>{'view': 'method', 'type': 'sale'},
      );
      expect(failed.table.rowCount, 0);
      final f = variantOf(
        _visual('clinics', failed),
        'clinics-methods',
        'Поступило',
      ).problem;
      expect(f?.kind, ReportProblemKind.failed);
      expect(f?.message, contains('«Платежи»'));
    });

    test('«Расходы» не загрузились: рейтинг расходов — сообщение', () {
      final ctx = _multiCtx();
      final failed = ReportContext(
        ledger: FinanceLedger.compute(
          LedgerInput(
            range: ctx.input.range,
            today: _today,
            payments: ctx.input.payments,
            refundedPayments: ctx.input.refundedPayments,
            refunds: ctx.input.refunds,
            invoices: ctx.input.invoices,
            clinicNames: ctx.input.clinicNames,
            staffNames: ctx.input.staffNames,
            completeness: const LedgerCompleteness(
              failed: <String>{kSecExpenses},
            ),
          ),
        ),
        input: ctx.input,
        periodLabel: '',
        today: _today,
        multiClinic: true,
      );
      final v = _visual('clinics', visualInputFor(kReportClinics, failed));
      expect(
        variantOf(v, 'clinics-rank', 'Расходы').problem?.kind,
        ReportProblemKind.failed,
      );
      expect(v.hero!.value, isNull, reason: 'результат без расходов');
      expect(variantOf(v, 'clinics-rank', 'Поступило').problem, isNull);
    });
  });

  // ── 12. По кассирам ───────────────────────────────────────────────────────
  group('по кассирам', () {
    test('двое: рейтинг «Поступило» = «Итого», «Операций» не рисуется', () {
      final input = visualInputFor(kReportCashiers, _ctx());
      final v = _visual('cashiers', input);
      final spec =
          variantOf(v, 'cashiers-rank', 'Поступило').spec as RankedSpec;
      expectChartMatchesTotals(
        spec,
        input.table.totals,
        const <String, List<String>>{
          'received': <String>['received'],
        },
      );
      expect(spec.items, hasLength(2));
      expect(spec.items.first.note, contains('наличными'));
      // Полоса — из двух частей «наличными | безналичными», как в макете:
      // части — ячейки строки (их сумма — её «Поступило»), суммы частей —
      // итоги колонок таблицы.
      expect(spec.parts.map((s) => s.key), <String>['cash', 'noncash']);
      expectChartMatchesTotals(
        spec,
        input.table.totals,
        const <String, List<String>>{
          'cash': <String>['cash'],
          'noncash': <String>['noncash'],
        },
      );
      for (final e in spec.items) {
        expect(e.parts, hasLength(2));
        expect(e.parts[0]! + e.parts[1]!, e.value, reason: e.label);
      }
      expect(specsOf(v).any((s) => s.sumOf('ops').value != 0), isFalse);
      expect(v.hero!.value, input.table.totals['received']);
      expect(v.hero!.sub, contains('безналичными'));
    });

    test('отбор «Способ оплаты»: полоса без частей наличные/безнал', () {
      final input = visualInputFor(
        kReportCashiers,
        _ctx(),
        filters: const <String, String?>{'method': kPayCard},
      );
      final spec =
          variantOf(
                _visual('cashiers', input),
                'cashiers-rank',
                'Поступило',
              ).spec
              as RankedSpec;
      expect(spec.parts, isEmpty);
      expectChartMatchesTotals(
        spec,
        input.table.totals,
        const <String, List<String>>{
          'received': <String>['received'],
        },
      );
    });

    test('изъятия — того же цвета, что в полосе реестра', () {
      final ctx = _ctx(
        withdrawals: <CashWithdrawal>[
          ..._withdrawals,
          CashWithdrawal(
            id: 'W2',
            clinicId: 'c1',
            amount: 300,
            reason: 'Инкассация',
            day: _d(2),
            shiftId: 's1',
            createdBy: 'k1',
            createdAt: _at(2, 17),
          ),
        ],
      );
      final rank =
          variantOf(
                _visual(
                  'cashiers',
                  visualInputFor(
                    kReportCashiers,
                    ctx,
                    filters: const <String, String?>{'type': 'withdrawal'},
                  ),
                ),
                'cashiers-rank',
                'Изъятия',
              ).spec
              as RankedSpec;
      final mix =
          variantOf(
                _visual('registry', visualInputFor(kReportRegistry, ctx)),
                'registry-mix',
                'Виды',
              ).spec
              as SegmentsSpec;
      expect(
        rank.tone,
        mix.segments.firstWhere((s) => s.label.startsWith('Изъятие')).tone,
      );
      expect(rank.tone, isNot(ChartTone.saldo));
    });

    test('один кассир: плитки без графика', () {
      final input = visualInputFor(
        kReportCashiers,
        _ctx(
          payments: _payments.where((p) => p.createdBy == 'k1').toList(),
          refunds: const <PaymentRefund>[],
          invoices: const <Invoice>[],
          expenses: const <CashExpense>[],
        ),
        filters: const <String, String?>{'type': 'sale'},
      );
      final v = _visual('cashiers', input);
      expect(v.charts, isEmpty);
      expect(v.hero!.value, input.table.totals['received']);
    });

    test('кассир × смена и × день: стопка по кассирам = «Итого»', () {
      for (final view in <String>['shift', 'day']) {
        final input = visualInputFor(
          kReportCashiers,
          _ctx(),
          filters: <String, String?>{'view': view},
        );
        final v = _visual('cashiers', input);
        final chart = v.charts.single;
        final spec = chart.variants.single.spec;
        final keys = switch (spec) {
          BucketColumnsSpec() => <String>[for (final s in spec.above) s.key],
          TimeColumnsSpec() => <String>[for (final s in spec.above) s.key],
          _ => <String>[],
        };
        expect(keys, hasLength(2), reason: view);
        expectChartMatchesTotals(
          spec,
          input.table.totals,
          <String, List<String>>{'received': keys},
          reason: view,
        );
        if (spec is TimeColumnsSpec) expectNoFutureSlots(spec, _todayIso);
        if (spec is BucketColumnsSpec) {
          // Открытая смена s2 — ещё идёт.
          expect(spec.slots.last.running, isTrue);
          expect(spec.labelAll, isFalse);
        }
      }
    });

    test('цвет кассира одинаков в разрезах «смена» и «день»', () {
      List<(String, Object)> colours(String view) {
        final v = _visual(
          'cashiers',
          visualInputFor(
            kReportCashiers,
            _ctx(),
            filters: <String, String?>{'view': view},
          ),
        );
        final spec = v.charts.single.variants.single.spec;
        final series = spec is BucketColumnsSpec
            ? spec.above
            : (spec as TimeColumnsSpec).above;
        return <(String, Object)>[for (final s in series) (s.label, s.tone)];
      }

      expect(colours('shift'), colours('day'));
    });

    test('«Платежи» не загрузились: график по дням — сообщение', () {
      final input = visualInputFor(
        kReportCashiers,
        _ctx(
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
        filters: const <String, String?>{'view': 'day'},
      );
      final v = _visual('cashiers', input);
      expect(
        v.charts.single.variants.single.problem?.kind,
        ReportProblemKind.failed,
      );
      expect(v.hero!.value, isNull);
    });
  });

  group('по кассирам: строк нет', () {
    ReportChartProblem? problemOf(LedgerCompleteness c) {
      final input = visualInputFor(
        kReportCashiers,
        _ctx(completeness: c),
        filters: const <String, String?>{'view': 'day', 'type': 'debt'},
        query: 'нет-такого',
      );
      return _visual('cashiers', input).charts.single.variants.single.problem;
    }

    test('поиск без совпадений — «по запросу строк нет»', () {
      final p = problemOf(const LedgerCompleteness());
      expect(p?.kind, ReportProblemKind.empty);
      expect(p?.title, contains('По запросу'));
    });

    test('без строк при полных данных — «операций нет», при сбое — нет', () {
      final complete = visualInputFor(
        kReportCashiers,
        _ctx(
          payments: const <Payment>[],
          refunds: const <PaymentRefund>[],
          invoices: const <Invoice>[],
          expenses: const <CashExpense>[],
        ),
        filters: const <String, String?>{'view': 'day', 'type': 'sale'},
      );
      final ok = _visual('cashiers', complete).charts.single.variants.single;
      expect(ok.problem?.kind, ReportProblemKind.empty);
      expect(ok.problem?.title, 'За период операций нет');

      final failed = visualInputFor(
        kReportCashiers,
        _ctx(
          payments: const <Payment>[],
          refunds: const <PaymentRefund>[],
          invoices: const <Invoice>[],
          expenses: const <CashExpense>[],
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
        filters: const <String, String?>{'view': 'shift', 'type': 'sale'},
      );
      final bad = _visual('cashiers', failed).charts.single.variants.single;
      // Пустая таблица при сбое — не «спокойный период».
      expect(bad.problem?.kind, ReportProblemKind.failed);
    });
  });

  // ── 13. Реестр ────────────────────────────────────────────────────────────
  group('реестр операций', () {
    test('плитки — итоги таблицы, погашенное — отдельно, не в итогах', () {
      final input = visualInputFor(kReportRegistry, _ctx());
      final v = _visual('registry', input);
      final t = input.table;
      expect(v.hero, isNull);
      expect(_stat(v, 'Приход').value, t.totals['inflow']);
      expect(_stat(v, 'Расход').value, t.totals['outflow']);
      expect(_stat(v, 'Счета в долг').value, t.totals['debt']);
      expect(_stat(v, 'Операций').value, t.totals.count);
      // Погашены расход E2 (999) и счёт I2 (700).
      final voided = _stat(v, 'Погашено');
      expect(t.totals.voidedCount, 2);
      expect(voided.value, 999 + 700);
      expect(voided.sub, contains('не в итогах'));
      // Спарклайн «операций по дням» — по календарю до сегодня.
      expect(_stat(v, 'Операций').sparkline, hasLength(7));
      expect(_stat(v, 'Операций').sparkline![3], 0, reason: '04.12');
    });

    test('полоса «по видам»: сумма частей = число живых строк', () {
      final input = visualInputFor(kReportRegistry, _ctx());
      final v = _visual('registry', input);
      final seg = variantOf(v, 'registry-mix', 'Виды').spec as SegmentsSpec;
      final sum = seg.segments.fold<num>(0, (s, x) => s + (x.value ?? 0));
      expect(sum, input.table.totals.count);
      expect(seg.segments.length, lessThanOrEqualTo(6));
      expect(seg.tall, isFalse);
      // Подпись несёт число — значение читается не только из подсказки.
      expect(seg.segments.first.label, contains(' — '));
    });

    test('корректировки «+» и «−» — свои цвета, не серые «Прочие»', () {
      CashAdjustment corr(String id, String type, int day) => CashAdjustment(
        id: id,
        clinicId: 'c1',
        type: type,
        amount: 50,
        method: kPayCash,
        reason: 'Пересчёт',
        day: _d(day),
        shiftId: 's1',
        createdBy: 'k1',
        createdAt: _at(day, 18),
      );
      final input = visualInputFor(
        kReportRegistry,
        _ctx(
          payments: <Payment>[_payments.first],
          refunds: const <PaymentRefund>[],
          invoices: const <Invoice>[],
          expenses: const <CashExpense>[],
          adjustments: <CashAdjustment>[
            ..._adjustments,
            corr('A2', kAdjCorrectionIn, 2),
            corr('A3', kAdjCorrectionOut, 3),
          ],
        ),
      );
      final seg =
          variantOf(_visual('registry', input), 'registry-mix', 'Виды').spec
              as SegmentsSpec;
      expect(
        seg.segments.map((s) => s.label),
        containsAll(<Matcher>[
          startsWith('Корректировка +'),
          startsWith('Корректировка −'),
        ]),
      );
      final tones = <ChartTone>[for (final s in seg.segments) s.tone];
      expect(tones.toSet(), hasLength(tones.length), reason: '$tones');
      expect(tones, isNot(contains(ChartTone.other)));
      final sum = seg.segments.fold<num>(0, (s, x) => s + (x.value ?? 0));
      expect(sum, input.table.totals.count);
    });

    test('отбор по виду: одна плитка суммы, полосы видов нет', () {
      final input = visualInputFor(
        kReportRegistry,
        _ctx(),
        filters: const <String, String?>{'type': 'expense'},
      );
      final v = _visual('registry', input);
      expect(v.charts, isEmpty);
      expect(_stat(v, 'Расход').value, input.table.totals['amount']);
      expect(_stat(v, 'Погашено').value, 999);
    });
  });

  // ── 14. Аудит ─────────────────────────────────────────────────────────────
  group('аудит действий', () {
    AuditPage page({required bool truncated}) => AuditPage(
      truncated: truncated,
      entries: <AuditEntry>[
        _audit('a1', 'payments', 'create', 7),
        _audit('a2', 'payments', 'create', 6),
        _audit('a3', 'finance', 'update', 6, by: 'k2', name: 'Кассир Вторая'),
        _audit('a4', 'visits', 'mark_paid', 5),
        _audit('a5', 'services', 'update', 5, by: 'k2', name: 'Кассир Вторая'),
        _audit('a6', 'payments', 'void', 3),
        // Не финансовая запись — в отчёт не входит, но она самая ранняя из
        // прочитанных: журнал усечён ДО неё.
        _audit('a7', 'patients', 'update', 3, hour: 9),
      ],
    );

    test('полный журнал: столбцы по модулям = число записей', () {
      final input = visualInputFor(
        kReportAudit,
        _ctx(audit: page(truncated: false)),
      );
      final v = _visual('audit', input);
      final spec =
          variantOf(v, 'audit-days', 'По дням').spec as TimeColumnsSpec;
      final keys = <String>[for (final s in spec.above) s.key];
      final total = keys.fold<num>(0, (s, k) => s + spec.sumOf(k).value);
      expect(total, input.table.rowCount);
      expect(keys.every((k) => !spec.sumOf(k).partial), isTrue);
      expect(spec.valueType, ReportValueType.number);
      expect(spec.unknownLabel, isNull, reason: 'журнал прочитан весь');
      expectNoFutureSlots(spec, _todayIso);
      expect(v.hero!.value, 6);
      expect(v.hero!.partial, isFalse);
      expect(_stat(v, 'Сотрудников').value, 2);
      expect(_stat(v, 'Чаще всего').value, 2);
      final staff =
          variantOf(v, 'audit-staff', 'Сотрудники').spec as RankedSpec;
      expect(staff.sumOf('entries').value, 6);
      // Цвет модуля постоянный: «Касса» — первый категориальный слот.
      expect(
        spec.above.firstWhere((s) => s.label == 'Касса').tone,
        ChartTone.cat1,
      );
      expect(
        spec.above.firstWhere((s) => s.label == 'Финансы и аналитика').tone,
        ChartTone.cat2,
      );
    });

    test('усечённый журнал: дни до первой записи — «не прочитано»', () {
      final input = visualInputFor(
        kReportAudit,
        _ctx(audit: page(truncated: true)),
      );
      final v = _visual('audit', input);
      final spec =
          variantOf(v, 'audit-days', 'По дням').spec as TimeColumnsSpec;
      for (final s in spec.slots) {
        if (s.key.compareTo(_d(3)) < 0) {
          expect(s.above.every((x) => x == null), isTrue, reason: s.key);
        } else {
          expect(s.above.every((x) => x != null), isTrue, reason: s.key);
        }
      }
      // Легенда штриховки — «не прочитано», а не общее «не загрузилось».
      expect(spec.unknownLabel, 'Не прочитано — не ноль');
      // 04.12 — после начала прочитанного: настоящий ноль.
      expect(
        spec.slots.firstWhere((s) => s.key == _d(4)).above.every((x) => x == 0),
        isTrue,
      );
      expect(v.hero!.partial, isTrue);
      expect(
        variantOf(v, 'audit-days', 'По дням').notes.single.text,
        contains('03.12.2026 09:00'),
      );
    });

    test('журнал не загружен — наглядной части нет', () {
      final ctx = _ctx().withAudit(null);
      final input = visualInputFor(kReportAudit, ctx);
      expect(reportVisualFor('audit')!.build(input), isNull);
    });
  });
}
