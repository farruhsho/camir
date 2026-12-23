import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/auth/application/auth_controller.dart';
import '../../features/auth/domain/auth_user.dart';
import '../../features/clinic_settings/data/clinic_settings_repository.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../../features/clinics/domain/clinic.dart';
import '../../features/desktop/desktop_install.dart';
import '../../features/patients/application/search_index_healer.dart';
import '../../features/staff/presentation/temp_rights_ui.dart'
    show TempRightsBar;
import '../auth/clinic_scope.dart';
import '../auth/clinic_session.dart';
import '../auth/clinic_types.dart';
import '../auth/module_access.dart';
import '../auth/platform_med_access.dart';
import '../auth/role_catalog.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'cadmir_logo.dart';
import 'confirm_dialog.dart';
import 'koz_icons.dart';
import 'koz_widgets.dart';
import 'logout_progress.dart';
import 'session_expiry_bar.dart';

/// Maps a shell route to the prototype line-icon key (KozIcons). Unmapped
/// routes fall back to the destination's Material icon.
const Map<String, String> _navIconKey = {
  '/reception': 'reception',
  '/patients': 'patients',
  '/analyses': 'lab',
  '/inventory': 'inventory',
};

class AppDestination {
  const AppDestination(
    this.icon,
    this.selectedIcon,
    this.label,
    this.route, {
    this.permissions = const <String>[],
    this.explicitOnly = false,
  });
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final String route;

  /// Any-of permission codes that reveal this destination (empty = public).
  final List<String> permissions;

  /// Права [permissions] проверяются ЯВНО ([hasExplicitPermission]), без
  /// «супер-админу можно всё» из `AuthUser.can`.
  ///
  /// Для прав из [kExplicitOnlyPermissions] (утверждение норм): по `can`
  /// супер-админ видел бы пункт «Утверждение норм», а правила отказали бы ему
  /// в каждой версии — кнопка в никуда. Пункт с таким правом обязан стоять с
  /// этим флагом (test/lab_refs_permission_guard_test.dart).
  final bool explicitOnly;

  /// Visible when the user holds ANY of [permissions] (or it's public).
  bool allowedFor(AuthUser? user) =>
      permissions.isEmpty ||
      permissions.any(
        (p) => explicitOnly
            ? hasExplicitPermission(user, p)
            : (user?.can(p) ?? false),
      );
}

/// Single source of truth for shell navigation AND the router's role-aware
/// landing/guard: the first destination the user is allowed to see is their
/// home screen after login. Order = landing priority per role.
const kAppDestinations = <AppDestination>[
  // Дашборд — аналитика для директора (KPI + выручка). Первым, чтобы
  // супер-админ/директор попадал сюда после входа. Право dashboard.view —
  // у Ресепшена его нет, поэтому он приземляется на Регистратуру.
  AppDestination(
    Icons.dashboard_outlined,
    Icons.dashboard,
    'Дашборд',
    '/dashboard',
    permissions: ['dashboard.view'],
  ),
  AppDestination(
    Icons.point_of_sale_outlined,
    Icons.point_of_sale,
    'Регистратура',
    '/reception',
    // Гейтинг по ЧТЕНИЮ очереди, а не по праву её пополнять. Раньше стояло
    // visits.create, и кассир — у которого его нет — не мог открыть экран
    // вовсе. Оплатить приём можно только отсюда, поэтому при разделённых
    // ролях «регистратор + кассир» приём не оплачивался НИКЕМ и навсегда
    // застревал в «ожидает оплаты». Что можно делать внутри, решают права
    // по каждому действию отдельно.
    permissions: ['visits.read'],
  ),
  // Касса — оплаты/возвраты (KGS «сом»), дневной кассовый отчёт.
  AppDestination(
    Icons.payments_outlined,
    Icons.payments,
    'Касса',
    '/payments',
    permissions: ['payments.read'],
  ),
  AppDestination(
    Icons.people_outline,
    Icons.people,
    'Пациенты',
    '/patients',
    permissions: ['patients.read'],
  ),
  // Журнал посещений за период — оплатить или отменить вчерашний визит.
  // Право чтения посещений (как у Регистратуры): кассир при разделённых
  // ролях должен видеть, что не оплачено. После Регистратуры с тем же
  // правом и модулем, поэтому ничьим домом журнал не станет.
  AppDestination(
    Icons.event_note_outlined,
    Icons.event_note,
    'Журнал посещений',
    '/visit-journal',
    permissions: ['visits.read'],
  ),
  // Задолженности — незакрытые счета: услуга оказана, деньги не получены.
  AppDestination(
    Icons.account_balance_wallet_outlined,
    Icons.account_balance_wallet,
    'Долги',
    '/debts',
    permissions: ['payments.read'],
  ),
  // Извещения 058/у — срок подачи 12 часов, поэтому пункт на виду.
  AppDestination(
    Icons.report_outlined,
    Icons.report,
    'Извещения',
    '/notices',
    permissions: ['encounters.read'],
  ),
  // Оборудование — поверка и техобслуживание приборов.
  AppDestination(
    Icons.biotech_outlined,
    Icons.biotech,
    'Оборудование',
    '/devices',
    permissions: ['inventory.read'],
  ),
  // Кабинеты и табло очереди для зала ожидания.
  AppDestination(
    Icons.meeting_room_outlined,
    Icons.meeting_room,
    'Кабинеты',
    '/cabinets',
    permissions: ['visits.read'],
  ),
  // Выработка и процент — начисление специалистам от того, что они принесли.
  //
  // Право payroll.manage, а не dashboard.view: раньше пункт открывался по
  // праву дашборда, и директор через «просмотр» фактически проводил выплаты,
  // а главный бухгалтер, который их и ведёт, раздела не видел вовсе (у него
  // нет дашборда). Правила выплат переведены на payroll.manage тогда же.
  AppDestination(
    Icons.badge_outlined,
    Icons.badge,
    'Выработка',
    '/payroll',
    permissions: ['payroll.manage'],
  ),
  // Финансы и аналитика — показатели, графики, смены и бухгалтерские
  // отчёты за общий период (вкладка ККМ — при модуле «ККМ»). Группа
  // «Управление»: рядом с «Отчётами».
  AppDestination(
    Icons.account_balance_outlined,
    Icons.account_balance,
    'Финансы',
    '/finance',
    permissions: ['finance.view'],
  ),
  // Отчёты — сводка за произвольный период (директорский экран).
  AppDestination(
    Icons.insights_outlined,
    Icons.insights,
    'Отчёты',
    '/reports',
    permissions: ['reports.view'],
  ),
  // ККМ — фискальные смены и Z-отчёты. Отдельным пунктом для кассира: у
  // него kkm.manage без finance.view, и до «Финансов» он не доберётся.
  // После «Отчётов», чтобы не стать домом кассиру и ресепшену (их дом —
  // Регистратура, первый пункт по порядку). Модуль — «ККМ» (kRouteModule):
  // клиника без кассового аппарата пункта не видит вовсе.
  AppDestination(
    Icons.receipt_long_outlined,
    Icons.receipt_long,
    'ККМ',
    '/kkm',
    permissions: ['kkm.manage'],
  ),
  // Лаборатория (модуль «Лабораторный процесс», фаза 3 «Ибн Сина»): взятие
  // материала с номером исследования, результаты, утверждение и выданные
  // бланки одним экраном. Модуль закрыт, пока документ клиники не загружен
  // (kModulesClosedWhileUnknown), — у «Цадмир» пункт не мелькает. Права —
  // любое из тех, по которым видна хоть одна вкладка. Домом пункт не
  // становится: выше по меню у этих ролей Регистратура, а у лаборанта и
  // заведующего дом — «Анализы» (kRoleHome).
  AppDestination(
    Icons.vaccines_outlined,
    Icons.vaccines,
    'Лаборатория',
    '/lab',
    permissions: ['orders.read', 'analyses.read', 'analyses.write'],
  ),
  // Назначения — рабочий список исследований (назначено → оплачено → в работе).
  AppDestination(
    Icons.assignment_outlined,
    Icons.assignment,
    'Назначения',
    '/orders',
    permissions: ['orders.read'],
  ),
  // Наблюдение — кого звать на контроль (recall-лист по протоколу).
  AppDestination(
    Icons.event_repeat_outlined,
    Icons.event_repeat,
    'Наблюдение',
    '/followup',
    permissions: ['followup.view'],
  ),
  // Фиброскан — эластография печени (гематологический центр «Цадмир»).
  AppDestination(
    Icons.monitor_heart_outlined,
    Icons.monitor_heart,
    'Фиброскан',
    '/fibroscan',
    // read ИЛИ write: Директор смотрит журнал, но не вводит результаты.
    permissions: ['fibroscan.read', 'fibroscan.write'],
  ),
  // Анализы — лабораторные исследования крови.
  AppDestination(
    Icons.bloodtype_outlined,
    Icons.bloodtype,
    'Анализы',
    '/analyses',
    // read ИЛИ write: Директор смотрит журнал, но не вводит результаты.
    permissions: ['analyses.read', 'analyses.write'],
  ),
  AppDestination(
    Icons.inventory_2_outlined,
    Icons.inventory_2,
    'Склад',
    '/inventory',
    permissions: ['inventory.read'],
  ),
  // Журнал аудита — история изменений (кто/что/когда). Право audit.read.
  AppDestination(
    Icons.history,
    Icons.history,
    'Журнал',
    '/audit',
    permissions: ['audit.read'],
  ),
  // Журнал доступа к медданным (фаза 3; с 5в — в каждой клинике):
  // кто открывал карту, печатал бланк, выгружал. Право то же, что у журнала
  // изменений (audit.read; супер-админу — через can). Сразу после
  // «Журнала»: домом не становится ни у кого — у держателей audit.read
  // раньше по меню есть Регистратура или Дашборд.
  AppDestination(
    Icons.policy_outlined,
    Icons.policy,
    'Журнал доступа',
    '/access-log',
    permissions: ['audit.read'],
  ),
  // Справочник анализов — каталог типов лабораторных исследований.
  AppDestination(
    Icons.science_outlined,
    Icons.science,
    'Справочник анализов',
    '/analysis-types',
    permissions: ['catalog.manage'],
  ),
  // Утверждение норм (модуль «Лабораторный процесс»): версии норм видов
  // анализов с источником и именем утвердившего. Только ЯВНОЕ право
  // lab.refs.approve — супер-админ без него пункта не видит (explicitOnly).
  // Модуль закрыт, пока документ клиники не загружен
  // (kModulesClosedWhileUnknown), — у «Цадмир» пункт не мелькает. После
  // «Справочника анализов»: домом этот экран не становится ни у кого.
  AppDestination(
    Icons.verified_outlined,
    Icons.verified,
    'Утверждение норм',
    '/lab-refs',
    permissions: ['lab.refs.approve'],
    explicitOnly: true,
  ),
  // Справочник фиброскана — референсные пороги стадий/степеней.
  AppDestination(
    Icons.tune,
    Icons.tune,
    'Справочник фиброскана',
    '/fibroscan-refs',
    // Смотреть пороги может тот, кто работает с фибросканом: врач подписывает
    // заключение «F3» и должен видеть шкалу, по которой оно получилось. Экран
    // давно открывался на чтение, но пункт меню требовал право ПРАВКИ — и врач
    // до экрана просто не добирался. Кнопки правки на экране видит только
    // держатель catalog.manage.
    permissions: ['catalog.manage', 'fibroscan.read'],
  ),
  // Справочник МКБ-10 — профильные коды диагнозов клиники.
  AppDestination(
    Icons.medical_information_outlined,
    Icons.medical_information,
    'Справочник МКБ-10',
    '/icd',
    permissions: ['catalog.manage'],
  ),
  // Направления и услуги — направления пациента при регистрации и прайс с
  // фиксированными ценами внутри них. Право services.manage (Ресепшен,
  // супер-админ): цену и то, к чему она привязана, ведёт одна роль. Пункт
  // в меню, а не кнопка в «Кассе»: направления клиника ведёт и без кассы.
  AppDestination(
    Icons.sell_outlined,
    Icons.sell,
    'Направления и услуги',
    '/directions',
    permissions: ['services.manage'],
  ),
  // Сотрудники — супер-админ и с фазы 5д держатель staff.manage («Управляющий
  // клиникой»: эту роль назначает только супер-админ). Для супера
  // AuthUser.can(...) истинно всегда.
  AppDestination(
    Icons.badge_outlined,
    Icons.badge,
    'Сотрудники',
    '/staff',
    permissions: ['staff.manage'],
  ),
  // Настройки клиники — реквизиты, логотип и параметры бланков ЭТОЙ
  // клиники. Пункт видит супер-админ клиники, держатель settings.manage
  // (фаза 5д) и владелец платформы (clinics.manage — для клиники, в которой
  // он сейчас). Ровно те, кому правила `clinic_settings` дают запись.
  // staff.manage сюда больше не пускает: настройки — своё право.
  AppDestination(
    Icons.tune_outlined,
    Icons.tune,
    'Настройки клиники',
    '/clinic-settings',
    permissions: ['settings.manage', 'clinics.manage'],
  ),
  // Клиники — только платформенный админ. Право clinics.manage AUTH выдаёт
  // лишь платформенным админам, поэтому пункт скрыт от обычного клинического
  // супер-админа. НЕ спец-casим isSuperuser здесь: видимость держится строго на
  // permissions:["clinics.manage"], иначе клинический супер-админ увидел бы
  // раздел (AuthUser.can(...) для супера истинно для любого права).
  AppDestination(
    Icons.apartment_outlined,
    Icons.apartment,
    'Клиники',
    '/clinics',
    permissions: ['clinics.manage'],
  ),
];

/// Карта «маршрут → ключ модуля клиники» — ЕДИНЫЙ источник и для фильтрации
/// меню (AppShell), и для гарда роутера (router.dart). Здесь КАЖДЫЙ маршрут
/// оболочки, кроме структурных ([kStructuralRoutes]); полноту проверяет
/// test/route_modules_guard_test.dart.
///
/// Справочник следует за своим модулем: виды анализов — за «Лабораторией»,
/// пороги фиброскана — за «Фибросканом», МКБ — за «Картотекой». Раньше оба
/// справочника были отдельным модулем «Справочники», а половина разделов
/// (долги, отчёты, назначения…) модуля не имела вовсе — выключить их клинике
/// было нельзя.
const Map<String, String> kRouteModule = <String, String>{
  '/dashboard': kModDashboard,
  '/reception': kModReception,
  // Посещения живут в модуле Регистратуры (правило `visits` — moduleOn
  // 'reception'): без него журналу читать нечего.
  '/visit-journal': kModReception,
  '/cabinets': kModCabinets,
  '/board': kModCabinets,
  '/payments': kModPayments,
  '/cash-history': kModPayments,
  '/debts': kModDebts,
  '/payroll': kModPayroll,
  '/finance': kModFinance,
  // Модуль «ККМ», а не «Касса»: раньше пункт «ККМ» видела любая клиника с
  // кассой, в том числе та, у которой кассового аппарата нет.
  '/kkm': kModKkm,
  '/reports': kModReports,
  '/orders': kModOrders,
  // «Лабораторный процесс», а не «Назначения»: экран — процесс лаборатории
  // целиком; без модуля «Назначения» вкладка взятия говорит это словами.
  '/lab': kModLabWorkflow,
  '/followup': kModFollowup,
  '/notices': kModNotices,
  '/devices': kModDevices,
  '/fibroscan': kModFibroscan,
  '/fibroscan-refs': kModFibroscan,
  '/analyses': kModAnalyses,
  '/analysis-types': kModAnalyses,
  // «Лабораторный процесс» — не «Лаборатория»: у «Цадмир (основная)»
  // лаборатория есть, а утверждения норм нет.
  '/lab-refs': kModLabWorkflow,
  // Журнал доступа к медданным (access_log, контракт P5) с фазы 5в ведётся
  // в КАЖДОЙ клинике (решение владельца 06.12.2026, ответ 3) — раздел
  // привязан к ядру «Пациенты», как МКБ: журнал — о доступе к их картам.
  '/access-log': kModPatients,
  '/inventory': kModInventory,
  '/audit': kModAudit,
  '/patients': kModPatients,
  '/icd': kModPatients,
  // Ядро, как МКБ: направление — поле карты пациента и приёма, его выбирают
  // в Регистратуре любой клиники. Услуги внутри экрана сами по себе требуют
  // «Кассу» (так в правилах) — экран говорит об этом словами.
  '/directions': kModPatients,
};

/// Структурные маршруты оболочки: управление персоналом, реестр клиник и
/// своя подпись. Модулями не отключаются — гейтятся только правами.
const Set<String> kStructuralRoutes = <String>{
  '/staff',
  '/clinics',
  // Реквизиты и логотип нужны клинике с любым набором модулей.
  '/clinic-settings',
  '/my-signature',
};

/// Маршруты оболочки, которых нет в меню, и права на них (любое из; пусто —
/// любому вошедшему).
///
/// ЗАЧЕМ. Гард роутера раньше перебирал только [kAppDestinations], и
/// '/cash-history' с '/board' по прямой ссылке открывались всегда — без
/// проверки и прав, и модуля. Табло читает вызовы дня — то же право, что у
/// кабинетов; история кассы — право кассы.
const Map<String, List<String>> kOffMenuRoutePermissions =
    <String, List<String>>{
      '/board': <String>['visits.read'],
      '/cash-history': <String>['payments.read'],
      '/my-signature': <String>[],
    };

/// Разрешён ли [route] модулями активной клиники. [modules] == null означает
/// «документ клиники ещё не загружен» — модульный фильтр НЕ применяем (ведём
/// себя как раньше, чтобы навигация не мигала на время загрузки; так же
/// считает `moduleOnProvider`). Граница от этого не слабеет: коллекции
/// выключенного модуля закрыты в firestore.rules.
///
/// Исключение — модули [kModulesClosedWhileUnknown] («Лабораторный процесс»):
/// их разделы при незагруженной клинике ЗАКРЫТЫ. Пункт меню у «Цадмир» не
/// мелькает на время загрузки, а прямой переход ведёт домой; когда документ
/// придёт, гард пересчитается сам (роутер слушает документ клиники).
bool routeEnabledForModules(String route, Set<String>? modules) {
  final module = kRouteModule[route];
  if (module == null) return true; // структурный раздел — не гейтится модулями
  if (modules == null) {
    // клиника не загружена — без фильтра, кроме закрытых при неизвестности
    return !kModulesClosedWhileUnknown.contains(module);
  }
  return modules.contains(module);
}

/// Гард маршрута оболочки: права ∧ модули клиники.
///
/// [loc] — текущий путь (сам маршрут или вложенный в него путь). `null` —
/// путь не из оболочки (вход, заставка, приостановка, неизвестный): гард к
/// нему не применяется.
bool? shellRouteAllowed(String loc, AuthUser? user, Set<String>? modules) {
  bool matches(String route) => loc == route || loc.startsWith('$route/');
  for (final d in kAppDestinations) {
    if (matches(d.route)) {
      return d.allowedFor(user) && routeEnabledForModules(d.route, modules);
    }
  }
  for (final e in kOffMenuRoutePermissions.entries) {
    if (matches(e.key)) {
      final perms = e.value;
      final permitted =
          perms.isEmpty || perms.any((p) => user?.can(p) ?? false);
      return permitted && routeEnabledForModules(e.key, modules);
    }
  }
  return null;
}

/// Итоговый список пунктов навигации: права пользователя ∧ модули клиники.
/// Используется и сайдбаром/нижней навигацией (AppShell), и homeFor роутера —
/// чтобы «домашний» экран всегда был реально видимым пунктом меню.
List<AppDestination> allowedDestinations(AuthUser? user, Set<String>? modules) {
  return [
    for (final d in kAppDestinations)
      if (d.allowedFor(user) && routeEnabledForModules(d.route, modules)) d,
  ];
}

/// Документ клиники ТЕКУЩЕЙ сессии или `null`.
///
/// `valueOrNull` во время перезагрузки отдаёт ПРЕЖНЕЕ значение. После смены
/// клиники владельцем платформы или входа другого сотрудника это чужая
/// клиника: меню и гард взяли бы её модули, а гард приостановки — её флаг
/// `active`. Значение, чей id не совпадает с [ClinicScope.current], считаем
/// незагруженным.
Clinic? sessionClinicOf(AsyncValue<Clinic?> value) {
  final c = value.valueOrNull;
  return (c != null && c.id == ClinicScope.current) ? c : null;
}

/// Полоса над экраном о доступе клиники: текст и тон.
class ClinicAccessNotice {
  const ClinicAccessNotice(this.text, this.kind);

  final String text;

  /// warning — янтарная, danger — красная, info — сведения владельцу
  /// платформы (его самого режим клиники не ограничивает).
  final BadgeKind kind;
}

String _dm(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';

/// Текст полосы о доступе клиники или `null` — предупреждать не о чем.
///
/// Дата и число дней берутся из [ClinicAccess] как есть. Если их нет, фраза
/// строится без них: выдуманная дата или «через ? дн.» хуже, чем короче
/// сказанное.
///
/// [platformAdmin] — владелец платформы: правила его не ограничивают, поэтому
/// он видит не запрет, а сведения о том, в каком режиме сотрудники клиники.
ClinicAccessNotice? clinicAccessNotice(
  ClinicAccess? access, {
  bool platformAdmin = false,
}) {
  if (access == null) return null;
  final last = access.lastPaidDay;
  final days = access.days;
  final date = last == null ? '' : ' ${_dm(last)}';
  switch (access.level) {
    case ClinicAccessLevel.full:
      return null;
    case ClinicAccessLevel.expiringSoon:
      final left = days == null ? '' : ' (через $days дн.)';
      return platformAdmin
          ? ClinicAccessNotice(
              'Оплата этой клиники заканчивается$date$left.',
              BadgeKind.info,
            )
          : ClinicAccessNotice(
              'Оплата платформы заканчивается$date$left.',
              BadgeKind.warning,
            );
    case ClinicAccessLevel.grace:
      if (platformAdmin) {
        final left = days == null ? '' : ' через $days дн.';
        return ClinicAccessNotice(
          'Оплата этой клиники истекла$date: идёт льготный период,$left '
          'её сотрудники перейдут в режим только просмотра.',
          BadgeKind.info,
        );
      }
      final when = days == null ? 'Скоро' : 'Через $days дн.';
      return ClinicAccessNotice(
        'Оплата истекла$date. $when внесение записей будет закрыто.',
        BadgeKind.danger,
      );
    case ClinicAccessLevel.readOnly when access.paidUntilUnreadable:
      return platformAdmin
          ? const ClinicAccessNotice(
              'Срок оплаты этой клиники не распознан: её сотрудники не могут '
              'вносить записи. Задайте срок заново: «Клиники» → «Оплата».',
              BadgeKind.danger,
            )
          : const ClinicAccessNotice(
              'Срок оплаты клиники не распознан — внесение записей закрыто. '
              'Обратитесь к владельцу платформы.',
              BadgeKind.danger,
            );
    case ClinicAccessLevel.readOnly:
      return platformAdmin
          ? const ClinicAccessNotice(
              'Оплата этой клиники истекла: её сотрудники в режиме только '
              'просмотра. Вас это не ограничивает.',
              BadgeKind.info,
            )
          : const ClinicAccessNotice(
              'Оплата истекла — режим только просмотра: новые записи не '
              'вносятся. Обратитесь к владельцу платформы.',
              BadgeKind.danger,
            );
    case ClinicAccessLevel.suspended:
      // Сотрудника приостановленной клиники роутер уводит на экран
      // приостановки; полоса — на тот миг, пока переход не случился.
      return platformAdmin
          ? const ClinicAccessNotice(
              'Клиника приостановлена: её сотрудники не могут работать. Вас '
              'это не ограничивает.',
              BadgeKind.info,
            )
          : const ClinicAccessNotice(
              'Доступ клиники приостановлен — обратитесь к владельцу '
              'платформы.',
              BadgeKind.danger,
            );
  }
}

/// Полоса «только просмотр» владельца платформы в ЧУЖОЙ клинике
/// ([ClinicScope.isForeign]), сложенная с полосой о доступе клиники.
///
/// ЗАЧЕМ. Правила дают владельцу платформы читать любую клинику, а писать
/// пациентов, приёмы, деньги и справочники — только в домашней. Без полосы
/// он работал в чужой клинике как в своей и узнавал о границе от отказа
/// сервера «Недостаточно прав». Полоса об оплате этой клиники при этом не
/// пропадает: обе фразы — одной строкой, чтобы ни одна не заслонила другую.
///
/// [clinicName] — название клиники; `null` или пусто — «эту клинику».
ClinicAccessNotice? withForeignClinicNotice(
  ClinicAccessNotice? access, {
  required bool foreign,
  String? clinicName,
}) {
  if (!foreign) return access;
  final name = (clinicName ?? '').trim();
  final which = name.isEmpty ? 'эту клинику' : 'клинику «$name»';
  final text =
      'Только просмотр: вы смотрите $which как владелец платформы. '
      'Пациентов, приёмы, деньги и справочники здесь вносит сама клиника — '
      'сервер примет их только в вашей домашней клинике. Сотрудников, '
      'настройки клиники и реестр клиник можно вести и отсюда.';
  return ClinicAccessNotice(
    access == null ? text : '$text ${access.text}',
    BadgeKind.warning,
  );
}

/// Полоса после того, как смена прав закрыла открытый раздел и гард увёл
/// домой (ТЗ фазы 5, 5.2; `redirectAfterRightsChange` в router.dart).
///
/// С 5е права меняются и без администратора — истекает срок временного
/// права (таймер `AuthController`); полоса говорит обе причины, а не
/// приписывает истечение срока администратору.
const String kRightsChangedNoticeText =
    'Ваши права изменены администратором или истёк срок временного права: '
    'раздел, который был открыт, вам больше не доступен.';

/// [other] (оплата, чужая клиника) плюс полоса о смене прав — одной
/// строкой, чтобы ни одна не заслонила другую. Тон — не мягче прежнего.
ClinicAccessNotice? withRightsChangedNotice(
  ClinicAccessNotice? other, {
  required bool changed,
}) {
  if (!changed) return other;
  return ClinicAccessNotice(
    other == null
        ? kRightsChangedNoticeText
        : '$kRightsChangedNoticeText ${other.text}',
    other?.kind == BadgeKind.danger ? BadgeKind.danger : BadgeKind.warning,
  );
}

String _initialsOf(String name) {
  final parts = name.trim().split(RegExp(r'\s+'));
  if (parts.isEmpty || parts.first.isEmpty) return '—';
  if (parts.length == 1) {
    return parts.first.substring(0, parts.first.length >= 2 ? 2 : 1);
  }
  return parts[0][0] + parts[1][0];
}

/// Роли «Цадмир» хранятся уже в человеко-читаемом виде (`Супер-админ`,
/// `Ресепшен`), поэтому подпись — это просто первая роль пользователя.
String _roleLabel(List<String> roles) =>
    roles.isEmpty ? 'Сотрудник' : roles.first;

/// Ширина, ниже которой боковое меню (248px) неудобно — переключаемся на нижнюю
/// навигацию ([NavigationBar]).
const double _kNavBreakpoint = 840;

/// App chrome: the dark-teal «Clinic OS» sidebar (wide) or a bottom
/// [NavigationBar] (narrow) + the routed page body. Each routed screen keeps its
/// own Scaffold/AppBar (they inherit the new AppBarTheme); on narrow layouts the
/// body-level Scaffold here only hosts the bottom bar, so there are no nested
/// AppBars.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({
    super.key,
    required this.location,
    required this.child,
    this.rightsChanged = false,
  });

  final String location;
  final Widget child;

  /// Сюда увёл гард, потому что смена прав закрыла открытый раздел.
  final bool rightsChanged;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  /// Клиника, документ которой в этой оболочке уже пришёл хотя бы раз (или
  /// не пришёл с ошибкой). Оболочка живёт, пока человек в разделах; выход
  /// уводит на вход, и при следующем входе состояние новое.
  String? _resolvedFor;

  @override
  Widget build(BuildContext context) {
    final location = widget.location;
    final child = widget.child;
    final user = ref.watch(authControllerProvider).user;
    final clinicAsync = ref.watch(currentClinicProvider);
    final scope = ClinicScope.current;
    if (!clinicAsync.isLoading) _resolvedFor = scope;

    // ПЕРВАЯ загрузка документа клиники в сессии (вход, восстановление
    // сессии): экран раздела не строим. Он успел бы запросить данные, и
    // сотрудник приостановленной клиники увидел бы вспышку отказов правил до
    // перехода на экран приостановки.
    //
    // Только первая: в полночь документ перечитывается (DayRolloverGuard), и
    // если бы на это время экран сменялся заглушкой, недописанная форма
    // пропала бы. Смена клиники владельцем платформы (прежнее значение —
    // другая клиника) тоже не сюда — как раньше. Сбой загрузки не держит:
    // работа идёт без модульного фильтра, граница — правила.
    if (scope != null &&
        _resolvedFor != scope &&
        clinicAsync.isLoading &&
        clinicAsync.valueOrNull == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // Активная клиника: имя/подзаголовок для шапки сайдбара + набор включённых
    // модулей. Пока документ не загружен (или клиника не назначена) — null:
    // фильтруем только по правам, как раньше (без мигания меню).
    final clinic = sessionClinicOf(clinicAsync);
    final access = ref.watch(clinicAccessProvider);
    final platformAdmin = user?.isPlatformAdmin ?? false;
    // Доступ к медданным клиники (5ж): у всех, кроме владельца платформы в
    // чужой клинике, — «не касается», и гейт ниже раздел не трогает.
    final medAccess = ref.watch(platformMedAccessProvider);

    final destinations = allowedDestinations(user, clinic?.modules);

    // Достроить поисковый индекс картотеки, если в нём есть дыры. Один раз за
    // сессию (провайдер keep-alive); результат экрану не нужен — без этого
    // старые карты не находились бы поиском, пока кто-то не нажмёт кнопку.
    // Не в клинике, закрытой на запись: правила отклонили бы переиндексацию,
    // и каждый вход оставлял бы сбой в журнале ошибок. Владельца платформы
    // правила не ограничивают.
    if (platformAdmin || (access?.canWrite ?? true)) {
      ref.watch(searchIndexHealerProvider);
    }

    // Настройки клиники (реквизиты, логотип) — подписка с начала сессии, а
    // не с первого чека: печать читает бренд синхронно (pdfBrandProvider), и
    // первый чек дня, напечатанный до прихода документа, вышел бы без
    // логотипа и ИНН. listen, а не watch: правка реквизитов не должна
    // перестраивать оболочку вместе с открытым экраном.
    ref.listen(clinicSettingsProvider, (_, _) {});

    // Полоса об оплате и приостановке — над экраном раздела, в обоих
    // макетах. Табло висит в зале ожидания: пациентам она ни к чему.
    final notice = location == '/board'
        ? null
        : withRightsChangedNotice(
            withForeignClinicNotice(
              clinicAccessNotice(access, platformAdmin: platformAdmin),
              foreign: platformAdmin && ClinicScope.isForeign,
              clinicName: clinic?.name,
            ),
            changed: widget.rightsChanged,
          );
    // Структура дерева одна и та же с полосой и без: иначе экран раздела
    // пересоздавался бы, когда полоса появляется (в полночь срок сменился) —
    // вместе с недописанной формой.
    final body = Column(
      children: [
        _AccessBanner(notice),
        // Срок сеанса клиники (5г): пусто, если срока нет (у «Цадмир»).
        if (location != '/board') const SessionExpiryBar(),
        // Свои временные права (5е): пусто, если их нет.
        if (location != '/board') const TempRightsBar(),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            // Отступ под системную строку забирает полоса — иначе AppBar
            // экрана добавил бы его второй раз.
            removeTop: notice != null,
            // Медданные чужой клиники без разрешения её супер-админа (5ж):
            // раздел с картами, приёмами, анализами, счетами НЕ строится —
            // его запросы не уходят на сервер, — на его месте «закрыто».
            // Своя клиника и сотрудники клиник — всегда сам раздел.
            child: platformMedGateFor(location, medAccess) ?? child,
          ),
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < _kNavBreakpoint;
        if (narrow) {
          return _MobileScaffold(
            location: location,
            destinations: destinations,
            child: body,
          );
        }
        return Scaffold(
          body: Row(
            children: [
              _Sidebar(
                location: location,
                destinations: destinations,
                user: user,
                clinic: clinic,
              ),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
  }
}

/// Полоса об оплате и приостановке клиники ([clinicAccessNotice]). Пустая,
/// когда предупреждать не о чем, — но в дереве стоит всегда (см. AppShell).
///
/// Текст — тёмный по светлой подложке, цвет несут значок и кромка: янтарный
/// и красный текст на своих подложках читаются плохо, а эту строку должны
/// прочесть, а не только заметить.
class _AccessBanner extends StatelessWidget {
  const _AccessBanner(this.notice);

  final ClinicAccessNotice? notice;

  @override
  Widget build(BuildContext context) {
    final n = notice;
    if (n == null) return const SizedBox.shrink();
    final (Color fg, Color bg, IconData icon) = switch (n.kind) {
      BadgeKind.danger => (AppColors.red, AppColors.redBg, Icons.error_outline),
      BadgeKind.warning => (
        AppColors.amber,
        AppColors.amberBg,
        Icons.schedule_outlined,
      ),
      _ => (AppColors.blue, AppColors.blueBg, Icons.info_outline),
    };
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: bg,
          border: Border(left: BorderSide(color: fg, width: 4)),
        ),
        child: SafeArea(
          bottom: false,
          left: false,
          right: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 9, 16, 9),
            child: Row(
              children: [
                Icon(icon, size: 19, color: fg),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    n.text,
                    style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Выход из аккаунта — только после подтверждения.
///
/// Раньше на телефоне «Выход» был такой же вкладкой нижнего меню, как «Касса»,
/// а в сайдбаре — иконкой рядом с «Моей подписью»: одно случайное касание
/// выкидывало из системы вместе с недописанной формой.
Future<void> _confirmLogout(BuildContext context, WidgetRef ref) async {
  final ok = await confirmDialog(
    context,
    title: 'Выйти из аккаунта?',
    message: 'Несохранённые данные в открытых формах пропадут.',
    confirmLabel: 'Выйти',
    danger: false,
  );
  if (!ok || !context.mounted) return;
  // Выход ждёт очередь записей до 5 с — на это время окно «Выходим…».
  final auth = ref.read(authControllerProvider.notifier);
  await runLogoutWithProgress(context, auth.logout);
}

/// Сколько разделов стоит в нижней полосе; остальные — в листе «Ещё».
///
/// Раньше в полосу ставились ВСЕ разделы: у ресепшена и директора это около
/// 18 значков по ~22 px, подпись видна только у выбранного, и попасть пальцем
/// в «Кассу» или «Пациентов» было трудно. Четыре раздела + «Ещё» — пять
/// пунктов, при которых подписи помещаются на телефоне целиком.
const int _kBottomPrimary = 4;

/// Узкий макет: тело экрана + нижняя навигация. В полосе — первые
/// [_kBottomPrimary] разделов (порядок kAppDestinations = приоритет роли) и
/// «Ещё»: лист с остальными разделами, «Моей подписью» и «Выйти». «Ещё» стоит
/// всегда, даже при немногих разделах: в нём живёт выход из аккаунта.
class _MobileScaffold extends ConsumerWidget {
  const _MobileScaffold({
    required this.location,
    required this.destinations,
    required this.child,
  });

  final String location;
  final List<AppDestination> destinations;
  final Widget child;

  bool _isActive(String route) =>
      location == route || location.startsWith('$route/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Нет ни одного раздела (аккаунт без прав) — даём хотя бы кнопку выхода,
    // чтобы пользователь не застрял на мобильном макете без сайдбара.
    if (destinations.isEmpty) {
      return Scaffold(
        body: child,
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _confirmLogout(context, ref),
                icon: const Icon(Icons.logout, size: 18),
                label: const Text('Выйти'),
              ),
            ),
          ),
        ),
      );
    }

    final primary = destinations.take(_kBottomPrimary).toList();
    final overflow = destinations.skip(_kBottomPrimary).toList();
    final active = primary.indexWhere((d) => _isActive(d.route));
    // Текущий раздел не в полосе (он в «Ещё» или это служебный экран вроде
    // «Моей подписи») — подсвечиваем «Ещё». Раньше подсвечивался первый пункт,
    // и директор на «Складе» видел выбранным «Дашборд».
    final moreIndex = primary.length;

    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: active >= 0 ? active : moreIndex,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        // Подпись мельче темы (11 вместо 12.5): подписи теперь видны всегда, и
        // «Регистратура» или «Оборудование» на телефоне шириной 375 dp иначе
        // переносились бы на вторую строку посреди слова.
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final scheme = Theme.of(context).colorScheme;
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: AppTypography.golos,
            fontSize: 11,
            letterSpacing: -0.2,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          );
        }),
        onDestinationSelected: (i) {
          if (i < primary.length) {
            context.go(primary[i].route);
          } else {
            _openMore(context, ref, overflow);
          }
        },
        destinations: [
          for (final d in primary)
            NavigationDestination(
              icon: _navIconKey.containsKey(d.route)
                  ? KozIcon(_navIconKey[d.route]!, size: 22)
                  : Icon(d.icon),
              selectedIcon: _navIconKey.containsKey(d.route)
                  ? KozIcon(_navIconKey[d.route]!, size: 22)
                  : Icon(d.selectedIcon),
              label: d.label,
            ),
          const NavigationDestination(icon: Icon(Icons.menu), label: 'Ещё'),
        ],
      ),
    );
  }

  /// Лист «Ещё»: кто вошёл, остальные разделы, «Моя подпись» и «Выйти».
  ///
  /// «Моя подпись» на телефоне раньше была недоступна вовсе — кнопка жила
  /// только в сайдбаре широкого макета.
  Future<void> _openMore(
    BuildContext context,
    WidgetRef ref,
    List<AppDestination> overflow,
  ) {
    final user = ref.read(authControllerProvider).user;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        void goTo(String route) {
          Navigator.pop(sheetContext);
          context.go(route);
        }

        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              ListTile(
                leading: InitialsAvatar(
                  _initialsOf(user?.fullName ?? '—'),
                  size: 38,
                  fontSize: 14,
                ),
                title: Text(
                  user?.fullName ?? '—',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(_roleLabel(user?.roles ?? const [])),
              ),
              const Divider(height: 1),
              for (final d in overflow)
                ListTile(
                  leading: _navIconKey.containsKey(d.route)
                      ? KozIcon(_navIconKey[d.route]!, size: 22)
                      : Icon(_isActive(d.route) ? d.selectedIcon : d.icon),
                  title: Text(d.label),
                  selected: _isActive(d.route),
                  selectedColor: AppColors.tealDark,
                  selectedTileColor: AppColors.tealBg,
                  onTap: () => goTo(d.route),
                ),
              if (overflow.isNotEmpty) const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.draw_outlined),
                title: const Text('Моя подпись'),
                selected: _isActive('/my-signature'),
                selectedColor: AppColors.tealDark,
                selectedTileColor: AppColors.tealBg,
                onTap: () => goTo('/my-signature'),
              ),
              if (desktopInstallOffered)
                DesktopInstallMenuTile(
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showDesktopInstallSheet(context);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.logout, color: AppColors.red),
                title: const Text(
                  'Выйти',
                  style: TextStyle(color: AppColors.red),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _confirmLogout(context, ref);
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Sidebar extends ConsumerWidget {
  const _Sidebar({
    required this.location,
    required this.destinations,
    required this.user,
    required this.clinic,
  });

  final String location;
  final List<AppDestination> destinations;
  final AuthUser? user;

  /// Активная клиника — её имя и специальность показываются в шапке сайдбара.
  /// null, пока документ клиники загружается (тогда — нейтральный бренд).
  final Clinic? clinic;

  bool _isActive(AppDestination d) =>
      location == d.route || location.startsWith('${d.route}/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Идентичность активной клиники: имя + специальность (subtitle типа).
    // Пока клиника не загружена — нейтральный бренд платформы.
    final clinicName = (clinic?.name ?? '').trim();
    final title = clinicName.isEmpty ? 'Цадмир' : clinicName;
    final clinicSubtitle = (clinic?.subtitle ?? '').trim();
    final subtitle = clinicSubtitle.isEmpty
        ? 'Медицинская платформа'
        : clinicSubtitle;

    return Container(
      width: 248,
      decoration: const BoxDecoration(gradient: AppColors.sidebarGradient),
      child: SafeArea(
        child: Column(
          children: [
            // brand
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
              child: Row(
                children: [
                  const CadmirLogo(size: 42),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          // Две строки: «ОсОО «Зеленый Мир»» в одну не
                          // помещается и обрывалось бы многоточием.
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.number(17, color: Colors.white),
                        ),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.sidebarSub,
                            fontSize: 10.5,
                            letterSpacing: 0.4,
                            fontWeight: FontWeight.w600,
                            height: 1.15,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // Переключатель клиники — ТОЛЬКО владельцу платформы. Он работает
            // «изнутри» выбранной клиники; выбор ре-скоупит всю сессию.
            if (user?.isPlatformAdmin ?? false) _ClinicSwitcher(clinic: clinic),
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 4, 22, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'МЕНЮ',
                  style: TextStyle(
                    color: Color(0xFF4F8278),
                    fontSize: 11,
                    letterSpacing: 1.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                  for (final d in destinations)
                    _NavItem(
                      d: d,
                      active: _isActive(d),
                      onTap: () => context.go(d.route),
                    ),
                ],
              ),
            ),
            // Своей строкой, а не третьим значком рядом с «Моей подписью» и
            // «Выйти»: в 248 px сайдбара имени сотрудника осталось бы ~50 px.
            if (desktopInstallOffered)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('shell-desktop-install'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.sidebarSub,
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: () => showDesktopInstallSheet(context),
                    icon: const Icon(Icons.install_desktop_outlined, size: 17),
                    label: const Text('Цадмир на рабочем столе'),
                  ),
                ),
              ),
            Container(
              margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Row(
                children: [
                  InitialsAvatar(
                    _initialsOf(user?.fullName ?? '—'),
                    size: 38,
                    fontSize: 14,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          user?.fullName ?? '—',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.onDark,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                        Text(
                          _roleLabel(user?.roles ?? const []),
                          style: const TextStyle(
                            color: AppColors.sidebarSub,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Моя подпись',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.draw_outlined,
                      size: 18,
                      color: AppColors.sidebarSub,
                    ),
                    onPressed: () => context.go('/my-signature'),
                  ),
                  IconButton(
                    tooltip: 'Выйти',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.logout,
                      size: 18,
                      color: AppColors.sidebarSub,
                    ),
                    onPressed: () => _confirmLogout(context, ref),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Компактный переключатель активной клиники для владельца платформы. Показан
/// под идентичностью клиники в сайдбаре (только широкий макет). Список — все
/// клиники реестра ([clinicsProvider]), приостановленные с пометкой; текущая
/// помечается галочкой. Выбор
/// ре-скоупит сессию через [switchActiveClinic] и уводит на «Дашборд» (роутер
/// сам поправит цель, если у клиники модуль дашборда выключен).
class _ClinicSwitcher extends ConsumerWidget {
  const _ClinicSwitcher({required this.clinic});

  /// Активная клиника сессии (для подписи пилюли). null — ещё загружается.
  final Clinic? clinic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Приостановленные клиники — тоже в списке, с пометкой. Владельца
    // платформы приостановка не ограничивает: он заходит посмотреть данные
    // клиники, с которой разбирается. Раньше такие клиники из списка
    // пропадали, и зайти в них было нельзя.
    final clinics = ref.watch(clinicsProvider).valueOrNull ?? const <Clinic>[];
    // Пока реестр не загрузился (или пуст) — переключать нечего, прячем.
    if (clinics.isEmpty) return const SizedBox.shrink();

    final currentId = clinic?.id;
    final currentName = (clinic?.name ?? '').trim();
    final label = currentName.isEmpty ? 'Выберите клинику' : currentName;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
      child: PopupMenuButton<String>(
        tooltip: 'Сменить клинику',
        position: PopupMenuPosition.under,
        color: AppColors.sidebarBottom,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        onSelected: (id) async {
          if (id == currentId) return;
          await switchActiveClinic(ref, id);
          if (context.mounted) context.go('/dashboard');
        },
        itemBuilder: (context) => [
          for (final c in clinics)
            PopupMenuItem<String>(
              value: c.id,
              height: 42,
              child: Row(
                children: [
                  Icon(
                    c.id == currentId
                        ? Icons.check_rounded
                        : Icons.apartment_outlined,
                    size: 17,
                    color: c.id == currentId
                        ? AppColors.sidebarAccent
                        : AppColors.sidebarItem,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.active
                            ? AppColors.onDark
                            : AppColors.sidebarItem,
                        fontSize: 13,
                        fontWeight: c.id == currentId
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (!c.active)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: Text(
                        'приостановлена',
                        style: TextStyle(
                          color: AppColors.sidebarSub,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.swap_horiz_rounded,
                size: 18,
                color: AppColors.sidebarSub,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'КЛИНИКА',
                      style: TextStyle(
                        color: AppColors.sidebarSub,
                        fontSize: 9,
                        letterSpacing: 1.2,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.onDark,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.expand_more_rounded,
                size: 18,
                color: AppColors.sidebarSub,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({required this.d, required this.active, required this.onTap});

  final AppDestination d;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? AppColors.sidebarItemActive : AppColors.sidebarItem;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              color: active ? AppColors.sidebarActiveBg : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
              // reserve the 2px accent always so the row never shifts.
              border: Border(
                left: BorderSide(
                  color: active ? AppColors.sidebarAccent : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(11, 11, 13, 11),
            child: Row(
              children: [
                _navIconKey.containsKey(d.route)
                    ? KozIcon(_navIconKey[d.route]!, size: 19, color: color)
                    : Icon(
                        active ? d.selectedIcon : d.icon,
                        size: 19,
                        color: color,
                      ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    d.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
