import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/payment.dart';
import 'open_shift.dart';

final paymentsRepositoryProvider = Provider<PaymentsRepository>(
  (ref) => PaymentsRepository(FirebaseFirestore.instance),
);

/// Платежи, СОЗДАННЫЕ сегодня (свежие сверху) — приход в кассу за день + список.
/// Живая подписка: касса и регистратура работают параллельно, и платёж,
/// проведённый на другом рабочем месте, должен появляться сам.
final todayPaymentsProvider = StreamProvider<List<Payment>>(
  (ref) => ref.watch(paymentsRepositoryProvider).watchToday(),
);

/// Возвраты, оформленные СЕГОДНЯ (по `refund_day`) — расход из кассы за день.
/// Отдельно от [todayPaymentsProvider], т.к. платёж могли создать вчера, а
/// вернуть сегодня — деньги ушли из сегодняшней кассы.
final todayRefundsProvider = StreamProvider<List<Payment>>(
  (ref) => ref.watch(paymentsRepositoryProvider).watchRefundsToday(),
);

/// Касса «Цадмир» в **Firestore** (коллекция `payments`) — без бэкенда, клиент
/// пишет/читает напрямую. Ключи snake_case. Валюта — KGS «сом». Возврат — это
/// смена статуса на [kPayRefunded] (учёт append-only, дневной отчёт сходится).
class PaymentsRepository {
  PaymentsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('payments');

  /// Сегодняшний день `YYYY-MM-DD` (для дешёвого запроса «за сегодня»).
  static String todayIso() {
    final n = DateTime.now();
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  /// Проводит платёж. [items] не должен быть пустым (проверяет форма). `total`
  /// считается на сервере из строк — клиентское значение не принимаем.
  ///
  /// [splits] — необязательная разбивка суммы по способам оплаты (ключи
  /// [kPayCash]/[kPayCard]/[kPayTransfer], нулевые записи игнорируются). Когда
  /// заданы ≥2 ненулевых способа — сумма разбивки обязана совпасть с итогом
  /// (иначе бросается понятная ошибка), платёж помечается [kPayMixed] и `splits`
  /// сохраняется. Если [splits] пуст/`null` или сводится к одному способу —
  /// поведение прежнее (одиночный [method] без `splits`), поэтому существующие
  /// вызовы (регистратура и др.) не ломаются.
  Future<Payment> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    required String method,
    Map<String, num>? splits,
    String? note,
  }) async {
    final total = items.fold<num>(0, (acc, i) => acc + i.subtotal);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();

    // Нормализуем разбивку: только ненулевые способы.
    final nonZero = <String, num>{
      if (splits != null)
        for (final e in splits.entries)
          if (e.value != 0) e.key: e.value,
    };
    var effectiveMethod = method;
    Map<String, num>? storedSplits;
    if (nonZero.length > 1) {
      final sum = nonZero.values.fold<num>(0, (a, b) => a + b);
      if (!sameMoney(sum, total)) {
        throw PaymentException(
          'Сумма по способам оплаты (${formatMoney(sum.toString())}) '
          'не совпадает с итогом (${formatMoney(total.toString())}).',
        );
      }
      effectiveMethod = kPayMixed;
      storedSplits = nonZero;
    } else if (nonZero.length == 1) {
      // Свёлся к одному способу — сохраняем как обычный одиночный платёж.
      effectiveMethod = nonZero.keys.first;
    }

    // Платёж штампуется сменой, в которую он попал: за день с двумя сменами
    // без этого вторая сверка подхватывала бы выручку первой.
    final day = todayIso();
    final shiftId = await openShiftId(
      _db,
      clinicId: ClinicScope.current,
      day: day,
    );

    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
      'patient_name': name,
      if (mrn != null && mrn.isNotEmpty) 'mrn': mrn,
      if (visitId != null && visitId.isNotEmpty) 'visit_id': visitId,
      'items': items.map((i) => i.toMap()).toList(),
      'total': total,
      'method': effectiveMethod,
      'splits': ?storedSplits,
      'status': kPayPaid,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      'day': day,
      'shift_id': ?shiftId,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: ref.id,
      action: 'create',
      summary:
          'Проведён платёж: $name · ${formatMoney(total.toString())} · '
          '${kPayMethodLabels[effectiveMethod] ?? effectiveMethod}',
    );
    final doc = await ref.get();
    return Payment.fromMap({...?doc.data(), 'id': doc.id});
  }

  /// Запрос «платежи за сегодня» (свежие сверху). Требует составной индекс
  /// (day ASC, created_at DESC) — см. firestore.indexes.json.
  Query<Map<String, dynamic>> _todayQuery() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: todayIso())
      .orderBy('created_at', descending: true);

  /// Запрос «возвраты, оформленные сегодня» (по полю `refund_day`).
  /// Single-field запрос (авто-индекс), сортировка — на клиенте.
  Query<Map<String, dynamic>> _refundsTodayQuery() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('refund_day', isEqualTo: todayIso());

  static List<Payment> _parse(QuerySnapshot<Map<String, dynamic>> snap) =>
      snap.docs.map((d) => Payment.fromMap({...d.data(), 'id': d.id})).toList();

  static List<Payment> _parseRefunds(QuerySnapshot<Map<String, dynamic>> snap) {
    final items = _parse(snap);
    items.sort((a, b) {
      final ax = a.refundedAt;
      final bx = b.refundedAt;
      if (ax == null && bx == null) return 0;
      if (ax == null) return 1;
      if (bx == null) return -1;
      return bx.compareTo(ax);
    });
    return items;
  }

  /// Платежи за сегодня, свежие сверху.
  Future<List<Payment>> listToday() async => _parse(await _todayQuery().get());

  /// Живая подписка на платежи за сегодня — тот же запрос, что [listToday].
  Stream<List<Payment>> watchToday() => _todayQuery().snapshots().map(_parse);

  /// Возвраты, оформленные СЕГОДНЯ (по полю `refund_day`).
  Future<List<Payment>> refundsToday() async =>
      _parseRefunds(await _refundsTodayQuery().get());

  /// Живая подписка на сегодняшние возвраты.
  Stream<List<Payment>> watchRefundsToday() =>
      _refundsTodayQuery().snapshots().map(_parseRefunds);

  /// Платежи, СОЗДАННЫЕ в периоде [range] (обе границы включительно).
  ///
  /// Диапазон строится по строковому полю `day` — ISO-даты сортируются
  /// лексикографически. Составной индекс `(clinic_id, day, created_at DESC)`
  /// уже есть, поэтому новых индексов не требуется; порядок `orderBy` обязан
  /// начинаться с поля диапазона (`day`), иначе Firestore отклонит запрос.
  Future<List<Payment>> listForPeriod(DateRange range) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .orderBy('created_at', descending: true)
        .get();
    return _parse(snap);
  }

  /// Возвраты, ОФОРМЛЕННЫЕ в периоде (по `refund_day`). Отдельная выборка:
  /// платёж могли провести в прошлом месяце, а вернуть в этом — деньги ушли из
  /// кассы текущего периода.
  Future<List<Payment>> refundsForPeriod(DateRange range) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('refund_day', isGreaterThanOrEqualTo: r.fromIso)
        .where('refund_day', isLessThanOrEqualTo: r.toIso)
        .orderBy('refund_day', descending: true)
        .get();
    return _parseRefunds(snap);
  }

  /// Оформляет возврат: переводит платёж в [kPayRefunded] со временем, днём
  /// возврата (`refund_day` — для дневного отчёта) и причиной. Не удаляет
  /// запись (учёт append-only). Двойной возврат отсекается правилами
  /// (update разрешён только из статуса `paid`).
  Future<void> refund(String id, {String? reason}) async {
    final r = reason?.trim();
    final hasReason = r != null && r.isNotEmpty;
    await _col.doc(id).update(<String, dynamic>{
      'status': kPayRefunded,
      'refunded_at': FieldValue.serverTimestamp(),
      'refunded_by': FirebaseAuth.instance.currentUser?.uid,
      'refund_day': todayIso(),
      if (hasReason) 'refund_reason': r,
    });
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: id,
      action: 'refund',
      summary: hasReason
          ? 'Оформлен возврат платежа: $r'
          : 'Оформлен возврат платежа',
      changes: hasReason ? <String, dynamic>{'refund_reason': r} : null,
    );
  }
}

/// Ошибка проведения платежа с уже готовым для показа русским текстом
/// (`toString()` возвращает сообщение как есть, поэтому [friendlyError] отдаёт
/// его без технических префиксов).
class PaymentException implements Exception {
  const PaymentException(this.message);

  final String message;

  @override
  String toString() => message;
}
