import 'dart:math' as math;

import 'package:cadmir/core/charts/charts.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Общий набор графиков (`lib/core/charts`): неизвестное не рисуется нулём,
/// у заглушки «—», легенда — только для двух рядов и больше, «Прочие» в
/// рейтинге, подписи не у каждого столбца, телефон без переполнения.

Widget _host(Widget child, {double width = 800, ThemeData? theme}) =>
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    );

const List<ColumnSeries> _two = <ColumnSeries>[
  ColumnSeries('Прямые', ChartHex.income),
  ColumnSeries('Долги', ChartHex.debtPayments),
];

/// Прямоугольник, который текст ДЕЙСТВИТЕЛЬНО занимает: строка без
/// переноса шире своей рамки рисуется вправо за её край, а getRect видит
/// только рамку.
Rect _inkRect(WidgetTester tester, Finder f) {
  final r = tester.getRect(f);
  final p = tester.renderObject<RenderParagraph>(f);
  final w = p.getMaxIntrinsicWidth(double.infinity);
  return Rect.fromLTWH(r.left, r.top, math.max(r.width, w), r.height);
}

/// Область рисования графика на экране (стопка с подписями чисел).
Rect _plotRect(WidgetTester tester) => tester.getRect(
  find
      .descendant(
        of: find.byType(ColumnChart),
        matching: find.byType(CustomPaint),
      )
      .first,
);

/// Видимая часть области рисования: при прокрутке вбок сама область шире и
/// уходит под подписи оси — их отделяет окно прокрутки.
Rect _viewRect(WidgetTester tester) {
  final scroll = find.descendant(
    of: find.byType(ColumnChart),
    matching: find.byType(SingleChildScrollView),
  );
  return scroll.evaluate().isEmpty
      ? _plotRect(tester)
      : tester.getRect(scroll.first);
}

/// Отрезок [a]–[b] (толщина линии 2 px) задевает прямоугольник [r]?
bool _segmentHits(Offset a, Offset b, Rect r) {
  final box = r.inflate(1);
  for (var k = 0; k <= 200; k++) {
    if (box.contains(Offset.lerp(a, b, k / 200)!)) return true;
  }
  return false;
}

/// Ступенчатая линия прошлого периода ПО ПРАВИЛУ: `null` — разрыв; ноль —
/// отдельная чёрточка на нуле в своём слоте, без вертикалей к соседям; у
/// соседних ненулевых — ступенька. В координатах области рисования.
List<(Offset, Offset)> _previousSpec(ColumnGeometry g, List<ColumnDatum> c) {
  final out = <(Offset, Offset)>[];
  bool on(int i) =>
      i >= 0 && i < c.length && c[i].previous != null && c[i].previous != 0;
  for (var i = 0; i < c.length; i++) {
    if (c[i].previous == 0) {
      final y = g.y(0);
      out.add((Offset(g.slot * i, y), Offset(g.slot * (i + 1), y)));
      continue;
    }
    if (!on(i)) continue;
    final y = g.y(c[i].previous!);
    out.add((Offset(g.slot * i, y), Offset(g.slot * (i + 1), y)));
    if (on(i + 1)) {
      out.add((
        Offset(g.slot * (i + 1), y),
        Offset(g.slot * (i + 1), g.y(c[i + 1].previous!)),
      ));
    }
  }
  return out;
}

/// Подписи чисел (по префиксу «§») не лежат ни на чём нарисованном и не
/// выходят за область рисования. [geo] и [top] — та геометрия, по которой
/// нарисован график.
void _expectLabelsFree(
  WidgetTester tester,
  List<ColumnDatum> cols,
  ColumnGeometry geo,
  double top,
) {
  final plot = _plotRect(tester);
  final origin = plot.topLeft + Offset(0, top);
  final marks = <Rect>[for (final m in geo.marks) m.rect.shift(origin)];
  final segments = <(Offset, Offset)>[
    for (final (a, b) in _previousSpec(geo, cols)) (a + origin, b + origin),
  ];
  final dots = <Rect>[];
  Offset? prev;
  for (var i = 0; i < cols.length; i++) {
    final v = cols[i].marker;
    if (v == null) {
      prev = null;
      continue;
    }
    final o = origin + Offset(geo.x(i), geo.y(v));
    dots.add(Rect.fromCircle(center: o, radius: 6));
    if (prev != null) segments.add((prev, o));
    prev = o;
  }
  final labels = find.textContaining('§');
  expect(labels, findsWidgets);
  for (final e in labels.evaluate()) {
    final f = find.byWidget(e.widget);
    final r = _inkRect(tester, f);
    final text = (e.widget as Text).data;
    expect(r.left, greaterThanOrEqualTo(plot.left - 0.5), reason: '$text');
    expect(r.right, lessThanOrEqualTo(plot.right + 0.5), reason: '$text');
    expect(r.top, greaterThanOrEqualTo(plot.top - 0.5), reason: '$text');
    for (final m in marks) {
      expect(r.overlaps(m), isFalse, reason: '«$text» $r на столбце $m');
    }
    for (final d in dots) {
      expect(r.overlaps(d), isFalse, reason: '«$text» $r на точке $d');
    }
    for (final (a, b) in segments) {
      expect(
        _segmentHits(a, b, r),
        isFalse,
        reason: '«$text» $r на линии $a–$b',
      );
    }
  }
}

/// Геометрия, по которой нарисован единственный график на экране, и сдвиг
/// области рисования сверху.
(ColumnGeometry, double) _drawn(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find
        .descendant(
          of: find.byType(ColumnChart),
          matching: find.byType(CustomPaint),
        )
        .first,
  );
  final painter = paint.painter! as ColumnChartPainter;
  return (painter.geo, painter.top);
}

/// Телефон: 12 столбцов, максимум предпоследний, последний «ещё идёт» ниже
/// соседа; линия прошлого периода и сальдо проходят над столбцами.
List<ColumnDatum> _phoneColumns({num last = 17400, num lastMarker = 19000}) {
  const above = <num>[8000, 12000, 20000, 9000, 15000, 30000];
  const more = <num>[18000, 25000, 40000, 50000, 61600];
  final all = <num>[...above, ...more, last];
  const prev = <num?>[10000, 0, 0, 22000, 0, 26000];
  const prevMore = <num?>[26000, null, 30000, 0, 45000, 20000];
  const marker = <num?>[5000, 9000, 15000, 2000, 12000, 25000];
  final markerMore = <num?>[16000, 20000, 35000, 45000, 64000, lastMarker];
  return <ColumnDatum>[
    for (var i = 0; i < 12; i++)
      ColumnDatum(
        label: 'd$i',
        above: <num?>[all[i]],
        previous: <num?>[...prev, ...prevMore][i],
        marker: <num?>[...marker, ...markerMore][i],
        running: i == 11,
      ),
  ];
}

void main() {
  group('ColumnChart: геометрия', () {
    test('null не рисуется нулём: заглушка у неизвестного, пусто у нуля', () {
      final g = ColumnGeometry.compute(
        columns: const <ColumnDatum>[
          ColumnDatum(label: 'a', above: <num?>[100, 20]),
          ColumnDatum(label: 'b', above: <num?>[null, null]),
          ColumnDatum(label: 'c', above: <num?>[0, 0]),
          ColumnDatum(label: 'd', above: <num?>[50, null]),
        ],
        size: const Size(400, 200),
      );
      // Известный — две части, верхняя скруглена.
      final a = g.marksOf(0).toList();
      expect(a.map((m) => m.series), <int>[0, 1]);
      expect(a.last.roundEnd, isTrue);
      expect(a.every((m) => m.kind == ColumnMarkKind.solid), isTrue);
      // Неизвестный — только заглушка «неизвестно» у нуля, без части-нуля.
      final b = g.marksOf(1).toList();
      expect(b, hasLength(1));
      expect(b.single.kind, ColumnMarkKind.unknown);
      expect(b.single.series, -1);
      expect(b.single.rect.bottom, closeTo(g.y(0), 0.01));
      // Ноль — ничего.
      expect(g.marksOf(2), isEmpty);
      // Часть неизвестна — известная нарисована, сверху «колпачок».
      final d = g.marksOf(3).toList();
      expect(d.map((m) => m.kind), <ColumnMarkKind>[
        ColumnMarkKind.solid,
        ColumnMarkKind.unknown,
      ]);
      expect(d.first.roundEnd, isFalse);
      // Неполный столбец не подписывается числом.
      expect(g.labelled, isNot(contains(3)));
    });

    test('ещё идёт — штриховка; под нулём — величины вниз', () {
      final g = ColumnGeometry.compute(
        columns: const <ColumnDatum>[
          ColumnDatum(label: 'a', above: <num?>[100], below: <num?>[30]),
          ColumnDatum(label: 'b', above: <num?>[40], running: true),
        ],
        size: const Size(200, 200),
      );
      final below = g.marksOf(0).where((m) => m.below).single;
      expect(below.rect.top, greaterThanOrEqualTo(g.y(0)));
      expect(below.roundEnd, isTrue);
      expect(g.marksOf(1).single.kind, ColumnMarkKind.running);
    });

    test('подписи — только максимум и последний, не каждый столбец', () {
      final cols = <ColumnDatum>[
        for (var i = 0; i < 30; i++)
          ColumnDatum(label: '$i', above: <num?>[i == 10 ? 900 : 100 + i]),
      ];
      expect(selectiveColumnLabels(cols), <int>[10, 29]);
    });

    // Проверка сверщиков: на редких данных линия прошлого периода падала в
    // ноль между днями, и ступеньки «ноль → значение → ноль» рисовали
    // пустые обведённые прямоугольники — читались как столбцы-призраки.
    // Вторая проверка: ноль стал разрывом, как `null`, и настоящий нулевой
    // день читался «не посчитанным». Теперь ноль — чёрточка НА нуле без
    // вертикалей, `null` — разрыв.
    test('прошлый период: null — разрыв, ноль — чёрточка на нуле без '
        'вертикалей к соседям', () {
      const prev = <num?>[0, 500, 0, null, 300, 400, 0, 0, 200];
      final cols = <ColumnDatum>[
        for (var i = 0; i < prev.length; i++)
          ColumnDatum(label: '$i', above: const <num?>[100], previous: prev[i]),
      ];
      final g = ColumnGeometry.compute(
        columns: cols,
        size: const Size(450, 200),
      );
      final zero = g.y(0);
      final segs = g.previousSegments;
      // Ни одной ВЕРТИКАЛИ в ноль или из нуля (прямоугольников-призраков
      // нет); горизонталь по нулю — только чёрточка нулевого слота.
      for (final (a, b) in segs) {
        final vertical = (a.dx - b.dx).abs() < 0.01;
        final touches =
            (a.dy - zero).abs() < 0.01 || (b.dy - zero).abs() < 0.01;
        expect(vertical && touches, isFalse, reason: 'вертикаль $a–$b');
      }
      // Ровно то, что по правилу: одиночные — чёрточка своего слота,
      // соседние ненулевые (4 и 5) — ступенька, нули — на нуле.
      String key((Offset, Offset) s) =>
          '${s.$1.dx.round()},${s.$1.dy.round()}-'
          '${s.$2.dx.round()},${s.$2.dy.round()}';
      expect(segs.map(key).toSet(), _previousSpec(g, cols).map(key).toSet());
      // Куски: нули (слоты 0, 2, 6, 7) — по одному; слот 1, слоты 4–5,
      // слот 8. `null` (слот 3) — ничего.
      expect(g.previousRuns, hasLength(7));
    });

    // Снимок «Движения по дням» (телефон): при изъятии 127 тыс и шаге
    // 100 тыс низ оси вставал на −200 тыс — почти треть высоты пустовала.
    test('крупный минус при укрупнённом шаге: низ с запасом, без пустого '
        'шага', () {
      final s = columnScale(-127000, 61600, maxTicks: 5);
      expect(s.ticks.length, lessThanOrEqualTo(5));
      expect(s.ticks, contains(0));
      expect(s.min, lessThanOrEqualTo(-127000));
      expect(s.min, greaterThan(-150000));
      // Без укрупнения шага — прежнее правило ChartScale.
      final base = ChartScale.of(-2500, 61600);
      final same = columnScale(-2500, 61600);
      expect(same.min, base.min);
      expect(same.max, base.max);
    });

    test('малые возвраты не растягивают ось вниз на целый шаг', () {
      final s = ChartScale.of(-2500, 61600);
      expect(s.max, 80000);
      expect(s.min, greaterThan(-20000));
      expect(s.ticks.first, 0);
    });
  });

  // Проверка сверщиков: подпись мерилась стилем БЕЗ межстрочного интервала
  // темы (1,43) и без её разрядки — рамка выходила на треть ниже настоящей,
  // и «17,4 тыс» последнего столбца ложилась на соседний высокий столбец
  // (телефон), а на широком экране обрезалась правым краем. Препятствиями
  // были только другие подписи — не столбцы, не линия прошлого периода и не
  // точки сальдо.
  group('ColumnChart: подписи чисел', () {
    Future<(ColumnGeometry, double)> pumpPhone(
      WidgetTester tester,
      List<ColumnDatum> cols, {
      double scale = 1,
    }) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          width: 340,
          MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 900),
              textScaler: TextScaler.linear(scale),
            ),
            child: ColumnChart(
              series: const <ColumnSeries>[
                ColumnSeries('Поступило', ChartHex.income),
              ],
              markerColor: ChartHex.saldo,
              height: 196,
              minSlot: 26,
              valueFormat: (v) => '§${chartCompact(v)}',
              columns: cols,
            ),
          ),
        ),
      );
      return _drawn(tester);
    }

    testWidgets('телефон: подписи не лежат на столбцах, линии и точках', (
      tester,
    ) async {
      final cols = _phoneColumns();
      final (geo, top) = await pumpPhone(tester, cols);
      _expectLabelsFree(tester, cols, geo, top);
      // Подпись максимума осталась.
      expect(find.text('§61,6 тыс'), findsOneWidget);
    });

    testWidgets('крупный шрифт (×1,3): то же', (tester) async {
      final cols = _phoneColumns();
      final (geo, top) = await pumpPhone(tester, cols, scale: 1.3);
      _expectLabelsFree(tester, cols, geo, top);
    });

    testWidgets('последний столбец выше соседей: подпись внутри области', (
      tester,
    ) async {
      final cols = <ColumnDatum>[
        for (var i = 0; i < 12; i++)
          ColumnDatum(
            label: 'd$i',
            above: <num?>[i == 3 ? 61600 : (i == 11 ? 30000 : 8000)],
            running: i == 11,
          ),
      ];
      final (geo, top) = await pumpPhone(tester, cols);
      _expectLabelsFree(tester, cols, geo, top);
      final last = _inkRect(tester, find.text('§30 тыс'));
      expect(last.right, lessThanOrEqualTo(_plotRect(tester).right + 0.5));
    });
  });

  // Проверка сверщиков: ширина подписей оси была постоянной (34 px на
  // телефоне), а шаг деления брался только от верхней части: при расходах
  // 140 тыс и приходах 20 тыс — 33 деления, «−100 тыс», «−140 тыс»
  // вылезали в область рисования поверх первого столбца и линии сальдо.
  testWidgets('ось: деления под нулём не заходят в область, их не больше 6', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        width: 340,
        ColumnChart(
          series: const <ColumnSeries>[ColumnSeries('Пришло', ChartHex.income)],
          below: const <ColumnSeries>[ColumnSeries('Ушло', ChartHex.expense)],
          markerColor: ChartHex.saldo,
          height: 196,
          minSlot: 26,
          valueFormat: (v) => '§${chartCompact(v)}',
          columns: <ColumnDatum>[
            for (var i = 0; i < 10; i++)
              ColumnDatum(
                label: 'd$i',
                above: <num?>[i.isEven ? 20000 : 12000],
                below: <num?>[i == 3 ? 140000 : 4000],
                marker: i == 3 ? -120000 : 8000,
              ),
          ],
        ),
      ),
    );
    final ticks = find.descendant(
      of: find.byType(ColumnChart),
      matching: find.byWidgetPredicate(
        (w) => w is Text && RegExp(r'^[−\d]').hasMatch(w.data ?? ''),
      ),
    );
    final n = ticks.evaluate().length;
    expect(n, inInclusiveRange(3, 6));
    expect(find.textContaining('−'), findsWidgets);
    final plot = _viewRect(tester);
    for (final e in ticks.evaluate()) {
      final r = _inkRect(tester, find.byWidget(e.widget));
      expect(
        r.right,
        lessThanOrEqualTo(plot.left + 0.5),
        reason: '«${(e.widget as Text).data}» заходит в область: $r',
      );
      expect(r.left, greaterThanOrEqualTo(0));
    }
  });

  group('ColumnChart: виджет', () {
    testWidgets('у неизвестного столбца «—», у нулевого нет', (tester) async {
      await tester.pumpWidget(
        _host(
          ColumnChart(
            series: _two,
            columns: const <ColumnDatum>[
              ColumnDatum(label: '01', above: <num?>[100, 0]),
              ColumnDatum(label: '02', above: <num?>[null, null]),
              ColumnDatum(label: '03', above: <num?>[0, 0]),
            ],
          ),
        ),
      );
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('числа подписаны выборочно', (tester) async {
      await tester.pumpWidget(
        _host(
          ColumnChart(
            series: const <ColumnSeries>[ColumnSeries('Ряд', ChartHex.income)],
            valueFormat: (v) => '§${v.round()}',
            columns: <ColumnDatum>[
              for (var i = 0; i < 30; i++)
                ColumnDatum(
                  label: '$i',
                  above: <num?>[i == 10 ? 900 : 100 + i],
                ),
            ],
          ),
        ),
      );
      expect(find.textContaining('§'), findsNWidgets(2));
      expect(find.text('§900'), findsOneWidget);
      expect(find.text('§129'), findsOneWidget);
    });

    // Подпись предпоследнего столбца у правого края раньше прижималась
    // вправо в той же 80-пиксельной рамке, что и подпись последнего: число
    // максимума вставало над ЧУЖИМ столбцом, а при близких значениях две
    // подписи печатались одна поверх другой.
    testWidgets('подпись — над своим столбцом, две подписи не наезжают', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          width: 360,
          ColumnChart(
            series: const <ColumnSeries>[ColumnSeries('Ряд', ChartHex.income)],
            height: 196,
            minSlot: 26,
            valueFormat: (v) => '§${v.round()}',
            columns: <ColumnDatum>[
              for (var i = 0; i < 12; i++)
                ColumnDatum(
                  label: '$i',
                  above: <num?>[i == 10 ? 61600 : (i == 11 ? 60300 : 20000)],
                ),
            ],
          ),
        ),
      );
      final labels = find.textContaining('§');
      final rects = <Rect>[
        for (final e in labels.evaluate())
          tester.getRect(find.byWidget(e.widget)),
      ];
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(
            rects[i].overlaps(rects[j]),
            isFalse,
            reason: 'подписи ${rects[i]} и ${rects[j]} наезжают',
          );
        }
      }
      // Подпись максимума (если осталась) — над своим, предпоследним,
      // столбцом, а не над последним. Место столбца — по геометрии, которой
      // график нарисован (ось меряется, справа — поле под подпись
      // последнего столбца).
      final max = find.text('§61600');
      if (max.evaluate().isNotEmpty) {
        final r = tester.getRect(max);
        final (geo, _) = _drawn(tester);
        final colCenter = _plotRect(tester).left + geo.x(10);
        expect((r.center.dx - colCenter).abs(), lessThan(geo.slot / 2));
      }
      expect(labels, findsWidgets);
    });

    testWidgets('наведение — подсказка с датой и суммами', (tester) async {
      await tester.pumpWidget(
        _host(
          ColumnChart(
            series: _two,
            tipOf: (i) => ChartTip('пт, 27.11.2026', <ChartTipLine>[
              ChartTipLine('Поступило ${i + 1}', strong: true),
            ]),
            columns: const <ColumnDatum>[
              ColumnDatum(label: '01', above: <num?>[100, 0]),
              ColumnDatum(label: '02', above: <num?>[200, 50]),
            ],
          ),
          width: 400,
        ),
      );
      expect(find.text('пт, 27.11.2026'), findsNothing);
      final box = tester.getRect(find.byType(ColumnChart));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(Offset(box.right - 20, box.center.dy));
      await tester.pump();
      expect(find.text('пт, 27.11.2026'), findsOneWidget);
      expect(find.text('Поступило 2'), findsOneWidget);
    });

    Widget tappable(void Function(int) onTap) => _host(
      ColumnChart(
        series: _two,
        onTap: onTap,
        tipOf: (i) => ChartTip('день ${i + 1}', <ChartTipLine>[
          ChartTipLine('Поступило ${(i + 1) * 100}', strong: true),
        ]),
        columns: const <ColumnDatum>[
          ColumnDatum(label: '01', above: <num?>[100, 0]),
          ColumnDatum(label: '02', above: <num?>[200, 50]),
        ],
      ),
      width: 400,
    );

    testWidgets('мышь: наведение — подсказка, щелчок — расшифровка', (
      tester,
    ) async {
      int? tapped;
      await tester.pumpWidget(tappable((i) => tapped = i));
      final box = tester.getRect(find.byType(ColumnChart));
      final at = Offset(box.right - 20, box.center.dy);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(at);
      await tester.pump();
      expect(find.text('день 2'), findsOneWidget);
      // Щелчком мыши — расшифровка сразу; кнопка в подсказке мыши не нужна.
      expect(find.text('Подробнее ›'), findsNothing);
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      expect(tapped, 1);
    });

    // Проверка сверщиков: на телефоне касание сразу открывало расшифровку,
    // а подсказка — только долгим нажатием, о котором ничего не говорило.
    // Значение столбца без таблицы было не прочитать.
    testWidgets('касание: выбор и подсказка, расшифровка — «Подробнее ›»', (
      tester,
    ) async {
      int? tapped;
      await tester.pumpWidget(tappable((i) => tapped = i));
      final box = tester.getRect(find.byType(ColumnChart));
      await tester.tapAt(Offset(box.right - 20, box.center.dy));
      await tester.pump();
      expect(tapped, isNull);
      expect(find.text('день 2'), findsOneWidget);
      expect(find.text('Подробнее ›'), findsOneWidget);
      await tester.tap(find.text('Подробнее ›'));
      await tester.pump();
      expect(tapped, 1);
      // Другой столбец — его подсказка; касание мимо графика — скрыть.
      await tester.tapAt(Offset(box.left + 60, box.center.dy));
      await tester.pump();
      expect(find.text('день 1'), findsOneWidget);
      expect(find.text('день 2'), findsNothing);
      await tester.tapAt(const Offset(780, 580));
      await tester.pump();
      expect(find.text('день 1'), findsNothing);
      expect(find.text('Подробнее ›'), findsNothing);
      expect(tapped, 1);
    });
  });

  // Изъятия и внесения на графике по дням рисовались сплошным серым — как
  // обычный ряд, а в «мосте» той же страницы — штриховкой «перемещение». Один
  // смысл — один вид в обоих местах.
  group('ColumnChart: перемещения', () {
    testWidgets('ряд-перемещение — штриховка «моста», «—» только у null', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          ColumnChart(
            series: const <ColumnSeries>[
              ColumnSeries('Поступило', ChartHex.income),
              ColumnSeries(
                'Внесения',
                ChartHex.muted,
                style: ColumnSeriesStyle.move,
              ),
            ],
            columns: const <ColumnDatum>[
              ColumnDatum(label: '01', above: <num?>[100, 50]),
              ColumnDatum(label: '02', above: <num?>[120, 40]),
            ],
          ),
          width: 400,
        ),
      );
      final painter = find
          .descendant(
            of: find.byType(ColumnChart),
            matching: find.byType(CustomPaint),
          )
          .first;
      // Фон и полосы — те же, что у шага «перемещение» в WaterfallRows.
      expect(
        tester.renderObject(painter),
        paints
          ..rect(color: const Color(0xFFE4EAE7))
          ..line(color: ChartHex.muted),
      );
      // Перемещение известно — прочерка «неизвестно» нет.
      expect(find.text('—'), findsNothing);
    });

    testWidgets('легенда перемещений — та же штриховка, не «неизвестно»', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[
              ChartLegendItem('Поступило', ChartHex.income),
              ChartLegendItem(
                'Изъятия и внесения',
                ChartHex.muted,
                kind: ChartLegendKind.move,
              ),
              ChartLegendItem(
                'Не загрузилось',
                ChartHex.unknownStripe,
                kind: ChartLegendKind.unknown,
              ),
            ],
          ),
        ),
      );
      final swatches = tester
          .widgetList<HatchSwatch>(find.byType(HatchSwatch))
          .toList();
      final move = swatches.where(
        (s) => s.background == const Color(0xFFE4EAE7),
      );
      expect(move, hasLength(1));
      expect(move.single.stripe, ChartHex.muted);
      expect(move.single.border, isNull);
      // У «неизвестно» — белый фон и рамка: не спутать с перемещением.
      final unknown = swatches.where((s) => s.border != null).single;
      expect(unknown.background, ChartHex.surface);
    });
  });

  // Корзины возраста долга: под «0–30 дней» — «14 пациентов» (макет
  // Receivables.dc.html).
  group('ColumnChart: вторая строка подписи оси', () {
    Widget chart({required bool sub}) => _host(
      ColumnChart(
        series: const <ColumnSeries>[ColumnSeries('Долг', ChartHex.income)],
        labels: ColumnLabels.all,
        columns: <ColumnDatum>[
          for (final (l, v, n) in const <(String, num, String)>[
            ('0–30 дней', 41200, '14 пациентов'),
            ('31–60', 18600, '6 пациентов'),
            ('61–90', 9800, '3 пациента'),
            ('больше 90', 5800, '2 пациента'),
          ])
            ColumnDatum(label: l, above: <num?>[v], sublabel: sub ? n : null),
        ],
      ),
      width: 800,
    );

    testWidgets('строка под подписью, внутри графика; место — только если '
        'она есть', (tester) async {
      await tester.pumpWidget(chart(sub: false));
      final (plain, plainTop) = _drawn(tester);
      final chartRectPlain = tester.getRect(find.byType(ColumnChart));
      await tester.pumpWidget(chart(sub: true));
      await tester.pump();
      final (withSub, subTop) = _drawn(tester);
      final rect = tester.getRect(find.byType(ColumnChart));
      final label = _inkRect(tester, find.text('0–30 дней'));
      final sub = _inkRect(tester, find.text('14 пациентов'));
      expect(sub.top, greaterThanOrEqualTo(label.bottom - 0.5));
      expect(sub.bottom, lessThanOrEqualTo(rect.bottom + 0.5));
      // Область рисования кончается выше подписей.
      final plot = _plotRect(tester);
      expect(
        plot.top + subTop + withSub.size.height,
        lessThanOrEqualTo(label.top),
      );
      // Высота графика та же; под вторую строку ушло место области
      // рисования, а без второй строки — не ушло.
      expect(rect.height, chartRectPlain.height);
      expect(withSub.size.height, lessThan(plain.size.height));
      expect(
        plain.size.height,
        closeTo(chartRectPlain.height - plainTop - ColumnChart.axisBand, 0.01),
      );
    });

    // Снимок телефона: у четырёх корзин подписи оси прореживались как у
    // дат — «0–30 дней» и «14 пациентов» пропадали, корзину было не узнать.
    // Подписи категорий (до 8 столбцов) не прореживаются: длинная
    // сокращается многоточием в своей ширине.
    testWidgets('телефон: у каждой корзины своя подпись, без наездов', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          width: 340,
          ColumnChart(
            series: const <ColumnSeries>[ColumnSeries('Долг', ChartHex.income)],
            labels: ColumnLabels.all,
            columns: <ColumnDatum>[
              for (final (l, v, n) in const <(String, num, String)>[
                ('0–30 дней', 41200, '14 пациентов'),
                ('31–60', 18600, '6 пациентов'),
                ('61–90', 9800, '3 пациента'),
                ('больше 90', 5800, '2 пациента'),
              ])
                ColumnDatum(label: l, above: <num?>[v], sublabel: n),
            ],
          ),
        ),
      );
      final boxes = <Rect>[];
      for (final t in <String>['0–30 дней', '31–60', '61–90', 'больше 90']) {
        expect(find.text(t), findsOneWidget, reason: t);
        boxes.add(tester.getRect(find.text(t)));
      }
      for (final t in <String>['14 пациентов', '2 пациента']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      for (var i = 1; i < boxes.length; i++) {
        expect(boxes[i - 1].right, lessThanOrEqualTo(boxes[i].left + 0.5));
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('легенда', () {
    testWidgets('один ряд — без легенды, два — с легендой', (tester) async {
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[ChartLegendItem('Один', ChartHex.income)],
          ),
        ),
      );
      expect(find.text('Один'), findsNothing);
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[
              ChartLegendItem('Один', ChartHex.income),
              ChartLegendItem('Два', ChartHex.accrued),
            ],
          ),
        ),
      );
      expect(find.text('Один'), findsOneWidget);
      expect(find.text('Два'), findsOneWidget);
    });

    testWidgets('состояния подписаны и при одном ряде', (tester) async {
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[
              ChartLegendItem('Один', ChartHex.income),
              ChartLegendItem(
                'Не загрузилось',
                ChartHex.unknownStripe,
                kind: ChartLegendKind.unknown,
              ),
            ],
          ),
        ),
      );
      expect(find.text('Один'), findsNothing);
      expect(find.text('Не загрузилось'), findsOneWidget);
    });

    // Проверка сверщиков: правило «квадраты рядов — от двух» считало ряды,
    // а не виды меток. У «наличных в ящике» (полоса-диапазон и точка
    // «пересчитано») легенда показывала точку, а полосу — нет: один из двух
    // видов меток на графике оставался без подписи.
    testWidgets('два вида меток — подписаны оба, даже при одном ряде', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[
              ChartLegendItem('Наличные в ящике', ChartHex.income),
              ChartLegendItem(
                'Пересчитано',
                ChartHex.ink,
                kind: ChartLegendKind.dot,
              ),
            ],
          ),
        ),
      );
      expect(find.text('Наличные в ящике'), findsOneWidget);
      expect(find.text('Пересчитано'), findsOneWidget);
    });

    testWidgets('полоса-диапазон и пустое кольцо — свои метки', (tester) async {
      await tester.pumpWidget(
        _host(
          const ChartLegend(
            items: <ChartLegendItem>[
              ChartLegendItem(
                'От открытия до закрытия',
                ChartHex.income,
                kind: ChartLegendKind.rangeBar,
              ),
              ChartLegendItem(
                'Не посчитано — не ноль',
                ChartHex.muted,
                kind: ChartLegendKind.ring,
              ),
            ],
          ),
        ),
      );
      expect(find.text('От открытия до закрытия'), findsOneWidget);
      expect(find.text('Не посчитано — не ноль'), findsOneWidget);
      // Кольцо — пустое: без заливки, только обводка.
      final ring = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).shape == BoxShape.circle &&
            (w.decoration! as BoxDecoration).color == null &&
            (w.decoration! as BoxDecoration).border != null,
      );
      expect(ring, findsOneWidget);
    });

    test(
      'квадрат одного ряда со штриховками состояний — по-прежнему скрыт',
      () {
        final shown = ChartLegend.visibleItems(const <ChartLegendItem>[
          ChartLegendItem('Поступило', ChartHex.income),
          ChartLegendItem(
            'ещё идёт',
            ChartHex.income,
            kind: ChartLegendKind.running,
          ),
          ChartLegendItem(
            'не загрузилось',
            ChartHex.unknownStripe,
            kind: ChartLegendKind.unknown,
          ),
        ]);
        expect(shown.map((i) => i.label), <String>[
          'ещё идёт',
          'не загрузилось',
        ]);
      },
    );

    // СТОРОЖ ОТ РЕГРЕССА, а не проверка исправления: на прежнем коде он
    // тоже зелёный (так сказал и его автор). Держит то, что длинная подпись
    // («Прошлый период · 05.10.2026 – 03.11.2026») переносится, а не
    // вылезает за край карточки телефона, — если легенду когда-нибудь
    // переделают в одну строку.
    testWidgets('сторож: длинные подписи на телефоне переносятся, не '
        'вылезают', (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          width: 300,
          const MediaQuery(
            data: MediaQueryData(
              size: Size(320, 900),
              textScaler: TextScaler.linear(1.3),
            ),
            child: ChartLegend(
              compact: true,
              items: <ChartLegendItem>[
                ChartLegendItem('Прямые продажи', ChartHex.income),
                ChartLegendItem('Оплата долгов', ChartHex.debtPayments),
                ChartLegendItem(
                  'Прошлый период · 05.10.2026 – 03.11.2026',
                  ChartHex.previous,
                  kind: ChartLegendKind.line,
                ),
                ChartLegendItem(
                  'День ещё идёт',
                  ChartHex.income,
                  kind: ChartLegendKind.running,
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // Перенесённый текст в рамке не помещается только при переполнении —
      // его ловит takeException выше; здесь — рамка.
      final long = tester.getRect(
        find.text('Прошлый период · 05.10.2026 – 03.11.2026'),
      );
      expect(long.right, lessThanOrEqualTo(300.5));
      // Перенеслась — значит, две строки и больше.
      expect(long.height, greaterThan(30));
    });
  });

  group('рейтинг', () {
    final items = <RankedItem>[
      for (var i = 0; i < 12; i++)
        RankedItem(label: 'Строка $i', value: 1200 - i * 100),
    ];

    testWidgets('первые N и «Прочие (N)» с суммой хвоста', (tester) async {
      await tester.pumpWidget(
        _host(RankedBars(items: items, color: ChartHex.accrued, topN: 8)),
      );
      expect(find.text('Строка 7'), findsOneWidget);
      expect(find.text('Строка 8'), findsNothing);
      expect(find.text('Прочие (4)'), findsOneWidget);
      // 400 + 300 + 200 + 100 (разряды — неразрывным пробелом).
      expect(find.textContaining(chartMoney(1000)), findsWidgets);
      await tester.tap(find.text('Показать все (12)'));
      await tester.pumpAndSettle();
      expect(find.text('Строка 11'), findsOneWidget);
      expect(find.text('Прочие (4)'), findsNothing);
    });

    test('свёртка ничего не теряет; неизвестное в хвосте — «не менее»', () {
      final o = rankedOthers(<RankedItem>[
        ...items,
        const RankedItem(label: 'x', value: null),
      ], 8)!;
      expect(o.count, 5);
      expect(o.sum, 1000);
      expect(o.partial, isTrue);
    });

    testWidgets('разделители групп и строки-остатки', (tester) async {
      await tester.pumpWidget(
        _host(
          RankedBars(
            items: items.take(4).toList(),
            color: ChartHex.accrued,
            dividers: const <RankedDivider>[
              RankedDivider(0, 'A — услуг: 2 · 82 % начисленного'),
              RankedDivider(2, 'B — услуг: 2'),
            ],
            residual: const <RankedResidual>[
              RankedResidual('Не разложено по прайсу', '1 200'),
            ],
          ),
        ),
      );
      expect(find.text('A — услуг: 2 · 82 % начисленного'), findsOneWidget);
      expect(find.text('B — услуг: 2'), findsOneWidget);
      expect(find.text('Не разложено по прайсу'), findsOneWidget);
    });
  });

  // Доли в блоках считались от ИЗВЕСТНОЙ суммы: при неизвестной части
  // «Наличные 53 %» было неправдой (доля от целого меньше), а сама
  // неизвестная часть на полосе никак не отмечалась.
  testWidgets('часть целого неизвестна: долей нет, заглушка «—»', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const SegmentedBar(
          segments: <BarSegment>[
            BarSegment('Наличные', 612400, ChartHex.income),
            BarSegment('Карта', 401300, ChartHex.result),
            BarSegment('Не распознан', null, ChartHex.other),
          ],
        ),
      ),
    );
    expect(find.textContaining('%'), findsNothing);
    expect(find.text('—'), findsOneWidget);
    expect(find.textContaining(chartMoney(612400)), findsOneWidget);
  });

  group('плитки', () {
    testWidgets('неизвестно — «не посчитано», неполное — «не менее»', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const Column(
            children: [
              HeroFigureTile(label: 'Чистые', value: null),
              HeroFigureTile(label: 'Поступило', value: 1500, partial: true),
              StatTile(label: 'Возвраты', value: null),
              StatTile(label: 'Начислено', value: 900, partial: true),
            ],
          ),
        ),
      );
      expect(find.textContaining('не посчитано'), findsNWidgets(2));
      expect(find.textContaining('не менее'), findsNWidgets(2));
      // Ни одного «0» вместо неизвестного.
      expect(find.text('0'), findsNothing);
    });

    test('изменение: стрелка и «хорошо/плохо» по смыслу', () {
      const up = FigureDelta('+5 %', direction: 1, good: false);
      expect(up.arrow, '↑');
      expect(const FigureDelta('0', direction: 0).arrow, '→');
    });
  });

  group('палитра', () {
    testWidgets('тёмная тема — свои ступени, светлая — утверждённые', (
      tester,
    ) async {
      late ChartPalette light, dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: Builder(
            builder: (c) {
              light = ChartPalette.of(c);
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Builder(
            builder: (c) {
              dark = ChartPalette.of(c);
              return const SizedBox();
            },
          ),
        ),
      );
      // Тема меняется анимацией — дождаться её конца.
      await tester.pumpAndSettle();
      expect(light.tone(ChartTone.expense), const Color(0xFFC8693B));
      expect(light.tone(ChartTone.income), const Color(0xFF0F9D8F));
      expect(light.tone(ChartTone.previous), const Color(0xFFA9B7B2));
      expect(dark.tone(ChartTone.expense), const Color(0xFFD9824F));
      expect(dark.surface, const Color(0xFF14201E));
      // Девятого категориального цвета нет — «Прочие».
      expect(categoricalTone(8), ChartTone.other);
      expect(light.categorical, hasLength(8));
    });
  });

  testWidgets('телефон 360 px: всё без переполнения', (tester) async {
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        width: 360,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const HeroFigureTile(
              label: 'Чистые поступления · 30 дней',
              value: 1141600,
              compact: true,
              delta: FigureDelta(
                '+9,1 % к тем же дням прошлого месяца',
                direction: 1,
                good: true,
              ),
              caption: 'поступило минус возвраты',
              sparkline: <num?>[1, 3, null, 2, 5],
            ),
            const StatTile(
              label: 'Средний чек по всей клинике без отбора',
              value: 2896.2,
              sub: 'прямые продажи без оплат долга',
              scope: 'вся клиника, без отбора',
              compact: true,
              delta: FigureDelta('+2,6 %', direction: 1),
            ),
            ChartCard(
              title: 'Поступления по дням',
              subtitle: 'листайте влево — ранние дни · сом',
              compact: true,
              actions: <Widget>[
                ChartSegmented<int>(
                  options: const <(int, String)>[
                    (0, 'Поступило'),
                    (1, 'Начислено'),
                  ],
                  value: 0,
                  onChanged: (_) {},
                  compact: true,
                ),
                ChartSegmented<bool>(
                  options: const <(bool, String)>[
                    (true, 'Граф.'),
                    (false, 'Табл.'),
                  ],
                  value: true,
                  onChanged: (_) {},
                  compact: true,
                ),
              ],
              legend: const <ChartLegendItem>[
                ChartLegendItem('Прямые продажи', ChartHex.income),
                ChartLegendItem('Оплата долгов', ChartHex.debtPayments),
                ChartLegendItem(
                  'Прошлый период',
                  ChartHex.previous,
                  kind: ChartLegendKind.line,
                ),
              ],
              notes: const <ChartNoteData>[
                ChartNoteData('«Платежи»: прочитаны не все документы.'),
              ],
              child: ColumnChart(
                series: _two,
                below: const <ColumnSeries>[
                  ColumnSeries('Возвраты', ChartHex.refunds),
                ],
                height: 196,
                minSlot: 26,
                columns: <ColumnDatum>[
                  for (var i = 0; i < 60; i++)
                    ColumnDatum(
                      label: '${(i % 30 + 1).toString().padLeft(2, '0')}.11',
                      above: i == 5
                          ? const <num?>[null, null]
                          : <num?>[1000.0 * (i % 7 + 1), i % 9 == 0 ? 400 : 0],
                      below: <num?>[i % 11 == 0 ? 300 : 0],
                      previous: 900.0 * (i % 5 + 1),
                      running: i == 59,
                    ),
                ],
              ),
            ),
            RankedBars(
              topN: 5,
              color: ChartHex.accrued,
              items: <RankedItem>[
                for (var i = 0; i < 9; i++)
                  RankedItem(
                    label: 'Очень длинное название услуги номер $i из прайса',
                    value: 125000 - i * 9000,
                    note: 'возвраты −1 200',
                  ),
              ],
              residual: const <RankedResidual>[
                RankedResidual(
                  'Не разложено по прайсу',
                  '12 500',
                  note: 'строки без услуги из прайса',
                ),
              ],
            ),
            const SegmentedBar(
              segments: <BarSegment>[
                BarSegment('Наличные', 612400, ChartHex.income),
                BarSegment('Карта', 401300, ChartHex.result),
                BarSegment('Перевод', 136200, ChartHex.transfer),
                BarSegment('Не распознан', null, ChartHex.other),
              ],
            ),
            const WaterfallRows(
              steps: <WaterfallStep>[
                WaterfallStep('Поступило', 612400, WaterfallKind.inflow),
                WaterfallStep('Возвраты', 8300, WaterfallKind.outflow),
                WaterfallStep('Расходы', 54000, WaterfallKind.outflow),
                WaterfallStep('Изъятия', -450000, WaterfallKind.move),
                WaterfallStep('Корректировки', null, WaterfallKind.move),
                WaterfallStep('Сальдо', 100100, WaterfallKind.saldo),
              ],
            ),
            const HeatGrid(
              rows: <String>['Алиева Айгуль Маратовна', 'Бекова Бермет'],
              columns: <String>['Консультация', 'Фиброскан', 'УЗИ', 'ПЦР'],
              cells: <List<HeatCell?>>[
                <HeatCell?>[
                  HeatCell(120000),
                  null,
                  HeatCell(null),
                  HeatCell(3000),
                ],
                <HeatCell?>[HeatCell(5000), HeatCell(90000), null, HeatCell(0)],
              ],
            ),
            ChartStateMessage(
              kind: ChartStateKind.failed,
              title: 'Поступления не посчитаны',
              message: '«Платежи» не загрузились — это НЕ ноль.',
              onRetry: () {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Неизвестная корректировка — «—», и сальдо после неё не придумано.
    expect(find.text('—'), findsWidgets);
  });

  // Палитра: линия прошлого периода #A9B7B2 и светлые ступени (оплаты
  // долгов #7CCBBF, счета #95B7DF) различаются хуже порога (ΔE 6,7) —
  // менять утверждённые цвета нельзя, поэтому линия отделяется от заливки
  // кольцом цвета фона (приём набора: 2 px фона вокруг наложенной метки).
  // Раньше линия шла прямо по столбцу и на светлой части стопки терялась.
  testWidgets('линия прошлого периода — с подложкой цвета фона', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const ColumnChart(
          series: <ColumnSeries>[
            ColumnSeries('Прямые продажи', ChartHex.income),
            ColumnSeries('Оплата долгов', ChartHex.debtPayments),
          ],
          columns: <ColumnDatum>[
            ColumnDatum(label: '01', above: <num?>[100, 50], previous: 140),
            ColumnDatum(label: '02', above: <num?>[120, 40], previous: 130),
          ],
        ),
        width: 400,
      ),
    );
    final painter = find
        .descendant(
          of: find.byType(ColumnChart),
          matching: find.byType(CustomPaint),
        )
        .first;
    expect(
      tester.renderObject(painter),
      paints
        ..path(color: ChartHex.surface, strokeWidth: 4)
        ..path(color: ChartHex.previous, strokeWidth: 2),
    );
  });

  // Снимок «Расхождение при закрытии» с недостачей −200 и излишком +150:
  // шаг брался от одной стороны, и на 160 px высоты стояло 11 делений —
  // «−250» и «−300» наезжали друг на друга на телефоне.
  test('леденцы: недостача и излишек — делений не больше 7', () {
    final scale = LollipopChart.scaleOf(const <LollipopDatum>[
      LollipopDatum(label: '1', value: -200, alert: true),
      LollipopDatum(label: '2', value: 0),
      LollipopDatum(label: '3', value: 150, alert: true),
    ]);
    expect(scale.ticks.length, lessThanOrEqualTo(7), reason: '${scale.ticks}');
    // Обе крайние точки на шкале — с запасом под подпись.
    expect(scale.min, lessThanOrEqualTo(-200));
    expect(scale.max, greaterThanOrEqualTo(150));
  });
}
