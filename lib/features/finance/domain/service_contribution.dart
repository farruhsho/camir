/// Вклад услуги — отчёт 15 «Прибыльность услуг» (ТЗ «KPI по услугам»,
/// этап 2, `docs/finance/TZ_SERVICE_KPI.md`).
///
/// ЗАЧЕМ. «Сколько приносит услуга» жило тремя кусками в трёх модулях на
/// трёх разных базах: выручка — в отчёте 10 (начислено минус возвраты),
/// расходники — в старой «Марже по услугам» (только прямые продажи, без
/// счетов, без частичных возвратов, а при полностью неоценённых нормах — 100
/// % маржи), процент врача — в «Выработке» (кассовая база, частичные возвраты
/// поделены пропорционально). Сложить их значило бы сложить несравнимое.
/// Здесь все три считаются на ОДНОЙ базе — строках чеков и счетов отчёта 10:
///
/// ```
/// Вклад = Чистая выручка − Расходники − Процент врачам
/// ```
///
/// Это НЕ прибыль: аренда, оклады и оборудование по услугам не делятся.
///
/// Отсутствие данных — не ноль. Каждая величина либо точна, либо граница
/// («не менее» / «не более»), либо не посчитана — со словом почему
/// ([KpiValue]). Нормы, цены склада и ставки ТЕКУЩИЕ и применяются к любому
/// периоду: так их и называют на экране.
///
/// Чистый Dart: без Flutter и Firestore — проверяется `test/kpi_stage2_*`.
library;

import '../../service_costing/domain/service_material.dart';
import 'ledger_operation.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Величина с точностью
// ─────────────────────────────────────────────────────────────────────────────

/// Точность величины.
enum KpiPrecision {
  /// Известна точно.
  exact,

  /// Нижняя граница: настоящее значение такое или больше.
  atLeast,

  /// Верхняя граница: настоящее значение такое или меньше.
  atMost,
}

/// Величина вклада: число с точностью — или «не посчитано» и почему.
///
/// ЗАЧЕМ ТРИ СОСТОЯНИЯ, А НЕ `num?`. Старая маржа знала только «есть число»
/// и «нет норм»: услуга, у которой у части позиций нормы нет цены, получала
/// себестоимость по оценённым позициям и печаталась ТОЧНОЙ — то есть маржа
/// была завышена, и никто об этом не знал. Граница — это не «—» (она
/// полезна: «вклад не более 46 190») и не число (оно было бы враньём).
class KpiValue {
  const KpiValue.exact(num this.value)
    : precision = KpiPrecision.exact,
      word = null;

  /// [word] — когда ни одной известной части нет: граница 0 верна для
  /// арифметики, а в ячейке печатается слово («ставка не задана»).
  const KpiValue.atLeast(num this.value, [this.word])
    : precision = KpiPrecision.atLeast;
  const KpiValue.atMost(num this.value)
    : precision = KpiPrecision.atMost,
      word = null;

  /// Не посчитано; [word] — почему, словом для ячейки («нет норм»); `null`
  /// — «—» (причина сказана в шапке отчёта). У границы [word] — слово
  /// вместо числа, когда известной части нет вовсе.
  const KpiValue.unknown([this.word])
    : value = null,
      precision = KpiPrecision.exact;

  /// `null` — не посчитано (не ноль).
  final num? value;
  final KpiPrecision precision;
  final String? word;

  bool get isKnown => value != null;
  bool get isExact => value != null && precision == KpiPrecision.exact;
  bool get isAtLeast => value != null && precision == KpiPrecision.atLeast;
  bool get isAtMost => value != null && precision == KpiPrecision.atMost;

  @override
  bool operator ==(Object other) =>
      other is KpiValue &&
      other.value == value &&
      other.precision == precision &&
      other.word == word;

  @override
  int get hashCode => Object.hash(value, precision, word);

  @override
  String toString() => value == null
      ? 'неизвестно${word == null ? '' : ' ($word)'}'
      : '${precision.name} $value';
}

// ─────────────────────────────────────────────────────────────────────────────
// Источники: нормы, цены склада, ставки, прайс
// ─────────────────────────────────────────────────────────────────────────────

/// Состояние источника вклада. У каждого источника — своё: без права на
/// склад процент врачам всё равно виден, и наоборот.
enum KpiSourceState {
  /// Не загружали: отчёт построен без ленивой загрузки (не открыт экран).
  notLoaded,

  /// Прочитан полностью.
  loaded,

  /// Упёрся в потолок выборки — прочитан не весь.
  truncated,

  /// Нет права — «скрыто правами». Запрос НЕ делался: правила отклонили бы
  /// его целиком, и отказ ушёл бы в журнал ошибок как сбой.
  denied,

  /// У клиники выключен модуль — «модуль выключен».
  moduleOff,

  /// Не загрузился — это НЕ ноль.
  failed,

  /// Режим «Все клиники»: нормы, цены и ставки у каждой клиники свои, и
  /// приложить нормы одной клиники к чекам другой значило бы выдумать.
  allClinics,
}

/// Можно ли считать по источнику (весь или часть).
bool kpiSourceUsable(KpiSourceState s) =>
    s == KpiSourceState.loaded || s == KpiSourceState.truncated;

/// Слова ячейки «Расходники» и «Процент врачам», когда считать не по чему.
const String kKpiWordNotLoaded = 'не загружались';
const String kKpiWordAllClinics = 'по одной клинике';
const String kKpiWordNoAccess = 'нет доступа';
const String kKpiWordHidden = 'скрыто правами';
const String kKpiWordModuleOff = 'модуль выключен';
const String kKpiWordFailed = 'не загрузилось';
const String kKpiWordNoNorms = 'нет норм';
const String kKpiWordNoPrices = 'нет цен';
const String kKpiWordPricesPartial = 'цены не посчитаны';
const String kKpiWordNotCounted = 'не посчитан';
const String kKpiWordNoDoctor = 'врач не указан';
const String kKpiWordNoRate = 'ставка не задана';
const String kKpiWordNoProfile = 'нет профиля';
const String kKpiWordPercentUnknown = 'процент не известен';

/// Слово ячейки для источника в состоянии [s], который считать нельзя;
/// [denied] — своё слово отказа («нет доступа» у склада, «скрыто правами»
/// у ставок).
String? kpiSourceWord(KpiSourceState s, {required String denied}) =>
    switch (s) {
      KpiSourceState.notLoaded => kKpiWordNotLoaded,
      KpiSourceState.allClinics => kKpiWordAllClinics,
      KpiSourceState.denied => denied,
      KpiSourceState.moduleOff => kKpiWordModuleOff,
      KpiSourceState.failed => kKpiWordFailed,
      KpiSourceState.loaded || KpiSourceState.truncated => null,
    };

/// Нормы, цены склада, ставки и прайс текущей клиники — то, что отчёт 15
/// читает сверх общего загрузчика финансов, и состояние каждого.
class ServiceKpiSources {
  const ServiceKpiSources({
    this.norms = KpiSourceState.notLoaded,
    this.materials = const <ServiceMaterial>[],
    this.prices = KpiSourceState.notLoaded,
    this.unitCosts = const <String, num>{},
    this.rates = KpiSourceState.notLoaded,
    this.staffRates = const <String, num?>{},
    this.staffNames = const <String, String>{},
    this.catalog = KpiSourceState.notLoaded,
    this.serviceNames = const <String, String>{},
    this.servicePrices = const <String, num?>{},
    this.serviceActive = const <String, bool>{},
    this.serviceReferrals = const <String, String?>{},
    this.servicePriceFixed = const <String, bool>{},
  });

  /// Ничего не загружали.
  static const ServiceKpiSources notLoaded = ServiceKpiSources();

  /// Нормы расхода (`service_materials`).
  final KpiSourceState norms;
  final List<ServiceMaterial> materials;

  /// Цены склада (`stock_batches`): средневзвешенная по остаткам партий с
  /// ценой ([unitCosts]: товар → цена единицы; нет ключа — цены нет).
  final KpiSourceState prices;
  final Map<String, num> unitCosts;

  /// Ставки (`staff.salary_percent`): uid → ставка; значение `null` —
  /// ставка не задана; нет ключа — профиля нет (удалён или не прочитан).
  final KpiSourceState rates;
  final Map<String, num?> staffRates;
  final Map<String, String> staffNames;

  /// Прайс (`services`): id услуги → ТЕКУЩЕЕ название.
  final KpiSourceState catalog;
  final Map<String, String> serviceNames;

  /// Прайс: id услуги → ТЕКУЩАЯ цена (`readServicePrice`; `null` — цена в
  /// прайсе не задана). Нет ключа — услуги в прочитанном прайсе нет. Читает
  /// отчёт 16 «Отклонение цены от прайса».
  final Map<String, num?> servicePrices;

  /// Прайс: id услуги → в продаже ли (`active`, нет поля — да).
  final Map<String, bool> serviceActive;

  /// Прайс: id услуги → ключ её направления (`services.referral`) СЕЙЧАС;
  /// значение `null` — направление не назначено; нет ключа — услуги нет
  /// среди прочитанных. Читает разрез «Доходы → По направлениям» — из тех
  /// же документов прайса, без второго чтения.
  final Map<String, String?> serviceReferrals;

  /// Прайс: id услуги → фиксированная ли цена СЕЙЧАС (`price_fixed`, нет
  /// поля — да; `readServicePriceFixed`). Нет ключа — услуги нет среди
  /// прочитанных. Читает отчёт 16: у нефиксированной цены сумма, введённая
  /// при регистрации, — не отклонение от прайса.
  final Map<String, bool> servicePriceFixed;
}

// ─────────────────────────────────────────────────────────────────────────────
// Строки чеков по услуге — та же база, что у отчёта 10
// ─────────────────────────────────────────────────────────────────────────────

/// Строка чека или счёта, отнесённая к услуге.
class KpiLine {
  const KpiLine({
    required this.amount,
    required this.refund,
    this.performerId,
    this.performerName,
    this.paymentId,
  });

  /// Сумма строки после скидки (`PaymentItem.subtotal`), положительная и у
  /// возврата — знак задаёт [refund].
  final num amount;

  /// Строка возврата всего чека (вычитается).
  final bool refund;
  final String? performerId;
  final String? performerName;

  /// Платёж строки: у продажи — сам платёж, у возврата — возвращённый. По
  /// нему возврат находит свою же строку продажи в периоде.
  final String? paymentId;

  bool get hasPerformer => performerId != null && performerId!.isNotEmpty;
}

/// Строки одной услуги за период и сколько её оказано.
class ServiceLines {
  ServiceLines();

  final List<KpiLine> lines = <KpiLine>[];

  /// Оказано — как «Услуг» отчёта 10: продажи и счета; возврат количество не
  /// уменьшает.
  int qty = 0;
}

/// Строки чеков и счетов по услугам — ТЕ ЖЕ, из которых отчёт 10 складывает
/// строку услуги (`FinanceLedger._itemPortions`):
///  * продажа (`sale`) и счёт (`invoice`) — начисление, строка к своей
///    услуге после скидки; оплата долга — не начисление;
///  * возврат — только возврат ВСЕГО чека (у такого операция несёт строки
///    платежа); частичный — «Возвраты без разбивки», к услуге не относится;
///  * погашенное (отменённый счёт) не входит;
///  * отбор «Начисление» [accrual] — как у отчёта 10: «Прямые продажи» —
///    продажи и возвраты, «Счета в долг» — только счета.
///
/// Строки без услуги («своя услуга», старые чеки) сюда не попадают: это
/// «Не разложено по прайсу», у него нет ни норм, ни вклада.
Map<String, ServiceLines> serviceLinesOf(
  Iterable<LedgerOperation> ops, {
  String? accrual,
}) {
  final out = <String, ServiceLines>{};
  for (final o in ops) {
    if (!o.counts) continue;
    final accrues =
        o.type == LedgerOpType.sale || o.type == LedgerOpType.invoice;
    if (!accrues && o.type != LedgerOpType.refund) continue;
    final keep = switch (accrual) {
      'sale' => o.type == LedgerOpType.sale || o.type == LedgerOpType.refund,
      'invoice' => o.type == LedgerOpType.invoice,
      _ => true,
    };
    if (!keep) continue;
    final paymentId = switch (o.type) {
      LedgerOpType.sale => o.docId,
      LedgerOpType.refund => o.paymentId,
      _ => null,
    };
    for (final it in o.items) {
      final id = it.serviceId;
      if (id == null || id.isEmpty) continue;
      final s = out.putIfAbsent(id, ServiceLines.new);
      s.lines.add(
        KpiLine(
          amount: it.subtotal,
          refund: !accrues,
          performerId: it.performerId,
          performerName: it.performerName,
          paymentId: paymentId,
        ),
      );
      // units, а не qty: разделённая частичной оплатой строка (K2) —
      // одна услуга в платеже и счёте (PaymentItem.partUnits).
      if (accrues) s.qty += it.units;
    }
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Расходники по нормам
// ─────────────────────────────────────────────────────────────────────────────

/// Расходники услуги за период: норма × цена склада × оказано.
class MaterialsCost {
  const MaterialsCost(
    this.value, {
    this.normLines = 0,
    this.unpricedLines = 0,
    this.normsTruncated = false,
  });

  final KpiValue value;

  /// Позиций в норме услуги.
  final int normLines;

  /// Позиций нормы без цены на складе.
  final int unpricedLines;

  /// Нормы прочитаны не все.
  final bool normsTruncated;

  /// Нормы у услуги есть (хотя бы одна позиция).
  bool get hasNorms => normLines > 0;
}

/// Расходники услуги [serviceId], оказанной [qty] раз.
///
///  * источник нельзя читать (нет права, модуль выключен, не загрузился,
///    «все клиники») — «—» со словом почему;
///  * оказано 0 — расходников 0: норма × 0 (услуга в строке только из-за
///    возврата прошлого чека);
///  * норм нет — «нет норм», а НЕ 0: услуга без нормы выглядела бы
///    стопроцентно прибыльной;
///  * цены нет ни у одной позиции — «нет цен», а НЕ 0. Раньше старая маржа
///    здесь давала себестоимость 0 и маржу 100 % (`service_material.dart`:
///    `cost => knownCost`);
///  * цены нет у части позиций (или нормы прочитаны не все) — «не менее»
///    суммы оценённых: недостающая позиция может только прибавить.
MaterialsCost materialsCostOf({
  required String serviceId,
  required int? qty,
  required ServiceKpiSources sources,
}) {
  final normsWord = kpiSourceWord(sources.norms, denied: kKpiWordNoAccess);
  final pricesWord = kpiSourceWord(sources.prices, denied: kKpiWordNoAccess);
  // Порядок слов — от общего к частному: не загружали и «все клиники» —
  // это про отчёт целиком; отказ и выключенный модуль — про права и
  // настройку; сбой — про конкретный запрос.
  for (final w in const <String>[
    kKpiWordNotLoaded,
    kKpiWordAllClinics,
    kKpiWordNoAccess,
    kKpiWordModuleOff,
    kKpiWordFailed,
  ]) {
    if (normsWord == w || pricesWord == w) {
      return MaterialsCost(KpiValue.unknown(w));
    }
  }
  if (qty == null) return const MaterialsCost(KpiValue.unknown());
  final cost = costOfService(
    serviceId: serviceId,
    materials: sources.materials,
    unitCostOf: (id) => sources.unitCosts[id],
  );
  final truncated = sources.norms == KpiSourceState.truncated;
  if (qty == 0) {
    return MaterialsCost(
      const KpiValue.exact(0),
      normLines: cost.totalLines,
      unpricedLines: cost.unpricedLines,
      normsTruncated: truncated,
    );
  }
  if (cost.hasNoNorms) {
    // Нормы прочитаны не все — «нет норм» сказать нельзя: они могли быть
    // среди непрочитанных.
    return MaterialsCost(
      KpiValue.unknown(truncated ? null : kKpiWordNoNorms),
      normsTruncated: truncated,
    );
  }
  // Партий больше потолка: средняя цена по части партий может уйти в любую
  // сторону — ни «не менее», ни «не более».
  if (sources.prices == KpiSourceState.truncated) {
    return MaterialsCost(
      const KpiValue.unknown(kKpiWordPricesPartial),
      normLines: cost.totalLines,
      normsTruncated: truncated,
    );
  }
  if (cost.pricedLines == 0) {
    return MaterialsCost(
      const KpiValue.unknown(kKpiWordNoPrices),
      normLines: cost.totalLines,
      unpricedLines: cost.unpricedLines,
      normsTruncated: truncated,
    );
  }
  final total = kpiRound2(cost.knownCost * qty);
  return MaterialsCost(
    cost.unpricedLines > 0 || truncated
        ? KpiValue.atLeast(total)
        : KpiValue.exact(total),
    normLines: cost.totalLines,
    unpricedLines: cost.unpricedLines,
    normsTruncated: truncated,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Процент врачам
// ─────────────────────────────────────────────────────────────────────────────

/// Процент врачам по услуге за период.
class DoctorPercent {
  const DoctorPercent(
    this.value, {
    this.linesWithoutDoctor = 0,
    this.withoutRate = const <String>[],
    this.withoutProfile = const <String>[],
    this.salaried = const <String>[],
    this.refundLinesUnknown = 0,
  });

  final KpiValue value;

  /// Строк продаж и счетов без врача (не возвращённых в том же периоде).
  final int linesWithoutDoctor;

  /// Врачи, у которых ставка не задана, — по именам.
  final List<String> withoutRate;

  /// Исполнители без профиля сотрудника (удалён или не прочитан).
  final List<String> withoutProfile;

  /// Врачи со ставкой 0 % — на окладе.
  final List<String> salaried;

  /// Строк возврата без врача или ставки, чью продажу в периоде не нашли.
  final int refundLinesUnknown;
}

/// Процент врачам: Σ по строкам продаж и счетов «сумма строки × ставка
/// исполнителя / 100» минус то же по строкам возвратов всего чека.
///
/// Ставка — ОДНА на врача (`staff.salary_percent`), на все его услуги, как в
/// «Выработке»: ставок «врач × услуга» в системе нет (этап 3 ТЗ не
/// согласован). Считается от НАЧИСЛЕННОГО, а «Выработка» платит от
/// полученного — суммы расходятся, и экран это говорит.
///
///  * строка без врача, врач без ставки или без профиля — часть процента
///    неизвестна. Сумма известной части — «не менее»: строка продажи может
///    только прибавить процент;
///  * та же неизвестная строка в ВОЗВРАТЕ уменьшила бы процент — «не менее»
///    стало бы неправдой. Если её продажа в этом же периоде (возврат того же
///    чека), они гасят друг друга: строка продана и возвращена, процента по
///    ней нет. Иначе процент — «не посчитан»;
///  * ставка 0 — известный ноль (врач на окладе); оклад здесь не вычтен, и
///    пометка это говорит.
DoctorPercent doctorPercentOf({
  required ServiceLines lines,
  required bool linesComplete,
  required ServiceKpiSources sources,
}) {
  final word = kpiSourceWord(sources.rates, denied: kKpiWordHidden);
  if (word != null) return DoctorPercent(KpiValue.unknown(word));
  if (!linesComplete) return const DoctorPercent(KpiValue.unknown());

  String nameOf(KpiLine l) {
    final id = l.performerId!;
    final n = sources.staffNames[id] ?? l.performerName;
    if (n != null && n.trim().isNotEmpty) return n.trim();
    final tail = id.length <= 4 ? id : id.substring(id.length - 4);
    return 'Сотрудник · $tail';
  }

  /// Ставка строки; `null` — неизвестна (нет врача, нет профиля, не задана).
  num? rateOf(KpiLine l) {
    if (!l.hasPerformer) return null;
    final id = l.performerId!;
    if (!sources.staffRates.containsKey(id)) return null;
    return sources.staffRates[id];
  }

  /// Причина неизвестности строки: '' — нет врача, 'r:имя' — ставка не
  /// задана, 'p:имя' — нет профиля.
  String reasonOf(KpiLine l) {
    if (!l.hasPerformer) return '';
    return sources.staffRates.containsKey(l.performerId!)
        ? 'r:${nameOf(l)}'
        : 'p:${nameOf(l)}';
  }

  num known = 0;
  // Строк с известной ставкой — продаж и возвратов. Ноль — «не менее 0»
  // держится ни на одной строке, и в ячейке вместо числа пишется почему.
  var knownLines = 0;
  final salaried = <String>{};
  // Неизвестные строки продаж — по «чек|врач|сумма»: возврат того же чека
  // несёт ровно эти строки и гасит их.
  final open = <String, List<String>>{};
  final reasons = <String, int>{};
  for (final l in lines.lines.where((l) => !l.refund)) {
    final rate = rateOf(l);
    if (rate != null) {
      knownLines++;
      known += l.amount * rate / 100;
      if (rate == 0) salaried.add(nameOf(l));
      continue;
    }
    final r = reasonOf(l);
    reasons[r] = (reasons[r] ?? 0) + 1;
    (open['${l.paymentId}|${l.performerId}|${l.amount}'] ??= <String>[]).add(r);
  }
  var refundUnknown = 0;
  for (final l in lines.lines.where((l) => l.refund)) {
    final rate = rateOf(l);
    if (rate != null) {
      knownLines++;
      known -= l.amount * rate / 100;
      if (rate == 0) salaried.add(nameOf(l));
      continue;
    }
    final pending = l.paymentId == null
        ? null
        : open['${l.paymentId}|${l.performerId}|${l.amount}'];
    if (pending != null && pending.isNotEmpty) {
      final r = pending.removeLast();
      reasons[r] = reasons[r]! - 1;
      continue;
    }
    refundUnknown++;
  }
  final noDoctor = reasons[''] ?? 0;
  final noRate = <String>[
    for (final e in reasons.entries)
      if (e.key.startsWith('r:') && e.value > 0) e.key.substring(2),
  ]..sort();
  final noProfile = <String>[
    for (final e in reasons.entries)
      if (e.key.startsWith('p:') && e.value > 0) e.key.substring(2),
  ]..sort();
  final unknownSales = reasons.values.fold<int>(0, (s, v) => s + v);
  final KpiValue value;
  if (refundUnknown > 0) {
    value = const KpiValue.unknown(kKpiWordNotCounted);
  } else if (unknownSales > 0) {
    // Раньше здесь всегда стояло число: услуга, у которой ни одной строки
    // со ставкой, печаталась «не менее 0» — ноль, подставленный вместо
    // «ставка не задана» (ТЗ §2). Граница 0 остаётся для итога и вклада.
    value = knownLines == 0
        ? KpiValue.atLeast(0, _percentWordOf(reasons))
        : KpiValue.atLeast(kpiRound2(known));
  } else {
    value = KpiValue.exact(kpiRound2(known));
  }
  return DoctorPercent(
    value,
    linesWithoutDoctor: noDoctor,
    withoutRate: noRate,
    withoutProfile: noProfile,
    salaried: salaried.toList()..sort(),
    refundLinesUnknown: refundUnknown,
  );
}

/// Почему процент неизвестен целиком — по причинам неизвестных строк
/// продаж ('' — нет врача, 'r:' — ставка не задана, 'p:' — нет профиля).
String _percentWordOf(Map<String, int> reasons) {
  final kinds = <String>{
    for (final e in reasons.entries)
      if (e.value > 0) e.key.isEmpty ? '' : e.key.substring(0, 2),
  };
  if (kinds.length != 1) return kKpiWordPercentUnknown;
  return switch (kinds.single) {
    '' => kKpiWordNoDoctor,
    'r:' => kKpiWordNoRate,
    _ => kKpiWordNoProfile,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Вклад
// ─────────────────────────────────────────────────────────────────────────────

/// Вклад услуги за период и всё, из чего он сложен.
class ServiceContribution {
  const ServiceContribution({
    required this.serviceId,
    required this.qty,
    required this.net,
    required this.materials,
    required this.percent,
    required this.contribution,
    required this.perUnit,
    required this.marginPercent,
  });

  final String serviceId;

  /// Оказано; `null` — не известно (начисления прочитаны не все).
  final int? qty;

  /// Чистая выручка; `null` — не посчитана.
  final num? net;
  final MaterialsCost materials;
  final DoctorPercent percent;

  /// Чистая выручка − расходники − процент врачам.
  final KpiValue contribution;

  /// Вклад на одну оказанную услугу, в целых сомах.
  final KpiValue perUnit;

  /// Вклад / чистая выручка × 100, до десятой; `null` — вклад не точен
  /// или выручки нет.
  final num? marginPercent;

  /// Убыточная — ТОЛЬКО при точном вкладе (полная себестоимость и точный
  /// процент), как требует ТЗ §2: при неполной себестоимости старая маржа
  /// объявляла бы убыток или прибыль по цифре, которой нет.
  ///
  /// И только у ОКАЗАННОЙ в периоде услуги. Услуга, у которой за период
  /// один возврат прошлой продажи, получает вклад ниже нуля — но это
  /// отмена чужого периода, а не убыток: раньше она попадала в «Убыточных
  /// услуг» и рейтинг убыточных, и владелице говорили, что прибыльная
  /// услуга теряет деньги ([kKpiMarkRefundOnly]).
  bool get isLoss =>
      contribution.isExact && contribution.value! < 0 && (qty ?? 0) > 0;

  /// Не оказывалась, а чистая выручка ниже нуля — в периоде только возврат
  /// прошлой продажи.
  bool get isRefundOnly => qty == 0 && net != null && net! < 0;
}

/// Вклад услуги [serviceId].
///
/// [qty] и [net] — из строки отчёта 10 («Услуг» и «За вычетом возвратов»):
/// одна база, и сумма чистой выручки отчёта 15 совпадает с отчётом 10 по
/// построению. `null` — не посчитано (раздел не загрузился или прочитан не
/// весь).
///
/// [linesComplete] — строки продаж, счетов и возвратов периода прочитаны
/// все (иначе процент «—»: по части строк он мог бы быть и больше, и
/// меньше).
///
/// Вклад:
///  * точен, когда точны все три слагаемых;
///  * «не более», когда расходники или процент — «не менее» (неизвестная
///    часть затрат может только уменьшить вклад);
///  * «—», когда любое слагаемое не посчитано.
ServiceContribution serviceContributionOf({
  required String serviceId,
  required int? qty,
  required num? net,
  required ServiceLines lines,
  required bool linesComplete,
  required ServiceKpiSources sources,
}) {
  final materials = materialsCostOf(
    serviceId: serviceId,
    qty: qty,
    sources: sources,
  );
  final percent = doctorPercentOf(
    lines: lines,
    linesComplete: linesComplete && qty != null,
    sources: sources,
  );
  final m = materials.value;
  final p = percent.value;
  final KpiValue contribution;
  if (net == null || !m.isKnown || !p.isKnown) {
    contribution = const KpiValue.unknown();
  } else {
    final v = kpiRound2(net - m.value! - p.value!);
    contribution = (m.isAtLeast || p.isAtLeast)
        ? KpiValue.atMost(v)
        : KpiValue.exact(v);
  }
  final KpiValue perUnit;
  if (contribution.isKnown && qty != null && qty > 0) {
    // В целых сомах: «на услугу 1 155 сом», как в примере ТЗ; сумма вклада
    // остаётся до тыйына. Верхнюю границу округляем ВВЕРХ: «не более
    // 1 154» при настоящей границе 1 154,4 было бы неправдой.
    final x = contribution.value! / qty;
    perUnit = contribution.isAtMost
        ? KpiValue.atMost(x.ceil())
        : KpiValue.exact(x.round());
  } else {
    perUnit = const KpiValue.unknown();
  }
  final margin = contribution.isExact && net != null && net > 0
      ? kpiRound1(contribution.value! / net * 100)
      : null;
  return ServiceContribution(
    serviceId: serviceId,
    qty: qty,
    net: net,
    materials: materials,
    percent: percent,
    contribution: contribution,
    perUnit: perUnit,
    marginPercent: margin,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Пометки строки словами
// ─────────────────────────────────────────────────────────────────────────────

/// Пометка услуги без норм расхода.
const String kKpiMarkNoNorms = 'вклад не посчитан: нет норм расхода';

/// Пометка услуги, у которой ни у одной позиции нормы нет цены.
const String kKpiMarkNoPrices =
    'вклад не посчитан: ни у одной позиции нормы нет цены на складе '
    '(расходники — не 0)';

/// Пометка врача на окладе.
const String kKpiMarkSalaried = 'врач на окладе — оклад не вычтен';

/// Пометка убыточной услуги.
const String kKpiMarkLoss = 'убыточная: вклад меньше нуля';

/// Пометка услуги, которую в периоде не оказывали, а вернули прошлую
/// продажу.
const String kKpiMarkRefundOnly =
    'в периоде не оказывалась — только возврат прошлой продажи: вклад ниже '
    'нуля из-за возврата, а не убыточности';

/// Пометка возврата, процент по которому не оценить.
const String kKpiMarkRefundUnknown =
    'вклад не посчитан: у возвращённой строки не указан врач или ставка, а '
    'её продажи в периоде нет — процент нельзя оценить даже с одной стороны';

String _rowsWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11 ? 'строки' : 'строк';
}

String _ofWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11 ? 'позиции' : 'позиций';
}

/// Пометки строки услуги — словами, едут в выгрузку вместе со значениями.
List<String> serviceContributionMarks(ServiceContribution c) {
  final m = c.materials;
  final p = c.percent;
  return <String>[
    if (m.value.word == kKpiWordNoNorms) kKpiMarkNoNorms,
    if (m.value.word == kKpiWordNoPrices) kKpiMarkNoPrices,
    if (m.value.isAtLeast && m.unpricedLines > 0)
      'у ${m.unpricedLines} из ${m.normLines} ${_ofWord(m.normLines)} нормы '
          'нет цены — расходники не менее, вклад не более',
    if (m.value.isAtLeast && m.normsTruncated)
      'нормы прочитаны не все — расходники не менее, вклад не более',
    if (m.value.isKnown == false && m.normsTruncated && m.value.word == null)
      'вклад не посчитан: нормы расхода прочитаны не все',
    if (p.linesWithoutDoctor > 0)
      'у ${p.linesWithoutDoctor} ${_rowsWord(p.linesWithoutDoctor)} не указан '
          'врач — процент по ним не вычтен, вклад не более',
    if (p.withoutRate.isNotEmpty)
      'ставка не задана (${p.withoutRate.join(', ')}) — процент по '
          '${p.withoutRate.length == 1 ? 'его' : 'их'} строкам не вычтен, '
          'вклад не более',
    if (p.withoutProfile.isNotEmpty)
      'нет профиля сотрудника (${p.withoutProfile.join(', ')}) — ставка '
          'неизвестна, вклад не более',
    if (p.refundLinesUnknown > 0) kKpiMarkRefundUnknown,
    if (p.salaried.isNotEmpty) '$kKpiMarkSalaried (${p.salaried.join(', ')})',
    if (c.isLoss) kKpiMarkLoss,
    if (c.isRefundOnly) kKpiMarkRefundOnly,
  ];
}

// ─────────────────────────────────────────────────────────────────────────────
// Округление
// ─────────────────────────────────────────────────────────────────────────────

/// До тыйына, без хвостов двоичной арифметики: норма «0,8 сом × 20 мл» —
/// это 16, а не 16,000000000000004. Округляется каждое слагаемое строки,
/// итог колонки — сумма округлённых, как на экране.
num kpiRound2(num v) {
  if (v is int) return v;
  final r = (v * 100).roundToDouble() / 100;
  return r == r.roundToDouble() ? r.toInt() : r;
}

/// До десятой (проценты).
num kpiRound1(num v) {
  final r = (v * 10).roundToDouble() / 10;
  return r == r.roundToDouble() ? r.toInt() : r;
}
