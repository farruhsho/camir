import 'dart:async';
import '../../../core/utils/error_reporter.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/server_ack.dart';
import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/fiscal.dart';
import '../domain/payment.dart';
import 'open_shift.dart';
import '../../../core/constants/period_scan.dart';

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
    String? fiscalNumber,
    String? discountReason,
    String? invoiceId,
  }) async {
    // Те же правила независимо проверяет firestore.rules: клиент даёт понятную
    // ошибку, граница — гарантию.
    final discountError = validateDiscounts(
      items: items,
      reason: discountReason,
    );
    if (discountError != null) throw PaymentException(discountError);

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
    final discountTotal = items.fold<num>(0, (acc, i) => acc + i.discount);
    final day = todayIso();
    // Смена читается ДО записи, и за это время её могут закрыть: правила
    // требуют, чтобы `shift_id` указывал на ОТКРЫТУЮ смену, иначе отказ.
    // Кассир, принимающий деньги ровно в пересменку, получал при этом
    // «недостаточно прав» — прав у него достаточно, просто смена уже другая.
    // Поэтому ниже один повтор с перечитанной сменой (см. _shiftRaceRetry).
    var shiftId = await openShiftId(
      _db,
      clinicId: ClinicScope.current,
      day: day,
    );
    // Деньги принимаются ТОЛЬКО в открытой смене.
    //
    // Платёж без смены не принадлежит ни одной сверке: в сводке открытой
    // смены такие записи засчитываются по старым правилам совместимости, и
    // при двух сменах за день одни и те же деньги могли попасть в ожидание
    // обеих. Как в любой кассе: нет смены — нет операций с деньгами.
    if (shiftId == null) throw const PaymentException(kNoShiftMessage);

    Map<String, dynamic> payload() => <String, dynamic>{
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
      // Номер чека ККМ. Пустой не пишем: отсутствие поля означает «чек не
      // привязан», и это должно отличаться от привязанной пустой строки.
      'fiscal_number': ?_trimmedOrNull(fiscalNumber),
      // Итог до скидок и основание — чтобы отчёт и аудит видели не только
      // конечную сумму, но и то, сколько отдали и почему.
      'gross_total': items.fold<num>(0, (acc, i) => acc + i.gross),
      'discount_reason': ?_trimmedOrNull(discountReason),
      'invoice_id': ?_trimmedOrNull(invoiceId),
      'day': day,
      'shift_id': ?shiftId,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    };

    DocumentReference<Map<String, dynamic>> ref;
    try {
      // addConfirmed, а не `await add()`: Future от add() завершается по
      // подтверждению СЕРВЕРА и без связи не завершается вообще, то есть касса
      // зависала бы с индикатором навсегда, так и не показав предупреждение
      // «не проводите повторно».
      ref = await addConfirmed(
        _col,
        payload(),
        what: 'платёж',
        onRejected: (e) => unawaited(
          reportError(e, module: 'payments', operation: 'create_rejected'),
        ),
      );
    } on WriteNotConfirmed {
      // Платёж в очереди и уйдёт сам — запись журнала должна уйти следом.
      // Раньше исключение пролетало мимо logAudit, и операция, которую
      // система обещала провести, не оставляла в журнале ни следа.
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'payment',
          action: 'create',
          summary:
              'Проведён платёж (без связи, ожидает отправки): $name · '
              '${formatMoney(total.toString())}',
        ),
      );
      rethrow;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // Клиника в режиме «только просмотр» или приостановлена: отказ — из-за
      // оплаты платформы, а не из-за смены. Перечитывать смену и повторять
      // бессмысленно, а сообщение должно назвать настоящую причину
      // (friendlyError знает уровень доступа клиники).
      final level = ClinicScope.accessLevel;
      if (level == ClinicAccessLevel.readOnly ||
          level == ClinicAccessLevel.suspended) {
        rethrow;
      }
      // Единственная штатная причина отказа здесь — смена закрылась между
      // чтением и записью. Перечитываем С СЕРВЕРА (кэш показал бы прежнюю,
      // уже закрытую) и повторяем ОДИН раз: платёж принадлежит той смене,
      // которая открыта сейчас. Если смены нет вовсе, он пишется без неё —
      // правила это разрешают, а сводка относит такие записи к текущему
      // срезу.
      final fresh = await openShiftId(
        _db,
        clinicId: ClinicScope.current,
        day: day,
        fromServer: true,
      );
      if (fresh == shiftId) rethrow;
      // Смену закрыли, а новую ещё не открыли — платёж принимать некуда.
      if (fresh == null) throw const PaymentException(kNoShiftMessage);
      shiftId = fresh;
      ref = await addConfirmed(
        _col,
        payload(),
        what: 'платёж',
        onRejected: (e) => unawaited(
          reportError(e, module: 'payments', operation: 'create_rejected'),
        ),
      );
    }
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: ref.id,
      action: 'create',
      summary:
          'Проведён платёж: $name · ${formatMoney(total.toString())} · '
          '${kPayMethodLabels[effectiveMethod] ?? effectiveMethod}',
      // Скидка попадает в журнал отдельной записью: сумма чека сама по себе
      // не показывает, что часть денег не взяли и по какому основанию.
      changes: discountTotal > 0
          ? <String, dynamic>{
              'discount': discountTotal,
              'discount_reason': discountReason?.trim(),
            }
          : null,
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
  /// лексикографически. Порядок `orderBy` обязан начинаться с поля диапазона
  /// (`day`), иначе Firestore отклонит запрос.
  ///
  /// ИНДЕКСУ ВАЖНЫ НАПРАВЛЕНИЯ. Здесь оба `orderBy` идут DESC, поэтому нужен
  /// индекс `(clinic_id ASC, day DESC, created_at DESC)` — объявленный ранее
  /// `(clinic_id, day ASC, created_at DESC)` этот запрос НЕ обслуживает:
  /// Firestore применяет индекс, только если направления совпадают целиком
  /// либо обращены целиком. Комментарий на этом месте годами утверждал, что
  /// «новых индексов не требуется», и отчёт за период с выработкой не
  /// открылись бы в проде вовсе.
  Future<List<Payment>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .orderBy('created_at', descending: true)
        .limit(limit)
        .get();
    return _parse(snap);
  }

  /// Возвраты, ОФОРМЛЕННЫЕ в периоде (по `refund_day`). Отдельная выборка:
  /// платёж могли провести в прошлом месяце, а вернуть в этом — деньги ушли из
  /// кассы текущего периода.
  Future<List<Payment>> refundsForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('refund_day', isGreaterThanOrEqualTo: r.fromIso)
        .where('refund_day', isLessThanOrEqualTo: r.toIso)
        .orderBy('refund_day', descending: true)
        .limit(limit)
        .get();
    return _parseRefunds(snap);
  }

  /// Оформляет возврат: переводит платёж в [kPayRefunded] со временем, днём
  /// возврата (`refund_day` — для дневного отчёта) и причиной. Не удаляет
  /// запись (учёт append-only). Двойной возврат отсекается правилами
  /// (update разрешён только из статуса `paid`).
  Future<void> refund(
    String id, {
    String? reason,
    String? fiscalRefundNumber,
  }) async {
    final r = reason?.trim();
    final hasReason = r != null && r.isNotEmpty;
    // Смена, из ящика которой отдают деньги. Без неё возврат относился к смене
    // ПЛАТЕЖА и выпадал из сверки той, в которой наличные реально ушли.
    final refundShift = await openShiftId(
      _db,
      clinicId: ClinicScope.current,
      day: todayIso(),
    );
    // При отсутствии связи запись в очереди и уйдёт сама — запись журнала
    // ставится в ту же очередь. Раньше WriteNotConfirmed пролетал мимо
    // logAudit, и денежная операция не оставляла в журнале ни следа.
    try {
      await updateConfirmed(
        _col.doc(id),
        <String, dynamic>{
          'refund_shift_id': ?refundShift,
          'status': kPayRefunded,
          'refunded_at': FieldValue.serverTimestamp(),
          'refunded_by': FirebaseAuth.instance.currentUser?.uid,
          'refund_day': todayIso(),
          if (hasReason) 'refund_reason': r,
          // Возврат на ККМ — отдельная операция со своим чеком.
          'fiscal_refund_number': ?_trimmedOrNull(fiscalRefundNumber),
        },
        what: 'возврат',
        onRejected: (e) => unawaited(
          reportError(e, module: 'payments', operation: 'refund_rejected'),
        ),
      );
    } on WriteNotConfirmed {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'payment',
          entityId: id,
          action: 'refund',
          summary: 'Оформлен возврат (без связи, ожидает отправки)',
        ),
      );
      rethrow;
    }
    // Возврат — те же деньги, только в другую сторону: неподтверждённый
    // возврат так же нельзя выдавать за состоявшийся.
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

  /// Привязывает номер чека ККМ к уже проведённому платежу.
  ///
  /// Зачем отдельная операция, если номер вводится при оплате: ККМ ломается,
  /// интернет пропадает, кассир торопится. Требовать номер В МОМЕНТ платежа
  /// значит останавливать кассу вместе с кассовым аппаратом — а это гарантия
  /// того, что систему начнут обходить.
  ///
  /// Привязать можно РОВНО ОДИН РАЗ: у платежа, где номер уже стоит, метод
  /// откажет (и то же самое независимо проверяют правила Firestore). Иначе
  /// номер можно было бы переписать задним числом, и учёт фискализации стал бы
  /// декоративным.
  Future<void> attachFiscalNumber(String id, String number) async {
    final n = number.trim();
    if (n.isEmpty) {
      throw const PaymentException('Введите номер чека ККМ.');
    }
    if (n.length > kFiscalNumberMaxLength) {
      throw PaymentException(
        'Номер чека длиннее $kFiscalNumberMaxLength символов — '
        'проверьте, не попал ли в поле лишний текст.',
      );
    }
    final snap = await _col.doc(id).get();
    if (!snap.exists) {
      throw const PaymentException('Платёж не найден.');
    }
    final existing = snap.data()?['fiscal_number']?.toString().trim() ?? '';
    if (existing.isNotEmpty) {
      throw PaymentException(
        'У платежа уже есть чек № $existing. Переписать номер нельзя — '
        'если он ошибочный, оформите возврат и проведите платёж заново.',
      );
    }
    await _col.doc(id).update(<String, dynamic>{
      'fiscal_number': n,
      'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
      'fiscal_attached_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: id,
      action: 'fiscalize',
      summary: 'Привязан чек ККМ № $n',
      changes: <String, dynamic>{'fiscal_number': n},
    );
  }

  /// Привязывает номер чека ВОЗВРАТА к уже возвращённому платежу.
  /// Правила те же, что и у [attachFiscalNumber]: один раз и без перезаписи.
  Future<void> attachFiscalRefundNumber(String id, String number) async {
    final n = number.trim();
    if (n.isEmpty) {
      throw const PaymentException('Введите номер чека возврата.');
    }
    final snap = await _col.doc(id).get();
    if (!snap.exists) {
      throw const PaymentException('Платёж не найден.');
    }
    final data = snap.data() ?? const <String, dynamic>{};
    if (data['status']?.toString() != kPayRefunded) {
      throw const PaymentException(
        'Чек возврата привязывается только к возвращённому платежу.',
      );
    }
    final existing = data['fiscal_refund_number']?.toString().trim() ?? '';
    if (existing.isNotEmpty) {
      throw PaymentException('У возврата уже есть чек № $existing.');
    }
    await _col.doc(id).update(<String, dynamic>{
      'fiscal_refund_number': n,
      'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
      'fiscal_attached_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: id,
      action: 'fiscalize',
      summary: 'Привязан чек возврата № $n',
      changes: <String, dynamic>{'fiscal_refund_number': n},
    );
  }

  /// Пустая строка — это «не заполнено», а не значение.
  static String? _trimmedOrNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка проведения платежа с уже готовым для показа русским текстом
/// (`toString()` возвращает сообщение как есть, поэтому [friendlyError] отдаёт
/// его без технических префиксов).
/// Текст отказа при попытке провести деньги без открытой смены.
const String kNoShiftMessage =
    'Смена не открыта — откройте смену в кассе, чтобы принимать и выдавать '
    'деньги.';

class PaymentException implements Exception {
  const PaymentException(this.message);

  final String message;

  @override
  String toString() => message;
}
