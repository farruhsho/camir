/// Деньги директорского дашборда — ТОЛЬКО из единого расчёта.
///
/// ЗАЧЕМ. Раньше дашборд читал платежи, возвраты, смену, изъятия и расходы
/// сам и складывал их своей формулой. Она уже дважды расходилась с кассой:
/// возврат вычитался дважды («Чистая выручка −1 000» при нуле по факту),
/// расходы дня не вычитались из «В кассе», а «Приход» считал только
/// неотменённые платежи, когда касса — все. С частичными возвратами,
/// внесениями и корректировками своя формула разошлась бы снова.
///
/// Теперь дашборд берёт документы тем же загрузчиком, что «Финансы»
/// (`FinanceRepository.load`), и считает их тем же
/// [FinanceLedger.compute], который через `ShiftReport` использует и касса.
/// Своих сумм здесь нет — только выбор, какой показатель ledger показать
/// на карточке. Тест «дашборд = ledger = касса» сверяет это на одной
/// выборке документов (test/dashboard_money_test.dart).
library;

import '../../../core/utils/date_range.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../payments/domain/payment.dart' show MethodAmounts;

/// Сколько дней показывает график поступлений (включая сегодня).
const int kDashboardWindowDays = 7;

/// Окно дашборда: последние [kDashboardWindowDays] дней до [now] включительно.
DateRange dashboardWindow(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  return DateRange(
    DateTime(today.year, today.month, today.day - (kDashboardWindowDays - 1)),
    today,
  );
}

/// Денежные показатели дашборда: неделя (график, остаток кассы) и сегодня
/// (карточки). Обе — [FinanceLedger] над ОДНИМ набором документов.
class DashboardMoney {
  const DashboardMoney._({
    required this.week,
    required this.today,
    required this.cashState,
    required this.notes,
  });

  /// Расчёт за окно [dashboardWindow] — график по дням и остаток кассы.
  final FinanceLedger week;

  /// Расчёт за сегодня — карточки «сегодня».
  final FinanceLedger today;

  /// Что известно о кассе сейчас (по замку кассы — тем же правилом, что
  /// касса). Три состояния, а не «открыта / нет»: раньше сбой чтения кассы
  /// или документов смены давал «смена не открыта», и на месте остатка
  /// стояло движение наличных за день — незнание выдавалось за факт.
  final CashState cashState;

  /// Смена открыта (известно точно). Без неё «В кассе» не существует:
  /// показывается движение наличных за день, как и на экране кассы без
  /// смены, — но только если касса ИЗВЕСТНО закрыта ([cashState]).
  bool get hasOpenShift => cashState == CashState.open;

  /// Пояснения загрузчика (неполнота, «нет связи») — словами.
  final List<String> notes;

  LedgerTotals get _t => today.totals;

  /// Поступило сегодня — все платежи дня, включая оплату долгов и позже
  /// возвращённые (возвраты — отдельной строкой). Как «Поступило» в
  /// «Финансах» и «Приход» в кассе (`CashSummary.grossIncome`).
  num? get receivedToday => _t.receivedTotal;

  /// Поступило сегодня по способам.
  MethodAmounts? get receivedByMethodToday => _t.received;

  /// Возвраты, оформленные сегодня (по дню возврата, частичные — тоже).
  num? get refundsToday => _t.refundsTotal;

  /// Чистые поступления сегодня: поступило − возвраты.
  num? get netToday => _t.netReceipts;

  /// Число платежей сегодня.
  int? get paymentsCountToday => _t.paymentsCount;

  /// Средний чек сегодня — прямые продажи / их число; `null`, если продаж
  /// не было (средний чек «0» был бы неправдой) или платежи не загрузились.
  num? get averageCheckToday => _t.averageCheck;

  /// Остаток наличных открытой смены — та же формула, что «В кассе» у
  /// кассира. Берётся из недельного расчёта: смена могла открыться вчера, а
  /// остаток — величина «на сейчас», не «за сегодня».
  num? get cashOnHand => week.totals.cashOnHand;

  /// Движение наличных за сегодня (остаток на начало не учитывается) — то,
  /// что касса показывает без открытой смены.
  num? get cashMovementToday => _t.cashMovement;

  /// Поступления по дням окна — для графика.
  List<LedgerBucket> get days => week.buckets(LedgerGroup.day);

  /// Не посчитан ли показатель «сегодня» (раздел не загрузился).
  bool failedToday(LedgerMetric m) => today.isFailed(m);

  /// Посчитан по неполным данным («не меньше»).
  bool partialToday(LedgerMetric m) => today.isPartial(m);

  /// Все предупреждения о неполноте — без повторов (недельный и дневной
  /// расчёты говорят об одних и тех же разделах).
  List<String> get warnings =>
      <String>{...notes, ...week.warnings, ...today.warnings}.toList();
}

/// Собирает деньги дашборда из входа [input] (окно [dashboardWindow]).
///
/// Расчёт «сегодня» — тот же [FinanceLedger.compute] над теми же
/// документами, только с периодом в один день: ledger сам отбрасывает
/// документы вне периода. Открытая смена в дневной расчёт не передаётся —
/// её остаток берётся из недельного ([DashboardMoney.cashOnHand]); иначе
/// смена, открытая вчера, дала бы в дневном расчёте лишнее «остаток не
/// посчитан».
DashboardMoney dashboardMoneyOf(
  LedgerInput input, {
  required DateTime now,
  List<String> notes = const <String>[],
}) {
  final week = FinanceLedger.compute(input);
  final day = FinanceLedger.compute(
    LedgerInput(
      range: DateRange.day(DateTime(now.year, now.month, now.day)),
      payments: input.payments,
      refundedPayments: input.refundedPayments,
      refunds: input.refunds,
      invoices: input.invoices,
      expenses: input.expenses,
      withdrawals: input.withdrawals,
      adjustments: input.adjustments,
      visits: input.visits,
      paymentLookup: input.paymentLookup,
      staffNames: input.staffNames,
      clinicNames: input.clinicNames,
      completeness: input.completeness,
      paymentsModuleOn: input.paymentsModuleOn,
      today: input.today ?? now,
    ),
  );
  return DashboardMoney._(
    week: week,
    today: day,
    cashState: input.cashState,
    notes: notes,
  );
}
