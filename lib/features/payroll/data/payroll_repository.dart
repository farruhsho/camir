import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../payments/application/rejected_write.dart';
import '../../payments/data/cash_docs.dart';
import '../../payments/data/cash_register_repository.dart';
import '../../payments/data/payments_repository.dart';
import '../../payments/domain/payment.dart';
import '../../staff/data/staff_repository.dart';
import '../domain/doctor_payout.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/error_messages.dart';

// Статья выплаты переехала в домен (её сверяют и правила, и построитель
// документа); экраны по-прежнему импортируют её отсюда.
export '../domain/doctor_payout.dart' show kPayrollExpenseCategory;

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
    this.unassignedDebtRevenue,
    this.unassignedDebtChecks,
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

  /// Часть [unassignedRevenue], пришедшая ОПЛАТАМИ ДОЛГОВ, и число таких
  /// чеков ([unassignedRevenue] в doctor_payout.dart).
  ///
  /// Причина у неё другая: в окне оплаты долга выбора специалиста нет,
  /// исполнитель берётся из строк счёта — значит, он не указан в самом
  /// счёте. Раньше период этой разбивки не нёс, и «Выработка» называла обе
  /// причины сразу («не выбран при оплате или не указан в счёте»), хотя
  /// функция уже знала ответ. `null` — разбивка неизвестна (период собран
  /// без неё), и тогда текст по-прежнему называет обе причины, а не
  /// выбирает за руководителя; НЕ ноль: ноль утверждал бы «долгов среди
  /// них нет» и свалил бы всё на кассу.
  final num? unassignedDebtRevenue;
  final int? unassignedDebtChecks;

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

    final snap = await _runs
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('from_iso', isEqualTo: range.fromIso)
        .where('to_iso', isEqualTo: range.toIso)
        .get();
    final runs = <String, PayoutRun>{
      for (final d in snap.docs)
        (d.data()['performer_id'] as String? ?? ''): _map(d),
    };

    return buildPayrollPeriod(
      range: range,
      payments: payments,
      rateOf: (id) => rates[id],
      runs: runs,
      truncated: truncated,
    );
  }

  /// Начисляет и СРАЗУ выплачивает.
  ///
  /// Шаг 1 — документ начисления ([payoutDocId]: второй раз за тот же
  /// период его не создать даже в обход приложения). Шаг 2 — выплата: ОДИН
  /// пакет «расход кассы + отметка `paid_at` начисления» (правило
  /// `payrollPayout`). Раньше это были две записи, и пока отметки не было,
  /// ту же выплату проводили дважды — расходом и изъятием, или с двух
  /// устройств.
  ///
  /// Выплата — расход кассы, поэтому нужна открытая смена (при любом
  /// способе), либо исключение [overrideReason] по праву `cash.override`.
  /// Начисление при этом всё равно сохраняется: «начислено, не выплачено»
  /// видно на экране, и выплату доводят [payExisting].
  Future<PayoutRun> accrueAndPay({
    required PerformerEarnings earnings,
    required DateRange range,
    required String method,
    bool truncated = false,
    String? overrideReason,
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

    await awaitWriteConfirmed(
      ref.set(<String, dynamic>{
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
      }),
      'начисление',
      kServerAckTimeout,
      (e) => unawaited(
        reportError(e, module: 'payroll', operation: 'accrue_rejected'),
      ),
    );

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
        if (earnings.partialRefundChecks > 0)
          'partial_refund_checks': earnings.partialRefundChecks,
      },
    );

    final run = PayoutRun(
      id: id,
      performerId: earnings.performerId,
      performerName: earnings.performerName,
      fromIso: range.fromIso,
      toIso: range.toIso,
      revenue: earnings.revenue,
      percent: earnings.percent ?? 0,
      amount: amount,
    );
    try {
      await _payOut(run, method: method, overrideReason: overrideReason);
    } on WriteNotConfirmed {
      rethrow;
    } catch (e) {
      throw PaymentException(
        'Начисление сохранено, но выплата НЕ проведена: ${friendlyError(e)} '
        'Деньги из кассы не выданы. Повторите кнопкой «Выплатить» в строке '
        'специалиста.',
      );
    }

    final doc = await ref.get();
    return _map(doc);
  }

  /// Доводит до конца выплату по начислению, которое осталось «начислено, не
  /// выплачено» (обрыв связи, закрытая касса, отказ на втором шаге).
  ///
  /// Повтор БЕЗОПАСЕН: выплата — один пакет, и второй пакет по уже
  /// отмеченному начислению правила отклонят целиком. Расход старой схемы
  /// (записанный отдельно до перехода, без отметки) не дублируется: тогда
  /// ставится только отметка «выплачено».
  Future<void> payExisting(
    PayoutRun run, {
    required String method,
    String? overrideReason,
  }) async {
    if (run.isPaid) return;
    await _payOut(run, method: method, overrideReason: overrideReason);
  }

  Future<void> _payOut(
    PayoutRun run, {
    required String method,
    String? overrideReason,
  }) async {
    final clinic = ClinicScope.current ?? '';
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final byName = _ref.read(authControllerProvider).user?.fullName;
    final runRef = _runs.doc(run.id);
    final fresh = await runRef.get(const GetOptions(source: Source.server));
    if (!fresh.exists) {
      throw const PaymentException('Начисление не найдено.');
    }
    if (fresh.data()?['paid_at'] != null) return; // уже выплачено

    final st = FieldValue.serverTimestamp();
    // Расход старой схемы по этому начислению: раньше выплата шла двумя
    // записями, и «расход записан, отметка не дошла» — реальное состояние в
    // данных клиники. Второй расход здесь вынул бы деньги дважды.
    final legacy = await _db
        .collection('cash_expenses')
        .where('clinic_id', isEqualTo: clinic)
        .where('payroll_run_id', isEqualTo: run.id)
        .limit(1)
        .get(const GetOptions(source: Source.server));
    if (legacy.docs.isNotEmpty) {
      await awaitWriteConfirmed(
        runRef.update(
          buildRunPaidUpdate(by: uid, byName: byName, serverTime: st),
        ),
        'отметку выплаты',
        kServerAckTimeout,
        (e) => unawaited(
          reportError(e, module: 'payroll', operation: 'payout_mark_rejected'),
        ),
      );
      unawaited(
        logAudit(
          module: 'payroll',
          entity: 'payout',
          entityId: run.id,
          action: 'payout',
          summary:
              'Выплата по начислению отмечена: ${run.performerName} · '
              '${moneyText(run.amount)} сом (расход был записан раньше)',
        ),
      );
      return;
    }

    final lock = await _ref
        .read(cashRegisterRepositoryProvider)
        .lockForMoney(
          overrideReason: overrideReason,
          rights: const <String>['payroll.manage'],
        );
    final expense = buildExpenseDoc(
      clinicId: clinic,
      amount: run.amount,
      category: kPayrollExpenseCategory,
      description:
          'Процент: ${run.performerName} · ${run.fromIso} – ${run.toIso}'
          ' · ${run.percent}%',
      method: method,
      day: PaymentsRepository.todayIso(),
      lock: lock,
      payrollRunId: run.id,
      createdBy: uid,
      serverTime: st,
    );
    // Расход выплаты с ДЕТЕРМИНИРОВАННЫМ id — правила требуют именно его
    // (RV-2): по одному начислению возможен ровно один расход. Повтор той же
    // выплаты с другого устройства или после сбоя связи — это правка уже
    // созданного расхода, и правила отклонят пакет целиком, а не создадут
    // второй расход.
    final batch = _db.batch()
      ..set(
        _db.collection('cash_expenses').doc(payoutExpenseId(run.id)),
        expense,
      )
      ..update(
        runRef,
        buildRunPaidUpdate(by: uid, byName: byName, serverTime: st),
      );
    try {
      await awaitWriteConfirmed(
        batch.commit(),
        'выплату',
        kServerAckTimeout,
        // Выплата без связи ушла в очередь, а сервер ПОЗЖЕ её отклонил
        // (смену тем временем закрыли на другом месте). Раньше отказ уходил
        // только в журнал ошибок — без суммы и исполнителя: деньги
        // специалисту выданы, расхода нет, начисление снова «не выплачено»,
        // и при сверке недостачу было не объяснить. Клиника — та, в
        // которой писали (clinic взят выше, до записи).
        payoutRejectedHandler(
          run: run,
          method: method,
          lock: lock,
          clinicId: clinic,
        ),
      );
    } on WriteNotConfirmed {
      unawaited(_auditPayout(run, lock, offline: true));
      rethrow;
    }
    unawaited(_auditPayout(run, lock));
  }

  Future<void> _auditPayout(
    PayoutRun run,
    CashLock lock, {
    bool offline = false,
  }) => logAudit(
    module: 'payroll',
    entity: 'payout',
    entityId: run.id,
    action: 'payout',
    summary:
        'Выплачен процент: ${run.performerName} · ${moneyText(run.amount)} сом'
        '${offline ? ' (без связи, ожидает отправки)' : ''}'
        '${lock.isOverride ? ' · без смены (исключение): ${lock.overrideReason}' : ''}',
    changes: <String, dynamic>{
      'amount': run.amount,
      'shift_id': ?lock.shiftId,
      if (lock.isOverride) 'override_reason': lock.overrideReason,
    },
  );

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

/// Период «Выработки» из уже прочитанных платежей, ставок и начислений.
///
/// Вынесено из [PayrollRepository.forPeriod] чистой функцией, чтобы тест
/// проверял ровно то, что видит экран, а не пересчитывал своим циклом.
/// Выручка без исполнителя считается по тем же правилам, что и выработка
/// (возвращённые чеки не участвуют), чтобы суммы можно было сложить и
/// сверить с отчётом; её часть от оплат долгов идёт отдельно — по ней
/// экран называет причину точно.
PayrollPeriod buildPayrollPeriod({
  required DateRange range,
  required List<Payment> payments,
  required num? Function(String performerId) rateOf,
  Map<String, PayoutRun> runs = const <String, PayoutRun>{},
  bool truncated = false,
}) {
  final un = unassignedRevenue(payments);
  return PayrollPeriod(
    range: range,
    earnings: earningsByPerformer(payments: payments, rateOf: rateOf),
    runs: runs,
    truncated: truncated,
    unassignedRevenue: un.revenue,
    unassignedChecks: un.checks,
    unassignedDebtRevenue: un.debtRevenue,
    unassignedDebtChecks: un.debtChecks,
  );
}

/// Id расхода выплаты по начислению [runId] — один на начисление.
///
/// Тот же формат требуют правила (`cash_expenses` create, ветка
/// `payrollPayout`): расход выплаты с другим id сервер отклонит. Иначе
/// пакетом из N расходов по одному начислению из кассы уходило N сумм.
String payoutExpenseId(String runId) => '${runId}__payout';

/// Обработчик отказа сервера для выплаты процента, ушедшей в очередь без
/// связи (`onRejected` у [awaitWriteConfirmed]).
///
/// След — в журнал ошибок и в журнал действий ([rejectedMoneyWrite]): с
/// суммой, исполнителем, периодом и тем, что делать. Выплату оформляют
/// заново кнопкой «Выплатить» — начисление после отказа снова «не
/// выплачено», — а деньги специалисту второй раз не выдают.
///
/// Раздел журнала — «Выработка и процент» (`payroll`), тот же, что у записи
/// «Выплачен процент … (без связи, ожидает отправки)». Раньше отказ уходил
/// в «Кассу»: с фильтром по разделу выплата в очереди была видна, а её
/// отказ — нет.
///
/// [clinicId] — клиника В МОМЕНТ ЗАПИСИ: отказ приходит позже, когда
/// сотрудник мог уже выйти или переключить клинику.
void Function(Object error) payoutRejectedHandler({
  required PayoutRun run,
  required String method,
  required CashLock lock,
  required String? clinicId,
  RejectedErrorSink report = reportError,
  RejectedAuditSink audit = logAudit,
}) {
  final money = moneyText(run.amount);
  final how = (kPayMethodLabels[method] ?? method).toLowerCase();
  final given = method == kPayCash
      ? 'Наличные из кассы уже выданы'
      : 'Деньги уже перечислены';
  final tail = lock.isOverride
      ? ' · без смены (исключение): ${lock.overrideReason}'
      : '';
  return rejectedMoneyWrite(
    operation: 'payout_rejected',
    entity: 'payout',
    module: 'payroll',
    clinicId: clinicId,
    summary:
        'Выплата процента $money сом · ${run.performerName} · '
        'за ${_isoDmy(run.fromIso)} – ${_isoDmy(run.toIso)} ($how) НЕ '
        'принята сервером после восстановления связи (смену, вероятно, уже '
        'закрыли). $given, а расхода нет, и начисление снова «не '
        'выплачено». Оформите выплату заново в открытой смене кнопкой '
        '«Выплатить»; специалисту деньги второй раз не выдавайте.$tail',
    changes: <String, dynamic>{
      'payroll_run_id': run.id,
      'expense_id': payoutExpenseId(run.id),
      'performer_id': run.performerId,
      'amount': run.amount,
      'method': method,
      'from_iso': run.fromIso,
      'to_iso': run.toIso,
      'shift_id': ?lock.shiftId,
      if (lock.isOverride) 'override_reason': lock.overrideReason,
    },
    report: report,
    audit: audit,
  );
}

/// «2026-08-01» → «01.08.2026»; не дата — как есть.
String _isoDmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(iso);
  return m == null ? iso : '${m[3]}.${m[2]}.${m[1]}';
}
