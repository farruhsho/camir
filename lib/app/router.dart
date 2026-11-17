import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/widgets/app_shell.dart';
import '../features/analyses/presentation/analyses_screen.dart';
import '../features/analysis_types/presentation/analysis_types_screen.dart';
import '../features/audit/presentation/audit_log_screen.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/auth/domain/auth_user.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/clinics/data/clinics_repository.dart';
import '../features/clinics/presentation/clinics_screen.dart';
import '../features/dashboard/presentation/dashboard_screen.dart';
import '../features/fibroscan/presentation/fibroscan_screen.dart';
import '../features/fibroscan_refs/presentation/fibroscan_refs_screen.dart';
import '../features/inventory/presentation/inventory_screen.dart';
import '../features/followup/presentation/followup_screen.dart';
import '../features/icd/presentation/icd_screen.dart';
import '../features/orders/presentation/orders_screen.dart';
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
import '../features/splash/splash_screen.dart';
import '../features/staff/presentation/my_signature_screen.dart';
import '../features/staff/presentation/staff_screen.dart';
import '../features/payments/presentation/cash_history_screen.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final notifier = _RouterNotifier(ref);
  return GoRouter(
    initialLocation: '/splash',
    refreshListenable: notifier,
    redirect: notifier.redirect,
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(location: state.matchedLocation, child: child),
        routes: [
          GoRoute(
            path: '/dashboard',
            builder: (_, _) => const DashboardScreen(),
          ),
          GoRoute(
            path: '/reception',
            builder: (_, _) => const ReceptionScreen(),
          ),
          GoRoute(path: '/payments', builder: (_, _) => const PaymentsScreen()),
          // История кассы — отдельный маршрут того же модуля: экран кассы
          // показывает только текущий день, а разбор идёт по периоду.
          GoRoute(
            path: '/cash-history',
            builder: (_, _) => const CashHistoryScreen(),
          ),
          GoRoute(path: '/patients', builder: (_, _) => const PatientsScreen()),
          GoRoute(path: '/cabinets', builder: (_, _) => const CabinetsScreen()),
          GoRoute(path: '/notices', builder: (_, _) => const NoticesScreen()),
          GoRoute(path: '/devices', builder: (_, _) => const DevicesScreen()),
          GoRoute(path: '/board', builder: (_, _) => const BoardScreen()),
          GoRoute(path: '/payroll', builder: (_, _) => const PayrollScreen()),
          GoRoute(path: '/debts', builder: (_, _) => const DebtsScreen()),
          GoRoute(path: '/reports', builder: (_, _) => const ReportsScreen()),
          GoRoute(path: '/orders', builder: (_, _) => const OrdersScreen()),
          GoRoute(path: '/followup', builder: (_, _) => const FollowUpScreen()),
          // Фиброскан (эластография печени) и Анализы (лаборатория) — профильные
          // экраны «Цадмир». Гейтинг по правам fibroscan.write / analyses.write
          // через kAppDestinations + redirect.
          GoRoute(
            path: '/fibroscan',
            builder: (_, _) => const FibroscanScreen(),
          ),
          GoRoute(path: '/analyses', builder: (_, _) => const AnalysesScreen()),
          GoRoute(
            path: '/inventory',
            builder: (_, _) => const InventoryScreen(),
          ),
          // Управление персоналом — только супер-админ (гейт staff.manage).
          GoRoute(path: '/staff', builder: (_, _) => const StaffScreen()),
          GoRoute(
            path: '/my-signature',
            builder: (_, _) => const MySignatureScreen(),
          ),
          // Реестр клиник — только платформенный админ (гейт clinics.manage +
          // жёсткая проверка isPlatformAdmin на самом экране).
          GoRoute(path: '/clinics', builder: (_, _) => const ClinicsScreen()),
          // Журнал аудита (audit.read) и справочники (catalog.manage) —
          // Phase-1 экраны. Гейтинг через kAppDestinations + redirect.
          GoRoute(path: '/audit', builder: (_, _) => const AuditLogScreen()),
          GoRoute(
            path: '/analysis-types',
            builder: (_, _) => const AnalysisTypesScreen(),
          ),
          GoRoute(path: '/icd', builder: (_, _) => const IcdScreen()),
          GoRoute(
            path: '/fibroscan-refs',
            builder: (_, _) => const FibroscanRefsScreen(),
          ),
        ],
      ),
    ],
  );
});

/// Role-aware home: the first shell destination this user may see —
/// permissions ∧ clinic modules (kAppDestinations order = priority), i.e. the
/// same list AppShell renders in the nav. [modules] == null (clinic doc not
/// loaded yet) skips the module filter. Falls back to /reception so an account
/// with no nav permissions still lands somewhere harmless.
String homeFor(AuthUser? user, [Set<String>? modules]) {
  final allowed = allowedDestinations(user, modules);
  return allowed.isEmpty ? '/reception' : allowed.first.route;
}

/// Bridges Riverpod auth state into GoRouter: re-evaluates redirects whenever
/// the auth status changes OR the active clinic doc (name/modules) resolves —
/// so a user sitting on a module-disabled route is bounced as soon as the
/// clinic loads, not only on the next manual navigation.
class _RouterNotifier extends ChangeNotifier {
  _RouterNotifier(this._ref) {
    _ref.listen(authControllerProvider, (_, _) => notifyListeners());
    _ref.listen(currentClinicProvider, (_, _) => notifyListeners());
  }

  final Ref _ref;

  String? redirect(BuildContext context, GoRouterState state) {
    final auth = _ref.read(authControllerProvider);
    final loc = state.matchedLocation;

    switch (auth.status) {
      case AuthStatus.unknown:
        return loc == '/splash' ? null : '/splash';
      case AuthStatus.unauthenticated:
        return loc == '/login' ? null : '/login';
      case AuthStatus.authenticated:
        final user = auth.user;
        // Модули активной клиники: null, пока clinics/{id} не загружен —
        // тогда модульный гард не применяется (только права, как раньше).
        final modules = _ref.read(currentClinicProvider).valueOrNull?.modules;
        if (loc == '/login' || loc == '/splash') return homeFor(user, modules);
        // Permission ∧ module guard: navigating to a screen the user may not
        // see or the clinic has disabled (deep link, stale bookmark) sends
        // them home instead of a 403 page.
        for (final d in kAppDestinations) {
          if (loc == d.route || loc.startsWith('${d.route}/')) {
            final allowed =
                d.allowedFor(user) && routeEnabledForModules(d.route, modules);
            if (allowed) return null;
            final home = homeFor(user, modules);
            // Никогда не редиректим сами в себя (пустой набор прав/модулей):
            // остаёмся на месте вместо цикла редиректов.
            return home == loc ? null : home;
          }
        }
        return null;
    }
  }
}
