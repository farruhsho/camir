import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../finance/domain/doc_parse.dart';
import '../../finance/domain/payment_refund.dart';
import '../application/rejected_write.dart';
import '../domain/fiscal.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import '../domain/refund_lines.dart';
import 'cash_docs.dart';
import 'cash_register_repository.dart';

final refundsRepositoryProvider = Provider<RefundsRepository>(
  (ref) => RefundsRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
    kkmOn: () => ref.read(kkmEnabledProvider),
  ),
);

/// Документы возврата, оформленные СЕГОДНЯ (по `refund_day`), свежие сверху.
///
/// Без них частичные возвраты новой схемы на экране кассы не видны вовсе:
/// у частично возвращённого платежа нет `refund_day`, и выборка по платежам
/// его не находит. Двойного учёта с `todayRefundsProvider` нет — см.
/// `refundEventsOf`.
final todayRefundDocsProvider = StreamProvider<List<PaymentRefund>>(
  (ref) => ref.watch(refundsRepositoryProvider).watchToday(),
);

/// Документы возврата за период вместе с признаком «прочитано не всё».
class RefundsPage {
  const RefundsPage({
    required this.items,
    this.truncated = false,
    this.unreadable = 0,
    this.fromCache = false,
  });

  final List<PaymentRefund> items;

  /// Возвратов больше потолка выборки — загружены не все.
  final bool truncated;

  /// Документов, которые не удалось разобрать (на экране — словами).
  final int unreadable;

  final bool fromCache;
}

/// Возвраты по платежам — частичные и полные (коллекция `payment_refunds`,
/// docs/finance/PLAN.md §2.7).
///
/// ЗАЧЕМ. Возврат был только полным и жил статусом на самом платеже: вернуть
/// пациенту часть суммы было нельзя, причина была необязательной, смена —
/// тоже. Теперь возврат — неизменный документ, который пишется ОДНИМ пакетом
/// с правкой платежа (`refunded_amount`, накопленные по способам
/// `refunded_cash/card/transfer`, `last_refund_id`, при полном — статус и
/// день) и, если платёж был по счёту, с правкой счёта (`paid_amount` минус
/// возврат; «оплаченный» счёт с вернувшимся долгом снова «открыт»). Правила
/// сверяют записи через `getAfter`.
///
/// Возврат идёт в ТЕКУЩУЮ открытую смену (или исключением «без смены»),
/// какой бы ни была смена платежа: платёж прошлой, уже закрытой смены и
/// прошлого дня возвращается так же.
class RefundsRepository {
  RefundsRepository(
    this._db, {
    CashRegisterRepository? registers,
    bool Function()? kkmOn,
  }) : _registers = registers ?? CashRegisterRepository(_db),
       _kkmOn = kkmOn ?? _always;

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  /// Модуль «ККМ» клиники — для привязки номера чека возврата.
  final bool Function() _kkmOn;

  static bool _always() => true;

  CollectionReference<Map<String, dynamic>> get _refunds =>
      _db.collection('payment_refunds');
  CollectionReference<Map<String, dynamic>> get _payments =>
      _db.collection('payments');

  static const GetOptions _server = GetOptions(source: Source.server);

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

  /// Идентификатор ПОПЫТКИ возврата — как у платежа: повтор той же попытки
  /// после сбоя связи не создаёт второй возврат.
  String newRefundId() => _refunds.doc().id;

  /// Платёж С СЕРВЕРА.
  ///
  /// Правило сверяет `refunded_amount == прежний + сумма`: по копии из кэша
  /// устройства (без чужого возврата, сделанного минуту назад) пакет был бы
  /// отклонён, а кассир не понял бы почему. Поэтому без связи возврат не
  /// оформляется — с честным объяснением.
  Future<Payment> freshPayment(String paymentId) async {
    try {
      final snap = await _payments.doc(paymentId).get(_server);
      final data = snap.data();
      if (data == null) throw const PaymentException('Платёж не найден.');
      return Payment.fromMap(<String, dynamic>{...data, 'id': snap.id});
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') throw _offline();
      rethrow;
    }
  }

  static PaymentException _offline() => const PaymentException(
    'Нельзя оформить возврат без связи с сервером: нужно знать, сколько по '
    'платежу уже вернули. Проверьте интернет и повторите.',
  );

  /// Все возвраты платежа, по времени оформления.
  Future<List<PaymentRefund>> forPayment(
    String paymentId, {
    bool fromServer = false,
  }) async {
    try {
      final snap = await _refunds
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('payment_id', isEqualTo: paymentId)
          .orderBy('created_at')
          .get(fromServer ? _server : null);
      return snap.docs
          .map(
            (d) => PaymentRefund.fromMap(<String, dynamic>{
              ...d.data(),
              'id': d.id,
            }),
          )
          .toList();
    } on FirebaseException catch (e) {
      if (fromServer && e.code == 'unavailable') throw _offline();
      rethrow;
    }
  }

  /// Сколько по платежу ещё можно вернуть каждым способом — для формы
  /// возврата. `null` — прежние возвраты не сходятся с `refunded_amount`
  /// (часть документов не прочитана): разбивка неизвестна, и форма должна
  /// это сказать, а не подставить догадку.
  Future<({Payment payment, List<PaymentRefund> previous, MethodAmounts? left})>
  refundable(String paymentId) async {
    final payment = await freshPayment(paymentId);
    final previous = await forPayment(paymentId, fromServer: true);
    return (
      payment: payment,
      previous: previous,
      left: refundableByMethod(payment, previous),
    );
  }

  /// Строки прежних возвратов платежа [paymentId] — С СЕРВЕРА, по порядку
  /// оформления: у возврата без строк (суммой) — `null`, у нечитаемых
  /// строк — тоже `null` (какие строки возвращены, неизвестно).
  ///
  /// Нужны окну возврата по строкам (K1): сколько каждой строки уже
  /// вернули. Модель [PaymentRefund] строк не читает — её используют отчёты
  /// и касса, которым строки не нужны.
  Future<PreviousRefundLines> refundedLines(String paymentId) async {
    try {
      final snap = await _refunds
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('payment_id', isEqualTo: paymentId)
          .orderBy('created_at')
          .get(_server);
      return <List<RefundLine>?>[
        for (final d in snap.docs) _linesOf(d.data()['items']),
      ];
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') throw _offline();
      rethrow;
    }
  }

  static List<RefundLine>? _linesOf(Object? raw) {
    if (raw is! List) return null;
    final out = <RefundLine>[];
    for (final e in raw) {
      final l = RefundLine.fromMap(e);
      if (l == null) return null;
      out.add(l);
    }
    return out;
  }

  /// Оформляет возврат по платежу [payment] суммами [amounts] по способам.
  ///
  /// Платёж и прежние возвраты ПЕРЕЧИТЫВАЮТСЯ с сервера (переданный
  /// [payment] нужен лишь как id): лимиты считает домен
  /// (`validateRefund`/`refundableByMethod`) по свежим данным.
  ///
  /// [reason] обязательна (от [kRefundReasonMinLength] символов).
  /// [overrideReason] — возврат при закрытой кассе по праву `cash.override`
  /// (от 10 символов); при открытой смене не используется.
  /// [refundId] — id попытки из [newRefundId] (идемпотентность повтора).
  /// [fiscalNumber] — номер чека возврата ККМ, если он уже есть.
  /// [strictMethods] — возвращать только теми способами, которыми платили.
  /// [lines] — возврат по строкам (K1): какие строки и сколько; сумма строк
  /// обязана равняться [amounts] (иначе — ошибка до записи). `null` —
  /// возврат суммой, как раньше.
  ///
  /// Сверх оставшейся суммы — понятная ошибка домена, до любой записи.
  ///
  /// Платёж по счёту: счёт тоже перечитывается с сервера и правится тем же
  /// пакетом — возврат возвращает долг по счёту.
  Future<PaymentRefund> refund({
    required Payment payment,
    required MethodAmounts amounts,
    required String reason,
    String? overrideReason,
    String? refundId,
    String? fiscalNumber,
    bool strictMethods = true,
    List<RefundLine>? lines,
  }) async {
    final clinic = _clinic();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final rref = _refunds.doc(blankToNull(refundId));

    // Повтор той же попытки: возврат уже оформлен — второй не создаём.
    if (refundId != null) {
      try {
        final snap = await rref.get(_server);
        final data = snap.data();
        if (data != null) {
          return PaymentRefund.fromMap(<String, dynamic>{
            ...data,
            'id': snap.id,
          });
        }
      } on FirebaseException catch (e) {
        if (e.code == 'unavailable') throw _offline();
        rethrow;
      }
    }

    final fresh = await freshPayment(payment.id);
    final previous = await forPayment(payment.id, fromServer: true);
    // Возврат по строкам: строки прежних возвратов — тоже с сервера, а не
    // из окна, прочитавшего их при открытии (ревью фазы 4б: строку,
    // возвращённую за это время на другом месте, возвращали второй раз).
    // Возврат суммой («Цадмир») этого чтения не делает.
    final previousLines = (lines == null || lines.isEmpty)
        ? null
        : await refundedLines(payment.id);
    final invoice = await _freshInvoice(fresh.invoiceId);
    final lock = await _registers.lockForMoney(
      overrideReason: overrideReason,
      fromServer: true,
      rights: const <String>['payments.refund'],
    );
    final day = localTodayIso();
    final write = buildRefundWrite(
      payment: fresh,
      amounts: amounts,
      reason: reason,
      refundId: rref.id,
      lock: lock,
      clinicId: clinic,
      day: day,
      by: uid,
      serverTime: FieldValue.serverTimestamp(),
      previous: previous,
      fiscalNumber: fiscalNumber,
      strictMethods: strictMethods,
      invoice: invoice,
      lines: lines,
      previousLines: previousLines,
    );
    final batch = _db.batch()
      ..set(rref, write.refundDoc)
      ..update(_payments.doc(fresh.id), write.paymentUpdate);
    final invoiceId = write.invoiceId;
    final invoiceUpdate = write.invoiceUpdate;
    if (invoiceId != null && invoiceUpdate != null) {
      batch.update(_db.collection('invoices').doc(invoiceId), invoiceUpdate);
    }
    try {
      await awaitWriteConfirmed(
        batch.commit(),
        'возврат',
        kServerAckTimeout,
        // Возврат ушёл в очередь (связь пропала уже после чтений с
        // сервера), а сервер ПОЗЖЕ его отклонил: деньги пациенту выданы,
        // документа нет. Раньше след был только в журнале ошибок — без
        // суммы и ФИО, — а в журнале действий оставалось «Частичный возврат
        // (без связи, ожидает отправки)». Клиника — та, в которой писали.
        rejectedMoneyWrite(
          operation: 'refund_rejected',
          entity: 'payment_refund',
          clinicId: clinic,
          exitLabel: moneyExitLabel(
            entity: 'payment_refund',
            amount: amounts.total,
            patientName: fresh.patientName,
          ),
          summary: rejectedRefundSummary(
            patientName: fresh.patientName,
            amount: amounts.total,
            reason: reason,
          ),
          changes: <String, dynamic>{
            'payment_id': fresh.id,
            'refund_id': rref.id,
            'amount': amounts.total,
            'shift_id': ?lock.shiftId,
            'invoice_id': ?invoiceId,
            if (lock.isOverride) 'override_reason': lock.overrideReason,
          },
        ),
      );
    } on WriteNotConfirmed {
      unawaited(_audit(fresh, write, lock, rref.id, offline: true));
      rethrow;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // Частая причина — по платежу только что оформили другой возврат или
      // закрыли смену. Перечитываем и говорим словами, что изменилось.
      final again = await freshPayment(payment.id);
      if ((again.refundedAmount ?? 0) != (fresh.refundedAmount ?? 0) ||
          again.status != fresh.status) {
        throw const PaymentException(
          'По этому платежу только что оформили другой возврат — обновите '
          'данные и проверьте, сколько ещё можно вернуть.',
        );
      }
      // Счёт платежа изменился (по нему приняли оплату или вернули другой
      // платёж): paid_amount уже не тот, от которого считали.
      if (invoice != null) {
        final now = await _freshInvoice(invoice.id);
        if (now != null &&
            (now.paidAmount != invoice.paidAmount ||
                now.status != invoice.status)) {
          throw const PaymentException(
            'По счёту этого платежа только что приняли оплату или оформили '
            'другой возврат — обновите данные и повторите возврат.',
          );
        }
      }
      final now = await _registers.lockForMoney(
        overrideReason: overrideReason,
        fromServer: true,
        rights: const <String>['payments.refund'],
      );
      if (now.shiftId != lock.shiftId) {
        throw const PaymentException(
          'Смена кассы сменилась, пока оформлялся возврат — повторите его.',
        );
      }
      rethrow;
    }
    unawaited(_audit(fresh, write, lock, rref.id));
    if (write.invoiceReopens && invoiceId != null) {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'invoice',
          entityId: invoiceId,
          action: 'status_change',
          summary:
              'Счёт снова открыт: по оплате вернули '
              '${moneyText(amounts.total)} сом — долг вернулся',
          changes: <String, dynamic>{
            'refund_id': rref.id,
            'paid_amount': invoiceUpdate?['paid_amount'],
          },
        ),
      );
    }
    return PaymentRefund(
      id: rref.id,
      paymentId: fresh.id,
      amount: amounts.total,
      amounts: amounts,
      reason: reason.trim(),
      refundDay: day,
      clinicId: clinic,
      shiftId: lock.shiftId,
      registerId: lock.registerId,
      createdBy: uid,
      overrideReason: lock.overrideReason,
    );
  }

  /// Отменяет назначения лаборатории [cancels] возвратом [refundId] (K1):
  /// ОДНИМ пакетом, с ожиданием подтверждения сервера.
  ///
  /// Отдельной записью ПОСЛЕ возврата, а не в его пакете: возврат — самый
  /// узкий денежный путь, и отказ по одному назначению (лаборатория взяла
  /// материал секунду назад) не должен отменять возврат денег. Правило
  /// отмены возвратом читает документ возврата после пакета — прежний
  /// возврат годится так же, как возврат этого пакета.
  ///
  /// [reason] — «Возврат оплаты: <причина возврата>» (ровно так сверяют
  /// правила). Без связи — [WriteNotConfirmed]: отмены в очереди и уйдут
  /// сами.
  Future<void> cancelOrdersForRefund({
    required String refundId,
    required String reason,
    required List<({String orderId, int line})> cancels,
  }) async {
    if (cancels.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final st = FieldValue.serverTimestamp();
    final batch = _db.batch();
    for (final c in cancels) {
      batch.update(
        _db.collection('orders').doc(c.orderId),
        buildRefundOrderCancel(
          refundId: refundId,
          line: c.line,
          reason: reason,
          by: uid,
          serverTime: st,
        ),
      );
    }
    await awaitWriteConfirmed(
      batch.commit(),
      'отмену назначений',
      kServerAckTimeout,
      // Отмена из очереди позже отклонена (материал взяли, пока не было
      // связи): след — в журнале ошибок; назначение осталось, решает
      // лаборатория.
      (e) => unawaited(
        reportError(e, module: 'orders', operation: 'refund_cancel_rejected'),
      ),
    );
    unawaited(
      logAudit(
        module: 'orders',
        entity: 'payment_refund',
        entityId: refundId,
        action: 'status_change',
        summary:
            'Отменено назначений возвратом строк: ${cancels.length} · $reason',
        changes: <String, dynamic>{
          'orders': [for (final c in cancels) c.orderId],
          'status': 'cancelled',
        },
      ),
    );
  }

  /// Счёт платежа С СЕРВЕРА (`null` — платёж без счёта): правило счёта
  /// сверяет `paid_amount == прежний − возврат`, и копия из кэша дала бы
  /// отказ.
  Future<Invoice?> _freshInvoice(String? invoiceId) async {
    final id = blankToNull(invoiceId);
    if (id == null) return null;
    try {
      final snap = await _db.collection('invoices').doc(id).get(_server);
      final data = snap.data();
      if (data == null) {
        throw const PaymentException(
          'Платёж был по счёту, но счёт не найден — возврат не оформлен. '
          'Сообщите руководителю.',
        );
      }
      return Invoice.fromMap(<String, dynamic>{...data, 'id': snap.id});
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') throw _offline();
      rethrow;
    }
  }

  Future<void> _audit(
    Payment p,
    RefundWrite w,
    CashLock lock,
    String refundId, {
    bool offline = false,
  }) {
    final amount = w.refundDoc['amount'] as num;
    final parts = <String>[
      for (final m in kPayMethods)
        if (((w.refundDoc['${m}_amount'] as num?) ?? 0) > 0)
          '${kPayMethodLabels[m]} ${moneyText(w.refundDoc['${m}_amount'] as num)}',
    ];
    return logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: p.id,
      action: 'refund',
      summary:
          '${w.full ? 'Возврат платежа полностью' : 'Частичный возврат'}'
          '${offline ? ' (без связи, ожидает отправки)' : ''}: '
          '${p.patientName} · ${moneyText(amount)} из ${moneyText(p.total)} сом'
          '${parts.isEmpty ? '' : ' · ${parts.join(', ')}'}'
          ' · ${w.refundDoc['reason']}'
          '${lock.isOverride ? ' · без смены (исключение): ${lock.overrideReason}' : ''}',
      changes: <String, dynamic>{
        'refund_id': refundId,
        'amount': amount,
        'cash_amount': w.refundDoc['cash_amount'],
        'card_amount': w.refundDoc['card_amount'],
        'transfer_amount': w.refundDoc['transfer_amount'],
        'refunded_amount': w.refundedAfter,
        'reason': w.refundDoc['reason'],
        // Возврат по строкам (K1): какие услуги — в журнал тоже.
        'items': ?w.refundDoc['items'],
        'invoice_id': ?w.invoiceId,
        if (lock.isOverride) 'override_reason': lock.overrideReason,
      },
    );
  }

  /// Привязывает номер чека ККМ к документу возврата — ровно один раз
  /// (правила: пустой до правки, непустой после).
  Future<void> attachFiscalNumber(String refundId, String number) async {
    if (!_kkmOn()) throw const PaymentException(kKkmModuleOffMessage);
    final n = number.trim();
    if (n.isEmpty) throw const PaymentException('Введите номер чека возврата.');
    if (n.length > kFiscalNumberMaxLength) {
      throw PaymentException(
        'Номер чека длиннее $kFiscalNumberMaxLength символов — проверьте, не '
        'попал ли в поле лишний текст.',
      );
    }
    // Чтение — с сервера, запись — с ожиданием подтверждения, как у
    // `PaymentsRepository.attachFiscalNumber`: прямой update() без связи не
    // завершался никогда, и окно ввода номера висело без единого слова.
    final ref = _refunds.doc(refundId);
    final DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await ref.get(_server);
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(kFiscalOfflineMessage);
      }
      rethrow;
    }
    final data = snap.data();
    if (data == null) throw const PaymentException('Возврат не найден.');
    final existing = data['fiscal_number']?.toString().trim() ?? '';
    if (existing.isNotEmpty) {
      throw PaymentException('У возврата уже есть чек № $existing.');
    }
    final summary = 'Привязан чек возврата № $n';
    try {
      await updateConfirmed(ref, <String, dynamic>{
        'fiscal_number': n,
        'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
        'fiscal_attached_at': FieldValue.serverTimestamp(),
      }, what: 'номер чека возврата');
    } on WriteNotConfirmed {
      unawaited(
        _fiscalAudit(refundId, n, '$summary (без связи, ожидает отправки)'),
      );
      rethrow;
    }
    unawaited(_fiscalAudit(refundId, n, summary));
  }

  Future<void> _fiscalAudit(String refundId, String n, String summary) =>
      logAudit(
        module: 'payments',
        entity: 'payment_refund',
        entityId: refundId,
        action: 'fiscalize',
        summary: summary,
        changes: <String, dynamic>{'fiscal_number': n},
      );

  /// Запрос «возвраты, оформленные сегодня» — два равенства, сортировка на
  /// клиенте.
  Query<Map<String, dynamic>> _todayQuery() => _refunds
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('refund_day', isEqualTo: localTodayIso());

  static List<PaymentRefund> _parse(QuerySnapshot<Map<String, dynamic>> s) {
    final items = <PaymentRefund>[
      for (final d in s.docs)
        PaymentRefund.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
    ];
    items.sort((a, b) {
      final ax = a.createdAt, bx = b.createdAt;
      if (ax == null && bx == null) return 0;
      // Неподтверждённый сервером (только что оформленный) — сверху.
      if (ax == null) return -1;
      if (bx == null) return 1;
      return bx.compareTo(ax);
    });
    return items;
  }

  Stream<List<PaymentRefund>> watchToday() =>
      _todayQuery().snapshots().map(_parse);

  /// Возвраты, оформленные в смене [shiftId] (по ссылке).
  Future<List<PaymentRefund>> forShift(String shiftId) async {
    final snap = await _refunds
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('shift_id', isEqualTo: shiftId)
        .get();
    return _parse(snap);
  }

  /// Возвраты, оформленные в периоде (по `refund_day`), свежие сверху, с
  /// честным признаком усечения: берётся на документ больше потолка.
  Future<RefundsPage> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _refunds
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('refund_day', isGreaterThanOrEqualTo: r.fromIso)
        .where('refund_day', isLessThanOrEqualTo: r.toIso)
        .orderBy('refund_day', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    final parsed = parseDocs<PaymentRefund>(
      docs.map((d) => (id: d.id, data: d.data())),
      PaymentRefund.fromMap,
    );
    return RefundsPage(
      items: parsed.items,
      truncated: truncated,
      unreadable: parsed.unreadable,
      fromCache: snap.metadata.isFromCache,
    );
  }
}
