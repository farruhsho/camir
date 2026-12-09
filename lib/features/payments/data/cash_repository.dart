import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../application/rejected_write.dart';
import '../domain/cash_shift.dart';
import '../domain/cash_withdrawal.dart';
import 'cash_docs.dart';
import 'cash_register_repository.dart';
import 'payments_repository.dart';

// Провайдеры смены объявлены рядом с остальными провайдерами кассы
// (application/cash_providers.dart): смену теперь определяет замок кассы, а
// не «смена за сегодня». Имена прежние — экраны и список сброса сессии
// импортируют их отсюда, как и раньше.
export '../application/cash_providers.dart'
    show currentShiftProvider, staleOpenShiftsProvider;

final cashRepositoryProvider = Provider<CashRepository>(
  (ref) => CashRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
  ),
);

/// Изъятия из кассы, оформленные СЕГОДНЯ (по полю `day`), свежие сверху —
/// расход из сегодняшней кассы.
final todayWithdrawalsProvider = StreamProvider<List<CashWithdrawal>>(
  (ref) => ref.watch(cashRepositoryProvider).watchWithdrawalsToday(),
);

/// Смены и изъятия кассы «Цадмир» в **Firestore** (коллекции `cash_shifts`,
/// `cash_withdrawals`). Ключи snake_case. Валюта — KGS «сом». Учёт append-only:
/// смена закрывается (не удаляется), изъятие гасится сторно, но не правится.
///
/// Открытие и закрытие смены теперь живут в [CashRegisterRepository] (замок
/// кассы, пакет «смена + касса», снимок отчёта). Методы [openShift] и
/// [closeShift] здесь — совместимый вход для экранов прежнего вида: они
/// делают то же самое новой схемой.
class CashRepository {
  CashRepository(this._db, {CashRegisterRepository? registers})
    : _registers = registers ?? CashRegisterRepository(_db);

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  CollectionReference<Map<String, dynamic>> get _shifts =>
      _db.collection('cash_shifts');
  CollectionReference<Map<String, dynamic>> get _withdrawals =>
      _db.collection('cash_withdrawals');

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

  /// Открытая смена кассы (по замку) или `null`.
  ///
  /// [fromServer] — минуя локальный кэш: там, где от ответа зависит РЕШЕНИЕ
  /// о записи. При офлайн-персистентности обычный запрос молча отдаёт кэш.
  Future<CashShift?> currentShift({bool fromServer = false}) async =>
      (await _registers.openCash(fromServer: fromServer)).shift;

  /// Открытые смены с днём РАНЬШЕ [todayIso] — забытые незакрытыми.
  ///
  /// Смена у кассы теперь живёт и через полночь, поэтому «вчерашняя
  /// открытая» сама по себе не ошибка; незакрытой считается смена ВНЕ замка
  /// кассы (см. `staleOpenShiftsProvider`). Этот метод оставлен для
  /// совместимости и отдаёт открытые смены прошлых дней, кроме той, что
  /// держит касса.
  Future<List<CashShift>> openShiftsBefore(
    String todayIso, {
    bool fromServer = false,
  }) async {
    final cash = await _registers.openCash(fromServer: fromServer);
    final open = await _registers.openShifts(fromServer: fromServer);
    return <CashShift>[
      for (final s in open)
        if (s.day.compareTo(todayIso) < 0 && s.id != cash.register?.openShiftId)
          s,
    ];
  }

  /// Фактический остаток последней ЗАКРЫТОЙ смены — подсказка остатка на
  /// начало следующей.
  ///
  /// Источник — касса (`last_counted`): его пишет закрытие смены тем же
  /// пакетом, и именно с ним правила сравнивают остаток на начало. Пока
  /// касса не заведена (или не закрыла ни одной смены), подсказка берётся из
  /// последних закрытых смен, как раньше. `null` — пересчёта не было
  /// (это НЕ ноль: остаток вводит кассир).
  Future<num?> lastClosedCountedAmount() async {
    final cash = await _registers.openCash();
    final fromRegister = cash.register?.lastCounted;
    if (fromRegister != null) return fromRegister;
    final snap = await _shifts
        .where('clinic_id', isEqualTo: _clinic())
        .orderBy('day', descending: true)
        .limit(20)
        .get();
    CashShift? last;
    for (final d in snap.docs) {
      final s = CashShift.fromMap({...d.data(), 'id': d.id});
      if (!s.isClosed || s.countedAmount == null) continue;
      final prev = last?.closedAt;
      final cur = s.closedAt;
      if (last == null ||
          (cur != null && (prev == null || cur.isAfter(prev)))) {
        last = s;
      }
    }
    return last?.countedAmount;
  }

  /// Открывает смену (совместимый вход): пакет «смена + замок кассы».
  ///
  /// [reason] обязательна, если остаток на начало расходится с пересчётом
  /// прошлой смены. Новый код — `CashRegisterRepository.openShift`.
  Future<CashShift> openShift(num openingAmount, {String? reason}) =>
      _registers.openShift(opening: openingAmount, reason: reason);

  /// Закрывает смену [shiftId] (совместимый вход).
  ///
  /// Ожидаемый остаток теперь считается ЗАНОВО из всех документов смены,
  /// прочитанных с сервера (`ShiftReport.compute`), и сохраняется снимком;
  /// [expectedAmount] экрана в документ не пишется — он мог быть посчитан
  /// по неполным данным устройства. [fiscalGapCount]/[fiscalGapReason]
  /// больше не нужны: закрытие не зависит от ККМ, пропуски чеков лежат в
  /// снимке. [differenceReason] обязательна при расхождении (от 10
  /// символов); если экран её не передал, а расхождение есть, используется
  /// [fiscalGapReason] — иначе понятный отказ с просьбой объяснить.
  ///
  /// Новый код — `CashRegisterRepository.closeShift`.
  Future<ShiftCloseResult> closeShift(
    String shiftId,
    num countedAmount, {
    num? expectedAmount,
    int fiscalGapCount = 0,
    String? fiscalGapReason,
    String? differenceReason,
  }) => _registers.closeShift(
    shiftId: shiftId,
    counted: countedAmount,
    differenceReason: blankToNull(differenceReason) ?? fiscalGapReason,
  );

  /// Запрос «изъятия за сегодня» — общий для чтения и подписки.
  Query<Map<String, dynamic>> _withdrawalsTodayQuery() => _withdrawals
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: PaymentsRepository.todayIso());

  static List<CashWithdrawal> _parseWithdrawals(
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    final items = snap.docs
        .map((d) => CashWithdrawal.fromMap({...d.data(), 'id': d.id}))
        .toList();
    items.sort((a, b) {
      final ax = a.createdAt;
      final bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return 1;
      if (bx == null) return -1;
      return bx.compareTo(ax);
    });
    return items;
  }

  /// Изъятия из кассы за сегодня (по полю `day`), свежие сверху. Сортировка на
  /// клиенте по времени создания.
  Future<List<CashWithdrawal>> withdrawalsToday() async =>
      _parseWithdrawals(await _withdrawalsTodayQuery().get());

  /// Живая подписка на сегодняшние изъятия.
  Stream<List<CashWithdrawal>> watchWithdrawalsToday() =>
      _withdrawalsTodayQuery().snapshots().map(_parseWithdrawals);

  /// Изъятия смены [shiftId] по ссылке (два равенства — индекс не нужен).
  Future<List<CashWithdrawal>> withdrawalsForShift(String shiftId) async {
    final snap = await _withdrawals
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('shift_id', isEqualTo: shiftId)
        .get();
    return _parseWithdrawals(snap);
  }

  /// Изъятия за период (обе границы включительно).
  Future<List<CashWithdrawal>> withdrawalsForPeriod(DateRange range) async {
    final r = range.normalized();
    final snap = await _withdrawals
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .get();
    return _parseWithdrawals(snap);
  }

  /// Смены за период — источник для отчёта по расхождениям кассы
  /// (`expected_amount` / `difference` и снимок `report` сохраняются при
  /// закрытии смены).
  Future<List<CashShift>> shiftsForPeriod(DateRange range) async {
    final r = range.normalized();
    final snap = await _shifts
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .get();
    return snap.docs
        .map((d) => CashShift.fromMap({...d.data(), 'id': d.id}))
        .toList();
  }

  /// Оформляет изъятие наличных из кассы. [reason] ОБЯЗАТЕЛЬНА (от 3
  /// символов) — правила без неё изъятие не примут. Изъятие штампуется
  /// кассой и открытой сменой; при закрытой кассе — только исключение
  /// [overrideReason] по праву `cash.override`.
  Future<void> withdraw(
    num amount,
    String reason, {
    String? overrideReason,
  }) async {
    final lock = await _registers.lockForMoney(
      overrideReason: overrideReason,
      rights: const <String>['payments.create'],
    );
    final clinic = _clinic();
    final doc = buildWithdrawalDoc(
      clinicId: clinic,
      amount: amount,
      reason: reason,
      day: PaymentsRepository.todayIso(),
      lock: lock,
      createdBy: FirebaseAuth.instance.currentUser?.uid,
      serverTime: FieldValue.serverTimestamp(),
    );
    final r = doc['reason'] as String;
    final tail = lock.isOverride
        ? ' · без смены (исключение): ${lock.overrideReason}'
        : '';
    final DocumentReference<Map<String, dynamic>> ref;
    // При отсутствии связи запись в очереди и уйдёт сама — запись журнала
    // ставится в ту же очередь. Раньше WriteNotConfirmed пролетал мимо
    // logAudit, и денежная операция не оставляла в журнале ни следа.
    final money = formatMoney(amount.toString());
    try {
      ref = await addConfirmed(
        _withdrawals,
        doc,
        what: 'изъятие',
        // Изъятие без связи ушло в очередь, а смену тем временем закрыли на
        // другом месте: сервер отклонит его ПОЗЖЕ. Раньше отказ
        // проглатывался — наличные выданы, записи нет, и в журнале ошибок
        // ни строки. Теперь — в оба журнала, с суммой и тем, что делать.
        onRejected: rejectedMoneyWrite(
          operation: 'withdrawal_rejected',
          entity: 'cash_withdrawal',
          clinicId: clinic,
          summary:
              'Изъятие $money НЕ принято сервером после восстановления связи '
              '(смену, вероятно, уже закрыли) · $r. Наличные выданы, а записи '
              'нет — оформите изъятие заново в открытой смене или объясните '
              'расхождение при сверке.$tail',
          changes: <String, dynamic>{
            'amount': amount,
            'reason': r,
            'shift_id': lock.shiftId,
            if (lock.isOverride) 'override_reason': lock.overrideReason,
          },
        ),
      );
    } on WriteNotConfirmed {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'cash_withdrawal',
          action: lock.isOverride ? 'override' : 'create',
          summary:
              'Изъятие из кассы ${formatMoney(amount.toString())} · $r '
              '(без связи, ожидает отправки)$tail',
        ),
      );
      rethrow;
    }
    // Изъятие — наличные, физически вынутые из ящика. Неподтверждённое
    // изъятие даст недостачу при сверке: деньги ушли, записи на сервере нет.
    await logAudit(
      module: 'payments',
      entity: 'cash_withdrawal',
      entityId: ref.id,
      action: lock.isOverride ? 'override' : 'create',
      summary: 'Изъятие из кассы ${formatMoney(amount.toString())} · $r$tail',
      changes: lock.isOverride
          ? <String, dynamic>{'override_reason': lock.overrideReason}
          : null,
    );
  }
}
