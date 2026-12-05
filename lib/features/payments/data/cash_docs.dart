/// Построение денежных документов кассы — ЧИСТЫЕ функции.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ РЕПОЗИТОРИЕВ. Правила Firestore (docs/finance/PLAN.md §2)
/// закрыли набор ключей каждого денежного документа (`hasOnly`) и связали
/// записи пакетами. Ошибка в одном ключе — это отказ кассиру с непрозрачным
/// «недостаточно прав» прямо перед пациентом, причём ловится она только на
/// эмуляторе. Репозиторий с Firestore внутри без эмулятора не проверить, а
/// эти функции проверяются обычным Dart-тестом — в том числе сторожем
/// `test/cash_data_rules_keys_test.dart`, который сверяет ключи с текстом
/// `firestore.rules`.
///
/// Серверное время передаётся аргументом [serverTime]: в репозитории это
/// `FieldValue.serverTimestamp()`, в тесте — любая метка. Правила требуют
/// `created_at == request.time`, и клиентская метка времени была бы отказом.
library;

import '../../../core/auth/clinic_types.dart' show clinicToday;
import '../../../core/utils/formatters.dart' show formatMoney;
import '../../finance/domain/cash_adjustment.dart';
import '../../finance/domain/cash_register.dart';
import '../../finance/domain/payment_refund.dart';
import '../../finance/domain/shift_report.dart';
import '../domain/cash_expense.dart' show validateVoidReason;
import '../domain/cash_shift.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';
import '../domain/refund_lines.dart';

/// Ошибка проведения денежной операции с уже готовым для показа русским
/// текстом (`toString()` возвращает сообщение как есть, поэтому
/// `friendlyError` отдаёт его без технических префиксов).
///
/// Живёт здесь, а не в репозитории, чтобы чистые построители могли бросать
/// её без цикла импортов; `payments_repository.dart` реэкспортирует её, и
/// экраны продолжают импортировать её оттуда.
class PaymentException implements Exception {
  const PaymentException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Текст отказа при попытке провести деньги без открытой смены.
const String kNoShiftMessage =
    'Смена не открыта — откройте смену в кассе, чтобы принимать и выдавать '
    'деньги.';

/// Минимальная длина причины изъятия (правило `cash_withdrawals`).
///
/// Раньше причина была необязательной, и изъятие «без слов» нельзя было
/// объяснить при сверке: деньги ушли, а куда — неизвестно.
const int kWithdrawalReasonMinLength = 3;

/// Минимальная длина объяснения расхождения при закрытии смены (правило
/// `cash_shifts`: `difference_reason` от 10 символов при difference ≠ 0).
const int kDifferenceReasonMinLength = 10;

// ─────────────────────────────────────────────────────────────────────────────
// Касса для денежной записи
// ─────────────────────────────────────────────────────────────────────────────

/// К какой кассе и смене относится денежная запись.
///
/// Правило `cashOpenOk` пропускает запись в двух случаях: касса своей
/// клиники держит ИМЕННО эту открытую смену (`register_id` + `shift_id`) —
/// либо право `cash.override` и причина от 10 символов БЕЗ смены. Третьего
/// нет, поэтому и здесь ровно два конструктора.
class CashLock {
  const CashLock.shift({required this.registerId, required String this.shiftId})
    : overrideReason = null;

  const CashLock.override({required this.registerId, required String reason})
    : shiftId = null,
      overrideReason = reason;

  /// Касса `{clinic}__main`.
  final String registerId;

  /// Открытая смена кассы; `null` — операция по исключению «без смены».
  final String? shiftId;

  /// Причина исключения (`override_reason`), только при [shiftId] == null.
  final String? overrideReason;

  bool get isOverride => shiftId == null;

  /// Поля документа. `register_id` пишется и у исключения: правило это
  /// допускает, а отчёт видит, через какую кассу прошли деньги.
  Map<String, dynamic> toFields() => <String, dynamic>{
    'register_id': registerId,
    'shift_id': ?shiftId,
    'override_reason': ?overrideReason,
  };
}

/// Касса для записи: открытая смена — если она есть, иначе исключение с
/// причиной, иначе понятный отказ.
///
/// Причину исключения при ОТКРЫТОЙ смене не используем намеренно: запись без
/// `shift_id`, сделанная во время смены, всё равно отнеслась бы к ней по
/// времени (`belongsToShift`), но в отчётах числилась бы «исключением».
CashLock cashLockFor({
  required String clinicId,
  required String? openShiftId,
  String? overrideReason,
}) {
  final rid = cashRegisterId(clinicId);
  if (openShiftId != null && openShiftId.isNotEmpty) {
    return CashLock.shift(registerId: rid, shiftId: openShiftId);
  }
  final reason = overrideReason?.trim() ?? '';
  if (reason.isEmpty) throw const PaymentException(kNoShiftMessage);
  if (reason.length < kOverrideReasonMinLength) {
    throw const PaymentException(
      'Касса закрыта. Операция без смены проводится только как исключение — '
      'опишите причину не короче $kOverrideReasonMinLength символов: она '
      'попадёт в документ, отчёты и журнал.',
    );
  }
  return CashLock.override(registerId: rid, reason: reason);
}

// ─────────────────────────────────────────────────────────────────────────────
// Платёж
// ─────────────────────────────────────────────────────────────────────────────

/// Способ оплаты после нормализации разбивки.
typedef PaymentMethodChoice = ({String method, Map<String, num>? splits});

/// Нормализует способ и разбивку так, как их требуют правила `payAmountsOk`:
/// `splits` — только у `mixed`, только известные способы, без отрицательных
/// частей, в сумме равны итогу; одиночный способ — из перечня.
///
/// Нулевые части выбрасываются; разбивка, свёвшаяся к одному способу,
/// становится обычным одиночным платежом (так было и раньше — существующие
/// вызовы регистратуры не меняются).
PaymentMethodChoice normalizePaymentMethod({
  required String method,
  Map<String, num>? splits,
  required num total,
}) {
  final nonZero = <String, num>{
    if (splits != null)
      for (final e in splits.entries)
        if (e.value != 0) e.key: e.value,
  };
  for (final e in nonZero.entries) {
    if (!kPayMethods.contains(e.key)) {
      throw PaymentException('Неизвестный способ оплаты в разбивке: ${e.key}.');
    }
    if (e.value < 0) {
      // Отрицательная наличная часть уменьшала бы ожидаемый остаток ящика —
      // то есть вынимала бы наличные без недостачи при сверке.
      throw const PaymentException('Часть оплаты не может быть отрицательной.');
    }
  }
  if (nonZero.length > 1) {
    final sum = nonZero.values.fold<num>(0, (a, b) => a + b);
    if (!sameMoney(sum, total)) {
      throw PaymentException(
        'Сумма по способам оплаты ($sum) не совпадает с итогом ($total).',
      );
    }
    return (method: kPayMixed, splits: nonZero);
  }
  if (nonZero.length == 1) return (method: nonZero.keys.first, splits: null);
  if (!kPayMethods.contains(method)) {
    throw PaymentException(
      method == kPayMixed
          ? 'Смешанная оплата без разбивки по способам — укажите, сколько '
                'каким способом.'
          : 'Неизвестный способ оплаты: $method.',
    );
  }
  return (method: method, splits: null);
}

/// Документ платежа `payments/{id}` для создания.
///
/// Ключи — подмножество `paymentKeys()` правил. `refunded_amount` здесь НЕТ:
/// правила не пускают его на создании (возврат бывает только документом
/// возврата), поэтому новый платёж до первого возврата читается по старой
/// схеме — и это корректно: без возвратов схемы не различаются.
///
/// `cash_amount`/`card_amount`/`transfer_amount` пишутся всегда и ровно по
/// разбивке: правило `partsMatch` сверяет их с `method`/`splits` точным
/// равенством, а ящик считается именно по ним.
Map<String, dynamic> buildPaymentDoc({
  required String clinicId,
  String? patientId,
  required String patientName,
  String? mrn,
  String? visitId,
  String? invoiceId,
  required List<PaymentItem> items,
  required String method,
  Map<String, num>? splits,
  String? note,
  String? fiscalNumber,
  String? discountReason,
  required String day,
  required CashLock lock,
  required String? createdBy,
  required Object serverTime,
}) {
  final total = items.fold<num>(0, (acc, i) => acc + i.subtotal);
  final gross = items.fold<num>(0, (acc, i) => acc + i.gross);
  final choice = normalizePaymentMethod(
    method: method,
    splits: splits,
    total: total,
  );
  final amounts = paymentMethodAmounts(
    method: choice.method,
    splits: choice.splits,
    total: total,
  );
  final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
  return <String, dynamic>{
    'clinic_id': clinicId,
    'patient_id': ?blankToNull(patientId),
    'patient_name': name,
    'mrn': ?blankToNull(mrn),
    'visit_id': ?blankToNull(visitId),
    'invoice_id': ?blankToNull(invoiceId),
    'items': items.map((i) => i.toMap()).toList(),
    'total': total,
    // Итог до скидок — чтобы отчёт и аудит видели не только конечную сумму,
    // но и то, сколько отдали и почему.
    'gross_total': gross,
    'discount_reason': ?blankToNull(discountReason),
    'method': choice.method,
    'splits': ?choice.splits,
    ...amounts.toFields(),
    'status': kPayPaid,
    'note': ?blankToNull(note),
    // Пустой номер не пишем: отсутствие поля — «чек не привязан», и это
    // должно отличаться от привязанной пустой строки.
    'fiscal_number': ?blankToNull(fiscalNumber),
    'day': day,
    ...lock.toFields(),
    'created_by': createdBy,
    'created_at': serverTime,
  };
}

/// Правка приёма в ТОМ ЖЕ пакете, что и платёж за него.
///
/// Раньше это были две записи: сбой между ними давал «деньги взяты, приём
/// ждёт оплаты», и кассир брал деньги второй раз. Правила теперь пропускают
/// `awaiting_payment → paid` только с `payment_id` платежа этого приёма, а
/// платёж с `visit_id` — только если приём в итоге пакета оплачен им же.
///
/// [invoiceId] — частичная оплата посещения (K2, фаза 4б «Ибн Сина»):
/// остаток ушёл счётом ТЕМ ЖЕ пакетом, и посещение ссылается на него.
/// Правила принимают ссылку только переходом «ждёт оплаты → оплачен» и
/// только на счёт, созданный этим пакетом (`visitPartialOk`); без неё
/// посещение — ровно прежнее.
Map<String, dynamic> buildVisitPaidUpdate({
  required String paymentId,
  required String? by,
  required Object serverTime,
  String? invoiceId,
}) => <String, dynamic>{
  'status': 'paid',
  'payment_id': paymentId,
  'invoice_id': ?invoiceId,
  'paid_at': serverTime,
  'updated_by': by,
  'updated_at': serverTime,
};

// ─────────────────────────────────────────────────────────────────────────────
// Частичная оплата посещения: остаток — счётом тем же пакетом (K2)
// ─────────────────────────────────────────────────────────────────────────────

/// Остаток посещения в долг (K2, фаза 4б «Ибн Сина»): строки счёта на
/// остаток, который уходит ТЕМ ЖЕ пакетом, что платёж части и отметка
/// посещения «оплачен» (см. `PaymentsRepository.create`, `visitDebt`).
///
/// Раньше меньшая сумма за посещение проходила только скидкой: остаток либо
/// прощали правом `payments.discount`, либо пациента не принимали, а долг
/// заводили руками в «Долгах» — отдельной записью, которая могла не
/// случиться, и посещение «оплачено» без следа, что половина в долг.
class VisitDebt {
  const VisitDebt(this.items);

  /// Строки счёта (без скидки — она вся в платеже, см.
  /// `planVisitPartialPayment`).
  final List<PaymentItem> items;

  /// Итог счёта — сколько в долг.
  num get total => items.fold<num>(0, (s, i) => s + i.subtotal);
}

/// Id счёта на остаток — из id попытки оплаты, а не новый на каждый
/// повтор: попытка, ушедшая в очередь без связи, и её повтор пишут ОДИН
/// счёт (как `__payout` у выплаты процента). Правило `visitPartialOk`
/// требует, чтобы счёта до пакета не было, — повтор уже проведённой
/// попытки находит платёж раньше (`_existing`) и пакета не пишет.
String visitDebtInvoiceId(String paymentId) => '${paymentId}__debt';

/// Пометка платежа части посещения: сколько ушло в долг и где его гасить.
String visitDebtNote(num debt) =>
    '$kVisitDebtNotePrefix${formatMoney(debt.toString())} — счёт на '
    'пациента, оплата в «Долгах»';

/// Можно ли оплатить приём платежом [paymentId]: `null` — можно, иначе
/// текст отказа.
///
/// [status]/[paidBy] — статус приёма и его `payment_id`. Приём, оплаченный
/// ЭТИМ ЖЕ платежом, — повтор той же попытки (связь пропала после записи),
/// и это не ошибка. Оплаченный ДРУГИМ платежом — повторная оплата: правила
/// и так отклонят второй платёж целиком, но кассир должен прочитать, что
/// деньги уже взяты, а не «недостаточно прав».
String? visitPaymentBlock({
  required String? status,
  required String? paidBy,
  required String paymentId,
}) {
  if (status == 'awaiting_payment') return null;
  if (paidBy != null && paidBy.isNotEmpty && paidBy == paymentId) return null;
  if (status == 'paid' || status == 'done') {
    return 'Приём уже оплачен — повторная оплата не проводится. Если оплату '
        'нужно исправить, оформите возврат в кассе.';
  }
  return 'Приём закрыт (отменён или неявка) — оплатить его нельзя.';
}

/// Ключи, которые правка приёма при смене статуса трогать НЕ должна
/// (`visitStatusOk` в firestore.rules). Сторож сверяет их с правилами.
const List<String> kVisitPinnedKeys = <String>[
  'day',
  'queue_number',
  'mrn',
  'created_by',
  'service_price',
  'service_id',
  'patient_id',
  'patient_name',
  // Направление и снимок его названия — история приёма: переименование
  // направления не должно её переписывать, и смена статуса тоже.
  'referral',
  'referral_name',
  // Строки посещения из нескольких услуг — то, за что платят, как и
  // service_price: под видом оплаты иначе переписали бы состав (оплачены
  // два анализа — в посещении пять) или цену строки (C2).
  'items',
];

/// Счёт СТАРОЙ схемы: закрыт оплатой до обновления, а долг вернулся после
/// возврата. Новые счета возврат переоткрывает сам (решение D-3); такому
/// правила оплату не дают — её даст перенос данных (миграция `paid_amount`).
const String kLegacyReopenedInvoiceMessage =
    'Счёт закрыт оплатой ещё до обновления кассы, а долг по нему вернулся '
    'после возврата денег. Принять оплату по такому счёту можно будет после '
    'переноса данных счетов — сообщите руководителю. Обычным платежом её не '
    'проводите: услуга попала бы в выручку дважды.';

/// Оплата по счёту без связи с сервером: `paid_amount` счёта неизвестен.
const String kInvoiceOfflineMessage =
    'Оплату по счёту без связи с сервером не провести: нужно знать, сколько '
    'по нему уже приняли, иначе сервер отклонит запись позже, когда деньги '
    'уже будут в кассе. Проверьте интернет и повторите.';

/// Правка счёта ТЕМ ЖЕ пакетом, что и платёж по нему (решение D-3).
class InvoicePaymentUpdate {
  const InvoicePaymentUpdate({
    required this.fields,
    required this.settles,
    required this.paidAfter,
  });

  /// Поля правки `invoices/{id}`.
  final Map<String, dynamic> fields;

  /// Платёж доводит `paid_amount` до итога — счёт тем же пакетом «оплачен».
  final bool settles;

  /// `paid_amount` счёта после пакета.
  final num paidAfter;
}

/// Правка счёта при платеже [paymentId] на [amount].
///
/// `paid_amount` — ровно прежний (у счёта старше поля — 0, как считают
/// правила) плюс итог платежа; `last_payment_id` — этот платёж. Дошли до
/// итога (с точностью до полтыйына) — тем же пакетом `status: paid`,
/// `settle_payment_id`, кто и когда закрыл.
///
/// РАНЬШЕ «закрыт ли счёт» решала арифметика клиента по всем платежам, а
/// правила принимали закрытие ЛЮБЫМ платежом по счёту — копеечным или
/// старым частичным. Теперь решение — по `paid_amount`, ровно как в правиле
/// `invoicePaying`: иначе клиент закрывал бы счёт, который правила считают
/// открытым (у счёта до миграции), и получал отказ перед пациентом.
///
/// [invoice] — СВЕЖИЙ счёт с сервера: правило сверяет `paid_amount ==
/// прежний + сумма`, и копия из кэша без чужой оплаты дала бы отказ.
InvoicePaymentUpdate buildInvoicePaymentUpdate({
  required Invoice invoice,
  required String paymentId,
  required num amount,
  required String? by,
  required Object serverTime,
}) {
  if (invoice.isCancelled) {
    throw const PaymentException(
      'Счёт аннулирован — оплату по нему принимать нельзя.',
    );
  }
  if (!invoice.isOpen) {
    throw const PaymentException(
      'Счёт уже закрыт оплатой — принимать по нему деньги нельзя.',
    );
  }
  final after = (invoice.paidAmount ?? 0) + amount;
  if (after - invoice.total >= 0.005) {
    throw PaymentException(
      'По счёту можно принять не больше ${moneyText(invoice.total - (invoice.paidAmount ?? 0))} '
      'сом — лишние деньги не сойдутся при закрытии смены.',
    );
  }
  final settles = after - invoice.total > -0.005;
  return InvoicePaymentUpdate(
    fields: <String, dynamic>{
      'paid_amount': after,
      'last_payment_id': paymentId,
      if (settles) 'status': kInvoicePaid,
      if (settles) 'settle_payment_id': paymentId,
      if (settles) 'settled_by': by,
      if (settles) 'settled_at': serverTime,
    },
    settles: settles,
    paidAfter: after,
  );
}

/// Правка счёта ТЕМ ЖЕ пакетом, что и возврат по платежу этого счёта.
///
/// `paid_amount` — прежний (у счёта старше поля — 0) минус сумма возврата;
/// `last_refund_id` — этот возврат. «Оплаченный» счёт, у которого долг
/// вернулся, тем же пакетом снова «открыт» (`settle_payment_id: null`):
/// РАНЬШЕ переход paid → open был закрыт, и вернувшийся долг принять было
/// нельзя вовсе — экран отправлял кассира «к руководителю».
({Map<String, dynamic> fields, bool reopens}) buildInvoiceRefundUpdate({
  required Invoice invoice,
  required String refundId,
  required num amount,
}) {
  final after = (invoice.paidAmount ?? 0) - amount;
  final reopens =
      invoice.status == kInvoicePaid && after - invoice.total < -0.005;
  return (
    fields: <String, dynamic>{
      'paid_amount': after,
      'last_refund_id': refundId,
      if (reopens) 'status': kInvoiceOpen,
      // Явный null, а не удаление поля: правило сверяет значение.
      if (reopens) 'settle_payment_id': null,
    },
    reopens: reopens,
  );
}

/// Аннулирование счёта (`open → cancelled`). Кто и когда — вошедший и
/// серверное время: правило сверяет их с `request.auth.uid`/`request.time`,
/// иначе автором списания долга записывали бы коллегу.
Map<String, dynamic> buildInvoiceCancelUpdate({
  required String reason,
  required String? by,
  required Object serverTime,
}) {
  final r = reason.trim();
  if (r.length < kInvoiceCancelReasonMinLength) {
    throw const PaymentException('Укажите причину аннулирования счёта.');
  }
  return <String, dynamic>{
    'status': kInvoiceCancelled,
    'cancel_reason': r,
    'cancelled_by': by,
    'cancelled_at': serverTime,
  };
}

/// Минимальная длина причины аннулирования счёта (правило `invoices`:
/// `cancel_reason.trim().size() >= 3`).
const int kInvoiceCancelReasonMinLength = 3;

/// Счёт для создания: тот же набор, что и раньше, плюс касса.
///
/// Счёт с ценой выставляется только при открытой смене (или по исключению):
/// иначе долг заводили бы в выходной мимо кассы, и выручка по оказанию
/// появлялась бы вне любой смены.
///
/// `paid_amount: 0` — по новому счёту ещё ничего не принято (решение D-3);
/// дальше его ведут пакеты платежей и возвратов.
Map<String, dynamic> buildInvoiceDoc({
  required String clinicId,
  String? patientId,
  required String patientName,
  String? mrn,
  String? visitId,
  required List<PaymentItem> items,
  String? discountReason,
  String? note,
  required String day,
  required CashLock lock,
  required String? createdBy,
  required Object serverTime,
}) {
  final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
  return <String, dynamic>{
    'clinic_id': clinicId,
    'patient_id': ?blankToNull(patientId),
    'patient_name': name,
    'mrn': ?blankToNull(mrn),
    'visit_id': ?blankToNull(visitId),
    'items': items.map((i) => i.toMap()).toList(),
    'total': items.fold<num>(0, (s, i) => s + i.subtotal),
    'gross_total': items.fold<num>(0, (s, i) => s + i.gross),
    'status': kInvoiceOpen,
    'day': day,
    'discount_reason': ?blankToNull(discountReason),
    'note': ?blankToNull(note),
    ...lock.toFields(),
    'paid_amount': 0,
    'created_by': createdBy,
    'created_at': serverTime,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Возврат
// ─────────────────────────────────────────────────────────────────────────────

/// Пакет возврата: документ `payment_refunds/{refundId}` + правка платежа
/// (+ правка счёта, если платёж был по счёту).
class RefundWrite {
  const RefundWrite({
    required this.refundDoc,
    required this.paymentUpdate,
    required this.full,
    required this.refundedAfter,
    this.invoiceId,
    this.invoiceUpdate,
    this.invoiceReopens = false,
  });

  final Map<String, dynamic> refundDoc;
  final Map<String, dynamic> paymentUpdate;

  /// Возврат закрывает платёж целиком.
  final bool full;

  /// `refunded_amount` платежа после пакета.
  final num refundedAfter;

  /// Счёт платежа — его правка идёт тем же пакетом (`null` — платёж без
  /// счёта).
  final String? invoiceId;

  /// Правка счёта (`paid_amount`, `last_refund_id`, при переоткрытии —
  /// статус). `null` ⟺ [invoiceId] == `null`.
  final Map<String, dynamic>? invoiceUpdate;

  /// Возврат переоткрывает «оплаченный» счёт: долг вернулся.
  final bool invoiceReopens;
}

/// Строит пакет возврата и проверяет его доменом (`validateRefund`).
///
/// [payment] — СВЕЖИЙ платёж с сервера, [previous] — все уже оформленные
/// документы возврата этого платежа: правило сверяет `refunded_amount ==
/// прежний + сумма`, и платёж из кэша дал бы отказ.
///
/// Полный возврат ⟺ после пакета вернули всю сумму (с точностью до тыйына);
/// тогда `refunded_amount` пишется РОВНО равным итогу, и вместе с ним
/// `status: refunded`, `refund_day`, `refunded_by`, `refunded_at` — так их
/// видят экраны и отчёты старой схемы. При частичном статус и день не
/// трогаются вовсе: правило это запрещает, а старые экраны читали бы
/// `refund_day` как «возвращён целиком».
///
/// Накопленные возвраты по способам (`refunded_cash`/`card`/`transfer`)
/// пишутся ВСЕГДА — прежние (у платежа без полей — 0, как считают правила)
/// плюс части этого возврата. Правило сверяет каждый с частью платежа этим
/// способом: раньше предел стоял на один документ, и тремя возвратами
/// наличными выносили из ящика больше, чем пришло наличными.
///
/// [invoice] — СВЕЖИЙ счёт платежа с сервера, обязателен при
/// `payment.invoiceId != null`: возврат по такому платежу уменьшает
/// `paid_amount` счёта тем же пакетом (и переоткрывает «оплаченный»).
RefundWrite buildRefundWrite({
  required Payment payment,
  required MethodAmounts amounts,
  required String reason,
  required String refundId,
  required CashLock lock,
  required String clinicId,
  required String day,
  required String? by,
  required Object serverTime,
  Iterable<PaymentRefund> previous = const <PaymentRefund>[],
  String? fiscalNumber,
  bool strictMethods = true,
  Invoice? invoice,
  List<RefundLine>? lines,
  PreviousRefundLines? previousLines,
}) {
  if (payment.status != kPayPaid) {
    throw const PaymentException(
      'Платёж уже возвращён полностью — повторный возврат невозможен.',
    );
  }
  // Возврат по строкам (K1, фаза 4б): сумма возврата — это сумма строк.
  // Правила строки не пересчитывают (циклов нет), поэтому сверка — здесь,
  // до любой записи: иначе документ говорил бы «вернули Глюкозу», а денег
  // выдали бы на другую сумму.
  //
  // [previousLines] — строки ВСЕХ прежних возвратов платежа, свежие с
  // сервера (как [payment] и [previous]): без них окно, открытое до чужого
  // возврата той же строки, вернуло бы её второй раз (ревью фазы 4б,
  // [refundLinesFreshProblem]). Не прочитаны — возврата по строкам нет.
  final picked = (lines == null || lines.isEmpty) ? null : lines;
  if (picked != null) {
    if (!sameMoney(refundLinesTotal(picked), amounts.total)) {
      throw PaymentException(refundLinesMismatchText(refundLinesTotal(picked)));
    }
    if (previousLines == null) {
      throw const PaymentException(
        'Прежние возвраты этого платежа по строкам не прочитаны — какие '
        'строки свободны, неизвестно. Обновите данные и повторите.',
      );
    }
    final problem = refundLinesFreshProblem(
      payment: payment,
      previous: previousLines,
      picked: picked,
    );
    if (problem != null) throw PaymentException(problem);
  }
  final invoiceId = blankToNull(payment.invoiceId);
  if (invoiceId != null && (invoice == null || invoice.id != invoiceId)) {
    throw const PaymentException(
      'Платёж был по счёту, но сам счёт не прочитан — возврат должен '
      'вернуть долг по счёту тем же действием. Обновите данные и повторите.',
    );
  }
  final error = validateRefund(
    payment: payment,
    amounts: amounts,
    reason: reason,
    previous: previous,
    strictMethods: strictMethods,
  );
  if (error != null) throw PaymentException(error);

  final amount = amounts.total;
  var after = (payment.refundedAmount ?? 0) + amount;
  final full = sameMoney(after, payment.total);
  if (full) after = payment.total;

  final refundDoc = <String, dynamic>{
    'clinic_id': clinicId,
    'payment_id': payment.id,
    // Счёт платежа: правило сверяет его с платежом, а правило счёта — с
    // собой, иначе возвратом одного платежа переоткрывали бы чужой счёт.
    'invoice_id': ?invoiceId,
    'amount': amount,
    ...amounts.toFields(),
    'reason': reason.trim(),
    ...lock.toFields(),
    'refund_day': day,
    'fiscal_number': ?blankToNull(fiscalNumber),
    // Какие строки возвращены (K1) — только у возврата по строкам; возврат
    // суммой пишется без ключа, как раньше.
    if (picked != null) 'items': [for (final l in picked) l.toMap()],
    'created_by': by,
    'created_at': serverTime,
  };
  final was = payment.refundedParts ?? MethodAmounts.zero;
  final paymentUpdate = <String, dynamic>{
    'refunded_amount': after,
    'last_refund_id': refundId,
    'refunded_cash': was.cash + amounts.cash,
    'refunded_card': was.card + amounts.card,
    'refunded_transfer': was.transfer + amounts.transfer,
    if (full) 'status': kPayRefunded,
    if (full) 'refund_day': day,
    if (full) 'refunded_by': by,
    if (full) 'refunded_at': serverTime,
    'updated_by': by,
    'updated_at': serverTime,
  };
  final inv = invoiceId == null
      ? null
      : buildInvoiceRefundUpdate(
          invoice: invoice!,
          refundId: refundId,
          amount: amount,
        );
  return RefundWrite(
    refundDoc: refundDoc,
    paymentUpdate: paymentUpdate,
    full: full,
    refundedAfter: after,
    invoiceId: invoiceId,
    invoiceUpdate: inv?.fields,
    invoiceReopens: inv?.reopens ?? false,
  );
}

/// Правка назначения лаборатории, отменённого возвратом его строки (K1,
/// фаза 4б): «назначено» → «отменено» со ссылкой на документ возврата
/// [refundId] и номер строки [line] в его `items`.
///
/// Ключи — ровно ветка правил `orders` «возврат строки отменяет её
/// назначения» (`touched().hasOnly([...cancel_refund_id...])`): её дают
/// держателю `payments.refund`, у которого `orders.write` нет (кассир).
/// `clinic_id` не пишется: ключа в той ветке нет. Сверяет
/// `test/cash_data_rules_keys_test.dart`.
Map<String, dynamic> buildRefundOrderCancel({
  required String refundId,
  required int line,
  required String reason,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'status': 'cancelled',
  'cancel_reason': reason,
  'cancel_refund_id': refundId,
  'cancel_refund_line': line,
  'updated_by': by,
  'updated_at': serverTime,
};

// ─────────────────────────────────────────────────────────────────────────────
// Внесения, корректировки, расходы, изъятия, сторно
// ─────────────────────────────────────────────────────────────────────────────

/// Внесение наличных или корректировка (`cash_adjustments`).
///
/// * внесение и корректировка ОТКРЫТОЙ смены — [lock] с открытой сменой
///   (исключение «без смены» правила здесь не допускают);
/// * поправка ЗАКРЫТОЙ смены — [targetShiftId] и БЕЗ `shift_id`: открытую
///   смену она не трогает, документ закрытой смены не меняется, отчёты
///   показывают «скорректировано после закрытия: ±N».
Map<String, dynamic> buildAdjustmentDoc({
  required String clinicId,
  required String type,
  required num amount,
  required String method,
  required String reason,
  required String day,
  CashLock? lock,
  String? targetShiftId,
  String? targetRegisterId,
  required String? createdBy,
  required Object serverTime,
}) {
  final error = validateAdjustment(
    type: type,
    amount: amount,
    method: method,
    reason: reason,
  );
  if (error != null) throw PaymentException(error);
  final target = blankToNull(targetShiftId);
  if (target != null && type == kAdjDeposit) {
    throw const PaymentException(
      'Внесение — это наличные в ящик открытой смены; закрытую смену '
      'исправляют корректировкой.',
    );
  }
  final Map<String, dynamic> cash;
  if (target != null) {
    cash = <String, dynamic>{
      'register_id': targetRegisterId ?? cashRegisterId(clinicId),
      'target_shift_id': target,
    };
  } else {
    if (lock == null || lock.isOverride) {
      throw PaymentException(
        type == kAdjDeposit
            ? 'Внесение возможно только в открытую смену.'
            : 'Корректировка без указания смены — только в открытую смену. '
                  'Чтобы исправить закрытую, выберите её.',
      );
    }
    cash = <String, dynamic>{
      'register_id': lock.registerId,
      'shift_id': lock.shiftId,
    };
  }
  return <String, dynamic>{
    'clinic_id': clinicId,
    ...cash,
    'type': type,
    'amount': amount,
    'method': method,
    'reason': reason.trim(),
    'day': day,
    'created_by': createdBy,
    'created_at': serverTime,
  };
}

/// Расход кассы (`cash_expenses`). Смена нужна при ЛЮБОМ способе: без неё
/// безналичный расход не попадал бы ни в одну сверку.
///
/// [payrollRunId] — только для выплаты процента, которая уходит ОДНИМ пакетом
/// с отметкой начисления (`payroll_runs.paid_at`); обычный расход его не
/// несёт — правило такой расход кассира отклонит.
Map<String, dynamic> buildExpenseDoc({
  required String clinicId,
  required num amount,
  required String category,
  String? description,
  required String method,
  required String day,
  required CashLock lock,
  String? payrollRunId,
  required String? createdBy,
  required Object serverTime,
}) {
  if (amount <= 0) {
    throw const PaymentException('Сумма расхода должна быть больше нуля.');
  }
  if (!kPayMethods.contains(method)) {
    throw PaymentException('Неизвестный способ оплаты расхода: $method.');
  }
  final cat = category.trim();
  if (cat.isEmpty) throw const PaymentException('Укажите статью расхода.');
  return <String, dynamic>{
    'clinic_id': clinicId,
    'amount': amount,
    'category': cat,
    'description': ?blankToNull(description),
    'method': method,
    'day': day,
    ...lock.toFields(),
    'payroll_run_id': ?blankToNull(payrollRunId),
    'created_by': createdBy,
    'created_at': serverTime,
  };
}

/// Изъятие наличных (`cash_withdrawals`). Причина обязательна.
Map<String, dynamic> buildWithdrawalDoc({
  required String clinicId,
  required num amount,
  required String reason,
  required String day,
  required CashLock lock,
  required String? createdBy,
  required Object serverTime,
}) {
  if (amount <= 0) {
    throw const PaymentException('Сумма изъятия должна быть больше нуля.');
  }
  final r = reason.trim();
  if (r.length < kWithdrawalReasonMinLength) {
    throw const PaymentException(
      'Укажите причину изъятия (инкассация, размен, хознужды…) — без неё '
      'изъятие не объяснить при сверке.',
    );
  }
  return <String, dynamic>{
    'clinic_id': clinicId,
    'amount': amount,
    'reason': r,
    'day': day,
    ...lock.toFields(),
    'created_by': createdBy,
    'created_at': serverTime,
  };
}

/// Сторно расхода или изъятия: все четыре поля гашения одним переходом
/// (правило требует и `hasOnly`, и `hasAll`).
Map<String, dynamic> buildVoidUpdate({
  required String reason,
  required String? by,
  required Object serverTime,
}) {
  final error = validateVoidReason(reason);
  if (error != null) throw PaymentException(error);
  return <String, dynamic>{
    'voided': true,
    'void_reason': reason.trim(),
    'voided_by': by,
    'voided_at': serverTime,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Касса и смена
// ─────────────────────────────────────────────────────────────────────────────

/// Новая касса `{clinic}__main`: пустая или «усыновившая» открытую смену
/// старой схемы. `last_counted` при создании не пишется — правило его не
/// пускает (подставленный пересчёт «оправдывал» бы любой остаток на начало).
Map<String, dynamic> buildRegisterCreateDoc({
  required String clinicId,
  String? openShiftId,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'name': kMainRegisterName,
  'open_shift_id': blankToNull(openShiftId),
  'updated_at': serverTime,
  'updated_by': by,
};

/// Касса такой, какой её только что записала эта операция ([doc] — ровно
/// то, что ушло в транзакцию, см. [buildRegisterCreateDoc]).
///
/// ЗАЧЕМ. Раньше `ensureRegister` после транзакции перечитывал кассу «с
/// сервера», а на web такое чтение при живой подписке экрана отдаёт вид
/// подписки, который транзакция не обновляет: «документа нет» — и первое
/// открытие смены у «Ибн Сина» (05.12.2026) кончилось «Кассу завести не
/// удалось» при заведённой кассе. Ответ строится из записанного, без
/// чтения.
///
/// Серверная метка ([serverTime] — тот же объект, что лёг в документ) не
/// подменяется временем устройства: момент записи знает только сервер, до
/// его ответа `updatedAt` — `null`, а не «сейчас».
CashRegister registerAsWritten(
  String id,
  Map<String, dynamic> doc, {
  required Object serverTime,
}) => CashRegister.fromMap(<String, dynamic>{
  for (final e in doc.entries)
    if (!identical(e.value, serverTime)) e.key: e.value,
  'id': id,
});

/// Остаток на начало для записи: совпадающий с пересчётом прошлой смены
/// с точностью до тыйына — ровно `last_counted`.
///
/// Правило сверяет `opening_amount == last_counted` ТОЧНЫМ равенством, а
/// домен — `sameMoney`. Без этого остаток 1000.001 прошёл бы проверку на
/// клиенте и получил отказ правил с требованием причины.
num normalizedOpening(CashRegister? register, num opening) {
  final last = register?.lastCounted;
  if (last != null && sameMoney(opening, last)) return last;
  return opening;
}

/// Документ открываемой смены `cash_shifts/{id}` — только пакетом с замком.
Map<String, dynamic> buildShiftOpenDoc({
  required String clinicId,
  required String registerId,
  required String day,
  required num opening,
  String? reason,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'register_id': registerId,
  'day': day,
  'opening_amount': opening,
  'opening_reason': ?blankToNull(reason),
  'status': kShiftOpen,
  'opened_by': by,
  'opened_at': serverTime,
};

/// Замок кассы → новая смена (тем же пакетом, что и смена).
Map<String, dynamic> buildRegisterOpenUpdate({
  required String shiftId,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'open_shift_id': shiftId,
  'updated_at': serverTime,
  'updated_by': by,
};

/// Проверка закрытия смены до записи: `null` — можно закрывать.
String? validateShiftClose({
  required ShiftReport report,
  String? differenceReason,
}) {
  final counted = report.counted;
  if (counted == null) return 'Введите пересчитанную сумму.';
  if (counted < 0) return 'Пересчитанная сумма не может быть отрицательной.';
  final diff = report.difference ?? 0;
  if (!sameMoney(diff, 0) &&
      (differenceReason ?? '').trim().length < kDifferenceReasonMinLength) {
    final what = diff > 0 ? 'Излишек' : 'Недостача';
    return '$what ${moneyText(diff.abs())} сом: объясните расхождение не '
        'короче '
        '$kDifferenceReasonMinLength символов — объяснение останется в '
        'документе смены и в журнале.';
  }
  return null;
}

/// Правка смены при закрытии: снимок отчёта и итоги — ровно те числа,
/// которые сверяют правила (`counted == report.counted`, `expected_amount ==
/// report.expected_cash`, `difference == report.difference`,
/// `difference ≈ counted − expected`).
///
/// Расхождение в пределах тыйына записывается нулём — и в документе, и в
/// снимке одинаково: «недостача 0,00» из-за двоичной арифметики выглядела бы
/// претензией к кассиру.
///
/// `fiscal_gap_count`/`fiscal_gap_reason` НЕ пишутся: закрытие больше не
/// зависит от ККМ, пропуски чеков лежат в `report.fiscal`.
Map<String, dynamic> buildShiftCloseUpdate({
  required ShiftReport report,
  String? differenceReason,
  required String? by,
  required Object serverTime,
}) {
  final error = validateShiftClose(
    report: report,
    differenceReason: differenceReason,
  );
  if (error != null) throw PaymentException(error);
  final counted = report.counted!;
  final raw = report.difference ?? (counted - report.expectedCash);
  final num diff = sameMoney(raw, 0) ? 0 : raw;
  final map = report.toMap()
    ..['counted'] = counted
    ..['difference'] = diff;
  return <String, dynamic>{
    'status': kShiftClosed,
    'counted_amount': counted,
    'expected_amount': report.expectedCash,
    'difference': diff,
    if (diff != 0) 'difference_reason': ?blankToNull(differenceReason),
    'closed_by': by,
    'closed_at': serverTime,
    'report': map,
    'updated_by': by,
    'updated_at': serverTime,
  };
}

/// Освобождение замка при закрытии смены (тем же пакетом).
///
/// `open_shift_id` — ЯВНЫЙ `null`, а не удаление поля: правило сверяет
/// значение после пакета с `null`. `last_counted` — ровно `counted_amount`
/// закрываемой смены (правило сверяет равенством).
Map<String, dynamic> buildRegisterReleaseUpdate({
  required String shiftId,
  required num counted,
  required String? by,
  required Object serverTime,
}) => <String, dynamic>{
  'open_shift_id': null,
  'last_counted': counted,
  'last_closed_shift_id': shiftId,
  'updated_at': serverTime,
  'updated_by': by,
};

/// Отметка «выплачено» на начислении — тем же пакетом, что расход выплаты.
Map<String, dynamic> buildRunPaidUpdate({
  required String? by,
  String? byName,
  required Object serverTime,
}) => <String, dynamic>{
  'paid_at': serverTime,
  'paid_by': by,
  'paid_by_name': ?blankToNull(byName),
};

/// Местный календарный день `YYYY-MM-DD` — день ДЕНЕЖНОГО ДОКУМЕНТА
/// (платёж, возврат, расход, изъятие, корректировка).
///
/// Один формат для всей кассы: `PaymentsRepository.todayIso()` вызывает эту
/// же функцию. Правила проверяют день денежного документа окном [−3; +1]
/// сутки UTC (`isCurrentDay`), так что местный день клиники (UTC+6) в него
/// всегда попадает. Документ в смене вдобавок не может быть раньше дня
/// смены минус сутки (`dayFromShift`): день смены — бишкекский
/// ([shiftOpenDayIso]), а местный день устройства в любом поясе от UTC−12
/// до UTC+14 отстаёт от бишкекского не больше чем на сутки.
///
/// ДЕНЬ ОТКРЫТИЯ СМЕНЫ ЭТОЙ ФУНКЦИЕЙ НЕ ПИШЕТСЯ: правило `shiftOpenDayOk`
/// принимает только бишкекские сегодня или вчера — см. [shiftOpenDayIso].
String localTodayIso([DateTime? now]) {
  final n = now ?? DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

/// День открываемой смены `YYYY-MM-DD` — «сегодня» ПО БИШКЕКУ
/// ([clinicToday]), где бы ни стоял компьютер.
///
/// ЗАЧЕМ. Правило `shiftOpenDayOk` (RV-3) принимает день смены только
/// бишкекские сегодня или вчера — по часам сервера. Раньше смена писала
/// местный день устройства ([localTodayIso]): компьютер с поясом восточнее
/// UTC+6 в последние часы суток (у него уже «завтра») получал отказ, и
/// кассир читал «Недостаточно прав» перед очередью. Бишкекская дата по
/// верным часам проходит всегда, в любом поясе. Дни денежных документов
/// смены остаются местными — см. [localTodayIso], они в допуске
/// `dayFromShift`.
String shiftOpenDayIso([DateTime? now]) => localTodayIso(clinicToday(now));

/// Что сказать, если сервер не принял открытие смены при СВОБОДНОЙ кассе.
///
/// Право на открытие экран уже проверил (кнопку видит только тот, у кого
/// оно есть), так что частая причина — дата: смена открывается бишкекской
/// датой по часам ЭТОГО компьютера, а сервер сверяет её со своими часами.
/// Неверные часы, дата или пояс видны по самой дате — поэтому она в тексте.
/// [deviceDay] ([localTodayIso]) отличается от [shiftDay], когда пояс
/// компьютера — не бишкекский: это и подсказываем словами. Утверждать, что
/// причина именно в дате, нельзя — отсюда «если дата верна».
String shiftOpenDeniedMessage({
  required String shiftDay,
  required String deviceDay,
}) {
  final b = StringBuffer(
    'Сервер не принял открытие смены. Смена открывается датой '
    '${_isoToDmy(shiftDay)} — это «сегодня» по Бишкеку по часам этого '
    'компьютера',
  );
  if (deviceDay != shiftDay) {
    b.write(', а сам компьютер показывает ${_isoToDmy(deviceDay)}');
  }
  b.write(
    '. Проверьте дату и часовой пояс компьютера (нужен Бишкек, UTC+6) и '
    'повторите. Если дата и время верны — обратитесь к администратору: '
    'возможно, у вашей роли нет права открывать смену.',
  );
  return b.toString();
}

String _isoToDmy(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
}

/// Сумма для текста сообщения: целые — без дробной части, иначе два знака.
String moneyText(num v) {
  final rounded = (v * 100).round() / 100;
  return rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toStringAsFixed(2);
}

/// Пустая строка — это «не заполнено», а не значение.
String? blankToNull(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}
