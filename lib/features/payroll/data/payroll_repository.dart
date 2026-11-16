import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart';
import '../../payments/data/expenses_repository.dart';
import '../../payments/data/payments_repository.dart';
import '../../staff/data/staff_repository.dart';
import '../domain/doctor_payout.dart';
import '../../../core/constants/period_scan.dart';

final payrollRepositoryProvider = Provider<PayrollRepository>(
  (ref) => PayrollRepository(FirebaseFirestore.instance, ref),
);

/// Выработка и начисления за период.
final payrollProvider = FutureProvider.autoDispose
    .family<PayrollPeriod, DateRange>(
      (ref, range) => ref.watch(payrollRepositoryProvider).forPeriod(range),
    );

/// Выработка специалистов за период вместе с уже сделанными начислениями.
class PayrollPeriod {
  const PayrollPeriod({
    required this.range,
    required this.earnings,
    required this.runs,
    this.truncated = false,
    this.unassignedRevenue = 0,
    this.unassignedChecks = 0,
  });

  final DateRange range;
  final List<PerformerEarnings> earnings;

  /// Начисления, уже зафиксированные за этот период (по id специалиста).
  final Map<String, PayoutRun> runs;

  num get totalRevenue => earnings.fold<num>(0, (s, e) => s + e.revenue);

  /// Начислено по тем, у кого задана ставка.
  num get totalAccrued => earnings.fold<num>(0, (s, e) => s + (e.accrued ?? 0));

  /// Специалисты без ставки — их выработка видна, а начисление нет.
  int get withoutRate => earnings.where((e) => !e.hasRate).length;

  /// Выручка периода, у позиций которой НЕ УКАЗАН исполнитель.
  ///
  /// Это не «ноль выработки», а «неизвестно, кто оказал». Разница
  /// принципиальная: пустой экран читался как «специалисты ничего не
  /// принесли», тогда как цепочка исполнителя была просто не подключена —
  /// `performer_id` не записывался ниоткуда. Теперь непривязанная выручка
  /// названа суммой, и видно, сколько учёта потеряно.
  final num unassignedRevenue;

  /// Сколько чеков без исполнителя.
  final int unassignedChecks;

  /// Платежей в периоде больше, чем удалось прочитать: выработка ЗАНИЖЕНА.
  ///
  /// Начисление по таким данным заплатит врачу меньше заработанного, причём
  /// необратимо — выплата сразу пишет расход кассы. Поэтому признак не
  /// украшение: по нему начисление запрещается целиком (см. [validatePayout]),
  /// а не просто помечается на экране.
  final bool truncated;
}

class PayrollRepository {
  PayrollRepository(this._db, this._ref);

  final FirebaseFirestore _db;
  final Ref _ref;

  CollectionReference<Map<String, dynamic>> get _runs =>
      _db.collection('payroll_runs');

  Future<PayrollPeriod> forPeriod(DateRange range) async {
    final payments = await _ref
        .read(paymentsRepositoryProvider)
        .listForPeriod(range);
    // Упор в потолок означает, что платежи периода прочитаны не все, а
    // выработка — это сумма по платежам. Молча начислить процент от части
    // выручки значило бы недоплатить врачу и не сказать об этом никому.
    final truncated = payments.length >= kPeriodScanCeiling;

    // Ставки берём из живых профилей: изменение ставки должно отражаться в
    // ещё НЕ начисленных периодах сразу, без пересборки чего-либо.
    final staff = await _ref.read(staffRepositoryProvider).list();
    final rates = <String, num?>{for (final s in staff) s.uid: s.salaryPercent};

    final earnings = earningsByPerformer(
      payments: payments,
      rateOf: (id) => rates[id],
    );

    // Выручка, у которой исполнитель не указан. Считается по тем же правилам,
    // что и выработка (возвращённые чеки не участвуют), чтобы суммы можно было
    // сложить и сверить с отчётом.
    num unassigned = 0;
    var unassignedChecks = 0;
    for (final p in payments) {
      if (p.isRefunded) continue;
      var any = false;
      for (final i in p.items) {
        final id = i.performerId;
        if (id == null || id.isEmpty) {
          unassigned += i.subtotal;
          any = true;
        }
      }
      if (any) unassignedChecks++;
    }

    final snap = await _runs
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('from_iso', isEqualTo: range.fromIso)
        .where('to_iso', isEqualTo: range.toIso)
        .get();
    final runs = <String, PayoutRun>{
      for (final d in snap.docs)
        (d.data()['performer_id'] as String? ?? ''): _map(d),
    };

    return PayrollPeriod(
      range: range,
      earnings: earnings,
      runs: runs,
      truncated: truncated,
      unassignedRevenue: unassigned,
      unassignedChecks: unassignedChecks,
    );
  }

  /// Начисляет и СРАЗУ выплачивает: пишет расход кассы и фиксирует начисление.
  ///
  /// Идемпотентность держится на идентификаторе документа
  /// ([payoutDocId]): второй раз создать его Firestore не даст, поэтому
  /// повторное начисление за тот же период невозможно даже при двойном нажатии
  /// или параллельной работе двух директоров.
  ///
  /// Порядок: СНАЧАЛА фиксируем начисление, ПОТОМ пишем расход. При обратном
  /// порядке сбой между шагами оставил бы деньги, ушедшие из кассы, без
  /// документа начисления — то есть необъяснимую недостачу. Осиротевшее
  /// начисление без расхода, наоборот, видно на экране как «не выплачено».
  Future<PayoutRun> accrueAndPay({
    required PerformerEarnings earnings,
    required DateRange range,
    required String method,
    bool truncated = false,
  }) async {
    final error = validatePayout(earnings);
    if (error != null) throw PaymentException(error);
    if (truncated) {
      // Отказ, а не предупреждение: выплата необратима (сразу пишется расход
      // кассы), а доплатить потом разницу никто не вспомнит.
      throw const PaymentException(
        'Платежей за период больше, чем удалось прочитать, — выработка '
        'занижена. Начислять нельзя: сузьте период и начислите по частям.',
      );
    }

    final clinic = ClinicScope.current ?? '';
    final id = payoutDocId(
      clinicId: clinic,
      performerId: earnings.performerId,
      fromIso: range.fromIso,
      toIso: range.toIso,
    );
    final amount = earnings.accrued!;
    final uid = FirebaseAuth.instance.currentUser?.uid;

    final ref = _runs.doc(id);
    if ((await ref.get()).exists) {
      throw PaymentException(
        'За период ${range.label} этому специалисту уже начислено. '
        'Повторно платить нельзя — проверьте раздел начислений.',
      );
    }

    await ref.set(<String, dynamic>{
      'clinic_id': clinic,
      'performer_id': earnings.performerId,
      'performer_name': earnings.performerName,
      'from_iso': range.fromIso,
      'to_iso': range.toIso,
      // Выработка и ставка сохраняются вместе с суммой: через месяц платежи
      // могут вернуть, а ставку поменять — расчёт обязан оставаться
      // воспроизводимым.
      'revenue': earnings.revenue,
      'percent': earnings.percent,
      'amount': amount,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });

    // Расход кассы: выплата это реальный уход денег и обязана попасть в сверку.
    try {
      await _ref
          .read(expensesRepositoryProvider)
          .addExpense(
            amount: amount,
            category: kPayrollExpenseCategory,
            description:
                'Процент: ${earnings.performerName} · ${range.label} · '
                '${earnings.percent}%',
            method: method,
            // Ссылка на начисление — вход проверки в правилах: по ней
            // выплатной расход разрешён тому, кто начислил, и ровно на
            // начисленную сумму.
            payrollRunId: id,
          );
      await ref.update(<String, dynamic>{
        'paid_at': FieldValue.serverTimestamp(),
        'paid_by': uid,
      });
    } catch (e) {
      // Расход не прошёл — начисление остаётся неоплаченным и видно на экране.
      // Молча удалять его нельзя: расчёт уже сделан и зафиксирован.
      throw PaymentException(
        'Начисление сохранено, но расход кассы не прошёл: $e. '
        'Проведите выплату повторно из раздела начислений.',
      );
    }

    await logAudit(
      module: 'payroll',
      entity: 'payout',
      entityId: id,
      action: 'create',
      summary:
          'Начислен процент: ${earnings.performerName} · $amount '
          '(${earnings.percent}% от ${earnings.revenue})',
      changes: <String, dynamic>{
        'performer_id': earnings.performerId,
        'from_iso': range.fromIso,
        'to_iso': range.toIso,
        'revenue': earnings.revenue,
        'percent': earnings.percent,
        'amount': amount,
      },
    );

    final doc = await ref.get();
    return _map(doc);
  }

  PayoutRun _map(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    return PayoutRun(
      id: doc.id,
      performerId: (d['performer_id'] as String?) ?? '',
      performerName: (d['performer_name'] as String?) ?? '',
      fromIso: (d['from_iso'] as String?) ?? '',
      toIso: (d['to_iso'] as String?) ?? '',
      revenue: (d['revenue'] as num?) ?? 0,
      percent: (d['percent'] as num?) ?? 0,
      amount: (d['amount'] as num?) ?? 0,
      paidAt: (d['paid_at'] as Timestamp?)?.toDate(),
      paidByName: d['paid_by_name'] as String?,
    );
  }
}

/// Статья расхода, которой проводятся выплаты процента.
///
/// Отдельная и фиксированная: иначе выплаты растворятся среди «прочего», и
/// в отчёте по расходам нельзя будет отделить зарплату от аренды.
const String kPayrollExpenseCategory = 'Зарплата (процент)';
