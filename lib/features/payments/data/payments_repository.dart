import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../finance/domain/payment_refund.dart';
import '../../../core/utils/unconfirmed_money.dart' show tagMoneyHandler;
import '../application/rejected_write.dart';
import '../domain/fiscal.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'cash_docs.dart';
import 'cash_register_repository.dart';
import 'refunds_repository.dart';

// Экраны импортируют ошибку кассы и текст «смена не открыта» отсюда, как и
// раньше; живут они теперь рядом с построителями документов (cash_docs.dart),
// чтобы те могли бросать их без цикла импортов.
export 'cash_docs.dart' show PaymentException, kNoShiftMessage, VisitDebt;

/// Отказ платежу, переданному и с приёмом, и со счётом
/// ([PaymentsRepository.create]).
const String kPaymentVisitAndInvoiceMessage =
    'Платёж относится либо к приёму, либо к счёту — не к обоим сразу.';

/// Долг на остаток передан не к оплате посещения или пустым
/// ([PaymentsRepository.create], `visitDebt`).
const String kVisitDebtMisuseMessage =
    'Остаток в долг оформляется только при оплате посещения и только '
    'непустым счётом — оплата не проведена.';

final paymentsRepositoryProvider = Provider<PaymentsRepository>(
  (ref) => PaymentsRepository(
    FirebaseFirestore.instance,
    registers: ref.watch(cashRegisterRepositoryProvider),
    // Номер чека ККМ привязывается только при модуле «ККМ»: правила без
    // него откажут, а человек должен прочитать причину, а не «нет прав».
    kkmOn: () => ref.read(kkmEnabledProvider),
  ),
);

/// Платежи, СОЗДАННЫЕ сегодня (свежие сверху) — приход в кассу за день + список.
/// Живая подписка: касса и регистратура работают параллельно, и платёж,
/// проведённый на другом рабочем месте, должен появляться сам.
final todayPaymentsProvider = StreamProvider<List<Payment>>(
  (ref) => ref.watch(paymentsRepositoryProvider).watchToday(),
);

/// Платежи, ВОЗВРАЩЁННЫЕ ЦЕЛИКОМ сегодня (по `refund_day`).
///
/// Это возвраты СТАРОЙ схемы и полные возвраты новой — только второе
/// значение для старых экранов. Частичные возвраты здесь НЕ видны (у них нет
/// `refund_day` на платеже): их источник — `todayRefundDocsProvider`
/// (документы `payment_refunds`). Сводке кассы нужны оба списка, а
/// двойного учёта нет — см. `refundEventsOf`.
final todayRefundsProvider = StreamProvider<List<Payment>>(
  (ref) => ref.watch(paymentsRepositoryProvider).watchRefundsToday(),
);

/// Платежи дня вместе с признаком «ответ из кэша устройства».
class TodayPaymentsSnapshot {
  const TodayPaymentsSnapshot(this.payments, {required this.fromCache});

  final List<Payment> payments;

  /// Ответ из офлайн-кэша: возврат, оформленный на другом компьютере, в нём
  /// может не быть — статус «возвращено» по такому ответу не подтверждён.
  final bool fromCache;
}

/// Платежи дня для статуса плиток очереди Регистратуры («Оплачено /
/// Возвращено», см. `queueVisitStatus`) — ОДНА подписка на всю очередь, тот
/// же запрос, что [todayPaymentsProvider] у «Кассы», но с признаком кэша.
///
/// autoDispose: живёт, пока открыта очередь; читать его можно только с
/// `payments.read` (без права экран и не подписывается — плитка говорит
/// «Оплачено?» / «Завершён?», без строки «см. кассу»).
final todayPaymentsLiveProvider =
    StreamProvider.autoDispose<TodayPaymentsSnapshot>(
      (ref) => ref.watch(paymentsRepositoryProvider).watchTodayWithMeta(),
    );

/// Касса «Цадмир» в **Firestore** (коллекция `payments`) — без бэкенда, клиент
/// пишет/читает напрямую. Ключи snake_case. Валюта — KGS «сом».
///
/// Платёж проводится только в открытую смену кассы (замок
/// `cash_registers.open_shift_id`) или как исключение по праву
/// `cash.override` с причиной — это проверяют правила, клиент лишь даёт
/// понятную ошибку раньше. Связанные записи уходят ОДНИМ пакетом: платёж +
/// отметка приёма, платёж + правка счёта (`paid_amount`, при полной оплате —
/// закрытие).
class PaymentsRepository {
  PaymentsRepository(
    this._db, {
    CashRegisterRepository? registers,
    bool Function()? kkmOn,
  }) : _registers = registers ?? CashRegisterRepository(_db),
       _kkmOn = kkmOn ?? _always;

  final FirebaseFirestore _db;
  final CashRegisterRepository _registers;

  /// Модуль «ККМ» клиники — для привязки номера чека.
  final bool Function() _kkmOn;

  static bool _always() => true;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('payments');

  /// Сегодняшний день `YYYY-MM-DD` (для дешёвого запроса «за сегодня»).
  static String todayIso() => localTodayIso();

  static String _clinic() {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const PaymentException('Клиника не выбрана — войдите заново.');
    }
    return c;
  }

  /// Идентификатор ПОПЫТКИ оплаты.
  ///
  /// Экран берёт его один раз, когда кассир нажал «Провести», и передаёт в
  /// [create] при каждом повторе той же попытки. Повтор после сбоя связи
  /// тогда не создаёт второй платёж: документ с этим id либо уже есть (и
  /// возвращается как проведённый), либо ещё нет (и пишется впервые).
  String newPaymentId() => _col.doc().id;

  /// Проводит платёж.
  ///
  /// [items] не должен быть пустым. `total` считается из строк.
  ///
  /// [splits] — необязательная разбивка по способам (ключи
  /// [kPayCash]/[kPayCard]/[kPayTransfer], нулевые игнорируются). Два и
  /// больше ненулевых способа — платёж [kPayMixed] (сумма обязана сойтись с
  /// итогом); один — обычный одиночный платёж.
  ///
  /// [visitId] — оплата приёма: платёж и отметка «оплачен» с `payment_id`
  /// уходят ОДНИМ пакетом. Приём, уже оплаченный другим платежом, — понятная
  /// ошибка, а не второй платёж.
  ///
  /// [invoiceId] — оплата долга: тем же пакетом `paid_amount` счёта растёт
  /// ровно на итог платежа, а если дошёл до суммы счёта — счёт переводится
  /// в «оплачен» с `settle_payment_id` (решение D-3). Счёт читается С
  /// СЕРВЕРА: правило сверяет `paid_amount` с прежним значением, и без связи
  /// оплата по счёту не проводится — с честным объяснением.
  ///
  /// [visitId] и [invoiceId] вместе — отказ [kPaymentVisitAndInvoiceMessage]
  /// до любого чтения и записи: такой пакет отвергают правила.
  ///
  /// [paymentId] — id попытки из [newPaymentId] (идемпотентность повтора).
  ///
  /// [overrideReason] — исключение «без смены» (право `cash.override`,
  /// причина от 10 символов). При открытой смене не используется.
  ///
  /// Без связи запись встаёт в очередь: бросается [WriteNotConfirmed], и
  /// повторять оплату нельзя — отметка приёма уйдёт тем же пакетом.
  ///
  /// [onRejectedLater] — вызывается, если запись из очереди сервер ПОЗЖЕ
  /// отклонил (смену закрыли на другом месте, приём оплатили там же): экран
  /// снимает свою отметку «в очереди» и говорит кассиру, что делать. След в
  /// журналах ошибок и действий пишется независимо от него.
  ///
  /// [visitDebt] — частичная оплата посещения (K2, фаза 4б «Ибн Сина»):
  /// платёж — часть, остаток — счёт `invoices/<id попытки>__debt` на этого
  /// пациента и это посещение, и посещение «оплачено» со ссылкой на счёт —
  /// ВСЁ ОДНИМ пакетом (правила `paysBack` и `visitPartialOk`: платёж меньше
  /// цены проходит только с этим счётом, а счёт — только новый, этого
  /// пакета). Только вместе с [visitId] и без [invoiceId]. Платёж несёт
  /// пометку [visitDebtNote] — её печатает чек и читает окно возврата.
  /// `null` — оплата целиком, ровно как раньше.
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
    String? paymentId,
    String? overrideReason,
    void Function(Object error)? onRejectedLater,
    VisitDebt? visitDebt,
  }) async {
    // Платёж со ссылкой и на приём, и на счёт правила отвергают (RV-1): у
    // них разные пакеты (отметка «оплачен» у приёма, paid_amount у счёта), и
    // смешанный пакет вёл бы деньги мимо одной из сверок. Сервер ответил бы
    // голым «Недостаточно прав» — говорим причину сразу, до любого чтения и
    // записи (и до проверки строк: она тоже не о том).
    if (blankToNull(visitId) != null && blankToNull(invoiceId) != null) {
      throw const PaymentException(kPaymentVisitAndInvoiceMessage);
    }
    if (items.isEmpty) {
      throw const PaymentException('В чеке нет ни одной услуги.');
    }
    // Долг на остаток — только у оплаты посещения (K2): счёт ссылается на
    // посещение, а посещение — на счёт. Без посещения такой пакет правила
    // отвергнут; говорим это до любого чтения.
    final debt = visitDebt;
    if (debt != null &&
        (blankToNull(visitId) == null ||
            blankToNull(invoiceId) != null ||
            debt.items.isEmpty ||
            debt.total <= 0)) {
      throw const PaymentException(kVisitDebtMisuseMessage);
    }
    // Те же правила независимо проверяет firestore.rules: клиент даёт понятную
    // ошибку, граница — гарантию.
    final discountError = validateDiscounts(
      items: items,
      reason: discountReason,
    );
    if (discountError != null) throw PaymentException(discountError);

    final clinic = _clinic();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = _col.doc(blankToNull(paymentId));
    final vid = blankToNull(visitId);
    final iid = blankToNull(invoiceId);
    final debtId = debt == null ? null : visitDebtInvoiceId(ref.id);
    final total = items.fold<num>(0, (acc, i) => acc + i.subtotal);
    // Нормализация до записи: ошибка разбивки — до любых сетевых чтений.
    final choice = normalizePaymentMethod(
      method: method,
      splits: splits,
      total: total,
    );

    // Повтор той же попытки: платёж уже проведён — возвращаем его, второй не
    // создаём. Без связи проверить нельзя — тогда запись ниже встанет в
    // очередь, а правила не пустят второй документ с тем же id.
    if (paymentId != null) {
      final done = await _existing(ref);
      if (done != null) return done;
    }

    if (vid != null) await _checkVisitPayable(vid, ref.id);

    InvoiceBalance? balance;
    InvoicePaymentUpdate? invoiceUpdate;
    if (iid != null) {
      balance = await _invoiceBalance(iid);
      final error = validateInvoicePayment(balance: balance, amount: total);
      if (error != null) throw PaymentException(error);
      if (!balance.invoice.isOpen) {
        // Правила принимают оплату только по ОТКРЫТОМУ счёту. Возврат по
        // платежу со счётом теперь сам переоткрывает счёт (решение D-3), так
        // что «оплачен, но долг вернулся» бывает только у счёта старой схемы,
        // по которому вернули деньги до обновления. Обычный платёж без счёта
        // здесь — не выход: услуга попала бы в «Начислено» второй раз.
        throw const PaymentException(kLegacyReopenedInvoiceMessage);
      }
      invoiceUpdate = buildInvoicePaymentUpdate(
        invoice: balance.invoice,
        paymentId: ref.id,
        amount: total,
        by: uid,
        serverTime: FieldValue.serverTimestamp(),
      );
    }
    final settles = invoiceUpdate?.settles ?? false;

    var lock = await _registers.lockForMoney(
      overrideReason: overrideReason,
      rights: const <String>['payments.create'],
    );

    WriteBatch batchFor(CashLock lock) {
      final st = FieldValue.serverTimestamp();
      final batch = _db.batch()
        ..set(
          ref,
          buildPaymentDoc(
            clinicId: clinic,
            patientId: patientId,
            patientName: patientName,
            mrn: mrn,
            visitId: vid,
            invoiceId: iid,
            items: items,
            method: choice.method,
            splits: choice.splits,
            // Часть посещения: чек и окно возврата узнают долг по пометке.
            note: debt == null ? note : visitDebtNote(debt.total),
            fiscalNumber: fiscalNumber,
            discountReason: discountReason,
            day: todayIso(),
            lock: lock,
            createdBy: uid,
            serverTime: st,
          ),
        );
      if (debt != null && debtId != null) {
        // Остаток — счёт ТЕМ ЖЕ пакетом и той же кассой (замок), что платёж:
        // половинок «часть взяли, долга нет» не бывает.
        batch.set(
          _db.collection('invoices').doc(debtId),
          buildInvoiceDoc(
            clinicId: clinic,
            patientId: patientId,
            patientName: patientName,
            mrn: mrn,
            visitId: vid,
            items: debt.items,
            day: todayIso(),
            lock: lock,
            createdBy: uid,
            serverTime: st,
          ),
        );
      }
      if (vid != null) {
        batch.update(
          _db.collection('visits').doc(vid),
          buildVisitPaidUpdate(
            paymentId: ref.id,
            by: uid,
            serverTime: st,
            invoiceId: debtId,
          ),
        );
      }
      if (iid != null && invoiceUpdate != null) {
        // Платёж по счёту ВСЕГДА правит счёт (paid_amount): правило платежа
        // требует, чтобы счёт после пакета указывал на него.
        batch.update(_db.collection('invoices').doc(iid), invoiceUpdate.fields);
      }
      return batch;
    }

    final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
    final methodLabel = kPayMethodLabels[choice.method] ?? choice.method;

    // Пакет ушёл в очередь без связи, а сервер ПОЗЖЕ его отклонил (смену
    // закрыли на другом месте, приём оплатили там же). Раньше отказ уходил
    // только в журнал ошибок — без суммы и ФИО, — а в журнале действий
    // оставалось «Проведён платёж (без связи…)»: платёж исчезал, приём снова
    // «ждал оплаты», деньги лежали в ящике без документа, и пациента могли
    // списать второй раз. Теперь — в оба журнала, с суммой и тем, что делать.
    // Клиника — та, в которой писали (отказ приходит позже, когда сотрудник
    // мог выйти или переключить клинику).
    void Function(Object error) rejected(CashLock lock) {
      final log = rejectedMoneyWrite(
        operation: 'create_rejected',
        entity: 'payment',
        clinicId: clinic,
        summary: rejectedPaymentSummary(
          patientName: name,
          total: total,
          methodLabel: methodLabel,
          visit: vid != null,
          invoice: iid != null,
          overrideReason: lock.overrideReason,
        ),
        changes: <String, dynamic>{
          'payment_id': ref.id,
          'amount': total,
          'method': choice.method,
          'visit_id': ?vid,
          'invoice_id': ?iid,
          'debt_invoice_id': ?debtId,
          if (debt != null) 'debt': debt.total,
          'shift_id': ?lock.shiftId,
          if (lock.isOverride) 'override_reason': lock.overrideReason,
        },
      );
      // Денежная метка (5г, экран выхода) — на ТОТ обработчик, что уходит в
      // awaitWriteConfirmed, с пациентом и суммой.
      return tagMoneyHandler((Object error) {
        log(error);
        onRejectedLater?.call(error);
      }, moneyExitLabel(entity: 'payment', amount: total, patientName: name));
    }

    Future<void> commit(CashLock lock) => awaitWriteConfirmed(
      batchFor(lock).commit(),
      'платёж',
      kServerAckTimeout,
      rejected(lock),
    );

    try {
      await commit(lock);
    } on WriteNotConfirmed {
      // Платёж (и отметка приёма в том же пакете) в очереди и уйдёт сам —
      // запись журнала должна уйти следом. Раньше исключение пролетало мимо
      // logAudit, и операция не оставляла в журнале ни следа.
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'payment',
          entityId: ref.id,
          action: lock.isOverride ? 'override' : 'create',
          summary:
              'Проведён платёж (без связи, ожидает отправки): $name · '
              '${formatMoney(total.toString())}'
              '${lock.isOverride ? ' · без смены: ${lock.overrideReason}' : ''}',
        ),
      );
      rethrow;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // Клиника в режиме «только просмотр» или приостановлена: отказ — из-за
      // оплаты платформы, а не из-за смены. Сообщение должно назвать
      // настоящую причину (friendlyError знает уровень доступа клиники).
      final level = ClinicScope.accessLevel;
      if (level == ClinicAccessLevel.readOnly ||
          level == ClinicAccessLevel.suspended) {
        rethrow;
      }
      // Повторная оплата приёма с другого места: платёж отклонён целиком,
      // потому что приём уже оплачен — скажем это прямо.
      if (vid != null) await _checkVisitPayable(vid, ref.id, fromServer: true);
      // По счёту только что приняли оплату (или оформили возврат) на другом
      // рабочем месте: paid_amount на сервере уже не тот, от которого
      // считали, — правило отклонило пакет. Повторять тем же пакетом нельзя.
      if (iid != null && balance != null) {
        await _checkInvoiceUnchanged(iid, balance.invoice);
      }
      // Штатная причина — смена закрылась между чтением и записью. Касса
      // перечитывается С СЕРВЕРА (кэш показал бы прежнюю), и повтор — ОДИН:
      // платёж принадлежит той смене, которая открыта сейчас.
      final fresh = await _registers.lockForMoney(
        overrideReason: overrideReason,
        fromServer: true,
        rights: const <String>['payments.create'],
      );
      if (fresh.shiftId == lock.shiftId &&
          fresh.isOverride == lock.isOverride) {
        rethrow;
      }
      lock = fresh;
      await commit(lock);
    }

    final discountTotal = items.fold<num>(0, (acc, i) => acc + i.discount);
    unawaited(
      logAudit(
        module: 'payments',
        entity: 'payment',
        entityId: ref.id,
        action: lock.isOverride ? 'override' : 'create',
        summary:
            '${lock.isOverride ? 'Платёж без смены (исключение)' : 'Проведён платёж'}'
            ': $name · ${formatMoney(total.toString())} · '
            '${kPayMethodLabels[choice.method] ?? choice.method}'
            '${lock.isOverride ? ' · причина: ${lock.overrideReason}' : ''}',
        // Скидка попадает в журнал отдельной записью: сумма чека сама по себе
        // не показывает, что часть денег не взяли и по какому основанию.
        changes: <String, dynamic>{
          if (discountTotal > 0) 'discount': discountTotal,
          if (discountTotal > 0) 'discount_reason': discountReason?.trim(),
          if (lock.isOverride) 'override_reason': lock.overrideReason,
          'visit_id': ?vid,
          'invoice_id': ?iid,
        },
      ),
    );
    if (vid != null) {
      unawaited(
        logAudit(
          module: 'visits',
          entity: 'visit',
          entityId: vid,
          action: 'mark_paid',
          summary: debt == null
              ? 'Приём оплачен · ${formatMoney(total.toString())}'
              : 'Приём оплачен частью · ${formatMoney(total.toString())}, '
                    'в долг ${formatMoney(debt.total.toString())}',
          changes: <String, dynamic>{
            'status': 'paid',
            'payment_id': ref.id,
            'invoice_id': ?debtId,
          },
        ),
      );
    }
    if (debt != null && debtId != null) {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'invoice',
          entityId: debtId,
          action: 'create',
          summary:
              'Счёт на остаток посещения: $name · '
              '${formatMoney(debt.total.toString())}',
          changes: <String, dynamic>{
            'visit_id': vid,
            'payment_id': ref.id,
            'total': debt.total,
          },
        ),
      );
    }
    if (iid != null && settles) {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'invoice',
          entityId: iid,
          action: 'status_change',
          summary: 'Счёт оплачен полностью',
          changes: <String, dynamic>{
            'settle_payment_id': ref.id,
            'paid_amount': invoiceUpdate?.paidAfter,
          },
        ),
      );
    }
    final doc = await ref.get();
    final data = doc.data();
    if (data == null) {
      throw const PaymentException(
        'Платёж проведён, но прочитать его не удалось — обновите список.',
      );
    }
    return Payment.fromMap(<String, dynamic>{...data, 'id': doc.id});
  }

  /// Уже проведённый платёж с этим id (повтор попытки) или `null`.
  Future<Payment?> _existing(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      final snap = await ref.get();
      final data = snap.data();
      if (data == null) return null;
      return Payment.fromMap(<String, dynamic>{...data, 'id': snap.id});
    } on FirebaseException catch (e) {
      // Без связи документ, которого нет в кэше, не прочитать: решать будут
      // правила (второй документ с тем же id они не создадут).
      if (e.code == 'unavailable') return null;
      rethrow;
    }
  }

  /// Можно ли оплатить приём [visitId] платежом [paymentId].
  ///
  /// Повторная оплата уже оплаченного приёма — ошибка СЛОВАМИ. Правила и так
  /// отклонят второй платёж целиком (`payment_id` приёма указывает на
  /// первый), но кассир должен понять, что деньги уже взяты, а не читать
  /// «недостаточно прав».
  Future<void> _checkVisitPayable(
    String visitId,
    String paymentId, {
    bool fromServer = false,
  }) async {
    final DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await _db
          .collection('visits')
          .doc(visitId)
          .get(fromServer ? const GetOptions(source: Source.server) : null);
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') return;
      rethrow;
    }
    final data = snap.data();
    if (data == null) throw const PaymentException('Приём не найден.');
    final block = visitPaymentBlock(
      status: data['status']?.toString(),
      paidBy: data['payment_id']?.toString(),
      paymentId: paymentId,
    );
    if (block != null) throw PaymentException(block);
  }

  /// Остаток по счёту перед приёмом оплаты: счёт и все его платежи — С
  /// СЕРВЕРА.
  ///
  /// Правило счёта сверяет `paid_amount == прежний + итог платежа`: по копии
  /// из кэша (без оплаты, принятой минуту назад на другом месте) пакет был
  /// бы отклонён — а если бы ушёл в очередь без связи, отклонён ПОЗЖЕ, когда
  /// деньги уже в ящике. Поэтому без связи оплата по счёту не проводится.
  Future<InvoiceBalance> _invoiceBalance(String invoiceId) async {
    const server = GetOptions(source: Source.server);
    try {
      final doc = await _db.collection('invoices').doc(invoiceId).get(server);
      final data = doc.data();
      if (data == null) throw const PaymentException('Счёт не найден.');
      final invoice = Invoice.fromMap(<String, dynamic>{...data, 'id': doc.id});
      final snap = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('invoice_id', isEqualTo: invoiceId)
          .get(server);
      final payments = snap.docs
          .map(
            (d) => Payment.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
          )
          .toList();
      return balancesOf(<Invoice>[invoice], payments).single;
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(kInvoiceOfflineMessage);
      }
      rethrow;
    }
  }

  /// После отказа правил: изменился ли счёт на сервере с момента чтения.
  /// Изменился — понятная ошибка словами; нет (или проверить нельзя) —
  /// разбор отказа продолжается.
  Future<void> _checkInvoiceUnchanged(String invoiceId, Invoice was) async {
    final DocumentSnapshot<Map<String, dynamic>> snap;
    try {
      snap = await _db
          .collection('invoices')
          .doc(invoiceId)
          .get(const GetOptions(source: Source.server));
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') return;
      rethrow;
    }
    final data = snap.data();
    if (data == null) return;
    final now = Invoice.fromMap(<String, dynamic>{...data, 'id': snap.id});
    if (now.status != was.status || now.paidAmount != was.paidAmount) {
      throw const PaymentException(
        'По этому счёту только что приняли оплату или оформили возврат на '
        'другом рабочем месте — оплата не проведена. Обновите список долгов '
        'и проверьте остаток.',
      );
    }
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

  /// Платежи дня с признаком кэша ([TodayPaymentsSnapshot]). С изменениями
  /// метаданных: иначе ответ «из кэша» не сменился бы ответом сервера, если
  /// сами документы не изменились.
  Stream<TodayPaymentsSnapshot> watchTodayWithMeta() => _todayQuery()
      .snapshots(includeMetadataChanges: true)
      .map(
        (s) =>
            TodayPaymentsSnapshot(_parse(s), fromCache: s.metadata.isFromCache),
      );

  /// Платежи, возвращённые ЦЕЛИКОМ сегодня (по полю `refund_day`).
  Future<List<Payment>> refundsToday() async =>
      _parseRefunds(await _refundsTodayQuery().get());

  /// Живая подписка на сегодняшние полные возвраты.
  Stream<List<Payment>> watchRefundsToday() =>
      _refundsTodayQuery().snapshots().map(_parseRefunds);

  /// Платёж по id (с сервера, если [fromServer]); `null` — нет документа.
  Future<Payment?> byId(String id, {bool fromServer = false}) async {
    final snap = await _col
        .doc(id)
        .get(fromServer ? const GetOptions(source: Source.server) : null);
    final data = snap.data();
    return data == null
        ? null
        : Payment.fromMap(<String, dynamic>{...data, 'id': snap.id});
  }

  /// Платежи смены по ссылке `shift_id` (два равенства — индекс не нужен).
  Future<List<Payment>> forShift(String shiftId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('shift_id', isEqualTo: shiftId)
        .get();
    return _parse(snap);
  }

  /// Платежи, СОЗДАННЫЕ в периоде [range] (обе границы включительно).
  ///
  /// Диапазон строится по строковому полю `day` — ISO-даты сортируются
  /// лексикографически. Порядок `orderBy` обязан начинаться с поля диапазона
  /// (`day`), иначе Firestore отклонит запрос.
  ///
  /// ИНДЕКСУ ВАЖНЫ НАПРАВЛЕНИЯ. Здесь оба `orderBy` идут DESC, поэтому нужен
  /// индекс `(clinic_id ASC, day DESC, created_at DESC)` — объявленный ранее
  /// `(clinic_id, day ASC, created_at DESC)` этот запрос НЕ обслуживает.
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

  /// Платежи, ВОЗВРАЩЁННЫЕ ЦЕЛИКОМ в периоде (по `refund_day`).
  ///
  /// Частичных возвратов здесь нет — они в документах `payment_refunds`
  /// (`RefundsRepository.listForPeriod`). Сводке нужны оба источника.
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

  /// Совместимый вход для экрана прежнего вида: ПОЛНЫЙ возврат остатка
  /// платежа — новой схемой (документ `payment_refunds` + правка платежа
  /// одним пакетом).
  ///
  /// Старый путь (`paid → refunded` без документа) правила больше не
  /// пропускают. Возврат идёт теми же способами, которыми платили
  /// (`refundableByMethod`); причина обязательна (от 3 символов). Частичный
  /// возврат, исключение «без смены» и выбор способа —
  /// `RefundsRepository.refund`.
  Future<void> refund(
    String id, {
    String? reason,
    String? fiscalRefundNumber,
  }) async {
    final refunds = RefundsRepository(_db, registers: _registers);
    final payment = await refunds.freshPayment(id);
    final previous = await refunds.forPayment(id, fromServer: true);
    final rest = refundableByMethod(payment, previous);
    if (rest == null) {
      throw const PaymentException(
        'Не удалось сверить прежние возвраты по платежу — разбивка остатка '
        'по способам неизвестна. Оформите возврат с выбором способа.',
      );
    }
    await refunds.refund(
      payment: payment,
      amounts: rest,
      reason: reason ?? '',
      fiscalNumber: fiscalRefundNumber,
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
    if (!_kkmOn()) throw const PaymentException(kKkmModuleOffMessage);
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
    final ref = _col.doc(id);
    final snap = await _fiscalTarget(ref);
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
    await _attachFiscal(
      ref,
      field: 'fiscal_number',
      number: n,
      what: 'номер чека',
      summary: 'Привязан чек ККМ № $n',
    );
  }

  /// Платёж перед привязкой номера чека — С СЕРВЕРА, как у
  /// `KkmRepository.attachFiscalNumber`.
  ///
  /// Раньше чтение шло из кэша, а запись — прямым `update()` без таймаута:
  /// без связи этот Future не завершается никогда, и окно «Чек» крутилось
  /// вечно — обе кнопки неактивны, ни слова о связи, а в регистратуре вся
  /// очередь без «Оплатить», пока окно не закроют щелчком мимо. Теперь без
  /// связи отказ приходит сразу и словами.
  Future<DocumentSnapshot<Map<String, dynamic>>> _fiscalTarget(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    try {
      return await ref.get(const GetOptions(source: Source.server));
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable') {
        throw const PaymentException(kFiscalOfflineMessage);
      }
      rethrow;
    }
  }

  /// Запись номера чека с ожиданием сервера (как у остальных записей кассы).
  ///
  /// Связь пропала между чтением и записью — [WriteNotConfirmed]: номер уже
  /// в очереди и уйдёт сам; экран говорит «повторно не вводите», а журнал
  /// получает запись с пометкой «ожидает отправки». Отказ сервера после
  /// этого — в журнал ошибок.
  Future<void> _attachFiscal(
    DocumentReference<Map<String, dynamic>> ref, {
    required String field,
    required String number,
    required String what,
    required String summary,
  }) async {
    try {
      await updateConfirmed(
        ref,
        <String, dynamic>{
          field: number,
          'fiscal_attached_by': FirebaseAuth.instance.currentUser?.uid,
          'fiscal_attached_at': FieldValue.serverTimestamp(),
        },
        what: what,
        onRejected: (e) => unawaited(
          reportError(e, module: 'payments', operation: 'fiscalize_rejected'),
        ),
      );
    } on WriteNotConfirmed {
      unawaited(
        logAudit(
          module: 'payments',
          entity: 'payment',
          entityId: ref.id,
          action: 'fiscalize',
          summary: '$summary (без связи, ожидает отправки)',
          changes: <String, dynamic>{field: number},
        ),
      );
      rethrow;
    }
    await logAudit(
      module: 'payments',
      entity: 'payment',
      entityId: ref.id,
      action: 'fiscalize',
      summary: summary,
      changes: <String, dynamic>{field: number},
    );
  }

  /// Привязывает номер чека ВОЗВРАТА к платежу, возвращённому ЦЕЛИКОМ.
  /// Правила те же, что и у [attachFiscalNumber]: один раз и без перезаписи.
  ///
  /// Чек частичного возврата привязывается к документу возврата —
  /// `RefundsRepository.attachFiscalNumber`.
  Future<void> attachFiscalRefundNumber(String id, String number) async {
    if (!_kkmOn()) throw const PaymentException(kKkmModuleOffMessage);
    final n = number.trim();
    if (n.isEmpty) {
      throw const PaymentException('Введите номер чека возврата.');
    }
    final ref = _col.doc(id);
    final snap = await _fiscalTarget(ref);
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
    await _attachFiscal(
      ref,
      field: 'fiscal_refund_number',
      number: n,
      what: 'номер чека возврата',
      summary: 'Привязан чек возврата № $n',
    );
  }
}
