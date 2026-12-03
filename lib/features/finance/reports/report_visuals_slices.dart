import 'report_visuals.dart';

/// Наглядная часть отчётов-разрезов и журналов (PLAN.md §5, отчёты 9–14):
/// по врачам, по услугам, по клиникам, по кассирам, реестр, аудит.
///
/// Пока пусто: эти отчёты показываются прежним видом (без пустой карточки
/// графика). Построитель добавляется строкой в [kSliceVisuals] — по образцу
/// «Доходов» (`report_visuals_money.dart`) — и тестом, что суммы рядов
/// равны «Итого» (`test/report_visuals_helpers.dart`).
final Map<String, ReportVisualEntry> kSliceVisuals =
    <String, ReportVisualEntry>{};
