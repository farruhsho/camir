/// Журнал посещений: строки, отбор, итоги и период — чистыми функциями.
///
/// ЗАЧЕМ ЖУРНАЛ. Регистратура показывает только СЕГОДНЯ: вчерашний
/// неоплаченный визит из неё пропадал, и оплатить или отменить его было
/// неоткуда — он навсегда висел «ожидает оплаты» в дебиторке (PLAN фаза 1,
/// «вчерашний неоплаченный визит виден и оплачивается»).
///
/// Здесь — то, что журнал решает: какие строки показать, что о них сказать
/// и как честно подвести итог, когда выборка усечена. Проверяется тестами
/// без Firestore.
library;

import '../../../core/auth/clinic_types.dart'
    show clinicToday, kClinicUtcOffset;
import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart';
import '../../visits/domain/visit.dart';
import 'visit_journal_status.dart';

/// Пресеты периода журнала: сегодня, вчера, неделя, месяц, произвольный.
const List<PeriodPreset> kJournalPresets = <PeriodPreset>[
  PeriodPreset.today,
  PeriodPreset.yesterday,
  PeriodPreset.last7,
  PeriodPreset.thisMonth,
  PeriodPreset.custom,
];

/// Подписи пресетов журнала («7 дней» — это и есть «неделя» журнала: от
/// сегодня назад, а не календарная неделя, у которой половина дней ещё не
/// наступила).
String journalPresetLabel(PeriodPreset p) => switch (p) {
  PeriodPreset.last7 => 'Неделя',
  PeriodPreset.thisMonth => 'Месяц',
  _ => kPeriodPresetLabels[p] ?? p.name,
};

/// Период журнала — по БИШКЕКУ, а не по поясу устройства.
///
/// День посещения пишется бишкекским ([clinicTodayIso]); если бы «сегодня»
/// журнала считалось по часам компьютера, то после полуночи по Бишкеку на
/// машине с поясом западнее журнал «Сегодня» показывал бы вчерашний день, и
/// только что записанный пациент в нём не находился.
DateRange journalRange(
  PeriodPreset preset, {
  DateTime? now,
  DateRange? custom,
}) {
  final today = clinicToday(now);
  // clinicToday — дата в UTC-представлении (г, м, д Бишкека); пресеты
  // работают с местной календарной датой — переносим только г/м/д.
  return resolvePeriod(
    preset,
    now: DateTime(today.year, today.month, today.day),
    custom: custom,
  ).normalized();
}

/// Строка журнала: посещение и его выведенный статус.
class JournalRow {
  const JournalRow({required this.visit, required this.status});

  final Visit visit;
  final VisitStatusView status;
}

/// Подходит ли строка под отбор по статусу (`null` — все).
bool journalRowMatches(JournalRow row, JournalStatus? filter) =>
    filter == null || row.status.status == filter;

/// Сколько загруженных посещений выпало из отбора [filter] ТОЛЬКО потому,
/// что их возвраты не проверены (платёж не прочитан: нет права кассы, сбой,
/// нет связи, платёж не найден).
///
/// Такое бывает лишь у отбора «Возвращено»: посещение с непрочитанным
/// платежом показано «Оплачен?» и под «Оплачен»/«Завершён» попадает, а под
/// «Возвращено» — нет, хотя возврат у него мог быть. Раньше экран в этом
/// случае писал «Посещений со статусом «Возвращено» за период нет» без
/// оговорки — например, регистратору без права кассы, у которого не
/// прочитан НИ ОДИН платёж.
int journalUncheckedHidden(Iterable<JournalRow> all, JournalStatus? filter) {
  if (filter != JournalStatus.refunded) return 0;
  return all
      .where(
        (r) =>
            r.status.refund == VisitRefund.unknown &&
            !journalRowMatches(r, filter),
      )
      .length;
}

/// Время записи посещения по Бишкеку `ЧЧ:ММ`; без момента — `null`, и
/// экран пишет «время не записано», а не «00:00».
String? journalTimeOf(Visit v) {
  final at = v.createdAt;
  if (at == null) return null;
  final b = at.toUtc().add(kClinicUtcOffset);
  return '${b.hour.toString().padLeft(2, '0')}:'
      '${b.minute.toString().padLeft(2, '0')}';
}

/// Итоги загруженной части журнала.
///
/// Суммы — по ЗАГРУЖЕННЫМ строкам. Если выборка усечена ([JournalPage.
/// hasMore]), экран обязан сказать, что это итог части периода, а не всего
/// ([journalTotalsCaveat]).
class JournalTotals {
  const JournalTotals({
    required this.count,
    required this.registeredSum,
    required this.awaitingCount,
    required this.awaitingSum,
    required this.paidSum,
    required this.refundedSum,
    required this.moneyUnknown,
    required this.cancelled,
    required this.noShow,
  });

  /// Сколько посещений в строках.
  final int count;

  /// Цена записанных посещений — без отменённых и неявок.
  final num registeredSum;

  /// Ждут оплаты: сколько и на какую сумму.
  final int awaitingCount;
  final num awaitingSum;

  /// Принято по платежам посещений, чьи платежи прочитаны.
  final num paidSum;

  /// Возвращено по ним же.
  final num refundedSum;

  /// Оплаченных посещений, чьи платежи прочитать не удалось: их денег нет
  /// ни в [paidSum], ни в [refundedSum] — и это не ноль.
  final int moneyUnknown;

  final int cancelled;
  final int noShow;
}

/// Итоги строк [rows].
JournalTotals journalTotals(Iterable<JournalRow> rows) {
  var count = 0, awaitingCount = 0, moneyUnknown = 0, cancelled = 0;
  var noShow = 0;
  num registered = 0, awaiting = 0, paid = 0, refunded = 0;
  for (final r in rows) {
    count++;
    final v = r.visit;
    final price = v.servicePrice ?? 0;
    switch (r.status.status) {
      case JournalStatus.cancelled:
        cancelled++;
        continue;
      case JournalStatus.noShow:
        noShow++;
        continue;
      case JournalStatus.awaitingPayment:
        awaitingCount++;
        awaiting += price;
      default:
        break;
    }
    registered += price;
    if (r.status.refund == VisitRefund.unknown) {
      moneyUnknown++;
    } else {
      paid += r.status.paid ?? 0;
      refunded += r.status.refunded ?? 0;
    }
  }
  return JournalTotals(
    count: count,
    registeredSum: registered,
    awaitingCount: awaitingCount,
    awaitingSum: awaiting,
    paidSum: paid,
    refundedSum: refunded,
    moneyUnknown: moneyUnknown,
    cancelled: cancelled,
    noShow: noShow,
  );
}

/// Оговорка к итогам словами или `null`, если итоги — за весь период.
///
/// [hasMore] — сервер отдал не все посещения периода (страница). [offline] —
/// ответ из кэша устройства. [loaded] — сколько посещений загружено с
/// сервера (до отбора по статусу на клиенте). [uncheckedHidden] — сколько
/// посещений не попало в отбор из-за непроверенных возвратов
/// ([journalUncheckedHidden]).
String? journalTotalsCaveat({
  required bool hasMore,
  required bool offline,
  required int loaded,
  required int moneyUnknown,
  int uncheckedHidden = 0,
}) {
  final parts = <String>[
    if (offline)
      'Нет связи с сервером — показаны только посещения, сохранённые на этом '
          'устройстве; итоги неполные.',
    if (hasMore)
      'Загружены первые $loaded посещений периода — за период их больше. '
          'Итоги — только по загруженным; нажмите «Загрузить ещё» или '
          'сузьте период.',
    if (moneyUnknown > 0)
      'У $moneyUnknown оплаченных посещений платёж не прочитан — их денег '
          'нет в строках «Принято» и «Возвращено».',
    if (uncheckedHidden > 0)
      'Ещё у $uncheckedHidden оплаченных посещений возвраты не проверены '
          '(платёж не прочитан) — среди них могут быть возвращённые, в этот '
          'список они не попали.',
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// Что сказать, когда после отбора строк не осталось.
///
/// «Посещений нет» — только если загружен ВЕСЬ период и ответил сервер:
/// иначе это «среди загруженных нет».
///
/// [uncheckedHidden] — посещения, которые в отбор не попали только из-за
/// непроверенных возвратов ([journalUncheckedHidden]): при них «нет» —
/// неправда, есть только «среди проверенных нет».
String journalEmptyText({
  required bool hasMore,
  required bool offline,
  required JournalStatus? filter,
  required bool patientPicked,
  int uncheckedHidden = 0,
}) {
  if (offline) {
    return 'Нет связи с сервером — среди посещений, сохранённых на этом '
        'устройстве, подходящих нет. Журнал не проверен.';
  }
  if (hasMore) {
    return 'Среди загруженных посещений подходящих нет — но загружен не весь '
        'период. Нажмите «Загрузить ещё».';
  }
  if (uncheckedHidden > 0) {
    return 'Среди посещений с проверенными платежами подходящих нет — но у '
        '$uncheckedHidden оплаченных посещений возвраты не проверены (платёж '
        'не прочитан). Это НЕ значит, что возвратов не было.';
  }
  final what = filter == null
      ? 'Посещений'
      : 'Посещений со статусом «${kJournalStatusLabels[filter]}»';
  return patientPicked
      ? '$what этого пациента за период нет'
      : '$what за период нет';
}
