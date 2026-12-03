import 'package:cadmir/core/charts/charts.dart' show chartPercent;
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_money.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

/// Наглядная часть отчёта «Доходы»: график и плитки берут числа только из
/// таблицы отчёта — суммы столбцов равны «Итого» во всех разрезах и с
/// отбором по кассиру; неизвестное — штриховкой и «не менее», а не нулём;
/// дней после сегодня на графике нет.

// Период 01.12–10.12.2026, «сегодня» — 07.12 15:00: три дня впереди.
final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 10),
);
final DateTime _today = DateTime(2026, 12, 7, 15);
const String _todayIso = '2026-12-07';

String _d(int day, [int month = 12]) =>
    '2026-$month-${day.toString().padLeft(2, '0')}';

Payment _pay(
  String id,
  int day,
  num total, {
  int month = 12,
  String method = kPayCash,
  String by = 'k1',
  String? svc = 'cons',
  String? invoiceId,
  num? refundedAmount,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[
    PaymentItem(
      service: svc == null ? 'Без прайса' : 'Услуга $svc',
      price: total,
      serviceId: svc,
    ),
  ],
  total: total,
  method: method,
  status: kPayPaid,
  day: _d(day, month),
  invoiceId: invoiceId,
  refundedAmount: refundedAmount,
  createdBy: by,
  createdAt: DateTime(2026, month, day, 11),
);

Invoice _inv(
  String id,
  int day,
  num total, {
  String status = kInvoiceOpen,
  String by = 'k1',
}) => Invoice(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[
    PaymentItem(service: 'Пакет', price: total, serviceId: 'pkg'),
  ],
  total: total,
  status: status,
  day: _d(day),
  createdBy: by,
  createdAt: DateTime(2026, 12, day, 10),
  cancelReason: status == kInvoiceCancelled ? 'Ошибка' : null,
);

final List<Payment> _payments = <Payment>[
  _pay('A1', 1, 1500),
  _pay('A2', 1, 2500, method: kPayCard, by: 'k2', svc: 'fib'),
  _pay('A3', 2, 1000, invoiceId: 'I1'),
  _pay(
    'A4',
    3,
    3000,
    method: kPayTransfer,
    by: 'k2',
    svc: 'fib',
    refundedAmount: 1000,
  ),
  // 04.12 — операций нет.
  _pay('A5', 5, 700, svc: 'uzi'),
  _pay('A6', 6, 1200, svc: null),
  _pay('A7', 7, 900, by: 'k2'),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'A4',
    amount: 1000,
    amounts: const MethodAmounts(transfer: 1000),
    reason: 'Часть не оказана',
    refundDay: _d(5),
    createdBy: 'k2',
    createdAt: DateTime(2026, 12, 5, 14),
  ),
];

final List<Invoice> _invoices = <Invoice>[
  _inv('I1', 1, 5000),
  _inv('I2', 6, 2000, by: 'k2'),
  _inv('I3', 3, 700, status: kInvoiceCancelled),
];

ReportContext _ctx({
  LedgerCompleteness completeness = const LedgerCompleteness(),
  DateRange? range,
  List<Payment>? payments,
  List<PaymentRefund>? refunds,
  List<Invoice>? invoices,
}) {
  final input = LedgerInput(
    range: range ?? _range,
    today: _today,
    payments: payments ?? _payments,
    refunds: refunds ?? _refunds,
    invoices: invoices ?? _invoices,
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
    periodLabel: 'период',
    today: _today,
    clinicLabel: 'Цадмир',
  );
}

/// Прошлый период той же длины, что прошедшие дни текущего: 24.11–30.11.
ReportContext _prevCtx() => _ctx(
  range: DateRange(DateTime(2026, 11, 24), DateTime(2026, 11, 30)),
  payments: <Payment>[
    _pay('B1', 24, 1000, month: 11),
    _pay('B2', 26, 2000, month: 11, by: 'k2'),
    _pay('B3', 30, 500, month: 11),
  ],
  refunds: const <PaymentRefund>[],
  invoices: const <Invoice>[],
);

ReportVisual _visual(ReportVisualInput input) => incomeVisual(input)!;

const Map<String, List<String>> _receivedCols = <String, List<String>>{
  'received': <String>['direct', 'debt'],
  'debt': <String>['debt'],
  'refunds': <String>['refunds'],
};
const Map<String, List<String>> _accruedCols = <String, List<String>>{
  'accrued': <String>['sales', 'invoiced'],
  'invoiced': <String>['invoiced'],
};

TimeColumnsSpec _time(ReportVisual v, String label) =>
    variantOf(v, 'income-time', label).spec as TimeColumnsSpec;

void main() {
  test('реестр: «Доходы» — в денежных построителях и с прошлым периодом', () {
    final e = reportVisualFor('income');
    expect(e, isNotNull);
    expect(e!.usesPrevious, isTrue);
    // Отчёта нет в реестре — наглядной части нет (у «Аудита» она теперь
    // есть: report_visuals_slices.dart).
    expect(reportVisualFor('no-such-report'), isNull);
    expect(kMoneyVisuals.keys, contains('income'));
  });

  group('суммы графика = «Итого» таблицы', () {
    for (final view in <String>['day', 'week', 'month']) {
      test('разрез $view', () {
        final input = visualInputFor(
          kReportIncome,
          _ctx(),
          filters: <String, String?>{'view': view},
        );
        final v = _visual(input);
        final totals = input.table.totals;
        expect(totals['received'], 10800);
        expectChartMatchesTotals(
          _time(v, 'Поступило'),
          totals,
          _receivedCols,
          reason: view,
        );
        expectChartMatchesTotals(
          _time(v, 'Начислено'),
          totals,
          _accruedCols,
          reason: view,
        );
        expectNoFutureSlots(_time(v, 'Поступило'), _todayIso);
        // Плитки — из итогов той же таблицы.
        expect(v.hero!.label, 'Чистые поступления');
        expect(v.hero!.value, totals['net']);
        expect(v.hero!.partial, isFalse);
        final received = v.stats.firstWhere((s) => s.label == 'Поступило');
        expect(received.value, totals['received']);
      });
    }

    test('отбор «Кассир» — график и плитки следуют за ним', () {
      final all = visualInputFor(kReportIncome, _ctx());
      final k2 = visualInputFor(
        kReportIncome,
        _ctx(),
        filters: <String, String?>{'staff': 'k2'},
      );
      expect(k2.filters['staff'], 'k2');
      expect(
        k2.table.totals['received'],
        lessThan(all.table.totals['received']!),
      );
      final v = _visual(k2);
      expectChartMatchesTotals(
        _time(v, 'Поступило'),
        k2.table.totals,
        _receivedCols,
        reason: 'кассир k2',
      );
      expectChartMatchesTotals(
        _time(v, 'Начислено'),
        k2.table.totals,
        _accruedCols,
        reason: 'кассир k2',
      );
      expect(v.hero!.value, k2.table.totals['net']);
      // Средний чек — показатель всей клиники: отбор его не меняет, и
      // плитка это говорит.
      final avg = v.stats.firstWhere((s) => s.label == 'Средний чек');
      expect(avg.scope, contains('вся клиника'));
      expect(v.usedSummary, contains('Средний чек'));
    });

    test('поиск: на графике только найденные строки, сумма = «Итого»', () {
      final input = visualInputFor(kReportIncome, _ctx(), query: '05.12');
      expect(input.table.rowCount, 1);
      final v = _visual(input);
      final spec = _time(v, 'Поступило');
      expect(spec.slots.map((s) => s.key), <String>['2026-12-05']);
      expectChartMatchesTotals(spec, input.table.totals, _receivedCols);
      expect(
        variantOf(v, 'income-time', 'Поступило').notes.map((n) => n.text),
        contains(contains('только найденные строки')),
      );
    });

    test('по услугам: рейтинг + остатки = «Итого», группы ABC', () {
      final input = visualInputFor(
        kReportIncome,
        _ctx(),
        filters: <String, String?>{'view': 'service'},
      );
      final v = _visual(input);
      final ranked =
          variantOf(v, 'income-services', 'По сумме').spec as RankedSpec;
      expectChartMatchesTotals(
        ranked,
        input.table.totals,
        <String, List<String>>{
          'accrued': <String>['accrued'],
        },
      );
      final qty =
          variantOf(v, 'income-services', 'По количеству').spec as RankedSpec;
      expectChartMatchesTotals(qty, input.table.totals, <String, List<String>>{
        'qty': <String>['qty'],
      });
      // По убыванию; «не разложено по прайсу» — строкой под рейтингом.
      final values = ranked.items.map((e) => e.value!).toList();
      expect(
        values,
        orderedEquals(List<num>.of(values)..sort((a, b) => b.compareTo(a))),
      );
      expect(ranked.items.any((e) => e.rowId == kUnlinkedKey), isFalse);
      expect(ranked.residual.map((r) => r.rowId), contains(kUnlinkedKey));
      expect(ranked.dividers, isNotEmpty);
      expect(ranked.dividers.first.$1, 0);
      expect(ranked.dividers.first.$2, startsWith('A'));
    });
  });

  // Доли считались от суммы одних строк рейтинга, без «не разложено по
  // прайсу»: при 9 000 «не разложено» из 13 700 услуга на 2 500 выходила
  // «53 % начисленного» вместо 18 %, а главная цифра уверяла, что группа A
  // «даёт 80 % начисленного», когда она давала меньше трети. Доли на
  // графике расходились с колонкой «Доля начисленного» отчёта «По услугам».
  group('по услугам: доли — от «Итого» вместе с «не разложено»', () {
    ReportVisualInput input() => visualInputFor(
      kReportIncome,
      _ctx(),
      filters: <String, String?>{'view': 'service'},
    );

    test('группа A и главная цифра — доля от всего начисленного', () {
      final i = input();
      final v = _visual(i);
      final ranked =
          variantOf(v, 'income-services', 'По сумме').spec as RankedSpec;
      final total = i.table.totals['accrued']!;
      final unlinked = ranked.residual
          .firstWhere((r) => r.rowId == kUnlinkedKey)
          .value!;
      expect(unlinked, greaterThan(0));
      final aSum = i.table.rows
          .where((r) => (r['abc'] as ReportText?)?.key == 'A')
          .fold<num>(0, (s, r) => s + (r['accrued']! as num));
      final pct = reportNumber(
        double.parse((aSum / total * 100).toStringAsFixed(0)),
      );
      expect(ranked.dividers.first.$2, contains('$pct % начисленного'));
      expect(v.hero!.sub, contains('$pct % начисленного'));
      // «Не разложено по прайсу» под рейтингом — со своей долей от того
      // же итога.
      final restPct = reportNumber(
        double.parse((unlinked / total * 100).toStringAsFixed(0)),
      );
      expect(
        ranked.residual.firstWhere((r) => r.rowId == kUnlinkedKey).note,
        contains('$restPct % начисленного'),
      );
    });

    testWidgets('доля строки на графике — от «Итого» таблицы', (tester) async {
      final i = input();
      final v = _visual(i);
      final chart = v.charts.firstWhere((c) => c.id == 'income-services');
      final ranked = chart.variants.first.spec as RankedSpec;
      final total = i.table.totals['accrued']!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReportChartView(
                chart: chart,
                prefs: const ReportVisualPrefs(),
                onPrefs: (_) {},
                onDrill: (_) {},
              ),
            ),
          ),
        ),
      );
      final first = ranked.items.first.value!;
      expect(
        find.textContaining('· ${chartPercent(first / total * 100)}'),
        findsOneWidget,
      );
    });
  });

  group('календарь', () {
    test(
      'непрерывный до сегодня: пустой день — ноль, сегодня — «ещё идёт»',
      () {
        final v = _visual(visualInputFor(kReportIncome, _ctx()));
        final spec = _time(v, 'Поступило');
        expect(spec.slots.map((s) => s.key), <String>[
          for (var d = 1; d <= 7; d++) _d(d),
        ]);
        final empty = spec.slots.firstWhere((s) => s.key == _d(4));
        // Данные полные — день без операций действительно нулевой.
        expect(empty.rowId, isNull);
        expect(empty.above, <num?>[0, 0]);
        expect(empty.below, <num?>[0]);
        expect(spec.slots.where((s) => s.running).map((s) => s.key), <String>[
          _todayIso,
        ]);
        // Неделя, в которой сегодня, тоже «идёт».
        final week = _time(
          _visual(
            visualInputFor(
              kReportIncome,
              _ctx(),
              filters: <String, String?>{'view': 'week'},
            ),
          ),
          'Поступило',
        );
        expect(week.slots.last.running, isTrue);
        expectNoFutureSlots(week, _todayIso);
      },
    );

    test('прошлый период: линия из ПРОШЛОЙ таблицы по номеру дня', () {
      final input = visualInputFor(kReportIncome, _ctx(), previous: _prevCtx());
      final v = _visual(input);
      final spec = _time(v, 'Поступило');
      expect(spec.previousLabel, isNotNull);
      expect(spec.hasPrevious, isTrue);
      // 24.11 → 01.12, 26.11 → 03.12, 30.11 → 07.12; пустые дни полного
      // прошлого периода — нули.
      expect(spec.slots.map((s) => s.previous), <num?>[
        1000,
        0,
        2000,
        0,
        0,
        0,
        500,
      ]);
      final prevNet = input.previous!.table.totals['net']!;
      expect(v.hero!.delta, isNotNull);
      expect(v.hero!.delta!.diff, input.table.totals['net']! - prevNet);
      // Рост возвратов — плохо.
      final refunds = v.stats.firstWhere((s) => s.label == 'Возвраты');
      expect(refunds.delta!.good, isFalse);
      // Не по дням — линии нет (недели периодов не совпадают).
      final week = _visual(
        visualInputFor(
          kReportIncome,
          _ctx(),
          filters: <String, String?>{'view': 'week'},
          previous: _prevCtx(),
        ),
      );
      expect(_time(week, 'Поступило').hasPrevious, isFalse);
    });

    // Дни сопоставляются по номеру. О более ДЛИННОМ прошлом периоде пометка
    // была, а о более КОРОТКОМ — нет: линия сравнения просто обрывалась
    // посреди графика, и обрыв читался как «в прошлом периоде дальше был
    // ноль».
    test('прошлый период короче — сказано, что линия кончается раньше', () {
      final short = _ctx(
        range: DateRange(DateTime(2026, 11, 28), DateTime(2026, 11, 30)),
        payments: <Payment>[_pay('B1', 28, 1000, month: 11)],
        refunds: const <PaymentRefund>[],
        invoices: const <Invoice>[],
      );
      final v = _visual(visualInputFor(kReportIncome, _ctx(), previous: short));
      final spec = _time(v, 'Поступило');
      // Три дня прошлого — на первых трёх столбцах, дальше линии нет.
      expect(spec.slots.map((s) => s.previous), <num?>[
        1000,
        0,
        0,
        null,
        null,
        null,
        null,
      ]);
      final notes = variantOf(
        v,
        'income-time',
        'Поступило',
      ).notes.map((n) => n.text);
      expect(
        notes,
        contains(
          'Прошлый период короче (дней: 3 против 7) — линия сравнения '
          'заканчивается раньше.',
        ),
      );
      expect(notes, isNot(contains(contains('Прошлый период длиннее'))));
      // Равные периоды — ни той, ни другой пометки.
      final same = _visual(
        visualInputFor(kReportIncome, _ctx(), previous: _prevCtx()),
      );
      expect(
        variantOf(same, 'income-time', 'Поступило').notes.map((n) => n.text),
        isNot(contains(contains('Прошлый период короче'))),
      );
    });

    // Макет: в легенде «Прошлые 30 дней», а не безликое «Прошлый период»; в
    // подсказке — то же название.
    test('линия прошлого периода подписана его названием', () {
      final v = _visual(
        visualInputFor(
          kReportIncome,
          _ctx(),
          previous: _prevCtx(),
          previousLabel: 'предыдущие 7 дней (24.11.2026 – 30.11.2026)',
        ),
      );
      final spec = _time(v, 'Поступило');
      expect(spec.previousLabel, 'Предыдущие 7 дней');
      expect(_time(v, 'Начислено').previousLabel, 'Предыдущие 7 дней');
      final first = spec.slots.first;
      expect(
        first.tip.map((l) => l.text),
        contains(startsWith('предыдущие 7 дней: ')),
      );
      expect(
        first.tip.map((l) => l.text),
        isNot(contains(startsWith('прошлый период'))),
      );
      // Подпись без дат в скобках — целиком.
      expect(
        previousPeriodName(
          ReportComparison(
            data: const ReportData(
              columns: <ReportColumn>[],
              rows: <ReportRow>[],
            ),
            table: buildReportTable(
              const ReportData(columns: <ReportColumn>[], rows: <ReportRow>[]),
              const ReportViewState(),
            ),
            range: _range,
            completeness: const LedgerCompleteness(),
            label: 'вчера',
            versus: 'к прошлому',
          ),
        ),
        'вчера',
      );
    });

    test('сегодняшний день подписан «сегодня», строка позже — датой', () {
      final v = _visual(
        visualInputFor(
          kReportIncome,
          _ctx(payments: <Payment>[..._payments, _pay('F1', 9, 400)]),
        ),
      );
      final spec = _time(v, 'Поступило');
      final today = spec.slots.firstWhere((s) => s.key == _todayIso);
      expect(today.axisLabel, 'сегодня');
      expect(today.title, 'пн, 07.12.2026');
      expect(spec.slots.first.axisLabel, '01.12');
      // Строка позже сегодня — на графике (иначе сумма разошлась бы с
      // «Итого»), но подписана своей датой, а не «сегодня».
      final future = spec.slots.firstWhere((s) => s.key == _d(9));
      expect(future.axisLabel, '09.12');
      expect(future.running, isFalse);
      expect(spec.slots.where((s) => s.axisLabel == 'сегодня'), hasLength(1));
      // Недели и месяцы — без «сегодня».
      for (final view in <String>['week', 'month']) {
        final t = _time(
          _visual(
            visualInputFor(
              kReportIncome,
              _ctx(),
              filters: <String, String?>{'view': view},
            ),
          ),
          'Поступило',
        );
        expect(t.slots.map((s) => s.axisLabel), isNot(contains('сегодня')));
      }
    });

    // Макет телефона: «Чистые поступления · 30 дней» — на узком экране нет
    // строки периода рядом с цифрой. Подпись периода — отдельным полем:
    // на широком экране период уже написан в строке фильтра, и подпись
    // главной цифры там прежняя.
    test('главная цифра несёт короткое название периода', () {
      final v = _visual(visualInputFor(kReportIncome, _ctx()));
      expect(v.hero!.label, 'Чистые поступления');
      expect(v.hero!.period, '10 дней');
      final services = _visual(
        visualInputFor(
          kReportIncome,
          _ctx(),
          filters: const <String, String?>{'view': 'service'},
        ),
      );
      expect(services.hero!.period, '10 дней');
      expect(
        reportPeriodShort(
          DateRange(DateTime(2026, 11, 4), DateTime(2026, 12, 3)),
        ),
        '30 дней',
      );
      expect(
        reportPeriodShort(
          DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
        ),
        'декабрь 2026',
      );
      expect(
        reportPeriodShort(
          DateRange(DateTime(2026, 1, 1), DateTime(2026, 12, 31)),
        ),
        '2026 год',
      );
      expect(
        reportPeriodShort(DateRange.day(DateTime(2026, 12, 3))),
        '03.12.2026',
      );
      expect(
        reportPeriodShort(
          DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 2)),
        ),
        '2 дня',
      );
      expect(
        reportPeriodShort(
          DateRange(DateTime(2026, 1, 1), DateTime(2026, 1, 21)),
        ),
        '21 день',
      );
    });

    test('прошлый период не загрузился — сказано словами', () {
      final v = _visual(
        visualInputFor(
          kReportIncome,
          _ctx(),
          previousState: ReportPreviousState.failed,
        ),
      );
      expect(_time(v, 'Поступило').hasPrevious, isFalse);
      expect(
        variantOf(v, 'income-time', 'Поступило').notes.map((n) => n.text),
        contains(contains('Прошлый период не загрузился')),
      );
      expect(v.hero!.delta, isNull);
    });
  });

  group('неполные данные — не ноль', () {
    test('платежи прочитаны не все: пустой день — «—», итог «не менее»', () {
      final input = visualInputFor(
        kReportIncome,
        _ctx(
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
      );
      final v = _visual(input);
      final spec = _time(v, 'Поступило');
      final empty = spec.slots.firstWhere((s) => s.key == _d(4));
      expect(empty.above, <num?>[null, null]);
      // Возвраты загружены полностью — у них этот день нулевой.
      expect(empty.below, <num?>[0]);
      expect(spec.sumOf('direct').partial, isTrue);
      expect(v.hero!.partial, isTrue);
      expect(v.stats.firstWhere((s) => s.label == 'Поступило').partial, isTrue);
      expect(
        variantOf(v, 'income-time', 'Поступило').notes.map((n) => n.text),
        contains(contains('прочитаны не все документы')),
      );
      expectChartMatchesTotals(spec, input.table.totals, _receivedCols);
    });

    test('возвраты не загрузились: под нулём «—», плитки «не посчитано»', () {
      final input = visualInputFor(
        kReportIncome,
        _ctx(
          completeness: const LedgerCompleteness(failed: <String>{kSecRefunds}),
        ),
      );
      final v = _visual(input);
      final spec = _time(v, 'Поступило');
      expect(spec.slots.every((s) => s.below.single == null), isTrue);
      // Поступления известны — их столбцы есть.
      expect(spec.sumOf('direct').known, greaterThan(0));
      expect(v.hero!.value, isNull);
      expect(v.stats.firstWhere((s) => s.label == 'Возвраты').value, isNull);
      expect(
        v.stats.firstWhere((s) => s.label == 'Поступило').value,
        input.table.totals['received'],
      );
      final notes = variantOf(v, 'income-time', 'Поступило').notes;
      expect(
        notes.where((n) => n.kind == ReportNoteKind.failed).map((n) => n.text),
        contains(contains('«Возвраты» не загрузились')),
      );
      expect(variantOf(v, 'income-time', 'Поступило').problem, isNull);
      expectChartMatchesTotals(spec, input.table.totals, _receivedCols);
    });

    test('платежи не загрузились: вместо графика — сообщение, не нули', () {
      final input = visualInputFor(
        kReportIncome,
        _ctx(
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
      );
      final v = _visual(input);
      final variant = variantOf(v, 'income-time', 'Поступило');
      expect(variant.problem, isNotNull);
      expect(variant.problem!.kind, ReportProblemKind.failed);
      expect(variant.problem!.message, contains('«Платежи»'));
      final spec = variant.spec as TimeColumnsSpec;
      expect(spec.sumOf('direct').known, 0);
      expect(v.hero!.value, isNull);
      expect(v.stats.firstWhere((s) => s.label == 'Поступило').value, isNull);
      // Сумма графика «неизвестна», как и итог.
      expectChartMatchesTotals(spec, input.table.totals, _receivedCols);
    });

    test('погашенная строка в график и плитки не входит', () {
      final ctx = _ctx();
      const cols = <ReportColumn>[
        ReportColumn('period', 'День', type: ReportValueType.date),
        ReportColumn('accrued', 'Начислено', summable: true),
        ReportColumn('invoiced', 'Счета', summable: true),
        ReportColumn('received', 'Поступило', summable: true),
        ReportColumn('debt', 'Долги', summable: true),
        ReportColumn('refunds', 'Возвраты', summable: true),
        ReportColumn('net', 'Чистые', summable: true),
        ReportColumn('checks', 'Платежей', summable: true),
      ];
      ReportRow row(String day, num v, {bool voided = false}) => ReportRow(
        id: day,
        voided: voided,
        values: <String, Object?>{
          'period': day,
          'accrued': v,
          'invoiced': 0,
          'received': v,
          'debt': 0,
          'refunds': 0,
          'net': v,
          'checks': 1,
        },
      );
      final data = ReportData(
        columns: cols,
        rows: <ReportRow>[
          row(_d(1), 100),
          row(_d(2), 999, voided: true),
          row(_d(3), 50),
        ],
      );
      final table = buildReportTable(data, const ReportViewState());
      final v = _visual(
        ReportVisualInput(
          data: data,
          table: table,
          ctx: ctx,
          filters: const <String, String?>{'view': 'day'},
        ),
      );
      final spec = _time(v, 'Поступило');
      expect(table.totals['received'], 150);
      expect(spec.sumOf('direct').value, 150);
      final voidedDay = spec.slots.firstWhere((s) => s.key == _d(2));
      expect(voidedDay.rowId, isNull);
      expect(voidedDay.above, <num?>[0, 0]);
      expect(v.hero!.value, 150);
    });
  });
}
