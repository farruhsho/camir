/// Типы (профили) клиник и модули (функции) платформы «Цадмир».
///
/// Платформа продаётся многим клиникам разных профилей. Владелец платформы
/// (платформенный админ) заводит клинику, выбирает профиль — он задаёт ШАБЛОН
/// включённых модулей, — а затем точечно включает и выключает модули каждой
/// клинике на экране «Клиники».
///
/// Модуль — единица продажи: раздел меню, встроенная функция другого экрана
/// или и то и другое. Выключенный модуль скрыт в интерфейсе И закрыт в
/// firestore.rules (`moduleOn`): скрытие кнопки — не защита.
library;

// ── Ключи модулей ──────────────────────────────────────────────────────────
// Строки — те же, что в firestore.rules (moduleOn('…')) и в документах
// clinics/{id}.modules. Переименовывать нельзя: это данные клиентов.

const String kModDashboard = 'dashboard';
const String kModReception = 'reception';
const String kModPatients = 'patients';
const String kModAnalyses = 'analyses';
const String kModFibroscan = 'fibroscan';
const String kModInventory = 'inventory';
const String kModPayments = 'payments';
const String kModAudit = 'audit';

/// Устарел с версии 2 списка модулей: справочник следует за своим модулем
/// (виды анализов — за «Лабораторией», пороги фиброскана — за «Фибросканом»,
/// МКБ — за «Картотекой»). Иначе возможно бессмысленное состояние «анализы
/// включены, а справочник анализов выключен». В старых документах ключ
/// остаётся и ни на что не влияет.
const String kModCatalog = 'catalog';

// Добавлены в версии 2. До неё эти разделы модулями не были и работали у
// ВСЕХ клиник — см. [kModulesAddedInV2].
const String kModCabinets = 'cabinets';
const String kModDebts = 'debts';
const String kModPayroll = 'payroll';
const String kModEncounters = 'encounters';
const String kModOrders = 'orders';
const String kModCosting = 'service_costing';
const String kModDevices = 'devices';
const String kModAttachments = 'attachments';
const String kModMessaging = 'messaging';
const String kModFibrosisIndices = 'fibrosis_indices';
const String kModTherapy = 'therapy';
const String kModFollowup = 'followup';
const String kModNotices = 'notices';
const String kModReports = 'reports';

/// «Финансы и аналитика» (docs/finance/PLAN.md §4): обзор показателей,
/// смены со снимками, бухгалтерские отчёты и выгрузки; вкладка ККМ — только
/// вместе с модулем [kModKkm].
///
/// Появился ПОСЛЕ версии 2 и в [kModulesAddedInV2] НЕ входит — намеренно.
/// Тот список означает «работало у всех до появления модулей, поэтому
/// включено у старых документов»; новый платный раздел у действующей клиники
/// включает владелец платформы, а не выкатка. Отдельная версия схемы для
/// этого не нужна: документ с `modules_v: 2` читается буквально (ключа нет —
/// выключен), документ без `modules_v` — «сохранённые + модули версии 2»
/// (тоже без него); так же считают правила (`rawHave`/`modulesV2()`).
/// Новые клиники получают модуль из шаблона профиля.
///
/// Исключение — документ клиники вовсе без списка `modules` (заведённые до
/// профилей) или без документа: клиент берёт шаблон профиля, правила —
/// «все модули» (`modules == null`), и «Финансы» у такой клиники включены
/// сразу. Это прежнее правило «нет списка — всё», а не новое решение;
/// скрипт миграции прода называет такие клиники в отчёте.
const String kModFinance = 'finance';

/// Модуль «ККМ» — кассовый аппарат: фискальные смены, Z-отчёты, номера чеков
/// ККМ у платежей и возвратов.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ МОДУЛЬ. Раньше ККМ была частью «Кассы», и клиника, у
/// которой кассового аппарата нет вовсе, получала его повсюду: после каждой
/// оплаты окно спрашивало номер чека ККМ, закрытие смены писало «N чеков без
/// номера ККМ», в меню висел пункт «ККМ», а история и отчёты помечали каждую
/// смену «без чека ККМ». Выключенный модуль — ККМ нигде: интерфейс не
/// спрашивает, не упоминает и не считает «чеков без номера» (это не ноль, а
/// «не применяется»), а правила закрывают `kkm_shifts`, `kkm_locks` и
/// привязку номера чека к платежу и возврату (`moduleOn('kkm')`).
///
/// По умолчанию ВЫКЛЮЧЕН — и у действующих клиник, и в шаблонах профилей
/// новых: включает владелец платформы в «Клиники» той клинике, у которой
/// аппарат есть. В [kModulesAddedInV2] не входит, как и [kModFinance]:
/// документ с `modules_v: 2` читается буквально (ключа нет — выключен),
/// документ без `modules_v` — «сохранённые + модули версии 2» (тоже без
/// него). Миграция данных не нужна.
///
/// Документ клиники вовсе без списка `modules` (заведённые до профилей):
/// клиент берёт шаблон профиля — ККМ выключена, — а правила по прежнему
/// правилу «нет списка — всё» её пропускают. Расхождение в безопасную
/// сторону (клиент строже правил) и только у таких документов: владелец,
/// сохранив состав модулей в «Клиники», запишет список, и правила совпадут
/// с клиентом.
///
/// Требует «Кассу»: номер чека привязывается к платежу и возврату, а смена
/// ККМ сверяется с операциями кассы.
const String kModKkm = 'kkm';

/// Модуль «Несколько услуг в посещении» — Регистратура записывает пациента
/// сразу на несколько услуг прайса (пять анализов — одно посещение, одна
/// оплата, один чек со строками), а не на одну.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ МОДУЛЬ. Лаборатории («Ибн Сина») нужно посещение из
/// нескольких анализов, а у «Цадмир (основная)» Регистратура каждый день
/// работает с одной услугой на приём, и её экран менять нельзя: другая
/// форма — другие нажатия у живой очереди. Модуль включает только форму
/// нескольких услуг в Регистратуре. Данные (`visits.items`), оплата
/// строками и чек одинаковы для всех клиник; посещение без строк — прежний
/// приём с одной услугой, и он работает везде, как раньше.
///
/// По умолчанию ВЫКЛЮЧЕН — как [kModKkm]: в [kModulesAddedInV2] и в шаблоны
/// профилей не входит. У «Цадмир (основная)» явный список модулей с
/// `modules_v: 2` — ключа нет, модуль выключен без миграции. Включает
/// владелец платформы в «Клиники».
///
/// Требует «Регистратуру»: без неё записывать посещения негде.
const String kModLabReception = 'lab_reception';

/// Модуль «Лабораторный процесс» — утверждённые нормы и конструктор бланков
/// (фаза 2 «Ибн Сина», docs/ibn_sina/PLAN.md §2.5); дальше — взятие
/// материала, проверка и утверждение результатов (фаза 3).
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ МОДУЛЬ. У «Цадмир (основная)» лаборатория каждый день
/// выдаёт настоящие результаты по нормам из своего справочника, и её экраны,
/// флаги, FIB-4/APRI и бланки менять нельзя. Лаборатории «Ибн Сина» нужно
/// обратное: норма и флаг «выше/ниже нормы» — ТОЛЬКО из версии, которую
/// утвердил специалист с источником; до неё — «нормы не утверждены» и бланк
/// черновиком. Всё это включается этим ключом и ничем другим.
///
/// По умолчанию ВЫКЛЮЧЕН — как [kModKkm] и [kModLabReception]: в
/// [kModulesAddedInV2] и в шаблоны профилей не входит, включает владелец
/// платформы в «Клиники».
///
/// ЗАВИСИМОСТЬ ОТ «ЛАБОРАТОРИИ» — БЕЗ `requires` (PLAN §2.1, вариант 2).
/// Модуль с `requires`, который проверяют правила, обязан иметь клаузу в
/// `moduleDepsOk`, а каждый ключ быстрого списка стоит выражение на КАЖДОМ
/// `moduleOn`, в том числе на оплате приёма — самом узком месте правил.
/// Поэтому зависимость выражена иначе: правила проверяют этот модуль только
/// как `clinicHasModule(myClinic(), 'lab_workflow')` и только внутри `allow`,
/// где уже есть `moduleOn('analyses')` (это держит
/// test/rules_modules_guard_test.dart), а клиент снимает его без
/// «Лаборатории» через [kClientOnlyRequires] в [effectiveModules].
///
/// Пока документ клиники не загружен или загружен документ другой клиники,
/// экраны и ветки этого модуля ЗАКРЫТЫ (см. `labWorkflowEnabled` в
/// lib/features/lab_refs/domain/lab_workflow_gate.dart) — в отличие от
/// `moduleOnProvider`, который в это время отвечает «да»: иначе у «Цадмир» на
/// мгновение загрузки появлялись бы чужие кнопки и чужие правила флага.
const String kModLabWorkflow = 'lab_workflow';

/// Модуль «Бланк лаборатории без утверждения» — простой режим лаборатории
/// (решение владельца 16.12.2026 для «Ибн Сина»): найти или вписать
/// пациента, выбрать бланк-панель, внести шапку и значения, «Сохранить» — и
/// сразу печатается НАСТОЯЩИЙ бланк (шапка, разделы, подписи шаблона,
/// Word-копия) с номером. Без кассы, назначений, взятия материала, проверки и
/// утверждения; нормы — из справочника, как у «Цадмир».
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ МОДУЛЬ, А НЕ ОСЛАБЛЕННЫЙ [kModLabWorkflow]. Процесс
/// лаборатории держит в правилах инварианты (номер — только утверждённому,
/// нормы — только из утверждённой версии, четыре глаза), и самые узкие его
/// пути уже у предела выражений. Простой режим идёт ПРЕЖНИМ путём записи
/// (без статуса) — тем же, что у «Цадмир»; меняется только вид бумаги. Этот
/// ключ правила не проверяют вовсе (как [kModFinance]): прежний путь открыт
/// любой клинике без «Лабораторного процесса», а поле шапки `header` правила
/// принимают у прежней записи с той же проверкой, что у лаборатории.
///
/// С «Лабораторным процессом» вместе не действует: тот главнее (см.
/// `labBlankSimpleOn`). Требует «Лабораторию» — через
/// [kClientOnlyRequires], без клаузы в `moduleDepsOk`.
///
/// По умолчанию ВЫКЛЮЧЕН: в [kModulesAddedInV2] и в шаблоны профилей не
/// входит, включает владелец платформы в «Клиники».
const String kModLabBlank = 'lab_blank';

/// Простой режим бланка действует при включённых модулях [mods]: модуль
/// [kModLabBlank] есть, а «Лабораторного процесса» нет.
bool labBlankSimpleOn(Set<String> mods) =>
    mods.contains(kModLabBlank) && !mods.contains(kModLabWorkflow);

/// Версия схемы списка модулей, которую пишет этот клиент (`modules_v`).
///
/// [kModFinance] её не поднимает: версия меняет только то, как читать СТАРЫЙ
/// список, а модуль, выключенный у старых документов, ничего «доприбавлять»
/// не требует.
const int kModulesSchemaVersion = 2;

/// Модули, появившиеся в версии 2.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ СПИСОК. У клиник, заведённых раньше, в документе явный
/// список из старых ключей. Прочитай его буквально — и у действующей клиники
/// в момент выкатки пропали бы приёмы врача, назначения, долги и т.д., хотя
/// она ими пользуется. Поэтому документ без `modules_v: 2` трактуется так:
/// сохранённые ключи ПЛЮС все эти. То же правило — в firestore.rules
/// (`modulesV2()`): клиент и правила обязаны совпадать.
const Set<String> kModulesAddedInV2 = <String>{
  kModCabinets,
  kModDebts,
  kModPayroll,
  kModEncounters,
  kModOrders,
  kModCosting,
  kModDevices,
  kModAttachments,
  kModMessaging,
  kModFibrosisIndices,
  kModTherapy,
  kModFollowup,
  kModNotices,
  kModReports,
};

/// Модули, которые выключить нельзя: на карте пациента держится всё
/// остальное. Тумблер показывается, но заблокирован.
const Set<String> kCoreModules = <String>{kModPatients};

/// Описание модуля для экрана «Клиники».
class ModuleInfo {
  const ModuleInfo({
    required this.key,
    required this.label,
    required this.hint,
    required this.group,
    this.requires = const <String>{},
    this.requiresAny = const <String>{},
  });

  final String key;
  final String label;

  /// Одна строка: что именно включает модуль (владелец продаёт по ней).
  final String hint;

  /// Группа в редакторе модулей.
  final String group;

  /// Работает только вместе со ВСЕМИ этими модулями.
  final Set<String> requires;

  /// Работает, если включён ХОТЯ БЫ ОДИН из этих модулей.
  final Set<String> requiresAny;

  bool get isCore => kCoreModules.contains(key);
}

const String kGroupCore = 'Основа';
const String kGroupFront = 'Регистратура и деньги';
const String kGroupMedical = 'Медицина';
const String kGroupStock = 'Склад';
const String kGroupHepatology = 'Гепатология';
const String kGroupManagement = 'Управление';

/// Группы в порядке показа.
const List<String> kModuleGroups = <String>[
  kGroupCore,
  kGroupFront,
  kGroupMedical,
  kGroupStock,
  kGroupHepatology,
  kGroupManagement,
];

/// Каталог модулей в порядке показа. Единственный источник подписей,
/// групп и зависимостей.
const List<ModuleInfo> kModuleCatalog = <ModuleInfo>[
  ModuleInfo(
    key: kModPatients,
    label: 'Картотека пациентов',
    hint: 'Карты, поиск, когорты по МКБ, справочник МКБ — всегда включена',
    group: kGroupCore,
  ),
  ModuleInfo(
    key: kModReception,
    label: 'Регистратура',
    hint: 'Приём пациентов, очередь дня, запись из карты',
    group: kGroupFront,
  ),
  // Рядом с «Регистратурой»: это её форма записи. В шаблоны профилей не
  // входит (см. [kModLabReception]).
  ModuleInfo(
    key: kModLabReception,
    label: 'Несколько услуг в посещении',
    hint:
        'Регистратура записывает пациента сразу на несколько услуг: одно '
        'посещение, одна оплата, один чек со строками (лаборатория)',
    group: kGroupFront,
    requires: <String>{kModReception},
  ),
  ModuleInfo(
    key: kModCabinets,
    label: 'Кабинеты и табло',
    hint: 'Вызов пациента в кабинет, табло ожидания',
    group: kGroupFront,
    requires: <String>{kModReception},
  ),
  ModuleInfo(
    key: kModPayments,
    label: 'Касса',
    hint: 'Оплата, смены, изъятия, расходы, прайс, история кассы',
    group: kGroupFront,
  ),
  // Рядом с «Кассой»: ККМ — её надстройка для клиники с кассовым аппаратом.
  // В шаблоны профилей не входит (см. [kModKkm]).
  ModuleInfo(
    key: kModKkm,
    label: 'ККМ',
    hint:
        'Кассовый аппарат: смены ККМ, Z-отчёты, номер чека ККМ после оплаты '
        'и возврата — только если аппарат есть',
    group: kGroupFront,
    requires: <String>{kModPayments},
  ),
  ModuleInfo(
    key: kModDebts,
    label: 'Долги',
    hint: 'Продажа в долг, счета и погашение',
    group: kGroupFront,
    requires: <String>{kModPayments},
  ),
  ModuleInfo(
    key: kModPayroll,
    label: 'Выработка и процент врачам',
    hint: 'Расчёт процента специалистов и выплата из кассы',
    group: kGroupFront,
    requires: <String>{kModPayments},
  ),
  ModuleInfo(
    key: kModEncounters,
    label: 'Приёмы врача (ЭМК)',
    hint: 'Осмотр, диагноз по МКБ, план, подпись приёма',
    group: kGroupMedical,
  ),
  ModuleInfo(
    key: kModAnalyses,
    label: 'Лаборатория',
    hint: 'Анализы и панели, нормы, бланки, справочник видов анализов',
    group: kGroupMedical,
  ),
  // Рядом с «Лабораторией»: её процесс для клиники-лаборатории. БЕЗ
  // `requires` намеренно — см. [kModLabWorkflow]; зависимость от
  // «Лаборатории» держит [kClientOnlyRequires], и подсказка говорит о ней
  // словами (редактор модулей пишет «Нужен модуль …» только по `requires`).
  // В шаблоны профилей не входит.
  ModuleInfo(
    key: kModLabWorkflow,
    label: 'Лабораторный процесс',
    hint:
        'Утверждённые нормы с источником и конструктор бланков; дальше — '
        'взятие материала и утверждение результатов. Работает только вместе '
        'с «Лабораторией» и «Назначениями»',
    group: kGroupMedical,
  ),
  // Простой режим лаборатории — без `requires` по той же причине, что и
  // [kModLabWorkflow] (правила его не проверяют); «Лабораторию» держит
  // [kClientOnlyRequires].
  ModuleInfo(
    key: kModLabBlank,
    label: 'Бланк без утверждения',
    hint:
        'Простой режим лаборатории: пациент → значения → «Сохранить» — и сразу '
        'настоящий бланк с шапкой, подписями и Word-копией. Без кассы, '
        'назначений и утверждения; нормы из справочника. Не действует вместе '
        'с «Лабораторным процессом»',
    group: kGroupMedical,
  ),
  ModuleInfo(
    key: kModOrders,
    label: 'Назначения',
    hint: 'Рабочий список лаборатории, этикетки пробирок',
    group: kGroupMedical,
    requires: <String>{kModAnalyses},
  ),
  ModuleInfo(
    key: kModAttachments,
    label: 'Вложения',
    hint: 'Файлы к карте и приёму (нужен Firebase Storage)',
    group: kGroupMedical,
  ),
  ModuleInfo(
    key: kModMessaging,
    label: 'Сообщения пациентам',
    hint: 'Кнопки WhatsApp в карте и в листе обзвона',
    group: kGroupMedical,
  ),
  ModuleInfo(
    key: kModInventory,
    label: 'Склад',
    hint: 'Товары, партии, сроки годности, движения',
    group: kGroupStock,
  ),
  ModuleInfo(
    key: kModCosting,
    label: 'Нормы расхода и себестоимость',
    hint: 'Списание расходников по услугам, маржа в отчётах',
    group: kGroupStock,
    requires: <String>{kModInventory},
  ),
  ModuleInfo(
    key: kModDevices,
    label: 'Оборудование',
    hint: 'Учёт приборов, поверки и обслуживание',
    group: kGroupStock,
  ),
  ModuleInfo(
    key: kModFibroscan,
    label: 'Фиброскан',
    hint: 'Эластометрия LSM/CAP, стадии F и S, заключения',
    group: kGroupHepatology,
  ),
  ModuleInfo(
    key: kModFibrosisIndices,
    label: 'Индексы фиброза',
    hint: 'FIB-4 и APRI в анализах',
    group: kGroupHepatology,
    requires: <String>{kModAnalyses},
  ),
  ModuleInfo(
    key: kModTherapy,
    label: 'Противовирусная терапия',
    hint: 'Курсы ПВТ и контроль SVR12 в карте пациента',
    group: kGroupHepatology,
  ),
  ModuleInfo(
    key: kModFollowup,
    label: 'Диспансерное наблюдение',
    hint: 'Лист обзвона: кого звать на контроль по протоколу',
    group: kGroupHepatology,
    requiresAny: <String>{kModAnalyses, kModFibroscan, kModTherapy},
  ),
  ModuleInfo(
    key: kModNotices,
    label: 'Экстренные извещения ф.058/у',
    hint: 'Извещения о вирусных гепатитах из приёма врача',
    group: kGroupHepatology,
    requires: <String>{kModEncounters},
  ),
  ModuleInfo(
    key: kModDashboard,
    label: 'Дашборд',
    hint: 'Сводка директора: выручка, приёмы, склад',
    group: kGroupManagement,
  ),
  ModuleInfo(
    key: kModReports,
    label: 'Отчёты',
    hint: 'Отчёт за период: деньги, приёмы, назначения, маржа',
    group: kGroupManagement,
  ),
  // Строится на операциях кассы (платежи, возвраты, расходы, смены): без
  // «Кассы» показывать нечего, а правила закрыли бы её коллекции — раздел
  // стал бы кнопкой в никуда.
  ModuleInfo(
    key: kModFinance,
    label: 'Финансы и аналитика',
    hint:
        'Показатели и графики за период, смены кассы, отчёты для бухгалтера '
        '(вкладка ККМ — при модуле «ККМ»)',
    group: kGroupManagement,
    requires: <String>{kModPayments},
  ),
  ModuleInfo(
    key: kModAudit,
    label: 'Журнал изменений',
    hint: 'Кто, что и когда менял (запись журнала идёт всегда)',
    group: kGroupManagement,
  ),
];

/// Модули, разделы которых ЗАКРЫТЫ, пока документ клиники сессии не загружен
/// (или загружен документ другой клиники).
///
/// Обычный раздел в это время открыт (`routeEnabledForModules`,
/// `moduleOnProvider`): меню не мигает, а граница всё равно — правила. Для
/// [kModLabWorkflow] обратная ошибка дороже: у «Цадмир (основная)» на миг
/// загрузки появился бы пункт и экран, которых у неё нет, а правила флага в
/// ветках этого модуля другие.
const Set<String> kModulesClosedWhileUnknown = <String>{kModLabWorkflow};

/// Подписи модулей (для строк вида «Включены: …»).
final Map<String, String> kModuleLabels = <String, String>{
  for (final m in kModuleCatalog) m.key: m.label,
};

/// Все управляемые модули в каноническом порядке.
final List<String> kAllModules = <String>[
  for (final m in kModuleCatalog) m.key,
];

/// Описание модуля по ключу (`null` — неизвестный ключ, например устаревший
/// `catalog` или ключ из будущей версии).
ModuleInfo? moduleInfo(String key) {
  for (final m in kModuleCatalog) {
    if (m.key == key) return m;
  }
  return null;
}

/// Зависимости, которые держит ТОЛЬКО клиент, — модуль → без каких модулей он
/// снимается в [effectiveModules].
///
/// ЗАЧЕМ НЕ `requires`. Зависимость из `requires` правила обязаны выражать
/// клаузой в `moduleDepsOk` (сторож test/rules_modules_guard_test.dart), и
/// каждый ключ этой клаузы стоит выражение на каждом `moduleOn` — в том числе
/// на оплате приёма. [kModLabWorkflow] от «Лаборатории» зависит, но правила
/// выражают это МЕСТОМ проверки: его ветки стоят только внутри `allow`, где
/// уже есть `moduleOn('analyses')` (PLAN §2.1, вариант 2). Клиенту остаётся
/// не показывать модуль без «Лаборатории» — это и делает эта карта.
const Map<String, Set<String>> kClientOnlyRequires = <String, Set<String>>{
  kModLabWorkflow: <String>{kModAnalyses},
  kModLabBlank: <String>{kModAnalyses},
};

/// Модули, без которых модуль ВКЛЮЧЁН и в правилах действует, но работа
/// его не идёт, — только для пометки владельцу в «Клиниках».
///
/// ЗАЧЕМ ОТДЕЛЬНО от [kClientOnlyRequires]. «Лабораторный процесс» без
/// «Назначений» (фаза 3): правила закрывают в такой клинике прежнее создание
/// результата без статуса, а результат процесса принимают только по
/// назначению со взятым материалом — номер исследования шагает под
/// `moduleOn('orders')`. Не вносился бы ни один результат, а редактор модулей
/// показывал модуль работающим. Снимать модуль в [effectiveModules] здесь
/// хуже: правила по-прежнему видят его в списке, и клиент ушёл бы на
/// прежние пути, которые они в такой клинике закрыли, — «Недостаточно прав»
/// вместо слов «Назначения выключены» на экране «Лаборатория».
const Map<String, Set<String>> kClientOnlyWorksWith = <String, Set<String>>{
  kModLabWorkflow: <String>{kModOrders},
};

/// Каких модулей из [kClientOnlyWorksWith] не хватает модулю [key] при
/// работающих [working] (пусто — хватает всех).
List<String> moduleWorksWithMissing(String key, Set<String> working) =>
    <String>[
      for (final k in kClientOnlyWorksWith[key] ?? const <String>{})
        if (!working.contains(k)) k,
    ];

/// ВСЕ обязательные зависимости модуля [m] для интерфейса: `requires` плюс
/// [kClientOnlyRequires]. Один источник для [effectiveModules] и редактора
/// модулей в «Клиниках»: редактор читал только `requires`, и «Лабораторный
/// процесс» без «Лаборатории» стоял включённым без красной пометки «Не
/// работает без …», а карточка клиники писала «выключена зависимость» вместо
/// названия модуля.
Set<String> moduleRequiresAll(ModuleInfo m) => <String>{
  ...m.requires,
  ...?kClientOnlyRequires[m.key],
};

/// Какие модули реально работают при сохранённом наборе [stored].
///
/// Добавляет обязательные ([kCoreModules]) и снимает те, чьи зависимости
/// выключены: «Долги» без «Кассы» или «Назначения» без «Лаборатории» —
/// кнопки, которые ведут в никуда. Правила Firestore закрывают коллекцию
/// модуля-источника, поэтому зависимый модуль без него всё равно не работал
/// бы — здесь это становится видно в интерфейсе.
Set<String> effectiveModules(Set<String> stored) {
  final out = <String>{...stored, ...kCoreModules};
  var changed = true;
  while (changed) {
    changed = false;
    for (final m in kModuleCatalog) {
      if (!out.contains(m.key)) continue;
      final missingAll = !moduleRequiresAll(m).every(out.contains);
      final missingAny =
          m.requiresAny.isNotEmpty && !m.requiresAny.any(out.contains);
      if (missingAll || missingAny) {
        out.remove(m.key);
        changed = true;
      }
    }
  }
  return out;
}

/// Профиль (тип) клиники.
class ClinicType {
  const ClinicType({
    required this.key,
    required this.label,
    required this.subtitle,
    required this.modules,
  });

  /// Значение поля `type` в документе клиники.
  final String key;

  /// Подпись типа в выпадашке при создании.
  final String label;

  /// Подзаголовок под названием клиники в сайдбаре (специальность).
  final String subtitle;

  /// Модули (функции), включённые для этого типа по умолчанию.
  final Set<String> modules;
}

/// Модули, нужные любой клинике независимо от профиля.
const Set<String> _kUniversalModules = <String>{
  kModPatients,
  kModReception,
  kModCabinets,
  kModPayments,
  kModDebts,
  kModPayroll,
  kModEncounters,
  kModAnalyses,
  kModOrders,
  kModAttachments,
  kModMessaging,
  kModInventory,
  kModCosting,
  kModDevices,
  kModDashboard,
  kModReports,
  kModAudit,
  // Новые клиники получают «Финансы» сразу; у действующих он выключен, пока
  // владелец не включит (см. [kModFinance]).
  kModFinance,
  // [kModKkm] здесь НЕТ намеренно: кассовый аппарат есть не у каждой
  // клиники, а включённая без аппарата ККМ спрашивает номер чека после
  // каждой оплаты. Включает владелец платформы — той клинике, у которой
  // аппарат есть.
  //
  // [kModLabReception] здесь тоже НЕТ: другая форма Регистратуры — другие
  // нажатия у живой очереди, и включает её владелец платформы той клинике,
  // которой она нужна.
  //
  // [kModLabWorkflow] — тоже НЕТ: с ним норма и флаг берутся только из
  // утверждённой версии, а до неё бланк печатается черновиком. Новая
  // гепатологическая клиника с ним не получила бы ни одного флага, пока
  // специалист не утвердит нормы; включает владелец платформы.
};

/// Гепатологические модули. Протоколы наблюдения, пороги FIB-4/APRI, курсы
/// ПВТ с SVR12 и извещения ф.058/у (коды B15–B19) написаны под гепатологию —
/// глазной клинике они не нужны и по умолчанию у неё выключены.
const Set<String> _kHepatologyModules = <String>{
  kModFibroscan,
  kModFibrosisIndices,
  kModTherapy,
  kModFollowup,
  kModNotices,
};

/// Каталог типов клиник. ГЕПАТОЛОГИЯ ИДЁТ ПЕРВОЙ: [clinicTypeFor] отдаёт
/// `kClinicTypes.first` для клиники с неизвестным или незаданным профилем —
/// а это сам «Цадмир», гепатологический центр.
///
/// Гематологии и «Общему профилю» фиброскан оставлен включённым, как было
/// до версии 2: владелец выключит его клинике сам, если не нужен.
const List<ClinicType> kClinicTypes = <ClinicType>[
  ClinicType(
    key: 'hepatology',
    label: 'Гепатология',
    subtitle: 'Гепатологический центр',
    modules: <String>{..._kUniversalModules, ..._kHepatologyModules},
  ),
  ClinicType(
    key: 'hematology',
    label: 'Гематология',
    subtitle: 'Гематологический центр',
    modules: <String>{..._kUniversalModules, kModFibroscan},
  ),
  ClinicType(
    key: 'ophthalmology',
    label: 'Офтальмология (глазная)',
    subtitle: 'Офтальмологический центр',
    modules: _kUniversalModules,
  ),
  ClinicType(
    key: 'ent',
    label: 'ЛОР',
    subtitle: 'ЛОР-центр',
    modules: _kUniversalModules,
  ),
  ClinicType(
    key: 'urology',
    label: 'Урология',
    subtitle: 'Урологический центр',
    modules: _kUniversalModules,
  ),
  ClinicType(
    key: 'gynecology',
    label: 'Гинекология (женская)',
    subtitle: 'Женская консультация',
    modules: _kUniversalModules,
  ),
  ClinicType(
    key: 'pediatric',
    label: 'Педиатрия (детская)',
    subtitle: 'Детская клиника',
    modules: _kUniversalModules,
  ),
  ClinicType(
    key: 'general',
    label: 'Общий профиль',
    subtitle: 'Медицинский центр',
    modules: <String>{..._kUniversalModules, kModFibroscan},
  ),
];

/// Тип по ключу.
///
/// Неизвестный или незаданный ключ даёт ПЕРВЫЙ профиль каталога — гепатологию,
/// со всеми модулями. Так клиника `default`, заведённая до появления типов, не
/// «теряет» модули, и профиль по умолчанию совпадает с тем, чем «Цадмир»
/// является на самом деле.
ClinicType clinicTypeFor(String? key) {
  for (final t in kClinicTypes) {
    if (t.key == key) return t;
  }
  return kClinicTypes.first; // hepatology (все модули)
}

// ── Оплата и доступ клиники ────────────────────────────────────────────────

/// Часовой пояс клиник платформы: Asia/Bishkek, UTC+6 круглый год (перехода
/// на летнее время в Кыргызстане нет, поэтому хватает постоянного сдвига).
///
/// ЗАЧЕМ. Граница «оплачено по» раньше считалась полуночью по поясу
/// УСТРОЙСТВА владельца: из браузера, который сообщает UTC (Firefox с
/// resistFingerprinting, машина с неверным поясом), «оплачено по 30.11»
/// превращалось в 01.12 06:00 по Бишкеку, а у владельца в UTC+5 — в 01:00.
/// Правила сравнивают с этим моментом сразу, а клиника видела «последний
/// день льготы» и читала «Недостаточно прав» вместо причины. Дата оплаты —
/// календарная дата КЛИНИКИ, и считается она по Бишкеку, где бы ни стоял
/// компьютер владельца или регистратуры.
const Duration kClinicUtcOffset = Duration(hours: 6);

/// Календарная дата без часов и пояса — в виде `DateTime.utc(г, м, д)`.
///
/// UTC — потому что у UTC нет перехода на летнее время: `+ 1 день` к такой
/// дате всегда даёт следующую дату, а `.day`/`.month` читаются одинаково на
/// любом устройстве.
DateTime clinicDate(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// «Сегодня» по Бишкеку на момент [now] (по умолчанию — сейчас).
DateTime clinicToday([DateTime? now]) =>
    clinicDate((now ?? DateTime.now()).toUtc().add(kClinicUtcOffset));

/// «Сегодня» по Бишкеку строкой `YYYY-MM-DD` — день ПРИЁМА, ВРАЧЕБНОГО
/// ПРИЁМА и НАЗНАЧЕНИЯ (`visits.day`, `encounters.day`, `orders.day`) и
/// ключ запросов «за сегодня» по ним.
///
/// ЗАЧЕМ. Раньше у приёмов, визитов врача и назначений было три своих копии
/// «сегодня» по поясу УСТРОЙСТВА, а у табло кабинетов и дашборда — ещё две.
/// Компьютер с чужим поясом (браузер, сообщающий UTC, — resistFingerprinting;
/// машина, настроенная на соседний пояс) датировал приём соседним днём: к
/// западу от Бишкека — после полуночи по Бишкеку ещё вчерашним, к востоку —
/// вечером уже завтрашним. Пациент пропадал из списка «Сегодня» у соседнего
/// окна и с табло, талон брался из счётчика очереди чужого дня. День клиники
/// один — бишкекский, где бы ни стоял компьютер.
///
/// ДЕНЕЖНЫЕ ДОКУМЕНТЫ ЭТОЙ ФУНКЦИЕЙ НЕ ДАТИРУЮТСЯ: их день — местный день
/// устройства НАМЕРЕННО, он согласован с окнами правил (`localTodayIso` в
/// `cash_docs.dart`). Смену кассы открывает `shiftOpenDayIso` — та же
/// бишкекская дата, своя функция ради правила `shiftOpenDayOk`.
String clinicTodayIso([DateTime? now]) {
  final d = clinicToday(now);
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// Граница оплаты для «оплачено по [lastPaidDay] включительно»: начало
/// следующего дня по Бишкеку, момент в UTC. Берутся только год, месяц и день
/// [lastPaidDay] — пояс устройства, на котором его выбрали, роли не играет.
DateTime paidBoundaryFor(DateTime lastPaidDay) => DateTime.utc(
  lastPaidDay.year,
  lastPaidDay.month,
  lastPaidDay.day + 1,
).subtract(kClinicUtcOffset);

/// Последний оплаченный день (календарная дата по Бишкеку, см. [clinicDate])
/// по исключающей границе [paidUntil].
///
/// Не `paidUntil - 1 день` в местном времени: на устройстве в UTC граница
/// 01.12 00:00 по Бишкеку — это 30.11 18:00, и полоса писала «оплата истекла
/// 29.11» на день раньше настоящего. Граница, вписанная не ровно в полночь
/// (руками в консоли), округляется вниз: клинике обещаем не больше, чем
/// оплачено.
DateTime lastPaidDayOf(DateTime paidUntil) {
  final local = paidUntil.toUtc().add(kClinicUtcOffset);
  return DateTime.utc(local.year, local.month, local.day - 1);
}

/// За сколько дней до конца оплаты клиника видит предупреждение.
const int kPaymentWarnDays = 7;

/// Льготный период после конца оплаты: записи ещё вносятся, на экране красное
/// предупреждение. Нужен и технически — платёж, принятый офлайн ДО конца
/// оплаты, долетает до сервера позже. То же окно — в firestore.rules
/// (`clinicPaid()`): клиент и правила обязаны совпадать.
const int kPaymentGraceDays = 3;

/// Режим доступа клиники.
enum ClinicAccessLevel {
  /// Оплачено (или срок не задан), предупреждать не о чем.
  full,

  /// До конца оплаты осталось не больше [kPaymentWarnDays] дней.
  expiringSoon,

  /// Оплата закончилась, идёт льготный период: работа ещё возможна.
  grace,

  /// Льготный период прошёл: только просмотр и печать, новые записи не
  /// вносятся (правила Firestore их отклоняют).
  readOnly,

  /// Клиника приостановлена владельцем платформы: работа закрыта целиком.
  suspended,
}

/// Доступ клиники на момент [now].
class ClinicAccess {
  const ClinicAccess(
    this.level, {
    this.lastPaidDay,
    this.days,
    this.paidUntilUnreadable = false,
  });

  final ClinicAccessLevel level;

  /// Последний оплаченный день (для текста «оплачено по 30.11.2026»):
  /// календарная дата по Бишкеку, см. [lastPaidDayOf].
  final DateTime? lastPaidDay;

  /// Сколько дней осталось: до конца оплаты ([ClinicAccessLevel.expiringSoon])
  /// или до конца льготного периода ([ClinicAccessLevel.grace]).
  final int? days;

  /// `paid_until` в документе есть, но это не отметка времени (вписано руками
  /// в консоли не тем типом). Уровень при этом [ClinicAccessLevel.readOnly]:
  /// правила на таком значении не могут сравнить срок и отклоняют любую
  /// запись клиники, чтение проходит. Текст должен называть причину —
  /// «срок оплаты не распознан», а не «оплата истекла»: оплачена клиника или
  /// нет, по этому полю не узнать.
  final bool paidUntilUnreadable;

  bool get canWrite =>
      level != ClinicAccessLevel.readOnly &&
      level != ClinicAccessLevel.suspended;

  /// Вычисляет доступ.
  ///
  /// [paidUntil] — ИСКЛЮЧАЮЩАЯ граница: начало дня, следующего за последним
  /// оплаченным (так хранится `paid_until` в документе клиники и так его
  /// сравнивают правила: `request.time < paid_until + 3 дня`). Сравнение —
  /// моментов времени, поэтому пояс устройства на уровень не влияет; дата
  /// для текста — по Бишкеку ([lastPaidDayOf]).
  ///
  /// [paidUntilUnreadable] — см. одноимённое поле. Раньше нераспознанное
  /// значение разбиралось в `null` и выдавалось за «без ограничения»: экран
  /// обещал полный доступ, а правила отклоняли каждую запись, и сотрудник
  /// читал «Недостаточно прав».
  static ClinicAccess of({
    required bool active,
    required DateTime? paidUntil,
    required DateTime now,
    bool paidUntilUnreadable = false,
  }) {
    if (!active) return const ClinicAccess(ClinicAccessLevel.suspended);
    if (paidUntilUnreadable) {
      return const ClinicAccess(
        ClinicAccessLevel.readOnly,
        paidUntilUnreadable: true,
      );
    }
    if (paidUntil == null) return const ClinicAccess(ClinicAccessLevel.full);
    final lastPaid = lastPaidDayOf(paidUntil);
    // Дни округляем вверх: «осталось 0 дней» в последний оплаченный день
    // читалось бы как «уже всё». Считаем по микросекундам, а не по часам или
    // минутам: при усечении до часов с 23:00 до 24:00 «последний день»
    // наступал бы на день раньше, при усечении до минут — счётчик менялся бы
    // за минуту до полуночи, раньше, чем его пересчитает таймер
    // ([nextChange]).
    int daysUntil(DateTime end) =>
        (end.difference(now).inMicroseconds / Duration.microsecondsPerDay)
            .ceil();
    if (now.isBefore(paidUntil)) {
      final days = daysUntil(paidUntil);
      return ClinicAccess(
        days <= kPaymentWarnDays
            ? ClinicAccessLevel.expiringSoon
            : ClinicAccessLevel.full,
        lastPaidDay: lastPaid,
        days: days,
      );
    }
    final graceEnd = paidUntil.add(const Duration(days: kPaymentGraceDays));
    if (now.isBefore(graceEnd)) {
      return ClinicAccess(
        ClinicAccessLevel.grace,
        lastPaidDay: lastPaid,
        days: daysUntil(graceEnd),
      );
    }
    return ClinicAccess(ClinicAccessLevel.readOnly, lastPaidDay: lastPaid);
  }

  /// Ближайший момент после [now], когда [of] даст другой результат
  /// (уровень или число дней), или `null` — больше ничего не изменится само.
  ///
  /// Все такие моменты — `paidUntil + k дней` при k от −[kPaymentWarnDays]
  /// (начало предупреждения) до +[kPaymentGraceDays] (конец льготы): уровни
  /// меняются на этих границах, а счётчик дней — ровно раз в сутки на них же.
  static DateTime? nextChange({
    required bool active,
    required DateTime? paidUntil,
    required DateTime now,
    bool paidUntilUnreadable = false,
  }) {
    if (!active || paidUntilUnreadable || paidUntil == null) return null;
    for (var k = -kPaymentWarnDays; k <= kPaymentGraceDays; k++) {
      final t = paidUntil.add(Duration(days: k));
      if (t.isAfter(now)) return t;
    }
    return null;
  }

  /// Через сколько пересчитать доступ, чтобы режим сменился сам на границе
  /// оплаты, а не при следующем снимке документа или перезаходе. `null` —
  /// пересчитывать нечего.
  ///
  /// Раньше режим пересчитывался только при новом снимке документа клиники
  /// или в местную полночь устройства: льгота кончалась, правила уже
  /// отклоняли запись, а клиент до своей полуночи держал «льготный период» —
  /// и сотрудник читал «Недостаточно прав» вместо причины.
  ///
  /// Секунда запаса — чтобы пересчёт пришёлся уже ПОСЛЕ границы. Задержка
  /// ограничена [kAccessRecheckMax]: в вебе таймер — это прямой
  /// `setTimeout`, и задержку больше 2^31−1 мс (~24,8 сут) браузер выполняет
  /// СРАЗУ. Без ограничения оплата на два месяца вперёд дала бы бесконечный
  /// цикл «пересчитать → новый таймер → сработал мгновенно», и вкладка
  /// повисла бы.
  static Duration? recheckIn({
    required bool active,
    required DateTime? paidUntil,
    required DateTime now,
    bool paidUntilUnreadable = false,
  }) {
    final next = nextChange(
      active: active,
      paidUntil: paidUntil,
      now: now,
      paidUntilUnreadable: paidUntilUnreadable,
    );
    if (next == null) return null;
    final wait = next.difference(now) + const Duration(seconds: 1);
    return wait > kAccessRecheckMax ? kAccessRecheckMax : wait;
  }
}

/// Самая долгая задержка пересчёта доступа клиники — см.
/// [ClinicAccess.recheckIn]. Сутки: далеко от предела `setTimeout`, а
/// лишний пересчёт раз в день ничего не стоит.
const Duration kAccessRecheckMax = Duration(days: 1);
