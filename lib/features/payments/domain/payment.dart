import 'package:cloud_firestore/cloud_firestore.dart';

/// Способы оплаты (значения поля `method` в Firestore).
const String kPayCash = 'cash';
const String kPayCard = 'card';
const String kPayTransfer = 'transfer';

/// Смешанная оплата: сумма разнесена по нескольким способам (см. [Payment.splits]).
/// Это значение поля `method` пишется только для сплит-платежей; в одиночных
/// пикерах способа ([kPayMethods]) оно не участвует.
const String kPayMixed = 'mixed';

/// Способ оплаты → русская подпись. Включает [kPayMixed] для смешанных платежей
/// (одиночные пикеры перебирают [kPayMethods] и его не показывают).
const Map<String, String> kPayMethodLabels = <String, String>{
  kPayCash: 'Наличные',
  kPayCard: 'Карта',
  kPayTransfer: 'Перевод',
  kPayMixed: 'Смешанный',
};

/// Порядок способов для выпадашки (одиночный выбор — без [kPayMixed]).
const List<String> kPayMethods = <String>[kPayCash, kPayCard, kPayTransfer];

/// Проверяет скидки чека и возвращает человеческую ошибку либо `null`.
///
/// Чистая функция: те же правила независимо проверяют firestore.rules, поэтому
/// обойти их, дёрнув Firestore мимо приложения, нельзя.
String? validateDiscounts({
  required List<PaymentItem> items,
  required String? reason,
}) {
  for (final i in items) {
    if (i.discount < 0) {
      return 'Скидка не может быть отрицательной.';
    }
    // Скидка больше стоимости строки означала бы отрицательный чек — то есть
    // выдачу денег из кассы под видом продажи.
    if (i.discount > i.gross) {
      return 'Скидка на «${i.service}» больше стоимости услуги.';
    }
  }
  final total = items.fold<num>(0, (s, i) => s + i.discount);
  if (total > 0 && (reason == null || reason.trim().length < 3)) {
    return 'Укажите основание скидки — оно попадёт в чек и в журнал.';
  }
  return null;
}

/// Считает две денежные суммы равными с точностью до тыйына (страхует от
/// накопленной погрешности `double` при сравнении «распределено == итог»).
bool sameMoney(num a, num b) => (a - b).abs() < 0.005;

/// Статусы платежа.
const String kPayPaid = 'paid';
const String kPayRefunded = 'refunded';

const Map<String, String> kPayStatusLabels = <String, String>{
  kPayPaid: 'Оплачен',
  kPayRefunded: 'Возврат',
};

/// Строка чека: услуга, цена за единицу, количество.
///
/// [serviceId] и [performerId] — ссылки, без которых аналитика невозможна в
/// принципе:
///  * до появления [serviceId] строка хранила только НАЗВАНИЕ услуги, поэтому
///    переименование позиции в прайсе рвало связь с ней, а «выручка по услуге»
///    считалась совпадением строк;
///  * [performerId] отвечает на вопрос «кто оказал услугу»: у платежа есть лишь
///    `created_by`, а это КАССИР, а не специалист. Без него нельзя посчитать ни
///    выработку врача, ни его процент, ни доходность направления.
///
/// Оба поля необязательные: строки, созданные раньше, и «своя услуга» (ручной
/// ввод названия и цены) их не имеют.
class PaymentItem {
  const PaymentItem({
    required this.service,
    required this.price,
    this.qty = 1,
    this.serviceId,
    this.performerId,
    this.performerName,
    this.discount = 0,
  });

  /// Название услуги — остаётся как есть: чек должен читаться и тогда, когда
  /// позицию удалили из прайса.
  final String service;
  final num price;
  final int qty;

  /// Ссылка на `services/{id}` (null — своя услуга или запись до миграции).
  final String? serviceId;

  /// Специалист, оказавший услугу (`staff/{uid}`), + денормализованное ФИО.
  final String? performerId;
  final String? performerName;

  /// Скидка на строку — АБСОЛЮТНАЯ сумма в сомах, а не процент.
  ///
  /// Процент удобен при вводе, но хранить его нельзя: 33% от 350 — это
  /// бесконечная дробь, и восстановленная из процента сумма разошлась бы с
  /// пробитым чеком на копейки, которые потом не сходятся в кассе. Поэтому
  /// процент живёт только в форме ввода, а в документ попадают деньги.
  ///
  /// До появления этого поля скидку делали «своей услугой» с уменьшенной ценой:
  /// она была невидима для отчётности, аудита и расчёта маржи.
  final num discount;

  /// Стоимость строки ДО скидки.
  num get gross => price * qty;

  /// Сумма строки к оплате (цена × количество − скидка).
  num get subtotal => gross - discount;

  /// Скидка в процентах — для показа. `0`, когда скидки нет.
  double get discountPercent => gross == 0 ? 0 : (discount / gross) * 100;

  bool get hasDiscount => discount > 0;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'service': service,
    'price': price,
    'qty': qty,
    if (discount > 0) 'discount': discount,
    if (serviceId != null && serviceId!.isNotEmpty) 'service_id': serviceId,
    if (performerId != null && performerId!.isNotEmpty)
      'performer_id': performerId,
    if (performerName != null && performerName!.isNotEmpty)
      'performer_name': performerName,
  };

  PaymentItem copyWith({
    String? service,
    num? price,
    int? qty,
    String? serviceId,
    String? performerId,
    String? performerName,
    num? discount,
  }) => PaymentItem(
    service: service ?? this.service,
    price: price ?? this.price,
    qty: qty ?? this.qty,
    serviceId: serviceId ?? this.serviceId,
    performerId: performerId ?? this.performerId,
    performerName: performerName ?? this.performerName,
    discount: discount ?? this.discount,
  );

  factory PaymentItem.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return PaymentItem(
      service: m['service']?.toString() ?? '',
      price: (m['price'] as num?) ?? num.tryParse('${m['price']}') ?? 0,
      qty: (m['qty'] as num?)?.toInt() ?? 1,
      serviceId: str(m['service_id']),
      performerId: str(m['performer_id']),
      performerName: str(m['performer_name']),
      discount: (m['discount'] as num?) ?? 0,
    );
  }
}

/// Платёж кассы клиники «Цадмир» (коллекция Firestore `payments`).
///
/// Простой immutable-класс с [fromMap]/[toMap] (по образцу [Patient]/[Visit]).
/// Валюта — KGS «сом». Пациент опционален (разовая оплата без карты). Возврат —
/// это НЕ удаление, а перевод в статус [kPayRefunded] с меткой времени/причиной,
/// чтобы дневной отчёт кассы сходился (append-only учёт).
class Payment {
  const Payment({
    required this.id,
    this.patientId,
    required this.patientName,
    this.mrn,
    this.visitId,
    required this.items,
    required this.total,
    required this.method,
    this.splits,
    required this.status,
    this.note,
    required this.day,
    this.shiftId,
    this.refundShiftId,
    this.createdBy,
    this.createdAt,
    this.refundedAt,
    this.refundReason,
    this.fiscalNumber,
    this.fiscalRefundNumber,
    this.discountReason,
    this.invoiceId,
  });

  final String id;
  final String? patientId;

  /// Денормализованное имя (или «Без карты» для разовой оплаты).
  final String patientName;
  final String? mrn;

  /// Необязательная привязка к визиту (приёму) из очереди.
  final String? visitId;

  final List<PaymentItem> items;
  final num total;
  final String method;

  /// Разбивка суммы по способам оплаты для смешанного платежа: ключи —
  /// [kPayCash]/[kPayCard]/[kPayTransfer], значения — суммы (только ненулевые).
  /// `null` или один элемент — обычный одиночный платёж (см. [methodBreakdown]).
  final Map<String, num>? splits;
  final String status;
  final String? note;

  /// День оплаты `YYYY-MM-DD` — для дешёвого запроса «за сегодня».
  final String day;

  /// Смена (`cash_shifts/{id}`), в которую проведён платёж. `null` — платёж вне
  /// открытой смены либо запись, созданная до появления поля. Нужен, чтобы за
  /// один день корректно свести ДВЕ смены: без него сверка второй смены
  /// подхватывала выручку первой (см. [CashSummary]).
  final String? shiftId;

  /// Смена, в которую оформлен ВОЗВРАТ (`refund_shift_id`).
  ///
  /// Отдельно от [shiftId], потому что это разные смены: платёж могли
  /// провести вчера или в первой смене дня, а вернуть деньги — сейчас. Пока
  /// возврат относили к смене ПЛАТЕЖА, он выпадал из сверки той смены, из
  /// ящика которой деньги реально ушли: кассир отдавал пациенту наличные, а
  /// при закрытии ему писали недостачу ровно на эту сумму.
  ///
  /// `null` у возвратов, оформленных до появления поля.
  final String? refundShiftId;

  final String? createdBy;
  final DateTime? createdAt;
  final DateTime? refundedAt;
  final String? refundReason;

  /// Номер чека облачной ККМ (фискализация, шаг 0).
  ///
  /// Необязателен НАМЕРЕННО: сделать его обязательным при создании значит
  /// остановить кассу, когда ККМ недоступна. Номер можно привязать позже —
  /// ровно один раз, переписать его нельзя (см. firestore.rules и
  /// `PaymentsRepository.attachFiscalNumber`). `null` — чек не привязан:
  /// это НЕ то же самое, что «чека не требуется» (см. `paymentNeedsFiscal`).
  final String? fiscalNumber;

  /// Номер чека ВОЗВРАТА. На ККМ возврат — отдельная операция со своим чеком,
  /// поэтому и номер отдельный: один и тот же номер на продажу и возврат
  /// означал бы, что возврат не пробит.
  final String? fiscalRefundNumber;

  /// Основание скидки — обязательно, когда скидка есть.
  ///
  /// Без него «скидка 50%» превращается в канал вывода денег: сумма меньше,
  /// объяснения нет, а в отчёте видно только итог. Основание уходит и в
  /// документ, и в журнал аудита.
  final String? discountReason;

  /// Счёт, по которому проведён платёж (`invoices/{id}`).
  ///
  /// `null` — обычная разовая оплата: услугу оказали и тут же оплатили
  /// целиком, счёт для этого заводить незачем. Счёт нужен ровно тогда, когда
  /// оказанное и полученное расходятся, — то есть при частичной оплате.
  final String? invoiceId;

  /// Сумма скидок по всем строкам чека.
  num get discountTotal => items.fold<num>(0, (s, i) => s + i.discount);

  /// Стоимость чека ДО скидок.
  num get grossTotal => items.fold<num>(0, (s, i) => s + i.gross);

  bool get hasDiscount => discountTotal > 0;

  bool get isRefunded => status == kPayRefunded;

  /// Подпись способа оплаты. Для смешанного платежа — компактная сводка вида
  /// «Наличные+Карта» (в порядке [kPayMethods]); если разложить не удалось —
  /// «Смешанный». Для одиночного — обычная подпись из [kPayMethodLabels].
  String get methodLabel {
    final s = splits;
    if (s != null && s.length > 1) {
      final parts = <String>[
        for (final m in kPayMethods)
          if (s.containsKey(m)) kPayMethodLabels[m] ?? m,
      ];
      return parts.length > 1
          ? parts.join('+')
          : (kPayMethodLabels[kPayMixed] ?? 'Смешанный');
    }
    return kPayMethodLabels[method] ?? method;
  }

  String get statusLabel => kPayStatusLabels[status] ?? status;

  /// Разбивка платежа по способам оплаты: [splits] (если задан и непустой),
  /// иначе весь [total] на один [method]. Используется дневным отчётом кассы и
  /// дашбордом, чтобы смешанный платёж корректно засчитался в каждый способ.
  Map<String, num> methodBreakdown() {
    final s = splits;
    if (s != null && s.isNotEmpty) return s;
    return <String, num>{method: total};
  }

  /// Наличная часть платежа (для смешанного — только доля [kPayCash]).
  /// Именно она попадает в денежный ящик и участвует в сверке смены; оплата
  /// картой и переводом в ящик не попадает.
  num get cashAmount => methodBreakdown()[kPayCash] ?? 0;

  /// Краткое перечисление услуг для строки списка.
  String get itemsSummary => items
      .map((i) => i.qty > 1 ? '${i.service} ×${i.qty}' : i.service)
      .join(', ');

  factory Payment.fromMap(Map<String, dynamic> map) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    /// Разбор `splits` из Firestore: карта «способ → сумма», ненулевые записи.
    /// Пустая/битая карта → `null` (обычный одиночный платёж).
    Map<String, num>? readSplits(dynamic v) {
      if (v is! Map) return null;
      final out = <String, num>{};
      v.forEach((k, val) {
        final key = k?.toString();
        if (key == null || key.isEmpty) return;
        final n = val is num ? val : num.tryParse('$val');
        if (n != null && n != 0) out[key] = n;
      });
      return out.isEmpty ? null : out;
    }

    final rawItems = (map['items'] as List?) ?? const <dynamic>[];
    return Payment(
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
      method: map['method']?.toString() ?? kPayCash,
      splits: readSplits(map['splits']),
      status: map['status']?.toString() ?? kPayPaid,
      note: str(map['note']),
      day: map['day']?.toString() ?? '',
      shiftId: str(map['shift_id']),
      refundShiftId: str(map['refund_shift_id']),
      createdBy: str(map['created_by']),
      createdAt: ts(map['created_at']),
      refundedAt: ts(map['refunded_at']),
      refundReason: str(map['refund_reason']),
      fiscalNumber: str(map['fiscal_number']),
      fiscalRefundNumber: str(map['fiscal_refund_number']),
      discountReason: str(map['discount_reason']),
      invoiceId: str(map['invoice_id']),
    );
  }
}
