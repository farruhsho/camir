import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/chart_tone.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_money.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

/// Наглядная часть денежных отчётов 2–8: каждый ряд графика сложен ТОЛЬКО
/// из ячеек показанной таблицы, и его сумма равна «Итого» этой таблицы (а
/// значит Excel/PDF и «Обзору»). Неизвестное — «—»/штриховкой и «не менее»,
/// упавший раздел — сообщением вместо пустых осей, погашенное — не на
/// графике. Уровни (остатки смен) не складываются.

// Неделя 01.12–07.12.2026, «сегодня» — 07.12 18:00.
final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);
const String _todayIso = '2026-12-07';

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

Payment _pay(
  String id,
  int day,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  String patient = 'A',
  String? invoiceId,
  String? shiftId,
  num? refundedAmount,
  String by = 'k1',
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: patient,
  patientName: 'Пациент $patient',
  items: <PaymentItem>[
    PaymentItem(service: 'Консультация', price: total, serviceId: 'cons'),
  ],
  total: total,
  method: method,
  splits: splits,
  status: kPayPaid,
  day: _d(day),
  invoiceId: invoiceId,
  shiftId: shiftId,
  refundedAmount: refundedAmount,
  createdBy: by,
  createdAt: _at(day),
);

final List<Payment> _payments = <Payment>[
  _pay('P1', 1, 2000, shiftId: 's1'),
  // Смешанная: 500 наличными + 1000 картой.
  _pay(
    'P2',
    2,
    1500,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 500, kPayCard: 1000},
    patient: 'B',
    shiftId: 's1',
  ),
  _pay(
    'P3',
    2,
    800,
    method: kPayTransfer,
    patient: 'C',
    shiftId: 's1',
    refundedAmount: 800,
  ),
  // Оплата долга по счёту I1.
  _pay('P4', 3, 600, patient: 'A', invoiceId: 'I1', shiftId: 's1'),
  _pay(
    'P5',
    5,
    2000,
    method: kPayCard,
    patient: 'D',
    refundedAmount: 300,
    by: 'k2',
  ),
  _pay('P6', 7, 900, patient: 'E', shiftId: 's2', by: 'k2'),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  // Частичный: 300 из 2000 картой.
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 300,
    amounts: const MethodAmounts(card: 300),
    reason: 'Часть не оказана',
    refundDay: _d(5),
    createdBy: 'k2',
    createdAt: _at(5, 14),
  ),
  // Полный: весь перевод P3.
  PaymentRefund(
    id: 'R2',
    clinicId: 'c1',
    paymentId: 'P3',
    amount: 800,
    amounts: const MethodAmounts(transfer: 800),
    reason: 'Отказ',
    refundDay: _d(6),
    createdBy: 'k1',
    createdAt: _at(6, 14),
  ),
];

Invoice _inv(String id, String day, num total, String patient) => Invoice(
  id: id,
  clinicId: 'c1',
  patientId: patient,
  patientName: 'Пациент $patient',
  items: <PaymentItem>[
    PaymentItem(service: 'Пакет', price: total, serviceId: 'pkg'),
  ],
  total: total,
  status: kInvoiceOpen,
  day: day,
  createdBy: 'k1',
  createdAt: DateTime.parse(day),
);

final Invoice _i1 = _inv('I1', _d(1), 5000, 'A');

CashExpense _exp(
  String id,
  int day,
  num amount,
  String category, {
  String method = kPayCash,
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
  voidReason: voided ? 'Введён дважды' : null,
);

final List<CashExpense> _expenses = <CashExpense>[
  _exp('E1', 2, 100, 'Хозтовары', shiftId: 's1'),
  // Погашен — ни в итогах, ни на графике.
  _exp('E2', 3, 250, 'Хозтовары', shiftId: 's1', voided: true),
  _exp('E3', 4, 400, 'Связь', method: kPayCard),
  _exp('E4', 7, 150, 'Канцелярия', shiftId: 's2'),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 300,
    reason: 'В сейф',
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 16),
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
  CashAdjustment(
    id: 'A2',
    clinicId: 'c1',
    type: kAdjCorrectionIn,
    amount: 50,
    method: kPayCash,
    reason: 'Найдена купюра',
    day: _d(7),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(7, 16),
  ),
];

CashShift _shift(
  String id, {
  required DateTime opened,
  DateTime? closed,
  num opening = 0,
  num? counted,
  num? difference,
}) => CashShift(
  id: id,
  day: DateRange.iso(opened),
  openedAt: opened,
  openedBy: 'k1',
  closedAt: closed,
  closedBy: closed == null ? null : 'k1',
  openingAmount: opening,
  countedAmount: counted,
  difference: difference,
  status: closed == null ? kShiftOpen : kShiftClosed,
);

// s1: недостача 20; s0: сошлось; s2: открыта.
final CashShift _s1 = _shift(
  's1',
  opened: _at(1, 8),
  closed: _at(3, 20),
  opening: 1000,
  counted: 3980,
  difference: -20,
);
final CashShift _s0 = _shift(
  's0',
  opened: _at(4, 8),
  closed: _at(4, 20),
  opening: 500,
  counted: 500,
  difference: 0,
);
final CashShift _s2 = _shift('s2', opened: _at(7, 8), opening: 2000);

Visit _visit(String id, String day, String patient, num? price) => Visit(
  id: id,
  patientId: patient,
  mrn: 'M-$patient',
  patientName: 'Пациент $patient',
  birthYear: 1980,
  serviceName: 'Консультация',
  servicePrice: price,
  status: kVisitAwaitingPayment,
  day: day,
);

ReportContext _ctx({
  LedgerCompleteness completeness = const LedgerCompleteness(),
  bool kkm = false,
}) {
  final input = LedgerInput(
    range: _week,
    today: _today,
    payments: _payments,
    refundedPayments: <Payment>[
      for (final p in _payments)
        if (p.isRefunded) p,
    ],
    refunds: _refunds,
    invoices: <Invoice>[_i1],
    expenses: _expenses,
    withdrawals: _withdrawals,
    adjustments: _adjustments,
    shifts: <CashShift>[_s1, _s0, _s2],
    openShift: _s2,
    receivables: ReceivablesSnapshot(
      invoices: <Invoice>[
        _i1,
        // 78 дней — «61–90»; 128 дней — «больше 90».
        _inv('I8', '2026-09-20', 3000, 'G'),
        _inv('I9', '2026-08-01', 1500, 'H'),
      ],
      payments: <Payment>[
        for (final p in _payments)
          if (p.invoiceId != null) p,
      ],
      awaitingVisits: <Visit>[
        _visit('V1', _d(5), 'J', 1500),
        // Цена не указана — долг неизвестен, не ноль.
        _visit('V2', _d(6), 'K', null),
      ],
      paidAwaitingVisits: <Visit>[_visit('V9', _d(4), 'L', 800)],
    ),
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
    periodLabel: 'неделя',
    today: _today,
    clinicLabel: 'Цадмир',
    kkm: kkm,
  );
}

ReportVisual _visualOf(
  ReportDefinition def, {
  Map<String, String?> filters = const <String, String?>{},
  ReportContext? ctx,
  String query = '',
}) {
  final input = visualInputFor(
    def,
    ctx ?? _ctx(),
    filters: filters,
    query: query,
  );
  return reportVisualFor(def.id)!.build(input)!;
}

ReportTable _tableOf(
  ReportDefinition def, {
  Map<String, String?> filters = const <String, String?>{},
  ReportContext? ctx,
}) {
  final c = ctx ?? _ctx();
  final values = effectiveFilterValues(def.filtersOf(c), filters);
  return buildReportTable(
    def.build(c, values),
    ReportViewState(filters: filters),
  );
}

T _spec<T extends ReportChartSpec>(ReportVisual v, String chartId) =>
    v.charts.firstWhere((c) => c.id == chartId).variants.first.spec as T;

ReportChartVariant _variant(ReportVisual v, String chartId, [int i = 0]) =>
    v.charts.firstWhere((c) => c.id == chartId).variants[i];

void main() {
  test('реестр: отчёты 1–8 — в денежных построителях', () {
    for (final id in <String>[
      'income',
      'expenses',
      'cashflow',
      'cashbook',
      'shifts',
      'methods',
      'refunds',
      'receivables',
    ]) {
      expect(reportVisualFor(id), isNotNull, reason: id);
    }
    expect(reportVisualFor('expenses')!.usesPrevious, isTrue);
  });

  // ── 2. Расходы ─────────────────────────────────────────────────────────
  group('2. Расходы', () {
    test('по статьям: полосы и части = «Итого», погашенное — словами', () {
      final t = _tableOf(kReportExpenses);
      final v = _visualOf(kReportExpenses);
      final spec = _spec<RankedSpec>(v, 'expenses-category');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'amount': <String>['amount'],
        'cash': <String>['cash'],
        'noncash': <String>['noncash'],
      });
      expect(t.totals['amount'], 650);
      // Наибольшая статья — первой; доля частей — из ячеек строки.
      expect(spec.items.first.label, 'Связь');
      expect(spec.items.first.parts, <num?>[0, 400]);
      final notes = _variant(v, 'expenses-category').notes;
      expect(
        notes.map((n) => n.text).join(' '),
        contains('Сторнировано 250 сом — не в итогах и не на графике'),
      );
      expect(v.hero!.value, 650);
      expect(v.hero!.label, 'Расходы за период');
    });

    test('по дням: столбцы = «Итого», будущих дней нет', () {
      final t = _tableOf(
        kReportExpenses,
        filters: const <String, String?>{'view': 'day'},
      );
      final v = _visualOf(
        kReportExpenses,
        filters: const <String, String?>{'view': 'day'},
      );
      final spec = _spec<TimeColumnsSpec>(v, 'expenses-day');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'amount': <String>['amount'],
      });
      expectNoFutureSlots(spec, _todayIso);
      // 05.12 без расходов при полном разделе — настоящий ноль.
      expect(spec.slots.firstWhere((s) => s.key == _d(5)).above, <num?>[0]);
    });

    test('списком: статьи из показанных строк, погашенная — в словах', () {
      final f = const <String, String?>{'view': 'list'};
      final t = _tableOf(kReportExpenses, filters: f);
      final v = _visualOf(kReportExpenses, filters: f);
      final spec = _spec<RankedSpec>(v, 'expenses-list');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'amount': <String>['amount'],
      });
      expect(
        _variant(v, 'expenses-list').notes.map((n) => n.text).join(' '),
        contains('Сторнировано: 1 операция на 250 сом'),
      );
      expect(v.stats.firstWhere((f) => f.label == 'Операций').value, 3);
    });

    // Бриф «Расходы»: в ряду цифр — «Сторнировано: X сом — не в итогах»,
    // когда сторнированное есть. Раньше оно было только пометкой под
    // графиком: в списке и на телефоне (график свёрнут) его не было видно
    // рядом с итогом, из которого оно исключено.
    test('сторнированное — плиткой рядом с итогом, «не в итогах»', () {
      for (final view in <String>['category', 'day', 'list']) {
        final v = _visualOf(
          kReportExpenses,
          filters: <String, String?>{'view': view},
        );
        final voided = v.stats.firstWhere(
          (f) => f.label == 'Сторнировано',
          orElse: () => fail('$view: нет плитки «Сторнировано»'),
        );
        expect(voided.value, 250, reason: view);
        expect(voided.sub, contains('не в итогах'), reason: view);
        // Вне итогов — приглушённо (чипом, где представление его умеет).
        expect(voided.muted, isTrue, reason: view);
        expect(v.stats.where((f) => f.muted).map((f) => f.label), <String>[
          'Сторнировано',
        ], reason: view);
        // В итог сторнированное не входит.
        expect(v.hero!.value, 650, reason: view);
      }
      // Сторнированного нет — плитки нет (а не «0»).
      final clean = _ctx();
      final input = LedgerInput(
        range: _week,
        today: _today,
        expenses: <CashExpense>[
          for (final e in _expenses)
            if (!e.voided) e,
        ],
      );
      final v = reportVisualFor('expenses')!.build(
        visualInputFor(
          kReportExpenses,
          ReportContext(
            ledger: FinanceLedger.compute(input),
            input: input,
            periodLabel: clean.periodLabel,
            today: _today,
          ),
        ),
      )!;
      expect(v.stats.map((f) => f.label), isNot(contains('Сторнировано')));
    });

    test('по дням: линия прошлого подписана названием периода', () {
      final input = visualInputFor(
        kReportExpenses,
        _ctx(),
        filters: const <String, String?>{'view': 'day'},
        previous: _ctx(),
        previousLabel: 'прошлая неделя (23.11.2026 – 29.11.2026)',
      );
      final v = expensesVisual(input)!;
      final spec = _spec<TimeColumnsSpec>(v, 'expenses-day');
      expect(spec.previousLabel, 'Прошлая неделя');
      expect(
        spec.slots.first.tip.map((l) => l.text),
        contains(startsWith('прошлая неделя: ')),
      );
    });

    test('раздел не загрузился — сообщение вместо графика, не ноль', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecExpenses}),
      );
      for (final view in <String>['category', 'day', 'list']) {
        final v = _visualOf(
          kReportExpenses,
          ctx: ctx,
          filters: <String, String?>{'view': view},
        );
        expect(v.hero!.value, isNull, reason: view);
        final variant = v.charts.single.variants.first;
        expect(variant.problem?.kind, ReportProblemKind.failed, reason: view);
        expect(variant.problem!.message, contains('НЕ ноль'));
      }
    });

    test('прочитан не весь раздел — дни без строк штриховкой, не нулём', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecExpenses},
        ),
      );
      final v = _visualOf(
        kReportExpenses,
        ctx: ctx,
        filters: const <String, String?>{'view': 'day'},
      );
      final spec = _spec<TimeColumnsSpec>(v, 'expenses-day');
      expect(spec.slots.firstWhere((s) => s.key == _d(5)).above, <num?>[null]);
      expect(spec.sumOf('amount').partial, isTrue);
      expect(v.hero!.partial, isTrue);
    });
  });

  // ── 3. Движение денежных средств ───────────────────────────────────────
  group('3. Движение денежных средств', () {
    test('по способам: шаги «мостов» = «Итого», сальдо — из колонки', () {
      final t = _tableOf(kReportCashflow);
      final v = _visualOf(kReportCashflow);
      final spec = _spec<WaterfallSpec>(v, 'cashflow-method');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['received'],
        'refunds': <String>['refunds'],
        'expenses': <String>['expenses'],
        'deposits': <String>['deposits'],
        'corrections': <String>['corrections'],
        'saldo': <String>['saldo'],
      });
      // Изъятие — перемещение со знаком минус: сумма шага = −«Итого».
      expect(spec.sumOf('withdrawals').value, -t.totals['withdrawals']!);
      expect(spec.panels.map((p) => p.$1).toList(), <String>[
        'Наличные',
        'Карта',
        'Перевод',
      ]);
      expect(v.hero!.value, t.totals['saldo']);
      expect(v.hero!.signed, isTrue);
      expect(v.usedSummary, contains('Движение наличных за период'));
    });

    test('по дням: приход вверх, расход вниз, точка сальдо = «Итого»', () {
      final f = const <String, String?>{'view': 'day'};
      final t = _tableOf(kReportCashflow, filters: f);
      final v = _visualOf(kReportCashflow, filters: f);
      final spec = _spec<TimeColumnsSpec>(v, 'cashflow-day');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['received'],
        'refunds': <String>['refunds'],
        'expenses': <String>['expenses'],
        'withdrawals': <String>['withdrawals'],
        'deposits': <String>['deposits'],
        'saldo': <String>['saldo'],
      });
      expect(
        spec.sumOf('corrUp').value - spec.sumOf('corrDown').value,
        t.totals['corrections'],
      );
      expect(spec.marker?.key, 'saldo');
      expectNoFutureSlots(spec, _todayIso);
    });

    // «Найдена купюра +50» — не перемещение между ящиком и сейфом: деньги в
    // кассе действительно изменились. Раньше шаг «Корректировки» в «мосте»
    // был серой штриховкой перемещения, а подпись под графиком называла
    // перемещением и его; на графике «По дням» те же корректировки были
    // своим цветом. Теперь — свой вид со знаком и тот же цвет, что «По
    // дням».
    test('корректировки — свой вид со знаком и цвет, не перемещение', () {
      final t = _tableOf(kReportCashflow);
      final v = _visualOf(kReportCashflow);
      final variant = _variant(v, 'cashflow-method');
      final spec = variant.spec as WaterfallSpec;
      final steps = <WaterfallStepSpec>[
        for (final (_, list) in spec.panels) ...list,
      ];
      final corr = steps.where((s) => s.key == 'corrections').toList();
      expect(corr, isNotEmpty);
      for (final s in corr) {
        expect(s.kind, isNot(ReportWaterfallKind.move));
        expect(s.kind, ReportWaterfallKind.correction);
        expect(s.tone, ChartTone.cat4);
        expect(s.label, 'Корректировки');
      }
      // Со знаком, как в таблице: «найдена купюра» +50 у наличных.
      expect(
        spec.panels
            .firstWhere((p) => p.$1 == 'Наличные')
            .$2
            .firstWhere((s) => s.key == 'corrections')
            .value,
        50,
      );
      expect(spec.sumOf('corrections').value, t.totals['corrections']);
      // Перемещения — только изъятия и внесения.
      expect(
        <String>{
          for (final s in steps)
            if (s.kind == ReportWaterfallKind.move) s.key,
        },
        <String>{'withdrawals', 'deposits'},
      );
      expect(variant.footer, contains('Изъятия и внесения — перемещение'));
      expect(variant.footer, contains('Корректировки — не перемещение'));

      // «По дням» — тот же цвет и подпись; подпись под графиком не зовёт
      // корректировки перемещением.
      for (final (def, id) in <(ReportDefinition, String)>[
        (kReportCashflow, 'cashflow-day'),
        (kReportCashbook, 'cashbook-day'),
      ]) {
        final day = _visualOf(
          def,
          filters: const <String, String?>{'view': 'day'},
        );
        final dv = _variant(day, id);
        final ds = dv.spec as TimeColumnsSpec;
        final up = ds.above.firstWhere((s) => s.key == 'corrUp');
        final down = ds.below.firstWhere((s) => s.key == 'corrDown');
        expect(up.tone, ChartTone.cat4, reason: id);
        expect(down.tone, ChartTone.cat4, reason: id);
        expect(up.label, 'Корректировки', reason: id);
        expect(
          dv.footer,
          contains('корректировки — не перемещение'),
          reason: id,
        );
      }
    });

    test('способ × день: стопка способов = «Итого» поступлений', () {
      final f = const <String, String?>{'view': 'methodDay'};
      final t = _tableOf(kReportCashflow, filters: f);
      final v = _visualOf(kReportCashflow, filters: f);
      final spec = _spec<TimeColumnsSpec>(v, 'cashflow-methodDay');
      expectChartMatchesTotals(spec, t.totals, <String, List<String>>{
        'received': <String>[for (final s in spec.above) s.key],
      });
    });

    test('неполные данные — сальдо «не посчитано», точек нет', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecAdjustments},
        ),
      );
      final v = _visualOf(
        kReportCashflow,
        ctx: ctx,
        filters: const <String, String?>{'view': 'day'},
      );
      expect(v.hero!.value, isNull);
      final spec = _spec<TimeColumnsSpec>(v, 'cashflow-day');
      expect(spec.slots.every((s) => s.marker == null), isTrue);
    });

    test('«Платежи» не загрузились — сообщение, а не пустые оси', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecPayments}),
      );
      for (final view in <String>['method', 'day']) {
        final v = _visualOf(
          kReportCashflow,
          ctx: ctx,
          filters: <String, String?>{'view': view},
        );
        expect(
          v.charts.single.variants.first.problem?.kind,
          ReportProblemKind.failed,
          reason: view,
        );
      }
    });
  });

  // ── 4. Кассовый отчёт ──────────────────────────────────────────────────
  group('4. Кассовый отчёт', () {
    test('по сменам: уровни — ячейки строк, не суммы', () {
      final t = _tableOf(kReportCashbook);
      final v = _visualOf(kReportCashbook);
      final spec = _spec<LevelRangeSpec>(v, 'cashbook-levels');
      expect(spec.slots.map((s) => s.key).toList(), <String>['s1', 's0', 's2']);
      for (final s in spec.slots) {
        final row = t.rows.firstWhere((r) => r.id == s.key);
        expect(s.from, row['opening']);
        expect(s.to, row['closing']);
        expect(s.dot, row['counted']);
      }
      // Остатки не складываются.
      expect(spec.sumOf('opening').known, 0);
      expect(spec.slots.last.running, isTrue);
    });

    test('расхождение: ненулевое — тревога, сумма = итог закрытых смен', () {
      final ctx = _ctx();
      final v = _visualOf(kReportCashbook, ctx: ctx);
      final spec = _spec<LollipopSpec>(v, 'cashbook-difference');
      final s1 = spec.points.firstWhere((p) => p.key == 's1');
      expect(s1.value, -20);
      expect(s1.alert, isTrue);
      final s0 = spec.points.firstWhere((p) => p.key == 's0');
      expect(s0.alert, isFalse);
      expect(s0.value, 0);
      expect(
        spec.points.firstWhere((p) => p.key == 's2').state,
        ReportPointState.none,
      );
      final summary = buildReport(
        kReportCashbook,
        ctx,
        const <String, String?>{},
      ).summary.firstWhere((f) => f.label == 'Расхождения закрытых смен');
      expect(spec.sumOf('difference').value, summary.value);
      final bad = v.stats.firstWhere((f) => f.label == 'Смен с расхождением');
      expect(bad.value, 1);
    });

    test('по дням: столбцы и точка движения = «Итого»', () {
      final f = const <String, String?>{'view': 'day'};
      final t = _tableOf(kReportCashbook, filters: f);
      final v = _visualOf(kReportCashbook, filters: f);
      final spec = _spec<TimeColumnsSpec>(v, 'cashbook-day');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['received'],
        'refunds': <String>['refunds'],
        'expenses': <String>['expenses'],
        'withdrawals': <String>['withdrawals'],
        'deposits': <String>['deposits'],
        'saldo': <String>['saldo'],
      });
    });

    test('смены не загрузились — остатки сообщением', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecShifts}),
      );
      final v = _visualOf(kReportCashbook, ctx: ctx);
      final level = v.charts.firstWhere((c) => c.id == 'cashbook-levels');
      expect(level.variants.single.problem?.kind, ReportProblemKind.failed);
    });
  });

  // ── 5. По каждой смене ─────────────────────────────────────────────────
  group('5. По каждой смене', () {
    test('лента: состояние каждой смены и счётчик в главной цифре', () {
      final v = _visualOf(kReportShifts);
      final spec = _spec<StatusStripSpec>(v, 'shifts-strip');
      final by = <String, ReportStatus>{
        for (final c in spec.cells) c.key: c.status,
      };
      expect(by['s1'], ReportStatus.problem);
      expect(by['s2'], ReportStatus.running);
      expect(spec.sumOf('problem').value, v.hero!.value);
      expect(v.hero!.label, 'Смен с расхождением');
    });

    ReportRow row(
      String status, {
      num? difference,
      num? drift,
      List<String> marks = const <String>[],
    }) => ReportRow(
      id: 'x',
      values: <String, Object?>{
        'status': status,
        'difference': difference,
        'drift': drift,
      },
      marks: marks,
    );

    test('«не посчитано» никогда не красится «сошлось»', () {
      expect(shiftStatusOf(row('Закрыта', difference: 0)), ReportStatus.ok);
      expect(
        shiftStatusOf(
          row(
            'Закрыта',
            difference: 0,
            marks: const <String>[kShiftRecomputeUnknownMark],
          ),
        ),
        ReportStatus.unknown,
      );
      expect(shiftStatusOf(row('Закрыта')), ReportStatus.unknown);
      expect(
        shiftStatusOf(row('Закрыта', difference: 0, drift: 15)),
        ReportStatus.warning,
      );
      expect(
        shiftStatusOf(row('Закрыта', difference: -5, drift: 15)),
        ReportStatus.problem,
      );
      expect(
        shiftStatusOf(
          row('Открыта', marks: const <String>['открыта дольше суток']),
        ),
        ReportStatus.attention,
      );
      expect(shiftStatusOf(row('не загружена')), ReportStatus.unknown);
    });

    test('смены не загрузились — сообщение, счётчики «не посчитано»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecShifts}),
      );
      final v = _visualOf(kReportShifts, ctx: ctx);
      expect(v.hero!.value, isNull);
      expect(
        v.charts.first.variants.first.problem?.kind,
        ReportProblemKind.failed,
      );
    });
  });

  // ── 6. По способам оплаты ──────────────────────────────────────────────
  group('6. По способам оплаты', () {
    test('итогом: части полосы = «Итого» поступлений, порядок постоянный', () {
      final t = _tableOf(kReportMethods);
      final v = _visualOf(kReportMethods);
      final spec = _spec<SegmentsSpec>(v, 'methods-bar');
      expect(spec.segments.map((s) => s.key).toList(), <String>[
        'cash',
        'card',
        'transfer',
      ]);
      expect(
        spec.segments.fold<num>(0, (a, s) => a + s.value!),
        t.totals['received'],
      );
      expect(v.hero!.value, t.totals['received']);
      expect(v.usedSummary, contains('Платежей за период'));
    });

    // Без отбора вида — расходящиеся полосы (см. «проводка набора
    // графиков»); с отбором одного вида сторона одна — рейтинг способов.
    test('по видам с отбором «Оплаты» — рейтинг способов = «Итого»', () {
      final f = const <String, String?>{'view': 'type', 'type': 'sale'};
      final t = _tableOf(kReportMethods, filters: f);
      final v = _visualOf(kReportMethods, filters: f);
      final spec = _spec<RankedSpec>(v, 'methods-type');
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['received'],
      });
      expect(spec.items.first.label, 'Наличные');
    });

    test('по дням: суммы = «Итого», доли дня — 100 %', () {
      final f = const <String, String?>{'view': 'day'};
      final t = _tableOf(kReportMethods, filters: f);
      final v = _visualOf(kReportMethods, filters: f);
      final sums = _variant(v, 'methods-day').spec as TimeColumnsSpec;
      expectChartMatchesTotals(sums, t.totals, <String, List<String>>{
        'received': <String>[for (final s in sums.above) s.key],
      });
      final shares = _variant(v, 'methods-day', 1).spec as TimeColumnsSpec;
      for (final s in shares.slots) {
        final total = s.above.fold<num>(0, (a, x) => a + (x ?? 0));
        // Доли — вниз до сотых: в сумме не больше 100 % и не меньше 99,9 %.
        expect(total == 0 || (total <= 100 && total > 99.9), isTrue);
      }
    });

    test('отбор «Возвраты» — главная цифра и полоса по возвратам', () {
      final f = const <String, String?>{'type': 'refund'};
      final t = _tableOf(kReportMethods, filters: f);
      final v = _visualOf(kReportMethods, filters: f);
      expect(v.hero!.label, 'Возвращено');
      expect(v.hero!.value, t.totals['refunds']);
      final spec = _spec<SegmentsSpec>(v, 'methods-bar');
      expect(
        spec.segments.fold<num>(0, (a, s) => a + (s.value ?? 0)),
        t.totals['refunds'],
      );
    });

    test('«Платежи» не загрузились — сообщение вместо полосы', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecPayments}),
      );
      final v = _visualOf(kReportMethods, ctx: ctx);
      expect(v.hero!.value, isNull);
      expect(
        v.charts.single.variants.single.problem?.kind,
        ReportProblemKind.failed,
      );
    });
  });

  // ── 7. Возвраты ────────────────────────────────────────────────────────
  group('7. Возвраты', () {
    test('по видам, по дням, по сотрудникам — суммы = «Итого»', () {
      final t = _tableOf(kReportRefunds);
      final v = _visualOf(kReportRefunds);
      final chart = v.charts.single;
      expect(chart.variants.map((x) => x.label).toList(), <String>[
        'По видам',
        'По дням',
        'Кто оформил',
      ]);
      final kinds = chart.variants[0].spec as SegmentsSpec;
      expect(
        kinds.segments.fold<num>(0, (a, s) => a + s.value!),
        t.totals['amount'],
      );
      expect(kinds.segments.map((s) => s.label).toList(), <String>[
        'Полный',
        'Частичный',
      ]);
      expectChartMatchesTotals(
        chart.variants[1].spec,
        t.totals,
        const <String, List<String>>{
          'amount': <String>['amount'],
        },
      );
      expectChartMatchesTotals(
        chart.variants[2].spec,
        t.totals,
        const <String, List<String>>{
          'amount': <String>['amount'],
        },
      );
      expect(v.hero!.value, 1100);
      expect(v.stats.first.value, 2);
    });

    test('раздел не загрузился — «не загрузились», а не «возвратов нет»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecRefunds}),
      );
      final v = _visualOf(kReportRefunds, ctx: ctx);
      expect(v.hero!.value, isNull);
      final p = v.charts.single.variants.single.problem!;
      expect(p.kind, ReportProblemKind.failed);
      expect(p.message, contains('НЕ ноль'));
    });
  });

  // ── 8. Дебиторская задолженность ───────────────────────────────────────
  group('8. Дебиторская задолженность', () {
    test('возраст долга: корзины = «Итого», приём без цены — «—»', () {
      final t = _tableOf(kReportReceivables);
      final v = _visualOf(kReportReceivables);
      final spec = _spec<BucketColumnsSpec>(v, 'receivables-age');
      expectChartMatchesTotals(spec, t.totals, <String, List<String>>{
        'due': <String>[for (final s in spec.above) s.key],
      });
      expect(t.totals.isPartial('due'), isTrue);
      expect(spec.sumOf('unpriced').unknown, 1);
      expect(spec.slots.map((s) => s.key).toList(), <String>[
        'a30',
        'a60',
        'a90',
        'a90+',
      ]);
      expect(v.hero!.partial, isTrue);
      expect(v.hero!.sub, contains('нет цены'));
    });

    test(
      'должники по пациенту = «Итого», «оплачено, не отмечено» — не долг',
      () {
        final t = _tableOf(kReportReceivables);
        final v = _visualOf(kReportReceivables);
        final spec = _spec<RankedSpec>(v, 'receivables-debtors');
        expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
          'due': <String>['due'],
        });
        expect(spec.items.map((e) => e.label), isNot(contains('Пациент L')));
        expect(spec.items.first.label, 'Пациент A');
        final unmarked = v.stats.firstWhere(
          (f) => f.label == 'Оплачено, не отмечено',
        );
        expect(unmarked.value, 1);
      },
    );

    test('задолженность не загрузилась — сообщение и «не посчитано»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          failed: <String>{kSecReceivables},
        ),
      );
      final v = _visualOf(kReportReceivables, ctx: ctx);
      expect(v.hero!.value, isNull);
      expect(
        v.charts.single.variants.single.problem?.kind,
        ReportProblemKind.failed,
      );
    });
  });

  // ── Отбор и неполнота: «нет» — только когда искали везде ───────────────
  //
  // Таблица под графиком при пустом отборе пишет «С выбранным отбором строк
  // нет», а построители писали «За период смен нет» / «долгов на дату нет»
  // — то есть утверждали отсутствие того, что просто отсечено фильтром.
  // Счётчики по усечённому разделу показывались точными числами.
  group('отбор и неполнота', () {
    test('отбор «Вне смены» — не «за период смен нет»', () {
      final f = const <String, String?>{'status': 'none'};
      final v = _visualOf(kReportShifts, filters: f);
      final strip = v.charts.firstWhere((c) => c.id == 'shifts-strip');
      final problem = strip.variants.single.problem;
      expect(problem, isNotNull);
      expect(problem!.title, isNot(contains('За период смен нет')));
      // Строки «вне смены» есть — сказано, что смен среди них нет.
      expect(problem.title, contains('Среди показанных строк'));
    });

    test('отбор «Открытые» — не «закрытых смен нет»', () {
      final v = _visualOf(
        kReportShifts,
        filters: const <String, String?>{'status': 'open'},
      );
      expect(v.hero!.sub, 'в отборе закрытых смен нет');
    });

    test('отбор вида и способа без строк — не «возвратов нет»', () {
      final v = _visualOf(
        kReportRefunds,
        filters: const <String, String?>{'kind': 'full', 'method': 'card'},
      );
      final problem = v.charts.single.variants.single.problem!;
      expect(problem.kind, ReportProblemKind.empty);
      expect(problem.title, isNot(contains('За период возвратов нет')));
      expect(problem.title, contains('отбор'));
    });

    test(
      'задолженность под отбором — не «долгов нет», не «никто не должен»',
      () {
        final unmarked = _visualOf(
          kReportReceivables,
          filters: const <String, String?>{'kind': 'paidUnmarked'},
        );
        expect(unmarked.hero!.sub, isNot(contains('долгов на дату нет')));
        final young = _visualOf(
          kReportReceivables,
          filters: const <String, String?>{'age': 'a30'},
        );
        final people = young.stats.firstWhere(
          (f) => f.label == 'Пациентов-должников',
        );
        expect(people.sub, isNot(contains('никто не должен')));
      },
    );

    test('смены прочитаны не все — счётчики «не менее»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(truncated: <String>{kSecShifts}),
      );
      final v = _visualOf(kReportShifts, ctx: ctx);
      expect(v.hero!.partial, isTrue);
      expect(
        v.stats.firstWhere((f) => f.label == 'Смен за период').partial,
        isTrue,
      );
      final book = _visualOf(kReportCashbook, ctx: ctx);
      expect(
        book.stats.firstWhere((f) => f.label == 'Смен с расхождением').partial,
        isTrue,
      );
    });

    test('платежи прочитаны не все — «Безналичными» тоже «не менее»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      final v = _visualOf(kReportMethods, ctx: ctx);
      expect(v.hero!.partial, isTrue);
      expect(
        v.stats.firstWhere((f) => f.label == 'Безналичными').partial,
        isTrue,
      );
    });
  });

  // ── Поиск и отбор: суммы графика = «Итого» показанной таблицы ──────────
  group('поиск и отбор: график = «Итого»', () {
    ReportTable shown(
      ReportDefinition def,
      Map<String, String?> f,
      String query, [
      ReportContext? ctx,
    ]) {
      final c = ctx ?? _ctx();
      return buildReportTable(
        def.build(c, effectiveFilterValues(def.filtersOf(c), f)),
        ReportViewState(query: query, filters: f),
      );
    }

    test('расходы: способ «Карта» и поиск по статье', () {
      for (final (f, q) in <(Map<String, String?>, String)>[
        (const <String, String?>{'method': kPayCard}, ''),
        (const <String, String?>{'view': 'day', 'method': kPayCash}, ''),
        (const <String, String?>{'view': 'list'}, 'Хозтовары'),
        (const <String, String?>{'view': 'day'}, '07.12'),
      ]) {
        final v = _visualOf(kReportExpenses, filters: f, query: q);
        final t = shown(kReportExpenses, f, q);
        expect(v.hero!.value, t.totals['amount'], reason: '$f «$q»');
        for (final spec in specsOf(v)) {
          expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
            'amount': <String>['amount'],
          }, reason: '$f «$q»');
        }
      }
    });

    test('движение по дням со способом «Наличные»: сальдо-точки = «Итого»', () {
      final f = const <String, String?>{'view': 'day', 'method': kPayCash};
      final v = _visualOf(kReportCashflow, filters: f);
      final t = shown(kReportCashflow, f, '');
      expectChartMatchesTotals(
        _spec<TimeColumnsSpec>(v, 'cashflow-day'),
        t.totals,
        const <String, List<String>>{
          'received': <String>['received'],
          'expenses': <String>['expenses'],
          'saldo': <String>['saldo'],
        },
      );
      expect(v.hero!.value, t.totals['saldo']);
      expect(v.hero!.label, 'Сальдо: Наличные');
    });

    test('способы по дням: кассир и поиск', () {
      for (final (f, q) in <(Map<String, String?>, String)>[
        (const <String, String?>{'view': 'day', 'staff': 'k2'}, ''),
        (const <String, String?>{'view': 'day'}, 'Карта'),
        (const <String, String?>{'view': 'day', 'type': 'refund'}, ''),
      ]) {
        final v = _visualOf(kReportMethods, filters: f, query: q);
        final t = shown(kReportMethods, f, q);
        final sums = _variant(v, 'methods-day').spec as TimeColumnsSpec;
        final col = f['type'] == 'refund' ? 'refunds' : 'received';
        expectChartMatchesTotals(sums, t.totals, <String, List<String>>{
          col: <String>[for (final s in sums.above) s.key],
        }, reason: '$f «$q»');
      }
    });

    test('возвраты по способу и поиску; должники по поиску', () {
      final f = const <String, String?>{'method': kPayCard};
      final v = _visualOf(kReportRefunds, filters: f);
      expect(v.hero!.value, shown(kReportRefunds, f, '').totals['amount']);
      final rq = _visualOf(kReportReceivables, query: 'Пациент');
      final rt = shown(
        kReportReceivables,
        const <String, String?>{},
        'Пациент',
      );
      for (final spec in specsOf(rq)) {
        final keys = spec is BucketColumnsSpec
            ? <String>[for (final s in spec.above) s.key]
            : <String>['due'];
        expectChartMatchesTotals(spec, rt.totals, <String, List<String>>{
          'due': keys,
        });
      }
    });

    test('неполные платежи: доли способов по дням не выдуманы', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      final f = const <String, String?>{'view': 'day'};
      final v = _visualOf(kReportMethods, ctx: ctx, filters: f);
      final t = shown(kReportMethods, f, '', ctx);
      final sums = _variant(v, 'methods-day').spec as TimeColumnsSpec;
      expectChartMatchesTotals(sums, t.totals, <String, List<String>>{
        'received': <String>[for (final s in sums.above) s.key],
      });
      // День без строк при неполном разделе — не ноль, а «—».
      final empty = sums.slots.firstWhere((s) => s.rowId == null);
      expect(empty.above.every((x) => x == null), isTrue);
    });
  });

  // ── Проводка набора графиков: перемещения, подписи корзин, расходящиеся ──
  //
  // Набор `core/charts` научился штриховке перемещений, второй строке под
  // столбцом и расходящимся полосам, но отчёты ими не пользовались: изъятия
  // на графике «По дням» оставались сплошным серым «Прочие», под корзиной
  // долга не было числа пациентов, а «По видам» отчёта 6 рисовал возвраты
  // числом под полосой.
  group('проводка набора графиков', () {
    test('3 и 4 «По дням»: изъятия и внесения — перемещение, суммы те же', () {
      for (final (def, id) in <(ReportDefinition, String)>[
        (kReportCashflow, 'cashflow-day'),
        (kReportCashbook, 'cashbook-day'),
      ]) {
        const f = <String, String?>{'view': 'day'};
        final t = _tableOf(def, filters: f);
        final spec = _spec<TimeColumnsSpec>(_visualOf(def, filters: f), id);
        final dep = spec.above.firstWhere((s) => s.key == 'deposits');
        final wd = spec.below.firstWhere((s) => s.key == 'withdrawals');
        expect(dep.move, isTrue, reason: id);
        expect(wd.move, isTrue, reason: id);
        // Подпись — как пункт «моста» того же отчёта.
        expect(dep.label, 'Перемещения (изъятия, внесения)', reason: id);
        expect(wd.label, dep.label, reason: id);
        for (final s in <ReportSeries>[...spec.above, ...spec.below]) {
          if (s.key == 'deposits' || s.key == 'withdrawals') continue;
          expect(s.move, isFalse, reason: '$id: ${s.key} — не перемещение');
        }
        expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
          'withdrawals': <String>['withdrawals'],
          'deposits': <String>['deposits'],
        }, reason: id);
      }
    });

    test('поиск оставил день с одним изъятием — подпись без «внесений»', () {
      const f = <String, String?>{'view': 'day'};
      final input = visualInputFor(
        kReportCashflow,
        _ctx(),
        filters: f,
        query: '03.12',
      );
      expect(input.table.rowCount, 1);
      final v = reportVisualFor('cashflow')!.build(input)!;
      final spec = _spec<TimeColumnsSpec>(v, 'cashflow-day');
      expect(spec.above.where((s) => s.key == 'deposits'), isEmpty);
      final wd = spec.below.firstWhere((s) => s.key == 'withdrawals');
      expect(wd.label, 'Перемещения (изъятия)');
      expectChartMatchesTotals(
        spec,
        input.table.totals,
        const <String, List<String>>{
          'withdrawals': <String>['withdrawals'],
        },
      );
    });

    test('8: под корзиной — число пациентов из строк этой корзины', () {
      final spec = _spec<BucketColumnsSpec>(
        _visualOf(kReportReceivables),
        'receivables-age',
      );
      expect(
        <String, String?>{for (final s in spec.slots) s.key: s.sublabel},
        <String, String?>{
          // A (счёт), J и K (приёмы; у K нет цены — пациент всё равно должен).
          'a30': '3 пациента',
          'a60': '0 пациентов',
          'a90': '1 пациент',
          'a90+': '1 пациент',
        },
      );
      // Отбор «Счета»: подписи — по отобранным строкам, как таблица.
      final inv = _spec<BucketColumnsSpec>(
        _visualOf(
          kReportReceivables,
          filters: const <String, String?>{'kind': 'invoice'},
        ),
        'receivables-age',
      );
      expect(inv.slots.firstWhere((s) => s.key == 'a30').sublabel, '1 пациент');
    });

    test('8: задолженность прочитана не вся — «N+» в подписи', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecReceivables},
        ),
      );
      final spec = _spec<BucketColumnsSpec>(
        _visualOf(kReportReceivables, ctx: ctx),
        'receivables-age',
      );
      final a30 = spec.slots.firstWhere((s) => s.key == 'a30');
      expect(a30.sublabel, '3+ пациента');
      // Пустая корзина при неполных данных — не «0 пациентов»: среди
      // непрочитанного должники могут быть.
      final a60 = spec.slots.firstWhere((s) => s.key == 'a60');
      expect(a60.sublabel, '0+ пациентов');
      // Словами — в пометке карточки.
      final notes = _variant(
        _visualOf(kReportReceivables, ctx: ctx),
        'receivables-age',
      ).notes.map((n) => n.text).join(' ');
      expect(notes, contains('число пациентов не меньше показанных'));
    });

    test('6 по видам: оплаты и долги вправо, возвраты влево = «Итого»', () {
      const f = <String, String?>{'view': 'type'};
      final t = _tableOf(kReportMethods, filters: f);
      final spec = _spec<DivergingSpec>(
        _visualOf(kReportMethods, filters: f),
        'methods-type',
      );
      expect(spec.right.map((s) => s.key).toList(), <String>['sale', 'debt']);
      expect(spec.right.map((s) => s.tone).toList(), <ChartTone>[
        ChartTone.income,
        ChartTone.debtPayments,
      ]);
      expect(spec.left.single.key, 'refunds');
      expect(spec.left.single.tone, ChartTone.refunds);
      // Порядок способов — постоянный, как в кассе, а не по сумме.
      expect(spec.rows.map((r) => r.label).toList(), <String>[
        'Наличные',
        'Карта',
        'Перевод',
      ]);
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['sale', 'debt'],
        'refunds': <String>['refunds'],
      });
      final cash = spec.rows.first;
      expect(cash.right, <num?>[3400, 600]);
      expect(cash.left, <num?>[0]);
      final card = spec.rows[1];
      expect(card.right, <num?>[3000, 0]);
      expect(card.left, <num?>[300]);
      // «Чистыми» — текстом из колонки отчёта, не полосой.
      expect(card.figures.single.label, 'чистыми');
      expect(card.figures.single.value, 2700);
      expect(card.figures.single.signed, isTrue);
      // Одной строки таблицы у способа нет (пары «способ × вид»): нажатие
      // не открывает расшифровку одной пары под видом всего способа.
      expect(card.rowId, isNull);
    });

    test('6 по видам: отбор кассира сужает строки, как таблицу', () {
      const f = <String, String?>{'view': 'type', 'staff': 'k2'};
      final t = _tableOf(kReportMethods, filters: f);
      final spec = _spec<DivergingSpec>(
        _visualOf(kReportMethods, filters: f),
        'methods-type',
      );
      expect(spec.rows.map((r) => r.label).toList(), <String>[
        'Наличные',
        'Карта',
      ]);
      expectChartMatchesTotals(spec, t.totals, const <String, List<String>>{
        'received': <String>['sale', 'debt'],
        'refunds': <String>['refunds'],
      });
    });

    test('6 по видам: «Возвраты» не загрузились — слева «—», не ноль', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecRefunds}),
      );
      final spec = _spec<DivergingSpec>(
        _visualOf(
          kReportMethods,
          ctx: ctx,
          filters: const <String, String?>{'view': 'type'},
        ),
        'methods-type',
      );
      for (final r in spec.rows) {
        expect(r.left, <num?>[null], reason: r.label);
        expect(r.figures.single.value, isNull, reason: r.label);
      }
      expect(spec.sumOf('refunds').known, 0);
      expect(spec.sumOf('sale').known, greaterThan(0));
    });

    // Аудит сказал: среднее «не менее» не бывает — по части платежей среднее
    // может сдвинуться в любую сторону; а на «Обзоре» оно уже целым сомом.
    test('средний чек: целым сомом и без «не менее» по неполным данным', () {
      final full = _visualOf(kReportIncome);
      final avg = full.stats.firstWhere((s) => s.label == 'Средний чек');
      expect(avg.whole, isTrue);
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      final part = _visualOf(
        kReportIncome,
        ctx: ctx,
      ).stats.firstWhere((s) => s.label == 'Средний чек');
      expect(part.value, isNotNull);
      expect(part.partial, isFalse);
      // Видимая подпись — коротко (две строки плитки её не обрезают),
      // полный текст оговорки — в подсказке и выгрузке.
      expect(part.sub, contains('по неполным данным'));
      expect(part.hint, contains('может измениться в любую сторону'));
    });

    test('сторнировано по неполным расходам — «не менее», не точное', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecExpenses},
        ),
      );
      final t = _tableOf(kReportExpenses, ctx: ctx);
      expect(t.totals.isPartial('voided'), isTrue);
      final v = _visualOf(kReportExpenses, ctx: ctx);
      final tile = v.stats.firstWhere((s) => s.label == 'Сторнировано');
      expect(tile.partial, isTrue);
      final note = v.charts.single.variants.first.notes.firstWhere(
        (n) => n.text.startsWith('Сторнировано'),
      );
      expect(note.text, contains('не менее'));
    });

    test('доля наличных по неполным платежам — словами, почему «—»', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      final share = _visualOf(
        kReportMethods,
        ctx: ctx,
      ).stats.firstWhere((s) => s.label == 'Доля наличных');
      expect(share.value, isNull);
      expect(share.sub, contains('не посчитано: платежи прочитаны не все'));
    });
  });

  // ── Рисуется без ошибок ────────────────────────────────────────────────
  group('карточки рисуются (широко и на телефоне, светлая и тёмная)', () {
    final cases = <(ReportDefinition, Map<String, String?>)>[
      (kReportExpenses, const <String, String?>{}),
      (kReportExpenses, const <String, String?>{'view': 'day'}),
      (kReportExpenses, const <String, String?>{'view': 'list'}),
      (kReportCashflow, const <String, String?>{}),
      (kReportCashflow, const <String, String?>{'view': 'day'}),
      (kReportCashflow, const <String, String?>{'view': 'methodDay'}),
      (kReportCashbook, const <String, String?>{}),
      (kReportCashbook, const <String, String?>{'view': 'day'}),
      (kReportShifts, const <String, String?>{}),
      (kReportMethods, const <String, String?>{}),
      (kReportMethods, const <String, String?>{'view': 'type'}),
      (kReportMethods, const <String, String?>{'view': 'day'}),
      (kReportRefunds, const <String, String?>{}),
      (kReportReceivables, const <String, String?>{}),
      // Пустые под отбором: сообщение вместо графика, длинные подписи плиток.
      (kReportShifts, const <String, String?>{'status': 'none'}),
      (kReportReceivables, const <String, String?>{'kind': 'paidUnmarked'}),
      (
        kReportRefunds,
        const <String, String?>{'kind': 'full', 'method': 'card'},
      ),
    ];
    for (final (def, f) in cases) {
      testWidgets('${def.id} ${f.values.whereType<String>().join(' ')}', (
        tester,
      ) async {
        final v = _visualOf(def, filters: f);
        for (final (width, dark) in <(double, bool)>[
          (1280, false),
          (390, true),
        ]) {
          tester.view.physicalSize = Size(width, 2400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? KozTheme.dark() : KozTheme.light(),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ReportFiguresView(
                        visual: v,
                        summary: const <ReportFigure>[],
                        compact: width < 760,
                      ),
                      for (final ch in v.charts)
                        for (var i = 0; i < ch.variants.length; i++)
                          ReportChartView(
                            chart: ch,
                            prefs: ReportVisualPrefs(
                              variants: <String, int>{ch.id: i},
                            ),
                            onPrefs: (_) {},
                            onDrill: (_) {},
                            compact: width < 760,
                          ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      });
    }
  });
}
