import '../../payments/domain/cash_expense.dart';
import '../../payments/domain/cash_shift.dart';
import '../../payments/domain/cash_withdrawal.dart';
import '../../payments/domain/fiscal.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import 'cash_adjustment.dart';
import 'payment_refund.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Отнесение операции к смене — ОДНО правило
// ─────────────────────────────────────────────────────────────────────────────

/// Относится ли операция к смене [shift].
///
/// ОДНО правило для экрана кассы (`CashSummary.of`), закрытия смены прошлого
/// дня (`CashSummary.forShift`), снимка отчёта ([ShiftReport.compute]),
/// истории и «Финансов».
///
/// Раньше правил было два, и одна и та же смена получала разный ожидаемый
/// остаток в зависимости от того, каким путём её закрыли (аудит, расхождения
/// G и H):
///  * `of` относил запись без `shift_id` к ТЕКУЩЕЙ открытой смене, а возврат
///    без `refund_shift_id` — тоже к текущей;
///  * `forShift` такие записи исключал, а возврат относил к смене ПЛАТЕЖА.
/// Возврат, оформленный после полуночи из ящика ещё открытой вчерашней смены,
/// при закрытии «как смены прошлого дня» выпадал из расчёта — и кассиру
/// писали недостачу на его сумму.
///
/// Теперь:
///  1. Есть ссылка на смену ([shiftId]) — решает только она.
///  2. Ссылки нет (запись старше поля или проведена без смены) — запись
///     относится к смене, открытой в МОМЕНТ операции [at] (серверное время):
///     `opened_at ≤ at < closed_at`. Это физический смысл: деньги легли в
///     ящик или ушли из того ящика, который в тот момент был открыт.
///  3. Момент операции неизвестен ([at] == null) — так выглядит запись, ещё
///     не подтверждённая сервером, то есть сделанная «сейчас»: она относится
///     к смене, только если та открыта.
///  4. Неизвестен момент открытия или закрытия смены — запись без ссылки к
///     ней НЕ относится: окно смены не известно, и гадать нельзя. Такие
///     записи показываются отдельно как «вне смены» (`CashSummary.unassigned*`,
///     разрез «по сменам» в «Финансах»), а не исчезают молча.
bool belongsToShift(
  CashShift shift, {
  required String? shiftId,
  required DateTime? at,
}) {
  if (shiftId != null) return shiftId == shift.id;
  final from = shift.openedAt;
  if (from == null) return false;
  if (at == null) return shift.isOpen;
  if (at.isBefore(from)) return false;
  final to = shift.closedAt;
  if (to == null) return shift.isOpen;
  return at.isBefore(to);
}

// ─────────────────────────────────────────────────────────────────────────────
// Итоги снимка
// ─────────────────────────────────────────────────────────────────────────────

/// Итог по способам с числом документов: `{cash, card, transfer, total,
/// count}` снимка смены.
class MethodTotals {
  const MethodTotals({this.amounts = MethodAmounts.zero, this.count = 0});

  static const MethodTotals empty = MethodTotals();

  final MethodAmounts amounts;
  final int count;

  num get cash => amounts.cash;
  num get card => amounts.card;
  num get transfer => amounts.transfer;

  /// Сумма под нераспознанным способом — входит в [total], но не в
  /// [cash]/[card]/[transfer].
  num get other => amounts.other;

  num get total => amounts.total;

  MethodTotals add(MethodAmounts a) =>
      MethodTotals(amounts: amounts + a, count: count + 1);

  Map<String, dynamic> toMap() => <String, dynamic>{
    'cash': cash,
    'card': card,
    'transfer': transfer,
    'total': total,
    'count': count,
  };

  /// Из снимка. `total` хранится явно: если он больше суммы трёх способов,
  /// разница — нераспознанный способ, и она не теряется при чтении.
  static MethodTotals fromMap(Map<String, dynamic> m) {
    final cash = _num(m['cash']);
    final card = _num(m['card']);
    final transfer = _num(m['transfer']);
    final total = m.containsKey('total')
        ? _num(m['total'])
        : cash + card + transfer;
    final other = total - (cash + card + transfer);
    return MethodTotals(
      amounts: MethodAmounts(
        cash: cash,
        card: card,
        transfer: transfer,
        other: sameMoney(other, 0) ? 0 : other,
      ),
      count: _int(m['count']),
    );
  }
}

/// Сумма с числом документов: `{total, count}` (изъятия, внесения).
class CountTotal {
  const CountTotal({this.total = 0, this.count = 0});

  static const CountTotal empty = CountTotal();

  final num total;
  final int count;

  CountTotal add(num amount) =>
      CountTotal(total: total + amount, count: count + 1);

  Map<String, dynamic> toMap() => <String, dynamic>{
    'total': total,
    'count': count,
  };

  static CountTotal fromMap(Map<String, dynamic> m) =>
      CountTotal(total: _num(m['total']), count: _int(m['count']));
}

/// ЕДИНАЯ формула ожидаемого остатка наличных (PLAN.md §2.3):
///
/// остаток на начало + наличный приход − наличные возвраты − изъятия
/// − наличные расходы + внесения + корректировки(+) − корректировки(−).
///
/// Ею считают экран кассы, закрытие смены, история, дашборд и «Финансы».
/// Раньше «В кассе» считали в нескольких местах, и дашборд вовсе не вычитал
/// расходы — KPI был завышен ровно на их сумму.
num expectedCashOf({
  required num opening,
  required num cashIncome,
  required num cashRefunds,
  required num withdrawals,
  required num cashExpenses,
  num deposits = 0,
  num adjustmentsIn = 0,
  num adjustmentsOut = 0,
}) =>
    opening +
    cashIncome -
    cashRefunds -
    withdrawals -
    cashExpenses +
    deposits +
    adjustmentsIn -
    adjustmentsOut;

/// Снимок отчёта смены (`cash_shifts.report`, PLAN.md §2.3).
///
/// Сохраняется при закрытии смены одной записью с ней. Раньше в смене
/// оставались три числа (ожидалось/пересчитано/разница), а состав —
/// приход, возвраты, расходы по способам — терялся: закрытую смену нельзя
/// было перепечатать, а пересчёт по текущим данным расходился с тем, что
/// видел кассир, после любой поздней правки. Печать и Excel закрытой смены
/// строятся из снимка, без пересчёта.
class ShiftReport {
  const ShiftReport({
    this.v = kVersion,
    required this.opening,
    this.income = MethodTotals.empty,
    this.refunds = MethodTotals.empty,
    this.expenses = MethodTotals.empty,
    this.withdrawals = CountTotal.empty,
    this.deposits = CountTotal.empty,
    this.adjustmentsIn = 0,
    this.adjustmentsOut = 0,
    this.adjustmentsCount = 0,
    required this.expectedCash,
    this.counted,
    this.difference,
    this.fiscalGapIds = const <String>[],
    this.debtIssued = 0,
    this.debtCollected = 0,
  });

  /// Версия схемы снимка. Меняется, когда меняется состав полей, — чтобы
  /// старый снимок читался по своим правилам, а не по новым.
  static const int kVersion = 1;

  final int v;

  /// Остаток на начало.
  final num opening;

  /// Приход (платежи смены, включая оплату долгов), по способам.
  final MethodTotals income;

  /// Возвраты, оформленные в смене, по способам.
  final MethodTotals refunds;

  /// Расходы (непогашенные), по способам.
  final MethodTotals expenses;

  /// Изъятия (непогашенные) — всегда наличные.
  final CountTotal withdrawals;

  /// Внесения наличных в ящик.
  final CountTotal deposits;

  /// Наличные корректировки смены: в ящик и из ящика.
  final num adjustmentsIn;
  final num adjustmentsOut;
  final int adjustmentsCount;

  /// Ожидаемый остаток наличных — [expectedCashOf].
  final num expectedCash;

  /// Пересчитано кассиром при закрытии. `null` — смена не закрыта.
  final num? counted;

  /// Пересчитано − ожидалось. `null`, пока нет [counted].
  final num? difference;

  /// Платежи смены, которым нужен фискальный чек, а номера нет.
  ///
  /// Закрытие смены больше не требует объяснения пропусков: они уходят сюда
  /// и в реестр ККМ, где их и закрывают. Смена не должна зависеть от ККМ.
  ///
  /// `null` — ККМ НЕ ПРИМЕНЯЕТСЯ: у клиники нет модуля «ККМ» (кассового
  /// аппарата), и «чеков без номера» не бывает вовсе. Это не «0 чеков»:
  /// ноль писал бы на экране и в печати «ККМ: чеков без номера — нет» той
  /// клинике, у которой аппарата нет, — раньше именно так программа
  /// напоминала ей о ККМ при каждом закрытии смены. У снимка — нет ключа
  /// `fiscal` (смену закрыли без модуля).
  final List<String>? fiscalGapIds;

  /// Число платежей без номера чека ККМ; `null` — ККМ не применяется (см.
  /// [fiscalGapIds]).
  int? get fiscalGapCount => fiscalGapIds?.length;

  /// Применяется ли к отчёту ККМ (есть ли у клиники кассовый аппарат).
  bool get kkmApplies => fiscalGapIds != null;

  /// Выдано в долг за смену (счета, выставленные в смене, без аннулированных).
  final num debtIssued;

  /// Получено в погашение долгов (платежи смены со ссылкой на счёт).
  final num debtCollected;

  /// Сколько денег прошло мимо ящика (карта + перевод) — для печати.
  num get nonCashIncome => income.card + income.transfer;

  /// Снимок с пересчитанной суммой: разница считается тут же, той же
  /// арифметикой, которую проверяют правила (`difference == counted −
  /// expected_cash`).
  ShiftReport withCounted(num counted) => ShiftReport(
    v: v,
    opening: opening,
    income: income,
    refunds: refunds,
    expenses: expenses,
    withdrawals: withdrawals,
    deposits: deposits,
    adjustmentsIn: adjustmentsIn,
    adjustmentsOut: adjustmentsOut,
    adjustmentsCount: adjustmentsCount,
    expectedCash: expectedCash,
    counted: counted,
    difference: counted - expectedCash,
    fiscalGapIds: fiscalGapIds,
    debtIssued: debtIssued,
    debtCollected: debtCollected,
  );

  /// Отчёт для клиники с модулем «ККМ» ([kkm] = true) или без него.
  ///
  /// Без модуля сведения о чеках ККМ снимаются (`fiscalGapIds` = `null`):
  /// так показывают СНИМОК, сохранённый, пока ККМ ещё была частью «Кассы»
  /// (у всех смен до появления модуля — «без чека ККМ: N»), клинике, у
  /// которой аппарата нет. С модулем отчёт возвращается как есть — в том
  /// числе снимок без ключа `fiscal` остаётся «не применялось»: при
  /// закрытии модуля не было, и число чеков задним числом не появится.
  ShiftReport forKkm(bool kkm) => (kkm || fiscalGapIds == null)
      ? this
      : ShiftReport(
          v: v,
          opening: opening,
          income: income,
          refunds: refunds,
          expenses: expenses,
          withdrawals: withdrawals,
          deposits: deposits,
          adjustmentsIn: adjustmentsIn,
          adjustmentsOut: adjustmentsOut,
          adjustmentsCount: adjustmentsCount,
          expectedCash: expectedCash,
          counted: counted,
          difference: difference,
          fiscalGapIds: null,
          debtIssued: debtIssued,
          debtCollected: debtCollected,
        );

  /// Отчёт смены [shift] из документов.
  ///
  /// Документы можно передавать «с запасом» (за день, за период): сюда
  /// попадут только относящиеся к смене по [belongsToShift]. Погашенные
  /// расходы и изъятия, поправки закрытой смены и нераспознанные
  /// корректировки в расчёт не входят.
  ///
  /// [refundedPayments] — платежи, возвращённые по старой схеме; [refunds] —
  /// документы `payment_refunds`. Двойного учёта нет: см. [refundEventsOf].
  ///
  /// [kkm] — у клиники есть модуль «ККМ» (`kkmEnabledProvider`). Без него
  /// чеки без номера ККМ не считаются вовсе ([fiscalGapIds] = `null`).
  static ShiftReport compute({
    required CashShift shift,
    Iterable<Payment> payments = const <Payment>[],
    Iterable<Payment> refundedPayments = const <Payment>[],
    Iterable<PaymentRefund> refunds = const <PaymentRefund>[],
    Iterable<CashExpense> expenses = const <CashExpense>[],
    Iterable<CashWithdrawal> withdrawals = const <CashWithdrawal>[],
    Iterable<CashAdjustment> adjustments = const <CashAdjustment>[],
    Iterable<Invoice> invoices = const <Invoice>[],
    num? counted,
    bool kkm = true,
  }) {
    bool mine(String? id, DateTime? at) =>
        belongsToShift(shift, shiftId: id, at: at);
    return ShiftReport.fromScoped(
      opening: shift.openingAmount,
      payments: payments.where((p) => mine(p.shiftId, p.createdAt)),
      refunds: refundEventsOf(
        refunds: refunds,
        refundedPayments: refundedPayments,
      ).where((r) => mine(r.shiftId, r.at)),
      expenses: expenses.where((e) => mine(e.shiftId, e.createdAt)),
      withdrawals: withdrawals.where((w) => mine(w.shiftId, w.createdAt)),
      adjustments: adjustments.where((a) => mine(a.shiftId, a.createdAt)),
      invoices: invoices.where((i) => mine(i.shiftId, i.createdAt)),
      counted: counted,
      kkm: kkm,
    );
  }

  /// Отчёт из УЖЕ отобранных документов — общий счёт для смены и для
  /// дневного среза без смены (тогда [opening] = 0, и [expectedCash] —
  /// это движение наличных за день, а не остаток).
  ///
  /// [kkm] — как у [compute]: без модуля «ККМ» чеки без номера не считаются.
  static ShiftReport fromScoped({
    required num opening,
    Iterable<Payment> payments = const <Payment>[],
    Iterable<RefundEvent> refunds = const <RefundEvent>[],
    Iterable<CashExpense> expenses = const <CashExpense>[],
    Iterable<CashWithdrawal> withdrawals = const <CashWithdrawal>[],
    Iterable<CashAdjustment> adjustments = const <CashAdjustment>[],
    Iterable<Invoice> invoices = const <Invoice>[],
    num? counted,
    bool kkm = true,
  }) {
    var income = MethodTotals.empty;
    num debtCollected = 0;
    final gaps = kkm ? <String>[] : null;
    for (final p in payments) {
      income = income.add(p.amounts);
      if (p.isDebtPayment) debtCollected += p.total;
      if (gaps != null && paymentNeedsFiscal(p) && !_filled(p.fiscalNumber)) {
        gaps.add(p.id);
      }
    }

    var refundTotals = MethodTotals.empty;
    for (final r in refunds) {
      refundTotals = refundTotals.add(r.amounts);
    }

    var expenseTotals = MethodTotals.empty;
    for (final e in expenses) {
      if (!e.counts) continue;
      expenseTotals = expenseTotals.add(e.amounts);
    }

    var withdrawalTotals = CountTotal.empty;
    for (final w in withdrawals) {
      if (!w.counts) continue;
      withdrawalTotals = withdrawalTotals.add(w.amount);
    }

    var depositTotals = CountTotal.empty;
    num adjIn = 0, adjOut = 0;
    var adjCount = 0;
    for (final a in adjustments) {
      if (!a.affectsDrawer) continue;
      if (a.isDeposit) {
        depositTotals = depositTotals.add(a.amount);
      } else {
        adjCount++;
        if (a.isOut) {
          adjOut += a.amount;
        } else {
          adjIn += a.amount;
        }
      }
    }

    num debtIssued = 0;
    for (final i in invoices) {
      if (i.isCancelled) continue;
      debtIssued += i.total;
    }

    final expected = expectedCashOf(
      opening: opening,
      cashIncome: income.cash,
      cashRefunds: refundTotals.cash,
      withdrawals: withdrawalTotals.total,
      cashExpenses: expenseTotals.cash,
      deposits: depositTotals.total,
      adjustmentsIn: adjIn,
      adjustmentsOut: adjOut,
    );

    return ShiftReport(
      opening: opening,
      income: income,
      refunds: refundTotals,
      expenses: expenseTotals,
      withdrawals: withdrawalTotals,
      deposits: depositTotals,
      adjustmentsIn: adjIn,
      adjustmentsOut: adjOut,
      adjustmentsCount: adjCount,
      expectedCash: expected,
      counted: counted,
      difference: counted == null ? null : counted - expected,
      fiscalGapIds: gaps,
      debtIssued: debtIssued,
      debtCollected: debtCollected,
    );
  }

  /// Поле `report` документа смены.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'v': v,
    'opening': opening,
    'income': income.toMap(),
    'refunds': refunds.toMap(),
    'expenses': expenses.toMap(),
    'withdrawals': withdrawals.toMap(),
    'deposits': deposits.toMap(),
    'adjustments': <String, dynamic>{
      'in': adjustmentsIn,
      'out': adjustmentsOut,
      'count': adjustmentsCount,
    },
    'expected_cash': expectedCash,
    'counted': counted,
    'difference': difference,
    // Без модуля «ККМ» ключа нет вовсе: поле, которое у такой клиники
    // всегда пусто, читалось бы как «0 чеков без номера». Правила снимок
    // без него принимают (reportShapeOk его не требует).
    if (fiscalGapIds != null)
      'fiscal': <String, dynamic>{
        'gap_count': fiscalGapIds!.length,
        'gap_ids': fiscalGapIds,
      },
    'debt_issued': debtIssued,
    'debt_collected': debtCollected,
  };

  /// Снимок из документа. `null` — поля нет, это не карта или нет
  /// ожидаемого остатка: снимка НЕТ, и показывать его нулями нельзя (у смен,
  /// закрытых до появления снимка, история писала «ожидалось 0 · сходится»).
  ///
  /// Нет ключа `fiscal` — смену закрыли без модуля «ККМ»: [fiscalGapIds] =
  /// `null` («не применяется»), а не пустой список.
  static ShiftReport? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final expected = m['expected_cash'];
    if (expected is! num) return null;
    Map<String, dynamic> sub(String key) {
      final v = m[key];
      return v is Map ? v.cast<String, dynamic>() : const <String, dynamic>{};
    }

    final adj = sub('adjustments');
    final rawFiscal = m['fiscal'];
    final fiscal = rawFiscal is Map ? rawFiscal.cast<String, dynamic>() : null;
    final ids = fiscal?['gap_ids'];
    final counted = m['counted'];
    final difference = m['difference'];
    return ShiftReport(
      v: _int(m['v'], fallback: kVersion),
      opening: _num(m['opening']),
      income: MethodTotals.fromMap(sub('income')),
      refunds: MethodTotals.fromMap(sub('refunds')),
      expenses: MethodTotals.fromMap(sub('expenses')),
      withdrawals: CountTotal.fromMap(sub('withdrawals')),
      deposits: CountTotal.fromMap(sub('deposits')),
      adjustmentsIn: _num(adj['in']),
      adjustmentsOut: _num(adj['out']),
      adjustmentsCount: _int(adj['count']),
      expectedCash: expected,
      counted: counted is num ? counted : null,
      difference: difference is num ? difference : null,
      fiscalGapIds: fiscal == null
          ? null
          : (ids is List
                ? <String>[for (final i in ids) i.toString()]
                : const <String>[]),
      debtIssued: _num(m['debt_issued']),
      debtCollected: _num(m['debt_collected']),
    );
  }
}

num _num(dynamic v) => v is num ? v : 0;

int _int(dynamic v, {int fallback = 0}) => v is num ? v.toInt() : fallback;

bool _filled(String? v) => v != null && v.trim().isNotEmpty;
