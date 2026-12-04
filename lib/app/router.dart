import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/auth/clinic_session.dart';
import '../core/auth/role_catalog.dart';
import '../core/navigation/leave_guard.dart';
import '../core/widgets/app_shell.dart';
import '../features/access_log/presentation/access_log_screen.dart';
import '../features/analyses/presentation/analyses_screen.dart';
import '../features/analysis_types/presentation/analysis_types_screen.dart';
import '../features/audit/presentation/audit_log_screen.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/auth/domain/auth_user.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/clinic_settings/presentation/clinic_settings_screen.dart';
import '../features/clinics/data/clinics_repository.dart';
import '../features/clinics/domain/clinic.dart';
import '../features/clinics/presentation/clinic_suspended_screen.dart';
import '../features/clinics/presentation/clinics_screen.dart';
import '../features/dashboard/presentation/dashboard_screen.dart';
import '../features/finance/presentation/finance_screen.dart';
import '../features/finance/presentation/kkm/kkm_screen.dart';
import '../features/fibroscan/presentation/fibroscan_screen.dart';
import '../features/fibroscan_refs/presentation/fibroscan_refs_screen.dart';
import '../features/inventory/presentation/inventory_screen.dart';
import '../features/lab_refs/presentation/lab_refs_screen.dart';
import '../features/followup/presentation/followup_screen.dart';
import '../features/icd/presentation/icd_screen.dart';
import '../features/orders/presentation/orders_screen.dart';
import '../features/lab_work/presentation/lab_work_screen.dart';
import '../features/patients/presentation/patients_screen.dart';
import '../features/cabinets/presentation/board_screen.dart';
import '../features/devices/presentation/devices_screen.dart';
import '../features/notices/presentation/notices_screen.dart';
import '../features/cabinets/presentation/cabinets_screen.dart';
import '../features/payments/presentation/debts_screen.dart';
import '../features/payroll/presentation/payroll_screen.dart';
import '../features/reports/presentation/reports_screen.dart';
import '../features/payments/presentation/payments_screen.dart';
import '../features/reception/presentation/reception_screen.dart';
import '../features/referrals/presentation/directions_screen.dart';
import '../features/splash/splash_screen.dart';
import '../features/staff/presentation/my_signature_screen.dart';
import '../features/staff/presentation/staff_screen.dart';
import '../features/payments/presentation/cash_history_screen.dart';
import '../features/visit_journal/presentation/visit_journal_screen.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final notifier = _RouterNotifier(ref);

  // Уход со страницы раздела (меню, «назад» браузера, переход из кода):
  // сначала спросить экраны с несохранённым вводом — см. [LeaveGuards].
  // Если сессии уже нет (выход, истёкший вход), спрашивать «остаться?»
  // бессмысленно: остаться без пользователя некуда.
  FutureOr<bool> confirmLeave(BuildContext _, GoRouterState _) {
    final user = ref.read(authControllerProvider).user;
    if (user == null) return true;
    // Клиника приостановлена — уход на экран приостановки принудительный:
    // «остаться» значило бы работать в разделе, данные которого правила уже
    // закрыли.
    final clinic = sessionClinicOf(ref.read(currentClinicProvider));
    if (clinicSuspendedFor(user, clinic)) return true;
    return LeaveGuards.confirmLeave();
  }

  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: notifier,
    redirect: notifier.redirect,
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      // Вне оболочки: у сотрудника приостановленной клиники нет ни меню, ни
      // разделов — только объяснение и выход.
      GoRoute(
        path: '/suspended',
        builder: (_, _) => const ClinicSuspendedScreen(),
      ),
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(location: state.matchedLocation, child: child),
        routes: [
          GoRoute(
            onExit: confirmLeave,
            path: '/dashboard',
            builder: (_, _) => const DashboardScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/reception',
            builder: (_, _) => const ReceptionScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/payments',
            builder: (_, _) => const PaymentsScreen(),
          ),
          // История кассы — отдельный маршрут того же модуля: экран кассы
          // показывает только текущий день, а разбор идёт по периоду.
          GoRoute(
            onExit: confirmLeave,
            path: '/cash-history',
            builder: (_, _) => const CashHistoryScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/patients',
            builder: (_, _) => const PatientsScreen(),
          ),
          // Журнал посещений за период — вчерашний неоплаченный визит виден и
          // оплачивается (через Регистратуру) или отменяется с причиной.
          GoRoute(
            onExit: confirmLeave,
            path: '/visit-journal',
            builder: (_, _) => const VisitJournalScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/cabinets',
            builder: (_, _) => const CabinetsScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/notices',
            builder: (_, _) => const NoticesScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/devices',
            builder: (_, _) => const DevicesScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/board',
            builder: (_, _) => const BoardScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/payroll',
            builder: (_, _) => const PayrollScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/debts',
            builder: (_, _) => const DebtsScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/reports',
            builder: (_, _) => const ReportsScreen(),
          ),
          // Финансы и аналитика (модуль finance, право finance.view): обзор,
          // смены и бухгалтерские отчёты за общий период; вкладка ККМ — при
          // модуле «ККМ».
          GoRoute(
            onExit: confirmLeave,
            path: '/finance',
            // `?report=income&view=direction` — сразу отчёт с разрезом
            // (financeReportLocation, «Подробнее» на дашборде).
            builder: (_, state) => FinanceScreen(
              openReport: state.uri.queryParameters['report'],
              reportView: state.uri.queryParameters['view'],
            ),
          ),
          // ККМ отдельным разделом — для кассира (kkm.manage без
          // finance.view): фискальная смена живёт рядом с кассой. Модуль
          // «ККМ» (kRouteModule): без него маршрут закрыт гардом.
          GoRoute(
            onExit: confirmLeave,
            path: '/kkm',
            builder: (_, _) => const KkmScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/orders',
            builder: (_, _) => const OrdersScreen(),
          ),
          // Лаборатория (модуль «Лабораторный процесс», фаза 3): взятие
          // материала с номером исследования, результаты, утверждение,
          // выданные бланки. Гард — kAppDestinations и kRouteModule; экран
          // сверяет ворота сам.
          GoRoute(
            onExit: confirmLeave,
            path: '/lab',
            builder: (_, _) => const LabWorkScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/followup',
            builder: (_, _) => const FollowUpScreen(),
          ),
          // Фиброскан (эластография печени) и Анализы (лаборатория) — профильные
          // экраны «Цадмир». Гейтинг по правам fibroscan.write / analyses.write
          // через kAppDestinations + redirect.
          GoRoute(
            onExit: confirmLeave,
            path: '/fibroscan',
            builder: (_, _) => const FibroscanScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/analyses',
            builder: (_, _) => const AnalysesScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/inventory',
            builder: (_, _) => const InventoryScreen(),
          ),
          // Управление персоналом — только супер-админ (гейт staff.manage).
          GoRoute(
            onExit: confirmLeave,
            path: '/staff',
            builder: (_, _) => const StaffScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/my-signature',
            builder: (_, _) => const MySignatureScreen(),
          ),
          // Реестр клиник — только платформенный админ (гейт clinics.manage +
          // жёсткая проверка isPlatformAdmin на самом экране).
          GoRoute(
            onExit: confirmLeave,
            path: '/clinics',
            builder: (_, _) => const ClinicsScreen(),
          ),
          // Настройки клиники (реквизиты, логотип, бланки) — супер-админ
          // клиники и владелец платформы; экран сверяет это сам, граница —
          // правила `clinic_settings`.
          GoRoute(
            onExit: confirmLeave,
            path: '/clinic-settings',
            builder: (_, _) => const ClinicSettingsScreen(),
          ),
          // Журнал аудита (audit.read) и справочники (catalog.manage) —
          // Phase-1 экраны. Гейтинг через kAppDestinations + redirect.
          GoRoute(
            onExit: confirmLeave,
            path: '/audit',
            builder: (_, _) => const AuditLogScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/analysis-types',
            builder: (_, _) => const AnalysisTypesScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/icd',
            builder: (_, _) => const IcdScreen(),
          ),
          // Утверждение норм (модуль «Лабораторный процесс», явное право
          // lab.refs.approve): гард — kAppDestinations (explicitOnly) и
          // kRouteModule; экран сверяет ворота сам.
          GoRoute(
            onExit: confirmLeave,
            path: '/lab-refs',
            builder: (_, _) => const LabRefsScreen(),
          ),
          // Журнал доступа к медданным (модуль «Лабораторный процесс»,
          // audit.read): кто открывал карту, печатал бланк, выгружал.
          GoRoute(
            onExit: confirmLeave,
            path: '/access-log',
            builder: (_, _) => const AccessLogScreen(),
          ),
          GoRoute(
            onExit: confirmLeave,
            path: '/fibroscan-refs',
            builder: (_, _) => const FibroscanRefsScreen(),
          ),
          // Направления и услуги (services.manage): справочник направлений
          // и прайс, разложенный по ним. Раньше прайс открывался только
          // кнопкой из шапки «Кассы» через Navigator.push — без своего
          // маршрута, и клиника без «Кассы» до него не добиралась.
          GoRoute(
            onExit: confirmLeave,
            path: '/directions',
            builder: (_, _) => const DirectionsScreen(),
          ),
        ],
      ),
    ],
  );
});

/// Свой домашний экран для ролей, которым «первый разрешённый пункт меню» чужой.
///
/// Раньше после входа все попадали на первый разрешённый пункт, и лаборант
/// (у него есть visits.read) открывал Регистратуру с выключенной формой
/// «Недостаточно прав…», а кладовщик — «Оборудование» вместо склада.
///
/// Лаборант — на «Анализы», а не на рабочий список назначений: назначения в
/// приложении пока никто не создаёт (OrdersRepository.create не вызывается
/// ни одним экраном), и лаборант каждый день открывал бы пустой список.
/// Когда врач начнёт назначать исследования из приёма, дом лаборанта —
/// '/orders'.
///
/// Главный бухгалтер — на «Финансы»: у него есть visits.read (дебиторка по
/// приёмам), и по порядку меню он попадал бы в Регистратуру, где только
/// смотрит очередь. Значение — СПИСОК предпочтений: у клиники «Финансы»
/// могут быть выключены, и тогда дом — «Отчёты», затем «Касса». Маршрут
/// берётся, только если он среди разрешённых, — поэтому выключенный модуль
/// не даёт петли редиректа.
const Map<String, List<String>> kRoleHome = <String, List<String>>{
  roleLabTech: <String>['/analyses'],
  // Заведующий лабораторией работает там же, где лаборант; у него есть
  // visits.read, и по порядку меню он попадал бы в Регистратуру.
  roleLabHead: <String>['/analyses'],
  roleStorekeeper: <String>['/inventory'],
  roleChiefAccountant: <String>['/finance', '/reports', '/payments'],
};

/// Role-aware home: the first shell destination this user may see —
/// permissions ∧ clinic modules (kAppDestinations order = priority), i.e. the
/// same list AppShell renders in the nav. [modules] == null (clinic doc not
/// loaded yet) skips the module filter.
///
/// Нет ни одного разрешённого раздела — «Моя подпись»: структурный маршрут,
/// открытый любому вошедшему. Раньше запасным была Регистратура; когда
/// модулем стал каждый раздел, она могла оказаться выключенной у клиники, и
/// гард оставлял сотрудника на закрытом экране, запросы которого правила
/// отклоняют.
///
/// Для ролей из [kRoleHome] дом — их рабочий экран, если он разрешён.
String homeFor(AuthUser? user, [Set<String>? modules]) {
  final allowed = allowedDestinations(user, modules);
  if (allowed.isEmpty) return '/my-signature';
  return _roleHome(user, allowed) ?? allowed.first.route;
}

/// Рабочий экран по роли или `null` — тогда действует прежнее правило
/// «первый разрешённый пункт».
///
/// Срабатывает, только если ВСЕ роли сотрудника есть в [kRoleHome] и он не
/// супер-админ. Роль с более широким доступом (Ресепшен, Директор, Врач…)
/// рядом с лабораторной или складской означает, что человек не только у
/// анализатора или на складе — уводить директора на склад нельзя. Маршрут
/// возвращается, только если он есть среди [allowed]: модуль клиники мог быть
/// выключен, и тогда редирект на него закольцевался бы.
String? _roleHome(AuthUser? user, List<AppDestination> allowed) {
  if (user == null || user.isSuperuser || user.roles.isEmpty) return null;
  if (!user.roles.every(kRoleHome.containsKey)) return null;
  for (final role in user.roles) {
    for (final route in kRoleHome[role]!) {
      if (allowed.any((d) => d.route == route)) return route;
    }
  }
  return null;
}

/// Работа [user] в клинике [clinic] закрыта приостановкой.
///
/// Только по ЗАГРУЖЕННОМУ документу клиники этой сессии ([sessionClinicOf]):
/// незагруженный или неполученный документ — не повод выгонять человека
/// (граница всё равно — правила). Владельца платформы приостановка не
/// касается никогда: иначе, приостановив свою же клинику, он закрыл бы себе
/// реестр клиник и снять приостановку стало бы некому.
bool clinicSuspendedFor(AuthUser? user, Clinic? clinic) =>
    user != null && !user.isPlatformAdmin && clinic != null && !clinic.active;

/// Куда вести ВОШЕДШЕГО [user] с пути [loc]; `null` — оставить на месте.
///
/// [clinic] — документ клиники сессии или `null`, пока он не загружен.
/// Порядок: приостановка, затем вход/заставка/экран приостановки → домой,
/// затем права ∧ модули для КАЖДОГО маршрута оболочки — и вне меню тоже
/// ([shellRouteAllowed]). Раньше гард перебирал только пункты меню, и
/// '/cash-history' с '/board' по прямой ссылке проходили мимо прав и модулей.
///
/// Петель нет: дом ([homeFor]) всегда пропускается гардом, а редирект на
/// самого себя гасится. Проверено test/route_modules_guard_test.dart.
String? authenticatedRedirect(String loc, AuthUser? user, Clinic? clinic) {
  if (clinicSuspendedFor(user, clinic)) {
    return loc == '/suspended' ? null : '/suspended';
  }
  final modules = clinic?.modules;
  if (loc == '/login' || loc == '/splash' || loc == '/suspended') {
    return homeFor(user, modules);
  }
  // Permission ∧ module guard: navigating to a screen the user may not see or
  // the clinic has disabled (deep link, stale bookmark) sends them home
  // instead of a 403 page.
  final allowed = shellRouteAllowed(loc, user, modules);
  if (allowed == null || allowed) return null;
  final home = homeFor(user, modules);
  // Никогда не редиректим сами в себя: остаёмся на месте вместо цикла.
  return home == loc ? null : home;
}

/// Bridges Riverpod auth state into GoRouter: re-evaluates redirects whenever
/// the auth status changes OR the active clinic doc (name/modules/active)
/// resolves — so a user sitting on a module-disabled route is bounced as soon
/// as the clinic loads, not only on the next manual navigation.
class _RouterNotifier extends ChangeNotifier {
  _RouterNotifier(this._ref) {
    _ref.listen(authControllerProvider, (_, _) => notifyListeners());
    _ref.listen<AsyncValue<Clinic?>>(currentClinicProvider, (prev, next) {
      final user = _ref.read(authControllerProvider).user;
      final was =
          prev != null && clinicSuspendedFor(user, sessionClinicOf(prev));
      final now = clinicSuspendedFor(user, sessionClinicOf(next));
      // Вход в приостановку и выход из неё сбрасывают данные клиники. На
      // входе — чтобы живые подписки (очередь, касса) не висели в памяти и
      // не сыпали отказами правил в журнал ошибок. На выходе — чтобы
      // подписки, успевшие получить отказ, не показывали его после
      // возобновления. Сам документ клиники не сбрасываем: его перезагрузка
      // снова дала бы переход, и так по кругу. Микрозадача — не трогать
      // провайдеры посреди уведомления слушателей.
      if (was != now) Future.microtask(_resetClinicData);
      notifyListeners();
    });
  }

  final Ref _ref;

  void _resetClinicData() {
    for (final p in kClinicScopedProviders) {
      if (identical(p, currentClinicProvider)) continue;
      _ref.invalidate(p);
    }
  }

  String? redirect(BuildContext context, GoRouterState state) {
    final auth = _ref.read(authControllerProvider);
    final loc = state.matchedLocation;

    switch (auth.status) {
      case AuthStatus.unknown:
        return loc == '/splash' ? null : '/splash';
      case AuthStatus.unauthenticated:
        return loc == '/login' ? null : '/login';
      case AuthStatus.authenticated:
        // Документ клиники сессии: null, пока clinics/{id} не загружен —
        // тогда модульный гард не применяется (только права, как раньше),
        // а приостановка не проверяется.
        final clinic = sessionClinicOf(_ref.read(currentClinicProvider));
        return authenticatedRedirect(loc, auth.user, clinic);
    }
  }
}
