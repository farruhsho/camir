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
    this.clinicId,
    this.shiftId,
    this.settlePaymentId,
    this.overrideReason,
    this.paidAmount,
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

  /// Клиника документа — для разреза «по клиникам».
  final String? clinicId;

  /// Смена, в которую выставлен счёт (`shift_id`). Нужна снимку смены
  /// (`report.debt_issued`): без неё «выдано в долг за смену» пришлось бы
  /// угадывать по времени. `null` у счетов старше поля — к смене их относит
  /// общее правило `belongsToShift` (по моменту создания).
  final String? shiftId;

  /// Платёж, которым счёт закрыт полностью (`settle_payment_id`). Правила
  /// требуют его при переходе `open → paid` — и только тем же пакетом, что
  /// сам платёж, доведший `paid_amount` до итога: раньше счёт переводили в
  /// «оплачен» без единого платежа (а потом — любым старым платежом), и
  /// долг исчезал бесследно. При переоткрытии возвратом — снова `null`.
  final String? settlePaymentId;

  /// Причина выставления счёта вне смены (`override_reason`, право
  /// `cash.override`). Счёт вне смены — такое же исключение, как платёж вне
  /// смены: отчёты и журнал обязаны его пометить, а не смешать с обычными.
  final String? overrideReason;

  /// Выставлен ли счёт исключением (вне смены).
  bool get isOverride => overrideReason != null;

  /// ЧИСТАЯ сумма, оставшаяся у клиники по счёту (`paid_amount`): платежи по
  /// счёту минус возвраты по ним. Ведёт её не клиент, а правила: каждый
  /// платёж с `invoice_id` тем же пакетом прибавляет ровно свой `total`,
  /// каждый возврат — вычитает свою сумму. Поэтому правила могут сами
  /// решить, закрыт ли счёт, и не дать аннулировать счёт, по которому
  /// деньги уже взяли.
  ///
  /// `null` — счёт старше поля (до миграции): сколько по нему заплачено,
  /// документ не знает, и подставлять 0 нельзя — это сказало бы «ничего не
  /// платили» про счёт, по которому платили. Долг на экране всё равно
  /// считается арифметикой по платежам ([balancesOf]).
  final num? paidAmount;

  /// Счёт старше поля `paid_amount` (до миграции).
  bool get isLegacyPaidAmount => paidAmount == null;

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
      clinicId: str(map['clinic_id']),
      shiftId: str(map['shift_id']),
      settlePaymentId: str(map['settle_payment_id']),
      overrideReason: str(map['override_reason']),
      paidAmount: map['paid_amount'] as num?,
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

  /// Сумма НЕвозвращённых денег по счёту.
  ///
  /// Возвращённый платёж не гасит долг: деньги вернулись пациенту, значит он
  /// снова должен. Иначе возврат обнулял бы задолженность бесплатно. С
  /// частичными возвратами это верно и для части: вернули 2000 из 5000 —
  /// долг снова 2000.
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
  /// Так выглядит счёт СТАРОЙ схемы, по которому платёж вернули до того, как
  /// правила научились переоткрывать счёт (решение D-3): теперь возврат по
  /// платежу со счётом тем же пакетом снова делает счёт «открытым», и
  /// оплата принимается обычным путём. Оплату по «оплаченному» счёту правила
  /// не принимают, поэтому экран обязан объяснить, почему он в списке долгов
  /// и что делать, — иначе кассир решит, что система сбоит.
  bool get reopenedByRefund => invoice.status == kInvoicePaid && !isSettled;

  /// Можно ли аннулировать счёт: он открыт и по нему ничего не принято — ни
  /// по платежам (арифметика), ни по `paid_amount` (его сверяют правила).
  ///
  /// РАНЬШЕ правила аннулировали и частично оплаченный счёт: принятые деньги
  /// оставались в кассе без основания, а остаток долга исчезал. Теперь это
  /// запрещено и на сервере; частично оплаченный счёт закрывают приёмом
  /// остатка (или возвратом принятого, если услуга не оказана).
  bool get cancellable =>
      invoice.isOpen && untouched && (invoice.paidAmount ?? 0) < 0.005;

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

/// Строки платежа по счёту [invoice] на сумму [amount].
///
/// ЗАЧЕМ. Оплата долга шла одной безымянной строкой «Оплата по счёту от …»
/// без исполнителя: «Выработка» считает процент по строкам ПРОВЕДЁННЫХ
/// платежей, и все услуги, оплаченные через «Долги», уходили в «Без
/// исполнителя» — врачу не начислялось ничего, а начисление за период
/// делается один раз и задним числом не исправляется.
///
/// Теперь платёж раскладывается по строкам счёта пропорционально их суммам,
/// и каждая доля несёт исполнителя своей строки. У счёта с одним
/// исполнителем это точно, у счёта с несколькими — допущение «платили за
/// всё понемногу» (так же раскладывает частичный возврат
/// `retainedItemAmounts`).
///
/// Сумма СНАЧАЛА округляется до тыйына: денег мельче тыйына не бывает, а
/// раньше сумма меньше тыйына (набранная 0,001) давала ПУСТОЙ список, и
/// кассир читал «В чеке нет ни одной услуги.» вместо слов о сумме; три знака
/// после запятой молча округлялись в долях, и платёж расходился с введённым.
/// Окно оплаты долга такой ввод теперь не пропускает
/// (`moneyDecimalsError`), а здесь — гарантия: список НИКОГДА не пуст, а
/// сумма строк равна сумме, округлённой до тыйына. Сумма меньше полутыйына
/// становится одной строкой на 0 — и проведение отказывает словами «Сумма
/// оплаты должна быть больше нуля» (`validateInvoicePayment`).
///
/// Сумма долей равна сумме оплаты ТОЧНО в тыйынах: правило счёта сверяет
/// `paid_amount == прежний + total платежа`, а `total` платежа — сумма его
/// строк. Поэтому доли считаются в целых единицах — сомах, если сумма
/// целая (сложение целых в двоичной плавающей точке точно), иначе тыйынах —
/// с округлением ВНИЗ, а остаток уходит в самую крупную строку. Вниз, а не
/// к ближайшему: при округлении к ближайшему остаток бывает отрицательным, и
/// крупная строка могла бы уйти в минус. Нулевые доли отбрасываются.
///
/// Старый счёт без строк или без единого исполнителя — одна строка [label]
/// на всю сумму, как раньше: раскладывать её по услугам незачем, исполнителя
/// всё равно нет.
List<PaymentItem> invoicePaymentItems({
  required Invoice invoice,
  required num amount,
  required String label,
}) {
  final cents = (amount * 100).round();
  final whole = cents % 100 == 0;
  // Целые — точным целым: 2500, а не 2500.0 из деления тыйынов.
  final rounded = whole ? cents ~/ 100 : cents / 100;
  final single = <PaymentItem>[PaymentItem(service: label, price: rounded)];
  final lines = <PaymentItem>[
    for (final i in invoice.items)
      if (i.subtotal > 0) i,
  ];
  final hasPerformer = lines.any(
    (i) => (i.performerId?.trim() ?? '').isNotEmpty,
  );
  if (!hasPerformer || cents <= 0) return single;
  final weights = <num>[for (final i in lines) i.subtotal];
  final sum = weights.fold<num>(0, (a, b) => a + b);
  if (sum <= 0) return single;

  final perUnit = whole ? 1 : 100;
  final units = whole ? cents ~/ 100 : cents;
  // Крошечная поправка против двоичной дроби: 0.29 × 100 / 1 даёт
  // 28.999999999999996, и без неё доля теряла бы целую единицу.
  final shares = <int>[
    for (final w in weights) ((units * w / sum) + 1e-9).floor(),
  ];
  var big = 0;
  for (var k = 1; k < weights.length; k++) {
    if (weights[k] > weights[big]) big = k;
  }
  shares[big] += units - shares.fold<int>(0, (a, b) => a + b);

  return <PaymentItem>[
    for (var k = 0; k < lines.length; k++)
      if (shares[k] > 0)
        PaymentItem(
          service: '$label · ${lines[k].service}',
          price: whole ? shares[k] : shares[k] / perUnit,
          performerId: lines[k].performerId,
          performerName: lines[k].performerName,
        ),
  ];
}

/// Почему счёт нельзя аннулировать — или `null`, если можно.
///
/// Частично оплаченный счёт не аннулируют (так же решают правила по
/// `paid_amount`): принятые деньги остались бы в кассе без основания, а
/// остаток долга исчез бы без следа. Текст говорит кассиру, что делать.
String? invoiceCancelBlock(InvoiceBalance b) {
  final inv = b.invoice;
  if (inv.isCancelled) return 'Счёт уже аннулирован.';
  if (!inv.isOpen) {
    return 'Счёт закрыт оплатой — аннулировать его нельзя.';
  }
  if (b.cancellable) return null;
  final server = inv.paidAmount ?? 0;
  final taken = b.paid > server ? b.paid : server;
  return 'По счёту уже принято ${_amountText(taken)} сом — аннулировать его '
      'нельзя: принятые деньги остались бы в кассе без основания. Примите '
      'остаток долга. Если услугу не оказали — сначала оформите возврат '
      'принятых денег.';
}

/// Сумма для текста: целые — без дробной части, иначе два знака.
String _amountText(num v) {
  final r = (v * 100).round() / 100;
  return r == r.roundToDouble() ? r.round().toString() : r.toStringAsFixed(2);
}

/// Считает остатки по счетам.
///
/// [payments] — ВСЕ платежи, привязанные к счетам. Засчитывается только то,
/// что осталось у клиники после возвратов ([Payment.retainedAmount]): старый
/// полный возврат — ноль, частичный по новой схеме — сумма минус
/// `refunded_amount`. Раньше условие было «статус не refunded», и частичный
/// возврат долг не возвращал бы вовсе.
List<InvoiceBalance> balancesOf(
  List<Invoice> invoices,
  List<Payment> payments,
) {
  final paidBy = <String, num>{};
  for (final p in payments) {
    final id = p.invoiceId;
    if (id == null || id.isEmpty) continue;
    final kept = p.retainedAmount;
    if (kept <= 0) continue;
    paidBy[id] = (paidBy[id] ?? 0) + kept;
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
/// Правила переводят `paid → open` ТОЛЬКО пакетом возврата по платежу этого
/// счёта (решение D-3, `paid_amount`) — правкой статуса оплаченный счёт в
/// долг задним числом не превратить. Но у счетов старой схемы, по которым
/// вернули деньги до этого, статус остался `paid`. Поэтому истина берётся
/// там, где она есть, — в сумме фактических неотменённых платежей против
/// суммы счёта. Статус `paid` остаётся выводом, а не источником правды.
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
