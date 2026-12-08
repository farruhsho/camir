/// Права сотрудника против шаблона роли — для плитки «Сотрудники», окна
/// смены роли и редактора «Права» (docs/ibn_sina/PHASE5_TZ.md, 5.3).
///
/// ЗАЧЕМ. С фазы 5а права сотрудника — сохранённый список, а роль — шаблон.
/// Отличие от шаблона — не ошибка (решение владельца 1), но его должно быть
/// видно: раньше вместо этого висела общая плашка «права расходятся с
/// ролью» с кнопкой массово стереть все отличия.
library;

import '../../../core/auth/role_catalog.dart';
import 'clinic_roles.dart';
import 'staff_member.dart';

/// Отличие набора прав от другого набора: [added] — есть в первом, нет во
/// втором; [removed] — наоборот. Порядок — мастер-списка.
class RightsDiff {
  const RightsDiff(this.added, this.removed);

  final List<String> added;
  final List<String> removed;

  bool get isEmpty => added.isEmpty && removed.isEmpty;

  /// «+2 / −1», «−11», «+3» — только ненулевые части (плитка).
  String get compact => <String>[
    if (added.isNotEmpty) '+${added.length}',
    if (removed.isNotEmpty) '−${removed.length}',
  ].join(' / ');

  /// «+0 / −20» — обе части всегда (окно смены роли).
  String get full => '+${added.length} / −${removed.length}';
}

/// [have] против [want] по мастер-списку назначаемых прав.
///
/// Считаются только коды [kAssignablePermissions] вне [hidden]:
/// * `clinics.manage` у владельца платформы выводится из флага, а не из
///   списка, — «+1 к роли» у каждого владельца было бы шумом;
/// * незнакомые коды правила не проверяют — права они не дают;
/// * коды выключенного модуля ([hidden]) не видны и в редакторе «Права»,
///   иначе «+1» указывал бы на галочку, которой на экране нет.
RightsDiff rightsDiff(
  Iterable<String> have,
  Iterable<String> want, {
  Set<String> hidden = const <String>{},
}) {
  final h = have.toSet();
  final w = want.toSet();
  bool counted(String c) => !hidden.contains(c);
  return RightsDiff(
    <String>[
      for (final c in kAssignablePermissions)
        if (counted(c) && h.contains(c) && !w.contains(c)) c,
    ],
    <String>[
      for (final c in kAssignablePermissions)
        if (counted(c) && w.contains(c) && !h.contains(c)) c,
    ],
  );
}

/// Строка плитки об индивидуальных правах или `null` — сказать нечего.
///
/// * Поля `permissions` нет (и не супер-админ) — «права не записаны —
///   назначьте роль» (ТЗ 3.6): для правил это пустой список, но причина
///   другая — права никто не назначал.
/// * Без роли — сколько прав выдано галочками.
/// * Роль не из каталога — шаблона нет, сравнивать не с чем.
/// * Иначе — «индивидуальные права: +X / −Y к роли „…“», если набор
///   отличается от шаблона роли.
/// * У супер-админа считаются только явные коды утверждения
///   ([kExplicitOnlyPermissions]): всё остальное даёт супер-флаг (правила
///   `permAs`, клиент `can`), и обычный код в его списке ничего не меняет.
///   Раньше отключённый владелец rdqeee (снимок прода, 21 старый код)
///   показывался «индивидуальные права: +21 к роли „Супер-админ“» — плитка
///   говорила об отличиях, которые ничего не дают (ревью 5а).
///
/// С 5д у сотрудника бывает несколько ролей (`role_ids`, роли каталога и
/// клиники): сравнение — с ОБЪЕДИНЕНИЕМ его ролей; роли клиники берутся из
/// [clinicRoles]. Роль клиники не найдена (не загружена, чужая клиника) —
/// сравнивать не с чем, так и сказано. `role_ids` не сходится с подписью
/// (`roleIdsStale`) — так и сказано: роли надо назначить заново.
String? individualRightsLine(
  StaffMember s, {
  Set<String> hidden = const <String>{},
  List<ClinicRole> clinicRoles = const <ClinicRole>[],
}) {
  if (!s.permissionsRecorded && !s.isSuperuser) {
    return 'права не записаны — назначьте роль';
  }
  final skip = s.isSuperuser
      ? <String>{
          ...hidden,
          for (final c in kAssignablePermissions)
            if (!kExplicitOnlyPermissions.contains(c)) c,
        }
      : hidden;
  final raw = s.roleIds;
  // Устаревший role_ids (ревью 5д: смена роли прежним клиентом) — сравнивать
  // не с чем: ни с ним, ни с подписью (права могли выдать по любой из них).
  if (raw != null && roleIdsStale(s.role, raw)) {
    return 'роли в профиле расходятся — назначьте роль заново';
  }
  final ids = raw;
  if (ids != null && ids.isNotEmpty) {
    final refs = [for (final id in ids) resolveRoleId(id, clinicRoles)];
    if (refs.any((r) => r == null)) {
      return 'роль клиники не найдена — права только из профиля';
    }
    final roles = refs.whereType<RoleRef>().toList();
    final d = rightsDiff(s.permissions, rolesUnion(roles), hidden: skip);
    if (d.isEmpty) return null;
    final names = roles.map((r) => '„${r.label}“').join(', ');
    return 'индивидуальные права: ${d.compact} к '
        '${roles.length == 1 ? 'роли' : 'ролям'} $names';
  }
  final role = s.role.trim();
  if (role.isEmpty) {
    final n = rightsDiff(
      s.permissions,
      const <String>[],
      hidden: skip,
    ).added.length;
    return n == 0 ? null : 'индивидуальные права: $n, роль не назначена';
  }
  if (!kRolePermissions.containsKey(role)) {
    return 'роль „$role“ не из каталога — права только из профиля';
  }
  final d = rightsDiff(s.permissions, permissionsForRole(role), hidden: skip);
  if (d.isEmpty) return null;
  return 'индивидуальные права: ${d.compact} к роли „$role“';
}

/// Что сотрудник МОЖЕТ по набору [list] и супер-флагу [superuser] — коды
/// мастер-списка, которые у него действуют (правила `permAs` и
/// `hasExplicitPerm`, клиент `can` и `hasExplicitPermission`).
///
/// У супер-админа действуют все коды, кроме явных кодов утверждения
/// ([kExplicitOnlyPermissions]): эти — только если стоят в его списке. У
/// остальных — ровно список. Сравнивать по сохранённым спискам без флага
/// нельзя: Rr71jv («Ресепшен», 29 кодов) при повышении до супер-админа
/// получает полный доступ, а список его станет пустым — окно смены роли
/// говорило «+0 / −28» и перечисляло 28 кодов в «Снимется».
Set<String> effectivePermissions(
  Iterable<String> list, {
  required bool superuser,
}) {
  final l = list.toSet();
  if (!superuser) return l;
  return <String>{
    for (final c in kAssignablePermissions)
      if (!kExplicitOnlyPermissions.contains(c) || l.contains(c)) c,
  };
}

/// Что сделает смена роли [s] на [newRole]: запись идёт ШАБЛОНОМ роли
/// (`StaffRepository.updateRole`), поэтому и отличия, выданные галочками,
/// и коды вне мастер-списка уйдут.
///
/// [diff] — разница того, что сотрудник МОЖЕТ ([effectivePermissions]) до
/// и после записи, а не сохранённых списков. Раньше окно сравнивало списки
/// и не видело супер-флага (ревью 5а): повышение Rr71jv до супер-админа
/// показывало «+0 / −28» и 28 кодов «Снимется», хотя он получает полный
/// доступ; понижение ofT5Vf (супер, список пуст) до «Регистратора» —
/// «+11 / −0», хотя он теряет всё, кроме 11 кодов регистратора.
class RoleChangePreview {
  const RoleChangePreview({
    required this.diff,
    required this.droppedForeign,
    required this.superChange,
  });

  /// [RightsDiff.added] — начнёт действовать, [RightsDiff.removed] —
  /// перестанет (с учётом супер-флага до и после).
  final RightsDiff diff;

  /// Коды вне мастер-списка, которые снимет запись шаблона (без
  /// `clinics.manage` — его клиент выводит из флага владельца).
  final List<String> droppedForeign;

  /// `true` — роль даст полный доступ супер-админа, `false` — снимет,
  /// `null` — супер-флаг не меняется.
  final bool? superChange;

  /// Строка о супер-флаге или `null`.
  String? get superLine => switch (superChange) {
    true => 'Смена роли даст полный доступ супер-админа.',
    false => 'Смена роли снимет полный доступ супер-админа.',
    null => null,
  };
}

RoleChangePreview roleChangePreview(
  StaffMember s,
  String newRole, {
  Set<String> hidden = const <String>{},
}) => rolesChangePreview(s, roleRefsForCatalogRole(newRole), hidden: hidden);

/// То же для нескольких ролей (фаза 5д): права станут объединением [roles];
/// супер-флаг — только у единственной роли «Супер-админ».
RoleChangePreview rolesChangePreview(
  StaffMember s,
  List<RoleRef> roles, {
  Set<String> hidden = const <String>{},
}) {
  final willBeSuper = roles.length == 1 && roles.single.isSuper;
  return RoleChangePreview(
    diff: rightsDiff(
      effectivePermissions(
        willBeSuper ? const <String>[] : rolesUnion(roles),
        superuser: willBeSuper,
      ),
      effectivePermissions(s.permissions, superuser: s.isSuperuser),
      hidden: hidden,
    ),
    droppedForeign: <String>[
      for (final c in s.permissions)
        if (!kAssignablePermissions.contains(c) && c != 'clinics.manage') c,
    ],
    superChange: willBeSuper == s.isSuperuser ? null : willBeSuper,
  );
}

/// Что записать после редактора «Права»: отмеченные коды мастер-списка в
/// его порядке плюс коды вне мастер-списка — НЕТРОНУТЫМИ (ТЗ 5.3).
///
/// Раньше сохранение молча удаляло всё, чего нет в мастер-списке, — в том
/// числе `clinics.manage` у владельца платформы. Скрытые коды выключенных
/// модулей сохранялись и тогда: они в мастер-списке и в [selected].
List<String> permissionsToSave(List<String> original, Set<String> selected) =>
    <String>[
      for (final c in kAssignablePermissions)
        if (selected.contains(c)) c,
      for (final c in original.toSet())
        if (!kAssignablePermissions.contains(c)) c,
    ];
