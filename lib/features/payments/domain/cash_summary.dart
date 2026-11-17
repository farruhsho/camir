import 'cash_expense.dart';
import 'cash_shift.dart';
import 'cash_withdrawal.dart';
import 'payment.dart';

/// Единый расчёт кассовых итогов — ОДИН источник правды для экрана кассы,
/// дневного отчёта (PDF/Excel), сверки смены и дашборда.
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
/// ## Привязка к смене
///
/// Когда смена открыта, в расчёт берутся только операции ЭТОЙ смены
/// (`shift_id`). Иначе за один день две смены смешивались бы в один итог, а
/// после закрытия первой остаток «схлопывался». Записи без `shift_id` —
/// созданные до появления поля либо оформленные вне смены — относятся к текущей
/// открытой смене, чтобы исторические данные не выпали из отчёта.
///
/// Класс намеренно чистый (никакого Firestore и Riverpod) и покрыт тестами.
class CashSummary {
  const CashSummary({
    required this.hasOpenShift,
    required this.opening,
    required this.grossIncome,
    required this.cashIncome,
    required this.refunds,
    required this.cashRefunds,
    required this.withdrawals,
    required this.expenses,
    required this.cashExpenses,
    required this.paymentsCount,
    this.incomeByMethod = const <String, num>{},
    this.expensesByCategory = const <String, num>{},
  });

  /// Есть ли открытая смена. Без неё [opening] равен нулю, а [inDrawer]
  /// показывает лишь движение наличных за день, а не остаток в ящике.
  final bool hasOpenShift;

  /// Остаток наличных на начало смены.
  final num opening;

  /// Приход за период — ВСЕ способы оплаты (выручка).
  final num grossIncome;

  /// Приход наличными — только он попадает в ящик.
  final num cashIncome;

  /// Возвраты, оформленные за период (все способы).
  final num refunds;

  /// Наличная часть возвратов — только она вынимается из ящика.
  final num cashRefunds;

  /// Изъятия из кассы (инкассация, размен) — всегда наличные.
  final num withdrawals;

  /// Расходы по статьям (все способы) — влияют на прибыль.
  final num expenses;

  /// Расходы, оплаченные наличными — только они вынимаются из ящика.
  final num cashExpenses;

  /// Количество платежей, попавших в расчёт.
  final int paymentsCount;

  /// Деньги в денежном ящике: остаток на начало + наличный приход − наличные
  /// возвраты − изъятия − наличные расходы. Именно эту сумму кассир
  /// пересчитывает при закрытии смены.
  num get inDrawer =>
      opening + cashIncome - cashRefunds - withdrawals - cashExpenses;

  /// Итог по деньгам за период: выручка − возвраты − расходы. Изъятия сюда не
  /// входят — это перемещение денег, а не затрата.
  num get net => grossIncome - refunds - expenses;

  /// Приход по способам оплаты — в ТОМ ЖЕ охвате, что и [grossIncome].
  final Map<String, num> incomeByMethod;

  /// Расходы по статьям — в том же охвате, что и [expenses].
  final Map<String, num> expensesByCategory;

  /// Средний чек (0, когда платежей не было).
  num get averageCheck => paymentsCount == 0 ? 0 : grossIncome / paymentsCount;

  /// Относится ли документ со сменой [docShiftId] к текущему расчёту.
  ///
  /// Смены нет → берём всё (дневной срез). Смена есть → берём её операции плюс
  /// записи без `shift_id` (легаси и операции вне смены).
  static bool belongsTo(String? docShiftId, String? openShiftId) =>
      openShiftId == null || docShiftId == null || docShiftId == openShiftId;

  /// Сводка ОДНОЙ конкретной смены — для закрытия смены прошлого дня.
  ///
  /// Строго по `shift_id`: записи без смены сюда НЕ относятся. В обычной
  /// сводке они приписываются текущему срезу (так устроена совместимость со
  /// старыми данными), но для смены, которая висит открытой с прошлой недели,
  /// это означало бы посчитать в её ожидании чужие деньги.
  factory CashSummary.forShift({
    required CashShift shift,
    required List<Payment> payments,
    required List<Payment> refunds,
    required List<CashWithdrawal> withdrawals,
    required List<CashExpense> expenses,
  }) => CashSummary.of(
    shift: shift,
    payments: [
      for (final p in payments)
        if (p.shiftId == shift.id) p,
    ],
    refunds: [
      for (final p in refunds)
        if ((p.refundShiftId ?? p.shiftId) == shift.id) p,
    ],
    withdrawals: [
      for (final w in withdrawals)
        if (w.shiftId == shift.id) w,
    ],
    expenses: [
      for (final e in expenses)
        if (e.shiftId == shift.id) e,
    ],
  );

  /// Собирает сводку из уже загруженных списков.
  ///
  /// [payments] — платежи, созданные за период; [refunds] — платежи,
  /// возвращённые за период (это РАЗНЫЕ выборки: платёж могли провести вчера, а
  /// вернуть сегодня — деньги уходят из сегодняшнего ящика).
  factory CashSummary.of({
    CashShift? shift,
    required List<Payment> payments,
    required List<Payment> refunds,
    required List<CashWithdrawal> withdrawals,
    required List<CashExpense> expenses,
  }) {
    final openShift = (shift != null && shift.isOpen) ? shift : null;
    final shiftId = openShift?.id;

    final myPayments = payments
        .where((p) => belongsTo(p.shiftId, shiftId))
        .toList();
    // Возврат относится к смене, в которой ВЕРНУЛИ деньги, а не к смене
    // платежа. Раньше фильтр брал `p.shiftId` — смену создания платежа, — и
    // возврат вчерашнего чека выпадал из сегодняшней сверки: наличные ушли из
    // ящика, а ожидаемая сумма их не учитывала, и кассиру писали недостачу.
    //
    // У старых возвратов поля нет (`null`): `belongsTo` относит их к текущему
    // срезу. Это честнее прежнего — деньги по ним ушли в день возврата, а
    // выборка возвратов и так идёт по `refund_day`.
    final myRefunds = refunds
        .where((p) => belongsTo(p.refundShiftId, shiftId))
        .toList();
    final myWithdrawals = withdrawals.where(
      (w) => belongsTo(w.shiftId, shiftId),
    );
    final myExpenses = expenses.where((e) => belongsTo(e.shiftId, shiftId));

    return CashSummary(
      hasOpenShift: openShift != null,
      opening: openShift?.openingAmount ?? 0,
      grossIncome: myPayments.fold<num>(0, (s, p) => s + p.total),
      cashIncome: myPayments.fold<num>(0, (s, p) => s + p.cashAmount),
      refunds: myRefunds.fold<num>(0, (s, p) => s + p.total),
      cashRefunds: myRefunds.fold<num>(0, (s, p) => s + p.cashAmount),
      withdrawals: myWithdrawals.fold<num>(0, (s, w) => s + w.amount),
      expenses: myExpenses.fold<num>(0, (s, e) => s + e.amount),
      cashExpenses: myExpenses
          .where((e) => e.isCash)
          .fold<num>(0, (s, e) => s + e.amount),
      paymentsCount: myPayments.length,
      // Разбивки считаются ЗДЕСЬ, из того же сужения по смене, что и итоги.
      // Раньше экран и печатный отчёт собирали их сами по ВСЕМ платежам дня,
      // а итоги рядом приходили из сводки, сужённой до открытой смены. Две
      // разные выборки стояли в одной таблице со знаками «−» и выделенным
      // итогом: строки не складывались в показанный остаток, и сверить кассу
      // по такому отчёту было нельзя.
      incomeByMethod: _byMethod(myPayments),
      expensesByCategory: _byCategory(myExpenses.toList()),
    );
  }

  /// Приход по способам оплаты. Смешанный платёж разносится по частям, иначе
  /// сумма разбивки не совпала бы с приходом.
  static Map<String, num> _byMethod(List<Payment> payments) {
    final out = <String, num>{};
    for (final p in payments) {
      for (final m in kPayMethods) {
        final part = p.methodBreakdown()[m] ?? 0;
        if (part != 0) out[m] = (out[m] ?? 0) + part;
      }
    }
    return out;
  }

  /// Расходы по статьям. Название статьи нормализуется к нижнему регистру для
  /// группировки, но на экран идёт как введено — иначе «Хозтовары» и
  /// «хозтовары» встали бы двумя строками.
  static Map<String, num> _byCategory(List<CashExpense> expenses) {
    final out = <String, num>{};
    final shown = <String, String>{};
    for (final e in expenses) {
      // Расход без статьи — тоже расход. Раньше он выпадал из разбивки, и
      // печатный «Оборот» не сходился с итогом расходов на эту сумму.
      final raw = e.category.trim();
      final key = raw.isEmpty ? '—без статьи—' : raw.toLowerCase();
      shown.putIfAbsent(key, () => raw.isEmpty ? 'Без статьи' : raw);
      out[key] = (out[key] ?? 0) + e.amount;
    }
    return <String, num>{
      for (final entry in out.entries) shown[entry.key]!: entry.value,
    };
  }
}
