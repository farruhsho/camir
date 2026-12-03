import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_palette.dart';
import 'chart_text.dart';

/// Часть целого.
@immutable
class BarSegment {
  const BarSegment(this.label, this.value, this.color, {this.text});

  final String label;

  /// `null` — неизвестно: части нет, её место не занимают соседние (ширины
  /// — от известной суммы), а под полосой это сказано словами.
  final num? value;
  final Color color;

  /// Подпись внутри блока; `null` — «доля · сумма».
  final String? text;
}

/// Полоса «целое из частей»: высокая (28 px, подписи внутри блоков, если
/// помещаются) или тонкая (8 px, без подписей). Ширины пропорциональны
/// значениям, часть с нулём не рисуется, между блоками 2 px фона.
///
/// Подпись, которая не помещается в блок, не печатается: значение остаётся
/// в легенде-строках под полосой и в таблице.
class SegmentedBar extends StatelessWidget {
  const SegmentedBar({
    super.key,
    required this.segments,
    this.tall = true,
    this.format = chartMoney,
    this.semanticLabel,
  });

  final List<BarSegment> segments;
  final bool tall;
  final String Function(num v) format;
  final String? semanticLabel;

  /// Известная сумма частей.
  static num knownTotal(List<BarSegment> s) => s.fold<num>(
    0,
    (a, b) => a + (b.value != null && b.value! > 0 ? b.value! : 0),
  );

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final total = knownTotal(segments);
    final drawn = <BarSegment>[
      for (final s in segments)
        if (s.value != null && s.value! > 0) s,
    ];
    final h = tall ? 28.0 : 8.0;
    final label =
        semanticLabel ??
        segments
            .map(
              (s) => s.value == null
                  ? '${s.label}: не посчитано'
                  : '${s.label}: ${format(s.value!)}'
                        '${total > 0 ? ', ${chartPercent(s.value! / total * 100)}' : ''}',
            )
            .join('; ');
    return Semantics(
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: SizedBox(
          height: h,
          child: LayoutBuilder(
            builder: (context, c) {
              if (drawn.isEmpty || total <= 0) {
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.track,
                    borderRadius: BorderRadius.circular(tall ? 4 : h / 2),
                  ),
                );
              }
              final gaps = (drawn.length - 1) * 2.0;
              final avail = math.max(0.0, c.maxWidth - gaps);
              final children = <Widget>[];
              for (var i = 0; i < drawn.length; i++) {
                final s = drawn[i];
                final w = avail * (s.value! / total);
                if (i > 0) children.add(const SizedBox(width: 2));
                final text =
                    s.text ??
                    '${chartPercent(s.value! / total * 100)} · ${format(s.value!)}';
                final style = ChartText.body(
                  12.5,
                  color: p.onFill(s.color),
                  weight: FontWeight.w700,
                  tabular: true,
                );
                final fits = tall && _width(text, style) + 18 <= w;
                final short = chartPercent(s.value! / total * 100);
                final fitsShort =
                    tall && !fits && _width(short, style) + 14 <= w;
                children.add(
                  Container(
                    width: w,
                    height: h,
                    alignment: Alignment.centerLeft,
                    padding: EdgeInsets.only(left: fits ? 10 : 7),
                    decoration: BoxDecoration(
                      color: s.color,
                      borderRadius: BorderRadius.circular(tall ? 4 : h / 2),
                    ),
                    child: fits || fitsShort
                        ? Text(
                            fits ? text : short,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            style: style,
                          )
                        : null,
                  ),
                );
              }
              return Row(children: children);
            },
          ),
        ),
      ),
    );
  }

  static double _width(String text, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }
}
