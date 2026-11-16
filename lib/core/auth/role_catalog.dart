/// Каталог ролей персонала «Цадмир» → наборы permission-кодов.
///
/// Единственный источник правды для прав доступа. При входе/регистрации в роль
/// сотрудника (поле `role` в staff/{uid}) раскрывается через [permissionsForRole]
/// в список кодов, которые попадают в `AuthUser.permissions` и проверяются через
/// `AuthUser.can(...)`. Супер-админ прав не перечисляет — ему выдаётся
/// `isSuperuser` (см. [isSuperRole]), что открывает всё.
///
/// Роли: Ресепшен (совмещённый фронт-офис), Директор (только смотрит: дашборд,
/// отчёты, журнал — без ввода медданных и без кассовых операций) и Супер-админ.
library;

/// Роли-константы (они же значения поля `role` в Firestore staff/{uid}).
const String roleSuperadmin = 'Супер-админ';
const String roleReception = 'Ресепшен';

/// Директор/владелец клиники — управленческий доступ БЕЗ права ввода.
///
/// Заведена вместо соблазна выдать `dashboard.view` Ресепшену: дашборд
/// показывает выручку дня, остаток в кассе и средний чек — это директорские
/// данные, а не данные стойки. Роль read-only по всем модулям + журнал аудита;
/// она НЕ получает `payments.create`/`payments.refund`, `analyses.write`,
/// `fibroscan.write`, `catalog.manage` и `inventory.manage` — то есть не может
/// ни провести деньги, ни изменить медицинские записи, ни переписать
/// референсные границы, от которых зависит трактовка прошлых заключений.
const String roleDirector = 'Директор';

/// Роли под реальный штат центра.
///
/// «Ресепшен» остаётся как совмещённая роль для маленькой смены, но держать её
/// единственной рабочей ролью нельзя: она разом получает 20 прав, включая
/// возвраты, правку справочников и чтение журнала аудита. При такой раздаче
/// разделения обязанностей нет, а журнал аудита обесценен — по нему не понять,
/// кто именно и в какой роли действовал.
///
/// Новые роли собраны ТОЛЬКО из существующих permission-кодов: заводить коды
/// под ещё не написанные модули (осмотры, процедуры, заказы исследований) —
/// значит держать в конфиге мёртвые права. Они добавятся вместе с модулями.
const String roleRegistrar = 'Регистратор';
const String roleCashier = 'Кассир';
const String roleLabTech = 'Лаборант';
const String roleDoctor = 'Врач';
const String roleNurse = 'Медсестра';
const String roleStorekeeper = 'Кладовщик';

/// Порядок ролей для выпадающего списка и кнопок быстрого входа.
const List<String> kCadmirRoles = <String>[
  roleRegistrar,
  roleCashier,
  roleLabTech,
  roleDoctor,
  roleNurse,
  roleStorekeeper,
  roleReception,
  roleDirector,
  roleSuperadmin,
];

/// Карта роль → permission-коды. У супер-админа список пуст: полный доступ
/// даётся флагом `isSuperuser`. Ресепшен — совмещённый фронт-офис с доступом
/// ко всем модулям (регистратура, пациенты, склад, анализы, фиброскан).
/// Директор — только чтение + дашборд + журнал.
///
/// ВАЖНО: право `staff.manage` НЕ должно входить ни в одну роль — экран
/// «Сотрудники» намеренно доступен только супер-админу (через `isSuperuser`).
const Map<String, List<String>> kRolePermissions = <String, List<String>>{
  roleSuperadmin: <String>[],
  roleReception: <String>[
    'patients.read',
    'patients.create',
    'patients.update',
    'visits.create',
    'visits.read',
    'visits.update',
    'inventory.read',
    'inventory.manage',
    'inventory.write_off',
    'analyses.read',
    'analyses.write',
    'fibroscan.read',
    'fibroscan.write',
    'payments.read',
    'payments.create',
    'payments.refund',
    'payments.discount',
    'services.read',
    'services.manage',
    'audit.read',
    'followup.view',
    'orders.read',
    'orders.write',
    'encounters.read',
    'reports.view',
    'attachments.read',
    'attachments.write',
    // Правка справочников (типы анализов, референсы фиброскана). Супер-админ
    // получает это право неявно через `isSuperuser` (см. AuthUser.can),
    // поэтому его в список супер-админа добавлять не нужно.
    'catalog.manage',
  ],
  roleDirector: <String>[
    'dashboard.view',
    'patients.read',
    'visits.read',
    'analyses.read',
    'fibroscan.read',
    'inventory.read',
    'payments.read',
    'services.read',
    'audit.read',
    'followup.view',
    'orders.read',
    'encounters.read',
    'reports.view',
    'attachments.read',
  ],
  // Стойка: заводит карты и приёмы, видит прайс, чтобы выбрать услугу.
  // БЕЗ кассы: приём оплаты — отдельная роль (разделение обязанностей).
  roleRegistrar: <String>[
    'patients.read',
    'patients.create',
    'patients.update',
    'visits.create',
    'visits.read',
    'visits.update',
    'services.read',
    // Регистратура оформляет назначение при записи пациента.
    'orders.read',
    'orders.write',
    // Скан направления или выписки из другой клиники прикрепляет стойка.
    'attachments.read',
    'attachments.write',
  ],
  // Касса: проводит оплаты и возвраты, видит карты и приёмы, чтобы найти
  // плательщика. БЕЗ ввода медданных, БЕЗ правки прайса и справочников —
  // иначе кассир мог бы задним числом менять цены под собственные чеки.
  roleCashier: <String>[
    'payments.read',
    'payments.create',
    'payments.refund',
    'services.read',
    'patients.read',
    'visits.read',
    // Оплата приёма — ОДНА операция: провести платёж и перевести приём в
    // «оплачен». Без visits.update кассир проводил платёж, а приём навсегда
    // оставался «ожидает оплаты» — и пациента не звали дальше.
    'visits.update',
    // Кассир видит назначения, чтобы понимать, за что берёт деньги.
    'orders.read',
  ],
  // Лаборатория: вносит и правит результаты анализов. БЕЗ catalog.manage —
  // референсные границы задают не те, кто вводит по ним результаты.
  roleLabTech: <String>[
    'analyses.read',
    'analyses.write',
    'patients.read',
    'visits.read',
    // Склад: ЧИТАТЬ и СПИСЫВАТЬ. Лаборатория расходует реагенты и пробирки —
    // автосписание по нормам услуги срабатывает при закрытии анализа, и без
    // этих прав оно падало на правилах КАЖДЫЙ РАЗ: остаток на складе
    // расходился с реальностью всю смену, а лаборант об этом не узнавал.
    // Права на правку номенклатуры (`inventory.manage`) при этом нет —
    // списывать и заводить товар остаётся разными полномочиями.
    'inventory.read',
    'inventory.write_off',
    // Рабочий список лаборатории: взять в работу и закрыть результатом.
    'orders.read',
    'orders.write',
    // Скан бланка из внешней лаборатории прикрепляется к карте.
    'attachments.read',
    'attachments.write',
  ],
  // Врач: ведёт пациента, делает эластометрию, читает лабораторию.
  // Правку референсных справочников намеренно НЕ даём: изменение порогов
  // переписывает трактовку всех ранее выданных заключений.
  roleDoctor: <String>[
    'patients.read',
    'patients.update',
    'analyses.read',
    'fibroscan.read',
    'fibroscan.write',
    'visits.read',
    // Recall-лист: врач решает, кого возвращать на контроль.
    'followup.view',
    // Назначение исследований — основная работа врача в системе.
    'orders.read',
    'orders.write',
    // Врачебный приём: осмотр, диагноз, план. Подписанный приём неизменяем.
    'encounters.read',
    'encounters.write',
    // Выписки, снимки и результаты сторонних исследований.
    'attachments.read',
    'attachments.write',
  ],
  // Процедурный кабинет: списывает расходники по выполненным процедурам.
  // Приход и номенклатуру ведёт кладовщик (inventory.manage сюда не входит).
  roleNurse: <String>[
    'patients.read',
    'visits.read',
    'inventory.read',
    'inventory.write_off',
    // Смотреть назначения врача в файлах можно, добавлять свои — нет.
    'attachments.read',
  ],
  roleStorekeeper: <String>[
    'inventory.read',
    'inventory.manage',
    'inventory.write_off',
  ],
};

/// Мастер-список назначаемых прав для редактора «Права» — объединение всех
/// ролей в стабильном порядке (модуль за модулем). Держим его явным списком, а
/// не производной от одной роли: иначе право, которое есть только у Директора
/// (`dashboard.view`), нельзя было бы ни увидеть, ни выдать точечно.
///
/// Инвариант, проверяемый тестом: набор совпадает с объединением
/// [kRolePermissions] по всем ролям, и каждый код имеет русскую подпись в
/// `kPermissionLabels` (lib/features/staff/presentation/staff_tile.dart).
const List<String> kAssignablePermissions = <String>[
  'dashboard.view',
  'followup.view',
  'orders.read',
  'orders.write',
  'encounters.read',
  'encounters.write',
  'reports.view',
  'patients.read',
  'patients.create',
  'patients.update',
  'visits.create',
  'visits.read',
  'visits.update',
  'inventory.read',
  'inventory.manage',
  'inventory.write_off',
  'analyses.read',
  'analyses.write',
  'fibroscan.read',
  'fibroscan.write',
  'payments.read',
  'payments.create',
  'payments.refund',
  'payments.discount',
  'services.read',
  'services.manage',
  'audit.read',
  'catalog.manage',
  'attachments.read',
  'attachments.write',
];

/// Permission-коды для роли. Неизвестная роль → пустой список (нет прав).
List<String> permissionsForRole(String role) =>
    kRolePermissions[role] ?? const <String>[];

/// Является ли роль супер-админской (полный доступ через `isSuperuser`).
bool isSuperRole(String role) => role == roleSuperadmin;
