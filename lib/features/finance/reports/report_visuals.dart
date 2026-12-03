import '../../../core/charts/chart_tone.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart' show periodLabel, weekStart;
import '../domain/finance_ledger.dart'
    show LedgerCompleteness, kLedgerSectionLabels;
import 'report_context.dart';
import 'report_definitions.dart' show reportMonthOf, reportWeekOf;
import 'report_delta.dart';
import 'report_engine.dart';
import 'report_visuals_kpi.dart';
import 'report_visuals_money.dart';
import 'report_visuals_slices.dart';

// Состояние прошлого периода и изменение к нему переехали к таблице
// (контекст отчёта и `report_delta.dart`): их теперь читает и определение
// отчёта 10. Реэкспорт — чтобы построители графиков и тесты не меняли
// импортов.
export 'report_context.dart' show ReportPreviousState;
export 'report_delta.dart';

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

/// Название прошлого периода без дат: «предыдущие 30 дней (05.10.2026 –
/// 03.11.2026)» → «предыдущие 30 дней». Даты уже написаны в строке периода
/// над отчётом; в легенде и подсказке нужно имя.
///
/// ЗАЧЕМ. Раньше линия сравнения подписывалась постоянным «Прошлый
/// период», а макет («Прошлые 30 дней») и строка периода говорили, КАКОЙ
/// это период; при «Этом месяце» безликое «прошлый» не отличало «весь
/// ноябрь» от «тех же дней ноября».
String previousPeriodName(ReportComparison p) {
  final l = p.label.trim();
  final i = l.indexOf(' (');
  final name = (i > 0 ? l.substring(0, i) : l).trim();
  return name.isEmpty ? 'прошлый период' : name;
}

/// Подпись линии прошлого периода в легенде: [previousPeriodName] с
/// заглавной буквы — «Предыдущие 30 дней».
String previousLegendLabel(ReportComparison p) {
  final n = previousPeriodName(p);
  return '${n[0].toUpperCase()}${n.substring(1)}';
}

/// Короткое название периода для подписи главной цифры на телефоне:
/// «30 дней», «декабрь 2026», «2026 год», «03.12.2026».
///
/// Целый месяц и целый год — словами (как строка периода), иначе — число
/// дней: у пресета «30 дней» это его же имя, а у произвольного периода —
/// его длина (даты — в строке периода).
String reportPeriodShort(DateRange range) {
  // Месяц, год и один день — той же подписью, что строка периода.
  final named = periodLabel(range, bare: true);
  if (!named.contains('–')) return named;
  final r = range.normalized();
  final n =
      DateTime.utc(
        r.to.year,
        r.to.month,
        r.to.day,
      ).difference(DateTime.utc(r.from.year, r.from.month, r.from.day)).inDays +
      1;
  final m10 = n % 10, m100 = n % 100;
  final word = m10 == 1 && m100 != 11
      ? 'день'
      : (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) ? 'дня' : 'дней');
  return '$n $word';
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
    this.period,
    this.muted = false,
    this.whole = false,
    this.atMost = false,
  }) : assert(!(partial && atMost));

  final String label;

  /// Верхняя граница — «не более» у самого числа («Вклад всех услуг», когда
  /// у части услуг затраты учтены не все).
  final bool atMost;

  /// Показывать деньги целым сомом («2 896 сом», а не «2 896,2»): для
  /// средних. Значение не округляется — только подпись; выгрузка и таблица
  /// остаются точными. Так же плитка «Средний чек» на «Обзоре».
  final bool whole;

  /// Цифра ВНЕ итогов (сторнировано, погашено): бриф просит её приглушённым
  /// чипом «Сторнировано: X сом — не в итогах», а не плиткой наравне с
  /// итогами. Представление, которое чипа не умеет, показывает её обычной
  /// плиткой — с той же подписью «не в итогах» в [sub].
  final bool muted;

  /// Короткое название периода цифры ([reportPeriodShort]: «30 дней»,
  /// «декабрь 2026»); `null` — не подписывать.
  ///
  /// Макет телефона подписывает главную цифру «Чистые поступления · 30
  /// дней»: на узком экране строка периода уезжает за край, и цифра без
  /// неё читалась бы как «за всё время». На широком экране период уже
  /// написан в строке фильтра — там [label] остаётся прежним; поэтому
  /// период — отдельным полем, а не частью [label].
  final String? period;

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
  const ChartSum(
    this.value, {
    this.known = 0,
    this.unknown = 0,
    this.lowerBound = false,
    this.upperBound = false,
  });

  /// Сумма — верхняя граница («не более»): в ряду есть значения-границы
  /// сверху (вклад при неполных затратах), как «Итого» таблицы по
  /// [ReportTotals.upper]. Без этого признака сверка графика с таблицей
  /// приняла бы «не более 2 300» за точные 2 300.
  final bool upperBound;

  final num value;
  final int known;
  final int unknown;

  /// Сумма — нижняя граница, даже если «—» на графике нет: раздел ряда
  /// прочитан не весь. Так же, как «Итого» таблицы по
  /// [ReportData.partialColumns]: раньше «Итого» и график считались
  /// неполными только по «—» в строках.
  final bool lowerBound;

  bool get partial => unknown > 0 || lowerBound;

  /// Та же сумма, помеченная нижней границей при [bound].
  ChartSum bounded(bool bound) => bound
      ? ChartSum(
          value,
          known: known,
          unknown: unknown,
          lowerBound: true,
          upperBound: upperBound,
        )
      : this;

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
  const ReportSeries(
    this.key,
    this.label,
    this.tone, {
    this.move = false,
    this.partial = false,
  });

  final String key;
  final String label;
  final ChartTone tone;

  /// Раздел ряда прочитан не весь: известные значения — нижние границы.
  /// Сумма ряда ([ReportChartSpec.sumOf]) — «не менее», подписи чисел
  /// столбцов из этого ряда — «не менее …».
  final bool partial;

  /// Тот же ряд с пометкой [partial].
  ReportSeries withPartial(bool value) => value == partial
      ? this
      : ReportSeries(key, label, tone, move: move, partial: value);

  /// Перемещение (изъятия, внесения): не доход и не расход — рисуется серой
  /// штриховкой «моста», а не сплошной заливкой [tone].
  ///
  /// ЗАЧЕМ. Раньше на графиках «По дням» отчётов 3 и 4 изъятия и внесения
  /// были сплошным серым — тем же цветом, что свёрнутый хвост «Прочие», — а
  /// в «мосте» того же отчёта перемещение штриховано. Один смысл выглядел
  /// двумя способами, и легенды двух видов отчёта не совпадали.
  final bool move;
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
    this.sublabel,
  });

  /// Ключ календаря (ISO-день, понедельник недели, `YYYY-MM`) или корзины.
  final String key;

  /// Вторая, приглушённая строка под [axisLabel]: «14 пациентов» под
  /// корзиной возраста долга (макет Receivables). `null` — строки нет.
  final String? sublabel;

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
    ]).bounded(above[a].partial);
  }
  final b = below.indexWhere((s) => s.key == key);
  if (b >= 0) {
    return chartSumOf(<num?>[
      for (final s in slots) b < s.below.length ? s.below[b] : 0,
    ]).bounded(below[b].partial);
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
    this.previous,
  });

  final String label;
  final num? value;
  final String? rowId;
  final String? note;

  /// Значение прошлого периода той же строки — отметкой поперёк полосы;
  /// `null` — отметки нет (сравнение выключено или не посчитано). Берётся
  /// из ячеек строки таблицы, а не из прошлого отчёта напрямую.
  final num? previous;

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
    this.sharesPartial = false,
    this.move = false,
    this.previousLabel,
  });

  /// Подпись отметок прошлого периода в легенде («Прошлый период
  /// (21.11–30.11)»); `null` — отметок нет.
  final String? previousLabel;

  /// Отметки прошлого периода есть хотя бы у одной строки.
  bool get hasPrevious =>
      previousLabel != null && items.any((i) => i.previous != null);

  /// Ряд — перемещение (изъятия, внесения): полосы серой штриховкой
  /// «моста», как в отчётах 3–4 и полосе реестра, а не заливкой [tone].
  final bool move;

  final String seriesKey;
  final String seriesLabel;
  final ChartTone tone;
  final List<RankedEntry> items;

  /// База долей — нижняя граница: раздел ряда прочитан не весь. Доли не
  /// печатаются, под рейтингом сказано почему, и сумма ряда — «не менее»
  /// ([sumOf] неполная).
  ///
  /// Раньше доли прятались только при строке с «—». При усечённом разделе у
  /// строк с операциями суммы есть, и полосы печатали «6 500 · 71 %» от
  /// неполной суммы, а таблица под графиком в колонке «Доля» — «—» с
  /// предупреждением, что по части операций долю не посчитать.
  final bool sharesPartial;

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
      ]).bounded(sharesPartial || parts[part].partial);
    }
    if (key != seriesKey) return const ChartSum(0);
    return chartSumOf(<num?>[
      for (final i in items) i.value,
      for (final r in residual)
        if (r.inTotal) r.value,
    ]).bounded(sharesPartial);
  }
}

/// Строки-остатки рейтинга, входящие в итог («Не разложено по прайсу»,
/// «Без исполнителя»), — с долей начисленного в пометке: «… · 9 %
/// начисленного». Доля — от той же базы, что у полос ([pctOf]).
///
/// ЗАЧЕМ. Бриф отчёта «По услугам»: остаток под рейтингом — «со своей долей
/// начисленного». Раньше строка говорила только, ЧТО это за остаток, а
/// насколько он велик против целого — приходилось считать в уме; при
/// крупном остатке рейтинг услуг объяснял лишь часть денег, и это не было
/// видно. Остатки вне итога (возвраты без разбивки) доли не получают.
List<RankedResidualSpec> withResidualShares(
  List<RankedResidualSpec> residual,
  String? Function(num part) pctOf,
) => <RankedResidualSpec>[
  for (final r in residual)
    () {
      final v = r.value;
      final pct = !r.inTotal || v == null || v <= 0 ? null : pctOf(v);
      if (pct == null) return r;
      return RankedResidualSpec(
        label: r.label,
        value: r.value,
        note: r.note == null
            ? '$pct начисленного'
            : '${r.note} · $pct начисленного',
        inTotal: r.inTotal,
        negative: r.negative,
        rowId: r.rowId,
      );
    }(),
];

/// Часть целого.
class SegmentSpec {
  const SegmentSpec(
    this.key,
    this.label,
    this.value,
    this.tone, {
    this.note,
    this.move = false,
  });

  final String key;
  final String label;
  final num? value;
  final ChartTone tone;

  /// Перемещение (изъятия, внесения): серая штриховка «моста», как в
  /// отчётах 3–4, а не заливка [tone].
  final bool move;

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
    this.sharesPartial = false,
  });

  final List<SegmentSpec> segments;

  /// Целое — нижняя граница (раздел частей прочитан не весь): доли не
  /// печатаются, под полосой — `RankedBars.partialSharesNote`. Раньше так
  /// было только у рейтинга ([RankedSpec.sharesPartial]), а полоса отчёта 6
  /// печатала «27 % · 2 700» рядом с таблицей, где доля — «—».
  final bool sharesPartial;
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
enum ReportWaterfallKind {
  /// Пришло: шаг вправо; величина положительная.
  inflow,

  /// Ушло (возвраты, расходы): шаг влево; величина положительная.
  outflow,

  /// Перемещение (изъятия, внесения): со знаком, серой штриховкой — не
  /// доход и не расход.
  move,

  /// Корректировка остатка («найдена купюра +50», «−20 при пересчёте»): со
  /// знаком, как в таблице, сплошной полосой своего тона
  /// ([WaterfallStepSpec.tone]); «+» — шаг вправо, «−» — влево.
  ///
  /// ЗАЧЕМ ОТДЕЛЬНЫЙ ВИД. Раньше корректировка шла видом [move] — серой
  /// штриховкой «перемещение, не доход и не расход». Но найденная купюра —
  /// не перемещение между ящиком и сейфом: денег в кассе действительно
  /// стало больше. А на графике «По дням» те же корректировки уже были
  /// своим цветом — один и тот же шаг выглядел в двух видах отчёта
  /// по-разному.
  correction,

  /// Итог (сальдо): от нуля до своего значения.
  saldo,
}

class WaterfallStepSpec {
  const WaterfallStepSpec(
    this.key,
    this.label,
    this.value,
    this.kind, {
    this.tone,
    this.note,
    this.bound,
  });

  final String key;
  final String label;
  final num? value;
  final ReportWaterfallKind kind;
  final ChartTone? tone;
  final String? note;

  /// Величина — граница («не менее» расходников, «не более» вклада);
  /// `null` — точно. Берётся из «Итого» колонки таблицы ([ReportTotals]).
  final ReportBoundKind? bound;
}

/// «Мосты» (по способу оплаты) на общей шкале.
final class WaterfallSpec extends ReportChartSpec {
  const WaterfallSpec({required this.panels, this.showAfterUnknown = false});

  /// (заголовок панели, шаги).
  final List<(String, List<WaterfallStepSpec>)> panels;

  /// После неизвестного шага печатать числа известных (без полосы) — в
  /// мосте вклада процент врачам известен и при «—» у расходников. У
  /// мостов движения денег — «—» до конца, как было.
  final bool showAfterUnknown;

  /// Шаг-граница делает сумму ряда той же границей: «не менее» расходников
  /// — нижней, «не более» вклада — верхней (как «Итого» таблицы).
  @override
  ChartSum sumOf(String key) {
    final steps = <WaterfallStepSpec>[
      for (final (_, list) in panels)
        for (final s in list)
          if (s.key == key) s,
    ];
    final sum = chartSumOf(<num?>[for (final s in steps) s.value]);
    bool any(ReportBoundKind k) =>
        steps.any((s) => s.value != null && s.bound == k);
    return ChartSum(
      sum.value,
      known: sum.known,
      unknown: sum.unknown,
      lowerBound: any(ReportBoundKind.atLeast),
      upperBound: any(ReportBoundKind.atMost),
    );
  }
}

/// Цифра строки расходящихся полос ТЕКСТОМ, не полосой: «Остаток наличных
/// 12 400». Для уровней «на сейчас»: остатки разных клиник не складываются,
/// и полоса рядом с суммами за период сравнивала бы несравнимое.
class DivergingFigureSpec {
  const DivergingFigureSpec(
    this.label,
    this.value, {
    this.signed = false,
    this.partial = false,
  });

  final String label;

  /// `null` — не посчитано («—», не ноль).
  final num? value;
  final bool signed;
  final bool partial;
}

/// Строка расходящихся полос: части вправо и влево (величины ≥ 0, по рядам
/// [DivergingSpec.right]/[DivergingSpec.left]) и точка со знаком на той же
/// оси — всё из ячеек ОДНОЙ строки таблицы (или пар этой строки).
class DivergingRowSpec {
  const DivergingRowSpec({
    required this.label,
    this.rowId,
    this.right = const <num?>[],
    this.left = const <num?>[],
    this.marker,
    this.figures = const <DivergingFigureSpec>[],
  });

  final String label;

  /// Строка таблицы — для расшифровки; `null` — строки одной нет.
  final String? rowId;

  /// `null` — неизвестно: штриховка и «—», а не ноль.
  final List<num?> right;
  final List<num?> left;

  /// Точка со знаком (результат) — из СВОЕЙ колонки; `null` — точки нет.
  final num? marker;
  final List<DivergingFigureSpec> figures;
}

/// Расходящиеся полосы на ОДНОЙ оси сом: по строке — части вправо от нуля
/// (поступило; оплаты и оплаты долгов), части влево (возвраты, расходы) и
/// точка (результат). Отчёт 11 «По клиникам» и отчёт 6 «По видам».
///
/// ЗАЧЕМ ВМЕСТО РЕЙТИНГОВ. Раньше «По клиникам» был тремя рейтингами (по
/// одному на графу) с возвратами, расходами и результатом приглушённым
/// текстом: увидеть, какая клиника много принесла, но много и потратила,
/// можно было только переключая варианты и сверяя числа. «По видам» отчёта
/// 6 рисовал возвраты числом под полосой — при возвратах в сотую долю
/// поступлений их не было видно вовсе. Одна ось показывает приход и уход
/// строки рядом, а результат — точкой на той же шкале.
final class DivergingSpec extends ReportChartSpec {
  const DivergingSpec({
    required this.rows,
    required this.right,
    this.left = const <ReportSeries>[],
    this.marker,
    this.valueType = ReportValueType.money,
  });

  /// Строки в порядке показа (сортирует построитель).
  final List<DivergingRowSpec> rows;
  final List<ReportSeries> right;
  final List<ReportSeries> left;

  /// Ряд точек [DivergingRowSpec.marker]; `null` — точек нет.
  final ReportSeries? marker;
  final ReportValueType valueType;

  @override
  ChartSum sumOf(String key) {
    if (key == marker?.key) {
      return chartSumOf(<num?>[
        for (final r in rows) r.marker,
      ]).bounded(marker!.partial);
    }
    final a = right.indexWhere((s) => s.key == key);
    if (a >= 0) {
      return chartSumOf(<num?>[
        for (final r in rows) a < r.right.length ? r.right[a] : 0,
      ]).bounded(right[a].partial);
    }
    final b = left.indexWhere((s) => s.key == key);
    if (b >= 0) {
      return chartSumOf(<num?>[
        for (final r in rows) b < r.left.length ? r.left[b] : 0,
      ]).bounded(left[b].partial);
    }
    return const ChartSum(0);
  }
}

/// Строка рейтинга со знаком ([SignedRankSpec]): плюс — вправо от нуля,
/// минус — влево.
class SignedRankEntry {
  const SignedRankEntry({
    required this.label,
    required this.value,
    this.bound,
    this.rowId,
    this.note,
    this.others,
    this.tip = const <ReportTipLine>[],
  });

  final String label;

  /// Значение со знаком — ячейка строки таблицы (или сумма свёрнутых
  /// строк у «Прочих»). Неизвестных здесь нет: они — в
  /// [SignedRankSpec.aside], под рейтингом.
  final num value;

  /// Граница: «не более» (вклад при неполных затратах); `null` — точно.
  final ReportBoundKind? bound;
  final String? rowId;

  /// Приглушённо под подписью: почему граница, «убыточная», изменение.
  final String? note;

  /// Сколько строк свёрнуто в эту («Прочие (N)»); `null` — обычная строка.
  final int? others;
  final List<ReportTipLine> tip;
}

/// Сколько строк под рейтингом со знаком показывать поимённо; остальные —
/// одной строкой «И ещё N — в таблице».
const int kSignedRankAsideShown = 8;

/// Строка под рейтингом со знаком: в рейтинг не входит, полосы нет. Услуга
/// с неизвестным вкладом («нет норм» — словом), услуга, которой в периоде
/// не было, остаток без услуги прайса.
class SignedRankAside {
  const SignedRankAside({
    required this.label,
    required this.valueText,
    this.note,
    this.rowId,
    this.value,
    this.inSum = false,
  });

  final String label;

  /// Что стоит справа: слово причины («нет норм») или число («300»).
  final String valueText;
  final String? note;
  final String? rowId;

  /// Значение ряда у этой строки (для сверки суммы); `null` — неизвестно.
  final num? value;

  /// Входит ли строка в сумму ряда (в «Итого» колонки таблицы): услуга с
  /// неизвестным вкладом — входит (и делает сумму неизвестной), остаток
  /// «Не разложено по прайсу» — нет (у него колонки вклада нет).
  final bool inSum;
}

/// Рейтинг СО ЗНАКОМ на одной оси: положительные — вправо от нуля по
/// убыванию, отрицательные (убыток) — влево, в самом низу; граница
/// («не более») — штриховкой и словом у числа; неизвестные — строками под
/// осью ([aside]) со словом причины, а не нулевой полосой.
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ МОДЕЛЬ. Рейтинг ([RankedSpec]) не умеет минус:
/// убыточная услуга стала бы полосой нулевой длины в конце списка или
/// уехала бы в «Прочие» — а это главное, что ищут в отчёте «Прибыльность
/// услуг». Расходящиеся полосы ([DivergingSpec]) складывают правую и
/// левую стороны РАЗНЫМИ рядами, и сумма вклада (плюс минус убытки) не
/// сверялась бы с «Итого» колонки одним рядом.
final class SignedRankSpec extends ReportChartSpec {
  const SignedRankSpec({
    required this.seriesKey,
    required this.seriesLabel,
    required this.tone,
    required this.lossLabel,
    required this.lossTone,
    required this.items,
    this.aside = const <SignedRankAside>[],
    this.valueType = ReportValueType.money,
    this.summable = true,
    this.boundLabel = 'Не более — затраты учтены не все',
  });

  /// Колонка таблицы, из которой ряд.
  final String seriesKey;
  final String seriesLabel;
  final ChartTone tone;

  /// Подпись и цвет стороны «минус».
  final String lossLabel;
  final ChartTone lossTone;

  /// В порядке показа: плюсы по убыванию, «Прочие», минусы.
  final List<SignedRankEntry> items;
  final List<SignedRankAside> aside;
  final ReportValueType valueType;

  /// Ряд складывается (вклад); «на услугу» и маржинальность — нет: их сумма
  /// ничего не значит, и [sumOf] для них пуст.
  final bool summable;
  final String boundLabel;

  /// Сумма ряда по правилу колонки вклада (`unknownBlanksTotal`): есть
  /// неизвестная строка — сумма неизвестна (ни одной известной точки), как
  /// «—» в «Итого» таблицы; граница сверху — сумма «не более».
  @override
  ChartSum sumOf(String key) {
    if (!summable || key != seriesKey) return const ChartSum(0);
    final unknown = aside.where((a) => a.inSum && a.value == null).length;
    if (unknown > 0) return ChartSum(0, unknown: unknown);
    final values = <num>[
      for (final e in items) e.value,
      for (final a in aside)
        if (a.inSum) a.value!,
    ];
    final sum = chartSumOf(values);
    final lower = items.any((e) => e.bound == ReportBoundKind.atLeast);
    final upper = items.any((e) => e.bound == ReportBoundKind.atMost);
    // Границы с двух сторон не дают ни одной: сумма неизвестна.
    if (lower && upper) return ChartSum(0, unknown: items.length);
    return ChartSum(
      sum.value,
      known: sum.known,
      lowerBound: lower,
      upperBound: upper,
    );
  }
}

/// Панель малых графиков: сущность (клиника) и её значения по ОБЩИМ слотам
/// [SmallMultiplesSpec.slots]. `null` — неизвестно (штриховка, не ноль).
class SmallPanelSpec {
  const SmallPanelSpec({
    required this.key,
    required this.label,
    required this.values,
    this.partial = const <int>{},
  });

  final String key;
  final String label;
  final List<num?> values;

  /// Слоты, где значение — нижняя граница («не менее»).
  final Set<int> partial;
}

/// Малые графики: по мини-графику столбцов на сущность, на ОДНОЙ шкале у
/// всех (и это сказано словами). Первые [topN] и «Прочие (N)» сворачивает
/// представление; модель отдаёт все панели — по убыванию итога.
///
/// ЗАЧЕМ ВМЕСТО СТОПКИ. «Клиника × день» был одной стопкой по клиникам:
/// динамику второй и третьей клиники приходилось читать по ломаной
/// середине столбца, а маленькая клиника терялась в верхнем слое. Свой
/// график на клинику с общей шкалой показывает и динамику каждой, и её
/// размер против соседей.
final class SmallMultiplesSpec extends ReportChartSpec {
  const SmallMultiplesSpec({
    required this.seriesKey,
    required this.tone,
    required this.slots,
    required this.panels,
    this.topN = 5,
    this.valueType = ReportValueType.money,
  });

  /// Колонка таблицы, которую складывают панели.
  final String seriesKey;
  final ChartTone tone;

  /// Слоты календаря (общие для всех панелей); ключи — как у строк.
  final List<CalendarSlot> slots;
  final List<SmallPanelSpec> panels;
  final int topN;
  final ReportValueType valueType;

  /// Панель с днями «не менее» ([SmallPanelSpec.partial]) делает сумму
  /// нижней границей — как «Итого» таблицы по неполному разделу.
  @override
  ChartSum sumOf(String key) {
    if (key != seriesKey) return const ChartSum(0);
    return chartSumOf(<num?>[
      for (final p in panels) ...p.values,
    ]).bounded(panels.any((p) => p.partial.isNotEmpty));
  }
}

/// Клетка тепловой карты: `value == null` — неизвестно.
class HeatValue {
  const HeatValue(
    this.value, {
    this.rowId,
    this.tip = const <ReportTipLine>[],
    this.partial = false,
  });

  final num? value;
  final String? rowId;

  /// Клетка сложена из известных и неизвестных строк («Прочие» при
  /// усечённом разделе): [value] — нижняя граница, «≥».
  final bool partial;

  /// Подсказка клетки (количество, начислено, средняя цена) — из ячеек
  /// строк этой клетки; пусто — подсказки нет.
  final List<ReportTipLine> tip;
}

/// Тепловая карта строки × колонки. Клетка `null` — данных нет вовсе.
final class HeatSpec extends ReportChartSpec {
  const HeatSpec({
    required this.seriesKey,
    required this.rows,
    required this.columns,
    required this.cells,
    this.valueType = ReportValueType.money,
    this.sectionPartial = false,
  });

  final String seriesKey;
  final List<String> rows;
  final List<String> columns;
  final List<List<HeatValue?>> cells;
  final ReportValueType valueType;

  /// Раздел ряда прочитан не весь: сумма карты — «не менее» (как «Итого»).
  final bool sectionPartial;

  /// Клетка «не менее» ([HeatValue.partial]) делает сумму неполной: её
  /// число — нижняя граница. Раньше такая клетка складывалась как точная,
  /// и сумма карты при усечённом разделе выглядела полной, а «Итого»
  /// таблицы говорило «не менее».
  @override
  ChartSum sumOf(String key) {
    if (key != seriesKey) return const ChartSum(0);
    final s = chartSumOf(<num?>[
      for (final r in cells)
        for (final c in r)
          if (c != null) c.value,
    ]);
    final partialCells = <HeatValue>[
      for (final r in cells)
        for (final c in r)
          if (c != null && c.partial && c.value != null) c,
    ].length;
    return ChartSum(
      s.value,
      known: s.known,
      unknown: s.unknown + partialCells,
      lowerBound: sectionPartial,
    );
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

/// Построители по id отчёта: деньги (1–8), разрезы (9–14) и «Прибыльность
/// услуг» (15). Отчёта нет в реестре — экран остаётся прежним, без пустой
/// карточки графика.
final Map<String, ReportVisualEntry> kReportVisuals =
    <String, ReportVisualEntry>{
      ...kMoneyVisuals,
      ...kSliceVisuals,
      ...kKpiVisuals,
    };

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
        // Сегодняшний столбец подписан «сегодня», как в макете: раньше под
        // ним стояла дата, и заштрихованный «ещё идёт» столбец приходилось
        // сверять с календарём, чтобы понять, почему он ниже соседей.
        // Неделя и месяц остаются датой и месяцем: «сегодня» под столбцом
        // недели было бы неправдой о шести других днях.
        out.add(
          CalendarSlot(
            key: iso,
            axisLabel: iso == todayIso ? 'сегодня' : _dm(d),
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

  /// Ряд для графика: раздел прочитан не весь — [ReportSeries.partial]
  /// (подписи столбцов «не менее», сумма ряда — нижняя граница).
  ReportSeries seriesFor(LedgerCompleteness c) =>
      series.withPartial(sectionsPartial(c, sections));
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
  // «Сегодня» для календаря из одного дня — следующий день: строка вне
  // календаря (дата позже сегодня) не идёт и не должна подписываться
  // «сегодня», а календарь подписывает так свой сегодняшний день.
  final cal = reportCalendar(
    DateRange(d, d),
    DateTime(d.year, d.month, d.day + 1),
    unit,
  );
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
          } else if (prv < cur && prv > 0) {
            // Обратный случай (март против февраля): раньше о нём молчали,
            // и линия просто обрывалась посреди графика — обрыв читался
            // как «дальше в прошлом периоде был ноль».
            out.add(
              ReportChartNote(
                'Прошлый период короче (дней: $prv против $cur) — линия '
                'сравнения заканчивается раньше.',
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
