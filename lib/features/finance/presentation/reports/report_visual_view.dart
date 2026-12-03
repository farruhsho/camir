import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../reports/report_engine.dart';
import '../../reports/report_visuals.dart';

/// Наглядная часть открытого отчёта: главная цифра и плитки, карточки
/// графиков с переключателем «График | Таблица». Рисует чистую модель
/// [ReportVisual] (`reports/report_visuals.dart`) общим набором
/// `core/charts` — своих сумм здесь нет.

/// Что пользователь выбрал на графиках отчёта: свёрнут ли график
/// («Таблица») и какой вариант открыт («Поступило | Начислено»).
///
/// Хранится вкладкой отчётов рядом с видом таблицы: смена периода и
/// переход между вкладками выбор не сбрасывают.
@immutable
class ReportVisualPrefs {
  const ReportVisualPrefs({
    this.tableOnly = false,
    this.variants = const <String, int>{},
  });

  /// Выбрана «Таблица»: графики свёрнуты до заголовка.
  final bool tableOnly;

  /// Выбранный вариант по id графика.
  final Map<String, int> variants;

  ReportVisualPrefs copyWith({bool? tableOnly, Map<String, int>? variants}) =>
      ReportVisualPrefs(
        tableOnly: tableOnly ?? this.tableOnly,
        variants: variants ?? this.variants,
      );
}

String _figureNumber(num v, ReportValueType type, {bool signed = false}) =>
    switch (type) {
      ReportValueType.money => chartMoney(v, signed: signed),
      ReportValueType.percent => '${chartCount(v)} %',
      _ => chartCount(v),
    };

String _unitOf(ReportValueType type) =>
    type == ReportValueType.money ? 'сом' : '';

FigureDelta? _delta(ReportDelta? d, ReportValueType type, {bool long = false}) {
  if (d == null) return null;
  return FigureDelta(
    d.text(type, withAmount: long),
    direction: d.direction,
    good: d.good,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Плитки
// ─────────────────────────────────────────────────────────────────────────────

/// Главная цифра и плитки показателей. Цифры [ReportData.summary], которых
/// нет среди плиток модели (показатели всей клиники: «Уникальных
/// пациентов»), — тоже плитками, с пометкой «вся клиника».
class ReportFiguresView extends StatelessWidget {
  const ReportFiguresView({
    super.key,
    required this.visual,
    required this.summary,
    this.compact = false,
  });

  final ReportVisual visual;
  final List<ReportFigure> summary;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final hero = visual.hero;
    final tiles = <Widget>[
      for (final f in visual.stats) _stat(f),
      for (final f in summary)
        if (!visual.usedSummary.contains(f.label))
          StatTile(
            label: f.label,
            value: f.value,
            unit: _unitOf(f.type),
            signed: f.signed,
            sub: f.hint,
            scope: 'вся клиника',
            compact: compact,
            format: (v, {bool signed = false}) =>
                _figureNumber(v, f.type, signed: signed),
          ),
    ];
    final heroTile = hero == null
        ? null
        : HeroFigureTile(
            label: hero.label,
            value: hero.value,
            unit: _unitOf(hero.type),
            partial: hero.partial,
            signed: hero.signed,
            caption: hero.sub,
            delta: _delta(hero.delta, hero.type, long: !compact),
            sparkline: hero.sparkline,
            compact: compact,
            format: (v, {bool signed = false}) =>
                _figureNumber(v, hero.type, signed: signed),
          );
    return Semantics(
      container: true,
      label: 'Итоги периода',
      child: LayoutBuilder(
        builder: (context, box) {
          const gap = 12.0;
          final w = box.maxWidth;
          if (compact || w < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ?heroTile,
                if (heroTile != null && tiles.isNotEmpty)
                  const SizedBox(height: 10),
                ..._rows(tiles, 2, w, 10),
              ],
            );
          }
          // Как сетка макета: колонки от 190 px, главная цифра — на две.
          final cells = (heroTile == null ? 0 : 2) + tiles.length;
          final fit = math.max(2, ((w + gap) / (190 + gap)).floor());
          final cols = math.max(2, math.min(fit, cells));
          final cell = (w - (cols - 1) * gap) / cols;
          final items = <(Widget, int)>[
            if (heroTile != null) (heroTile, 2),
            for (final t in tiles) (t, 1),
          ];
          final rows = <Widget>[];
          var row = <Widget>[];
          var used = 0;
          void flush() {
            if (row.isEmpty) return;
            rows.add(
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: row,
                ),
              ),
            );
            row = <Widget>[];
            used = 0;
          }

          for (final (wgt, span) in items) {
            if (used + span > cols) flush();
            if (row.isNotEmpty) row.add(const SizedBox(width: gap));
            row.add(
              SizedBox(width: cell * span + gap * (span - 1), child: wgt),
            );
            used += span;
          }
          flush();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const SizedBox(height: gap),
                rows[i],
              ],
            ],
          );
        },
      ),
    );
  }

  List<Widget> _rows(List<Widget> tiles, int per, double w, double gap) {
    final out = <Widget>[];
    final cell = (w - (per - 1) * gap) / per;
    for (var i = 0; i < tiles.length; i += per) {
      if (i > 0) out.add(SizedBox(height: gap));
      out.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var j = i; j < math.min(i + per, tiles.length); j++) ...[
                if (j > i) SizedBox(width: gap),
                SizedBox(width: cell, child: tiles[j]),
              ],
            ],
          ),
        ),
      );
    }
    return out;
  }

  Widget _stat(ReportFigureSpec f) => StatTile(
    label: f.label,
    value: f.value,
    unit: _unitOf(f.type),
    partial: f.partial,
    signed: f.signed,
    sub: f.sub,
    scope: f.scope,
    delta: compact && f.delta != null
        ? FigureDelta(
            f.delta!.text(f.type).replaceFirst(' ${f.delta!.versus}', ''),
            direction: f.delta!.direction,
            good: f.delta!.good,
          )
        : _delta(f.delta, f.type),
    sparkline: f.sparkline,
    compact: compact,
    tooltip: f.hint,
    format: (v, {bool signed = false}) =>
        _figureNumber(v, f.type, signed: signed),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Карточка графика
// ─────────────────────────────────────────────────────────────────────────────

/// Карточка графика отчёта: варианты, «График | Таблица», легенда, сам
/// график или сообщение вместо него, пометки о неполноте.
class ReportChartView extends StatelessWidget {
  const ReportChartView({
    super.key,
    required this.chart,
    required this.prefs,
    required this.onPrefs,
    required this.onDrill,
    this.onRetry,
    this.compact = false,
  });

  final ReportChart chart;
  final ReportVisualPrefs prefs;
  final ValueChanged<ReportVisualPrefs> onPrefs;

  /// Нажатие на столбец/строку графика — расшифровка строки таблицы.
  final void Function(String rowId) onDrill;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final n = chart.variants.length;
    final vi = (prefs.variants[chart.id] ?? 0).clamp(0, n - 1);
    final v = chart.variants[vi];
    final show = !prefs.tableOnly;
    final actions = <Widget>[
      if (n > 1)
        ChartSegmented<int>(
          semanticLabel: 'Показатель',
          compact: compact,
          options: <(int, String)>[
            for (var i = 0; i < n; i++) (i, chart.variants[i].label),
          ],
          value: vi,
          onChanged: (i) => onPrefs(
            prefs.copyWith(
              variants: <String, int>{...prefs.variants, chart.id: i},
            ),
          ),
        ),
      ChartSegmented<bool>(
        semanticLabel: 'Вид',
        compact: compact,
        options: <(bool, String)>[
          (true, compact ? 'Граф.' : 'График'),
          (false, compact ? 'Табл.' : 'Таблица'),
        ],
        value: show,
        onChanged: (s) => onPrefs(prefs.copyWith(tableOnly: !s)),
      ),
    ];
    final problem = v.problem;
    Widget? body;
    if (show) {
      body = problem != null
          ? ChartStateMessage(
              kind: switch (problem.kind) {
                ReportProblemKind.empty => ChartStateKind.empty,
                ReportProblemKind.partial => ChartStateKind.partial,
                ReportProblemKind.failed => ChartStateKind.failed,
              },
              title: problem.title,
              message: problem.message,
              onRetry: problem.kind == ReportProblemKind.failed
                  ? onRetry
                  : null,
            )
          : _specView(context, p, v.spec);
    }
    final subtitle = compact && v.spec is TimeColumnsSpec
        ? _phoneSubtitle(v)
        : v.subtitle;
    return ChartCard(
      title: v.title,
      subtitle: subtitle,
      actions: actions,
      legend: problem == null ? _legend(p, v.spec) : const <ChartLegendItem>[],
      notes: <ChartNoteData>[
        for (final note in v.notes)
          ChartNoteData(
            note.text,
            kind: switch (note.kind) {
              ReportNoteKind.info => ChartNoteKind.info,
              ReportNoteKind.partial => ChartNoteKind.partial,
              ReportNoteKind.failed => ChartNoteKind.failed,
            },
          ),
      ],
      footer: compact ? null : v.footer,
      compact: compact,
      child: body,
    );
  }

  String? _phoneSubtitle(ReportChartVariant v) {
    final s = v.spec as TimeColumnsSpec;
    // На телефоне столбцы шире 26 px — больше 12 не помещается.
    return s.slots.length > 12 ? 'листайте влево — ранние дни · сом' : 'сом';
  }

  List<ChartLegendItem> _legend(ChartPalette p, ReportChartSpec spec) {
    switch (spec) {
      case TimeColumnsSpec():
        return _columnLegend(
          p,
          spec.above,
          spec.below,
          spec.slots,
          previous: spec.hasPrevious ? spec.previousLabel : null,
          running: switch (spec.unit) {
            ReportTimeUnit.day => 'День ещё идёт',
            ReportTimeUnit.week => 'Неделя ещё идёт',
            ReportTimeUnit.month => 'Месяц ещё идёт',
          },
          marker: spec.marker,
          unknownLabel: spec.unknownLabel,
        );
      case BucketColumnsSpec():
        return _columnLegend(
          p,
          spec.above,
          spec.below,
          spec.slots,
          unknownLabel: spec.unknownLabel,
        );
      case SegmentsSpec():
        // Строки под полосой сами называют части — легенда была бы повтором.
        if (spec.rows) return const <ChartLegendItem>[];
        return <ChartLegendItem>[
          for (final s in spec.segments)
            ChartLegendItem(s.label, p.tone(s.tone)),
        ];
      case RankedSpec():
        if (spec.parts.length < 2) return const <ChartLegendItem>[];
        final colors = RankedBars.defaultPartColors(p.tone(spec.tone), p);
        return <ChartLegendItem>[
          for (var i = 0; i < spec.parts.length; i++)
            ChartLegendItem(spec.parts[i].label, colors[i % colors.length]),
        ];
      case LevelRangeSpec():
        return <ChartLegendItem>[
          ChartLegendItem(spec.rangeLabel, p.income),
          if (spec.slots.any((s) => s.dot != null))
            ChartLegendItem(spec.dotLabel, p.ink, kind: ChartLegendKind.dot),
          if (spec.slots.any((s) => s.running))
            ChartLegendItem(
              'Смена ещё открыта',
              p.income,
              kind: ChartLegendKind.running,
            ),
          if (spec.slots.any((s) => s.from != null && s.to == null))
            ChartLegendItem(
              'На конец не посчитано — не ноль',
              p.unknownStripe,
              kind: ChartLegendKind.unknown,
            ),
        ];
      case LollipopSpec():
        final known = spec.points.where(
          (x) => x.state == ReportPointState.value && x.value != null,
        );
        return <ChartLegendItem>[
          if (known.any((x) => x.alert))
            ChartLegendItem(
              spec.alertLabel,
              p.badText,
              kind: ChartLegendKind.dot,
            ),
          if (spec.zeroLabel != null && known.any((x) => !x.alert))
            ChartLegendItem(
              spec.zeroLabel!,
              p.muted,
              kind: ChartLegendKind.dot,
            ),
        ];
      case WaterfallSpec():
        // Легенда «моста» — по видам шагов первой панели (у всех панелей шаги
        // одни и те же), перемещения — серой штриховкой, как на полосах.
        final seen = <String>{};
        final items = <ChartLegendItem>[];
        var move = false, unknown = false;
        for (final (_, list) in spec.panels) {
          for (final s in list) {
            if (s.value == null) unknown = true;
            if (s.kind == ReportWaterfallKind.move) {
              move = true;
              continue;
            }
            if (s.tone == null || !seen.add(s.key)) continue;
            items.add(ChartLegendItem(s.label, p.tone(s.tone!)));
          }
        }
        return <ChartLegendItem>[
          ...items,
          if (move)
            ChartLegendItem(
              'Перемещения (изъятия, внесения)',
              p.muted,
              kind: ChartLegendKind.running,
            ),
          if (unknown)
            ChartLegendItem(
              'Не посчитано — не ноль',
              p.unknownStripe,
              kind: ChartLegendKind.unknown,
            ),
        ];
      case HeatSpec():
      case StatusStripSpec():
        return const <ChartLegendItem>[];
    }
  }

  List<ChartLegendItem> _columnLegend(
    ChartPalette p,
    List<ReportSeries> above,
    List<ReportSeries> below,
    List<ColumnSlotSpec> slots, {
    String? previous,
    String running = 'Ещё идёт',
    ReportSeries? marker,
    String? unknownLabel,
  }) {
    final anyUnknown = slots.any(
      (s) => s.above.contains(null) || s.below.contains(null),
    );
    final anyRunning = slots.any((s) => s.running);
    // В легенде — только ряды, которые нарисованы хоть где-то: ряд-заглушка
    // «цена не указана» (одни «—») или корзина без долга иначе висели бы
    // пустыми квадратами рядом со штриховкой, которая их и объясняет.
    bool drawn(int i, bool isBelow) => slots.any((s) {
      final list = isBelow ? s.below : s.above;
      final v = i < list.length ? list[i] : null;
      return v != null && v > 0;
    });
    final items = <ChartLegendItem>[
      for (var i = 0; i < above.length; i++)
        if (drawn(i, false))
          ChartLegendItem(above[i].label, p.tone(above[i].tone)),
      for (var i = 0; i < below.length; i++)
        if (drawn(i, true))
          ChartLegendItem(below[i].label, p.tone(below[i].tone)),
      if (marker != null && slots.any((s) => s.marker != null))
        ChartLegendItem(
          marker.label,
          p.tone(marker.tone),
          kind: ChartLegendKind.dot,
        ),
      if (previous != null)
        ChartLegendItem(previous, p.previous, kind: ChartLegendKind.line),
      if (anyRunning && above.isNotEmpty)
        ChartLegendItem(
          running,
          p.tone(above.first.tone),
          kind: ChartLegendKind.running,
        ),
      if (anyUnknown)
        ChartLegendItem(
          unknownLabel ?? 'Не загрузилось — не ноль',
          p.unknownStripe,
          kind: ChartLegendKind.unknown,
        ),
    ];
    // Ряды с одной подписью и цветом (внесения над нулём и изъятия под ним
    // — «Изъятия и внесения») — одним пунктом.
    final seen = <String>{};
    return <ChartLegendItem>[
      for (final i in items)
        if (seen.add('${i.label}|${i.color.toARGB32()}|${i.kind.name}')) i,
    ];
  }

  Widget _specView(BuildContext context, ChartPalette p, ReportChartSpec spec) {
    switch (spec) {
      case TimeColumnsSpec():
        return _columns(
          p,
          spec.above,
          spec.below,
          spec.slots,
          spec.valueType,
          // У долей 100 % каждый столбец — «100 %»: подписывать нечего.
          spec.valueType == ReportValueType.percent
              ? ColumnLabels.none
              : ColumnLabels.selective,
          marker: spec.marker,
        );
      case BucketColumnsSpec():
        return _columns(
          p,
          spec.above,
          spec.below,
          spec.slots,
          spec.valueType,
          spec.labelAll ? ColumnLabels.all : ColumnLabels.selective,
          minSlot: 56,
        );
      case RankedSpec():
        final fmt = _fmt(spec.valueType);
        // База долей — сумма ряда ВМЕСТЕ с остатками, входящими в итог
        // («не разложено по прайсу»), то есть «Итого» таблицы. Раньше базой
        // была сумма одних строк рейтинга: при 9 000 «не разложено» из
        // 13 700 услуга на 2 500 показывалась как 53 % вместо 18 %, и доли
        // расходились с колонкой «Доля начисленного» отчёта «По услугам».
        final base = spec.sumOf(spec.seriesKey);
        return RankedBars(
          total: base.known == 0 ? null : base.value,
          items: <RankedItem>[
            for (final e in spec.items)
              RankedItem(
                label: e.label,
                value: e.value,
                note: e.note,
                color: e.tone == null ? null : p.tone(e.tone!),
                parts: spec.parts.length < 2 ? const <num?>[] : e.parts,
              ),
          ],
          color: p.tone(spec.tone),
          topN: compact ? 5 : spec.topN,
          dividers: <RankedDivider>[
            for (final (i, l) in spec.dividers) RankedDivider(i, l),
          ],
          residual: <RankedResidual>[
            for (final r in spec.residual)
              RankedResidual(
                r.label,
                r.value == null
                    ? '—'
                    : (r.negative && r.value! > 0
                          ? '−${fmt(r.value!)}'
                          : fmt(r.value!)),
                note: r.note,
              ),
          ],
          format: fmt,
          othersComparable: spec.othersComparable,
          onTap: (i) {
            final id = spec.items[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case SegmentsSpec():
        final segments = <BarSegment>[
          for (final s in spec.segments)
            BarSegment(s.label, s.value, p.tone(s.tone)),
        ];
        final bar = SegmentedBar(
          tall: spec.tall,
          format: _fmt(spec.valueType),
          segments: segments,
        );
        if (!spec.rows) return bar;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            bar,
            const SizedBox(height: 14),
            SegmentRows(
              segments: segments,
              notes: <String?>[for (final s in spec.segments) s.note],
              format: _fmt(spec.valueType),
              compact: compact,
            ),
          ],
        );
      case LevelRangeSpec():
        return LevelRangeChart(
          color: p.income,
          height: compact ? 200 : 260,
          minSlot: compact ? 26 : 22,
          data: <LevelDatum>[
            for (final s in spec.slots)
              LevelDatum(
                label: s.axisLabel,
                from: s.from,
                to: s.to,
                dot: s.dot,
                running: s.running,
              ),
          ],
          tipOf: (i) => ChartTip(spec.slots[i].title, <ChartTipLine>[
            for (final l in spec.slots[i].tip)
              ChartTipLine(l.text, strong: l.strong),
          ]),
          onTap: (i) {
            final id = spec.slots[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case LollipopSpec():
        return LollipopChart(
          height: compact ? 170 : 200,
          minSlot: compact ? 26 : 22,
          data: <LollipopDatum>[
            for (final x in spec.points)
              LollipopDatum(
                label: x.axisLabel,
                value: x.value,
                alert: x.alert,
                kind: switch (x.state) {
                  ReportPointState.value => LollipopKind.value,
                  ReportPointState.unknown => LollipopKind.unknown,
                  ReportPointState.none => LollipopKind.none,
                },
              ),
          ],
          tipOf: (i) => ChartTip(spec.points[i].title, <ChartTipLine>[
            for (final l in spec.points[i].tip)
              ChartTipLine(l.text, strong: l.strong),
          ]),
          onTap: (i) {
            final id = spec.points[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case StatusStripSpec():
        StripStatus strip(ReportStatus s) => switch (s) {
          ReportStatus.ok => StripStatus.ok,
          ReportStatus.problem => StripStatus.problem,
          ReportStatus.warning => StripStatus.warning,
          ReportStatus.attention => StripStatus.attention,
          ReportStatus.running => StripStatus.running,
          ReportStatus.unknown => StripStatus.unknown,
        };
        return StatusStrip(
          compact: compact,
          labels: <StripStatus, String>{
            for (final e in spec.labels.entries) strip(e.key): e.value,
          },
          cells: <StripCell>[
            for (final c in spec.cells)
              StripCell(
                label: c.axisLabel,
                status: strip(c.status),
                tip: ChartTip(c.title, <ChartTipLine>[
                  for (final l in c.tip) ChartTipLine(l.text, strong: l.strong),
                ]),
              ),
          ],
          onTap: (i) {
            final id = spec.cells[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case WaterfallSpec():
        final steps = <List<WaterfallStep>>[
          for (final (_, list) in spec.panels)
            <WaterfallStep>[
              for (final s in list)
                WaterfallStep(
                  s.label,
                  s.value,
                  switch (s.kind) {
                    ReportWaterfallKind.inflow => WaterfallKind.inflow,
                    ReportWaterfallKind.outflow => WaterfallKind.outflow,
                    ReportWaterfallKind.move => WaterfallKind.move,
                    ReportWaterfallKind.saldo => WaterfallKind.saldo,
                  },
                  color: s.tone == null ? null : p.tone(s.tone!),
                  note: s.note,
                ),
            ],
        ];
        num lo = 0, hi = 0;
        for (final s in steps) {
          final (a, b) = waterfallDomain(s);
          lo = math.min(lo, a);
          hi = math.max(hi, b);
        }
        // Как в макете: равные колонки от 300 px на всю ширину карточки, в
        // шапке панели — способ и его сальдо. Раньше панели были не шире
        // 420 px, и три способа на 1280 px ломались «два + один» с пустой
        // половиной карточки.
        return LayoutBuilder(
          builder: (context, box) {
            const gap = 22.0;
            final n = steps.length;
            final cols = math.max(
              1,
              math.min(n, ((box.maxWidth + gap) / (300 + gap)).floor()),
            );
            final w = (box.maxWidth - gap * (cols - 1)) / cols;
            return Wrap(
              spacing: gap,
              runSpacing: 18,
              children: [
                for (var i = 0; i < n; i++)
                  SizedBox(
                    width: w,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.only(bottom: 8),
                          margin: const EdgeInsets.only(bottom: 6),
                          decoration: BoxDecoration(
                            border: Border(bottom: BorderSide(color: p.border)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Expanded(
                                child: Text(
                                  spec.panels[i].$1,
                                  style: ChartText.body(
                                    15,
                                    color: p.ink,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (steps[i].isNotEmpty &&
                                  steps[i].last.kind == WaterfallKind.saldo)
                                Text(
                                  steps[i].last.value == null
                                      ? '—'
                                      : chartMoney(
                                          steps[i].last.value!,
                                          signed: true,
                                        ),
                                  style: ChartText.number(17, color: p.ink),
                                ),
                            ],
                          ),
                        ),
                        WaterfallRows(steps: steps[i], domain: (lo, hi)),
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      case HeatSpec():
        return HeatGrid(
          rows: spec.rows,
          columns: spec.columns,
          format: spec.valueType == ReportValueType.money
              ? chartCompact
              : chartCount,
          cells: <List<HeatCell?>>[
            for (final r in spec.cells)
              <HeatCell?>[
                for (final c in r) c == null ? null : HeatCell(c.value),
              ],
          ],
          onTap: (r, c) {
            final id = spec.cells[r][c]?.rowId;
            if (id != null) onDrill(id);
          },
        );
    }
  }

  String Function(num) _fmt(ReportValueType t) =>
      t == ReportValueType.money ? (num v) => chartMoney(v) : chartCount;

  Widget _columns(
    ChartPalette p,
    List<ReportSeries> above,
    List<ReportSeries> below,
    List<ColumnSlotSpec> slots,
    ReportValueType type,
    ColumnLabels labels, {
    double? minSlot,
    ReportSeries? marker,
  }) {
    final money = type == ReportValueType.money;
    // Доли 100 % — со знаком процента на оси и в подписях.
    String count(num v) =>
        type == ReportValueType.percent ? '${chartCount(v)} %' : chartCount(v);
    return ColumnChart(
      markerColor: marker == null ? null : p.tone(marker.tone),
      series: <ColumnSeries>[
        for (final s in above) ColumnSeries(s.label, p.tone(s.tone)),
      ],
      below: <ColumnSeries>[
        for (final s in below) ColumnSeries(s.label, p.tone(s.tone)),
      ],
      columns: <ColumnDatum>[
        for (final s in slots)
          ColumnDatum(
            label: s.axisLabel,
            above: s.above,
            below: s.below,
            previous: s.previous,
            running: s.running,
            marker: marker == null ? null : s.marker,
          ),
      ],
      height: compact ? 196 : 290,
      minSlot: minSlot ?? (compact ? 26 : 22),
      labels: labels,
      axisFormat: money ? chartCompact : count,
      valueFormat: money ? chartCompact : count,
      tipOf: (i) => ChartTip(slots[i].title, <ChartTipLine>[
        for (final l in slots[i].tip) ChartTipLine(l.text, strong: l.strong),
      ]),
      onTap: (i) {
        final id = slots[i].rowId;
        if (id != null) onDrill(id);
      },
    );
  }
}
