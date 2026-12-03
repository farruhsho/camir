import 'dart:math' as math;

import 'package:cadmir/core/charts/charts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Набор графиков, доработки после проверки: рейтинг с неизвестной суммой,
/// тепловая карта на телефоне, расходящиеся полосы, малые графики и
/// различимость цветов, которые встречаются на одном графике.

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

/// Заглушка «неизвестно» в рейтинге: штриховка рисуется painter'ом с
/// «Unknown» в имени (как у столбцов и полосы частей).
Finder _unknownStub() => find.byWidgetPredicate(
  (w) =>
      w is CustomPaint &&
      w.painter != null &&
      w.painter.runtimeType.toString().contains('Unknown'),
);

// ─────────────────────────────────────────────────────────────────────────────
// Цвет: ΔE в OKLab ×100 — тот же расчёт, что у validate_palette.js
// (Machado 2009, тяжесть 1.0), чтобы сторож мерил тем же, чем мерили выбор.
// ─────────────────────────────────────────────────────────────────────────────

const List<List<double>> _protan = <List<double>>[
  <double>[0.152286, 1.052583, -0.204868],
  <double>[0.114503, 0.786281, 0.099216],
  <double>[-0.003882, -0.048116, 1.051998],
];
const List<List<double>> _deutan = <List<double>>[
  <double>[0.367322, 0.860646, -0.227968],
  <double>[0.280085, 0.672501, 0.047413],
  <double>[-0.011820, 0.042940, 0.968881],
];

double _lin(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

List<double> _oklab(Color c, [List<List<double>>? sim]) {
  var rgb = <double>[_lin(c.r), _lin(c.g), _lin(c.b)];
  if (sim != null) {
    rgb = <double>[
      for (final row in sim)
        (row[0] * rgb[0] + row[1] * rgb[1] + row[2] * rgb[2]).clamp(0.0, 1.0),
    ];
  }
  double cbrt(double x) => math.pow(x, 1 / 3).toDouble();
  final l = cbrt(
    0.4122214708 * rgb[0] + 0.5363325363 * rgb[1] + 0.0514459929 * rgb[2],
  );
  final m = cbrt(
    0.2119034982 * rgb[0] + 0.6806995451 * rgb[1] + 0.1073969566 * rgb[2],
  );
  final s = cbrt(
    0.0883024619 * rgb[0] + 0.2817188376 * rgb[1] + 0.6299787005 * rgb[2],
  );
  return <double>[
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ];
}

double _de(Color a, Color b, [List<List<double>>? sim]) {
  final x = _oklab(a, sim), y = _oklab(b, sim);
  return 100 *
      math.sqrt(
        math.pow(x[0] - y[0], 2) +
            math.pow(x[1] - y[1], 2) +
            math.pow(x[2] - y[2], 2),
      );
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

Future<(ChartPalette, ChartPalette)> _palettes(WidgetTester tester) async {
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
  await tester.pumpAndSettle();
  return (light, dark);
}

void main() {
  // ───────────────────────────────────────────────────────────────────────
  // Рейтинг: неизвестная сумма
  // ───────────────────────────────────────────────────────────────────────
  group('RankedBars: сумма неизвестна', () {
    // Раньше у строки с `null` был только «—» справа, без полосы и без
    // заглушки — пустое место под подписью читалось как «ноль», а доли
    // остальных строк считались от ИЗВЕСТНОЙ суммы и молча завышались.
    testWidgets('null — серая штриховка 28 px, а не пустое место', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const RankedBars(
            items: <RankedItem>[
              RankedItem(label: 'Центр', value: 1200),
              RankedItem(label: 'Филиал', value: null),
              RankedItem(label: 'Юг', value: 800),
            ],
            color: ChartHex.income,
          ),
        ),
      );
      expect(_unknownStub(), findsOneWidget);
      expect(tester.getSize(_unknownStub()).width, 28);
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('есть неизвестная строка — долей нет, суммы остаются', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const RankedBars(
            items: <RankedItem>[
              RankedItem(label: 'Центр', value: 1200),
              RankedItem(label: 'Филиал', value: null),
              RankedItem(label: 'Юг', value: 800),
            ],
            color: ChartHex.income,
          ),
        ),
      );
      expect(find.textContaining('%'), findsNothing);
      expect(find.textContaining(chartMoney(1200)), findsOneWidget);
      expect(find.textContaining(chartMoney(800)), findsOneWidget);
      // Почему долей нет — словами, а не молча.
      expect(find.textContaining('Доли не посчитаны'), findsOneWidget);
    });

    testWidgets('неизвестное в свёрнутом хвосте и заданная база — тоже без '
        'долей', (tester) async {
      await tester.pumpWidget(
        _host(
          RankedBars(
            total: 10000,
            topN: 2,
            items: <RankedItem>[
              const RankedItem(label: 'a', value: 5000),
              const RankedItem(label: 'b', value: 3000),
              const RankedItem(label: 'c', value: 1000),
              const RankedItem(label: 'd', value: null),
            ],
            color: ChartHex.accrued,
          ),
        ),
      );
      expect(find.textContaining('%'), findsNothing);
      expect(find.textContaining('не менее'), findsOneWidget);
    });

    testWidgets('всё известно — доли на месте, заглушки нет', (tester) async {
      await tester.pumpWidget(
        _host(
          const RankedBars(
            items: <RankedItem>[
              RankedItem(label: 'Центр', value: 1500),
              RankedItem(label: 'Юг', value: 500),
            ],
            color: ChartHex.income,
          ),
        ),
      );
      expect(find.textContaining('75 %'), findsOneWidget);
      expect(find.textContaining('25 %'), findsOneWidget);
      expect(_unknownStub(), findsNothing);
      expect(find.textContaining('Доли не посчитаны'), findsNothing);
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  // Тепловая карта на телефоне
  // ───────────────────────────────────────────────────────────────────────
  group('HeatGrid: телефон 390 px', () {
    const rows = <String>['Алиева А. М.', 'Бекова Б. А.'];
    const cols = <String>['Консультация', 'УЗИ', 'Фиброскан', 'ПЦР HCV'];
    final cells = <List<HeatCell?>>[
      <HeatCell?>[
        const HeatCell(215000),
        const HeatCell(98400),
        null,
        const HeatCell(12500000),
      ],
      <HeatCell?>[
        const HeatCell(1500),
        const HeatCell(null),
        const HeatCell(64250),
        const HeatCell(0),
      ],
    ];

    // Раньше ширина клетки была долей экрана (не меньше 56 px), и на
    // телефоне сокращённые суммы обрезались многоточием: «215 т…», «98,4 …».
    testWidgets('подписи клеток не обрезаны — карта шире экрана и '
        'листается', (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(width: 390, HeatGrid(rows: rows, columns: cols, cells: cells)),
      );
      for (final t in <String>[
        chartCompact(215000),
        chartCompact(98400),
        chartCompact(12500000),
        chartCompact(1500),
        chartCompact(64250),
      ]) {
        final para = tester.renderObject<RenderParagraph>(find.text(t));
        expect(para.didExceedMaxLines, isFalse, reason: '«$t» обрезана');
      }
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    // Заголовок колонки переносился ПОСРЕДИ слова: «Консульта / ция».
    testWidgets('заголовок колонки не рвётся посреди слова', (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(width: 390, HeatGrid(rows: rows, columns: cols, cells: cells)),
      );
      final one = tester.getSize(find.text('УЗИ')).height;
      expect(tester.getSize(find.text('Консультация')).height, one);
      expect(tester.getSize(find.text('Фиброскан')).height, one);
    });

    testWidgets('minCellWidth вызывающего соблюдается', (tester) async {
      await tester.pumpWidget(
        _host(
          width: 390,
          HeatGrid(
            rows: rows,
            columns: cols,
            cells: cells,
            minCellWidth: 150,
            rowLabelWidth: 90,
          ),
        ),
      );
      // Клетка «1 500» — та же ширина, что у всех: не уже 150.
      final box = find
          .ancestor(
            of: find.text(chartCompact(1500)),
            matching: find.byType(Container),
          )
          .first;
      expect(tester.getSize(box).width, greaterThanOrEqualTo(150));
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  // Палитра: пары, которые встречаются на одном графике
  // ───────────────────────────────────────────────────────────────────────
  group('палитра: различимость встречающихся пар', () {
    // Порог — как у validate_palette.js: обычное зрение ΔE ≥ 15 (жёсткий),
    // протан/дейтан ΔE ≥ 8. Пары — только те, что касаются на графике:
    // части одной стопки, части по разные стороны нуля, точка поверх
    // столбца, линия прошлого периода поверх столбца.
    void pass(String name, Color a, Color b) {
      final normal = _de(a, b);
      final cvd = math.min(_de(a, b, _protan), _de(a, b, _deutan));
      expect(normal, greaterThanOrEqualTo(15), reason: '$name: обычное зрение');
      expect(cvd, greaterThanOrEqualTo(8), reason: '$name: дальтонизм');
    }

    testWidgets('тёмная тема', (tester) async {
      final (_, d) = await _palettes(tester);
      pass('оплата долгов | поступило', d.debtPayments, d.income);
      pass('оплата долгов | прошлый период', d.debtPayments, d.previous);
      pass('счета в долг | начислено', d.accruedInvoices, d.accrued);
      pass('счета в долг | прошлый период', d.accruedInvoices, d.previous);
      pass('поступило | прошлый период', d.income, d.previous);
      pass('начислено | прошлый период', d.accrued, d.previous);
      pass('возвраты | поступило (через ноль)', d.refunds, d.income);
      pass('возвраты | начислено (через ноль)', d.refunds, d.accrued);
      pass('возвраты | расходы (одна стопка)', d.refunds, d.expense);
      pass('сальдо | поступило (точка на столбце)', d.saldo, d.income);
      pass('сальдо | расходы (точка на столбце)', d.saldo, d.expense);
      pass('сальдо | перемещения', d.saldo, d.muted);
      // Светлая ступень — светлее основной и в тёмной теме: «оплата
      // долгов» сверху стопки светлее «прямых продаж», как на белом.
      expect(
        d.debtPayments.computeLuminance(),
        greaterThan(d.income.computeLuminance()),
      );
      expect(
        d.accruedInvoices.computeLuminance(),
        greaterThan(d.accrued.computeLuminance()),
      );
    });

    testWidgets('светлая тема: цвета, выбранные не по утверждённому списку', (
      tester,
    ) async {
      final (l, _) = await _palettes(tester);
      pass('счета в долг | начислено', l.accruedInvoices, l.accrued);
      pass('сальдо | поступило', l.saldo, l.income);
      pass('сальдо | расходы', l.saldo, l.expense);
      pass('сальдо | перемещения', l.saldo, l.muted);
      pass('сальдо | возвраты', l.saldo, l.refunds);
    });

    testWidgets('числа в клетках тепловой карты читаются (≥ 4,5:1)', (
      tester,
    ) async {
      final (l, d) = await _palettes(tester);
      for (final p in <ChartPalette>[l, d]) {
        for (var i = 0; i < p.heat.length; i++) {
          expect(
            _contrast(p.heatText(i), p.heat[i]),
            greaterThanOrEqualTo(4.5),
            reason: '${p.dark ? 'тёмная' : 'светлая'}: ступень $i',
          );
        }
      }
      // Утверждённое на белом не тронуто: белый текст — только на последней.
      expect(l.heatText(4), const Color(0xFFFFFFFF));
      expect(l.heatText(3), ChartHex.ink);
    });

    testWidgets('части рейтинга по умолчанию — утверждённые ступени', (
      tester,
    ) async {
      final (l, d) = await _palettes(tester);
      expect(RankedBars.defaultPartColors(l.income, l), <Color>[
        l.income,
        l.debtPayments,
      ]);
      expect(RankedBars.defaultPartColors(d.accrued, d), <Color>[
        d.accrued,
        d.accruedInvoices,
      ]);
      for (final p in <ChartPalette>[l, d]) {
        for (final c in <Color>[p.expense, p.result, p.transfer]) {
          final parts = RankedBars.defaultPartColors(c, p);
          pass(
            '${p.dark ? 'тёмная' : 'светлая'} ступень $c',
            parts[0],
            parts[1],
          );
        }
      }
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  // Расходящиеся полосы (отчёт 11 по клиникам, отчёт 6 «по типу»)
  // ───────────────────────────────────────────────────────────────────────
  group('DivergingBars', () {
    const rows = <DivergingRow>[
      DivergingRow(
        label: 'Центр',
        right: <num?>[1000, 200],
        left: <num?>[100, 300],
        marker: 800,
        figures: <DivergingFigure>[DivergingFigure('Остаток наличных', 12400)],
      ),
      DivergingRow(
        label: 'Филиал',
        right: <num?>[null],
        left: <num?>[50],
        figures: <DivergingFigure>[DivergingFigure('Остаток наличных', null)],
      ),
      DivergingRow(
        label: 'Юг',
        right: <num?>[500, null],
        left: <num?>[null, null],
        marker: null,
      ),
    ];
    const right = <DivergingSeries>[
      DivergingSeries('Поступило', ChartHex.income),
      DivergingSeries('Оплата долгов', ChartHex.debtPayments),
    ];
    const left = <DivergingSeries>[
      DivergingSeries('Возвраты', ChartHex.refunds),
      DivergingSeries('Расходы', ChartHex.expense),
    ];
    const marker = DivergingSeries('Результат', ChartHex.result);

    test('геометрия: одна ось, стопки от нуля, зазор 2 px, «—» вместо '
        'неизвестного', () {
      final g = DivergingGeometry.compute(rows: rows, width: 600);
      final z = g.x(0);
      // Ось общая: известное справа и слева и точка — внутри шкалы.
      expect(g.scale.max, greaterThanOrEqualTo(1200));
      expect(g.scale.min, lessThanOrEqualTo(-400));
      // Центр: справа две части от нуля наружу, между ними 2 px.
      final aR = g.marksOf(0).where((m) => !m.left).toList();
      expect(aR.map((m) => m.series), <int>[0, 1]);
      expect(aR[0].x0, closeTo(z, 0.01));
      expect(aR[0].x1, closeTo(g.x(1000), 0.01));
      expect(aR[1].x0 - aR[0].x1, closeTo(2, 0.01));
      expect(aR[1].x1, closeTo(g.x(1200), 0.01));
      expect(aR.last.roundEnd, isTrue);
      expect(aR.first.roundEnd, isFalse);
      // Слева — тоже от нуля наружу.
      final aL = g.marksOf(0).where((m) => m.left).toList();
      expect(aL.map((m) => m.series), <int>[0, 1]);
      expect(aL[0].x1, closeTo(z, 0.01));
      expect(aL[0].x0, closeTo(g.x(-100), 0.01));
      expect(aL[0].x0 - aL[1].x1, closeTo(2, 0.01));
      expect(aL[1].x0, closeTo(g.x(-400), 0.01));
      expect(aL.last.roundEnd, isTrue);
      // Филиал: справа неизвестно — только заглушка 28 px от нуля, не ноль.
      final bR = g.marksOf(1).where((m) => !m.left).toList();
      expect(bR, hasLength(1));
      expect(bR.single.kind, DivergingMarkKind.unknown);
      expect(bR.single.series, -1);
      expect(bR.single.width, closeTo(DivergingGeometry.stubWidth, 0.01));
      expect(bR.single.x0, closeTo(z, 0.01));
      // Юг: справа известная часть без скругления и заглушка за ней; слева
      // всё неизвестно — одна заглушка у нуля.
      final cR = g.marksOf(2).where((m) => !m.left).toList();
      expect(cR.map((m) => m.kind), <DivergingMarkKind>[
        DivergingMarkKind.solid,
        DivergingMarkKind.unknown,
      ]);
      expect(cR.first.roundEnd, isFalse);
      expect(cR[1].x0 - cR[0].x1, closeTo(2, 0.01));
      final cL = g.marksOf(2).where((m) => m.left).toList();
      expect(cL.single.kind, DivergingMarkKind.unknown);
      expect(cL.single.x1, closeTo(z, 0.01));
    });

    // Раньше поля под подписи были общими — по самой широкой подписи и
    // заглушке с каждой стороны, — и на телефоне полосам оставалось меньше
    // трети ширины. Теперь у каждой строки помещается своё.
    test('подпись каждой строки помещается, полосам — наибольшая ширина', () {
      const rightExtra = <double>[80, 40, 120];
      const leftExtra = <double>[60, 30, 50];
      final g = DivergingGeometry.fit(
        rows: rows,
        width: 300,
        rightExtra: rightExtra,
        leftExtra: leftExtra,
      );
      for (var i = 0; i < rows.length; i++) {
        expect(
          g.x(rows[i].rightKnown) + rightExtra[i],
          lessThanOrEqualTo(300.01),
          reason: 'справа, строка $i',
        );
        expect(
          g.x(-rows[i].leftKnown) - leftExtra[i],
          greaterThanOrEqualTo(-0.01),
          reason: 'слева, строка $i',
        );
      }
      final span = g.x(g.scale.max) - g.x(g.scale.min);
      // Общие поля дали бы 300 − 120 − 60 = 120 px.
      expect(span, greaterThan(300 - 120 - 60 + 20));
    });

    test('толщина полосы не больше 24 px', () {
      expect(
        const DivergingBars(
          rows: rows,
          right: right,
          thickness: 40,
        ).barThickness,
        24,
      );
      expect(
        const DivergingBars(rows: rows, right: right).barThickness,
        lessThanOrEqualTo(24),
      );
    });

    testWidgets('подписи на концах, «—» у неизвестного, цифры текстом', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const DivergingBars(
            rows: rows,
            right: right,
            left: left,
            marker: marker,
          ),
        ),
      );
      expect(find.text(chartMoney(1200)), findsOneWidget);
      expect(find.text('−${chartMoney(400)}'), findsOneWidget);
      expect(find.text('−${chartMoney(50)}'), findsOneWidget);
      // Часть неизвестна — итог «не менее»; всё неизвестно — «—».
      expect(find.text('не менее ${chartMoney(500)}'), findsOneWidget);
      expect(find.text('—'), findsNWidgets(2));
      // «Остаток наличных» — текстом, не полосой; неизвестный — «—».
      expect(
        find.textContaining('Остаток наличных ${chartMoney(12400)}'),
        findsOneWidget,
      );
      expect(find.textContaining('Остаток наличных —'), findsOneWidget);
      // Легенда: ряды, точка и «не посчитано».
      for (final l in <String>[
        'Поступило',
        'Оплата долгов',
        'Возвраты',
        'Расходы',
        'Результат',
        'Не посчитано — не ноль',
      ]) {
        expect(find.text(l), findsOneWidget, reason: l);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('нажатие на строку — расшифровка этой строки', (tester) async {
      int? tapped;
      await tester.pumpWidget(
        _host(
          DivergingBars(
            rows: rows,
            right: right,
            left: left,
            onTap: (i) => tapped = i,
          ),
        ),
      );
      await tester.tap(find.text('Филиал'));
      expect(tapped, 1);
    });

    testWidgets('итог для чтения с экрана — словами, с «не посчитано»', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _host(
          const DivergingBars(
            rows: rows,
            right: right,
            left: left,
            marker: marker,
          ),
        ),
      );
      final node = tester.getSemantics(find.byType(DivergingBars));
      final label = node.label;
      expect(label, contains('Центр'));
      expect(label, contains('Поступило'));
      expect(label, contains('не посчитано'));
      handle.dispose();
    });

    testWidgets('легенда отдельно — для ChartCard', (tester) async {
      final items = DivergingBars.legendItems(
        rows: rows,
        right: right,
        left: left,
        marker: marker,
      );
      expect(items.map((i) => i.label), <String>[
        'Поступило',
        'Оплата долгов',
        'Возвраты',
        'Расходы',
        'Результат',
        'Не посчитано — не ноль',
      ]);
      // Результат — одинокая точка без линии: в легенде точка, а не «линия
      // с точкой» (сверщик: метка легенды не совпадала с графиком).
      expect(items[4].kind, ChartLegendKind.point);
      expect(items[5].kind, ChartLegendKind.unknown);
      // С showLegend: false своя легенда не рисуется (её покажет карточка).
      await tester.pumpWidget(
        _host(
          const DivergingBars(
            rows: rows,
            right: right,
            left: left,
            showLegend: false,
          ),
        ),
      );
      expect(find.text('Оплата долгов'), findsNothing);
    });

    testWidgets('телефон: подписи в карточке, деления оси не наезжают', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const wide = <DivergingRow>[
        DivergingRow(
          label: 'Центр',
          right: <num?>[612400],
          left: <num?>[153500],
        ),
        DivergingRow(
          label: 'Ош',
          right: <num?>[136200],
          left: <num?>[null, 51800],
        ),
        DivergingRow(label: 'Нарын', right: <num?>[18400], left: <num?>[26300]),
      ];
      await tester.pumpWidget(
        _host(
          width: 390,
          const DivergingBars(rows: wide, right: right, left: left),
        ),
      );
      // На телефоне итоги сокращённые, и каждая подпись — в пределах 390.
      for (final t in <String>[
        chartCompact(612400),
        '−${chartCompact(153500)}',
        'не менее ${chartCompact(51800)}',
      ]) {
        final r = tester.getRect(find.text(t));
        expect(r.left, greaterThanOrEqualTo(0), reason: t);
        expect(r.right, lessThanOrEqualTo(390), reason: t);
      }
      // Полосы занимают больше половины ширины.
      final g = DivergingGeometry.fit(rows: wide, width: 390, ticks: 2);
      expect(g.x(g.scale.max) - g.x(g.scale.min), greaterThan(195));
      // Подписи делений не наезжают одна на другую.
      final rects = <Rect>[
        for (final t in DivergingGeometry.scaleOf(wide, ticks: 2).ticks)
          if (find.text(chartCompact(t)).evaluate().isNotEmpty)
            tester.getRect(find.text(chartCompact(t)).last),
      ];
      expect(rects.length, greaterThanOrEqualTo(2));
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(rects[i].overlaps(rects[j]), isFalse);
        }
      }
    });

    for (final dark in <bool>[false, true]) {
      testWidgets('телефон 390 px${dark ? ', тёмная тема' : ''}: без '
          'переполнения', (tester) async {
        tester.view.physicalSize = const Size(390, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _host(
            width: 390,
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            const DivergingBars(
              rows: rows,
              right: right,
              left: left,
              marker: marker,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Центр'), findsOneWidget);
      });
    }
  });

  // ───────────────────────────────────────────────────────────────────────
  // Малые графики (отчёт 11 «по дням»: по клинике на панель)
  // ───────────────────────────────────────────────────────────────────────
  group('SmallMultiples', () {
    List<SmallMultiplePanel> panels() => <SmallMultiplePanel>[
      const SmallMultiplePanel(label: 'Центр', values: <num?>[100, 300, 200]),
      const SmallMultiplePanel(label: 'Север', values: <num?>[50, null, 80]),
      const SmallMultiplePanel(label: 'Юг', values: <num?>[40, 60, 70]),
      const SmallMultiplePanel(label: 'Запад', values: <num?>[30, 20, 10]),
      const SmallMultiplePanel(
        label: 'Восток',
        values: <num?>[null, null, null],
      ),
      const SmallMultiplePanel(label: 'Ош', values: <num?>[10, null, 5]),
      const SmallMultiplePanel(label: 'Нарын', values: <num?>[20, null, 1]),
      const SmallMultiplePanel(label: 'Талас', values: <num?>[5, null, null]),
    ];

    test('первые 5 и «Прочие»: сумма по слотам, «не менее» и неизвестно', () {
      final f = foldSmallMultiples(panels(), 5);
      expect(f.shown.map((p) => p.label), <String>[
        'Центр',
        'Север',
        'Юг',
        'Запад',
        'Восток',
      ]);
      expect(f.othersCount, 3);
      final o = f.others!;
      expect(o.label, 'Прочие (3)');
      // Слот 0: 10 + 20 + 5; слот 1 — все три неизвестны; слот 2 — 5 + 1 и
      // одна неизвестная — нижняя граница.
      expect(o.values, <num?>[35, null, 6]);
      expect(o.partial, <int>{2});
      // Хвост из одной панели не сворачивается.
      final g = foldSmallMultiples(panels().take(6).toList(), 5);
      expect(g.others, isNull);
      expect(g.shown, hasLength(6));
    });

    test('одна шкала на всех — по наибольшему значению', () {
      final f = foldSmallMultiples(panels(), 5);
      final s = SmallMultiples.sharedScale(<SmallMultiplePanel>[
        ...f.shown,
        f.others!,
      ]);
      expect(s.min, 0);
      expect(s.max, greaterThanOrEqualTo(300));
    });

    test('метки: неизвестно — штриховка у нуля, «ещё идёт» — штриховка '
        'столбца, «не менее» — колпачок', () {
      const scale = ChartScale(0, 400, 100);
      final m = smallMultipleMarks(
        values: const <num?>[100, null, 200, 0],
        partial: const <int>{2},
        running: const <int>{0},
        size: const Size(200, 100),
        scale: scale,
      );
      final s0 = m.where((x) => x.slot == 0).toList();
      expect(s0.single.kind, SmallMarkKind.running);
      expect(s0.single.rect.bottom, closeTo(100, 0.01));
      expect(s0.single.rect.top, closeTo(75, 0.01));
      final s1 = m.where((x) => x.slot == 1).toList();
      expect(s1.single.kind, SmallMarkKind.unknown);
      expect(s1.single.rect.bottom, closeTo(100, 0.01));
      final s2 = m.where((x) => x.slot == 2).toList();
      expect(s2.map((x) => x.kind), <SmallMarkKind>[
        SmallMarkKind.solid,
        SmallMarkKind.unknown,
      ]);
      expect(s2.first.roundEnd, isFalse);
      expect(s2.last.rect.bottom, lessThan(s2.first.rect.top));
      // Ноль — это ноль: ничего не рисуется.
      expect(m.where((x) => x.slot == 3), isEmpty);
    });

    testWidgets('рабочий стол: заголовки с итогами, шкала словами, '
        '«Прочие»', (tester) async {
      tester.view.physicalSize = const Size(1100, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      int? tapped;
      await tester.pumpWidget(
        _host(
          width: 1000,
          SmallMultiples(
            panels: panels(),
            slotLabels: const <String>['01.12', '02.12', '03.12'],
            color: ChartHex.income,
            running: const <int>{2},
            onTap: (i) => tapped = i,
          ),
        ),
      );
      expect(find.text('Центр'), findsOneWidget);
      expect(find.text(chartMoney(600)), findsOneWidget);
      // Север: один день неизвестен — итог «не менее».
      expect(find.text('не менее ${chartMoney(130)}'), findsOneWidget);
      // Восток: всё неизвестно — «—», не «0».
      expect(find.text('—'), findsOneWidget);
      expect(find.text('Прочие (3)'), findsOneWidget);
      expect(find.text('не менее ${chartMoney(41)}'), findsOneWidget);
      expect(find.textContaining('Шкала у всех одна'), findsOneWidget);
      expect(find.text('Ещё идёт'), findsOneWidget);
      expect(find.text('Не посчитано — не ноль'), findsOneWidget);
      // Панели в несколько колонок.
      final xs = <double>{
        for (final t in <String>['Центр', 'Север', 'Юг'])
          tester.getTopLeft(find.text(t)).dx,
      };
      expect(xs.length, greaterThan(1));
      await tester.tap(find.text('Юг'));
      expect(tapped, 2);
      expect(tester.takeException(), isNull);
    });

    for (final dark in <bool>[false, true]) {
      testWidgets('телефон 390 px${dark ? ', тёмная тема' : ''}: одна '
          'колонка панелей', (tester) async {
        tester.view.physicalSize = const Size(390, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _host(
            width: 390,
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            SmallMultiples(
              panels: panels(),
              slotLabels: const <String>['01.12', '02.12', '03.12'],
              color: ChartHex.income,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final xs = <double>{
          for (final t in <String>['Центр', 'Север', 'Юг', 'Прочие (3)'])
            tester.getTopLeft(find.text(t)).dx,
        };
        expect(xs, hasLength(1));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
