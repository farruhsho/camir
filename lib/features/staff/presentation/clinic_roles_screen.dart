import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/clinic_roles_repository.dart';
import '../data/staff_repository.dart';
import '../domain/clinic_roles.dart';
import '../domain/staff_member.dart';
import 'staff_roles_ui.dart';
import 'staff_tile.dart';

/// Разнос правки роли клиники, который ещё не дошёл до всех носителей
/// (ТЗ 5.8): что было и что стало у роли, ссылка на запись журнала и кто
/// остался. Живёт, пока открыта вкладка: после перезагрузки остаток виден
/// у каждого носителя строкой «индивидуальные права … к роли» — и там же
/// «Привести к роли».
class PendingRolePropagation {
  const PendingRolePropagation({
    required this.roleId,
    required this.roleName,
    required this.roleChangeId,
    required this.before,
    required this.after,
    required this.uids,
  });

  final String roleId;
  final String roleName;
  final String roleChangeId;
  final Set<String> before;
  final Set<String> after;
  final List<String> uids;
}

/// Незаконченные разносы по id роли. Сбрасывается сменой клиники.
final pendingRolePropagationProvider =
    StateProvider<Map<String, PendingRolePropagation>>(
      (ref) => const <String, PendingRolePropagation>{},
    );

/// Честная полоса (ТЗ 5.8): сколько носителей ещё по прежней версии роли.
String pendingPropagationText(PendingRolePropagation p) =>
    'У ${p.uids.length} сотрудников права ещё по прежней версии роли '
    '«${p.roleName}».';

/// «Роли клиники» (фаза 5д, ТЗ 5.8): роли каталога — только чтение, свои
/// роли клиники — создать (в том числе «на основе» роли каталога),
/// изменить, в архив (удаления нет). Правка прав роли разносится носителям
/// по одному «профиль + журнал» на пакет.
class ClinicRolesScreen extends ConsumerWidget {
  const ClinicRolesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roles = ref.watch(clinicRolesProvider);
    final pending = ref.watch(pendingRolePropagationProvider);
    final staff =
        ref.watch(staffListProvider).valueOrNull ?? const <StaffMember>[];
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Роли клиники'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(clinicRolesProvider),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => editClinicRole(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Новая роль'),
      ),
      body: AsyncValueWidget<List<ClinicRole>>(
        value: roles,
        onRetry: () => ref.invalidate(clinicRolesProvider),
        builder: (list) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final p in pending.values)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: AppCard(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  pendingPropagationText(p),
                                  style: const TextStyle(
                                    color: AppColors.amber,
                                  ),
                                ),
                              ),
                              FilledButton(
                                onPressed: () =>
                                    continuePropagation(context, ref, p),
                                child: const Text('Продолжить'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    const Text(
                      'Права сотрудника — один список в его профиле: его '
                      'проверяет база. Роль — шаблон: при назначении права '
                      'ролей складываются и записываются в профиль, а правка '
                      'роли клиники разносится её носителям (их «+» и «−» '
                      'сохраняются).',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    ),
                    const SizedBox(height: 12),
                    const _Title('Свои роли клиники'),
                    if (list.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Своих ролей пока нет. «Новая роль» или «Создать на '
                          'основе…» у роли каталога.',
                          style: TextStyle(color: AppColors.sub),
                        ),
                      ),
                    for (final r in list)
                      _ClinicRoleTile(
                        role: r,
                        holders: staff.where((s) => holdsRole(s, r.id)).length,
                      ),
                    const SizedBox(height: 16),
                    const _Title('Роли каталога (общие, только чтение)'),
                    for (final name in kCadmirRoles)
                      _CatalogRoleTile(name: name),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.ink),
    ),
  );
}

String _labels(Iterable<String> codes) =>
    codes.map((c) => kPermissionLabels[c] ?? c).join(', ');

class _CatalogRoleTile extends ConsumerWidget {
  const _CatalogRoleTile({required this.name});
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final perms = permissionsForRole(name);
    final isSuper = isSuperRole(name);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                if (!isSuper)
                  TextButton(
                    onPressed: () => editClinicRole(context, ref, base: name),
                    child: const Text('Создать на основе…'),
                  ),
              ],
            ),
            Text(
              isSuper
                  ? 'Полный доступ флагом супер-админа, кроме явных прав '
                        'утверждения. Назначает только владелец платформы.'
                  : '${perms.length}: ${_labels(perms)}',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClinicRoleTile extends ConsumerWidget {
  const _ClinicRoleTile({required this.role, required this.holders});
  final ClinicRole role;
  final int holders;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        role.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (role.archived)
                        const StatusBadge('В архиве', kind: BadgeKind.neutral),
                    ],
                  ),
                  if (role.baseRole != null)
                    Text(
                      'на основе «${role.baseRole}»',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.sub,
                      ),
                    ),
                  Text(
                    '${role.permissions.length}: ${_labels(role.permissions)}',
                    style: const TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                  Text(
                    'Носителей: $holders',
                    style: const TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, color: AppColors.sub),
              onSelected: (v) {
                switch (v) {
                  case 'edit':
                    editClinicRole(context, ref, role: role);
                  case 'archive':
                    archiveClinicRole(context, ref, role);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Изменить…')),
                PopupMenuItem(
                  value: 'archive',
                  child: Text(role.archived ? 'Вернуть из архива' : 'В архив'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Новая роль, роль «на основе» роли каталога [base] или правка [role].
Future<void> editClinicRole(
  BuildContext context,
  WidgetRef ref, {
  ClinicRole? role,
  String? base,
}) async {
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final mine = viewer.managerPermissions;
  final locked = mine == null
      ? const <String>{}
      : <String>{
          for (final c in kAssignablePermissions)
            if (managerCodeLocked(c, mine)) c,
        };
  // Роль «на основе» у управляющего — без кодов, которые он не выдаёт:
  // роль с ними правила у него не примут (`roleWriter`), такую собирает
  // супер-админ. В существующей роли такие коды видны — снять их можно.
  final start =
      role?.permissions ??
      (base == null
          ? const <String>[]
          : <String>[
              for (final c in permissionsForRole(base))
                if (!locked.contains(c)) c,
            ]);
  final result = await showDialog<({String name, List<String> perms})>(
    context: context,
    builder: (_) => _RoleEditorDialog(
      title: role == null
          ? (base == null ? 'Новая роль' : 'Новая роль на основе «$base»')
          : 'Роль «${role.name}»',
      name: role?.name ?? '',
      permissions: start,
      locked: locked,
    ),
  );
  if (result == null || !context.mounted) return;
  // Управляющий: роль только из своих кодов и без запрещённых — весь
  // список после записи (правила `roleWriter`).
  if (mine != null) {
    final bad = managerRoleWriteViolations(result.perms, mine);
    if (bad.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Эту роль составляет супер-админ: в ней права, которые вы не '
            'выдаёте и не снимаете — ${_labels(bad)}.',
          ),
          backgroundColor: AppColors.red,
        ),
      );
      return;
    }
  }
  final conflicts = roleConflicts(result.perms, catalogRoles: const <String>[]);
  String? reason;
  if (conflicts.isNotEmpty) {
    reason = await askConflictReason(context, conflicts);
    if (reason == null) return;
  }
  if (!context.mounted) return;
  final repo = ref.read(clinicRolesRepositoryProvider);
  final messenger = ScaffoldMessenger.of(context);
  try {
    if (role == null) {
      final clinic = ClinicScope.current;
      if (clinic == null || clinic.isEmpty) {
        throw const ClinicRoleException('Клиника не выбрана.');
      }
      await repo.create(
        clinicId: clinic,
        name: result.name,
        permissions: result.perms,
        baseRole: base,
        reason: reason,
      );
      ref.invalidate(clinicRolesProvider);
      messenger.showSnackBar(
        SnackBar(content: Text('Роль «${result.name.trim()}» создана.')),
      );
      return;
    }
    final w = await repo.update(
      role.id,
      name: result.name,
      permissions: result.perms,
      reason: reason,
    );
    ref.invalidate(clinicRolesProvider);
    if (!w.written) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Изменений нет — ничего не записано.')),
      );
      return;
    }
    if (!w.permissionsChanged || !context.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('Роль сохранена.')));
      return;
    }
    final staff = await ref.read(staffListProvider.future);
    final holders = staff.where((s) => holdsRole(s, role.id)).toList();
    if (!context.mounted) return;
    await continuePropagation(
      context,
      ref,
      PendingRolePropagation(
        roleId: role.id,
        roleName: result.name.trim(),
        roleChangeId: w.auditId,
        before: w.before,
        after: w.after,
        uids: [for (final h in holders) h.uid],
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

/// Разносит правку роли оставшимся носителям [p] и обновляет полосу.
Future<void> continuePropagation(
  BuildContext context,
  WidgetRef ref,
  PendingRolePropagation p,
) async {
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final messenger = ScaffoldMessenger.of(context);
  final staff = await ref.read(staffListProvider.future);
  final clinicRoles = await ref.read(clinicRolesProvider.future);
  final holders = staff.where((s) => p.uids.contains(s.uid)).toList();
  final r = await ref
      .read(staffRepositoryProvider)
      .propagateRole(
        roleId: p.roleId,
        roleName: p.roleName,
        roleChangeId: p.roleChangeId,
        oldPermissions: p.before,
        newPermissions: p.after,
        holders: holders,
        clinicRoles: clinicRoles,
        managerPermissions: viewer.managerPermissions,
      );
  final left = <String>[...r.skipped, ...r.failed];
  final map = <String, PendingRolePropagation>{
    ...ref.read(pendingRolePropagationProvider),
  };
  if (left.isEmpty) {
    map.remove(p.roleId);
  } else {
    map[p.roleId] = PendingRolePropagation(
      roleId: p.roleId,
      roleName: p.roleName,
      roleChangeId: p.roleChangeId,
      before: p.before,
      after: p.after,
      uids: left,
    );
  }
  ref.read(pendingRolePropagationProvider.notifier).state = map;
  ref.invalidate(staffListProvider);
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        <String>[
          'Роль сохранена. Права обновлены у ${r.done.length} из '
              '${holders.length} носителей.',
          if (r.skipped.isNotEmpty)
            'У ${r.skipped.length} — правку делает другой администратор '
                '(ваш собственный профиль или права, которые вы не выдаёте).',
          if (r.failed.isNotEmpty)
            'У ${r.failed.length} — не удалось (связь или отказ базы): '
                '«Продолжить» на полосе вверху.',
        ].join(' '),
      ),
      backgroundColor: left.isEmpty ? null : AppColors.red,
      duration: const Duration(seconds: 8),
    ),
  );
}

/// «В архив» / «Вернуть из архива»: новым сотрудникам архивную роль не
/// назначить, у носителей она остаётся. Удаления нет.
Future<void> archiveClinicRole(
  BuildContext context,
  WidgetRef ref,
  ClinicRole role,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final mine = StaffViewer.of(
    ref.read(authControllerProvider).user,
  ).managerPermissions;
  final bad = mine == null
      ? const <String>[]
      : managerRoleWriteViolations(role.permissions, mine);
  if (bad.isNotEmpty) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Эту роль ведёт супер-админ: в ней права, которые вы не выдаёте — '
          '${_labels(bad)}.',
        ),
        backgroundColor: AppColors.red,
      ),
    );
    return;
  }
  try {
    await ref
        .read(clinicRolesRepositoryProvider)
        .update(role.id, archived: !role.archived);
    ref.invalidate(clinicRolesProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          role.archived
              ? 'Роль «${role.name}» снова можно назначать.'
              : 'Роль «${role.name}» в архиве: новым сотрудникам её не '
                    'назначить, у носителей она остаётся.',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

class _RoleEditorDialog extends StatefulWidget {
  const _RoleEditorDialog({
    required this.title,
    required this.name,
    required this.permissions,
    required this.locked,
  });

  final String title;
  final String name;
  final List<String> permissions;
  final Set<String> locked;

  @override
  State<_RoleEditorDialog> createState() => _RoleEditorDialogState();
}

class _RoleEditorDialogState extends State<_RoleEditorDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.name,
  );
  late final Set<String> _selected = {
    ...widget.permissions.where(kAssignablePermissions.contains),
  };
  bool _matrix = false;
  String? _error;

  /// Закрытые галочки сейчас: код, который управляющий не выдаёт, можно
  /// только СНЯТЬ (роль с ним правила у него не примут), поставить — нет.
  Set<String> get _lockedNow => widget.locked.difference(_selected);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: _matrix ? 900 : 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                maxLength: kClinicRoleNameMax,
                decoration: InputDecoration(
                  labelText: 'Название роли',
                  isDense: true,
                  errorText: _error,
                ),
              ),
              if (widget.locked.isNotEmpty)
                const Text(
                  'Закрытые галочки — права, которых нет у вас, и права, '
                  'которые выдаёт только супер-админ.',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => setState(() => _matrix = !_matrix),
                  icon: Icon(
                    _matrix ? Icons.list : Icons.grid_on_outlined,
                    size: 18,
                  ),
                  label: Text(_matrix ? 'Списком' : 'Матрицей'),
                ),
              ),
              if (_matrix)
                PermissionMatrixView(
                  selected: _selected,
                  locked: _lockedNow,
                  onChanged: (c, on) => setState(() {
                    on ? _selected.add(c) : _selected.remove(c);
                  }),
                )
              else
                for (final code in kAssignablePermissions)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(kPermissionLabels[code] ?? code),
                    subtitle: widget.locked.contains(code)
                        ? const Text(
                            kManagerLockedCodeHint,
                            style: TextStyle(fontSize: 11.5),
                          )
                        : null,
                    value: _selected.contains(code),
                    onChanged: _lockedNow.contains(code)
                        ? null
                        : (on) => setState(() {
                            on == true
                                ? _selected.add(code)
                                : _selected.remove(code);
                          }),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            final problem = clinicRoleNameProblem(_name.text);
            if (problem != null) {
              setState(() => _error = problem);
              return;
            }
            Navigator.pop(context, (
              name: _name.text.trim(),
              perms: <String>[
                for (final c in kAssignablePermissions)
                  if (_selected.contains(c)) c,
              ],
            ));
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
