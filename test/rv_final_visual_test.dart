// Графики: замечания финальной сверки после переделки. Каждая проверка
// падала на прежнем коде по своей причине: закреплённая подсказка в
// прокрутке резалась окном (и «Подробнее ›» было не нажать), полоса
// действия свисала ниже графика и не принимала касание, шкала уровней смен
// без предела делений, янтарный «не менее» на полосе итога телефона.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/presentation/overview/time_charts.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child, {double width = 800, double scale = 1.0}) =>
    MaterialApp(
      theme: KozTheme.light(),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

void _size(WidgetTester tester, [Size size = const Size(1200, 900)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

ChartTip _tip(int i) => ChartTip('Пятница, ${i + 1} ноября', <ChartTipLine>[
  const ChartTipLine(
    'поступило 12 400 сом',
    strong: true,
    swatch: ChartHex.income,
  ),
  const ChartTipLine('возвраты −1 200 сом', swatch: ChartHex.refunds),
]);

Rect _view(WidgetTester tester, Type chart) => tester.getRect(
  find.descendant(
    of: find.byType(chart),
    matching: find.byType(SingleChildScrollView),
  ),
);

/// Глобальные центры столбцов — по рамке CustomPaint содержимого.
List<double> _centers(WidgetTester tester, int n) {
  final cp = find
      .descendant(
        of: find.byType(ColumnChart),
        matching: find.byType(CustomPaint),
      )
      .first;
  final painter = tester.widget<CustomPaint>(cp).painter! as ColumnChartPainter;
  final r = tester.getRect(cp);
  return <double>[for (var i = 0; i < n; i++) r.left + painter.geo.x(i)];
}

void _expectInside(Rect box, Rect view) {
  expect(
    box.left >= view.left - 0.5 && box.right <= view.right + 0.5,
    isTrue,
    reason: 'подсказка $box режется окном $view',
  );
}

ColumnChart _columns31(List<int> opened, {int n = 31}) => ColumnChart(
  series: const <ColumnSeries>[ColumnSeries('Поступило', ChartHex.income)],
  height: 196,
  minSlot: 26,
  columns: <ColumnDatum>[
    for (var i = 0; i < n; i++)
      ColumnDatum(label: '${i + 1}.11', above: <num?>[8000 + (i % 5) * 2500]),
  ],
  tipOf: _tip,
  onTap: opened.add,
);

// ── R-1: harness экрана отчётов ──────────────────────────────────────────
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);
  final AuthUser user;
  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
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

double _lum(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final x = _lum(a);
  final y = _lum(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// Тексты Manrope / Golos, у которых вес (`fontWeight`) не совпадает с осью
/// `wght` переменного шрифта: стиль слит по всему дереву TextSpan.
List<String> _axisMismatches(WidgetTester tester) {
  final out = <String>[];
  for (final e in find.byType(RichText).evaluate()) {
    final ro = e.renderObject! as RenderParagraph;
    void walk(InlineSpan span, TextStyle? inherited) {
      final s = inherited == null ? span.style : inherited.merge(span.style);
      if (span is TextSpan) {
        final fam = s?.fontFamily;
        final w = s?.fontWeight;
        final text = span.text ?? '';
        if ((fam == 'Manrope' || fam == 'Golos Text') &&
            w != null &&
            text.trim().isNotEmpty) {
          final axes = (s!.fontVariations ?? const <FontVariation>[])
              .where((v) => v.axis == 'wght')
              .toList();
          final a = axes.isEmpty
              ? (fam == 'Manrope' ? 200.0 : 400.0)
              : axes.last.value;
          if (a != w.value.toDouble()) {
            out.add('«$text» $fam fontWeight ${w.value}, ось $a');
          }
        }
        for (final c in span.children ?? const <InlineSpan>[]) {
          walk(c, s);
        }
      }
    }

    walk(ro.text, null);
  }
  return out;
}

const ReportData _axisData = ReportData(
  columns: <ReportColumn>[
    ReportColumn('name', 'Услуга', primary: true),
    ReportColumn('g', 'Группа', groupable: true),
    ReportColumn(
      'sum',
      'Сумма, сом',
      type: ReportValueType.money,
      summable: true,
      signed: true,
    ),
  ],
  rows: <ReportRow>[
    ReportRow(
      id: 'a',
      values: <String, Object?>{'name': 'УЗИ', 'g': 'А', 'sum': -50},
      marks: <String>['пометка'],
    ),
    ReportRow(
      id: 'b',
      values: <String, Object?>{'name': 'ОАК', 'g': 'Б', 'sum': 70},
    ),
  ],
);

void main() {
  // ── V-1. Подсказка в прокрутке — в видимом окне ────────────────────────
  group('прокрутка: закреплённая подсказка не режется окном', () {
    testWidgets('ColumnChart, 31 столбец, 360 px: левый край окна', (
      tester,
    ) async {
      _size(tester, const Size(400, 900));
      final opened = <int>[];
      const n = 31;
      await tester.pumpWidget(_host(width: 360, _columns31(opened)));
      await tester.pumpAndSettle();
      final view = _view(tester, ColumnChart);
      final xs = _centers(tester, n);
      final first = xs.indexWhere((x) => x >= view.left + 13);
      await tester.tapAt(
        Offset(xs[first], view.top + 120),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      _expectInside(tester.getRect(find.byType(ChartTooltipBox)), view);
      final more = tester.getRect(find.text(ColumnChart.moreLabel));
      _expectInside(more, view);
      await tester.tapAt(more.center);
      await tester.pumpAndSettle();
      expect(opened, <int>[first]);
    });

    testWidgets('ColumnChart: после прокрутки — правый край окна', (
      tester,
    ) async {
      _size(tester, const Size(400, 900));
      final opened = <int>[];
      const n = 31;
      await tester.pumpWidget(_host(width: 360, _columns31(opened)));
      await tester.pumpAndSettle();
      final view = _view(tester, ColumnChart);
      await tester.drag(
        find.descendant(
          of: find.byType(ColumnChart),
          matching: find.byType(SingleChildScrollView),
        ),
        const Offset(200, 0),
      );
      await tester.pumpAndSettle();
      final xs = _centers(tester, n);
      final last = xs.lastIndexWhere((x) => x <= view.right - 13);
      await tester.tapAt(
        Offset(xs[last], view.top + 120),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      _expectInside(tester.getRect(find.byType(ChartTooltipBox)), view);
      final more = tester.getRect(find.text(ColumnChart.moreLabel));
      await tester.tapAt(more.center);
      await tester.pumpAndSettle();
      expect(opened, <int>[last]);
    });

    testWidgets('FlowColumnChart, 30 точек, 330 px: левый край окна', (
      tester,
    ) async {
      _size(tester, const Size(400, 900));
      const n = 30;
      final opened = <int>[];
      await tester.pumpWidget(
        _host(
          width: 330,
          FlowColumnChart(
            points: <FlowPoint>[
              for (var i = 0; i < n; i++)
                FlowPoint(
                  label: '${i + 1}.11',
                  net: 9000 + (i % 4) * 1000,
                  expenses: 3000,
                  result: 6000 + (i % 4) * 1000,
                ),
            ],
            tipOf: _tip,
            onTap: (i, part) => opened.add(i),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final view = _view(tester, FlowColumnChart);
      await tester.tapAt(
        Offset(view.left + 12, view.top + 80),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      _expectInside(tester.getRect(find.byType(ChartTooltipBox)), view);
      final more = tester.getRect(find.text(ColumnChart.moreLabel));
      await tester.tapAt(more.center);
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
    });
  });

  // ── R-3. «Обзор»: прокрутка пропала и вернулась — подписи не режутся ───
  // Сдвиг брался из уведомлений прокрутки: 30 дней → 7 → 30, новая
  // прокрутка на нуле без уведомления, и проверка края брала старый сдвиг —
  // подпись у края окна рисовалась обрубком.
  testWidgets('FlowColumnChart: 30 → 5 → 30 после листания — подписи целые', (
    tester,
  ) async {
    _size(tester, const Size(400, 900));
    Widget chart(int n) => _host(
      width: 330,
      FlowColumnChart(
        key: const ValueKey<String>('one'),
        points: <FlowPoint>[
          for (var i = 0; i < n; i++)
            FlowPoint(
              label: 'x${(i + 10).toString().padLeft(2, '0')}.11',
              net: 9000 + (i % 4) * 1000,
              expenses: 3000,
              result: 6000 + (i % 4) * 1000,
            ),
        ],
        onTap: (i, part) {},
      ),
    );
    final scroller = find.descendant(
      of: find.byType(FlowColumnChart),
      matching: find.byType(SingleChildScrollView),
    );
    for (var n = 26; n <= 33; n++) {
      await tester.pumpWidget(chart(n));
      await tester.pumpAndSettle();
      await tester.drag(scroller, const Offset(137, 0));
      await tester.pumpAndSettle();
      await tester.pumpWidget(chart(5));
      await tester.pumpAndSettle();
      expect(scroller, findsNothing);
      await tester.pumpWidget(chart(n));
      await tester.pumpAndSettle();
      final view = tester.getRect(scroller);
      for (final e in find.textContaining(RegExp(r'^x\d')).evaluate()) {
        final f = find.byWidget(e.widget);
        final box = tester.getRect(f);
        final w = tester
            .renderObject<RenderParagraph>(f)
            .getMaxIntrinsicWidth(double.infinity);
        final ink = Rect.fromCenter(
          center: box.center,
          width: w,
          height: box.height,
        );
        if (ink.right <= view.left || ink.left >= view.right) continue;
        expect(
          ink.left >= view.left - 0.5 && ink.right <= view.right + 0.5,
          isTrue,
          reason: 'n=$n: «${(e.widget as Text).data}» $ink режется окном $view',
        );
      }
    }
  });

  // ── R-2. «Подробнее ›» в границах графика ─────────────────────────────
  group('длинная подсказка: «Подробнее ›» не свисает ниже графика', () {
    ChartTip long(int i) => ChartTip('03.12.2026, среда', <ChartTipLine>[
      for (var k = 0; k < 8; k++)
        ChartTipLine(
          'те же дни прошлого месяца: 98 000 сом (+31 %) · строка $k',
          strong: k == 0,
        ),
    ]);

    testWidgets('ColumnChart 196 px, 8 строк', (tester) async {
      _size(tester, const Size(400, 900));
      var opened = 0;
      var below = 0;
      await tester.pumpWidget(
        _host(
          width: 360,
          Column(
            children: [
              ColumnChart(
                series: const <ColumnSeries>[
                  ColumnSeries('Поступило', ChartHex.income),
                ],
                columns: <ColumnDatum>[
                  for (var i = 0; i < 7; i++)
                    ColumnDatum(
                      label: '${i + 1}.12',
                      above: <num?>[1000 + i * 300],
                    ),
                ],
                height: 196,
                tipOf: long,
                onTap: (_) => opened++,
              ),
              SizedBox(
                height: 300,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => below++,
                  child: const Text('ниже графика'),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chart = tester.getRect(find.byType(ColumnChart));
      await tester.tapAt(
        Offset(chart.right - 20, chart.center.dy),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      final more = tester.getRect(find.text(ColumnChart.moreLabel));
      expect(more.bottom, lessThanOrEqualTo(chart.bottom + 0.5));
      await tester.tapAt(more.center, kind: ui.PointerDeviceKind.touch);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(below, 0);
    });

    testWidgets('FlowColumnChart 190 px, 8 строк', (tester) async {
      _size(tester, const Size(400, 900));
      final opened = <int>[];
      await tester.pumpWidget(
        _host(
          width: 360,
          FlowColumnChart(
            height: 190,
            points: <FlowPoint>[
              for (var i = 0; i < 7; i++)
                FlowPoint(
                  label: '${i + 1}.12',
                  net: 9000 + i * 300,
                  expenses: 3000,
                  result: 6000 + i * 300,
                ),
            ],
            tipOf: long,
            onTap: (i, part) => opened.add(i),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chart = tester.getRect(find.byType(FlowColumnChart));
      await tester.tapAt(
        Offset(chart.right - 20, chart.top + 60),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      final more = tester.getRect(find.text(ColumnChart.moreLabel));
      expect(more.bottom, lessThanOrEqualTo(chart.bottom + 0.5));
      await tester.tapAt(more.center, kind: ui.PointerDeviceKind.touch);
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
    });

    testWidgets('короткая подсказка — как раньше, все строки видны', (
      tester,
    ) async {
      _size(tester, const Size(400, 900));
      await tester.pumpWidget(_host(width: 360, _columns31(<int>[], n: 7)));
      await tester.pumpAndSettle();
      final chart = tester.getRect(find.byType(ColumnChart));
      await tester.tapAt(
        Offset(chart.right - 20, chart.center.dy),
        kind: ui.PointerDeviceKind.touch,
      );
      await tester.pumpAndSettle();
      expect(find.text('возвраты −1 200 сом'), findsOneWidget);
      // Короткая подсказка помещается целиком: прокручивать внутри нечего.
      for (final e
          in find
              .descendant(
                of: find.byType(ChartTooltipBox),
                matching: find.byType(Scrollable),
              )
              .evaluate()) {
        final pos = (e as StatefulElement).state as ScrollableState;
        expect(pos.position.maxScrollExtent, 0);
      }
    });
  });

  // ── V-2. Шкала уровней смен: не больше 6 делений ────────────────────────
  group('уровни смен: глубокий минус не плодит деления', () {
    test('scaleOf: 18 000 … −127 000 — не больше 6 делений', () {
      final s = LevelRangeChart.scaleOf(const <LevelDatum>[
        LevelDatum(label: 'a', from: 18000, to: 12000),
        LevelDatum(label: 'b', from: 5000, to: -127000),
      ]);
      expect(s.ticks.length, lessThanOrEqualTo(6));
      expect(s.ticks.first, lessThanOrEqualTo(-127000));
      expect(s.ticks.last, greaterThanOrEqualTo(18000));
    });

    test('только плюс — шкала прежняя', () {
      const data = <LevelDatum>[
        LevelDatum(label: 'a', from: 1000, to: 18000),
        LevelDatum(label: 'b', from: 2000, to: 12000),
      ];
      final s = LevelRangeChart.scaleOf(data);
      final old = ChartScale.of(0, 18000);
      expect(s.ticks, old.ticks);
    });

    testWidgets('300 px, ×1,3: подписи оси не налезают', (tester) async {
      _size(tester);
      const data = <LevelDatum>[
        LevelDatum(label: '01.12', from: 20000, to: 15000, dot: 15000),
        LevelDatum(label: '02.12', from: 0, to: -40000),
      ];
      await tester.pumpWidget(
        _host(
          width: 300,
          scale: 1.3,
          const LevelRangeChart(
            color: ChartHex.income,
            height: 200,
            minSlot: 26,
            data: data,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rects = <Rect>[];
      for (final t in LevelRangeChart.scaleOf(data).ticks) {
        final f = find.descendant(
          of: find.byType(LevelRangeChart),
          matching: find.text(chartCompact(t)),
        );
        for (final e in f.evaluate()) {
          rects.add(tester.getRect(find.byWidget(e.widget)));
        }
      }
      expect(rects, isNotEmpty);
      rects.sort((a, b) => a.top.compareTo(b.top));
      for (var i = 1; i < rects.length; i++) {
        expect(
          rects[i].top,
          greaterThanOrEqualTo(rects[i - 1].bottom - 0.5),
          reason: 'подписи ${rects[i - 1]} и ${rects[i]} налезают',
        );
      }
    });
  });

  // ── R-1. «не менее» на полосе итога телефона — читаемым цветом ─────────
  testWidgets('телефон: закреплённый итог «не менее» — контраст ≥ 4,5:1', (
    tester,
  ) async {
    _size(tester, const Size(390, 844));
    final now = DateTime.now();
    final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
    final day = DateRange.iso(now);
    final raw = ClinicRaw(
      clinicId: 'c1',
      clinicName: 'Цадмир',
      payments: const RawSection(<RawDoc>[]),
      expenses: RawSection(<RawDoc>[
        (
          id: 'e1',
          data: <String, dynamic>{
            'clinic_id': 'c1',
            'amount': 300,
            'category': 'Хозтовары',
            'method': 'cash',
            'day': day,
            'created_by': 'u1',
            'created_at': now,
          },
        ),
      ], truncated: true),
      shifts: RawSection.empty,
      receivables: const ReceivablesRaw(invoices: RawSection.empty),
    );
    final load = mergeClinicLoads(
      <ClinicLoad>[buildClinicLoad(raw, range: range, today: now)],
      range: range,
      today: now,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
          currentClinicProvider.overrideWith(
            (ref) => Stream<Clinic?>.value(null),
          ),
          currentFinanceLoadProvider.overrideWith((ref) async => load),
          currentLedgerProvider.overrideWith((ref) async => load.compute()),
          previousLedgerProvider.overrideWith((ref) async => null),
        ],
        child: MaterialApp(
          theme: KozTheme.light(),
          home: const Scaffold(body: FinanceReportsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Расходы'));
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey<String>('report-pinned-totals'));
    expect(bar, findsOneWidget);
    final bg = tester.widget<Material>(bar).color!;
    final total = find.descendant(
      of: bar,
      matching: find.text('не менее 300 сом'),
    );
    expect(total, findsOneWidget);
    final color = tester.widget<Text>(total).style!.color!;
    expect(_contrast(color, bg), greaterThanOrEqualTo(4.5));
  });

  // ── Мелкие замечания сверки ────────────────────────────────────────────
  group('мелочи сверки', () {
    // V-9. «Расходы 0» в мосте рисовались 2-пиксельной полоской — так же,
    // как «Возвраты −900»: ноль читался маленькой суммой.
    testWidgets('мост: шаг 0 ничего не рисует', (tester) async {
      _size(tester);
      await tester.pumpWidget(
        _host(
          width: 600,
          const WaterfallRows(
            steps: <WaterfallStep>[
              WaterfallStep('Поступило', 12000, WaterfallKind.inflow),
              WaterfallStep('Расходы', 0, WaterfallKind.outflow),
              WaterfallStep('Изъятия', 0, WaterfallKind.move),
              WaterfallStep('Возвраты', 900, WaterfallKind.outflow),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final steps = <RenderCustomPaint>[
        for (final e in find.byType(CustomPaint).evaluate())
          if ((e.widget as CustomPaint).painter?.runtimeType.toString() ==
              '_StepPainter')
            e.renderObject! as RenderCustomPaint,
      ];
      expect(steps, hasLength(4));
      expect(steps[0], paints..rrect());
      expect(steps[1], paintsNothing, reason: 'Расходы 0');
      expect(steps[2], paintsNothing, reason: 'Изъятия 0');
      expect(steps[3], paints..rrect());
    });

    // V-3. Маленький приход при больших расходах: шаг брался от
    // положительной стороны — 72 вертикальные линии сетки «гребёнкой».
    test('шкала «Результата»: глубокий минус — не больше 6 делений', () {
      final s = DivergingGeometry.scaleOf(const <DivergingRow>[
        DivergingRow(
          label: 'Клиника',
          right: <num?>[5000],
          left: <num?>[140000],
        ),
      ]);
      expect(s.ticks.length, lessThanOrEqualTo(6), reason: '${s.ticks}');
      expect(s.min, -140000);
      expect(s.max, 5000);
      final extreme = DivergingGeometry.scaleOf(const <DivergingRow>[
        DivergingRow(label: 'a', right: <num?>[500], left: <num?>[2000000]),
      ]);
      expect(extreme.ticks.length, lessThanOrEqualTo(6));
      // Обычный случай — шаг прежний.
      final usual = DivergingGeometry.scaleOf(const <DivergingRow>[
        DivergingRow(label: 'a', right: <num?>[60000], left: <num?>[12000]),
      ]);
      expect(usual.step, ChartScale.of(-12000, 60000).step);
    });

    // V-5. Минус больше полушага, но шкала без укрупнения: низ вставал на
    // lo × 1,15 без деления — пятая часть графика без линии и подписи.
    test('шкала столбцов: минус больше полушага — деление под нулём', () {
      for (final (lo, hi) in <(num, num)>[(-12345, 45000), (-1400, 4999)]) {
        for (final maxTicks in <int>[5, 7, 8]) {
          final s = columnScale(lo, hi, maxTicks: maxTicks);
          expect(
            s.ticks.any((t) => t < 0),
            isTrue,
            reason: '$lo…$hi, $maxTicks: ${s.ticks}',
          );
          expect(s.ticks.length, lessThanOrEqualTo(maxTicks));
          expect(s.min, lessThanOrEqualTo(lo));
        }
      }
      // Малый минус (меньше полушага) — как раньше, без пустого деления.
      final small = columnScale(-2500, 61600);
      expect(small.ticks.first, 0);
      expect(small.min, ChartScale.of(-2500, 61600).min);
    });

    // V-4. Деление −1 250 000 подписывалось «−1,3 млн» — между «−1,5» и
    // «−1 млн», ошибка на 50 000 сом.
    test('подписи делений оси — точные', () {
      num parse(String s) {
        final neg = s.startsWith('−');
        final body = s.replaceAll('−', '').trim();
        final mult = body.endsWith('млн')
            ? 1000000
            : (body.endsWith('тыс') ? 1000 : 1);
        final n = double.parse(
          body
              .replaceAll('млн', '')
              .replaceAll('тыс', '')
              .replaceAll(RegExp(r'[\s  ]'), '')
              .replaceAll(',', '.'),
        );
        return (neg ? -1 : 1) * n * mult;
      }

      for (final (lo, hi) in <(num, num)>[
        (-1400000, 127000),
        (-1400, 100),
        (-1300000, 90000),
        (-130000, 9000),
      ]) {
        for (final maxTicks in <int>[5, 7, 8]) {
          final s = columnScale(lo, hi, maxTicks: maxTicks);
          for (final t in s.ticks) {
            expect(
              (parse(chartAxisCompact(t)) - t).abs(),
              lessThanOrEqualTo(s.step * 0.01),
              reason: '$t → «${chartAxisCompact(t)}» (шаг ${s.step})',
            );
          }
        }
      }
      expect(chartAxisCompact(-1250000), '−1,25 млн');
      expect(chartAxisCompact(-50000), '−50 тыс');
      expect(chartAxisCompact(2500), '2,5 тыс');
    });

    testWidgets('столбцы: ось по умолчанию — точные подписи делений', (
      tester,
    ) async {
      _size(tester);
      await tester.pumpWidget(
        _host(
          width: 1000,
          const ColumnChart(
            series: <ColumnSeries>[ColumnSeries('Поступило', ChartHex.income)],
            below: <ColumnSeries>[ColumnSeries('Выплаты', ChartHex.expense)],
            columns: <ColumnDatum>[
              ColumnDatum(label: '1', above: <num?>[90000]),
              ColumnDatum(
                label: '2',
                above: <num?>[20000],
                below: <num?>[1300000],
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('−1,3 млн'), findsNothing);
      final s = columnScale(
        -1300000,
        90000,
        maxTicks: ColumnChart.maxTicksFor(narrow: false),
      );
      expect(s.ticks, contains(-1250000));
      for (final t in s.ticks) {
        expect(find.text(chartAxisCompact(t)), findsWidgets, reason: '$t');
      }
    });

    // V-7. Слово шире 140 px рвалось посреди: «Эзофагогастрод / уоденоскопия».
    testWidgets('тепловая карта: длинное слово строки не рвётся', (
      tester,
    ) async {
      _size(tester);
      const rows = <String>[
        'Эзофагогастродуоденоскопия',
        'Фиброэластометрия печени',
        'УЗИ печени',
      ];
      for (final scale in <double>[1.0, 1.3]) {
        await tester.pumpWidget(
          _host(
            width: 360,
            scale: scale,
            HeatGrid(
              rows: rows,
              columns: const <String>['Иванов', 'Петров'],
              cells: const <List<HeatCell?>>[
                <HeatCell?>[HeatCell(1000), HeatCell(2000)],
                <HeatCell?>[HeatCell(3000), null],
                <HeatCell?>[HeatCell(500), HeatCell(700)],
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final row in rows) {
          final ro = tester.renderObject<RenderParagraph>(find.text(row));
          final tp = TextPainter(
            text: ro.text,
            textDirection: TextDirection.ltr,
            textScaler: ro.textScaler,
            maxLines: ro.maxLines,
          )..layout(maxWidth: ro.softWrap ? ro.size.width : double.infinity);
          for (final line in tp.computeLineMetrics().skip(1)) {
            final at = tp
                .getPositionForOffset(
                  Offset(0, line.baseline - line.ascent + 1),
                )
                .offset;
            expect(
              at == 0 || RegExp(r'\s').hasMatch(row[at - 1]),
              isTrue,
              reason: '×$scale: «$row» рвётся посреди слова на $at',
            );
          }
          tp.dispose();
        }
      }
    });

    // V-8. Переключатель вариантов листается, но открывался на начале:
    // выбранный «Кто оформил» был наполовину за краем.
    testWidgets('переключатель вариантов: выбранный — в окне', (tester) async {
      _size(tester, const Size(400, 900));
      for (final value in <String>['c', 'a']) {
        await tester.pumpWidget(
          _host(
            width: 270,
            scale: 1.3,
            ChartSegmented<String>(
              key: ValueKey<String>(value),
              scroll: true,
              compact: true,
              options: const <(String, String)>[
                ('a', 'По видам'),
                ('b', 'По дням'),
                ('c', 'Кто оформил'),
              ],
              value: value,
              onChanged: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final view = tester.getRect(
          find.descendant(
            of: find.byType(ChartSegmented<String>),
            matching: find.byType(SingleChildScrollView),
          ),
        );
        final label = value == 'c' ? 'Кто оформил' : 'По видам';
        final r = tester.getRect(find.text(label));
        expect(
          r.left >= view.left - 0.5 && r.right <= view.right + 0.5,
          isTrue,
          reason: '«$label» $r за краем окна $view',
        );
      }
    });

    // R-7. Вес без оси wght: шрифты переменные, и «Итого: А» w800 у
    // таблицы рисовался осью 400 с дорисованной жирностью — тоньше и шире
    // задуманного, не как шапка и цифры графиков.
    testWidgets('таблица отчёта: вес и ось wght совпадают', (tester) async {
      _size(tester, const Size(1000, 900));
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 800,
              child: ReportTableView(
                table: buildReportTable(
                  _axisData,
                  const ReportViewState(groupKey: 'g'),
                ),
                onSort: (_) {},
                onRowTap: (_) {},
              ),
            ),
          ),
        ),
      );
      final m = _axisMismatches(tester);
      expect(m, isEmpty, reason: m.join('\n'));
    });

    testWidgets('карточки телефона: вес и ось wght совпадают', (tester) async {
      _size(tester, const Size(390, 900));
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 800,
              child: ReportCardsView(
                table: buildReportTable(_axisData, const ReportViewState()),
                onRowTap: (_) {},
              ),
            ),
          ),
        ),
      );
      final m = _axisMismatches(tester);
      expect(m, isEmpty, reason: m.join('\n'));
    });
  });
}
