/// Сборка входа единого расчёта ([LedgerInput]) из УЖЕ прочитанных
/// документов — чистая часть загрузчика «Финансов».
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЗАПРОСОВ. Все решения загрузчика — что считать сбоем
/// раздела, что усечением, какая смена «текущая», чьё имя показать, как
/// сложить несколько клиник — раньше жили бы рядом с вызовами Firestore, где
/// их не проверить без эмулятора. Именно в таких непроверяемых местах в этом
/// проекте и жили дефекты (`refineSearchBatch`, «двойной вычет возвратов»).
/// Здесь — только данные на входе и данные на выходе, и всё это покрыто
/// тестами (`test/finance_loader_test.dart`).
///
/// Главное правило файла — отсутствие данных не превращается в ноль:
///  * раздел, который не прочитался, попадает в `LedgerCompleteness.failed`,
///    и показатели, которые от него зависят, становятся `null`;
///  * выборка, упёршаяся в потолок, — в `truncated` («не меньше»);
///  * документ, который не разобрался, — в `unreadable` (счётом, а не молча);
///  * то, что не посчитано по причине, не выражаемой неполнотой (касса не
///    читается, несколько открытых смен), объясняется словами в [ClinicLoad.notes].
library;

import '../../../core/utils/date_range.dart';
import '../../payments/data/open_shift.dart' show OpenCash;
import '../../payments/domain/cash_expense.dart';
import '../../payments/domain/cash_shift.dart';
import '../../payments/domain/cash_withdrawal.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import '../domain/cash_adjustment.dart';
import '../domain/doc_parse.dart';
import '../domain/finance_ledger.dart';
import '../domain/payment_refund.dart';

/// Прочитанный документ: id и поля.
typedef RawDoc = ({String id, Map<String, dynamic> data});

/// Одна прочитанная выборка: документы и признаки её полноты.
class RawSection {
  const RawSection(this.docs, {this.truncated = false, this.fromCache = false})
    : error = null;

  /// Выборка не прочиталась. Документов нет — и это НЕ «документов нет».
  const RawSection.failed(Object this.error)
    : docs = const <RawDoc>[],
      truncated = false,
      fromCache = false;

  static const RawSection empty = RawSection(<RawDoc>[]);

  final List<RawDoc> docs;

  /// Выборка упёрлась в потолок: прочитана часть.
  final bool truncated;

  /// Ответ взят из памяти устройства (нет связи) — может быть устаревшим.
  final bool fromCache;

  /// Ошибка чтения; `null` — прочитано.
  final Object? error;

  bool get failed => error != null;

  /// Склейка частей одной выборки (пачки `whereIn` по 30 значений). Сбой
  /// любой части — сбой всей выборки: пропустить пачку молча значило бы
  /// выдать часть за целое.
  static RawSection combine(Iterable<RawSection> parts) {
    final list = parts.toList();
    for (final p in list) {
      if (p.failed) return RawSection.failed(p.error!);
    }
    return RawSection(
      <RawDoc>[for (final p in list) ...p.docs],
      truncated: list.any((p) => p.truncated),
      fromCache: list.any((p) => p.fromCache),
    );
  }
}

/// Документы окна открытой смены — когда смена открыта раньше начала периода
/// и её остаток по документам периода не посчитать.
class ShiftWindowRaw {
  const ShiftWindowRaw({
    this.payments = RawSection.empty,
    this.refundedPayments = RawSection.empty,
    this.refunds = RawSection.empty,
    this.expenses = RawSection.empty,
    this.withdrawals = RawSection.empty,
    this.adjustments = RawSection.empty,
    this.invoices,
  });

  final RawSection payments;
  final RawSection refundedPayments;
  final RawSection refunds;
  final RawSection expenses;
  final RawSection withdrawals;
  final RawSection adjustments;

  /// `null` — «Долги» выключены, счета не запрашивались.
  final RawSection? invoices;

  Iterable<RawSection> get sections => <RawSection>[
    payments,
    refundedPayments,
    refunds,
    expenses,
    withdrawals,
    adjustments,
    ?invoices,
  ];
}

/// Документы дебиторской задолженности «на сейчас».
class ReceivablesRaw {
  const ReceivablesRaw({
    this.invoices,
    this.payments = RawSection.empty,
    this.awaitingVisits,
    this.visitsDenied = false,
    this.scans = const <RawSection>[],
    this.refunds,
    this.visitPayments,
  });

  /// Открытые счета и счета, по которым долг мог вернуться или ещё
  /// существовал на конец периода. `null` — «Долги» выключены.
  final RawSection? invoices;

  /// Документы возврата (`payment_refunds`) по платежам счетов — с датами,
  /// для задолженности «на дату в прошлом». `null` — не читали (тогда
  /// возвраты учитываются по текущему `refunded_amount`, как раньше).
  final RawSection? refunds;

  /// Платежи по приёмам «ждёт оплаты» (`payments.visit_id` пачками по 30):
  /// приём с проведённым платежом — не долг (наследие двух раздельных
  /// записей «платёж» и «приём оплачен»). `null` — не читали; сбой — оплата
  /// приёмов не проверена, и это говорится словами.
  final RawSection? visitPayments;

  /// Платежи со ссылкой на эти счета.
  final RawSection payments;

  /// Приёмы «ждёт оплаты». `null` — «Регистратура» выключена.
  final RawSection? awaitingVisits;

  /// Приёмы прочитать нельзя (нет права) — неоплаченные приёмы неизвестны.
  final bool visitsDenied;

  /// Вспомогательные выборки, по которым искали счета с вернувшимся долгом
  /// (возвраты, платежи после конца периода). Их документы в расчёт не
  /// идут, но их сбой или усечение означают, что долг мог остаться
  /// ненайденным.
  final List<RawSection> scans;
}

/// Всё, что прочитано по одной клинике за период.
///
/// Поле `null` — выборку НЕ запрашивали (модуль выключен, нет права), это
/// не сбой. Сбой — `RawSection.failed`.
class ClinicRaw {
  const ClinicRaw({
    required this.clinicId,
    this.clinicName,
    this.payments = RawSection.empty,
    this.refundedPayments = RawSection.empty,
    this.refunds = RawSection.empty,
    this.invoices,
    this.expenses = RawSection.empty,
    this.withdrawals = RawSection.empty,
    this.adjustments = RawSection.empty,
    this.shifts = RawSection.empty,
    this.visits,
    this.visitsDenied = false,
    this.medClosed = false,
    this.openCash,
    this.openCashError,
    this.openShifts,
    this.openShiftWindow,
    this.receivables,
    this.lookup = RawSection.empty,
    this.staff,
    this.staffDenied = false,
    this.postCloseAdjustments,
    this.closedShift,
    this.closedShiftAdjustments,
  });

  final String clinicId;
  final String? clinicName;

  /// Платежи с `day` в периоде.
  final RawSection payments;

  /// Платежи с `refund_day` в периоде (старые и полные новые возвраты).
  final RawSection refundedPayments;

  /// `payment_refunds` с `refund_day` в периоде.
  final RawSection refunds;

  /// Счета с `day` в периоде; `null` — «Долги» выключены.
  final RawSection? invoices;

  final RawSection expenses;
  final RawSection withdrawals;
  final RawSection adjustments;

  /// Смены с `day` в периоде с запасом назад (см. [kShiftLookbackDays]).
  final RawSection shifts;

  /// Приёмы с `day` в периоде; `null` — не запрашивались.
  final RawSection? visits;

  /// Приёмы не запрашивались, потому что у сотрудника нет права их читать.
  final bool visitsDenied;

  /// Приёмы и счета не запрашивались: владелец платформы без разрешения
  /// клиники на медданные (фаза 5ж).
  final bool medClosed;

  /// Касса и её открытая смена так, как их читает касса (`readOpenCash`):
  /// `null` — не читали (или чтение упало — тогда [openCashError]).
  final OpenCash? openCash;

  /// Ошибка чтения кассы; остаток наличных тогда неизвестен.
  final Object? openCashError;

  /// Все смены в статусе «открыта» — чтобы назвать «сирот» (незакрытые
  /// смены вне замка кассы); `null` — не читали.
  final RawSection? openShifts;

  /// Документы открытой смены, если она открыта раньше начала периода.
  final ShiftWindowRaw? openShiftWindow;

  /// `null` — задолженность не ведётся (нет ни «Долгов», ни «Регистратуры»).
  final ReceivablesRaw? receivables;

  /// Платежи, дочитанные по id для возвратов, чей платёж вне периода.
  final RawSection lookup;

  /// Справочник специалистов (имена); `null` — не читали.
  final RawSection? staff;

  /// Справочник не читали, потому что правила его этому сотруднику не
  /// откроют (нет ни одного из прав, при которых `specialists` читается).
  /// Это не сбой: ошибки нет, в журнал ошибок ничего не пишется, а люди
  /// подписаны «Сотрудник».
  final bool staffDenied;

  /// Поправки закрытых смен периода по `target_shift_id` (обычно внесённые
  /// после конца периода). `null` — не читали (период доходит до сегодня —
  /// все такие поправки уже среди документов периода).
  final RawSection? postCloseAdjustments;

  /// Последняя закрытая смена кассы (`last_closed_shift_id`) — 0 или 1
  /// документ; `null` — не читали (смена открыта, кассы нет, прошлый период).
  final RawSection? closedShift;

  /// Поправки последней закрытой смены после её закрытия.
  final RawSection? closedShiftAdjustments;
}

/// Сколько дней назад от начала периода читаются смены: смена, открытая
/// вечером накануне и закрытая утром первого дня периода, пересекает период,
/// а её `day` — раньше его начала.
const int kShiftLookbackDays = 7;

/// Окно `day` документов открытой смены: правила принимают день операции в
/// окне [−3; +1] от серверного времени, поэтому документы смены могут нести
/// день на 3 раньше дня открытия.
const int kShiftWindowBackDays = 3;

/// Подпись сотрудника, чьё имя прочитать не удалось. С хвостом uid — чтобы
/// два разных безымянных сотрудника не слились в одну строку разреза.
String unnamedStaffLabel(String uid) {
  final tail = uid.length <= 4 ? uid : uid.substring(uid.length - 4);
  return 'Сотрудник без имени · $tail';
}

/// Подпись сотрудника, когда справочник имён этому пользователю не положен
/// (не сбой). С хвостом uid — разные люди не сливаются в одну строку.
String hiddenStaffLabel(String uid) {
  final tail = uid.length <= 4 ? uid : uid.substring(uid.length - 4);
  return 'Сотрудник · $tail';
}

/// Может ли пользователь с правами [can] читать справочник `specialists` —
/// ровно условие правил (`match /specialists`): payments.create,
/// dashboard.view, finance.view или payroll.manage. Без них запрос получил
/// бы отказ, а отказ ушёл бы в журнал ошибок как сбой — хотя это не сбой.
bool canReadStaffNames(bool Function(String perm) can) =>
    can('payments.create') ||
    can('dashboard.view') ||
    can('finance.view') ||
    can('payroll.manage');

/// Текст для ответа, взятого из памяти устройства.
/// Пометка клиники, чьи приёмы и счета закрыты для владельца платформы
/// (фаза 5ж): что не посчитано и что посчитано полностью.
String financeMedClosedNote(String? clinicName) {
  final name = (clinicName ?? '').trim();
  final who = name.isEmpty ? 'Этой клиники' : 'Клиники «$name»';
  return '$who приёмы и счета закрыты для владельца платформы (нет '
      'разрешения клиники на медданные): число пациентов, счета и '
      'задолженность не посчитаны. Платежи, возвраты, расходы и смены — '
      'полностью. Доступ открывает супер-админ клиники в «Настройках '
      'клиники».';
}

const String kFromCacheNote =
    'Нет связи с сервером: часть данных взята из памяти устройства и может '
    'быть устаревшей. Обновите, когда связь появится.';

// ─────────────────────────────────────────────────────────────────────────────
// Смены
// ─────────────────────────────────────────────────────────────────────────────

/// Пересекает ли смена [s] период [range].
///
/// Смена тянется от открытия до закрытия; открытая — до [today]. Без
/// моментов открытия/закрытия (старая смена) — по её дню.
bool shiftOverlaps(CashShift s, DateRange range, DateTime today) {
  final r = range.normalized();
  final start = s.openedAt != null ? DateRange.iso(s.openedAt!) : s.day;
  final end = s.closedAt != null
      ? DateRange.iso(s.closedAt!)
      : (s.isOpen ? DateRange.iso(today) : s.day);
  if (start.isEmpty || end.isEmpty) return false;
  return start.compareTo(r.toIso) <= 0 && end.compareTo(r.fromIso) >= 0;
}

/// Нужны ли документы открытой смены отдельно от документов периода.
///
/// Ровно то условие, при котором `FinanceLedger.compute` сам считает остаток
/// по документам периода: смена открыта в периоде, а период доходит до
/// сегодня. Иначе часть операций смены лежит вне периода.
bool needsOpenShiftDocs(CashShift open, DateRange range, DateTime today) {
  final r = range.normalized();
  return !(r.containsIso(open.day) &&
      r.toIso.compareTo(DateRange.iso(today)) >= 0);
}

/// Окно дней, в котором лежат документы открытой смены [open] — для
/// выборки [ShiftWindowRaw].
DateRange openShiftWindow(CashShift open, DateTime today) {
  // Раннее из «дня смены» и даты открытия: день пишет устройство, момент
  // открытия — сервер, и при сбитых часах они расходятся.
  final starts = <String>[
    if (open.day.isNotEmpty) open.day,
    if (open.openedAt != null) DateRange.iso(open.openedAt!),
  ]..sort();
  final b = (starts.isEmpty ? null : DateTime.tryParse(starts.first)) ?? today;
  return DateRange(
    DateTime(b.year, b.month, b.day - kShiftWindowBackDays),
    DateTime(today.year, today.month, today.day + 1),
  );
}

/// Какая смена — «текущая открытая» и что о ней сказать.
class OpenShiftPick {
  const OpenShiftPick(this.shift, [this.notes = const <String>[]]);

  final CashShift? shift;
  final List<String> notes;
}

/// Открытая смена клиники — ТЕМ ЖЕ принципом, что у кассы: её определяет
/// `readOpenCash` (замок `cash_registers/{clinic}__main.open_shift_id`, а у
/// клиники без кассы — открытая смена старой схемы за сегодня). Свой выбор
/// смены здесь дал бы «Остаток наличных», не совпадающий с «В кассе» на
/// экране кассы, — ровно тот класс расхождений, ради которого заведён
/// единый расчёт.
///
/// Прочие открытые смены ([openShifts]) — «сироты» (вчерашняя незакрытая,
/// вторая смена времён до замка): их наличные в остаток не входят, и об
/// этом говорится словами, а не молчанием.
OpenShiftPick pickOpenShift({
  required OpenCash? cash,
  Object? cashError,
  RawSection? openShifts,
}) {
  if (cashError != null) {
    return const OpenShiftPick(null, <String>[
      'Не удалось прочитать состояние кассы: открыта ли смена и сколько '
          'наличных в ящике — неизвестно.',
    ]);
  }
  if (cash == null) return const OpenShiftPick(null);
  final shift = cash.shift;
  final notes = <String>[];
  if (openShifts != null && !openShifts.failed) {
    final parsed = parseDocs<CashShift>(openShifts.docs, CashShift.fromMap);
    final orphans = parsed.items
        .where((s) => s.isOpen && s.id != shift?.id)
        .length;
    if (orphans > 0) {
      notes.add(
        'Незакрытых смен вне текущей: $orphans — их наличные в остаток не '
        'входят. Закройте их в кассе.',
      );
    }
  }
  return OpenShiftPick(shift != null && shift.isOpen ? shift : null, notes);
}

// ─────────────────────────────────────────────────────────────────────────────
// Что дочитать
// ─────────────────────────────────────────────────────────────────────────────

/// id платежей, на которые ссылаются документы возврата [refundDocs], но
/// которых нет среди [known].
Set<String> missingRefundPaymentIds(
  Iterable<RawDoc> refundDocs,
  Set<String> known,
) => <String>{
  for (final d in refundDocs)
    if ((d.data['payment_id']?.toString() ?? '').isNotEmpty &&
        !known.contains(d.data['payment_id'].toString()))
      d.data['payment_id'].toString(),
};

/// Счета, которые надо дочитать к открытым [openInvoices] для дебиторки.
///
///  * Платёж по счёту вернули (старой схемой — [refundedPayments], новой —
///    [refundDocPayments]) — долг по оплаченному счёту мог вернуться: долг
///    определяется арифметикой, а не статусом счёта. Раньше в «Долгах» такой
///    счёт пропадал, и экран писал «Задолженностей нет».
///  * Платёж по счёту проведён ПОСЛЕ даты «на» ([laterPayments]) — на конец
///    прошлого периода счёт был ещё не оплачен, хотя сейчас закрыт. Без этого
///    задолженность «на конец прошлого месяца» считалась бы только по
///    сегодняшним открытым счетам и была бы занижена.
Set<String> receivableExtraInvoiceIds({
  required Iterable<RawDoc> openInvoices,
  Iterable<RawDoc> refundedPayments = const <RawDoc>[],
  Iterable<RawDoc> refundDocPayments = const <RawDoc>[],
  Iterable<RawDoc> laterPayments = const <RawDoc>[],
}) {
  final open = <String>{for (final d in openInvoices) d.id};
  final out = <String>{};
  void add(RawDoc d) {
    final id = d.data['invoice_id']?.toString() ?? '';
    if (id.isNotEmpty && !open.contains(id)) out.add(id);
  }

  refundedPayments.forEach(add);
  refundDocPayments.forEach(add);
  laterPayments.forEach(add);
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Сборка
// ─────────────────────────────────────────────────────────────────────────────

/// Вход расчёта по одной клинике и сведения сверх неполноты.
class ClinicLoad {
  const ClinicLoad({
    required this.clinicId,
    required this.clinicName,
    required this.input,
    this.notes = const <String>[],
    this.info = const <String>[],
    this.fromCache = false,
  });

  final String clinicId;
  final String clinicName;
  final LedgerInput input;

  /// Что не посчитано или посчитано не полностью — словами (сверх
  /// `LedgerCompleteness`, которую расчёт сам превращает в предупреждения).
  final List<String> notes;

  /// Пояснения, не означающие неполноты (что и почему не ведётся).
  final List<String> info;

  /// Хоть одна выборка взята из памяти устройства.
  final bool fromCache;
}

/// Собирает [LedgerInput] клиники из прочитанного [raw].
///
/// [range] — период, [today] — «сегодня» (дни после него не рисуются, остаток
/// наличных показывается только за период, доходящий до сегодня).
ClinicLoad buildClinicLoad(
  ClinicRaw raw, {
  required DateRange range,
  required DateTime today,
}) {
  final r = range.normalized();
  final todayIso = DateRange.iso(today);
  final failed = <String>{};
  final truncated = <String>{};
  final unreadable = <String, int>{};
  final notes = <String>[];
  final info = <String>[];
  var fromCache = false;

  void account(RawSection s, String section) {
    fromCache = fromCache || s.fromCache;
    if (s.failed) {
      failed.add(section);
    } else if (s.truncated) {
      truncated.add(section);
    }
  }

  List<T> take<T>(
    RawSection? s,
    String section,
    T Function(Map<String, dynamic>) parse,
  ) {
    if (s == null) return <T>[];
    account(s, section);
    if (s.failed) return <T>[];
    final p = parseDocs<T>(s.docs, parse);
    if (p.unreadable > 0) {
      unreadable[section] = (unreadable[section] ?? 0) + p.unreadable;
    }
    return p.items;
  }

  // ── Документы периода ───────────────────────────────────────────────────
  final payments = take(raw.payments, kSecPayments, Payment.fromMap);
  final refundedPayments = take(
    raw.refundedPayments,
    kSecRefunds,
    Payment.fromMap,
  );
  final refunds = take(raw.refunds, kSecRefunds, PaymentRefund.fromMap);
  final invoices = take(raw.invoices, kSecInvoices, Invoice.fromMap);
  if (raw.medClosed) {
    // Счета закрыты вместе с медданными (фаза 5ж) и не запрашивались: это
    // не выключенные «Долги» (ревью 5ж) и не ноль — раздел помечен
    // непосчитанным, причина — одна пометка financeMedClosedNote ниже.
    failed.add(kSecInvoices);
  } else if (raw.invoices == null) {
    info.add('«Долги» выключены: счета в долг не учитываются.');
  }
  final expenses = take(raw.expenses, kSecExpenses, CashExpense.fromMap);
  final withdrawals = take(
    raw.withdrawals,
    kSecWithdrawals,
    CashWithdrawal.fromMap,
  );
  final adjustments = take(
    raw.adjustments,
    kSecAdjustments,
    CashAdjustment.fromMap,
  );
  final readShifts = take(raw.shifts, kSecShifts, CashShift.fromMap);
  final shifts = <CashShift>[];
  final outsideShifts = <CashShift>[];
  for (final s in readShifts) {
    (shiftOverlaps(s, r, today) ? shifts : outsideShifts).add(s);
  }
  final visits = take(raw.visits, kSecVisits, Visit.fromMap);
  if (raw.visitsDenied) {
    failed.add(kSecVisits);
    notes.add(
      'Нет права на просмотр приёмов: число пациентов не посчитано, '
      'неоплаченные приёмы в задолженность не вошли.',
    );
  }

  // ── Открытая смена и её документы ───────────────────────────────────────
  // Остаток наличных — величина «на сейчас». За прошлый период его не
  // показываем вовсе: открытая сегодня смена к прошлому месяцу отношения не
  // имеет, а её строка в разрезе «по сменам» прошлого месяца сбивала бы.
  final reachesToday = r.toIso.compareTo(todayIso) >= 0;
  CashShift? openShift;
  ShiftDocs? openDocs;
  var cashUnknown = false;
  var openDocsMissing = false;
  ClosedCash? closedCash;
  if (reachesToday) {
    // Сбой чтения кассы не гасит историю смен (раздел «Смены»): он делает
    // неизвестным только остаток, и об этом — словами в notes.
    final pick = pickOpenShift(
      cash: raw.openCash,
      cashError: raw.openCashError,
      openShifts: raw.openShifts,
    );
    fromCache = fromCache || (raw.openCash?.fromCache ?? false);
    notes.addAll(pick.notes);
    openShift = pick.shift;
    cashUnknown = raw.openCashError != null;
    if (openShift != null && needsOpenShiftDocs(openShift, r, today)) {
      final w = raw.openShiftWindow;
      final since = openShift.openedAt != null
          ? DateRange.dmy(openShift.openedAt!)
          : openShift.day;
      // Сбой документов окна делает неизвестным ОСТАТОК, а не то, что смена
      // открыта: замок кассы прочитан. Раньше здесь обнулялась сама смена, и
      // экраны писали «смена кассы не открыта», а дашборд подставлял на
      // место остатка движение наличных за день.
      if (w == null || w.sections.any((s) => s.failed)) {
        notes.add(
          'Остаток наличных не посчитан: документы открытой смены (с $since) '
          'не загрузились.',
        );
        openDocsMissing = true;
      } else if (w.sections.any((s) => s.truncated)) {
        notes.add(
          'Остаток наличных не посчитан: документов открытой смены (с $since) '
          'больше, чем удалось прочитать.',
        );
        openDocsMissing = true;
      } else {
        fromCache = fromCache || w.sections.any((s) => s.fromCache);
        final ps = parseDocs(w.payments.docs, Payment.fromMap);
        final rp = parseDocs(w.refundedPayments.docs, Payment.fromMap);
        final rf = parseDocs(w.refunds.docs, PaymentRefund.fromMap);
        final ex = parseDocs(w.expenses.docs, CashExpense.fromMap);
        final wd = parseDocs(w.withdrawals.docs, CashWithdrawal.fromMap);
        final ad = parseDocs(w.adjustments.docs, CashAdjustment.fromMap);
        // Счета окна: `null` — «Долги» выключены или (фаза 5ж) счета
        // закрыты вместе с медданными; на остаток наличных счета не влияют,
        // а «счета не посчитаны» уже сказано пометкой financeMedClosedNote.
        final iv = parseDocs(
          w.invoices?.docs ?? const <RawDoc>[],
          Invoice.fromMap,
        );
        final bad =
            ps.unreadable +
            rp.unreadable +
            rf.unreadable +
            ex.unreadable +
            wd.unreadable +
            ad.unreadable +
            iv.unreadable;
        if (bad > 0) {
          notes.add(
            'Остаток наличных не посчитан: в открытой смене есть нечитаемые '
            'документы ($bad).',
          );
          openDocsMissing = true;
        } else {
          openDocs = ShiftDocs(
            payments: ps.items,
            refundedPayments: rp.items,
            refunds: rf.items,
            expenses: ex.items,
            withdrawals: wd.items,
            adjustments: ad.items,
            invoices: iv.items,
          );
        }
      }
    }
    // Касса прочитана, смены нет — «Остаток наличных» показывает пересчёт
    // при закрытии последней смены (C7), явно отличая его от расчёта.
    final cash = raw.openCash;
    if (!cashUnknown && openShift == null && cash != null) {
      closedCash = _closedCashOf(raw, cash);
      fromCache =
          fromCache ||
          (raw.closedShift?.fromCache ?? false) ||
          (raw.closedShiftAdjustments?.fromCache ?? false);
    }
  }

  // ── Задолженность ───────────────────────────────────────────────────────
  ReceivablesSnapshot? receivables;
  final rr = raw.receivables;
  if (raw.medClosed) {
    failed.add(kSecVisits);
    failed.add(kSecReceivables);
    notes.add(financeMedClosedNote(raw.clinicName));
  } else if (rr == null) {
    info.add(
      'Дебиторская задолженность не ведётся: у клиники выключены «Долги» и '
      '«Регистратура».',
    );
  } else {
    final inv = take(rr.invoices, kSecReceivables, Invoice.fromMap);
    final pays = take(rr.payments, kSecReceivables, Payment.fromMap);
    final waits = take(rr.awaitingVisits, kSecReceivables, Visit.fromMap);
    final refundDocs = take(rr.refunds, kSecReceivables, PaymentRefund.fromMap);
    for (final s in rr.scans) {
      account(s, kSecReceivables);
    }
    if (rr.visitsDenied) failed.add(kSecReceivables);
    // Приём «ждёт оплаты», по которому уже есть проведённый платёж, — не
    // долг (D4): деньги в кассе, просто приём не отмечен (старая схема писала
    // платёж и отметку приёма двумя записями). Отбираются ЗДЕСЬ, чтобы и
    // ledger, и отчёты получили уже чистый список.
    final vp = rr.visitPayments;
    var unchecked = false;
    final paidVisitIds = <String>{};
    if (vp != null) {
      fromCache = fromCache || vp.fromCache;
      if (vp.failed || vp.truncated) {
        unchecked = waits.isNotEmpty;
      } else {
        for (final d in vp.docs) {
          final vid = d.data['visit_id']?.toString() ?? '';
          final st = d.data['status']?.toString() ?? '';
          if (vid.isNotEmpty && st == kPayPaid) paidVisitIds.add(vid);
        }
      }
    }
    final seenInv = <String>{};
    final seenPay = <String>{};
    final payIds = <String>{for (final p in pays) p.id};
    receivables = ReceivablesSnapshot(
      invoices: <Invoice>[
        for (final i in inv)
          if (!i.isCancelled && seenInv.add(i.id)) i,
      ],
      payments: <Payment>[
        for (final p in pays)
          if (seenPay.add(p.id)) p,
      ],
      awaitingVisits: <Visit>[
        for (final v in waits)
          if (!paidVisitIds.contains(v.id)) v,
      ],
      paidAwaitingVisits: <Visit>[
        for (final v in waits)
          if (paidVisitIds.contains(v.id)) v,
      ],
      visitPaymentsUnchecked: unchecked,
      refunds: <PaymentRefund>[
        for (final x in refundDocs)
          if (payIds.contains(x.paymentId)) x,
      ],
    );
    final paidWaiting = receivables.paidAwaitingVisits.length;
    if (paidWaiting > 0) {
      info.add(
        'Оплачено, но приём не отмечен: $paidWaiting — по этим приёмам '
        '«ждёт оплаты» уже есть проведённый платёж, в задолженность и «Не '
        'оплачено услуг» они не входят. Список — в расшифровке '
        'задолженности.',
      );
    }
    if (r.toIso.compareTo(todayIso) < 0) {
      info.add(
        'Задолженность — на ${DateRange.dmy(r.to)}: по счетам — по платежам '
        'и возвратам до этой даты, по приёмам «ждёт оплаты» — по их '
        'состоянию сейчас.',
      );
    }
  }

  // ── Платежи для возвратов вне периода ───────────────────────────────────
  final lookup = <String, Payment>{};
  if (raw.lookup.failed) {
    notes.add(
      'Не удалось дочитать платежи по возвратам: у части возвратов в '
      'расшифровке не показаны пациент и состав чека (суммы верны).',
    );
  } else {
    fromCache = fromCache || raw.lookup.fromCache;
    for (final p in parseDocs(raw.lookup.docs, Payment.fromMap).items) {
      lookup[p.id] = p;
    }
  }

  // ── Имена сотрудников ───────────────────────────────────────────────────
  // Справочник `specialists` читают держатели finance.view; при отказе
  // правил (или сбое) — не падаем, а честно подписываем «без имени». Сырой
  // uid в разрезе по кассирам бухгалтеру ничего не говорит.
  final names = <String, String>{};
  final staff = raw.staff;
  if (raw.staffDenied) {
    info.add(
      'Имена сотрудников не показаны: справочник специалистов вашей роли не '
      'открыт — в разрезах они подписаны «Сотрудник».',
    );
  }
  if (staff != null) {
    if (staff.failed) {
      notes.add(
        'Имена сотрудников не загрузились — в разрезах они подписаны '
        '«Сотрудник без имени».',
      );
    } else {
      for (final d in staff.docs) {
        final name = d.data['full_name']?.toString().trim() ?? '';
        if (name.isNotEmpty) names[d.id] = name;
      }
    }
  }
  for (final uid in <String?>[
    for (final p in payments) p.createdBy,
    for (final p in refundedPayments) ...<String?>[p.refundedBy, p.createdBy],
    for (final x in refunds) x.createdBy,
    for (final i in invoices) i.createdBy,
    for (final e in expenses) e.createdBy,
    for (final w in withdrawals) w.createdBy,
    for (final a in adjustments) a.createdBy,
  ]) {
    if (uid == null || uid.isEmpty || names.containsKey(uid)) continue;
    names[uid] = raw.staffDenied
        ? hiddenStaffLabel(uid)
        : unnamedStaffLabel(uid);
  }

  // ── Поправки закрытых смен после конца периода (M1) ──────────────────────
  final postClose = raw.postCloseAdjustments == null
      ? null
      : take(raw.postCloseAdjustments, kSecPostClose, CashAdjustment.fromMap);

  final clinicName = (raw.clinicName ?? '').trim().isEmpty
      ? 'Клиника без названия'
      : raw.clinicName!.trim();

  final input = LedgerInput(
    range: r,
    payments: payments,
    refundedPayments: refundedPayments,
    refunds: refunds,
    invoices: invoices,
    expenses: expenses,
    withdrawals: withdrawals,
    adjustments: adjustments,
    shifts: shifts,
    visits: visits,
    receivables: receivables,
    openShift: openShift,
    openShiftDocs: openDocs,
    paymentLookup: lookup,
    staffNames: names,
    clinicNames: <String, String>{raw.clinicId: clinicName},
    completeness: LedgerCompleteness(
      failed: failed,
      truncated: truncated.difference(failed),
      unreadable: unreadable,
    ),
    today: today,
    postCloseAdjustments: postClose,
    cashStateUnknown: cashUnknown,
    openShiftDocsMissing: openDocsMissing,
    closedCash: closedCash,
    outsideShifts: outsideShifts,
  );
  return ClinicLoad(
    clinicId: raw.clinicId,
    clinicName: clinicName,
    input: input,
    notes: notes,
    info: info,
    fromCache: fromCache,
  );
}

/// Пересчёт при закрытии последней смены — из кассы [cash] и дочитанных
/// смены и её поправок.
ClosedCash _closedCashOf(ClinicRaw raw, OpenCash cash) {
  final reg = cash.register;
  if (reg == null) return const ClosedCash(lastCounted: null);
  final sid = reg.lastClosedShiftId;
  DateTime? closedAt;
  final sh = raw.closedShift;
  if (sid != null && sh != null && !sh.failed) {
    for (final s in parseDocs<CashShift>(sh.docs, CashShift.fromMap).items) {
      if (s.id == sid) closedAt = s.closedAt;
    }
  }
  num? postNet;
  var postCount = 0;
  final pa = raw.closedShiftAdjustments;
  if (sid != null && pa != null && !pa.failed && !pa.truncated) {
    final parsed = parseDocs<CashAdjustment>(pa.docs, CashAdjustment.fromMap);
    if (parsed.unreadable == 0) {
      // Только наличные: сумма стоит рядом с пересчитанными наличными, а
      // поправка картой или переводом ящик не объясняет (см. [ClosedCash]).
      final post = postCloseCorrections(sid, parsed.items, method: kPayCash);
      postNet = post.inAmount - post.outAmount;
      postCount = post.count;
    }
  }
  return ClosedCash(
    lastCounted: reg.lastCounted,
    shiftId: sid,
    closedAt: closedAt,
    postCloseNet: postNet,
    postCloseCount: postCount,
  );
}

/// Результат загрузчика: вход расчёта по выбранным клиникам и пояснения.
class FinanceLoad {
  FinanceLoad({
    required this.range,
    required this.today,
    required this.input,
    required this.clinics,
    this.notes = const <String>[],
    this.info = const <String>[],
    this.fromCache = false,
  });

  final DateRange range;
  final DateTime today;

  /// Вход расчёта: у одной клиники — её, у нескольких — слитый.
  final LedgerInput input;

  /// По каждой клинике отдельно — для разбивки остатков и сверок.
  final List<ClinicLoad> clinics;

  /// Неполнота словами — сверх предупреждений самого расчёта.
  final List<String> notes;

  /// Пояснения без неполноты.
  final List<String> info;

  /// Хоть одна выборка взята из памяти устройства.
  final bool fromCache;

  bool get isMultiClinic => clinics.length > 1;

  /// Показывается ли за этот период остаток наличных: только если период
  /// доходит до сегодня (остаток — величина «на сейчас»).
  bool get cashOnHandApplies =>
      range.normalized().toIso.compareTo(DateRange.iso(today)) >= 0;

  /// Все предупреждения загрузчика вместе с «нет связи».
  List<String> get allNotes => <String>[
    ...notes,
    if (fromCache) kFromCacheNote,
  ];

  /// Остаток наличных по клиникам (id → сумма; `null` — не посчитан). Через
  /// тот же расчёт, что и общий итог: одна формула, а не вторая копия.
  ///
  /// За период, не доходящий до сегодня ([cashOnHandApplies] = false),
  /// кассу не читают вовсе — и ключей нет. Раньше здесь стоял `null` у
  /// каждой клиники, а состояние кассы непрочитанной клиники — по умолчанию
  /// «закрыта»: «Обзор» за прошлый месяц писал у всех клиник «в кассе смена
  /// не открыта», хотя у одной из них смена была открыта в ту минуту.
  late final Map<String, num?> cashOnHandByClinic = !cashOnHandApplies
      ? const <String, num?>{}
      : <String, num?>{
          for (final c in clinics)
            c.clinicId: c.input.openShift == null
                ? null
                : FinanceLedger.compute(c.input).totals.cashOnHand,
        };

  /// Единый расчёт по загруженному.
  FinanceLedger compute() => FinanceLedger.compute(input);
}

/// Склеивает клиники в один вход расчёта.
///
/// Документы складываются (у каждого свой `clinic_id` — разрез «по
/// клиникам» их разведёт), неполнота объединяется: раздел, не прочитанный
/// хоть у одной клиники, не посчитан и в сумме. Остаток наличных у
/// нескольких клиник в одно число не складывается: у [LedgerInput] одна
/// открытая смена, а выдавать остаток одной клиники за общий — неправда.
/// Он есть по клиникам в [FinanceLoad.cashOnHandByClinic].
FinanceLoad mergeClinicLoads(
  List<ClinicLoad> loads, {
  required DateRange range,
  required DateTime today,
  List<String> notes = const <String>[],
  List<String> info = const <String>[],
}) {
  if (loads.isEmpty) {
    throw const FinanceUnavailable(
      'Ни у одной из выбранных клиник не включена «Касса» — финансовых '
      'данных нет.',
    );
  }
  final r = range.normalized();
  if (loads.length == 1) {
    final c = loads.single;
    return FinanceLoad(
      range: r,
      today: today,
      input: c.input,
      clinics: loads,
      notes: <String>[...c.notes, ...notes],
      info: <String>[...c.info, ...info],
      fromCache: c.fromCache,
    );
  }
  var completeness = const LedgerCompleteness();
  final allNotes = <String>[];
  final allInfo = <String>[];
  final snapshots = <ReceivablesSnapshot>[];
  for (final c in loads) {
    completeness = completeness.merge(c.input.completeness);
    allNotes.addAll(c.notes.map((n) => '«${c.clinicName}»: $n'));
    allInfo.addAll(c.info.map((n) => '«${c.clinicName}»: $n'));
    final s = c.input.receivables;
    if (s != null) snapshots.add(s);
  }
  allInfo.add(
    'Остаток наличных по нескольким клиникам в одно число не складывается — '
    'он показан по каждой клинике.',
  );
  final input = LedgerInput(
    range: r,
    payments: <Payment>[for (final c in loads) ...c.input.payments],
    refundedPayments: <Payment>[
      for (final c in loads) ...c.input.refundedPayments,
    ],
    refunds: <PaymentRefund>[for (final c in loads) ...c.input.refunds],
    invoices: <Invoice>[for (final c in loads) ...c.input.invoices],
    expenses: <CashExpense>[for (final c in loads) ...c.input.expenses],
    withdrawals: <CashWithdrawal>[
      for (final c in loads) ...c.input.withdrawals,
    ],
    adjustments: <CashAdjustment>[
      for (final c in loads) ...c.input.adjustments,
    ],
    shifts: <CashShift>[for (final c in loads) ...c.input.shifts],
    outsideShifts: <CashShift>[for (final c in loads) ...c.input.outsideShifts],
    visits: <Visit>[for (final c in loads) ...c.input.visits],
    receivables: snapshots.isEmpty
        ? null
        : ReceivablesSnapshot(
            invoices: <Invoice>[for (final s in snapshots) ...s.invoices],
            payments: <Payment>[for (final s in snapshots) ...s.payments],
            awaitingVisits: <Visit>[
              for (final s in snapshots) ...s.awaitingVisits,
            ],
            refunds: <PaymentRefund>[for (final s in snapshots) ...s.refunds],
            paidAwaitingVisits: <Visit>[
              for (final s in snapshots) ...s.paidAwaitingVisits,
            ],
            visitPaymentsUnchecked: snapshots.any(
              (s) => s.visitPaymentsUnchecked,
            ),
          ),
    postCloseAdjustments:
        loads.every((c) => c.input.postCloseAdjustments != null)
        ? <CashAdjustment>[
            for (final c in loads) ...c.input.postCloseAdjustments!,
          ]
        : null,
    paymentLookup: <String, Payment>{
      for (final c in loads) ...c.input.paymentLookup,
    },
    staffNames: <String, String>{for (final c in loads) ...c.input.staffNames},
    clinicNames: <String, String>{
      for (final c in loads) ...c.input.clinicNames,
    },
    completeness: completeness,
    today: today,
  );
  return FinanceLoad(
    range: r,
    today: today,
    input: input,
    clinics: loads,
    notes: <String>[...allNotes, ...notes],
    info: <String>[...allInfo, ...info],
    fromCache: loads.any((c) => c.fromCache),
  );
}

/// «Финансы» по выбранным клиникам показать нельзя в принципе (не сбой
/// чтения, а устройство: нет «Кассы», нет права). Текст — для экрана.
class FinanceUnavailable implements Exception {
  const FinanceUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}
