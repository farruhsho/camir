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
final debtsProvider = FutureProvider<List<InvoiceBalance>>(
  (ref) => ref.watch(invoicesRepositoryProvider).outstanding(),
);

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
  Future<List<InvoiceBalance>> outstanding() async {
    // Счета берутся НЕ ТОЛЬКО со статусом `open`.
    //
    // `outstandingDebts` специально переписан так, чтобы долг определялся
    // арифметикой (`paid` против `total`), а не флагом: счёт, закрытый
    // оплатой, по которой потом оформили возврат, обязан вернуться в долги —
    // деньги пациенту отдали, услуга осталась неоплаченной. Но сюда правка не
    // дошла, и запрос по-прежнему отсекал такие счета ДО расчёта: исправление
    // не доходило до экрана вообще.
    //
    // Аннулированные отсекаем в запросе — они долгом не станут никогда, и
    // тащить их через сеть незачем.
    // Открытые счета — все: это и есть долги, их немного по природе.
    // Оплаченные — только за последние [kReopenWindowDays] дней: они нужны
    // лишь ради одного случая — платёж по счёту вернули, и долг снова возник.
    // Читать ВСЕ оплаченные счета клиники за всю историю значило бы, что
    // экран долгов тяжелеет с каждым оплаченным счётом навсегда.
    final since = DateTime.now().subtract(
      const Duration(days: kReopenWindowDays),
    );
    final sinceIso =
        '${since.year.toString().padLeft(4, '0')}-'
        '${since.month.toString().padLeft(2, '0')}-'
        '${since.day.toString().padLeft(2, '0')}';
    final snaps = await Future.wait([
      _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('status', isEqualTo: kInvoiceOpen)
          .limit(kPeriodScanCeiling)
          .get(),
      _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('status', isEqualTo: kInvoicePaid)
          .where('day', isGreaterThanOrEqualTo: sinceIso)
          .limit(kPeriodScanCeiling)
          .get(),
    ]);
    final invoices = [
      for (final snap in snaps)
        for (final d in snap.docs) Invoice.fromMap({...d.data(), 'id': d.id}),
    ];
    if (invoices.isEmpty) return const <InvoiceBalance>[];

    final payments = await _paymentsFor(invoices.map((i) => i.id).toList());
    return outstandingDebts(balancesOf(invoices, payments));
  }

  /// Окно, в котором оплаченный счёт проверяется на возврат платежа.
  ///
  /// Полгода: возврат по счёту старше этого — исключительный случай, а без
  /// окна экран долгов перечитывал бы всю историю оплаченных счетов.
  static const int kReopenWindowDays = 180;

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
  Future<List<Payment>> _paymentsFor(List<String> invoiceIds) async {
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
