import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:flutter_test/flutter_test.dart';

/// Общие проверки наглядной части отчётов — для каждого построителя
/// (`report_visuals_money.dart`, `report_visuals_slices.dart`).
///
/// ЗАЧЕМ. График, нарисованный своей формулой, расходится с таблицей
/// незаметно: столбцы «выглядят правдоподобно». Здесь сумма каждого ряда
/// графика сверяется с «Итого» той же таблицы, что видна под ним (и уходит
/// в Excel/PDF). Не сошлось — график врёт.

/// Вход построителя так, как его собирает экран: действующие фильтры,
/// таблица с поиском, отчёт прошлого периода тем же определением.
ReportVisualInput visualInputFor(
  ReportDefinition def,
  ReportContext ctx, {
  Map<String, String?> filters = const <String, String?>{},
  String query = '',
  ReportContext? previous,
  ReportPreviousState? previousState,
  // Как `PeriodSelection.previousLabel`: «название (даты)».
  String previousLabel = 'прошлый период',
}) {
  final values = effectiveFilterValues(def.filtersOf(ctx), filters);
  final data = def.build(ctx, values);
  final table = buildReportTable(
    data,
    ReportViewState(query: query, filters: filters),
  );
  ReportComparison? cmp;
  if (previous != null) {
    final pd = def.build(previous, values);
    cmp = ReportComparison(
      data: pd,
      table: buildReportTable(pd, ReportViewState(filters: filters)),
      range: previous.range,
      completeness: previous.completeness,
      label: previousLabel,
      versus: 'к прошлому',
    );
  }
  return ReportVisualInput(
    data: data,
    table: table,
    ctx: ctx,
    filters: values,
    previous: cmp,
    previousState:
        previousState ??
        (cmp == null ? ReportPreviousState.off : ReportPreviousState.ready),
  );
}

/// Все спецификации графиков модели — каждый вариант каждой карточки.
List<ReportChartSpec> specsOf(ReportVisual v) => <ReportChartSpec>[
  for (final c in v.charts)
    for (final variant in c.variants) variant.spec,
];

/// Вариант карточки [chartId] с подписью [label].
ReportChartVariant variantOf(ReportVisual v, String chartId, String label) => v
    .charts
    .firstWhere((c) => c.id == chartId)
    .variants
    .firstWhere((x) => x.label == label);

/// Сумма рядов графика равна «Итого» таблицы.
///
/// [columns]: колонка таблицы → ряды графика, сумма которых должна её дать
/// (`'received': ['direct', 'debt']`). Итог колонки «не менее» — сумма
/// графика тоже обязана быть неполной (на графике есть «—»); итог «не
/// более» — сумма графика тоже верхняя граница. Итог неизвестен (`null`) —
/// у графика ни одной известной точки.
void expectChartMatchesTotals(
  ReportChartSpec spec,
  ReportTotals totals,
  Map<String, List<String>> columns, {
  String reason = '',
}) {
  for (final e in columns.entries) {
    final sums = <ChartSum>[for (final k in e.value) spec.sumOf(k)];
    final value = sums.fold<num>(0, (a, s) => a + s.value);
    final partial = sums.any((s) => s.partial);
    final t = totals[e.key];
    if (t == null) {
      expect(
        sums.every((s) => s.known == 0),
        isTrue,
        reason:
            '$reason: итог «${e.key}» неизвестен, а у графика есть '
            'известные точки ${e.value}',
      );
      continue;
    }
    expect(
      value,
      closeTo(t, 0.005),
      reason: '$reason: сумма рядов ${e.value} ≠ «Итого» колонки «${e.key}»',
    );
    if (totals.isPartial(e.key)) {
      expect(
        partial,
        isTrue,
        reason: '$reason: итог «${e.key}» — «не менее», а на графике нет «—»',
      );
    }
    // Верхняя граница — в обе стороны: «Итого» «не более» — и график тоже
    // (иначе он печатал бы границу точной суммой); график «не более» при
    // точном «Итого» — граница, которой нет.
    final upper = sums.any((s) => s.upperBound);
    expect(
      upper,
      totals.isUpper(e.key),
      reason:
          '$reason: «Итого» «${e.key}» ${totals.isUpper(e.key) ? '' : 'не '}'
          '«не более», а сумма графика ${upper ? '' : 'не '}граница сверху',
    );
  }
}

/// На графике по времени нет точек позже сегодня.
void expectNoFutureSlots(TimeColumnsSpec spec, String todayIso) {
  for (final s in spec.slots) {
    final day = s.key.length == 7 ? '${s.key}-01' : s.key;
    expect(
      day.compareTo(todayIso) <= 0,
      isTrue,
      reason: 'точка ${s.key} позже сегодняшнего $todayIso',
    );
  }
}
