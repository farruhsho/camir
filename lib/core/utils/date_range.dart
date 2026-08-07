/// Период для отчётов — пара календарных дат ВКЛЮЧИТЕЛЬНО.
///
/// Вся касса и все журналы «Цадмира» хранят день строкой ISO `YYYY-MM-DD`
/// (поля `day`, `date`, `refund_day`). ISO-даты сортируются лексикографически,
/// поэтому диапазон по строке — это обычный `>=` / `<=` в Firestore, без
/// отдельных полей-таймстампов и без новых индексов: существующие
/// `(clinic_id, day)` покрывают такие запросы.
///
/// Появился потому, что до сих пор во всей системе не было НИ ОДНОГО периодного
/// среза, кроме зашитого графика выручки за 7 дней: репозитории умели только
/// `*Today()`. Из-за этого директор не мог увидеть ни неделю, ни месяц, а любой
/// отчёт заканчивался вместе с рабочим днём.
library;

/// Календарный период (обе границы включительно).
class DateRange {
  const DateRange(this.from, this.to);

  /// Начало периода (местная календарная дата, время игнорируется).
  final DateTime from;

  /// Конец периода включительно.
  final DateTime to;

  /// Один день.
  factory DateRange.day(DateTime d) => DateRange(d, d);

  /// Сегодня.
  factory DateRange.today({DateTime? now}) {
    final n = now ?? DateTime.now();
    return DateRange.day(n);
  }

  /// Последние [days] дней, включая сегодня (7 → «сегодня и 6 предыдущих»).
  factory DateRange.lastDays(int days, {DateTime? now}) {
    final n = _dateOnly(now ?? DateTime.now());
    return DateRange(n.subtract(Duration(days: days - 1)), n);
  }

  /// Календарный месяц, в который попадает [d] (1-е число → последнее).
  factory DateRange.month(DateTime d) {
    final first = DateTime(d.year, d.month);
    // День 0 следующего месяца = последний день текущего; работает и в декабре
    // (DateTime нормализует 13-й месяц в январь следующего года).
    final last = DateTime(d.year, d.month + 1, 0);
    return DateRange(first, last);
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// `ГГГГ-ММ-ДД` — формат, в котором день лежит в Firestore.
  static String iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// `ДД.ММ.ГГГГ` — формат, в котором день показывается пользователю.
  static String dmy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.'
      '${d.year.toString().padLeft(4, '0')}';

  String get fromIso => iso(from);
  String get toIso => iso(to);

  /// Период схлопнут в один день.
  bool get isSingleDay => fromIso == toIso;

  /// Длительность периода в днях (1 — один день).
  int get days => to.difference(_dateOnly(from)).inDays.abs() + 1;

  /// Подпись для шапки отчёта: «за 02.08.2026» либо «за период … – …».
  String get label =>
      isSingleDay ? 'за ${dmy(from)}' : 'за период ${dmy(from)} – ${dmy(to)}';

  /// Границы в правильном порядке — на случай, если пользователь выбрал «от»
  /// позже, чем «до».
  DateRange normalized() =>
      fromIso.compareTo(toIso) <= 0 ? this : DateRange(to, from);

  /// Попадает ли ISO-день в период (сравнение строк — ISO лексикографичен).
  bool containsIso(String dayIso) =>
      dayIso.compareTo(fromIso) >= 0 && dayIso.compareTo(toIso) <= 0;

  /// Предыдущий период той же длины — для сравнения «месяц к месяцу».
  DateRange previous() {
    final n = days;
    final newTo = _dateOnly(from).subtract(const Duration(days: 1));
    return DateRange(newTo.subtract(Duration(days: n - 1)), newTo);
  }

  @override
  String toString() => '$fromIso..$toIso';

  @override
  bool operator ==(Object other) =>
      other is DateRange && other.fromIso == fromIso && other.toIso == toIso;

  @override
  int get hashCode => Object.hash(fromIso, toIso);
}
