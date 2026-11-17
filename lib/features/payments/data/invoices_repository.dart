import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/server_ack.dart';
import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import 'payments_repository.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';

final invoicesRepositoryProvider = Provider<InvoicesRepository>(
  (ref) => InvoicesRepository(FirebaseFirestore.instance),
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
  InvoicesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('invoices');

  /// Выставляет счёт. Оплата проводится отдельно — счёт сам по себе денег в
  /// кассу не приносит и в выручку не попадает.
  Future<Invoice> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    String? discountReason,
    String? note,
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

    final uid = FirebaseAuth.instance.currentUser?.uid;
    final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
    final ref = await addConfirmed(_col, <String, dynamic>{
      'clinic_id': ClinicScope.current,
      'patient_id': ?patientId,
      'patient_name': name,
      'mrn': ?mrn,
      'visit_id': ?visitId,
      'items': items.map((i) => i.toMap()).toList(),
      'total': total,
      'gross_total': items.fold<num>(0, (s, i) => s + i.gross),
      'status': kInvoiceOpen,
      'day': PaymentsRepository.todayIso(),
      'discount_reason': ?_trimmedOrNull(discountReason),
      'note': ?_trimmedOrNull(note),
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    }, what: 'счёт');
    // Счёт — обязательство пациента; неподтверждённый счёт нельзя выдавать
    // за выставленный, иначе долг разойдётся с тем, что видит пациент.
    await logAudit(
      module: 'payments',
      entity: 'invoice',
      entityId: ref.id,
      action: 'create',
      summary: 'Выставлен счёт: $name · $total',
      changes: <String, dynamic>{'total': total},
    );
    final doc = await ref.get();
    return Invoice.fromMap({...?doc.data(), 'id': doc.id});
  }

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
    final snaps = await Future.wait([openFuture, refundFuture]);
    final openSnap = snaps[0];
    final refundSnap = snaps[1];
    var fromCache =
        openSnap.metadata.isFromCache || refundSnap.metadata.isFromCache;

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
      refundsTruncated: refundSnap.docs.length > kPeriodScanCeiling,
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
  Future<List<InvoiceBalance>> forPatient(String patientId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    final invoices = snap.docs
        .map((d) => Invoice.fromMap({...d.data(), 'id': d.id}))
        .toList();
    if (invoices.isEmpty) return const <InvoiceBalance>[];
    final payments = await _paymentsFor(invoices.map((i) => i.id).toList());
    final out = balancesOf(invoices, payments)
      ..sort((a, b) => b.invoice.day.compareTo(a.invoice.day));
    return out;
  }

  /// Закрывает счёт, когда он оплачен целиком.
  ///
  /// Вызывается ПОСЛЕ проведения платежа: пока деньги не в кассе, счёт закрывать
  /// нельзя. Если остаток ещё есть, метод ничего не делает — это нормальный
  /// ход частичной оплаты, а не ошибка.
  Future<void> settleIfPaid(String invoiceId) async {
    final balance = await balanceOf(invoiceId);
    if (!balance.isSettled || !balance.invoice.isOpen) return;
    await _col.doc(invoiceId).update(<String, dynamic>{
      'status': kInvoicePaid,
      'settled_at': FieldValue.serverTimestamp(),
      'settled_by': FirebaseAuth.instance.currentUser?.uid,
    });
    await logAudit(
      module: 'payments',
      entity: 'invoice',
      entityId: invoiceId,
      action: 'status_change',
      summary: 'Счёт оплачен полностью',
    );
  }

  /// Аннулирует счёт. Причина обязательна: счёт — обязательство пациента, и
  /// снять его молча нельзя.
  Future<void> cancel(String invoiceId, {required String reason}) async {
    final r = reason.trim();
    if (r.length < 3) {
      throw const PaymentException('Укажите причину аннулирования счёта.');
    }
    final balance = await balanceOf(invoiceId);
    // По оплаченному хотя бы частично счёту нужен возврат, а не аннулирование:
    // иначе деньги остались бы в кассе без основания.
    if (!balance.untouched) {
      throw const PaymentException(
        'По счёту уже есть оплаты. Сначала оформите возврат, потом '
        'аннулируйте счёт.',
      );
    }
    await _col.doc(invoiceId).update(<String, dynamic>{
      'status': kInvoiceCancelled,
      'cancel_reason': r,
      'cancelled_at': FieldValue.serverTimestamp(),
      'cancelled_by': FirebaseAuth.instance.currentUser?.uid,
    });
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

  static String? _trimmedOrNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}
