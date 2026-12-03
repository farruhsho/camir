import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart'
    show
        ChartBound,
        chartBoundWord,
        paintBoundHatch,
        paintMoveHatch,
        paintUnknownHatch;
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
    this.bound,
  });

  final String label;

  /// Величина. У [WaterfallKind.inflow] и [WaterfallKind.outflow] —
  /// положительная (направление задаёт вид; отрицательный уход — приход,
  /// «+200», и полоса идёт вправо), у [WaterfallKind.move] и
  /// [WaterfallKind.saldo] — со знаком. `null` — неизвестно: штриховка и
  /// «—», и всё после него в мосте тоже неизвестно.
  final num? value;
  final WaterfallKind kind;

  /// Свой цвет шага (возвраты — нейтральный, расходы — терракота).
  final Color? color;
  final String? note;

  /// Величина — граница: «не менее» (расходники, у части позиций нормы нет
  /// цены) или «не более» (вклад при таких расходниках). Полоса — штриховкой
  /// своего цвета ([paintBoundHatch]), число — со словом. `null` — точно.
  ///
  /// Положение шагов после границы считается от её числа: мост рисует
  /// ту же арифметику, что таблица («не более» вклада = выручка − «не
  /// менее» расходников).
  final ChartBound? bound;
}

/// Подпись величины шага [s] — та же у строки моста и в шапке панели.
///
/// * пришло — «58 500»; ушло — «−1 360»; перемещение и итог — со знаком;
/// * граница — словом у числа: «не менее 1 360» у ухода (величина без
///   минуса — направление показывает сторона, как у расходящихся полос),
///   «не более 46 190» / «не более −500» у итога;
/// * неизвестно — «—».
String waterfallValueText(WaterfallStep s, String Function(num v) format) {
  final v = s.value;
  if (v == null) return '—';
  String signed(num x) =>
      x > 0 ? '+${format(x)}' : (x < 0 ? '−${format(-x)}' : format(0));
  final b = s.bound;
  if (b != null) {
    final word = chartBoundWord(b);
    return switch (s.kind) {
      WaterfallKind.inflow || WaterfallKind.outflow => '$word ${format(v)}',
      _ => '$word ${v < 0 ? '−${format(-v)}' : format(v)}',
    };
  }
  return switch (s.kind) {
    WaterfallKind.inflow => format(v),
    // Уход с минусом — это приход: процент врачам за период уходит в минус,
    // когда возвраты прошлых чеков вернули больше процента, чем начислено.
    // Раньше печаталось «−−200»: свой минус перед уже отрицательным числом.
    WaterfallKind.outflow =>
      v == 0 ? format(0) : (v < 0 ? '+${format(-v)}' : '−${format(v)}'),
    WaterfallKind.move ||
    WaterfallKind.signed ||
    WaterfallKind.saldo => signed(v),
  };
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
    this.showAfterUnknown = false,
    this.stackBound = false,
  });

  /// Узкая карточка (телефон): слово границы — мелко НАД числом («не более»
  /// / «289 833»), подписи шагов — не шире 120 px. Иначе «не более 289 833»
  /// одной строкой занимало треть карточки, и полосе не оставалось места.
  ///
  /// Не замером ширины: мост стоит и внутри `IntrinsicHeight` (старые
  /// «Отчёты»), а `LayoutBuilder` высоту заранее не отдаёт — экран падал.
  final bool stackBound;

  final List<WaterfallStep> steps;

  /// После неизвестного шага показывать ЧИСЛА известных шагов (без полосы:
  /// где она начиналась бы, неизвестно). По умолчанию — «—» до конца, как
  /// у моста движения денег.
  ///
  /// ЗАЧЕМ. В мосте вклада расходники бывают неизвестны (модуль норм
  /// выключен), а процент врачам при этом посчитан. «—» у процента сказал
  /// бы, что его не знают, — неправда, которая прячет известную сумму.
  final bool showAfterUnknown;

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
    // (шаг, подпись, начало, конец, без полосы — известен, но после «—»).
    final laid = <(WaterfallStep, String, double?, double?, bool)>[];
    for (final s in steps) {
      final v = s.value;
      double? from, to;
      var text = waterfallValueText(s, format);
      var orphan = false;
      if (v == null || broken) {
        // Итог после неизвестного шага — тоже неизвестен (он из них), а
        // промежуточная известная величина — только числом, без полосы.
        orphan =
            v != null &&
            broken &&
            showAfterUnknown &&
            s.kind != WaterfallKind.saldo;
        broken = true;
        if (!orphan) text = '—';
      } else {
        switch (s.kind) {
          case WaterfallKind.inflow:
            from = frac(acc).toDouble();
            acc += v;
            to = frac(acc).toDouble();
          case WaterfallKind.outflow:
            from = frac(acc).toDouble();
            acc -= v;
            to = frac(acc).toDouble();
          case WaterfallKind.move:
          case WaterfallKind.signed:
            from = frac(acc).toDouble();
            acc += v;
            to = frac(acc).toDouble();
          case WaterfallKind.saldo:
            from = frac(0).toDouble();
            to = frac(v).toDouble();
        }
      }
      laid.add((s, text, from, to, orphan));
    }
    // Колонка чисел — по самой широкой подписи: «не более 46 190» не
    // помещалась в прежние 78 px и уезжала на полосу.
    final numberStyle = DefaultTextStyle.of(context).style.merge(
      ChartText.number(12.5, color: p.ink, weight: FontWeight.w700),
    );
    final wordStyle = DefaultTextStyle.of(context).style.merge(_wordStyle(p));
    double widthOf(String t, TextStyle style) {
      final tp = TextPainter(
        text: TextSpan(text: t, style: style),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final w = tp.width.ceilToDouble() + 2;
      tp.dispose();
      return w;
    }

    var valueWidth = 78.0;
    for (final (s, text, _, _, _) in laid) {
      final (word, number) = _split(s, text);
      valueWidth = math.max(
        valueWidth,
        word == null
            ? widthOf(text, numberStyle)
            : math.max(widthOf(word, wordStyle), widthOf(number, numberStyle)),
      );
    }
    // Колонка подписей — по самой длинной подписи (не уже [labelWidth], не
    // шире 150 px): «Процент врачам» в 104 px ломалось на две строки, и
    // шаг моста выглядел выше соседних.
    final labelStyle = DefaultTextStyle.of(
      context,
    ).style.merge(ChartText.body(12.5, color: p.sub));
    var labelW = labelWidth;
    for (final s in steps) {
      final tp = TextPainter(
        text: TextSpan(
          text: s.label,
          style: s.kind == WaterfallKind.saldo
              ? labelStyle.merge(
                  ChartText.body(12.5, color: p.ink, weight: FontWeight.w700),
                )
              : labelStyle,
        ),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      labelW = math.max(
        labelW,
        math.min(stackBound ? 120.0 : 150.0, tp.width.ceilToDouble() + 2),
      );
      tp.dispose();
    }
    List<Widget> rowsFor(double lw, double vw) => <Widget>[
      for (final (s, text, from, to, orphan) in laid)
        _row(
          p,
          s,
          text,
          from,
          to,
          s.color ??
              switch (s.kind) {
                WaterfallKind.inflow => p.income,
                WaterfallKind.outflow => p.expense,
                WaterfallKind.move || WaterfallKind.signed => p.muted,
                WaterfallKind.saldo => p.saldo,
              },
          unknown: from == null && !orphan,
          orphan: orphan,
          valueWidth: vw,
          labelW: lw,
        ),
    ];
    return Semantics(
      container: true,
      label:
          semanticLabel ??
          steps
              .map(
                (s) =>
                    '${s.label}: ${s.value == null ? 'не посчитано' : waterfallValueText(s, format)}',
              )
              .join('; '),
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rowsFor(labelW, valueWidth),
        ),
      ),
    );
  }

  static TextStyle _wordStyle(ChartPalette p) =>
      ChartText.body(11, color: p.sub, weight: FontWeight.w600);

  /// (слово границы, число) — при [stackBound] у шага-границы; иначе
  /// (`null`, вся подпись).
  (String?, String) _split(WaterfallStep s, String text) {
    final b = s.bound;
    if (!stackBound || b == null || s.value == null) return (null, text);
    final word = chartBoundWord(b);
    return text.startsWith('$word ')
        ? (word, text.substring(word.length + 1))
        : (null, text);
  }

  Widget _row(
    ChartPalette p,
    WaterfallStep s,
    String text,
    double? from,
    double? to,
    Color color, {
    required bool unknown,
    bool orphan = false,
    double valueWidth = 78,
    double? labelW,
  }) {
    final (word, number) = _split(s, text);
    final numberText = Text(
      number,
      textAlign: TextAlign.right,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.visible,
      style: ChartText.number(
        12.5,
        color: unknown ? p.muted : p.ink,
        weight: FontWeight.w700,
      ),
    );
    final saldo = s.kind == WaterfallKind.saldo;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: labelW ?? labelWidth,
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
              child: orphan
                  ? null
                  : CustomPaint(
                      painter: _StepPainter(
                        from: from,
                        to: to,
                        color: color,
                        move: s.kind == WaterfallKind.move,
                        bound: s.bound != null,
                        palette: p,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: valueWidth,
            child: word == null
                ? numberText
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        word,
                        maxLines: 1,
                        softWrap: false,
                        style: _wordStyle(p),
                      ),
                      numberText,
                    ],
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
    this.bound = false,
  });

  final double? from;
  final double? to;
  final Color color;
  final bool move;

  /// Величина — граница: штриховка своего цвета с рамкой.
  final bool bound;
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
    } else if (bound) {
      paintBoundHatch(canvas, rrect, p, color);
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
      old.bound != bound ||
      old.palette != palette;
}
