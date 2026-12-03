import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import 'cash_expense.dart';
import 'cash_shift.dart';
import 'cash_withdrawal.dart';
import 'invoice.dart';
import 'payment.dart';

/// Кассовые итоги экрана кассы, дневного отчёта (PDF/Excel), сверки смены и
/// дашборда — тонкая обёртка над [ShiftReport].
///
/// Появился, чтобы убрать два расхождения, из-за которых директор и кассир
/// видели разные цифры:
///
/// 1. **«В кассе» считался по-разному.** Экран кассы вычитал расходы, дашборд
///    их вообще не читал (коллекция `cash_expenses` там не запрашивалась), хотя
///    в комментарии утверждал «тот же расчёт». KPI был завышен ровно на сумму
///    расходов дня.
/// 2. **Безналичные операции попадали в наличный остаток.** Из ящика вычиталась
///    вся сумма расхода, даже оплаченного картой, а в приход шли все платежи,
///    включая карту и перевод. Кассир, пересчитавший ящик, не мог сойтись
///    никогда.
///
/// Модель здесь простая и физическая: **[inDrawer] — это деньги в ящике**,
/// поэтому в него попадают только наличные операции. Оборот же (выручка,
/// возвраты, расходы) считается по всем способам — это разные вопросы, и они
/// разведены по разным полям.
///
/// ## Одна формула
///
/// Сами числа считает [ShiftReport.fromScoped] — та же функция, которой
/// пишется снимок закрытой смены и считает «Финансы». Раньше формула
/// ожидаемого остатка жила здесь, а снимка не было вовсе; теперь экран кассы
/// не может разойтись с тем, что сохранится при закрытии.
///
/// ## Привязка к смене
///
/// Когда смена открыта, в расчёт берутся только операции ЭТОЙ смены — по
/// общему правилу [belongsToShift]. Раньше `of` и [CashSummary.forShift]
/// относили записи без ссылки на смену по-разному (аудит, расхождения G/H):
/// ожидаемый остаток одной и той же смены зависел от того, каким путём её
/// закрывали. Записи без ссылки, не попавшие в окно смены, больше не
/// приписываются ей молча — их число и наличный итог лежат в
/// [unassignedCount]/[unassignedCash], чтобы экран мог сказать это словами.
///
/// Класс намеренно чистый (никакого Firestore и Riverpod) и покрыт тестами.
class CashSummary {
  const CashSummary({
    required this.report,
    required this.hasOpenShift,
    this.expensesByCategory = const <String, num>{},
    this.directSales = 0,
    this.directSalesCount = 0,
    this.unassignedCount = 0,
    this.unassignedCash = 0,
  });

  /// Итоги в форме снимка смены (без пересчитанной суммы).
  final ShiftReport report;

  /// Есть ли открытая смена. Без неё [opening] равен нулю, а [inDrawer]
  /// показывает лишь движение наличных за день, а не остаток в ящике.
  final bool hasOpenShift;

  /// Расходы по статьям — в том же охвате, что и [expenses] (без погашенных).
  final Map<String, num> expensesByCategory;

  /// Прямые продажи (платежи без счёта) и их число — основа среднего чека.
  final num directSales;
  final int directSalesCount;

  /// Записи без ссылки на смену, НЕ вошедшие в расчёт смены (созданы до или
  /// после её окна). Ноль в дневном срезе без смены — там берётся всё.
  final int unassignedCount;

  /// Наличный итог таких записей со знаком (+ в ящик, − из ящика) — сколько
  /// разошлось бы с пересчётом, если бы они всё-таки были из этого ящика.
  final num unassignedCash;

  /// Остаток наличных на начало смены.
  num get opening => report.opening;

  /// Приход за период — ВСЕ способы оплаты (выручка).
  num get grossIncome => report.income.total;

  /// Приход наличными — только он попадает в ящик.
  num get cashIncome => report.income.cash;

  /// Возвраты, оформленные за период (все способы).
  num get refunds => report.refunds.total;

  /// Наличная часть возвратов — только она вынимается из ящика.
  num get cashRefunds => report.refunds.cash;

  /// Изъятия из кассы (инкассация, размен) — всегда наличные.
  num get withdrawals => report.withdrawals.total;

  /// Расходы по статьям (все способы) — влияют на прибыль.
  num get expenses => report.expenses.total;

  /// Расходы, оплаченные наличными — только они вынимаются из ящика.
  num get cashExpenses => report.expenses.cash;

  /// Внесения наличных в ящик (размен).
  num get deposits => report.deposits.total;

  /// Наличные корректировки смены: в ящик и из ящика.
  num get adjustmentsIn => report.adjustmentsIn;
  num get adjustmentsOut => report.adjustmentsOut;

  /// Количество платежей, попавших в расчёт.
  int get paymentsCount => report.income.count;

  /// Деньги в денежном ящике — [expectedCashOf]: остаток на начало +
  /// наличный приход − наличные возвраты − изъятия − наличные расходы +
  /// внесения ± корректировки. Именно эту сумму кассир пересчитывает при
  /// закрытии смены.
  num get inDrawer => report.expectedCash;

  /// Итог по деньгам за период: выручка − возвраты − расходы. Изъятия сюда не
  /// входят — это перемещение денег, а не затрата.
  num get net => grossIncome - refunds - expenses;

  /// Приход по способам оплаты — в ТОМ ЖЕ охвате, что и [grossIncome].
  /// Сумма под нераспознанным способом — ключ [kPayUnknownMethod], чтобы
  /// разбивка складывалась в приход.
  Map<String, num> get incomeByMethod => report.income.amounts.toBreakdown();

  /// Возвраты по способам — в том же охвате, что и [refunds].
  Map<String, num> get refundsByMethod => report.refunds.amounts.toBreakdown();

  /// Средний чек по определению PLAN.md §3: прямые продажи (без оплат
  /// долга) / их число. `null` — чеков не было: «средний чек 0» читался бы
  /// как продажи по нулевой цене.
  ///
  /// Оплата долга исключена: каждый взнос по счёту был отдельным «чеком» и
  /// занижал средний чек тем сильнее, чем чаще пациенты платили частями.
  num? get averageCheckOrNull =>
      directSalesCount == 0 ? null : directSales / directSalesCount;

  /// То же, что [averageCheckOrNull], но 0 без чеков — для экранов, ещё не
  /// переведённых на `null`. Новому коду — [averageCheckOrNull].
  num get averageCheck => averageCheckOrNull ?? 0;

  /// Сводка ОДНОЙ конкретной смены — для закрытия смены прошлого дня и
  /// истории. Правило отнесения то же, что у [CashSummary.of] с открытой
  /// сменой ([belongsToShift]); статус смены здесь не важен.
  ///
  /// [kkm] — модуль «ККМ» клиники (`kkmEnabledProvider`): без него чеки без
  /// номера ККМ не считаются (`report.fiscalGapCount` = `null`).
  factory CashSummary.forShift({
    required CashShift shift,
    required List<Payment> payments,
    required List<Payment> refunds,
    required List<CashWithdrawal> withdrawals,
    required List<CashExpense> expenses,
    List<PaymentRefund> refundDocs = const <PaymentRefund>[],
    List<CashAdjustment> adjustments = const <CashAdjustment>[],
    List<Invoice> invoices = const <Invoice>[],
    bool kkm = true,
  }) => _scoped(
    shift: shift,
    hasOpenShift: shift.isOpen,
    payments: payments,
    refunds: refunds,
    withdrawals: withdrawals,
    expenses: expenses,
    refundDocs: refundDocs,
    adjustments: adjustments,
    invoices: invoices,
    kkm: kkm,
  );

  /// Собирает сводку из уже загруженных списков.
  ///
  /// [payments] — платежи, созданные за период; [refunds] — платежи,
  /// возвращённые за период по СТАРОЙ схеме и полностью возвращённые по новой
  /// (выборка по `refund_day`); [refundDocs] — документы `payment_refunds`
  /// за период. Возвраты новой схемы берутся только из [refundDocs] — см.
  /// [refundEventsOf]; поэтому экран, читающий новые возвраты, обязан
  /// передать их сюда.
  ///
  /// Открытая [shift] — расчёт по её операциям; иначе — дневной срез по
  /// всему переданному (остаток на начало 0).
  ///
  /// [kkm] — как у [CashSummary.forShift].
  factory CashSummary.of({
    CashShift? shift,
    required List<Payment> payments,
    required List<Payment> refunds,
    required List<CashWithdrawal> withdrawals,
    required List<CashExpense> expenses,
    List<PaymentRefund> refundDocs = const <PaymentRefund>[],
    List<CashAdjustment> adjustments = const <CashAdjustment>[],
    List<Invoice> invoices = const <Invoice>[],
    bool kkm = true,
  }) {
    final open = (shift != null && shift.isOpen) ? shift : null;
    if (open != null) {
      return _scoped(
        shift: open,
        hasOpenShift: true,
        payments: payments,
        refunds: refunds,
        withdrawals: withdrawals,
        expenses: expenses,
        refundDocs: refundDocs,
        adjustments: adjustments,
        invoices: invoices,
        kkm: kkm,
      );
    }
    final events = refundEventsOf(
      refunds: refundDocs,
      refundedPayments: refunds,
    );
    return _build(
      report: ShiftReport.fromScoped(
        opening: 0,
        payments: payments,
        refunds: events,
        expenses: expenses,
        withdrawals: withdrawals,
        adjustments: adjustments,
        invoices: invoices,
        kkm: kkm,
      ),
      hasOpenShift: false,
      payments: payments,
      expenses: expenses,
    );
  }

  static CashSummary _scoped({
    required CashShift shift,
    required bool hasOpenShift,
    required List<Payment> payments,
    required List<Payment> refunds,
    required List<CashWithdrawal> withdrawals,
    required List<CashExpense> expenses,
    required List<PaymentRefund> refundDocs,
    required List<CashAdjustment> adjustments,
    required List<Invoice> invoices,
    required bool kkm,
  }) {
    bool mine(String? id, DateTime? at) =>
        belongsToShift(shift, shiftId: id, at: at);
    final events = refundEventsOf(
      refunds: refundDocs,
      refundedPayments: refunds,
    );

    final myPayments = <Payment>[];
    final myEvents = <RefundEvent>[];
    final myExpenses = <CashExpense>[];
    final myWithdrawals = <CashWithdrawal>[];
    final myAdjustments = <CashAdjustment>[];
    var orphans = 0;
    num orphanCash = 0;

    for (final p in payments) {
      if (mine(p.shiftId, p.createdAt)) {
        myPayments.add(p);
      } else if (p.shiftId == null) {
        orphans++;
        orphanCash += p.amounts.cash;
      }
    }
    for (final r in events) {
      if (mine(r.shiftId, r.at)) {
        myEvents.add(r);
      } else if (r.shiftId == null) {
        orphans++;
        orphanCash -= r.amounts.cash;
      }
    }
    for (final e in expenses) {
      if (mine(e.shiftId, e.createdAt)) {
        myExpenses.add(e);
      } else if (e.shiftId == null && e.counts) {
        orphans++;
        orphanCash -= e.amounts.cash;
      }
    }
    for (final w in withdrawals) {
      if (mine(w.shiftId, w.createdAt)) {
        myWithdrawals.add(w);
      } else if (w.shiftId == null && w.counts) {
        orphans++;
        orphanCash -= w.amount;
      }
    }
    for (final a in adjustments) {
      if (mine(a.shiftId, a.createdAt)) {
        myAdjustments.add(a);
      } else if (a.shiftId == null && a.affectsDrawer) {
        orphans++;
        orphanCash += a.signedAmount;
      }
    }

    return _build(
      report: ShiftReport.fromScoped(
        opening: shift.openingAmount,
        payments: myPayments,
        refunds: myEvents,
        expenses: myExpenses,
        withdrawals: myWithdrawals,
        adjustments: myAdjustments,
        invoices: invoices.where((i) => mine(i.shiftId, i.createdAt)),
        kkm: kkm,
      ),
      hasOpenShift: hasOpenShift,
      payments: myPayments,
      expenses: myExpenses,
      unassignedCount: orphans,
      unassignedCash: orphanCash,
    );
  }

  static CashSummary _build({
    required ShiftReport report,
    required bool hasOpenShift,
    required List<Payment> payments,
    required List<CashExpense> expenses,
    int unassignedCount = 0,
    num unassignedCash = 0,
  }) {
    num direct = 0;
    var directCount = 0;
    for (final p in payments) {
      if (p.isDebtPayment) continue;
      direct += p.total;
      directCount++;
    }
    return CashSummary(
      report: report,
      hasOpenShift: hasOpenShift,
      // Разбивка считается ЗДЕСЬ, из того же сужения по смене, что и итоги.
      // Раньше экран и печатный отчёт собирали её сами по ВСЕМ платежам дня,
      // а итоги рядом приходили из сводки, сужённой до открытой смены. Две
      // разные выборки стояли в одной таблице со знаками «−» и выделенным
      // итогом: строки не складывались в показанный остаток.
      expensesByCategory: expensesByCategoryOf(expenses),
      directSales: direct,
      directSalesCount: directCount,
      unassignedCount: unassignedCount,
      unassignedCash: unassignedCash,
    );
  }
}

/// Ключ группировки статьи расходов: без учёта регистра и пробелов по краям;
/// пустая статья — отдельный ключ.
String expenseCategoryKey(String category) {
  final raw = category.trim();
  return raw.isEmpty ? kNoCategoryKey : raw.toLowerCase();
}

/// Ключ статьи «без статьи».
const String kNoCategoryKey = '—без статьи—';

/// Подпись статьи «без статьи».
const String kNoCategoryLabel = 'Без статьи';

/// Расходы по статьям (погашенные не входят). Название статьи нормализуется
/// к нижнему регистру для группировки, но на экран идёт как введено впервые —
/// иначе «Хозтовары» и «хозтовары» встали бы двумя строками.
///
/// Общая функция для кассы и «Финансов»: раньше отчёт за период группировал
/// с учётом регистра, а касса — без, и набор строк в двух местах был разным.
Map<String, num> expensesByCategoryOf(Iterable<CashExpense> expenses) {
  final out = <String, num>{};
  final shown = <String, String>{};
  for (final e in expenses) {
    if (!e.counts) continue;
    // Расход без статьи — тоже расход. Раньше он выпадал из разбивки, и
    // печатный «Оборот» не сходился с итогом расходов на эту сумму.
    final key = expenseCategoryKey(e.category);
    shown.putIfAbsent(
      key,
      () => key == kNoCategoryKey ? kNoCategoryLabel : e.category.trim(),
    );
    out[key] = (out[key] ?? 0) + e.amount;
  }
  return <String, num>{
    for (final entry in out.entries) shown[entry.key]!: entry.value,
  };
}
