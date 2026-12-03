import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme/app_typography.dart';

/// Подписи и числа графиков: числа — Manrope, текст — Golos Text.
///
/// Цвет передаётся всегда явно (чернила темы), а не берётся у ряда: текст
/// цвета ряда на белом читается хуже, а для дальтоника ещё и «сливается» с
/// соседним рядом.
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
    fontVariations: _weight(weight),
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
    fontVariations: _weight(weight),
    fontFeatures: tabular
        ? const <FontFeature>[FontFeature.tabularFigures()]
        : const <FontFeature>[],
  );

  /// Заголовок карточки графика.
  static TextStyle title(double size, {required Color color}) => TextStyle(
    fontFamily: AppTypography.manrope,
    fontSize: size,
    fontWeight: FontWeight.w800,
    fontVariations: _weight(FontWeight.w800),
    color: color,
    letterSpacing: -0.02 * size,
    height: 1.2,
  );

  /// Manrope и Golos Text подключены ПЕРЕМЕННЫМИ шрифтами (один файл на
  /// все начертания): без оси `wght` движок рисует их по умолчанию тонкими,
  /// и «Manrope 800» главной цифры выходил обычным весом.
  static List<FontVariation> _weight(FontWeight w) => <FontVariation>[
    FontVariation.weight(w.value.toDouble()),
  ];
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
