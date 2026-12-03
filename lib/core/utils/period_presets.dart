/// Пресеты периода для «Финансов» и отчётов и сравнение с предыдущим
/// аналогичным периодом (PLAN.md §4).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ [DateRange.previous]. Тот берёт «столько же дней сразу
/// перед» — для произвольного периода это верно, но для календарных периодов
/// врёт: «предыдущий» для декабря (31 день) начинался 31 октября, а для
/// февраля — с конца декабря. Сравнение «месяц к месяцу» сравнивало куски
/// разных месяцев. Здесь месяц сравнивается с прошлым месяцем, неделя — с
/// прошлой неделей (пн–вс), год — с прошлым годом, и только произвольный
/// период — с отрезком той же длины перед ним.
///
/// Пресеты раньше жили копиями в каждом экране (отчёты — пять своих, история
/// кассы и журнал — по собственной `_lastDays`). Теперь — одно место.
library;

import 'date_range.dart';

/// Пресет периода.
enum PeriodPreset {
  today,
  yesterday,
  last7,
  last30,
  thisWeek,
  lastWeek,
  thisMonth,
  lastMonth,
  thisYear,
  custom,
}

/// Порядок пресетов на полосе периода.
const List<PeriodPreset> kPeriodPresets = PeriodPreset.values;

/// Подписи пресетов.
const Map<PeriodPreset, String> kPeriodPresetLabels = <PeriodPreset, String>{
  PeriodPreset.today: 'Сегодня',
  PeriodPreset.yesterday: 'Вчера',
  PeriodPreset.last7: '7 дней',
  PeriodPreset.last30: '30 дней',
  PeriodPreset.thisWeek: 'Эта неделя',
  PeriodPreset.lastWeek: 'Прошлая неделя',
  PeriodPreset.thisMonth: 'Этот месяц',
  PeriodPreset.lastMonth: 'Прошлый месяц',
  PeriodPreset.thisYear: 'Этот год',
  PeriodPreset.custom: 'Произвольный',
};

/// Как назвать предыдущий аналогичный период — для подписи «к …» у дельты.
const Map<PeriodPreset, String> kPreviousPeriodLabels = <PeriodPreset, String>{
  PeriodPreset.today: 'вчера',
  PeriodPreset.yesterday: 'позавчера',
  PeriodPreset.last7: 'предыдущие 7 дней',
  PeriodPreset.last30: 'предыдущие 30 дней',
  PeriodPreset.thisWeek: 'прошлая неделя',
  PeriodPreset.lastWeek: 'позапрошлая неделя',
  PeriodPreset.thisMonth: 'прошлый месяц',
  PeriodPreset.lastMonth: 'позапрошлый месяц',
  PeriodPreset.thisYear: 'прошлый год',
  PeriodPreset.custom: 'предыдущий период той же длины',
};

/// Как назвать ТЕ ЖЕ ПРОШЕДШИЕ дни прошлого периода — когда текущий ещё идёт
/// (см. [previousPeriod], решение владельца D-4). Пресеты, которые не
/// заходят за сегодня («Сегодня», «7 дней», прошлые периоды), сюда не
/// попадают: их прошлый период берётся целиком.
const Map<PeriodPreset, String> kSameDaysLabels = <PeriodPreset, String>{
  PeriodPreset.thisWeek: 'те же дни прошлой недели',
  PeriodPreset.thisMonth: 'те же дни прошлого месяца',
  PeriodPreset.thisYear: 'те же дни прошлого года',
  PeriodPreset.custom: 'те же дни предыдущего периода',
};

/// «К чему» сравнивается дельта на карточке, когда сравниваются те же
/// прошедшие дни: «к тем же дням прошлого месяца».
const Map<PeriodPreset, String> kSameDaysVersus = <PeriodPreset, String>{
  PeriodPreset.thisWeek: 'к тем же дням прошлой недели',
  PeriodPreset.thisMonth: 'к тем же дням прошлого месяца',
  PeriodPreset.thisYear: 'к тем же дням прошлого года',
  PeriodPreset.custom: 'к тем же дням предыдущего периода',
};

/// Названия месяцев (именительный падеж) — для подписей периодов и
/// столбцов графиков.
const List<String> kRuMonths = <String>[
  'январь',
  'февраль',
  'март',
  'апрель',
  'май',
  'июнь',
  'июль',
  'август',
  'сентябрь',
  'октябрь',
  'ноябрь',
  'декабрь',
];

/// Календарная дата без времени. Арифметика — через конструктор
/// `DateTime(y, m, d ± n)`, а не через `Duration`: сутки в местном времени
/// не всегда 24 часа (переход на летнее время на устройстве в другой зоне),
/// и вычитание `Duration(days: 1)` из полуночи давало бы 23:00 того же дня.
DateTime _d(DateTime x) => DateTime(x.year, x.month, x.day);

DateTime _addDays(DateTime x, int days) =>
    DateTime(x.year, x.month, x.day + days);

/// Понедельник недели, в которую попадает [x] (неделя пн–вс).
DateTime weekStart(DateTime x) => _addDays(_d(x), -(x.weekday - 1));

/// Неделя пн–вс, содержащая [x].
DateRange weekOf(DateTime x) {
  final mon = weekStart(x);
  return DateRange(mon, _addDays(mon, 6));
}

/// Календарный год, содержащий [x].
DateRange yearOf(DateTime x) =>
    DateRange(DateTime(x.year, 1, 1), DateTime(x.year, 12, 31));

/// Период пресета [preset] на момент [now].
///
/// [custom] обязателен для [PeriodPreset.custom] (границы нормализуются).
/// «Эта неделя», «Этот месяц», «Этот год» — ПОЛНЫЕ календарные периоды
/// (пн–вс, 1-е – последнее число, 1 января – 31 декабря), как они названы;
/// дни после сегодняшнего в них ещё не наступили, и экран обязан не рисовать
/// их нулями (см. [PeriodSelection.endsAfter]).
DateRange resolvePeriod(
  PeriodPreset preset, {
  DateTime? now,
  DateRange? custom,
}) {
  final n = _d(now ?? DateTime.now());
  switch (preset) {
    case PeriodPreset.today:
      return DateRange.day(n);
    case PeriodPreset.yesterday:
      return DateRange.day(_addDays(n, -1));
    case PeriodPreset.last7:
      return DateRange(_addDays(n, -6), n);
    case PeriodPreset.last30:
      return DateRange(_addDays(n, -29), n);
    case PeriodPreset.thisWeek:
      return weekOf(n);
    case PeriodPreset.lastWeek:
      return weekOf(_addDays(n, -7));
    case PeriodPreset.thisMonth:
      return DateRange.month(n);
    case PeriodPreset.lastMonth:
      return DateRange.month(DateTime(n.year, n.month - 1));
    case PeriodPreset.thisYear:
      return yearOf(n);
    case PeriodPreset.custom:
      if (custom == null) {
        throw ArgumentError('Для произвольного периода нужны даты.');
      }
      final c = custom.normalized();
      return DateRange(_d(c.from), _d(c.to));
  }
}

/// Предыдущий АНАЛОГИЧНЫЙ период для [range], выбранного пресетом [preset].
///
/// * день → предыдущий день;
/// * «7/30 дней» и произвольный → столько же дней сразу перед;
/// * неделя → предыдущая неделя пн–вс;
/// * месяц → предыдущий календарный месяц целиком (для марта — весь
///   февраль, а не «31 день перед 1 марта»);
/// * год → предыдущий календарный год.
///
/// Считается от самого [range], а не от «сегодня»: так «прошлый месяц» у
/// «прошлого месяца» — позапрошлый, а не снова прошлый.
///
/// [today] — если текущий период ЗАХОДИТ ЗА СЕГОДНЯ (идёт: «этот месяц» 3
/// декабря), прошлый берётся не целиком, а за те же прошедшие дни: 1–3
/// декабря против 1–3 ноября, эта неделя пн–чт против прошлой пн–чт
/// (решение владельца D-4). Раньше 3 дня декабря сравнивались с 30 днями
/// ноября, и каждая карточка показывала «падение» на 90 % — ложный сигнал,
/// который сопровождала только сноска под блоком сравнения. Период, целиком
/// лежащий в прошлом, сравнивается с полным прошлым, как раньше.
DateRange previousPeriod(
  PeriodPreset preset,
  DateRange range, {
  DateTime? today,
}) {
  final full = _previousFull(preset, range);
  if (today == null || !runsPastToday(range, today)) return full;
  final r = range.normalized();
  final t = _d(today);
  final from = _d(full.from);
  final fullTo = _d(full.to);
  DateTime to;
  if (preset == PeriodPreset.thisYear) {
    // Год — по числу и месяцу, а не сдвигом на число дней: в високосном
    // году «по 3 декабря» сдвигом дало бы 4 декабря прошлого.
    final y = from.year + (t.year - r.from.year);
    final last = DateTime(y, t.month + 1, 0).day;
    to = DateTime(y, t.month, t.day > last ? last : t.day);
  } else {
    // Неделя, месяц, произвольный: столько же прошедших дней от начала. У
    // месяца это то же число («по 3-е»), а у 31 марта — весь февраль: дней
    // больше, чем в нём есть, не бывает.
    to = _addDays(from, t.difference(_d(r.from)).inDays);
  }
  if (to.isAfter(fullTo)) to = fullTo;
  return DateRange(from, to);
}

/// Идёт ли период [range] на [today]: в нём есть дни после сегодня, а
/// начало — не позже сегодня (период целиком в будущем «идущим» не считается:
/// прошедших дней в нём нет).
bool runsPastToday(DateRange range, DateTime today) {
  final r = range.normalized();
  final t = DateRange.iso(today);
  return r.toIso.compareTo(t) > 0 && r.fromIso.compareTo(t) <= 0;
}

DateRange _previousFull(PeriodPreset preset, DateRange range) {
  final r = range.normalized();
  final from = _d(r.from);
  switch (preset) {
    case PeriodPreset.today:
    case PeriodPreset.yesterday:
      return DateRange.day(_addDays(from, -1));
    case PeriodPreset.thisWeek:
    case PeriodPreset.lastWeek:
      return weekOf(_addDays(weekStart(from), -7));
    case PeriodPreset.thisMonth:
    case PeriodPreset.lastMonth:
      return DateRange.month(DateTime(from.year, from.month - 1));
    case PeriodPreset.thisYear:
      return yearOf(DateTime(from.year - 1));
    case PeriodPreset.last7:
    case PeriodPreset.last30:
    case PeriodPreset.custom:
      final days = _d(r.to).difference(from).inDays.abs() + 1;
      final to = _addDays(from, -1);
      return DateRange(_addDays(to, -(days - 1)), to);
  }
}

/// Выбранный период: пресет, его даты и предыдущий аналогичный.
class PeriodSelection {
  PeriodSelection._(this.preset, this.range, DateTime today)
    : previous = previousPeriod(preset, range, today: today),
      sameDays = runsPastToday(range, today);

  /// Период по пресету на момент [now].
  factory PeriodSelection.of(
    PeriodPreset preset, {
    DateTime? now,
    DateRange? custom,
  }) {
    final at = now ?? DateTime.now();
    return PeriodSelection._(
      preset,
      resolvePeriod(preset, now: at, custom: custom),
      at,
    );
  }

  /// Произвольный период.
  factory PeriodSelection.custom(DateRange range, {DateTime? now}) =>
      PeriodSelection.of(PeriodPreset.custom, now: now, custom: range);

  final PeriodPreset preset;
  final DateRange range;

  /// Предыдущий аналогичный период — для сравнения. Если [range] ещё идёт
  /// ([sameDays]) — те же прошедшие дни прошлого периода, а не он целиком.
  final DateRange previous;

  /// Текущий период заходит за сегодня, и сравнивается он с ТЕМИ ЖЕ
  /// прошедшими днями прошлого (D-4). Подписи обязаны это сказать: «к
  /// прошлому месяцу» при сравнении с 1–3 ноября было бы неправдой.
  final bool sameDays;

  /// Подпись пресета («Этот месяц»).
  String get presetLabel => kPeriodPresetLabels[preset]!;

  /// Подпись дат: «декабрь 2026», «2026 год», «за 02.12.2026», иначе
  /// «за период 01.12.2026 – 07.12.2026».
  String get label => periodLabel(range);

  /// Подпись предыдущего периода с датами: «прошлый месяц (ноябрь 2026)»,
  /// а у идущего — «те же дни прошлого месяца (01.11.2026 – 03.11.2026)».
  String get previousLabel {
    final name = sameDays
        ? (kSameDaysLabels[preset] ?? kSameDaysLabels[PeriodPreset.custom]!)
        : kPreviousPeriodLabels[preset];
    return '$name (${periodLabel(previous, bare: true)})';
  }

  /// «К чему» дельта карточки: «к прошлому» или «к тем же дням прошлого
  /// месяца».
  String get versusLabel => sameDays
      ? (kSameDaysVersus[preset] ?? kSameDaysVersus[PeriodPreset.custom]!)
      : 'к прошлому';

  /// Есть ли в периоде дни позже [today] — они ещё не наступили, и на
  /// графике их нельзя рисовать нулями.
  bool endsAfter(DateTime today) =>
      range.toIso.compareTo(DateRange.iso(today)) > 0;

  // [previous] — в равенстве: «этот месяц» 3 и 4 декабря — один и тот же
  // период, но прошлый у них разный (1–3 и 1–4 ноября). Без этого
  // обновление после полуночи считало бы выбор неизменным и сравнивало бы
  // с устаревшим отрезком.
  @override
  bool operator ==(Object other) =>
      other is PeriodSelection &&
      other.preset == preset &&
      other.range == range &&
      other.previous == previous;

  @override
  int get hashCode => Object.hash(preset, range, previous);

  @override
  String toString() => 'PeriodSelection($preset, $range)';
}

/// Человеческая подпись периода. Целый месяц — «декабрь 2026», целый год —
/// «2026 год», один день и прочее — как [DateRange.label]. [bare] — без
/// предлога «за» (для подстановки в скобки).
String periodLabel(DateRange range, {bool bare = false}) {
  final r = range.normalized();
  final from = _d(r.from), to = _d(r.to);
  if (from.day == 1 &&
      from.month == 1 &&
      to.month == 12 &&
      to.day == 31 &&
      from.year == to.year) {
    return '${from.year} год';
  }
  final month = DateRange.month(from);
  if (r == month) return '${kRuMonths[from.month - 1]} ${from.year}';
  if (r.isSingleDay) {
    return bare ? DateRange.dmy(from) : r.label;
  }
  return bare ? '${DateRange.dmy(from)} – ${DateRange.dmy(to)}' : r.label;
}
