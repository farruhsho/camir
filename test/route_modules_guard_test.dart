import 'dart:io';

import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож гарда маршрутов: каждый маршрут оболочки знает свой модуль и свои
/// права.
///
/// ЗАЧЕМ ТЕСТ, А НЕ ВНИМАТЕЛЬНОСТЬ. Гард роутера перебирал только пункты меню,
/// и '/cash-history' с '/board' по прямой ссылке открывались без проверки
/// прав и модуля — запись '/cash-history' в карте модулей при этом была и
/// просто не действовала. Половина разделов (долги, отчёты, назначения…) не
/// имела модуля вовсе. Новый маршрут, забытый в карте, снова открылся бы в
/// любой клинике — а узнали бы об этом от клиники, которая его не покупала.
///
/// Маршруты читаются из исходника router.dart: построить сам GoRouter в тесте
/// нельзя (он тянет Firebase), а список, продублированный в тесте руками,
/// забывали бы так же, как карту.
void main() {
  final src = File('lib/app/router.dart').readAsStringSync();
  final shellAt = src.indexOf('ShellRoute(');
  final pathRe = RegExp(r"path:\s*'([^']+)'");
  final topLevel = {
    for (final m in pathRe.allMatches(src.substring(0, shellAt))) m.group(1)!,
  };
  final shell = {
    for (final m in pathRe.allMatches(src.substring(shellAt))) m.group(1)!,
  };

  group('карта маршрутов полна', () {
    test('исходник разобран: маршруты найдены', () {
      // Сторож, который ничего не нашёл, зеленеет на чём угодно.
      expect(shellAt, greaterThan(0));
      expect(shell.length, greaterThan(20));
      expect(topLevel, {'/splash', '/login', '/suspended'});
    });

    test('каждый маршрут оболочки — в kRouteModule или структурный', () {
      final missing = shell
          .where(
            (r) =>
                !kRouteModule.containsKey(r) && !kStructuralRoutes.contains(r),
          )
          .toList();
      expect(
        missing,
        isEmpty,
        reason:
            'Маршрут без модуля открывается в любой клинике. Добавьте его в '
            'kRouteModule (lib/core/widgets/app_shell.dart) или, если он '
            'действительно структурный, в kStructuralRoutes.',
      );
      expect(
        kRouteModule.keys.toSet().intersection(kStructuralRoutes),
        isEmpty,
      );
    });

    test('в картах нет несуществующих маршрутов', () {
      // Переименовали маршрут, а строку в карте забыли — гард молча
      // перестал бы его касаться.
      expect(shell, containsAll(kRouteModule.keys));
      expect(shell, containsAll(kStructuralRoutes));
      expect(shell, containsAll(kOffMenuRoutePermissions.keys));
      expect(shell, containsAll(kAppDestinations.map((d) => d.route)));
    });

    test('у каждого маршрута оболочки есть права: из меню или вне меню', () {
      final menu = kAppDestinations.map((d) => d.route).toSet();
      final missing = shell
          .where(
            (r) =>
                !menu.contains(r) && !kOffMenuRoutePermissions.containsKey(r),
          )
          .toList();
      expect(
        missing,
        isEmpty,
        reason:
            'Маршрут вне меню без записи в kOffMenuRoutePermissions гард '
            'пропускает без проверки прав.',
      );
      expect(menu.intersection(kOffMenuRoutePermissions.keys.toSet()), isEmpty);
    });

    test('каждый модуль карты — из каталога, без устаревшего «catalog»', () {
      for (final e in kRouteModule.entries) {
        expect(kAllModules, contains(e.value), reason: e.key);
      }
      expect(kRouteModule.values, isNot(contains(kModCatalog)));
    });

    test('гард узнаёт каждый маршрут оболочки', () {
      for (final r in shell) {
        expect(shellRouteAllowed(r, null, null), isNotNull, reason: r);
      }
      expect(shellRouteAllowed('/nope', null, null), isNull);
      expect(shellRouteAllowed('/suspended', null, null), isNull);
    });
  });

  group('маршруты вне меню проверяются', () {
    AuthUser user(List<String> perms) =>
        AuthUser(id: 'u', email: 'u@c.kg', fullName: 'С', permissions: perms);
    final all = kAllModules.toSet();

    test('/board — право visits.read и модуль кабинетов', () {
      expect(shellRouteAllowed('/board', user([]), all), isFalse);
      expect(shellRouteAllowed('/board', user(['visits.read']), all), isTrue);
      expect(
        shellRouteAllowed(
          '/board',
          user(['visits.read']),
          all.difference({kModCabinets}),
        ),
        isFalse,
      );
    });

    test('/cash-history — право payments.read и модуль кассы', () {
      expect(shellRouteAllowed('/cash-history', user([]), all), isFalse);
      expect(
        shellRouteAllowed('/cash-history', user(['payments.read']), all),
        isTrue,
      );
      expect(
        shellRouteAllowed(
          '/cash-history',
          user(['payments.read']),
          all.difference({kModPayments}),
        ),
        isFalse,
      );
    });

    test('/finance — право finance.view и модуль «Финансы»', () {
      expect(kRouteModule['/finance'], kModFinance);
      expect(
        shellRouteAllowed('/finance', user(['payments.read']), all),
        isFalse,
      );
      expect(
        shellRouteAllowed('/finance', user(['finance.view']), all),
        isTrue,
      );
      expect(
        shellRouteAllowed(
          '/finance',
          user(['finance.view']),
          all.difference({kModFinance}),
        ),
        isFalse,
      );
    });

    test('/kkm — право kkm.manage и модуль «ККМ» (не «Касса»)', () {
      // Раньше пункт «ККМ» стоял под «Кассой», и клиника без кассового
      // аппарата видела его у каждого кассира.
      expect(kRouteModule['/kkm'], kModKkm);
      expect(shellRouteAllowed('/kkm', user(['payments.read']), all), isFalse);
      expect(shellRouteAllowed('/kkm', user(['kkm.manage']), all), isTrue);
      // Касса есть, «ККМ» нет — маршрута нет.
      expect(
        shellRouteAllowed(
          '/kkm',
          user(['kkm.manage']),
          all.difference({kModKkm}),
        ),
        isFalse,
      );
      // «ККМ» выбрана, но «Кассы» нет — модуль не работает
      // (effectiveModules снимает его), маршрута тоже нет.
      expect(
        shellRouteAllowed(
          '/kkm',
          user(['kkm.manage']),
          effectiveModules(all.difference({kModPayments})),
        ),
        isFalse,
      );
    });

    test('«Выработка» — по payroll.manage, а не по праву дашборда', () {
      // Раньше пункт открывался по dashboard.view, и «просмотр» директора
      // на деле означал проведение выплат.
      expect(
        shellRouteAllowed('/payroll', user(['dashboard.view']), all),
        isFalse,
      );
      expect(
        shellRouteAllowed('/payroll', user(['payroll.manage']), all),
        isTrue,
      );
    });

    test('/my-signature — любому вошедшему при любых модулях', () {
      expect(shellRouteAllowed('/my-signature', user([]), <String>{}), isTrue);
      expect(shellRouteAllowed('/my-signature', null, null), isTrue);
    });
  });

  group('редирект вошедшего: приостановка и отсутствие петель', () {
    AuthUser roleUser(String role) => AuthUser(
      id: role,
      email: 'u@c.kg',
      fullName: role,
      roles: <String>[role],
      permissions: permissionsForRole(role),
    );
    const superUser = AuthUser(
      id: 'super',
      email: 's@c.kg',
      fullName: 'Супер',
      isSuperuser: true,
    );
    const platform = AuthUser(
      id: 'platform',
      email: 'p@c.kg',
      fullName: 'Владелец',
      isSuperuser: true,
      isPlatformAdmin: true,
      permissions: <String>['clinics.manage'],
    );
    const nobody = AuthUser(id: 'n', email: 'n@c.kg', fullName: 'Без прав');

    final users = <AuthUser?>[
      null,
      nobody,
      superUser,
      platform,
      for (final r in kCadmirRoles) roleUser(r),
    ];

    Clinic clinic(Set<String> stored, {bool active = true}) => Clinic(
      id: 'c1',
      name: 'Клиника',
      type: 'hepatology',
      subtitle: '',
      modules: effectiveModules(stored),
      active: active,
    );

    final clinics = <Clinic?>[
      null, // документ клиники ещё не загружен
      clinic(kAllModules.toSet()),
      clinic(clinicTypeFor('ophthalmology').modules),
      clinic(<String>{}), // всё выключено, осталась картотека
      clinic(<String>{kModReception}),
      clinic(kAllModules.toSet(), active: false),
    ];

    final locations = <String>[...shell, '/login', '/splash', '/suspended'];

    test('за один шаг — туда, откуда редиректа уже нет', () {
      for (final u in users) {
        for (final c in clinics) {
          for (final loc in locations) {
            final to = authenticatedRedirect(loc, u, c);
            if (to == null) continue;
            final where = '${u?.id} / ${c?.modules} / $loc → $to';
            expect(to, isNot(loc), reason: where);
            expect(authenticatedRedirect(to, u, c), isNull, reason: where);
          }
        }
      }
    });

    test('сотрудник приостановленной клиники — только на /suspended', () {
      final suspended = clinic(kAllModules.toSet(), active: false);
      for (final u in users.whereType<AuthUser>()) {
        if (u.isPlatformAdmin) continue;
        for (final loc in locations) {
          final to = authenticatedRedirect(loc, u, suspended);
          expect(to ?? loc, '/suspended', reason: '${u.id} с $loc');
        }
      }
    });

    test('владельца платформы приостановка не касается', () {
      final suspended = clinic(kAllModules.toSet(), active: false);
      expect(clinicSuspendedFor(platform, suspended), isFalse);
      expect(authenticatedRedirect('/clinics', platform, suspended), isNull);
      expect(
        authenticatedRedirect('/suspended', platform, suspended),
        isNot('/suspended'),
      );
    });

    test('клиника не загружена — не повод выгонять; активна — назад с '
        '/suspended', () {
      final u = roleUser(roleReception);
      expect(clinicSuspendedFor(u, null), isFalse);
      expect(authenticatedRedirect('/reception', u, null), isNull);
      final back = authenticatedRedirect(
        '/suspended',
        u,
        clinic(kAllModules.toSet()),
      );
      expect(back, isNotNull);
      expect(back, isNot('/suspended'));
    });

    test('модуль выключен — с его раздела домой', () {
      final eye = clinic(clinicTypeFor('ophthalmology').modules);
      expect(authenticatedRedirect('/fibroscan', superUser, eye), isNotNull);
      expect(authenticatedRedirect('/followup', superUser, eye), isNotNull);
      expect(authenticatedRedirect('/notices', superUser, eye), isNotNull);
      expect(authenticatedRedirect('/reception', superUser, eye), isNull);
    });

    test('главный бухгалтер — домой в «Финансы»; без модуля — в «Отчёты», '
        'без петли', () {
      final accountant = roleUser(roleChiefAccountant);
      final all = clinic(kAllModules.toSet());
      expect(homeFor(accountant, all.modules), '/finance');
      expect(authenticatedRedirect('/login', accountant, all), '/finance');
      final noFinance = clinic(kAllModules.toSet().difference({kModFinance}));
      expect(homeFor(accountant, noFinance.modules), '/reports');
      expect(
        authenticatedRedirect('/finance', accountant, noFinance),
        '/reports',
      );
      expect(authenticatedRedirect('/reports', accountant, noFinance), isNull);
    });

    test('кассир и ресепшен по-прежнему начинают с Регистратуры', () {
      final all = clinic(kAllModules.toSet());
      expect(homeFor(roleUser(roleCashier), all.modules), '/reception');
      expect(homeFor(roleUser(roleReception), all.modules), '/reception');
      // ККМ кассиру виден отдельным пунктом — при модуле «ККМ».
      expect(
        allowedDestinations(
          roleUser(roleCashier),
          all.modules,
        ).map((d) => d.route),
        contains('/kkm'),
      );
    });

    test('без модуля «ККМ» пункта «ККМ» нет ни у одной роли, и с /kkm — '
        'домой', () {
      // Так выглядит клиника «Цадмир»: всё включено, кассового аппарата нет.
      final noKkm = clinic(kAllModules.toSet().difference({kModKkm}));
      for (final u in users.whereType<AuthUser>()) {
        expect(
          allowedDestinations(u, noKkm.modules).map((d) => d.route),
          isNot(contains('/kkm')),
          reason: u.id,
        );
      }
      final cashier = roleUser(roleCashier);
      final to = authenticatedRedirect('/kkm', cashier, noKkm);
      expect(to, isNotNull);
      expect(to, isNot('/kkm'));
      // Шаблоны профилей новых клиник — тоже без ККМ.
      final fresh = clinic(clinicTypeFor('hepatology').modules);
      expect(
        allowedDestinations(cashier, fresh.modules).map((d) => d.route),
        isNot(contains('/kkm')),
      );
    });

    test('ни одного раздела — «Моя подпись», а не закрытая Регистратура', () {
      final onlyCards = clinic(<String>{});
      // Касса и долги без картотеки — права только на выключенное.
      const cashier = AuthUser(
        id: 'cash',
        email: 'c@c.kg',
        fullName: 'Кассир',
        permissions: <String>['payments.read', 'payments.create'],
      );
      expect(homeFor(cashier, onlyCards.modules), '/my-signature');
      expect(
        authenticatedRedirect('/payments', cashier, onlyCards),
        '/my-signature',
      );
    });
  });
}
