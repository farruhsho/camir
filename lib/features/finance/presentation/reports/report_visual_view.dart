import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../reports/report_definitions.dart' show kLowerBoundHint;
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

/// Число плитки. [whole] — деньги целым сомом (средний чек): округляется
/// только подпись, значение модели остаётся точным.
String _figureNumber(
  num v,
  ReportValueType type, {
  bool signed = false,
  bool whole = false,
}) => switch (type) {
  ReportValueType.money => chartMoney(whole ? v.round() : v, signed: signed),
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

/// Цифра ряда плиток: показатель модели или цифра [ReportData.summary].
class _Fig {
  const _Fig({
    required this.label,
    required this.value,
    required this.type,
    this.partial = false,
    this.signed = false,
    this.sub,
    this.scope,
    this.delta,
    this.sparkline,
    this.hint,
    this.muted = false,
    this.whole = false,
    this.atMost = false,
  });

  final String label;
  final num? value;
  final ReportValueType type;
  final bool partial;

  /// Верхняя граница — «не более» у числа ([ReportFigureSpec.atMost],
  /// [ReportFigure.atMost]).
  final bool atMost;
  final bool signed;
  final String? sub;
  final String? scope;
  final ReportDelta? delta;
  final List<num?>? sparkline;
  final String? hint;

  /// Цифра вне итогов ([ReportFigureSpec.muted]) — чипом, не плиткой.
  final bool muted;
  final bool whole;

  /// Можно ли показать чипом без потерь: у чипа нет места под изменение к
  /// прошлому периоду, спарклайн и пояснение. Раньше хвост ряда шёл чипом
  /// всегда, и «Средний чек» терял и изменение, и оговорку «по неполным
  /// данным — может измениться в любую сторону» (она уходила в подсказку,
  /// которой на телефоне не видно).
  ///
  /// Пояснение чип показывает сам — рядом с охватом ([ReportFiguresView]).
  bool get chipSafe => muted || (delta == null && sparkline == null);
}

/// Пояснение цифры сводки без «не менее: данные прочитаны не все» — когда
/// это уже сказано у самого числа ([ReportFigure.partial]).
String? _withoutLowerBound(String? hint) {
  if (hint == null) return null;
  final rest = <String>[
    for (final p in hint.split(' · '))
      if (p.trim() != kLowerBoundHint) p,
  ];
  return rest.isEmpty ? null : rest.join(' · ');
}

/// Наибольшее число клеток в ряду плиток (главная цифра — две клетки).
const int _kMaxFigureCells = 6;

/// Главная цифра и плитки показателей. Цифры [ReportData.summary], которых
/// нет среди плиток модели (показатели всей клиники: «Уникальных
/// пациентов»), — тоже, с пометкой «вся клиника».
///
/// Ряд — не больше [_kMaxFigureCells] клеток; плитки ряда — одной высоты
/// (по самой высокой), главная цифра — своей. Цифры, оставшиеся «хвостом»
/// неполного последнего ряда (меньше половины ряда), — чипами под рядом
/// ([FigureChip]).
///
/// Раньше плитки тянулись до высоты главной цифры (пустые белые поля под
/// числом), а «Уникальных пациентов» на 1280–1440 px уходили одинокой
/// плиткой во второй ряд.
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
    final all = <_Fig>[
      for (final f in visual.stats)
        _Fig(
          label: f.label,
          value: f.value,
          type: f.type,
          partial: f.partial,
          signed: f.signed,
          sub: f.sub,
          scope: f.scope,
          delta: f.delta,
          sparkline: f.sparkline,
          hint: f.hint,
          muted: f.muted,
          whole: f.whole,
          atMost: f.atMost,
        ),
      for (final f in summary)
        if (!visual.usedSummary.contains(f.label))
          _Fig(
            label: f.label,
            value: f.value,
            type: f.type,
            signed: f.signed,
            // Счёт по неполным данным — «не менее» у самого числа. Раньше
            // оговорка была только в подсказке (`hint`), и в чипе хвоста
            // ряда «Уникальных пациентов 6» выглядело точным. Та же
            // оговорка в пояснении была бы повтором — она уходит из него.
            partial: f.partial,
            atMost: f.atMost,
            sub: f.partial ? _withoutLowerBound(f.hint) : f.hint,
            hint: f.hint,
            scope: 'вся клиника',
          ),
    ];
    // Цифры вне итогов («Сторнировано», «Погашено») — приглушёнными чипами
    // под плитками, а не плиткой наравне с итогами (бриф: «Сторнировано: X
    // сом — не в итогах»). Раньше они стояли обычной плиткой, и «999 сом»
    // рядом с «Расходы за период» читались как ещё одна статья.
    final figs = <_Fig>[
      for (final f in all)
        if (!f.muted) f,
    ];
    final muted = <_Fig>[
      for (final f in all)
        if (f.muted) f,
    ];
    // Телефон: строка периода над отчётом уезжает за край, и главная цифра
    // без периода читалась бы как «за всё время» (макет: «Чистые
    // поступления · 30 дней»). На широком экране период написан в строке
    // фильтра — подпись прежняя.
    final heroLabel = hero == null
        ? ''
        : (compact && hero.period != null
              ? '${hero.label} · ${hero.period}'
              : hero.label);
    final heroTile = hero == null
        ? null
        : HeroFigureTile(
            label: heroLabel,
            value: hero.value,
            unit: _unitOf(hero.type),
            partial: hero.partial,
            atMost: hero.atMost,
            signed: hero.signed,
            caption: hero.sub,
            delta: _delta(hero.delta, hero.type, long: !compact),
            sparkline: hero.sparkline,
            compact: compact,
            format: (v, {bool signed = false}) =>
                _figureNumber(v, hero.type, signed: signed, whole: hero.whole),
          );
    return Semantics(
      container: true,
      label: 'Итоги периода',
      child: LayoutBuilder(
        builder: (context, box) {
          const gap = 12.0;
          final w = box.maxWidth;
          if (compact || w < 560) {
            // Телефон: по две плитки в ряд; нечётная — чипом, а не половиной
            // пустого ряда. Чипом — только цифра, которой нечего терять
            // ([_Fig.chipSafe]): последняя такая, а не просто последняя.
            _Fig? odd;
            if (figs.length.isOdd && figs.length > 1) {
              odd = figs.lastWhere((f) => f.chipSafe, orElse: () => figs.last);
              if (!odd.chipSafe) odd = null;
            }
            final tiles = <_Fig>[
              for (final f in figs)
                if (!identical(f, odd)) f,
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ?heroTile,
                if (heroTile != null && figs.isNotEmpty)
                  const SizedBox(height: 10),
                ..._rows([for (final f in tiles) _tile(f)], 2, w, 10),
                if (odd != null || muted.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ?_chipOrNull(odd),
                      for (final f in muted) _chip(f),
                    ],
                  ),
                ],
              ],
            );
          }
          // Как сетка макета: колонки от 190 px, главная цифра — на две; не
          // больше шести клеток в ряду.
          final heroSpan = heroTile == null ? 0 : 2;
          final cells = heroSpan + figs.length;
          final fit = math.max(2, ((w + gap) / (190 + gap)).floor());
          final cols = math.max(
            2,
            math.min(math.min(fit, _kMaxFigureCells), cells),
          );
          final cell = (w - (cols - 1) * gap) / cols;
          // Раскладка по рядам: (цифры ряда, занято клеток).
          final rows = <List<_Fig>>[];
          var used = heroSpan;
          var row = <_Fig>[];
          for (final f in figs) {
            if (used + 1 > cols) {
              rows.add(row);
              row = <_Fig>[];
              used = 0;
            }
            row.add(f);
            used++;
          }
          rows.add(row);
          // Хвост: неполный последний ряд меньше половины — чипами, если
          // его цифрам нечего терять ([_Fig.chipSafe]); иначе остаётся рядом
          // плиток.
          var chips = <_Fig>[];
          if (rows.length > 1 &&
              rows.last.length * 2 < cols &&
              rows.last.every((f) => f.chipSafe)) {
            chips = rows.removeLast();
          }
          chips = <_Fig>[...chips, ...muted];
          Widget sized(Widget child, int span) =>
              SizedBox(width: cell * span + gap * (span - 1), child: child);
          final lines = <Widget>[];
          for (var i = 0; i < rows.length; i++) {
            // Плитки ряда — одной высоты, как в сетке макета (CSS grid
            // тянет клетки ряда до самой высокой). Раньше каждая была своей
            // высоты, и низы плиток одного ряда шли лесенкой. Главная цифра
            // — своей высоты (она выше по замыслу).
            final tiles = <Widget>[for (final f in rows[i]) sized(_tile(f), 1)];
            lines.add(
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (i == 0 && heroTile != null) ...[
                    sized(heroTile, 2),
                    if (tiles.isNotEmpty) const SizedBox(width: gap),
                  ],
                  if (tiles.isNotEmpty)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var j = 0; j < tiles.length; j++) ...[
                            if (j > 0) const SizedBox(width: gap),
                            tiles[j],
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < lines.length; i++) ...[
                if (i > 0) const SizedBox(height: gap),
                lines[i],
              ],
              if (chips.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final f in chips) _chip(f)],
                ),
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

  Widget _tile(_Fig f) => StatTile(
    label: f.label,
    value: f.value,
    unit: _unitOf(f.type),
    partial: f.partial,
    atMost: f.atMost,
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
        _figureNumber(v, f.type, signed: signed, whole: f.whole),
  );

  Widget? _chipOrNull(_Fig? f) => f == null ? null : _chip(f);

  /// Чип: хвост ряда плиток или цифра вне итогов. Пояснение ([_Fig.sub])
  /// видно в самом чипе рядом с охватом — никогда не только в подсказке:
  /// подсказки на телефоне не видно, а в пояснении живут оговорки («не в
  /// итогах», «не менее: данные прочитаны не все»).
  Widget _chip(_Fig f) => FigureChip(
    label: f.label,
    value: f.value,
    unit: _unitOf(f.type),
    partial: f.partial,
    atMost: f.atMost,
    signed: f.signed,
    scope: f.muted
        ? (f.sub ?? f.scope)
        : (<String>[?f.scope, ?f.sub].join(' · ').isEmpty
              ? null
              : <String>[?f.scope, ?f.sub].join(' · ')),
    tooltip: f.hint,
    format: (v, {bool signed = false}) =>
        _figureNumber(v, f.type, signed: signed, whole: f.whole),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Графики отчёта: раскладка
// ─────────────────────────────────────────────────────────────────────────────

/// С какой ширины два графика отчёта встают рядом.
const double kReportChartPairWidth = 900;

/// Можно ли поставить график в пару: не по времени и не «широкий» (мосты,
/// тепловая карта, ленты смен тянутся на всю ширину). У всех вариантов.
bool _pairable(ReportChart ch) => ch.variants.every(
  (v) => switch (v.spec) {
    BucketColumnsSpec() || RankedSpec() || SegmentsSpec() => true,
    _ => false,
  },
);

/// Графики отчёта друг под другом; два соседних графика НЕ по времени
/// (корзины, рейтинг, полоса частей) на ширине от [kReportChartPairWidth] —
/// рядом, в две равные колонки (сетка макета `minmax(420px, 1fr)`).
///
/// Раньше «Возраст долга» (четыре столбца) растягивался на всю ширину
/// карточки — ~1250 px, почти пустых, — а «Крупнейшие должники» уходили
/// под него.
class ReportChartsArea extends StatelessWidget {
  const ReportChartsArea({
    super.key,
    required this.charts,
    required this.prefs,
    required this.onPrefs,
    required this.onDrill,
    this.onRetry,
    this.compact = false,
  });

  final List<ReportChart> charts;
  final ReportVisualPrefs prefs;
  final ValueChanged<ReportVisualPrefs> onPrefs;
  final void Function(String rowId) onDrill;
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final gap = compact ? 12.0 : 18.0;
    Widget view(ReportChart ch) => ReportChartView(
      chart: ch,
      prefs: prefs,
      onPrefs: onPrefs,
      onDrill: onDrill,
      onRetry: onRetry,
      compact: compact,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final pairs = !compact && box.maxWidth >= kReportChartPairWidth;
        final out = <Widget>[];
        for (var i = 0; i < charts.length; i++) {
          if (out.isNotEmpty) out.add(SizedBox(height: gap));
          final ch = charts[i];
          if (pairs &&
              i + 1 < charts.length &&
              _pairable(ch) &&
              _pairable(charts[i + 1])) {
            // Без IntrinsicHeight: графики меряют себя LayoutBuilder'ом, а
            // он не отдаёт собственную высоту заранее. Карточки — своей
            // высоты, прижаты кверху.
            out.add(
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: view(ch)),
                  const SizedBox(width: 16),
                  Expanded(child: view(charts[i + 1])),
                ],
              ),
            );
            i++;
            continue;
          }
          out.add(view(ch));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: out,
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Карточка графика
// ─────────────────────────────────────────────────────────────────────────────

/// Ширина слота графика по сменам и по времени — как её передаёт
/// [ReportChartView] в график (телефон шире: палец).
double _slotWidth(bool compact) => compact ? 26 : 22;

/// Прокручивается ли вбок график из [slots] слотов в карточке шириной
/// [width]: та же арифметика, что у самих графиков (поля [ChartCard] 14/22
/// px с каждой стороны, слот не уже [_slotWidth]). [axisWidth] — полоса
/// подписей оси, как её меряет сам график ([reportAxisWidth]); `null` —
/// прежние 34/48 px.
///
/// Раньше ось всегда считалась 34/48 px, а графики меряют её по самой
/// широкой подписи деления («−100 тыс» — шире): у границы график
/// листался, а подписи «листайте влево» не было.
bool reportChartScrolls(
  int slots,
  double width, {
  required bool compact,
  double? axisWidth,
}) {
  if (!width.isFinite) return false;
  final inner = width - (compact ? 28 : 44);
  final axis = axisWidth ?? (inner < 520 ? 34.0 : 48.0);
  return slots * _slotWidth(compact) > inner - axis;
}

/// Ширина полосы подписей оси графика [spec] в карточке шириной [width] —
/// той же меркой, что у самого графика ([ColumnChart.gutterFor],
/// [axisGutterFor]). `null` — у графика нет оси слотов.
double? reportAxisWidth(
  ReportChartSpec spec,
  double width, {
  required bool compact,
  required TextStyle base,
  required TextScaler scaler,
}) {
  if (!width.isFinite) return null;
  final inner = width - (compact ? 28 : 44);
  final narrow = inner < 520;
  final tick = base.merge(
    ChartText.body(
      narrow ? 10 : 11,
      color: const Color(0xFF000000),
      tabular: true,
    ),
  );
  switch (spec) {
    case TimeColumnsSpec():
      final money = spec.valueType == ReportValueType.money;
      String count(num v) => spec.valueType == ReportValueType.percent
          ? '${chartCount(v)} %'
          : chartCount(v);
      return ColumnChart.gutterFor(
        columns: <ColumnDatum>[
          for (final s in spec.slots)
            ColumnDatum(
              label: s.axisLabel,
              above: s.above,
              below: s.below,
              previous: s.previous,
              marker: spec.marker == null ? null : s.marker,
            ),
        ],
        narrow: narrow,
        base: base,
        scaler: scaler,
        axisFormat: money ? chartAxisCompact : count,
      );
    case LevelRangeSpec():
      return axisGutterFor(
        ticks: LevelRangeChart.scaleOf(<LevelDatum>[
          for (final s in spec.slots)
            LevelDatum(label: s.axisLabel, from: s.from, to: s.to, dot: s.dot),
        ]).ticks,
        style: tick,
        scaler: scaler,
      );
    case LollipopSpec():
      return axisGutterFor(
        ticks: LollipopChart.scaleOf(<LollipopDatum>[
          for (final x in spec.points)
            LollipopDatum(label: x.axisLabel, value: x.value),
        ]).ticks,
        style: tick,
        scaler: scaler,
      );
    default:
      return null;
  }
}

/// Подпись карточки графика: своя подпись варианта (единица в ней уже есть:
/// «сом · …», «записей · …»), а без неё — единица по типу значения. Если
/// график прокручивается — спереди «листайте влево — ранние дни / недели /
/// месяцы / смены».
///
/// Раньше на телефоне подпись столбцов ЗАМЕНЯЛАСЬ строкой «… · сом» — и у
/// счёта записей журнала («Записи по дням») единицей стояли сомы, а
/// пояснение «части столбца — модули» пропадало. Леденцы и уровни смен
/// подсказки не имели вовсе, хотя тоже открываются на последних сменах.
String? reportChartSubtitle(
  ReportChartVariant v, {
  required double width,
  bool compact = false,
  TextStyle base = const TextStyle(),
  TextScaler scaler = TextScaler.noScaling,
}) {
  final spec = v.spec;
  final (int slots, String early, ReportValueType type) = switch (spec) {
    TimeColumnsSpec() => (
      spec.slots.length,
      switch (spec.unit) {
        ReportTimeUnit.day => 'ранние дни',
        ReportTimeUnit.week => 'ранние недели',
        ReportTimeUnit.month => 'ранние месяцы',
      },
      spec.valueType,
    ),
    LevelRangeSpec() => (
      spec.slots.length,
      'ранние смены',
      ReportValueType.money,
    ),
    LollipopSpec() => (
      spec.points.length,
      'ранние смены',
      ReportValueType.money,
    ),
    // Лента смен переносится по строкам, а не прокручивается.
    _ => (0, '', ReportValueType.money),
  };
  if (slots == 0) return v.subtitle;
  final unit = switch (type) {
    ReportValueType.money => 'сом',
    ReportValueType.percent => '%',
    _ => '',
  };
  final sub = v.subtitle ?? (unit.isEmpty ? null : unit);
  final axis = reportAxisWidth(
    spec,
    width,
    compact: compact,
    base: base,
    scaler: scaler,
  );
  if (!reportChartScrolls(slots, width, compact: compact, axisWidth: axis)) {
    return sub;
  }
  final hint = 'листайте влево — $early';
  return sub == null ? hint : '$hint · $sub';
}

/// Легенда «моста»: только виды шагов, которые нарисованы.
///
/// * шаг со своим тоном (пришло, возвраты, расходы, корректировки, сальдо)
///   — своим пунктом с подписью шага; перемещение со своим тоном —
///   штриховкой этого тона, как на полосе;
/// * перемещения без тона (серая штриховка) — одним пунктом, подпись — из
///   шагов, которые есть: «Перемещения (изъятия)»;
/// * неизвестный шаг — «Не посчитано — не ноль».
///
/// Раньше пункт перемещений был зашит строкой «Перемещения (изъятия,
/// внесения)»: при одних изъятиях легенда обещала внесения, а
/// корректировки, нарисованные той же штриховкой, в подписи не значились.
List<ChartLegendItem> waterfallLegend(WaterfallSpec spec, ChartPalette p) {
  // Только шаги, у которых полоса НАРИСОВАНА хоть в одной панели: после
  // неизвестного шага полос нет (где они начинались бы — неизвестно), и
  // квадрат «Расходники, процент врачам» при «—» у расходников обещал бы
  // метку, которой на графике нет.
  //
  // Шаг 0 тоже не нарисован: полоса строки рисует ноль пустой дорожкой
  // (`_StepPainter`, «ноль — это ноль», 0370dce). Раньше он считался
  // нарисованным: в отчёте 15 «Процент врачам» «не менее 0» (врач не
  // указан) давал легенде терракотовую штриховку «Не менее», которой на
  // графике нет, а квадрат «Расходники, процент врачам» называл шаг без
  // полосы; в мостах денег так же оставался квадрат «Расходы» при 0.
  final drawn = <String>{};
  for (final (_, list) in spec.panels) {
    var broken = false;
    for (final s in list) {
      if (s.value == null) broken = true;
      if (!broken && s.value != 0) drawn.add(s.key);
    }
  }
  final seen = <String>{};
  final items = <ChartLegendItem>[];
  final moves = <String>[];
  var moveAt = -1;
  var unknown = false;
  for (final (_, list) in spec.panels) {
    for (final s in list) {
      if (s.value == null) unknown = true;
      if (!drawn.contains(s.key)) continue;
      if (!seen.add(s.key)) continue;
      final tone = s.tone;
      final move = s.kind == ReportWaterfallKind.move;
      if (tone == null) {
        if (move) {
          if (moveAt < 0) moveAt = items.length;
          moves.add(s.label.toLowerCase());
        } else {
          // Шаг без своего тона рисуется цветом вида — им же в легенде.
          items.add(
            ChartLegendItem(s.label, switch (s.kind) {
              ReportWaterfallKind.outflow => p.expense,
              ReportWaterfallKind.saldo => p.saldo,
              _ => p.income,
            }),
          );
        }
        continue;
      }
      items.add(
        ChartLegendItem(
          s.label,
          p.tone(tone),
          kind: move ? ChartLegendKind.running : ChartLegendKind.swatch,
        ),
      );
    }
  }
  if (moves.isNotEmpty) {
    // Штриховка «перемещение» — та же, что у шага моста и у ряда-перемещения
    // на графике «По дням». Раньше пункт рисовался штриховкой «ещё идёт»
    // (другой фон), и легенда не совпадала с тем, что нарисовано.
    items.insert(
      moveAt,
      ChartLegendItem(
        'Перемещения (${moves.join(', ')})',
        p.muted,
        kind: ChartLegendKind.move,
      ),
    );
  }
  // Шаги одного цвета и вида — одним пунктом («Расходники, процент
  // врачам»): два одинаковых квадрата с разными подписями заставляли бы
  // искать разницу, которой на графике нет.
  final merged = <ChartLegendItem>[];
  for (final i in items) {
    final at = merged.indexWhere((m) => m.color == i.color && m.kind == i.kind);
    if (at < 0) {
      merged.add(i);
    } else {
      final m = merged[at];
      merged[at] = ChartLegendItem(
        '${m.label}, ${i.label.toLowerCase()}',
        m.color,
        kind: m.kind,
      );
    }
  }
  // Граница — штриховкой цвета шага: свой пункт на вид границы и цвет
  // («не менее» у затрат — терракотой, «не более» у вклада — цветом вклада),
  // чтобы штриховка в легенде совпадала с нарисованной.
  final bounds = <ChartLegendItem>[];
  final boundSeen = <String>{};
  for (final (_, list) in spec.panels) {
    for (final s in list) {
      final b = s.bound;
      if (b == null || s.value == null || !drawn.contains(s.key)) continue;
      final color = s.tone == null
          ? switch (s.kind) {
              ReportWaterfallKind.outflow => p.expense,
              ReportWaterfallKind.saldo => p.saldo,
              _ => p.income,
            }
          : p.tone(s.tone!);
      if (!boundSeen.add('${b.name}|${color.toARGB32()}')) continue;
      bounds.add(
        ChartLegendItem(
          b == ReportBoundKind.atLeast
              ? '«Не менее» — может оказаться больше'
              : '«Не более» — может оказаться меньше',
          color,
          kind: ChartLegendKind.bound,
        ),
      );
    }
  }
  return <ChartLegendItem>[
    ...merged,
    ...bounds,
    if (unknown)
      ChartLegendItem(
        'Не посчитано — не ноль',
        p.unknownStripe,
        kind: ChartLegendKind.unknown,
      ),
  ];
}

ChartBound? _chartBound(ReportBoundKind? b) => switch (b) {
  ReportBoundKind.atLeast => ChartBound.atLeast,
  ReportBoundKind.atMost => ChartBound.atMost,
  null => null,
};

/// Строки рейтинга со знаком ([SignedRankSpec]) — расходящимися полосами:
/// плюс вправо (ряд), «Прочие» — серым, минус влево (цвет убытка).
List<DivergingRow> signedRankRows(SignedRankSpec spec) => <DivergingRow>[
  for (final e in spec.items)
    DivergingRow(
      label: e.label,
      right: e.value >= 0
          ? <num?>[
              e.others == null ? e.value : 0,
              e.others == null ? 0 : e.value,
            ]
          : const <num?>[],
      left: e.value < 0
          ? <num?>[
              e.others == null ? -e.value : 0,
              e.others == null ? 0 : -e.value,
            ]
          : const <num?>[],
      bound: _chartBound(e.bound),
      note: e.note,
      // Ноль — словом «0»: строка без полосы и без числа читалась бы как
      // «нет данных».
      rightLabel: e.value == 0
          ? '${e.bound == null ? '' : '${chartBoundWord(_chartBound(e.bound)!)} '}0'
          : null,
    ),
];

/// Ряды рейтинга со знаком: вправо — ряд и «Прочие», влево — убыток и
/// «Прочие убыточные».
(List<DivergingSeries>, List<DivergingSeries>) signedRankSeries(
  SignedRankSpec spec,
  ChartPalette p,
) => (
  <DivergingSeries>[
    DivergingSeries(spec.seriesLabel, p.tone(spec.tone)),
    DivergingSeries('Прочие', p.other),
  ],
  <DivergingSeries>[
    DivergingSeries(spec.lossLabel, p.tone(spec.lossTone)),
    DivergingSeries('Прочие убыточные', p.other),
  ],
);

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
          // Телефон: варианты не сжимаются в «Кто оформ…» — листаются.
          scroll: compact,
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
    // Ширина нужна только подписи: прокручивается ли график (тогда —
    // подсказка «листайте влево»).
    return LayoutBuilder(
      builder: (context, box) => ChartCard(
        title: v.title,
        subtitle: show && problem == null
            ? reportChartSubtitle(
                v,
                width: box.maxWidth,
                compact: compact,
                base: DefaultTextStyle.of(context).style,
                scaler: MediaQuery.textScalerOf(context),
              )
            : v.subtitle,
        actions: actions,
        legend: problem == null
            ? _legend(p, v.spec)
            : const <ChartLegendItem>[],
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
      ),
    );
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
            s.move
                ? ChartLegendItem(s.label, p.muted, kind: ChartLegendKind.move)
                : ChartLegendItem(s.label, p.tone(s.tone)),
        ];
      case RankedSpec():
        // Отметка прошлого периода — вертикальной чертой, как на полосах;
        // рядом — квадрат самого ряда («Начислено»): две метки разного
        // вида, и легенда называет обе.
        final previous = <ChartLegendItem>[
          if (spec.hasPrevious) ...<ChartLegendItem>[
            if (spec.parts.length < 2)
              ChartLegendItem(spec.seriesLabel, p.tone(spec.tone)),
            ChartLegendItem(
              spec.previousLabel!,
              p.previous,
              kind: ChartLegendKind.tick,
            ),
          ],
        ];
        if (spec.parts.length < 2) return previous;
        final colors = RankedBars.defaultPartColors(p.tone(spec.tone), p);
        return <ChartLegendItem>[
          for (var i = 0; i < spec.parts.length; i++)
            ChartLegendItem(spec.parts[i].label, colors[i % colors.length]),
          ...previous,
        ];
      case LevelRangeSpec():
        return <ChartLegendItem>[
          // Отрезок — уровень «от начала к концу смены», а не столбец суммы:
          // в легенде он полосой-диапазоном, как на графике. Раньше пункт был
          // квадратом ряда, и правило «квадрат — от двух рядов» его прятало:
          // точка «пересчитано» была подписана, а сам отрезок — нет.
          ChartLegendItem(
            spec.rangeLabel,
            p.income,
            kind: ChartLegendKind.rangeBar,
          ),
          // «Пересчитано» — одинокая точка без линии: в легенде точка.
          if (spec.slots.any((s) => s.dot != null))
            ChartLegendItem(spec.dotLabel, p.ink, kind: ChartLegendKind.point),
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
          // Пустое кольцо — смена закрыта без пересчёта: расхождение
          // неизвестно, это не ноль. Раньше кольцо рисовалось, а в легенде
          // его не было — оно читалось как «сошлось» без заливки.
          if (spec.unknownLabel != null &&
              spec.points.any(
                (x) =>
                    x.state == ReportPointState.unknown ||
                    (x.state == ReportPointState.value && x.value == null),
              ))
            ChartLegendItem(
              spec.unknownLabel!,
              p.muted,
              kind: ChartLegendKind.ring,
            ),
        ];
      case WaterfallSpec():
        return waterfallLegend(spec, p);
      case SignedRankSpec():
        final (right, left) = signedRankSeries(spec, p);
        final items = DivergingBars.legendItems(
          rows: signedRankRows(spec),
          right: right,
          left: left,
          boundLabel: spec.boundLabel,
          palette: p,
        );
        // «Прочие» и «Прочие убыточные» — один серый пункт.
        final seen = <String>{};
        return <ChartLegendItem>[
          for (final i in items)
            if (!i.label.startsWith('Прочие') || seen.add('other'))
              i.label.startsWith('Прочие')
                  ? ChartLegendItem('Прочие', i.color, kind: i.kind)
                  : i,
        ];
      case DivergingSpec():
        final (rows, right, left, marker) = _diverging(p, spec);
        return DivergingBars.legendItems(
          rows: rows,
          right: right,
          left: left,
          marker: marker,
          palette: p,
        );
      case SmallMultiplesSpec():
        return SmallMultiples.legendItems(
          panels: _panels(spec),
          color: p.tone(spec.tone),
          running: _runningSlots(spec),
          runningLabel: 'День ещё идёт',
          palette: p,
        );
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
    // «Ещё идёт» — только если в идущем столбце что-то нарисовано, и цветом
    // того ряда, что там нарисован. Раньше пункт шёл всегда цветом первого
    // ряда: при сегодняшнем нуле он висел без штриховки на графике, а при
    // штриховке другого ряда (кассир Токтосунова) был не того цвета.
    final runningTones = <ChartTone>{
      for (final s in slots)
        if (s.running)
          for (var i = 0; i < s.above.length && i < above.length; i++)
            if ((s.above[i] ?? 0) > 0 && !above[i].move) above[i].tone,
    };
    final anyRunning = runningTones.isNotEmpty;
    // В легенде — только ряды, которые нарисованы хоть где-то: ряд-заглушка
    // «цена не указана» (одни «—») или корзина без долга иначе висели бы
    // пустыми квадратами рядом со штриховкой, которая их и объясняет.
    bool drawn(int i, bool isBelow) => slots.any((s) {
      final list = isBelow ? s.below : s.above;
      final v = i < list.length ? list[i] : null;
      return v != null && v > 0;
    });
    // Ряд-перемещение (изъятия, внесения) — штриховкой «моста», как на
    // самих столбцах; раньше — квадратом серого «Прочие».
    ChartLegendItem item(ReportSeries s) => s.move
        ? ChartLegendItem(s.label, p.muted, kind: ChartLegendKind.move)
        : ChartLegendItem(s.label, p.tone(s.tone));
    final items = <ChartLegendItem>[
      for (var i = 0; i < above.length; i++)
        if (drawn(i, false)) item(above[i]),
      for (var i = 0; i < below.length; i++)
        if (drawn(i, true)) item(below[i]),
      if (marker != null && slots.any((s) => s.marker != null))
        ChartLegendItem(
          marker.label,
          p.tone(marker.tone),
          kind: ChartLegendKind.dot,
        ),
      if (previous != null)
        ChartLegendItem(previous, p.previous, kind: ChartLegendKind.line),
      if (anyRunning)
        ChartLegendItem(
          running,
          runningTones.length == 1 ? p.tone(runningTones.single) : p.income,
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
                previous: spec.previousLabel == null ? null : e.previous,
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
          // Раздел ряда прочитан не весь — доли от неполной базы не
          // печатаются (таблица в колонке «Доля» тоже пишет «—»).
          sharesHidden: spec.sharesPartial,
          // Перемещения (изъятия, внесения) — штриховкой «моста».
          hatched: spec.move,
          onTap: (i) {
            final id = spec.items[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case SegmentsSpec():
        final segments = <BarSegment>[
          for (final s in spec.segments)
            BarSegment(s.label, s.value, p.tone(s.tone), move: s.move),
        ];
        // Целое — нижняя граница: доли не печатают ни полоса, ни строки, а
        // под ними сказано почему — как у рейтинга. Раньше полоса отчёта 6
        // печатала «27 % · 2 700», а таблица под ней в «Доле» — «—».
        final hidden = spec.sharesPartial;
        final bar = SegmentedBar(
          tall: spec.tall,
          format: _fmt(spec.valueType),
          segments: segments,
          sharesHidden: hidden,
        );
        final note = hidden && !segments.any((s) => s.value == null)
            ? Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  RankedBars.partialSharesNote,
                  style: ChartText.body(11.5, color: p.sub, height: 1.35),
                ),
              )
            : null;
        if (!spec.rows) {
          if (note == null) return bar;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [bar, note],
          );
        }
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
              sharesHidden: hidden,
            ),
            ?note,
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
                    // Корректировка — со знаком и своим тоном (cat4), не
                    // перемещение. Раньше шла видом inflow: шаг верный, но
                    // «+1 000» подписывалось «1 000», а таблица — «+1 000».
                    ReportWaterfallKind.correction => WaterfallKind.signed,
                    ReportWaterfallKind.saldo => WaterfallKind.saldo,
                  },
                  color: s.tone == null ? null : p.tone(s.tone!),
                  note: s.note,
                  bound: _chartBound(s.bound),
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
                                // Граница — со словом и здесь: «не более
                                // 2 300», а не «+2 300» (раньше шапка
                                // печатала итог всегда точным).
                                Text(
                                  waterfallValueText(
                                    steps[i].last,
                                    (v) => chartMoney(v),
                                  ),
                                  style: ChartText.number(17, color: p.ink),
                                ),
                            ],
                          ),
                        ),
                        WaterfallRows(
                          steps: steps[i],
                          domain: (lo, hi),
                          showAfterUnknown: spec.showAfterUnknown,
                          stackBound: compact,
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      case SignedRankSpec():
        final (right, left) = signedRankSeries(spec, p);
        final money = spec.valueType == ReportValueType.money;
        String pct(num v) => '${chartCount(v)} %';
        // Под осью — поимённо первые [kSignedRankAsideShown] строк,
        // остальные — «и ещё N — в таблице»: длинный список «нет норм»
        // вытеснил бы сам рейтинг с экрана телефона.
        const shown = kSignedRankAsideShown;
        final aside = spec.aside;
        return DivergingBars(
          rows: signedRankRows(spec),
          right: right,
          left: left,
          format: money ? (num v) => chartMoney(v) : pct,
          axisFormat: money ? chartCompact : pct,
          labelWidth: 200,
          boundLabel: spec.boundLabel,
          showLegend: false,
          residual: <RankedResidual>[
            for (final a in aside.take(shown))
              RankedResidual(a.label, a.valueText, note: a.note),
            if (aside.length > shown)
              RankedResidual('И ещё ${aside.length - shown}', 'в таблице'),
          ],
          tipOf: (i) {
            final e = spec.items[i];
            if (e.tip.isEmpty) return null;
            return ChartTip(e.label, <ChartTipLine>[
              for (final l in e.tip) ChartTipLine(l.text, strong: l.strong),
            ]);
          },
          onTap: (i) {
            final id = spec.items[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case DivergingSpec():
        final (rows, right, left, marker) = _diverging(p, spec);
        final money = spec.valueType == ReportValueType.money;
        return DivergingBars(
          rows: rows,
          right: right,
          left: left,
          marker: marker,
          format: _fmt(spec.valueType),
          axisFormat: money ? chartAxisCompact : chartCount,
          // Легенда — у карточки (иначе их две).
          showLegend: false,
          onTap: (i) {
            final id = spec.rows[i].rowId;
            if (id != null) onDrill(id);
          },
        );
      case SmallMultiplesSpec():
        final money = spec.valueType == ReportValueType.money;
        return SmallMultiples(
          panels: _panels(spec),
          slotLabels: <String>[for (final s in spec.slots) s.axisLabel],
          color: p.tone(spec.tone),
          running: _runningSlots(spec),
          topN: spec.topN,
          format: _fmt(spec.valueType),
          axisFormat: money ? chartAxisCompact : chartCount,
          unit: money ? 'сом' : '',
          runningLabel: 'День ещё идёт',
          // Легенда состояний — у карточки.
          showLegend: false,
        );
      case HeatSpec():
        return HeatGrid(
          rows: spec.rows,
          columns: spec.columns,
          // Телефон: подписи строк уже, клетки — не уже 68 px (сокращённая
          // сумма «215 тыс» помещается целиком; карта листается вбок). Раньше
          // шли размеры широкого экрана — 130 px подписи съедали треть
          // экрана, а клетки обрезали числа.
          rowLabelWidth: compact ? 104 : 130,
          minCellWidth: compact ? 68 : 56,
          format: spec.valueType == ReportValueType.money
              ? chartCompact
              : chartCount,
          cells: <List<HeatCell?>>[
            for (var r = 0; r < spec.cells.length; r++)
              <HeatCell?>[
                for (var c = 0; c < spec.cells[r].length; c++)
                  spec.cells[r][c] == null
                      ? null
                      : HeatCell(
                          spec.cells[r][c]!.value,
                          // Клетка из известной и неизвестной строк — нижняя
                          // граница: «≥ 100», а не точное «100».
                          text:
                              spec.cells[r][c]!.partial &&
                                  spec.cells[r][c]!.value != null
                              ? '≥${(spec.valueType == ReportValueType.money ? chartCompact : chartCount)(spec.cells[r][c]!.value!)}'
                              : null,
                          tip: spec.cells[r][c]!.tip.isEmpty
                              ? null
                              : ChartTip(
                                  '${spec.rows[r]} × ${spec.columns[c]}',
                                  <ChartTipLine>[
                                    for (final l in spec.cells[r][c]!.tip)
                                      ChartTipLine(l.text, strong: l.strong),
                                  ],
                                ),
                        ),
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

  /// Ряд столбцов: перемещение — штриховкой «моста», не сплошным серым.
  static ColumnSeries _series(ChartPalette p, ReportSeries s) => ColumnSeries(
    s.label,
    s.move ? p.muted : p.tone(s.tone),
    style: s.move ? ColumnSeriesStyle.move : ColumnSeriesStyle.solid,
  );

  /// Строки и ряды расходящихся полос — как их построила модель; цифры
  /// строки (остаток наличных) — текстом.
  static (
    List<DivergingRow>,
    List<DivergingSeries>,
    List<DivergingSeries>,
    DivergingSeries?,
  )
  _diverging(ChartPalette p, DivergingSpec spec) => (
    <DivergingRow>[
      for (final r in spec.rows)
        DivergingRow(
          label: r.label,
          right: r.right,
          left: r.left,
          marker: r.marker,
          figures: <DivergingFigure>[
            for (final f in r.figures)
              DivergingFigure(
                f.label,
                f.value,
                signed: f.signed,
                partial: f.partial,
              ),
          ],
        ),
    ],
    <DivergingSeries>[
      for (final s in spec.right) DivergingSeries(s.label, p.tone(s.tone)),
    ],
    <DivergingSeries>[
      for (final s in spec.left) DivergingSeries(s.label, p.tone(s.tone)),
    ],
    spec.marker == null
        ? null
        : DivergingSeries(spec.marker!.label, p.tone(spec.marker!.tone)),
  );

  static List<SmallMultiplePanel> _panels(
    SmallMultiplesSpec spec,
  ) => <SmallMultiplePanel>[
    for (final x in spec.panels)
      SmallMultiplePanel(label: x.label, values: x.values, partial: x.partial),
  ];

  static Set<int> _runningSlots(SmallMultiplesSpec spec) => <int>{
    for (var i = 0; i < spec.slots.length; i++)
      if (spec.slots[i].running) i,
  };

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
    // Столбец из ряда неполного раздела ([ReportSeries.partial]) — нижняя
    // граница: подпись числа и подсказка — «не менее». Раньше корзины
    // неполной дебиторки подписывались «44 тыс» как точные, а главная
    // цифра рядом — «не менее 75 400».
    bool partialSlot(ColumnSlotSpec s) => <bool>[
      for (var i = 0; i < above.length && i < s.above.length; i++)
        above[i].partial && s.above[i] != null && s.above[i]! > 0,
    ].any((x) => x);
    return ColumnChart(
      markerColor: marker == null ? null : p.tone(marker.tone),
      series: <ColumnSeries>[for (final s in above) _series(p, s)],
      below: <ColumnSeries>[for (final s in below) _series(p, s)],
      columns: <ColumnDatum>[
        for (final s in slots)
          ColumnDatum(
            label: s.axisLabel,
            above: s.above,
            below: s.below,
            previous: s.previous,
            running: s.running,
            marker: marker == null ? null : s.marker,
            sublabel: s.sublabel,
            partial: partialSlot(s),
          ),
      ],
      height: compact ? 196 : 290,
      minSlot: minSlot ?? (compact ? 26 : 22),
      labels: labels,
      axisFormat: money ? chartAxisCompact : count,
      valueFormat: money ? chartCompact : count,
      tipOf: (i) => ChartTip(slots[i].title, <ChartTipLine>[
        for (final l in slots[i].tip) ChartTipLine(l.text, strong: l.strong),
        if (partialSlot(slots[i]))
          const ChartTipLine('не менее: данные прочитаны не все'),
      ]),
      onTap: (i) {
        final id = slots[i].rowId;
        if (id != null) onDrill(id);
      },
    );
  }
}
