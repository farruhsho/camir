/// Чек об оплате и чек возврата — то, что печатается пациенту.
///
/// ЗАЧЕМ. До этого программа после оплаты показывала окно «Чек» только на
/// экране: пациент уходил без бумаги, а клиника без ККМ не могла выдать
/// вообще никакого документа об оплате. Здесь — данные чека, собранные из
/// платежа и возврата одной функцией; вёрстка (лента 80/58 мм, A4) — в
/// `receipt_pdf.dart`, печать — в `receipt_print.dart`.
///
/// ЧЕГО НА ЧЕКЕ НЕТ НАМЕРЕННО:
///  * сквозного номера — его в системе нет, и выдумывать его нельзя. Номер
///    чека — короткий хвост id платежа ([receiptShortNo]), а полный id
///    печатается внизу мелко: по нему платёж находят в программе;
///  * причины исключения «без смены» и причины возврата — это внутреннее
///    объяснение для кассы и журнала, а не для пациента. Сам чек при этом
///    обычный: исключение не делает оплату «не оплатой».
///
/// ЧТО НА ЧЕКЕ ОБЯЗАТЕЛЬНО: возвращённый платёж печатается с пометкой
/// «ВОЗВРАЩЁН полностью / частично», а не как действующий. Бумага уходит из
/// системы и живёт своей жизнью — чек, по которому деньги уже вернули, не
/// должен выглядеть как оплата (принцип проекта о печати погашенного).
library;

import '../../../core/auth/clinic_types.dart';
import '../../finance/domain/payment_refund.dart';
import 'payment.dart';

/// Вид чека.
enum ReceiptKind {
  /// Чек об оплате.
  sale,

  /// Чек возврата («Возврат по чеку № …»).
  refund,
}

/// Строка чека: услуга, количество, цена, скидка по строке.
class ReceiptLine {
  const ReceiptLine({
    required this.name,
    required this.qty,
    required this.price,
    this.discount = 0,
  });

  final String name;
  final int qty;
  final num price;

  /// Скидка по строке, сом (не процент — как и в платеже).
  final num discount;

  num get gross => price * qty;
  num get subtotal => gross - discount;
  bool get hasDiscount => discount > 0;
}

/// Платёж частично или полностью возвращён — с какими суммами.
class ReceiptRefundState {
  const ReceiptRefundState({
    required this.refunded,
    required this.total,
    required this.full,
  });

  /// Сколько по платежу уже вернули.
  final num refunded;

  /// Сумма платежа.
  final num total;

  /// Вернули всё.
  final bool full;

  /// Сколько осталось у клиники.
  num get retained {
    final r = total - refunded;
    return r < 0 ? 0 : r;
  }
}

/// Данные одного чека — без вёрстки.
class ReceiptDoc {
  const ReceiptDoc({
    required this.kind,
    required this.paymentId,
    required this.at,
    required this.day,
    required this.cashier,
    required this.patientName,
    required this.lines,
    required this.total,
    required this.amounts,
    required this.kkmOn,
    this.refundId,
    this.mrn,
    this.refundState,
    this.fiscalNumber,
    this.paymentAt,
    this.paymentDay,
    this.paymentTotal,
    this.debtPayment = false,
    this.visitDebtNote,
    this.sample = false,
  });

  final ReceiptKind kind;

  /// Платёж, по которому чек (у чека возврата — платёж, который вернули).
  final String paymentId;

  /// Документ возврата; `null` у чека об оплате и у возврата старой схемы
  /// (у него документа нет — только отметка на платеже).
  final String? refundId;

  /// Момент операции (серверное время); `null` — не записан.
  final DateTime? at;

  /// День операции `YYYY-MM-DD` — на случай, если момента нет.
  final String day;

  /// Кто провёл операцию (имя кассира).
  final String cashier;

  final String patientName;
  final String? mrn;

  /// Строки чека. У чека возврата — пусто: возврат оформляется суммой по
  /// способам, а не строками, и приписать его конкретным услугам нельзя.
  final List<ReceiptLine> lines;

  /// К оплате (чек об оплате) или сумма возврата (чек возврата).
  final num total;

  /// [total] по способам: чем платили / чем вернули.
  final MethodAmounts amounts;

  /// Модуль «ККМ» у клиники. Выключен — о ККМ на чеке ни слова.
  final bool kkmOn;

  /// Номер чека ККМ (возврата — у чека возврата), если привязан и известен.
  final String? fiscalNumber;

  /// Возвраты по платежу (только у чека об оплате).
  final ReceiptRefundState? refundState;

  /// Чек возврата: когда был исходный платёж и на какую сумму.
  final DateTime? paymentAt;
  final String? paymentDay;
  final num? paymentTotal;

  /// Оплата долга по счёту.
  final bool debtPayment;

  /// Оплата ЧАСТИ посещения (K2): сколько ушло в долг и где гасить —
  /// пометка платежа (`Payment.leftVisitDebt`). Пациент уносит чек на часть
  /// суммы, и без этой строки чек выглядел бы оплатой посещения целиком.
  /// `null` — обычная оплата (в том числе вся «Цадмир»).
  final String? visitDebtNote;

  /// Пробная печать: чек-ОБРАЗЕЦ, не документ об оплате.
  final bool sample;

  bool get isRefund => kind == ReceiptKind.refund;

  /// Стоимость до скидок (сумма строк).
  num get grossTotal => lines.fold<num>(0, (s, l) => s + l.gross);

  /// Скидка по чеку (сумма скидок строк).
  num get discountTotal => lines.fold<num>(0, (s, l) => s + l.discount);

  bool get hasDiscount => discountTotal > 0.005;

  /// Номер чека для печати (короткий хвост id платежа).
  String get shortNo => receiptShortNo(paymentId);

  /// Есть ли номер чека ККМ, который можно напечатать.
  bool get hasFiscal =>
      kkmOn && fiscalNumber != null && fiscalNumber!.trim().isNotEmpty;
}

/// Короткий номер чека — последние шесть знаков id платежа, заглавными.
///
/// Это НЕ сквозная нумерация и НЕ ключ поиска: сквозной нумерации чеков в
/// системе нет, а шести знаков на уникальность не хватает. Номер нужен,
/// чтобы сверить бумагу с экраном глазами; точный id печатается внизу чека.
String receiptShortNo(String id) {
  final t = id.trim();
  if (t.isEmpty) return '—';
  return (t.length <= 6 ? t : t.substring(t.length - 6)).toUpperCase();
}

/// Момент по Бишкеку `ДД.ММ.ГГГГ ЧЧ:ММ`.
///
/// Не по часам устройства: чек печатается на любом компьютере, а время на
/// нём — время клиники (UTC+6, без перехода на летнее). Момента нет —
/// дата из [day] с пометкой, что время не записано, а не «00:00».
String receiptMoment(DateTime? at, String day) {
  String two(int v) => v.toString().padLeft(2, '0');
  if (at != null) {
    final b = at.toUtc().add(kClinicUtcOffset);
    return '${two(b.day)}.${two(b.month)}.${b.year} '
        '${two(b.hour)}:${two(b.minute)}';
  }
  final p = day.split('-');
  if (p.length == 3) return '${p[2]}.${p[1]}.${p[0]} (время не записано)';
  return 'дата не записана';
}

/// Подпись способа оплаты для чека.
String receiptMethodLabel(String method) => method == kPayUnknownMethod
    ? kPayUnknownLabel
    : (kPayMethodLabels[method] ?? method);

/// Чек об оплате по платежу [p].
///
/// [cashier] — имя того, кто провёл платёж (см. `receiptStaffName`).
/// Возвраты берутся из самого платежа (`refunded_amount` или старый статус):
/// по ним печатается пометка «ВОЗВРАЩЁН».
ReceiptDoc receiptOfPayment(
  Payment p, {
  required bool kkmOn,
  required String cashier,
}) {
  final refunded = p.refundedTotal;
  return ReceiptDoc(
    kind: ReceiptKind.sale,
    paymentId: p.id,
    at: p.createdAt,
    day: p.day,
    cashier: cashier,
    patientName: p.patientName,
    mrn: p.mrn,
    lines: <ReceiptLine>[
      for (final it in p.items)
        ReceiptLine(
          name: it.service,
          qty: it.qty,
          price: it.price,
          discount: it.discount,
        ),
    ],
    total: p.total,
    amounts: p.amounts,
    kkmOn: kkmOn,
    fiscalNumber: p.fiscalNumber,
    refundState: refunded > 0.005 || p.isFullyRefunded
        ? ReceiptRefundState(
            refunded: refunded,
            total: p.total,
            full: p.isFullyRefunded,
          )
        : null,
    debtPayment: p.isDebtPayment,
    visitDebtNote: p.leftVisitDebt ? p.note : null,
  );
}

/// Чек возврата по платежу [p].
///
/// [refund] — документ возврата (новая схема). `null` — возврат старой
/// схемы: вся сумма платежа, момент — `refunded_at`, номер чека ККМ —
/// `fiscal_refund_number` платежа. [fiscalNumber] — номер чека ККМ
/// возврата новой схемы, если он известен (модель возврата его пока не
/// читает — тогда номера на чеке просто нет).
///
/// [cashier] — кто оформил возврат.
ReceiptDoc receiptOfRefund(
  Payment p, {
  PaymentRefund? refund,
  required bool kkmOn,
  required String cashier,
  String? fiscalNumber,
}) {
  final legacy = refund == null;
  return ReceiptDoc(
    kind: ReceiptKind.refund,
    paymentId: p.id,
    refundId: refund?.id,
    at: legacy ? p.refundedAt : refund.createdAt,
    day: legacy ? (p.refundDay ?? '') : refund.refundDay,
    cashier: cashier,
    patientName: p.patientName,
    mrn: p.mrn,
    lines: const <ReceiptLine>[],
    total: legacy ? p.total : refund.amount,
    amounts: legacy ? p.amounts : refund.amounts,
    kkmOn: kkmOn,
    fiscalNumber: legacy ? p.fiscalRefundNumber : fiscalNumber,
    paymentAt: p.createdAt,
    paymentDay: p.day,
    paymentTotal: p.total,
    debtPayment: p.isDebtPayment,
  );
}

/// Чек-образец для пробной печати.
///
/// Числа здесь — не данные: чек помечен «ОБРАЗЕЦ» сверху и снизу. Длинное
/// название и скидка нужны, чтобы на пробе было видно перенос строки и
/// выравнивание сумм на узкой ленте; смешанная оплата — разбивку.
ReceiptDoc sampleReceipt({required bool kkmOn, DateTime? now}) => ReceiptDoc(
  kind: ReceiptKind.sale,
  paymentId: 'obrazec',
  at: now ?? DateTime.now(),
  day: '',
  cashier: 'Образец',
  patientName: 'Образец Пациент',
  lines: const <ReceiptLine>[
    ReceiptLine(
      name: 'Пробная услуга с длинным названием для проверки переноса строки',
      qty: 2,
      price: 1500,
      discount: 300,
    ),
    ReceiptLine(name: 'Пробная услуга', qty: 1, price: 800),
  ],
  total: 3500,
  amounts: const MethodAmounts(cash: 1500, card: 2000),
  kkmOn: kkmOn,
  sample: true,
);
