import 'dart:async';

import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/navigation/leave_guard.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Гард роутера после смены прав (ТЗ фазы 5, 5.2): подписка на свой
/// профиль сменила права, раздел, где сидит человек, закрылся — гард
/// уводит домой с полосой «Ваши права изменены администратором».
///
/// Чистая `redirectAfterRightsChange` проверена в p5a_own_profile_test.dart;
/// здесь — ПРОВОДКА: кто взводит отметку (слушатель состояния сессии) и кто
/// её снимает (ближайшая проверка гарда). Без неё чистая функция получала
/// бы `rightsChanged: false` всегда, и полоса не появлялась бы никогда.
class _Auth extends AuthController {
  @override
  AuthState build() => const AuthState(AuthStatus.authenticated, _cashier);

  void set(AuthState s) => state = s;
}

const _cashier = AuthUser(
  id: 'k1',
  email: 'k1@clinic.kg',
  fullName: 'Кассир',
  roles: <String>[roleCashier],
  clinicId: 'A',
  permissions: <String>['payments.read', 'payments.create', 'visits.read'],
);

final _guardProvider = Provider<RouterGuardNotifier>(RouterGuardNotifier.new);

/// `onExit` разделов оболочки — та же функция, что ставит `routerProvider`.
final _leaveProvider = Provider<FutureOr<bool> Function(String)>(
  (ref) =>
      (loc) => confirmShellLeave(ref, loc),
);

final _clinic = Clinic(
  id: 'A',
  name: 'Цадмир',
  type: 'hepatology',
  subtitle: '',
  modules: kAllModules.toSet(),
);

Future<(ProviderContainer, RouterGuardNotifier, _Auth)> _setUp() async {
  ClinicScope.current = 'A';
  final c = ProviderContainer(
    overrides: [
      authControllerProvider.overrideWith(_Auth.new),
      currentClinicProvider.overrideWith(
        (ref) => Stream<Clinic?>.value(_clinic),
      ),
    ],
  );
  addTearDown(c.dispose);
  final guard = c.read(_guardProvider);
  await c.read(currentClinicProvider.future);
  return (c, guard, c.read(authControllerProvider.notifier) as _Auth);
}

String? _rights(String? to) =>
    to == null ? null : Uri.parse(to).queryParameters[kRightsChangedParam];

void main() {
  tearDown(ClinicScope.clear);

  test('право на открытый раздел снято — домой с полосой, один раз', () async {
    final (_, guard, auth) = await _setUp();
    expect(guard.redirectFor('/payments'), isNull);
    auth.set(
      AuthState(
        AuthStatus.authenticated,
        _cashier.copyWith(permissions: const <String>['visits.read']),
      ),
    );
    final to = guard.redirectFor('/payments');
    expect(_rights(to), kRightsChangedValue);
    // Отметка — на одну проверку: следующий заход по прямой ссылке уводит
    // домой уже без полосы.
    final again = guard.redirectFor('/payments');
    expect(again, isNotNull);
    expect(_rights(again), isNull);
  });

  test('права сменились, раздел остался открыт — без полосы и потом', () async {
    final (_, guard, auth) = await _setUp();
    auth.set(
      AuthState(
        AuthStatus.authenticated,
        _cashier.copyWith(
          permissions: const <String>[
            'payments.read',
            'payments.create',
            'payments.refund',
            'visits.read',
          ],
        ),
      ),
    );
    expect(guard.redirectFor('/payments'), isNull);
    // Отметку сняла эта проверка. Следующий переход в закрытый раздел
    // (прямая ссылка на «Сотрудников») — обычный уход домой, а не «права
    // изменены»: права менялись, но этот раздел не закрывали.
    final to = guard.redirectFor('/staff');
    expect(to, isNotNull);
    expect(_rights(to), isNull);
  });

  test('вошёл ДРУГОЙ сотрудник без раздела — домой без полосы', () async {
    final (_, guard, auth) = await _setUp();
    auth.set(
      const AuthState(
        AuthStatus.authenticated,
        AuthUser(
          id: 'n2',
          email: 'n2@clinic.kg',
          fullName: 'Медсестра',
          clinicId: 'A',
          permissions: <String>['visits.read'],
        ),
      ),
    );
    final to = guard.redirectFor('/payments');
    expect(to, isNotNull);
    expect(_rights(to), isNull);
  });

  test('должность сменилась, права те же — без полосы', () async {
    final (_, guard, auth) = await _setUp();
    auth.set(
      AuthState(AuthStatus.authenticated, _cashier.copyWith(position: 'ст.')),
    );
    // Права те же — раздел открыт.
    expect(guard.redirectFor('/payments'), isNull);
  });

  test('на входе/заставке смена прав — домой без полосы', () {
    // Отметка смены прав, если уж застала гард на /login или /splash (уход
    // оттуда домой — обычный путь после входа), полосу не ставит: раздел,
    // который «закрылся», человек не открывал.
    final user = _cashier.copyWith(permissions: const <String>['visits.read']);
    for (final loc in ['/login', '/splash']) {
      final to = redirectAfterRightsChange(
        loc,
        user,
        _clinic,
        rightsChanged: true,
      );
      expect(to, isNotNull, reason: loc);
      expect(_rights(to), isNull, reason: loc);
    }
  });

  // Ревью клиента 5а: go_router зовёт onExit и при уходе по редиректу
  // гарда. Раздел с несохранённым вводом спрашивал «Уйти без сохранения?»,
  // человек жал «Отмена» — и оставался в разделе, который права уже
  // закрыли: без полосы (отметку сняла та же проверка гарда), а
  // «Сохранить» отвечало «Недостаточно прав». Как при приостановке
  // клиники: раздел, данные которого правила уже не отдают, покидают без
  // вопроса.
  group('уход из раздела, закрытого сменой прав', () {
    test(
      'чистое решение: закрытый раздел — без вопроса; открытый — спросить',
      () {
        final narrowed = _cashier.copyWith(
          permissions: const <String>['visits.read'],
        );
        expect(leaveWithoutAsking('/payments', narrowed, _clinic), isTrue);
        expect(leaveWithoutAsking('/payments', _cashier, _clinic), isFalse);
        expect(leaveWithoutAsking('/payments', null, _clinic), isTrue);
      },
    );

    testWidgets('несохранённый ввод и «Отмена» — всё равно домой, с полосой', (
      tester,
    ) async {
      ClinicScope.current = 'A';
      final c = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(_Auth.new),
          currentClinicProvider.overrideWith(
            (ref) => Stream<Clinic?>.value(_clinic),
          ),
        ],
      );
      addTearDown(c.dispose);
      final guard = c.read(_guardProvider);
      final leave = c.read(_leaveProvider);
      await tester.runAsync(() => c.read(currentClinicProvider.future));
      // «Уйти без сохранения?» → «Отмена» (как _canLeave при _dirty).
      var asked = 0;
      Future<bool> stay() async {
        asked++;
        return false;
      }

      LeaveGuards.add(stay);
      addTearDown(() => LeaveGuards.remove(stay));
      final router = GoRouter(
        initialLocation: '/payments',
        refreshListenable: guard,
        redirect: guard.redirect,
        routes: [
          GoRoute(
            path: '/payments',
            onExit: (_, s) => leave(s.matchedLocation),
            builder: (_, s) => Text('payments ${s.uri}'),
          ),
          for (final p in ['/reception', '/visits', '/dashboard'])
            GoRoute(path: p, builder: (_, s) => Text('home ${s.uri}')),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('payments'), findsOneWidget);
      // Раздел открыт — уход по меню спрашивает, «Отмена» оставляет.
      router.go('/visits');
      await tester.pumpAndSettle();
      expect(asked, 1);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/payments');

      (c.read(authControllerProvider.notifier) as _Auth).set(
        AuthState(
          AuthStatus.authenticated,
          _cashier.copyWith(permissions: const <String>['visits.read']),
        ),
      );
      await tester.pumpAndSettle();
      final uri = router.routerDelegate.currentConfiguration.uri;
      expect(uri.path, isNot('/payments'));
      expect(uri.queryParameters[kRightsChangedParam], kRightsChangedValue);
      expect(asked, 1, reason: 'закрытый правами раздел — без вопроса');
    });
  });

  testWidgets('оболочка с отметкой гарда показывает полосу', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ClinicScope.current = 'A';
    Widget shell({required bool changed}) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_Auth.new),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(_clinic),
        ),
      ],
      child: MaterialApp(
        home: AppShell(
          location: '/visits',
          rightsChanged: changed,
          child: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpWidget(shell(changed: true));
    await tester.pump();
    expect(find.text(kRightsChangedNoticeText), findsOneWidget);
    await tester.pumpWidget(shell(changed: false));
    await tester.pump();
    expect(find.text(kRightsChangedNoticeText), findsNothing);
  });
}
