import '../../../../core/utils/date_range.dart';
import '../../../../core/utils/period_presets.dart' show weekStart;
import '../../domain/finance_ledger.dart';
import '../../domain/ledger_operation.dart';

/// Чистая часть «Обзора»: какой разрез по времени показать, как выровнять
/// прошлый период, как свернуть длинный рейтинг в «прочие», какие операции
/// открыть по нажатию. Без виджетов — чтобы проверять тестом без экрана.
///
/// ЗАЧЕМ ОТДЕЛЬНО. Каждое число на графике обязано совпасть с суммой
/// расшифровки, которая откроется по нажатию. Здесь нет НИ ОДНОЙ своей
/// формулы денег: значения берутся из `LedgerBucket`, операции — из
/// `FinanceLedger.drill`, а фильтры только отбирают операции, не пересчитывая
/// их. Раньше графики считались отдельно от таблиц, и «клик по столбцу»
/// показывал бы другие числа.

// ─────────────────────────────────────────────────────────────────────────────
// Время
// ─────────────────────────────────────────────────────────────────────────────

/// Подписи шага разреза по времени.
const Map<LedgerGroup, String> kTimeGroupLabels = <LedgerGroup, String>{
  LedgerGroup.day: 'День',
  LedgerGroup.week: 'Неделя',
  LedgerGroup.month: 'Месяц',
  LedgerGroup.year: 'Год',
};

/// Шаг по умолчанию — по длине периода: до месяца — по дням, до квартала —
/// по неделям, до двух лет — по месяцам, дальше — по годам. Иначе за год
/// было бы 365 столбцов толщиной в волос, а за неделю — один столбец «неделя».
LedgerGroup defaultTimeGroup(DateRange range) {
  final days = range.normalized().days;
  if (days <= 31) return LedgerGroup.day;
  if (days <= 92) return LedgerGroup.week;
  if (days <= 731) return LedgerGroup.month;
  return LedgerGroup.year;
}

/// Точка графика по времени: строка текущего периода и строка прошлого
/// периода с тем же порядковым номером (1-й день к 1-му дню, 2-я неделя ко
/// 2-й неделе).
class TimeSlot {
  const TimeSlot({required this.current, this.previous, this.unmatched});

  final LedgerBucket current;

  /// `null` — в прошлом периоде такой строки нет (он короче), сравнение
  /// выключено или строки несопоставимы ([unmatched]). Это не ноль: столбец
  /// прошлого периода не рисуется.
  final LedgerBucket? previous;

  /// Строка прошлого периода с тем же номером есть, но в ней ДРУГОЕ число
  /// дней (неделя на границе месяца: 1 день против 4) — сопоставлять их
  /// значило бы рисовать рост или падение, которых нет.
  final LedgerBucket? unmatched;
}

/// Сопоставимы ли строки разреза по числу дней: одинаковое число прошедших
/// дней или обе — целые календарные единицы (февраль 28 и 29 дней — оба
/// целые месяцы).
bool comparableBuckets(LedgerBucket a, LedgerBucket b) {
  final da = a.days, db = b.days;
  if (da == null || db == null) return true;
  if (da == db) return true;
  return a.fullUnit && b.fullUnit;
}

/// Выравнивает строки разреза [group] текущего и прошлого периода по
/// порядковому номеру. Текущий период, который ещё идёт, короче — его
/// будущих дней ledger не создаёт, и прошлый период показывается ровно на
/// столько же строк.
///
/// Строки с разным числом дней не сопоставляются (M5): «Прошлый месяц» по
/// неделям за ноябрь 2026 начинается неделей из одного дня (01.11 —
/// воскресенье), октябрь — неделей из четырёх. Раньше их ставили рядом, и
/// график показывал падение в четыре раза, которого не было.
List<TimeSlot> alignTimeSlots(
  FinanceLedger current,
  FinanceLedger? previous,
  LedgerGroup group,
) {
  final cur = current.buckets(group);
  final prev = previous?.buckets(group) ?? const <LedgerBucket>[];
  return <TimeSlot>[
    for (var i = 0; i < cur.length; i++)
      if (i < prev.length && !comparableBuckets(cur[i], prev[i]))
        TimeSlot(current: cur[i], unmatched: prev[i])
      else
        TimeSlot(current: cur[i], previous: i < prev.length ? prev[i] : null),
  ];
}

/// Что сказать под графиком, если часть строк не сопоставлена с прошлым
/// периодом; `null` — все сопоставлены.
String? unmatchedSlotsNote(List<TimeSlot> slots) {
  final bad = slots.where((s) => s.unmatched != null).toList();
  if (bad.isEmpty) return null;
  final list = bad
      .map(
        (s) =>
            '${s.current.label} (${s.current.days} дн.) против '
            '${s.unmatched!.label} (${s.unmatched!.days} дн.)',
      )
      .join('; ');
  return 'Неполные недели и месяцы с разным числом дней с прошлым периодом '
      'не сравниваются — линия прошлого периода у них прервана: $list.';
}

/// Подпись оси X строки [b]: у недели — её первый день В ПЕРИОДЕ, а не
/// понедельник до начала периода.
String timeAxisLabelOf(LedgerBucket b) => timeAxisLabel(
  b.group == LedgerGroup.week ? (b.startIso ?? b.key) : b.key,
  b.group,
);

/// Строка разреза по времени «ещё идёт»: в ней сегодняшний день (сегодня,
/// текущая неделя, месяц, год). Её сумма вырастет до конца дня, и столбец
/// рисуется штриховкой: полный столбец рядом с «вчера» читался бы как
/// провал, которого нет. [today] `null` — неизвестно, ничего не помечаем.
bool isRunningBucket(LedgerBucket b, DateTime? today) {
  if (today == null) return false;
  final iso = DateRange.iso(today);
  final key = switch (b.group) {
    LedgerGroup.day => iso,
    LedgerGroup.week => DateRange.iso(weekStart(today)),
    LedgerGroup.month => iso.substring(0, 7),
    LedgerGroup.year => iso.substring(0, 4),
    _ => null,
  };
  return key != null && b.key == key;
}

/// Короткая подпись оси X для ключа разреза по времени.
String timeAxisLabel(String key, LedgerGroup group) {
  switch (group) {
    case LedgerGroup.day:
    case LedgerGroup.week:
      if (key.length < 10) return key;
      return '${key.substring(8, 10)}.${key.substring(5, 7)}';
    case LedgerGroup.month:
      if (key.length < 7) return key;
      final m = int.tryParse(key.substring(5, 7));
      if (m == null || m < 1 || m > 12) return key;
      return '${kShortMonths[m - 1]} ${key.substring(2, 4)}';
    default:
      return key;
  }
}

const List<String> kShortMonths = <String>[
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

// ─────────────────────────────────────────────────────────────────────────────
// Отбор операций для расшифровки
// ─────────────────────────────────────────────────────────────────────────────

/// Деньги пришли: оплата и оплата долга.
bool opIncome(LedgerOperation o) => o.isIncome;

/// Начисление: прямая продажа и счёт в долг.
bool opAccrual(LedgerOperation o) =>
    o.type == LedgerOpType.sale || o.type == LedgerOpType.invoice;

bool opRefund(LedgerOperation o) => o.type == LedgerOpType.refund;

bool opExpense(LedgerOperation o) => o.type == LedgerOpType.expense;

/// Чистые поступления: поступления и возвраты.
bool opNet(LedgerOperation o) => opIncome(o) || opRefund(o);

/// Финансовый результат: поступления, возвраты, расходы.
bool opResult(LedgerOperation o) => opNet(o) || opExpense(o);

/// Прямые продажи — база среднего чека.
bool opDirectSale(LedgerOperation o) => o.type == LedgerOpType.sale;

/// Оплата долга по счёту.
bool opDebtPayment(LedgerOperation o) => o.type == LedgerOpType.debtPayment;

/// Счёт, выставленный в долг.
bool opInvoice(LedgerOperation o) => o.type == LedgerOpType.invoice;

/// Части столбца строки [b] разреза по времени [group]: «Поступило» —
/// (прямые продажи, оплата долгов), «Начислено» ([accrued]) — (продажи,
/// счета в долг).
///
/// Своей формулы денег здесь нет: части — `Drilldown.received`/`accrued`
/// операций расшифровки ТОЙ ЖЕ строки, отобранных по виду. Их сумма равна
/// значению строки (`LedgerBucket.received`/`accrued`) — это сверяет тест,
/// иначе высота столбца разошлась бы с таблицей и расшифровкой. Строка без
/// значения (раздел не загрузился) — `(null, null)`: части неизвестны, а не
/// нули.
(num?, num?) revenueParts(
  FinanceLedger ledger,
  LedgerGroup group,
  LedgerBucket b, {
  required bool accrued,
}) {
  final total = accrued ? b.accrued : b.received;
  if (total == null) return (null, null);
  final d = ledger.drill(group, b.key);
  if (accrued) {
    return (
      filterDrill(d, opDirectSale).accrued,
      filterDrill(d, opInvoice).accrued,
    );
  }
  return (
    filterDrill(d, opDirectSale).received,
    filterDrill(d, opDebtPayment).received,
  );
}

/// Расшифровка [d], суженная до операций [keep]. Операции не пересчитываются
/// — только отбираются, поэтому сумма отобранного равна столбцу ряда.
Drilldown filterDrill(
  Drilldown d,
  bool Function(LedgerOperation o) keep, {
  String? title,
}) => Drilldown(
  title: title ?? d.title,
  operations: <LedgerOperation>[
    for (final o in d.operations)
      if (keep(o)) o,
  ],
);

/// Расшифровка нескольких строк сразу («Прочие»): операции подряд, свежие
/// сверху — как в самом ledger.
Drilldown mergeDrills(String title, Iterable<Drilldown> parts) {
  final ops = <LedgerOperation>[for (final p in parts) ...p.operations];
  ops.sort((a, b) {
    final byDay = b.day.compareTo(a.day);
    if (byDay != 0) return byDay;
    final ta = a.at, tb = b.at;
    if (ta == null || tb == null) return 0;
    return tb.compareTo(ta);
  });
  return Drilldown(title: title, operations: ops);
}

// ─────────────────────────────────────────────────────────────────────────────
// Рейтинги (услуги, врачи, кассиры, клиники, статьи расходов)
// ─────────────────────────────────────────────────────────────────────────────

/// Порядок рейтинга.
enum RankSort { value, qty }

/// Строка рейтинга. У «Прочих» [keys] — все свёрнутые строки.
class RankedRow {
  const RankedRow({
    required this.keys,
    required this.label,
    required this.value,
    required this.qty,
    required this.refunds,
    required this.operations,
    this.othersCount = 0,
  });

  final List<String> keys;
  final String label;

  /// Значение столбца (начислено, поступило или расходы — по графику).
  final num value;

  /// Услуг (количество) — у услуг и исполнителей.
  final int qty;

  /// Возвраты строки (если раздел возвратов загружен; иначе 0 — и тогда
  /// экран не показывает возвраты вовсе, см. [RankedChart.refundsKnown]).
  final num refunds;

  final int operations;

  /// Сколько строк свёрнуто в «Прочие»; 0 — обычная строка.
  final int othersCount;

  bool get isOthers => othersCount > 0;
}

/// Рейтинг, готовый к показу.
class RankedChart {
  const RankedChart({
    required this.rows,
    required this.total,
    required this.failed,
    required this.refundsKnown,
    this.hiddenCount = 0,
    this.extra,
  });

  /// Строки (последней — «Прочие», если что-то свёрнуто).
  final List<RankedRow> rows;

  /// Σ положительных значений — база долей.
  final num total;

  /// Значения не посчитаны (раздел не загрузился). Рисовать нечего, и это
  /// не «пусто».
  final bool failed;

  /// Возвраты по строкам известны.
  final bool refundsKnown;

  /// Сколько строк свёрнуто.
  final int hiddenCount;

  /// Отдельная строка вне рейтинга (возвраты без разбивки по услугам).
  final RankedRow? extra;

  bool get isEmpty => rows.isEmpty && extra == null;

  /// Доля строки в итоге; `null` — у отрицательной строки или при нулевом
  /// итоге (доля «из ничего» смысла не имеет).
  double? shareOf(RankedRow r) {
    if (total <= 0 || r.value < 0) return null;
    return r.value / total;
  }
}

/// Строит рейтинг из строк разреза.
///
/// [value] — что рисовать столбцом; `null` у строки значит «раздел не
/// загрузился», и тогда весь рейтинг помечается [RankedChart.failed].
/// Строки без значения и без возвратов не показываются: ряд из нулей —
/// шум. [extraKey] — строка, которую показать отдельно, а не в рейтинге
/// (`kUnallocatedRefundKey`: у неё нет начисления, только возвраты).
/// [top] — сколько строк показать; остальные сворачиваются в «Прочие»,
/// если их больше одной (одну строку честнее показать как есть).
RankedChart rankBuckets(
  List<LedgerBucket> buckets, {
  required num? Function(LedgerBucket b) value,
  RankSort sort = RankSort.value,
  int? top = 8,
  String? extraKey,
}) {
  var failed = false;
  var refundsKnown = true;
  RankedRow? extra;
  final rows = <RankedRow>[];
  for (final b in buckets) {
    final v = value(b);
    if (v == null) {
      failed = true;
      continue;
    }
    if (b.refunds == null) refundsKnown = false;
    final row = RankedRow(
      keys: <String>[b.key],
      label: b.label,
      value: v,
      qty: b.qty,
      refunds: b.refunds ?? 0,
      operations: b.operations,
    );
    if (extraKey != null && b.key == extraKey) {
      if (row.refunds != 0 || row.value != 0) extra = row;
      continue;
    }
    if (v == 0 && row.refunds == 0) continue;
    rows.add(row);
  }
  if (failed) {
    return const RankedChart(
      rows: <RankedRow>[],
      total: 0,
      failed: true,
      refundsKnown: false,
    );
  }
  int byValue(RankedRow a, RankedRow b) {
    final c = b.value.compareTo(a.value);
    return c != 0 ? c : a.label.compareTo(b.label);
  }

  rows.sort(
    sort == RankSort.qty
        ? (a, b) {
            final c = b.qty.compareTo(a.qty);
            return c != 0 ? c : byValue(a, b);
          }
        : byValue,
  );
  final total = rows.fold<num>(0, (s, r) => r.value > 0 ? s + r.value : s);
  if (top == null || rows.length <= top + 1) {
    return RankedChart(
      rows: rows,
      total: total,
      failed: false,
      refundsKnown: refundsKnown,
      extra: extra,
    );
  }
  final head = rows.take(top).toList();
  final tail = rows.skip(top).toList();
  final others = RankedRow(
    keys: <String>[for (final r in tail) ...r.keys],
    label: 'Прочие (${tail.length})',
    value: tail.fold<num>(0, (s, r) => s + r.value),
    qty: tail.fold<int>(0, (s, r) => s + r.qty),
    refunds: tail.fold<num>(0, (s, r) => s + r.refunds),
    operations: tail.fold<int>(0, (s, r) => s + r.operations),
    othersCount: tail.length,
  );
  return RankedChart(
    rows: <RankedRow>[...head, others],
    total: total,
    failed: false,
    refundsKnown: refundsKnown,
    hiddenCount: tail.length,
    extra: extra,
  );
}

/// Расшифровка строки рейтинга: обычная строка — `drill` разреза, «Прочие» —
/// все свёрнутые строки вместе.
Drilldown drillRankedRow(FinanceLedger ledger, LedgerGroup group, RankedRow r) {
  if (r.keys.length == 1 && !r.isOthers) {
    return ledger.drill(group, r.keys.single);
  }
  return mergeDrills(r.label, <Drilldown>[
    for (final k in r.keys) ledger.drill(group, k),
  ]);
}

// ─────────────────────────────────────────────────────────────────────────────
// Оси
// ─────────────────────────────────────────────────────────────────────────────

/// «Красивый» шаг оси для диапазона [span] примерно на [ticks] делений:
/// 1, 2, 2.5, 5 × 10ⁿ. Без него деления были бы 3 718 и 7 436 сом.
double niceStep(num span, {int ticks = 4}) {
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

/// Сумма для подписи оси: «0», «900», «12 тыс», «1,5 млн». Единица — «сом» —
/// подписана над осью, полные суммы — в подсказке и расшифровке.
String compactSom(num v) {
  final a = v.abs();
  final sign = v < 0 ? '−' : '';
  String trim(double x) {
    final s = x.toStringAsFixed(x >= 10 ? 0 : 1);
    return (s.endsWith('.0') ? s.substring(0, s.length - 2) : s).replaceAll(
      '.',
      ',',
    );
  }

  if (a >= 1000000) return '$sign${trim(a / 1000000)} млн';
  if (a >= 1000) return '$sign${trim(a / 1000)} тыс';
  return '$sign${trim(a.toDouble())}';
}

/// Процент с одним знаком после запятой: «12,5».
String percentText(double p) => p.abs().toStringAsFixed(1).replaceAll('.', ',');
