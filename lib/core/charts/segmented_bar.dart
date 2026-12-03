import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart' show paintMoveHatch, paintUnknownHatch;
import 'chart_palette.dart';
import 'chart_text.dart';

/// Часть целого.
@immutable
class BarSegment {
  const BarSegment(
    this.label,
    this.value,
    this.color, {
    this.text,
    this.move = false,
  });

  final String label;

  /// Перемещение (изъятия, внесения): блок серой штриховкой «моста»
  /// ([paintMoveHatch]), а не заливкой [color] — как шаг «моста» и ряд
  /// столбцов. Раньше полоса реестра красила изъятия категориальным цветом,
  /// который в соседних отчётах значил «Карта» и «Результат».
  final bool move;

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
///
/// Часть неизвестна (`null`) — в конце полосы серая штриховка с «—», а доли
/// не печатаются: раньше они считались от ИЗВЕСТНОЙ суммы, и «Наличные
/// 53 %» при неизвестной части было неправдой (от целого — меньше), а сама
/// неизвестная часть на полосе ничем не отмечалась.
class SegmentedBar extends StatelessWidget {
  const SegmentedBar({
    super.key,
    required this.segments,
    this.tall = true,
    this.format = chartMoney,
    this.semanticLabel,
    this.sharesHidden = false,
  });

  final List<BarSegment> segments;

  /// Доли не печатать: целое — нижняя граница (раздел прочитан не весь).
  ///
  /// Раньше доли прятались только при неизвестной части. При усечённых
  /// платежах суммы способов есть у всех, и полоса печатала «27 % · 2 700»
  /// от неполного целого — а таблица под ней в колонке «Доля поступлений»
  /// писала «—» и предупреждала, что по части платежей долю не посчитать:
  /// недочитанный платёж может сдвинуть её в любую сторону. То же правило,
  /// что у рейтинга ([RankedBars.sharesHidden]).
  final bool sharesHidden;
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
    final unknown = segments.any((s) => s.value == null);
    // Долей нет ни при неизвестной части, ни при неполном целом; заглушка
    // «—» — только у неизвестной части.
    final noShares = unknown || sharesHidden;
    final parts = <String>[
      for (final s in segments)
        s.value == null
            ? '${s.label}: не посчитано'
            : '${s.label}: ${format(s.value!)}'
                  '${total > 0 && !noShares ? ', ${chartPercent(s.value! / total * 100)}' : ''}',
    ];
    final label =
        semanticLabel ??
        '${parts.join('; ')}'
            '${unknown ? '. Доли не посчитаны: часть неизвестна' : (sharesHidden ? '. Доли не посчитаны: данные прочитаны не все' : '')}';
    final radius = BorderRadius.circular(tall ? 4 : h / 2);
    Widget stub(double w) => SizedBox(
      width: w,
      height: h,
      child: CustomPaint(
        painter: _UnknownPartPainter(p, radius),
        child: tall
            ? Center(
                child: Text(
                  '—',
                  style: ChartText.body(
                    12.5,
                    color: p.sub,
                    weight: FontWeight.w700,
                  ),
                ),
              )
            : null,
      ),
    );
    return Semantics(
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: SizedBox(
          height: h,
          child: LayoutBuilder(
            builder: (context, c) {
              if (drawn.isEmpty || total <= 0) {
                if (unknown) return stub(c.maxWidth);
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.track,
                    borderRadius: radius,
                  ),
                );
              }
              final stubW = unknown ? (tall ? 34.0 : 16.0) : 0.0;
              final gaps = (drawn.length - 1) * 2.0 + (unknown ? 2.0 : 0.0);
              final avail = math.max(0.0, c.maxWidth - gaps - stubW);
              final children = <Widget>[];
              for (var i = 0; i < drawn.length; i++) {
                final s = drawn[i];
                final w = avail * (s.value! / total);
                if (i > 0) children.add(const SizedBox(width: 2));
                final text =
                    s.text ??
                    (noShares
                        ? format(s.value!)
                        : '${chartPercent(s.value! / total * 100)} · '
                              '${format(s.value!)}');
                final style = ChartText.body(
                  12.5,
                  // По штриховке перемещения — чернила: фон светлый.
                  color: s.move ? p.ink : p.onFill(s.color),
                  weight: FontWeight.w700,
                  tabular: true,
                );
                final fits = tall && _width(text, style) + 18 <= w;
                final short = chartPercent(s.value! / total * 100);
                final fitsShort =
                    tall &&
                    !fits &&
                    !noShares &&
                    _width(short, style) + 14 <= w;
                final label = fits || fitsShort
                    ? Text(
                        fits ? text : short,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.clip,
                        style: style,
                      )
                    : null;
                children.add(
                  s.move
                      ? SizedBox(
                          width: w,
                          height: h,
                          child: CustomPaint(
                            painter: _MovePartPainter(p, radius),
                            child: Container(
                              alignment: Alignment.centerLeft,
                              padding: EdgeInsets.only(left: fits ? 10 : 7),
                              child: label,
                            ),
                          ),
                        )
                      : Container(
                          width: w,
                          height: h,
                          alignment: Alignment.centerLeft,
                          padding: EdgeInsets.only(left: fits ? 10 : 7),
                          decoration: BoxDecoration(
                            color: s.color,
                            borderRadius: radius,
                          ),
                          child: label,
                        ),
                );
              }
              if (unknown) {
                children
                  ..add(const SizedBox(width: 2))
                  ..add(stub(stubW));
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

/// Часть-перемещение: серая штриховка «моста».
class _MovePartPainter extends CustomPainter {
  _MovePartPainter(this.p, this.radius);

  final ChartPalette p;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) =>
      paintMoveHatch(canvas, radius.toRRect(Offset.zero & size), p);

  @override
  bool shouldRepaint(_MovePartPainter old) =>
      old.p != p || old.radius != radius;
}

/// Неизвестная часть полосы: серая штриховка по фону с рамкой — как
/// «не загрузилось» у столбцов.
class _UnknownPartPainter extends CustomPainter {
  _UnknownPartPainter(this.p, this.radius);

  final ChartPalette p;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) =>
      paintUnknownHatch(canvas, radius.toRRect(Offset.zero & size), p);

  @override
  bool shouldRepaint(_UnknownPartPainter old) =>
      old.p != p || old.radius != radius;
}
