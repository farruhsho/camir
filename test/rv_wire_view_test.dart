import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Представление отчёта рисует новые возможности набора `core/charts`:
/// штриховку перемещений, вторую строку под столбцом, расходящиеся полосы,
/// малые графики, легенды уровней и леденцов, знак корректировки в «мосте»,
/// период главной цифры на телефоне, приглушённую цифру «не в итогах».
///
/// ЗАЧЕМ. Набор научился этому раньше отчётов, и проверки набора зеленели,
/// а на экране отчёта ничего не менялось: изъятия оставались сплошным серым
/// «Прочие», у «наличных в ящике» не было в легенде отрезка, пустое кольцо
/// «не пересчитана» не объяснялось. Здесь проверяется именно проводка — что
/// экран отчёта отдаёт набору то, что построила модель.

Widget _host(Widget child, {double width = 1000, bool dark = false}) =>
    MaterialApp(
      theme: dark ? KozTheme.dark() : KozTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );

/// Показать [child] шириной [width] на поверхности той же ширины: иначе
/// тестовое окно 800 px молча сужает «широкий экран».
Future<void> _show(
  WidgetTester tester,
  Widget child, {
  double width = 1000,
  bool dark = false,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_host(child, width: width, dark: dark));
  await tester.pumpAndSettle();
}

ReportChartView _view(
  ReportChartSpec spec, {
  bool compact = false,
  void Function(String id)? onDrill,
  String? footer,
  List<ReportChartNote> notes = const <ReportChartNote>[],
}) => ReportChartView(
  chart: ReportChart(
    id: 'x',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Вид',
        title: 'График',
        spec: spec,
        footer: footer,
        notes: notes,
      ),
    ],
  ),
  prefs: const ReportVisualPrefs(),
  onPrefs: (_) {},
  onDrill: onDrill ?? (_) {},
  compact: compact,
);

List<ChartLegendItem> _legend(WidgetTester tester) =>
    tester.widget<ChartLegend>(find.byType(ChartLegend).first).items;

ColumnChartPainter _painter(WidgetTester tester) =>
    tester
            .widget<CustomPaint>(
              find
                  .descendant(
                    of: find.byType(ColumnChart),
                    matching: find.byType(CustomPaint),
                  )
                  .first,
            )
            .painter!
        as ColumnChartPainter;

ColumnSlotSpec _slot(
  String key,
  List<num?> above,
  List<num?> below, {
  String? sublabel,
}) => ColumnSlotSpec(
  key: key,
  axisLabel: key,
  title: key,
  above: above,
  below: below,
  sublabel: sublabel,
);

void main() {
  // ── 1. Перемещения на графике «По дням» ──────────────────────────────────
  group('перемещения «По дням»', () {
    const move = 'Перемещения (изъятия, внесения)';
    TimeColumnsSpec spec() => TimeColumnsSpec(
      unit: ReportTimeUnit.day,
      above: const <ReportSeries>[
        ReportSeries('received', 'Поступило', ChartTone.income),
        ReportSeries('deposits', move, ChartTone.other, move: true),
      ],
      below: const <ReportSeries>[
        ReportSeries('expenses', 'Расходы', ChartTone.expense),
        ReportSeries('withdrawals', move, ChartTone.other, move: true),
      ],
      slots: <ColumnSlotSpec>[
        _slot('01', <num?>[2000, 500], <num?>[100, 0]),
        _slot('02', <num?>[1500, 0], <num?>[0, 300]),
        _slot('03', <num?>[900, 0], <num?>[150, null]),
      ],
    );

    testWidgets('ряд перемещения — штриховкой «моста», не сплошным', (
      tester,
    ) async {
      await _show(tester, _view(spec()));
      final p = _painter(tester);
      expect(p.above.map((s) => s.style).toList(), <ColumnSeriesStyle>[
        ColumnSeriesStyle.solid,
        ColumnSeriesStyle.move,
      ]);
      expect(p.below.map((s) => s.style).toList(), <ColumnSeriesStyle>[
        ColumnSeriesStyle.solid,
        ColumnSeriesStyle.move,
      ]);
    });

    testWidgets('легенда — один пункт перемещений той же штриховкой', (
      tester,
    ) async {
      await _show(tester, _view(spec()));
      final items = _legend(tester).where((i) => i.label == move).toList();
      expect(items, hasLength(1));
      expect(items.single.kind, ChartLegendKind.move);
      // «—» у неизвестного изъятия — своей штриховкой, не перемещением.
      expect(
        _legend(tester).where((i) => i.kind == ChartLegendKind.unknown),
        hasLength(1),
      );
    });
  });

  // ── 2. Вторая строка под корзиной ────────────────────────────────────────
  testWidgets('корзины: число пациентов второй строкой под столбцом', (
    tester,
  ) async {
    final spec = BucketColumnsSpec(
      above: const <ReportSeries>[
        ReportSeries('a', '0–30 дней', ChartTone.ord1),
        ReportSeries('b', '31–60 дней', ChartTone.ord2),
      ],
      slots: <ColumnSlotSpec>[
        _slot('a', <num?>[41200, 0], const <num?>[], sublabel: '14 пациентов'),
        _slot('b', <num?>[0, 18600], const <num?>[], sublabel: '6 пациентов'),
      ],
    );
    await _show(tester, _view(spec));
    final cols = tester.widget<ColumnChart>(find.byType(ColumnChart)).columns;
    expect(cols.map((c) => c.sublabel).toList(), <String>[
      '14 пациентов',
      '6 пациентов',
    ]);
    expect(tester.takeException(), isNull);
  });

  // ── 5. Легенды уровней и леденцов ────────────────────────────────────────
  group('легенды уровней и леденцов', () {
    LevelRangeSpec level({bool counted = true}) => LevelRangeSpec(
      rangeLabel: 'Остаток от начала к концу смены',
      dotLabel: 'Пересчитано',
      slots: <LevelSlotSpec>[
        for (var i = 0; i < 3; i++)
          LevelSlotSpec(
            key: 's$i',
            axisLabel: '${i + 1}',
            title: 'Смена ${i + 1}',
            from: 1000,
            to: 1500,
            dot: counted ? 1500 : null,
          ),
      ],
    );

    testWidgets('уровни: отрезок — полосой-диапазоном, точка — точкой', (
      tester,
    ) async {
      await _show(tester, _view(level()));
      final items = _legend(tester);
      final range = items.firstWhere(
        (i) => i.label == 'Остаток от начала к концу смены',
      );
      expect(range.kind, ChartLegendKind.rangeBar);
      // «Пересчитано» — одинокая точка без линии: в легенде точка, а не
      // «линия с точкой» (сверщик: метка легенды не совпадала с графиком).
      expect(
        items.firstWhere((i) => i.label == 'Пересчитано').kind,
        ChartLegendKind.point,
      );
      // Два вида меток — подписаны оба (раньше квадрат одного ряда
      // скрывался, и отрезок оставался без подписи).
      expect(ChartLegend.visibleItems(items), contains(range));
      expect(find.text('Остаток от начала к концу смены'), findsOneWidget);
    });

    LollipopSpec lolli({bool unknown = true}) => LollipopSpec(
      seriesKey: 'difference',
      alertLabel: 'Недостача или излишек',
      zeroLabel: 'Сошлось',
      unknownLabel: 'Не пересчитана',
      points: <LollipopPointSpec>[
        const LollipopPointSpec(
          key: 's1',
          axisLabel: '1',
          title: 'Смена 1',
          value: -20,
          alert: true,
        ),
        const LollipopPointSpec(
          key: 's2',
          axisLabel: '2',
          title: 'Смена 2',
          value: 0,
        ),
        LollipopPointSpec(
          key: 's3',
          axisLabel: '3',
          title: 'Смена 3',
          state: unknown ? ReportPointState.unknown : ReportPointState.none,
        ),
      ],
    );

    testWidgets('леденцы: «Не пересчитана» — пустым кольцом в легенде', (
      tester,
    ) async {
      await _show(tester, _view(lolli()));
      final ring = _legend(
        tester,
      ).where((i) => i.label == 'Не пересчитана').toList();
      expect(ring, hasLength(1));
      expect(ring.single.kind, ChartLegendKind.ring);
      expect(find.text('Не пересчитана'), findsOneWidget);
    });

    testWidgets('леденцы без неизвестных — кольца в легенде нет', (
      tester,
    ) async {
      await _show(tester, _view(lolli(unknown: false)));
      expect(find.text('Не пересчитана'), findsNothing);
    });
  });

  // ── 3–4. Расходящиеся полосы ─────────────────────────────────────────────
  group('расходящиеся полосы', () {
    DivergingSpec spec() => const DivergingSpec(
      right: <ReportSeries>[
        ReportSeries('received', 'Поступило', ChartTone.income),
      ],
      left: <ReportSeries>[
        ReportSeries('refunds', 'Возвраты', ChartTone.refunds),
        ReportSeries('expenses', 'Расходы', ChartTone.expense),
      ],
      marker: ReportSeries('result', 'Результат', ChartTone.result),
      rows: <DivergingRowSpec>[
        DivergingRowSpec(
          label: 'Цадмир',
          rowId: 'c1',
          right: <num?>[612400],
          left: <num?>[5200, 148300],
          marker: 458900,
          figures: <DivergingFigureSpec>[
            DivergingFigureSpec('Остаток наличных', 12400),
          ],
        ),
        DivergingRowSpec(
          label: 'Цадмир — Ош',
          rowId: 'c2',
          right: <num?>[301000],
          left: <num?>[0, null],
          figures: <DivergingFigureSpec>[
            DivergingFigureSpec('Остаток наличных', null),
          ],
        ),
      ],
    );

    testWidgets('рисуются набором: строки, цифры текстом, «—» неизвестного', (
      tester,
    ) async {
      String? drilled;
      await _show(
        tester,
        _view(spec(), onDrill: (id) => drilled = id),
        width: 1100,
      );
      final bars = tester.widget<DivergingBars>(find.byType(DivergingBars));
      expect(bars.rows, hasLength(2));
      expect(bars.showLegend, isFalse, reason: 'легенда — у карточки');
      expect(bars.rows[1].left, <num?>[0, null]);
      expect(bars.right.single.color, ChartHex.income);
      expect(bars.marker?.color, ChartHex.result);
      // Остаток — текстом, «—» у неизвестного (не «0»).
      expect(
        find.textContaining('Остаток наличных ${chartMoney(12400)}'),
        findsOneWidget,
      );
      expect(find.textContaining('Остаток наличных —'), findsOneWidget);
      expect(find.text('не менее 0'), findsNothing);
      // Легенда карточки: ряды, точка, штриховка неизвестного.
      final kinds = <String, ChartLegendKind>{
        for (final i in _legend(tester)) i.label: i.kind,
      };
      expect(kinds['Поступило'], ChartLegendKind.swatch);
      expect(kinds['Расходы'], ChartLegendKind.swatch);
      // Результат — одинокая точка без линии: точка, а не «линия с точкой».
      expect(kinds['Результат'], ChartLegendKind.point);
      expect(kinds.values, contains(ChartLegendKind.unknown));
      // Нажатие на строку — расшифровка её строки таблицы.
      await tester.tap(find.text('Цадмир — Ош'));
      await tester.pumpAndSettle();
      expect(drilled, 'c2');
    });

    for (final dark in <bool>[false, true]) {
      testWidgets('телефон${dark ? ', тёмная' : ''} — без переполнения', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await _show(
          tester,
          _view(spec(), compact: true),
          width: 390,
          dark: dark,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(DivergingBars), findsOneWidget);
      });
    }
  });

  // ── 3. Малые графики ─────────────────────────────────────────────────────
  group('малые графики', () {
    SmallMultiplesSpec spec({int panels = 7}) => SmallMultiplesSpec(
      seriesKey: 'received',
      tone: ChartTone.income,
      slots: <CalendarSlot>[
        for (var d = 1; d <= 5; d++)
          CalendarSlot(
            key: '2026-12-0$d',
            axisLabel: '0$d.12',
            title: '0$d.12.2026',
            running: d == 5,
          ),
      ],
      panels: <SmallPanelSpec>[
        for (var i = 0; i < panels; i++)
          SmallPanelSpec(
            key: 'c$i',
            label: 'Клиника $i',
            values: <num?>[
              1000.0 * (panels - i),
              500,
              i == 1 ? null : 0,
              200,
              100,
            ],
          ),
      ],
    );

    testWidgets('общая шкала словами, пять панелей и «Прочие»', (tester) async {
      await _show(tester, _view(spec()), width: 1100);
      final w = tester.widget<SmallMultiples>(find.byType(SmallMultiples));
      expect(w.panels, hasLength(7));
      expect(w.topN, 5);
      expect(w.showLegend, isFalse);
      expect(w.running, <int>{4});
      expect(w.slotLabels.first, '01.12');
      expect(w.color, ChartHex.income);
      expect(find.textContaining('Шкала у всех одна'), findsOneWidget);
      expect(find.text('Прочие (2)'), findsOneWidget);
      // Неизвестное у «Клиники 1» — «не менее» в итоге панели и штриховка
      // «неизвестно» в легенде карточки.
      final kinds = _legend(tester).map((i) => i.kind).toList();
      expect(kinds, contains(ChartLegendKind.unknown));
      expect(kinds, contains(ChartLegendKind.running));
      expect(find.textContaining('не менее'), findsWidgets);
    });

    testWidgets('телефон, тёмная — одна колонка, без переполнения', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _show(tester, _view(spec(), compact: true), width: 390, dark: true);
      expect(tester.takeException(), isNull);
    });
  });

  // ── «Мост»: знак корректировки и штриховка перемещения ──────────────────
  group('«мост»', () {
    WaterfallSpec bridge(num corr) => WaterfallSpec(
      panels: <(String, List<WaterfallStepSpec>)>[
        (
          'Наличные',
          <WaterfallStepSpec>[
            const WaterfallStepSpec(
              'received',
              'Пришло',
              5000,
              ReportWaterfallKind.inflow,
              tone: ChartTone.income,
            ),
            const WaterfallStepSpec(
              'withdrawals',
              'Изъятия',
              -1000,
              ReportWaterfallKind.move,
            ),
            WaterfallStepSpec(
              'corrections',
              'Корректировки',
              corr,
              ReportWaterfallKind.correction,
              tone: ChartTone.cat4,
            ),
            WaterfallStepSpec(
              'saldo',
              'Сальдо',
              4000 + corr,
              ReportWaterfallKind.saldo,
              tone: ChartTone.saldo,
            ),
          ],
        ),
      ],
    );

    testWidgets('корректировка «+50» — со знаком, как в таблице', (
      tester,
    ) async {
      await _show(tester, _view(bridge(50)));
      expect(find.text('+50'), findsOneWidget);
      final steps = tester
          .widget<WaterfallRows>(find.byType(WaterfallRows))
          .steps;
      final corr = steps.firstWhere((s) => s.label == 'Корректировки');
      expect(corr.kind, WaterfallKind.signed);
      expect(corr.color, ChartHex.categorical[3]);
    });

    testWidgets('корректировка «−20» — влево, со знаком минус', (tester) async {
      await _show(tester, _view(bridge(-20)));
      expect(find.text('−20'), findsOneWidget);
    });

    testWidgets('легенда перемещений — штриховка «перемещение»', (
      tester,
    ) async {
      await _show(tester, _view(bridge(50)));
      final m = _legend(
        tester,
      ).firstWhere((i) => i.label.startsWith('Перемещения'));
      expect(m.kind, ChartLegendKind.move);
    });
  });

  // ── Тепловая карта: подсказка клетки ───────────────────────────────────
  testWidgets('тепловая карта: у клетки подсказка из строк модели', (
    tester,
  ) async {
    const spec = HeatSpec(
      seriesKey: 'accrued',
      rows: <String>['Врач 1'],
      columns: <String>['Фиброскан', 'УЗИ'],
      cells: <List<HeatValue?>>[
        <HeatValue?>[
          HeatValue(
            2000,
            rowId: 'd1|fib',
            tip: <ReportTipLine>[
              ReportTipLine('начислено 2 000 сом', strong: true),
              ReportTipLine('услуг 2'),
            ],
          ),
          null,
        ],
      ],
    );
    await _show(tester, _view(spec));
    final grid = tester.widget<HeatGrid>(find.byType(HeatGrid));
    final tip = grid.cells[0][0]!.tip!;
    expect(tip.title, 'Врач 1 × Фиброскан');
    expect(tip.lines.map((l) => l.text).toList(), <String>[
      'начислено 2 000 сом',
      'услуг 2',
    ]);
    expect(
      find.ancestor(of: find.text('2 тыс'), matching: find.byType(Tooltip)),
      findsOneWidget,
    );
  });

  // ── Плитки: период на телефоне, «не в итогах», целый сом ────────────────
  group('плитки', () {
    ReportVisual visual() => const ReportVisual(
      hero: ReportFigureSpec(
        label: 'Чистые поступления',
        value: 607200,
        period: '30 дней',
      ),
      stats: <ReportFigureSpec>[
        ReportFigureSpec(label: 'Поступило', value: 612400),
        ReportFigureSpec(
          label: 'Средний чек',
          value: 2896.2,
          whole: true,
          scope: 'вся клиника, без отбора',
        ),
        ReportFigureSpec(
          label: 'Сторнировано',
          value: 999,
          muted: true,
          sub: 'не в итогах — деньги не тратились',
        ),
      ],
    );

    Widget figures({required bool compact}) => ReportFiguresView(
      visual: visual(),
      summary: const <ReportFigure>[],
      compact: compact,
    );

    testWidgets('телефон: главная цифра подписана периодом', (tester) async {
      await _show(tester, figures(compact: true), width: 390);
      expect(
        tester.widget<HeroFigureTile>(find.byType(HeroFigureTile)).label,
        'Чистые поступления · 30 дней',
      );
    });

    testWidgets('широкий экран: подпись главной цифры прежняя', (tester) async {
      await _show(tester, figures(compact: false), width: 1280);
      expect(
        tester.widget<HeroFigureTile>(find.byType(HeroFigureTile)).label,
        'Чистые поступления',
      );
    });

    for (final compact in <bool>[false, true]) {
      testWidgets('«Сторнировано» — приглушённым чипом, не плиткой '
          '(${compact ? 'телефон' : 'широко'})', (tester) async {
        await _show(
          tester,
          figures(compact: compact),
          width: compact ? 390 : 1280,
        );
        final chip = find.ancestor(
          of: find.text('Сторнировано'),
          matching: find.byType(FigureChip),
        );
        expect(chip, findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Сторнировано'),
            matching: find.byType(StatTile),
          ),
          findsNothing,
        );
        expect(tester.widget<FigureChip>(chip).scope, contains('не в итогах'));
      });
    }

    testWidgets('«Средний чек» — целым сомом', (tester) async {
      await _show(tester, figures(compact: false), width: 1280);
      expect(find.textContaining(chartMoney(2896)), findsWidgets);
      expect(find.textContaining(chartMoney(2896.2)), findsNothing);
    });
  });
}
