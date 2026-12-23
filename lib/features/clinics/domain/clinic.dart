import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/session_verdict.dart' show sessionMaxHoursOf;
import '../../../core/pdf/clinic_letterhead.dart' show correctClinicName;

/// Регистратура: регистрация платного приёма сразу проводит оплату тем же
/// шагом — без отдельного «Оплатить» (так хочет главная клиника).
const String kReceptionPayAtRegistration = 'at_registration';

/// Регистратура: приём ждёт оплаты в очереди, деньги принимают отдельным
/// шагом. Поведение всех клиник до появления настройки.
const String kReceptionPayCashier = 'cashier';

/// Значение `reception_payment` из документа; всё, кроме
/// [kReceptionPayAtRegistration], — [kReceptionPayCashier]. Те же два
/// значения принимают правила (`clinicFieldsOk`).
String readReceptionPayment(dynamic raw) => raw == kReceptionPayAtRegistration
    ? kReceptionPayAtRegistration
    : kReceptionPayCashier;

/// Подпись режима оплаты Регистратуры для экрана и журнала.
String receptionPaymentLabel(String mode) =>
    mode == kReceptionPayAtRegistration ? 'при регистрации' : 'через кассу';

/// Поле «Оплата без подтверждений» в `clinics/{id}` (ведёт ТОЛЬКО владелец
/// платформы, см. [Clinic.receptionAutoPay]).
const String kReceptionAutoPayField = 'reception_auto_pay';

/// Поле срока сеанса в `clinics/{id}` (фаза 5г, ТЗ 3.4).
const String kSessionMaxHoursField = 'session_max_hours';

/// «включено» / «выключено» — для экрана и журнала.
String receptionAutoPayWord(bool on) => on ? 'включено' : 'выключено';

/// Клиника-арендатор (tenant) мульти-клиничной системы «Цадмир» — документ
/// коллекции Firestore `clinics/{id}`.
///
/// Простой immutable-класс с [fromMap] (по образцу `StaffMember`/`Patient`).
/// Ключи документа — snake_case. Реестром клиник управляет ТОЛЬКО платформенный
/// администратор; операционные данные каждой клиники изолируются полем
/// `clinic_id` во всех прочих коллекциях (см. `core/auth/clinic_scope.dart`).
/// Id документа `clinics/{id}` — это и есть значение `clinic_id` данных клиники.
///
/// Мульти-профильность: у клиники есть [type] (профиль — гепатология/ЛОР/…),
/// [subtitle] (специальность под названием в сайдбаре) и [modules] — набор
/// РАБОТАЮЩИХ модулей (функций), по которому строятся меню, роутер и
/// встроенные кнопки. Владелец платформы правит [storedModules].
///
/// Продажа: [active] (приостановка) и [paidUntil] (оплачено до) задают
/// [access] — полный доступ, предупреждение, льготный период, только
/// просмотр или приостановка. Те же поля проверяет firestore.rules.
class Clinic {
  const Clinic({
    required this.id,
    required this.name,
    required this.type,
    required this.subtitle,
    required this.modules,
    Set<String>? storedModules,
    this.modulesVersion = kModulesSchemaVersion,
    this.paidUntil,
    this.paidUntilUnreadable = false,
    this.address,
    this.phone,
    this.licenseNo,
    this.stampPng,
    this.active = true,
    this.createdAt,
    this.receptionPayment = kReceptionPayCashier,
    this.cashOverrideAllowed = true,
    this.registerPricedWhenCashClosed = false,
    this.receptionAutoPay = false,
    this.sessionMaxHours,
  }) : storedModules = storedModules ?? modules;

  /// Id документа `clinics/{id}` — он же `clinic_id` в данных этой клиники.
  final String id;
  final String name;

  /// Ключ профиля клиники (см. `kClinicTypes`), например `hematology`.
  final String type;

  /// Подзаголовок (специальность) в сайдбаре, например «Гематологический центр».
  final String subtitle;

  /// РАБОТАЮЩИЕ модули (ключи `kMod*`): сохранённые, приведённые к текущей
  /// версии схемы, плюс обязательные, минус те, чьи зависимости выключены
  /// (см. [effectiveModules]). Навигация и встроенные функции смотрят СЮДА.
  final Set<String> modules;

  /// Модули так, как их выбрал владелец (после приведения версии), — для
  /// редактора тумблеров. Может содержать модуль с выключенной зависимостью:
  /// редактор покажет его как «не работает без …».
  final Set<String> storedModules;

  /// Версия схемы списка модулей в документе (`modules_v`, по умолчанию 1).
  final int modulesVersion;

  /// Исключающая граница оплаты: начало дня, следующего за последним
  /// оплаченным, по Бишкеку (см. [paidBoundaryFor]). `null` — срок не задан
  /// (без ограничения) ИЛИ не распознан — различает [paidUntilUnreadable].
  final DateTime? paidUntil;

  /// В документе есть `paid_until`, но это не отметка времени (вписано руками
  /// в консоли строкой или числом). Правила на таком значении отклоняют любую
  /// запись клиники, поэтому выдать его за «без ограничения» значило бы
  /// сказать «оплачено» там, где запись закрыта, — см. [ClinicAccess.of].
  final bool paidUntilUnreadable;

  /// Реквизиты для шапки печатных бланков (все необязательные). Пока их не
  /// заполнили, бланк печатает только название и специальность — как раньше,
  /// но уже НЕ захардкоженные.
  final String? address;
  final String? phone;

  /// Номер лицензии на медицинскую деятельность — печатается в подвале бланка.
  final String? licenseNo;

  /// Штамп клиники: PNG в base64. Хранится прямо в документе — картинка
  /// печати укладывается в лимит Firestore, отдельное хранилище не нужно.
  final String? stampPng;

  /// Активна ли клиника. Неактивную можно временно «заморозить» без удаления
  /// (данные сохраняются, но работа в ней приостановлена).
  final bool active;

  final DateTime? createdAt;

  /// Как Регистратура принимает оплату: [kReceptionPayAtRegistration] или
  /// [kReceptionPayCashier] (поле `reception_payment`, ведёт ТОЛЬКО владелец
  /// платформы в «Клиники»). Нет поля или в нём непонятное значение —
  /// «через кассу»: так работали все клиники до появления настройки, и
  /// неизвестное значение не должно молча включить приём денег при
  /// регистрации.
  final String receptionPayment;

  /// Регистрация платного приёма сразу проводит оплату тем же шагом.
  bool get payAtRegistration => receptionPayment == kReceptionPayAtRegistration;

  /// Действует ли у клиники исключение «провести деньги без смены с
  /// причиной» (`cash_override_allowed`, ведёт ТОЛЬКО владелец платформы).
  ///
  /// Правило владельца «касса закрыта — денег нет» критическое, а исключение
  /// сегодня есть у любого супер-админа (`permAs`) и у держателей
  /// `cash.override`. Клинике, которой оно не нужно («Ибн Сина»), его
  /// выключают флагом: правила (`overrideOk`, ветка исключения
  /// `visitCashOk`) отказывают, а экраны прячут кнопки «без смены» и
  /// говорят почему. Нет поля — РАЗРЕШЕНО, как было: иначе выкатка отняла
  /// бы исключение у «Цадмир (основная)», у которой поля нет. В документе
  /// не `false` (в том числе мусор) — тоже разрешено: так же читают правила
  /// (`!= false`).
  final bool cashOverrideAllowed;

  /// Можно ли записать ПЛАТНОЕ посещение «ждёт оплаты», когда смена кассы
  /// не открыта (`register_priced_when_cash_closed`, ведёт ТОЛЬКО владелец
  /// платформы) — утренний забор крови до прихода кассира. Деньги при этом
  /// всё равно принимает только открытая смена.
  ///
  /// Нет поля — ЗАПРЕЩЕНО, как было: платная запись при закрытой кассе
  /// отправляла пациента к окну, где оплату принять некому. Разрешает
  /// только явное `true` (так же читают правила, `== true`).
  final bool registerPricedWhenCashClosed;

  /// «Оплата без подтверждений» (`reception_auto_pay`, ведёт ТОЛЬКО
  /// владелец платформы): после «Зарегистрировать и оплатить» окно «Чек» не
  /// открывается, а закрытая смена кассы с известным остатком последнего
  /// пересчёта открывается сама (см.
  /// `lib/features/reception/domain/reception_auto_pay.dart`).
  ///
  /// Просьба владельца «Цадмир (основная)»: регистратор у живой очереди
  /// нажимал «Чек → Готово» на каждого пациента, а утром ещё и открывал
  /// смену вручную, вводя ту же сумму, что вчера пересчитал кассир.
  ///
  /// Нет поля — ВЫКЛЮЧЕНО, как было у всех клиник. Включает только явное
  /// `true`: строка «true», вписанная руками в консоли, не должна молча
  /// убрать окно «Чек» и начать открывать смены. Правила это поле не
  /// читают (решает клиент — о том, КАК показать оплату, а не МОЖНО ли её
  /// провести): деньги и смена по-прежнему проходят через те же правила.
  /// Действует только вместе с [payAtRegistration].
  final bool receptionAutoPay;

  /// Срок сеанса сотрудника в часах (`session_max_hours`, фаза 5г, ТЗ 3.4):
  /// вход старше срока правила не пускают (`clinicStateOk`), владельца
  /// платформы — пускают. `null` — срока нет (так у «Цадмир»: решение
  /// владельца 06.12.2026, вопрос 1). Пишет только владелец платформы.
  final int? sessionMaxHours;

  /// Справочный профиль клиники (метка, шаблон модулей и т.п.).
  ClinicType get typeInfo => clinicTypeFor(type);

  /// Работает ли модуль [key] у этой клиники.
  bool has(String key) => modules.contains(key);

  /// Режим доступа на момент [now] (по умолчанию — сейчас).
  ClinicAccess access([DateTime? now]) => ClinicAccess.of(
    active: active,
    paidUntil: paidUntil,
    paidUntilUnreadable: paidUntilUnreadable,
    now: now ?? DateTime.now(),
  );

  /// Через сколько режим доступа сменится сам (см. [ClinicAccess.recheckIn]).
  Duration? accessRecheckIn([DateTime? now]) => ClinicAccess.recheckIn(
    active: active,
    paidUntil: paidUntil,
    paidUntilUnreadable: paidUntilUnreadable,
    now: now ?? DateTime.now(),
  );

  factory Clinic.fromMap(Map<String, dynamic> map) {
    DateTime? readTs(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    // Back-compat: клиники, заведённые ДО появления профилей (`default`,
    // `clinic-b`), не имеют полей type/subtitle/modules — подставляем
    // гепатологию (профиль «Цадмир», см. clinicTypeFor) и её шаблон модулей.
    final typeInfo = clinicTypeFor(map['type']?.toString());
    final rawSubtitle = map['subtitle']?.toString();
    final rawModules = map['modules'];

    // Приведение списка модулей к текущей схеме.
    //  * modules_v ≥ 2 — список берётся как есть: его сохранил новый клиент.
    //  * Старый явный список — сохранённые ключи ПЛЮС все модули версии 2:
    //    до неё эти разделы работали у всех, и выкатка не должна отнять у
    //    действующей клиники приёмы врача или назначения. Так же считают
    //    правила (`modulesV2()` в firestore.rules).
    //  * Списка нет — шаблон профиля.
    final version = (map['modules_v'] as num?)?.toInt() ?? 1;
    final Set<String> stored;
    if (rawModules is List) {
      final listed = rawModules.map((e) => e.toString()).toSet();
      stored = version >= kModulesSchemaVersion
          ? listed
          : <String>{...listed, ...kModulesAddedInV2};
    } else {
      stored = typeInfo.modules;
    }

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    // Явный null — «без ограничения» (так его читают и правила:
    // `get('paid_until', null) == null`). Любое другое значение, которое не
    // разобралось в момент времени, — нераспознанный срок, а не его отсутствие.
    final rawPaid = map['paid_until'];
    final paidUntil = readTs(rawPaid);

    return Clinic(
      id: map['id']?.toString() ?? '',
      // «Ибн Сина» — неверное название в базе; программа везде показывает
      // правильное (см. correctClinicName).
      name: correctClinicName(map['name']?.toString() ?? ''),
      type: typeInfo.key,
      subtitle: (rawSubtitle == null || rawSubtitle.trim().isEmpty)
          ? typeInfo.subtitle
          : rawSubtitle,
      modules: effectiveModules(stored),
      storedModules: stored,
      modulesVersion: version,
      paidUntil: paidUntil,
      paidUntilUnreadable: rawPaid != null && paidUntil == null,
      address: str(map['address']),
      phone: str(map['phone']),
      licenseNo: str(map['license_no']),
      stampPng: str(map['stamp_png']),
      // Отсутствие поля трактуем как «активна» (клиника по умолчанию, заведённая
      // при миграции, могла не получить явный флаг).
      active: map['active'] != false,
      createdAt: readTs(map['created_at']),
      receptionPayment: readReceptionPayment(map['reception_payment']),
      // Только явное false выключает исключение, только явное true
      // разрешает платную запись без смены — как в правилах (C6).
      cashOverrideAllowed: map['cash_override_allowed'] != false,
      registerPricedWhenCashClosed:
          map['register_priced_when_cash_closed'] == true,
      receptionAutoPay: map[kReceptionAutoPayField] == true,
      sessionMaxHours: sessionMaxHoursOf(map[kSessionMaxHoursField]),
    );
  }
}
