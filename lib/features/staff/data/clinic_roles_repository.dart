import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_writer.dart';
import '../../audit/domain/audit_diff.dart';
import '../../auth/application/auth_controller.dart';
import '../domain/clinic_roles.dart';

final clinicRolesRepositoryProvider = Provider<ClinicRolesRepository>(
  (ref) => ClinicRolesRepository(FirebaseFirestore.instance),
);

/// Роли АКТИВНОЙ клиники сессии (фаза 5д). Читают их супер-админ, держатель
/// `staff.manage` и владелец платформы (правила `roles`); остальным —
/// пустой список без запроса (запрос был бы отказом).
///
/// keep-alive и в `kClinicScopedProviders`: роли ЭТОЙ клиники, смена
/// клиники владельцем их сбрасывает.
final clinicRolesProvider = FutureProvider<List<ClinicRole>>((ref) async {
  final user = ref.watch(authControllerProvider).user;
  final clinic = ClinicScope.current;
  if (user == null || clinic == null || clinic.isEmpty) {
    return const <ClinicRole>[];
  }
  if (!user.isSuperuser && !user.isPlatformAdmin && !user.can('staff.manage')) {
    return const <ClinicRole>[];
  }
  return ref.watch(clinicRolesRepositoryProvider).list(clinic);
});

/// Итог записи роли клиники: записано ли, id записи журнала (для
/// `role_change_id` разноса) и права до и после.
class RoleWriteResult {
  const RoleWriteResult({
    required this.written,
    required this.roleId,
    required this.auditId,
    required this.before,
    required this.after,
  });

  final bool written;
  final String roleId;
  final String auditId;
  final Set<String> before;
  final Set<String> after;

  bool get permissionsChanged =>
      before.length != after.length || !before.containsAll(after);
}

/// Роли клиники в Firestore (`roles/{clinic}__{key}`, фаза 5д, ТЗ 3.2, 4.5).
///
/// Каждая запись — пакетом «роль + журнал» ([commitAuditedTransaction]):
/// правила (`roleAudited`) принимают роль только с записью журнала того же
/// пакета (`module == 'roles'`, `entity_id` — id роли, журнал клиники роли).
/// Удаления нет: архив — `archived: true`.
class ClinicRolesRepository {
  ClinicRolesRepository(this._db, {Random? random})
    : _random = random ?? Random.secure();

  final FirebaseFirestore _db;
  final Random _random;

  /// Роли клиники [clinicId]; сортировка — в памяти (их единицы, индекса
  /// не нужно, ТЗ 3.7). Фильтр клиники обязателен: правило чтения —
  /// `sameClinic()`.
  Future<List<ClinicRole>> list(String clinicId) async {
    final snap = await _db
        .collection('roles')
        .where('clinic_id', isEqualTo: clinicId)
        .get();
    final out = <ClinicRole>[
      for (final d in snap.docs) ClinicRole.fromMap(d.id, d.data()),
    ];
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  /// Случайный ключ роли: «r» и 9 знаков латиницы и цифр (правило:
  /// `^[a-z0-9_]{2,40}$`). Имя роли по-русски в ключ не идёт.
  String newKey() {
    const abc = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return 'r${List.generate(9, (_) => abc[_random.nextInt(abc.length)]).join()}';
  }

  /// Заводит роль клиники [clinicId]. Возвращает итог (id роли и записи
  /// журнала).
  ///
  /// БЕЗ чтения документа (как `createStaffProfile`): роли ещё нет, а
  /// правило чтения `roles` сверяет клинику по `resource.data` — чтение
  /// несуществующей роли супером и управляющим было бы отказом, и
  /// транзакция «прочитать, потом создать» не прошла бы ни разу (сведение
  /// 5д, тест эмулятора «точная форма записей клиента 5д»). Ключ случайный
  /// (36^9 вариантов); совпади он всё же с лежащей ролью, `set` стал бы
  /// правкой со сменой `created_*` — правила её отклонят, чужая роль не
  /// перезапишется.
  Future<RoleWriteResult> create({
    required String clinicId,
    required String name,
    required List<String> permissions,
    String? baseRole,
    String? reason,
  }) async {
    final problem = clinicRoleNameProblem(name);
    if (problem != null) throw ClinicRoleException(problem);
    if (permissions.length > kClinicRolePermissionsMax) {
      throw const ClinicRoleException('В роли слишком много прав.');
    }
    final actor = FirebaseAuth.instance.currentUser?.uid;
    final key = newKey();
    final id = clinicRoleDocId(clinicId, key);
    final auditId = newAuditId(_db);
    await commitAuditedChange(
      _db,
      clinicRoleCreateChange(
        id: id,
        clinicId: clinicId,
        key: key,
        name: name,
        permissions: permissions,
        baseRole: baseRole,
        reason: reason,
        actorUid: actor,
      ),
      auditId: auditId,
    );
    return RoleWriteResult(
      written: true,
      roleId: id,
      auditId: auditId,
      before: const <String>{},
      after: permissions.toSet(),
    );
  }

  /// Правка роли [roleId]: имя, права, архив. Изменение строится по
  /// документу, прочитанному в транзакции, — «было» в журнале совпадает с
  /// базой. Ничего не меняется — `written: false`.
  Future<RoleWriteResult> update(
    String roleId, {
    String? name,
    List<String>? permissions,
    bool? archived,
    String? reason,
  }) async {
    if (name != null) {
      final problem = clinicRoleNameProblem(name);
      if (problem != null) throw ClinicRoleException(problem);
    }
    final actor = FirebaseAuth.instance.currentUser?.uid;
    final auditId = newAuditId(_db);
    var before = <String>{};
    var after = <String>{};
    var exists = true;
    final written = await commitAuditedTransaction(
      _db,
      collection: 'roles',
      id: roleId,
      auditId: auditId,
      plan: (current) {
        if (current == null) {
          exists = false;
          return null;
        }
        final was = ClinicRole.fromMap(roleId, current);
        before = was.permissions.toSet();
        after = (permissions ?? was.permissions).toSet();
        return clinicRoleUpdateChange(
          was: current,
          id: roleId,
          name: name,
          permissions: permissions,
          archived: archived,
          reason: reason,
          actorUid: actor,
        );
      },
    );
    if (!exists) throw const ClinicRoleException('Роль не найдена.');
    return RoleWriteResult(
      written: written,
      roleId: roleId,
      auditId: auditId,
      before: before,
      after: written ? after : before,
    );
  }
}

/// Создание роли клиники с записью журнала — чистая функция (тест сверяет
/// с правилами `roleDocOk`, `roleAudited`).
AuditedChange clinicRoleCreateChange({
  required String id,
  required String clinicId,
  required String key,
  required String name,
  required List<String> permissions,
  String? baseRole,
  String? reason,
  required String? actorUid,
}) {
  final n = name.trim();
  return AuditedChange(
    target: PlannedWrite(
      collection: 'roles',
      id: id,
      create: true,
      data: <String, dynamic>{
        'clinic_id': clinicId,
        'key': key,
        'name': n,
        'permissions': permissions,
        if (baseRole != null && baseRole.isNotEmpty) 'base_role': baseRole,
        'archived': false,
        'created_by': actorUid,
        'created_at': FieldValue.serverTimestamp(),
        'updated_by': actorUid,
        'updated_at': FieldValue.serverTimestamp(),
      },
    ),
    audit: AuditDraft(
      clinicId: clinicId,
      module: 'roles',
      entity: 'roles',
      entityId: id,
      action: 'create',
      summary: baseRole == null || baseRole.isEmpty
          ? 'Создана роль клиники «$n» (${permissions.length} прав)'
          : 'Создана роль клиники «$n» на основе «$baseRole» '
                '(${permissions.length} прав)',
      changes: auditDiff(null, <String, Object?>{
        'name': n,
        'permissions': permissions,
      }),
      reason: reason,
    ),
  );
}

/// Правка роли клиники с записью журнала или `null` — писать нечего.
AuditedChange? clinicRoleUpdateChange({
  required Map<String, dynamic> was,
  required String id,
  String? name,
  List<String>? permissions,
  bool? archived,
  String? reason,
  required String? actorUid,
}) {
  final fields = <String, Object?>{
    if (name != null) 'name': name.trim(),
    'permissions': ?permissions,
    'archived': ?archived,
  };
  final changes = auditDiff(was, <String, Object?>{
    ...was,
    ...fields,
  }, only: fields.keys);
  if (changes.isEmpty) return null;
  final oldName = was['name']?.toString() ?? '';
  // Только архив — своим кодом действия (иначе «Изменение»).
  final a = changes.length == 1 && changes.containsKey('archived');
  final on = archived == true;
  final summary = !a
      ? 'Изменена роль клиники «$oldName»'
      : (on
            ? 'Роль клиники «$oldName» — в архив'
            : 'Роль клиники «$oldName» — из архива');
  return AuditedChange(
    target: PlannedWrite(
      collection: 'roles',
      id: id,
      data: <String, dynamic>{
        for (final e in fields.entries) e.key: e.value,
        'updated_by': actorUid,
        'updated_at': FieldValue.serverTimestamp(),
      },
    ),
    audit: AuditDraft(
      clinicId: was['clinic_id']?.toString(),
      module: 'roles',
      entity: 'roles',
      entityId: id,
      action: a ? (on ? 'archive' : 'unarchive') : 'update',
      summary: summary,
      changes: changes,
      reason: reason,
    ),
  );
}

/// Ошибка ролей клиники, понятная человеку.
class ClinicRoleException implements Exception {
  const ClinicRoleException(this.message);
  final String message;
  @override
  String toString() => message;
}
