import 'report_engine.dart';

/// Изменение величины к прошлому периоду — одно правило для плиток графиков
/// и для колонок изменения в таблице (отчёт 10 «По услугам»).
///
/// Жило в `report_visuals.dart`, пока прошлый период видели только графики.
/// Колонке таблицы нужна та же семантика — «неизвестное или неполное с
/// любой стороны — нет изменения», — а не вторая формула рядом.

/// Изменение к прошлому периоду.
class ReportDelta {
  const ReportDelta({
    required this.diff,
    required this.versus,
    this.percent,
    this.upIsGood,
  });

  final num diff;

  /// В процентах к прошлому; `null` — прошлое было нулём.
  final double? percent;
  final String versus;

  /// Хорош ли рост; `null` — нейтрально.
  final bool? upIsGood;

  int get direction => diff > 0 ? 1 : (diff < 0 ? -1 : 0);

  /// Хорошо ли это изменение: `null` — нейтрально или без изменений.
  bool? get good =>
      upIsGood == null || direction == 0 ? null : (direction > 0) == upIsGood;

  /// «+9,7 % к прошлому», без процента — «+6 500 сом к прошлому».
  String text(ReportValueType type, {bool withAmount = false}) {
    final amount = switch (type) {
      ReportValueType.money => '${reportMoney(diff, signed: true)} сом',
      _ =>
        '${diff > 0 ? '+' : (diff < 0 ? '−' : '')}${reportNumber(diff.abs())}',
    };
    if (direction == 0) return 'без изменений $versus';
    final p = percent;
    if (p == null) return '$amount $versus';
    final pct =
        '${p > 0 ? '+' : (p < 0 ? '−' : '')}'
        '${reportNumber(double.parse(p.abs().toStringAsFixed(1)))} %';
    return withAmount ? '$amount ($pct) $versus' : '$pct $versus';
  }
}

/// Изменение [current] к [previous]. Неизвестное или неполное с любой
/// стороны — `null`: сравнение «не менее X» с «не менее Y» нарисовало бы
/// рост или падение, которых может не быть.
ReportDelta? reportDelta(
  num? current,
  num? previous, {
  required String versus,
  bool currentPartial = false,
  bool previousPartial = false,
  bool? upIsGood = true,
}) {
  if (current == null || previous == null) return null;
  if (currentPartial || previousPartial) return null;
  final diff = current - previous;
  return ReportDelta(
    diff: diff,
    percent: previous == 0 ? null : diff / previous.abs() * 100,
    versus: versus,
    upIsGood: upIsGood,
  );
}
