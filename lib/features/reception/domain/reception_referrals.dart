/// Направление и услуга в Регистратуре и в карте пациента — чистая логика.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНОВ. Раньше направления были тремя константами, а
/// карта «направление → модуль» была продублирована в Регистратуре и в
/// форме карты: в одной из копий фильтровался только «Фиброскан», и форма
/// карты предлагала «Анализы» клинике без «Лаборатории». Теперь список ведёт
/// клиника (`referral_kinds`), раздел направления — его `targetModule`, а
/// решения «что показать в выпадашке», «какие услуги у направления» и
/// «оплачивать ли при регистрации» — функции этого файла: их проверяет тест,
/// и два экрана не придумывают каждый своё.
library;

import '../../payments/domain/service_item.dart';
import '../../referrals/domain/referral_kind.dart';

/// Пометка направления, которое записано в карту или приём, но выбрать его
/// заново нельзя (снято, скрыто или его раздел у клиники выключен).
const String kReferralRetiredSuffix = ' (архив)';

/// Подсказка Регистратуре, когда у клиники нет ни одного направления для
/// выбора: поле тогда необязательно, а настраивают список там.
const String kReferralsNotConfigured =
    'Направления не настроены — «Направления и услуги»';

/// У выбранного направления нет услуг в прайсе.
const String kReferralHasNoServices =
    'У направления нет услуг — добавьте их в «Направления и услуги»';

/// Список направлений пришёл из пустого локального кэша без связи: это
/// стандартный набор из программы, а не список клиники (см.
/// [referralsUnverified]).
const String kReferralsUnverified =
    'Нет связи с сервером: список направлений клиники не проверен — '
    'показан стандартный';

/// Список направлений — догадка, а не список клиники: у клиники нет
/// сохранённого списка ПО ДАННЫМ КЭША, а сервер не спрошен.
///
/// Раньше Регистратура предлагала такой список молча, как настоящий, — в
/// том числе направления, которые клиника скрыла или переименовала. Теперь
/// поле говорит это словами. Регистрацию не останавливаем: ключи
/// стандартных направлений у клиники те же, а запись без связи — штатный
/// режим стойки.
bool referralsUnverified(ReferralKindsLoad? load) =>
    load != null && load.standardFallback && load.fromCache;

/// Пока направление не выбрано, услуги не из чего выбирать.
const String kPickReferralFirst = 'Сначала выберите направление';

/// Подпись группы услуг, заведённых до направлений.
const String kServicesWithoutReferral = 'Без направления';

/// Подпись услуги, у которой в прайсе нет цены (одна на все экраны).
const String kServiceNoPrice = kServiceNoPriceLabel;

/// Что сказать регистратору без права оплаты в режиме «оплата при
/// регистрации».
const String kPaymentByCashier = 'оплату примет кассир';

/// Подпись главной кнопки Регистратуры в режиме «оплата при регистрации».
const String kRegisterAndPayLabel = 'Зарегистрировать и оплатить';

/// Направления, которые можно выбрать сейчас: активные, и раздел (если он
/// есть) у клиники включён. Порядок — как в [active].
///
/// Направление в раздел, которого у клиники нет, отправило бы пациента в
/// никуда — в фиброскан клиники без фиброскана.
List<ReferralKind> selectableReferralKinds(
  Iterable<ReferralKind> active,
  bool Function(String module) moduleOn,
) => <ReferralKind>[
  for (final k in active)
    if (k.active &&
        k.key.trim().isNotEmpty &&
        (k.targetModule == null || moduleOn(k.targetModule!)))
      k,
];

/// Пункт выпадашки «Направление».
class ReferralChoice {
  const ReferralChoice({
    required this.key,
    required this.label,
    this.retired = false,
  });

  /// Значение — ключ направления (то, что пишется в карту и приём).
  final String key;

  /// Подпись. У [retired] — с пометкой [kReferralRetiredSuffix].
  final String label;

  /// Записанное значение, которое выбрать заново нельзя: оно в списке только
  /// для того, чтобы его было видно и чтобы оно не потерялось молча.
  final bool retired;

  @override
  bool operator ==(Object other) =>
      other is ReferralChoice &&
      other.key == key &&
      other.label == label &&
      other.retired == retired;

  @override
  int get hashCode => Object.hash(key, label, retired);

  @override
  String toString() => 'ReferralChoice($key, $label, retired: $retired)';
}

/// Пункты выпадашки «Направление»: выбираемые [selectable] по порядку и
/// после них — значения из [keep], которых среди выбираемых нет.
///
/// [keep] — записанное в карту и выбранное сейчас. Раньше форма карты для
/// значения вне списка ставила пустое поле, а при сохранении молча
/// переписывала то же значение: на экране «не указано», в базе «Анализы».
/// Теперь такое значение видно как «Анализы (архив)» и остаётся, пока
/// пользователь не выберет другое. Выпадашка, чьего значения нет среди
/// пунктов, к тому же падает.
///
/// Подпись архивного — по ПОЛНОМУ справочнику [all] (включая скрытые), затем
/// по подписям прежних версий: см. [referralLabel].
List<ReferralChoice> referralChoices({
  required List<ReferralKind> selectable,
  required Iterable<ReferralKind> all,
  Iterable<String?> keep = const <String?>[],
}) {
  final out = <ReferralChoice>[
    for (final k in selectable) ReferralChoice(key: k.key, label: k.name),
  ];
  final seen = <String>{for (final c in out) c.key};
  for (final raw in keep) {
    final key = raw?.trim() ?? '';
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(
      ReferralChoice(
        key: key,
        label: '${referralLabel(key, all)}$kReferralRetiredSuffix',
        retired: true,
      ),
    );
  }
  return out;
}

/// Снимок названия направления [key] для приёма (`visits.referral_name`).
///
/// Берётся из того, что регистратор видел в выпадашке: так переименование
/// направления потом не переписывает историю приёма.
String? referralNameFor(String? key, Iterable<ReferralKind> all) {
  final label = referralLabel(key, all);
  return label.isEmpty ? null : label;
}

/// Маршрут раздела, куда ведёт направление [key] (`null` — раздела нет).
///
/// Раньше это был `switch` по двум зашитым ключам. Теперь раздел — свойство
/// направления в справочнике клиники ([ReferralKind.targetModule]); маршрут
/// — из [kReferralTargetRoutes], а для модуля без записи там — первый
/// маршрут оболочки с этим модулем ([routeModules], обычно `kRouteModule`).
/// Доступен ли он сотруднику, экран проверяет сам (права ∧ модули).
String? referralTargetRoute(
  String? key,
  Iterable<ReferralKind> all, {
  required Map<String, String> routeModules,
}) {
  final k = key?.trim() ?? '';
  if (k.isEmpty) return null;
  String? module;
  for (final r in all) {
    if (r.key == k) {
      module = r.targetModule;
      break;
    }
  }
  if (module == null || module.isEmpty) return null;
  final direct = kReferralTargetRoutes[module];
  if (direct != null) return direct;
  for (final e in routeModules.entries) {
    if (e.value == module) return e.key;
  }
  return null;
}

/// Услуги для поля «Услуга» Регистратуры.
class ReceptionServiceGroups {
  const ReceptionServiceGroups({
    required this.ofReferral,
    required this.unassigned,
    this.needsReferral = false,
  });

  /// Услуги выбранного направления. Если направлений у клиники нет — весь
  /// прайс одним списком (фильтровать не по чему).
  final List<ServiceItem> ofReferral;

  /// Отдельная группа [kServicesWithoutReferral]: услуги, которым направление
  /// ещё не назначено. Без неё до того, как владелец разложит прайс по
  /// направлениям, Регистратура осталась бы без услуг вовсе.
  final List<ServiceItem> unassigned;

  /// Направления у клиники есть, а не выбрано ни одно: показать услуги
  /// нельзя — сначала направление.
  final bool needsReferral;

  bool get isEmpty => ofReferral.isEmpty && unassigned.isEmpty;

  /// Все услуги в порядке показа.
  List<ServiceItem> get all => <ServiceItem>[...ofReferral, ...unassigned];
}

/// Услуги прайса [catalog] для направления [referralKey].
///
/// [referralsConfigured] — есть ли у клиники направления для выбора. Нет —
/// весь прайс одним списком: регистрацию не останавливаем из-за пустого
/// справочника.
ReceptionServiceGroups servicesForReferral(
  List<ServiceItem> catalog,
  String? referralKey, {
  required bool referralsConfigured,
}) {
  final key = referralKey?.trim() ?? '';
  if (!referralsConfigured && key.isEmpty) {
    return ReceptionServiceGroups(
      ofReferral: List<ServiceItem>.unmodifiable(catalog),
      unassigned: const <ServiceItem>[],
    );
  }
  if (key.isEmpty) {
    return const ReceptionServiceGroups(
      ofReferral: <ServiceItem>[],
      unassigned: <ServiceItem>[],
      needsReferral: true,
    );
  }
  return ReceptionServiceGroups(
    ofReferral: <ServiceItem>[
      for (final s in catalog)
        if (s.referral == key) s,
    ],
    unassigned: <ServiceItem>[
      for (final s in catalog)
        if (s.referral == null) s,
    ],
  );
}

/// Остаётся ли услуга [s] выбранной при направлении [referralKey].
///
/// Услуга другого направления при смене направления сбрасывается: иначе
/// пациент с направлением «Вакцинация» ушёл бы с услугой «Фиброскан».
/// Услуга без направления подходит любому.
bool serviceFitsReferral(ServiceItem s, String? referralKey) =>
    s.referral == null || s.referral == (referralKey?.trim() ?? '');

/// Как Регистратура поступает с оплатой только что записанного приёма.
enum RegistrationPayment {
  /// Как было всегда («через кассу»): приём ждёт оплаты; у кого есть право,
  /// тому сразу открывается окно оплаты.
  viaQueue,

  /// «Оплата при регистрации»: приём записывается и оплачивается одним
  /// нажатием — без отдельного окна подтверждения.
  payNow,

  /// «Оплата при регистрации», но у регистратора нет права принимать
  /// оплату: приём записывается, оплату примет кассир.
  byCashier,
}

/// Решение об оплате при регистрации.
///
/// [payAtRegistration] — настройка клиники (владелец платформы, «Клиники»);
/// пока документ клиники не загружен, провайдер отвечает `false`, и
/// Регистратура ведёт себя как раньше. [canPay] — право принять оплату
/// приёма (платёж И отметка «оплачен»). [servicePrice] — цена выбранной
/// услуги: без цены (нет услуги, бесплатный приём) брать нечего.
RegistrationPayment registrationPayment({
  required bool payAtRegistration,
  required bool paymentsOn,
  required bool canPay,
  required num? servicePrice,
}) {
  if (!payAtRegistration || !paymentsOn) return RegistrationPayment.viaQueue;
  if (servicePrice == null || servicePrice <= 0) {
    return RegistrationPayment.viaQueue;
  }
  return canPay ? RegistrationPayment.payNow : RegistrationPayment.byCashier;
}

/// Платёж при регистрации не прошёл, а приём уже записан.
///
/// Главное в тексте — что приём НЕ потерян и деньги в системе НЕ приняты:
/// он ждёт оплаты в очереди, и оплату проводят кнопкой на его плитке.
/// Повторное «Зарегистрировать и оплатить» завело бы второй приём.
String registrationPaymentFailedText({
  required int queueNumber,
  required String reason,
}) {
  final no = queueNumber > 0 ? ' № $queueNumber' : '';
  final why = reason.trim();
  return 'Приём$no записан, но оплата не прошла'
      '${why.isEmpty ? '' : ': $why'}. Деньги не приняты — приём ждёт '
      'оплаты в очереди. Примите оплату кнопкой «Оплатить» на его плитке; '
      'регистрировать пациента заново не нужно.';
}
