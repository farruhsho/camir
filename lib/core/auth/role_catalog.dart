/// Каталог ролей персонала «Цадмир» → наборы permission-кодов.
///
/// Роль — ШАБЛОН и подпись, а не источник прав (фаза 5а, docs/ibn_sina/
/// PHASE5_TZ.md 5.1). Шаблон записывается в `staff/{uid}.permissions` при
/// заведении сотрудника и при смене роли; дальше права сотрудника — этот
/// сохранённый список, и его читают и правила (`permAs`), и клиент
/// (`AuthUser.permissions`, `profilePermissions`). Раньше клиент раскрывал
/// права из роли при каждом входе, и галочка «Права» сверх роли работала
/// в базе, но не давала кнопки. Супер-админ прав не перечисляет — ему
/// выдаётся `isSuperuser` (см. [isSuperRole]), что открывает всё.
///
/// Роли: узкие под рабочее место (регистратор, кассир, лаборант, врач,
/// медсестра, кладовщик), заведующий лабораторией, совмещённый Ресепшен,
/// управленческие (Администратор, Главный бухгалтер, Директор) и Супер-админ.
///
/// Исключение из «супер-админу открыто всё» — [kExplicitOnlyPermissions]
/// (утверждение норм): их проверяет только [hasExplicitPermission].
library;

import '../../features/auth/domain/auth_user.dart';

/// Роли-константы (они же значения поля `role` в Firestore staff/{uid}).
const String roleSuperadmin = 'Супер-админ';
const String roleReception = 'Ресепшен';

/// Директор — владелец клиники: видит всё и распоряжается финансами
/// ЦЕЛИКОМ — касса, скидки, возвраты, корректировки, выплаты, ККМ,
/// аналитика. Медданные не вводит.
///
/// РАНЬШЕ здесь было написано «только чтение», и тест это «подтверждал»,
/// проверяя лишь окончание имени права (`.read`/`.view`). На деле право
/// `dashboard.view` открывало директору в правилах ЗАПИСЬ: начисление
/// процента врачам, отметку «выплачено», выплатной расход кассы и чтение
/// ставок из staff. Обещание «директор не проводит денег» было ложным, а
/// право с именем «просмотр дашборда» молча значило «выплачивать зарплату».
///
/// Теперь операции названы своими правами (задание 02.12.2026,
/// docs/finance/PLAN.md §6): выплаты — `payroll.manage`, корректировки
/// остатка и сторно — `cash.adjust`, исключение «без смены» — `cash.override`,
/// фискальные смены — `kkm.manage`, аналитика и выгрузки — `finance.view` /
/// `finance.export`. `dashboard.view` остаётся правом экрана.
///
/// КАССА (решение владельца D-1, 03.12.2026): `payments.create`,
/// `payments.refund`, `payments.discount`. Директор — владелец, финансы ему
/// доступны полностью. Раньше кассы у него не было «ради разделения
/// обязанностей», и это оставляло его без рук именно тогда, когда он нужен:
/// касса закрыта, кассир ушёл — а принять оплату или оформить возврат
/// исключением (`cash.override` у него был) директор не мог; работала
/// только выплата процента. Принцип «кто корректирует остаток, тот сам денег
/// не принимает» остаётся в силе для главного бухгалтера
/// ([roleChiefAccountant]): у владельца недостачу «прятать» не от кого, а
/// его действия видны в журнале аудита.
///
/// Чего у директора НЕТ: `analyses.write`, `fibroscan.write`,
/// `catalog.manage` — референсные границы и результаты меняют не по
/// управленческому решению; `inventory.manage`, `services.manage` — прайс и
/// номенклатуру ведут те, кто за них отвечает (супер-админ, Ресепшен);
/// `visits.create`/`visits.update`, `patients.create`/`patients.update` —
/// стойку ведут регистратура и администратор.
///
/// Заведена вместо соблазна выдать `dashboard.view` Ресепшену: дашборд
/// показывает выручку дня, остаток в кассе и средний чек — это директорские
/// данные, а не данные стойки.
const String roleDirector = 'Директор';

/// Главный бухгалтер — управленческий учёт поверх операционных данных.
///
/// Видит деньги целиком (обзор «Финансы», отчёты, выгрузки, журнал), ведёт
/// корректировки и сторно (`cash.adjust`), выплаты процента
/// (`payroll.manage`) и фискальные смены ККМ (`kkm.manage`).
///
/// НЕ принимает оплату и не делает возвратов (`payments.create`,
/// `payments.refund`): кто исправляет остаток кассы, тот не должен сам
/// приносить в неё деньги — иначе исправление становится способом скрыть
/// собственную недостачу. По той же причине нет `cash.override`: обойти
/// замок смены и затем «сверить» результат одним и тем же лицом — это не
/// контроль.
///
/// НЕ получает `dashboard.view`: дашборд строит медицинские секции
/// (пациенты, анализы, фиброскан), на которые у бухгалтера прав нет, — экран
/// превратился бы в стену «не загрузилось» (отсутствие данных у нас не ноль,
/// и оно честно показывается). Кроме того, до перевода правил на
/// `payroll.manage` `dashboard.view` в правилах означал запись выплат —
/// выдавать это право ради экрана значило бы продлить ту путаницу.
/// Обзор бухгалтера — модуль «Финансы» (`finance.view`).
const String roleChiefAccountant = 'Главный бухгалтер';

/// Администратор — старший фронт-офиса: регистратура и касса целиком плюс
/// разрешённые операции управления сменой.
///
/// Умеет всё, что регистратор и кассир вместе (карты, приёмы, назначения при
/// записи, вложения, оплата, возвраты), а сверх того — скидки и списание долга
/// с причиной (`payments.discount`), исключение «оплата без открытой смены» с
/// обязательной причиной (`cash.override`, PLAN §2.8), фискальные смены ККМ и
/// отчёты кассы.
///
/// НЕ получает `cash.adjust` (корректировки остатка, сторно расходов): он сам
/// принимает деньги, а корректирует их бухгалтер или директор. Не получает
/// `payroll.manage`, `finance.*`, `dashboard.view` — это управленческая
/// картина владельца, не стойки. Не получает `services.manage`: тот, кто
/// пробивает чеки, не правит цены под них. Журнал аудита (`audit.read`) ему
/// не нужен — по журналу контролируют как раз его исключения.
const String roleAdministrator = 'Администратор';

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

/// Заведующий лабораторией — ответственный специалист лаборатории
/// (фаза 2 «Ибн Сина», docs/ibn_sina/PLAN.md §2.7 п. 9).
///
/// Делает то же, что лаборант, и сверх того ведёт справочник бланков
/// (`catalog.manage`) и УТВЕРЖДАЕТ нормы (`lab.refs.approve`): по требованию
/// владельца «референсные значения должны иметь подтверждённый источник и
/// утверждаться ответственным медицинским специалистом». Правка справочника
/// и утверждение разведены: черновик бланка правит любой держатель
/// `catalog.manage` (в том числе Ресепшен), но норма и флаг действуют только
/// из версии, которую утвердил держатель `lab.refs.approve`, — с источником и
/// своим именем в версии.
///
/// С фазы 3 — ещё и ПРОВЕРКА и УТВЕРЖДЕНИЕ РЕЗУЛЬТАТОВ (`analyses.verify`,
/// `analyses.approve`, PLAN §2.5): требование владельца «утверждение
/// результата ответственным сотрудником». Оба права — только явным кодом
/// ([kExplicitOnlyPermissions]): супер-админ клиники — администратор, не
/// врач — подписью «Утвердил» на бланке пациента флагом не становится.
/// Лаборант их не получает: кто вносит, тот не утверждает (при «четырёх
/// глазах» правила к тому же требуют `approved_by != performed_by`).
///
/// Роль новая: существующие роли «Цадмир» она не меняет.
const String roleLabHead = 'Заведующий лабораторией';

/// «Руководитель (просмотр)» (фаза 5д «Ибн Сина», PHASE5_TZ 3.5) — коды
/// «Директора», которые только ЧИТАЮТ и нужны отчётам и дашборду. Ни одного
/// кода записи.
///
/// `attachments.read` не входит: вложения не читает ни отчёт, ни дашборд,
/// ни финансы. `orders.read` входит: отчёт читает назначения.
///
/// Честно о границе: отчёты и дашборд читают карты, анализы, фиброскан и
/// приёмы, а правила базы не умеют давать «только итоги». Руководитель видит
/// эти записи ЦЕЛИКОМ; каждое открытие карты пишется в журнал доступа (5в).
/// `dashboard.view` открывает и чтение профилей сотрудников со ставками
/// процента.
///
/// Роль новая: никому не назначается сама, существующие роли не меняет.
const String roleExecutiveViewer = 'Руководитель (просмотр)';

/// «Управляющий клиникой» (фаза 5д, PHASE5_TZ 3.5, 4.5) — все назначаемые
/// коды, КРОМЕ явных кодов утверждения (`lab.refs.approve`,
/// `analyses.verify`, `analyses.approve`) и исключений кассы
/// (`cash.adjust`, `cash.override` — решение D-1 оставило их Директору),
/// плюс управление персоналом (`staff.manage`) и настройками клиники
/// (`settings.manage`).
///
/// Что держат правила базы (ветка `staff.manage`): управляющий раздаёт
/// только то, что есть у него самого; коды [kManagerForbiddenPermissions] не
/// выдаёт и не снимает; супер-админов и владельца платформы не трогает; себя
/// не правит; включает обратно только того, кого временно заблокировал не
/// супер-админ. «Четыре глаза» в настройках клиники остаются у супер-админа.
///
/// Имя нарочно не похоже на «Администратор» ([roleAdministrator] — касса и
/// приём): перепутав их при назначении, сотруднику стойки отдали бы
/// управление персоналом. Старое имя не переименовываем: оно хранится в
/// `staff.role`.
///
/// Широта роли — не прихоть: управляющий выдаёт только то, что есть у него
/// самого, и узкий набор сделал бы его бесполезным.
const String roleClinicManager = 'Управляющий клиникой';

/// Коды, которые держатель `staff.manage` (не супер-админ и не владелец
/// платформы) не выдаёт и не снимает ни сотруднику, ни роли клиники —
/// функция правил `managerForbidden()` (PHASE5_TZ 4.5). Совпадение со
/// списком в firestore.rules держит сторож
/// test/permission_rules_coverage_test.dart: расхождение дало бы галочку, которой
/// правила откажут, или наоборот — запрет, которого в базе нет.
const List<String> kManagerForbiddenPermissions = <String>[
  'staff.manage',
  'settings.manage',
  'clinics.manage',
  'cash.adjust',
  'cash.override',
  'lab.refs.approve',
  'analyses.verify',
  'analyses.approve',
];

/// Опасные пары прав (PHASE5_TZ 5.8) — из обоснований каталога выше:
/// * `cash.adjust` × `payments.create` — кто корректирует остаток, тот сам
///   денег не принимает (главный бухгалтер);
/// * `cash.adjust` × `cash.override` — обойти замок смены и «сверить» итог
///   одним лицом — не контроль;
/// * `services.manage` × `payments.create` — кто пробивает чеки, не правит
///   цены под них (администратор);
/// * `analyses.write` × `catalog.manage` — референсные границы задают не те,
///   кто вносит по ним результаты (лаборант);
/// * `analyses.write` × `analyses.approve` — кто вносит, тот не утверждает;
/// * `catalog.manage` × `lab.refs.approve` — правка справочника и
///   утверждение нормы разведены.
///
/// Пара внутри ОДНОЙ назначенной роли каталога заложена намеренно
/// (Директор, Ресепшен, Заведующий) — о ней не предупреждаем
/// (`roleConflicts`, lib/features/staff/domain/clinic_roles.dart).
const List<(String, String)> kRoleConflictPairs = <(String, String)>[
  ('cash.adjust', 'payments.create'),
  ('cash.adjust', 'cash.override'),
  ('services.manage', 'payments.create'),
  ('analyses.write', 'catalog.manage'),
  ('analyses.write', 'analyses.approve'),
  ('catalog.manage', 'lab.refs.approve'),
];

/// Права, которые супер-админ НЕ получает флагом `isSuperuser` — ни в
/// правилах Firestore, ни в клиенте. Проверять их — только
/// [hasExplicitPermission], НЕ `AuthUser.can` (тот выдаёт супер-админу всё).
///
/// ЗАЧЕМ. `permAs` в правилах и `AuthUser.can` в клиенте дают супер-админу
/// любое право. Для утверждения норм это значило бы, что администратор
/// клиники — не врач и не лаборант — подписывает своим именем медицинские
/// нормы, по которым ставится флаг «выше/ниже нормы» на бланке пациента
/// (PLAN §2.5, §2.7). Выдать право себе супер-админ не может: с фазы 5а
/// свои ключи прав не пишет никто, даже владелец платформы (правила, ТЗ
/// 4.0 п. 8) — галочку ставит другой супер-админ или владелец, и это смена
/// прав с записью в журнал.
///
/// С фазы 3 — то же для результатов: проверка (`analyses.verify`) и
/// утверждение (`analyses.approve`). Имя утвердившего печатается на бланке
/// пациента в строке «Утвердил»; через `can` его поставил бы любой
/// супер-админ, в правилах — `hasExplicitPerm`.
///
/// Сторож — test/lab_refs_permission_guard_test.dart: падает, если код из
/// этого списка проверяют через `.can(…)` или пункт меню с ним открывается
/// по `can`.
const Set<String> kExplicitOnlyPermissions = <String>{
  'lab.refs.approve',
  kAnalysesVerifyPermission,
  kAnalysesApprovePermission,
};

/// Проверка результата анализа (`done → verified`, фаза 3, контракт P3).
/// Только явным кодом ([kExplicitOnlyPermissions]).
const String kAnalysesVerifyPermission = 'analyses.verify';

/// Утверждение результата анализа (`verified → approved`; вместе с
/// [kAnalysesVerifyPermission] — «Проверить и утвердить» из `done`).
/// Только явным кодом ([kExplicitOnlyPermissions]).
const String kAnalysesApprovePermission = 'analyses.approve';

/// Есть ли у [user] право [code], выданное ЯВНО — в списке прав сотрудника.
///
/// Флаг супер-админа здесь НЕ учитывается намеренно (см.
/// [kExplicitOnlyPermissions]). С фазы 5а список прав клиента — сохранённый
/// `staff.permissions`, тот же, что у правил (`hasExplicitPerm`): галочка
/// «Права» у отдельного сотрудника открывает экран сразу, а не только у
/// роли [roleLabHead], как в фазах 2–4. Прежде супер-админ ещё и терял
/// выданное ему явное право при каждом входе — вход «приводил права к
/// роли»; теперь вход в профиль ничего не пишет.
bool hasExplicitPermission(AuthUser? user, String code) =>
    user != null && user.permissions.contains(code);

/// Порядок ролей для выпадающего списка и кнопок быстрого входа.
const List<String> kCadmirRoles = <String>[
  roleRegistrar,
  roleCashier,
  roleLabTech,
  roleLabHead,
  roleDoctor,
  roleNurse,
  roleStorekeeper,
  roleReception,
  roleAdministrator,
  roleChiefAccountant,
  roleDirector,
  // Фаза 5д: новые роли — в конце, перед супер-админом; существующие роли
  // и их порядок не меняются.
  roleExecutiveViewer,
  roleClinicManager,
  roleSuperadmin,
];

/// Права финансовых операций и аналитики (docs/finance/PLAN.md §6).
///
/// Отдельной константой — чтобы тесты и миграция прода видели один список
/// новых кодов. Скрипт миграции ДОБАВЛЯЕТ сотрудникам ровно пересечение этого
/// списка с правами их роли: остальные расхождения с каталогом — ручная
/// настройка «Права» владельцем, и миграция их не трогает.
const List<String> kFinancePermissions = <String>[
  'finance.view',
  'finance.export',
  'cash.adjust',
  'cash.override',
  'payroll.manage',
  'kkm.manage',
];

/// Карта роль → permission-коды. У супер-админа список пуст: полный доступ
/// даётся флагом `isSuperuser`. Ресепшен — совмещённый фронт-офис с доступом
/// ко всем модулям (регистратура, пациенты, склад, анализы, фиброскан).
/// Директор — чтение всего + финансы целиком, включая кассу (см.
/// [roleDirector], решение D-1).
///
/// Права `staff.manage` и `settings.manage` (фаза 5д) — ТОЛЬКО в роли
/// [roleClinicManager]: управление персоналом и настройками клиники не
/// выдаётся «попутно» ни с одной рабочей ролью (сторож —
/// test/role_catalog_test.dart).
///
/// Списки — литералами: их разбирают test/rules/rules.test.js,
/// test/rules/measure_budget.mjs, tool/staff_rights_dry_run.js и
/// tool/migrate_finance_prod.js.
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
    // Совмещённая стойка в маленькой смене и есть кассир: открывает и
    // закрывает фискальную смену аппарата, вводит Z-отчёт, привязывает номера
    // чеков. Без этого права закрыть ККМ было бы некому.
    'kkm.manage',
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
    // Управленческие финансовые операции владельца (PLAN §6). Каждая — своим
    // правом, а не «по совместительству» через dashboard.view.
    'finance.view',
    'finance.export',
    'cash.adjust',
    'cash.override',
    // Выплата процента специалистам. Раньше директор выплачивал её под
    // `dashboard.view`; правила и экран «Выработка» переводятся на это право.
    'payroll.manage',
    'kkm.manage',
    // Касса — владелец ведёт её сам (решение D-1): оплата, возврат, скидка.
    // Вместе с `cash.override` это и есть «принять деньги при закрытой
    // кассе исключением с причиной».
    'payments.create',
    'payments.refund',
    'payments.discount',
  ],
  roleChiefAccountant: <String>[
    'finance.view',
    'finance.export',
    'reports.view',
    'audit.read',
    'payments.read',
    // Прайс — названия и цены услуг для отчётов «по услугам».
    'services.read',
    // Приёмы — без них не посчитать дебиторскую задолженность («ждёт
    // оплаты») и «оплачено / не оплачено услуг» (PLAN §3), а отчёт за период
    // показывал бы раздел приёмов как «не загрузилось». В приёме нет
    // диагнозов — услуга, цена, статус оплаты.
    'visits.read',
    // Склад только на чтение — себестоимость израсходованного и маржа по
    // услугам в отчётах, остатки материалов в деньгах. Списывать и заводить
    // товар бухгалтер не должен.
    'inventory.read',
    'cash.adjust',
    'payroll.manage',
    'kkm.manage',
  ],
  roleAdministrator: <String>[
    'patients.read',
    'patients.create',
    'patients.update',
    'visits.create',
    'visits.read',
    'visits.update',
    'services.read',
    'orders.read',
    'orders.write',
    'attachments.read',
    'attachments.write',
    'payments.read',
    'payments.create',
    'payments.refund',
    // Скидка и списание долга — только с основанием (правила требуют
    // причину); у кассира этого права нет намеренно, поэтому на стойке его
    // держит старший.
    'payments.discount',
    // Оплата или возврат при закрытой кассе — с причиной от 10 символов,
    // помечается в отчётах и журнале (PLAN §2.8). Остальным правила
    // отказывают.
    'cash.override',
    'kkm.manage',
    // Отчёты кассы за период.
    'reports.view',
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
    // Фискальная смена аппарата — рядом с кассой: открыть/закрыть ККМ,
    // ввести Z-отчёт, привязать номер чека к платежу. Закрытие внутренней
    // смены от ККМ больше не зависит, поэтому пропущенные чеки закрываются
    // здесь, а не объяснением при закрытии смены.
    'kkm.manage',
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
  // Заведующий лабораторией (фаза 2 «Ибн Сина»): работа лаборанта плюс
  // справочник бланков и утверждение норм (контракт L4 фазы 2), с фазы 3 —
  // проверка и утверждение результатов (контракт P3). Пара `analyses.write`
  // × `catalog.manage` здесь осознанная: заведующий ведёт бланки своей
  // лаборатории, а норма всё равно действует только после версии с
  // источником и его именем (`lab.refs.approve`). Пара `analyses.write` ×
  // `analyses.approve` — тоже: заведующий и вносит, и утверждает, но при
  // «четырёх глазах» (у лаборатории по умолчанию включены) СВОЙ результат
  // не утвердит — это проверяют правила (`approved_by != performed_by`).
  roleLabHead: <String>[
    'analyses.read',
    'analyses.write',
    'patients.read',
    'visits.read',
    'catalog.manage',
    'lab.refs.approve',
    // Литералами, не константами: список разбирают по строкам в кавычках
    // test/rules/rules.test.js (фикстуры ролей) и tool/migrate_finance_prod.js
    // — константу они не увидели бы, и тесты правил проверяли бы заведующего
    // без права утверждения.
    'analyses.verify',
    'analyses.approve',
    'inventory.read',
    'inventory.write_off',
    // Назначения (фаза 3, PLAN 2.7 п. 9 «анализы, назначения»): без них
    // заведующий не видел вкладку «Взятие материала», не брал материал
    // (счётчик исследований — orders.write) и не мог «Внести заново» по
    // назначению после гашения утверждённого результата — то есть
    // исправлять ошибки лаборатории мог только лаборант.
    'orders.read',
    'orders.write',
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
  // Руководитель (просмотр), фаза 5д: коды Директора, которые только читают
  // (PHASE5_TZ 3.5). Без attachments.read и без единого кода записи.
  roleExecutiveViewer: <String>[
    'dashboard.view',
    'reports.view',
    'finance.view',
    'finance.export',
    'audit.read',
    'followup.view',
    'patients.read',
    'visits.read',
    'analyses.read',
    'fibroscan.read',
    'inventory.read',
    'payments.read',
    'services.read',
    'orders.read',
    'encounters.read',
  ],
  // Управляющий клиникой, фаза 5д: мастер-список без явных кодов
  // утверждения и без cash.adjust/cash.override, плюс staff.manage и
  // settings.manage (PHASE5_TZ 3.5).
  roleClinicManager: <String>[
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
    'finance.view',
    'finance.export',
    'payroll.manage',
    'kkm.manage',
    'staff.manage',
    'settings.manage',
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
  // Утверждение норм, проверка и утверждение результатов — только явным
  // правом (kExplicitOnlyPermissions): супер-админ их флагом не получает.
  'lab.refs.approve',
  'analyses.verify',
  'analyses.approve',
  'attachments.read',
  'attachments.write',
  // Финансы и аналитика (kFinancePermissions).
  'finance.view',
  'finance.export',
  'cash.adjust',
  'cash.override',
  'payroll.manage',
  'kkm.manage',
  // Управление персоналом и настройками клиники (фаза 5д) — только роль
  // «Управляющий клиникой». Правила проверяют оба постоянным кодом
  // (`hasFixedPerm`): временными они не бывают (5е).
  'staff.manage',
  'settings.manage',
];

/// Permission-коды для роли. Неизвестная роль → пустой список (нет прав).
List<String> permissionsForRole(String role) =>
    kRolePermissions[role] ?? const <String>[];

/// Является ли роль супер-админской (полный доступ через `isSuperuser`).
bool isSuperRole(String role) => role == roleSuperadmin;
