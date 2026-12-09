import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/temp_rights.dart' show ensureTempRightAllowsMoney;
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/doc_parse.dart';
import '../application/rejected_write.dart';
import '../domain/cash_expense.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_withdrawal.dart';
import '../domain/payment.dart';
import 'cash_docs.dart';
import 'cash_register_repository.dart';

final cashAdjustmentsRepositoryProvider = Provider<CashAdjustmentsRepository>(
  (ref) => CashAdjustmentsRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
  ),
);

/// Внесения и корректировки, оформленные СЕГОДНЯ (по `day`), свежие сверху.
///
/// Без них сводка кассы не видит размен, внесённый в ящик, и при закрытии
/// он выглядел бы излишком.
final todayAdjustmentsProvider = StreamProvider<List<CashAdjustment>>(
  (ref) => ref.watch(cashAdjustmentsRepositoryProvider).watchToday(),
);

/// Корректировки за период с признаком «прочитано не всё».
class AdjustmentsPage {
  const AdjustmentsPage({
    required this.items,
    this.truncated = false,
    this.unreadable = 0,
    this.fromCache = false,
  });

  final List<CashAdjustment> items;
  final bool truncated;
  final int unreadable;
  final bool fromCache;
}

/// Внесения, корректировки и сторно (docs/finance/PLAN.md §2.6).
///
/// ЗАЧЕМ. Раньше размен, внесённый в ящик, выглядел излишком при закрытии,
/// найденную ошибку исправить было нечем, кроме фиктивного возврата с новой
/// продажей, а ошибочный расход навсегда занижал остаток смены. Теперь:
///  * внесение (`deposit`) — наличные в ящик открытой смены, `payments.create`;
///  * корректировка (`correction_in`/`correction_out`) — `cash.adjust`, в
///    открытую смену ИЛИ поправкой закрытой (`target_shift_id`); закрытая
///    смена при этом не меняется, отчёты показывают «скорректировано после
///    закрытия»;
///  * сторно расхода/изъятия — гашение на самом документе (`cash.adjust`):
///    погашенное видно перечёркнутым и выбывает из расчётов.
/// Документы `cash_adjustments` неизменны: правка и удаление закрыты всем.
class CashAdjustmentsRepository {
  CashAdjustmentsRepository(this._db, {CashRegisterRepository? registers})
    : _registers = registers ?? CashRegisterRepository(_db);

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  CollectionReference<Map<String, dynamic>> get _adjustments =>
      _db.collection('cash_adjustments');

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// Внесение наличных в ящик открытой смены (размен). Причина — от
  /// [kDepositReasonMinLength] символов. Без открытой смены — отказ:
  /// исключения «без смены» для внесения правила не допускают.
  Future<CashAdjustment> deposit({
    required num amount,
    required String reason,
  }) async {
    final lock = await _registers.lockForMoney(
      rights: const <String>['payments.create'],
    );
    return _create(
      buildAdjustmentDoc(
        clinicId: _clinic(),
        type: kAdjDeposit,
        amount: amount,
        method: kPayCash,
        reason: reason,
        day: localTodayIso(),
        lock: lock,
        createdBy: _uid,
        serverTime: FieldValue.serverTimestamp(),
      ),
      what: 'внесение',
    );
  }

  /// Корректировка: [type] — [kAdjCorrectionIn] или [kAdjCorrectionOut].
  ///
  /// [targetShift] — закрытая смена, которую поправляют задним числом; без
  /// неё — корректировка открытой смены кассы. Причина — от
  /// [kAdjustmentReasonMinLength] символов. Право — `cash.adjust`.
  ///
  /// Безналичная корректировка ящик не меняет (`affectsDrawer`), но
  /// записывается: так исправляют ошибку в способе оплаты.
  Future<CashAdjustment> correction({
    required String type,
    required num amount,
    required String method,
    required String reason,
    CashShift? targetShift,
  }) async {
    if (type != kAdjCorrectionIn && type != kAdjCorrectionOut) {
      throw const PaymentException('Неизвестный тип корректировки.');
    }
    final clinic = _clinic();
    CashLock? lock;
    if (targetShift == null) {
      lock = await _registers.lockForMoney(
        rights: const <String>['cash.adjust'],
      );
    } else if (!targetShift.isClosed) {
      throw const PaymentException(
        'Поправка задним числом — только для закрытой смены. Открытую смену '
        'исправляют обычной корректировкой.',
      );
    } else {
      // Поправка закрытой смены идёт без замка кассы, но это та же денежная
      // запись: по временному `cash.adjust` за 15 минут до конца срока она
      // не начинается (фаза 5е, ТЗ 5.9).
      ensureTempRightAllowsMoney(const <String>['cash.adjust']);
    }
    return _create(
      buildAdjustmentDoc(
        clinicId: clinic,
        type: type,
        amount: amount,
        method: method,
        reason: reason,
        day: localTodayIso(),
        lock: lock,
        targetShiftId: targetShift?.id,
        targetRegisterId: targetShift?.registerId,
        createdBy: _uid,
        serverTime: FieldValue.serverTimestamp(),
      ),
      what: 'корректировку',
    );
  }

  Future<CashAdjustment> _create(
    Map<String, dynamic> doc, {
    required String what,
  }) async {
    final ref = _adjustments.doc();
    final adj = CashAdjustment.fromMap(<String, dynamic>{...doc, 'id': ref.id});
    // Клиника — та, в которой писали (из самого документа), а не та, что
    // окажется открыта, когда придёт отказ.
    final clinic = doc['clinic_id'] as String?;
    try {
      await awaitWriteConfirmed(
        ref.set(doc),
        what,
        kServerAckTimeout,
        // Внесение или корректировка ушли в очередь без связи, а сервер
        // ПОЗЖЕ их отклонил (смену закрыли на другом месте). Раньше след был
        // только в журнале ошибок — без суммы, — а наличные внесения уже
        // лежали в ящике и при сверке выглядели излишком без объяснения.
        rejectedMoneyWrite(
          operation: 'adjustment_rejected',
          entity: 'cash_adjustment',
          clinicId: clinic,
          summary: rejectedAdjustmentSummary(
            what: adj.isDeposit ? 'Внесение' : adj.typeLabel,
            amount: adj.amount,
            reason: adj.reason,
            deposit: adj.isDeposit,
            methodLabel: adj.isDeposit
                ? null
                : (kPayMethodLabels[adj.method] ?? adj.method),
          ),
          changes: <String, dynamic>{
            'adjustment_id': ref.id,
            'type': adj.type,
            'amount': adj.amount,
            'method': adj.method,
            'reason': adj.reason,
            'shift_id': ?adj.shiftId,
            'target_shift_id': ?adj.targetShiftId,
          },
        ),
      );
    } on WriteNotConfirmed {
      unawaited(_audit(adj, offline: true));
      rethrow;
    }
    unawaited(_audit(adj));
    return adj;
  }

  Future<void> _audit(CashAdjustment a, {bool offline = false}) {
    final tail = offline ? ' (без связи, ожидает отправки)' : '';
    final method = kPayMethodLabels[a.method] ?? a.method;
    final changes = <String, dynamic>{
      'type': a.type,
      'amount': a.amount,
      'method': a.method,
      'reason': a.reason,
      'shift_id': ?a.shiftId,
      'target_shift_id': ?a.targetShiftId,
    };
    if (a.isDeposit) {
      return logAudit(
        module: 'payments',
        entity: 'cash_adjustment',
        entityId: a.id,
        action: 'deposit',
        summary:
            'Внесение в кассу ${moneyText(a.amount)} сом · ${a.reason}$tail',
        changes: changes,
      );
    }
    return logAudit(
      module: 'payments',
      entity: 'cash_adjustment',
      entityId: a.id,
      action: 'adjust',
      summary:
          '${a.typeLabel} ${moneyText(a.amount)} сом · $method'
          '${a.isPostClose ? ' · поправка закрытой смены' : ''} · ${a.reason}$tail',
      changes: changes,
    );
  }

  /// Сторно расхода: гашение на самом документе (право `cash.adjust`,
  /// причина от 10 символов). Погашенный расход остаётся видимым и выбывает
  /// из расчётов; повторно погасить нельзя.
  Future<void> voidExpense(CashExpense e, {required String reason}) => _void(
    'cash_expenses',
    e.id,
    alreadyVoided: e.voided,
    reason: reason,
    entity: 'cash_expense',
    summary: 'Сторно расхода ${moneyText(e.amount)} сом · ${e.category}',
  );

  /// Сторно изъятия — как у расхода.
  Future<void> voidWithdrawal(CashWithdrawal w, {required String reason}) =>
      _void(
        'cash_withdrawals',
        w.id,
        alreadyVoided: w.voided,
        reason: reason,
        entity: 'cash_withdrawal',
        summary:
            'Сторно изъятия ${moneyText(w.amount)} сом'
            '${w.reason == null ? '' : ' · ${w.reason}'}',
      );

  Future<void> _void(
    String collection,
    String id, {
    required bool alreadyVoided,
    required String reason,
    required String entity,
    required String summary,
  }) async {
    // Сторно идёт без замка кассы, но это денежная запись по `cash.adjust`:
    // по временному коду за 15 минут до конца срока она не начинается —
    // запись без связи, дошедшая после срока, была бы отклонена правилами
    // (фаза 5е, ТЗ 5.9). Проверка — до обращения к базе.
    ensureTempRightAllowsMoney(const <String>['cash.adjust']);
    final ref = _db.collection(collection).doc(id);
    if (alreadyVoided) {
      throw const PaymentException(
        'Запись уже погашена — повторное сторно '
        'невозможно.',
      );
    }
    final update = buildVoidUpdate(
      reason: reason,
      by: _uid,
      serverTime: FieldValue.serverTimestamp(),
    );
    await awaitWriteConfirmed(
      ref.update(update),
      'сторно',
      kServerAckTimeout,
      (e) => unawaited(
        reportError(e, module: 'payments', operation: 'void_rejected'),
      ),
    );
    unawaited(
      logAudit(
        module: 'payments',
        entity: entity,
        entityId: ref.id,
        action: 'storno',
        summary: '$summary · ${update['void_reason']}',
        changes: <String, dynamic>{'void_reason': update['void_reason']},
      ),
    );
  }

  // ───────────────────────────────── чтение ─────────────────────────────────

  static List<CashAdjustment> _parse(QuerySnapshot<Map<String, dynamic>> s) {
    final parsed = parseDocs<CashAdjustment>(
      s.docs.map((d) => (id: d.id, data: d.data())),
      CashAdjustment.fromMap,
    );
    return parsed.items..sort((a, b) {
      final ax = a.createdAt, bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return -1;
      if (bx == null) return 1;
      return bx.compareTo(ax);
    });
  }

  Query<Map<String, dynamic>> _todayQuery() => _adjustments
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: localTodayIso());

  /// Живая подписка на сегодняшние внесения и корректировки.
  Stream<List<CashAdjustment>> watchToday() =>
      _todayQuery().snapshots().map(_parse);

  /// Записи за день [dayIso].
  Future<List<CashAdjustment>> forDay(String dayIso) async {
    final snap = await _adjustments
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: dayIso)
        .get();
    return _parse(snap);
  }

  /// Записи, оформленные В смене [shiftId] (`shift_id`).
  Future<List<CashAdjustment>> forShift(String shiftId) async {
    final snap = await _adjustments
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('shift_id', isEqualTo: shiftId)
        .get();
    return _parse(snap);
  }

  /// Поправки ЗАКРЫТОЙ смены [shiftId] после её закрытия
  /// (`target_shift_id`) — то, что отчёты показывают рядом со снимком.
  Future<List<CashAdjustment>> forTargetShift(String shiftId) async {
    final snap = await _adjustments
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('target_shift_id', isEqualTo: shiftId)
        .get();
    return _parse(snap);
  }

  /// Записи за период (по `day`), свежие сверху, с признаком усечения.
  Future<AdjustmentsPage> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _adjustments
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    final parsed = parseDocs<CashAdjustment>(
      docs.map((d) => (id: d.id, data: d.data())),
      CashAdjustment.fromMap,
    );
    return AdjustmentsPage(
      items: parsed.items,
      truncated: truncated,
      unreadable: parsed.unreadable,
      fromCache: snap.metadata.isFromCache,
    );
  }
}
