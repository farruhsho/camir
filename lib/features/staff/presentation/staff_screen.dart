import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../data/clinic_roles_repository.dart';
import '../data/staff_repository.dart';
import '../domain/clinic_roles.dart';
import '../domain/staff_member.dart';
import '../../auth/domain/password_reset.dart' show kPasswordResetMailboxNote;
import 'clinic_roles_screen.dart';
import 'staff_card_extras.dart' show inviteOutcomeText;
import 'staff_roles_ui.dart';
import 'staff_tile.dart';
import 'platform_marks_ui.dart';

/// Кто открывает «Сотрудников» (фаза 5д, ТЗ 5.3): держатель `staff.manage`
/// — супер-админ (флагом), владелец платформы и управляющий клиникой.
bool staffScreenAllowed(AuthUser? user) =>
    user != null && (user.can('staff.manage') || user.isPlatformAdmin);

/// Экран «Сотрудники»: список персонала, заведение новых учёток (через
/// вторичное Firebase-приложение), роли, права и доступ. Супер-админ и
/// владелец платформы — как раньше; управляющий клиникой (`staff.manage`,
/// фаза 5д) — в пределах правил своей ветки: только своя клиника, только
/// свои коды, супер-админов и владельца не трогает.
class StaffScreen extends ConsumerWidget {
  const StaffScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (user == null || !staffScreenAllowed(user)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Сотрудники')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен супер-администратору и управляющему клиникой.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final viewer = StaffViewer.of(user);

    final staff = ref.watch(staffListProvider);
    // Платформенный админ видит сотрудников ВСЕХ клиник — подписываем каждую
    // плитку названием клиники (clinic_id -> имя из реестра, иначе сырой id).
    final isPlatform = ClinicScope.isPlatformAdmin;
    final clinicNames = <String, String>{
      if (isPlatform)
        for (final c
            in ref.watch(clinicsProvider).valueOrNull ?? const <Clinic>[])
          c.id: c.name,
    };
    String? clinicLabelOf(StaffMember s) {
      if (!isPlatform) return null;
      if (s.clinicId.isEmpty) return 'без клиники';
      return clinicNames[s.clinicId] ?? s.clinicId;
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Сотрудники'),
        actions: [
          // Роли клиники (фаза 5д, ТЗ 5.8): каталог и свои роли клиники.
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ClinicRolesScreen(),
              ),
            ),
            icon: const Icon(Icons.workspaces_outline, size: 18),
            label: const Text('Роли клиники'),
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(staffListProvider),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addStaff(context, ref),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Добавить'),
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<StaffMember>>(
          value: staff,
          onRetry: () => ref.invalidate(staffListProvider),
          builder: (items) {
            if (items.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Text(
                    'Сотрудников пока нет. Нажмите «Добавить».',
                    style: TextStyle(color: AppColors.sub),
                  ),
                ),
              );
            }
            final clinicRoles =
                ref.watch(clinicRolesProvider).valueOrNull ??
                const <ClinicRole>[];
            final kkmOn = ref.watch(kkmEnabledProvider);
            final labOn = ref.watch(labWorkflowOnProvider);
            final individual = individualRightsCount(
              items.where((s) => s.clinicId == ClinicScope.current).toList(),
              clinicRoles: clinicRoles,
              hiddenOf: (s) =>
                  hiddenStaffPermissions(s, kkmOn: kkmOn, labWorkflowOn: labOn),
            );
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      children: [
                        if (viewer.managerOnly)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 10),
                            child: Text(
                              kManagerScreenNote,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.sub,
                              ),
                            ),
                          ),
                        // Сколько работающих сотрудников с правами не по
                        // ролям (ТЗ 5.3; отключённые не считаются). Только
                        // сведения: привести права к ролям — у каждого
                        // отдельно, с причиной.
                        if (individual > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Text(
                              'Индивидуальные права (не как у ролей) — у '
                              '$individual работающих сотрудников. Привести '
                              'к ролям можно у каждого отдельно, с причиной.',
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.sub,
                              ),
                            ),
                          ),
                        // Здесь до фазы 5а стояла плашка «у N сотрудников
                        // права в базе расходятся с ролью» с кнопкой
                        // «Привести права к ролям». Её довод — «правила
                        // откажут, хотя кнопки видны» — с 5а неверен: кнопки
                        // и правила читают один сохранённый список. Отличие
                        // от роли — осознанная настройка (решение владельца
                        // 1) и видно на плитке каждого: «индивидуальные
                        // права: +X / −Y к роли».
                        // Отметки «создан или повышен владельцем платформы»
                        // (5ж): неполны или не проверены — сказано.
                        const PlatformOwnerMarksNote(),
                        for (final s in items)
                          StaffTile(
                            staff: s,
                            isSelf: s.uid == user.id,
                            clinicLabel: clinicLabelOf(s),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _addStaff(BuildContext context, WidgetRef ref) async {
    final done = await showDialog<({String text, bool warn})>(
      context: context,
      builder: (_) => const _AddStaffDialog(),
    );
    if (done != null && context.mounted) {
      ref.invalidate(staffListProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(done.text),
          backgroundColor: done.warn ? AppColors.red : null,
          duration: const Duration(seconds: 8),
        ),
      );
    }
  }
}

/// Плашка управляющего клиникой (фаза 5д): что ему можно — словами,
/// ровно то, что держат правила ветки `staff.manage`.
const String kManagerScreenNote =
    'Вы управляете сотрудниками своей клиники в пределах своих прав: '
    'выдаёте только те права, что есть у вас; управление персоналом и '
    'настройками, утверждение результатов и норм и исключения кассы выдаёт '
    'и снимает только супер-админ. Профили супер-админов и владельца '
    'платформы меняет супер-админ или владелец. Включить обратно вы можете '
    'только того, кого временно заблокировал не супер-админ.';

/// Как сотрудник получит пароль (фаза 5в, ТЗ 5.5; вопрос 2 раздела 9).
enum StaffSignUpMode {
  /// Пароль задаёт администратор при заведении (без настоящей почты).
  password,

  /// Приглашение письмом: пароль задаёт сам сотрудник по ссылке.
  invite,
}

/// Текст снэка после заведения с паролем от администратора.
const String kStaffCreatedWithPasswordText =
    'Сотрудник создан. Передайте ему email и пароль для входа.';

/// Диалог заведения сотрудника. Возвращает текст для снэка, если аккаунт
/// создан.
class _AddStaffDialog extends ConsumerStatefulWidget {
  const _AddStaffDialog();

  @override
  ConsumerState<_AddStaffDialog> createState() => _AddStaffDialogState();
}

class _AddStaffDialogState extends ConsumerState<_AddStaffDialog> {
  final _formKey = GlobalKey<FormState>();
  final _fullName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _phone = TextEditingController();

  /// Способ входа. По умолчанию — прежний путь «пароль задаю я»: у
  /// «Цадмир» адреса для входа бывают выдуманными, и письмо туда не дойдёт
  /// никогда. Приглашение выбирают явно (у «Ибн Сина» — рабочая почта,
  /// ответ владельца 2).
  StaffSignUpMode _mode = StaffSignUpMode.password;
  // По умолчанию — «без роли»: доступ к данным сотрудник получает только когда
  // супер-админ осознанно выберет роль (а не проскочит диалог на «Создать»).
  String _role = '';

  // Клиника нового сотрудника. Платформенный админ выбирает её в выпадашке
  // (по умолчанию — своя); клинический супер выпадашки не видит — сотрудник
  // всегда заводится в ЕГО клинику (ClinicScope.current).
  String? _clinicId = ClinicScope.current;

  bool _saving = false;
  bool _obscure = true;

  /// Может ли заводящий завести супер-админа: только владелец платформы
  /// (решение владельца 07.12.2026; правила `staff`, `allow create`). Раньше
  /// роль была в выпадашке и у супер-админа клиники — он заводил супера на
  /// свой второй адрес и тем выдавал себе явные коды утверждения.
  bool get _superOk =>
      ref.watch(authControllerProvider).user?.isPlatformAdmin ?? false;

  /// Права управляющего клиникой (фаза 5д) — `null` у супера и владельца.
  /// Роль, в которой есть код не из них или запрещённый, управляющему
  /// заводить нельзя: правила откажут созданию профиля.
  Set<String>? get _managerPerms =>
      StaffViewer.of(ref.watch(authControllerProvider).user).managerPermissions;

  bool _roleAllowed(String role) {
    final mine = _managerPerms;
    if (mine == null || role.isEmpty) return true;
    final r = catalogRoleRef(role);
    return r != null && managerCanAssign(r, mine);
  }

  @override
  void dispose() {
    _fullName.dispose();
    _email.dispose();
    _password.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final clinicId = ClinicScope.isPlatformAdmin
        ? (_clinicId ?? ClinicScope.current ?? '')
        : (ClinicScope.current ?? '');
    if (clinicId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не выбрана клиника для нового сотрудника.'),
          backgroundColor: AppColors.red,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final repo = ref.read(staffRepositoryProvider);
      if (_mode == StaffSignUpMode.invite) {
        // Случайный пароль заводит репозиторий; на экране его нет нигде.
        final r = await repo.inviteStaff(
          email: _email.text,
          fullName: _fullName.text,
          role: _role,
          clinicId: clinicId,
          phone: _phone.text,
        );
        if (mounted) {
          Navigator.pop(context, (
            text: 'Сотрудник приглашён. ${inviteOutcomeText(r)}',
            warn: !r.mailSent || r.sentMarkFailed,
          ));
        }
        return;
      }
      await repo.createStaff(
        email: _email.text,
        password: _password.text,
        fullName: _fullName.text,
        role: _role,
        clinicId: clinicId,
        phone: _phone.text,
      );
      if (mounted) {
        Navigator.pop(context, (
          text: kStaffCreatedWithPasswordText,
          warn: false,
        ));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }

  /// Выпадашка «Клиника» (только у платформенного админа): активные клиники из
  /// реестра; по умолчанию — собственная клиника админа, иначе первая активная.
  /// Строится ТОЛЬКО после загрузки списка — так `initialValue` гарантированно
  /// присутствует среди items (иначе Dropdown падает на ассерте).
  /// «Лабораторный процесс» у клиники, в которую заводится сотрудник: своя
  /// — по labWorkflowOnProvider (закрыт, пока не загружена); чужая (владелец
  /// платформы выбрал её) — по документу из реестра; реестр не загружен —
  /// роль показывается (владельца модули не ограничивают).
  bool _targetLabWorkflowOn() {
    final target = _clinicId ?? ClinicScope.current;
    if (target == null || target == ClinicScope.current) {
      return ref.watch(labWorkflowOnProvider);
    }
    for (final c
        in ref.watch(clinicsProvider).valueOrNull ?? const <Clinic>[]) {
      if (c.id == target) return c.has(kModLabWorkflow);
    }
    return true;
  }

  Widget _clinicField() {
    final clinicsAsync = ref.watch(clinicsProvider);
    return clinicsAsync.when(
      data: (clinics) {
        final active = clinics.where((c) => c.active).toList();
        if (active.isEmpty) {
          return const Text(
            'Нет активных клиник — сначала создайте клинику.',
            style: TextStyle(fontSize: 12.5, color: AppColors.sub),
          );
        }
        final ids = <String>{for (final c in active) c.id};
        if (_clinicId == null || !ids.contains(_clinicId)) {
          // Прямое присваивание (без setState): значение используется тут же,
          // в этом же build.
          _clinicId = ids.contains(ClinicScope.current)
              ? ClinicScope.current
              : active.first.id;
        }
        return DropdownButtonFormField<String>(
          initialValue: _clinicId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Клиника',
            isDense: true,
          ),
          items: [
            for (final c in active)
              DropdownMenuItem(value: c.id, child: Text(c.name)),
          ],
          onChanged: (v) => setState(() => _clinicId = v),
        );
      },
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(minHeight: 2),
      ),
      error: (e, _) => Text(
        friendlyError(e),
        style: const TextStyle(fontSize: 12.5, color: AppColors.red),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Новый сотрудник'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _fullName,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'ФИО',
                  isDense: true,
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Обязательное поле'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Email',
                  isDense: true,
                ),
                validator: (v) {
                  final t = (v ?? '').trim();
                  if (t.isEmpty) return 'Обязательное поле';
                  if (!t.contains('@') || !t.contains('.')) {
                    return 'Некорректный email';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                maxLength: kStaffPhoneMax,
                decoration: const InputDecoration(
                  labelText: 'Телефон (необязательно)',
                  isDense: true,
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              SegmentedButton<StaffSignUpMode>(
                segments: const [
                  ButtonSegment(
                    value: StaffSignUpMode.password,
                    label: Text('Пароль задаю я'),
                  ),
                  ButtonSegment(
                    value: StaffSignUpMode.invite,
                    label: Text('Пригласить письмом'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (v) => setState(() => _mode = v.first),
              ),
              const SizedBox(height: 12),
              if (_mode == StaffSignUpMode.invite)
                const Text(
                  '$kInviteExplainText $kPasswordResetMailboxNote',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                )
              else
                TextFormField(
                  controller: _password,
                  obscureText: _obscure,
                  decoration: InputDecoration(
                    labelText: 'Пароль',
                    isDense: true,
                    helperText: 'Минимум 6 символов',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscure ? Icons.visibility_off : Icons.visibility,
                        size: 20,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                  validator: (v) =>
                      (v == null || v.length < 6) ? 'Минимум 6 символов' : null,
                ),
              if (ClinicScope.isPlatformAdmin) ...[
                const SizedBox(height: 12),
                _clinicField(),
              ],
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _role,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Роль',
                  isDense: true,
                ),
                items: [
                  for (final e in roleChoicesFor(
                    labWorkflowOn: _targetLabWorkflowOn(),
                    current: _role,
                    superadminAllowed: _superOk,
                  ).entries)
                    DropdownMenuItem(
                      value: e.key,
                      enabled: _roleAllowed(e.key),
                      child: Text(e.value),
                    ),
                ],
                onChanged: (v) => setState(() => _role = v ?? ''),
              ),
              if (_managerPerms != null) ...[
                const SizedBox(height: 6),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    kManagerRolesNote,
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ),
              ],
              // Супер-админа заводит только владелец платформы (решение
              // 07.12.2026): у супера клиники этой роли в списке нет —
              // говорим почему, иначе её искали бы.
              if (!_superOk) ...[
                const SizedBox(height: 6),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    kSuperadminByOwnerNote,
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  _mode == StaffSignUpMode.invite ? 'Пригласить' : 'Создать',
                ),
        ),
      ],
    );
  }
}
