import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../core/auth/session_checks.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../auth/application/auth_controller.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/clinic_roles_repository.dart';
import '../data/staff_repository.dart';
import '../domain/clinic_roles.dart';
import '../domain/staff_member.dart';
import '../domain/staff_rights.dart';
import '../domain/staff_status.dart';
import 'staff_card_extras.dart';
import 'staff_password_reset.dart';
import 'staff_roles_ui.dart';
import 'staff_sessions.dart';
import 'temp_rights_ui.dart';
import 'platform_marks_ui.dart';

/// Значение роли в выпадашках → человеко-читаемая подпись. Пустая строка —
/// сотрудник без роли (нет доступа, пока супер-админ не назначит). Общий для
/// экранов «Сотрудники» и «Сотрудники клиники» и диалога заведения.
/// Порядок повторяет [kCadmirRoles]: сначала узкие роли под конкретное рабочее
/// место, затем совмещённый «Ресепшен», затем управленческие.
const Map<String, String> kRoleChoices = <String, String>{
  '': 'Без роли (нет доступа)',
  roleRegistrar: roleRegistrar,
  roleCashier: roleCashier,
  roleLabTech: roleLabTech,
  roleLabHead: roleLabHead,
  roleDoctor: roleDoctor,
  roleNurse: roleNurse,
  roleStorekeeper: roleStorekeeper,
  roleReception: roleReception,
  roleAdministrator: roleAdministrator,
  roleChiefAccountant: roleChiefAccountant,
  roleDirector: roleDirector,
  roleExecutiveViewer: roleExecutiveViewer,
  roleClinicManager: roleClinicManager,
  roleSuperadmin: roleSuperadmin,
};

/// Роли для выпадашки сотрудника клиники.
///
/// «Заведующий лабораторией» — роль модуля «Лабораторный процесс»: у клиники
/// без него («Цадмир (основная)») её в списке нет, и выбор роли выглядит как
/// раньше. [labWorkflowOn] — модуль у клиники СОТРУДНИКА (закрыт, пока она
/// не загружена). Уже назначенная роль [current] остаётся в списке: иначе
/// выпадашка не показала бы текущее значение.
///
/// «Супер-админ» — только если [superadminAllowed]: супер-админа заводит и
/// повышает ТОЛЬКО владелец платформы (решение владельца 07.12.2026; правила
/// `staff`, ветки супера в `allow create` и `allow update`). Раньше роль была
/// в выпадашке у супер-админа клиники, и он обычным «Добавить сотрудника»
/// заводил супер-админа на свой второй адрес, а тем — выдавал себе явные
/// коды утверждения. Пункт, которому правила откажут, хуже его отсутствия.
/// Уже назначенная роль «Супер-админ» в списке остаётся (текущее значение
/// чужого супера), но выбрать её нельзя — [roleChoiceEnabled].
///
/// По умолчанию `true` — прежнее поведение для старых тестов; каждый вызов
/// в `lib` передаёт значение явно (сторож `test/p5a_super_by_owner_test.dart`).
Map<String, String> roleChoicesFor({
  required bool labWorkflowOn,
  String current = '',
  bool superadminAllowed = true,
}) => <String, String>{
  for (final e in kRoleChoices.entries)
    if ((e.key != roleLabHead || labWorkflowOn || current == roleLabHead) &&
        (e.key != roleSuperadmin ||
            superadminAllowed ||
            current == roleSuperadmin))
      e.key: e.value,
};

/// Можно ли выбрать роль [role] в выпадашке: «Супер-админ» — только
/// владельцу платформы ([roleChoicesFor]). Текущая роль чужого супера видна,
/// но выбрать её заново супер клиники не может.
bool roleChoiceEnabled(String role, {required bool superadminAllowed}) =>
    role != roleSuperadmin || superadminAllowed;

/// Подпись под выбором роли у того, кому «Супер-админ» не положен.
const String kSuperadminByOwnerNote =
    'Супер-админа назначает только владелец платформы.';

/// Строка окна смены роли, когда супер клиники понижает ДРУГОГО супера
/// (ревью 07.12.2026). С решения владельца 07.12.2026 вернуть флаг и роль
/// «Супер-админ» правила супер клиники не дают никому — понижение для него
/// дверь в одну сторону. Окно говорило только «снимет полный доступ», и
/// понижение «поправить права» оставляло человека без «Сотрудников» и всего,
/// что требует супер-флага, до владельца платформы. Владельцу строка не
/// нужна: вернуть он может сам.
const String kSuperDemoteByOwnerOnlyNote =
    'Вернуть роль «Супер-админ» сможет только владелец платформы.';

/// Код права → русская подпись для редактора «Права». Покрывает ВСЕ коды из
/// `kAssignablePermissions` (lib/core/auth/role_catalog.dart); неизвестный код
/// в UI падает обратно на сам код.
const Map<String, String> kPermissionLabels = <String, String>{
  'dashboard.view': 'Дашборд: просмотр',
  'followup.view': 'Наблюдение: recall-лист',
  'orders.read': 'Назначения: просмотр',
  'orders.write': 'Назначения: оформление',
  'encounters.read': 'Приёмы врача: просмотр',
  'encounters.write': 'Приёмы врача: ведение',
  'reports.view': 'Отчёты: просмотр',
  'attachments.read': 'Вложения: просмотр',
  'attachments.write': 'Вложения: загрузка',
  'patients.read': 'Пациенты: просмотр',
  'patients.create': 'Пациенты: создание',
  'patients.update': 'Пациенты: изменение',
  'visits.create': 'Визиты: создание',
  'visits.read': 'Визиты: просмотр',
  'visits.update': 'Визиты: изменение',
  'inventory.read': 'Склад: просмотр',
  'inventory.manage': 'Склад: управление',
  'inventory.write_off': 'Склад: списание',
  'analyses.read': 'Анализы: просмотр',
  'analyses.write': 'Анализы: ввод результатов',
  'fibroscan.read': 'Фиброскан: просмотр',
  'fibroscan.write': 'Фиброскан: ввод результатов',
  'payments.read': 'Касса: просмотр',
  'payments.create': 'Касса: приём оплаты',
  'payments.refund': 'Касса: возвраты',
  'payments.discount': 'Касса: скидки',
  'services.read': 'Услуги: просмотр',
  'services.manage': 'Услуги: управление',
  'audit.read': 'Журнал: просмотр',
  'catalog.manage': 'Справочники: правка',
  // Подпись — ровно контракт фазы 2 (L4). Право явное: супер-админ его
  // флагом не получает (kExplicitOnlyPermissions), поэтому редактор прав
  // показывает его отдельной галочкой и у супер-админа.
  'lab.refs.approve': 'Утверждение референсных значений (норм)',
  // Фаза 3 (контракт P3): оба права явные, как утверждение норм. Подпись
  // говорит, ЧТО подписывает человек: его имя встанет в строку «Утвердил»
  // бланка пациента.
  'analyses.verify': 'Проверка результатов анализов',
  'analyses.approve': 'Утверждение результатов анализов',
  // Подписи финансовых прав говорят, ЧТО человек сможет сделать с деньгами:
  // владелец выдаёт их точечно и должен понимать цену галочки.
  'finance.view': 'Финансы: обзор, аналитика и отчёты',
  'finance.export': 'Финансы: выгрузка в Excel и PDF',
  'cash.adjust': 'Касса: корректировки остатка и сторно',
  'cash.override': 'Касса: оплата и возврат без открытой смены (с причиной)',
  'payroll.manage': 'Выработка: начисление и выплата процента',
  'kkm.manage': 'ККМ: фискальные смены и Z-отчёты',
  // Фаза 5д: подпись говорит границу — управляющий раздаёт только свои
  // коды и не трогает супер-админов (правила, PHASE5_TZ 4.5).
  'staff.manage':
      'Сотрудники: заведение, роли, права и блокировка (в пределах своих прав)',
  'settings.manage': 'Настройки клиники: реквизиты, логотип и бланки',
};

/// Плитка сотрудника со всеми действиями владельца («Сменить роль», «Права»,
/// «Отключить/Включить»). Переиспользуется на экране «Сотрудники» (все клиники)
/// и на экране «Сотрудники клиники» (одна клиника). Сама подключена к Riverpod,
/// поэтому обоим экранам достаточно передать [staff]/[isSelf]/[clinicLabel].
///
/// Защита от самоблокировки: у СВОЕГО аккаунта ([isSelf]) меню действий не
/// показывается — владелец не может понизить/отключить/урезать себя. С
/// фазы 5а это граница правил, а не только клиента: свои ключи прав не
/// пишет никто ([kOwnProfileRightsNote]).
///
/// Профиль владельца платформы ([StaffMember.isPlatformAdmin]) меню тоже не
/// получает, если смотрит не владелец платформы (см. [staffActionsAllowed]).
class StaffTile extends ConsumerWidget {
  const StaffTile({
    super.key,
    required this.staff,
    required this.isSelf,
    this.clinicLabel,
  });

  final StaffMember staff;
  final bool isSelf;

  /// Название клиники сотрудника — показывается там, где список смешанный (экран
  /// «Сотрудники» у платформенного владельца). На экране одной клиники — `null`.
  final String? clinicLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Ставка процента — модуль «Выработка»: без него процент некому считать,
    // а пункт меню обещал бы начисление, которого не будет.
    //
    // Модули известны только у АКТИВНОЙ клиники. В смешанном списке
    // владельца платформы сотрудник бывает из другой — судить о ней по своей
    // нечем, а владельца платформы модули не ограничивают: пункт оставляем.
    final payrollOn =
        ref.watch(moduleOnProvider(kModPayroll)) ||
        staff.clinicId != ClinicScope.current;
    final hidden = hiddenStaffPermissions(
      staff,
      kkmOn: ref.watch(kkmEnabledProvider),
      labWorkflowOn: ref.watch(labWorkflowOnProvider),
    );
    final viewer = StaffViewer.of(ref.watch(authControllerProvider).user);
    final viewerIsPlatform = viewer.platformAdmin;
    // Роли клиники — только сотруднику активной клиники (у чужой в
    // смешанном списке владельца они не загружены).
    final clinicRoles = staff.clinicId == ClinicScope.current
        ? (ref.watch(clinicRolesProvider).valueOrNull ?? const <ClinicRole>[])
        : const <ClinicRole>[];
    final rightsLine = individualRightsLine(
      staff,
      hidden: hidden,
      clinicRoles: clinicRoles,
    );
    // «Привести к роли» — только когда плитка сама называет отличие, и по
    // тем же скрытым кодам (ревью 5д).
    final canResetRights =
        rightsLine != null &&
        rolesUnionFor(staff, clinicRoles, hidden: hidden) != null;
    final unblockLock = managerUnblockLock(staff, viewer);
    // Временные права (фаза 5е, ТЗ 5.9): «Касса: приём оплаты до 12.12
    // 18:00» на плитке; пункт меню — когда есть что выдать или что снять.
    final tempLine = tempRightsTileLine(staff);
    final tempOffered = tempCodesOffered(staff, viewer, hidden: hidden);
    // Статус (фаза 5в, ТЗ 5.4) — по профилю; история входов читается только
    // в карточке (на плитке — лишние чтения на каждого сотрудника). Без
    // истории плитка «ещё не входил» не утверждает (historyRead: false).
    final status = staffStatus(staff, now: DateTime.now(), historyRead: false);
    final showActions = staffActionsAllowed(
      staff,
      isSelf: isSelf,
      viewerIsPlatformAdmin: viewerIsPlatform,
      viewerIsManagerOnly: viewer.managerOnly,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        onTap: () => showStaffDetail(
          context,
          staff,
          isSelf: isSelf,
          clinicLabel: clinicLabel,
          hiddenPermissions: hidden,
          canManage: showActions,
        ),
        child: Row(
          children: [
            InitialsAvatar(staff.initials, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          staff.fullName.isEmpty ? '—' : staff.fullName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (isSelf) ...[
                        const SizedBox(width: 8),
                        const Pill(label: 'вы'),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    staff.email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.sub,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusBadge(
                        staff.displayRole,
                        kind: staff.isSuperuser
                            ? BadgeKind.info
                            : (staff.role.isEmpty
                                  ? BadgeKind.neutral
                                  : BadgeKind.success),
                      ),
                      // Без отметки директор видел бы у владельца пустое
                      // место вместо меню и не понимал бы почему.
                      if (staff.isPlatformAdmin)
                        const StatusBadge(
                          'Владелец платформы',
                          kind: BadgeKind.info,
                        ),
                      if (status.kind != StaffStatusKind.active ||
                          status.longAbsent)
                        StatusBadge(
                          status.longAbsent ? 'Давно не входил' : status.label,
                          kind: staffStatusBadge(status),
                        ),
                      if (clinicLabel != null && clinicLabel!.isNotEmpty)
                        Pill(label: clinicLabel!),
                    ],
                  ),
                  // Профиль завёл или повысил владелец платформы (5ж, ТЗ
                  // 5.11) — по журналу клиники, только у её супер-админа.
                  PlatformOwnerMarkBand(uid: staff.uid),
                  // Статус словами: причина блокировки, «ещё не входил»,
                  // последний вход (фаза 5в, ТЗ 5.3, 5.4, 5.12).
                  if (status.detail.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      status.detail,
                      style: TextStyle(
                        fontSize: 12,
                        color: status.inviteNotSent || status.longAbsent
                            ? AppColors.amber
                            : AppColors.sub,
                      ),
                    ),
                  ],
                  // Отличие прав от шаблона роли (фаза 5а). Права — список
                  // в профиле; роль — шаблон и подпись. Отличие — не ошибка,
                  // но видно здесь, у человека, а не общей плашкой.
                  if (rightsLine != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      rightsLine,
                      style: TextStyle(
                        fontSize: 12,
                        color: staff.permissionsRecorded
                            ? AppColors.sub
                            : AppColors.amber,
                      ),
                    ),
                  ],
                  if (tempLine != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      tempLine,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.blue,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Свой аккаунт нельзя понизить/отключить/урезать — защита от
            // самоблокировки; профиль владельца платформы правит только
            // владелец. В обоих случаях меню действий скрыто.
            if (showActions)
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, color: AppColors.sub),
                onSelected: (v) {
                  switch (v) {
                    case 'role':
                      changeStaffRoles(context, ref, staff);
                    case 'reset_rights':
                      resetStaffRightsToRoles(context, ref, staff);
                    case 'permissions':
                      editStaffPermissions(context, ref, staff);
                    case 'percent':
                      editSalaryPercent(context, ref, staff);
                    case 'disabled':
                      toggleStaffDisabled(context, ref, staff);
                    case 'reset_password':
                      sendStaffPasswordReset(context, ref, staff);
                    case 'resend_invite':
                      resendStaffInvite(context, ref, staff);
                    case 'name':
                      editStaffNameAndPosition(context, ref, staff);
                    case 'phone':
                      editStaffPhone(context, ref, staff);
                    case 'photo':
                      editStaffPhoto(context, ref, staff);
                    case 'end_sessions':
                      endStaffSessions(context, ref, staff);
                    case 'temp_rights':
                      editStaffTempRights(context, ref, staff, hidden: hidden);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'role',
                    child: Text('Сменить роль'),
                  ),
                  const PopupMenuItem(
                    value: 'permissions',
                    child: Text('Права'),
                  ),
                  if (tempOffered.isNotEmpty || staff.tempUntil.isNotEmpty)
                    const PopupMenuItem(
                      value: 'temp_rights',
                      child: Text(kTempRightsAction),
                    ),
                  // Фаза 5д (ТЗ 5.3): «Привести к роли» — одному человеку,
                  // когда его права отличаются от объединения ролей.
                  if (canResetRights)
                    const PopupMenuItem(
                      value: 'reset_rights',
                      child: Text('Привести к роли…'),
                    ),
                  // Ставку процента управляющий не меняет (правила, ветка
                  // staff.manage).
                  if (payrollOn && !viewer.managerOnly)
                    const PopupMenuItem(
                      value: 'percent',
                      child: Text('Ставка процента'),
                    ),
                  // ФИО и должность чужого профиля (сверка 09.12.2026):
                  // правила пускают их главной веткой и веткой
                  // staff.manage — меню и так видно только там, где
                  // запись пройдёт (staffActionsAllowed).
                  const PopupMenuItem(
                    value: 'name',
                    child: Text(kEditStaffNameAction),
                  ),
                  const PopupMenuItem(value: 'phone', child: Text('Телефон…')),
                  const PopupMenuItem(value: 'photo', child: Text('Фото…')),
                  // Приглашён и ещё не входил — «Отправить письмо ещё раз»
                  // (ТЗ 5.4, 5.5); иначе — обычный сброс пароля.
                  if (status.canResendInvite &&
                      staffPasswordResetOffered(staff))
                    const PopupMenuItem(
                      value: 'resend_invite',
                      child: Text(kResendInviteAction),
                    )
                  else if (staffPasswordResetOffered(staff))
                    const PopupMenuItem(
                      value: 'reset_password',
                      child: Text(kStaffPasswordResetAction),
                    ),
                  // Фаза 5г: у отключённого входы и так закрыты, а
                  // разблокировка сама ставит метку сеансов.
                  if (!staff.disabled)
                    const PopupMenuItem(
                      value: 'end_sessions',
                      child: Text(kEndSessionsAction),
                    ),
                  // Управляющий включает только того, кого заблокировал не
                  // супер-админ (правила 5д) — иначе пункт закрыт и сказано
                  // почему.
                  PopupMenuItem(
                    value: 'disabled',
                    enabled: unblockLock == null,
                    child: unblockLock == null
                        ? Text(
                            staff.disabled
                                ? 'Разблокировать…'
                                : 'Отключить доступ…',
                          )
                        : Text(
                            unblockLock,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.sub,
                            ),
                          ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Показывать ли меню действий над сотрудником [staff].
///
/// Меню скрыто у своего аккаунта: понизить, отключить или урезать себя —
/// верный способ остаться без доступа, а с фазы 5а правила такую запись и
/// не примут — ни у супера, ни у владельца платформы: роль, права, ставка
/// и `disabled` — ключи прав. И у владельца платформы, если смотрит
/// не владелец. Его профиль лежит в домашней клинике (обычно `default`), и
/// супер-админ этой клиники видит его в списке. Раньше меню предлагало ему
/// «Отключить» владельца. Правила это теперь отклоняют: стоит отключить
/// профиль владельца — и тот теряет реестр клиник и персонал, а вернуть
/// профиль можно только через консоль Firebase. Пункт, который заведомо
/// кончится отказом «Недостаточно прав», хуже его отсутствия.
///
/// Управляющий клиникой ([viewerIsManagerOnly], фаза 5д) не трогает
/// супер-админов и владельца платформы и сотрудников чужой клиники —
/// правила ветки `staff.manage` такую запись не примут.
bool staffActionsAllowed(
  StaffMember staff, {
  required bool isSelf,
  required bool viewerIsPlatformAdmin,
  bool viewerIsManagerOnly = false,
}) {
  if (isSelf) return false;
  if (staff.isPlatformAdmin && !viewerIsPlatformAdmin) return false;
  if (viewerIsManagerOnly &&
      (staff.isSuperuser ||
          staff.isPlatformAdmin ||
          staff.clinicId != ClinicScope.current)) {
    return false;
  }
  return true;
}

/// Пункт меню приглашённого, который ещё не входил (фаза 5в).
const String kResendInviteAction = 'Отправить письмо ещё раз';

/// Ставка процента от выработки.
///
/// Пустое поле — «ставка не задана»: система тогда покажет выработку, но
/// начислять не будет и скажет об этом. Ноль — осознанный оклад. Свести их к
/// одному значению значило бы молча не заплатить человеку.
Future<void> editSalaryPercent(
  BuildContext context,
  WidgetRef ref,
  StaffMember staff,
) async {
  final controller = TextEditingController(
    text: staff.salaryPercent?.toString() ?? '',
  );
  final result = await showDialog<({bool save, num? percent})>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Ставка процента'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              staff.fullName,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Процент от выработки',
                hintText: 'например 20',
                suffixText: '%',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Процент считается от выручки по услугам, где сотрудник указан '
              'исполнителем, за вычетом возвращённых чеков. Пустое поле — '
              'ставка не задана, начисление не считается.',
              style: TextStyle(fontSize: 11.5, color: AppColors.sub),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        if (staff.salaryPercent != null)
          TextButton(
            onPressed: () => Navigator.pop(ctx, (save: true, percent: null)),
            child: const Text('Снять ставку'),
          ),
        FilledButton(
          onPressed: () {
            final v = num.tryParse(controller.text.trim().replaceAll(',', '.'));
            Navigator.pop(ctx, (save: true, percent: v));
          },
          child: const Text('Сохранить'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (result == null || !result.save || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(staffRepositoryProvider)
        .updateSalaryPercent(staff.uid, result.percent);
    ref.invalidate(staffListProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          result.percent == null
              ? 'Ставка снята'
              : 'Ставка: ${result.percent}%',
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

// «Сменить роль» и окно «+X / −Y» — с фазы 5д с несколькими ролями:
// `changeStaffRoles` и `confirmRolesChange` (staff_roles_ui.dart).

/// Права модулей, выключенных у клиники сотрудника: на экране их не
/// показываем, но и не стираем.
///
/// ЗАЧЕМ. У клиники без кассового аппарата (модуль «ККМ» выключен) программа
/// не должна упоминать ККМ нигде, а право «ККМ: фискальные смены и
/// Z-отчёты» шаблоны ролей дают кассиру, регистратору, администратору,
/// директору и бухгалтеру — оно стояло в «Правах» почти у всех. Право в
/// документе сотрудника остаётся: включит владелец платформы модуль — оно
/// снова на месте, без переназначения.
///
/// Модули известны только у АКТИВНОЙ клиники (как у ставки процента выше):
/// сотрудник другой клиники в смешанном списке владельца платформы — без
/// скрытия.
///
/// Утверждение норм (`lab.refs.approve`), проверка и утверждение
/// результатов (`analyses.verify`, `analyses.approve`, фаза 3) — модуль
/// «Лабораторный процесс»: у клиники без него («Цадмир (основная)») этих
/// галочек нет, и экран «Права» выглядит как раньше — статусов результата
/// там нет, проверять и утверждать нечего. [labWorkflowOn] —
/// `labWorkflowOnProvider`: он закрыт, пока клиника не загружена, — тогда
/// галочки тоже скрыты, но права в документе остаются. По умолчанию `true`
/// — прежние вызовы (только ККМ) ничего не прячут сверх прежнего.
Set<String> hiddenStaffPermissions(
  StaffMember s, {
  required bool kkmOn,
  bool labWorkflowOn = true,
}) {
  if (s.clinicId != ClinicScope.current) return const <String>{};
  return <String>{
    if (!kkmOn) 'kkm.manage',
    if (!labWorkflowOn) ...kLabWorkflowPermissions,
  };
}

/// Права, которые имеют смысл только с «Лабораторным процессом»: у клиники
/// без модуля их галочки скрыты ([hiddenStaffPermissions]).
const Set<String> kLabWorkflowPermissions = <String>{
  'lab.refs.approve',
  'analyses.verify',
  'analyses.approve',
};

/// Оговорка в редакторе прав супер-админа.
///
/// Раньше здесь всегда стояло «полный доступ независимо от этих прав», но
/// утверждение норм (`lab.refs.approve`, [kExplicitOnlyPermissions]) флагом
/// супер-админа не даётся ни в правилах, ни в клиенте — фраза обещала бы то,
/// чего нет. У клиники без «Лабораторного процесса» право скрыто, и фраза
/// прежняя.
///
/// До фазы 5а хвостом шла подсказка «галочка у сотрудника другой роли экран
/// пока не откроет — назначьте роль», а у супер-админа вход ещё и стирал
/// эту галочку, пересчитывая права из роли. С 5а галочка действует сразу и
/// при входе не снимается; верно осталось другое — себе её не ставит никто
/// (правила, ТЗ 4.0 п. 8).
String superuserPermissionsNote({Set<String> hidden = const <String>{}}) {
  final explicit = kExplicitOnlyPermissions
      .where((c) => !hidden.contains(c))
      .map((c) => '«${kPermissionLabels[c] ?? c}»')
      .toList();
  if (explicit.isEmpty) {
    return 'Супер-админ имеет полный доступ независимо от этих прав.';
  }
  final one = explicit.length == 1;
  return 'Супер-админ имеет полный доступ независимо от этих прав, КРОМЕ '
      '${explicit.join(', ')}: '
      '${one ? 'оно не даётся' : 'они не даются'} флагом супер-админа и '
      '${one ? 'действует' : 'действуют'} только по галочке (роль «Заведующий '
      'лабораторией» включает ${one ? 'его' : 'их'} сразу). Себе галочку не '
      'ставит никто — её ставит другой супер-админ или владелец платформы.';
}

/// Подсказка под явным правом в редакторе.
///
/// До фазы 5а здесь было «галочка у сотрудника другой роли экран пока не
/// откроет — назначьте роль»: клиент брал права из РОЛИ, а у супер-админа
/// вход ещё и пересчитывал список из роли и снимал галочку. С 5а права
/// клиента — сохранённый список, тот же, что у правил: галочка открывает
/// экран сразу и при входе не стирается. Осталось сказать то, что
/// по-прежнему верно: флаг супер-админа этих прав не даёт, а себе их не
/// выдаёт никто (правила, ТЗ 4.0 п. 8).
const String kExplicitPermissionHint =
    'Действует только по этой галочке: флаг супер-админа его не даёт. Роль '
    '«Заведующий лабораторией» включает его сразу, другому сотруднику его '
    'выдают здесь. Себе галочку не ставит никто — её ставит другой '
    'супер-админ или владелец платформы.';

/// «Права» — тонкая настройка гранулярных прав поверх роли. Смена роли позже
/// перезапишет их шаблоном роли (сообщаем это в диалоге).
Future<void> editStaffPermissions(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final hidden = hiddenStaffPermissions(
    s,
    kkmOn: ref.read(kkmEnabledProvider),
    labWorkflowOn: ref.read(labWorkflowOnProvider),
  );
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final mine = viewer.managerPermissions;
  // Управляющий (фаза 5д, ТЗ 5.3): галочки кодов, которых у него нет, и
  // запрещённых кодов закрыты — правила `staff.manage` их не пропустят.
  final locked = mine == null
      ? const <String>{}
      : <String>{
          for (final c in kAssignablePermissions)
            if (managerCodeLocked(c, mine)) c,
        };
  final saved = await showDialog<List<String>>(
    context: context,
    builder: (_) =>
        _PermissionEditorDialog(staff: s, hidden: hidden, locked: locked),
  );
  if (saved == null || !context.mounted) return; // отмена
  // Конфликты прав (ТЗ 5.8): любая опасная пара вне одной назначенной роли
  // каталога — предупреждение с причиной в журнал, не запрет.
  final clinicRoles =
      ref.read(clinicRolesProvider).valueOrNull ?? const <ClinicRole>[];
  final conflicts = s.isSuperuser
      ? const <(String, String)>[]
      : roleConflicts(
          saved,
          catalogRoles: catalogRoleNames(<RoleRef>[
            for (final id in assignedRoleIds(s))
              ?resolveRoleId(id, clinicRoles),
          ]),
        );
  String? reason;
  if (conflicts.isNotEmpty) {
    reason = await askConflictReason(context, conflicts);
    if (reason == null) return;
  }
  if (!context.mounted) return;
  try {
    await ref
        .read(staffRepositoryProvider)
        .updatePermissions(s.uid, saved, reason: reason);
    if (context.mounted) {
      ref.invalidate(staffListProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Права сотрудника обновлены.')),
      );
    }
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

/// Что говорит окно блокировки (ТЗ 5.6): как быстро и до какой границы
/// сотрудник теряет доступ. «Секунды» измерены на эмуляторе; офлайн-кэш
/// стирается только при следующем старте (`auth_controller.dart`).
const String kStaffBlockEffectText =
    'К новым данным сотрудник теряет доступ сразу. Вкладки на связи '
    'закроются в течение нескольких секунд; на компьютере без связи уже '
    'загруженное остаётся видно, пока он не выйдет в сеть.';

/// Подпись отключённого сотрудника по виду (фаза 5б): «Заблокирован»,
/// «Неактивен» или «Отключён» — вид не записан (отключён до 5б).
String staffDisabledLabel(StaffMember s) =>
    switch (StaffDisableKind.fromCode(s.disabledKind)) {
      StaffDisableKind.blocked => 'Заблокирован',
      StaffDisableKind.deactivated => 'Неактивен',
      null => 'Отключён',
    };

/// Строка карточки об отключении: вид, причина, кто и когда. До 5б вид и
/// причина не записывались — так и сказано, без выдумки.
String staffDisabledDetail(StaffMember s) {
  if (!s.disabled) return 'Активен';
  final kind = StaffDisableKind.fromCode(s.disabledKind);
  if (kind == null) return 'Отключён — вид и причина не записаны';
  final parts = <String>[
    staffDisabledLabel(s),
    if ((s.blockedReason ?? '').trim().isNotEmpty)
      'причина: ${s.blockedReason!.trim()}',
    if ((s.blockedByName ?? '').trim().isNotEmpty)
      'кто: ${s.blockedByName!.trim()}',
    if (s.blockedAt != null) 'когда: ${_fmtStaffTs(s.blockedAt)}',
  ];
  return parts.join('; ');
}

/// «Отключить доступ…» / «Разблокировать…» (фаза 5б, ТЗ 5.6).
///
/// Отключение — вид («Заблокировать» или «Деактивировать») и причина
/// (`askReason`, 3–500 знаков): одним пакетом с журналом. Разблокировка —
/// тоже с причиной: правила без неё в записи журнала её не примут.
Future<void> toggleStaffDisabled(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final who = s.fullName.isEmpty ? s.email : s.fullName;
  final repo = ref.read(staffRepositoryProvider);
  try {
    if (s.disabled) {
      // «Восстановить доступ» (ТЗ 5.5): разблокировать с причиной и — по
      // галочке, только при e-mail — письмо сброса пароля (забыл пароль за
      // время блокировки). Письмо — ПОСЛЕ успешной разблокировки: отказ
      // правил не должен оставить в почте ссылку от отключённой учётной
      // записи.
      // Фаза 5г: разблокировка всегда ставит метку «сеансы до этого
      // момента недействительны» (правила иначе её не примут) — база
      // отказывает входам до неё. Оживут ли они после нового входа
      // сотрудника, зависит от проверки V1: текст — из session_checks.dart.
      final message = unblockEffectText();
      const hint = 'разобрались, вернулся из отпуска…';
      String? reason;
      var sendReset = false;
      if (staffUnblockResetOffered(s)) {
        final r = await askReasonWithOption(
          context,
          title: 'Разблокировать «$who»?',
          message: message,
          optionLabel: staffUnblockResetLabel(s),
          hint: hint,
          confirmText: 'Разблокировать',
          minLength: kBlockReasonMin,
          maxLength: kBlockReasonMax,
        );
        reason = r?.reason;
        sendReset = r?.option ?? false;
      } else {
        reason = await askReason(
          context,
          title: 'Разблокировать «$who»?',
          message: message,
          hint: hint,
          confirmText: 'Разблокировать',
          minLength: kBlockReasonMin,
          maxLength: kBlockReasonMax,
        );
      }
      if (reason == null) return;
      await repo.unblock(s.uid, reason: reason);
      if (sendReset && context.mounted) {
        ref.invalidate(staffListProvider);
        await sendStaffPasswordResetNow(context, ref, s);
      }
    } else {
      if (!context.mounted) return;
      final kind = await _askDisableKind(context, who);
      if (kind == null || !context.mounted) return;
      final reason = await askReason(
        context,
        title: '${kind.verb} «$who»?',
        message: kStaffBlockEffectText,
        hint: kind == StaffDisableKind.blocked
            ? 'нарушение, разбирательство…'
            : 'уволен, длительный отпуск…',
        confirmText: kind.verb,
        minLength: kBlockReasonMin,
        maxLength: kBlockReasonMax,
      );
      if (reason == null) return;
      await repo.block(s.uid, kind: kind, reason: reason);
    }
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

/// Окно выбора вида отключения. `null` — отмена.
Future<StaffDisableKind?> _askDisableKind(BuildContext context, String who) {
  return showDialog<StaffDisableKind>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Отключить доступ «$who»'),
      content: const SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '«Заблокировать» — нарушение или разбирательство: статус '
              '«Заблокирован».\n'
              '«Деактивировать» — уволен или долго отсутствует: статус '
              '«Неактивен».',
            ),
            SizedBox(height: 10),
            Text(
              kStaffBlockEffectText,
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(ctx, StaffDisableKind.deactivated),
          child: Text(StaffDisableKind.deactivated.verb),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.red),
          onPressed: () => Navigator.pop(ctx, StaffDisableKind.blocked),
          child: Text(StaffDisableKind.blocked.verb),
        ),
      ],
    ),
  );
}

/// Строка «Это вы» в карточке своего профиля: почему у своей плитки нет
/// меню.
///
/// До фазы 5а меню у себя прятал только клиент («защита от
/// самоблокировки»), а правила пропускали суперу и владельцу запись своих
/// прав, супер-флага и `disabled`. С 5а свои ключи прав не пишет никто —
/// ни супер, ни владелец платформы (правила, ТЗ 4.0 п. 8): пункт меню у
/// себя был бы кнопкой, которой база откажет. Карточка говорит, к кому
/// идти, — иначе владелец искал бы, куда пропало меню на его плитке.
const String kOwnProfileRightsNote =
    'Да. Свои роль, права, доступ и ставку процента вы не меняете — это '
    'делает другой супер-админ или владелец платформы.';

/// Единый детальный просмотр «список → деталь» со ВСЕМИ полями сотрудника.
/// Открывается тапом по плитке; трёхточечное меню действий сохранено.
void showStaffDetail(
  BuildContext context,
  StaffMember s, {
  required bool isSelf,
  String? clinicLabel,
  Set<String> hiddenPermissions = const <String>{},
  bool canManage = false,
}) {
  showDetailSheet(
    context,
    title: s.fullName.isEmpty ? s.email : s.fullName,
    rows: [
      DetailRow('ФИО', s.fullName),
      DetailRow('Email', s.email),
      DetailRow('Телефон', s.phone ?? ''),
      DetailRow('Должность', s.position ?? ''),
      DetailRow('Роль', s.displayRole, strong: true),
      // Пустое значение скрывается — строка видна только в смешанном списке.
      DetailRow('Клиника', clinicLabel ?? ''),
      DetailRow('Супер-админ', s.isSuperuser ? 'Да' : 'Нет'),
      if (s.isPlatformAdmin)
        const DetailRow(
          'Владелец платформы',
          'Да — профиль меняет только владелец платформы',
        ),
      DetailRow('Доступ', staffDisabledDetail(s)),
      DetailRow('Права', _permissionsSummary(s, hidden: hiddenPermissions)),
      if (isSelf) const DetailRow('Это вы', kOwnProfileRightsNote),
      DetailRow.section('Служебное'),
      DetailRow('Создан', _fmtStaffTs(s.createdAt)),
      DetailRow('Приглашён', _fmtStaffTs(s.invitedAt)),
      DetailRow('Письмо-приглашение', _fmtStaffTs(s.inviteSentAt)),
      DetailRow('UID', s.uid),
    ],
    // Фото, статус по истории входов, последнее действие, история входов
    // (фаза 5в) — внутри прокрутки: история длинная.
    scrollable: [
      StaffCardExtrasSlot(staff: s, canManage: canManage && !s.disabled),
    ],
  );
}

/// Сводка прав для детального просмотра: у супера — полный доступ; иначе — число
/// и русские подписи включённых прав (или «нет прав»).
String _permissionsSummary(
  StaffMember s, {
  Set<String> hidden = const <String>{},
}) {
  if (s.isSuperuser) {
    // «Полный доступ» без оговорки был бы неправдой там, где есть
    // утверждение норм: его супер-админ флагом не получает.
    final explicit = kExplicitOnlyPermissions
        .where((c) => !hidden.contains(c))
        .toList();
    if (explicit.isEmpty) return 'Полный доступ (супер-админ)';
    final held = explicit.where(s.permissions.contains).toList();
    final missing = explicit.where((c) => !held.contains(c)).toList();
    return <String>[
      'Полный доступ (супер-админ)',
      if (missing.isNotEmpty)
        'кроме: ${missing.map((c) => kPermissionLabels[c] ?? c).join(', ')} '
            '— только явным правом',
      if (held.isNotEmpty)
        'явно выдано: '
            '${held.map((c) => kPermissionLabels[c] ?? c).join(', ')}',
    ].join('; ');
  }
  final active = kAssignablePermissions
      .where((c) => s.permissions.contains(c) && !hidden.contains(c))
      .toList();
  if (active.isEmpty) return 'Нет прав';
  final labels = active.map((c) => kPermissionLabels[c] ?? c).join(', ');
  return '${active.length}: $labels';
}

/// Форматирует таймстамп как `ДД.ММ.ГГГГ ЧЧ:ММ` (или пустую строку — тогда
/// строка детали скрывается).
String _fmtStaffTs(DateTime? d) {
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year.toString().padLeft(4, '0')} '
      '${two(d.hour)}:${two(d.minute)}';
}

/// Редактор гранулярных прав: чек-бокс на каждый назначаемый код
/// ([kAssignablePermissions]) с русской подписью. Предзаполняется из
/// `staff.permissions`. Возвращает выбранный список в каноническом порядке
/// мастер-списка плюс коды вне мастер-списка как были, либо `null` при
/// отмене.
class _PermissionEditorDialog extends StatefulWidget {
  const _PermissionEditorDialog({
    required this.staff,
    this.hidden = const <String>{},
    this.locked = const <String>{},
  });

  final StaffMember staff;

  /// Коды, которые смотрящий менять не может (управляющий клиникой, фаза
  /// 5д): галочка закрыта, подпись «выдаёт супер-админ»; «Выбрать всё» и
  /// «Снять всё» их не трогают.
  final Set<String> locked;

  /// Права выключенных модулей ([hiddenStaffPermissions]): в списке их нет,
  /// «Выбрать всё» и «Снять всё» их не трогают, а сохранение оставляет как
  /// было — у сотрудника они остаются в документе.
  final Set<String> hidden;

  @override
  State<_PermissionEditorDialog> createState() =>
      _PermissionEditorDialogState();
}

class _PermissionEditorDialogState extends State<_PermissionEditorDialog> {
  // Предвыбор: коды из мастер-списка. Коды вне его (`clinics.manage` у
  // владельца, устаревшие) галочек не имеют, но при сохранении остаются
  // как были — см. [permissionsToSave].
  late final Set<String> _selected = {
    ...widget.staff.permissions.where(kAssignablePermissions.contains),
  };

  /// Вид редактора: список (по умолчанию) или матрица «раздел × действие»
  /// (фаза 5д, ТЗ 5.8). Обе правят один и тот же набор.
  bool _matrix = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.staff;
    final who = s.fullName.isEmpty ? s.email : s.fullName;
    final shown = kAssignablePermissions
        .where((c) => !widget.hidden.contains(c))
        .toList();
    final free = shown.where((c) => !widget.locked.contains(c)).toList();
    return AlertDialog(
      title: Text('Права: $who'),
      content: SizedBox(
        width: _matrix ? 900 : 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (s.isSuperuser)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    superuserPermissionsNote(hidden: widget.hidden),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.amber,
                    ),
                  ),
                ),
              const Text(
                'Смена роли позже перезапишет эти права шаблоном роли.',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
              if (widget.locked.isNotEmpty)
                const Text(
                  'Закрытые галочки — права, которых нет у вас, и права, '
                  'которые выдаёт и снимает только супер-админ.',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              Row(
                children: [
                  TextButton(
                    onPressed: () => setState(() => _selected.addAll(free)),
                    child: const Text('Выбрать всё'),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _selected.removeAll(free)),
                    child: const Text('Снять всё'),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    key: const ValueKey('rights_matrix_toggle'),
                    onPressed: () => setState(() => _matrix = !_matrix),
                    icon: Icon(
                      _matrix ? Icons.list : Icons.grid_on_outlined,
                      size: 18,
                    ),
                    label: Text(_matrix ? 'Списком' : 'Матрицей'),
                  ),
                ],
              ),
              if (_matrix)
                PermissionMatrixView(
                  selected: _selected,
                  locked: widget.locked,
                  hidden: widget.hidden,
                  onChanged: (code, on) => setState(() {
                    on ? _selected.add(code) : _selected.remove(code);
                  }),
                ),
              if (!_matrix)
                for (final code in shown)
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
                        : kExplicitOnlyPermissions.contains(code)
                        ? const Text(
                            kExplicitPermissionHint,
                            style: TextStyle(fontSize: 11.5),
                          )
                        : null,
                    value: _selected.contains(code),
                    onChanged: widget.locked.contains(code)
                        ? null
                        : (on) => setState(() {
                            if (on == true) {
                              _selected.add(code);
                            } else {
                              _selected.remove(code);
                            }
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
          onPressed: () => Navigator.pop(
            context,
            // Канонический порядок мастер-списка (стабильный вид в
            // Firestore), коды вне его — нетронутыми в конце.
            permissionsToSave(widget.staff.permissions, _selected),
          ),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
