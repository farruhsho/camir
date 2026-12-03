import '../../../core/charts/chart_tone.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart' show weekStart;
import '../domain/finance_ledger.dart'
    show LedgerCompleteness, kLedgerSectionLabels;
import 'report_context.dart';
import 'report_definitions.dart' show reportMonthOf, reportWeekOf;
import 'report_engine.dart';
import 'report_visuals_money.dart';
import 'report_visuals_slices.dart';

/// Наглядная часть отчёта: главная цифра, плитки показателей и графики.
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ ЧИСТАЯ МОДЕЛЬ. График, который считает свои суммы, рано
/// или поздно разойдётся с таблицей: в «Обзоре» так уже было — столбец
/// выручки и карточка «сегодня» считались разными формулами. Здесь модель
/// графика строится ТОЛЬКО из того, что уже посчитано для таблицы:
/// [ReportData] отчёта и показанной [ReportTable] (те же фильтры, тот же
/// поиск, погашенные строки исключены), плюс календарь периода из
/// [ReportContext]. Своих денежных формул нет: сумма столбцов графика равна
/// «Итого» таблицы, выгрузке и «Обзору» — это проверяют тесты
/// (`test/report_visuals_helpers.dart`).
///
/// Модель — чистый Dart без виджетов: рисует её
/// `presentation/reports/report_visual_view.dart` набором `core/charts`.
///
/// Отсутствие данных — не ноль и здесь: `null` в значении — «неизвестно»
/// (штриховка и «—» на графике, «не менее» в итоге); день без строки — ноль
/// ТОЛЬКО когда разделы, от которых зависит ряд, загружены полностью.

// ─────────────────────────────────────────────────────────────────────────────
// Вход
// ─────────────────────────────────────────────────────────────────────────────

/// Состояние прошлого периода для сравнения.
enum ReportPreviousState {
  /// Сравнение выключено.
  off,

  /// Прошлый период ещё загружается.
  loading,

  /// Прошлый период не загрузился.
  failed,

  /// Прошлый период посчитан — [ReportVisualInput.previous] задан.
  ready,
}

/// Тот же отчёт за прошлый период — построенный ТЕМ ЖЕ определением с теми
/// же фильтрами (без поиска): линия прошлого периода и изменения в плитках
/// берутся из его таблицы, а не из своей формулы.
class ReportComparison {
  const ReportComparison({
    required this.data,
    required this.table,
    required this.range,
    required this.completeness,
    required this.label,
    required this.versus,
  });

  final ReportData data;
  final ReportTable table;
  final DateRange range;
  final LedgerCompleteness completeness;

  /// «прошлые 30 дней (05.10.2026 – 03.11.2026)».
  final String label;

  /// «к прошлому», «к тем же дням прошлого месяца».
  final String versus;
}

/// Всё, из чего строится наглядная часть отчёта.
class ReportVisualInput {
  const ReportVisualInput({
    required this.data,
    required this.table,
    required this.ctx,
    required this.filters,
    this.previous,
    this.previousState = ReportPreviousState.off,
  });

  final ReportData data;

  /// Показанная таблица: поиск и фильтры уже применены.
  final ReportTable table;
  final ReportContext ctx;

  /// Действующие значения фильтров отчёта.
  final Map<String, String?> filters;
  final ReportComparison? previous;
  final ReportPreviousState previousState;

  LedgerCompleteness get completeness => ctx.completeness;

  /// Показанные строки без погашенных: погашенное видно в таблице
  /// перечёркнутым, но в графики не входит.
  Iterable<ReportRow> get liveRows => table.rows.where((r) => !r.voided);

  /// Включён поиск: таблица показывает часть строк.
  bool get searching => table.isFiltered;
}

// ─────────────────────────────────────────────────────────────────────────────
// Плитки
// ─────────────────────────────────────────────────────────────────────────────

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

/// Цифра плитки (главной или обычной).
class ReportFigureSpec {
  const ReportFigureSpec({
    required this.label,
    required this.value,
    this.type = ReportValueType.money,
    this.partial = false,
    this.signed = false,
    this.sub,
    this.scope,
    this.delta,
    this.sparkline,
    this.hint,
  });

  final String label;

  /// `null` — не посчитано (раздел не загрузился). Это не ноль.
  final num? value;
  final ReportValueType type;

  /// Данные неполные: значение — «не менее».
  final bool partial;
  final bool signed;

  /// Пояснение под числом: «в т. ч. оплата долгов 16 000».
  final String? sub;

  /// Пометка охвата: «вся клиника, без отбора» — показатель не следует за
  /// фильтрами отчёта.
  final String? scope;
  final ReportDelta? delta;

  /// Спарклайн по точкам графика; `null` в ряду — разрыв.
  final List<num?>? sparkline;

  /// Подсказка при наведении.
  final String? hint;
}

// ─────────────────────────────────────────────────────────────────────────────
// Графики
// ─────────────────────────────────────────────────────────────────────────────

/// Вид пометки графика (без Flutter — рисует представление).
enum ReportNoteKind { info, partial, failed }

class ReportChartNote {
  const ReportChartNote(this.text, {this.kind = ReportNoteKind.partial});

  final String text;
  final ReportNoteKind kind;
}

/// Вид состояния вместо графика.
enum ReportProblemKind { empty, partial, failed }

/// График нарисовать нельзя (весь ряд не загрузился, строк нет): вместо
/// пустых осей — слова и, при сбое, «Повторить».
class ReportChartProblem {
  const ReportChartProblem({
    required this.kind,
    required this.title,
    this.message,
  });

  final ReportProblemKind kind;
  final String title;
  final String? message;
}

/// Сумма ряда графика: известная часть и число неизвестных точек.
class ChartSum {
  const ChartSum(this.value, {this.known = 0, this.unknown = 0});

  final num value;
  final int known;
  final int unknown;

  bool get partial => unknown > 0;

  /// `null` — ни одной известной точки при неизвестных.
  num? get orNull => known == 0 && unknown > 0 ? null : value;
}

/// Сумма значений: `null` — неизвестные (не ноль).
ChartSum chartSumOf(Iterable<num?> values) {
  num s = 0;
  var known = 0, unknown = 0;
  for (final v in values) {
    if (v == null) {
      unknown++;
    } else {
      s += v;
      known++;
    }
  }
  return ChartSum(_round2(s), known: known, unknown: unknown);
}

num _round2(num v) {
  if (v is int) return v;
  final r = (v * 100).roundToDouble() / 100;
  return r == r.roundToDouble() ? r.toInt() : r;
}

/// Ряд графика: ключ (для проверки сумм), подпись и смысловой цвет.
class ReportSeries {
  const ReportSeries(this.key, this.label, this.tone);

  final String key;
  final String label;
  final ChartTone tone;
}

/// Строка подсказки.
class ReportTipLine {
  const ReportTipLine(this.text, {this.strong = false});

  final String text;
  final bool strong;
}

/// Модель одного графика (без виджетов).
sealed class ReportChartSpec {
  const ReportChartSpec();

  /// Сумма ряда [seriesKey] по всему графику — для сверки с «Итого».
  ChartSum sumOf(String seriesKey);
}

/// Столбец графика по времени или по корзинам.
class ColumnSlotSpec {
  const ColumnSlotSpec({
    required this.key,
    required this.axisLabel,
    required this.title,
    required this.above,
    this.below = const <num?>[],
    this.rowId,
    this.previous,
    this.running = false,
    this.tip = const <ReportTipLine>[],
    this.marker,
  });

  /// Ключ календаря (ISO-день, понедельник недели, `YYYY-MM`) или корзины.
  final String key;

  /// Точка со знаком на той же оси (сальдо дня) — из СВОЕЙ колонки строки,
  /// а не разностью столбцов; `null` — не посчитано (точки нет).
  final num? marker;

  /// Короткая подпись под столбцом: «27.11», «дек».
  final String axisLabel;

  /// Заголовок подсказки: «пт, 27.11.2026», «01.12 – 07.12».
  final String title;

  /// Строка таблицы этого столбца — для расшифровки; `null` — строки нет
  /// (день без операций или не прочитан).
  final String? rowId;

  /// Значения рядов над нулём (по порядку рядов спецификации); `null` —
  /// неизвестно.
  final List<num?> above;

  /// Величины рядов под нулём (положительные).
  final List<num?> below;

  /// Значение прошлого периода на той же оси.
  final num? previous;

  /// Ещё идёт (сегодня, текущая неделя, текущий месяц).
  final bool running;
  final List<ReportTipLine> tip;
}

/// Единица календаря.
enum ReportTimeUnit { day, week, month }

/// Столбцы по НЕПРЕРЫВНОМУ календарю периода (каждый день/неделя/месяц до
/// сегодня, а не только строки отчёта): стопка частей над нулём, величины
/// под нулём, ступенчатая линия прошлого периода на той же оси.
final class TimeColumnsSpec extends ReportChartSpec {
  const TimeColumnsSpec({
    required this.unit,
    required this.above,
    required this.slots,
    this.below = const <ReportSeries>[],
    this.previousLabel,
    this.valueType = ReportValueType.money,
    this.marker,
    this.unknownLabel,
  });

  final ReportTimeUnit unit;
  final List<ReportSeries> above;
  final List<ReportSeries> below;
  final List<ColumnSlotSpec> slots;

  /// Подпись линии прошлого периода; `null` — линии нет.
  final String? previousLabel;
  final ReportValueType valueType;

  /// Ряд точек [ColumnSlotSpec.marker] (сальдо дня); `null` — точек нет.
  final ReportSeries? marker;

  /// Подпись штриховки «неизвестно» в легенде; `null` — «не загрузилось».
  final String? unknownLabel;

  bool get hasPrevious =>
      previousLabel != null && slots.any((s) => s.previous != null);

  @override
  ChartSum sumOf(String seriesKey) => seriesKey == marker?.key
      ? chartSumOf(<num?>[for (final s in slots) s.marker])
      : _slotSum(slots, above, below, seriesKey);
}

/// Столбцы по корзинам (возраст долга 0–30 … >90): порядок естественный,
/// календаря нет.
final class BucketColumnsSpec extends ReportChartSpec {
  const BucketColumnsSpec({
    required this.above,
    required this.slots,
    this.below = const <ReportSeries>[],
    this.labelAll = true,
    this.valueType = ReportValueType.money,
    this.unknownLabel,
  });

  final List<ReportSeries> above;
  final List<ReportSeries> below;
  final List<ColumnSlotSpec> slots;

  /// Подписать числом каждый столбец (корзин мало).
  final bool labelAll;
  final ReportValueType valueType;

  /// Подпись штриховки «неизвестно» в легенде («цена не указана»); `null`
  /// — «не загрузилось».
  final String? unknownLabel;

  @override
  ChartSum sumOf(String seriesKey) => _slotSum(slots, above, below, seriesKey);
}

ChartSum _slotSum(
  List<ColumnSlotSpec> slots,
  List<ReportSeries> above,
  List<ReportSeries> below,
  String key,
) {
  final a = above.indexWhere((s) => s.key == key);
  if (a >= 0) {
    return chartSumOf(<num?>[
      for (final s in slots) a < s.above.length ? s.above[a] : 0,
    ]);
  }
  final b = below.indexWhere((s) => s.key == key);
  if (b >= 0) {
    return chartSumOf(<num?>[
      for (final s in slots) b < s.below.length ? s.below[b] : 0,
    ]);
  }
  return const ChartSum(0);
}

/// Строка рейтинга.
class RankedEntry {
  const RankedEntry({
    required this.label,
    required this.value,
    this.rowId,
    this.note,
    this.tone,
    this.parts = const <num?>[],
  });

  final String label;
  final num? value;
  final String? rowId;
  final String? note;

  /// Свой цвет (цвет следует сущности); `null` — общий цвет рейтинга.
  final ChartTone? tone;

  /// Части полосы по рядам [RankedSpec.parts] (наличными | безналичными) —
  /// из ячеек той же строки; их сумма — [value].
  final List<num?> parts;
}

/// Строка под рейтингом — не в рейтинге, без полосы.
class RankedResidualSpec {
  const RankedResidualSpec({
    required this.label,
    required this.value,
    this.note,
    this.inTotal = true,
    this.negative = false,
    this.rowId,
  });

  final String label;
  final num? value;
  final String? note;

  /// Входит ли в сумму ряда (остаток «не разложено» входит, «возвраты без
  /// разбивки» в начисленное — нет).
  final bool inTotal;

  /// Показать со знаком минус (возвраты).
  final bool negative;
  final String? rowId;
}

/// Рейтинг горизонтальными полосами: первые N и «Прочие (N)», разделители
/// групп (ABC), строки-остатки под рейтингом.
final class RankedSpec extends ReportChartSpec {
  const RankedSpec({
    required this.seriesKey,
    required this.seriesLabel,
    required this.tone,
    required this.items,
    this.dividers = const <(int, String)>[],
    this.residual = const <RankedResidualSpec>[],
    this.valueType = ReportValueType.money,
    this.othersComparable = true,
    this.topN = 8,
    this.parts = const <ReportSeries>[],
  });

  final String seriesKey;
  final String seriesLabel;
  final ChartTone tone;
  final List<RankedEntry> items;

  /// Ряды частей полосы (стопка в одном тоне: тон и его светлая ступень);
  /// пусто — полоса одним цветом.
  final List<ReportSeries> parts;

  /// (перед какой строкой, подпись).
  final List<(int, String)> dividers;
  final List<RankedResidualSpec> residual;
  final ReportValueType valueType;
  final bool othersComparable;

  /// Сколько строк до «Прочих» на широком экране (на телефоне — 5).
  final int topN;

  @override
  ChartSum sumOf(String key) {
    final part = parts.indexWhere((s) => s.key == key);
    if (part >= 0) {
      return chartSumOf(<num?>[
        for (final i in items) part < i.parts.length ? i.parts[part] : 0,
      ]);
    }
    if (key != seriesKey) return const ChartSum(0);
    return chartSumOf(<num?>[
      for (final i in items) i.value,
      for (final r in residual)
        if (r.inTotal) r.value,
    ]);
  }
}

/// Часть целого.
class SegmentSpec {
  const SegmentSpec(this.key, this.label, this.value, this.tone, {this.note});

  final String key;
  final String label;
  final num? value;
  final ChartTone tone;

  /// Пометка в строке под полосой: «возвраты −5 200 · чистыми 607 200».
  final String? note;
}

/// Полоса «целое из частей» (≤ 5 частей).
final class SegmentsSpec extends ReportChartSpec {
  const SegmentsSpec({
    required this.segments,
    this.tall = true,
    this.valueType = ReportValueType.money,
    this.rows = false,
  });

  final List<SegmentSpec> segments;
  final bool tall;
  final ReportValueType valueType;

  /// Под полосой — строки частей (метка, название, сумма, доля, пометка)
  /// вместо легенды.
  final bool rows;

  @override
  ChartSum sumOf(String key) => chartSumOf(<num?>[
    for (final s in segments)
      if (s.key == key) s.value,
  ]);
}

/// Вид шага «моста».
enum ReportWaterfallKind { inflow, outflow, move, saldo }

class WaterfallStepSpec {
  const WaterfallStepSpec(
    this.key,
    this.label,
    this.value,
    this.kind, {
    this.tone,
    this.note,
  });

  final String key;
  final String label;
  final num? value;
  final ReportWaterfallKind kind;
  final ChartTone? tone;
  final String? note;
}

/// «Мосты» (по способу оплаты) на общей шкале.
final class WaterfallSpec extends ReportChartSpec {
  const WaterfallSpec({required this.panels});

  /// (заголовок панели, шаги).
  final List<(String, List<WaterfallStepSpec>)> panels;

  @override
  ChartSum sumOf(String key) => chartSumOf(<num?>[
    for (final (_, steps) in panels)
      for (final s in steps)
        if (s.key == key) s.value,
  ]);
}

/// Клетка тепловой карты: `value == null` — неизвестно.
class HeatValue {
  const HeatValue(this.value, {this.rowId});

  final num? value;
  final String? rowId;
}

/// Тепловая карта строки × колонки. Клетка `null` — данных нет вовсе.
final class HeatSpec extends ReportChartSpec {
  const HeatSpec({
    required this.seriesKey,
    required this.rows,
    required this.columns,
    required this.cells,
    this.valueType = ReportValueType.money,
  });

  final String seriesKey;
  final List<String> rows;
  final List<String> columns;
  final List<List<HeatValue?>> cells;
  final ReportValueType valueType;

  @override
  ChartSum sumOf(String key) {
    if (key != seriesKey) return const ChartSum(0);
    return chartSumOf(<num?>[
      for (final r in cells)
        for (final c in r)
          if (c != null) c.value,
    ]);
  }
}

/// Смена на графике уровней: остаток на начало, на конец (расчёт) и
/// пересчитано — ячейки строки таблицы как есть.
class LevelSlotSpec {
  const LevelSlotSpec({
    required this.key,
    required this.axisLabel,
    required this.title,
    this.rowId,
    this.from,
    this.to,
    this.dot,
    this.running = false,
    this.tip = const <ReportTipLine>[],
  });

  final String key;
  final String axisLabel;
  final String title;
  final String? rowId;

  /// На начало; `null` — неизвестно.
  final num? from;

  /// На конец (расчёт); `null` — не посчитано (штриховка, не ноль).
  final num? to;

  /// Пересчитано; `null` — не пересчитывали (точки нет).
  final num? dot;

  /// Смена ещё открыта.
  final bool running;
  final List<ReportTipLine> tip;
}

/// Уровни по сменам («Наличные в ящике»): отрезок «на начало → на конец» и
/// точка «пересчитано». УРОВНИ НЕ СКЛАДЫВАЮТСЯ — ни таблицей (у колонок нет
/// «Итого»), ни графиком: [sumOf] всегда пуст.
final class LevelRangeSpec extends ReportChartSpec {
  const LevelRangeSpec({
    required this.slots,
    required this.rangeLabel,
    required this.dotLabel,
  });

  final List<LevelSlotSpec> slots;
  final String rangeLabel;
  final String dotLabel;

  @override
  ChartSum sumOf(String key) => const ChartSum(0);
}

/// Состояние точки леденца.
enum ReportPointState {
  /// Значение известно (ноль — серая точка на нуле).
  value,

  /// Неизвестно (не пересчитано) — пустое кольцо, не ноль.
  unknown,

  /// Не применимо (смена ещё открыта) — ничего.
  none,
}

class LollipopPointSpec {
  const LollipopPointSpec({
    required this.key,
    required this.axisLabel,
    required this.title,
    this.rowId,
    this.value,
    this.state = ReportPointState.value,
    this.alert = false,
    this.tip = const <ReportTipLine>[],
  });

  final String key;
  final String axisLabel;
  final String title;
  final String? rowId;
  final num? value;
  final ReportPointState state;

  /// Проблема (ненулевое расхождение) — цвет проблемы со значком.
  final bool alert;
  final List<ReportTipLine> tip;
}

/// Леденцы вокруг нуля: величина со знаком по сменам (расхождение при
/// закрытии). Ненулевое — состояние «проблема» со значком и подписью.
final class LollipopSpec extends ReportChartSpec {
  const LollipopSpec({
    required this.seriesKey,
    required this.points,
    required this.alertLabel,
    this.zeroLabel,
    this.unknownLabel,
  });

  final String seriesKey;
  final List<LollipopPointSpec> points;

  /// Подпись тревожной точки в легенде («Недостача или излишек»).
  final String alertLabel;

  /// Подпись нулевой точки («Сошлось»); `null` — без пункта легенды.
  final String? zeroLabel;

  /// Подпись пустого кольца («Не пересчитано»).
  final String? unknownLabel;

  @override
  ChartSum sumOf(String key) {
    if (key != seriesKey) return const ChartSum(0);
    return chartSumOf(<num?>[
      for (final p in points)
        if (p.state != ReportPointState.none)
          p.state == ReportPointState.unknown ? null : p.value,
    ]);
  }
}

/// Состояние клетки ленты (цвет состояния — только со значком и словом).
enum ReportStatus { ok, problem, warning, attention, running, unknown }

class StatusCellSpec {
  const StatusCellSpec({
    required this.key,
    required this.axisLabel,
    required this.title,
    required this.status,
    this.rowId,
    this.tip = const <ReportTipLine>[],
  });

  final String key;
  final String axisLabel;
  final String title;
  final ReportStatus status;
  final String? rowId;
  final List<ReportTipLine> tip;
}

/// Лента состояний по сменам. [sumOf] — число клеток в состоянии
/// `ReportStatus.name` (для сверки со счётчиками плиток).
final class StatusStripSpec extends ReportChartSpec {
  const StatusStripSpec({required this.cells, required this.labels});

  final List<StatusCellSpec> cells;
  final Map<ReportStatus, String> labels;

  @override
  ChartSum sumOf(String key) => ChartSum(
    cells.where((c) => c.status.name == key).length,
    known: cells.length,
  );
}

/// Вариант графика (переключатель «Поступило | Начислено»).
class ReportChartVariant {
  const ReportChartVariant({
    required this.label,
    required this.title,
    required this.spec,
    this.subtitle,
    this.notes = const <ReportChartNote>[],
    this.problem,
    this.footer,
  });

  /// Подпись в переключателе.
  final String label;
  final String title;
  final String? subtitle;
  final ReportChartSpec spec;

  /// Неполнота словами — на карточке графика.
  final List<ReportChartNote> notes;

  /// Нарисовать нельзя — вместо графика сообщение.
  final ReportChartProblem? problem;

  /// Как считается — мелко под графиком.
  final String? footer;
}

/// Карточка графика: один или несколько вариантов.
class ReportChart {
  const ReportChart({required this.id, required this.variants});

  /// Устойчивый ключ — запомнить выбранный вариант.
  final String id;
  final List<ReportChartVariant> variants;
}

/// Наглядная часть отчёта.
class ReportVisual {
  const ReportVisual({
    this.hero,
    this.stats = const <ReportFigureSpec>[],
    this.charts = const <ReportChart>[],
    this.usedSummary = const <String>{},
  });

  /// Главная цифра — одна на вид.
  final ReportFigureSpec? hero;
  final List<ReportFigureSpec> stats;
  final List<ReportChart> charts;

  /// Подписи [ReportData.summary], уже показанные плитками, — их не
  /// повторять чипами.
  final Set<String> usedSummary;

  bool get isEmpty => hero == null && stats.isEmpty && charts.isEmpty;
}

// ─────────────────────────────────────────────────────────────────────────────
// Реестр
// ─────────────────────────────────────────────────────────────────────────────

typedef ReportVisualBuilder = ReportVisual? Function(ReportVisualInput input);

/// Построитель наглядной части отчёта.
class ReportVisualEntry {
  const ReportVisualEntry(this.build, {this.usesPrevious = false});

  final ReportVisualBuilder build;

  /// Нужен ли отчёт за прошлый период (линия сравнения, изменения в
  /// плитках). Без этого прошлый отчёт не строится — лишняя работа.
  final bool usesPrevious;
}

/// Построители по id отчёта: деньги (1–8) и разрезы (9–14). Отчёта нет в
/// реестре — экран остаётся прежним, без пустой карточки графика.
final Map<String, ReportVisualEntry> kReportVisuals =
    <String, ReportVisualEntry>{...kMoneyVisuals, ...kSliceVisuals};

/// Построитель отчёта [reportId]; `null` — наглядной части нет.
ReportVisualEntry? reportVisualFor(String reportId) => kReportVisuals[reportId];

// ─────────────────────────────────────────────────────────────────────────────
// Общие части построителей
// ─────────────────────────────────────────────────────────────────────────────

/// Разделы [sections] загружены полностью: день без строки — настоящий ноль.
bool sectionsComplete(LedgerCompleteness c, Set<String> sections) =>
    sections.every((s) => !c.isFailed(s) && !c.isPartial(s));

bool sectionsFailed(LedgerCompleteness c, Set<String> sections) =>
    sections.any(c.isFailed);

bool sectionsPartial(LedgerCompleteness c, Set<String> sections) =>
    sections.any(c.isPartial);

/// Названия разделов словами: «Платежи», «Возвраты».
String sectionNames(Iterable<String> sections) =>
    sections.map((s) => '«${kLedgerSectionLabels[s] ?? s}»').join(', ');

/// Значение итога колонки [col] для плитки: раздел не загрузился — `null`
/// («не посчитано»), даже если строк нет и сумма формально 0.
num? totalValue(
  ReportTable table,
  String col,
  LedgerCompleteness c,
  Set<String> sections,
) => sectionsFailed(c, sections) ? null : table.totals[col];

/// Итог колонки [col] — «не менее»: у части строк значения нет или раздел
/// прочитан не весь.
bool totalPartial(
  ReportTable table,
  String col,
  LedgerCompleteness c,
  Set<String> sections,
) => table.totals.isPartial(col) || sectionsPartial(c, sections);

/// Число из ячейки строки: ключа нет — не применимо (`0` для стопки,
/// ничего не рисуется); `null` — неизвестно.
num? cellNum(ReportRow r, String key) {
  if (!r.applies(key)) return 0;
  final v = r[key];
  return v is num ? v : null;
}

/// Ячейка как подпись.
String cellText(ReportRow r, String key) {
  final v = r[key];
  if (v == null) return '—';
  if (v is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v)) {
    return reportDate(v);
  }
  return v.toString();
}

/// Деньги для подсказки: «12 500 сом», неизвестно — «—».
String tipMoney(num? v, {bool signed = false}) =>
    v == null ? '—' : reportMoney(v, currency: true, signed: signed);

const List<String> _kWd = <String>['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'];
const List<String> _kMonShort = <String>[
  'янв',
  'фев',
  'мар',
  'апр',
  'май',
  'июн',
  'июл',
  'авг',
  'сен',
  'окт',
  'ноя',
  'дек',
];

/// Точка календаря периода.
class CalendarSlot {
  const CalendarSlot({
    required this.key,
    required this.axisLabel,
    required this.title,
    required this.running,
  });

  final String key;
  final String axisLabel;
  final String title;
  final bool running;
}

String _dm(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';

/// Непрерывный календарь периода [range] до сегодня включительно — те же
/// ключи, что у строк отчётов по времени (ISO-день; понедельник недели;
/// `YYYY-MM`). Дни после сегодня в календарь не входят: они ещё не
/// наступили, и столбец «0» на их месте был бы неправдой.
List<CalendarSlot> reportCalendar(
  DateRange range,
  DateTime today,
  ReportTimeUnit unit,
) {
  final r = range.normalized();
  final from = DateTime(r.from.year, r.from.month, r.from.day);
  final t = DateTime(today.year, today.month, today.day);
  var last = DateTime(r.to.year, r.to.month, r.to.day);
  if (last.isAfter(t)) last = t;
  if (from.isAfter(last)) return const <CalendarSlot>[];
  final todayIso = DateRange.iso(t);
  final todayIn = r.containsIso(todayIso);
  final spansYears = r.fromIso.substring(0, 4) != r.toIso.substring(0, 4);
  final out = <CalendarSlot>[];
  final seen = <String>{};
  for (
    var d = from;
    !d.isAfter(last);
    d = DateTime(d.year, d.month, d.day + 1)
  ) {
    final iso = DateRange.iso(d);
    switch (unit) {
      case ReportTimeUnit.day:
        out.add(
          CalendarSlot(
            key: iso,
            axisLabel: _dm(d),
            title: '${_kWd[d.weekday - 1]}, ${DateRange.dmy(d)}',
            running: iso == todayIso,
          ),
        );
      case ReportTimeUnit.week:
        final mon = weekStart(d);
        final key = DateRange.iso(mon);
        if (!seen.add(key)) continue;
        final sun = DateTime(mon.year, mon.month, mon.day + 6);
        out.add(
          CalendarSlot(
            key: key,
            axisLabel: _dm(d),
            title: reportWeekOf(iso, r)?.text ?? _dm(d),
            running: todayIn && !t.isBefore(mon) && !t.isAfter(sun),
          ),
        );
      case ReportTimeUnit.month:
        final key = iso.substring(0, 7);
        if (!seen.add(key)) continue;
        out.add(
          CalendarSlot(
            key: key,
            axisLabel:
                '${_kMonShort[d.month - 1]}'
                '${spansYears ? ' ${iso.substring(2, 4)}' : ''}',
            title: reportMonthOf(key)?.text ?? key,
            running: todayIn && todayIso.substring(0, 7) == key,
          ),
        );
    }
  }
  return out;
}

/// Ряд графика по времени: из какой ячейки строки он берётся и от каких
/// разделов зависит (для «ноль или неизвестно» в дне без строки).
class TimeSeriesDef {
  const TimeSeriesDef({
    required this.series,
    required this.valueOf,
    required this.sections,
  });

  final ReportSeries series;

  /// Значение ряда в строке — ТОЛЬКО из её ячеек.
  final num? Function(ReportRow r) valueOf;
  final Set<String> sections;
}

/// Столбцы по календарю из показанных строк таблицы.
///
/// * Строка есть — значения из её ячеек ([TimeSeriesDef.valueOf]).
/// * Строки нет — ноль, если разделы ряда загружены полностью, иначе
///   `null` (штриховка «не прочитано»).
/// * Включён поиск — календарь не достраивается: на графике только
///   найденные строки (не найденный день — не ноль, он просто вне поиска).
/// * Строка вне календаря (дата позже сегодня) всё равно попадает на
///   график последней: иначе сумма графика разошлась бы с «Итого».
/// * [previousOf] — значение прошлого периода из строки ПРОШЛОЙ таблицы
///   (тот же отчёт, те же фильтры), сопоставление по номеру дня периода;
///   только для разреза по дням.
List<ColumnSlotSpec> timeSlotsFromRows({
  required ReportVisualInput input,
  required ReportTimeUnit unit,
  required List<TimeSeriesDef> above,
  List<TimeSeriesDef> below = const <TimeSeriesDef>[],
  String Function(ReportRow r)? keyOf,
  num? Function(ReportRow r)? previousOf,
  Set<String> previousSections = const <String>{},
  List<ReportTipLine> Function(ReportRow? row, CalendarSlot slot, num? prev)?
  tipOf,
  num? Function(ReportRow r)? markerOf,
  Set<String> markerSections = const <String>{},
}) {
  final c = input.completeness;
  final key = keyOf ?? (ReportRow r) => r.id;
  final rows = <String, ReportRow>{for (final r in input.liveRows) key(r): r};
  final calendar = input.searching
      ? <CalendarSlot>[]
      : reportCalendar(input.ctx.range, input.ctx.today, unit);
  final inCalendar = <String>{for (final s in calendar) s.key};
  final extra = <CalendarSlot>[
    for (final k in rows.keys.toList()..sort())
      if (!inCalendar.contains(k)) _slotFor(k, unit, input),
  ];
  final all = <CalendarSlot>[...calendar, ...extra]
    ..sort((a, b) => a.key.compareTo(b.key));

  // Прошлый период: тот же номер дня периода.
  final prevByIndex = <int, num?>{};
  final prev = input.previous;
  if (previousOf != null &&
      prev != null &&
      unit == ReportTimeUnit.day &&
      !input.searching) {
    final prevRows = <String, ReportRow>{
      for (final r in prev.table.rows)
        if (!r.voided) key(r): r,
    };
    final prevCal = reportCalendar(prev.range, input.ctx.today, unit);
    final zero = sectionsComplete(prev.completeness, previousSections);
    for (var i = 0; i < prevCal.length; i++) {
      final row = prevRows[prevCal[i].key];
      prevByIndex[i] = row != null ? previousOf(row) : (zero ? 0 : null);
    }
  }
  final calIndex = <String, int>{
    for (var i = 0; i < calendar.length; i++) calendar[i].key: i,
  };

  num? fill(TimeSeriesDef d) => sectionsComplete(c, d.sections) ? 0 : null;
  return <ColumnSlotSpec>[
    for (final s in all)
      () {
        final row = rows[s.key];
        final i = calIndex[s.key];
        final p = i == null ? null : prevByIndex[i];
        return ColumnSlotSpec(
          key: s.key,
          axisLabel: s.axisLabel,
          title: s.title,
          rowId: row?.id,
          above: <num?>[
            for (final d in above) row != null ? d.valueOf(row) : fill(d),
          ],
          below: <num?>[
            for (final d in below) row != null ? d.valueOf(row) : fill(d),
          ],
          previous: p,
          running: s.running,
          tip: tipOf?.call(row, s, p) ?? const <ReportTipLine>[],
          // Точка (сальдо дня) — из своей колонки строки; день без строки —
          // ноль только при полных разделах, иначе точки нет.
          marker: markerOf == null
              ? null
              : (row != null
                    ? markerOf(row)
                    : (sectionsComplete(c, markerSections) ? 0 : null)),
        );
      }(),
  ];
}

CalendarSlot _slotFor(
  String key,
  ReportTimeUnit unit,
  ReportVisualInput input,
) {
  final d = DateTime.tryParse(key.length == 7 ? '$key-01' : key);
  if (d == null) {
    return CalendarSlot(key: key, axisLabel: key, title: key, running: false);
  }
  final cal = reportCalendar(DateRange(d, d), d, unit);
  if (cal.isEmpty) {
    return CalendarSlot(key: key, axisLabel: key, title: key, running: false);
  }
  final s = cal.first;
  return CalendarSlot(
    key: key,
    axisLabel: s.axisLabel,
    title: s.title,
    running: false,
  );
}

/// Пометки о неполноте разделов [sections] для карточки графика.
List<ReportChartNote> sectionChartNotes(
  LedgerCompleteness c,
  Map<String, String> sectionEffect,
) {
  final out = <ReportChartNote>[];
  for (final e in sectionEffect.entries) {
    final name = kLedgerSectionLabels[e.key] ?? e.key;
    if (c.isFailed(e.key)) {
      out.add(
        ReportChartNote(
          '«$name» не загрузились — ${e.value} отмечены штриховкой «—». '
          'Это не ноль.',
          kind: ReportNoteKind.failed,
        ),
      );
    } else if (c.isPartial(e.key)) {
      out.add(
        ReportChartNote(
          '«$name»: прочитаны не все документы — столбцы не меньше '
          'показанных, дни без строк отмечены штриховкой.',
        ),
      );
    }
  }
  return out;
}

/// Пометки о поиске и прошлом периоде — общие для графиков по времени.
List<ReportChartNote> timeChartNotes(
  ReportVisualInput input, {
  bool previousWanted = false,
  Set<String> previousSections = const <String>{},
}) {
  final out = <ReportChartNote>[];
  if (input.searching) {
    out.add(
      ReportChartNote(
        'Поиск «${input.table.view.query.trim()}»: на графике только '
        'найденные строки (${input.table.rowCount} из '
        '${input.table.sourceCount}) — остальные дни не нули, они вне поиска.',
        kind: ReportNoteKind.info,
      ),
    );
  }
  if (previousWanted && !input.searching) {
    switch (input.previousState) {
      case ReportPreviousState.failed:
        out.add(
          const ReportChartNote(
            'Прошлый период не загрузился — линии сравнения нет.',
            kind: ReportNoteKind.info,
          ),
        );
      case ReportPreviousState.loading:
        out.add(
          const ReportChartNote(
            'Прошлый период ещё загружается — линия сравнения появится.',
            kind: ReportNoteKind.info,
          ),
        );
      case ReportPreviousState.ready:
        final p = input.previous;
        if (p != null) {
          // Дни сопоставляются по номеру: у более длинного прошлого периода
          // (октябрь против ноября) хвост на линию не попадает — сказать.
          final cur = reportCalendar(
            input.ctx.range,
            input.ctx.today,
            ReportTimeUnit.day,
          ).length;
          final prv = reportCalendar(
            p.range,
            input.ctx.today,
            ReportTimeUnit.day,
          ).length;
          if (prv > cur) {
            out.add(
              ReportChartNote(
                'Прошлый период длиннее (дней: $prv против $cur) — линия '
                'сравнения показывает его первые $cur дн.',
                kind: ReportNoteKind.info,
              ),
            );
          }
        }
        if (p != null && !sectionsComplete(p.completeness, previousSections)) {
          out.add(
            const ReportChartNote(
              'Прошлый период загружен не полностью — линия сравнения только '
              'там, где он посчитан.',
            ),
          );
        }
      case ReportPreviousState.off:
        break;
    }
  }
  return out;
}
