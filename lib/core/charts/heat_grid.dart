import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Значение клетки тепловой карты. Клетки нет (`null` в сетке) — данных нет
/// вовсе («услуг не было»): пустая клетка. Клетка с `value == null` —
/// НЕИЗВЕСТНО (раздел не загрузился): штриховка и «—».
@immutable
class HeatCell {
  const HeatCell(this.value, {this.text});

  final num? value;

  /// Подпись в клетке; `null` — сокращённое значение.
  final String? text;
}

/// Ступень шкалы для значения [v] при наибольшем [max]: пять ступеней
/// одного тона, светлее — меньше.
int heatStep(num v, num max, int steps) {
  if (max <= 0 || v <= 0) return 0;
  final t = v / max;
  return math.min(steps - 1, (t * steps).ceil() - 1).clamp(0, steps - 1);
}

/// Тепловая карта: строки × колонки, один тон светлее → темнее, шкала под
/// картой «меньше … больше». Текст в клетке — тёмный на светлых ступенях и
/// светлый на самой тёмной.
class HeatGrid extends StatelessWidget {
  const HeatGrid({
    super.key,
    required this.rows,
    required this.columns,
    required this.cells,
    this.format = chartCompact,
    this.rowLabelWidth = 130,
    this.minCellWidth = 56,
    this.onTap,
    this.semanticLabel,
  });

  final List<String> rows;
  final List<String> columns;

  /// [rows.length] × [columns.length].
  final List<List<HeatCell?>> cells;
  final String Function(num v) format;
  final double rowLabelWidth;
  final double minCellWidth;
  final void Function(int row, int column)? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    num max = 0;
    for (final r in cells) {
      for (final c in r) {
        if (c?.value != null) max = math.max(max, c!.value!);
      }
    }
    final headStyle = ChartText.body(11, color: p.sub, weight: FontWeight.w600);
    final grid = LayoutBuilder(
      builder: (context, box) {
        final need = rowLabelWidth + columns.length * (minCellWidth + 3);
        final width = math.max(need, box.maxWidth);
        final cellW = (width - rowLabelWidth) / math.max(1, columns.length) - 3;
        final table = SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(width: rowLabelWidth),
                  for (final c in columns)
                    Container(
                      width: cellW,
                      margin: const EdgeInsets.only(left: 3),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        c,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: headStyle,
                      ),
                    ),
                ],
              ),
              for (var r = 0; r < rows.length; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    children: [
                      SizedBox(
                        width: rowLabelWidth,
                        child: Text(
                          rows[r],
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ChartText.body(12.5, color: p.ink),
                        ),
                      ),
                      for (var c = 0; c < columns.length; c++)
                        Padding(
                          padding: const EdgeInsets.only(left: 3),
                          child: _cell(
                            p,
                            r < cells.length && c < cells[r].length
                                ? cells[r][c]
                                : null,
                            max,
                            cellW,
                            onTap == null ? null : () => onTap!(r, c),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        );
        if (need <= box.maxWidth) return table;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: table,
        );
      },
    );
    return Semantics(
      container: true,
      label:
          semanticLabel ??
          'Тепловая карта: ${rows.length} строк × ${columns.length} колонок.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(child: grid),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('меньше', style: ChartText.body(11.5, color: p.sub)),
              const SizedBox(width: 8),
              for (final c in p.heat)
                Container(
                  width: 26,
                  height: 10,
                  margin: const EdgeInsets.only(right: 2),
                  decoration: BoxDecoration(
                    color: c,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              const SizedBox(width: 6),
              Text('больше', style: ChartText.body(11.5, color: p.sub)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cell(
    ChartPalette p,
    HeatCell? cell,
    num max,
    double w,
    VoidCallback? onTap,
  ) {
    Widget box;
    if (cell == null) {
      box = Container(
        width: w,
        height: 40,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: p.grid),
        ),
      );
    } else if (cell.value == null) {
      box = SizedBox(
        width: w,
        height: 40,
        child: CustomPaint(
          painter: _UnknownCellPainter(p),
          child: Center(
            child: Text(
              '—',
              style: ChartText.body(12, color: p.sub, weight: FontWeight.w700),
            ),
          ),
        ),
      );
    } else {
      final step = heatStep(cell.value!, max, p.heat.length);
      box = Container(
        width: w,
        height: 40,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: cell.value! <= 0 ? null : p.heat[step],
          borderRadius: BorderRadius.circular(6),
          border: cell.value! <= 0 ? Border.all(color: p.grid) : null,
        ),
        child: Text(
          cell.text ?? format(cell.value!),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ChartText.body(
            12,
            color: cell.value! <= 0 ? p.sub : p.heatText(step),
            weight: FontWeight.w700,
            tabular: true,
          ),
        ),
      );
    }
    if (onTap == null || cell == null) return box;
    return GestureDetector(onTap: onTap, child: box);
  }
}

class _UnknownCellPainter extends CustomPainter {
  _UnknownCellPainter(this.p);

  final ChartPalette p;

  @override
  void paint(Canvas canvas, Size size) => paintHatch(
    canvas,
    RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
    background: p.unknownBg,
    stripe: p.unknownStripe.withValues(alpha: 0.5),
    stripeWidth: 1.5,
    border: p.unknownStripe,
  );

  @override
  bool shouldRepaint(_UnknownCellPainter old) => old.p != p;
}
