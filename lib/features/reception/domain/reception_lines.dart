/// Посещение из нескольких услуг в Регистратуре — чистая логика формы
/// (модуль «Несколько услуг в посещении», `lab_reception`).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНА. Экран Регистратуры — три тысячи строк, и
/// решения «какие услуги предложить», «сколько к оплате», «можно ли
/// записывать» в нём не проверить без Firestore. Здесь они — функции: их
/// проверяет тест, а экран только показывает.
library;

import '../../../core/auth/clinic_types.dart';
import '../../clinics/domain/clinic.dart';
import '../../payments/domain/service_item.dart';
import '../../referrals/domain/referral_kind.dart';
import '../../visits/domain/visit.dart';
import 'reception_referrals.dart';

/// Включена ли у клиники СЕССИИ форма нескольких услуг.
///
/// Закрыто при неизвестности, в отличие от `moduleOnProvider` (тот «пока не
/// знаем — да», чтобы меню не мигало): пока документ клиники не загружен
/// или загружен документ ДРУГОЙ клиники (владелец платформы только что
/// переключился), Регистратура — прежняя, с одной услугой. Иначе у
/// «Цадмир (основная)» на мгновение загрузки появлялась бы чужая форма, и
/// регистратор у живой очереди нажимал бы не туда. [moduleOn] — ответ
/// `moduleOnProvider(kModLabReception)`: он остаётся источником, эта функция
/// лишь не верит ему, пока клиника неизвестна.
bool labReceptionEnabled({
  required Clinic? clinic,
  required String? sessionClinicId,
  required bool moduleOn,
}) =>
    moduleOn &&
    clinic != null &&
    clinic.id == sessionClinicId &&
    clinic.has(kModLabReception);

/// Флаг клиники СЕССИИ «платная запись при закрытой кассе» (C6). Неизвестно
/// — `false`, как было до флага.
bool registerPricedWhenCashClosedFor({
  required Clinic? clinic,
  required String? sessionClinicId,
}) =>
    clinic != null &&
    clinic.id == sessionClinicId &&
    clinic.registerPricedWhenCashClosed;

/// Строка формы: услуга прайса (как её видели при выборе), количество и —
/// у услуги с нефиксированной ценой — сумма за единицу, как её набрали.
class ReceptionLine {
  const ReceptionLine(this.service, {this.qty = 1, this.priceText});

  final ServiceItem service;
  final int qty;

  /// Набранная «Стоимость за ед.» (текст поля, как есть): только у услуги
  /// с нефиксированной ценой ([ServiceItem.priceFixed] = false). `null` —
  /// не набирали: берётся цена прайса. Текст, а не число: стёртое поле —
  /// это «сумма не введена», а не прежняя цена и не ноль.
  final String? priceText;

  ReceptionLine withQty(int q) =>
      ReceptionLine(service, qty: q, priceText: priceText);
}

/// Отметить услугу [s] (строка с количеством 1) или снять, если она уже
/// отмечена. Без цены — без изменений: «цены нет» не «бесплатно».
///
/// Сверх [kVisitItemsMax] строк правила не примут — но строку не теряем
/// молча: она добавляется, а форма красным говорит, сколько лишних.
///
/// У услуги с нефиксированной ценой сумма строки сразу — цена прайса
/// (подсказка): поле на экране и итог показывают одно и то же, даже если
/// прайс поправят, пока форма открыта.
List<ReceptionLine> toggleLine(List<ReceptionLine> lines, ServiceItem s) {
  if (!s.hasPrice) return lines;
  if (lines.any((l) => l.service.id == s.id)) return removeLine(lines, s.id);
  return <ReceptionLine>[
    ...lines,
    ReceptionLine(
      s,
      priceText: s.priceFixed ? null : servicePriceInput(s.price!),
    ),
  ];
}

/// Отметить услугу [s], если она ещё не отмечена (Enter в поиске).
List<ReceptionLine> addLine(List<ReceptionLine> lines, ServiceItem s) =>
    lines.any((l) => l.service.id == s.id) ? lines : toggleLine(lines, s);

/// Количество строки услуги [serviceId] — в пределах 1..[kVisitItemQtyMax].
List<ReceptionLine> setLineQty(
  List<ReceptionLine> lines,
  String serviceId,
  int qty,
) {
  if (qty < 1 || qty > kVisitItemQtyMax) return lines;
  return <ReceptionLine>[
    for (final l in lines)
      if (l.service.id == serviceId) l.withQty(qty) else l,
  ];
}

/// «Стоимость за ед.» строки услуги [serviceId] — как набрана; проверка —
/// в [receptionLinesProblem].
List<ReceptionLine> setLinePrice(
  List<ReceptionLine> lines,
  String serviceId,
  String text,
) => <ReceptionLine>[
  for (final l in lines)
    if (l.service.id == serviceId)
      ReceptionLine(l.service, qty: l.qty, priceText: text)
    else
      l,
];

/// Цена ОДНОЙ единицы строки [l] по нынешней услуге [now]: фиксированная —
/// из прайса; нефиксированная — набранная (не набирали — цена прайса;
/// набрали неверно — `null`). Услуги нет или нет её цены — `null`.
num? lineUnitPrice(ReceptionLine l, ServiceItem? now) {
  if (now == null || !now.hasPrice) return null;
  if (now.priceFixed) return now.price;
  final t = l.priceText;
  return t == null ? now.price : parseRegistrationPrice(t);
}

/// Убрать строку услуги [serviceId].
List<ReceptionLine> removeLine(List<ReceptionLine> lines, String serviceId) =>
    <ReceptionLine>[
      for (final l in lines)
        if (l.service.id != serviceId) l,
    ];

/// Услуги для выбора в форме нескольких услуг, в порядке показа: по
/// направлениям (в порядке справочника), затем «Без направления».
///
/// Та же логика направления, что у формы одной услуги, где она ещё
/// применима: направление, которое сейчас выбрать нельзя (скрыто, его
/// раздел у клиники выключен), не предлагается и своими услугами — иначе
/// пациента записали бы в раздел, которого у клиники нет. Нет ни одного
/// выбираемого направления — весь прайс одним списком, как и в форме одной
/// услуги (регистрацию из-за пустого справочника не останавливаем).
List<ServiceItem> receptionLineCatalog(
  List<ServiceItem> catalog,
  List<ReferralKind> selectable,
) {
  if (selectable.isEmpty) return List<ServiceItem>.unmodifiable(catalog);
  // Внутри направления — по категории прайса (без категории — первыми),
  // порядок прайса внутри категории сохраняется: заголовок группы списка —
  // «направление · категория» ([receptionLineHeader]), и без этого у
  // лаборатории «Гематология» и «Биохимия» перемежались бы по алфавиту.
  List<ServiceItem> byCategory(Iterable<ServiceItem> xs) {
    final list = xs.toList();
    final order = <String, int>{};
    for (final s in list) {
      order.putIfAbsent(s.category ?? '', () => order.length);
    }
    final keys = order.keys.toList()..sort();
    return <ServiceItem>[
      for (final k in keys)
        for (final s in list)
          if ((s.category ?? '') == k) s,
    ];
  }

  return <ServiceItem>[
    for (final k in selectable)
      ...byCategory(catalog.where((s) => s.referral == k.key)),
    ...byCategory(catalog.where((s) => s.referral == null)),
  ];
}

/// Заголовок группы в списке выбора: направление и, если есть, категория
/// прайса — «Лабораторные анализы · Биохимия». Строки списка тогда без
/// подписи категории (плотнее: на экране ноутбука видно вдвое больше
/// анализов). `null` — группировать не по чему (см. [receptionLineGroup]).
String? receptionLineHeader(ServiceItem s, List<ReferralKind> selectable) {
  final g = receptionLineGroup(s, selectable);
  if (g == null) return null;
  final c = s.category?.trim() ?? '';
  return c.isEmpty ? g : '$g · $c';
}

/// Подпись группы услуги [s] в списке выбора: название направления или
/// [kServicesWithoutReferral]. `null` — группировать не по чему (у клиники
/// нет выбираемых направлений, список одним куском).
String? receptionLineGroup(ServiceItem s, List<ReferralKind> selectable) {
  if (selectable.isEmpty) return null;
  final key = s.referral;
  if (key == null) return kServicesWithoutReferral;
  for (final k in selectable) {
    if (k.key == key) return k.name;
  }
  return kServicesWithoutReferral;
}

/// Строка формы [line], сверенная с прайсом [catalog] на момент записи:
/// цена и название — нынешние (прайс могли поправить, пока форма была
/// открыта), `null` — услуги в прайсе больше нет.
ServiceItem? currentService(ReceptionLine line, List<ServiceItem> catalog) {
  for (final s in catalog) {
    if (s.id == line.service.id) return s;
  }
  return null;
}

/// Итог формы: сумма «цена × количество» по нынешнему прайсу (у
/// нефиксированной цены — по набранной, [lineUnitPrice]). `null` — хотя бы
/// у одной строки цены нет, услуги в прайсе больше нет или сумма набрана
/// неверно: такой итог неизвестен, и на кнопке «оплатить N сом» стоять не
/// должен.
///
/// [listPrices] — итог по ценам ПРАЙСА, без набранных сумм: по нему экран
/// решает «запись платная», пока сумму ещё набирают.
num? receptionLinesTotal(
  List<ReceptionLine> lines,
  List<ServiceItem> catalog, {
  bool listPrices = false,
}) {
  if (lines.isEmpty) return null;
  num sum = 0;
  for (final l in lines) {
    final now = currentService(l, catalog);
    final price = listPrices ? now?.price : lineUnitPrice(l, now);
    if (price == null) return null;
    sum += price * l.qty;
  }
  return sum;
}

/// Почему строки формы нельзя записать (`null` — можно). Говорит, ЧТО
/// поправить, а не «ошибка».
String? receptionLinesProblem(
  List<ReceptionLine> lines,
  List<ServiceItem> catalog,
) {
  if (lines.isEmpty) return 'Выберите хотя бы одну услугу';
  if (lines.length > kVisitItemsMax) {
    return 'В одном посещении — не больше $kVisitItemsMax услуг';
  }
  for (final l in lines) {
    final s = currentService(l, catalog);
    final name = l.service.name;
    if (s == null) {
      return 'Услуги «$name» больше нет в прайсе — уберите её из списка';
    }
    if (!s.hasPrice) {
      return 'У услуги «$name» $kServiceNoPrice — уберите её или задайте '
          'цену в «Направления и услуги»';
    }
    final t = l.priceText;
    if (!s.priceFixed && t != null) {
      final err = validateRegistrationPrice(t);
      if (err != null) return 'Стоимость «$name»: $err';
    }
    if (l.qty < 1 || l.qty > kVisitItemQtyMax) {
      return 'Количество «$name» — от 1 до $kVisitItemQtyMax';
    }
  }
  return null;
}

/// Строки посещения из строк формы — по НЫНЕШНЕМУ прайсу [catalog] (у
/// нефиксированной цены — набранная сумма), со снимком названия
/// направления каждой услуги из справочника [kinds].
///
/// Вызывать после [receptionLinesProblem] == `null`: строки без цены или
/// без услуги здесь пропускаются бы молча, поэтому функция на них бросает.
List<VisitItem> buildVisitItems(
  List<ReceptionLine> lines,
  List<ServiceItem> catalog,
  Iterable<ReferralKind> kinds,
) {
  final out = <VisitItem>[];
  for (final l in lines) {
    final s = currentService(l, catalog);
    final price = lineUnitPrice(l, s);
    if (s == null || price == null) {
      throw StateError('Строка «${l.service.name}» не прошла проверку');
    }
    out.add(
      VisitItem(
        serviceId: s.id,
        name: s.name,
        price: price,
        qty: l.qty,
        referral: s.referral,
        referralName: s.referral == null
            ? null
            : referralNameFor(s.referral, kinds),
        analysisTypeIds: s.analysisTypeIds,
      ),
    );
  }
  return out;
}

/// Направление посещения целиком: общее у всех строк — оно; разные или у
/// части строк нет — `null`.
///
/// Нужно тому, что у приёма одно на всех: снэк «К анализам» после оплаты,
/// направление новой карты. Подставлять направление первой строки значило
/// бы выдать догадку за факт — у каждой строки оно своё и записано в ней.
String? commonReferral(List<ReceptionLine> lines) {
  if (lines.isEmpty) return null;
  final first = lines.first.service.referral;
  if (first == null) return null;
  for (final l in lines) {
    if (l.service.referral != first) return null;
  }
  return first;
}
