import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Правки экрана отчёта по замечаниям сверщиков: компактные карточки строк
/// на телефоне, плитки без «сироты» во втором ряду, подсказка прокрутки,
/// леденцы с видимой тревожной точкой, тепловая карта на телефоне, два
/// графика рядом и легенда «моста».

// ─────────────────────────────────────────────────────────────────────────────
// Данные: тот же мир, что у test/finance_reports_screen_test.dart
// ─────────────────────────────────────────────────────────────────────────────

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

FinanceLoad _load() {
  final now = DateTime.now();
  final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
  final day = DateRange.iso(now);
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(<RawDoc>[
      (
        id: 'p1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'patient_id': 'pt1',
          'patient_name': 'Иванова Анна',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'service': 'Фиброскан',
              'service_id': 'fib',
              'price': 2500,
              'qty': 1,
            },
          ],
          'total': 2500,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': now,
        },
      ),
    ]),
    expenses: const RawSection(<RawDoc>[]),
    shifts: RawSection(<RawDoc>[
      (
        id: 's1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'day': day,
          'opening_amount': 1000,
          'status': 'open',
          'opened_at': DateTime(now.year, now.month, now.day),
        },
      ),
    ]),
    receivables: const ReceivablesRaw(invoices: RawSection.empty),
  );
  return mergeClinicLoads(
    <ClinicLoad>[buildClinicLoad(raw, range: range, today: now)],
    range: range,
    today: now,
  );
}

const _accountant = AuthUser(
  id: 'u1',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>[
    'finance.view',
    'finance.export',
    'payments.read',
    'visits.read',
  ],
);

Widget _app() {
  final load = _load();
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
    ],
    child: const MaterialApp(home: Scaffold(body: FinanceReportsTab())),
  );
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _host(Widget child, {double? width}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

// Колонки отчёта «Доходы» по дням — как в определении.
const List<ReportColumn> _incomeCols = <ReportColumn>[
  ReportColumn('name', 'День', type: ReportValueType.date, primary: true),
  ReportColumn(
    'accrued',
    'Начислено, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'invoiced',
    'из них счетами в долг, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'received',
    'Поступило, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'refunds',
    'Возвраты, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'net',
    'Чистые поступления, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'checks',
    'Платежей',
    type: ReportValueType.number,
    summable: true,
  ),
];

ReportRow _incomeRow({
  num? received = 27900,
  num? refunds = 0,
  num? net = 27900,
  num? checks = 5,
}) => ReportRow(
  id: '2026-12-02',
  values: <String, Object?>{
    'name': '2026-12-02',
    'accrued': 27900,
    'invoiced': 0,
    'received': received,
    'refunds': refunds,
    'net': net,
    'checks': checks,
  },
);

// ─────────────────────────────────────────────────────────────────────────────
// Графики для проверок вида
// ─────────────────────────────────────────────────────────────────────────────

ColumnSlotSpec _slot(int i, num v) => ColumnSlotSpec(
  key: 'd$i',
  axisLabel: '${i + 1}',
  title: 'день ${i + 1}',
  above: <num?>[v],
);

ReportChart _timeChart(int n, {String? subtitle, ReportValueType? type}) =>
    ReportChart(
      id: 'audit-days',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'Записи',
          title: 'Записи по дням',
          subtitle: subtitle,
          spec: TimeColumnsSpec(
            unit: ReportTimeUnit.day,
            valueType: type ?? ReportValueType.number,
            above: const <ReportSeries>[
              ReportSeries('n', 'Записи', ChartTone.income),
            ],
            slots: <ColumnSlotSpec>[for (var i = 0; i < n; i++) _slot(i, 3)],
          ),
        ),
      ],
    );

LollipopPointSpec _point(int i, {num value = 0, bool alert = false}) =>
    LollipopPointSpec(
      key: 's$i',
      axisLabel: '${i + 1}',
      title: 'Смена ${i + 1}',
      value: value,
      alert: alert,
    );

ReportChart _lollipopChart(List<LollipopPointSpec> points) => ReportChart(
  id: 'shifts-difference',
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: 'Расхождение',
      title: 'Расхождение при закрытии',
      subtitle: 'сом · недостача — вниз, излишек — вверх',
      spec: LollipopSpec(
        seriesKey: 'difference',
        points: points,
        alertLabel: 'Недостача или излишек',
        zeroLabel: 'Сошлось',
      ),
    ),
  ],
);

ReportChart _levelChart(int n) => ReportChart(
  id: 'cashbook-levels',
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: 'Остаток',
      title: 'Наличные в ящике по сменам',
      subtitle: 'сом · отрезок — от начала к концу смены',
      spec: LevelRangeSpec(
        rangeLabel: 'На начало → на конец',
        dotLabel: 'Пересчитано',
        slots: <LevelSlotSpec>[
          for (var i = 0; i < n; i++)
            LevelSlotSpec(
              key: 's$i',
              axisLabel: '${i + 1}',
              title: 'Смена ${i + 1}',
              from: 1000,
              to: 1500,
            ),
        ],
      ),
    ),
  ],
);

ReportChartView _chartView(ReportChart chart, {bool compact = true}) =>
    ReportChartView(
      chart: chart,
      prefs: const ReportVisualPrefs(),
      onPrefs: (_) {},
      onDrill: (_) {},
      compact: compact,
    );

WaterfallStepSpec _step(
  String key,
  String label,
  num v,
  ReportWaterfallKind kind, {
  ChartTone? tone,
}) => WaterfallStepSpec(key, label, v, kind, tone: tone);

ReportChart _waterfall(List<WaterfallStepSpec> steps) => ReportChart(
  id: 'cashflow-method',
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: 'Способы',
      title: 'Движение по способам',
      spec: WaterfallSpec(
        panels: <(String, List<WaterfallStepSpec>)>[('Наличные', steps)],
      ),
    ),
  ],
);

List<WaterfallStepSpec> _baseSteps() => <WaterfallStepSpec>[
  _step(
    'received',
    'Пришло',
    5000,
    ReportWaterfallKind.inflow,
    tone: ChartTone.income,
  ),
  _step(
    'refunds',
    'Возвраты',
    500,
    ReportWaterfallKind.outflow,
    tone: ChartTone.refunds,
  ),
  _step(
    'expenses',
    'Расходы',
    300,
    ReportWaterfallKind.outflow,
    tone: ChartTone.expense,
  ),
];

WaterfallStepSpec _saldo(num v) => _step(
  'saldo',
  'Сальдо',
  v,
  ReportWaterfallKind.saldo,
  tone: ChartTone.saldo,
);

ReportChart _ranked(String id, String title) => ReportChart(
  id: id,
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: title,
      title: title,
      spec: RankedSpec(
        seriesKey: 'due',
        seriesLabel: 'Долг',
        tone: ChartTone.income,
        items: const <RankedEntry>[
          RankedEntry(label: 'Иванова', value: 5000),
          RankedEntry(label: 'Петров', value: 3000),
        ],
      ),
    ),
  ],
);

ReportChart _buckets() => ReportChart(
  id: 'receivables-age',
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: 'Возраст',
      title: 'Возраст долга',
      spec: BucketColumnsSpec(
        above: const <ReportSeries>[
          ReportSeries('due', 'Долг', ChartTone.ord2),
        ],
        slots: <ColumnSlotSpec>[for (var i = 0; i < 4; i++) _slot(i, 1000)],
      ),
    ),
  ],
);

void main() {
  // ── 1. Карточки строк на телефоне ──────────────────────────────────────
  group('компактная карточка строки (телефон)', () {
    final s = reportCardSummaryFor('income')!;

    test('«Доходы»: главная — чистые поступления, ниже — поступило и '
        'возвраты; нулевой возврат уступает место платежам', () {
      final main = reportCardMainColumn(_incomeRow(), _incomeCols, s);
      expect(main?.key, 'net');
      expect(
        reportCardFigureTexts(_incomeRow(refunds: 1500), _incomeCols, s),
        <String>['поступило 27 900', 'возвраты −1 500'],
      );
      expect(reportCardFigureTexts(_incomeRow(), _incomeCols, s), <String>[
        'поступило 27 900',
        '5 платежей',
      ]);
      expect(reportCardFigureTexts(_incomeRow(checks: 1), _incomeCols, s), [
        'поступило 27 900',
        '1 платёж',
      ]);
    });

    test('неизвестное — «—», а не ноль, и не прячется как ноль', () {
      final r = _incomeRow(received: null, refunds: null, net: null);
      expect(reportCardFigureTexts(r, _incomeCols, s), <String>[
        'поступило —',
        'возвраты —',
      ]);
      expect(
        reportCardMainText(r, reportCardMainColumn(r, _incomeCols, s)!, s),
        '—',
      );
    });

    test('«По услугам»: строка возвратов без разбивки — возврат, а не '
        '«0 услуг» и не повтор заголовка', () {
      const cols = <ReportColumn>[
        ReportColumn('name', 'Услуга', primary: true),
        ReportColumn('cross', 'Врач'),
        ReportColumn(
          'qty',
          'Услуг',
          type: ReportValueType.number,
          summable: true,
        ),
        ReportColumn(
          'accrued',
          'Начислено, сом',
          type: ReportValueType.money,
          summable: true,
        ),
        ReportColumn(
          'refunds',
          'Возвраты, сом',
          type: ReportValueType.money,
          summable: true,
        ),
      ];
      const r = ReportRow(
        id: 'refunds',
        values: <String, Object?>{
          'name': 'Возвраты без разбивки',
          'cross': 'Возвраты без разбивки',
          'qty': 0,
          'accrued': 0,
          'refunds': 1800,
        },
      );
      expect(
        reportCardFigureTexts(r, cols, reportCardSummaryFor('services')!),
        <String>['возвраты −1 800'],
      );
    });

    test('у каждого из 15 отчётов есть сводка карточки', () {
      for (final id in <String>[
        'income',
        'expenses',
        'cashflow',
        'cashbook',
        'shifts',
        'methods',
        'refunds',
        'receivables',
        'performers',
        'services',
        'clinics',
        'cashiers',
        'registry',
        'audit',
        'service_kpi',
      ]) {
        expect(reportCardSummaryFor(id), isNotNull, reason: id);
      }
      expect(reportCardSummaryFor('нет такого'), isNull);
    });

    testWidgets('карточка короткая, нажатие раскрывает все колонки, '
        'расшифровка — из раскрытой', (tester) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Доходы'));
      await tester.pumpAndSettle();

      // Карточка сегодняшнего дня подписана «· сегодня», как в макете.
      final today = '${DateRange.dmy(DateTime.now())} · сегодня';
      final row = find.text(today);
      await tester.scrollUntilVisible(
        row,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final card = find.ancestor(
        of: row.first,
        matching: find.byType(ReportRowCard),
      );
      Finder inCard(String text) =>
          find.descendant(of: card, matching: find.text(text));

      // Свёрнута: главная сумма и две цифры, без повтора всех колонок.
      expect(inCard('2 500 сом'), findsOneWidget);
      expect(inCard('поступило 2 500'), findsOneWidget);
      expect(inCard('1 платёж'), findsOneWidget);
      expect(inCard('из них счетами в долг'), findsNothing);
      expect(inCard('Операции строки'), findsNothing);

      // Нажатие раскрывает на месте — расшифровка не открывается сразу.
      await tester.tap(row.first);
      await tester.pumpAndSettle();
      expect(find.text('Иванова Анна'), findsNothing);
      // Подпись раскрытой строки — без «, сом»: «сом» уже у числа
      // (сверщик: «Начислено, сом … 59 500 сом» переносилось).
      expect(inCard('из них счетами в долг'), findsOneWidget);
      final drill = inCard('Операции строки');
      expect(drill, findsOneWidget);

      await tester.ensureVisible(drill);
      await tester.pumpAndSettle();
      await tester.tap(drill);
      await tester.pumpAndSettle();
      expect(find.text('Иванова Анна'), findsOneWidget);
    });

    testWidgets('закреплённый итог: главная сумма крупно, ниже — цифры', (
      tester,
    ) async {
      _size(tester, const Size(390, 844));
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Доходы'));
      await tester.pumpAndSettle();
      final bar = find.byKey(const ValueKey<String>('report-pinned-totals'));
      expect(bar, findsOneWidget);
      Finder inBar(String text) =>
          find.descendant(of: bar, matching: find.text(text));
      expect(inBar('Итого (1)'), findsOneWidget);
      expect(inBar('2 500 сом'), findsOneWidget);
      expect(inBar('чистые поступления'), findsOneWidget);
      expect(
        find.descendant(
          of: bar,
          matching: find.text('поступило 2 500 · 1 платёж'),
        ),
        findsOneWidget,
      );
      // Прежде — первые три суммируемые колонки подряд.
      expect(inBar('из них счетами в долг, сом'), findsNothing);
    });

    testWidgets('отчёт без сводки — прежняя карточка, нажатие — расшифровка', (
      tester,
    ) async {
      var opened = 0;
      await tester.pumpWidget(
        _host(
          ReportRowCard(
            row: ReportRow(
              id: 'x',
              values: const <String, Object?>{
                'name': '2026-12-02',
                'accrued': 100,
                'invoiced': 0,
                'received': 100,
                'refunds': 0,
                'net': 100,
                'checks': 1,
              },
              details: () => const <(String, String)>[('a', 'b')],
            ),
            columns: _incomeCols,
            onTap: (_) => opened++,
          ),
          width: 360,
        ),
      );
      // «сом» — у числа, в подписи не повторяется.
      expect(find.text('из них счетами в долг'), findsOneWidget);
      await tester.tap(find.byType(ReportRowCard));
      expect(opened, 1);
    });
  });

  // ── 2. Плитки на широком экране ────────────────────────────────────────
  group('плитки показателей (широкий экран)', () {
    ReportVisual visual() => const ReportVisual(
      hero: ReportFigureSpec(
        label: 'Чистые поступления',
        value: 1073500,
        sub: 'поступило минус возвраты',
        sparkline: <num?>[1, 3, 2, 5, 4, 6],
      ),
      stats: <ReportFigureSpec>[
        ReportFigureSpec(label: 'Поступило', value: 1081800),
        ReportFigureSpec(label: 'Начислено', value: 1120600),
        ReportFigureSpec(label: 'Возвраты', value: 8300),
        ReportFigureSpec(label: 'Средний чек', value: 2896),
      ],
    );
    const extra = <ReportFigure>[
      ReportFigure(
        'Уникальных пациентов',
        145,
        type: ReportValueType.number,
        hint: 'по платежам и приёмам периода, без фильтров',
      ),
    ];

    for (final width in <double>[1248, 1408]) {
      testWidgets('$width px: лишняя цифра — чипом под рядом, плитки — '
          'своей высоты сверху', (tester) async {
        _size(tester, Size(width + 32, 1000));
        await tester.pumpWidget(
          _host(
            ReportFiguresView(visual: visual(), summary: extra),
            width: width,
          ),
        );
        await tester.pumpAndSettle();
        final hero = tester.getRect(find.byType(HeroFigureTile));
        final tiles = find.byType(StatTile);
        expect(tiles, findsNWidgets(4));
        for (final e in tiles.evaluate()) {
          final r = tester.getRect(find.byWidget(e.widget));
          expect(r.top, hero.top, reason: 'плитки — в ряду с главной');
          expect(r.height, lessThan(hero.height - 20));
        }
        // «Уникальных пациентов» — не одинокой плиткой во втором ряду.
        final chip = find.byType(FigureChip);
        expect(chip, findsOneWidget);
        expect(
          find.descendant(
            of: chip,
            matching: find.textContaining('Уникальных пациентов'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: chip, matching: find.textContaining('145')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: chip,
            matching: find.textContaining('вся клиника'),
          ),
          findsOneWidget,
        );
        expect(tester.getRect(chip).top, greaterThan(hero.bottom));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('чип: не посчитано — словами, а не ноль', (tester) async {
      await tester.pumpWidget(
        _host(
          const FigureChip(
            label: 'Уникальных пациентов',
            value: null,
            unit: '',
            scope: 'вся клиника',
          ),
        ),
      );
      expect(find.textContaining('не посчитано'), findsOneWidget);
      expect(find.textContaining(' 0'), findsNothing);
    });
  });

  // ── 3. Подпись графика на телефоне ─────────────────────────────────────
  group('подпись графика на телефоне', () {
    testWidgets('счёт записей: своя подпись, без «сом»; длинный ряд — '
        'подсказка прокрутки', (tester) async {
      _size(tester, const Size(390, 900));
      await tester.pumpWidget(
        _host(
          _chartView(
            _timeChart(20, subtitle: 'записей · части столбца — модули'),
          ),
        ),
      );
      expect(
        find.text(
          'листайте влево — ранние дни · записей · части столбца — модули',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('· сом'), findsNothing);
    });

    testWidgets('короткий ряд — подпись как есть, без подсказки', (
      tester,
    ) async {
      _size(tester, const Size(390, 900));
      await tester.pumpWidget(
        _host(
          _chartView(
            _timeChart(7, subtitle: 'записей · части столбца — модули'),
          ),
        ),
      );
      expect(find.text('записей · части столбца — модули'), findsOneWidget);
      expect(find.textContaining('листайте'), findsNothing);
    });

    testWidgets('без своей подписи — единица по типу значения', (tester) async {
      _size(tester, const Size(390, 900));
      await tester.pumpWidget(
        _host(_chartView(_timeChart(20, type: ReportValueType.money))),
      );
      expect(find.text('листайте влево — ранние дни · сом'), findsOneWidget);
      await tester.pumpWidget(_host(_chartView(_timeChart(20))));
      expect(find.text('листайте влево — ранние дни'), findsOneWidget);
    });

    testWidgets('смены: подсказка «ранние смены» у уровней и леденцов', (
      tester,
    ) async {
      _size(tester, const Size(390, 900));
      await tester.pumpWidget(_host(_chartView(_levelChart(30))));
      expect(
        find.text(
          'листайте влево — ранние смены · сом · отрезок — от начала к концу '
          'смены',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(
        _host(
          _chartView(
            _lollipopChart(<LollipopPointSpec>[
              for (var i = 0; i < 30; i++) _point(i),
            ]),
          ),
        ),
      );
      expect(
        find.text(
          'листайте влево — ранние смены · сом · недостача — вниз, излишек — '
          'вверх',
        ),
        findsOneWidget,
      );
    });
  });

  // ── 3b. Леденцы открываются на тревожной точке ─────────────────────────
  testWidgets('леденцы: единственная тревожная смена видна сразу', (
    tester,
  ) async {
    _size(tester, const Size(390, 900));
    await tester.pumpWidget(
      _host(
        _chartView(
          _lollipopChart(<LollipopPointSpec>[
            for (var i = 0; i < 40; i++)
              _point(i, value: i == 3 ? -730 : 0, alert: i == 3),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final chart = tester.getRect(find.byType(LollipopChart));
    final label = find.text('−730');
    expect(label, findsOneWidget);
    final r = tester.getRect(label);
    expect(r.left, greaterThanOrEqualTo(chart.left));
    expect(r.right, lessThanOrEqualTo(chart.right));
  });

  testWidgets('леденцы без тревоги — открываются на последних сменах', (
    tester,
  ) async {
    _size(tester, const Size(390, 900));
    await tester.pumpWidget(
      _host(
        _chartView(
          _lollipopChart(<LollipopPointSpec>[
            for (var i = 0; i < 40; i++) _point(i),
          ]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final chart = tester.getRect(find.byType(LollipopChart));
    final last = tester.getRect(find.text('40'));
    expect(last.right, lessThanOrEqualTo(chart.right + 1));
    expect(last.left, greaterThan(chart.left));
  });

  // ── 4. Тепловая карта на телефоне ──────────────────────────────────────
  testWidgets('тепловая карта на телефоне — компактные клетки и подписи', (
    tester,
  ) async {
    _size(tester, const Size(390, 900));
    final chart = ReportChart(
      id: 'performers-cross',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'Начислено',
          title: 'Врач × услуга',
          spec: HeatSpec(
            seriesKey: 'accrued',
            rows: const <String>['Иванова', 'Петров'],
            columns: const <String>['Фиброскан', 'УЗИ', 'Приём'],
            cells: const <List<HeatValue?>>[
              <HeatValue?>[HeatValue(125000), HeatValue(5000), null],
              <HeatValue?>[null, HeatValue(18000), HeatValue(2500)],
            ],
          ),
        ),
      ],
    );
    await tester.pumpWidget(_host(_chartView(chart)));
    final grid = tester.widget<HeatGrid>(find.byType(HeatGrid));
    expect(grid.minCellWidth, 68);
    expect(grid.rowLabelWidth, 104);
    await tester.pumpWidget(_host(_chartView(chart, compact: false)));
    // На широком экране — прежние размеры набора (подписи строк шире).
    final wide = tester.widget<HeatGrid>(find.byType(HeatGrid));
    expect(wide.rowLabelWidth, greaterThan(104));
  });

  // ── 5. Два графика рядом ───────────────────────────────────────────────
  group('два графика отчёта рядом', () {
    Widget area(List<ReportChart> charts, {bool compact = false}) =>
        ReportChartsArea(
          charts: charts,
          prefs: const ReportVisualPrefs(),
          onPrefs: (_) {},
          onDrill: (_) {},
          compact: compact,
        );

    testWidgets('≥ 900 px: «Возраст долга» и «Крупнейшие должники» рядом', (
      tester,
    ) async {
      _size(tester, const Size(1440, 1400));
      await tester.pumpWidget(
        _host(
          area(<ReportChart>[
            _buckets(),
            _ranked('receivables-debtors', 'Крупнейшие должники'),
          ]),
          width: 1248,
        ),
      );
      await tester.pumpAndSettle();
      final a = tester.getRect(find.text('Возраст долга'));
      final b = tester.getRect(find.text('Крупнейшие должники'));
      expect(a.top, b.top);
      expect(b.left, greaterThan(a.left + 400));
      expect(tester.takeException(), isNull);
    });

    testWidgets('уже 900 px — друг под другом', (tester) async {
      _size(tester, const Size(1000, 1400));
      await tester.pumpWidget(
        _host(
          area(<ReportChart>[
            _buckets(),
            _ranked('receivables-debtors', 'Крупнейшие должники'),
          ]),
          width: 860,
        ),
      );
      await tester.pumpAndSettle();
      final a = tester.getRect(find.text('Возраст долга'));
      final b = tester.getRect(find.text('Крупнейшие должники'));
      expect(b.top, greaterThan(a.bottom));
    });

    testWidgets('график по времени — во всю ширину, не в паре', (tester) async {
      _size(tester, const Size(1440, 1400));
      await tester.pumpWidget(
        _host(
          area(<ReportChart>[
            _timeChart(10, subtitle: 'записей'),
            _ranked('audit-staff', 'По сотрудникам'),
          ]),
          width: 1248,
        ),
      );
      await tester.pumpAndSettle();
      final a = tester.getRect(find.text('Записи по дням'));
      final b = tester.getRect(find.text('По сотрудникам'));
      expect(b.top, greaterThan(a.bottom));
    });
  });

  // ── 6. Легенда «моста» ─────────────────────────────────────────────────
  group('легенда «моста»', () {
    Future<void> pump(WidgetTester tester, List<WaterfallStepSpec> steps) =>
        tester.pumpWidget(
          _host(_chartView(_waterfall(steps), compact: false), width: 900),
        );

    testWidgets('перемещения — по шагам, которые есть', (tester) async {
      await pump(tester, <WaterfallStepSpec>[
        ..._baseSteps(),
        _step('withdrawals', 'Изъятия', -1000, ReportWaterfallKind.move),
        _saldo(3200),
      ]);
      expect(find.text('Перемещения (изъятия)'), findsOneWidget);
      expect(find.textContaining('внесения'), findsNothing);
      expect(find.text('Сальдо'), findsWidgets);
    });

    testWidgets('корректировки без своего тона — в подписи перемещений', (
      tester,
    ) async {
      await pump(tester, <WaterfallStepSpec>[
        ..._baseSteps(),
        _step('withdrawals', 'Изъятия', -1000, ReportWaterfallKind.move),
        _step('deposits', 'Внесения', 200, ReportWaterfallKind.move),
        _step('corrections', 'Корректировки', 50, ReportWaterfallKind.move),
        _saldo(3450),
      ]);
      expect(
        find.text('Перемещения (изъятия, внесения, корректировки)'),
        findsOneWidget,
      );
    });

    testWidgets('шаг со своим тоном — своим пунктом легенды', (tester) async {
      await pump(tester, <WaterfallStepSpec>[
        ..._baseSteps(),
        _step('deposits', 'Внесения', 200, ReportWaterfallKind.move),
        _step(
          'corrections',
          'Корректировки',
          -50,
          ReportWaterfallKind.move,
          tone: ChartTone.result,
        ),
        _saldo(4350),
      ]);
      expect(find.text('Перемещения (внесения)'), findsOneWidget);
      // Пункт легенды и подпись строки моста.
      expect(find.text('Корректировки'), findsNWidgets(2));
    });

    testWidgets('без перемещений — пункта перемещений нет', (tester) async {
      await pump(tester, <WaterfallStepSpec>[..._baseSteps(), _saldo(4200)]);
      expect(find.textContaining('Перемещения'), findsNothing);
    });
  });
}
