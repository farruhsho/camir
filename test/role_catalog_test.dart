import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Каталог ролей', () {
    test('мастер-список прав = объединение всех ролей', () {
      final fromRoles = <String>{
        for (final perms in kRolePermissions.values) ...perms,
      };
      expect(kAssignablePermissions.toSet(), fromRoles);
      expect(
        kAssignablePermissions.length,
        kAssignablePermissions.toSet().length,
        reason: 'в мастер-списке не должно быть дублей',
      );
    });

    test('у каждого назначаемого права есть русская подпись', () {
      for (final code in kAssignablePermissions) {
        expect(
          kPermissionLabels[code],
          isNotNull,
          reason: 'нет подписи для права $code',
        );
      }
    });

    test('каждая роль из kCadmirRoles есть в выпадашке и в правах', () {
      for (final role in kCadmirRoles) {
        expect(kRolePermissions.containsKey(role), isTrue, reason: role);
        expect(kRoleChoices.containsKey(role), isTrue, reason: role);
      }
    });

    test('staff.manage не входит ни в одну роль', () {
      for (final entry in kRolePermissions.entries) {
        expect(
          entry.value.contains('staff.manage'),
          isFalse,
          reason: 'роль ${entry.key} не должна управлять персоналом',
        );
      }
    });
  });

  group('Роль «Директор» — управленческий доступ без права ввода', () {
    late final List<String> perms = permissionsForRole(roleDirector);

    test('видит дашборд и журнал аудита', () {
      expect(perms, contains('dashboard.view'));
      expect(perms, contains('audit.read'));
    });

    test('не проводит деньги и не правит медзаписи и справочники', () {
      for (final forbidden in <String>[
        'payments.create',
        'payments.refund',
        'analyses.write',
        'fibroscan.write',
        'catalog.manage',
        'inventory.manage',
        'inventory.write_off',
        'patients.create',
        'patients.update',
        'visits.create',
        'visits.update',
        'services.manage',
      ]) {
        expect(perms, isNot(contains(forbidden)), reason: forbidden);
      }
    });

    test('все права директора — только на чтение', () {
      for (final p in perms) {
        // `.read` — чтение коллекции, `.view` — доступ к экрану, который сам
        // ничего не пишет (дашборд, recall-лист). Всё остальное директору не
        // положено: он смотрит цифры, а не вводит данные.
        expect(
          p.endsWith('.read') || p.endsWith('.view'),
          isTrue,
          reason: 'право $p не является правом чтения',
        );
      }
    });

    test('не является супер-админской ролью', () {
      expect(isSuperRole(roleDirector), isFalse);
    });
  });

  group('Роль «Ресепшен»', () {
    test('НЕ получает dashboard.view — это директорский экран', () {
      expect(
        permissionsForRole(roleReception),
        isNot(contains('dashboard.view')),
      );
    });
  });

  group('Разделение обязанностей между узкими ролями', () {
    /// Роли под конкретное рабочее место — в отличие от совмещённого
    /// «Ресепшена», который намеренно держит всё.
    const narrow = <String>[
      roleRegistrar,
      roleCashier,
      roleLabTech,
      roleDoctor,
      roleNurse,
      roleStorekeeper,
    ];

    test('ни одна узкая роль не читает журнал аудита', () {
      for (final r in narrow) {
        expect(permissionsForRole(r), isNot(contains('audit.read')), reason: r);
      }
    });

    test('ни одна узкая роль не правит справочники и прайс', () {
      for (final r in narrow) {
        expect(
          permissionsForRole(r),
          isNot(contains('catalog.manage')),
          reason: r,
        );
        expect(
          permissionsForRole(r),
          isNot(contains('services.manage')),
          reason: r,
        );
      }
    });

    test('деньги отделены от медданных', () {
      final cashier = permissionsForRole(roleCashier);
      expect(cashier, contains('payments.create'));
      // Кассир не вводит и не правит медицинские записи.
      for (final p in <String>[
        'analyses.write',
        'fibroscan.write',
        'patients.create',
        'patients.update',
      ]) {
        expect(cashier, isNot(contains(p)), reason: p);
      }
      // И наоборот: те, кто ведёт медданные, не проводят деньги.
      for (final r in <String>[roleLabTech, roleDoctor, roleNurse]) {
        expect(
          permissionsForRole(r),
          isNot(contains('payments.create')),
          reason: r,
        );
        expect(
          permissionsForRole(r),
          isNot(contains('payments.refund')),
          reason: r,
        );
      }
    });

    test('регистратор заводит приёмы, но не принимает оплату', () {
      final reg = permissionsForRole(roleRegistrar);
      expect(reg, contains('visits.create'));
      expect(reg, contains('patients.create'));
      expect(reg, isNot(contains('payments.create')));
      expect(reg, isNot(contains('payments.refund')));
    });

    test('кладовщик не видит медданные пациентов', () {
      final st = permissionsForRole(roleStorekeeper);
      for (final p in <String>[
        'patients.read',
        'analyses.read',
        'fibroscan.read',
      ]) {
        expect(st, isNot(contains(p)), reason: p);
      }
      expect(st, contains('inventory.manage'));
    });

    test('медсестра списывает расходники, но не ведёт номенклатуру', () {
      final n = permissionsForRole(roleNurse);
      expect(n, contains('inventory.write_off'));
      expect(n, isNot(contains('inventory.manage')));
    });

    test('каждая узкая роль непуста и попадает хотя бы на один экран', () {
      for (final r in narrow) {
        expect(permissionsForRole(r), isNotEmpty, reason: r);
      }
    });
  });
}
