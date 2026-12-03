import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Панель малых графиков: одна сущность (клиника) и её значения по слотам
/// времени — одни и те же слоты у всех панелей.
@immutable
class SmallMultiplePanel {
  const SmallMultiplePanel({
    required this.label,
    required this.values,
    this.partial = const <int>{},
  });

  final String label;

  /// Значения по слотам (≥ 0). `null` — НЕИЗВЕСТНО (не загрузилось):
  /// штриховка у нуля, а не пустое место, которое читалось бы как ноль.
  final List<num?> values;

  /// Слоты, где значение — нижняя граница («не менее»): часть свёрнутого в
  /// «Прочие» не загрузилась. Известное рисуется, сверху — колпачок
  /// штриховки.
  final Set<int> partial;

  /// Всё неизвестно — итог «—».
  bool get allUnknown => values.isNotEmpty && values.every((v) => v == null);

  /// Есть неизвестное — итог «не менее».
  bool get incomplete => values.contains(null) || partial.isNotEmpty;

  /// Сумма известных значений — итог в заголовке панели. Та же, что в
  /// таблице: график своей формулы денег не добавляет.
  num get knownTotal => values.fold<num>(0, (s, v) => s + (v ?? 0));
}

/// Первые панели и «Прочие» из остальных.
@immutable
class SmallMultiplesFold {
  const SmallMultiplesFold(this.shown, this.others, this.othersCount);

  final List<SmallMultiplePanel> shown;

  /// «Прочие (N)»: по слотам — сумма свёрнутых; `null` — свёртки нет.
  final SmallMultiplePanel? others;
  final int othersCount;
}

/// Свёртка: первые [topN] панелей и «Прочие (N)» из остальных. Слот
/// «Прочих» — сумма известных; все свёрнутые неизвестны — `null`; часть
/// неизвестна — сумма известных и слот в [SmallMultiplePanel.partial]
/// («не менее»). Хвост из одной панели не сворачивается — как у рейтинга.
SmallMultiplesFold foldSmallMultiples(
  List<SmallMultiplePanel> panels,
  int topN, {
  String othersLabel = 'Прочие',
}) {
  if (panels.length <= topN + 1) {
    return SmallMultiplesFold(List<SmallMultiplePanel>.of(panels), null, 0);
  }
  final tail = panels.skip(topN).toList();
  final n = tail.fold<int>(0, (m, t) => math.max(m, t.values.length));
  final values = <num?>[];
  final partial = <int>{};
  for (var i = 0; i < n; i++) {
    num sum = 0;
    var known = 0, unknown = 0;
    var part = false;
    for (final t in tail) {
      if (i >= t.values.length) continue;
      final v = t.values[i];
      if (v == null) {
        unknown++;
      } else {
        known++;
        sum += v;
      }
      if (t.partial.contains(i)) part = true;
    }
    if (known == 0 && unknown > 0) {
      values.add(null);
    } else {
      values.add(sum);
      if (unknown > 0 || part) partial.add(i);
    }
  }
  return SmallMultiplesFold(
    panels.take(topN).toList(),
    SmallMultiplePanel(
      label: '$othersLabel (${tail.length})',
      values: values,
      partial: partial,
    ),
    tail.length,
  );
}

/// Вид метки слота.
enum SmallMarkKind { solid, running, unknown }

/// Прямоугольник метки слота [slot] в координатах панели.
@immutable
class SmallMark {
  const SmallMark(this.slot, this.rect, this.kind, {this.roundEnd = false});

  final int slot;
  final Rect rect;
  final SmallMarkKind kind;

  /// Скруглённый верх (конец данных).
  final bool roundEnd;
}

/// Метки одной панели на ОБЩЕЙ шкале [scale] — чистое вычисление: по нему
/// рисует painter и по нему тест проверяет, что `null` не нарисован нулём.
///
/// `null` — штриховка 8 px у нуля; «ещё идёт» ([running]) — столбец
/// штриховкой; «не менее» ([partial]) — известное и колпачок штриховки над
/// ним; ноль — ничего.
List<SmallMark> smallMultipleMarks({
  required List<num?> values,
  required Size size,
  required ChartScale scale,
  Set<int> partial = const <int>{},
  Set<int> running = const <int>{},
}) {
  const stubH = 8.0, capH = 6.0, gap = 2.0, maxBar = 14.0;
  final n = math.max(values.length, 1);
  final slot = size.width / n;
  final bar = math.min(maxBar, math.max(2.0, slot * 0.62));
  final base = size.height;
  double y(num v) => size.height * (1 - scale.frac(v));
  final out = <SmallMark>[];
  for (var i = 0; i < values.length; i++) {
    final left = slot * i + (slot - bar) / 2;
    final v = values[i];
    if (v == null || (v <= 0 && partial.contains(i))) {
      out.add(
        SmallMark(
          i,
          Rect.fromLTWH(left, base - stubH, bar, stubH),
          SmallMarkKind.unknown,
        ),
      );
      continue;
    }
    if (v <= 0) continue;
    var top = y(v);
    if (base - top < 1.5) top = base - 1.5;
    final lower = partial.contains(i);
    out.add(
      SmallMark(
        i,
        Rect.fromLTRB(left, top, left + bar, base),
        running.contains(i) ? SmallMarkKind.running : SmallMarkKind.solid,
        roundEnd: !lower,
      ),
    );
    if (lower) {
      final b = top - gap;
      out.add(
        SmallMark(
          i,
          Rect.fromLTRB(left, b - capH, left + bar, b),
          SmallMarkKind.unknown,
        ),
      );
    }
  }
  return out;
}

/// Малые графики: сетка мини-столбцов, по панели на сущность (клинику), на
/// ОДНОЙ шкале у всех панелей — и это сказано словами над сеткой. Первые
/// [topN] панелей и «Прочие (N)» серым; в заголовке панели — её итог
/// («не менее …» при неизвестном, «—» если неизвестно всё). На телефоне —
/// одна колонка панелей.
///
/// Своя шкала у каждой панели сделала бы маленькую клинику «такой же», как
/// большую: высоты сравнивались бы между панелями и врали. Поэтому шкала
/// общая, а отдельные числа — в заголовке, подсказке таблицы и самой
/// таблице.
///
/// `ColumnChart` не годится: его шкала всегда по своим данным, общей
/// верхней границы ему не задать.
class SmallMultiples extends StatelessWidget {
  const SmallMultiples({
    super.key,
    required this.panels,
    required this.slotLabels,
    required this.color,
    this.running = const <int>{},
    this.topN = 5,
    this.format = chartMoney,
    this.axisFormat = chartAxisCompact,
    this.unit = 'сом',
    this.panelHeight = 96,
    this.minPanelWidth = 260,
    this.showLegend = true,
    this.runningLabel = 'Ещё идёт',
    this.unknownLabel = 'Не посчитано — не ноль',
    this.onTap,
    this.semanticLabel,
  });

  /// Панели в порядке показа (обычно по убыванию итога) — порядок задаёт
  /// вызывающий; свёртка берёт первые [topN].
  final List<SmallMultiplePanel> panels;

  /// Подписи слотов (общие): на панели — первая и последняя.
  final List<String> slotLabels;

  /// Цвет столбцов (у «Прочих» — серый палитры).
  final Color color;

  /// Слоты «ещё идёт» (сегодня, текущая неделя) — штриховка.
  final Set<int> running;
  final int topN;

  /// Итог в заголовке панели.
  final String Function(num v) format;

  /// Шкала словами.
  final String Function(num v) axisFormat;

  /// Единица шкалы («сом»; пусто — для количеств).
  final String unit;
  final double panelHeight;
  final double minPanelWidth;

  /// Своя легенда состояний (штриховки). Внутри `ChartCard` — `false` и
  /// [legendItems] в карточку.
  final bool showLegend;
  final String runningLabel;
  final String unknownLabel;

  /// Нажатие на панель: индекс в [panels]. «Прочие» не нажимаются.
  final void Function(int index)? onTap;
  final String? semanticLabel;

  /// Ширина, уже которой панели идут в одну колонку.
  static const double narrowWidth = 560;

  /// Общая шкала панелей: от нуля до наибольшего известного значения.
  static ChartScale sharedScale(Iterable<SmallMultiplePanel> panels) {
    num hi = 0;
    for (final p in panels) {
      for (final v in p.values) {
        if (v != null) hi = math.max(hi, v);
      }
    }
    return ChartScale.of(0, hi, ticks: 3);
  }

  /// Шкала словами — над сеткой.
  static String scaleCaption(
    ChartScale scale, {
    String Function(num v) axisFormat = chartAxisCompact,
    String unit = 'сом',
  }) {
    if (scale.isEmpty) return 'Шкала у всех одна; известных значений нет.';
    final u = unit.isEmpty ? '' : ' $unit';
    return 'Шкала у всех одна: от 0 до ${axisFormat(scale.max)}$u, '
        'линии — через ${axisFormat(scale.step)}$u.';
  }

  /// Пункты легенды: только состояния, которые есть на панелях (ряд один,
  /// его называет заголовок карточки).
  static List<ChartLegendItem> legendItems({
    required List<SmallMultiplePanel> panels,
    required Color color,
    Set<int> running = const <int>{},
    String runningLabel = 'Ещё идёт',
    String unknownLabel = 'Не посчитано — не ноль',
    ChartPalette? palette,
  }) {
    final anyRunning = panels.any(
      (p) => running.any(
        (i) => i < p.values.length && p.values[i] != null && p.values[i]! > 0,
      ),
    );
    final anyUnknown = panels.any((p) => p.incomplete);
    return <ChartLegendItem>[
      if (anyRunning)
        ChartLegendItem(runningLabel, color, kind: ChartLegendKind.running),
      if (anyUnknown)
        ChartLegendItem(
          unknownLabel,
          // Палитры темы, а не светлая константа.
          palette?.unknownStripe ?? ChartHex.unknownStripe,
          kind: ChartLegendKind.unknown,
        ),
    ];
  }

  String _total(SmallMultiplePanel p) {
    if (p.allUnknown) return '—';
    return '${p.incomplete ? 'не менее ' : ''}${format(p.knownTotal)}';
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final fold = foldSmallMultiples(panels, topN);
    final all = <SmallMultiplePanel>[...fold.shown, ?fold.others];
    final scale = sharedScale(all);
    final caption = scaleCaption(scale, axisFormat: axisFormat, unit: unit);
    final legend = showLegend
        ? legendItems(
            panels: all,
            color: color,
            running: running,
            runningLabel: runningLabel,
            unknownLabel: unknownLabel,
            palette: p,
          )
        : const <ChartLegendItem>[];
    final label =
        semanticLabel ??
        'Малые графики: панелей ${all.length}. $caption '
            '${all.map((x) => '${x.label} — ${x.allUnknown ? 'не посчитано' : _total(x)}').join('; ')}.';
    return Semantics(
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) {
            const gapX = 16.0;
            final narrow = c.maxWidth < narrowWidth;
            final cols = narrow
                ? 1
                : ((c.maxWidth + gapX) / (minPanelWidth + gapX)).floor().clamp(
                    1,
                    3,
                  );
            final panelW = (c.maxWidth - gapX * (cols - 1)) / cols;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (legend.isNotEmpty) ...[
                  ChartLegend(items: legend, compact: narrow),
                  const SizedBox(height: 8),
                ],
                Text(caption, style: ChartText.body(12, color: p.sub)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: gapX,
                  runSpacing: 18,
                  children: [
                    for (var i = 0; i < fold.shown.length; i++)
                      SizedBox(
                        width: panelW,
                        child: _panel(p, fold.shown[i], i, color, scale),
                      ),
                    if (fold.others != null)
                      SizedBox(
                        width: panelW,
                        child: _panel(p, fold.others!, null, p.other, scale),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _panel(
    ChartPalette p,
    SmallMultiplePanel panel,
    int? index,
    Color c,
    ChartScale scale,
  ) {
    final xStyle = ChartText.body(10, color: p.sub, tabular: true);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                panel.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ChartText.body(
                  13,
                  color: index == null ? p.sub : p.ink,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(_total(panel), style: ChartText.number(13, color: p.ink)),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: panelHeight,
          child: CustomPaint(
            painter: _SmallPanelPainter(
              values: panel.values,
              partial: panel.partial,
              running: running,
              scale: scale,
              color: c,
              palette: p,
            ),
          ),
        ),
        const SizedBox(height: 4),
        if (slotLabels.isNotEmpty)
          Row(
            children: [
              Text(slotLabels.first, style: xStyle),
              const Spacer(),
              if (slotLabels.length > 1) Text(slotLabels.last, style: xStyle),
            ],
          ),
      ],
    );
    if (index == null || onTap == null) return body;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onTap!(index),
        child: body,
      ),
    );
  }
}

class _SmallPanelPainter extends CustomPainter {
  _SmallPanelPainter({
    required this.values,
    required this.partial,
    required this.running,
    required this.scale,
    required this.color,
    required this.palette,
  });

  final List<num?> values;
  final Set<int> partial;
  final Set<int> running;
  final ChartScale scale;
  final Color color;
  final ChartPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    final grid = Paint()
      ..color = p.grid
      ..strokeWidth = 1;
    if (!scale.isEmpty) {
      for (final t in scale.ticks) {
        if (t == 0) continue;
        final y = (size.height * (1 - scale.frac(t))).roundToDouble() + 0.5;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
      }
    }
    for (final m in smallMultipleMarks(
      values: values,
      size: size,
      scale: scale,
      partial: partial,
      running: running,
    )) {
      switch (m.kind) {
        case SmallMarkKind.unknown:
          paintUnknownHatch(
            canvas,
            RRect.fromRectAndRadius(m.rect, const Radius.circular(2)),
            p,
          );
        case SmallMarkKind.running:
        case SmallMarkKind.solid:
          final r = Radius.circular(
            math.min(4.0, math.min(m.rect.width / 2, m.rect.height)),
          );
          final rrect = m.roundEnd
              ? RRect.fromRectAndCorners(m.rect, topLeft: r, topRight: r)
              : RRect.fromRectAndRadius(m.rect, Radius.zero);
          if (m.kind == SmallMarkKind.running) {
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
    }
    final zy = size.height.roundToDouble() - 0.5;
    canvas.drawLine(
      Offset(0, zy),
      Offset(size.width, zy),
      Paint()
        ..color = p.zero
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_SmallPanelPainter old) =>
      old.values != values ||
      old.partial != partial ||
      old.running != running ||
      old.scale != scale ||
      old.color != color ||
      old.palette != palette;
}
