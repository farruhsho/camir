import 'package:cloud_firestore/cloud_firestore.dart';

import 'payment.dart';

/// Счёт пациента (коллекция Firestore `invoices`) — что оказано и сколько
/// должны.
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ СУЩНОСТЬ. Платёж — это факт получения денег, и вся касса на
/// нём держится: сверка смены, остаток в ящике, выручка. Частичная оплата
/// ломает это допущение, потому что оказанное и полученное перестают совпадать.
/// Пытаться выразить долг через платёж — значит либо записать в кассу деньги,
/// которых в ящике нет, либо потерять информацию о том, что услуга оказана.
///
/// Поэтому: СЧЁТ говорит, что оказано и на какую сумму; ПЛАТЁЖ говорит, сколько
/// денег реально пришло. Долг — разница. Выручкой при этом остаются платежи:
/// счёт не выручка, пока по нему не заплатили.
class Invoice {
  const Invoice({
    required this.id,
    this.patientId,
    required this.patientName,
    this.mrn,
    this.visitId,
    required this.items,
    required this.total,
    required this.status,
    required this.day,
    this.discountReason,
    this.note,
    this.createdBy,
    this.createdAt,
    this.cancelReason,
  });

  final String id;
  final String? patientId;
  final String patientName;
  final String? mrn;
  final String? visitId;

  /// Состав счёта — те же строки, что и в чеке, вместе со скидками.
  final List<PaymentItem> items;

  /// Сумма к оплате (после скидок).
  final num total;

  final String status;

  /// День выставления `YYYY-MM-DD`.
  final String day;

  final String? discountReason;
  final String? note;
  final String? createdBy;
  final DateTime? createdAt;
  final String? cancelReason;

  num get grossTotal => items.fold<num>(0, (s, i) => s + i.gross);
  num get discountTotal => items.fold<num>(0, (s, i) => s + i.discount);

  bool get isOpen => status == kInvoiceOpen;
  bool get isCancelled => status == kInvoiceCancelled;

  String get statusLabel => kInvoiceStatusLabels[status] ?? status;

  String get itemsSummary => items
      .map((i) => i.qty > 1 ? '${i.service} ×${i.qty}' : i.service)
      .join(', ');

  factory Invoice.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    final rawItems = (map['items'] as List?) ?? const <dynamic>[];
    return Invoice(
      id: map['id']?.toString() ?? '',
      patientId: str(map['patient_id']),
      patientName: map['patient_name']?.toString() ?? '',
      mrn: str(map['mrn']),
      visitId: str(map['visit_id']),
      items: rawItems
          .whereType<Map>()
          .map((e) => PaymentItem.fromMap(e.cast<String, dynamic>()))
          .toList(),
      total: (map['total'] as num?) ?? 0,
      status: map['status']?.toString() ?? kInvoiceOpen,
      day: map['day']?.toString() ?? '',
      discountReason: str(map['discount_reason']),
      note: str(map['note']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
      cancelReason: str(map['cancel_reason']),
    );
  }
}

/// Счёт выставлен, но оплачен не полностью.
const String kInvoiceOpen = 'open';

/// Счёт закрыт: оплачен целиком.
const String kInvoicePaid = 'paid';

/// Счёт аннулирован (ошибка оформления, пациент отказался до оказания).
const String kInvoiceCancelled = 'cancelled';

const Map<String, String> kInvoiceStatusLabels = <String, String>{
  kInvoiceOpen: 'Не оплачен полностью',
  kInvoicePaid: 'Оплачен',
  kInvoiceCancelled: 'Аннулирован',
};

/// Счёт вместе с тем, сколько по нему уже заплатили.
class InvoiceBalance {
  const InvoiceBalance({required this.invoice, required this.paid});

  final Invoice invoice;

  /// Сумма НЕвозвращённых платежей по счёту.
  ///
  /// Возвращённый платёж не гасит долг: деньги вернулись пациенту, значит он
  /// снова должен. Иначе возврат обнулял бы задолженность бесплатно.
  final num paid;

  /// Остаток долга. Не бывает отрицательным: переплата — это отдельный
  /// разговор (аванс), и превращать её в «минус долг» значило бы прятать её.
  num get due {
    final rest = invoice.total - paid;
    return rest < 0 ? 0 : rest;
  }

  /// Переплата, если платежей больше суммы счёта.
  num get overpaid {
    final rest = paid - invoice.total;
    return rest > 0 ? rest : 0;
  }

  bool get isSettled => due <= 0;

  /// По счёту вообще ничего не платили.
  bool get untouched => paid <= 0;

  /// Счёт помечен оплаченным, но по арифметике не закрыт.
  ///
  /// Так выглядит счёт, по которому платёж вернули: экран обязан объяснить,
  /// почему «оплаченный» счёт снова в списке долгов, иначе кассир решит, что
  /// система сбоит, и примет оплату дважды.
  bool get reopenedByRefund => invoice.status == kInvoicePaid && !isSettled;

  /// Доля оплаченного — для полосы прогресса.
  double get paidShare =>
      invoice.total == 0 ? 1 : (paid / invoice.total).clamp(0, 1).toDouble();
}

/// Сколько ещё можно принять по счёту.
///
/// Отказ принять больше остатка — не придирка: лишние деньги в кассе не
/// объясняются ничем и всплывут расхождением при закрытии смены.
String? validateInvoicePayment({
  required InvoiceBalance balance,
  required num amount,
}) {
  if (balance.invoice.isCancelled) {
    return 'Счёт аннулирован — оплату принимать нельзя.';
  }
  if (amount <= 0) return 'Сумма оплаты должна быть больше нуля.';
  if (amount - balance.due > 0.005) {
    return 'По счёту осталось ${balance.due}. Больше принять нельзя — '
        'лишние деньги не сойдутся при закрытии смены.';
  }
  return null;
}

/// Считает остатки по счетам.
///
/// [payments] — ВСЕ платежи, привязанные к счетам. Возвращённые не засчитываются
/// (см. [InvoiceBalance.paid]).
List<InvoiceBalance> balancesOf(
  List<Invoice> invoices,
  List<Payment> payments,
) {
  final paidBy = <String, num>{};
  for (final p in payments) {
    final id = p.invoiceId;
    if (id == null || id.isEmpty || p.isRefunded) continue;
    paidBy[id] = (paidBy[id] ?? 0) + p.total;
  }
  return <InvoiceBalance>[
    for (final i in invoices)
      InvoiceBalance(invoice: i, paid: paidBy[i.id] ?? 0),
  ];
}

/// Задолженности: счета, по которым ещё не доплатили, самые старые сверху.
///
/// Порядок именно такой, а не по сумме: чем дольше висит долг, тем меньше
/// шансов его вернуть, и разбирать список надо с хвоста, а не с крупных цифр.
///
/// ДОЛГ ОПРЕДЕЛЯЕТСЯ АРИФМЕТИКОЙ, А НЕ СТАТУСОМ. Раньше условием было
/// `invoice.isOpen`, и счёт, закрытый оплатой, уходил из списка НАВСЕГДА: если
/// потом по этому платежу оформляли возврат, `paid` обнулялся, а статус
/// оставался `paid` — долг не возвращался ни в список, ни в сумму
/// задолженности. Деньги пациенту вернули, услуга осталась неоплаченной, и
/// обязательство исчезло из учёта бесследно.
///
/// Переоткрыть счёт статусом нельзя намеренно: правила запрещают переход
/// `paid → open`, чтобы оплаченный счёт не превращали в долг задним числом.
/// Поэтому истина берётся там, где она есть, — в сумме фактических
/// неотменённых платежей против суммы счёта. Статус `paid` остаётся
/// кэшированным выводом, а не источником правды.
List<InvoiceBalance> outstandingDebts(List<InvoiceBalance> balances) {
  final out = balances
      .where((b) => !b.invoice.isCancelled && !b.isSettled)
      .toList();
  out.sort((a, b) {
    final byDay = a.invoice.day.compareTo(b.invoice.day);
    return byDay != 0 ? byDay : b.due.compareTo(a.due);
  });
  return out;
}

/// Общая сумма задолженности.
num totalDebt(List<InvoiceBalance> balances) =>
    outstandingDebts(balances).fold<num>(0, (s, b) => s + b.due);
