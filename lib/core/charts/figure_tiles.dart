import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_palette.dart';
import 'chart_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Спарклайн
// ─────────────────────────────────────────────────────────────────────────────

/// Спарклайн: линия 2 px без осей. `null` в ряду — разрыв линии (точка не
/// посчитана), а не провал в ноль. Последняя известная точка — кружком.
class Sparkline extends StatelessWidget {
  const Sparkline({
    super.key,
    required this.values,
    required this.color,
    this.height = 36,
    this.dot = true,
  });

  final List<num?> values;
  final Color color;
  final double height;
  final bool dot;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: _SparkPainter(values, color, dot)),
    ),
  );
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.values, this.color, this.dot);

  final List<num?> values;
  final Color color;
  final bool dot;

  @override
  void paint(Canvas canvas, Size size) {
    final known = values.whereType<num>();
    if (known.isEmpty || values.length < 2) return;
    final hi = known.fold<num>(known.first, math.max);
    final lo = math.min<num>(0, known.fold<num>(known.first, math.min));
    final span = hi - lo == 0 ? 1 : hi - lo;
    double x(int i) => size.width * i / (values.length - 1);
    double y(num v) => 3 + (size.height - 6) * (1 - (v - lo) / span);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    Path? path;
    Offset? last;
    for (var i = 0; i < values.length; i++) {
      final v = values[i];
      if (v == null) {
        if (path != null) canvas.drawPath(path, paint);
        path = null;
        continue;
      }
      final o = Offset(x(i), y(v));
      if (path == null) {
        path = Path()..moveTo(o.dx, o.dy);
      } else {
        path.lineTo(o.dx, o.dy);
      }
      last = o;
    }
    if (path != null) canvas.drawPath(path, paint);
    if (dot && last != null) {
      canvas.drawCircle(last, 3.2, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.values != values || old.color != color || old.dot != dot;
}

// ─────────────────────────────────────────────────────────────────────────────
// Сравнение с прошлым
// ─────────────────────────────────────────────────────────────────────────────

/// Изменение к прошлому периоду: «↑ +9,7 % к прошлому». [good] — хорошо ли
/// это направление (рост поступлений — хорошо, рост возвратов — плохо);
/// `null` — нейтрально. Цвет — со стрелкой и словами, не в одиночку.
@immutable
class FigureDelta {
  const FigureDelta(this.text, {this.direction = 0, this.good});

  final String text;

  /// −1 вниз, 0 без изменений, 1 вверх.
  final int direction;
  final bool? good;

  String get arrow => direction > 0 ? '↑' : (direction < 0 ? '↓' : '→');
}

// ─────────────────────────────────────────────────────────────────────────────
// Главная цифра
// ─────────────────────────────────────────────────────────────────────────────

/// Значение плитки текстом: `null` — «не посчитано», частичное — «не менее»,
/// верхняя граница ([atMost]) — «не более».
String figureText(
  num? value, {
  bool partial = false,
  bool atMost = false,
  bool signed = false,
  String Function(num v, {bool signed})? format,
}) {
  if (value == null) return 'не посчитано';
  final f =
      format ?? (num v, {bool signed = false}) => chartMoney(v, signed: signed);
  return '${_boundPrefix(partial: partial, atMost: atMost)}'
      '${f(value, signed: signed)}';
}

/// «не более » / «не менее » / пусто — у самого числа плитки.
///
/// ЗАЧЕМ «не более». До отчёта 15 у цифры было два состояния: точная и
/// «не менее» (данные прочитаны не все). «Вклад всех услуг» при части
/// неоценённых затрат — верхняя граница: настоящий вклад такой или МЕНЬШЕ.
/// Без слова у числа плитка печатала бы границу как точную сумму, а
/// оговорка жила бы в подсказке, которой на телефоне не видно.
String _boundPrefix({required bool partial, required bool atMost}) =>
    atMost ? 'не более ' : (partial ? 'не менее ' : '');

/// Главная цифра экрана — одна на вид: тёмная плитка с градиентом, крупное
/// число пропорциональными цифрами, изменение пилюлей, спарклайн.
///
/// `null` — «не посчитано» (раздел не загрузился), а не ноль; частичная —
/// «не менее …»: данные загружены не все.
class HeroFigureTile extends StatelessWidget {
  const HeroFigureTile({
    super.key,
    required this.label,
    required this.value,
    this.unit = 'сом',
    this.partial = false,
    this.atMost = false,
    this.signed = false,
    this.delta,
    this.caption,
    this.sparkline,
    this.compact = false,
    this.format,
  }) : assert(!(partial && atMost));

  final String label;
  final num? value;
  final String unit;
  final bool partial;

  /// Верхняя граница — «не более» у самого числа.
  final bool atMost;
  final bool signed;
  final FigureDelta? delta;

  /// Пояснение: «к прошлым 30 дням · поступило минус возвраты».
  final String? caption;
  final List<num?>? sparkline;
  final bool compact;
  final String Function(num v, {bool signed})? format;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final v = value;
    final known = v != null;
    final valueText = known
        ? (format ??
              (num x, {bool signed = false}) =>
                  chartMoney(x, signed: signed))(v, signed: signed)
        : 'не посчитано';
    final (dFg, dBg) = switch (delta?.good) {
      true => (ChartHex.heroAccent, const Color(0x2934D3BE)),
      false => (const Color(0xFFF59E96), const Color(0x2EE0564F)),
      null => (ChartHex.heroLabel, const Color(0x249FC4BC)),
    };
    return Semantics(
      container: true,
      label:
          '$label: ${known ? '${_boundPrefix(partial: partial, atMost: atMost)}$valueText $unit' : 'не посчитано'}'
          '${delta == null ? '' : ', ${delta!.text}'}',
      child: ExcludeSemantics(
        child: Container(
          padding: compact
              ? const EdgeInsets.fromLTRB(18, 16, 18, 16)
              : const EdgeInsets.fromLTRB(22, 20, 22, 18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[ChartHex.heroTop, ChartHex.heroBottom],
            ),
            borderRadius: BorderRadius.circular(compact ? 16 : 18),
            border: p.dark ? Border.all(color: p.border) : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: ChartText.body(
                  compact ? 12.5 : 13,
                  color: ChartHex.heroLabel,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (known && (partial || atMost))
                        TextSpan(
                          text: _boundPrefix(partial: partial, atMost: atMost),
                          style: ChartText.body(
                            compact ? 15 : 18,
                            color: ChartHex.heroLabel,
                            weight: FontWeight.w600,
                          ),
                        ),
                      TextSpan(
                        text: valueText,
                        style: known
                            ? ChartText.number(
                                compact ? 36 : 44,
                                color: Colors.white,
                                tabular: false,
                                height: 1.05,
                              )
                            : ChartText.body(
                                compact ? 22 : 26,
                                color: ChartHex.heroLabel,
                                weight: FontWeight.w700,
                              ),
                      ),
                      if (known && unit.isNotEmpty)
                        TextSpan(
                          text: ' $unit',
                          style: ChartText.number(
                            compact ? 18 : 22,
                            color: ChartHex.heroLabel,
                            tabular: false,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  // Без переноса и при замере высоты: иначе в узкой плитке
                  // замер ломал строку на «не менее» (мелкий шрифт), и
                  // IntrinsicHeight ряда плиток давал высоту меньше
                  // настоящей — плитка вылезала за край.
                  softWrap: false,
                ),
              ),
              if (delta != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (delta != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: dBg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${delta!.arrow} ${delta!.text}',
                          style: ChartText.body(
                            compact ? 12 : 12.5,
                            color: dFg,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              // Пояснение — отдельной строкой, а не в Wrap рядом с плашкой:
              // Wrap занижает высоту длинного текста при замере
              // (IntrinsicHeight ряда плиток), и плитка вылезала за край.
              if (caption != null) ...[
                SizedBox(height: delta != null ? 6 : 8),
                Text(
                  caption!,
                  style: ChartText.body(12.5, color: ChartHex.heroLabel),
                ),
              ],
              if (sparkline != null &&
                  sparkline!.whereType<num>().length >= 2) ...[
                const SizedBox(height: 10),
                Sparkline(
                  values: sparkline!,
                  color: ChartHex.heroAccent,
                  height: compact ? 30 : 40,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Цифра-чип
// ─────────────────────────────────────────────────────────────────────────────

/// Цифра одной строкой — пилюлей под рядом плиток: «Уникальных пациентов
/// 145 · вся клиника».
///
/// ЗАЧЕМ. Ряд плиток держит не больше шести клеток (главная — две). Цифра,
/// которой в ряду не нашлось места, раньше уходила одинокой плиткой во
/// второй ряд — полупустая строка под главной цифрой на 1280–1440 px.
/// Чипом она остаётся видна, но не спорит с плитками.
///
/// `null` — «не посчитано» словами (не «0»); частичное — «не менее».
class FigureChip extends StatelessWidget {
  const FigureChip({
    super.key,
    required this.label,
    required this.value,
    this.unit = 'сом',
    this.partial = false,
    this.atMost = false,
    this.signed = false,
    this.scope,
    this.tooltip,
    this.format,
  }) : assert(!(partial && atMost));

  final String label;
  final num? value;
  final String unit;
  final bool partial;

  /// Верхняя граница — «не более» у самого числа.
  final bool atMost;
  final bool signed;

  /// Пометка охвата («вся клиника»): показатель не следует за отбором.
  final String? scope;

  /// Пояснение при наведении (что считается, без каких фильтров).
  final String? tooltip;
  final String Function(num v, {bool signed})? format;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final v = value;
    final known = v != null;
    final f =
        format ??
        (num x, {bool signed = false}) => chartMoney(x, signed: signed);
    final valueText = known
        ? '${_boundPrefix(partial: partial, atMost: atMost)}'
              '${f(v, signed: signed)}'
              '${unit.isEmpty ? '' : ' $unit'}'
        : 'не посчитано';
    final chip = Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: p.border),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            label,
            style: ChartText.body(12.5, color: p.sub, weight: FontWeight.w600),
          ),
          Text(
            valueText,
            style: known
                ? ChartText.number(15, color: p.ink, tabular: false)
                // «не посчитано» и пометка охвата — цветом [ChartPalette.sub]
                // (5,3:1 на белом). Раньше — p.muted (#8C9C97, 2,87:1), а
                // это слова со смыслом: «не в итогах», «вся клиника».
                // Приглушённый цвет макета — только у номеров мест и «—».
                : ChartText.body(13, color: p.sub, weight: FontWeight.w700),
          ),
          if (scope != null)
            Text(
              '· ${scope!}',
              style: ChartText.body(
                11.5,
                color: p.sub,
                weight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
    final body = Semantics(
      container: true,
      label:
          '$label: $valueText${scope == null ? '' : ', $scope'}'
          '${tooltip == null ? '' : ', $tooltip'}',
      child: ExcludeSemantics(child: chip),
    );
    if (tooltip == null || tooltip!.isEmpty) return body;
    return Tooltip(message: tooltip!, child: body);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Плитка показателя
// ─────────────────────────────────────────────────────────────────────────────

/// Плитка показателя: подпись, значение (Manrope 800, табличные цифры),
/// пояснение, изменение со стрелкой, спарклайн.
///
/// `null` — «не посчитано» приглушённо, а не «0»; частичное — «не менее».
/// [scope] — приглушённая пометка «вся клиника»: показатель не следует за
/// отбором отчёта, и это должно быть видно рядом с числом, а не в сноске.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    this.unit = 'сом',
    this.partial = false,
    this.atMost = false,
    this.signed = false,
    this.sub,
    this.scope,
    this.delta,
    this.sparkline,
    this.sparkColor,
    this.compact = false,
    this.format,
    this.tooltip,
  }) : assert(!(partial && atMost));

  final String label;
  final num? value;
  final String unit;
  final bool partial;

  /// Верхняя граница — «не более» у самого числа.
  final bool atMost;
  final bool signed;
  final String? sub;
  final String? scope;
  final FigureDelta? delta;
  final List<num?>? sparkline;
  final Color? sparkColor;
  final bool compact;
  final String Function(num v, {bool signed})? format;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final v = value;
    final known = v != null;
    final f =
        format ??
        (num x, {bool signed = false}) => chartMoney(x, signed: signed);
    final dColor = switch (delta?.good) {
      true => p.goodText,
      false => p.badText,
      null => p.sub,
    };
    final tile = Container(
      padding: compact
          ? const EdgeInsets.fromLTRB(14, 12, 14, 12)
          : const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: p.cardDecoration(radius: compact ? 16 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ChartText.body(
              compact ? 12 : 12.5,
              color: p.sub,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text.rich(
              TextSpan(
                children: [
                  if (known && (partial || atMost))
                    TextSpan(
                      text: _boundPrefix(partial: partial, atMost: atMost),
                      style: ChartText.body(
                        compact ? 12 : 13,
                        color: p.sub,
                        weight: FontWeight.w600,
                      ),
                    ),
                  TextSpan(
                    text: known ? f(v, signed: signed) : 'не посчитано',
                    style: known
                        ? ChartText.number(compact ? 19 : 24, color: p.ink)
                        // См. [FigureChip]: смысловой текст — не приглушённым.
                        : ChartText.body(
                            compact ? 15 : 17,
                            color: p.sub,
                            weight: FontWeight.w700,
                          ),
                  ),
                  if (known && unit.isNotEmpty && !compact)
                    TextSpan(
                      text: ' $unit',
                      style: ChartText.number(
                        14,
                        color: p.sub,
                        weight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              // См. главную плитку: без переноса и при замере высоты.
              softWrap: false,
            ),
          ),
          if (sub != null) ...[
            const SizedBox(height: 2),
            // Три строки, а не две: на телефоне плитка ~165 px, и пояснение
            // со смыслом («Консультация гепатолога первичная», «у 3 услуг
            // вклад не точный») резалось многоточием на середине.
            Text(
              sub!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: ChartText.body(compact ? 11.5 : 12.5, color: p.sub),
            ),
          ],
          if (scope != null) ...[
            const SizedBox(height: 2),
            Text(
              scope!,
              style: ChartText.body(
                11.5,
                color: p.sub,
                weight: FontWeight.w600,
              ),
            ),
          ],
          if (delta != null) ...[
            const SizedBox(height: 3),
            Text(
              '${delta!.arrow} ${delta!.text}',
              style: ChartText.body(
                compact ? 11.5 : 12,
                color: dColor,
                weight: FontWeight.w700,
              ),
            ),
          ],
          if (sparkline != null && sparkline!.whereType<num>().length >= 2) ...[
            const SizedBox(height: 8),
            Sparkline(
              values: sparkline!,
              color: sparkColor ?? p.income,
              height: 24,
            ),
          ],
        ],
      ),
    );
    final semantic =
        '$label: ${known ? '${_boundPrefix(partial: partial, atMost: atMost)}${f(v, signed: signed)} $unit' : 'не посчитано'}'
        '${sub == null ? '' : ', $sub'}${scope == null ? '' : ', $scope'}'
        '${delta == null ? '' : ', ${delta!.text}'}';
    final body = Semantics(
      container: true,
      label: semantic,
      child: ExcludeSemantics(child: tile),
    );
    if (tooltip == null || tooltip!.isEmpty) return body;
    return Tooltip(message: tooltip!, child: body);
  }
}
