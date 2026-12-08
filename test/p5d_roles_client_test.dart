import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/permission_matrix.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/audit/data/audit_writer.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinic_settings/data/clinic_settings_repository.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinic_settings/presentation/clinic_settings_screen.dart';
import 'package:cadmir/features/staff/data/clinic_roles_repository.dart';
import 'package:cadmir/features/staff/data/staff_change.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/clinic_roles.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/domain/staff_rights.dart';
import 'package:cadmir/features/staff/presentation/staff_roles_ui.dart';
import 'package:cadmir/features/staff/presentation/staff_screen.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фаза 5д «Ибн Сина», клиент (docs/ibn_sina/PHASE5_TZ.md 3.4–3.7, 4.5,
/// 5.3, 5.8, 7 «5д — готово, когда»): управляющий клиникой, роли клиники,
/// матрица, несколько ролей, разнос правки роли, настройки с журналом.

/// Сбор записей пакета вместо Firestore.
class _Sink implements AuditWriteSink {
  final writes =
      <({String op, String col, String id, Map<String, dynamic> data})>[];

  @override
  void set(String collection, String id, Map<String, dynamic> data) =>
      writes.add((op: 'set', col: collection, id: id, data: data));

  @override
  void update(String collection, String id, Map<String, dynamic> data) =>
      writes.add((op: 'update', col: collection, id: id, data: data));
}

/// Ключи документа роли, которые принимают правила (`roleDocOk`).
const Set<String> _roleKeys = <String>{
  'clinic_id',
  'key',
  'name',
  'permissions',
  'base_role',
  'archived',
  'change_id',
  'created_by',
  'created_at',
  'updated_by',
  'updated_at',
};

StaffMember _m(
  String uid, {
  String role = '',
  List<String>? perms,
  List<String>? roleIds,
  bool superuser = false,
  bool platform = false,
  bool disabled = false,
  String clinic = 'c1',
  String? disabledKind,
  bool? blockedBySuper,
}) => StaffMember(
  uid: uid,
  email: '$uid@clinic.kg',
  fullName: uid,
  role: role,
  clinicId: clinic,
  isSuperuser: superuser,
  isPlatformAdmin: platform,
  disabled: disabled,
  permissions: perms ?? permissionsForRole(role),
  roleIds: roleIds,
  disabledKind: disabledKind,
  blockedBySuper: blockedBySuper,
);

AuthUser _user({
  bool superuser = false,
  bool platform = false,
  List<String> perms = const <String>[],
}) => AuthUser(
  id: 'me',
  email: 'me@clinic.kg',
  fullName: 'Я',
  isSuperuser: superuser,
  isPlatformAdmin: platform,
  clinicId: 'c1',
  permissions: perms,
);

final Set<String> _manager = permissionsForRole(roleClinicManager).toSet();

void main() {
  group('матрица прав (5.8)', () {
    test('каждый код мастер-списка — ровно в одной клетке, чужих нет', () {
      final codes = permissionMatrixCodes();
      expect(codes.toSet(), kAssignablePermissions.toSet());
      expect(codes.length, kAssignablePermissions.length, reason: 'повтор');
      expect(codes, contains('staff.manage'));
      expect(codes, contains('settings.manage'));
    });

    test('поломка: повтор кода и пропуск кода — видны', () {
      final dup = <PermissionMatrixRow>[
        ...kPermissionMatrix,
        const PermissionMatrixRow(
          'Лишняя',
          codes: {MatrixAction.view: 'patients.read'},
        ),
      ];
      final d = permissionMatrixCodes(dup);
      expect(d.length, isNot(d.toSet().length));
      final lost = kPermissionMatrix
          .where((r) => !r.codes.values.contains('kkm.manage'))
          .toList();
      expect(
        permissionMatrixCodes(lost).toSet(),
        isNot(kAssignablePermissions.toSet()),
      );
    });

    test('клетка либо с кодом, либо с подписью — не обе', () {
      for (final r in kPermissionMatrix) {
        for (final a in r.codes.keys) {
          expect(r.notes.containsKey(a), isFalse, reason: '${r.section} $a');
        }
      }
      expect(MatrixAction.export.note, 'ограничение интерфейса');
      expect(MatrixAction.print.note, 'ограничение интерфейса');
      expect(MatrixAction.view.note, isNull);
    });
  });

  group('роли сотрудника: role_ids, role, permissions одним пакетом', () {
    test('одна роль каталога — role_ids не пишется (профили как были)', () {
      final f = roleAssignmentFields(
        roleRefsForCatalogRole(roleCashier),
        hadRoleIds: false,
      );
      expect(f['role'], roleCashier);
      expect(f['is_superuser'], isFalse);
      expect(
        (f['permissions']! as List).toSet(),
        permissionsForRole(roleCashier).toSet(),
      );
      expect(f.containsKey('role_ids'), isFalse);
    });

    test('у профиля уже есть role_ids — пишется и при одной роли', () {
      final f = roleAssignmentFields(
        roleRefsForCatalogRole(roleCashier),
        hadRoleIds: true,
      );
      expect(f['role_ids'], <String>[catalogRoleId(roleCashier)]);
    });

    test('несколько ролей — объединение прав, role — первая, role_ids', () {
      final roles = <RoleRef>[
        catalogRoleRef(roleCashier)!,
        catalogRoleRef(roleStorekeeper)!,
      ];
      final f = roleAssignmentFields(roles, hadRoleIds: false);
      expect(f['role'], roleCashier);
      expect(f['role_ids'], <String>[
        catalogRoleId(roleCashier),
        catalogRoleId(roleStorekeeper),
      ]);
      expect((f['permissions']! as List).toSet(), <String>{
        ...permissionsForRole(roleCashier),
        ...permissionsForRole(roleStorekeeper),
      });
    });

    test('«Супер-админ» — флаг и пустой список; роль клиники — role_ids', () {
      final s = roleAssignmentFields(
        roleRefsForCatalogRole(roleSuperadmin),
        hadRoleIds: false,
      );
      expect(s['is_superuser'], isTrue);
      expect(s['permissions'], isEmpty);
      const cr = ClinicRole(
        id: 'c1__rabc',
        clinicId: 'c1',
        key: 'rabc',
        name: 'Старший кассир',
        permissions: <String>['payments.read', 'payments.create'],
      );
      final c = roleAssignmentFields(<RoleRef>[
        clinicRoleRef(cr),
      ], hadRoleIds: false);
      expect(c['role'], 'Старший кассир');
      expect(c['role_ids'], <String>['c1__rabc']);
      expect(c['is_superuser'], isFalse);
    });

    test('kRoleIdsMax = предел roleIdsOk в правилах', () {
      final rules = File('firestore.rules').readAsStringSync();
      final m = RegExp(
        r'function roleIdsOk\(d\) \{[^}]*l\.size\(\) <= (\d+)',
      ).firstMatch(rules);
      expect(m, isNotNull, reason: 'roleIdsOk не найден');
      expect(int.parse(m!.group(1)!), kRoleIdsMax);
      final doc = RegExp(
        r'd\.permissions\.size\(\) <= (\d+)',
      ).firstMatch(rules.substring(rules.indexOf('function roleDocOk')));
      expect(int.parse(doc!.group(1)!), kClinicRolePermissionsMax);
      final name = RegExp(
        r'd\.name\.size\(\) <= (\d+)',
      ).firstMatch(rules.substring(rules.indexOf('function roleDocOk')));
      expect(int.parse(name!.group(1)!), kClinicRoleNameMax);
    });

    test('имя роли клиники: не «Супер-админ», не «Владелец платформы», не '
        'имя роли каталога', () {
      expect(clinicRoleNameProblem('Супер-админ'), isNotNull);
      expect(clinicRoleNameProblem(' Владелец платформы '), isNotNull);
      expect(clinicRoleNameProblem(roleCashier), isNotNull);
      expect(clinicRoleNameProblem(''), isNotNull);
      expect(clinicRoleNameProblem('Старший кассир'), isNull);
    });
  });

  group('сведение 5д: формы записей против правил', () {
    test('профиль без is_superuser: смена роли не добавляет ключ (mgrUpdOk '
        'его не пропускает); с флагом в профиле — пишется', () {
      final noFlag = roleAssignmentFields(
        roleRefsForCatalogRole(roleCashier),
        hadRoleIds: false,
        hadSuperFlag: false,
      );
      expect(noFlag.containsKey('is_superuser'), isFalse);
      final withFlag = roleAssignmentFields(
        roleRefsForCatalogRole(roleCashier),
        hadRoleIds: false,
        hadSuperFlag: true,
      );
      expect(withFlag['is_superuser'], isFalse);
      // «Супер-админ» — флаг пишется всегда (ставит его только владелец).
      final sup = roleAssignmentFields(
        roleRefsForCatalogRole(roleSuperadmin),
        hadRoleIds: false,
        hadSuperFlag: false,
      );
      expect(sup['is_superuser'], isTrue);
      // updateRoles передаёт, лежит ли флаг в профиле.
      final src = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      expect(
        src,
        contains("hadSuperFlag: before.containsKey('is_superuser'),"),
      );
    });

    test('создание роли клиники — пакетом без чтения документа (чтение '
        'несуществующей роли правила отклоняют), правка — транзакцией', () {
      final src = File(
        'lib/features/staff/data/clinic_roles_repository.dart',
      ).readAsStringSync();
      final create = src.substring(
        src.indexOf('Future<RoleWriteResult> create('),
        src.indexOf('Future<RoleWriteResult> update('),
      );
      expect(create, contains('commitAuditedChange('));
      expect(create, isNot(contains('commitAuditedTransaction(')));
      expect(create, isNot(contains('.get(')));
    });

    test('разнос правки роли: свой профиль автора пропускается (себе права '
        'не меняет никто)', () {
      final src = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      final body = src.substring(
        src.indexOf('Future<RolePropagation> propagateRole('),
        src.indexOf('class RolePropagation'),
      );
      expect(body, contains('if (h.uid == me) {'));
    });
  });

  group('конфликты прав (5.8)', () {
    test('Кассир + services.manage — предупреждение', () {
      final perms = <String>[
        ...permissionsForRole(roleCashier),
        'services.manage',
      ];
      expect(roleConflicts(perms, catalogRoles: <String>[roleCashier]), [
        ('services.manage', 'payments.create'),
      ]);
    });

    test('Rr71jv (Ресепшен по каталогу) — без предупреждений', () {
      expect(
        roleConflicts(
          permissionsForRole(roleReception),
          catalogRoles: <String>[roleReception],
        ),
        isEmpty,
      );
      // Директор и Заведующий — пары внутри своей роли тоже молчат.
      for (final r in <String>[roleDirector, roleLabHead]) {
        expect(
          roleConflicts(permissionsForRole(r), catalogRoles: <String>[r]),
          isEmpty,
          reason: r,
        );
      }
    });

    test('сложение РАЗНЫХ ролей — предупреждение', () {
      final perms = <String>{
        ...permissionsForRole(roleCashier),
        ...permissionsForRole(roleLabTech),
      };
      final c = roleConflicts(
        perms,
        catalogRoles: <String>[roleCashier, roleLabTech],
      );
      // Лаборант правит справочник и вносит результаты — внутри своей роли;
      // а вот оплата у него — от кассира: пары с payments.create нет, если
      // не сложилось. Проверяем, что функция не молчит на «чужой» паре.
      final cross = roleConflicts(
        <String>[...perms, 'services.manage'],
        catalogRoles: <String>[roleCashier, roleLabTech],
      );
      expect(cross.length, greaterThan(c.length));
    });
  });

  group('разнос правки роли носителям (5.8)', () {
    test('«+» и «−» носителя сохраняются', () {
      // Носитель: роль {patients.read, visits.read, payments.read}, у него
      // «−payments.read» и «+kkm.manage». Роль стала {patients.read,
      // payments.read, services.read}: visits.read уходит с ролью,
      // services.read приходит, его «−» и «+» остаются.
      final next = propagatedPermissions(
        perms: <String>['patients.read', 'visits.read', 'kkm.manage'],
        others: <String>{},
        oldRole: <String>{'patients.read', 'visits.read', 'payments.read'},
        newRole: <String>{'patients.read', 'payments.read', 'services.read'},
      );
      expect(next!.toSet(), <String>{
        'patients.read',
        'services.read',
        'kkm.manage',
      });
      // Права другой роли носителя не снимаются вместе с этой.
      final both = propagatedPermissions(
        perms: <String>['patients.read', 'visits.read'],
        others: <String>{'visits.read'},
        oldRole: <String>{'patients.read', 'visits.read'},
        newRole: <String>{'patients.read'},
      );
      expect(both, isNull, reason: 'visits.read держит другая роль');
    });

    test('propagationFieldsFor: не носитель и супер — нечего писать', () {
      final before = <String, dynamic>{
        'role': 'Р',
        'role_ids': <String>['c1__r1'],
        'permissions': <String>['payments.read'],
      };
      const r1 = ClinicRole(
        id: 'c1__r1',
        clinicId: 'c1',
        key: 'r1',
        name: 'Р',
        permissions: <String>['payments.read', 'payments.create'],
      );
      final f = propagationFieldsFor(
        before,
        roleId: 'c1__r1',
        oldPermissions: <String>{'payments.read'},
        newPermissions: <String>{'payments.read', 'payments.create'},
        clinicRoles: const <ClinicRole>[r1],
      );
      expect((f!['permissions']! as List).toSet(), <String>{
        'payments.read',
        'payments.create',
      });
      expect(
        propagationFieldsFor(
          before,
          roleId: 'c1__other',
          oldPermissions: const <String>{},
          newPermissions: const <String>{'payments.read'},
          clinicRoles: const <ClinicRole>[r1],
        ),
        isNull,
      );
      expect(
        propagationFieldsFor(
          <String, dynamic>{...before, 'is_superuser': true},
          roleId: 'c1__r1',
          oldPermissions: <String>{'payments.read'},
          newPermissions: <String>{'payments.read', 'payments.create'},
          clinicRoles: const <ClinicRole>[r1],
        ),
        isNull,
      );
    });

    test('одна пара «профиль + журнал» на пакет, role_change_id в журнале', () {
      final change = staffChange(
        uid: 'u1',
        before: <String, dynamic>{
          'clinic_id': 'c1',
          'role_ids': <String>['c1__r1'],
          'permissions': <String>['payments.read'],
        },
        fields: <String, Object?>{
          'permissions': <String>['payments.read', 'payments.create'],
        },
        action: 'role_propagate',
        summary: 'по новой версии роли',
        actorUid: 'me',
        roleChangeId: 'AUD_ROLE',
      );
      final sink = _Sink();
      stageAuditedChange(
        sink,
        change,
        auditId: 'AUD1',
        createdBy: 'me',
        sessionId: null,
      );
      expect(sink.writes, hasLength(2));
      final staff = sink.writes.first;
      expect((staff.op, staff.col, staff.id), ('update', 'staff', 'u1'));
      expect(staff.data['change_id'], 'AUD1');
      final audit = sink.writes.last;
      expect((audit.op, audit.col, audit.id), ('set', 'audit', 'AUD1'));
      expect(audit.data['role_change_id'], 'AUD_ROLE');
      expect(audit.data['action'], 'role_propagate');
      expect(audit.data['module'], 'staff');
    });

    test('без role_change_id ключа в журнале нет', () {
      final change = staffChange(
        uid: 'u1',
        before: <String, dynamic>{'clinic_id': 'c1', 'role': roleCashier},
        fields: <String, Object?>{'role': roleRegistrar},
        action: 'role_change',
        summary: 's',
        actorUid: 'me',
      );
      final sink = _Sink();
      stageAuditedChange(
        sink,
        change,
        auditId: 'A',
        createdBy: 'me',
        sessionId: null,
      );
      expect(sink.writes.last.data.containsKey('role_change_id'), isFalse);
    });
  });

  group('роль клиники — запись и журнал (4.5)', () {
    test(
      'создание: ключи из списка правил, журнал roles/entity_id/клиника',
      () {
        final c = clinicRoleCreateChange(
          id: 'c1__rabc',
          clinicId: 'c1',
          key: 'rabc',
          name: '  Старший кассир ',
          permissions: const <String>['payments.read'],
          baseRole: roleCashier,
          actorUid: 'me',
        );
        final sink = _Sink();
        stageAuditedChange(
          sink,
          c,
          auditId: 'A1',
          createdBy: 'me',
          sessionId: null,
        );
        final doc = sink.writes.first;
        expect((doc.op, doc.col, doc.id), ('set', 'roles', 'c1__rabc'));
        expect(
          _roleKeys.containsAll(doc.data.keys),
          isTrue,
          reason: '${doc.data.keys}',
        );
        expect(doc.data['name'], 'Старший кассир');
        expect(doc.data['created_by'], 'me');
        expect(doc.data['change_id'], 'A1');
        expect('c1__rabc', clinicRoleDocId('c1', doc.data['key'] as String));
        expect(
          kClinicRoleKeyPattern.hasMatch(doc.data['key'] as String),
          isTrue,
        );
        final a = sink.writes.last.data;
        expect(a['module'], 'roles');
        expect(a['entity_id'], 'c1__rabc');
        expect(a['clinic_id'], 'c1');
        expect(a['action'], 'create');
      },
    );

    test('правка: только изменённое + updated_*; архив — своим действием', () {
      final was = <String, dynamic>{
        'clinic_id': 'c1',
        'key': 'rabc',
        'name': 'Р',
        'permissions': <String>['payments.read'],
        'archived': false,
      };
      expect(
        clinicRoleUpdateChange(
          was: was,
          id: 'c1__rabc',
          name: 'Р',
          actorUid: 'me',
        ),
        isNull,
      );
      final arch = clinicRoleUpdateChange(
        was: was,
        id: 'c1__rabc',
        archived: true,
        actorUid: 'me',
      )!;
      expect(arch.audit.action, 'archive');
      expect(arch.target.data.keys.toSet(), <String>{
        'archived',
        'updated_by',
        'updated_at',
      });
      final upd = clinicRoleUpdateChange(
        was: was,
        id: 'c1__rabc',
        permissions: const <String>['payments.read', 'payments.create'],
        actorUid: 'me',
      )!;
      expect(upd.audit.action, 'update');
      expect(upd.audit.module, 'roles');
      expect(upd.audit.entityId, 'c1__rabc');
      expect(upd.audit.clinicId, 'c1');
      expect(_roleKeys.containsAll(upd.target.data.keys), isTrue);
    });

    test('подписи журнала для новых действий и модулей', () {
      for (final a in <String>['role_propagate', 'rights_reset', 'unarchive']) {
        expect(auditActionLabel(a), isNot(a), reason: a);
      }
      for (final m in <String>['roles', 'clinic_settings']) {
        expect(auditModuleLabel(m), isNot(m), reason: m);
      }
    });
  });

  group('настройки клиники — с журналом (4.5)', () {
    test('создание и правка — пара, module clinic_settings, entity_id', () {
      const draft = ClinicSettings(clinicId: 'c1', legalName: 'ОсОО Цадмир');
      final changes = clinicSettingsChanges(null, draft);
      final c = clinicSettingsChange(
        draft,
        before: null,
        changes: changes,
        uid: 'me',
      );
      final sink = _Sink();
      stageAuditedChange(
        sink,
        c,
        auditId: 'S1',
        createdBy: 'me',
        sessionId: null,
      );
      expect(sink.writes, hasLength(2));
      final doc = sink.writes.first;
      expect((doc.op, doc.col, doc.id), ('set', 'clinic_settings', 'c1'));
      expect(doc.data['change_id'], 'S1');
      expect(doc.data['created_by'], 'me');
      final a = sink.writes.last.data;
      expect(a['module'], 'clinic_settings');
      expect(a['entity_id'], 'c1');
      expect(a['clinic_id'], 'c1');
      expect(a['action'], 'create');

      const next = ClinicSettings(clinicId: 'c1', legalName: 'ОсОО Цадмир 2');
      final u = clinicSettingsChange(
        next,
        before: draft,
        changes: clinicSettingsChanges(draft, next),
        uid: 'me',
      );
      expect(u.target.create, isFalse);
      expect(u.target.data.containsKey('created_by'), isFalse);
      expect(u.target.data.containsKey('four_eyes'), isFalse);
      expect(u.audit.action, 'update');
    });
  });

  group('управляющий клиникой: экран и пределы (3.5, 4.5, 5.3)', () {
    final mgr = _user(perms: _manager.toList());

    test('доступ к экранам', () {
      expect(staffScreenAllowed(mgr), isTrue);
      expect(staffScreenAllowed(_user(superuser: true)), isTrue);
      expect(staffScreenAllowed(_user(platform: true)), isTrue);
      expect(
        staffScreenAllowed(_user(perms: permissionsForRole(roleDirector))),
        isFalse,
      );
      expect(clinicSettingsAllowed(mgr), isTrue);
      expect(
        clinicSettingsAllowed(
          _user(perms: permissionsForRole(roleExecutiveViewer)),
        ),
        isFalse,
      );
      // «Четыре глаза» — только супер и владелец.
      expect(fourEyesEditable(mgr), isFalse);
      expect(fourEyesEditable(_user(superuser: true)), isTrue);
      expect(fourEyesEditable(_user(platform: true)), isTrue);
    });

    test('пункт «Настройки клиники» — по settings.manage, не staff.manage', () {
      final d = kAppDestinations.firstWhere(
        (d) => d.route == '/clinic-settings',
      );
      expect(d.permissions, containsAll(<String>['settings.manage']));
      expect(d.permissions, isNot(contains('staff.manage')));
    });

    test('супер-админов, владельца и чужую клинику не трогает', () {
      ClinicScope.current = 'c1';
      addTearDown(() => ClinicScope.current = null);
      bool allowed(StaffMember s) => staffActionsAllowed(
        s,
        isSelf: false,
        viewerIsPlatformAdmin: false,
        viewerIsManagerOnly: true,
      );
      expect(allowed(_m('a', role: roleCashier)), isTrue);
      expect(allowed(_m('b', role: roleSuperadmin, superuser: true)), isFalse);
      expect(allowed(_m('c', role: roleSuperadmin, platform: true)), isFalse);
      expect(allowed(_m('d', role: roleCashier, clinic: 'c2')), isFalse);
      expect(
        staffActionsAllowed(
          _m('e', role: roleCashier),
          isSelf: true,
          viewerIsPlatformAdmin: false,
          viewerIsManagerOnly: true,
        ),
        isFalse,
        reason: 'себя не правит',
      );
    });

    test('галочки: чужие и запрещённые коды закрыты', () {
      for (final c in kManagerForbiddenPermissions) {
        expect(managerCodeLocked(c, _manager), isTrue, reason: c);
      }
      expect(managerCodeLocked('payments.create', _manager), isFalse);
      expect(
        managerCodeLocked('payments.create', <String>{'staff.manage'}),
        isTrue,
      );
      // Снять запрещённый код — нарушение; добавить свой — нет.
      expect(
        managerRightsViolations(
          <String>['cash.adjust', 'payments.read'],
          <String>['payments.read'],
          _manager,
        ),
        <String>['cash.adjust'],
      );
      expect(
        managerRightsViolations(
          <String>['payments.read'],
          <String>['payments.read', 'payments.create'],
          _manager,
        ),
        isEmpty,
      );
    });

    test('роль клиники: весь список — свои коды без запрещённых', () {
      expect(
        managerRoleWriteViolations(permissionsForRole(roleCashier), _manager),
        isEmpty,
      );
      expect(
        managerRoleWriteViolations(
          permissionsForRole(roleDirector),
          _manager,
        ).toSet(),
        <String>{'cash.adjust', 'cash.override'},
      );
    });

    test('назначать: роли с запрещёнными кодами и «Супер-админ» — нет', () {
      expect(managerCanAssign(catalogRoleRef(roleCashier)!, _manager), isTrue);
      expect(
        managerCanAssign(catalogRoleRef(roleDirector)!, _manager),
        isFalse,
      );
      expect(
        managerCanAssign(catalogRoleRef(roleClinicManager)!, _manager),
        isFalse,
        reason: 'управляющего назначает супер-админ',
      );
      expect(
        managerCanAssign(catalogRoleRef(roleSuperadmin)!, _manager),
        isFalse,
      );
      expect(
        managerRoleLockReason(catalogRoleRef(roleDirector)!, _manager),
        contains('назначает супер-админ'),
      );
    });

    test('разблокировка: только кого закрыл не супер видом «заблокирован»', () {
      final v = StaffViewer.of(mgr);
      expect(v.managerOnly, isTrue);
      expect(
        managerUnblockLock(
          _m(
            'a',
            disabled: true,
            disabledKind: 'blocked',
            blockedBySuper: false,
          ),
          v,
        ),
        isNull,
      );
      expect(
        managerUnblockLock(
          _m(
            'b',
            disabled: true,
            disabledKind: 'blocked',
            blockedBySuper: true,
          ),
          v,
        ),
        isNotNull,
      );
      expect(
        managerUnblockLock(
          _m(
            'c',
            disabled: true,
            disabledKind: 'deactivated',
            blockedBySuper: false,
          ),
          v,
        ),
        isNotNull,
      );
      expect(managerUnblockLock(_m('d', disabled: true), v), isNotNull);
      // Супер — без этих пределов.
      expect(
        managerUnblockLock(
          _m('e', disabled: true),
          StaffViewer.of(_user(superuser: true)),
        ),
        isNull,
      );
    });

    test('«Привести к роли»: отличие от ролей, отключённые не в счёте', () {
      final plus = _m(
        'p',
        role: roleCashier,
        perms: <String>[...permissionsForRole(roleCashier), 'services.manage'],
      );
      expect(rolesUnionFor(plus, const <ClinicRole>[]), isNotNull);
      expect(rolesUnionFor(_m('q', role: roleCashier), const []), isNull);
      expect(
        rolesUnionFor(
          _m('s', role: roleSuperadmin, superuser: true, perms: const []),
          const [],
        ),
        isNull,
      );
      final off = _m(
        'o',
        role: roleCashier,
        disabled: true,
        perms: <String>[...permissionsForRole(roleCashier), 'services.manage'],
      );
      expect(individualRightsCount(<StaffMember>[plus, off]), 1);
    });
  });

  group('ревью 5д', () {
    const rx = ClinicRole(
      id: 'c1__rx',
      clinicId: 'c1',
      key: 'rx',
      name: 'Роль X',
      permissions: <String>['patients.read', 'visits.read'],
    );

    test('roleIdsStale: подпись не сходится с первой ролью — ключ устарел', () {
      // Новый клиент: подпись = название первой роли.
      expect(
        roleIdsStale(roleCashier, <String>['catalog:$roleCashier']),
        isFalse,
      );
      expect(roleIdsStale('Роль X', <String>['c1__rx']), isFalse);
      // Роль клиники переименовали — подпись прежняя, но не роль каталога.
      expect(roleIdsStale('Роль X (старое)', <String>['c1__rx']), isFalse);
      expect(roleIdsStale('', const <String>[]), isFalse);
      // Прежний клиент сменил роль, role_ids остался.
      expect(roleIdsStale(roleCashier, <String>['c1__rx']), isTrue);
      expect(roleIdsStale(roleSuperadmin, <String>['c1__rx']), isTrue);
      expect(roleIdsStale('', <String>['c1__rx']), isTrue);
      expect(
        roleIdsStale(roleDoctor, <String>['catalog:$roleCashier']),
        isTrue,
      );
      expect(roleIdsStale(roleCashier, const <String>[]), isTrue);
    });

    test('устаревший role_ids: разнос пропускает, плитка просит назначить '
        'заново, «Сменить роль» берёт роль по подписи', () {
      final stale = <String, dynamic>{
        'role': roleCashier,
        'role_ids': <String>['c1__rx'],
        'permissions': permissionsForRole(roleCashier),
      };
      // Находка ревью: правка роли X дописала бы кассиру audit.read.
      expect(
        propagationFieldsFor(
          stale,
          roleId: 'c1__rx',
          oldPermissions: rx.permissions.toSet(),
          newPermissions: <String>{...rx.permissions, 'audit.read'},
          clinicRoles: const <ClinicRole>[rx],
        ),
        isNull,
      );
      // Тот же профиль с верной подписью — носитель, разнос идёт.
      expect(
        propagationFieldsFor(
          <String, dynamic>{...stale, 'role': 'Роль X'},
          roleId: 'c1__rx',
          oldPermissions: rx.permissions.toSet(),
          newPermissions: <String>{...rx.permissions, 'audit.read'},
          clinicRoles: const <ClinicRole>[rx],
        ),
        isNotNull,
      );
      final m = _m('st', role: roleCashier, roleIds: const <String>['c1__rx']);
      expect(holdsRole(m, 'c1__rx'), isFalse);
      expect(assignedRoleIds(m), <String>['catalog:$roleCashier']);
      expect(
        individualRightsLine(m, clinicRoles: const <ClinicRole>[rx]),
        'роли в профиле расходятся — назначьте роль заново',
      );
      expect(rolesUnionFor(m, const <ClinicRole>[rx]), isNull);
      final ok = _m(
        'ok',
        role: 'Роль X',
        perms: rx.permissions,
        roleIds: const <String>['c1__rx'],
      );
      expect(holdsRole(ok, 'c1__rx'), isTrue);
      expect(
        individualRightsLine(ok, clinicRoles: const <ClinicRole>[rx]),
        isNull,
      );
    });

    test('скрытые коды: счётчик и «Привести к роли» — как плитка', () {
      // Кассир без kkm.manage, ККМ у клиники выключена: плитке сказать
      // нечего — значит, и счётчику, и меню.
      expect(permissionsForRole(roleCashier), contains('kkm.manage'));
      final noKkm = _m(
        'k',
        role: roleCashier,
        perms: <String>[
          for (final c in permissionsForRole(roleCashier))
            if (c != 'kkm.manage') c,
        ],
      );
      const hidden = <String>{'kkm.manage'};
      expect(individualRightsLine(noKkm, hidden: hidden), isNull);
      expect(
        rolesUnionFor(noKkm, const <ClinicRole>[], hidden: hidden),
        isNull,
      );
      expect(
        individualRightsCount(<StaffMember>[noKkm], hiddenOf: (_) => hidden),
        0,
      );
      // Без скрытия — отличие есть (прежнее поведение).
      expect(rolesUnionFor(noKkm, const <ClinicRole>[]), isNotNull);
      // Видимое отличие плюс скрытый код: приведение снимает видимое, а
      // скрытый код оставляет как в профиле (не дописывает kkm.manage).
      final plus = _m(
        'kp',
        role: roleCashier,
        perms: <String>[...noKkm.permissions, 'services.manage'],
      );
      final target = rolesUnionFor(plus, const <ClinicRole>[], hidden: hidden)!;
      expect(target, isNot(contains('services.manage')));
      expect(target, isNot(contains('kkm.manage')));
      expect(
        individualRightsCount(<StaffMember>[
          noKkm,
          plus,
        ], hiddenOf: (_) => hidden),
        1,
      );
    });
  });

  test('новые роли никому не назначаются сами: lib их не подставляет', () {
    // Роли входят только в выбор роли и в каталог; ни один экран и
    // репозиторий не пишет их по умолчанию.
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final p = f.path.replaceAll(r'\', '/');
      if (p.endsWith('core/auth/role_catalog.dart')) continue;
      final src = f.readAsStringSync();
      expect(
        RegExp(
          r"role:\s*roleClinicManager|'role':\s*roleClinicManager",
        ).hasMatch(src),
        isFalse,
        reason: p,
      );
    }
  });
}
