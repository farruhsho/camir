import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Графики по сменам: «наличные в ящике» (уровень от начала к концу смены и
/// точка пересчёта) и «расхождение при закрытии» (леденцы вокруг нуля).
///
/// ЗАЧЕМ НЕ СТОЛБЦЫ. Остаток в ящике — УРОВЕНЬ, а не поток: столбец от нуля
/// до остатка складывался бы глазом со столбцами соседних смен, а сумма
/// остатков ничего не значит (таблица их тоже не суммирует). Поэтому у смены
/// — отрезок «на начало → на конец (расчёт)» и точка «пересчитано»: где
/// точка не на конце отрезка — там недостача или излишек.
///
/// Расхождение — СОСТОЯНИЕ, а не величина ряда: ненулевое красится цветом
/// проблемы со значком и подписью, ноль — серая точка на нуле, не
/// пересчитано — пустое кольцо (не ноль!).

// ─────────────────────────────────────────────────────────────────────────────
// Общая рамка
// ─────────────────────────────────────────────────────────────────────────────

/// Геометрия графика по слотам.
@immutable
class SlotGeometry {
  const SlotGeometry({
    required this.scale,
    required this.slot,
    required this.plotHeight,
    required this.width,
  });

  final ChartScale scale;
  final double slot;
  final double plotHeight;
  final double width;

  double x(int i) => slot * i + slot / 2;
  double y(num v) => plotHeight * (1 - scale.frac(v));
  int indexAt(double dx, int count) =>
      count == 0 ? 0 : (dx / slot).floor().clamp(0, count - 1);
}

/// Подпись числа над/под точкой графика.
@immutable
class SlotLabel {
  const SlotLabel(
    this.index,
    this.value,
    this.text, {
    this.icon,
    this.iconColor,
  });

  final int index;
  final num value;
  final String text;
  final IconData? icon;
  final Color? iconColor;
}

/// Рамка: ось слева, область прокручивается вбок и открывается на последних
/// слотах (самое свежее видно сразу), подписи по оси X — не чаще, чем
/// помещаются, и всегда у последнего; подсказка при наведении, нажатие.
class _SlotFrame extends StatefulWidget {
  const _SlotFrame({
    required this.labels,
    required this.scale,
    required this.height,
    required this.minSlot,
    required this.axisFormat,
    required this.painter,
    required this.semanticLabel,
    this.valueLabels = const <SlotLabel>[],
    this.tipOf,
    this.onTap,
    this.focus,
  });

  final List<String> labels;
  final ChartScale scale;
  final double height;
  final double minSlot;
  final String Function(num v) axisFormat;
  final CustomPainter Function(SlotGeometry geo, ChartPalette p) painter;
  final String semanticLabel;
  final List<SlotLabel> valueLabels;
  final ChartTip? Function(int index)? tipOf;
  final void Function(int index)? onTap;

  /// Слот, который должен быть виден при открытии прокручиваемого графика;
  /// `null` — открыть на последних слотах (самое свежее).
  final int? focus;

  static const double topPad = 22;
  static const double axisBand = 24;

  @override
  State<_SlotFrame> createState() => _SlotFrameState();
}

class _SlotFrameState extends State<_SlotFrame> {
  int? _hover;

  // Прокрутка вбок — всегда со своим контроллером: по его сдвигу прячутся
  // подписи оси, которые край окна резал бы пополам, а при заданном
  // [_SlotFrame.focus] он же задаёт начальный сдвиг. Ключ меняется вместе с
  // данными и шириной: новый Scrollable берёт новый начальный сдвиг (старое
  // положение иначе перешло бы в новое).
  ScrollController? _scroll;
  String? _scrollKey;

  ScrollController _controllerFor(String key, double offset) {
    if (_scroll == null || _scrollKey != key) {
      final old = _scroll;
      // Старый контроллер ещё прикреплён к уходящему Scrollable — снять его
      // можно только после кадра.
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
      _scroll = ScrollController(initialScrollOffset: offset);
      _scrollKey = key;
    }
    return _scroll!;
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  /// Сдвиг прокрутки (от правого края: она развёрнута), при котором слот
  /// [i] виден с запасом слева на подпись; 0 — если он виден и так.
  double _offsetFor(int i, SlotGeometry geo, double viewW) {
    final maxOffset = math.max(0.0, geo.width - viewW);
    final margin = math.max(geo.slot, 48.0);
    return (geo.width - viewW - geo.x(i) + margin).clamp(0.0, maxOffset);
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final base = DefaultTextStyle.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return Semantics(
      container: true,
      label: widget.semanticLabel,
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) {
            final narrow = c.maxWidth < 520;
            // Подписи оси — стилем, слитым с DefaultTextStyle (им же
            // рисуются), ширина полосы — по самой широкой подписи. Раньше
            // постоянные 34/48 px: «−100 тыс» на телефоне не помещалась.
            final tickStyle = base.style.merge(
              ChartText.body(narrow ? 10 : 11, color: p.sub, tabular: true),
            );
            final axisW = axisGutterFor(
              ticks: widget.scale.ticks,
              style: tickStyle,
              scaler: scaler,
              axisFormat: widget.axisFormat,
              textHeightBehavior: base.textHeightBehavior,
            );
            final tickH = chartTextSize(context, '0', tickStyle).height;
            final viewW = math.max(0.0, c.maxWidth - axisW);
            final n = widget.labels.length;
            final scroll = n * widget.minSlot > viewW;
            final contentW = scroll ? n * widget.minSlot : viewW;
            final plotH = math.max(
              40.0,
              widget.height - _SlotFrame.topPad - _SlotFrame.axisBand,
            );
            final geo = SlotGeometry(
              scale: widget.scale,
              slot: n == 0 ? contentW : contentW / n,
              plotHeight: plotH,
              width: contentW,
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
                      top: _SlotFrame.topPad + geo.y(t) - tickH / 2,
                      child: Text(
                        widget.axisFormat(t),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: tickStyle,
                      ),
                    ),
                ],
              ),
            );
            ScrollController? controller;
            if (scroll) {
              final f = widget.focus?.clamp(0, n - 1);
              final key = '$n|$f|${viewW.round()}';
              controller = _controllerFor(
                key,
                f == null ? 0 : _offsetFor(f, geo, viewW),
              );
            }
            final plot = SizedBox(
              width: contentW,
              height: widget.height,
              child: _plot(
                context,
                p,
                geo,
                narrow,
                tickStyle,
                controller: controller,
                window: scroll ? viewW : null,
              ),
            );
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                axis,
                Expanded(
                  child: !scroll
                      ? plot
                      : SingleChildScrollView(
                          key: ValueKey<String>(_scrollKey!),
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: plot,
                        ),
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
    SlotGeometry geo,
    bool narrow,
    TextStyle labelStyle, {
    ScrollController? controller,
    double? window,
  }) {
    final n = widget.labels.length;
    const top = _SlotFrame.topPad;
    // Ширина подписи оси X — замером (раньше — «символов × 5,6 px»).
    var widest = 0.0;
    for (final l in widget.labels) {
      widest = math.max(widest, chartTextSize(context, l, labelStyle).width);
    }
    final labelW = widest + 10;
    final every = math.max(1, (labelW / math.max(geo.slot, 1)).ceil());
    // (подпись, левый и правый край её текста в координатах области).
    final xLabels = <(Widget, double, double)>[
      for (var i = 0; i < n; i++)
        if ((n - 1 - i) % every == 0)
          () {
            final w = math.max(labelW, geo.slot);
            final left = (geo.x(i) - w / 2)
                .clamp(0.0, math.max(0.0, geo.width - w))
                .toDouble();
            final tw = math.min(
              w,
              chartTextSize(context, widget.labels[i], labelStyle).width,
            );
            final inkL = left + (w - tw) / 2;
            return (
              Positioned(
                left: left,
                width: w,
                top: top + geo.plotHeight + 6,
                child: Text(
                  widget.labels[i],
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style: labelStyle,
                ),
              ),
              inkL,
              inkL + tw,
            );
          }(),
    ];
    // Подпись, которую край окна прокрутки резал бы пополам, не
    // показывается (как у столбцов): раньше леденцы открывались на
    // последних сменах, и первая видимая дата читалась обрубком «11».
    final ctrl = controller;
    final Widget axisLabels = (window == null || ctrl == null)
        ? Stack(
            clipBehavior: Clip.none,
            children: [for (final l in xLabels) l.$1],
          )
        : AnimatedBuilder(
            animation: ctrl,
            builder: (context, _) {
              final off = ctrl.hasClients
                  ? ctrl.offset
                  : ctrl.initialScrollOffset;
              final visR = geo.width - off;
              final visL = visR - window;
              bool cut(double a, double b, double edge) =>
                  a < edge - 0.5 && b > edge + 0.5;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final l in xLabels)
                    if (!cut(l.$2, l.$3, visL) && !cut(l.$2, l.$3, visR)) l.$1,
                ],
              );
            },
          );
    // Подписи чисел — тем же слитым стилем, которым рисуются: раньше замер
    // шёл без DefaultTextStyle, и рамка выходила ниже настоящей подписи.
    final valueStyle = DefaultTextStyle.of(context).style.merge(
      ChartText.body(
        narrow ? 10.5 : 11,
        color: p.ink,
        weight: FontWeight.w700,
        tabular: true,
      ),
    );
    final zeroY = geo.y(0);
    final placed = <Rect>[];
    final values = <Widget>[];
    for (final l in widget.valueLabels) {
      final size = chartTextSize(context, l.text, valueStyle);
      final iconW = l.icon == null ? 0.0 : 14.0;
      final w = size.width + iconW;
      final h = size.height;
      final y = geo.y(l.value);
      final above = y <= zeroY;
      final left = (geo.x(l.index) - w / 2)
          .clamp(0.0, math.max(0.0, geo.width - w))
          .toDouble();
      final rect = Rect.fromLTWH(left, top + (above ? y - 20 : y + 7), w, h);
      if (placed.any((r) => r.inflate(2).overlaps(rect))) continue;
      placed.add(rect);
      values.add(
        Positioned(
          left: rect.left,
          top: rect.top,
          width: w,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (l.icon != null) ...[
                Icon(l.icon, size: 12, color: l.iconColor ?? p.sub),
                const SizedBox(width: 2),
              ],
              Text(
                l.text,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                style: valueStyle,
              ),
            ],
          ),
        ),
      );
    }
    final hover = _hover;
    final tip = hover == null ? null : widget.tipOf?.call(hover);
    const tipW = 240.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (hover != null)
          Positioned(
            left: geo.slot * hover,
            width: geo.slot,
            top: top,
            height: geo.plotHeight,
            child: ColoredBox(
              color: p.grid.withValues(alpha: p.dark ? 0.6 : 0.8),
            ),
          ),
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.only(top: top),
            child: CustomPaint(painter: widget.painter(geo, p)),
          ),
        ),
        ...values,
        Positioned.fill(child: axisLabels),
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
        // В прокрутке — в видимом окне, как у столбцов: раньше подсказка
        // смены у края окна уходила за край и обрезалась.
        if (tip != null && hover != null)
          chartTooltipLayer(
            x: geo.x(hover),
            contentW: geo.width,
            tipW: tipW,
            window: window,
            scroll: controller,
            builder: (w) => IgnorePointer(
              child: Align(
                alignment: Alignment.topCenter,
                child: ChartTooltipBox(tip: tip, maxWidth: w),
              ),
            ),
          ),
      ],
    );
  }
}

void _grid(Canvas canvas, SlotGeometry geo, ChartPalette p) {
  for (final t in geo.scale.ticks) {
    if (t == 0) continue;
    final y = geo.y(t).roundToDouble() + 0.5;
    canvas.drawLine(
      Offset(0, y),
      Offset(geo.width, y),
      Paint()
        ..color = p.grid
        ..strokeWidth = 1,
    );
  }
}

void _zero(Canvas canvas, SlotGeometry geo, ChartPalette p) {
  final zy = geo.y(0).roundToDouble() + 0.5;
  canvas.drawLine(
    Offset(0, zy),
    Offset(geo.width, zy),
    Paint()
      ..color = p.zero
      ..strokeWidth = 1,
  );
}

/// Точка ≥ 8 px с кольцом 2 px цвета фона — видна поверх полосы и линии.
void paintChartDot(
  Canvas canvas,
  Offset c,
  Color color,
  ChartPalette p, {
  double radius = 4.5,
}) {
  canvas.drawCircle(c, radius + 2, Paint()..color = p.surface);
  canvas.drawCircle(c, radius, Paint()..color = color);
}

/// Пустое кольцо «не пересчитано / неизвестно» — не ноль.
void paintChartRing(Canvas canvas, Offset c, Color color, ChartPalette p) {
  canvas.drawCircle(c, 6.5, Paint()..color = p.surface);
  canvas.drawCircle(
    c,
    4.5,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = color,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Наличные в ящике: отрезок «на начало → на конец» и точка пересчёта
// ─────────────────────────────────────────────────────────────────────────────

/// Смена на графике уровней.
@immutable
class LevelDatum {
  const LevelDatum({
    required this.label,
    this.from,
    this.to,
    this.dot,
    this.running = false,
  });

  /// Подпись под слотом: «28.11».
  final String label;

  /// На начало; `null` — неизвестно (смена не загружена).
  final num? from;

  /// На конец (расчёт); `null` — не посчитано: штриховка над началом.
  final num? to;

  /// Пересчитано кассиром; `null` — не пересчитывали (точки нет, не 0).
  final num? dot;

  /// Смена ещё открыта: отрезок заштрихован — остаток вырастет.
  final bool running;
}

/// Уровни по сменам. Ничего не складывает: ось — от наименьшего до
/// наибольшего уровня (ноль всегда внутри, чтобы длину отрезка не читали
/// как «половину»).
class LevelRangeChart extends StatelessWidget {
  const LevelRangeChart({
    super.key,
    required this.data,
    required this.color,
    this.dotColor,
    this.height = 260,
    this.minSlot = 26,
    this.maxBar = 18,
    this.axisFormat = chartAxisCompact,
    this.tipOf,
    this.onTap,
    this.semanticLabel,
  });

  final List<LevelDatum> data;
  final Color color;

  /// Цвет точки пересчёта; по умолчанию — чернила.
  final Color? dotColor;
  final double height;
  final double minSlot;
  final double maxBar;
  final String Function(num v) axisFormat;
  final ChartTip? Function(int index)? tipOf;
  final void Function(int index)? onTap;
  final String? semanticLabel;

  /// Шкала: все известные уровни; делений — не больше шести ([columnScale],
  /// как у столбцов и леденцов).
  ///
  /// Раньше — ChartScale.of: шаг брался от положительной стороны, и
  /// пересчитанный остаток смены −127 000 (изъятие больше, чем было в ящике,
  /// при ошибочном остатке на начало) при уровнях до 18 000 давал 31 деление
  /// с шагом 5 000 — подписи оси на телефоне сливались в сплошной столбик.
  /// Только положительные уровни (и небольшой минус) дают прежнюю шкалу.
  static ChartScale scaleOf(List<LevelDatum> data) {
    num lo = 0, hi = 0;
    for (final d in data) {
      for (final v in <num?>[d.from, d.to, d.dot]) {
        if (v == null) continue;
        lo = math.min(lo, v);
        hi = math.max(hi, v);
      }
    }
    return columnScale(lo, hi, maxTicks: 6);
  }

  @override
  Widget build(BuildContext context) {
    final unknown = data.where((d) => d.from != null && d.to == null).length;
    return _SlotFrame(
      labels: <String>[for (final d in data) d.label],
      scale: scaleOf(data),
      height: height,
      minSlot: minSlot,
      axisFormat: axisFormat,
      tipOf: tipOf,
      onTap: onTap,
      semanticLabel:
          semanticLabel ??
          'Смен: ${data.length}'
              '${unknown > 0 ? '; остаток на конец не посчитан: $unknown' : ''}'
              '. Все значения — в таблице.',
      painter: (geo, p) => _LevelPainter(
        geo: geo,
        data: data,
        color: color,
        dot: dotColor ?? p.ink,
        palette: p,
        maxBar: maxBar,
      ),
    );
  }
}

class _LevelPainter extends CustomPainter {
  _LevelPainter({
    required this.geo,
    required this.data,
    required this.color,
    required this.dot,
    required this.palette,
    required this.maxBar,
  });

  final SlotGeometry geo;
  final List<LevelDatum> data;
  final Color color;
  final Color dot;
  final ChartPalette palette;
  final double maxBar;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    _grid(canvas, geo, p);
    _zero(canvas, geo, p);
    final bar = math.min(maxBar, math.max(4.0, geo.slot * 0.5));
    for (var i = 0; i < data.length; i++) {
      final d = data[i];
      final x = geo.x(i);
      final from = d.from;
      if (from == null) continue;
      final yFrom = geo.y(from);
      final to = d.to;
      if (to == null) {
        // Конец не посчитан: штриховка над началом и «—» — не ноль.
        paintUnknownHatch(
          canvas,
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - bar / 2, yFrom - 14, bar, 14),
            const Radius.circular(3),
          ),
          p,
        );
      } else {
        final yTo = geo.y(to);
        var a = math.min(yFrom, yTo);
        var b = math.max(yFrom, yTo);
        // Открытая смена — не тоньше 10 px: штриховку «Смена ещё открыта»
        // на волоске в 2 px было не разглядеть (смена с остатком «как на
        // начало» выглядела закрытой без движения). Закрытая — не тоньше
        // 2 px, как раньше.
        final minH = d.running ? 10.0 : 2.0;
        if (b - a < minH) {
          final c = (a + b) / 2;
          a = c - minH / 2;
          b = c + minH / 2;
        }
        final rrect = RRect.fromRectAndRadius(
          Rect.fromLTRB(x - bar / 2, a, x + bar / 2, b),
          const Radius.circular(4),
        );
        if (d.running) {
          paintHatch(
            canvas,
            rrect,
            background: p.runningTint(color),
            stripe: color,
          );
        } else {
          canvas.drawRRect(rrect, Paint()..color = color);
        }
      }
      // Начало — короткая черта поперёк: видно, куда шёл остаток.
      canvas.drawLine(
        Offset(x - bar / 2 - 3, yFrom),
        Offset(x + bar / 2 + 3, yFrom),
        Paint()
          ..color = p.sub
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
      final counted = d.dot;
      if (counted != null) {
        paintChartDot(canvas, Offset(x, geo.y(counted)), dot, p);
      }
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) =>
      old.data != data ||
      old.geo.slot != geo.slot ||
      old.geo.plotHeight != geo.plotHeight ||
      old.color != color ||
      old.dot != dot ||
      old.palette != palette;
}

// ─────────────────────────────────────────────────────────────────────────────
// Леденцы: значение со знаком вокруг нуля
// ─────────────────────────────────────────────────────────────────────────────

/// Состояние точки леденца.
enum LollipopKind {
  /// Значение известно (ноль — серая точка на нуле).
  value,

  /// Неизвестно (не пересчитано): пустое кольцо — не ноль.
  unknown,

  /// Не применимо (смена ещё открыта): ничего не рисуется.
  none,
}

/// Точка леденца.
@immutable
class LollipopDatum {
  const LollipopDatum({
    required this.label,
    this.value,
    this.kind = LollipopKind.value,
    this.alert = false,
  });

  final String label;
  final num? value;
  final LollipopKind kind;

  /// Проблема (ненулевое расхождение): цвет проблемы, значок и подпись.
  final bool alert;
}

/// Леденцы вокруг нуля: стебель 2 px и точка 8 px с кольцом. Подписаны
/// только тревожные точки (их мало) — значок и число со знаком.
class LollipopChart extends StatelessWidget {
  const LollipopChart({
    super.key,
    required this.data,
    this.alertColor,
    this.height = 200,
    this.minSlot = 26,
    this.axisFormat = chartAxisCompact,
    this.valueFormat,
    this.tipOf,
    this.onTap,
    this.semanticLabel,
  });

  final List<LollipopDatum> data;

  /// Цвет тревожной точки; по умолчанию — «проблема» палитры.
  final Color? alertColor;
  final double height;
  final double minSlot;
  final String Function(num v) axisFormat;

  /// Подпись тревожной точки; по умолчанию — компактно со знаком.
  final String Function(num v)? valueFormat;
  final ChartTip? Function(int index)? tipOf;
  final void Function(int index)? onTap;
  final String? semanticLabel;

  /// Шкала с запасом 30 % за крайней точкой: под самой большой недостачей
  /// помещается её подпись, а не наезжает на даты оси.
  ///
  /// Делений — не больше шести ([columnScale], как у столбцов): при
  /// недостаче −200 и излишке +150 шаг брался от одной стороны, и на 160 px
  /// высоты вставало 11 делений — на телефоне «−250» и «−300» наезжали.
  static ChartScale scaleOf(List<LollipopDatum> data) {
    num lo = 0, hi = 0;
    for (final d in data) {
      final v = d.value;
      if (d.kind != LollipopKind.value || v == null) continue;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    return columnScale(lo * 1.3, hi * 1.3, maxTicks: 6);
  }

  /// Последняя тревожная точка (с известным значением); `null` — тревог нет.
  static int? lastAlert(List<LollipopDatum> data) {
    for (var i = data.length - 1; i >= 0; i--) {
      final d = data[i];
      if (d.alert && d.kind == LollipopKind.value && d.value != null) return i;
    }
    return null;
  }

  /// Подписываемые точки: все тревожные, если их не больше 12; иначе 5
  /// самых больших по модулю — остальное в подсказке и таблице.
  static List<int> labelled(List<LollipopDatum> data) {
    final alerts = <int>[
      for (var i = 0; i < data.length; i++)
        if (data[i].alert &&
            data[i].kind == LollipopKind.value &&
            data[i].value != null)
          i,
    ];
    if (alerts.length <= 12) return alerts;
    alerts.sort((a, b) => data[b].value!.abs().compareTo(data[a].value!.abs()));
    return alerts.take(5).toList()..sort();
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final alert = alertColor ?? p.badText;
    final fmt =
        valueFormat ??
        (num v) => v > 0 ? '+${chartCompact(v)}' : chartCompact(v);
    final alerts = data.where((d) => d.alert).length;
    final unknown = data.where((d) => d.kind == LollipopKind.unknown).length;
    return _SlotFrame(
      labels: <String>[for (final d in data) d.label],
      scale: scaleOf(data),
      height: height,
      minSlot: minSlot,
      axisFormat: axisFormat,
      tipOf: tipOf,
      onTap: onTap,
      // Открыть на последней тревожной смене. Раньше график открывался на
      // последних сменах, и единственная смена с недостачей могла остаться
      // за левым краем — а легенда обещала красную точку.
      focus: lastAlert(data),
      valueLabels: <SlotLabel>[
        for (final i in labelled(data))
          SlotLabel(
            i,
            data[i].value!,
            fmt(data[i].value!),
            icon: Icons.error_rounded,
            iconColor: alert,
          ),
      ],
      semanticLabel:
          semanticLabel ??
          'Точек: ${data.length}; с расхождением: $alerts'
              '${unknown > 0 ? '; не пересчитано: $unknown' : ''}'
              '. Все значения — в таблице.',
      painter: (geo, pal) =>
          _LollipopPainter(geo: geo, data: data, alert: alert, palette: pal),
    );
  }
}

class _LollipopPainter extends CustomPainter {
  _LollipopPainter({
    required this.geo,
    required this.data,
    required this.alert,
    required this.palette,
  });

  final SlotGeometry geo;
  final List<LollipopDatum> data;
  final Color alert;
  final ChartPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    _grid(canvas, geo, p);
    _zero(canvas, geo, p);
    final zy = geo.y(0);
    for (var i = 0; i < data.length; i++) {
      final d = data[i];
      final x = geo.x(i);
      switch (d.kind) {
        case LollipopKind.none:
          continue;
        case LollipopKind.unknown:
          paintChartRing(canvas, Offset(x, zy), p.muted, p);
        case LollipopKind.value:
          final v = d.value;
          if (v == null) {
            paintChartRing(canvas, Offset(x, zy), p.muted, p);
            continue;
          }
          final color = d.alert ? alert : p.muted;
          final y = geo.y(v);
          if ((y - zy).abs() > 1) {
            canvas.drawLine(
              Offset(x, zy),
              Offset(x, y),
              Paint()
                ..color = color
                ..strokeWidth = 2,
            );
          }
          paintChartDot(canvas, Offset(x, y), color, p);
      }
    }
  }

  @override
  bool shouldRepaint(_LollipopPainter old) =>
      old.data != data ||
      old.geo.slot != geo.slot ||
      old.geo.plotHeight != geo.plotHeight ||
      old.alert != alert ||
      old.palette != palette;
}
