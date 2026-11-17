import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_summary.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/payment.dart';
import 'cash_repository.dart';
import 'expenses_repository.dart';
import 'payments_repository.dart';

/// История кассы за произвольный период.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ СРЕЗ. Экран кассы умел ровно «сегодня»: все его провайдеры
/// назывались `today*`. Посмотреть, что было на прошлой неделе или сверить
/// закрытую смену, было НЕЧЕМ — ни на экране, ни в отчётах (там только
/// агрегаты, без самих операций и без смен). Директор, разбирающий расхождение
/// трёхдневной давности, не имел ни одного способа увидеть исходные движения.
///
/// Все пять выборок идут ОДНОВРЕМЕННО: ни одна не нужна другой, а
/// последовательно они складывали бы задержки на каждое открытие.
class CashHistory {
  const CashHistory({
    required this.range,
    required this.payments,
    required this.refunds,
    required this.withdrawals,
    required this.expenses,
    required this.shifts,
    required this.truncated,
  });

  final DateRange range;

  /// Платежи, СОЗДАННЫЕ в периоде.
  final List<Payment> payments;

  /// Платежи, ВОЗВРАЩЁННЫЕ в периоде — это другая выборка: вернуть могли
  /// платёж прошлого месяца, и деньги ушли из кассы ЭТОГО периода.
  final List<Payment> refunds;

  final List<CashWithdrawal> withdrawals;
  final List<CashExpense> expenses;

  /// Смены периода — по ним и сверяют: ожидание, факт, расхождение.
  final List<CashShift> shifts;

  /// Разделы, прочитанные не целиком (упор в потолок выборки).
  final Set<String> truncated;

  bool get isComplete => truncated.isEmpty;

  /// Сводка за ВЕСЬ период: без сужения до смены — здесь смотрят период, а
  /// не текущую смену, и `shift: null` это и означает.
  CashSummary get summary => CashSummary.of(
    shift: null,
    payments: payments,
    refunds: refunds,
    withdrawals: withdrawals,
    expenses: expenses,
  );

  /// Сколько смен закрыто с расхождением — первое, что хочет знать директор.
  List<CashShift> get shiftsWithDifference => [
    for (final s in shifts)
      if (!s.isOpen && (s.difference ?? 0) != 0) s,
  ];
}

final cashHistoryProvider = FutureProvider.autoDispose
    .family<CashHistory, DateRange>((ref, range) async {
      final payments = ref.read(paymentsRepositoryProvider);
      final cash = ref.read(cashRepositoryProvider);
      final expenses = ref.read(expensesRepositoryProvider);

      final res = await Future.wait<Object?>(<Future<Object?>>[
        payments.listForPeriod(range),
        payments.refundsForPeriod(range),
        cash.withdrawalsForPeriod(range),
        expenses.listForPeriod(range),
        cash.shiftsForPeriod(range),
      ]);

      final pays = res[0] as List<Payment>;
      final refs = res[1] as List<Payment>;
      final withdrawals = res[2] as List<CashWithdrawal>;
      final exps = res[3] as List<CashExpense>;
      final shifts = res[4] as List<CashShift>;

      // Упор в потолок означает, что операций в периоде больше. Молчать об
      // этом нельзя: по неполной истории сводят кассу и делают выводы о
      // недостаче.
      final truncated = <String>{
        if (pays.length >= kPeriodScanCeiling) 'платежи',
        if (refs.length >= kPeriodScanCeiling) 'возвраты',
        if (withdrawals.length >= kPeriodScanCeiling) 'изъятия',
        if (exps.length >= kPeriodScanCeiling) 'расходы',
        if (shifts.length >= kPeriodScanCeiling) 'смены',
      };

      return CashHistory(
        range: range,
        payments: pays,
        refunds: refs,
        withdrawals: withdrawals,
        expenses: exps,
        shifts: shifts,
        truncated: truncated,
      );
    });
