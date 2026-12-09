import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/permission_matrix.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../core/auth/ui_only_permissions.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../../core/auth/module_access.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/clinic_roles_repository.dart';
import '../data/staff_repository.dart';
import '../domain/clinic_roles.dart';
import '../domain/staff_member.dart';
import '../domain/staff_rights.dart';
import 'staff_tile.dart';

/// Экран «Сотрудники» у управляющего клиникой и несколько ролей (фаза 5д
/// «Ибн Сина», docs/ibn_sina/PHASE5_TZ.md 4.5, 5.3, 5.8).
///
/// Здесь — то, что зависит от того, КТО смотрит: супер-админ и владелец
/// платформы — как раньше; держатель `staff.manage` (не супер) — в пределах
/// ветки правил `staff.manage`: раздаёт только свои коды, не трогает
/// запрещённые ([kManagerForbiddenPermissions]), супер-админов и владельца,
/// включает обратно только того, кого заблокировал не супер. Кнопка, которой
/// правила откажут, хуже её отсутствия — поэтому она закрыта и подписана.

/// Кто смотрит на «Сотрудников».
class StaffViewer {
  const StaffViewer({
    required this.superuser,
    required this.platformAdmin,
    required this.permissions,
  });

  factory StaffViewer.of(AuthUser? u) => StaffViewer(
    superuser: u?.isSuperuser ?? false,
    platformAdmin: u?.isPlatformAdmin ?? false,
    // ПОСТОЯННЫЕ коды (фаза 5е): правила ветки `staff.manage` сверяют
    // выдаваемое со `staff.permissions` автора, а не с его временными
    // кодами (`mgrUpdOk`, `mgrTempKeysOk`). Временный код управляющего
    // галочку другому не откроет.
    permissions: <String>{
      for (final c in u?.permissions ?? const <String>[])
        if (!(u?.tempUntil.containsKey(c) ?? false)) c,
    },
  );

  final bool superuser;
  final bool platformAdmin;

  /// Свои ПОСТОЯННЫЕ права (`staff.permissions`, без временных 5е).
  final Set<String> permissions;

  /// Управляющий клиникой: `staff.manage` без флагов супера и владельца.
  bool get managerOnly => isManagerOnly(
    superuser: superuser,
    platformAdmin: platformAdmin,
    permissions: permissions,
  );

  /// Права управляющего — для проверок; у супера и владельца `null`.
  Set<String>? get managerPermissions => managerOnly ? permissions : null;
}

/// Почему управляющему не разблокировать [s] — или `null`, если можно (или
/// смотрит не управляющий). Правила: включает только того, кого заблокировал
/// НЕ супер и видом «заблокирован»; отключённого до 5б (вид не записан) —
/// только супер.
String? managerUnblockLock(StaffMember s, StaffViewer v) {
  if (!v.managerOnly || !s.disabled) return null;
  if (s.disabledKind == null || s.blockedBySuper == null) {
    return 'Разблокирует супер-админ: доступ закрыт до записи вида блокировки.';
  }
  if (s.disabledKind != 'blocked') {
    return 'Разблокирует супер-админ: сотрудник деактивирован.';
  }
  if (s.blockedBySuper != false) {
    return 'Разблокирует супер-админ: доступ закрыл супер-админ.';
  }
  return null;
}

/// Подпись под закрытой галочкой у управляющего (ТЗ 5.3).
const String kManagerLockedCodeHint = 'выдаёт супер-админ';

/// Строка в выборе роли у управляющего (ТЗ 5.3): почему часть ролей
/// закрыта.
const String kManagerRolesNote =
    'Роли с правами, которых у вас нет, и с правами, которые выдаёт только '
    'супер-админ (управление персоналом и настройками, утверждение '
    'результатов и норм, исключения кассы), назначает супер-админ — '
    'например «Директор», «Заведующий лабораторией», «Управляющий '
    'клиникой».';

/// Окно предупреждения о конфликтах прав (ТЗ 5.8) — не запрет: причина
/// обязательна и уходит в журнал. `null` — отменили.
Future<String?> askConflictReason(
  BuildContext context,
  List<(String, String)> conflicts,
) {
  String l(String c) => kPermissionLabels[c] ?? c;
  final lines = conflicts
      .map((p) => '• «${l(p.$1)}» и «${l(p.$2)}»')
      .join('\n');
  return askReason(
    context,
    title: 'Опасное сочетание прав',
    message:
        'В итоговом наборе прав есть сочетания, которые каталог ролей '
        'разводит по разным людям:\n$lines\n\nЭто не запрет: укажите '
        'причину — она попадёт в журнал изменений.',
    hint: 'временно замещает, маленькая смена…',
    confirmText: 'Сохранить с причиной',
    minLength: kBlockReasonMin,
    maxLength: kBlockReasonMax,
  );
}

/// Роли каталога для выбора (без «Супер-админ», если [superadminAllowed]
/// ложно) и роли клиники (без архивных, кроме уже назначенных [current]).
List<RoleRef> roleOptions({
  required bool labWorkflowOn,
  required bool superadminAllowed,
  required List<ClinicRole> clinicRoles,
  List<String> current = const <String>[],
}) => <RoleRef>[
  for (final name in roleChoicesFor(
    labWorkflowOn: labWorkflowOn,
    superadminAllowed: superadminAllowed,
  ).keys)
    if (name.isNotEmpty) ?catalogRoleRef(name),
  for (final r in clinicRoles)
    if (!r.archived || current.contains(r.id)) clinicRoleRef(r),
];

/// Текст «роли не загружены» для «Сменить роль» ([changeStaffRoles]).
String rolesNotLoadedNote(StaffMember s) => s.clinicId == ClinicScope.current
    ? 'Роли клиники не загружены — обновите страницу и откройте окно снова. '
          'Без них текущая роль сотрудника пропала бы при сохранении.'
    : 'Роли этой клиники не загружены: у сотрудника другой клиники роль '
          'клиники меняется из этой клиники.';

/// «Сменить роль» с несколькими ролями (фаза 5д, ТЗ 5.3, 5.8): основная
/// роль — выпадашкой (подпись `role`), дополнительные — галочками (до
/// [kRoleIdsMax] всего). Затем окно «+X / −Y» ([confirmRolesChange]),
/// предупреждение о конфликтах с причиной и запись одним пакетом с журналом.
Future<void> changeStaffRoles(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final superOk = viewer.platformAdmin;
  final clinicRoles = s.clinicId == ClinicScope.current
      ? (ref.read(clinicRolesProvider).valueOrNull ?? const <ClinicRole>[])
      : const <ClinicRole>[];
  final assigned = assignedRoleIds(s);
  var primary = assigned.isNotEmpty
      ? assigned.first
      : (kRoleChoices.containsKey(s.role) && s.role.isNotEmpty
            ? catalogRoleId(s.role)
            : '');
  if (s.isSuperuser) primary = catalogRoleId(roleSuperadmin);
  final extra = <String>{...assigned.skip(1)};
  final labOn =
      s.clinicId != ClinicScope.current || ref.read(labWorkflowOnProvider);
  final options = roleOptions(
    labWorkflowOn: labOn,
    superadminAllowed: superOk,
    clinicRoles: clinicRoles,
    current: assigned,
  );
  // Текущие роли — в списке, даже если выбрать их снова нельзя.
  RoleRef? refOf(String id) {
    for (final o in options) {
      if (o.id == id) return o;
    }
    return resolveRoleId(id, clinicRoles);
  }

  // Роль, которую не удалось разобрать (роли клиники ещё грузятся или не
  // загрузились; сотрудник другой клиники в списке владельца платформы), —
  // окно не открываем: выпадашке не на что встать, а «Сохранить» молча
  // выбросил бы эту роль из role_ids вместе с её правами (ревью 5д).
  final unresolved = <String>[
    for (final id in <String>{primary, ...extra})
      if (id.isNotEmpty && refOf(id) == null) id,
  ];
  if (unresolved.isNotEmpty) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Роль: ${s.fullName.isEmpty ? s.email : s.fullName}'),
        content: Text(rolesNotLoadedNote(s)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
    return;
  }
  final current = <RoleRef>[
    for (final id in <String>{primary, ...extra})
      if (id.isNotEmpty) ?refOf(id),
  ];
  final dropdown = <RoleRef>[
    ...options,
    for (final r in current)
      if (!options.any((o) => o.id == r.id)) r,
  ];
  bool enabled(RoleRef r) {
    if (r.isSuper && !superOk) return false;
    final mine = viewer.managerPermissions;
    return mine == null || managerCanAssign(r, mine);
  }

  var multi = extra.isNotEmpty;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final p = primary.isEmpty ? null : refOf(primary);
        final primarySuper = p?.isSuper ?? false;
        // Основная роль не разобралась — не сохранять (иначе она пропала бы
        // из записи молча).
        final canSave =
            (primary.isEmpty || p != null) &&
            (p == null || enabled(p)) &&
            extra.every((id) => refOf(id) != null && enabled(refOf(id)!)) &&
            1 + extra.length <= kRoleIdsMax;
        return AlertDialog(
          title: Text('Роль: ${s.fullName.isEmpty ? s.email : s.fullName}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: primary,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Роль'),
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(kRoleChoices['']!),
                      ),
                      for (final r in dropdown)
                        DropdownMenuItem(
                          value: r.id,
                          enabled: enabled(r),
                          child: Text(
                            r.catalog ? r.label : '${r.label} (роль клиники)',
                          ),
                        ),
                    ],
                    onChanged: (v) => setLocal(() {
                      primary = v ?? '';
                      extra.remove(primary);
                      if (refOf(primary)?.isSuper ?? false) extra.clear();
                    }),
                  ),
                  if (!superOk) ...[
                    const SizedBox(height: 8),
                    const Text(
                      kSuperadminByOwnerNote,
                      style: TextStyle(fontSize: 12, color: AppColors.sub),
                    ),
                  ],
                  if (viewer.managerOnly) ...[
                    const SizedBox(height: 6),
                    const Text(
                      kManagerRolesNote,
                      style: TextStyle(fontSize: 12, color: AppColors.sub),
                    ),
                  ],
                  if (!primarySuper && primary.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    if (!multi)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => setLocal(() => multi = true),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Несколько ролей…'),
                        ),
                      )
                    else ...[
                      Text(
                        'Дополнительные роли (всего не больше $kRoleIdsMax). '
                        'Права станут объединением ролей.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.sub,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final r in dropdown)
                            if (r.id != primary && !r.isSuper)
                              FilterChip(
                                key: ValueKey('extra_role_${r.id}'),
                                label: Text(r.label),
                                selected: extra.contains(r.id),
                                onSelected:
                                    !enabled(r) ||
                                        (!extra.contains(r.id) &&
                                            1 + extra.length >= kRoleIdsMax)
                                    ? null
                                    : (on) => setLocal(() {
                                        on
                                            ? extra.add(r.id)
                                            : extra.remove(r.id);
                                      }),
                              ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: canSave ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Сохранить'),
            ),
          ],
        );
      },
    ),
  );
  if (ok != true || !context.mounted) return;
  final roles = <RoleRef>[
    if (primary.isNotEmpty) ?refOf(primary),
    for (final id in extra) ?refOf(id),
  ];
  final reason = await confirmRolesChange(
    context,
    s,
    roles,
    superadminAllowed: superOk,
    viewer: viewer,
    hidden: hiddenStaffPermissions(
      s,
      kkmOn: ref.read(kkmEnabledProvider),
      labWorkflowOn: ref.read(labWorkflowOnProvider),
    ),
  );
  if (reason == null || !context.mounted) return;
  try {
    await ref
        .read(staffRepositoryProvider)
        .updateRoles(s.uid, roles, reason: reason.isEmpty ? null : reason);
    if (context.mounted) ref.invalidate(staffListProvider);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// Окно подтверждения смены ролей: супер-флаг, «+X / −Y», затем — если в
/// итоговом наборе есть опасная пара вне одной роли каталога — причина
/// ([askConflictReason]). Возвращает причину (`''` — конфликтов нет) или
/// `null` — отменили.
///
/// У управляющего: если запись снимет или добавит код, который правила ему
/// не дадут тронуть, окно это перечисляет и «Сменить роль» закрыта.
Future<String?> confirmRolesChange(
  BuildContext context,
  StaffMember s,
  List<RoleRef> roles, {
  required bool superadminAllowed,
  StaffViewer? viewer,
  Set<String> hidden = const <String>{},
}) async {
  final p = rolesChangePreview(s, roles, hidden: hidden);
  final willBeSuper = roles.length == 1 && roles.single.isSuper;
  final next = willBeSuper ? const <String>[] : rolesUnion(roles);
  final mine = viewer?.managerPermissions;
  final violations = mine == null
      ? const <String>[]
      : managerRightsViolations(s.permissions, next, mine);
  String roleName(String r) => r.trim().isEmpty ? 'без роли' : r;
  String labels(List<String> codes) =>
      codes.map((c) => kPermissionLabels[c] ?? c).join(', ');
  final who = s.fullName.isEmpty ? s.email : s.fullName;
  final names = roles.isEmpty
      ? 'без роли'
      : roles.map((r) => r.label).join(' + ');
  final superLine = p.superLine;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Смена роли: $who'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (superLine != null) ...[
                Text(
                  superLine,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.amber,
                  ),
                ),
                if (p.superChange == false && !superadminAllowed) ...[
                  const SizedBox(height: 4),
                  const Text(
                    kSuperDemoteByOwnerOnlyNote,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.amber,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],
              Text(
                '«${roleName(s.displayRole == 'Без роли' ? '' : s.role)}» → '
                '«$names». Права станут '
                '${roles.length > 1 ? 'объединением прав ролей' : 'правами роли'}'
                ': ${p.diff.full} к действующим сейчас.',
              ),
              if (p.diff.added.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Добавится (${p.diff.added.length}): '
                  '${labels(p.diff.added)}.',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ],
              if (p.diff.removed.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Снимется (${p.diff.removed.length}): '
                  '${labels(p.diff.removed)}.',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.red),
                ),
              ],
              if (p.droppedForeign.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Снимутся и коды вне списка прав '
                  '(${p.droppedForeign.length}): '
                  '${p.droppedForeign.join(', ')}.',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.red),
                ),
              ],
              if (p.diff.isEmpty &&
                  p.droppedForeign.isEmpty &&
                  superLine == null) ...[
                const SizedBox(height: 8),
                const Text(
                  'Права не изменятся.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ],
              if (violations.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Эту смену роли делает супер-админ: она затронет права, '
                  'которые вы не выдаёте и не снимаете — '
                  '${labels(violations)}.',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.red,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: violations.isEmpty ? () => Navigator.pop(ctx, true) : null,
          child: const Text('Сменить роль'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  final conflicts = roleConflicts(next, catalogRoles: catalogRoleNames(roles));
  if (conflicts.isEmpty) return '';
  return askConflictReason(context, conflicts);
}

/// Показывать ли «Привести к роли» у [s]: права отличаются от
/// объединения его ролей, роли известны, это не супер-админ (его права —
/// флаг) и не владелец платформы (ТЗ 5.3). Возвращает права мастер-списка
/// после приведения или `null`.
///
/// [hidden] — коды выключенных модулей ([hiddenStaffPermissions]), те же,
/// что прячет плитка: в сравнении они не участвуют и приведением не
/// трогаются (остаются как в профиле). Иначе плашка «индивидуальные права
/// у N» и пункт меню находили отличие, которого не видно ни на одной
/// плитке, и «Привести к роли» молча менял невидимый код (ревью 5д).
/// Устаревший `role_ids` ([roleIdsStale]) — приводить не к чему: сначала
/// «Сменить роль».
List<String>? rolesUnionFor(
  StaffMember s,
  List<ClinicRole> clinicRoles, {
  Set<String> hidden = const <String>{},
}) {
  if (s.isSuperuser || s.isPlatformAdmin) return null;
  final raw = s.roleIds;
  if (raw != null && roleIdsStale(s.role, raw)) return null;
  final ids = assignedRoleIds(s);
  if (ids.isEmpty) return null;
  final refs = [for (final id in ids) resolveRoleId(id, clinicRoles)];
  if (refs.any((r) => r == null)) return null;
  final union = rolesUnion(refs.whereType<RoleRef>()).toSet();
  // Коды вне мастер-списка не трогаем: их права не даёт никто.
  final have = s.permissions.where(kAssignablePermissions.contains).toSet();
  final target = <String>[
    for (final c in kAssignablePermissions)
      if (hidden.contains(c) ? have.contains(c) : union.contains(c)) c,
  ];
  if (have.length == target.length && have.containsAll(target)) return null;
  return target;
}

/// «Привести к роли» — ОДИН сотрудник (ТЗ 5.3): окно перечисляет,
/// что добавится и что снимется, просит причину и пишет журнал.
Future<void> resetStaffRightsToRoles(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final clinicRoles = s.clinicId == ClinicScope.current
      ? (ref.read(clinicRolesProvider).valueOrNull ?? const <ClinicRole>[])
      : const <ClinicRole>[];
  final union = rolesUnionFor(
    s,
    clinicRoles,
    hidden: hiddenStaffPermissions(
      s,
      kkmOn: ref.read(kkmEnabledProvider),
      labWorkflowOn: ref.read(labWorkflowOnProvider),
    ),
  );
  if (union == null) return;
  final target = <String>[
    ...union,
    for (final c in s.permissions)
      if (!kAssignablePermissions.contains(c)) c,
  ];
  final d = rightsDiff(target, s.permissions);
  final mine = viewer.managerPermissions;
  final violations = mine == null
      ? const <String>[]
      : managerRightsViolations(s.permissions, target, mine);
  String labels(List<String> codes) =>
      codes.map((c) => kPermissionLabels[c] ?? c).join(', ');
  final who = s.fullName.isEmpty ? s.email : s.fullName;
  if (violations.isNotEmpty) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Привести к роли: $who'),
        content: Text(
          'Это делает супер-админ: запись затронет права, которые вы не '
          'выдаёте и не снимаете — ${labels(violations)}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
    return;
  }
  final reason = await askReason(
    context,
    title: 'Привести к роли: $who?',
    message: <String>[
      'Индивидуальные отличия от ролей будут сняты.',
      if (d.added.isNotEmpty)
        'Добавится (${d.added.length}): ${labels(d.added)}.',
      if (d.removed.isNotEmpty)
        'Снимется (${d.removed.length}): ${labels(d.removed)}.',
    ].join('\n'),
    hint: 'права выданы по ошибке, вернулся к обычной работе…',
    confirmText: 'Привести к роли',
    minLength: kBlockReasonMin,
    maxLength: kBlockReasonMax,
  );
  if (reason == null || !context.mounted) return;
  try {
    await ref
        .read(staffRepositoryProvider)
        .resetToRoles(s.uid, target, reason: reason);
    if (context.mounted) ref.invalidate(staffListProvider);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// Сколько РАБОТАЮЩИХ сотрудников с индивидуальными правами (ТЗ 5.3:
/// отключённых в общий счёт не включать). [hiddenOf] — скрытые коды
/// сотрудника, те же, что у плитки ([hiddenStaffPermissions]): счёт
/// обязан сходиться с тем, что видно на плитках (ревью 5д).
int individualRightsCount(
  List<StaffMember> staff, {
  List<ClinicRole> clinicRoles = const <ClinicRole>[],
  Set<String> Function(StaffMember s)? hiddenOf,
}) => staff
    .where(
      (s) =>
          !s.disabled &&
          rolesUnionFor(
                s,
                clinicRoles,
                hidden: hiddenOf?.call(s) ?? const <String>{},
              ) !=
              null,
    )
    .length;

/// Матрица прав (ТЗ 5.8): строки — разделы, столбцы — действия. Клетка с
/// кодом — галочка; без кода — серая подпись или «—». Коды «только
/// интерфейс» помечены. [locked] — галочки, которые этот человек не может
/// менять (управляющий; модули выключены — [hidden] их не показывает).
class PermissionMatrixView extends StatelessWidget {
  const PermissionMatrixView({
    super.key,
    required this.selected,
    required this.onChanged,
    this.locked = const <String>{},
    this.hidden = const <String>{},
  });

  final Set<String> selected;
  final void Function(String code, bool on) onChanged;
  final Set<String> locked;
  final Set<String> hidden;

  @override
  Widget build(BuildContext context) {
    const cellW = 92.0;
    const firstW = 150.0;
    final rows = <PermissionMatrixRow>[
      for (final r in kPermissionMatrix)
        if (r.codes.values.any((c) => !hidden.contains(c))) r,
    ];
    Widget header(MatrixAction a) => SizedBox(
      width: cellW,
      child: Column(
        children: [
          Text(
            a.label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
          ),
          if (a.note != null)
            Text(
              a.note!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 10, color: AppColors.sub),
            ),
        ],
      ),
    );
    Widget cell(PermissionMatrixRow r, MatrixAction a) {
      final code = r.codes[a];
      if (code == null || hidden.contains(code)) {
        final note = r.notes[a];
        return SizedBox(
          width: cellW,
          child: Text(
            note == null ? '—' : 'нет отдельного права: $note',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, color: AppColors.sub),
          ),
        );
      }
      final isLocked = locked.contains(code);
      final tip = <String>[
        kPermissionLabels[code] ?? code,
        if (kUiOnlyPermissions.containsKey(code)) 'только интерфейс',
        if (isLocked) kManagerLockedCodeHint,
      ].join(' — ');
      return SizedBox(
        width: cellW,
        child: Tooltip(
          message: tip,
          child: Column(
            children: [
              Checkbox(
                key: ValueKey('matrix_$code'),
                value: selected.contains(code),
                onChanged: isLocked ? null : (v) => onChanged(code, v == true),
              ),
              if (kUiOnlyPermissions.containsKey(code))
                const Text(
                  'только интерфейс',
                  style: TextStyle(fontSize: 9.5, color: AppColors.amber),
                ),
              if (isLocked)
                const Text(
                  kManagerLockedCodeHint,
                  style: TextStyle(fontSize: 9.5, color: AppColors.sub),
                ),
            ],
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(width: firstW),
              for (final a in MatrixAction.values) header(a),
            ],
          ),
          const Divider(height: 8),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: firstW,
                    child: Text(
                      r.section,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  for (final a in MatrixAction.values) cell(r, a),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
