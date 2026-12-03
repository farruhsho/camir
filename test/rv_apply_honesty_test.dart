// Честность отчётов: замечания сверщика «honesty» после переделки графиков.
// Каждая проверка воспроизводит найденное (пробы сверщика) и падала на
// прежнем коде по своей причине: доли от неполной базы, «Итого» без «не
// менее», клетка «Прочие» из известного и неизвестного, «0» при упавшем
// разделе, пациенты по имени, «операций нет» при отборе.
import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/domain/period_report.dart' as old;
import 'package:cadmir/features/reports/presentation/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);
String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

Payment _pay(
  String id,
  int day,
  num total, {
  String clinic = 'c1',
  String method = kPayCash,
  String by = 'k1',
  String doc = 'd1',
  String svc = 'fib',
}) => Payment(
  id: id,
  clinicId: clinic,
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[
    PaymentItem(
      service: 'Услуга $svc',
      price: total,
      serviceId: svc,
      performerId: doc,
      performerName: 'Врач $doc',
    ),
  ],
  total: total,
  method: method,
  status: kPayPaid,
  day: _d(day),
  createdBy: by,
  createdAt: _at(day),
);

final List<Payment> _payments = <Payment>[
  _pay('A1', 1, 1000, by: 'k1', doc: 'd1', svc: 'fib'),
  _pay('A2', 2, 600, method: kPayCard, by: 'k2', doc: 'd2', svc: 'cons'),
  _pay('A3', 2, 4000, clinic: 'c2', by: 'k3', doc: 'd4', svc: 'fib'),
  _pay(
    'A4',
    5,
    2500,
    clinic: 'c2',
    method: kPayCard,
    by: 'k3',
    doc: 'd4',
    svc: 'cons',
  ),
  _pay('A5', 6, 800, clinic: 'c3', by: 'k3', doc: 'd5', svc: 'uzi'),
  _pay('A6', 3, 300, method: kPayTransfer, by: 'k1', doc: 'd1', svc: 'uzi'),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'A2',
    amount: 600,
    amounts: const MethodAmounts(card: 600),
    reason: 'Отказ',
    refundDay: _d(4),
    createdBy: 'k2',
    createdAt: _at(4, 14),
  ),
];

final List<CashExpense> _expenses = <CashExpense>[
  CashExpense(
    id: 'E1',
    clinicId: 'c1',
    amount: 200,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(1),
    createdBy: 'k2',
    createdAt: _at(1, 15),
  ),
  CashExpense(
    id: 'E2',
    clinicId: 'c2',
    amount: 1000,
    category: 'Аренда',
    method: kPayCash,
    day: _d(4),
    createdBy: 'k3',
    createdAt: _at(4, 15),
  ),
];

ReportContext _ctx(
  LedgerCompleteness c, {
  bool multi = true,
  List<Payment>? payments,
  List<PaymentRefund>? refunds,
  List<CashExpense>? expenses,
}) {
  final pays = payments ?? _payments;
  final input = LedgerInput(
    range: _week,
    today: _today,
    payments: c.isFailed(kSecPayments) ? const <Payment>[] : pays,
    refunds: c.isFailed(kSecRefunds)
        ? const <PaymentRefund>[]
        : (refunds ?? _refunds),
    expenses: c.isFailed(kSecExpenses)
        ? const <CashExpense>[]
        : (expenses ?? _expenses),
    paymentLookup: <String, Payment>{for (final p in pays) p.id: p},
    completeness: c,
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
    periodLabel: '01.12.2026 – 07.12.2026',
    today: _today,
    clinicLabel: multi ? 'Все клиники (3)' : 'Цадмир',
    multiClinic: multi,
    cashOnHandByClinic: const <String, num?>{
      'c1': 1200,
      'c2': 3000,
      'c3': null,
    },
  );
}

const LedgerCompleteness _ok = LedgerCompleteness();
const LedgerCompleteness _payTrunc = LedgerCompleteness(
  truncated: <String>{kSecPayments},
);
const LedgerCompleteness _refFailed = LedgerCompleteness(
  failed: <String>{kSecRefunds},
);

ReportVisual? _visual(String id, ReportVisualInput input) =>
    reportVisualFor(id)!.build(input);

Iterable<ReportChartVariant> _variants(ReportVisual v) => <ReportChartVariant>[
  for (final c in v.charts) ...c.variants,
];

Widget _host(Widget child, {double width = 1000}) => MaterialApp(
  theme: KozTheme.light(),
  home: Scaffold(
    body: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

Future<void> _show(
  WidgetTester tester,
  Widget child, {
  double width = 1000,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_host(child, width: width));
  await tester.pumpAndSettle();
}

// Старый платёж (ноябрь) — возврат по нему в декабре: у врача d1 строка
// услуги s7 только с возвратом, её начислено при усечённых платежах — «—».
Payment _oldPay() => Payment(
  id: 'P0',
  clinicId: 'c1',
  patientId: 'pP0',
  patientName: 'Пациент P0',
  items: <PaymentItem>[
    const PaymentItem(
      service: 'Услуга s7',
      price: 700,
      serviceId: 's7',
      performerId: 'd1',
      performerName: 'Врач d1',
    ),
  ],
  total: 700,
  method: kPayCash,
  status: kPayPaid,
  day: '2026-11-20',
  createdBy: 'k1',
  createdAt: DateTime(2026, 11, 20, 12),
);

ReportContext _crossCtx(LedgerCompleteness c) {
  final pays = <Payment>[
    for (var i = 1; i <= 6; i++)
      _pay('S$i', i, 700 - i * 100, doc: 'd1', svc: 's$i'),
    _pay('T1', 2, 5000, doc: 'd2', svc: 's1'),
  ];
  final input = LedgerInput(
    range: _week,
    today: _today,
    payments: pays,
    refunds: <PaymentRefund>[
      PaymentRefund(
        id: 'R0',
        clinicId: 'c1',
        paymentId: 'P0',
        amount: 700,
        amounts: const MethodAmounts(cash: 700),
        reason: 'Отказ',
        refundDay: _d(3),
        createdBy: 'k1',
        createdAt: _at(3, 14),
      ),
    ],
    paymentLookup: <String, Payment>{'P0': _oldPay()},
    completeness: c,
    staffNames: const <String, String>{'k1': 'Кассир'},
    clinicNames: const <String, String>{'c1': 'Цадмир'},
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 07.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
  );
}

void main() {
  // ── 1. Доли рейтинга от неполной базы ──────────────────────────────────
  // Сверщик: платежи усечены — таблица пишет «Доля — «—»» и предупреждает,
  // а полосы печатали «6 500 · 71 %», «5 000 · 54 %».
  group('рейтинг: доли от неполной базы не печатаются', () {
    for (final (id, def, f)
        in <(String, ReportDefinition, Map<String, String?>)>[
          ('income', kReportIncome, const <String, String?>{'view': 'service'}),
          ('performers', kReportPerformers, const <String, String?>{}),
          ('services', kReportServices, const <String, String?>{}),
        ]) {
      testWidgets('$id: платежи усечены', (tester) async {
        final input = visualInputFor(
          def,
          _ctx(_payTrunc, multi: false),
          filters: f,
        );
        final v = _visual(id, input)!;
        final chart = v.charts.firstWhere(
          (c) => c.variants.first.spec is RankedSpec,
        );
        final spec = chart.variants.first.spec as RankedSpec;
        expect(spec.sharesPartial, isTrue);
        // «· N % начисленного» у остатков — от той же неполной базы.
        for (final r in spec.residual) {
          expect(r.note ?? '', isNot(contains('%')), reason: r.label);
        }
        expect(chart.variants.first.subtitle ?? '', isNot(contains('доля')));
        await _show(
          tester,
          ReportChartView(
            chart: chart,
            prefs: const ReportVisualPrefs(),
            onPrefs: (_) {},
            onDrill: (_) {},
          ),
        );
        final pct = find.descendant(
          of: find.byType(RankedBars),
          matching: find.textContaining(RegExp(r'\d %'), findRichText: true),
        );
        expect(pct, findsNothing);
        expect(find.text(RankedBars.partialSharesNote), findsOneWidget);
      });
    }

    test('11 и 12: рейтинги граф по неполному разделу — доли скрыты', () {
      for (final (id, def, f)
          in <(String, ReportDefinition, Map<String, String?>)>[
            (
              'clinics',
              kReportClinics,
              const <String, String?>{'view': 'clinic'},
            ),
            ('cashiers', kReportCashiers, const <String, String?>{}),
          ]) {
        final input = visualInputFor(def, _ctx(_payTrunc), filters: f);
        final v = _visual(id, input);
        if (v == null) continue;
        for (final variant in _variants(v)) {
          final s = variant.spec;
          if (s is! RankedSpec) continue;
          if (s.seriesKey == 'received' || s.seriesKey == 'accrued') {
            expect(s.sharesPartial, isTrue, reason: '$id ${s.seriesKey}');
          }
        }
      }
    });

    test('6: «по видам» с отбором — доли от неполных платежей скрыты', () {
      final input = visualInputFor(
        kReportMethods,
        _ctx(_payTrunc, multi: false),
        filters: const <String, String?>{'view': 'type', 'type': 'sale'},
      );
      final v = _visual('methods', input)!;
      final ranked = specsOf(v).whereType<RankedSpec>().toList();
      expect(ranked, isNotEmpty);
      expect(ranked.every((s) => s.sharesPartial), isTrue);
    });

    test('полные данные — доли печатаются, как раньше', () {
      final input = visualInputFor(kReportPerformers, _ctx(_ok, multi: false));
      final v = _visual('performers', input)!;
      final spec = specsOf(v).whereType<RankedSpec>().first;
      expect(spec.sharesPartial, isFalse);
    });
  });

  // ── 2. Чип цифры не прячет «не менее» и изменение ───────────────────────
  // Сверщики «honesty» и «regression»: «Уникальных пациентов» хвостом ряда
  // становились чипом, а оговорка «не менее: данные прочитаны не все» уходила
  // в подсказку (на телефоне её не увидеть); у плитки с изменением к
  // прошлому периоду чип терял и изменение.
  group('чип цифры: оговорки и изменение видны', () {
    for (final width in <double>[1440, 1280, 1200, 1000, 390, 360]) {
      testWidgets('1. Доходы, платежи усечены, ширина $width', (tester) async {
        final input = visualInputFor(
          kReportIncome,
          _ctx(_payTrunc, multi: false),
        );
        final v = _visual('income', input)!;
        final summary = input.data.summary;
        final patients = summary.firstWhere(
          (f) => f.label == 'Уникальных пациентов',
        );
        expect(patients.partial, isTrue);
        await _show(
          tester,
          ReportFiguresView(visual: v, summary: summary, compact: width < 560),
          width: width,
        );
        // Цифра — где бы она ни стояла (плитка или чип) — «не менее».
        final box = find.ancestor(
          of: find.text('Уникальных пациентов'),
          matching: find.byWidgetPredicate(
            (w) => w is FigureChip || w is StatTile,
          ),
        );
        expect(box, findsOneWidget);
        expect(
          find.descendant(
            of: box,
            matching: find.textContaining('не менее', findRichText: true),
          ),
          findsWidgets,
          reason: 'ширина $width: «не менее» не видно',
        );
      });
    }

    for (final width in <double>[1000, 1200, 360]) {
      testWidgets('плитка с изменением и пояснением не теряет их, $width', (
        tester,
      ) async {
        const visual = ReportVisual(
          hero: ReportFigureSpec(label: 'Чистые', value: 9000),
          stats: <ReportFigureSpec>[
            ReportFigureSpec(label: 'Поступило', value: 10000),
            ReportFigureSpec(label: 'Начислено', value: 11000),
            ReportFigureSpec(label: 'Возвраты', value: 1000),
            ReportFigureSpec(
              label: 'Средний чек',
              value: 2896,
              sub: 'по неполным данным — может измениться в любую сторону',
              delta: ReportDelta(diff: 120, percent: 4.3, versus: 'к прошлому'),
            ),
          ],
        );
        await _show(
          tester,
          ReportFiguresView(
            visual: visual,
            summary: const <ReportFigure>[
              ReportFigure(
                'Уникальных пациентов',
                145,
                type: ReportValueType.number,
                partial: true,
              ),
            ],
            compact: width < 560,
          ),
          width: width,
        );
        expect(
          find.textContaining('по неполным данным', findRichText: true),
          findsWidgets,
          reason: 'ширина $width',
        );
        expect(
          find.textContaining('+4,3 %', findRichText: true),
          findsWidgets,
          reason: 'ширина $width: изменение пропало',
        );
        expect(
          find.textContaining('не менее', findRichText: true),
          findsWidgets,
          reason: 'ширина $width',
        );
      });
    }
  });

  // ── 3. «Итого» при усечённом разделе ────────────────────────────────────
  group('«Итого» по неполному разделу — «не менее»', () {
    test('движок: колонка из partialColumns — «не менее» и в подытогах', () {
      const data = ReportData(
        columns: <ReportColumn>[
          ReportColumn('g', 'Группа', groupable: true),
          ReportColumn(
            'x',
            'Сумма',
            type: ReportValueType.money,
            summable: true,
          ),
          ReportColumn(
            'y',
            'Другая',
            type: ReportValueType.money,
            summable: true,
          ),
        ],
        rows: <ReportRow>[
          ReportRow(
            id: 'a',
            values: <String, Object?>{'g': 'А', 'x': 10, 'y': 1},
          ),
          ReportRow(
            id: 'b',
            values: <String, Object?>{'g': 'Б', 'x': 20, 'y': 2},
          ),
        ],
        partialColumns: <String>{'x'},
      );
      final t = buildReportTable(data, const ReportViewState(groupKey: 'g'));
      expect(t.totals.isPartial('x'), isTrue);
      expect(t.totals.isPartial('y'), isFalse);
      expect(formatReportTotal(t.totals, data.columns[1]), 'не менее 30');
      for (final l in t.lines.where((l) => l.kind == ReportLineKind.subtotal)) {
        expect(l.totals!.isPartial('x'), isTrue);
      }
      // Неизвестно всё — по-прежнему «—», а не «не менее 0».
      const none = ReportData(
        columns: <ReportColumn>[
          ReportColumn(
            'x',
            'Сумма',
            type: ReportValueType.money,
            summable: true,
          ),
        ],
        rows: <ReportRow>[],
        partialColumns: <String>{'x'},
      );
      final e = buildReportTable(none, const ReportViewState());
      expect(e.totals['x'], 0);
      expect(e.totals.isPartial('x'), isTrue);
    });

    test('1. Доходы по дням, платежи усечены, у каждого дня есть платёж', () {
      final input = visualInputFor(
        kReportIncome,
        _ctx(
          _payTrunc,
          multi: false,
          refunds: const <PaymentRefund>[],
          expenses: const <CashExpense>[],
        ),
      );
      final t = input.table;
      ReportColumn col(String k) => t.columns.firstWhere((c) => c.key == k);
      expect(
        formatReportTotal(t.totals, col('received')),
        startsWith('не менее'),
      );
      expect(
        formatReportTotal(t.totals, col('accrued')),
        startsWith('не менее'),
      );
      expect(
        formatReportTotal(t.totals, col('checks')),
        startsWith('не менее'),
      );
      // Возвраты прочитаны полностью — их итог точный.
      expect(t.totals.isPartial('refunds'), isFalse);
    });

    test('6, 9, 11, 12: колонки усечённого раздела — «не менее»', () {
      for (final (def, f, keys)
          in <(ReportDefinition, Map<String, String?>, List<String>)>[
            (kReportMethods, const <String, String?>{}, <String>['received']),
            (kReportPerformers, const <String, String?>{}, <String>['accrued']),
            (
              kReportClinics,
              const <String, String?>{'view': 'clinic'},
              <String>['received'],
            ),
            (kReportCashiers, const <String, String?>{}, <String>['received']),
          ]) {
        final input = visualInputFor(def, _ctx(_payTrunc), filters: f);
        for (final k in keys) {
          if (input.table.totals[k] == null) continue;
          expect(
            input.table.totals.isPartial(k),
            isTrue,
            reason: '${def.id}: «$k»',
          );
        }
      }
    });
  });

  // ── 4. Клетка «Прочие» из известной и неизвестной пары ──────────────────
  test('9. Врач × услуга, платежи усечены: клетка «Прочие» — не точная', () {
    final input = visualInputFor(
      kReportPerformers,
      _crossCtx(_payTrunc),
      filters: const <String, String?>{'view': 'cross'},
    );
    final t = input.table;
    final v = _visual('performers', input)!;
    final heat = specsOf(
      v,
    ).whereType<HeatSpec>().firstWhere((s) => s.seriesKey == 'accrued');
    expectChartMatchesTotals(heat, t.totals, <String, List<String>>{
      'accrued': <String>['accrued'],
    }, reason: 'клетки = «Итого»');
    final partial = <HeatValue>[
      for (final r in heat.cells)
        for (final c in r)
          if (c != null && c.partial) c,
    ];
    expect(partial, isNotEmpty);
    for (final c in partial) {
      expect(c.value, isNotNull);
      expect(c.tip.map((l) => l.text).join(' / '), contains('не менее'));
    }
  });

  // ── 5. «По видам»: упавший раздел — «—», а не 0 ─────────────────────────
  group('6. По видам: упавший раздел — «Итого» «—»', () {
    test('возвраты не загрузились', () {
      final input = visualInputFor(
        kReportMethods,
        _ctx(_refFailed, multi: false),
        filters: const <String, String?>{'view': 'type'},
      );
      final t = input.table;
      final col = t.columns.firstWhere((c) => c.key == 'refunds');
      expect(formatReportTotal(t.totals, col), '—');
    });

    test('платежи не загрузились', () {
      final input = visualInputFor(
        kReportMethods,
        _ctx(
          const LedgerCompleteness(failed: <String>{kSecPayments}),
          multi: false,
        ),
        filters: const <String, String?>{'view': 'type'},
      );
      final t = input.table;
      final col = t.columns.firstWhere((c) => c.key == 'received');
      expect(formatReportTotal(t.totals, col), '—');
    });

    test('график и «Итого» по-прежнему сходятся', () {
      final input = visualInputFor(
        kReportMethods,
        _ctx(_refFailed, multi: false),
        filters: const <String, String?>{'view': 'type'},
      );
      final v = _visual('methods', input)!;
      for (final s in specsOf(v).whereType<DivergingSpec>()) {
        expectChartMatchesTotals(s, input.table.totals, <String, List<String>>{
          'received': <String>['sale', 'debt'],
          'refunds': <String>['refunds'],
        });
      }
    });
  });

  // ── 6. Пациенты — по карте, а не по имени ──────────────────────────────
  test('8. Возраст долга: три долга без карты — «3 пациента»', () {
    ReportRow inv(String id, num due) => ReportRow(
      id: 'invoices/$id',
      values: <String, Object?>{
        'kind': 'Счёт',
        'day': _d(2),
        'patient': 'Без карты',
        'services': 'УЗИ',
        'accrued': due,
        'paid': 0,
        'due': due,
        'ageDays': 5,
        'age': const ReportText('0–30 дней', sortKey: 'a30'),
      },
    );
    final data = ReportData(
      columns: const <ReportColumn>[
        ReportColumn('kind', 'Вид'),
        ReportColumn('day', 'День', type: ReportValueType.date),
        ReportColumn('patient', 'Пациент', primary: true),
        ReportColumn('services', 'Услуги'),
        ReportColumn(
          'accrued',
          'Начислено, сом',
          type: ReportValueType.money,
          summable: true,
        ),
        ReportColumn(
          'paid',
          'Оплачено, сом',
          type: ReportValueType.money,
          summable: true,
        ),
        ReportColumn(
          'due',
          'Долг, сом',
          type: ReportValueType.money,
          summable: true,
        ),
        ReportColumn('ageDays', 'Дней долгу', type: ReportValueType.number),
        ReportColumn('age', 'Возраст'),
      ],
      rows: <ReportRow>[
        inv('I1', 500),
        inv('I2', 700),
        inv('I3', 900),
        const ReportRow(
          id: 'invoices/I4',
          values: <String, Object?>{
            'kind': 'Счёт',
            'day': '2026-10-20',
            'patient': 'Асанов Бакыт',
            'patientKey': 'pAsanov',
            'services': 'УЗИ',
            'accrued': 300,
            'paid': 0,
            'due': 300,
            'ageDays': 45,
            'age': ReportText('31–60 дней', sortKey: 'a60'),
          },
        ),
        const ReportRow(
          id: 'invoices/I5',
          values: <String, Object?>{
            'kind': 'Счёт',
            'day': '2026-10-21',
            'patient': 'Асанов Бакыт',
            'patientKey': 'pAsanov',
            'services': 'Анализ',
            'accrued': 200,
            'paid': 0,
            'due': 200,
            'ageDays': 44,
            'age': ReportText('31–60 дней', sortKey: 'a60'),
          },
        ),
      ],
    );
    final input = ReportVisualInput(
      data: data,
      table: buildReportTable(data, const ReportViewState()),
      ctx: _ctx(_ok, multi: false),
      filters: const <String, String?>{},
    );
    final v = _visual('receivables', input)!;
    final spec =
        v.charts
                .firstWhere((c) => c.id == 'receivables-age')
                .variants
                .first
                .spec
            as BucketColumnsSpec;
    expect(spec.slots.firstWhere((s) => s.key == 'a30').sublabel, '3 пациента');
    // Два счёта одного человека — один пациент.
    expect(spec.slots.firstWhere((s) => s.key == 'a60').sublabel, '1 пациент');
    final tile = v.stats.firstWhere((s) => s.label == 'Пациентов-должников');
    expect(tile.value, 4);
  });

  // ── 7. Отбор спрятал строки — не «операций нет» ────────────────────────
  group('отбор спрятал все строки — график говорит об отборе', () {
    for (final view in <String>['clinic', 'method', 'day']) {
      test('11. $view: кассир k3 + возвраты', () {
        final input = visualInputFor(
          kReportClinics,
          _ctx(_ok),
          filters: <String, String?>{
            'view': view,
            'staff': 'k3',
            'type': 'refund',
          },
        );
        final empty = input.table.rows.isEmpty;
        final v = _visual('clinics', input);
        if (v == null) return;
        for (final variant in _variants(v)) {
          final title = variant.problem?.title ?? '';
          expect(title, isNot(contains('За период')), reason: variant.title);
          if (empty && variant.problem != null) {
            expect(title, contains('отбор'));
          }
        }
      });
    }

    test('12. По кассирам: кассир без операций вида — не «операций нет»', () {
      final input = visualInputFor(
        kReportCashiers,
        _ctx(_ok),
        filters: const <String, String?>{'staff': 'k3', 'type': 'refund'},
      );
      if (input.table.rows.isNotEmpty) return;
      final v = _visual('cashiers', input);
      if (v == null) return;
      for (final variant in _variants(v)) {
        expect(
          variant.problem?.title ?? '',
          isNot(contains('За период')),
          reason: variant.title,
        );
      }
    });
  });

  // ── Старые «Отчёты»: остаток рейтинга без суммы — «—», не 0 ───────────
  test('старые «Отчёты»: неизвестная сумма остатка — «—», не «0 сом»', () {
    const unknown = old.ReportLine(key: '', label: 'Без исполнителя', count: 3);
    expect(reportResidualValueText(unknown, money: true), '—');
    const refunds = old.ReportLine(
      key: 'unallocated',
      label: 'Возвраты без разбивки',
      count: 1,
    );
    expect(
      reportResidualValueText(refunds, money: true, refundsResidual: true),
      '—',
    );
  });
}
