// Экран отчёта: замечания сверщика «visual» к таблице, карточкам телефона и
// плиткам (шапка рвала слова, цвета со знаком и пометок с низким
// контрастом, карточки дней от старых к новым, «0 сом» у возвратов без
// разбивки, плитки ряда разной высоты, «ещё идёт» не того цвета).
import 'dart:math' as math;

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/features/desktop/desktop_install.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart'
    show kUnallocatedRefundKey;
import 'package:cadmir/features/finance/presentation/overview/time_charts.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child, {double width = 1000, double height = 900}) =>
    MaterialApp(
      theme: KozTheme.light(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, height: height, child: child),
        ),
      ),
    );

Future<void> _size(WidgetTester tester, double w, double h) async {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Color _colorOf(WidgetTester tester, Finder f) {
  final p = tester.renderObject<RenderParagraph>(f);
  return p.text.style!.color!;
}

void main() {
  // ── Шапка таблицы не рвёт слово ────────────────────────────────────────
  // Сверщик: «Количеств/о», «Корректировк/и, сом» — ширина колонки шла
  // только от её «единиц», а жирная шапка в слово не помещалась.
  testWidgets('шапка: «Количество» на узкой колонке — одной строкой', (
    tester,
  ) async {
    await _size(tester, 1000, 900);
    const data = ReportData(
      columns: <ReportColumn>[
        ReportColumn('name', 'Услуга', primary: true),
        ReportColumn(
          'qty',
          'Количество',
          type: ReportValueType.number,
          summable: true,
          width: 7,
        ),
        ReportColumn(
          'corr',
          'Корректировки, сом',
          type: ReportValueType.money,
          summable: true,
          width: 7,
        ),
      ],
      rows: <ReportRow>[
        ReportRow(
          id: 'a',
          values: <String, Object?>{'name': 'УЗИ', 'qty': 3, 'corr': -50},
        ),
      ],
    );
    await tester.pumpWidget(
      _app(
        ReportTableView(
          table: buildReportTable(data, const ReportViewState()),
          onSort: (_) {},
          onRowTap: (_) {},
        ),
      ),
    );
    for (final word in <String>['Количество', 'Корректировки, сом']) {
      final para = tester.renderObject<RenderParagraph>(find.text(word));
      // Каждый символ — своей рамкой; новая строка начинается только после
      // пробела, а не посреди слова.
      double? prevTop;
      for (var i = 0; i < word.length; i++) {
        final boxes = para.getBoxesForSelection(
          TextSelection(baseOffset: i, extentOffset: i + 1),
        );
        if (boxes.isEmpty) continue;
        final top = boxes.first.top;
        if (prevTop != null && (top - prevTop).abs() > 1) {
          expect(
            word[i - 1],
            ' ',
            reason: '«$word» рвётся посреди слова перед «${word.substring(i)}»',
          );
        }
        prevTop = top;
      }
    }
    // Значение со знаком — цветом с контрастом не ниже 4,5:1.
    final neg = find.text('−50').first;
    expect(
      _contrast(_colorOf(tester, neg), Colors.white),
      greaterThanOrEqualTo(4.5),
    );
  });

  // ── Пометки строк — читаемым цветом ────────────────────────────────────
  testWidgets('пометка строки — контраст не ниже 4,5:1 к своему фону', (
    tester,
  ) async {
    await _size(tester, 390, 900);
    const data = ReportData(
      columns: <ReportColumn>[
        ReportColumn('name', 'Смена', primary: true),
        ReportColumn(
          'sum',
          'Сумма, сом',
          type: ReportValueType.money,
          summable: true,
        ),
      ],
      rows: <ReportRow>[
        ReportRow(
          id: 'a',
          values: <String, Object?>{'name': 'Смена 1', 'sum': 100},
          marks: <String>['закрыта до появления снимка'],
        ),
      ],
    );
    await tester.pumpWidget(
      _app(
        width: 390,
        ReportCardsView(
          table: buildReportTable(data, const ReportViewState()),
          onRowTap: (_) {},
        ),
      ),
    );
    final f = find.text('закрыта до появления снимка');
    expect(f, findsWidgets);
    final color = _colorOf(tester, f.first);
    expect(
      _contrast(color, const Color(0xFFFFF4E2)),
      greaterThanOrEqualTo(4.5),
      reason: 'цвет $color',
    );
  });

  // ── Карточки телефона ──────────────────────────────────────────────────
  group('карточки телефона', () {
    const dayCols = <ReportColumn>[
      ReportColumn('period', 'День', type: ReportValueType.date, primary: true),
      ReportColumn(
        'net',
        'Чистые поступления, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      ReportColumn(
        'received',
        'Поступило, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    ];
    ReportRow day(String iso, num v) => ReportRow(
      id: iso,
      values: <String, Object?>{'period': iso, 'net': v, 'received': v},
    );

    testWidgets('дни — от свежих к старым, сегодня подписан', (tester) async {
      await _size(tester, 390, 900);
      final data = ReportData(
        columns: dayCols,
        rows: <ReportRow>[
          day('2026-12-01', 100),
          day('2026-12-02', 200),
          day('2026-12-03', 300),
        ],
      );
      await tester.pumpWidget(
        _app(
          width: 390,
          ReportCardsView(
            table: buildReportTable(data, const ReportViewState()),
            onRowTap: (_) {},
            summary: reportCardSummaryFor('income'),
            todayIso: '2026-12-03',
          ),
        ),
      );
      final today = find.textContaining('03.12.2026 · сегодня');
      expect(today, findsOneWidget);
      final first = tester.getTopLeft(today).dy;
      final older = tester.getTopLeft(find.text('01.12.2026')).dy;
      expect(first, lessThan(older), reason: 'свежий день — сверху');
    });

    testWidgets('явная сортировка пользователя не переворачивается', (
      tester,
    ) async {
      await _size(tester, 390, 900);
      final data = ReportData(
        columns: dayCols,
        rows: <ReportRow>[day('2026-12-01', 100), day('2026-12-02', 200)],
      );
      await tester.pumpWidget(
        _app(
          width: 390,
          ReportCardsView(
            table: buildReportTable(
              data,
              const ReportViewState(sortKey: 'period'),
            ),
            onRowTap: (_) {},
            summary: reportCardSummaryFor('income'),
            todayIso: '2026-12-03',
          ),
        ),
      );
      expect(
        tester.getTopLeft(find.text('01.12.2026')).dy,
        lessThan(tester.getTopLeft(find.text('02.12.2026')).dy),
      );
    });

    testWidgets('«Возвраты без разбивки» — справа сумма возвратов, не 0', (
      tester,
    ) async {
      await _size(tester, 390, 900);
      const data = ReportData(
        columns: <ReportColumn>[
          ReportColumn('name', 'Исполнитель', primary: true),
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
        ],
        rows: <ReportRow>[
          ReportRow(
            id: kUnallocatedRefundKey,
            values: <String, Object?>{
              'name': 'Возвраты без разбивки',
              'accrued': 0,
              'refunds': 1800,
            },
          ),
        ],
      );
      await tester.pumpWidget(
        _app(
          width: 390,
          ReportCardsView(
            table: buildReportTable(data, const ReportViewState()),
            onRowTap: (_) {},
            summary: reportCardSummaryFor('performers'),
          ),
        ),
      );
      // Разряды — неразрывным пробелом (формат «ru»).
      expect(find.textContaining(RegExp(r'^−1\s800 сом$')), findsOneWidget);
      expect(find.text('0 сом'), findsNothing);
    });

    testWidgets('раскрытая карточка: подпись без «, сом», если он у числа', (
      tester,
    ) async {
      await _size(tester, 390, 900);
      final data = ReportData(
        columns: dayCols,
        rows: <ReportRow>[day('2026-12-02', 59500)],
      );
      await tester.pumpWidget(
        _app(
          width: 390,
          ReportCardsView(
            table: buildReportTable(data, const ReportViewState()),
            onRowTap: (_) {},
            summary: reportCardSummaryFor('income'),
          ),
        ),
      );
      await tester.tap(find.text('02.12.2026'));
      await tester.pumpAndSettle();
      expect(find.text('Поступило, сом'), findsNothing);
      expect(find.text('Поступило'), findsWidgets);
    });
  });

  // ── Плитки ряда — одной высоты ─────────────────────────────────────────
  testWidgets('плитки одного ряда — одной высоты (главная — своей)', (
    tester,
  ) async {
    await _size(tester, 1440, 900);
    const visual = ReportVisual(
      hero: ReportFigureSpec(label: 'Чистые', value: 9000),
      stats: <ReportFigureSpec>[
        ReportFigureSpec(label: 'Поступило', value: 10000),
        ReportFigureSpec(
          label: 'Начислено',
          value: 11000,
          sub: 'в т. ч. счетами в долг 2 000 — длинное пояснение в две строки',
        ),
        ReportFigureSpec(label: 'Возвраты', value: 1000),
        ReportFigureSpec(label: 'Средний чек', value: 2896, sub: 'прямые'),
      ],
    );
    await tester.pumpWidget(
      _app(
        width: 1400,
        const SingleChildScrollView(
          child: ReportFiguresView(visual: visual, summary: <ReportFigure>[]),
        ),
      ),
    );
    final heights = <double>{
      for (final e in find.byType(StatTile).evaluate())
        tester.getSize(find.byWidget(e.widget)).height,
    };
    expect(heights, hasLength(1), reason: '$heights');
  });

  // ── «Ещё идёт» — цветом нарисованного ряда и только если нарисован ─────
  group('легенда «ещё идёт»', () {
    Future<List<ChartLegendItem>> legendOf(
      WidgetTester tester,
      List<num?> today,
    ) async {
      await _size(tester, 1000, 900);
      final chart = ReportChart(
        id: 'x',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'x',
            title: 'Поступило по дням',
            spec: TimeColumnsSpec(
              unit: ReportTimeUnit.day,
              above: const <ReportSeries>[
                ReportSeries('a', 'Иванова', ChartTone.cat5),
                ReportSeries('b', 'Токтосунова', ChartTone.cat8),
              ],
              slots: <ColumnSlotSpec>[
                const ColumnSlotSpec(
                  key: '2026-12-02',
                  axisLabel: '02.12',
                  title: '02.12',
                  above: <num?>[100, 50],
                ),
                ColumnSlotSpec(
                  key: '2026-12-03',
                  axisLabel: 'сегодня',
                  title: '03.12',
                  above: today,
                  running: true,
                ),
              ],
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: ReportChartView(
              chart: chart,
              prefs: const ReportVisualPrefs(),
              onPrefs: (_) {},
              onDrill: (_) {},
            ),
          ),
        ),
      );
      return tester.widget<ChartLegend>(find.byType(ChartLegend)).items;
    }

    testWidgets('сегодня ноль — пункта нет', (tester) async {
      final items = await legendOf(tester, const <num?>[0, 0]);
      expect(items.where((i) => i.kind == ChartLegendKind.running), isEmpty);
    });

    testWidgets('сегодня один ряд — его цвет', (tester) async {
      final items = await legendOf(tester, const <num?>[0, 70]);
      final run = items.singleWhere((i) => i.kind == ChartLegendKind.running);
      expect(run.color, ChartHex.categorical[7]);
    });
  });

  // ── Переключатель вариантов на телефоне не режет подписи ───────────────
  // Сверщик: «Возвраты» на 390 px — «Кто оформ…».
  testWidgets('телефон: три варианта — подписи целиком (листается вбок)', (
    tester,
  ) async {
    await _size(tester, 390, 900);
    ReportChartVariant variant(String label) => ReportChartVariant(
      label: label,
      title: 'Возвраты',
      spec: const SegmentsSpec(segments: <SegmentSpec>[]),
    );
    await tester.pumpWidget(
      _app(
        width: 360,
        SingleChildScrollView(
          child: ReportChartView(
            chart: ReportChart(
              id: 'refunds',
              variants: <ReportChartVariant>[
                variant('Виды возвратов'),
                variant('По дням'),
                variant('Кто оформил'),
              ],
            ),
            prefs: const ReportVisualPrefs(),
            onPrefs: (_) {},
            onDrill: (_) {},
            compact: true,
          ),
        ),
      ),
    );
    for (final t in <String>['Виды возвратов', 'По дням', 'Кто оформил']) {
      final para = tester.renderObject<RenderParagraph>(find.text(t));
      expect(para.didExceedMaxLines, isFalse, reason: '«$t» обрезана');
    }
    expect(tester.takeException(), isNull);
  });

  // ── «Листайте влево» — ровно тогда, когда график листается ─────────────
  // Сверщик: подпись считала ось постоянной 34/48 px, а график меряет её
  // по подписям делений: у границы график листался, а подсказки не было.
  testWidgets('подсказка «листайте» совпадает с прокруткой графика', (
    tester,
  ) async {
    await _size(tester, 390, 1200);
    for (var n = 8; n <= 14; n++) {
      final chart = ReportChart(
        id: 'm$n',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'x',
            title: 'По месяцам',
            spec: TimeColumnsSpec(
              unit: ReportTimeUnit.month,
              above: const <ReportSeries>[
                ReportSeries('in', 'Пришло', ChartTone.income),
              ],
              below: const <ReportSeries>[
                ReportSeries('out', 'Ушло', ChartTone.expense),
              ],
              slots: <ColumnSlotSpec>[
                for (var i = 0; i < n; i++)
                  ColumnSlotSpec(
                    key: 'k$i',
                    axisLabel: 'м$i',
                    title: 'м$i',
                    above: const <num?>[20000],
                    below: <num?>[i == 2 ? 140000 : 1000],
                  ),
              ],
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        _app(
          width: 390,
          height: 1200,
          SingleChildScrollView(
            child: ReportChartView(
              key: ValueKey<int>(n),
              chart: chart,
              prefs: const ReportVisualPrefs(),
              onPrefs: (_) {},
              onDrill: (_) {},
              compact: true,
            ),
          ),
        ),
      );
      final scrolls = find
          .descendant(
            of: find.byType(ColumnChart),
            matching: find.byType(SingleChildScrollView),
          )
          .evaluate()
          .isNotEmpty;
      final hint = find
          .textContaining('листайте влево', findRichText: true)
          .evaluate()
          .isNotEmpty;
      expect(
        hint,
        scrolls,
        reason: 'n=$n: прокрутка $scrolls, подсказка $hint',
      );
    }
  });

  // ── «Результат» на «Обзоре»: выноска только при подъёме больше 8 px ────
  // Сверщик: проверка «подпись на своём месте — выноски нет» оставалась
  // зелёной и без порога 8 px; подъём на 1–8 px не был охранён.
  testWidgets('подпись результата поднята на 4 px — выноски нет', (
    tester,
  ) async {
    await _size(tester, 800, 500);
    List<FlowPoint> points(num neighbour) => <FlowPoint>[
      const FlowPoint(label: '1', net: 100000, expenses: 0, result: 100000),
      for (var i = 2; i <= 18; i++)
        FlowPoint(label: '$i', net: 1000, expenses: 0, result: 1000),
      // Сосед без точки результата: поднимать подпись может только его
      // столбец.
      FlowPoint(label: '19', net: neighbour, expenses: 0, result: null),
      const FlowPoint(label: '20', net: 5000, expenses: 0, result: 5000),
    ];
    Future<Rect> pumpWith(num neighbour) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600,
                child: FlowColumnChart(
                  key: ValueKey<num>(neighbour),
                  points: points(neighbour),
                  onTap: (_, _) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getRect(find.text('+5 тыс'));
    }

    final natural = await pumpWith(1000);
    final chartTop = tester.getTopLeft(find.byType(FlowColumnChart)).dy;
    // Шкала 0…100 000 на высоте области 260 − 22 − 24: верх соседнего
    // столбца — на 1 px выше низа подписи.
    const plotH = 260 - ColumnChart.topPad - ColumnChart.axisBand;
    final bottom = natural.bottom - chartTop - ColumnChart.topPad;
    final v = 100000 * (1 - (bottom - 1) / plotH);
    final lifted = await pumpWith(v);
    expect(natural.top - lifted.top, closeTo(4, 0.6));
    expect(find.byKey(const ValueKey<String>('flow-leader')), findsNothing);
  });

  // ── Жирность заголовка — осью шрифта, а не только fontWeight ───────────
  // Сверщик «regression»: стили темы теперь несут ось wght, и copyWith(
  // fontWeight: w700) у заголовка листа оставлял ось родителя (800).
  testWidgets('лист «Цадмир на рабочем столе»: заголовок — ось 700', (
    tester,
  ) async {
    await _size(tester, 360, 900);
    await tester.pumpWidget(
      MaterialApp(
        theme: KozTheme.light(),
        home: const Scaffold(
          body: DesktopInstallSheet(
            environment: DesktopInstallContext(
              isWeb: true,
              isWindows: true,
              inAppWindow: false,
            ),
          ),
        ),
      ),
    );
    final title = tester.widget<Text>(find.text('Цадмир на рабочем столе'));
    final axis = title.style?.fontVariations
        ?.where((v) => v.axis == 'wght')
        .map((v) => v.value)
        .toList();
    expect(axis, <double>[700]);
    expect(tester.takeException(), isNull);
  });

  // ── «Результат» на «Обзоре» реагирует на касание, как соседний график ──
  // Сверщик «regression»: ColumnChart выбирал столбец первым касанием и
  // открывал операции через «Подробнее ›», а FlowColumnChart рядом сразу
  // открывал операции.
  testWidgets('касание: подсказка с «Подробнее ›», операции — по ней', (
    tester,
  ) async {
    await _size(tester, 800, 500);
    final opened = <(int, FlowPart)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              child: FlowColumnChart(
                points: const <FlowPoint>[
                  FlowPoint(
                    label: '1',
                    net: 5000,
                    expenses: 1000,
                    result: 4000,
                  ),
                  FlowPoint(label: '2', net: 7000, expenses: 0, result: 7000),
                ],
                onTap: (i, part) => opened.add((i, part)),
                tipOf: (i) => ChartTip('день ${i + 1}', const <ChartTipLine>[
                  ChartTipLine('результат'),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
    final chart = tester.getRect(find.byType(FlowColumnChart));
    final at = Offset(chart.right - 40, chart.top + 150);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(opened, isEmpty, reason: 'касание открыло операции сразу');
    expect(find.text('день 2'), findsOneWidget);
    await tester.tap(find.text(ColumnChart.moreLabel));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(opened.single.$1, 1);
    // Мышь — щелчок открывает сразу.
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(opened, hasLength(2));
  });
}
