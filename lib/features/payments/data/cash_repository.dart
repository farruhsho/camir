import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/cash_shift.dart';
import '../domain/fiscal.dart';
import '../domain/cash_withdrawal.dart';
import 'open_shift.dart';
import 'payments_repository.dart';
import '../../../core/utils/server_ack.dart';

final cashRepositoryProvider = Provider<CashRepository>(
  (ref) => CashRepository(FirebaseFirestore.instance),
);

/// Открытая смена за сегодня (или null, если смена ещё не открыта / уже
/// закрыта). Живая подписка: смену могли открыть/закрыть на другом рабочем
/// месте, а от неё зависит весь расчёт «В кассе».
final currentShiftProvider = StreamProvider<CashShift?>(
  (ref) => ref.watch(cashRepositoryProvider).watchCurrentShift(),
);

/// Изъятия из кассы, оформленные СЕГОДНЯ (по полю `day`), свежие сверху —
/// расход из сегодняшней кассы.
final todayWithdrawalsProvider = StreamProvider<List<CashWithdrawal>>(
  (ref) => ref.watch(cashRepositoryProvider).watchWithdrawalsToday(),
);

/// Смены и изъятия кассы «Цадмир» в **Firestore** (коллекции `cash_shifts`,
/// `cash_withdrawals`). Ключи snake_case. Валюта — KGS «сом». Учёт append-only:
/// смена закрывается (не удаляется), изъятие править нельзя. Дневной день
/// (`day`) берём из [PaymentsRepository.todayIso] — единый формат по всей кассе.
class CashRepository {
  CashRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _shifts =>
      _db.collection('cash_shifts');
  CollectionReference<Map<String, dynamic>> get _withdrawals =>
      _db.collection('cash_withdrawals');

  /// Запрос «смены за сегодня» — общий для чтения и подписки.
  Query<Map<String, dynamic>> _shiftsTodayQuery() => _shifts
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: PaymentsRepository.todayIso());

  static CashShift? _openShift(QuerySnapshot<Map<String, dynamic>> snap) {
    for (final d in snap.docs) {
      final s = CashShift.fromMap({...d.data(), 'id': d.id});
      if (s.isOpen) return s;
    }
    return null;
  }

  /// Открытая смена за сегодня или null. Запрос по `clinic_id` + `day`, выбор
  /// открытой — на клиенте (за день их единицы, обычно одна).
  /// Открытая смена сегодня.
  ///
  /// [fromServer] заставляет прочитать С СЕРВЕРА, минуя локальный кэш. Нужно
  /// там, где от ответа зависит РЕШЕНИЕ о записи: при включённой
  /// офлайн-персистентности обычный запрос молча отдаёт кэш, и проверка
  /// «смена уже открыта» на устройстве без связи проходила, хотя коллега смену
  /// уже открыл. Для показа на экране кэш, наоборот, уместен — он не врёт, он
  /// просто чуть устарел.
  Future<CashShift?> currentShift({bool fromServer = false}) async =>
      _openShift(
        await _shiftsTodayQuery().get(
          fromServer ? const GetOptions(source: Source.server) : null,
        ),
      );

  /// Живая подписка на открытую смену.
  Stream<CashShift?> watchCurrentShift() =>
      _shiftsTodayQuery().snapshots().map(_openShift);

  /// Фактический остаток последней ЗАКРЫТОЙ смены за сегодня — предлагается как
  /// начальный остаток следующей смены.
  ///
  /// Без этого касса рвалась: `opening_amount` новой смены вводили руками и
  /// никак не связывали с `counted_amount` предыдущей, поэтому сквозная
  /// непрерывность наличных не гарантировалась. Возвращает `null`, если
  /// закрытых смен за день нет (первая смена — остаток вводит кассир).
  Future<num?> lastClosedCountedAmount() async {
    final snap = await _shifts
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: PaymentsRepository.todayIso())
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

  /// Открывает смену на сегодня с начальным остатком [openingAmount].
  /// Защита от повторного открытия: если открытая смена уже есть — бросает
  /// (экран этого не допускает, но защищаемся и на уровне репозитория).
  Future<CashShift> openShift(num openingAmount) async {
    // Проверка «смена уже открыта» читается С СЕРВЕРА, а не из кэша. При
    // включённой офлайн-персистентности обычный запрос молча отдаёт локальную
    // копию, поэтому кассир без связи не видел смену, открытую коллегой, и
    // открывал вторую: дальше платежи расходились по двум сменам, и ни одна
    // сверка не сходилась.
    final existing = await currentShift(fromServer: true);
    if (existing != null) {
      throw StateError('Смена уже открыта');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _shifts.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'day': PaymentsRepository.todayIso(),
      'opening_amount': openingAmount,
      'status': kShiftOpen,
      'opened_by': uid,
      'opened_at': FieldValue.serverTimestamp(),
    });
    // Открытие смены — основание для всей дневной сверки. Неподтверждённая
    // смена существует только на этом устройстве, и платежи, которые к ней
    // привяжутся, на сервере окажутся без смены.
    await awaitServerAck(ref, what: 'открытие смены');
    await logAudit(
      module: 'payments',
      entity: 'cash_shift',
      entityId: ref.id,
      action: 'create',
      summary:
          'Открыта смена · остаток на начало '
          '${formatMoney(openingAmount.toString())}',
    );
    final doc = await ref.get();
    return CashShift.fromMap({...?doc.data(), 'id': doc.id});
  }

  /// Закрывает смену [shiftId], фиксируя фактически пересчитанную сумму
  /// [countedAmount] и ОЖИДАВШУЮСЯ [expectedAmount] (`CashSummary.inDrawer` на
  /// момент закрытия). Начальный остаток/день/автор открытия не меняются
  /// (гарантируется и правилами Firestore).
  ///
  /// Расхождение сохраняется полем `difference` (факт − ожидание): раньше оно
  /// существовало только как текст всплывающего сообщения, поэтому свести
  /// недостачи по кассирам за период было невозможно.
  Future<void> closeShift(
    String shiftId,
    num countedAmount, {
    required num expectedAmount,
    int fiscalGapCount = 0,
    String? fiscalGapReason,
  }) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final difference = countedAmount - expectedAmount;
    // Разрыв фискализации не запирает смену, но и не проходит молча: без
    // объяснения закрыть нельзя. Кассир не может уйти с открытой сменой —
    // следующая откроется поверх и сверка развалится, — поэтому выход есть,
    // но он оставляет след.
    if (fiscalGapCount > 0 && !isValidFiscalGapReason(fiscalGapReason)) {
      throw const PaymentException(
        'В смене есть платежи без номера чека ККМ. Привяжите чеки или '
        'опишите причину — она останется в журнале смены.',
      );
    }
    await _shifts.doc(shiftId).update(<String, dynamic>{
      'status': kShiftClosed,
      'counted_amount': countedAmount,
      'expected_amount': expectedAmount,
      'difference': difference,
      'closed_by': uid,
      'closed_at': FieldValue.serverTimestamp(),
      if (fiscalGapCount > 0) 'fiscal_gap_count': fiscalGapCount,
      if (fiscalGapCount > 0) 'fiscal_gap_reason': fiscalGapReason!.trim(),
    });
    // Закрытие фиксирует недостачу или излишек. Неподтверждённое закрытие
    // оставляет смену открытой на сервере, а кассир уже ушёл, посчитав день
    // закрытым.
    await awaitServerAck(_shifts.doc(shiftId), what: 'закрытие смены');
    final diffLabel = difference == 0
        ? 'касса сходится'
        : difference > 0
        ? 'излишек ${formatMoney(difference.toString())}'
        : 'недостача ${formatMoney(difference.abs().toString())}';
    await logAudit(
      module: 'payments',
      entity: 'cash_shift',
      entityId: shiftId,
      action: 'status_change',
      summary:
          'Закрыта смена · по факту '
          '${formatMoney(countedAmount.toString())} · $diffLabel'
          '${fiscalGapCount > 0 ? ' · без чека ККМ: $fiscalGapCount' : ''}',
      changes: <String, dynamic>{
        'counted_amount': countedAmount,
        'expected_amount': expectedAmount,
        'difference': difference,
        if (fiscalGapCount > 0) 'fiscal_gap_count': fiscalGapCount,
        if (fiscalGapCount > 0) 'fiscal_gap_reason': fiscalGapReason?.trim(),
      },
    );
  }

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
  /// (`expected_amount` / `difference` сохраняются при закрытии смены).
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

  /// Оформляет изъятие (расход) наличных из кассы. [reason] обязательна на
  /// уровне экрана; пустую строку не сохраняем. Изъятие штампуется `shift_id`
  /// открытой смены, чтобы за день с двумя сменами каждая сводилась отдельно.
  Future<void> withdraw(num amount, String reason) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final r = reason.trim();
    final day = PaymentsRepository.todayIso();
    final shiftId = await openShiftId(
      _db,
      clinicId: ClinicScope.current,
      day: day,
    );
    final ref = await _withdrawals.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'amount': amount,
      if (r.isNotEmpty) 'reason': r,
      'day': day,
      'shift_id': ?shiftId,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    // Изъятие — наличные, физически вынутые из ящика. Неподтверждённое
    // изъятие даст недостачу при сверке: деньги ушли, записи на сервере нет.
    await awaitServerAck(ref, what: 'изъятие');
    await logAudit(
      module: 'payments',
      entity: 'cash_withdrawal',
      entityId: ref.id,
      action: 'create',
      summary: r.isEmpty
          ? 'Изъятие из кассы ${formatMoney(amount.toString())}'
          : 'Изъятие из кассы ${formatMoney(amount.toString())} · $r',
    );
  }
}
