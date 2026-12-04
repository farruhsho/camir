import '../../../core/utils/date_range.dart';
import '../../../core/utils/period_presets.dart' show kRuMonths, weekStart;
import '../../payments/domain/cash_expense.dart';
import '../../payments/domain/cash_shift.dart';
import '../../payments/domain/cash_summary.dart'
    show expenseCategoryKey, kNoCategoryKey, kNoCategoryLabel;
import '../../payments/domain/cash_withdrawal.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import 'cash_adjustment.dart';
import 'cash_state.dart';
import 'ledger_operation.dart';
import 'payment_refund.dart';
import 'shift_report.dart';

export 'cash_state.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Разделы данных и неполнота
// ─────────────────────────────────────────────────────────────────────────────

/// Разделы данных, из которых собирается ledger. Имена — для признаков
/// неполноты: «не загрузился», «усечён», «есть нечитаемые документы».
const String kSecPayments = 'payments';
const String kSecRefunds = 'refunds';
const String kSecInvoices = 'invoices';
const String kSecExpenses = 'expenses';
const String kSecWithdrawals = 'withdrawals';
const String kSecAdjustments = 'adjustments';
const String kSecShifts = 'shifts';
const String kSecVisits = 'visits';
const String kSecReceivables = 'receivables';

/// Поправки закрытых смен периода, внесённые ПОСЛЕ его конца (дочитка по
/// `target_shift_id`). Ни в один показатель периода не входят — только в
/// «поправки после закрытия» у строк смен ([ShiftLine.postCloseKnown]).
const String kSecPostClose = 'post_close';

const Map<String, String> kLedgerSectionLabels = <String, String>{
  kSecPayments: 'Платежи',
  kSecRefunds: 'Возвраты',
  kSecInvoices: 'Счета',
  kSecExpenses: 'Расходы',
  kSecWithdrawals: 'Изъятия',
  kSecAdjustments: 'Внесения и корректировки',
  kSecShifts: 'Смены',
  kSecVisits: 'Приёмы',
  kSecReceivables: 'Задолженность',
  kSecPostClose: 'Поправки закрытых смен после периода',
};

/// Насколько полны входные данные.
///
/// Неполнота не исправляется здесь, а ПРОХОДИТ ДО РЕЗУЛЬТАТА: показатель,
/// зависящий от незагруженного раздела, становится `null` («не посчитано»),
/// а от усечённого — помечается частичным («не меньше»). Раньше раздел,
/// который не прочитался, деградировал в пустой список, и отчёт показывал по
/// нему нули — директор читал «0» и делал вывод о деле, а не о сбое.
class LedgerCompleteness {
  const LedgerCompleteness({
    this.failed = const <String>{},
    this.truncated = const <String>{},
    this.unreadable = const <String, int>{},
  });

  /// Разделы, которые загрузить НЕ удалось.
  final Set<String> failed;

  /// Разделы, упёршиеся в потолок выборки: прочитана часть.
  final Set<String> truncated;

  /// Число нечитаемых документов по разделам (см. `parseDocs`).
  final Map<String, int> unreadable;

  bool isFailed(String section) => failed.contains(section);
  bool isTruncated(String section) => truncated.contains(section);
  int unreadableIn(String section) => unreadable[section] ?? 0;

  /// Раздел загружен, но не весь.
  bool isPartial(String section) =>
      isTruncated(section) || unreadableIn(section) > 0;

  bool get isComplete =>
      failed.isEmpty &&
      truncated.isEmpty &&
      unreadable.values.every((n) => n == 0);

  LedgerCompleteness merge(LedgerCompleteness o) => LedgerCompleteness(
    failed: <String>{...failed, ...o.failed},
    truncated: <String>{...truncated, ...o.truncated},
    unreadable: <String, int>{
      for (final k in <String>{...unreadable.keys, ...o.unreadable.keys})
        k: unreadableIn(k) + o.unreadableIn(k),
    },
  );
}

/// Показатели PLAN.md §3.
enum LedgerMetric {
  accrued,
  received,
  refunds,
  netReceipts,
  expenses,
  result,
  receivables,
  cashOnHand,
  averageCheck,
  patients,
  paidServices,
  unpaidServices,
  withdrawals,
  deposits,
  corrections,
  cashMovement,
}

const Map<LedgerMetric, String> kLedgerMetricLabels = <LedgerMetric, String>{
  LedgerMetric.accrued: 'Начислено',
  LedgerMetric.received: 'Поступило',
  LedgerMetric.refunds: 'Возвраты',
  LedgerMetric.netReceipts: 'Чистые поступления',
  LedgerMetric.expenses: 'Расходы',
  LedgerMetric.result: 'Финансовый результат',
  LedgerMetric.receivables: 'Дебиторская задолженность',
  LedgerMetric.cashOnHand: 'Остаток наличных',
  LedgerMetric.averageCheck: 'Средний чек',
  LedgerMetric.patients: 'Пациентов',
  LedgerMetric.paidServices: 'Оплачено услуг',
  LedgerMetric.unpaidServices: 'Не оплачено услуг',
  LedgerMetric.withdrawals: 'Изъятия',
  LedgerMetric.deposits: 'Внесения',
  LedgerMetric.corrections: 'Корректировки',
  LedgerMetric.cashMovement: 'Движение наличных',
};

const Set<String> _cashSections = <String>{
  kSecPayments,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

/// От каких разделов зависит показатель.
const Map<LedgerMetric, Set<String>> kLedgerMetricSections =
    <LedgerMetric, Set<String>>{
      LedgerMetric.accrued: <String>{kSecPayments, kSecInvoices},
      LedgerMetric.received: <String>{kSecPayments},
      LedgerMetric.refunds: <String>{kSecRefunds},
      LedgerMetric.netReceipts: <String>{kSecPayments, kSecRefunds},
      LedgerMetric.expenses: <String>{kSecExpenses},
      LedgerMetric.result: <String>{kSecPayments, kSecRefunds, kSecExpenses},
      LedgerMetric.receivables: <String>{kSecReceivables},
      LedgerMetric.cashOnHand: <String>{..._cashSections, kSecShifts},
      LedgerMetric.averageCheck: <String>{kSecPayments},
      LedgerMetric.patients: <String>{kSecPayments, kSecVisits},
      LedgerMetric.paidServices: <String>{kSecPayments},
      LedgerMetric.unpaidServices: <String>{kSecReceivables},
      LedgerMetric.withdrawals: <String>{kSecWithdrawals},
      LedgerMetric.deposits: <String>{kSecAdjustments},
      LedgerMetric.corrections: <String>{kSecAdjustments},
      LedgerMetric.cashMovement: _cashSections,
    };

// ─────────────────────────────────────────────────────────────────────────────
// Входные данные
// ─────────────────────────────────────────────────────────────────────────────

/// Документы одной смены — когда смена выходит за границы периода и её
/// остаток нужно посчитать по её собственным документам.
class ShiftDocs {
  const ShiftDocs({
    this.payments = const <Payment>[],
    this.refundedPayments = const <Payment>[],
    this.refunds = const <PaymentRefund>[],
    this.expenses = const <CashExpense>[],
    this.withdrawals = const <CashWithdrawal>[],
    this.adjustments = const <CashAdjustment>[],
    this.invoices = const <Invoice>[],
  });

  final List<Payment> payments;
  final List<Payment> refundedPayments;
  final List<PaymentRefund> refunds;
  final List<CashExpense> expenses;
  final List<CashWithdrawal> withdrawals;
  final List<CashAdjustment> adjustments;
  final List<Invoice> invoices;

  /// Отчёт смены [shift] по этим документам. [kkm] — модуль «ККМ» клиники
  /// (`kkmEnabledProvider`): без него чеки без номера ККМ не считаются.
  ShiftReport reportFor(CashShift shift, {num? counted, bool kkm = true}) =>
      ShiftReport.compute(
        shift: shift,
        payments: payments,
        refundedPayments: refundedPayments,
        refunds: refunds,
        expenses: expenses,
        withdrawals: withdrawals,
        adjustments: adjustments,
        invoices: invoices,
        counted: counted,
        kkm: kkm,
      );
}

/// Снимок задолженности «на сейчас»: незакрытые счета (и закрытые, по
/// которым был возврат), платежи по ним, приёмы «ждёт оплаты».
class ReceivablesSnapshot {
  const ReceivablesSnapshot({
    this.invoices = const <Invoice>[],
    this.payments = const <Payment>[],
    this.awaitingVisits = const <Visit>[],
    this.refunds = const <PaymentRefund>[],
    this.paidAwaitingVisits = const <Visit>[],
    this.visitPaymentsUnchecked = false,
  });

  final List<Invoice> invoices;

  /// Платежи со ссылкой на эти счета (с текущими `refunded_amount`).
  final List<Payment> payments;

  /// Приёмы в статусе «ждёт оплаты», по которым проведённого платежа НЕТ.
  final List<Visit> awaitingVisits;

  /// Документы возврата по [payments] — с датами. Нужны дебиторке «на дату в
  /// прошлом»: возврат, оформленный после этой даты, тогда ещё не случился,
  /// и счёт на ту дату был оплачен (см. [receivablesOf]).
  final List<PaymentRefund> refunds;

  /// Приёмы «ждёт оплаты», по которым уже есть проведённый платёж
  /// (`payments.visit_id`, статус «оплачен»). Наследие старой схемы, где
  /// платёж и отметка приёма были двумя записями: деньги в кассе, а приём
  /// навсегда «ждёт оплаты». Это НЕ долг: в задолженность и «Не оплачено
  /// услуг» они не входят, а показываются отдельным списком.
  final List<Visit> paidAwaitingVisits;

  /// Проверить платежи по приёмам «ждёт оплаты» не удалось: среди
  /// [awaitingVisits] могут быть уже оплаченные — задолженность по приёмам
  /// может оказаться МЕНЬШЕ показанной (не «не меньше»).
  final bool visitPaymentsUnchecked;
}

/// Дебиторская задолженность.
class ReceivablesSummary {
  const ReceivablesSummary({
    required this.debts,
    required this.invoicesDue,
    required this.invoiceLines,
    required this.visitsDue,
    required this.visitsCount,
    required this.unpricedVisits,
    this.paidAwaitingCount = 0,
    this.visitsUnchecked = false,
    this.undatedRefunds = 0,
    this.partLines = 0,
  });

  /// Счета с остатком, самые старые сверху.
  final List<InvoiceBalance> debts;

  /// Σ остатков по счетам — АРИФМЕТИКА, а не статус счёта.
  final num invoicesDue;

  /// Сколько услуг (строк × количество) в этих счетах. Часть разделённой
  /// строки (K2) — 0: услуга сосчитана частью в платеже
  /// (`PaymentItem.units`), и долг по ней виден суммой [invoicesDue].
  final int invoiceLines;

  /// Сколько строк этих счетов — части разделённых строк (K2): остаток
  /// за услугу, которую «Оплачено услуг» уже сосчитало целиком. Без этого
  /// карточка «Не оплачено услуг» показывала бы «0» рядом с суммой долга
  /// и не говорила бы, откуда долг (перепроверка фазы 4б).
  final int partLines;

  /// Σ цен приёмов «ждёт оплаты» с известной ценой.
  final num visitsDue;
  final int visitsCount;

  /// Приёмы «ждёт оплаты» БЕЗ цены. Их сумма неизвестна — это не ноль, и
  /// итог задолженности с ними — нижняя граница.
  final int unpricedVisits;

  /// Приёмы «ждёт оплаты» с проведённым платежом — не долг (см.
  /// [ReceivablesSnapshot.paidAwaitingVisits]); на дату «на» и раньше.
  final int paidAwaitingCount;

  /// Оплата приёмов «ждёт оплаты» не проверена — долг по приёмам может
  /// оказаться меньше показанного.
  final bool visitsUnchecked;

  /// Возвратов по платежам счетов без даты — для даты «на» в прошлом они
  /// считаются сделанными до неё (иначе их не к чему отнести).
  final int undatedRefunds;

  int get invoicesCount => debts.length;
  num get total => invoicesDue + visitsDue;

  /// Итог точен (нет приёмов без цены).
  bool get isExact => unpricedVisits == 0;
}

/// Задолженность на дату [asOfIso] (включительно) по снимку [s].
///
/// [paymentsModuleOn] — у клиники без «Кассы» приём в `awaiting_payment` —
/// это просто «зарегистрирован», а не долг: оплаты в такой системе никто не
/// ждёт, и считать его дебиторкой значит выдумать долг.
///
/// Возвраты по платежам: «на сейчас» — по текущему `refunded_amount`; «на
/// дату в прошлом» — без возвратов, оформленных ПОСЛЕ неё (по документам
/// возврата [ReceivablesSnapshot.refunds] и `refund_day` старой схемы).
/// Раньше и для прошлой даты брался сегодняшний `refunded_amount`: счёт,
/// оплаченный 25.11 и возвращённый 03.12, на 30.11 выглядел долгом, хотя
/// тогда был закрыт, — а экран обещал «по платежам до этой даты».
ReceivablesSummary receivablesOf(
  ReceivablesSnapshot s, {
  String? asOfIso,
  bool paymentsModuleOn = true,
}) {
  bool upTo(String day) => asOfIso == null || day.compareTo(asOfIso) <= 0;
  final invoices = s.invoices.where((i) => upTo(i.day)).toList();
  final payments = s.payments.where((p) => upTo(p.day)).toList();
  // Возвращённое ПОСЛЕ даты «на» — тогда ещё было у клиники.
  final laterRefunded = <String, num>{};
  var undated = 0;
  if (asOfIso != null) {
    final ids = <String>{for (final p in payments) p.id};
    final seen = <String>{};
    for (final r in s.refunds) {
      if (!ids.contains(r.paymentId) || (r.id.isNotEmpty && !seen.add(r.id))) {
        continue;
      }
      if (r.refundDay.isEmpty) {
        undated++;
      } else if (r.refundDay.compareTo(asOfIso) > 0) {
        laterRefunded[r.paymentId] =
            (laterRefunded[r.paymentId] ?? 0) + r.amount;
      }
    }
    for (final p in payments) {
      // Старый возврат — документа нет, весь платёж в день `refund_day`.
      if (!p.isLegacyRefund) continue;
      final day = p.refundDay ?? '';
      if (day.isEmpty) {
        undated++;
      } else if (day.compareTo(asOfIso) > 0) {
        laterRefunded[p.id] = p.total;
      }
    }
  }
  final List<InvoiceBalance> balances;
  if (laterRefunded.isEmpty) {
    balances = balancesOf(invoices, payments);
  } else {
    final paidBy = <String, num>{};
    for (final p in payments) {
      final id = p.invoiceId;
      if (id == null || id.isEmpty) continue;
      var kept = p.retainedAmount + (laterRefunded[p.id] ?? 0);
      if (kept > p.total) kept = p.total;
      if (kept <= 0) continue;
      paidBy[id] = (paidBy[id] ?? 0) + kept;
    }
    balances = <InvoiceBalance>[
      for (final i in invoices)
        InvoiceBalance(invoice: i, paid: paidBy[i.id] ?? 0),
    ];
  }
  final debts = outstandingDebts(balances);
  num visitsDue = 0;
  var visits = 0, unpriced = 0, paidAwaiting = 0;
  if (paymentsModuleOn) {
    for (final v in s.awaitingVisits) {
      if (!v.isAwaitingPayment || !upTo(v.day)) continue;
      visits++;
      final price = v.servicePrice;
      if (price == null) {
        unpriced++;
      } else {
        visitsDue += price;
      }
    }
    for (final v in s.paidAwaitingVisits) {
      if (upTo(v.day)) paidAwaiting++;
    }
  }
  return ReceivablesSummary(
    paidAwaitingCount: paidAwaiting,
    visitsUnchecked: paymentsModuleOn && s.visitPaymentsUnchecked,
    undatedRefunds: undated,
    debts: debts,
    invoicesDue: debts.fold<num>(0, (sum, b) => sum + b.due),
    // units, а не qty (перепроверка фазы 4б): часть разделённой строки в
    // счёте на остаток (K2) несёт 0 — услугу целиком уже сосчитала часть в
    // платеже («Оплачено услуг»). По qty одна услуга была сразу и
    // оплаченной, и неоплаченной. У целых строк units == qty.
    invoiceLines: debts.fold<int>(
      0,
      (sum, b) => sum + b.invoice.items.fold<int>(0, (n, i) => n + i.units),
    ),
    partLines: debts.fold<int>(
      0,
      (sum, b) => sum + b.invoice.items.where((i) => i.isPart).length,
    ),
    visitsDue: visitsDue,
    visitsCount: visits,
    unpricedVisits: unpriced,
  );
}

/// Документы периода для [FinanceLedger.compute].
///
/// Выборки — как их делает слой данных:
///  * [payments] — платежи с `day` в периоде;
///  * [refundedPayments] — платежи с `refund_day` в периоде (старые возвраты
///    и полные возвраты новой схемы — последние пропускаются, см.
///    [refundEventsOf]);
///  * [refunds] — документы `payment_refunds` с `refund_day` в периоде;
///  * [invoices] — счета с `day` в периоде (начисление в долг);
///  * [expenses], [withdrawals], [adjustments] — по `day`;
///  * [shifts] — смены, открытые в периоде, и все пересекающие его;
///  * [visits] — приёмы с `day` в периоде (пациенты);
///  * [receivables] — снимок задолженности (не по периоду, а «на дату»).
///
/// Документы вне периода игнорируются: их можно передавать с запасом.
class LedgerInput {
  const LedgerInput({
    required this.range,
    this.payments = const <Payment>[],
    this.refundedPayments = const <Payment>[],
    this.refunds = const <PaymentRefund>[],
    this.invoices = const <Invoice>[],
    this.expenses = const <CashExpense>[],
    this.withdrawals = const <CashWithdrawal>[],
    this.adjustments = const <CashAdjustment>[],
    this.shifts = const <CashShift>[],
    this.visits = const <Visit>[],
    this.receivables,
    this.openShift,
    this.openShiftDocs,
    this.paymentLookup = const <String, Payment>{},
    this.staffNames = const <String, String>{},
    this.clinicNames = const <String, String>{},
    this.completeness = const LedgerCompleteness(),
    this.paymentsModuleOn = true,
    this.today,
    this.postCloseAdjustments,
    this.cashStateUnknown = false,
    this.openShiftDocsMissing = false,
    this.closedCash,
    this.outsideShifts = const <CashShift>[],
  });

  final DateRange range;
  final List<Payment> payments;
  final List<Payment> refundedPayments;
  final List<PaymentRefund> refunds;
  final List<Invoice> invoices;
  final List<CashExpense> expenses;
  final List<CashWithdrawal> withdrawals;
  final List<CashAdjustment> adjustments;
  final List<CashShift> shifts;
  final List<Visit> visits;
  final ReceivablesSnapshot? receivables;

  /// Открытая сейчас смена кассы — для «остатка наличных».
  final CashShift? openShift;

  /// Документы открытой смены, если она открыта раньше начала периода.
  /// Без них остаток такой смены по документам периода был бы неверным —
  /// и тогда он не считается вовсе (`null` с объяснением).
  final ShiftDocs? openShiftDocs;

  /// Платежи по id — для возвратов, чей платёж проведён до периода
  /// (пациент, состав чека в расшифровке).
  final Map<String, Payment> paymentLookup;

  /// uid → ФИО сотрудника — подписи разреза по кассирам.
  final Map<String, String> staffNames;

  /// id клиники → название — подписи разреза по клиникам.
  final Map<String, String> clinicNames;

  final LedgerCompleteness completeness;

  /// Включён ли у клиники модуль «Касса» (см. [receivablesOf]).
  final bool paymentsModuleOn;

  /// «Сегодня» — дни после него в разрезах по времени не рисуются: они ещё
  /// не наступили, и ноль за них был бы неправдой.
  final DateTime? today;

  /// Поправки закрытых смен периода, дочитанные по `target_shift_id` (их
  /// `day` — день внесения, обычно ПОСЛЕ конца периода). В обороты периода
  /// не входят — только в [ShiftLine.postCloseIn]/[ShiftLine.postCloseOut]
  /// вместе с поправками из [adjustments] (без повторов по id).
  ///
  /// `null` — не дочитывали. Тогда у закрытых смен прошлого периода поправки
  /// после его конца неизвестны ([ShiftLine.postCloseKnown] = false); сбой
  /// или усечение дочитки — раздел [kSecPostClose] в [completeness].
  ///
  /// Раньше поправка 02.12 к смене 28.11 не попадала ни в «Смены» ноября, ни
  /// в отчёт 5, ни в историю кассы (там стоял 0), хотя карточка той же смены
  /// показывала −70: бухгалтер видел неисправленную недостачу.
  final List<CashAdjustment>? postCloseAdjustments;

  /// Состояние кассы прочитать не удалось: открыта ли смена — НЕИЗВЕСТНО.
  /// [openShift] тогда `null`, но это не «смена не открыта», и экран обязан
  /// сказать «состояние кассы неизвестно».
  final bool cashStateUnknown;

  /// Смена открыта ([openShift] задан), но её документы вне периода не
  /// загрузились — остаток не посчитан, причину загрузчик уже сказал
  /// словами. Без флага расчёт добавил бы вторую, менее точную пометку.
  final bool openShiftDocsMissing;

  /// Касса закрыта (смены нет, замок свободен): что пересчитано при
  /// закрытии последней смены. `null` — не применимо или кассы нет.
  final ClosedCash? closedCash;

  /// Смены, прочитанные с запасом, но НЕ пересекающие период — только для
  /// подписи строки разреза «по сменам». Поправка 02.12 к смене 28.11
  /// попадает в декабрь операцией этой смены; раньше её строка называлась
  /// «Смена (не загружена)», хотя смена прочитана, — теперь «Смена 28.11 …
  /// · вне периода». В расчёты эти смены не входят.
  final List<CashShift> outsideShifts;

  /// Что известно о кассе «сейчас».
  CashState get cashState => cashStateUnknown
      ? CashState.unknown
      : (openShift != null && openShift!.isOpen
            ? CashState.open
            : CashState.closed);
}

// ─────────────────────────────────────────────────────────────────────────────
// Итоги
// ─────────────────────────────────────────────────────────────────────────────

/// Показатели PLAN.md §3. `null` — не посчитано (раздел не загрузился или
/// данных для показателя нет); это НЕ ноль, и экран обязан сказать это
/// словами.
class LedgerTotals {
  const LedgerTotals({
    this.accrued,
    this.accruedDirect,
    this.accruedInvoices,
    this.received,
    this.paymentsCount,
    this.debtCollected,
    this.refunds,
    this.refundsCount,
    this.expenses,
    this.expensesCount,
    this.withdrawals,
    this.deposits,
    this.correctionsIn,
    this.correctionsOut,
    this.cashMovement,
    this.receivables,
    this.cashOnHand,
    this.averageCheck,
    this.directSalesCount,
    this.patients,
    this.anonymousChecks,
    this.paidServicesCount,
    this.paidServicesAmount,
    this.unpaidServicesCount,
    this.unpaidServicesAmount,
    this.overrideCount = 0,
  });

  /// Начислено: прямые продажи + счета в долг (без аннулированных).
  final num? accrued;
  final num? accruedDirect;
  final num? accruedInvoices;

  /// Поступило денег по способам (включая оплату долгов).
  final MethodAmounts? received;
  final int? paymentsCount;

  /// Из поступившего — оплата долгов.
  final num? debtCollected;

  /// Возвраты по способам.
  final MethodAmounts? refunds;
  final int? refundsCount;

  /// Расходы (непогашенные) по способам.
  final MethodAmounts? expenses;
  final int? expensesCount;

  final num? withdrawals;
  final num? deposits;

  /// Корректировки (все, включая поправки закрытых смен).
  final num? correctionsIn;
  final num? correctionsOut;

  /// Изменение наличных в ящиках за период — [expectedCashOf] с нулевым
  /// остатком на начало.
  final num? cashMovement;

  final ReceivablesSummary? receivables;

  /// Ожидаемый остаток наличных открытой смены. Безналичный остаток
  /// системой не ведётся — так и пишется на экране.
  final num? cashOnHand;

  /// Средний чек: прямые продажи / их число.
  final num? averageCheck;
  final int? directSalesCount;

  /// Уникальные пациенты в платежах и приёмах периода.
  final int? patients;

  /// Чеки без карты пациента — в [patients] не входят (кто это, неизвестно).
  final int? anonymousChecks;

  final int? paidServicesCount;
  final num? paidServicesAmount;
  final int? unpaidServicesCount;
  final num? unpaidServicesAmount;

  /// Операции, проведённые вне смены по праву `cash.override`.
  final int overrideCount;

  num? get receivedTotal => received?.total;
  num? get refundsTotal => refunds?.total;
  num? get expensesTotal => expenses?.total;

  /// Чистые поступления: поступило − возвраты.
  num? get netReceipts => (received == null || refunds == null)
      ? null
      : received!.total - refunds!.total;

  /// Финансовый результат (кассовый): чистые поступления − расходы.
  num? get result => (netReceipts == null || expenses == null)
      ? null
      : netReceipts! - expenses!.total;

  num? get receivablesTotal => receivables?.total;

  /// Значение показателя одним числом — для карточек и сравнения периодов.
  num? valueOf(LedgerMetric m) => switch (m) {
    LedgerMetric.accrued => accrued,
    LedgerMetric.received => receivedTotal,
    LedgerMetric.refunds => refundsTotal,
    LedgerMetric.netReceipts => netReceipts,
    LedgerMetric.expenses => expensesTotal,
    LedgerMetric.result => result,
    LedgerMetric.receivables => receivablesTotal,
    LedgerMetric.cashOnHand => cashOnHand,
    LedgerMetric.averageCheck => averageCheck,
    LedgerMetric.patients => patients,
    LedgerMetric.paidServices => paidServicesCount,
    LedgerMetric.unpaidServices => unpaidServicesCount,
    LedgerMetric.withdrawals => withdrawals,
    LedgerMetric.deposits => deposits,
    LedgerMetric.corrections =>
      (correctionsIn == null || correctionsOut == null)
          ? null
          : correctionsIn! - correctionsOut!,
    LedgerMetric.cashMovement => cashMovement,
  };
}

/// Разница с предыдущим периодом.
class LedgerDelta {
  const LedgerDelta(this.current, this.previous);

  final num? current;
  final num? previous;

  /// Абсолютная разница; `null`, если хоть одно значение не посчитано.
  num? get absolute =>
      (current == null || previous == null) ? null : current! - previous!;

  /// Относительная разница; `null` и при нулевом прошлом значении — «рост с
  /// нуля» в процентах не выражается, и «+∞%» на карточке был бы враньём.
  double? get percent {
    final a = absolute;
    if (a == null || previous == 0) return null;
    return a / previous!.abs() * 100;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Разрезы
// ─────────────────────────────────────────────────────────────────────────────

/// Разрез для графиков, отчётов и расшифровки.
enum LedgerGroup {
  day,
  week,
  month,
  year,
  method,
  service,
  performer,
  cashier,
  clinic,
  expenseCategory,
  shift,
}

const Set<LedgerGroup> kTimeGroups = <LedgerGroup>{
  LedgerGroup.day,
  LedgerGroup.week,
  LedgerGroup.month,
  LedgerGroup.year,
};

/// Ключ «не разложено по прайсу» (строки без `service_id`).
const String kUnlinkedKey = '';

/// Ключ возвратов, которые нельзя точно разложить по услугам/исполнителям
/// (частичный возврат, возврат оплаты долга, платёж не загружен).
const String kUnallocatedRefundKey = '~refunds';

/// Строка разреза. Поле `null` — показатель к этому разрезу не применим
/// (расходы «по услугам») или его раздел не загрузился. Это не ноль.
class LedgerBucket {
  const LedgerBucket({
    required this.group,
    required this.key,
    required this.label,
    this.accrued,
    this.received,
    this.receivedByMethod,
    this.refunds,
    this.refundsByMethod,
    this.expenses,
    this.payments = 0,
    this.qty = 0,
    this.operations = 0,
    this.patients,
    this.days,
    this.fullUnit = true,
    this.startIso,
  });

  final LedgerGroup group;
  final String key;
  final String label;

  /// Разрезы по времени: сколько дней ПЕРИОДА (по «сегодня» включительно)
  /// попало в строку. Неделя на границе месяца бывает в 1 день; сравнивать
  /// её с полной неделей прошлого периода — рисовать падение, которого нет.
  /// `null` — не разрез по времени.
  final int? days;

  /// Строка — целая календарная единица (7 дней недели, все дни месяца).
  final bool fullUnit;

  /// Первый день строки в периоде (у недели — не понедельник, если неделя
  /// началась до периода); `null` — не разрез по времени.
  final String? startIso;

  final num? accrued;
  final num? received;
  final MethodAmounts? receivedByMethod;
  final num? refunds;
  final MethodAmounts? refundsByMethod;
  final num? expenses;

  /// Платежей (чеков) в строке.
  final int payments;

  /// Услуг (количество) — для разрезов по услугам и исполнителям.
  final int qty;

  /// Операций в строке (вместе с погашенными).
  final int operations;

  /// Уникальных пациентов — только для разрезов по времени.
  final int? patients;

  num? get net =>
      (received == null || refunds == null) ? null : received! - refunds!;

  num? get result =>
      (net == null || expenses == null) ? null : net! - expenses!;
}

/// Разделы, по которым пересчитывается остаток смены ([ShiftLine.recomputed]):
/// те же, от которых зависит «Остаток наличных».
const Set<String> kShiftRecomputeSections = <String>{
  ..._cashSections,
  kSecShifts,
};

/// Строка разреза «по сменам»: пересчёт, снимок и поправки после закрытия.
class ShiftLine {
  const ShiftLine({
    required this.key,
    required this.label,
    this.shift,
    this.recomputed,
    this.partial = false,
    this.recomputeKnown = true,
    this.postCloseIn = 0,
    this.postCloseOut = 0,
    this.postCloseCount = 0,
    this.postCloseCashNet = 0,
    this.postCloseCashCount = 0,
    this.postCloseKnown = true,
    this.bucket,
  });

  /// id смены; [kUnlinkedKey] — операции вне смены.
  final String key;
  final String label;

  /// `null` — операции вне смены или смена не загружена.
  final CashShift? shift;

  /// Отчёт, пересчитанный из документов периода. `null` и при неполных
  /// данных ([recomputeKnown] = false) — пересчёт тогда не строится вовсе.
  final ShiftReport? recomputed;

  /// Смена выходит за границы периода: пересчёт по документам периода
  /// неполон, и сравнивать его со снимком нельзя.
  final bool partial;

  /// Данные периода, по которым пересчитывается остаток, полны: ни один
  /// раздел из [kShiftRecomputeSections] не упал, не усечён и не содержит
  /// нечитаемых документов. Это НЕ [partial] (смена выходит за период):
  /// смена может целиком лежать в периоде, а её платёж — не попасть в
  /// выборку.
  ///
  /// ЗАЧЕМ. Раньше пересчёт строился по тому, что прочиталось. «Этот год» у
  /// клиники, где платежей больше потолка выборки, терял самые старые: у
  /// закрытой 10.01 смены (500 на начало + 1000 наличными, в снимке 1500)
  /// пересчёт выходил 500, «Пересчёт − снимок» = −1000, карточка краснела и
  /// попадала в «Требуют внимания» — недостача, которой нет. Карточка той же
  /// смены в кассе расхождения не показывала: там оно считается только при
  /// полных данных.
  final bool recomputeKnown;

  /// Поправки закрытой смены, сделанные после закрытия — ВСЕ найденные:
  /// внесённые в периоде и дочитанные по `target_shift_id` после него.
  final num postCloseIn;
  final num postCloseOut;
  final int postCloseCount;

  /// Из них наличными: со знаком и сколько. Нужны рядом с наличными
  /// (кассовый отчёт «только наличные»): безналичная поправка ящик не
  /// объясняет.
  final num postCloseCashNet;
  final int postCloseCashCount;

  /// Поправки после закрытия известны полностью. `false` — дочитка поправок,
  /// внесённых после конца периода, не загрузилась, усечена или не
  /// выполнялась: [postCloseIn]/[postCloseOut] тогда — только найденное, и
  /// показывать их надо как «не меньше»/«—», а не как итог.
  final bool postCloseKnown;

  /// Поступления/возвраты/расходы смены в периоде.
  final LedgerBucket? bucket;

  /// Снимок, сохранённый при закрытии.
  ShiftReport? get snapshot => shift?.report;

  /// Ожидалось по документу смены: снимок, а у смен старше снимка —
  /// `expected_amount`. `null` — ни того, ни другого (смена открыта или
  /// закрыта до появления полей): «ожидалось 0» было бы неправдой.
  num? get storedExpected => snapshot?.expectedCash ?? shift?.expectedAmount;

  /// Пересчёт, который можно показывать и сравнивать со снимком: смена
  /// целиком в периоде и данные полные. `null` — пересчёта нет или он был
  /// бы по части операций (правдоподобное и неверное число).
  ShiftReport? get fullRecomputed =>
      (partial || !recomputeKnown) ? null : recomputed;

  /// Пересчёт минус сохранённое ожидание. Ненулевое при полных данных —
  /// повод разобраться (поздняя правка, сторно после закрытия). `null` —
  /// сравнивать не с чем или не по чему: смена выходит за период, данные
  /// неполны ([recomputeKnown]), снимка нет.
  num? get drift {
    final stored = storedExpected;
    final r = fullRecomputed;
    if (stored == null || r == null) return null;
    return r.expectedCash - stored;
  }

  bool get hasDrift => drift != null && !sameMoney(drift!, 0);

  /// Итог поправок после закрытия со знаком (по найденным).
  num get postCloseNet => postCloseIn - postCloseOut;

  /// Итог поправок после закрытия со знаком; `null` — известен не полностью
  /// ([postCloseKnown] = false). Для отчётов и экранов: «—», а не 0.
  num? get knownPostCloseNet => postCloseKnown ? postCloseNet : null;

  /// То же — только наличные поправки ([postCloseCashNet]).
  num? get knownPostCloseCashNet => postCloseKnown ? postCloseCashNet : null;
}

// ─────────────────────────────────────────────────────────────────────────────
// Ledger
// ─────────────────────────────────────────────────────────────────────────────

/// Единый финансовый расчёт (PLAN.md §3): одна чистая функция над документами
/// периода. Её используют «Финансы», отчёты и — через ту же формулу
/// [ShiftReport.fromScoped] — касса и история.
///
/// Появился, потому что одна и та же величина считалась в разных местах
/// по-разному: средний чек — тремя формулами, разбивка по способам — двумя,
/// график выручки не сходился с карточкой «сегодня», а возврат одного и того
/// же платежа относился к разным сменам. Сверить кассу с отчётом было
/// нельзя в принципе.
class FinanceLedger {
  FinanceLedger._({
    required this.range,
    required this.totals,
    required this.completeness,
    required this.warnings,
    required this.operations,
    required List<ShiftLine> shiftBase,
    required LedgerInput input,
    required Map<String, CashShift> shiftsById,
    required Map<String, Set<String>> patientsByDay,
  }) : _input = input,
       _shiftBase = shiftBase,
       _shiftsById = shiftsById,
       _patientsByDay = patientsByDay;

  final DateRange range;
  final LedgerTotals totals;
  final LedgerCompleteness completeness;

  /// Предупреждения о неполноте — готовыми фразами для экрана и выгрузки.
  final List<String> warnings;

  /// Все операции периода, самые свежие сверху (погашенные — тоже).
  final List<LedgerOperation> operations;

  /// Разрез по сменам: пересчёт, снимок, поправки после закрытия и итоги
  /// операций смены в периоде. Операции вне смены и смены, которых нет среди
  /// загруженных, — тоже строками: деньги, не отнесённые ни к одной смене,
  /// не должны пропадать из разреза. Инвариант: Σ `bucket.received` строк ==
  /// `totals.received`.
  ///
  /// Строка без базы — по ключам [_shiftBase], а не по известным сменам.
  /// Раньше сверялись с `_shiftsById`, куда открытая смена попадает из кассы
  /// даже при упавшем разделе «Смены» (база тогда пуста): операции текущей
  /// смены пропадали из отчёта 5 и вкладки «Смены», а операции чужих смен
  /// оставались — «Поступило» отчёта было меньше «Поступило» периода.
  late final List<ShiftLine> shiftLines = () {
    final byShift = <String, LedgerBucket>{
      for (final b in buckets(LedgerGroup.shift)) b.key: b,
    };
    final base = <String>{for (final l in _shiftBase) l.key};
    return <ShiftLine>[
      for (final l in _shiftBase)
        ShiftLine(
          key: l.key,
          label: l.label,
          shift: l.shift,
          recomputed: l.recomputed,
          partial: l.partial,
          recomputeKnown: l.recomputeKnown,
          postCloseIn: l.postCloseIn,
          postCloseOut: l.postCloseOut,
          postCloseCount: l.postCloseCount,
          postCloseCashNet: l.postCloseCashNet,
          postCloseCashCount: l.postCloseCashCount,
          postCloseKnown: l.postCloseKnown,
          bucket: byShift[l.key],
        ),
      // Подпись бакета известной смены (открытой — из кассы) — её название,
      // а пересчёта нет: смены периода не прочитаны.
      for (final b in byShift.values)
        if (!base.contains(b.key))
          ShiftLine(key: b.key, label: b.label, bucket: b),
    ];
  }();

  final LedgerInput _input;

  /// Вход расчёта — чтобы построить отчёт прошлого периода ТЕМ ЖЕ
  /// определением (`ReportContext` требует вход: имена сотрудников, платежи
  /// возвратов). Раньше наружу отдавался только итог, и сравнение в отчёте
  /// пришлось бы считать своей формулой мимо определения отчёта.
  LedgerInput get input => _input;
  final List<ShiftLine> _shiftBase;
  final Map<String, CashShift> _shiftsById;
  final Map<String, Set<String>> _patientsByDay;
  final Map<LedgerGroup, List<LedgerBucket>> _buckets =
      <LedgerGroup, List<LedgerBucket>>{};

  /// Не посчитан ли показатель (раздел не загрузился).
  bool isFailed(LedgerMetric m) =>
      kLedgerMetricSections[m]!.any(completeness.isFailed);

  /// Посчитан ли показатель по неполным данным («не меньше»).
  bool isPartial(LedgerMetric m) =>
      !isFailed(m) && kLedgerMetricSections[m]!.any(completeness.isPartial);

  /// Сравнение показателя с [previous] (тот же показатель прошлого периода).
  LedgerDelta delta(LedgerMetric m, FinanceLedger previous) =>
      LedgerDelta(totals.valueOf(m), previous.totals.valueOf(m));

  /// Строки разреза [group]. Разрезы по времени содержат ВСЕ дни/недели/
  /// месяцы периода до «сегодня» — день без операций при полных данных
  /// действительно нулевой; дни после «сегодня» не рисуются.
  List<LedgerBucket> buckets(LedgerGroup group) =>
      _buckets.putIfAbsent(group, () => _buildBuckets(group));

  /// Расшифровка строки [key] разреза [group]: операции и итоги. Строится
  /// тем же отнесением, что и [buckets], поэтому сумма строк равна столбцу.
  Drilldown drill(LedgerGroup group, String key) {
    final ops = <LedgerOperation>[];
    for (final op in operations) {
      for (final p in _portions(op, group)) {
        if (p.key == key) ops.add(p.op);
      }
    }
    String? title;
    for (final b in buckets(group)) {
      if (b.key == key) title = b.label;
    }
    return Drilldown(title: title ?? _emptyLabel(group, key), operations: ops);
  }

  /// Считает ledger.
  factory FinanceLedger.compute(LedgerInput input) {
    final range = input.range.normalized();
    final c = input.completeness;
    final warnings = <String>[];
    bool inRange(String day) => day.isNotEmpty && range.containsIso(day);

    // ── Документы периода (без повторов: выборки могут пересекаться) ──────
    final payments = _dedupe(
      input.payments,
      (p) => p.id,
    ).where((p) => inRange(p.day)).toList();
    final lookup = <String, Payment>{
      ...input.paymentLookup,
      for (final p in input.payments) p.id: p,
      for (final p in input.refundedPayments) p.id: p,
    };
    final allEvents = refundEventsOf(
      refunds: input.refunds,
      refundedPayments: input.refundedPayments,
      paymentLookup: lookup,
    );
    final undated = allEvents.where((e) => !e.hasDay).length;
    final events = allEvents.where((e) => inRange(e.day)).toList();
    final invoices = _dedupe(
      input.invoices,
      (i) => i.id,
    ).where((i) => inRange(i.day)).toList();
    final expenses = _dedupe(
      input.expenses,
      (e) => e.id,
    ).where((e) => inRange(e.day)).toList();
    final withdrawals = _dedupe(
      input.withdrawals,
      (w) => w.id,
    ).where((w) => inRange(w.day)).toList();
    final adjustments = _dedupe(
      input.adjustments,
      (a) => a.id,
    ).where((a) => inRange(a.day)).toList();
    final visits = _dedupe(
      input.visits,
      (v) => v.id,
    ).where((v) => inRange(v.day)).toList();

    // ── Смены: явная ссылка или окно времени ─────────────────────────────
    final shiftsById = <String, CashShift>{
      for (final s in input.shifts) s.id: s,
      if (input.openShift != null) input.openShift!.id: input.openShift!,
    };
    ({String? id, bool inferred}) shiftOf(String? explicit, DateTime? at) {
      if (explicit != null) return (id: explicit, inferred: false);
      for (final s in shiftsById.values) {
        if (belongsToShift(s, shiftId: null, at: at)) {
          return (id: s.id, inferred: true);
        }
      }
      return (id: null, inferred: false);
    }

    // ── Операции ─────────────────────────────────────────────────────────
    final ops = <LedgerOperation>[];
    for (final p in payments) {
      final sh = shiftOf(p.shiftId, p.createdAt);
      ops.add(
        LedgerOperation(
          type: p.isDebtPayment ? LedgerOpType.debtPayment : LedgerOpType.sale,
          day: p.day,
          at: p.createdAt,
          amount: p.total,
          amounts: p.amounts,
          collection: 'payments',
          docId: p.id,
          patientId: p.patientId,
          patientName: p.patientName,
          by: p.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: p.clinicId,
          note: p.itemsSummary,
          isOverride: p.isOverride,
          items: p.items,
        ),
      );
    }
    for (final e in events) {
      final pay = e.payment;
      final sh = shiftOf(e.shiftId, e.at);
      // Возврат раскладывается по услугам, только если это ТОЧНО известно:
      // вернули прямую продажу целиком. Частичный возврат по строкам не
      // разнесён в документе, и делить его пропорционально — догадка.
      final exact =
          pay != null &&
          !pay.isDebtPayment &&
          (e.legacy || sameMoney(e.amount, pay.total));
      ops.add(
        LedgerOperation(
          type: LedgerOpType.refund,
          day: e.day,
          at: e.at,
          amount: e.amount,
          amounts: e.amounts,
          collection: e.sourceCollection,
          docId: e.sourceId,
          patientId: pay?.patientId,
          patientName: pay?.patientName,
          by: e.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: e.clinicId ?? pay?.clinicId,
          note: e.reason,
          isOverride: e.isOverride,
          legacy: e.legacy,
          items: exact ? pay.items : const <PaymentItem>[],
          paymentId: e.paymentId,
        ),
      );
    }
    for (final i in invoices) {
      final sh = shiftOf(i.shiftId, i.createdAt);
      ops.add(
        LedgerOperation(
          type: LedgerOpType.invoice,
          day: i.day,
          at: i.createdAt,
          amount: i.total,
          collection: 'invoices',
          docId: i.id,
          patientId: i.patientId,
          patientName: i.patientName,
          by: i.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: i.clinicId,
          note: i.itemsSummary,
          voided: i.isCancelled,
          voidReason: i.cancelReason,
          isOverride: i.isOverride,
          items: i.items,
        ),
      );
    }
    for (final e in expenses) {
      final sh = shiftOf(e.shiftId, e.createdAt);
      ops.add(
        LedgerOperation(
          type: LedgerOpType.expense,
          day: e.day,
          at: e.createdAt,
          amount: e.amount,
          amounts: e.amounts,
          collection: 'cash_expenses',
          docId: e.id,
          by: e.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: e.clinicId,
          category: e.category,
          note: e.description,
          voided: e.voided,
          voidReason: e.voidReason,
          isOverride: e.isOverride,
        ),
      );
    }
    for (final w in withdrawals) {
      final sh = shiftOf(w.shiftId, w.createdAt);
      ops.add(
        LedgerOperation(
          type: LedgerOpType.withdrawal,
          day: w.day,
          at: w.createdAt,
          amount: w.amount,
          amounts: MethodAmounts(cash: w.amount),
          collection: 'cash_withdrawals',
          docId: w.id,
          by: w.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: w.clinicId,
          note: w.reason,
          voided: w.voided,
          voidReason: w.voidReason,
          isOverride: w.isOverride,
        ),
      );
    }
    var unknownAdj = 0;
    for (final a in adjustments) {
      if (!a.isKnownType) {
        unknownAdj++;
        continue;
      }
      final sh = shiftOf(a.targetShiftId ?? a.shiftId, a.createdAt);
      ops.add(
        LedgerOperation(
          type: a.isDeposit
              ? LedgerOpType.deposit
              : (a.isOut
                    ? LedgerOpType.correctionOut
                    : LedgerOpType.correctionIn),
          day: a.day,
          at: a.createdAt,
          amount: a.amount,
          amounts: MethodAmounts.single(a.method, a.amount),
          collection: 'cash_adjustments',
          docId: a.id,
          by: a.createdBy,
          shiftId: sh.id,
          shiftInferred: sh.inferred,
          clinicId: a.clinicId,
          note: a.isPostClose
              ? '${a.reason} (поправка закрытой смены)'
              : a.reason,
        ),
      );
    }
    ops.sort((a, b) {
      final byDay = b.day.compareTo(a.day);
      if (byDay != 0) return byDay;
      final ta = a.at, tb = b.at;
      if (ta == null || tb == null) return 0;
      return tb.compareTo(ta);
    });

    // ── Итоги — ТОЙ ЖЕ формулой, что касса ([ShiftReport.fromScoped]) ────
    final flow = ShiftReport.fromScoped(
      opening: 0,
      payments: payments,
      refunds: events,
      expenses: expenses,
      withdrawals: withdrawals,
      adjustments: adjustments,
    );
    bool ok(LedgerMetric m) => !kLedgerMetricSections[m]!.any(c.isFailed);

    num accruedDirect = 0, directSales = 0, debtCollected = 0;
    var directCount = 0, overrides = 0;
    var paidQty = 0;
    num paidAmount = 0;
    final patientKeys = <String>{};
    final patientsByDay = <String, Set<String>>{};
    var anonymous = 0;
    void notePatient(String day, String? key) {
      if (key == null) return;
      patientKeys.add(key);
      (patientsByDay[day] ??= <String>{}).add(key);
    }

    for (final p in payments) {
      if (p.isOverride) overrides++;
      final key = _patientKey(p.patientId, p.mrn);
      if (key == null) anonymous++;
      notePatient(p.day, key);
      if (p.isDebtPayment) {
        debtCollected += p.total;
        continue;
      }
      accruedDirect += p.total;
      directSales += p.total;
      directCount++;
      if (!p.isFullyRefunded) {
        for (final it in p.items) {
          // units, а не qty (перепроверка фазы 4б): часть строки «2 × 900»,
          // разделённой частичной оплатой (K2), — одна строка с qty 1, и
          // «Оплачено услуг» считало две оказанные услуги одной. Как у
          // отчёта 10: часть в платеже несёт все единицы строки, часть в
          // счёте — 0 (PaymentItem.partUnits). У целых строк units == qty.
          paidQty += it.units;
          paidAmount += it.subtotal;
        }
      }
    }
    overrides += events.where((e) => e.isOverride).length;
    // Расход, изъятие и счёт тоже проводятся «без смены» по cash.override
    // (PLAN §2.8). Раньше их модели не читали override_reason, и счётчик
    // исключений видел только платежи и возвраты. Погашенные не считаются:
    // их нет и в итогах.
    overrides +=
        invoices.where((i) => i.isOverride && !i.isCancelled).length +
        expenses.where((e) => e.isOverride && e.counts).length +
        withdrawals.where((w) => w.isOverride && w.counts).length;
    for (final v in visits) {
      if (v.isCancelled || v.isNoShow) continue;
      notePatient(v.day, _patientKey(v.patientId, v.mrn));
    }
    final accruedInvoices = invoices
        .where((i) => !i.isCancelled)
        .fold<num>(0, (s, i) => s + i.total);
    num corrIn = 0, corrOut = 0;
    for (final a in adjustments) {
      if (!a.isCorrection) continue;
      if (a.isOut) {
        corrOut += a.amount;
      } else {
        corrIn += a.amount;
      }
    }

    // ── Задолженность ────────────────────────────────────────────────────
    ReceivablesSummary? receivables;
    if (input.receivables != null && ok(LedgerMetric.receivables)) {
      receivables = receivablesOf(
        input.receivables!,
        asOfIso: range.toIso,
        paymentsModuleOn: input.paymentsModuleOn,
      );
      if (!receivables.isExact) {
        warnings.add(
          'Приёмов «ждёт оплаты» без цены: ${receivables.unpricedVisits} — '
          'их сумма неизвестна, задолженность не меньше показанной.',
        );
      }
      if (receivables.visitsUnchecked) {
        warnings.add(
          'Не удалось проверить, оплачены ли приёмы «ждёт оплаты»: среди них '
          'могут быть уже оплаченные — задолженность по приёмам может '
          'оказаться меньше показанной.',
        );
      }
      if (receivables.undatedRefunds > 0) {
        warnings.add(
          'Возвратов по счетам без даты: ${receivables.undatedRefunds} — для '
          'задолженности на ${DateRange.dmy(range.to)} они считаются '
          'сделанными до этой даты.',
        );
      }
    }

    // ── Остаток наличных открытой смены ──────────────────────────────────
    num? cashOnHand;
    final open = input.openShift;
    if (open != null && open.isOpen && ok(LedgerMetric.cashOnHand)) {
      final docs = input.openShiftDocs;
      if (docs != null) {
        cashOnHand = docs.reportFor(open).expectedCash;
      } else if (range.containsIso(open.day) &&
          range.toIso.compareTo(DateRange.iso(input.today ?? DateTime.now())) >=
              0) {
        cashOnHand = ShiftReport.compute(
          shift: open,
          payments: payments,
          refundedPayments: input.refundedPayments
              .where((p) => inRange(p.refundDay ?? ''))
              .toList(),
          refunds: input.refunds.where((r) => inRange(r.refundDay)).toList(),
          expenses: expenses,
          withdrawals: withdrawals,
          adjustments: adjustments,
        ).expectedCash;
      } else if (!input.openShiftDocsMissing) {
        // Остаток — величина «на сейчас». Документы периода дают его,
        // только если смена открыта внутри периода, а период доходит до
        // сегодня; иначе часть операций смены не загружена, и число было бы
        // правдоподобным и неверным. (Если документы окна смены не
        // загрузились, загрузчик уже сказал это точнее — второй пометки нет.)
        warnings.add(
          'Остаток наличных не посчитан: открытая смена выходит за границы '
          'периода, а её документы вне периода не загружены.',
        );
      }
    }

    final totals = LedgerTotals(
      accrued: ok(LedgerMetric.accrued)
          ? accruedDirect + accruedInvoices
          : null,
      accruedDirect: ok(LedgerMetric.received) ? accruedDirect : null,
      accruedInvoices: c.isFailed(kSecInvoices) ? null : accruedInvoices,
      received: ok(LedgerMetric.received) ? flow.income.amounts : null,
      paymentsCount: ok(LedgerMetric.received) ? flow.income.count : null,
      debtCollected: ok(LedgerMetric.received) ? debtCollected : null,
      refunds: ok(LedgerMetric.refunds) ? flow.refunds.amounts : null,
      refundsCount: ok(LedgerMetric.refunds) ? flow.refunds.count : null,
      expenses: ok(LedgerMetric.expenses) ? flow.expenses.amounts : null,
      expensesCount: ok(LedgerMetric.expenses) ? flow.expenses.count : null,
      withdrawals: ok(LedgerMetric.withdrawals) ? flow.withdrawals.total : null,
      deposits: ok(LedgerMetric.deposits) ? flow.deposits.total : null,
      correctionsIn: ok(LedgerMetric.corrections) ? corrIn : null,
      correctionsOut: ok(LedgerMetric.corrections) ? corrOut : null,
      cashMovement: ok(LedgerMetric.cashMovement) ? flow.expectedCash : null,
      receivables: receivables,
      cashOnHand: cashOnHand,
      averageCheck: ok(LedgerMetric.averageCheck) && directCount > 0
          ? directSales / directCount
          : null,
      directSalesCount: ok(LedgerMetric.averageCheck) ? directCount : null,
      patients: ok(LedgerMetric.patients) ? patientKeys.length : null,
      anonymousChecks: ok(LedgerMetric.received) ? anonymous : null,
      paidServicesCount: ok(LedgerMetric.paidServices) ? paidQty : null,
      paidServicesAmount: ok(LedgerMetric.paidServices) ? paidAmount : null,
      unpaidServicesCount: receivables == null
          ? null
          : receivables.invoiceLines + receivables.visitsCount,
      unpaidServicesAmount: receivables?.total,
      overrideCount: overrides,
    );

    // ── Предупреждения ───────────────────────────────────────────────────
    for (final s in kLedgerSectionLabels.keys) {
      final name = kLedgerSectionLabels[s]!;
      if (s == kSecPostClose) {
        // Своими словами: ни один показатель периода от этого раздела не
        // зависит — только «поправки после закрытия» у закрытых смен.
        if (c.isFailed(s) || c.isPartial(s)) {
          warnings.add(
            'Поправки закрытых смен, внесённые после конца периода, '
            '${c.isFailed(s) ? 'не загрузились' : 'прочитаны не все'} — у '
            'смен периода они показаны как неизвестные, а не как 0.',
          );
        }
        continue;
      }
      if (c.isFailed(s)) {
        warnings.add(
          '«$name» не загрузились — показатели, которые от них зависят, не '
          'посчитаны. Это НЕ ноль.',
        );
        continue;
      }
      if (c.isTruncated(s)) {
        warnings.add(
          '«$name»: прочитаны не все документы периода (потолок выборки) — '
          'суммы не меньше показанных. Сузьте период.',
        );
      }
      final bad = c.unreadableIn(s);
      if (bad > 0) {
        warnings.add(
          '«$name»: не удалось прочитать документов: $bad — они не вошли в '
          'суммы.',
        );
      }
    }
    if (undated > 0) {
      warnings.add(
        'Возвратов без даты возврата: $undated — они не отнесены ни к одному '
        'дню и не вошли в итоги.',
      );
    }
    final unknownMethod = flow.income.other + flow.refunds.other;
    if (unknownMethod != 0) {
      warnings.add(
        'Сумма $unknownMethod проведена без распознанного способа оплаты — '
        'в разбивке «по способам» она отдельной строкой.',
      );
    }
    final mismatched = payments
        .where((p) => !sameMoney(p.amounts.total, p.total))
        .length;
    if (mismatched > 0) {
      warnings.add(
        'Платежей, у которых разбивка по способам не сходится с суммой: '
        '$mismatched.',
      );
    }
    if (unknownAdj > 0) {
      warnings.add(
        'Корректировок неизвестного типа: $unknownAdj — в расчёт не взяты.',
      );
    }

    // ── Смены ────────────────────────────────────────────────────────────
    final today = DateRange.iso(input.today ?? DateTime.now());
    final shiftLines = <ShiftLine>[];
    // Поправки закрытой смены — и внесённые в периоде, и дочитанные по
    // `target_shift_id` после него (без повторов): одна и та же поправка
    // приходит обеими выборками, если внесена в последний день периода.
    final postAll = _dedupe(<CashAdjustment>[
      ...input.adjustments,
      ...?input.postCloseAdjustments,
    ], (a) => a.id);
    // Поправки после конца периода известны, если период доходит до
    // сегодня (внести поправку «завтрашним» днём правила не дают) или они
    // дочитаны целиком.
    final postLoaded =
        range.toIso.compareTo(today) >= 0 ||
        (input.postCloseAdjustments != null &&
            !c.isFailed(kSecPostClose) &&
            !c.isPartial(kSecPostClose));
    var postUnknown = 0;
    // Пересчёт остатка смены — только по ПОЛНЫМ данным (см.
    // [ShiftLine.recomputeKnown]): упавший или усечённый раздел даёт
    // правдоподобный и неверный остаток, а сравнение со снимком — ложную
    // недостачу. Тогда пересчёта нет вовсе, а не «по тому, что нашлось».
    final recomputeKnown = !kShiftRecomputeSections.any(
      (s) => c.isFailed(s) || c.isPartial(s),
    );
    if (!c.isFailed(kSecShifts)) {
      for (final s in shiftsById.values) {
        final start = s.openedAt != null ? DateRange.iso(s.openedAt!) : s.day;
        final end = s.closedAt != null
            ? DateRange.iso(s.closedAt!)
            : (s.isOpen ? today : '');
        final partial =
            start.isEmpty ||
            end.isEmpty ||
            start.compareTo(range.fromIso) < 0 ||
            end.compareTo(range.toIso) > 0;
        final post = postCloseCorrections(s.id, postAll);
        final postCash = postCloseCorrections(s.id, postAll, method: kPayCash);
        final postKnown = postLoaded || !s.isClosed;
        if (!postKnown) postUnknown++;
        shiftLines.add(
          ShiftLine(
            key: s.id,
            label: _shiftLabel(s),
            shift: s,
            recomputed: !recomputeKnown
                ? null
                : ShiftReport.compute(
                    shift: s,
                    payments: payments,
                    refundedPayments: input.refundedPayments
                        .where((p) => inRange(p.refundDay ?? ''))
                        .toList(),
                    refunds: input.refunds
                        .where((r) => inRange(r.refundDay))
                        .toList(),
                    expenses: expenses,
                    withdrawals: withdrawals,
                    adjustments: adjustments,
                    invoices: invoices,
                    counted: s.countedAmount,
                  ),
            partial: partial,
            recomputeKnown: recomputeKnown,
            postCloseIn: post.inAmount,
            postCloseOut: post.outAmount,
            postCloseCount: post.count,
            postCloseCashNet: postCash.inAmount - postCash.outAmount,
            postCloseCashCount: postCash.count,
            postCloseKnown: postKnown,
          ),
        );
      }
      shiftLines.sort((a, b) => b.shift!.day.compareTo(a.shift!.day));
    }
    if (postUnknown > 0 &&
        input.postCloseAdjustments == null &&
        !c.isFailed(kSecPostClose)) {
      warnings.add(
        'Поправки закрытых смен, внесённые после конца периода, не '
        'загружались: у закрытых смен ($postUnknown) показаны только '
        'поправки, внесённые в периоде.',
      );
    }

    return FinanceLedger._(
      range: range,
      totals: totals,
      completeness: c,
      warnings: warnings,
      operations: ops,
      shiftBase: shiftLines,
      input: input,
      shiftsById: shiftsById,
      patientsByDay: patientsByDay,
    );
  }

  // ── Отнесение операции к строкам разреза ───────────────────────────────

  List<_Portion> _portions(LedgerOperation op, LedgerGroup group) {
    switch (group) {
      case LedgerGroup.day:
      case LedgerGroup.week:
      case LedgerGroup.month:
      case LedgerGroup.year:
        final key = _timeKey(op.day, group);
        return <_Portion>[_Portion(key, _timeLabel(key, group, range), op)];
      case LedgerGroup.method:
        return <_Portion>[
          for (final e in op.amounts.toBreakdown().entries)
            _Portion(
              e.key,
              _methodLabel(e.key),
              op.amounts.toBreakdown().length == 1
                  ? op
                  : op.slice(
                      amount: e.value,
                      amounts: MethodAmounts.single(e.key, e.value),
                    ),
            ),
        ];
      case LedgerGroup.service:
      case LedgerGroup.performer:
        return _itemPortions(op, byPerformer: group == LedgerGroup.performer);
      case LedgerGroup.cashier:
        final uid = op.by ?? '';
        return <_Portion>[
          _Portion(
            uid,
            uid.isEmpty ? 'Автор не указан' : (_input.staffNames[uid] ?? uid),
            op,
          ),
        ];
      case LedgerGroup.clinic:
        final id = op.clinicId ?? '';
        return <_Portion>[
          _Portion(
            id,
            id.isEmpty ? 'Клиника не указана' : (_input.clinicNames[id] ?? id),
            op,
          ),
        ];
      case LedgerGroup.expenseCategory:
        if (op.type != LedgerOpType.expense) return const <_Portion>[];
        final key = expenseCategoryKey(op.category ?? '');
        return <_Portion>[
          _Portion(
            key,
            key == kNoCategoryKey ? kNoCategoryLabel : op.category!.trim(),
            op,
          ),
        ];
      case LedgerGroup.shift:
        final id = op.shiftId ?? '';
        final s = _shiftsById[id];
        String outside() {
          for (final o in _input.outsideShifts) {
            if (o.id == id) return '${_shiftLabel(o)} · вне периода';
          }
          return 'Смена (не загружена)';
        }

        return <_Portion>[
          _Portion(
            id,
            id.isEmpty ? 'Вне смены' : (s == null ? outside() : _shiftLabel(s)),
            op,
          ),
        ];
    }
  }

  /// Доли операции по услугам или исполнителям.
  ///
  /// Сумма долей всегда равна сумме операции: остаток (сумма чека не равна
  /// сумме строк — правила их не связывают) уходит в «не разложено», иначе
  /// разрез «по услугам» не сходился бы с «начислено».
  List<_Portion> _itemPortions(
    LedgerOperation op, {
    required bool byPerformer,
  }) {
    final accrual =
        op.type == LedgerOpType.sale || op.type == LedgerOpType.invoice;
    if (!accrual && op.type != LedgerOpType.refund) return const <_Portion>[];
    if (op.type == LedgerOpType.refund && op.items.isEmpty) {
      return <_Portion>[
        _Portion(kUnallocatedRefundKey, 'Возвраты без разбивки', op),
      ];
    }
    final unlinkedLabel = byPerformer
        ? 'Без исполнителя'
        : 'Не разложено по прайсу';
    final sums = <String, ({String label, num amount, int qty})>{};
    num allocated = 0;
    for (final it in op.items) {
      final id = byPerformer ? it.performerId : it.serviceId;
      final key = (id == null || id.isEmpty) ? kUnlinkedKey : id;
      final label = key == kUnlinkedKey
          ? unlinkedLabel
          : (byPerformer ? (it.performerName ?? id!) : it.service);
      final cur = sums[key];
      sums[key] = (
        label: cur?.label ?? label,
        amount: (cur?.amount ?? 0) + it.subtotal,
        // «Оказано» — units: часть разделённой строки посещения (K2) не
        // считает услугу второй раз (см. PaymentItem.partUnits).
        qty: (cur?.qty ?? 0) + it.units,
      );
      allocated += it.subtotal;
    }
    final rest = op.amount - allocated;
    if (!sameMoney(rest, 0)) {
      final cur = sums[kUnlinkedKey];
      sums[kUnlinkedKey] = (
        label: unlinkedLabel,
        amount: (cur?.amount ?? 0) + rest,
        qty: cur?.qty ?? 0,
      );
    }
    return <_Portion>[
      for (final e in sums.entries)
        _Portion(
          e.key,
          e.value.label,
          op.slice(amount: e.value.amount, qty: e.value.qty),
        ),
    ];
  }

  List<LedgerBucket> _buildBuckets(LedgerGroup group) {
    final c = completeness;
    final time = kTimeGroups.contains(group);
    final byMethod =
        time ||
        group == LedgerGroup.method ||
        group == LedgerGroup.cashier ||
        group == LedgerGroup.clinic ||
        group == LedgerGroup.shift;
    final wantAccrued =
        (time ||
            group == LedgerGroup.service ||
            group == LedgerGroup.performer ||
            group == LedgerGroup.clinic) &&
        !c.isFailed(kSecPayments) &&
        !c.isFailed(kSecInvoices);
    final wantReceived = byMethod && !c.isFailed(kSecPayments);
    final wantRefunds =
        group != LedgerGroup.expenseCategory && !c.isFailed(kSecRefunds);
    final wantExpenses =
        (time ||
            group == LedgerGroup.method ||
            group == LedgerGroup.cashier ||
            group == LedgerGroup.clinic ||
            group == LedgerGroup.expenseCategory ||
            group == LedgerGroup.shift) &&
        !c.isFailed(kSecExpenses);

    // Пациенты разреза по времени: объединение дней, попавших в строку, —
    // а не сумма по дням: пациент, пришедший дважды за неделю, один.
    final patients = <String, Set<String>>{};
    if (time) {
      for (final e in _patientsByDay.entries) {
        (patients[_timeKey(e.key, group)] ??= <String>{}).addAll(e.value);
      }
    }
    final acc = <String, _Acc>{};
    final spans = time
        ? _timeSpans(group)
        : const <String, ({String start, int days})>{};
    if (time) {
      for (final key in spans.keys) {
        acc[key] = _Acc(_timeLabel(key, group, range));
      }
    }
    // От старых операций к новым: подпись строки — как её написали ВПЕРВЫЕ
    // («Хозтовары», а не позднее «хозтовары»), как и в кассе
    // ([expensesByCategoryOf]).
    for (final op in operations.reversed) {
      for (final p in _portions(op, group)) {
        final a = acc.putIfAbsent(p.key, () => _Acc(p.label));
        a.ops++;
        final o = p.op;
        if (!o.counts) continue;
        switch (o.type) {
          case LedgerOpType.sale:
            a.accrued += o.effectiveAmount;
            a.received += o.effectiveAmount;
            a.receivedBy = a.receivedBy + o.effectiveAmounts;
            a.payments++;
            a.qty += o.sliceQty ?? 0;
          case LedgerOpType.debtPayment:
            a.received += o.effectiveAmount;
            a.receivedBy = a.receivedBy + o.effectiveAmounts;
            a.payments++;
          case LedgerOpType.invoice:
            a.accrued += o.effectiveAmount;
            a.qty += o.sliceQty ?? 0;
          case LedgerOpType.refund:
            a.refunds += o.effectiveAmount;
            a.refundsBy = a.refundsBy + o.effectiveAmounts;
          case LedgerOpType.expense:
            a.expenses += o.effectiveAmount;
          case LedgerOpType.withdrawal:
          case LedgerOpType.deposit:
          case LedgerOpType.correctionIn:
          case LedgerOpType.correctionOut:
            break;
        }
      }
    }
    final out = <LedgerBucket>[
      for (final e in acc.entries)
        LedgerBucket(
          group: group,
          key: e.key,
          label: e.value.label,
          accrued: wantAccrued ? e.value.accrued : null,
          received: wantReceived ? e.value.received : null,
          receivedByMethod: wantReceived ? e.value.receivedBy : null,
          refunds: wantRefunds ? e.value.refunds : null,
          refundsByMethod: wantRefunds && byMethod ? e.value.refundsBy : null,
          expenses: wantExpenses ? e.value.expenses : null,
          payments: e.value.payments,
          qty: e.value.qty,
          operations: e.value.ops,
          patients: time && !c.isFailed(kSecPayments) && !c.isFailed(kSecVisits)
              ? (patients[e.key]?.length ?? 0)
              : null,
          days: time ? (spans[e.key]?.days ?? 0) : null,
          fullUnit: !time || _isFullUnit(e.key, group, spans[e.key]?.days),
          startIso: time ? spans[e.key]?.start : null,
        ),
    ];
    if (time) {
      out.sort((a, b) => a.key.compareTo(b.key));
    } else {
      num weight(LedgerBucket b) =>
          b.received ?? b.accrued ?? b.expenses ?? b.refunds ?? 0;
      out.sort((a, b) => weight(b).compareTo(weight(a)));
    }
    return out;
  }

  /// Все строки разреза по времени в периоде — до «сегодня» включительно:
  /// ключ → первый день строки в периоде и число её прошедших дней.
  Map<String, ({String start, int days})> _timeSpans(LedgerGroup group) {
    final today = _input.today ?? DateTime.now();
    final last = range.toIso.compareTo(DateRange.iso(today)) > 0
        ? DateTime(today.year, today.month, today.day)
        : DateTime(range.to.year, range.to.month, range.to.day);
    final out = <String, ({String start, int days})>{};
    var d = DateTime(range.from.year, range.from.month, range.from.day);
    while (!d.isAfter(last)) {
      final iso = DateRange.iso(d);
      final key = _timeKey(iso, group);
      final cur = out[key];
      out[key] = (start: cur?.start ?? iso, days: (cur?.days ?? 0) + 1);
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return out;
  }

  String _emptyLabel(LedgerGroup group, String key) {
    if (kTimeGroups.contains(group)) return _timeLabel(key, group, range);
    if (group == LedgerGroup.method) return _methodLabel(key);
    return key.isEmpty ? '—' : key;
  }
}

class _Portion {
  const _Portion(this.key, this.label, this.op);
  final String key;
  final String label;
  final LedgerOperation op;
}

class _Acc {
  _Acc(this.label);
  final String label;
  num accrued = 0, received = 0, refunds = 0, expenses = 0;
  MethodAmounts receivedBy = MethodAmounts.zero;
  MethodAmounts refundsBy = MethodAmounts.zero;
  int payments = 0, qty = 0, ops = 0;
}

List<T> _dedupe<T>(List<T> items, String Function(T) id) {
  final seen = <String>{};
  return <T>[
    for (final i in items)
      if (id(i).isEmpty || seen.add(id(i))) i,
  ];
}

/// Ключ пациента: id карты, иначе № карты. Без того и другого — аноним
/// («Без карты»), и в число пациентов он не входит: два анонимных чека могут
/// быть одним человеком или двумя.
String? _patientKey(String? patientId, String? mrn) {
  if (patientId != null && patientId.isNotEmpty) return patientId;
  if (mrn != null && mrn.trim().isNotEmpty) return 'mrn:${mrn.trim()}';
  return null;
}

/// Ключ разреза по времени для ISO-дня.
String _timeKey(String dayIso, LedgerGroup group) {
  if (dayIso.length < 10) return dayIso;
  switch (group) {
    case LedgerGroup.week:
      final d = DateTime.parse(dayIso);
      return DateRange.iso(weekStart(d));
    case LedgerGroup.month:
      return dayIso.substring(0, 7);
    case LedgerGroup.year:
      return dayIso.substring(0, 4);
    default:
      return dayIso;
  }
}

/// Строка — целая календарная единица: неделя в 7 дней, месяц целиком, год
/// целиком, день. [days] — прошедших дней строки в периоде.
bool _isFullUnit(String key, LedgerGroup group, int? days) {
  if (days == null) return false;
  switch (group) {
    case LedgerGroup.day:
      return days >= 1;
    case LedgerGroup.week:
      return days >= 7;
    case LedgerGroup.month:
      if (key.length < 7) return false;
      final y = int.tryParse(key.substring(0, 4));
      final m = int.tryParse(key.substring(5, 7));
      if (y == null || m == null) return false;
      return days >= DateTime(y, m + 1, 0).day;
    case LedgerGroup.year:
      final y = int.tryParse(key);
      if (y == null) return false;
      return days >= DateTime(y + 1, 1, 1).difference(DateTime(y, 1, 1)).inDays;
    default:
      return true;
  }
}

/// Подпись строки разреза по времени. Неделя подписывается ПЕРЕСЕЧЕНИЕМ с
/// периодом [clip]: max(пн, начало) – min(вс, конец). Раньше в отчёте за
/// декабрь первая неделя называлась «30.11 – 06.12», хотя данные в ней — с 1
/// декабря, а в ноябре была неделя «26.10 – 01.11» из одного дня.
String _timeLabel(String key, LedgerGroup group, [DateRange? clip]) {
  switch (group) {
    case LedgerGroup.day:
      if (key.length < 10) return key;
      return DateRange.dmy(DateTime.parse(key));
    case LedgerGroup.week:
      if (key.length < 10) return key;
      var mon = DateTime.parse(key);
      var sun = DateTime(mon.year, mon.month, mon.day + 6);
      if (clip != null) {
        final c = clip.normalized();
        final from = DateTime(c.from.year, c.from.month, c.from.day);
        final to = DateTime(c.to.year, c.to.month, c.to.day);
        if (mon.isBefore(from)) mon = from;
        if (sun.isAfter(to)) sun = to;
      }
      String dm(DateTime d) =>
          '${d.day.toString().padLeft(2, '0')}.'
          '${d.month.toString().padLeft(2, '0')}';
      if (!sun.isAfter(mon)) return dm(mon);
      return '${dm(mon)} – ${dm(sun)}';
    case LedgerGroup.month:
      if (key.length < 7) return key;
      final m = int.tryParse(key.substring(5, 7));
      if (m == null || m < 1 || m > 12) return key;
      return '${kRuMonths[m - 1]} ${key.substring(0, 4)}';
    default:
      return key;
  }
}

String _methodLabel(String key) => key == kPayUnknownMethod
    ? kPayUnknownLabel
    : (kPayMethodLabels[key] ?? key);

String _shiftLabel(CashShift s) {
  final opened = s.openedAt;
  final when = opened != null
      ? '${DateRange.dmy(opened)} '
            '${opened.hour.toString().padLeft(2, '0')}:'
            '${opened.minute.toString().padLeft(2, '0')}'
      : (s.day.length >= 10 ? DateRange.dmy(DateTime.parse(s.day)) : s.day);
  return 'Смена $when · ${s.statusLabel.toLowerCase()}';
}
