import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Ряд столбчатого графика: подпись и цвет.
@immutable
class ColumnSeries {
  const ColumnSeries(this.label, this.color);

  final String label;
  final Color color;
}

/// Столбец: части над нулём (снизу вверх, по рядам [ColumnChart.series]) и
/// под нулём (по рядам [ColumnChart.below], величины — положительные).
///
/// `null` в части — значение НЕИЗВЕСТНО (раздел не загрузился, день не
/// прочитан): часть не рисуется, на её месте — серая штриховка и «—».
/// Ноль — это ноль: ничего не рисуется и прочерка нет.
@immutable
class ColumnDatum {
  const ColumnDatum({
    required this.label,
    this.above = const <num?>[],
    this.below = const <num?>[],
    this.previous,
    this.running = false,
    this.marker,
  });

  /// Подпись под столбцом (короткая: «27.11», «дек»).
  final String label;
  final List<num?> above;
  final List<num?> below;

  /// Значение прошлого периода — ступенька линии на ТОЙ ЖЕ оси; `null` —
  /// линии здесь нет (прошлый период короче или не посчитан).
  final num? previous;

  /// Точка со знаком на ТОЙ ЖЕ оси (сальдо дня: приход над нулём минус
  /// расход под нулём). Не столбец и не вторая ось: вторая ось заставила бы
  /// сравнивать несравнимое. `null` — точки нет (сальдо не посчитано), и
  /// линия между соседними точками рвётся.
  final num? marker;

  /// Ещё идёт (сегодня, текущая неделя): столбец заштрихован — цифра вырастет.
  final bool running;

  /// Всё над нулём неизвестно — заглушка вместо столбца.
  bool get aboveUnknown => above.isNotEmpty && above.every((v) => v == null);

  /// Часть над нулём неизвестна — сверху известных частей «колпачок».
  bool get abovePartial => above.any((v) => v == null);

  bool get belowUnknown => below.isNotEmpty && below.every((v) => v == null);
  bool get belowPartial => below.any((v) => v == null);

  /// Сумма известных частей над нулём.
  num get aboveKnown => above.fold<num>(0, (s, v) => s + (v ?? 0));
  num get belowKnown => below.fold<num>(0, (s, v) => s + (v ?? 0));
}

/// Вид метки столбца.
enum ColumnMarkKind { solid, running, unknown }

/// Прямоугольник части столбца в координатах области рисования.
@immutable
class ColumnMark {
  const ColumnMark({
    required this.column,
    required this.series,
    required this.below,
    required this.rect,
    required this.kind,
    this.roundEnd = false,
  });

  final int column;

  /// Ряд; −1 — заглушка «неизвестно».
  final int series;
  final bool below;
  final Rect rect;
  final ColumnMarkKind kind;

  /// Скруглённый конец данных (верх у верхней части, низ у нижней).
  final bool roundEnd;
}

/// Какие столбцы подписывать числом.
enum ColumnLabels {
  /// Только максимум и последний известный (сегодня) — не каждый столбец.
  selective,

  /// Все (короткие разрезы: 4 корзины возраста долга).
  all,

  /// Никакие.
  none,
}

/// Подписываемые столбцы: максимум и последний известный. Неизвестные и
/// частично неизвестные не подписываются — число на них было бы не итогом.
List<int> selectiveColumnLabels(List<ColumnDatum> columns) {
  int? maxI;
  num maxV = 0;
  int? lastI;
  for (var i = 0; i < columns.length; i++) {
    final c = columns[i];
    if (c.abovePartial) continue;
    final v = c.aboveKnown;
    if (v > 0 && v >= maxV) {
      maxV = v;
      maxI = i;
    }
    if (v > 0) lastI = i;
  }
  return <int>{?maxI, ?lastI}.toList()..sort();
}

/// Геометрия графика — чистое вычисление, без рисования: по ней рисует
/// painter и по ней же тест проверяет, что `null` не нарисован нулём.
class ColumnGeometry {
  ColumnGeometry._({
    required this.scale,
    required this.size,
    required this.slot,
    required this.bar,
    required this.marks,
    required this.labelled,
  });

  /// Высота заглушки «неизвестно» над нулём и под нулём.
  static const double stubHeight = 12;
  static const double stubBelowHeight = 8;
  static const double gap = 2;

  factory ColumnGeometry.compute({
    required List<ColumnDatum> columns,
    required Size size,
    double maxBar = 24,
    ColumnLabels labels = ColumnLabels.selective,
  }) {
    num hi = 0, lo = 0;
    for (final c in columns) {
      hi = math.max(hi, c.aboveKnown);
      if (c.previous != null) hi = math.max(hi, c.previous!);
      lo = math.min(lo, -c.belowKnown);
      if (c.marker != null) {
        hi = math.max(hi, c.marker!);
        lo = math.min(lo, c.marker!);
      }
    }
    final scale = ChartScale.of(lo, hi);
    final n = math.max(columns.length, 1);
    final slot = size.width / n;
    final bar = math.min(maxBar, math.max(3.0, slot * 0.62));
    double y(num v) => size.height * (1 - scale.frac(v));
    final zero = y(0);
    final marks = <ColumnMark>[];
    for (var i = 0; i < columns.length; i++) {
      final c = columns[i];
      final left = slot * i + (slot - bar) / 2;
      // ── над нулём ──────────────────────────────────────────────────
      if (c.aboveUnknown) {
        marks.add(
          ColumnMark(
            column: i,
            series: -1,
            below: false,
            rect: Rect.fromLTWH(left, zero - stubHeight, bar, stubHeight),
            kind: ColumnMarkKind.unknown,
          ),
        );
      } else {
        num acc = 0;
        var top = zero;
        final drawn = <ColumnMark>[];
        for (var s = 0; s < c.above.length; s++) {
          final v = c.above[s];
          if (v == null || v <= 0) continue;
          final y0 = y(acc);
          final y1 = y(acc + v);
          acc += v;
          var bottom = y0;
          if (drawn.isNotEmpty && (y0 - y1) > gap + 1) bottom = y0 - gap;
          var t = y1;
          if (bottom - t < 1.5) t = bottom - 1.5;
          drawn.add(
            ColumnMark(
              column: i,
              series: s,
              below: false,
              rect: Rect.fromLTRB(left, t, left + bar, bottom),
              kind: c.running ? ColumnMarkKind.running : ColumnMarkKind.solid,
            ),
          );
          top = t;
        }
        if (drawn.isNotEmpty && !c.abovePartial) {
          final last = drawn.removeLast();
          drawn.add(
            ColumnMark(
              column: last.column,
              series: last.series,
              below: false,
              rect: last.rect,
              kind: last.kind,
              roundEnd: true,
            ),
          );
        }
        marks.addAll(drawn);
        if (c.abovePartial) {
          final capTop = top - (drawn.isEmpty ? 0 : gap) - stubHeight * 0.7;
          marks.add(
            ColumnMark(
              column: i,
              series: -1,
              below: false,
              rect: Rect.fromLTRB(
                left,
                capTop,
                left + bar,
                capTop + stubHeight * 0.7,
              ),
              kind: ColumnMarkKind.unknown,
            ),
          );
        }
      }
      // ── под нулём ──────────────────────────────────────────────────
      if (c.belowUnknown) {
        marks.add(
          ColumnMark(
            column: i,
            series: -1,
            below: true,
            rect: Rect.fromLTWH(left, zero + 1, bar, stubBelowHeight),
            kind: ColumnMarkKind.unknown,
          ),
        );
      } else if (c.below.isNotEmpty) {
        num acc = 0;
        var bottomEdge = zero;
        final drawn = <ColumnMark>[];
        for (var s = 0; s < c.below.length; s++) {
          final v = c.below[s];
          if (v == null || v <= 0) continue;
          final y0 = y(-acc);
          final y1 = y(-(acc + v));
          acc += v;
          var t = y0 + (drawn.isEmpty ? 1 : gap);
          var b = y1;
          if (b - t < 1.5) b = t + 1.5;
          drawn.add(
            ColumnMark(
              column: i,
              series: s,
              below: true,
              rect: Rect.fromLTRB(left, t, left + bar, b),
              kind: ColumnMarkKind.solid,
            ),
          );
          bottomEdge = b;
        }
        if (drawn.isNotEmpty && !c.belowPartial) {
          final last = drawn.removeLast();
          drawn.add(
            ColumnMark(
              column: last.column,
              series: last.series,
              below: true,
              rect: last.rect,
              kind: last.kind,
              roundEnd: true,
            ),
          );
        }
        marks.addAll(drawn);
        if (c.belowPartial) {
          final t = bottomEdge + (drawn.isEmpty ? 1 : gap);
          marks.add(
            ColumnMark(
              column: i,
              series: -1,
              below: true,
              rect: Rect.fromLTWH(left, t, bar, stubBelowHeight),
              kind: ColumnMarkKind.unknown,
            ),
          );
        }
      }
    }
    final labelled = switch (labels) {
      ColumnLabels.selective => selectiveColumnLabels(columns),
      ColumnLabels.all => <int>[
        for (var i = 0; i < columns.length; i++)
          if (!columns[i].abovePartial && columns[i].aboveKnown > 0) i,
      ],
      ColumnLabels.none => const <int>[],
    };
    return ColumnGeometry._(
      scale: scale,
      size: size,
      slot: slot,
      bar: bar,
      marks: marks,
      labelled: labelled,
    );
  }

  final ChartScale scale;
  final Size size;

  /// Ширина места под один столбец и ширина самого столбца.
  final double slot;
  final double bar;
  final List<ColumnMark> marks;

  /// Столбцы с числовой подписью.
  final List<int> labelled;

  double x(int i) => slot * i + slot / 2;
  double y(num v) => size.height * (1 - scale.frac(v));

  /// Метки столбца [i].
  Iterable<ColumnMark> marksOf(int i) => marks.where((m) => m.column == i);

  /// Столбец под точкой [dx].
  int indexAt(double dx, int count) =>
      count == 0 ? 0 : (dx / slot).floor().clamp(0, count - 1);
}

/// Столбчатый график по времени или по категориям: части стопкой, величины
/// под нулём (возвраты), ступенчатая линия прошлого периода на той же оси,
/// «ещё идёт» и «не загрузилось» штриховкой, подписи только у максимума и
/// последнего столбца, подсказка при наведении, нажатие — расшифровка.
///
/// Не помещается в ширину (365 дней на телефоне) — прокручивается вбок и
/// открывается на последних датах: самое свежее видно сразу.
class ColumnChart extends StatefulWidget {
  const ColumnChart({
    super.key,
    required this.series,
    this.below = const <ColumnSeries>[],
    required this.columns,
    this.height = 260,
    this.minSlot = 22,
    this.maxBar = 24,
    this.labels = ColumnLabels.selective,
    this.axisFormat = chartCompact,
    this.valueFormat = chartCompact,
    this.previousColor,
    this.markerColor,
    this.tipOf,
    this.onTap,
    this.semanticLabel,
  });

  final List<ColumnSeries> series;

  /// Цвет точек [ColumnDatum.marker] и линии между ними; `null` — точки не
  /// рисуются.
  final Color? markerColor;
  final List<ColumnSeries> below;
  final List<ColumnDatum> columns;
  final double height;

  /// Наименьшая ширина места под столбец; меньше — прокрутка.
  final double minSlot;
  final double maxBar;
  final ColumnLabels labels;
  final String Function(num v) axisFormat;
  final String Function(num v) valueFormat;

  /// Цвет линии прошлого периода (по умолчанию — палитры).
  final Color? previousColor;

  /// Подсказка столбца.
  final ChartTip? Function(int index)? tipOf;

  /// Нажатие на столбец (расшифровка).
  final void Function(int index)? onTap;

  /// Итог графика одной фразой; `null` — собирается из данных.
  final String? semanticLabel;

  static const double topPad = 22;
  static const double axisBand = 24;

  @override
  State<ColumnChart> createState() => _ColumnChartState();
}

class _ColumnChartState extends State<ColumnChart> {
  int? _hover;

  String _autoSemantics() {
    final cols = widget.columns;
    final unknown = cols.where((c) => c.aboveUnknown).length;
    final labelled = selectiveColumnLabels(cols);
    final parts = <String>['Столбцов: ${cols.length}'];
    for (final i in labelled) {
      parts.add('${cols[i].label}: ${chartMoney(cols[i].aboveKnown)}');
    }
    if (unknown > 0) parts.add('не загрузилось: $unknown');
    return '${parts.join('; ')}. Все значения — в таблице.';
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    return Semantics(
      container: true,
      label: widget.semanticLabel ?? _autoSemantics(),
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) {
            final narrow = c.maxWidth < 520;
            final axisW = narrow ? 34.0 : 48.0;
            final viewW = math.max(0.0, c.maxWidth - axisW);
            final n = widget.columns.length;
            final scroll = n * widget.minSlot > viewW;
            final contentW = scroll ? n * widget.minSlot : viewW;
            final plotH = math.max(
              40.0,
              widget.height - ColumnChart.topPad - ColumnChart.axisBand,
            );
            final geo = ColumnGeometry.compute(
              columns: widget.columns,
              size: Size(contentW, plotH),
              maxBar: widget.maxBar,
              labels: widget.labels,
            );
            final axis = SizedBox(
              width: axisW,
              height: widget.height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final t in geo.scale.ticks)
                    Positioned(
                      right: 6,
                      left: 0,
                      top: ColumnChart.topPad + geo.y(t) - 7,
                      child: Text(
                        widget.axisFormat(t),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: ChartText.body(
                          narrow ? 10 : 11,
                          color: p.sub,
                          tabular: true,
                        ),
                      ),
                    ),
                ],
              ),
            );
            final plot = SizedBox(
              width: contentW,
              height: widget.height,
              child: _plot(context, p, geo, contentW, plotH, narrow),
            );
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                axis,
                Expanded(
                  child: scroll
                      ? SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          // reverse: начало прокрутки — правый край, т. е.
                          // самые свежие даты видны сразу.
                          reverse: true,
                          child: plot,
                        )
                      : plot,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _plot(
    BuildContext context,
    ChartPalette p,
    ColumnGeometry geo,
    double contentW,
    double plotH,
    bool narrow,
  ) {
    final cols = widget.columns;
    final n = cols.length;
    const top = ColumnChart.topPad;
    final labelStyle = ChartText.body(
      narrow ? 10 : 11,
      color: p.sub,
      tabular: true,
    );
    // Подписи по оси X: не чаще, чем помещаются, и ВСЕГДА у последнего
    // столбца — отсчёт от конца.
    final longest = cols.fold<int>(0, (m, c) => math.max(m, c.label.length));
    final labelW = longest * (narrow ? 5.6 : 6.2) + 10;
    final every = math.max(1, (labelW / math.max(geo.slot, 1)).ceil());
    final xLabels = <Widget>[];
    for (var i = 0; i < n; i++) {
      if ((n - 1 - i) % every != 0) continue;
      final w = math.max(labelW, geo.slot);
      final left = (geo.x(i) - w / 2)
          .clamp(0.0, math.max(0.0, contentW - w))
          .toDouble();
      xLabels.add(
        Positioned(
          left: left,
          width: w,
          top: top + plotH + 6,
          child: Text(
            cols[i].label,
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: labelStyle,
          ),
        ),
      );
    }
    // Подписи чисел — по центру СВОЕГО столбца; у края области сдвигаются
    // внутрь, а не обрезаются. Раньше подпись у правого края прижималась
    // вправо в той же 80-пиксельной рамке, что и подпись последнего
    // столбца: число предпоследнего (максимума) вставало над ЧУЖИМ
    // столбцом, а при близких значениях две подписи печатались одна поверх
    // другой. Наезжают — остаётся подпись большего значения (при
    // «максимум и последний» — максимума); остальное — в подсказке и
    // таблице.
    final valueStyle = ChartText.body(
      narrow ? 10.5 : 11,
      color: p.ink,
      weight: FontWeight.w700,
      tabular: true,
    );
    final byValue = List<int>.of(geo.labelled)
      ..sort((a, b) => cols[b].aboveKnown.compareTo(cols[a].aboveKnown));
    final placed = <Rect>[];
    final valueLabels = <Widget>[];
    final scaler = MediaQuery.textScalerOf(context);
    for (final i in byValue) {
      final text = widget.valueFormat(cols[i].aboveKnown);
      final tp = TextPainter(
        text: TextSpan(text: text, style: valueStyle),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = tp.width.ceilToDouble() + 1;
      final h = tp.height;
      tp.dispose();
      final left = (geo.x(i) - w / 2)
          .clamp(0.0, math.max(0.0, contentW - w))
          .toDouble();
      final rect = Rect.fromLTWH(
        left,
        top + geo.y(cols[i].aboveKnown) - 17,
        w,
        h,
      );
      if (placed.any((r) => r.inflate(2).overlaps(rect))) continue;
      placed.add(rect);
      valueLabels.add(
        Positioned(
          left: rect.left,
          top: rect.top,
          width: w,
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.visible,
            style: valueStyle,
          ),
        ),
      );
    }
    final hover = _hover;
    final tip = hover == null ? null : widget.tipOf?.call(hover);
    const tipW = 230.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (hover != null)
          Positioned(
            left: geo.slot * hover,
            width: geo.slot,
            top: top,
            height: plotH,
            child: ColoredBox(
              color: p.grid.withValues(alpha: p.dark ? 0.6 : 0.8),
            ),
          ),
        Positioned.fill(
          child: CustomPaint(
            painter: _ColumnPainter(
              geo: geo,
              columns: cols,
              above: <Color>[for (final s in widget.series) s.color],
              below: <Color>[for (final s in widget.below) s.color],
              palette: p,
              previous: widget.previousColor ?? p.previous,
              marker: widget.markerColor,
              top: top,
            ),
          ),
        ),
        ...valueLabels,
        for (var i = 0; i < n; i++)
          if (cols[i].aboveUnknown)
            Positioned(
              left: geo.x(i) - 12,
              width: 24,
              top: top + geo.y(0) - ColumnGeometry.stubHeight - 16,
              child: Text(
                '—',
                textAlign: TextAlign.center,
                style: ChartText.body(
                  11,
                  color: p.sub,
                  weight: FontWeight.w700,
                ),
              ),
            ),
        ...xLabels,
        Positioned.fill(
          child: MouseRegion(
            cursor: widget.onTap != null
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            onHover: (e) {
              final i = geo.indexAt(e.localPosition.dx, n);
              if (i != _hover) setState(() => _hover = i);
            },
            onExit: (_) => setState(() => _hover = null),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (n == 0) return;
                final i = geo.indexAt(d.localPosition.dx, n);
                if (widget.onTap != null) {
                  widget.onTap!(i);
                } else {
                  setState(() => _hover = _hover == i ? null : i);
                }
              },
              onLongPressStart: (d) {
                if (n == 0) return;
                setState(() => _hover = geo.indexAt(d.localPosition.dx, n));
              },
            ),
          ),
        ),
        if (tip != null && hover != null)
          Positioned(
            top: 0,
            left: (geo.x(hover) - tipW / 2).clamp(
              0.0,
              math.max(0.0, contentW - tipW),
            ),
            width: tipW,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.topCenter,
                child: ChartTooltipBox(tip: tip, maxWidth: tipW),
              ),
            ),
          ),
      ],
    );
  }
}

class _ColumnPainter extends CustomPainter {
  _ColumnPainter({
    required this.geo,
    required this.columns,
    required this.above,
    required this.below,
    required this.palette,
    required this.previous,
    required this.top,
    this.marker,
  });

  final ColumnGeometry geo;
  final List<ColumnDatum> columns;
  final List<Color> above;
  final List<Color> below;
  final ChartPalette palette;
  final Color previous;
  final Color? marker;
  final double top;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    canvas.save();
    canvas.translate(0, top);
    final w = geo.size.width;
    // Сетка — тонкие сплошные линии; ноль — темнее.
    for (final t in geo.scale.ticks) {
      if (t == 0) continue;
      final y = geo.y(t).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(0, y),
        Offset(w, y),
        Paint()
          ..color = p.grid
          ..strokeWidth = 1,
      );
    }
    for (final m in geo.marks) {
      final color = m.series < 0
          ? p.unknownStripe
          : (m.below ? below : above)[m.series %
                math.max(1, (m.below ? below : above).length)];
      final r = math.min(4.0, math.min(m.rect.width / 2, m.rect.height));
      final radius = Radius.circular(r);
      final rrect = switch (m.kind) {
        ColumnMarkKind.unknown => RRect.fromRectAndRadius(
          m.rect,
          const Radius.circular(3),
        ),
        _ =>
          m.roundEnd
              ? (m.below
                    ? RRect.fromRectAndCorners(
                        m.rect,
                        bottomLeft: radius,
                        bottomRight: radius,
                      )
                    : RRect.fromRectAndCorners(
                        m.rect,
                        topLeft: radius,
                        topRight: radius,
                      ))
              : RRect.fromRectAndRadius(m.rect, Radius.zero),
      };
      switch (m.kind) {
        case ColumnMarkKind.solid:
          canvas.drawRRect(rrect, Paint()..color = color);
        case ColumnMarkKind.running:
          paintHatch(
            canvas,
            rrect,
            background: p.runningTint(color),
            stripe: color,
          );
        case ColumnMarkKind.unknown:
          paintHatch(
            canvas,
            rrect,
            background: p.unknownBg,
            stripe: p.unknownStripe,
            stripeWidth: 1.5,
            period: 4,
            border: p.unknownStripe,
          );
      }
    }
    // Ноль — поверх оснований столбцов.
    final zy = geo.y(0).roundToDouble() + 0.5;
    canvas.drawLine(
      Offset(0, zy),
      Offset(w, zy),
      Paint()
        ..color = p.zero
        ..strokeWidth = 1,
    );
    // Прошлый период — ступенчатая линия на той же оси.
    final line = Paint()
      ..color = previous
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    Path? path;
    for (var i = 0; i < columns.length; i++) {
      final v = columns[i].previous;
      if (v == null) {
        if (path != null) canvas.drawPath(path, line);
        path = null;
        continue;
      }
      final y = geo.y(v);
      final x0 = geo.slot * i;
      final x1 = geo.slot * (i + 1);
      if (path == null) {
        path = Path()..moveTo(x0, y);
      } else {
        path.lineTo(x0, y);
      }
      path.lineTo(x1, y);
    }
    if (path != null) canvas.drawPath(path, line);
    // Точки на той же оси (сальдо дня): линия 2 px между соседними
    // известными, точка 8 px с кольцом цвета фона — видна поверх столбца.
    final mc = marker;
    if (mc != null) {
      final stroke = Paint()
        ..color = mc
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      Path? mp;
      for (var i = 0; i < columns.length; i++) {
        final v = columns[i].marker;
        if (v == null) {
          if (mp != null) canvas.drawPath(mp, stroke);
          mp = null;
          continue;
        }
        final o = Offset(geo.x(i), geo.y(v));
        if (mp == null) {
          mp = Path()..moveTo(o.dx, o.dy);
        } else {
          mp.lineTo(o.dx, o.dy);
        }
      }
      if (mp != null) canvas.drawPath(mp, stroke);
      for (var i = 0; i < columns.length; i++) {
        final v = columns[i].marker;
        if (v == null) continue;
        final o = Offset(geo.x(i), geo.y(v));
        canvas.drawCircle(o, 6, Paint()..color = p.surface);
        canvas.drawCircle(o, 4, Paint()..color = mc);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ColumnPainter old) =>
      old.geo != geo ||
      old.palette != palette ||
      old.previous != previous ||
      old.marker != marker ||
      old.top != top;
}
