/// Скидка, смешанная оплата и частичная оплата («часть сейчас, остаток в
/// долг») в окне оплаты посещения — чистая логика (фаза 4б «Ибн Сина», K5
/// и K2).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНА. Окно оплаты приёма жило внутри
/// `_ReceptionScreenState`, и проверить «сколько возьмут», «кому положена
/// скидка», «сошлись ли способы с итогом» можно было только руками у
/// стойки. Здесь эти решения — функции без Flutter и Firestore, их
/// проверяет тест (`test/k5_reception_pay_options_test.dart`), а окно только
/// показывает.
///
/// ЧЕГО ЗДЕСЬ НЕТ — и это нарочно:
///  * новых правил Firestore и нового пути денег. Скидка — те же поля
///    платежа, что у «Кассы» (`items[].discount`, `gross_total`,
///    `discount_reason`; правило `discountOk`: право `payments.discount` и
///    основание от 3 символов). Смешанная оплата — те же `method: 'mixed'` +
///    `splits` (правило `payAmountsOk`/`mixedOk`). Оба уже проходят на оплате
///    приёма: самый узкий замеренный путь (`visitPayment` в
///    `test/rules/measure_budget.mjs`, запас 36) — это и есть платёж приёма
///    со скидкой и смешанной оплатой. Платёж уходит тем же
///    `PaymentsRepository.create`, что и без опций;
///  * опций у «Цадмир (основная)». Окно показывает их только при модуле
///    `lab_reception` у клиники СЕССИИ (`labReceptionEnabled`: закрыто, пока
///    документ клиники неизвестен или чужой). Без модуля окно — прежнее, и
///    платёж — ровно прежний ([visitPayRequest] без опций ничего не меняет).
library;

import '../../payments/data/cash_docs.dart'
    show PaymentException, normalizePaymentMethod;
import '../../payments/domain/payment.dart';
import '../../payments/presentation/cash_ui_logic.dart'
    show kMoneyDecimalsMessage, moneyDecimalsError, parseMoneyInput;
import 'reception_referrals.dart' show RegistrationPayment;

// ─────────────────────────────────────────────────────────────────────────────
// K2. Частичная оплата
// ─────────────────────────────────────────────────────────────────────────────

/// «Оплатить часть, остальное — в долг» в окне оплаты.
///
/// ВКЛЮЧЕНО по замеру (интеграция фазы 4б, `docs/ibn_sina/budget.md`,
/// «Фаза 4б»). Частичная оплата посещения — один пакет «платёж (часть) +
/// счёт на остаток + посещение → оплачено» (PLAN §2.4). Первый вариант
/// плана ставил проверку пары «платёж + счёт» на сам платёж (`getAfter`
/// счёта в `paysBack`) — на самый узкий денежный путь (оплата приёма,
/// запас 36). Правила сделаны иначе: пару проверяет правка ПОСЕЩЕНИЯ
/// (`visitPartialOk`), а платёж платит одно сравнение «у посещения после
/// пакета есть счёт», и только когда он меньше цены. Ни один прежний
/// денежный путь запаса не потерял; новый путь — платёж части 34 (v2 — 34),
/// правка посещения 31 (v2 — 37; с проверкой, что карта посещения —
/// документ `patients` этой клиники, перепроверка фазы 4б) и счёт 61
/// (v2 — 66), и он есть только у клиник с `lab_reception` и «Долгами».
///
/// Пакет пишет `PaymentsRepository.create` с `visitDebt` (тот же вызов,
/// что и полная оплата; см. [visitPayRequest] и
/// `VisitPaymentController.charge`). Показывает переключатель
/// [visitPartialPaymentAvailable] — у «Цадмир (основная)» его нет (нет ни
/// строк, ни «Долгов»), и правила там частичную оплату не примут.
/// Сторож — тест «K2» в `test/k5_reception_pay_options_test.dart`.
const bool kVisitPartialPaymentEnabled = true;

/// Показать ли в окне оплаты «Оплатить часть, остальное — в долг».
///
/// Все условия — «и»:
///  * [enabled] — выключатель [kVisitPartialPaymentEnabled] (параметром,
///    чтобы тест проверил оба состояния);
///  * [multi] — модуль `lab_reception` у клиники СЕССИИ (см.
///    `labReceptionEnabled`; у «Цадмир (основная)» его нет);
///  * [debtsOn] — модуль «Долги»: остаток — это счёт, а счета без модуля
///    закрыты правилами;
///  * [patientId] — у посещения есть карта пациента: долг без карты
///    некому предъявить, и в «Долгах» он висел бы на одном ФИО.
bool visitPartialPaymentAvailable({
  required bool enabled,
  required bool multi,
  required bool debtsOn,
  required String? patientId,
}) => enabled && multi && debtsOn && (patientId?.trim().isNotEmpty ?? false);

// ─────────────────────────────────────────────────────────────────────────────
// «Оплата при регистрации»: скидка и способы — через окно
// ─────────────────────────────────────────────────────────────────────────────

/// Режим оплаты после записи, если регистратор отметил «Скидка или
/// несколько способов» ([viaWindow]).
///
/// ЗАЧЕМ. «Оплата при регистрации» берёт деньги тем же нажатием, без окна:
/// способ — один, скидки нет. У клиники с `lab_reception` в этом режиме
/// скидку и смешанную оплату иначе не дать вовсе — окно оплаты не
/// открывается, а «записать без оплаты» у регистратора с правом оплаты нет.
/// С отметкой запись идёт так же, как «через кассу»: приём записан, сразу
/// открывается окно оплаты (тот же `_pay`, те же правила), «Отмена» в нём
/// оставляет приём ждать оплаты. Отметка есть только у `lab_reception` —
/// экран её «Цадмир (основная)» не показывает, и [viaWindow] там всегда
/// `false`: режим не меняется.
RegistrationPayment registrationPayModeFor(
  RegistrationPayment mode, {
  required bool viaWindow,
}) => mode == RegistrationPayment.payNow && viaWindow
    ? RegistrationPayment.viaQueue
    : mode;

// ─────────────────────────────────────────────────────────────────────────────
// Ввод скидки
// ─────────────────────────────────────────────────────────────────────────────

/// Как кассир вводит скидку: суммой или процентом от итога.
enum DiscountInput { amount, percent }

/// Скидка из процента — до сома, как в «Кассе» (`_DiscountDialog`): тыйыны
/// в чеке всё равно не пробиваются, а сумма из процента «33 % от 350»
/// иначе была бы бесконечной дробью.
num discountFromPercent(num gross, num percent) =>
    (gross * percent / 100).roundToDouble();

// ─────────────────────────────────────────────────────────────────────────────
// Распределение скидки и части оплаты по строкам
// ─────────────────────────────────────────────────────────────────────────────

/// Скидка [discount] на весь приём — по строкам платежа [items]
/// пропорционально их стоимости.
///
/// ЗАЧЕМ ПО СТРОКАМ. Скидка в документе платежа — это `discount` строки
/// (`PaymentItem`), а `gross_total` — сумма строк до скидок: так её
/// проверяют правила (`discountOk`) и показывает чек. Скидку целиком на
/// первую строку дать нельзя — она может быть дороже строки, а возврат
/// одной строки (K1) вернул бы тогда не ту сумму.
///
/// Делим в целых единицах (сом, если скидка и все строки в целых сомах,
/// иначе тыйын) методом наибольшего остатка: сумма долей ровно равна
/// скидке, и ни одна доля не больше стоимости своей строки. Строки с
/// прежней скидкой не трогаем — у строк приёма её нет.
///
/// Бросает [ArgumentError] при отрицательной скидке или скидке больше
/// итога: окно такую не пропускает ([ReceptionPayDraft.problem]), здесь —
/// последний рубеж.
List<PaymentItem> spreadVisitDiscount(List<PaymentItem> items, num discount) {
  if (discount == 0) return List<PaymentItem>.of(items);
  if (discount < 0) {
    throw ArgumentError.value(discount, 'discount', 'отрицательная скидка');
  }
  final wholeSom = _isWhole(discount) && items.every((i) => _isWhole(i.gross));
  final unit = wholeSom ? 100 : 1;
  final gross = <int>[for (final i in items) _tyiyn(i.gross) ~/ unit];
  final total = gross.fold<int>(0, (a, b) => a + b);
  final d = _tyiyn(discount) ~/ unit;
  if (total <= 0 || d > total) {
    throw ArgumentError.value(discount, 'discount', 'больше итога строк');
  }
  final shares = _largestRemainder(d, gross);
  return <PaymentItem>[
    for (var k = 0; k < items.length; k++)
      shares[k] == 0
          ? items[k]
          : items[k].copyWith(discount: shares[k] * unit / 100),
  ];
}

/// Платёж частью и счёт на остаток — какие строки во что (K2).
class VisitPartialPlan {
  const VisitPartialPlan({
    required this.paymentItems,
    required this.invoiceItems,
  });

  /// Строки платежа: оплачиваемое сейчас, со скидкой на них.
  final List<PaymentItem> paymentItems;

  /// Строки счёта на остаток (без скидки: она вся в платеже).
  final List<PaymentItem> invoiceItems;

  /// Взято сейчас (итог платежа).
  num get payNow => paymentItems.fold<num>(0, (s, i) => s + i.subtotal);

  /// В долг (итог счёта).
  num get debt => invoiceItems.fold<num>(0, (s, i) => s + i.subtotal);

  /// До скидок платёж + счёт — ровно цена посещения: на этом равенстве
  /// стоит план правил (`gross_total` платежа + итог счёта ≥ цены).
  num get grossTotal => paymentItems.fold<num>(0, (s, i) => s + i.gross) + debt;
}

/// Разбивка посещения [items] (строки платежа, БЕЗ скидки) на платёж
/// [payNow] сейчас и счёт на остаток; скидка [discount] — в платеже.
///
/// Строки берутся в платёж по порядку ЦЕЛИКОМ, пока хватает «оплачено +
/// скидка»; одна строка может разделиться на часть в платеже и часть в
/// счёте (обе — с пометкой «(часть)» и тем же `service_id`, количество 1:
/// «2 × 200» на 250 и 150 не делится), остальные уходят в счёт. Так
/// выручка по услуге остаётся по строкам.
///
/// Части помечены `PaymentItem.partUnits`: часть в платеже несёт всё
/// количество строки, часть в счёте — 0. Ревью фазы 4б: без пометки отчёты
/// считали одну разделённую услугу оказанной дважды (1 + 1), отчёт 16
/// называл цену части «отклонением от прайса», а возврат части по строке
/// отменял назначение, пока счёт требовал оплатить другую часть той же
/// услуги.
///
/// Бросает [ArgumentError], если [payNow] не больше нуля или не меньше
/// итога после скидки: это не частичная оплата.
VisitPartialPlan planVisitPartialPayment(
  List<PaymentItem> items, {
  required num payNow,
  num discount = 0,
}) {
  final grossT = items.fold<int>(0, (s, i) => s + _tyiyn(i.gross));
  final nowT = _tyiyn(payNow);
  final discT = _tyiyn(discount);
  if (discT < 0 || nowT <= 0 || nowT + discT >= grossT) {
    throw ArgumentError.value(payNow, 'payNow', 'не частичная оплата');
  }
  var left = nowT + discT; // доля строк в платеже — до скидки
  final pay = <PaymentItem>[];
  final debt = <PaymentItem>[];
  for (final it in items) {
    final g = _tyiyn(it.gross);
    if (left >= g) {
      pay.add(it);
      left -= g;
    } else if (left > 0) {
      pay.add(_part(it, left, units: it.qty));
      debt.add(_part(it, g - left, units: 0));
      left = 0;
    } else {
      debt.add(it);
    }
  }
  return VisitPartialPlan(
    paymentItems: discount == 0 ? pay : spreadVisitDiscount(pay, discount),
    invoiceItems: debt,
  );
}

PaymentItem _part(PaymentItem it, int tyiyn, {required int units}) =>
    PaymentItem(
      service: '${it.service} (часть)',
      price: tyiyn / 100,
      serviceId: it.serviceId,
      performerId: it.performerId,
      performerName: it.performerName,
      partUnits: units,
    );

bool _isWhole(num v) => _tyiyn(v) % 100 == 0;

int _tyiyn(num v) => (v * 100).round();

/// [amount] единиц на доли, пропорциональные [weights]: пол доли и по
/// единице — строкам с наибольшим остатком (при равенстве — раньше в
/// списке). Остаток раздаётся только строкам с ненулевой дробью, поэтому
/// доля не превышает веса строки.
List<int> _largestRemainder(int amount, List<int> weights) {
  final total = weights.fold<int>(0, (a, b) => a + b);
  final shares = <int>[];
  final rems = <int>[];
  for (final w in weights) {
    final exact = amount * w;
    shares.add(exact ~/ total);
    rems.add(exact % total);
  }
  var left = amount - shares.fold<int>(0, (a, b) => a + b);
  final order = List<int>.generate(weights.length, (i) => i)
    ..sort((a, b) {
      final byRem = rems[b].compareTo(rems[a]);
      return byRem != 0 ? byRem : a.compareTo(b);
    });
  for (final i in order) {
    if (left == 0) break;
    shares[i] += 1;
    left -= 1;
  }
  return shares;
}

// ─────────────────────────────────────────────────────────────────────────────
// Что окно отдаёт оплате
// ─────────────────────────────────────────────────────────────────────────────

/// Скидка, разбивка по способам и часть оплаты — то, что окно оплаты
/// Регистратуры добавляет к способу и исполнителю.
class ReceptionPayOptions {
  const ReceptionPayOptions({
    this.discount = 0,
    this.discountReason,
    this.splits,
    this.payNow,
  });

  /// Скидка на весь приём — АБСОЛЮТНАЯ сумма в сомах (процент живёт только
  /// в поле ввода, см. `PaymentItem.discount`).
  final num discount;

  /// Основание скидки — попадёт в чек и журнал; при скидке обязательно.
  final String? discountReason;

  /// Разбивка по способам (две и больше ненулевых части); `null` — оплата
  /// одним способом из окна.
  final Map<String, num>? splits;

  /// K2: сколько взять сейчас (остаток — счётом); `null` — всю сумму.
  final num? payNow;

  bool get isPartial => payNow != null;
}

/// Платёж приёма с опциями окна: строки, способ, разбивка, основание и —
/// при частичной оплате (K2) — строки счёта на остаток [debt].
typedef VisitPayRequest = ({
  List<PaymentItem> items,
  String method,
  Map<String, num>? splits,
  String? discountReason,
  num total,
  List<PaymentItem>? debt,
});

/// Платёж приёма: строки [items] (из `visitPaymentItems`) и способ
/// [method] из окна плюс [options].
///
/// Без опций ([options] `null` или пустые) — РОВНО прежний платёж: те же
/// строки, тот же способ, без разбивки и основания. На этом держится
/// «Цадмир (основная)»: окно у неё опций не показывает, и вызов этой
/// функции платёж не меняет (тест «без опций — прежний платёж»).
///
/// Частичная оплата ([ReceptionPayOptions.payNow], K2): строки делит
/// [planVisitPartialPayment] — в платёж часть со скидкой, в [debt] остаток.
/// Способ и разбивка — на сумму «сейчас». Отдельной функции записи нет:
/// [debt] уходит в тот же `PaymentsRepository.create` (`visitDebt`), и
/// платёж с остатком в долг пишется ОДНИМ пакетом со счётом и посещением.
/// Часть, которая не меньше суммы к оплате (или не больше нуля), —
/// [PaymentException] словами [kPayPartialBad]: окно такую не пропускает,
/// здесь — последний рубеж, чтобы «часть» не ушла меньшим платежом.
VisitPayRequest visitPayRequest(
  List<PaymentItem> items, {
  required String method,
  ReceptionPayOptions? options,
}) {
  final o = options ?? const ReceptionPayOptions();
  final VisitPartialPlan? part;
  try {
    part = o.isPartial
        ? planVisitPartialPayment(
            items,
            payNow: o.payNow!,
            discount: o.discount,
          )
        : null;
  } on ArgumentError {
    throw const PaymentException(kPayPartialBad);
  }
  final lines = part?.paymentItems ?? spreadVisitDiscount(items, o.discount);
  final total = lines.fold<num>(0, (s, i) => s + i.subtotal);
  final choice = normalizePaymentMethod(
    method: method,
    splits: o.splits,
    total: total,
  );
  final reason = o.discount > 0 ? o.discountReason?.trim() : null;
  return (
    items: lines,
    method: choice.method,
    splits: choice.splits,
    discountReason: reason,
    total: total,
    debt: part?.invoiceItems,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Черновик окна
// ─────────────────────────────────────────────────────────────────────────────

/// Причина, по которой «Оплатить» не нажимается, — словами.
const String kPayDiscountNoReason =
    'Укажите основание скидки — оно попадёт в чек и в журнал.';
const String kPayDiscountTooBig =
    'Скидка не может быть равна стоимости или больше неё: оплаты не '
    'останется.';
const String kPayDiscountBad = 'Скидка — числом, без минуса.';
const String kPayPercentBad = 'Процент скидки — от 0 до 100.';
const String kPaySplitNotBalanced =
    'Суммы по способам должны в точности покрывать сумму к оплате.';
const String kPayPartialBad =
    'Сейчас — больше нуля и меньше суммы к оплате: остаток уйдёт в долг.';

/// Поля окна оплаты как их набрали — и всё, что из них следует.
///
/// Неизменяемый: окно заменяет черновик целиком (`copyWith`), а тест
/// проверяет его без виджетов. Тексты полей — как есть: «не ввели» и
/// «ввели 0» различаются (см. `parseMoneyInput`).
class ReceptionPayDraft {
  const ReceptionPayDraft({
    required this.gross,
    required this.method,
    required this.canDiscount,
    this.partialAllowed = false,
    this.discountMode = DiscountInput.amount,
    this.discountText = '',
    this.reasonText = '',
    this.splitOn = false,
    this.cashText = '',
    this.cardText = '',
    this.transferText = '',
    this.partialOn = false,
    this.payNowText = '',
  });

  /// Цена посещения до скидки (`service_price`).
  final num gross;

  /// Способ одной оплатой (выбор в окне).
  final String method;

  /// Право `payments.discount`: без него поля скидки нет вовсе.
  final bool canDiscount;

  /// Переключатель частичной оплаты показан (см.
  /// [visitPartialPaymentAvailable]).
  final bool partialAllowed;

  final DiscountInput discountMode;
  final String discountText;
  final String reasonText;

  /// «Несколькими способами»: три суммы вместо одного способа.
  final bool splitOn;
  final String cashText;
  final String cardText;
  final String transferText;

  /// K2: «Оплатить часть, остальное — в долг».
  final bool partialOn;
  final String payNowText;

  ReceptionPayDraft copyWith({
    String? method,
    DiscountInput? discountMode,
    String? discountText,
    String? reasonText,
    bool? splitOn,
    String? cashText,
    String? cardText,
    String? transferText,
    bool? partialOn,
    String? payNowText,
  }) => ReceptionPayDraft(
    gross: gross,
    method: method ?? this.method,
    canDiscount: canDiscount,
    partialAllowed: partialAllowed,
    discountMode: discountMode ?? this.discountMode,
    discountText: discountText ?? this.discountText,
    reasonText: reasonText ?? this.reasonText,
    splitOn: splitOn ?? this.splitOn,
    cashText: cashText ?? this.cashText,
    cardText: cardText ?? this.cardText,
    transferText: transferText ?? this.transferText,
    partialOn: partialOn ?? this.partialOn,
    payNowText: payNowText ?? this.payNowText,
  );

  /// Скидка в сомах: 0 — поле пусто или нет права; `null` — набрано не
  /// число, с минусом, точнее тыйына или процент вне 0…100 (о каждом —
  /// [problem]).
  num? get discount {
    if (!canDiscount) return 0;
    final t = discountText.trim();
    if (t.isEmpty) return 0;
    final v = parseMoneyInput(t);
    if (v == null || v < 0) return null;
    if (discountMode == DiscountInput.percent) {
      if (v > 100) return null;
      return discountFromPercent(gross, v);
    }
    if (moneyDecimalsError(t) != null) return null;
    return v;
  }

  /// К оплате после скидки (`null` — скидка не читается).
  num? get dueTotal {
    final d = discount;
    return d == null ? null : gross - d;
  }

  /// Сейчас: при частичной — набранное «Сейчас», иначе всё к оплате.
  /// `null` — не читается.
  num? get dueNow {
    if (!(partialAllowed && partialOn)) return dueTotal;
    final t = payNowText.trim();
    if (moneyDecimalsError(t) != null) return null;
    return parseMoneyInput(t);
  }

  /// В долг (только при частичной): к оплате − сейчас.
  num? get debt {
    if (!(partialAllowed && partialOn)) return 0;
    final total = dueTotal;
    final now = dueNow;
    if (total == null || now == null) return null;
    return total - now;
  }

  num _amt(String t) => parseMoneyInput(t) ?? 0;
  num get cashAmount => _amt(cashText);
  num get cardAmount => _amt(cardText);
  num get transferAmount => _amt(transferText);
  num get distributed => cashAmount + cardAmount + transferAmount;

  /// Ненулевые части разбивки (как `_splitEntries` «Кассы»).
  Map<String, num> get splitEntries => <String, num>{
    if (cashAmount > 0) kPayCash: cashAmount,
    if (cardAmount > 0) kPayCard: cardAmount,
    if (transferAmount > 0) kPayTransfer: transferAmount,
  };

  /// Первая причина, по которой «Оплатить» не нажимается, — или `null`.
  String? get problem {
    if (canDiscount && discountText.trim().isNotEmpty) {
      final t = discountText.trim();
      final v = parseMoneyInput(t);
      if (v == null || v < 0) return kPayDiscountBad;
      if (discountMode == DiscountInput.percent && v > 100) {
        return kPayPercentBad;
      }
      if (discountMode == DiscountInput.amount &&
          moneyDecimalsError(t) != null) {
        return kMoneyDecimalsMessage;
      }
    }
    final d = discount ?? 0;
    if (d > 0 && d >= gross) return kPayDiscountTooBig;
    if (d > 0 && reasonText.trim().length < 3) return kPayDiscountNoReason;
    if (partialAllowed && partialOn) {
      final t = payNowText.trim();
      if (moneyDecimalsError(t) != null) return kMoneyDecimalsMessage;
      final now = dueNow;
      if (now == null || now <= 0 || now >= gross - d) return kPayPartialBad;
    }
    if (splitOn) {
      for (final t in <String>[cashText, cardText, transferText]) {
        if (moneyDecimalsError(t) != null) return kMoneyDecimalsMessage;
      }
      final now = dueNow ?? 0;
      if (splitEntries.isEmpty || !sameMoney(distributed, now)) {
        return kPaySplitNotBalanced;
      }
    }
    return null;
  }

  /// Опции для оплаты — только когда [problem] `null`.
  ReceptionPayOptions toOptions() {
    assert(problem == null, problem);
    final d = discount ?? 0;
    final e = splitEntries;
    return ReceptionPayOptions(
      discount: d,
      discountReason: d > 0 ? reasonText.trim() : null,
      // Одна ненулевая часть — это оплата одним способом, без разбивки
      // (так же нормализует `normalizePaymentMethod`).
      splits: splitOn && e.length > 1 ? e : null,
      payNow: partialAllowed && partialOn ? dueNow : null,
    );
  }

  /// Способ одной оплатой: при разбивке из одной части — её способ.
  String get effectiveMethod {
    if (!splitOn) return method;
    final e = splitEntries;
    return e.length == 1 ? e.keys.single : method;
  }
}
