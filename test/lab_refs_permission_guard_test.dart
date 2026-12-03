import 'dart:io';

import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Право утверждения норм `lab.refs.approve` и пункт «Утверждение норм».
///
/// ЗАЧЕМ СТОРОЖ, А НЕ ВНИМАТЕЛЬНОСТЬ. Во всём клиенте право проверяют через
/// `AuthUser.can`, а он отвечает «да» супер-админу на ЛЮБОЙ код. Право
/// утверждения норм супер-админ флагом не получает (правила проверяют его
/// напрямую, без `is_superuser`). Одно привычное `user.can('lab.refs.approve')`
/// в новом экране — и администратор клиники видит кнопку «Утвердить», а
/// правила отказывают ему в каждой версии; хуже — если однажды ослабят и
/// правила. Поэтому сторож сам находит такие проверки в `lib`.
void main() {
  group('каталог', () {
    test('право явное, назначаемое и подписано контрактом', () {
      expect(kExplicitOnlyPermissions, <String>{'lab.refs.approve'});
      for (final c in kExplicitOnlyPermissions) {
        expect(kAssignablePermissions, contains(c));
      }
      expect(
        kPermissionLabels['lab.refs.approve'],
        'Утверждение референсных значений (норм)',
      );
    });

    test('«Заведующий лабораторией» — ровно набор фазы 2 (L4)', () {
      expect(roleLabHead, 'Заведующий лабораторией');
      expect(kCadmirRoles, contains(roleLabHead));
      expect(kRoleChoices[roleLabHead], roleLabHead);
      expect(permissionsForRole(roleLabHead).toSet(), <String>{
        'analyses.read',
        'analyses.write',
        'patients.read',
        'visits.read',
        'catalog.manage',
        'lab.refs.approve',
        'inventory.read',
        'inventory.write_off',
      });
      // Проверка и утверждение результатов — фаза 3, вместе с правилами.
      expect(
        permissionsForRole(roleLabHead),
        isNot(contains('analyses.verify')),
      );
      expect(
        permissionsForRole(roleLabHead),
        isNot(contains('analyses.approve')),
      );
      expect(isSuperRole(roleLabHead), isFalse);
    });

    test('утверждает нормы ТОЛЬКО заведующий лабораторией', () {
      final holders = <String>{
        for (final e in kRolePermissions.entries)
          if (e.value.contains('lab.refs.approve')) e.key,
      };
      expect(holders, <String>{roleLabHead});
      // У супер-админа прав в каталоге нет — флаг ему этого права не даст.
      expect(permissionsForRole(roleSuperadmin), isEmpty);
    });

    test('без денег: заведующий не принимает оплату и не видит кассу', () {
      final p = permissionsForRole(roleLabHead).toSet();
      for (final m in <String>[
        'payments.read',
        'payments.create',
        'payments.refund',
        'cash.override',
        'dashboard.view',
        'finance.view',
      ]) {
        expect(p, isNot(contains(m)), reason: m);
      }
    });
  });

  group('hasExplicitPermission', () {
    test('супер-админ БЕЗ кода — нет (can сказал бы «да»)', () {
      expect(_super.can('lab.refs.approve'), isTrue);
      expect(hasExplicitPermission(_super, 'lab.refs.approve'), isFalse);
    });

    test(
      'супер-админ с явным кодом — да; заведующий — да; нет входа — нет',
      () {
        expect(
          hasExplicitPermission(_superWithCode, 'lab.refs.approve'),
          isTrue,
        );
        expect(hasExplicitPermission(_labHead, 'lab.refs.approve'), isTrue);
        expect(hasExplicitPermission(null, 'lab.refs.approve'), isFalse);
        expect(hasExplicitPermission(_platform, 'lab.refs.approve'), isFalse);
      },
    );
  });

  group('пункт меню «Утверждение норм»', () {
    final ibnSina = _clinic(kAllModules.toSet());
    final noModule = _clinic(kAllModules.toSet().difference({kModLabWorkflow}));
    final noLab = _clinic(kAllModules.toSet().difference({kModAnalyses}));

    List<String> menu(AuthUser? u, Clinic? c) =>
        allowedDestinations(u, c?.modules).map((d) => d.route).toList();

    test('заведующий лабораторией в клинике с модулем — видит', () {
      expect(menu(_labHead, ibnSina), contains('/lab-refs'));
      expect(authenticatedRedirect('/lab-refs', _labHead, ibnSina), isNull);
    });

    test('супер-админ без явного кода — НЕ видит, прямая ссылка — домой', () {
      expect(menu(_super, ibnSina), isNot(contains('/lab-refs')));
      final to = authenticatedRedirect('/lab-refs', _super, ibnSina);
      expect(to, isNotNull);
      expect(to, isNot('/lab-refs'));
    });

    test('супер-админ с явным кодом — видит', () {
      expect(menu(_superWithCode, ibnSina), contains('/lab-refs'));
    });

    test('владелец платформы — не видит (модули его не освобождают)', () {
      expect(menu(_platform, ibnSina), isNot(contains('/lab-refs')));
    });

    test('модуль выключен — не видит никто', () {
      for (final u in _everyone) {
        expect(menu(u, noModule), isNot(contains('/lab-refs')), reason: u.id);
      }
      expect(authenticatedRedirect('/lab-refs', _labHead, noModule), isNotNull);
    });

    test('модуль выбран, но «Лаборатории» нет — не видит никто', () {
      for (final u in _everyone) {
        expect(menu(u, noLab), isNot(contains('/lab-refs')), reason: u.id);
      }
    });

    test('клиника ещё не загружена — пункта нет и у заведующего', () {
      // Прочие пункты в это время показываются (без мигания меню); этот —
      // нет: у «Цадмир» он не должен мелькнуть ни на миг.
      expect(menu(_labHead, null), isNot(contains('/lab-refs')));
      expect(menu(_labHead, null), contains('/analyses'));
      expect(authenticatedRedirect('/lab-refs', _labHead, null), isNotNull);
    });

    test('«Цадмир (основная)»: пункта нет ни у одной роли', () {
      final cadmir = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'name': 'Цадмир (основная)',
        'modules_v': 2,
        'modules': <String>[
          for (final k in kAllModules)
            if (k != kModLabWorkflow && k != kModLabReception && k != kModKkm)
              k,
        ],
      });
      for (final u in _everyone) {
        expect(menu(u, cadmir), isNot(contains('/lab-refs')), reason: u.id);
      }
    });

    test(
      'заведующий лабораторией начинает с «Анализов», не с Регистратуры',
      () {
        expect(homeFor(_labHead, ibnSina.modules), '/analyses');
        expect(authenticatedRedirect('/login', _labHead, ibnSina), '/analyses');
      },
    );
  });

  group('сторож: явное право не проверяют через can', () {
    test('в lib нет .can(<явное право>)', () {
      final found = <String>[];
      final files = _dartFiles().toList();
      // Константы со значением явного кода (kLabRefsApprovePermission):
      // первая версия сторожа искала только строковый литерал и молчала на
      // user.can(kLabRefsApprovePermission) — проверено поломкой.
      final names = explicitPermissionConstants(
        files.map((f) => f.readAsStringSync()).join('\n'),
      );
      expect(
        names,
        contains('kLabRefsApprovePermission'),
        reason: 'сторож не видит константу права — разбор сломан',
      );
      for (final f in files) {
        for (final hit in explicitCanCalls(
          f.readAsStringSync(),
          names: names,
        )) {
          found.add('${f.path}: $hit');
        }
      }
      expect(
        found,
        isEmpty,
        reason:
            'Право из kExplicitOnlyPermissions проверено через AuthUser.can — '
            'супер-админ получил бы его флагом. Используйте '
            'hasExplicitPermission (lib/core/auth/role_catalog.dart).',
      );
    });

    test('сторож видит то, что охраняет', () {
      expect(
        explicitCanCalls("if (user.can('lab.refs.approve')) {"),
        hasLength(1),
      );
      expect(
        explicitCanCalls('u?.can("lab.refs.approve") ?? false'),
        hasLength(1),
      );
      expect(
        explicitCanCalls("ref.read(x).user!.can(\n  'lab.refs.approve',\n)"),
        hasLength(1),
      );
      expect(explicitCanCalls("user.can('catalog.manage')"), isEmpty);
      expect(
        explicitCanCalls("hasExplicitPermission(user, 'lab.refs.approve')"),
        isEmpty,
      );
      // Через константу — тоже вызов can с явным правом.
      final names = explicitPermissionConstants(
        "const String kLabRefsApprovePermission = 'lab.refs.approve';\n"
        "const kOther = 'catalog.manage';",
      );
      expect(names, <String>{'kLabRefsApprovePermission'});
      expect(
        explicitCanCalls(
          'if (user.can(kLabRefsApprovePermission)) {}',
          names: names,
        ),
        hasLength(1),
      );
      expect(
        explicitCanCalls(
          'u?.can(\n  repo.kLabRefsApprovePermission,\n) ?? false',
          names: names,
        ),
        hasLength(1),
      );
      expect(
        explicitCanCalls(
          'hasExplicitPermission(user, kLabRefsApprovePermission)',
          names: names,
        ),
        isEmpty,
      );
      expect(explicitCanCalls('user.can(kOther)', names: names), isEmpty);
    });

    test('пункт меню с явным правом стоит с explicitOnly', () {
      expect(explicitMenuProblems(kAppDestinations), isEmpty);
      // Пункта вне меню с явным правом нет: kOffMenuRoutePermissions
      // проверяется через can.
      for (final e in kOffMenuRoutePermissions.entries) {
        expect(
          e.value.toSet().intersection(kExplicitOnlyPermissions),
          isEmpty,
          reason: e.key,
        );
      }
    });

    test('сторож меню видит то, что охраняет', () {
      const spoiled = AppDestination(
        Icons.verified,
        Icons.verified,
        'Утверждение норм',
        '/lab-refs',
        permissions: ['lab.refs.approve'],
      );
      expect(explicitMenuProblems(const <AppDestination>[spoiled]), [
        '/lab-refs',
      ]);
      // Без флага пункт открылся бы супер-админу — то, от чего сторож.
      expect(spoiled.allowedFor(_super), isTrue);
    });
  });
}

/// Имена констант, чьё значение — код из [kExplicitOnlyPermissions]
/// (`const String kLabRefsApprovePermission = 'lab.refs.approve';`).
Set<String> explicitPermissionConstants(String src) => <String>{
  for (final code in kExplicitOnlyPermissions)
    for (final m in RegExp(
      r'''(?:const|final)\s+(?:String\s+)?(\w+)\s*=\s*['"]''' +
          RegExp.escape(code) +
          r'''['"]''',
    ).allMatches(src))
      m.group(1)!,
};

/// Вызовы `.can(…)` с кодом из [kExplicitOnlyPermissions] в тексте [src] —
/// литералом или константой из [names] (см. [explicitPermissionConstants]).
List<String> explicitCanCalls(
  String src, {
  Set<String> names = const <String>{},
}) {
  final out = <String>[];
  for (final name in names) {
    final re = RegExp(
      r'\.can\(\s*(?:\w+\.)?' + RegExp.escape(name) + r'\b',
      multiLine: true,
    );
    for (final m in re.allMatches(src)) {
      out.add(m.group(0)!.replaceAll(RegExp(r'\s+'), ' '));
    }
  }
  for (final code in kExplicitOnlyPermissions) {
    final re = RegExp(
      r'''\.can\(\s*['"]''' + RegExp.escape(code) + r'''['"]''',
      multiLine: true,
    );
    for (final m in re.allMatches(src)) {
      out.add(m.group(0)!.replaceAll(RegExp(r'\s+'), ' '));
    }
  }
  return out;
}

/// Маршруты пунктов меню с явным правом, но без `explicitOnly`.
List<String> explicitMenuProblems(List<AppDestination> destinations) => [
  for (final d in destinations)
    if (!d.explicitOnly && d.permissions.any(kExplicitOnlyPermissions.contains))
      d.route,
];

Iterable<File> _dartFiles() sync* {
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart')) yield e;
  }
}

Clinic _clinic(Set<String> stored) => Clinic(
  id: 'c1',
  name: 'Ибн Сина',
  type: 'general',
  subtitle: '',
  modules: effectiveModules(stored),
);

const _super = AuthUser(
  id: 'super',
  email: 's@c.kg',
  fullName: 'Супер',
  isSuperuser: true,
);

const _superWithCode = AuthUser(
  id: 'super2',
  email: 's2@c.kg',
  fullName: 'Супер с правом',
  isSuperuser: true,
  permissions: <String>['lab.refs.approve'],
);

const _platform = AuthUser(
  id: 'platform',
  email: 'p@c.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  permissions: <String>['clinics.manage'],
);

final _labHead = AuthUser(
  id: 'head',
  email: 'h@c.kg',
  fullName: 'Заведующая',
  roles: const <String>[roleLabHead],
  permissions: permissionsForRole(roleLabHead),
);

final List<AuthUser> _everyone = <AuthUser>[
  _super,
  _superWithCode,
  _platform,
  for (final r in kCadmirRoles)
    AuthUser(
      id: r,
      email: 'r@c.kg',
      fullName: r,
      roles: <String>[r],
      permissions: permissionsForRole(r),
    ),
];
