import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter_test/flutter_test.dart';

/// Права, которыми видны или двигаются деньги клиники: касса, долги,
/// выработка, дашборд и отчёты с выручкой, финансовая аналитика.
const Set<String> _moneyPermissions = <String>{
  'payments.read',
  'payments.create',
  'payments.refund',
  'payments.discount',
  'dashboard.view',
  'reports.view',
  ...kFinancePermissions,
};

/// Права ввода и правки медицинских записей.
const Set<String> _medicalWrite = <String>{
  'analyses.write',
  'fibroscan.write',
  'encounters.write',
  'orders.write',
  'catalog.manage',
};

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

    test('у каждой роли права только из каталога и без повторов', () {
      // Опечатка в коде права («payments.crete») не ловится ничем, кроме
      // этого: правила такого кода не знают и молча отказывают, а экран
      // показывает кнопку — сотрудник читает «Недостаточно прав».
      for (final entry in kRolePermissions.entries) {
        for (final p in entry.value) {
          expect(
            kAssignablePermissions,
            contains(p),
            reason: 'роль ${entry.key}: права $p нет в kAssignablePermissions',
          );
        }
        expect(
          entry.value.length,
          entry.value.toSet().length,
          reason: 'роль ${entry.key}: повтор права',
        );
      }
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

    test('финансовые права — в мастер-списке и подписаны', () {
      expect(kFinancePermissions.toSet(), <String>{
        'finance.view',
        'finance.export',
        'cash.adjust',
        'cash.override',
        'payroll.manage',
        'kkm.manage',
      });
      for (final p in kFinancePermissions) {
        expect(kAssignablePermissions, contains(p), reason: p);
        expect(kPermissionLabels[p], isNotNull, reason: p);
      }
    });

    test('каждая роль из kCadmirRoles есть в выпадашке и в правах', () {
      for (final role in kCadmirRoles) {
        expect(kRolePermissions.containsKey(role), isTrue, reason: role);
        expect(kRoleChoices.containsKey(role), isTrue, reason: role);
      }
      // И обратно: роль в карте прав, которой нет в списке ролей, нельзя
      // назначить — её права мертвы.
      expect(kRolePermissions.keys.toSet(), kCadmirRoles.toSet());
    });

    // Фаза 5д (PHASE5_TZ 3.5): раньше здесь стояло «staff.manage не входит
    // ни в одну роль». Теперь он — и settings.manage — ровно в одной роли,
    // «Управляющий клиникой»; ни одна рабочая роль их «попутно» не даёт.
    test(
      'staff.manage и settings.manage — только у «Управляющего клиникой»',
      () {
        for (final code in <String>['staff.manage', 'settings.manage']) {
          final holders = <String>{
            for (final entry in kRolePermissions.entries)
              if (entry.value.contains(code)) entry.key,
          };
          expect(holders, <String>{roleClinicManager}, reason: code);
        }
      },
    );
  });

  group('Роль «Директор» — владелец клиники', () {
    late final List<String> perms = permissionsForRole(roleDirector);

    test('видит дашборд, журнал аудита и финансы', () {
      expect(perms, contains('dashboard.view'));
      expect(perms, contains('audit.read'));
      expect(perms, contains('finance.view'));
      expect(perms, contains('finance.export'));
    });

    test('выплаты процента — правом payroll.manage, а не дашбордом', () {
      // Раньше выплату директору давал `dashboard.view`: право с именем
      // «просмотр» означало запись денег.
      expect(perms, contains('payroll.manage'));
    });

    test('ведёт управленческие финансовые операции', () {
      for (final p in <String>['cash.adjust', 'cash.override', 'kkm.manage']) {
        expect(perms, contains(p), reason: p);
      }
    });

    test('владелец ведёт и кассу: оплата, возврат, скидка (решение D-1)', () {
      // РАНЬШЕ здесь стоял запрет: «не стоит за кассой». Из-за него
      // cash.override у директора работал только на выплате процента —
      // принять оплату или оформить возврат при закрытой кассе он не мог,
      // хотя именно ради таких случаев исключение ему и выдано. Владелец
      // клиники распоряжается финансами целиком.
      for (final p in <String>[
        'payments.read',
        'payments.create',
        'payments.refund',
        'payments.discount',
      ]) {
        expect(perms, contains(p), reason: p);
      }
    });

    test('не правит медзаписи, справочники и стойку', () {
      for (final forbidden in <String>[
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

    test('пишет только управленческие финансовые операции', () {
      // Честная замена прежнего «все права директора — только на чтение»:
      // тот тест проверял окончание имени права и зеленел, пока
      // `dashboard.view` открывал директору выплаты. Здесь — явный перечень
      // того, что директор МЕНЯЕТ; новое право записи у директора должно
      // появиться в нём осознанно.
      const managementWrites = <String>{
        'finance.export',
        'cash.adjust',
        'cash.override',
        'payroll.manage',
        'kkm.manage',
        // Касса владельца (решение D-1).
        'payments.create',
        'payments.refund',
        'payments.discount',
      };
      for (final p in perms) {
        expect(
          p.endsWith('.read') ||
              p.endsWith('.view') ||
              managementWrites.contains(p),
          isTrue,
          reason: 'право $p — запись вне перечня управленческих операций',
        );
      }
    });

    test('не является супер-админской ролью', () {
      expect(isSuperRole(roleDirector), isFalse);
    });
  });

  group('Роль «Главный бухгалтер»', () {
    late final List<String> perms = permissionsForRole(roleChiefAccountant);

    test('обзор, отчёты, выгрузки, журнал, корректировки, выплаты, ККМ', () {
      for (final p in <String>[
        'finance.view',
        'finance.export',
        'reports.view',
        'audit.read',
        'payments.read',
        'cash.adjust',
        'payroll.manage',
        'kkm.manage',
      ]) {
        expect(perms, contains(p), reason: p);
      }
    });

    test('не принимает деньги и не обходит замок смены', () {
      // Кто исправляет остаток, тот сам в кассу не приносит: иначе
      // корректировка — способ скрыть свою недостачу.
      for (final p in <String>[
        'payments.create',
        'payments.refund',
        'payments.discount',
        'cash.override',
      ]) {
        expect(perms, isNot(contains(p)), reason: p);
      }
    });

    test('не вводит медданные и не заводит пациентов', () {
      for (final p in <String>[
        ..._medicalWrite,
        'patients.create',
        'patients.update',
        'visits.create',
        'visits.update',
        'inventory.manage',
        'inventory.write_off',
        'services.manage',
      ]) {
        expect(perms, isNot(contains(p)), reason: p);
      }
    });

    test('без дашборда: его медицинские секции бухгалтеру закрыты', () {
      expect(perms, isNot(contains('dashboard.view')));
    });

    test('не является супер-админской ролью', () {
      expect(isSuperRole(roleChiefAccountant), isFalse);
    });
  });

  group('Роль «Администратор»', () {
    late final List<String> perms = permissionsForRole(roleAdministrator);

    test('касса, исключение «без смены», приём, ККМ, отчёты кассы', () {
      for (final p in <String>[
        'payments.read',
        'payments.create',
        'payments.refund',
        'cash.override',
        'kkm.manage',
        'reports.view',
        'visits.create',
        'visits.read',
        'visits.update',
        'patients.read',
        'patients.create',
        'patients.update',
      ]) {
        expect(perms, contains(p), reason: p);
      }
    });

    test('умеет всё, что регистратор и кассир', () {
      // Старший фронт-офиса подменяет любого из них — иначе в день, когда
      // кассира нет, оплату приёма проводить некому.
      expect(perms, containsAll(permissionsForRole(roleRegistrar)));
      expect(perms, containsAll(permissionsForRole(roleCashier)));
    });

    test('не корректирует остаток, не выплачивает процент, без аналитики', () {
      for (final p in <String>[
        'cash.adjust',
        'payroll.manage',
        'finance.view',
        'finance.export',
        'dashboard.view',
        'audit.read',
        'services.manage',
        'catalog.manage',
      ]) {
        expect(perms, isNot(contains(p)), reason: p);
      }
    });

    test('не является супер-админской ролью', () {
      // «Администратор клиники» в ClinicsRepository.createClinicAdmin — это
      // Супер-админ; роль «Администратор» с ним не совпадает.
      expect(isSuperRole(roleAdministrator), isFalse);
    });
  });

  group('Финансы: разделение обязанностей', () {
    test('принимает деньги и корректирует остаток сразу только владелец', () {
      // Принявший деньги не исправляет итог своей же кассы — иначе
      // корректировка становится способом скрыть свою недостачу. Исключение
      // одно и осознанное: Директор — владелец клиники (решение D-1), ему
      // финансы доступны целиком, и прятать недостачу ему не от кого.
      // Супер-админ — вне каталога (флаг isSuperuser), его здесь нет.
      final both = <String>{
        for (final entry in kRolePermissions.entries)
          if (entry.value.contains('payments.create') &&
              entry.value.contains('cash.adjust'))
            entry.key,
      };
      expect(both, <String>{roleDirector});
    });

    test('главный бухгалтер корректирует, но денег не принимает', () {
      // Разделение обязанностей после D-1 держится на бухгалтере: он
      // исправляет остаток кассы и потому сам в неё не приносит.
      final acc = permissionsForRole(roleChiefAccountant);
      expect(acc, contains('cash.adjust'));
      for (final p in <String>[
        'payments.create',
        'payments.refund',
        'payments.discount',
        'cash.override',
      ]) {
        expect(acc, isNot(contains(p)), reason: p);
      }
    });

    test('обходить замок смены могут только директор и администратор', () {
      final holders = <String>{
        for (final entry in kRolePermissions.entries)
          if (entry.value.contains('cash.override')) entry.key,
      };
      expect(holders, <String>{roleDirector, roleAdministrator});
    });

    test('выплаты процента — директор и главный бухгалтер', () {
      final holders = <String>{
        for (final entry in kRolePermissions.entries)
          if (entry.value.contains('payroll.manage')) entry.key,
      };
      // Фаза 5д: и «Управляющий клиникой» (вся операционка клиники, кроме
      // явных кодов утверждения и исключений кассы, PHASE5_TZ 3.5).
      expect(holders, <String>{
        roleDirector,
        roleChiefAccountant,
        roleClinicManager,
      });
    });

    test('ККМ ведут те, кто стоит у кассы, и контроль', () {
      for (final r in <String>[
        roleCashier,
        roleReception,
        roleAdministrator,
        roleChiefAccountant,
        roleDirector,
      ]) {
        expect(permissionsForRole(r), contains('kkm.manage'), reason: r);
      }
    });

    test('врач, лаборант, медсестра, кладовщик — без единого финансового '
        'права', () {
      for (final r in <String>[
        roleDoctor,
        roleLabTech,
        roleNurse,
        roleStorekeeper,
      ]) {
        final leaked = permissionsForRole(
          r,
        ).toSet().intersection(_moneyPermissions);
        expect(leaked, isEmpty, reason: '$r: $leaked');
      }
    });

    test('кассир и ресепшен — без аналитики, корректировок и выплат', () {
      for (final r in <String>[roleCashier, roleReception]) {
        for (final p in <String>[
          'finance.view',
          'finance.export',
          'cash.adjust',
          'cash.override',
          'payroll.manage',
        ]) {
          expect(permissionsForRole(r), isNot(contains(p)), reason: '$r $p');
        }
      }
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

  group('Фаза 5д: новые роли каталога (PHASE5_TZ 3.5)', () {
    test('обе роли — в каталоге, в конце, перед «Супер-админом»; старые '
        'роли и их порядок не тронуты', () {
      final n = kCadmirRoles.length;
      expect(kCadmirRoles[n - 1], roleSuperadmin);
      expect(kCadmirRoles[n - 2], roleClinicManager);
      expect(kCadmirRoles[n - 3], roleExecutiveViewer);
      expect(roleExecutiveViewer, 'Руководитель (просмотр)');
      expect(roleClinicManager, 'Управляющий клиникой');
    });

    test('«Руководитель (просмотр)» — подмножество кодов Директора, только '
        'чтение, без attachments.read', () {
      final viewer = permissionsForRole(roleExecutiveViewer).toSet();
      final director = permissionsForRole(roleDirector).toSet();
      expect(
        director.containsAll(viewer),
        isTrue,
        reason: '${viewer.difference(director)}',
      );
      expect(viewer, isNot(contains('attachments.read')));
      expect(viewer, contains('orders.read'));
      const write = <String>{
        'patients.create',
        'patients.update',
        'visits.create',
        'visits.update',
        'orders.write',
        'encounters.write',
        'analyses.write',
        'fibroscan.write',
        'attachments.write',
        'inventory.manage',
        'inventory.write_off',
        'payments.create',
        'payments.refund',
        'payments.discount',
        'services.manage',
        'catalog.manage',
        'cash.adjust',
        'cash.override',
        'payroll.manage',
        'kkm.manage',
        'staff.manage',
        'settings.manage',
        'analyses.verify',
        'analyses.approve',
        'lab.refs.approve',
      };
      expect(viewer.intersection(write), isEmpty);
      expect(viewer, hasLength(15));
    });

    test('«Управляющий клиникой» = мастер-список без явных кодов '
        'утверждения и исключений кассы', () {
      final mgr = permissionsForRole(roleClinicManager).toSet();
      final expected = kAssignablePermissions.toSet().difference(<String>{
        'lab.refs.approve',
        'analyses.verify',
        'analyses.approve',
        'cash.adjust',
        'cash.override',
      });
      expect(mgr, expected);
      // Запрещённые управляющему коды (managerForbidden) он не держит —
      // кроме своих staff.manage и settings.manage.
      expect(mgr.intersection(kManagerForbiddenPermissions.toSet()), <String>{
        'staff.manage',
        'settings.manage',
      });
    });

    test(
      'ни одно имя роли не продолжает другое (метки разбора по префиксу)',
      () {
        for (final a in kCadmirRoles) {
          for (final b in kCadmirRoles) {
            if (a == b) continue;
            expect(b.startsWith(a), isFalse, reason: '«$b» начинается с «$a»');
          }
        }
      },
    );

    test('новые роли — в выборе роли и не «Администратор»', () {
      expect(roleClinicManager.contains('Администратор'), isFalse);
      expect(
        kRoleChoices.keys,
        containsAll(<String>[roleExecutiveViewer, roleClinicManager]),
      );
    });

    test('пары конфликтов — из мастер-списка, без повторов', () {
      final seen = <String>{};
      for (final (a, b) in kRoleConflictPairs) {
        expect(kAssignablePermissions, contains(a));
        expect(kAssignablePermissions, contains(b));
        expect(a, isNot(b));
        expect(seen.add('$a|$b') && seen.add('$b|$a'), isTrue);
      }
    });
  });
}
