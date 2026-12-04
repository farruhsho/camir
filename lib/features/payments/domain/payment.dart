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

/// Ключ «способ не распознан» в разбивках по способам.
///
/// Встречается у битых и старых документов: `method: mixed` без `splits`,
/// опечатка в ключе разбивки. Раньше такая сумма молча выпадала из разбивки,
/// и «по способам» не складывалось в приход. Теперь она лежит отдельной
/// строкой, и экран может сказать словами, что часть денег без способа.
/// В выпадашки и в [kPayMethodLabels] намеренно не входит.
const String kPayUnknownMethod = 'unknown';
const String kPayUnknownLabel = 'Способ не распознан';

/// Сумма, разложенная по способам оплаты: наличные, карта, перевод.
///
/// Одна величина для платежа, возврата, расхода и итогов отчёта — чтобы
/// «по способам» везде складывалось одинаково. До неё каждый экран собирал
/// разбивку сам (`methodBreakdown()` + ручной обход), и формул было две.
///
/// [other] — сумма под нераспознанным способом (см. [kPayUnknownMethod]). Она
/// входит в [total], иначе разбивка разошлась бы с приходом, но в наличные не
/// попадает никогда: «не знаем способ» не значит «наличные».
class MethodAmounts {
  const MethodAmounts({
    this.cash = 0,
    this.card = 0,
    this.transfer = 0,
    this.other = 0,
  });

  static const MethodAmounts zero = MethodAmounts();

  final num cash;
  final num card;
  final num transfer;
  final num other;

  /// Вся сумма по способу [method] (`cash`/`card`/`transfer`), остальное — в
  /// [other].
  factory MethodAmounts.single(String method, num amount) => switch (method) {
    kPayCash => MethodAmounts(cash: amount),
    kPayCard => MethodAmounts(card: amount),
    kPayTransfer => MethodAmounts(transfer: amount),
    _ => MethodAmounts(other: amount),
  };

  /// Из карты «способ → сумма» (как `splits` или `methodBreakdown()`).
  factory MethodAmounts.fromBreakdown(Map<String, num> parts) {
    num cash = 0, card = 0, transfer = 0, other = 0;
    parts.forEach((k, v) {
      switch (k) {
        case kPayCash:
          cash += v;
        case kPayCard:
          card += v;
        case kPayTransfer:
          transfer += v;
        default:
          other += v;
      }
    });
    return MethodAmounts(
      cash: cash,
      card: card,
      transfer: transfer,
      other: other,
    );
  }

  /// Читает денормализованные поля `cash_amount` / `card_amount` /
  /// `transfer_amount`. `null` — ни одного поля нет (документ старше схемы):
  /// тогда разбивку вычисляют из `method`/`splits`, а не считают нулём.
  ///
  /// Поле, где лежит не число, — повод для [FormatException]: подставить ноль
  /// значило бы молча вынуть деньги из разбивки.
  static MethodAmounts? fromFields(Map<String, dynamic> map) {
    const keys = <String>['cash_amount', 'card_amount', 'transfer_amount'];
    if (!keys.any(map.containsKey)) return null;
    num read(String key) {
      final v = map[key];
      if (v == null) return 0;
      if (v is num) return v;
      throw FormatException('Поле $key — не число: $v');
    }

    return MethodAmounts(
      cash: read('cash_amount'),
      card: read('card_amount'),
      transfer: read('transfer_amount'),
    );
  }

  num get total => cash + card + transfer + other;

  bool get isZero => cash == 0 && card == 0 && transfer == 0 && other == 0;

  /// Есть сумма под нераспознанным способом.
  bool get hasUnknown => other != 0;

  /// Есть отрицательная часть — признак битого документа: возврат или
  /// продажа «минус наличными» выдаёт деньги из ящика под видом продажи.
  bool get hasNegative => cash < 0 || card < 0 || transfer < 0 || other < 0;

  /// Сумма по ключу способа; неизвестный ключ — [other].
  num of(String method) => switch (method) {
    kPayCash => cash,
    kPayCard => card,
    kPayTransfer => transfer,
    _ => other,
  };

  MethodAmounts operator +(MethodAmounts o) => MethodAmounts(
    cash: cash + o.cash,
    card: card + o.card,
    transfer: transfer + o.transfer,
    other: other + o.other,
  );

  MethodAmounts operator -(MethodAmounts o) => MethodAmounts(
    cash: cash - o.cash,
    card: card - o.card,
    transfer: transfer - o.transfer,
    other: other - o.other,
  );

  /// Ненулевые части: ключи [kPayMethods] плюс [kPayUnknownMethod].
  Map<String, num> toBreakdown() => <String, num>{
    if (cash != 0) kPayCash: cash,
    if (card != 0) kPayCard: card,
    if (transfer != 0) kPayTransfer: transfer,
    if (other != 0) kPayUnknownMethod: other,
  };

  /// Поля документа (`payments`, `payment_refunds`): разбивка денормализуется
  /// при записи, чтобы правила и отчёты не разбирали `splits` заново.
  /// [other] сюда не пишется: при записи способ всегда известен.
  Map<String, num> toFields() => <String, num>{
    'cash_amount': cash,
    'card_amount': card,
    'transfer_amount': transfer,
  };

  /// Без отрицательных частей — для остатков «сколько ещё можно вернуть».
  MethodAmounts clampNonNegative() => MethodAmounts(
    cash: cash < 0 ? 0 : cash,
    card: card < 0 ? 0 : card,
    transfer: transfer < 0 ? 0 : transfer,
    other: other < 0 ? 0 : other,
  );

  /// Суммы в тыйынах — основа равенства: две разбивки равны, если совпадают
  /// с точностью до тыйына (как [sameMoney]), и хэш считается из того же.
  List<int> get _tyiyn => <int>[
    (cash * 100).round(),
    (card * 100).round(),
    (transfer * 100).round(),
    (other * 100).round(),
  ];

  @override
  bool operator ==(Object other) {
    if (other is! MethodAmounts) return false;
    final a = _tyiyn, b = other._tyiyn;
    return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3];
  }

  @override
  int get hashCode => Object.hashAll(_tyiyn);

  @override
  String toString() =>
      'MethodAmounts(cash: $cash, card: $card, transfer: $transfer'
      '${other != 0 ? ', other: $other' : ''})';
}

/// Разбивка платежа для ЗАПИСИ: поля `cash_amount`/`card_amount`/
/// `transfer_amount` по способу и `splits`. Та же арифметика, что читает
/// [Payment.amounts] у старых документов, — поэтому старый и новый платёж
/// одного вида раскладываются одинаково.
MethodAmounts paymentMethodAmounts({
  required String method,
  Map<String, num>? splits,
  required num total,
}) {
  if (splits != null && splits.isNotEmpty) {
    return MethodAmounts.fromBreakdown(splits);
  }
  return MethodAmounts.single(method, total);
}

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
    this.partUnits,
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

  /// Часть строки посещения, разделённой частичной оплатой (K2, фаза 4б
  /// «Ибн Сина»): сколько единиц ВСЕЙ строки засчитывается этой части — у
  /// части в платеже это количество строки посещения, у части в счёте 0.
  /// `null` — строка целая (так у всех строк «Цадмир» и у всех неразделённых).
  ///
  /// ЗАЧЕМ (ревью фазы 4б). Разделённая строка — «Глюкоза (часть)» 100 в
  /// платеже и «Глюкоза (часть)» 100 в счёте — это ОДНА оказанная услуга.
  /// По [qty] (1 + 1) отчёты «По услугам», «По направлениям» и 15
  /// («Прибыльность услуг») считали её дважды: «Услуг» вдвое больше,
  /// расходники по нормам — тоже, маржа занижена. Отчёты считают «оказано»
  /// по [units]; цена части — не цена прайса, и отчёт 16 её с прайсом не
  /// сравнивает ([isPart]). Ключ `part_units`: правила строк не обходят
  /// (циклов нет), прежние документы его не имеют.
  final int? partUnits;

  /// Строка — часть разделённой строки посещения (см. [partUnits]).
  bool get isPart => partUnits != null;

  /// Сколько единиц услуги «оказано» по этой строке — для отчётов
  /// («Услуг», расходники по нормам). У целой строки — [qty].
  int get units => partUnits ?? qty;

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
    'part_units': ?partUnits,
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
    partUnits: partUnits,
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
      // Нечитаемое (не число, меньше нуля) — как целая строка: «оказано»
      // тогда считается по qty, как до фазы 4б.
      partUnits: switch (m['part_units']) {
        final num n when n >= 0 => n.toInt(),
        _ => null,
      },
    );
  }
}

/// Строки [items] с исполнителем [performerId] на каждой позиции.
///
/// Один исполнитель на чек (или счёт) — обычный случай в центре такого
/// размера (см. «Кто оказал услуги» в окне платежа). Без выбранного
/// исполнителя строки возвращаются как есть: угадывать его нельзя, такая
/// выручка честно уходит в «Без исполнителя».
List<PaymentItem> withPerformer(
  List<PaymentItem> items, {
  String? performerId,
  String? performerName,
}) {
  final id = performerId?.trim() ?? '';
  if (id.isEmpty) return List<PaymentItem>.of(items);
  // Не copyWith: он оставил бы прежнее ФИО строки, если новое неизвестно, и
  // строка несла бы id одного специалиста с именем другого.
  return <PaymentItem>[
    for (final i in items)
      PaymentItem(
        service: i.service,
        price: i.price,
        qty: i.qty,
        serviceId: i.serviceId,
        discount: i.discount,
        performerId: id,
        performerName: performerName,
        partUnits: i.partUnits,
      ),
  ];
}

/// Платёж кассы клиники «Цадмир» (коллекция Firestore `payments`).
///
/// Простой immutable-класс с [fromMap]/[toMap] (по образцу [Patient]/[Visit]).
/// Валюта — KGS «сом». Пациент опционален (разовая оплата без карты). Возврат —
/// это НЕ удаление, а перевод в статус [kPayRefunded] с меткой времени/причиной,
/// чтобы дневной отчёт кассы сходился (append-only учёт).
///
/// Две схемы возвратов живут рядом, потому что клиника работает с реальными
/// данными и старые документы не переписываются:
///  * старая — статус [kPayRefunded] без `refunded_amount`: один полный
///    возврат в день `refund_day` ([isLegacyRefund]);
///  * новая — документы `payment_refunds` (частичные и полные) плюс
///    накопленная сумма `refunded_amount` на платеже ([tracksRefundDocs]).
/// Начало пометки платежа части посещения, остаток которого ушёл в долг
/// (K2, фаза 4б «Ибн Сина»; пишет `visitDebtNote` в `cash_docs.dart`).
const String kVisitDebtNotePrefix = 'Остаток в долг: ';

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
    this.clinicId,
    this.registerId,
    this.storedAmounts,
    this.refundedAmount,
    this.refundDay,
    this.refundedBy,
    this.overrideReason,
    this.refundedParts,
  });

  final String id;

  /// Клиника документа (`clinic_id`). Нужна разрезу «по клиникам» у
  /// владельца платформы; внутри одной клиники совпадает у всех документов.
  final String? clinicId;

  /// Касса (`cash_registers/{id}`), через которую проведён платёж. `null` у
  /// платежей, созданных до появления касс.
  final String? registerId;

  /// Разбивка по способам из денормализованных полей `cash_amount` /
  /// `card_amount` / `transfer_amount`. `null` у старых платежей — тогда её
  /// вычисляет [amounts] из [method]/[splits]. Отдельным полем, чтобы было
  /// видно, ЧТО лежит в документе, а что выведено.
  final MethodAmounts? storedAmounts;

  /// Накопленные возвраты по способам (`refunded_cash` / `refunded_card` /
  /// `refunded_transfer`), которые ведут правила вместе с `refunded_amount`.
  ///
  /// ЗАЧЕМ. Предел «не больше, чем пришло этим способом» раньше стоял на
  /// ОДИН документ возврата, и чек {нал 400, карта 600} тремя возвратами
  /// наличными (400 + 400 + 200) выносил из ящика 1000 наличных. Теперь
  /// правила сверяют накопленное по способам на самом платеже.
  ///
  /// `null` — у платежа нет ни одного из полей: возвратов новой схемы по
  /// нему ещё не было (правила считают такой платёж «с нуля»), либо он
  /// возвращён старой схемой (см. [isLegacyRefund]). Разбивку остатка
  /// тогда по-прежнему даёт сумма документов возврата.
  final MethodAmounts? refundedParts;

  /// Сумма возвратов по НОВОЙ схеме (`refunded_amount`, документы
  /// `payment_refunds`). `null` — платёж старой схемы.
  ///
  /// Само наличие поля переключает правило учёта возвратов: у такого платежа
  /// возвраты берутся ТОЛЬКО из документов возврата, а статус `refunded` —
  /// лишь вывод «вернули всё». Без этого полный возврат по новой схеме
  /// посчитался бы дважды: документом и статусом.
  final num? refundedAmount;

  /// День возврата `YYYY-MM-DD` (`refund_day`). Раньше модель его не читала,
  /// и отнести старый возврат к дню можно было только запросом.
  final String? refundDay;

  /// Кто оформил возврат старой схемы (`refunded_by`) — для разреза по
  /// кассирам. У возвратов новой схемы автор — в документе возврата.
  final String? refundedBy;

  /// Причина проведения вне смены (`override_reason`, право `cash.override`).
  /// Такие операции помечаются в отчётах и журнале.
  final String? overrideReason;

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

  /// Разбивка платежа по способам: денормализованные поля, если они есть,
  /// иначе — из [method]/[splits] (старые платежи). Одна точка, через которую
  /// касса, отчёты и «Финансы» узнают «сколько наличными».
  MethodAmounts get amounts =>
      storedAmounts ?? MethodAmounts.fromBreakdown(methodBreakdown());

  /// Наличная часть платежа (для смешанного — только доля [kPayCash]).
  /// Именно она попадает в денежный ящик и участвует в сверке смены; оплата
  /// картой и переводом в ящик не попадает.
  num get cashAmount => amounts.cash;

  /// Платёж новой схемы: возвраты по нему — только документы
  /// `payment_refunds` (см. [refundedAmount]).
  bool get tracksRefundDocs => refundedAmount != null;

  /// Старый полный возврат: статус `refunded` без `refunded_amount`.
  /// Читается как ОДИН возврат всей суммы в день [refundDay] по способам
  /// платежа — документа возврата у него нет и не будет.
  bool get isLegacyRefund => isRefunded && refundedAmount == null;

  /// Сколько по платежу уже вернули (обе схемы).
  num get refundedTotal => refundedAmount ?? (isRefunded ? total : 0);

  /// Сколько денег по платежу осталось у клиники (сумма − возвраты), не
  /// меньше нуля. Именно это гасит долг по счёту и именно это ещё можно
  /// вернуть.
  num get retainedAmount {
    final rest = total - refundedTotal;
    return rest < 0 ? 0 : rest;
  }

  /// Вернули всё. У новой схемы — по арифметике, а не только по статусу:
  /// статус ставится тем же пакетом, но читать истину надёжнее из суммы.
  bool get isFullyRefunded =>
      isRefunded || (refundedAmount != null && retainedAmount <= 0.005);

  /// Вернули часть.
  bool get isPartiallyRefunded => refundedTotal > 0 && !isFullyRefunded;

  /// Платёж проведён вне смены по праву `cash.override`.
  bool get isOverride => overrideReason != null;

  /// Оплата долга по счёту (а не прямая продажа). Начисление по ней уже
  /// учтено счётом — второй раз она в «начислено» не входит.
  bool get isDebtPayment => invoiceId != null;

  /// Оплата ЧАСТИ посещения (K2, фаза 4б «Ибн Сина»): остаток ушёл в долг
  /// счётом тем же пакетом. Узнаётся по пометке [kVisitDebtNotePrefix],
  /// которую пишет только такая оплата (`visitDebtNote`): ссылки на счёт у
  /// платежа посещения быть не может — правила (`payLinksOk`) пускают либо
  /// приём, либо счёт. Чек печатает пометку, окно возврата говорит, что
  /// возврат этот долг не гасит.
  bool get leftVisitDebt =>
      visitId != null && (note?.startsWith(kVisitDebtNotePrefix) ?? false);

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
      clinicId: str(map['clinic_id']),
      registerId: str(map['register_id']),
      storedAmounts: MethodAmounts.fromFields(map),
      refundedAmount: _optNum(map, 'refunded_amount'),
      refundDay: str(map['refund_day']),
      refundedBy: str(map['refunded_by']),
      overrideReason: str(map['override_reason']),
      refundedParts: _refundedParts(map),
    );
  }
}

/// Накопленные возвраты по способам (`refunded_cash`/`refunded_card`/
/// `refunded_transfer`); `null` — ни одного поля нет. Отсутствующее при
/// наличии других — 0: правила пишут все три разом, а у платежа «без поля»
/// считают от нуля. Не число — [FormatException], как у `refunded_amount`.
MethodAmounts? _refundedParts(Map<String, dynamic> map) {
  const keys = <String>['refunded_cash', 'refunded_card', 'refunded_transfer'];
  if (!keys.any((k) => map[k] != null)) return null;
  return MethodAmounts(
    cash: _optNum(map, 'refunded_cash') ?? 0,
    card: _optNum(map, 'refunded_card') ?? 0,
    transfer: _optNum(map, 'refunded_transfer') ?? 0,
  );
}

/// Необязательное числовое поле: нет ключа или `null` — `null`; не число —
/// [FormatException]. Подставлять ноль вместо испорченной суммы нельзя: ноль
/// в `refunded_amount` переключил бы платёж на новую схему возвратов и
/// стёр бы старый возврат из учёта.
num? _optNum(Map<String, dynamic> map, String key) {
  final v = map[key];
  if (v == null) return null;
  if (v is num) return v;
  throw FormatException('Поле $key — не число: $v');
}
