import 'package:cloud_firestore/cloud_firestore.dart';

import '../../payments/domain/payment.dart';

/// Минимальная длина причины возврата.
///
/// Раньше причина была необязательной («Причина (необязательно)» в диалоге,
/// правила её не требовали) — вопреки принципу проекта: денежная запись
/// гасится только с причиной. Планка та же, что у основания скидки.
const int kRefundReasonMinLength = 3;

/// Минимальная длина причины операции вне смены (право `cash.override`).
const int kOverrideReasonMinLength = 10;

/// Возврат по платежу — полный или частичный (коллекция `payment_refunds`).
///
/// Появился, потому что возврат был только полным и жил статусом на самом
/// платеже: вернуть пациенту часть суммы было нельзя, только всё — и тут же
/// провести новую продажу на остаток, что ломало и чек, и аналитику.
///
/// Документ возврата пишется ОДНИМ пакетом с платежом (`refunded_amount`
/// растёт на [amount], при полном возврате — статус `refunded`). Правила
/// проверяют связь через `getAfter`, поэтому возврата без отметки на платеже
/// (и наоборот) не бывает.
class PaymentRefund {
  const PaymentRefund({
    required this.id,
    required this.paymentId,
    required this.amount,
    required this.amounts,
    required this.reason,
    required this.refundDay,
    this.clinicId,
    this.shiftId,
    this.registerId,
    this.createdBy,
    this.createdAt,
    this.overrideReason,
  });

  final String id;
  final String paymentId;

  /// Сумма возврата (KGS «сом»).
  final num amount;

  /// Разбивка возврата по способам (`cash_amount`, `card_amount`,
  /// `transfer_amount`). Из ящика уходит только [MethodAmounts.cash].
  final MethodAmounts amounts;

  final String reason;

  /// День возврата `YYYY-MM-DD` — деньги ушли именно в этот день.
  final String refundDay;

  final String? clinicId;

  /// Смена, в которой отдали деньги. Отчёт смены считает возврат по ней, а
  /// не по смене платежа: платёж могли провести вчера, а наличные ушли из
  /// сегодняшнего ящика.
  final String? shiftId;

  final String? registerId;
  final String? createdBy;
  final DateTime? createdAt;

  /// Причина возврата вне смены (`cash.override`).
  final String? overrideReason;

  bool get isOverride => overrideReason != null;

  /// Сумма сходится с разбивкой. Расхождение — признак битого документа,
  /// который правила при записи не пропустили бы.
  bool get isConsistent => sameMoney(amount, amounts.total);

  factory PaymentRefund.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    final paymentId = str(map['payment_id']);
    final amount = map['amount'];
    final day = str(map['refund_day']);
    // Без платежа, суммы и дня возврат нельзя ни отнести, ни посчитать.
    // Подставить ноль или «сегодня» — значит выдумать деньги; такой документ
    // считается нечитаемым и доходит до экрана как неполнота данных.
    if (paymentId == null) {
      throw const FormatException('payment_refunds: нет payment_id');
    }
    if (amount is! num) {
      throw FormatException('payment_refunds.amount — не число: $amount');
    }
    if (day == null) {
      throw const FormatException('payment_refunds: нет refund_day');
    }
    return PaymentRefund(
      id: map['id']?.toString() ?? '',
      paymentId: paymentId,
      amount: amount,
      // Разбивка обязательна по схеме; если её нет, способ НЕИЗВЕСТЕН —
      // сумма уходит в «способ не распознан», а не в наличные.
      amounts: MethodAmounts.fromFields(map) ?? MethodAmounts(other: amount),
      reason: map['reason']?.toString() ?? '',
      refundDay: day,
      clinicId: str(map['clinic_id']),
      shiftId: str(map['shift_id']),
      registerId: str(map['register_id']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
      overrideReason: str(map['override_reason']),
    );
  }

  /// Поля для записи. `created_at` ставит слой данных серверным временем.
  Map<String, dynamic> toMap() => <String, dynamic>{
    if (clinicId != null) 'clinic_id': clinicId,
    'payment_id': paymentId,
    'amount': amount,
    ...amounts.toFields(),
    'reason': reason,
    if (shiftId != null) 'shift_id': shiftId,
    if (registerId != null) 'register_id': registerId,
    'refund_day': refundDay,
    if (createdBy != null) 'created_by': createdBy,
    if (overrideReason != null) 'override_reason': overrideReason,
  };
}

/// Возврат, приведённый к одному виду: из документа `payment_refunds` или из
/// старого платежа со статусом `refunded`.
///
/// Касса, отчёт смены, история и «Финансы» видят возвраты ТОЛЬКО через
/// [refundEventsOf] — поэтому правило «без двойного учёта» живёт в одном
/// месте, а не в каждом экране.
class RefundEvent {
  const RefundEvent({
    required this.id,
    required this.paymentId,
    required this.day,
    required this.amounts,
    this.shiftId,
    this.registerId,
    this.clinicId,
    this.reason,
    this.createdBy,
    this.at,
    this.legacy = false,
    this.overrideReason,
    this.payment,
  });

  /// id документа возврата, а у старого возврата — `legacy:{paymentId}`.
  final String id;
  final String paymentId;

  /// День возврата `YYYY-MM-DD`; пустая строка — у старого возврата нет
  /// `refund_day` (день неизвестен, см. [hasDay]).
  final String day;

  final MethodAmounts amounts;

  /// Смена, в которой отдали деньги: `shift_id` документа возврата или
  /// `refund_shift_id` старого платежа. НЕ смена платежа.
  final String? shiftId;

  final String? registerId;
  final String? clinicId;
  final String? reason;
  final String? createdBy;

  /// Момент возврата (серверное время), если известен.
  final DateTime? at;

  /// Старый полный возврат без документа.
  final bool legacy;

  final String? overrideReason;

  /// Платёж, если он загружен (у старого возврата — всегда).
  final Payment? payment;

  num get amount => amounts.total;
  bool get hasDay => day.isNotEmpty;
  bool get isOverride => overrideReason != null;

  /// Коллекция и id документа-источника — для ссылки из расшифровки.
  String get sourceCollection => legacy ? 'payments' : 'payment_refunds';
  String get sourceId => legacy ? paymentId : id;
}

/// Все возвраты из двух схем БЕЗ ДВОЙНОГО УЧЁТА.
///
/// * [refunds] — документы `payment_refunds`: каждый — событие.
/// * [refundedPayments] — платежи, возвращённые по старой схеме (статус
///   `refunded`, без `refunded_amount`): каждый — ОДИН полный возврат в день
///   `refund_day` по способам платежа.
///
/// Платёж с полем `refunded_amount` в [refundedPayments] пропускается: его
/// возвраты уже пришли документами. Без этого полный возврат новой схемы
/// (документ + статус `refunded` на платеже) вычитался бы дважды — ровно так
/// когда-то жил «двойной вычет возвратов», найденный тестом с −1000 вместо 0.
///
/// [paymentLookup] — платежи по id, чтобы событию нового возврата досталась
/// ссылка на платёж (пациент, строки чека); его отсутствие суммы не меняет.
List<RefundEvent> refundEventsOf({
  Iterable<PaymentRefund> refunds = const <PaymentRefund>[],
  Iterable<Payment> refundedPayments = const <Payment>[],
  Map<String, Payment> paymentLookup = const <String, Payment>{},
}) {
  final out = <RefundEvent>[];
  final seenDocs = <String>{};
  for (final r in refunds) {
    if (r.id.isNotEmpty && !seenDocs.add(r.id)) continue;
    out.add(
      RefundEvent(
        id: r.id,
        paymentId: r.paymentId,
        day: r.refundDay,
        amounts: r.amounts,
        shiftId: r.shiftId,
        registerId: r.registerId,
        clinicId: r.clinicId,
        reason: r.reason,
        createdBy: r.createdBy,
        at: r.createdAt,
        overrideReason: r.overrideReason,
        payment: paymentLookup[r.paymentId],
      ),
    );
  }
  final seenLegacy = <String>{};
  for (final p in refundedPayments) {
    if (!p.isLegacyRefund) continue;
    if (!seenLegacy.add(p.id)) continue;
    out.add(
      RefundEvent(
        id: 'legacy:${p.id}',
        paymentId: p.id,
        day: p.refundDay ?? '',
        amounts: p.amounts,
        shiftId: p.refundShiftId,
        registerId: p.registerId,
        clinicId: p.clinicId,
        reason: p.refundReason,
        createdBy: p.refundedBy,
        at: p.refundedAt,
        legacy: true,
        payment: p,
      ),
    );
  }
  return out;
}

/// Сколько по платежу ещё можно вернуть по каждому способу.
///
/// [previous] — уже оформленные документы возврата ЭТОГО платежа. Если их
/// сумма не сходится с `refunded_amount` (часть документов не загружена),
/// разбивка остатка неизвестна — возвращается `null`, а не догадка.
MethodAmounts? refundableByMethod(
  Payment payment,
  Iterable<PaymentRefund> previous,
) {
  if (payment.isLegacyRefund) return MethodAmounts.zero;
  // Накопленные по способам на самом платеже (refunded_cash/card/transfer) —
  // ровно то, с чем сверяют правила. Они не зависят от того, все ли
  // документы возврата дочитались, поэтому берутся первыми.
  final parts = payment.refundedParts;
  if (parts != null && sameMoney(parts.total, payment.refundedTotal)) {
    return (payment.amounts - parts).clampNonNegative();
  }
  var done = MethodAmounts.zero;
  for (final r in previous) {
    if (r.paymentId == payment.id) done = done + r.amounts;
  }
  if (!sameMoney(done.total, payment.refundedTotal)) return null;
  return (payment.amounts - done).clampNonNegative();
}

/// Проверка возврата до записи: `null` — можно оформлять, иначе текст ошибки.
///
/// [strictMethods] — возвращать только тем способом, которым платили, и не
/// больше, чем им заплачено. Возврат наличными за оплату картой — известный
/// канал вывода денег из ящика, поэтому по умолчанию запрещён; руководитель
/// может разрешить иначе, передав `false`.
String? validateRefund({
  required Payment payment,
  required MethodAmounts amounts,
  required String? reason,
  Iterable<PaymentRefund> previous = const <PaymentRefund>[],
  bool strictMethods = true,
}) {
  if (payment.isFullyRefunded) return 'Платёж уже возвращён полностью.';
  if (amounts.hasNegative) {
    return 'Сумма возврата не может быть отрицательной.';
  }
  if (amounts.hasUnknown) return 'Укажите способ возврата.';
  if (amounts.total <= 0) return 'Сумма возврата должна быть больше нуля.';
  if ((reason ?? '').trim().length < kRefundReasonMinLength) {
    return 'Укажите причину возврата — она попадёт в документ и в журнал.';
  }
  final left = payment.retainedAmount;
  if (amounts.total - left > 0.005) {
    return 'Вернуть можно не больше $left — остальное уже возвращено.';
  }
  if (strictMethods) {
    final byMethod = refundableByMethod(payment, previous);
    if (byMethod != null) {
      for (final m in kPayMethods) {
        if (amounts.of(m) - byMethod.of(m) > 0.005) {
          final label = (kPayMethodLabels[m] ?? m).toLowerCase();
          return 'Способом «$label» можно вернуть не больше ${byMethod.of(m)}.';
        }
      }
    }
  }
  return null;
}
