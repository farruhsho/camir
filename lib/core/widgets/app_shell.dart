import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/auth/application/auth_controller.dart';
import '../../features/auth/domain/auth_user.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../../features/clinics/domain/clinic.dart';
import '../../features/patients/application/search_index_healer.dart';
import '../auth/clinic_session.dart';
import '../auth/clinic_types.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'cadmir_logo.dart';
import 'confirm_dialog.dart';
import 'koz_icons.dart';
import 'koz_widgets.dart';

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
  });
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final String route;

  /// Any-of permission codes that reveal this destination (empty = public).
  final List<String> permissions;

  /// Visible when the user holds ANY of [permissions] (or it's public).
  bool allowedFor(AuthUser? user) =>
      permissions.isEmpty || permissions.any((p) => user?.can(p) ?? false);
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
  AppDestination(
    Icons.badge_outlined,
    Icons.badge,
    'Выработка',
    '/payroll',
    permissions: ['dashboard.view'],
  ),
  // Отчёты — сводка за произвольный период (директорский экран).
  AppDestination(
    Icons.insights_outlined,
    Icons.insights,
    'Отчёты',
    '/reports',
    permissions: ['reports.view'],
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
  // Справочник анализов — каталог типов лабораторных исследований.
  AppDestination(
    Icons.science_outlined,
    Icons.science,
    'Справочник анализов',
    '/analysis-types',
    permissions: ['catalog.manage'],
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
  // Сотрудники — только супер-админ. Право staff.manage нет ни у одной обычной
  // роли (нет в role_catalog), поэтому пункт виден лишь тем, у кого isSuperuser
  // (AuthUser.can(...) для супера истинно всегда).
  AppDestination(
    Icons.badge_outlined,
    Icons.badge,
    'Сотрудники',
    '/staff',
    permissions: ['staff.manage'],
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
/// меню (AppShell), и для module-гарда роутера (router.dart). Маршруты БЕЗ
/// записи здесь (/staff, /clinics) — структурные: гейтятся только правами и не
/// отключаются модулями клиники. Оба справочника (/analysis-types и
/// /fibroscan-refs) — один модуль «Справочники» ([kModCatalog]).
const Map<String, String> kRouteModule = <String, String>{
  '/dashboard': kModDashboard,
  '/reception': kModReception,
  '/patients': kModPatients,
  '/analyses': kModAnalyses,
  '/fibroscan': kModFibroscan,
  '/inventory': kModInventory,
  '/payments': kModPayments,
  '/cash-history': kModPayments,
  '/audit': kModAudit,
  '/analysis-types': kModCatalog,
  '/fibroscan-refs': kModCatalog,
};

/// Разрешён ли [route] модулями активной клиники. [modules] == null означает
/// «документ клиники ещё не загружен» — модульный фильтр НЕ применяем (ведём
/// себя как раньше, чтобы навигация не мигала на время загрузки).
bool routeEnabledForModules(String route, Set<String>? modules) {
  final module = kRouteModule[route];
  if (module == null) return true; // структурный раздел — не гейтится модулями
  if (modules == null) return true; // клиника не загружена — без фильтра
  return modules.contains(module);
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
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    // Активная клиника: имя/подзаголовок для шапки сайдбара + набор включённых
    // модулей. Пока документ не загружен (или клиника не назначена) — null:
    // фильтруем только по правам, как раньше (без мигания меню).
    final clinic = ref.watch(currentClinicProvider).valueOrNull;

    final destinations = allowedDestinations(user, clinic?.modules);

    // Достроить поисковый индекс картотеки, если в нём есть дыры. Один раз за
    // сессию (провайдер keep-alive); результат экрану не нужен — без этого
    // старые карты не находились бы поиском, пока кто-то не нажмёт кнопку.
    ref.watch(searchIndexHealerProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < _kNavBreakpoint;
        if (narrow) {
          return _MobileScaffold(
            location: location,
            destinations: destinations,
            child: child,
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
              Expanded(child: child),
            ],
          ),
        );
      },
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
  await ref.read(authControllerProvider.notifier).logout();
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
                          maxLines: 1,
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
/// под идентичностью клиники в сайдбаре (только широкий макет). Список — активные
/// клиники реестра ([clinicsProvider]); текущая помечается галочкой. Выбор
/// ре-скоупит сессию через [switchActiveClinic] и уводит на «Дашборд» (роутер
/// сам поправит цель, если у клиники модуль дашборда выключен).
class _ClinicSwitcher extends ConsumerWidget {
  const _ClinicSwitcher({required this.clinic});

  /// Активная клиника сессии (для подписи пилюли). null — ещё загружается.
  final Clinic? clinic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clinics = (ref.watch(clinicsProvider).valueOrNull ?? const <Clinic>[])
        .where((c) => c.active)
        .toList();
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
                        color: AppColors.onDark,
                        fontSize: 13,
                        fontWeight: c.id == currentId
                            ? FontWeight.w700
                            : FontWeight.w500,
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
