import 'package:cadmir/core/charts/charts.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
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

    test('малые возвраты не растягивают ось вниз на целый шаг', () {
      final s = ChartScale.of(-2500, 61600);
      expect(s.max, 80000);
      expect(s.min, greaterThan(-20000));
      expect(s.ticks.first, 0);
    });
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
      // столбцом, а не над последним.
      final max = find.text('§61600');
      if (max.evaluate().isNotEmpty) {
        final r = tester.getRect(max);
        final chart = tester.getRect(find.byType(ColumnChart));
        // Ось слева 34 px, 12 столбцов на 326 px.
        final slot = (chart.width - 34) / 12;
        final colCenter = chart.left + 34 + slot * 10.5;
        expect((r.center.dx - colCenter).abs(), lessThan(slot / 2));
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

    testWidgets('нажатие — расшифровка столбца', (tester) async {
      int? tapped;
      await tester.pumpWidget(
        _host(
          ColumnChart(
            series: _two,
            onTap: (i) => tapped = i,
            columns: const <ColumnDatum>[
              ColumnDatum(label: '01', above: <num?>[100, 0]),
              ColumnDatum(label: '02', above: <num?>[200, 50]),
            ],
          ),
          width: 400,
        ),
      );
      final box = tester.getRect(find.byType(ColumnChart));
      // Правая половина области рисования — второй столбец.
      await tester.tapAt(Offset(box.right - 20, box.center.dy));
      expect(tapped, 1);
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
}
