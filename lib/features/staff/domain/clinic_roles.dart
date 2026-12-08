/// Роли клиники, несколько ролей у сотрудника, конфликты прав и пределы
/// управляющего клиникой (фаза 5д «Ибн Сина», docs/ibn_sina/PHASE5_TZ.md
/// 3.1, 3.2, 3.5, 4.5, 5.3, 5.8).
///
/// ГЛАВНОЕ. Права сотрудника для правил и кнопок — по-прежнему ОДИН список
/// `staff.permissions` (ТЗ 4.0 п. 1): роли в момент запроса не читает никто.
/// Роли — шаблоны, их объединение записывается в профиль при назначении,
/// а `role_ids` и `role` (подпись первой роли) — тем же пакетом, для экрана.
/// Здесь — чистые функции этих расчётов: экран и репозиторий их только
/// зовут, тесты проверяют без Firebase.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/auth/role_catalog.dart';
import 'staff_member.dart';

/// Не больше стольких ролей у сотрудника (`role_ids`) — то же число, что в
/// правилах (`roleIdsOk`; сверка — test/p5d_rules_lists_test.dart).
const int kRoleIdsMax = 5;

/// Не больше стольких кодов в роли клиники (`roleDocOk`: `size() <= 45`).
const int kClinicRolePermissionsMax = 45;

/// Имя роли клиники — 1–60 знаков (`roleDocOk`).
const int kClinicRoleNameMax = 60;

/// Префикс роли каталога в `role_ids`: `catalog:<имя роли>`.
const String kCatalogRolePrefix = 'catalog:';

/// Id роли каталога в `role_ids`.
String catalogRoleId(String name) => '$kCatalogRolePrefix$name';

/// Id документа роли клиники: `<клиника>__<ключ>` (правило `roleDocOk`).
String clinicRoleDocId(String clinicId, String key) => '${clinicId}__$key';

/// Ключ роли клиники — латиница, цифры, «_», 2–40 (правило).
final RegExp kClinicRoleKeyPattern = RegExp(r'^[a-z0-9_]{2,40}$');

/// Имена, которые роль клиники носить не может: правила отказывают
/// «Супер-админ» и «Владелец платформы»; имя роли каталога запрещает
/// клиент — подпись `role` у сотрудника с такой ролью клиники читалась бы
/// как роль каталога (шаблон «индивидуальных прав», выбор роли).
String? clinicRoleNameProblem(String name) {
  final n = name.trim();
  if (n.isEmpty) return 'Введите название роли.';
  if (name.length > kClinicRoleNameMax) {
    return 'Название — не длиннее $kClinicRoleNameMax знаков.';
  }
  final low = n.toLowerCase();
  if (low == roleSuperadmin.toLowerCase() || low == 'владелец платформы') {
    return 'Такое название роли запрещено.';
  }
  for (final r in kCadmirRoles) {
    if (r.toLowerCase() == low) {
      return 'Так называется роль каталога — выберите другое название.';
    }
  }
  return null;
}

/// Роль клиники — документ `roles/{clinic}__{key}`.
class ClinicRole {
  const ClinicRole({
    required this.id,
    required this.clinicId,
    required this.key,
    required this.name,
    required this.permissions,
    this.baseRole,
    this.archived = false,
    this.updatedAt,
  });

  final String id;
  final String clinicId;
  final String key;
  final String name;
  final List<String> permissions;

  /// Роль каталога, с которой скопирована («Создать на основе…»).
  final String? baseRole;

  /// В архиве: новым сотрудникам не назначается, у носителей остаётся.
  final bool archived;
  final DateTime? updatedAt;

  factory ClinicRole.fromMap(String id, Map<String, dynamic> m) {
    final p = m['permissions'];
    final u = m['updated_at'];
    return ClinicRole(
      id: id,
      clinicId: m['clinic_id']?.toString() ?? '',
      key: m['key']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      permissions: p is List
          ? p.map((e) => e.toString()).toList()
          : const <String>[],
      baseRole: m['base_role'] is String ? m['base_role'] as String : null,
      archived: m['archived'] == true,
      updatedAt: u is Timestamp ? u.toDate() : (u is DateTime ? u : null),
    );
  }
}

/// Роль, на которую ссылается `role_ids`, — каталога или клиники.
class RoleRef {
  const RoleRef({
    required this.id,
    required this.label,
    required this.permissions,
    this.catalog = false,
    this.archived = false,
  });

  final String id;
  final String label;
  final Set<String> permissions;

  /// Роль каталога (её пары прав — «намеренные», см. [roleConflicts]).
  final bool catalog;
  final bool archived;

  bool get isSuper => catalog && isSuperRole(label);
}

/// Роль каталога по имени или `null` — такой роли нет.
RoleRef? catalogRoleRef(String name) {
  final perms = kRolePermissions[name];
  if (perms == null) return null;
  return RoleRef(
    id: catalogRoleId(name),
    label: name,
    permissions: perms.toSet(),
    catalog: true,
  );
}

/// Роли для `StaffRepository.updateRoles` из одной роли каталога [role] (прежний путь
/// «Сменить роль»): пусто — «без роли»; незнакомое имя — роль без прав
/// (как `permissionsForRole`).
List<RoleRef> roleRefsForCatalogRole(String role) {
  if (role.trim().isEmpty) return const <RoleRef>[];
  return <RoleRef>[
    catalogRoleRef(role) ??
        RoleRef(
          id: catalogRoleId(role),
          label: role,
          permissions: const <String>{},
          catalog: true,
        ),
  ];
}

/// Роль клиники как [RoleRef].
RoleRef clinicRoleRef(ClinicRole r) => RoleRef(
  id: r.id,
  label: r.name,
  permissions: r.permissions.toSet(),
  archived: r.archived,
);

/// Разбор одного id из `role_ids`: роль каталога, роль клиники из [clinic]
/// или `null` — не найдена (роль другой клиники, не загружена, удалена в
/// обход приложения).
RoleRef? resolveRoleId(String id, Iterable<ClinicRole> clinic) {
  if (id.startsWith(kCatalogRolePrefix)) {
    return catalogRoleRef(id.substring(kCatalogRolePrefix.length));
  }
  for (final r in clinic) {
    if (r.id == id) return clinicRoleRef(r);
  }
  return null;
}

/// `role_ids` устарел — подпись `role` с ним не сходится (ревью 5д).
///
/// Вкладка 5в/5г, открытая до выкатки 5д (или прежний клиент после
/// отката), «Сменой роли» пишет `role`, `permissions` и `is_superuser`, а
/// `role_ids` не знает и оставляет прежним; правила согласованности не
/// требуют. Доверять такому ключу нельзя: разнос правки роли клиники
/// дописал бы человеку права роли, которую ему уже сменили.
///
/// Новый клиент пишет `role` = название ПЕРВОЙ роли из `role_ids`. Прежний
/// выбирает только роли каталога (или «без роли»), а роль клиники
/// называться как роль каталога не может ([clinicRoleNameProblem]).
/// Поэтому:
/// * `role_ids` пуст — подпись обязана быть пустой;
/// * первая — роль каталога — подпись ровно её имя (имена каталога не
///   меняются);
/// * первая — роль клиники — подпись не пуста и не имя роли каталога (саму
///   роль клиники могли переименовать, поэтому с её нынешним названием не
///   сравниваем).
bool roleIdsStale(String role, List<String> ids) {
  final r = role.trim();
  if (ids.isEmpty) return r.isNotEmpty;
  final first = ids.first;
  if (first.startsWith(kCatalogRolePrefix)) {
    return first.substring(kCatalogRolePrefix.length) != r;
  }
  return r.isEmpty ||
      r == roleSuperadmin ||
      kRolePermissions.containsKey(r) ||
      kCadmirRoles.contains(r);
}

/// `role_ids` профиля, которому можно верить: `null` — ключа нет или он
/// устарел ([roleIdsStale]).
List<String>? trustedRoleIds(StaffMember s) {
  final ids = s.roleIds;
  if (ids == null || roleIdsStale(s.role, ids)) return null;
  return ids;
}

/// Роли сотрудника: `role_ids`, а у профиля без них — его `role`, если это
/// роль каталога (так у всех профилей до 5д). Устаревший `role_ids`
/// ([roleIdsStale]) — как его нет: роль по подписи, а «Сменить роль»
/// перезапишет ключ.
List<String> assignedRoleIds(StaffMember s) {
  final ids = trustedRoleIds(s);
  if (ids != null) return ids;
  final r = s.role.trim();
  if (r.isEmpty || !kRolePermissions.containsKey(r)) return const <String>[];
  return <String>[catalogRoleId(r)];
}

/// Объединение прав ролей [roles] — в порядке мастер-списка.
List<String> rolesUnion(Iterable<RoleRef> roles) {
  final all = <String>{for (final r in roles) ...r.permissions};
  return <String>[
    for (final c in kAssignablePermissions)
      if (all.contains(c)) c,
  ];
}

/// Что записать в профиль при назначении ролей [roles] (первая — подпись
/// `role`). Права — объединение ролей (шаблон, как смена роли в 5а:
/// индивидуальные отличия окно «+X / −Y» показывает до записи).
///
/// `role_ids` пишется, только если без него не обойтись (несколько ролей
/// или роль клиники) или он уже лежит в профиле ([hadRoleIds]): удалить
/// ключ правила не дают — «ролей нет» записывается пустым списком.
///
/// `is_superuser` пишется, если роль — «Супер-админ» или флаг уже лежит в
/// профиле ([hadSuperFlag]). Профиль без флага и не-супер роль — ключ не
/// трогается (нет флага = не супер): иначе запись добавила бы ключ, а
/// ветка управляющего (`mgrUpdOk`, перечень разрешённых ключей) его не
/// пропускает — смена роли такого профиля управляющим получила бы отказ
/// (сведение 5д).
Map<String, Object?> roleAssignmentFields(
  List<RoleRef> roles, {
  required bool hadRoleIds,
  bool hadSuperFlag = true,
}) {
  final first = roles.isEmpty ? '' : roles.first.label;
  final superuser = roles.length == 1 && roles.single.isSuper;
  final needIds = roles.length > 1 || roles.any((r) => !r.catalog);
  return <String, Object?>{
    'role': first,
    'permissions': superuser ? const <String>[] : rolesUnion(roles),
    if (superuser || hadSuperFlag) 'is_superuser': superuser,
    if (needIds || hadRoleIds)
      'role_ids': <String>[for (final r in roles) r.id],
  };
}

// ── Конфликты (ТЗ 5.8) ──────────────────────────────────────────────────────

/// Опасные пары ([kRoleConflictPairs]) в наборе [perms], которые НЕ лежат
/// целиком внутри одной из назначенных ролей каталога [catalogRoles].
///
/// Пара внутри одной роли каталога заложена намеренно (Директор, Ресепшен,
/// Заведующий: у Rr71jv обе его пары внутри «Ресепшен»). Сложение разных
/// ролей и индивидуальный «+» (кассир с `+services.manage`) — предупреждение
/// с причиной, а не запрет.
List<(String, String)> roleConflicts(
  Iterable<String> perms, {
  required Iterable<String> catalogRoles,
}) {
  final p = perms.toSet();
  final inside = <Set<String>>[
    for (final r in catalogRoles)
      if (kRolePermissions[r] != null) kRolePermissions[r]!.toSet(),
  ];
  return <(String, String)>[
    for (final pair in kRoleConflictPairs)
      if (p.contains(pair.$1) &&
          p.contains(pair.$2) &&
          !inside.any((s) => s.contains(pair.$1) && s.contains(pair.$2)))
        pair,
  ];
}

/// Имена ролей каталога среди [roles].
List<String> catalogRoleNames(Iterable<RoleRef> roles) => <String>[
  for (final r in roles)
    if (r.catalog) r.label,
];

// ── Пределы управляющего клиникой (ТЗ 4.5, 5.3) ─────────────────────────────

/// Смотрящий на экран «Сотрудники» — держатель `staff.manage`, но не
/// супер-админ и не владелец платформы: его записи идут веткой
/// `staff.manage` правил, у которой свои пределы.
bool isManagerOnly({
  required bool superuser,
  required bool platformAdmin,
  required Iterable<String> permissions,
}) => !superuser && !platformAdmin && permissions.contains('staff.manage');

/// Коды, которые управляющий с правами [mine] не выдаёт и не снимает:
/// которых у него нет и запрещённые ([kManagerForbiddenPermissions]).
bool managerCodeLocked(String code, Iterable<String> mine) =>
    kManagerForbiddenPermissions.contains(code) || !mine.contains(code);

/// Нарушения правки прав [before] → [after] управляющим с правами [mine] —
/// ровно то, что проверяют правила (`mgrUpdOk`): добавленные коды — только
/// свои и не запрещённые; снятые — не запрещённые. Пусто — правила
/// пропустят.
List<String> managerRightsViolations(
  Iterable<String> before,
  Iterable<String> after,
  Iterable<String> mine,
) {
  final b = before.toSet();
  final a = after.toSet();
  final m = mine.toSet();
  final out = <String>{
    for (final c in a.difference(b))
      if (!m.contains(c) || kManagerForbiddenPermissions.contains(c)) c,
    for (final c in b.difference(a))
      if (kManagerForbiddenPermissions.contains(c)) c,
  };
  return <String>[
    for (final c in kAssignablePermissions)
      if (out.contains(c)) c,
    for (final c in out)
      if (!kAssignablePermissions.contains(c)) c,
  ];
}

/// Коды роли клиники [perms], из-за которых правила (`roleWriter`) не
/// примут запись роли управляющим с правами [mine]: правила проверяют
/// ВЕСЬ список роли после записи (не только изменённое) — каждый код у него
/// есть и не запрещён. Так и переименование, и архив роли, которую супер
/// собрал из «чужих» кодов, — запись супер-админа. Пусто — пропустят.
List<String> managerRoleWriteViolations(
  Iterable<String> perms,
  Iterable<String> mine,
) {
  final m = mine.toSet();
  return <String>[
    for (final c in perms.toSet())
      if (!m.contains(c) || kManagerForbiddenPermissions.contains(c)) c,
  ];
}

/// Может ли управляющий с правами [mine] назначить роль [role]: все её
/// коды — у него есть и не запрещены. Роли с такими кодами (Директор,
/// Заведующий лабораторией, Управляющий клиникой) назначает супер-админ.
bool managerCanAssign(RoleRef role, Iterable<String> mine) {
  if (role.isSuper) return false;
  final m = mine.toSet();
  return role.permissions.every(
    (c) => m.contains(c) && !kManagerForbiddenPermissions.contains(c),
  );
}

/// Почему управляющему нельзя назначить роль — словами (ТЗ 5.3).
String managerRoleLockReason(RoleRef role, Iterable<String> mine) {
  final m = mine.toSet();
  final forbidden = role.permissions
      .where(kManagerForbiddenPermissions.contains)
      .toList();
  final missing = role.permissions
      .where((c) => !m.contains(c) && !kManagerForbiddenPermissions.contains(c))
      .toList();
  if (forbidden.isNotEmpty) {
    return 'назначает супер-админ: в роли есть права, которые выдаёт только '
        'он (${forbidden.length})';
  }
  if (missing.isNotEmpty) {
    return 'назначает супер-админ: в роли есть права, которых нет у вас '
        '(${missing.length})';
  }
  return '';
}

// ── Разнос правки роли клиники носителям (ТЗ 5.8) ───────────────────────────

/// Новые права носителя при правке роли [roleId] с [oldRole] на [newRole]:
/// его индивидуальные «+» и «−» к объединению ролей сохраняются.
///
/// [perms] — права носителя сейчас; [others] — права его ОСТАЛЬНЫХ ролей
/// (кроме этой). «+» — коды сверх прежнего объединения, «−» — коды
/// прежнего объединения, которых у него нет. Новое = (новое объединение ∪
/// «+») − «−». Коды вне мастер-списка остаются как были. `null` —
/// писать нечего.
List<String>? propagatedPermissions({
  required List<String> perms,
  required Set<String> others,
  required Set<String> oldRole,
  required Set<String> newRole,
}) {
  final have = perms.toSet();
  final unionOld = <String>{...others, ...oldRole};
  final unionNew = <String>{...others, ...newRole};
  final plus = have.difference(unionOld);
  final minus = unionOld.difference(have);
  final next = <String>{...unionNew, ...plus}.difference(minus);
  final out = <String>[
    for (final c in kAssignablePermissions)
      if (next.contains(c)) c,
    for (final c in perms)
      if (!kAssignablePermissions.contains(c)) c,
  ];
  final same = out.length == perms.length && out.toSet().containsAll(have);
  return same ? null : out;
}

/// Носитель роли [roleId] — по `role_ids`, если ключу можно верить
/// ([trustedRoleIds]).
bool holdsRole(StaffMember s, String roleId) =>
    trustedRoleIds(s)?.contains(roleId) ?? false;
