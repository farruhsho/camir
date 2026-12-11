import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/unconfirmed_money.dart' show tagMoneyHandler;
import '../application/rejected_write.dart' show moneyExitLabel;
import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'cash_docs.dart';
import 'cash_register_repository.dart';
import 'payments_repository.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/auth/platform_med_access.dart';

final invoicesRepositoryProvider = Provider<InvoicesRepository>(
  (ref) => InvoicesRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
  ),
);

/// Незакрытые счета вместе с остатками — экран задолженностей.
final debtsProvider = FutureProvider<DebtsReport>(
  (ref) => ref.watch(invoicesRepositoryProvider).outstanding(),
);

/// Долги вместе с признаками того, что просмотрено не всё.
///
/// ЗАЧЕМ ПРИЗНАКИ. Обе выборки экрана долгов ограничены потолком, и раньше
/// упор в него нигде не отмечался: экран писал «Задолженностей нет.» и
/// занижал «Всего должны», не зная, что дочитал не до конца. То же без
/// связи: `get()` молча отвечает из кэша устройства, и пустой кэш выглядел
/// как «долгов нет».
class DebtsReport {
  const DebtsReport({
    required this.items,
    this.openTruncated = false,
    this.refundsTruncated = false,
    this.fromCache = false,
  });

  /// Долги, самые старые сверху (см. [outstandingDebts]).
  final List<InvoiceBalance> items;

  /// Открытых счетов больше потолка выборки — загружены не все.
  final bool openTruncated;

  /// Возвратов по счетам больше потолка — часть оплаченных счетов, по которым
  /// деньги вернули, не проверена, и их долги могут не показываться.
  final bool refundsTruncated;

  /// Хотя бы часть ответа пришла из кэша устройства, а не с сервера.
  final bool fromCache;
}

/// Счета — что оказано и сколько должны.
///
/// Отдельная коллекция, а не поле платежа: платёж это факт получения денег, на
/// нём держится сверка кассы. Частичная оплата разводит оказанное и полученное,
/// и выразить долг через платёж значило бы либо записать в кассу деньги,
/// которых в ящике нет, либо потерять факт оказания услуги.
class InvoicesRepository {
  InvoicesRepository(this._db, {CashRegisterRepository? registers})
    : _registers = registers ?? CashRegisterRepository(_db);

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('invoices');

  /// Выставляет счёт. Оплата проводится отдельно — счёт сам по себе денег в
  /// кассу не приносит и в выручку не попадает.
  ///
  /// Счёт с ценой выставляется только при открытой смене кассы — по тем же
  /// правилам, что платёж (`register_id` + `shift_id`), либо как исключение
  /// [overrideReason] по праву `cash.override`. Иначе долг заводили бы в
  /// обход кассы, и выручка по оказанию появлялась бы вне любой смены.
  Future<Invoice> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    String? discountReason,
    String? note,
    String? overrideReason,
  }) async {
    if (items.isEmpty) {
      throw const PaymentException('Счёт без услуг выставить нельзя.');
    }
    final discountError = validateDiscounts(
      items: items,
      reason: discountReason,
    );
    if (discountError != null) throw PaymentException(discountError);

    final total = items.fold<num>(0, (s, i) => s + i.subtotal);
    if (total <= 0) {
      throw const PaymentException('Сумма счёта должна быть больше нуля.');
    }
    final clinic = ClinicScope.current;
    if (clinic == null || clinic.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    final lock = await _registers.lockForMoney(
      overrideReason: overrideReason,
      rights: const <String>['payments.create'],
    );
    final doc = buildInvoiceDoc(
      clinicId: clinic,
      patientId: patientId,
      patientName: patientName,
      mrn: mrn,
      visitId: visitId,
      items: items,
      discountReason: discountReason,
      note: note,
      day: PaymentsRepository.todayIso(),
      lock: lock,
      createdBy: FirebaseAuth.instance.currentUser?.uid,
      serverTime: FieldValue.serverTimestamp(),
    );
    final name = doc['patient_name'] as String;
    final tail = lock.isOverride
        ? ' · без смены (исключение): ${lock.overrideReason}'
        : '';
    final changes = <String, dynamic>{
      'total': total,
      if (lock.isOverride) 'override_reason': lock.overrideReason,
    };
    final DocumentReference<Map<String, dynamic>> ref;
    try {
      ref = await addConfirmed(
        _col,
        doc,
        what: 'счёт',
        // Счёт, ушедший в очередь без связи, сервер может отклонить ПОЗЖЕ —
        // например, если смена тем временем закрылась на другом месте.
        // РАНЬШЕ такой отказ проглатывался: документ молча исчезал из кэша,
        // а пациент ушёл с «долгом», которого в учёте нет. Теперь отказ
        // уходит в журнал ошибок и в журнал аудита — с суммой, чтобы
        // руководитель увидел, какой долг надо выставить заново.
        // Денежная метка (5г): не подтверждённый вовремя счёт — в реестре
        // для экрана выхода, с пациентом и суммой.
        onRejected: tagMoneyHandler((Object e) {
          unawaited(
            reportError(e, module: 'payments', operation: 'invoice_rejected'),
          );
          unawaited(
            logAudit(
              module: 'payments',
              entity: 'invoice',
              action: 'rejected',
              summary:
                  'Счёт НЕ принят сервером после восстановления связи: '
                  '$name · $total — выставьте его заново$tail',
              changes: changes,
            ),
          );
        }, moneyExitLabel(entity: 'invoice', amount: total, patientName: name)),
      );
    } on WriteNotConfirmed {
      // Счёт в очереди и уйдёт сам — запись журнала должна уйти следом, как
      // у изъятия и платежа. Раньше исключение пролетало мимо logAudit, и
      // выставленный без связи счёт не оставлял в журнале ни следа.
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'invoice',
          action: lock.isOverride ? 'override' : 'create',
          summary:
              'Выставлен счёт (без связи, ожидает отправки): $name · $total'
              '$tail',
          changes: changes,
        ),
      );
      rethrow;
    }
    // Счёт — обязательство пациента; неподтверждённый счёт нельзя выдавать
    // за выставленный, иначе долг разойдётся с тем, что видит пациент.
    await logAudit(
      module: 'payments',
      entity: 'invoice',
      entityId: ref.id,
      action: lock.isOverride ? 'override' : 'create',
      summary: 'Выставлен счёт: $name · $total$tail',
      changes: changes,
    );
    final saved = await ref.get();
    return Invoice.fromMap({...?saved.data(), 'id': saved.id});
  }

  /// Счета, выставленные СЕГОДНЯ (по `day`) — «выдано в долг» в сводке
  /// смены. Два равенства — составной индекс не нужен.
  Stream<List<Invoice>> watchToday() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: PaymentsRepository.todayIso())
      .snapshots()
      .map(
        (snap) => snap.docs
            .map((d) => Invoice.fromMap({...d.data(), 'id': d.id}))
            .toList(),
      );

  /// Незакрытые счета с остатками, самые старые сверху.
  ///
  /// Платежи читаем ОДНИМ запросом по всем открытым счетам, а не по каждому:
  /// список должников открывают целиком, и запрос на счёт превратил бы экран
  /// в десятки обращений.
  Future<DebtsReport> outstanding() async {
    // Счета берутся НЕ ТОЛЬКО со статусом `open`.
    //
    // `outstandingDebts` специально переписан так, чтобы долг определялся
    // арифметикой (`paid` против `total`), а не флагом: счёт, закрытый
    // оплатой, по которой потом оформили возврат, обязан вернуться в долги —
    // деньги пациенту отдали, услуга осталась неоплаченной. Но сюда правка не
    // дошла, и запрос по-прежнему отсекал такие счета ДО расчёта: исправление
    // не доходило до экрана вообще.
    //
    // Открытые счета — все: это и есть долги, их немного по природе.
    //
    // Оплаченные нужны лишь ради одного случая — платёж по счёту вернули, и
    // долг снова возник. Их находим ЧЕРЕЗ ВОЗВРАТЫ, а не по дню счёта.
    // РАНЬШЕ здесь читались оплаченные счета за последние 180 дней по `day`
    // — дню ВЫСТАВЛЕНИЯ. Вернули платёж по счёту, выставленному больше
    // полугода назад, — долг не появлялся: экран писал «Задолженностей нет.»,
    // а «Всего должны» было занижено. Возвраты редки, поэтому выборка всех
    // возвратов клиники стоит меньше, чем полугодие оплаченных счетов, и не
    // имеет слепого окна.
    //
    // Каждая выборка — с запасом в один документ сверх потолка: так упор в
    // потолок виден, а не выдаётся за «прочитали всё».
    const fetch = kPeriodScanCeiling + 1;
    // Два запроса — отдельными операторами, а не внутри одного
    // Future.wait([...]): сторож индексов (test/firestore_indexes_guard_test)
    // разбирает цепочку запроса до «;» и иначе склеил бы оба в один
    // несуществующий запрос.
    final openFuture = _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('status', isEqualTo: kInvoiceOpen)
        .limit(fetch)
        .get();
    // Поле `refund_day` есть только у возвращённого платежа (правила
    // требуют его при возврате), а диапазонный фильтр отсекает документы
    // без поля — значит, выборка состоит ровно из возвратов. Свежие —
    // первыми: при упоре в потолок за бортом останутся самые старые.
    final refundFuture = _db
        .collection('payments')
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('refund_day', isGreaterThan: '')
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    // Частичные возвраты НОВОЙ схемы `refund_day` на платеже не ставят:
    // платёж остаётся «оплачен», а долг по счёту частично возвращается.
    // Их видно только по документам возврата — без этой выборки такой долг
    // не появлялся бы в списке вовсе.
    final partialFuture = _db
        .collection('payment_refunds')
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('refund_day', descending: true)
        .limit(fetch)
        .get();
    final snaps = await Future.wait([openFuture, refundFuture, partialFuture]);
    final openSnap = snaps[0];
    final refundSnap = snaps[1];
    final partialSnap = snaps[2];
    var fromCache =
        openSnap.metadata.isFromCache ||
        refundSnap.metadata.isFromCache ||
        partialSnap.metadata.isFromCache;

    final invoices = <Invoice>[
      for (final d in openSnap.docs) Invoice.fromMap({...d.data(), 'id': d.id}),
    ];
    final known = {for (final i in invoices) i.id};
    final refundedInvoiceIds = <String>{};
    for (final d in refundSnap.docs) {
      final id = d.data()['invoice_id']?.toString() ?? '';
      // Возврат платежа без счёта долга не создаёт: оплата была сразу.
      if (id.isNotEmpty && !known.contains(id)) refundedInvoiceIds.add(id);
    }
    // Платежи частичных возвратов — по одному чтению: возвраты редки. Счёт
    // берём из самого платежа (в документе возврата его нет).
    final partialPaymentIds = <String>{
      for (final d in partialSnap.docs)
        if ((d.data()['payment_id']?.toString() ?? '').isNotEmpty)
          d.data()['payment_id'].toString(),
    };
    final partialPayments = await Future.wait(
      partialPaymentIds.map((id) => _db.collection('payments').doc(id).get()),
    );
    for (final d in partialPayments) {
      if (d.metadata.isFromCache) fromCache = true;
      final id = d.data()?['invoice_id']?.toString() ?? '';
      if (id.isNotEmpty && !known.contains(id)) refundedInvoiceIds.add(id);
    }
    // Счета, по которым был возврат, — по одному чтению на счёт: возвраты по
    // счетам единичны. Сбой любого из чтений роняет весь экран с «Повторить»
    // — пропустить счёт молча значило бы снова потерять долг.
    final refundedDocs = await Future.wait(
      refundedInvoiceIds.map((id) => _col.doc(id).get()),
    );
    for (final d in refundedDocs) {
      if (d.metadata.isFromCache) fromCache = true;
      final data = d.data();
      if (data == null) continue;
      final inv = Invoice.fromMap({...data, 'id': d.id});
      // Аннулированные долгом не станут никогда. Открытый здесь — тот, что не
      // вошёл в выборку открытых из-за потолка: берём и его.
      if (!inv.isCancelled) invoices.add(inv);
    }

    DebtsReport report(List<InvoiceBalance> items) => DebtsReport(
      items: items,
      openTruncated: openSnap.docs.length > kPeriodScanCeiling,
      refundsTruncated:
          refundSnap.docs.length > kPeriodScanCeiling ||
          partialSnap.docs.length > kPeriodScanCeiling,
      fromCache: fromCache,
    );
    if (invoices.isEmpty) return report(const <InvoiceBalance>[]);

    final payments = await _paymentsFor(
      invoices.map((i) => i.id).toList(),
      // Платежи из кэша могут не знать о свежей оплате или возврате — долг
      // окажется не тем, и экран обязан это сказать.
      onFromCache: () => fromCache = true,
    );
    return report(outstandingDebts(balancesOf(invoices, payments)));
  }

  /// Остаток по одному счёту — перед приёмом оплаты.
  Future<InvoiceBalance> balanceOf(String invoiceId) async {
    final doc = await _col.doc(invoiceId).get();
    if (!doc.exists) {
      throw const PaymentException('Счёт не найден.');
    }
    final invoice = Invoice.fromMap({...?doc.data(), 'id': doc.id});
    final payments = await _paymentsFor(<String>[invoiceId]);
    return balancesOf(<Invoice>[invoice], payments).single;
  }

  /// Счета, ВЫСТАВЛЕННЫЕ за период. Нужны отчёту ради скидок: скидку чаще
  /// всего дают при выставлении счёта с рассрочкой, и без этой выборки строка
  /// «Скидки за период» молчала о самом частом случае.
  ///
  /// По `day` — дню выставления, а не оплаты: скидка состоялась тогда, когда её
  /// дали, независимо от того, когда по счёту заплатят.
  Future<List<Invoice>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .limit(limit)
        .get();
    return snap.docs
        .map((d) => Invoice.fromMap({...d.data(), 'id': d.id}))
        .toList();
  }

  /// Счета пациента (в т.ч. закрытые) — история расчётов в карте.
  ///
  /// [onFromCache] — ответ (счета или их платежи) пришёл из офлайн-кэша
  /// устройства. Раньше признак терялся, и карта без связи уверенно писала
  /// «Долгов нет» по тому, что когда-то открывалось на этом компьютере.
  Future<List<InvoiceBalance>> forPatient(
    String patientId, {
    void Function()? onFromCache,
  }) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    if (snap.metadata.isFromCache) onFromCache?.call();
    final invoices = snap.docs
        .map((d) => Invoice.fromMap({...d.data(), 'id': d.id}))
        .toList();
    if (invoices.isEmpty) return const <InvoiceBalance>[];
    final payments = await _paymentsFor(
      invoices.map((i) => i.id).toList(),
      onFromCache: onFromCache,
    );
    final out = balancesOf(invoices, payments)
      ..sort((a, b) => b.invoice.day.compareTo(a.invoice.day));
    return out;
  }

  // РАНЬШЕ здесь был settleIfPaid: закрывал «оплаченный по арифметике»
  // счёт ПОСЛЕДНИМ проведённым платежом по нему. Ни один экран его не
  // вызывал, а правила теперь закрывают счёт только тем же пакетом, что и
  // платёж, доведший paid_amount до итога (решение D-3), — метод убран,
  // чтобы его не «оживили» как обход.

  /// Аннулирует счёт. Причина обязательна: счёт — обязательство пациента, и
  /// снять его молча нельзя.
  ///
  /// Аннулировать можно только счёт, по которому НИЧЕГО не принято (так же
  /// проверяют правила по `paid_amount`). Частично оплаченный счёт закрывают
  /// приёмом остатка; если услугу не оказали — сначала возвращают принятое.
  Future<void> cancel(String invoiceId, {required String reason}) async {
    final update = buildInvoiceCancelUpdate(
      reason: reason,
      by: FirebaseAuth.instance.currentUser?.uid,
      serverTime: FieldValue.serverTimestamp(),
    );
    final r = update['cancel_reason'] as String;
    final balance = await balanceOf(invoiceId);
    final block = invoiceCancelBlock(balance);
    if (block != null) throw PaymentException(block);
    try {
      await updateConfirmed(_col.doc(invoiceId), update, what: 'аннулирование');
    } on FirebaseException catch (e) {
      // Правила (cashNowOpenOk, сверка 09.12.2026): списание долга — только
      // при открытой кассе или исключением cash.override. Отказ базы без
      // объяснения кассир прочёл бы как «нет прав».
      if (e.code == 'permission-denied') {
        throw const PaymentException(
          'Списать долг нельзя: касса закрыта или не хватает права скидки. '
          'Откройте смену кассы и повторите.',
        );
      }
      rethrow;
    }
    await logAudit(
      module: 'payments',
      entity: 'invoice',
      entityId: invoiceId,
      action: 'cancel',
      summary: 'Счёт аннулирован: $r',
      changes: <String, dynamic>{'cancel_reason': r},
    );
  }

  /// Платежи по перечисленным счетам.
  ///
  /// `whereIn` ограничен 30 значениями, поэтому режем на пачки — иначе на
  /// клинике с сотней открытых счетов запрос молча упал бы.
  ///
  /// [onFromCache] вызывается, если хоть одна пачка пришла из кэша устройства
  /// (нет связи): вызывающий сам решает, как сказать о неполноте.
  Future<List<Payment>> _paymentsFor(
    List<String> invoiceIds, {
    void Function()? onFromCache,
  }) async {
    final out = <Payment>[];
    for (var i = 0; i < invoiceIds.length; i += 30) {
      final chunk = invoiceIds.sublist(
        i,
        i + 30 > invoiceIds.length ? invoiceIds.length : i + 30,
      );
      final snap = await _db
          .collection('payments')
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('invoice_id', whereIn: chunk)
          .get();
      if (snap.metadata.isFromCache) onFromCache?.call();
      out.addAll(
        snap.docs.map((d) => Payment.fromMap({...d.data(), 'id': d.id})),
      );
    }
    return out;
  }
}
