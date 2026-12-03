import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart' show paintMoveHatch, paintUnknownHatch;
import 'chart_palette.dart';
import 'chart_text.dart';

/// Вид шага «моста».
enum WaterfallKind {
  /// Пришло: шаг вправо от накопленного.
  inflow,

  /// Ушло (возвраты, расходы): шаг влево.
  outflow,

  /// Перемещение (изъятия, внесения): со знаком, серой штриховкой — не
  /// доход и не расход.
  move,

  /// Изменение со знаком СПЛОШНОЙ полосой своего цвета (корректировка
  /// остатка «найдена купюра +50»): «+» — шаг вправо, «−» — влево, сумма
  /// подписана со знаком, как в таблице.
  ///
  /// ЗАЧЕМ. Корректировка — не перемещение (деньги в кассе действительно
  /// изменились), поэтому серая штриховка ей не годится. Отчёт рисовал её
  /// видом [inflow] — шаг шёл верно, но «+1 000» подписывалось «1 000», а
  /// таблица под графиком писала «+1 000».
  signed,

  /// Итог (сальдо): от нуля до своего значения.
  saldo,
}

/// Шаг «моста».
@immutable
class WaterfallStep {
  const WaterfallStep(
    this.label,
    this.value,
    this.kind, {
    this.color,
    this.note,
  });

  final String label;

  /// Величина. У [WaterfallKind.inflow] и [WaterfallKind.outflow] —
  /// положительная (направление задаёт вид), у [WaterfallKind.move] и
  /// [WaterfallKind.saldo] — со знаком. `null` — неизвестно: штриховка и
  /// «—», и всё после него в мосте тоже неизвестно.
  final num? value;
  final WaterfallKind kind;

  /// Свой цвет шага (возвраты — нейтральный, расходы — терракота).
  final Color? color;
  final String? note;
}

/// Пределы шкалы моста: от наименьшего до наибольшего накопленного. Общая
/// шкала для нескольких мостов (наличные | карта | перевод) — объединение
/// пределов, чтобы их можно было сравнивать между собой.
(num, num) waterfallDomain(List<WaterfallStep> steps) {
  num acc = 0, lo = 0, hi = 0;
  for (final s in steps) {
    final v = s.value;
    if (v == null) break;
    switch (s.kind) {
      case WaterfallKind.inflow:
        acc += v;
      case WaterfallKind.outflow:
        acc -= v;
      case WaterfallKind.move:
      case WaterfallKind.signed:
        acc += v;
      case WaterfallKind.saldo:
        lo = math.min(lo, v);
        hi = math.max(hi, v);
        continue;
    }
    lo = math.min(lo, acc);
    hi = math.max(hi, acc);
  }
  return (lo, hi);
}

/// Горизонтальный «мост»: Поступило → −Возвраты → −Расходы → ±Перемещения →
/// = Сальдо. Каждый шаг — строка: подпись, полоса от прежнего накопленного до
/// нового, сумма со знаком. Шкала общая для всех строк (и для соседних
/// мостов, если передан [domain]).
class WaterfallRows extends StatelessWidget {
  const WaterfallRows({
    super.key,
    required this.steps,
    this.domain,
    this.format = chartMoney,
    this.labelWidth = 104,
    this.semanticLabel,
  });

  final List<WaterfallStep> steps;

  /// Общая шкала (`waterfallDomain` нескольких мостов); `null` — своя.
  final (num, num)? domain;
  final String Function(num v) format;
  final double labelWidth;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final (lo0, hi0) = domain ?? waterfallDomain(steps);
    final lo = math.min(lo0, 0).toDouble();
    var hi = math.max(hi0, 0).toDouble();
    if (hi - lo <= 0) hi = lo + 1;
    double frac(num v) => (v - lo) / (hi - lo);
    num acc = 0;
    var broken = false;
    final rows = <Widget>[];
    for (final s in steps) {
      final v = s.value;
      double? from, to;
      String text;
      if (v == null || broken) {
        broken = true;
        text = '—';
      } else {
        switch (s.kind) {
          case WaterfallKind.inflow:
            from = frac(acc).toDouble();
            acc += v;
            to = frac(acc).toDouble();
            text = format(v);
          case WaterfallKind.outflow:
            from = frac(acc).toDouble();
            acc -= v;
            to = frac(acc).toDouble();
            text = v == 0 ? format(0) : '−${format(v)}';
          case WaterfallKind.move:
          case WaterfallKind.signed:
            from = frac(acc).toDouble();
            acc += v;
            to = frac(acc).toDouble();
            text = v > 0
                ? '+${format(v)}'
                : (v < 0 ? '−${format(-v)}' : format(0));
          case WaterfallKind.saldo:
            from = frac(0).toDouble();
            to = frac(v).toDouble();
            text = v > 0
                ? '+${format(v)}'
                : (v < 0 ? '−${format(-v)}' : format(0));
        }
      }
      final color =
          s.color ??
          switch (s.kind) {
            WaterfallKind.inflow => p.income,
            WaterfallKind.outflow => p.expense,
            WaterfallKind.move || WaterfallKind.signed => p.muted,
            WaterfallKind.saldo => p.saldo,
          };
      rows.add(_row(p, s, text, from, to, color, unknown: from == null));
    }
    return Semantics(
      container: true,
      label:
          semanticLabel ??
          steps
              .map(
                (s) =>
                    '${s.label}: ${s.value == null ? 'не посчитано' : format(s.value!)}',
              )
              .join('; '),
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      ),
    );
  }

  Widget _row(
    ChartPalette p,
    WaterfallStep s,
    String text,
    double? from,
    double? to,
    Color color, {
    required bool unknown,
  }) {
    final saldo = s.kind == WaterfallKind.saldo;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              s.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ChartText.body(
                12.5,
                color: saldo ? p.ink : p.sub,
                weight: saldo ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SizedBox(
              height: 16,
              child: CustomPaint(
                painter: _StepPainter(
                  from: from,
                  to: to,
                  color: color,
                  move: s.kind == WaterfallKind.move,
                  palette: p,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 78,
            child: Text(
              text,
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: ChartText.number(
                12.5,
                color: unknown ? p.muted : p.ink,
                weight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepPainter extends CustomPainter {
  _StepPainter({
    required this.from,
    required this.to,
    required this.color,
    required this.move,
    required this.palette,
  });

  final double? from;
  final double? to;
  final Color color;
  final bool move;
  final ChartPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    if (from == null || to == null) {
      paintUnknownHatch(
        canvas,
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 2, math.min(28, size.width), size.height - 4),
          const Radius.circular(3),
        ),
        p,
      );
      return;
    }
    // Ноль — это ноль: ничего не рисуется (правило набора, как у столбцов).
    // Раньше наименьшие 2 px полагались любому известному шагу, и «Расходы
    // 0» в мосте карты рисовались той же полоской, что «Возвраты −900»:
    // пустой шаг читался маленькой суммой. 2 px — только ненулевому шагу.
    if (from == to) return;
    final a = math.min(from!, to!) * size.width;
    var b = math.max(from!, to!) * size.width;
    if (b - a < 2) b = a + 2;
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTRB(a, 0, b, size.height),
      const Radius.circular(4),
    );
    if (move) {
      // Та же штриховка, что у ряда-перемещения на столбцах и в легенде
      // (`paintMoveHatch`): раньше здесь была своя копия с тем же фоном, и
      // правка одной молча расходилась бы с другой.
      paintMoveHatch(canvas, rrect, p, stripe: color);
    } else {
      canvas.drawRRect(rrect, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_StepPainter old) =>
      old.from != from ||
      old.to != to ||
      old.color != color ||
      old.move != move ||
      old.palette != palette;
}
