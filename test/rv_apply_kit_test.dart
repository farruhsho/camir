import 'dart:math' as math;

import 'package:cadmir/core/charts/charts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Набор графиков: замечания трёх сверщиков после переделки отчётов
/// (подписи столбцов, шкала, линия прошлого периода, контраст, легенда,
/// штриховки). Каждая проверка падала на прежнем коде по своей причине.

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

Future<ChartPalette> _palette(WidgetTester tester, Brightness b) async {
  late ChartPalette p;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: b),
      home: Builder(
        builder: (c) {
          p = ChartPalette.of(c);
          return const SizedBox();
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return p;
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Геометрия и сдвиг сверху, по которым нарисован единственный график.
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

Rect _inkRect(WidgetTester tester, Finder f) {
  final r = tester.getRect(f);
  final p = tester.renderObject<RenderParagraph>(f);
  final w = p.getMaxIntrinsicWidth(double.infinity);
  // Подписи оси — по центру своей рамки: текст уже рамки стоит в её
  // середине, шире — выходит в обе стороны.
  return Rect.fromCenter(center: r.center, width: w, height: r.height);
}

/// Подписи оси «xNN.11», хоть чуть заходящие в окно [view] прокрутки.
Set<String> _visibleAxisLabels(WidgetTester tester, Rect view) => <String>{
  for (final e in find.textContaining(RegExp(r'^x\d')).evaluate())
    if (_inkRect(tester, find.byWidget(e.widget)) case final r
        when r.right > view.left && r.left < view.right)
      (e.widget as Text).data!,
};

/// Ни одна видимая подпись оси не режется краем окна [view].
void _expectAxisLabelsInside(WidgetTester tester, Rect view, String stage) {
  for (final e in find.textContaining(RegExp(r'^x\d')).evaluate()) {
    final r = _inkRect(tester, find.byWidget(e.widget));
    if (r.right <= view.left || r.left >= view.right) continue;
    expect(
      r.left >= view.left - 0.5 && r.right <= view.right + 0.5,
      isTrue,
      reason:
          '$stage: «${(e.widget as Text).data}» $r режется краем окна '
          '$view',
    );
  }
}

void main() {
  // ── Линия прошлого периода: ноль — не «не посчитано» ─────────────────────
  // Сверщик: [100, 0, 100] и [100, null, 100] давали одинаковые куски линии
  // — настоящий нулевой день прошлого периода читался как непрочитанный.
  test('прошлый период: 0 — отрезок на нуле, null — разрыв', () {
    List<ColumnDatum> cols(num? mid) => <ColumnDatum>[
      const ColumnDatum(label: '1', above: <num?>[100], previous: 100),
      ColumnDatum(label: '2', above: const <num?>[100], previous: mid),
      const ColumnDatum(label: '3', above: <num?>[100], previous: 100),
    ];
    final zero = ColumnGeometry.compute(
      columns: cols(0),
      size: const Size(300, 200),
    );
    final unknown = ColumnGeometry.compute(
      columns: cols(null),
      size: const Size(300, 200),
    );
    expect(unknown.previousRuns, hasLength(2));
    expect(zero.previousRuns, hasLength(3));
    // Ноль — свой кусок из двух точек на нуле, без вертикалей к соседям.
    final z = zero.previousRuns[1];
    expect(z, hasLength(2));
    expect(z.first.dy, closeTo(zero.y(0), 0.01));
    expect(z.last.dy, closeTo(zero.y(0), 0.01));
    expect(z.first.dx, closeTo(100, 0.01));
    expect(z.last.dx, closeTo(200, 0.01));
  });

  // ── Шкала: под нулём есть деление ───────────────────────────────────────
  // Сверщик (отчёт 11 по дням, телефон): низ −49 500 при шаге 50 000 —
  // делений под нулём нет, треть графика без линии и подписи.
  test('шкала: минус −45 тыс при 5 делениях — деление под нулём есть', () {
    final s = columnScale(-45000, 61600, maxTicks: 5);
    expect(s.ticks.any((t) => t < 0), isTrue, reason: '${s.ticks}');
    expect(s.min, lessThanOrEqualTo(-45000));
    expect(s.ticks.length, lessThanOrEqualTo(5));
    // Крупный минус при укрупнённом шаге — по-прежнему с запасом.
    final big = columnScale(-127000, 61600, maxTicks: 5);
    expect(big.min, greaterThan(-150000));
    expect(big.min, lessThanOrEqualTo(-127000));
  });

  // ── Подпись сегодняшнего столбца — над своим столбцом ──────────────────
  // Сверщик: «17,4 тыс» (сегодня) прижималась к правому краю, ложилась на
  // соседний столбец и поднималась над ним — читалась как его значение.
  group('подпись последнего столбца', () {
    Future<void> pump(
      WidgetTester tester,
      List<ColumnDatum> cols, {
      double width = 340,
    }) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          width: width,
          ColumnChart(
            series: const <ColumnSeries>[
              ColumnSeries('Поступило', ChartHex.income),
            ],
            height: 196,
            minSlot: 26,
            valueFormat: (v) => '§${chartCompact(v)}',
            columns: cols,
          ),
        ),
      );
    }

    void expectOwn(WidgetTester tester, List<ColumnDatum> cols) {
      final (geo, top) = _drawn(tester);
      final plot = tester.getRect(
        find
            .descendant(
              of: find.byType(ColumnChart),
              matching: find.byType(CustomPaint),
            )
            .first,
      );
      for (final e in find.textContaining('§').evaluate()) {
        final text = (e.widget as Text).data!;
        final f = find.byWidget(e.widget);
        final r = tester.getRect(f).shift(-plot.topLeft);
        // Какой столбец подписан — по тексту.
        final i = <int>[
          for (var k = 0; k < cols.length; k++)
            if ('§${chartCompact(cols[k].aboveKnown)}' == text) k,
        ].single;
        final c = r.center.dx;
        expect(
          c,
          inInclusiveRange(geo.x(i) - geo.slot / 2, geo.x(i) + geo.slot / 2),
          reason: '«$text»: центр подписи вне своего столбца $i',
        );
        final natural = top + geo.y(cols[i].aboveKnown);
        expect(
          r.bottom,
          greaterThanOrEqualTo(natural - r.height - 6),
          reason: '«$text» поднята над соседями: $r, верх столбца $natural',
        );
      }
    }

    testWidgets('7 столбцов, сегодня ниже соседа', (tester) async {
      const v = <num>[61600, 16000, 19000, 60000, 53000, 50000, 17400];
      final cols = <ColumnDatum>[
        for (var i = 0; i < v.length; i++)
          ColumnDatum(label: 'd$i', above: <num?>[v[i]], running: i == 6),
      ];
      await pump(tester, cols);
      expectOwn(tester, cols);
    });

    testWidgets('30 столбцов с прокруткой, сегодня ниже соседа', (
      tester,
    ) async {
      final cols = <ColumnDatum>[
        for (var i = 0; i < 30; i++)
          ColumnDatum(
            label: 'd$i',
            above: <num?>[i == 29 ? 1200 : (i == 28 ? 35900 : 9000 + i * 100)],
            running: i == 29,
          ),
      ];
      await pump(tester, cols);
      expectOwn(tester, cols);
    });
  });

  // ── Подписи оси X у края окна прокрутки ─────────────────────────────────
  // Сверщик: график открывается прокрученным в конец, и первая видимая
  // подпись резалась краем — «1.11» вместо «21.11».
  testWidgets('подпись оси X не режется краем прокрутки', (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (var n = 26; n <= 33; n++) {
      final cols = <ColumnDatum>[
        for (var i = 0; i < n; i++)
          ColumnDatum(
            label: 'x${(i + 10).toString().padLeft(2, '0')}.11',
            above: <num?>[1000 + i * 10],
          ),
      ];
      await tester.pumpWidget(
        _host(
          width: 340,
          ColumnChart(
            key: ValueKey<int>(n),
            series: const <ColumnSeries>[
              ColumnSeries('Поступило', ChartHex.income),
            ],
            height: 196,
            minSlot: 26,
            columns: cols,
          ),
        ),
      );
      final scroller = find.descendant(
        of: find.byType(ColumnChart),
        matching: find.byType(SingleChildScrollView),
      );
      final view = tester.getRect(scroller);
      _expectAxisLabelsInside(tester, view, 'n=$n');
      // Сверщик (R-4): проверка стояла только на открытии — и оставалась
      // зелёной, даже когда сдвиг прокрутки не обновлялся вовсе. Обещано
      // «пересчитывается при прокрутке» — значит, и после листания.
      await tester.drag(scroller, const Offset(137, 0));
      await tester.pumpAndSettle();
      _expectAxisLabelsInside(tester, view, 'n=$n, после листания');
    }
  });

  // ── Подписи оси X: прокрутка пропала и вернулась ────────────────────────
  // Сверщик (R-3): сдвиг брался из уведомлений прокрутки. Листнули назад,
  // переключили 30 дней → 7 (прокрутки нет) → 30: новая прокрутка
  // открывается на нуле без уведомления, а проверка края брала старый сдвиг
  // — прятала подпись посреди окна и показывала обрубок у края.
  testWidgets('подписи оси X: прокрутка пропала и вернулась — сдвиг свежий', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    List<ColumnDatum> cols(int n) => <ColumnDatum>[
      for (var i = 0; i < n; i++)
        ColumnDatum(
          label: 'x${(i + 10).toString().padLeft(2, '0')}.11',
          above: <num?>[1000 + i * 10],
        ),
    ];
    Widget chart(int n) => _host(
      width: 340,
      ColumnChart(
        // Один ключ на все шаги: то же состояние, как на «Обзоре».
        key: const ValueKey<String>('one'),
        series: const <ColumnSeries>[
          ColumnSeries('Поступило', ChartHex.income),
        ],
        height: 196,
        minSlot: 26,
        columns: cols(n),
      ),
    );
    final scroller = find.descendant(
      of: find.byType(ColumnChart),
      matching: find.byType(SingleChildScrollView),
    );
    for (var n = 26; n <= 33; n++) {
      await tester.pumpWidget(chart(n));
      await tester.pumpAndSettle();
      final fresh = _visibleAxisLabels(tester, tester.getRect(scroller));
      await tester.drag(scroller, const Offset(137, 0));
      await tester.pumpAndSettle();
      await tester.pumpWidget(chart(5));
      await tester.pumpAndSettle();
      expect(scroller, findsNothing, reason: '5 столбцов не листаются');
      await tester.pumpWidget(chart(n));
      await tester.pumpAndSettle();
      final view = tester.getRect(scroller);
      _expectAxisLabelsInside(tester, view, 'n=$n, прокрутка вернулась');
      expect(
        _visibleAxisLabels(tester, view),
        fresh,
        reason: 'n=$n: вернулись к тому же окну — подписи те же',
      );
    }
  });

  // ── «Не менее» у столбца по неполным данным ─────────────────────────────
  testWidgets('неполный столбец подписан «не менее»', (tester) async {
    await tester.pumpWidget(
      _host(
        ColumnChart(
          series: const <ColumnSeries>[ColumnSeries('Долг', ChartHex.income)],
          labels: ColumnLabels.all,
          minSlot: 56,
          columns: const <ColumnDatum>[
            ColumnDatum(label: '0–30', above: <num?>[44000], partial: true),
            ColumnDatum(label: '31–60', above: <num?>[18000], partial: true),
          ],
        ),
      ),
    );
    expect(find.text('не менее 44 тыс'), findsOneWidget);
    expect(find.text('не менее 18 тыс'), findsOneWidget);
  });

  // ── Тёмная тема: текст на заливке ───────────────────────────────────────
  // Сверщик: белые «50 %» на светлых тёмных заливках — 2,6–2,9:1.
  testWidgets('тёмная тема: текст на заливке способов оплаты ≥ 4,5:1', (
    tester,
  ) async {
    final p = await _palette(tester, Brightness.dark);
    for (final f in <Color>[p.cash, p.card, p.transfer]) {
      expect(
        _contrast(p.onFill(f), f),
        greaterThanOrEqualTo(4.5),
        reason: 'заливка $f',
      );
    }
    // Светлая тема — как в макете: белый по бирюзе.
    final l = await _palette(tester, Brightness.light);
    expect(l.onFill(l.cash), const Color(0xFFFFFFFF));
  });

  // ── Вторичный текст плиток и чипов ──────────────────────────────────────
  // Сверщик: «не в итогах», «вся клиника», «не посчитано» — #8C9C97 на
  // белом, 2,87:1.
  testWidgets('чип и плитка: «не посчитано» и пометка охвата ≥ 4,5:1', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const Column(
          children: [
            FigureChip(label: 'Чип', value: null, scope: 'вся клиника'),
            StatTile(label: 'Плитка', value: null, scope: 'без отбора'),
          ],
        ),
      ),
    );
    for (final t in <String>['не посчитано', '· вся клиника', 'без отбора']) {
      for (final e in find.textContaining(t, findRichText: true).evaluate()) {
        final para = e.renderObject! as RenderParagraph;
        Color? color;
        para.text.visitChildren((span) {
          if (span is TextSpan &&
              (span.text ?? '').contains(t) &&
              span.style?.color != null) {
            color = span.style!.color;
          }
          return true;
        });
        color ??= para.text.style?.color;
        expect(
          _contrast(color!, ChartHex.surface),
          greaterThanOrEqualTo(4.5),
          reason: '«$t» цветом $color',
        );
      }
    }
  });

  // ── Открытая смена видна штриховкой ─────────────────────────────────────
  // Сверщик: открытая смена с остатком «как на начало» — волосок 2 px, на
  // нём штриховки «Смена ещё открыта» не разглядеть.
  testWidgets('открытая смена — штриховка не ниже 10 px', (tester) async {
    await tester.pumpWidget(
      _host(
        const LevelRangeChart(
          color: ChartHex.income,
          data: <LevelDatum>[
            LevelDatum(label: '01', from: 1000, to: 5000),
            LevelDatum(label: '02', from: 5000, to: 5000, running: true),
          ],
        ),
      ),
    );
    final paint = find
        .descendant(
          of: find.byType(LevelRangeChart),
          matching: find.byType(CustomPaint),
        )
        .last;
    // Фон штриховки — прямоугольник цвета «ещё идёт» высотой не меньше 10.
    expect(
      tester.renderObject(paint),
      paints..something((method, args) {
        if (method != #drawRect) return false;
        final rect = args.first as Rect;
        final paint = args[1] as Paint;
        return paint.color != ChartHex.income &&
            paint.style == PaintingStyle.fill &&
            rect.height >= 10 &&
            rect.width < 30;
      }),
    );
  });

  // ── Подпись строки тепловой карты — без разрыва слова ───────────────────
  // Сверщик (телефон, 104 px): «Капельница (ге / патопротектор)».
  testWidgets('строка тепловой карты не рвётся посреди слова', (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        width: 360,
        HeatGrid(
          rows: const <String>['Капельница (гепатопротектор)', 'УЗИ'],
          columns: const <String>['Врач А', 'Врач Б'],
          rowLabelWidth: 104,
          minCellWidth: 68,
          cells: const <List<HeatCell?>>[
            <HeatCell?>[HeatCell(1000), HeatCell(2000)],
            <HeatCell?>[HeatCell(500), null],
          ],
        ),
      ),
    );
    final f = find.text('Капельница (гепатопротектор)');
    final para = tester.renderObject<RenderParagraph>(f);
    final text = 'Капельница (гепатопротектор)';
    final lines = para.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    // Строки начинаются только с начала слова.
    final starts = <double>{for (final b in lines) b.top};
    if (starts.length > 1) {
      for (final top in starts.skip(1)) {
        final first = lines.firstWhere((b) => b.top == top);
        final pos = para.getPositionForOffset(
          Offset(first.left + 0.5, first.top + 1),
        );
        final before = pos.offset == 0 ? ' ' : text[pos.offset - 1];
        expect(
          before == ' ' || before == '(',
          isTrue,
          reason:
              'строка начинается посреди слова: …${text.substring(pos.offset)}',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  // ── Легенда: одинокая точка — точка, а не «линия с точкой» ──────────────
  testWidgets('легенда: точка без линии у «Результата» расходящихся полос', (
    tester,
  ) async {
    final items = DivergingBars.legendItems(
      rows: const <DivergingRow>[
        DivergingRow(
          label: 'А',
          right: <num?>[100],
          left: <num?>[20],
          marker: 80,
        ),
      ],
      right: const <DivergingSeries>[
        DivergingSeries('Поступило', ChartHex.income),
      ],
      left: const <DivergingSeries>[
        DivergingSeries('Расходы', ChartHex.expense),
      ],
      marker: const DivergingSeries('Результат', ChartHex.result),
    );
    final result = items.firstWhere((i) => i.label == 'Результат');
    expect(result.kind, ChartLegendKind.point);
    expect(result.markKind, 'dot');
    await tester.pumpWidget(_host(ChartLegend(items: items)));
    // У точки нет линии 16×2.
    final row = find.ancestor(
      of: find.text('Результат'),
      matching: find.byType(Row),
    );
    final lines = find.descendant(
      of: row.first,
      matching: find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.constraints?.maxWidth == 16 &&
            w.constraints?.maxHeight == 2,
      ),
    );
    expect(lines, findsNothing);
  });

  // ── Цвета вне палитры ───────────────────────────────────────────────────
  testWidgets('фон перемещения — цвет палитры', (tester) async {
    final l = await _palette(tester, Brightness.light);
    expect(ChartHex.moveBg, const Color(0xFFE4EAE7));
    expect(l.moveBg, ChartHex.moveBg);
    expect(chartMoveBackground(l), l.moveBg);
    final d = await _palette(tester, Brightness.dark);
    expect(d.moveBg, d.track);
  });

  // ── Рейтинг: доли от неполной базы не печатаются ────────────────────────
  testWidgets('рейтинг: sharesHidden — без процентов и с объяснением', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const RankedBars(
          color: ChartHex.accrued,
          sharesHidden: true,
          items: <RankedItem>[
            RankedItem(label: 'А', value: 6500),
            RankedItem(label: 'Б', value: 1300),
          ],
        ),
      ),
    );
    expect(
      find.textContaining(RegExp(r'\d %'), findRichText: true),
      findsNothing,
    );
    expect(find.text(RankedBars.partialSharesNote), findsOneWidget);
  });
}
