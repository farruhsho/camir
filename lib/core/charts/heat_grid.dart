import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart' show ChartTip, ChartTooltipBox, paintUnknownHatch;
import 'chart_palette.dart';
import 'chart_text.dart';

/// Значение клетки тепловой карты. Клетки нет (`null` в сетке) — данных нет
/// вовсе («услуг не было»): пустая клетка. Клетка с `value == null` —
/// НЕИЗВЕСТНО (раздел не загрузился): штриховка и «—».
@immutable
class HeatCell {
  const HeatCell(this.value, {this.text, this.tip});

  final num? value;

  /// Подпись в клетке; `null` — сокращённое значение.
  final String? text;

  /// Подсказка при наведении (долгом нажатии); `null` — без подсказки.
  final ChartTip? tip;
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

  /// Наименьшая ширина клетки. Фактическая — не уже самой широкой подписи
  /// клетки с полями ([cellPadding] с каждой стороны), см. [cellWidthFor].
  final double minCellWidth;
  final void Function(int row, int column)? onTap;
  final String? semanticLabel;

  /// Поле подписи внутри клетки с каждой стороны.
  static const double cellPadding = 4;

  /// Стиль числа в клетке.
  static TextStyle cellStyle(Color color) =>
      ChartText.body(12, color: color, weight: FontWeight.w700, tabular: true);

  /// Ширина клетки: не меньше [minCell] и не меньше самой широкой подписи
  /// из [labels] плюс поля.
  ///
  /// Раньше ширина клетки была долей экрана (но не меньше 56 px), и на
  /// телефоне сокращённые суммы обрезались многоточием — «215 т…», «98,4 …»:
  /// число в клетке переставало быть числом. Теперь ширину задаёт самая
  /// широкая подпись, а карта, если не помещается, листается вбок.
  ///
  /// [inherited] — стиль окружения (`DefaultTextStyle`): Text наследует его
  /// (у Material — межбуквенный 0,25), и замер без него был бы уже, чем
  /// нарисованная подпись.
  static double cellWidthFor(
    Iterable<String> labels, {
    required double minCell,
    TextScaler textScaler = TextScaler.noScaling,
    TextStyle? inherited,
  }) {
    var widest = 0.0;
    final own = cellStyle(const Color(0xFF000000));
    final style = inherited == null ? own : inherited.merge(own);
    for (final t in labels) {
      final tp = TextPainter(
        text: TextSpan(text: t, style: style),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      widest = math.max(widest, tp.width);
      tp.dispose();
    }
    // +2: запас на округление ширины глифов при отрисовке.
    return math.max(minCell, widest.ceilToDouble() + cellPadding * 2 + 2);
  }

  /// Подпись клетки — та же, что рисуется.
  String _label(HeatCell c) => c.text ?? format(c.value!);

  /// Стиль заголовка колонки.
  static TextStyle headStyle(Color color) =>
      ChartText.body(11, color: color, weight: FontWeight.w600);

  /// Наибольшее слово заголовков колонок: клетка не уже его, иначе
  /// заголовок переносился ПОСРЕДИ слова («Консульта / ция»). Потолок
  /// [maxHeaderWord] — чтобы одно длинное слово не раздувало всю карту
  /// (оно тогда сокращается многоточием, как и раньше).
  static const double maxHeaderWord = 140;

  static double headerWordWidth(
    Iterable<String> columns, {
    TextScaler textScaler = TextScaler.noScaling,
    TextStyle? inherited,
  }) {
    final own = headStyle(const Color(0xFF000000));
    final style = inherited == null ? own : inherited.merge(own);
    var widest = 0.0;
    for (final c in columns) {
      for (final w in c.split(RegExp(r'\s+'))) {
        if (w.isEmpty) continue;
        final tp = TextPainter(
          text: TextSpan(text: w, style: style),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        widest = math.max(widest, tp.width);
        tp.dispose();
      }
    }
    return math.min(maxHeaderWord, widest.ceilToDouble() + 2);
  }

  /// Стиль подписи строки.
  static TextStyle rowStyle(Color color) => ChartText.body(12.5, color: color);

  /// Наибольшее слово подписей строк — подпись строки не уже его (но не
  /// шире [maxHeaderWord]), иначе она переносилась ПОСРЕДИ слова.
  ///
  /// Раньше так поправили только заголовки колонок: на телефоне (104 px)
  /// строка «Капельница (гепатопротектор)» рвалась «Капельница (ге /
  /// патопротектор)».
  static double rowWordWidth(
    Iterable<String> rows, {
    TextScaler textScaler = TextScaler.noScaling,
    TextStyle? inherited,
  }) {
    var widest = 0.0;
    for (final r in rows) {
      widest = math.max(
        widest,
        rowLongestWord(r, textScaler: textScaler, inherited: inherited),
      );
    }
    return math.min(maxHeaderWord, widest);
  }

  /// Самое длинное слово одной подписи строки (+2 px запаса), без потолка.
  static double rowLongestWord(
    String row, {
    TextScaler textScaler = TextScaler.noScaling,
    TextStyle? inherited,
  }) {
    final own = rowStyle(const Color(0xFF000000));
    final style = inherited == null ? own : inherited.merge(own);
    var widest = 0.0;
    for (final w in row.split(RegExp(r'\s+'))) {
      if (w.isEmpty) continue;
      final tp = TextPainter(
        text: TextSpan(text: w, style: style),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      widest = math.max(widest, tp.width);
      tp.dispose();
    }
    return widest.ceilToDouble() + 2;
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    num max = 0;
    for (final r in cells) {
      for (final c in r) {
        if (c?.value != null) max = math.max(max, c!.value!);
      }
    }
    final head = headStyle(p.sub);
    final scaler = MediaQuery.textScalerOf(context);
    final inherited = DefaultTextStyle.of(context).style;
    final minCell = math.max(
      cellWidthFor(
        <String>[
          for (final r in cells)
            for (final c in r)
              if (c?.value != null) _label(c!),
        ],
        minCell: minCellWidth,
        textScaler: scaler,
        inherited: inherited,
      ),
      headerWordWidth(columns, textScaler: scaler, inherited: inherited),
    );
    final words = <double>[
      for (final r in rows)
        rowLongestWord(r, textScaler: scaler, inherited: inherited),
    ];
    final labelW = math.max(
      rowLabelWidth,
      math.min(maxHeaderWord, words.fold<double>(0, math.max)),
    );
    final grid = LayoutBuilder(
      builder: (context, box) {
        final need = labelW + columns.length * (minCell + 3);
        final width = math.max(need, box.maxWidth);
        final cellW = (width - labelW) / math.max(1, columns.length) - 3;
        final table = SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(width: labelW),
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
                        style: head,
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
                        width: labelW,
                        // Слово шире подписи (потолок [maxHeaderWord]) —
                        // одной строкой с многоточием. Раньше и такая
                        // подпись шла в две строки и рвалась ПОСРЕДИ слова:
                        // «Эзофагогастрод / уоденоскопия», а при крупном
                        // шрифте — «Фиброэластомет / рия печени». Полное
                        // название — в подсказке клетки и в таблице.
                        child: words[r] > labelW
                            ? Text(
                                rows[r],
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: rowStyle(p.ink),
                              )
                            : Text(
                                rows[r],
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: rowStyle(p.ink),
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
        padding: const EdgeInsets.symmetric(horizontal: cellPadding),
        decoration: BoxDecoration(
          color: cell.value! <= 0 ? null : p.heat[step],
          borderRadius: BorderRadius.circular(6),
          border: cell.value! <= 0 ? Border.all(color: p.grid) : null,
        ),
        child: Text(
          _label(cell),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: cellStyle(cell.value! <= 0 ? p.sub : p.heatText(step)),
        ),
      );
    }
    // Подсказка клетки (наведение, долгое нажатие на телефоне) — как у
    // расходящихся полос. Раньше у клетки её не было: «сколько услуг и по
    // какой цене» на карте сумм узнавалось только из таблицы.
    final tip = cell?.tip;
    if (tip != null) {
      box = Tooltip(
        richMessage: WidgetSpan(child: ChartTooltipBox(tip: tip)),
        decoration: const BoxDecoration(),
        padding: EdgeInsets.zero,
        preferBelow: false,
        waitDuration: const Duration(milliseconds: 250),
        child: box,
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
  void paint(Canvas canvas, Size size) => paintUnknownHatch(
    canvas,
    RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
    p,
    stripe: p.unknownStripe.withValues(alpha: 0.5),
  );

  @override
  bool shouldRepaint(_UnknownCellPainter old) => old.p != p;
}
