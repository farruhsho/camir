import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../theme/app_typography.dart';

/// Подписи и числа графиков: числа — Manrope, текст — Golos Text.
///
/// Цвет передаётся всегда явно (чернила темы), а не берётся у ряда: текст
/// цвета ряда на белом читается хуже, а для дальтоника ещё и «сливается» с
/// соседним рядом.
///
/// Вес — всегда и осью `wght` ([AppTypography.weight]): шрифты переменные,
/// и без оси «Manrope 800» главной цифры выходил обычным весом. Раньше у
/// ChartText была своя копия этой функции — третье написание одного
/// правила рядом с общим.
class ChartText {
  const ChartText._();

  /// Число: Manrope 800. [tabular] — для колонок цифр и делений оси; у
  /// крупной отдельной цифры (главная плитка) — пропорциональные цифры, у
  /// табличных «121» выглядело бы разреженным.
  static TextStyle number(
    double size, {
    required Color color,
    FontWeight weight = FontWeight.w800,
    bool tabular = true,
    double? height,
  }) => TextStyle(
    fontFamily: AppTypography.manrope,
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: size >= 20 ? -0.02 * size : 0,
    fontVariations: AppTypography.weight(weight),
    fontFeatures: tabular
        ? const <FontFeature>[FontFeature.tabularFigures()]
        : const <FontFeature>[],
  );

  /// Текст: Golos Text.
  static TextStyle body(
    double size, {
    required Color color,
    FontWeight weight = FontWeight.w400,
    double? height,
    bool tabular = false,
  }) => TextStyle(
    fontFamily: AppTypography.golos,
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    fontVariations: AppTypography.weight(weight),
    fontFeatures: tabular
        ? const <FontFeature>[FontFeature.tabularFigures()]
        : const <FontFeature>[],
  );

  /// Заголовок карточки графика.
  static TextStyle title(double size, {required Color color}) => TextStyle(
    fontFamily: AppTypography.manrope,
    fontSize: size,
    fontWeight: FontWeight.w800,
    fontVariations: AppTypography.weight(FontWeight.w800),
    color: color,
    letterSpacing: -0.02 * size,
    height: 1.2,
  );
}

final NumberFormat _grouped = NumberFormat.decimalPattern('ru')
  ..maximumFractionDigits = 2;

/// Сумма полностью: «12 500», «12 500,5»; со знаком — «+1 200», «−300».
String chartMoney(num v, {bool signed = false, bool currency = false}) {
  final abs = _grouped.format(v.abs());
  final sign = v < 0 ? '−' : (signed && v > 0 ? '+' : '');
  return '$sign$abs${currency ? ' сом' : ''}';
}

/// Количество с разрядами: «1 284».
String chartCount(num v) => _grouped.format(v);

/// Сокращённо для делений оси и выборочных подписей: «0», «900», «12 тыс»,
/// «60,3 тыс», «1,5 млн». Полная сумма — в подсказке и таблице.
String chartCompact(num v) {
  final a = v.abs();
  final sign = v < 0 ? '−' : '';
  String trim(double x) {
    final s = x.toStringAsFixed(x >= 10 ? (x >= 100 ? 0 : 1) : 1);
    final t = s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
    return t.replaceAll('.', ',');
  }

  if (a >= 1000000) return '$sign${trim(a / 1000000)} млн';
  if (a >= 1000) return '$sign${trim(a / 1000)} тыс';
  return '$sign${_grouped.format(a.round() == a ? a.round() : a)}';
}

/// Подпись ДЕЛЕНИЯ оси: как [chartCompact], но без округления, которое
/// сдвигает само деление.
///
/// Шаг оси бывает 2,5 × 10ⁿ, и деление −1 250 000 подписывалось «−1,3 млн»
/// — между «−1,5 млн» и «−1 млн», на 50 000 сом мимо своей линии. Число,
/// точное в сотых долях тысячи (миллиона), но не в десятых, получает два
/// знака: «−1,25 млн», «1,75 тыс». Всё остальное — как [chartCompact]
/// («−50 тыс», «2,5 тыс», «612 тыс»), поэтому и сумма у конца полосы,
/// подписанная этим же форматом, не обрастает лишними знаками.
String chartAxisCompact(num v) {
  final a = v.abs();
  final unit = a >= 1000000 ? 1000000 : (a >= 1000 ? 1000 : 0);
  if (unit == 0) return chartCompact(v);
  final x = a / unit;
  bool exact(double y) => (y - y.roundToDouble()).abs() < 1e-6;
  if (!exact(x * 100) || exact(x * 10)) return chartCompact(v);
  final s = x.toStringAsFixed(2).replaceAll('.', ',');
  return '${v < 0 ? '−' : ''}$s ${unit == 1000000 ? 'млн' : 'тыс'}';
}

/// Процент с одним знаком: «12,5 %».
String chartPercent(double p, {bool signed = false}) {
  final s = p.abs().toStringAsFixed(p.abs() >= 10 ? 0 : 1).replaceAll('.', ',');
  final t = s.endsWith(',0') ? s.substring(0, s.length - 2) : s;
  final sign = p < 0 ? '−' : (signed && p > 0 ? '+' : '');
  return '$sign$t %';
}

/// «Красивый» шаг оси для диапазона [span] примерно на [ticks] делений:
/// 1, 2, 2.5, 5 × 10ⁿ. Без него деления были бы 3 718 и 7 436 сом.
double chartNiceStep(num span, {int ticks = 4}) {
  if (span <= 0) return 1;
  final raw = span / ticks;
  var mag = 1.0;
  while (mag * 10 <= raw) {
    mag *= 10;
  }
  while (mag > raw) {
    mag /= 10;
  }
  for (final m in <double>[1, 2, 2.5, 5, 10]) {
    if (mag * m >= raw) return mag * m;
  }
  return mag * 10;
}

/// Шкала оси: от [min] (≤ 0) до [max] (≥ 0) с «красивым» шагом.
@immutable
class ChartScale {
  const ChartScale(this.min, this.max, this.step);

  /// Шкала по данным: ноль всегда внутри. Всё нулевое — ось 0…1 (делений,
  /// кроме нуля, не подписываем: см. [ticks]).
  ///
  /// Малая величина под нулём (возвраты 2 500 при поступлениях 60 000) не
  /// растягивает ось до целого шага вниз: низ — с запасом 15 % от неё, без
  /// своего деления. Иначе треть высоты графика уходила под пустое «−20
  /// тыс».
  factory ChartScale.of(num minValue, num maxValue, {int ticks = 4}) {
    final lo = minValue < 0 ? minValue.toDouble() : 0.0;
    final hi = maxValue > 0 ? maxValue.toDouble() : 0.0;
    if (hi - lo <= 0) return const ChartScale(0, 1, 1);
    final step = chartNiceStep(hi > 0 ? hi : hi - lo, ticks: ticks);
    var top = hi > 0 ? (hi / step).ceil() * step : 0.0;
    final double bottom;
    if (lo >= 0) {
      bottom = 0;
    } else if (-lo <= step) {
      bottom = lo * 1.15;
    } else {
      bottom = (lo / step).floor() * step;
    }
    if (top <= bottom) top = bottom + step;
    return ChartScale(bottom, top, step);
  }

  final double min;
  final double max;
  final double step;

  bool get isEmpty => min == 0 && max == 1 && step == 1;

  /// Деления оси (ноль включительно).
  List<double> get ticks {
    if (isEmpty) return const <double>[0];
    final out = <double>[];
    final first = (min / step).ceil() * step;
    for (var v = first; v <= max + step / 1000; v += step) {
      out.add((v / step).round() * step);
    }
    return out;
  }

  /// Доля высоты от низа для значения [v].
  double frac(num v) => max == min ? 0 : (v - min) / (max - min);
}

/// Шкала столбчатого графика: не больше [maxTicks] делений.
///
/// [ChartScale.of] берёт шаг от ВЕРХНЕЙ части: при приходе 20 тыс и
/// расходе 140 тыс шаг выходил 5 тыс и делений — 33; на телефоне «−100
/// тыс», «−140 тыс» лезли друг на друга и в область рисования. Если делений
/// больше [maxTicks], шаг берётся от всего размаха — ноль остаётся делением.
///
/// Раньше жила в `column_chart.dart`, и графики уровней импортировали её
/// оттуда; это общая шкала, её место — рядом с [ChartScale].
ChartScale columnScale(num lo, num hi, {int maxTicks = 8}) {
  var base = ChartScale.of(lo, hi);
  // То же правило «под нулём есть деление», что и ниже, — и для шкалы без
  // укрупнения. Раньше оно жило только в цикле: при минусе до целого шага
  // ChartScale ставил низ на lo × 1,15 без деления, и возвраты 12 тыс при
  // приходе 45 тыс (шаг 20 тыс) оставляли пятую часть графика под нулём без
  // линии и подписи. Минус меньше полушага — по-прежнему без пустого
  // деления (возвраты 2 500 при 60 тыс не тянут ось на −20 тыс).
  if (lo < 0 && -lo > base.step / 2 && !base.ticks.any((t) => t < 0)) {
    base = ChartScale(
      ((lo / base.step).floor() * base.step).toDouble(),
      base.max,
      base.step,
    );
  }
  if (base.ticks.length <= maxTicks) return base;
  final span = hi - lo;
  var out = base;
  for (var want = maxTicks - 1; want >= 2; want--) {
    final step = chartNiceStep(span, ticks: want);
    // Низ — до ближайшего деления или с запасом 10 % от данных, что ближе
    // к нулю: при изъятии 127 тыс и шаге 100 тыс низ вставал на −200 тыс,
    // и почти треть высоты пустовала.
    //
    // Но запас не должен оставлять низ БЕЗ деления: при −45 тыс и шаге
    // 50 тыс низ вставал на −49,5 тыс, первое деление было 0, и треть
    // графика под нулём на телефоне (отчёт «По клиникам» по дням) шла без
    // линии и подписи. Поэтому низ встаёт на деление, когда оно ближе
    // четверти шага от запаса, или когда иначе под нулём не было бы ни
    // одного деления при минусе больше полшага.
    final floorTick = (lo / step).floor() * step;
    final soft = lo * 1.1;
    final double bottom;
    if (lo >= 0) {
      bottom = 0;
    } else if ((soft - floorTick) <= step * 0.25 ||
        (-lo > step / 2 && soft > -step)) {
      bottom = floorTick.toDouble();
    } else {
      bottom = math.max(floorTick, soft).toDouble();
    }
    var top = hi > 0 ? (hi / step).ceil() * step : 0.0;
    if (top <= bottom) top = bottom + step;
    out = ChartScale(bottom, top.toDouble(), step);
    if (out.ticks.length <= maxTicks) return out;
  }
  return out;
}

/// Размер текста [text] стилем [style] так, как его нарисует `Text` в
/// [context]: стиль слит с `DefaultTextStyle` (межстрочный интервал и
/// разрядка темы), масштаб шрифта — из `MediaQuery`.
///
/// ЗАЧЕМ ОДНА ФУНКЦИЯ. Замер текста был переписан в пяти местах набора, и в
/// двух из них (графики уровней, «Результат» на «Обзоре») — без слияния со
/// стилем по умолчанию: рамки подписей выходили на треть ниже настоящих.
Size chartTextSize(BuildContext context, String text, TextStyle style) {
  final base = DefaultTextStyle.of(context);
  final tp = TextPainter(
    text: TextSpan(text: text, style: base.style.merge(style)),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    textHeightBehavior: base.textHeightBehavior,
    maxLines: 1,
  )..layout();
  final s = Size(tp.width.ceilToDouble() + 1, tp.height);
  tp.dispose();
  return s;
}

/// Ширина полосы подписей оси: самая широкая подпись деления [ticks]
/// стилем [style] (уже слитым со стилем по умолчанию) + 8 px.
///
/// Одна на столбцы, уровни и леденцы. Раньше графики уровней и «Результат»
/// на «Обзоре» брали постоянные 34/48 px: «−100 тыс» на телефоне не
/// помещалась и заходила в область рисования.
double axisGutterFor({
  required List<num> ticks,
  required TextStyle style,
  required TextScaler scaler,
  String Function(num v) axisFormat = chartAxisCompact,
  TextHeightBehavior? textHeightBehavior,
}) {
  var widest = 0.0;
  for (final t in ticks) {
    final tp = TextPainter(
      text: TextSpan(text: axisFormat(t), style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      textHeightBehavior: textHeightBehavior,
      maxLines: 1,
    )..layout();
    widest = math.max(widest, tp.width.ceilToDouble() + 1);
    tp.dispose();
  }
  return (widest + 8).ceilToDouble();
}
