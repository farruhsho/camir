import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/facsimile_picker.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../data/clinics_repository.dart';
import '../domain/clinic.dart';
import 'clinic_staff_screen.dart';
import 'session_max_hours_dialog.dart';

/// Экран «Клиники» — ТОЛЬКО для платформенного администратора: реестр клиник,
/// заведение новой клиники с её первым (клиническим) супер-админом, модули
/// (что клинике продано), срок оплаты и приостановка клиники.
///
/// Гейт — жёсткий по `AuthUser.isPlatformAdmin`. Видимость пункта меню
/// отдельно гейтится правом `clinics.manage` (см. `app_shell.dart`), которое
/// AUTH выдаёт только платформенным админам, — так обычный клинический
/// супер-админ сюда не попадает ни через меню, ни по прямой ссылке.
class ClinicsScreen extends ConsumerWidget {
  const ClinicsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (user == null || !user.isPlatformAdmin) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Клиники')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен только платформенному администратору.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final clinics = ref.watch(clinicsProvider);
    // Сводка по сотрудникам: платформенный владелец получает из staffListProvider
    // ВСЕХ сотрудников (без фильтра по клинике) — считаем на клиенте, сколько их
    // в каждой клинике и всего. Пока список грузится — счётчики скрыты (null).
    final staffAsync = ref.watch(staffListProvider);
    final staffLoaded = staffAsync.hasValue;
    final allStaff = staffAsync.valueOrNull ?? const <StaffMember>[];
    final staffByClinic = <String, int>{};
    for (final s in allStaff) {
      staffByClinic.update(s.clinicId, (v) => v + 1, ifAbsent: () => 1);
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Клиники'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(clinicsProvider),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addClinic(context, ref),
        icon: const Icon(Icons.add_business_outlined),
        label: const Text('Клиника'),
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<Clinic>>(
          value: clinics,
          onRetry: () => ref.invalidate(clinicsProvider),
          builder: (items) {
            if (items.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Text(
                    'Клиник пока нет. Нажмите «+ Клиника».',
                    style: TextStyle(color: AppColors.sub),
                  ),
                ),
              );
            }
            // Доступ считаем один раз на кадр одним «сейчас»: иначе плитка и
            // сводка могли бы разойтись на границе суток.
            final now = DateTime.now();
            final ranked = _rankByAttention(items, now);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      children: [
                        _ClinicsSummary(
                          clinicCount: items.length,
                          staffCount: staffLoaded ? allStaff.length : null,
                        ),
                        _AttentionCard(
                          levels: [for (final r in ranked) r.access.level],
                        ),
                        const SizedBox(height: 12),
                        for (final r in ranked)
                          _ClinicTile(
                            clinic: r.clinic,
                            access: r.access,
                            staffCount: staffLoaded
                                ? (staffByClinic[r.clinic.id] ?? 0)
                                : null,
                            onViewStaff: () => _viewStaff(context, r.clinic),
                            onToggleActive: () =>
                                _toggleActive(context, ref, r.clinic),
                            onAddAdmin: () => _addAdmin(context, ref, r.clinic),
                            onEditModules: () =>
                                _editModules(context, ref, r.clinic),
                            onEditPaid: () =>
                                _editPaidUntil(context, ref, r.clinic),
                            onEditReceptionPayment: () =>
                                _editReceptionPayment(context, ref, r.clinic),
                            onEditAutoPay: () =>
                                _editAutoPay(context, ref, r.clinic),
                            onEditCashFlags: () =>
                                _editCashFlags(context, ref, r.clinic),
                            onEditSessionLimit: () =>
                                _editSessionLimit(context, ref, r.clinic),
                            onEdit: () => _editClinic(context, ref, r.clinic),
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

  /// «+ Клиника» → создаём клинику → сразу заводим её первого администратора.
  Future<void> _addClinic(BuildContext context, WidgetRef ref) async {
    final created = await showDialog<({String id, String name})>(
      context: context,
      builder: (_) => const _NewClinicDialog(),
    );
    if (created == null || !context.mounted) return;
    ref.invalidate(clinicsProvider);
    // Провижиним первого администратора новой клиники.
    final adminCreated = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _NewClinicAdminDialog(clinicId: created.id, clinicName: created.name),
    );
    if (adminCreated == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Администратор клиники создан. Передайте ему email и пароль '
            'для входа.',
          ),
        ),
      );
    } else if (context.mounted) {
      // Клиника уже создана — админа можно завести позже из её карточки.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Клиника «${created.name}» создана. Администратора можно '
            'добавить позже из её карточки.',
          ),
        ),
      );
    }
  }

  /// «Сотрудники» — открывает список сотрудников ЭТОЙ клиники (те же диалоги
  /// роль/права/доступ). Так владелец видит «кто из какой клиники» и управляет
  /// персоналом прямо из карточки.
  void _viewStaff(BuildContext context, Clinic c) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ClinicStaffScreen(clinic: c)),
    );
  }

  /// Завести дополнительного/первого администратора существующей клиники.
  Future<void> _addAdmin(BuildContext context, WidgetRef ref, Clinic c) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => _NewClinicAdminDialog(clinicId: c.id, clinicName: c.name),
    );
    if (created == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Администратор клиники создан. Передайте ему email и пароль '
            'для входа.',
          ),
        ),
      );
    }
  }

  /// «Модули» — тумблеры включённых функций клиники. Диалог возвращает
  /// текст для снэка, если что-то записал (`null` — ничего не менялось).
  Future<void> _editModules(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final message = await showDialog<String>(
      context: context,
      builder: (_) => _ModulesDialog(clinic: c),
    );
    if (message != null && context.mounted) {
      _refreshAfterChange(ref, c);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// «Оплата» — срок «оплачено по» или «без ограничения».
  Future<void> _editPaidUntil(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _PaidUntilDialog(clinic: c),
    );
    if (saved == true && context.mounted) {
      _refreshAfterChange(ref, c);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Оплата клиники «${c.name}» сохранена.')),
      );
    }
  }

  /// «Оплата в Регистратуре» — проводит ли Регистратура оплату сразу при
  /// регистрации платного приёма или приём ждёт оплаты (через кассу).
  Future<void> _editReceptionPayment(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ReceptionPaymentDialog(clinic: c),
    );
    if (saved == true && context.mounted) {
      _refreshAfterChange(ref, c);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Оплата в Регистратуре клиники «${c.name}» сохранена.'),
        ),
      );
    }
  }

  /// «Оплата без подтверждений» — Регистратура проводит оплату при
  /// регистрации без окна «Чек» и сама открывает смену с остатком
  /// последнего пересчёта.
  Future<void> _editAutoPay(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => ReceptionAutoPayDialog(clinic: c),
    );
    if (saved == null || !context.mounted) return;
    if (saved) _refreshAfterChange(ref, c);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Оплата без подтверждений клиники «${c.name}»: сохранено.'
              : kAutoPayNothingWritten,
        ),
      ),
    );
  }

  /// «Касса: исключения» — флаги C6: деньги без открытой смены и платная
  /// запись при закрытой кассе.
  Future<void> _editCashFlags(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _CashFlagsDialog(clinic: c),
    );
    if (saved == null || !context.mounted) return;
    if (saved) _refreshAfterChange(ref, c);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Касса клиники «${c.name}»: сохранено.'
              : 'Касса клиники «${c.name}»: изменений нет — ничего не '
                    'записано.',
        ),
      ),
    );
  }

  /// «Срок сеанса» (фаза 5г): часы от входа или без срока. Подтверждение с
  /// числом входов — в самом окне.
  Future<void> _editSessionLimit(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => SessionMaxHoursDialog(clinic: c),
    );
    if (saved == null || !context.mounted) return;
    if (saved) _refreshAfterChange(ref, c);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Срок сеанса клиники «${c.name}»: сохранено.'
              : 'Срок сеанса клиники «${c.name}»: изменений нет — ничего не '
                    'записано.',
        ),
      ),
    );
  }

  /// Перечитать реестр, а если правили СВОЮ клинику — и её документ: по нему
  /// сайдбар строит меню, а оболочка — баннер оплаты.
  void _refreshAfterChange(WidgetRef ref, Clinic c) {
    ref.invalidate(clinicsProvider);
    if (c.id == ClinicScope.current) ref.invalidate(currentClinicProvider);
  }

  /// «Переименовать / сменить тип» — правка названия и профиля клиники.
  Future<void> _editClinic(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EditClinicDialog(clinic: c),
    );
    if (saved == true && context.mounted) _refreshAfterChange(ref, c);
  }

  Future<void> _toggleActive(
    BuildContext context,
    WidgetRef ref,
    Clinic c,
  ) async {
    final deactivate = c.active;
    if (deactivate) {
      // Раньше диалог обещал только «пометку неактивной», а флаг ни на что не
      // влиял. Теперь приостановка останавливает работу целиком — владелец
      // должен понимать, что нажимает.
      final ok = await confirmDialog(
        context,
        title: 'Приостановить клинику?',
        message:
            'Сотрудники клиники «${c.name}» перестанут работать: при входе '
            'они увидят «Доступ клиники приостановлен — обратитесь к '
            'владельцу платформы». Данные клиники не удаляются. Возобновить '
            'работу можно в любой момент тем же пунктом меню.',
        confirmLabel: 'Приостановить',
        danger: true,
      );
      if (!ok) return;
    }
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .setActive(c.id, !c.active, name: c.name);
      if (context.mounted) {
        _refreshAfterChange(ref, c);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              deactivate
                  ? 'Клиника «${c.name}» приостановлена.'
                  : 'Клиника «${c.name}» снова работает.',
            ),
          ),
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
}

class _ClinicTile extends StatelessWidget {
  const _ClinicTile({
    required this.clinic,
    required this.access,
    required this.onToggleActive,
    required this.onAddAdmin,
    required this.onEditModules,
    required this.onEditPaid,
    required this.onEditReceptionPayment,
    required this.onEditAutoPay,
    required this.onEditCashFlags,
    required this.onEditSessionLimit,
    required this.onEdit,
    required this.onViewStaff,
    this.staffCount,
  });

  final Clinic clinic;

  /// Доступ клиники на момент построения списка.
  final ClinicAccess access;

  /// Число сотрудников этой клиники (`null`, пока список ещё грузится).
  final int? staffCount;

  final VoidCallback onToggleActive;
  final VoidCallback onAddAdmin;
  final VoidCallback onEditModules;
  final VoidCallback onEditPaid;
  final VoidCallback onEditReceptionPayment;
  final VoidCallback onEditAutoPay;
  final VoidCallback onEditCashFlags;
  final VoidCallback onEditSessionLimit;
  final VoidCallback onEdit;
  final VoidCallback onViewStaff;

  @override
  Widget build(BuildContext context) {
    final badge = _accessBadge(access);
    final lastPaid = _lastPaidDayOf(clinic);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        onTap: () => _showClinicDetail(
          context,
          clinic,
          access: access,
          staffCount: staffCount,
        ),
        child: Row(
          children: [
            InitialsAvatar(_clinicInitials(clinic.name), size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    clinic.name.isEmpty ? '—' : clinic.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${clinic.typeInfo.label} · ${clinic.subtitle}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.sub,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'ID: ${clinic.id}',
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
                      StatusBadge(badge.label, kind: badge.kind),
                      // Дата оплаты рядом со статусом, когда сама плашка её
                      // не называет («Истекает через 3 дн.» — по какое?).
                      if (lastPaid != null &&
                          access.level != ClinicAccessLevel.full)
                        Pill(label: 'Оплачено по ${_dmy(lastPaid)}'),
                      if (staffCount != null)
                        Pill(label: 'Сотрудников: $staffCount'),
                      // Текущий режим виден на карточке: владелец не должен
                      // открывать диалог, чтобы узнать, принимает ли
                      // Регистратура клиники деньги сама.
                      Pill(
                        label:
                            'Регистратура: оплата '
                            '${receptionPaymentLabel(clinic.receptionPayment)}',
                      ),
                      // «Без подтверждений» — только когда включено и
                      // действует (вместе с «при регистрации»): иначе
                      // плашка обещала бы то, чего Регистратура не делает.
                      if (clinic.receptionAutoPay && clinic.payAtRegistration)
                        const Pill(label: kAutoPayTitle),
                      // Исключение «без смены» — на карточке, когда его НЕТ:
                      // владелец должен видеть, что у клиники касса без
                      // исключений, не открывая диалог.
                      if (!clinic.cashOverrideAllowed)
                        const Pill(label: 'Без смены: запрещено'),
                      if (clinic.registerPricedWhenCashClosed)
                        const Pill(label: 'Запись при закрытой кассе'),
                      if (clinic.sessionMaxHours != null)
                        Pill(label: 'Срок сеанса: ${clinic.sessionMaxHours} ч'),
                    ],
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, color: AppColors.sub),
              onSelected: (v) {
                if (v == 'staff') onViewStaff();
                if (v == 'admin') onAddAdmin();
                if (v == 'modules') onEditModules();
                if (v == 'paid') onEditPaid();
                if (v == 'reception_payment') onEditReceptionPayment();
                if (v == 'auto_pay') onEditAutoPay();
                if (v == 'cash_flags') onEditCashFlags();
                if (v == 'session_limit') onEditSessionLimit();
                if (v == 'edit') onEdit();
                if (v == 'active') onToggleActive();
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'staff', child: Text('Сотрудники')),
                const PopupMenuItem(
                  value: 'admin',
                  child: Text('Добавить администратора'),
                ),
                const PopupMenuItem(value: 'modules', child: Text('Модули')),
                const PopupMenuItem(value: 'paid', child: Text('Оплата')),
                const PopupMenuItem(
                  value: 'reception_payment',
                  child: Text('Оплата в Регистратуре'),
                ),
                const PopupMenuItem(
                  value: 'auto_pay',
                  child: Text(kAutoPayTitle),
                ),
                const PopupMenuItem(
                  value: 'cash_flags',
                  child: Text('Касса: исключения'),
                ),
                const PopupMenuItem(
                  value: 'session_limit',
                  child: Text('Срок сеанса'),
                ),
                const PopupMenuItem(
                  value: 'edit',
                  child: Text('Переименовать / сменить тип'),
                ),
                PopupMenuItem(
                  value: 'active',
                  child: Text(
                    clinic.active ? 'Приостановить' : 'Возобновить работу',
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

/// Сводная строка вверху экрана: всего клиник и всего сотрудников (по всем
/// клиникам). [staffCount] == null, пока список сотрудников ещё грузится.
class _ClinicsSummary extends StatelessWidget {
  const _ClinicsSummary({required this.clinicCount, this.staffCount});

  final int clinicCount;
  final int? staffCount;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 112,
      child: Row(
        children: [
          Expanded(
            child: KpiCard(
              icon: Icons.local_hospital_outlined,
              value: '$clinicCount',
              label: 'Клиник',
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: KpiCard(
              icon: Icons.groups_outlined,
              value: staffCount == null ? '…' : '$staffCount',
              label: 'Сотрудников',
            ),
          ),
        ],
      ),
    );
  }
}

/// Инициалы для аватара клиники (до двух первых букв названия).
String _clinicInitials(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '—';
  final parts = trimmed.split(RegExp(r'\s+'));
  if (parts.length == 1) {
    return parts.first.substring(0, parts.first.length >= 2 ? 2 : 1);
  }
  return parts[0][0] + parts[1][0];
}

/// Плашка «Требуют внимания»: клиники, у которых оплата истекает или уже
/// истекла. Владелец продаёт по сроку — пропустить такую клинику значит
/// узнать о ней от её администратора, когда записи уже не вносятся.
/// Приостановленные сюда не входят: это решение владельца, а не забытая
/// оплата.
class _AttentionCard extends StatelessWidget {
  const _AttentionCard({required this.levels});

  final List<ClinicAccessLevel> levels;

  @override
  Widget build(BuildContext context) {
    int count(ClinicAccessLevel l) => levels.where((x) => x == l).length;
    final readOnly = count(ClinicAccessLevel.readOnly);
    final grace = count(ClinicAccessLevel.grace);
    final expiring = count(ClinicAccessLevel.expiringSoon);
    if (readOnly + grace + expiring == 0) return const SizedBox.shrink();
    final severe = readOnly + grace > 0;
    final fg = severe ? AppColors.red : AppColors.amber;
    final parts = <String>[
      if (readOnly > 0) 'только просмотр — $readOnly',
      if (grace > 0) 'льготный период — $grace',
      if (expiring > 0) 'оплата истекает — $expiring',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: severe ? AppColors.redBg : AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: fg, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Требуют внимания: ${parts.join(', ')}. Они показаны первыми.',
                style: TextStyle(color: fg, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Клиника вместе с её доступом на один и тот же момент.
typedef _RankedClinic = ({Clinic clinic, ClinicAccess access});

/// Порядок списка: сначала то, что требует действия владельца (только
/// просмотр → льготный период → истекает, ближайший срок выше), затем
/// работающие, внизу приостановленные. Внутри группы — исходный порядок
/// (свежие сверху): `List.sort` не стабилен, поэтому индекс — последний
/// ключ сравнения.
List<_RankedClinic> _rankByAttention(List<Clinic> items, DateTime now) {
  int rank(ClinicAccessLevel l) => switch (l) {
    ClinicAccessLevel.readOnly => 0,
    ClinicAccessLevel.grace => 1,
    ClinicAccessLevel.expiringSoon => 2,
    ClinicAccessLevel.full => 3,
    ClinicAccessLevel.suspended => 4,
  };
  final rows = [
    for (var i = 0; i < items.length; i++)
      (i: i, clinic: items[i], access: items[i].access(now)),
  ];
  rows.sort((a, b) {
    final r = rank(a.access.level).compareTo(rank(b.access.level));
    if (r != 0) return r;
    final urgent =
        a.access.level == ClinicAccessLevel.expiringSoon ||
        a.access.level == ClinicAccessLevel.grace;
    if (urgent) {
      final d = (a.access.days ?? 0).compareTo(b.access.days ?? 0);
      if (d != 0) return d;
    }
    return a.i.compareTo(b.i);
  });
  return [for (final r in rows) (clinic: r.clinic, access: r.access)];
}

/// Подпись и цвет плашки доступа. Считается из [Clinic.access] — той же
/// функции, по которой клиника видит свой баннер, так что владелец и
/// клиника читают одно и то же.
({String label, BadgeKind kind}) _accessBadge(ClinicAccess a) {
  final days = a.days;
  return switch (a.level) {
    ClinicAccessLevel.suspended => (
      label: 'Приостановлена',
      kind: BadgeKind.neutral,
    ),
    // Нераспознанный срок — не «оплачено» и не «истекло»: правила на нём
    // закрывают запись, а оплачена ли клиника, по полю не узнать. Раньше
    // плашка показывала «Без ограничения».
    ClinicAccessLevel.readOnly when a.paidUntilUnreadable => (
      label: 'Срок оплаты не распознан',
      kind: BadgeKind.danger,
    ),
    ClinicAccessLevel.readOnly => (
      label: 'Только просмотр',
      kind: BadgeKind.danger,
    ),
    // days == 1 — идут последние сутки окна: «через 1 дн.» читалось бы как
    // «завтра».
    ClinicAccessLevel.grace => (
      label: days == 1
          ? 'Льготный период: последний день'
          : 'Льготный период: ${days ?? '—'} дн.',
      kind: BadgeKind.danger,
    ),
    ClinicAccessLevel.expiringSoon => (
      label: days == 1
          ? 'Оплата истекает сегодня'
          : 'Истекает через ${days ?? '—'} дн.',
      kind: BadgeKind.warning,
    ),
    ClinicAccessLevel.full =>
      a.lastPaidDay == null
          ? (label: 'Без ограничения', kind: BadgeKind.info)
          : (
              label: 'Оплачено по ${_dmy(a.lastPaidDay!)}',
              kind: BadgeKind.success,
            ),
  };
}

/// Последний оплаченный день клиники (`paid_until` — исключающая граница,
/// начало следующего дня по Бишкеку) — календарная дата по Бишкеку, см.
/// [lastPaidDayOf]. Считаем отдельно от [ClinicAccess]: у приостановленной
/// клиники доступ даты не несёт, а владельцу она нужна.
DateTime? _lastPaidDayOf(Clinic c) {
  final p = c.paidUntil;
  return p == null ? null : lastPaidDayOf(p);
}

/// Строка «Оплачено по» в карточке клиники.
String _paidLabel(Clinic c) {
  if (c.paidUntilUnreadable) {
    return 'не распознано — запись в клинике закрыта, задайте срок заново';
  }
  final lastPaid = _lastPaidDayOf(c);
  return lastPaid == null ? 'без ограничения' : _dmy(lastPaid);
}

String _two(int v) => v.toString().padLeft(2, '0');

/// `ДД.ММ.ГГГГ`.
String _dmy(DateTime d) =>
    '${_two(d.day)}.${_two(d.month)}.${d.year.toString().padLeft(4, '0')}';

/// Единый детальный просмотр «список → деталь» со всеми полями клиники.
void _showClinicDetail(
  BuildContext context,
  Clinic c, {
  required ClinicAccess access,
  int? staffCount,
}) {
  final notWorking = _notWorking(c);
  showDetailSheet(
    context,
    title: c.name.isEmpty ? c.id : c.name,
    rows: [
      DetailRow('Название', c.name),
      DetailRow('Тип', c.typeInfo.label),
      DetailRow('Специальность', c.subtitle),
      DetailRow('Доступ', _accessBadge(access).label, strong: true),
      DetailRow('Оплачено по', _paidLabel(c)),
      DetailRow(
        'Оплата в Регистратуре',
        receptionPaymentLabel(c.receptionPayment),
      ),
      DetailRow(
        kAutoPayTitle,
        c.receptionAutoPay && !c.payAtRegistration
            ? '${receptionAutoPayWord(true)}, но не действует: оплата в '
                  'Регистратуре — ${receptionPaymentLabel(c.receptionPayment)}'
            : receptionAutoPayWord(c.receptionAutoPay),
      ),
      DetailRow(
        'Деньги без открытой смены',
        cashOverrideWord(c.cashOverrideAllowed),
      ),
      DetailRow(
        'Платная запись при закрытой кассе',
        cashOverrideWord(c.registerPricedWhenCashClosed),
      ),
      DetailRow('Сотрудников', staffCount?.toString() ?? ''),
      DetailRow.section('Модули'),
      // По РАБОТАЮЩИМ модулям: «Долги» без «Кассы» в списке «Включены»
      // обещали бы функцию, которой у клиники нет.
      DetailRow('Включены', _modulesLabel(c.modules)),
      DetailRow('Не работают', notWorking),
      DetailRow.section('Служебное'),
      DetailRow('Создана', _fmtClinicTs(c.createdAt)),
      DetailRow('ID', c.id),
    ],
  );
}

/// Включённые модули в каноническом порядке [kAllModules], русскими подписями.
String _modulesLabel(Set<String> modules) {
  final labels = kAllModules
      .where(modules.contains)
      .map((m) => kModuleLabels[m] ?? m)
      .toList();
  return labels.isEmpty ? 'все выключены' : labels.join(', ');
}

/// Модули, которые владелец включил, но которые не работают из-за
/// выключенной зависимости: «Долги (нет «Касса»)». Пусто — строка скрыта.
///
/// И включённые, которым для работы не хватает модуля из
/// [kClientOnlyWorksWith] («Лабораторный процесс» без «Назначений»).
String _notWorking(Clinic c) {
  return kModuleCatalog
      .where(
        (m) =>
            c.storedModules.contains(m.key) &&
            (!c.has(m.key) ||
                moduleWorksWithMissing(m.key, c.modules).isNotEmpty ||
                _overriddenBy(m.key, c.modules) != null),
      )
      .map((m) => '${m.label} (${_missingDeps(m, c.modules)})')
      .join(', ');
}

/// Модуль, который ВЫКЛЮЧАЕТ [key] своим присутствием: «Бланк без
/// утверждения» не действует рядом с «Лабораторным процессом»
/// ([labBlankSimpleOn]). Без строки владелец видел бы оба «работающими».
String? _overriddenBy(String key, Set<String> working) =>
    key == kModLabBlank && working.contains(kModLabWorkflow)
    ? kModLabWorkflow
    : null;

/// Чего не хватает модулю [m] при работающих модулях [working]:
/// «нет «Касса»» / «нужен один из: «Лаборатория», «Фиброскан»».
String _missingDeps(ModuleInfo m, Set<String> working) {
  String q(String k) => '«${kModuleLabels[k] ?? k}»';
  final over = _overriddenBy(m.key, working);
  if (over != null) return 'включён ${q(over)}';
  final missing = moduleRequiresAll(
    m,
  ).where((k) => !working.contains(k)).toList();
  if (missing.isNotEmpty) return 'нет ${missing.map(q).join(', ')}';
  if (m.requiresAny.isNotEmpty && !m.requiresAny.any(working.contains)) {
    return 'нужен один из: ${m.requiresAny.map(q).join(', ')}';
  }
  final worksWith = moduleWorksWithMissing(m.key, working);
  if (worksWith.isNotEmpty) return 'нет ${worksWith.map(q).join(', ')}';
  return 'выключена зависимость';
}

/// Форматирует таймстамп как `ДД.ММ.ГГГГ ЧЧ:ММ` (или пустую строку — тогда
/// строка детали скрывается).
String _fmtClinicTs(DateTime? d) {
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year.toString().padLeft(4, '0')} '
      '${two(d.hour)}:${two(d.minute)}';
}

/// Диалог создания клиники. Возвращает `(id, name)` созданной клиники.
class _NewClinicDialog extends ConsumerStatefulWidget {
  const _NewClinicDialog();

  @override
  ConsumerState<_NewClinicDialog> createState() => _NewClinicDialogState();
}

class _NewClinicDialogState extends ConsumerState<_NewClinicDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  String _type = kClinicTypes.first.key;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final id = await ref
          .read(clinicsRepositoryProvider)
          .create(name: _name.text, type: _type);
      if (mounted) {
        Navigator.pop(context, (id: id, name: _name.text.trim()));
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

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Новая клиника'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Название клиники',
                  isDense: true,
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Обязательное поле'
                    : null,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _type,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Тип клиники',
                  isDense: true,
                ),
                items: [
                  for (final t in kClinicTypes)
                    DropdownMenuItem(value: t.key, child: Text(t.label)),
                ],
                onChanged: (v) =>
                    setState(() => _type = v ?? kClinicTypes.first.key),
              ),
              const SizedBox(height: 6),
              const Text(
                'Тип задаёт специальность в сайдбаре и набор включённых '
                'модулей (можно поменять позже через «Модули»).',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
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
              : const Text('Создать'),
        ),
      ],
    );
  }
}

/// Диалог заведения (клинического) супер-админа для клиники [clinicId].
/// Возвращает `true`, если аккаунт создан.
class _NewClinicAdminDialog extends ConsumerStatefulWidget {
  const _NewClinicAdminDialog({
    required this.clinicId,
    required this.clinicName,
  });

  final String clinicId;
  final String clinicName;

  @override
  ConsumerState<_NewClinicAdminDialog> createState() =>
      _NewClinicAdminDialogState();
}

class _NewClinicAdminDialogState extends ConsumerState<_NewClinicAdminDialog> {
  final _formKey = GlobalKey<FormState>();
  final _fullName = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _saving = false;
  bool _obscure = true;

  @override
  void dispose() {
    _fullName.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .createClinicAdmin(
            clinicId: widget.clinicId,
            email: _email.text,
            password: _password.text,
            fullName: _fullName.text,
          );
      if (mounted) Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Администратор клиники'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Клиника: ${widget.clinicName}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              const SizedBox(height: 12),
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
              : const Text('Создать'),
        ),
      ],
    );
  }
}

/// Диалог «Модули»: тумблеры по группам [kModuleGroups] с подписями и
/// подсказками из [kModuleCatalog]. Работает по `storedModules` — выбору
/// владельца, а не по работающему набору: иначе модуль, включённый без своей
/// зависимости, выглядел бы выключенным, и сохранение молча стёрло бы выбор.
///
/// Возвращает текст для снэка, если что-то записано, иначе `null`.
class _ModulesDialog extends ConsumerStatefulWidget {
  const _ModulesDialog({required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<_ModulesDialog> createState() => _ModulesDialogState();
}

class _ModulesDialogState extends ConsumerState<_ModulesDialog> {
  late final Set<String> _initial = {
    ...widget.clinic.storedModules,
    ...kCoreModules,
  };
  late final Set<String> _enabled = {..._initial};
  bool _saving = false;

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  bool get _dirty => !_sameSet(_initial, _enabled);

  String _q(String key) => '«${kModuleLabels[key] ?? key}»';

  Future<void> _toggle(ModuleInfo m, bool on) async {
    if (on) {
      setState(() => _enabled.add(m.key));
      return;
    }
    // Кто перестанет работать вместе с этим модулем (включая цепочки).
    final before = effectiveModules(_enabled);
    final after = effectiveModules({..._enabled}..remove(m.key));
    final lost = kAllModules
        .where((k) => k != m.key && before.contains(k) && !after.contains(k))
        .toList();
    if (lost.isNotEmpty) {
      final ok = await confirmDialog(
        context,
        title: 'Выключить «${m.label}»?',
        message:
            'Вместе с этим модулем перестанут работать: '
            '${lost.map(_q).join(', ')}. '
            'Их переключатели останутся включены — они заработают снова, '
            'когда «${m.label}» включат обратно.',
        confirmLabel: 'Выключить',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _enabled.remove(m.key));
  }

  Future<void> _save() async {
    final name = widget.clinic.name;
    if (!_dirty) {
      Navigator.pop(context);
      return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .setModules(widget.clinic.id, _enabled);
      if (mounted) Navigator.pop(context, 'Модули клиники «$name» сохранены.');
    } catch (e) {
      _fail(e);
    }
  }

  /// «Привести к шаблону профиля» — с подтверждением, где перечислено, что
  /// включится и что выключится (по сохранённому состоянию клиники).
  Future<void> _applyTemplate() async {
    final type = widget.clinic.typeInfo;
    final template = <String>{...type.modules, ...kCoreModules};
    final on = kAllModules
        .where((k) => template.contains(k) && !_initial.contains(k))
        .toList();
    final off = kAllModules
        .where((k) => _initial.contains(k) && !template.contains(k))
        .toList();
    if (on.isEmpty && off.isEmpty) {
      final wasDirty = _dirty;
      setState(() {
        _enabled
          ..clear()
          ..addAll(_initial);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Модули уже совпадают с шаблоном «${type.label}».'
            '${wasDirty ? ' Изменения в окне сброшены.' : ''}',
          ),
        ),
      );
      return;
    }
    final ok = await confirmDialog(
      context,
      title: 'Привести к шаблону «${type.label}»?',
      message: [
        if (on.isNotEmpty) 'Включатся: ${on.map(_q).join(', ')}.',
        if (off.isNotEmpty) 'Выключатся: ${off.map(_q).join(', ')}.',
        if (_dirty) 'Несохранённые изменения в этом окне не сохранятся.',
        'Данные модулей не удаляются.',
      ].join('\n\n'),
      confirmLabel: 'Привести к шаблону',
      danger: off.isNotEmpty,
    );
    if (!ok || !mounted) return;
    setState(() => _saving = true);
    try {
      final changed = await ref
          .read(clinicsRepositoryProvider)
          .applyTemplate(widget.clinic.id);
      if (!mounted) return;
      final name = widget.clinic.name;
      Navigator.pop(
        context,
        changed
            ? 'Модули клиники «$name» приведены к шаблону «${type.label}».'
            : 'Модули клиники «$name» уже совпадали с шаблоном.',
      );
    } catch (e) {
      _fail(e);
    }
  }

  void _fail(Object e) {
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }

  @override
  Widget build(BuildContext context) {
    final working = effectiveModules(_enabled);
    final oldSchema = widget.clinic.modulesVersion < kModulesSchemaVersion;
    return AlertDialog(
      title: const Text('Модули клиники'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${widget.clinic.name} · профиль '
                '«${widget.clinic.typeInfo.label}»',
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _saving ? null : _applyTemplate,
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('Привести к шаблону профиля'),
                ),
              ),
              if (oldSchema)
                const Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Text(
                    'Список модулей записан старой версией. Модули, '
                    'появившиеся позже, показаны включёнными — так клиника '
                    'и работает сейчас.',
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                ),
              for (final group in kModuleGroups) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 2),
                  child: Text(
                    group,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.sub,
                    ),
                  ),
                ),
                for (final m in kModuleCatalog.where((m) => m.group == group))
                  _moduleSwitch(m, working),
              ],
              const SizedBox(height: 12),
              const Text(
                'Выключенный модуль скрыт у сотрудников клиники и закрыт '
                'правилами доступа. Данные модуля не удаляются: при '
                'включении всё вернётся.',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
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
              : const Text('Сохранить'),
        ),
      ],
    );
  }

  Widget _moduleSwitch(ModuleInfo m, Set<String> working) {
    final on = _enabled.contains(m.key);
    // Зависимость не работает → модуль не заработает, даже если включён.
    // Включённому — красная пометка (обещание не выполняется), выключенному
    // — серая (что понадобится, если его включить).
    // «Лабораторный процесс» без «Назначений» в рабочих остаётся (правила
    // его видят), но не работает — пометка та же, красная.
    final blocked =
        !m.isCore &&
        on &&
        (!working.contains(m.key) ||
            moduleWorksWithMissing(m.key, working).isNotEmpty);
    final needs = _needs(m, working);
    return SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(m.label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(m.hint, style: const TextStyle(fontSize: 12)),
          if (needs != null)
            Text(
              blocked
                  ? 'Не работает без ${needs.any ? 'одного из: ' : ''}'
                        '${needs.names}'
                  : needs.any
                  ? 'Нужен один из модулей: ${needs.names}'
                  : 'Нужен модуль ${needs.names}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: blocked ? FontWeight.w700 : FontWeight.w400,
                color: blocked ? AppColors.red : AppColors.muted,
              ),
            ),
        ],
      ),
      // «Картотека» — основа: на карте пациента держится всё остальное.
      value: m.isCore || on,
      onChanged: (_saving || m.isCore) ? null : (v) => _toggle(m, v),
    );
  }

  /// Каких модулей не хватает [m] при текущем выборе (`any` — достаточно
  /// одного из перечисленных) или `null`, если зависимости работают.
  ({String names, bool any})? _needs(ModuleInfo m, Set<String> working) {
    final missing = moduleRequiresAll(
      m,
    ).where((k) => !working.contains(k)).toList();
    if (missing.isNotEmpty) {
      return (names: missing.map(_q).join(', '), any: false);
    }
    if (m.requiresAny.isNotEmpty && !m.requiresAny.any(working.contains)) {
      return (names: m.requiresAny.map(_q).join(', '), any: true);
    }
    final worksWith = moduleWorksWithMissing(m.key, working);
    if (worksWith.isNotEmpty) {
      return (names: worksWith.map(_q).join(', '), any: false);
    }
    return null;
  }
}

/// Диалог «Переименовать / сменить тип». При смене типа предупреждает (через
/// confirmDialog), что подзаголовок и модули будут сброшены на шаблон нового
/// типа. Возвращает `true`, если изменения сохранены.
class _EditClinicDialog extends ConsumerStatefulWidget {
  const _EditClinicDialog({required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<_EditClinicDialog> createState() => _EditClinicDialogState();
}

class _EditClinicDialogState extends ConsumerState<_EditClinicDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.clinic.name,
  );
  // Реквизиты для шапки печатных бланков (необязательные).
  late final TextEditingController _address = TextEditingController(
    text: widget.clinic.address ?? '',
  );
  late final TextEditingController _phone = TextEditingController(
    text: widget.clinic.phone ?? '',
  );
  late String? _stampPng = widget.clinic.stampPng;
  late final TextEditingController _license = TextEditingController(
    text: widget.clinic.licenseNo ?? '',
  );
  late String _type = widget.clinic.type;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _phone.dispose();
    _license.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final typeChanged = _type != widget.clinic.type;
    if (typeChanged) {
      final newType = clinicTypeFor(_type);
      final ok = await confirmDialog(
        context,
        title: 'Сменить тип клиники?',
        message:
            'Тип станет «${newType.label}». Подзаголовок и набор модулей '
            'будут СБРОШЕНЫ на шаблон нового типа (ручную настройку модулей '
            'придётся повторить). Данные клиники не удаляются.',
        confirmLabel: 'Сменить тип',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .updateClinic(
            widget.clinic.id,
            // Не тронутое название не пишем: в поле стоит исправленное при
            // чтении (correctClinicName), и сохранение одного телефона
            // молча переименовало бы клинику в базе.
            name: _name.text.trim() == widget.clinic.name.trim()
                ? null
                : _name.text,
            // Тип передаём только при реальной смене — чтобы не сбрасывать
            // ручную настройку модулей при простом переименовании.
            type: typeChanged ? _type : null,
            address: _address.text,
            phone: _phone.text,
            licenseNo: _license.text,
            // Пустая строка = очистить, поэтому null превращаем в ''.
            stampPng: _stampPng ?? '',
          );
      if (mounted) Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Клиника — реквизиты'),
      // Форма выросла до 6 полей — прокручиваем, чтобы диалог не переполнялся
      // на невысоких экранах и на клавиатуре мобильного.
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Название клиники',
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Обязательное поле'
                      : null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _type,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Тип клиники',
                    isDense: true,
                  ),
                  items: [
                    for (final t in kClinicTypes)
                      DropdownMenuItem(value: t.key, child: Text(t.label)),
                  ],
                  onChanged: (v) =>
                      setState(() => _type = v ?? widget.clinic.type),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Смена типа сбросит подзаголовок и модули на шаблон нового '
                  'типа.',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Реквизиты для печатных бланков',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.sub,
                  ),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _address,
                  decoration: const InputDecoration(
                    labelText: 'Адрес',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Телефон',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _license,
                  decoration: const InputDecoration(
                    labelText: 'Номер лицензии',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                FacsimilePicker(
                  label: 'Штамп клиники',
                  hint:
                      'PNG на прозрачном фоне, примерно 400×400. Печатается '
                      'рядом с подписью на бланках результатов и заключений.',
                  value: _stampPng,
                  onChanged: (v) => setState(() => _stampPng = v),
                  previewHeight: 64,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Название, специальность и эти реквизиты печатаются в шапке '
                  'всех бланков (результаты, заключения, журналы, отчёты).',
                  style: TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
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
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// «Оплата в Регистратуре» клиники — два режима с объяснением.
///
/// Решение владельца платформы, а не настройка рабочего места: от него
/// зависит, принимает ли Регистратура деньги сама. Поэтому живёт в
/// документе клиники (`reception_payment`), а правила дают писать его только
/// владельцу платформы.
class _ReceptionPaymentDialog extends ConsumerStatefulWidget {
  const _ReceptionPaymentDialog({required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<_ReceptionPaymentDialog> createState() =>
      _ReceptionPaymentDialogState();
}

class _ReceptionPaymentDialogState
    extends ConsumerState<_ReceptionPaymentDialog> {
  late String _mode = widget.clinic.receptionPayment;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .setReceptionPayment(
            widget.clinic.id,
            _mode == kReceptionPayAtRegistration,
          );
      if (mounted) Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    final hasCash = widget.clinic.has(kModPayments);
    return AlertDialog(
      title: const Text('Оплата в Регистратуре'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.clinic.name,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              const SizedBox(height: 8),
              RadioGroup<String>(
                groupValue: _mode,
                onChanged: (v) {
                  if (_saving || v == null) return;
                  setState(() => _mode = v);
                },
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<String>(
                      value: kReceptionPayAtRegistration,
                      contentPadding: EdgeInsets.zero,
                      title: Text('При регистрации'),
                      subtitle: Text(
                        'Приём записывается и оплата проводится сразу, без '
                        'отдельного подтверждения.',
                      ),
                    ),
                    RadioListTile<String>(
                      value: kReceptionPayCashier,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Через кассу'),
                      subtitle: Text('Приём ждёт оплаты в очереди.'),
                    ),
                  ],
                ),
              ),
              if (!hasCash) ...[
                const SizedBox(height: 6),
                // Без «Кассы» денег в программе нет вовсе: режим сохранится,
                // но заработает, только когда модуль включат.
                const Text(
                  'У клиники выключен модуль «Касса»: оплата в программе не '
                  'принимается, и режим начнёт действовать после его '
                  'включения.',
                  style: TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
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
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// «Оплата без подтверждений» — пункт меню, заголовок диалога и строка
/// карточки клиники.
const String kAutoPayTitle = 'Оплата без подтверждений';

/// Подпись переключателя «Оплаты без подтверждений».
const String kAutoPaySwitchLabel =
    'Проводить оплату при регистрации без окна «Чек» и открывать смену '
    'кассы автоматически';

/// Сохранили, ничего не поменяв.
const String kAutoPayNothingWritten = 'Изменений нет — ничего не записано.';

/// «Оплата без подтверждений» клиники (`reception_auto_pay`) — решение
/// владельца платформы, по образцу «Касса: исключения».
///
/// Просьба владельца «Цадмир (основная)»: оплата у стойки уже проходит
/// одним нажатием, но за ним каждый раз вставало окно «Чек», а утром —
/// открытие смены с той же суммой, что кассир вчера пересчитал. Только
/// владелец платформы и только явная запись со строкой в журнале клиники:
/// от этого решения зависит, открывает ли Регистратура смену кассы сама.
///
/// Сначала читается документ клиники: модель сводит «поля нет» к
/// «выключено», а здесь нужно сказать «выключено (по умолчанию)».
class ReceptionAutoPayDialog extends ConsumerStatefulWidget {
  const ReceptionAutoPayDialog({super.key, required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<ReceptionAutoPayDialog> createState() =>
      _ReceptionAutoPayDialogState();
}

class _ReceptionAutoPayDialogState
    extends ConsumerState<ReceptionAutoPayDialog> {
  /// Записанное значение: `null` — поля нет (по умолчанию выключено).
  late final Future<bool?> _load = ref
      .read(clinicsRepositoryProvider)
      .readReceptionAutoPay(widget.clinic.id);

  /// Выбор владельца; `null` — переключатель не трогали.
  bool? _value;
  bool _saving = false;

  Future<void> _save(bool? was) async {
    setState(() => _saving = true);
    try {
      final written = await ref
          .read(clinicsRepositoryProvider)
          .setReceptionAutoPay(widget.clinic.id, _value ?? (was ?? false));
      // `false` — ничего не меняли: не пишем и не рапортуем «сохранено».
      if (mounted) Navigator.pop(context, written);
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

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool?>(
      future: _load,
      builder: (context, snap) {
        final loaded = snap.connectionState == ConnectionState.done;
        final failed = loaded && snap.hasError;
        final ready = loaded && !failed;
        return AlertDialog(
          title: const Text(kAutoPayTitle),
          content: SizedBox(
            width: 480,
            child: !ready
                ? (failed
                      ? Text(
                          'Не удалось прочитать клинику: '
                          '${friendlyError(snap.error)} Настройка не '
                          'показана — это не значит, что она выключена.',
                        )
                      : const SizedBox(
                          height: 80,
                          child: Center(child: CircularProgressIndicator()),
                        ))
                : _body(snap.data),
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: _saving || !ready ? null : () => _save(snap.data),
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Сохранить'),
            ),
          ],
        );
      },
    );
  }

  Widget _body(bool? was) {
    final c = widget.clinic;
    final on = _value ?? (was ?? false);
    const note = TextStyle(fontSize: 12.5, color: AppColors.sub, height: 1.35);
    const warn = TextStyle(fontSize: 12, color: AppColors.amber);
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            c.name,
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            key: const Key('auto-pay-switch'),
            value: on,
            contentPadding: EdgeInsets.zero,
            title: const Text(kAutoPaySwitchLabel),
            subtitle: Text('Сейчас: ${receptionAutoPayLabel(was)}.'),
            onChanged: _saving ? null : (v) => setState(() => _value = v),
          ),
          const SizedBox(height: 4),
          const Text(
            'Включено — после «Зарегистрировать и оплатить» окно «Чек» не '
            'открывается: внизу экрана появляется «Оплачено: сумма · талон '
            '№ N» с кнопкой «Чек», а у приёма в очереди остаётся «Печать '
            'чека». Если на рабочем месте включена «Печатать чек сразу после '
            'оплаты», чек печатается сам, без окна.',
            style: note,
          ),
          const SizedBox(height: 6),
          const Text(
            'Смена кассы закрыта — Регистратура откроет её сама с остатком '
            'последнего пересчёта (в журнале — обычное открытие смены) и тем '
            'же нажатием проведёт оплату. Если остаток последнего пересчёта '
            'неизвестен, не закрыта смена прошлого дня или нет связи, смена '
            'сама не откроется: Регистратура скажет почему, и смену '
            'открывают в Кассе, как сейчас. Исключение «без смены» с '
            'причиной эта настройка не создаёт никогда.',
            style: note,
          ),
          const SizedBox(height: 6),
          const Text(
            'Действует только вместе с «Оплата в Регистратуре: при '
            'регистрации». В режиме «через кассу» настройка ни на что не '
            'влияет.',
            style: note,
          ),
          if (!c.payAtRegistration) ...[
            const SizedBox(height: 6),
            Text(
              'Сейчас у клиники «Оплата в Регистратуре: '
              '${receptionPaymentLabel(c.receptionPayment)}» — настройка '
              'начнёт действовать после смены режима на «при регистрации».',
              style: warn,
            ),
          ],
          if (c.has(kModKkm)) ...[
            const SizedBox(height: 6),
            const Text(
              'У клиники модуль «ККМ»: номер чека ККМ сразу не '
              'спрашивается — его вводят в окне «Чек» (кнопка в сообщении '
              'после оплаты) или в реестре ККМ.',
              style: warn,
            ),
          ],
          if (!c.has(kModPayments)) ...[
            const SizedBox(height: 6),
            const Text(
              'У клиники выключен модуль «Касса»: денег в программе нет, и '
              'настройка начнёт действовать после его включения.',
              style: warn,
            ),
          ],
        ],
      ),
    );
  }
}

/// Подписи переключателей флагов кассы — одни на диалог и тесты.
const String kCashOverrideSwitchLabel =
    'Разрешить проводить деньги без открытой смены (с причиной)';
const String kRegisterPricedSwitchLabel =
    'Разрешить записывать платный визит при закрытой кассе';

/// «Касса: исключения» — два решения владельца платформы о кассе клиники
/// (C6, docs/ibn_sina/PLAN.md §2.4). Тот же порядок, что у «Оплаты в
/// Регистратуре»: решение о деньгах клиники, поэтому только владелец
/// платформы, только явная запись и строка в журнале клиники.
///
/// Сначала читается документ клиники: модель сводит «поля нет» к
/// умолчанию, а здесь нужно сказать, что решение ещё не принималось.
class _CashFlagsDialog extends ConsumerStatefulWidget {
  const _CashFlagsDialog({required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<_CashFlagsDialog> createState() => _CashFlagsDialogState();
}

class _CashFlagsDialogState extends ConsumerState<_CashFlagsDialog> {
  late final Future<CashFlags> _load = ref
      .read(clinicsRepositoryProvider)
      .readCashFlags(widget.clinic.id);
  bool? _override;
  bool? _registerPriced;
  bool _saving = false;

  Future<void> _save(CashFlags was) async {
    setState(() => _saving = true);
    try {
      final written = await ref
          .read(clinicsRepositoryProvider)
          .setCashFlags(
            widget.clinic.id,
            overrideAllowed: _override,
            registerPriced: _registerPriced,
          );
      // `false` — ничего не меняли: не пишем и не рапортуем «сохранено».
      if (mounted) Navigator.pop(context, written);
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

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<CashFlags>(
      future: _load,
      builder: (context, snap) {
        final was = snap.data;
        return AlertDialog(
          title: const Text('Касса: исключения'),
          content: SizedBox(
            width: 460,
            child: was == null
                ? (snap.hasError
                      ? Text(
                          'Не удалось прочитать клинику: '
                          '${friendlyError(snap.error)} Флаги не показаны — '
                          'это не значит, что их нет.',
                        )
                      : const SizedBox(
                          height: 80,
                          child: Center(child: CircularProgressIndicator()),
                        ))
                : _body(was),
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: _saving || was == null ? null : () => _save(was),
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Сохранить'),
            ),
          ],
        );
      },
    );
  }

  Widget _body(CashFlags was) {
    final override = _override ?? was.effectiveOverride;
    final registerPriced = _registerPriced ?? was.effectiveRegisterPriced;
    final hasCash = widget.clinic.has(kModPayments);
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.clinic.name,
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            value: override,
            contentPadding: EdgeInsets.zero,
            title: const Text(kCashOverrideSwitchLabel),
            subtitle: Text(
              'Сейчас: ${was.overrideLabel}. Выключено — оплату и возврат '
              'при закрытой кассе не проведёт никто, даже супер-админ '
              'клиники.',
            ),
            onChanged: _saving ? null : (v) => setState(() => _override = v),
          ),
          SwitchListTile(
            value: registerPriced,
            contentPadding: EdgeInsets.zero,
            title: const Text(kRegisterPricedSwitchLabel),
            subtitle: Text(
              'Сейчас: ${was.registerPricedLabel}. Включено — Регистратура '
              'записывает платный визит «ждёт оплаты» и до открытия смены '
              '(утренний забор крови); деньги примут только после открытия '
              'смены.',
            ),
            onChanged: _saving
                ? null
                : (v) => setState(() => _registerPriced = v),
          ),
          if (!hasCash) ...[
            const SizedBox(height: 6),
            const Text(
              'У клиники выключен модуль «Касса»: денег в программе нет, и '
              'флаги начнут действовать после его включения.',
              style: TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ],
        ],
      ),
    );
  }
}

/// Диалог «Оплата»: «Оплачено по» (последний оплаченный день ВКЛЮЧИТЕЛЬНО)
/// или «Без ограничения». Показывает, каким станет доступ после сохранения,
/// и переспрашивает, если выбранная дата сразу переводит клинику в льготный
/// период или «только просмотр» — дату в прошлом легко выбрать случайно.
/// Возвращает `true`, если сохранено.
class _PaidUntilDialog extends ConsumerStatefulWidget {
  const _PaidUntilDialog({required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<_PaidUntilDialog> createState() => _PaidUntilDialogState();
}

class _PaidUntilDialogState extends ConsumerState<_PaidUntilDialog> {
  /// Нераспознанное значение — НЕ «без ограничения»: иначе диалог открылся
  /// бы с включённым тумблером, и «Сохранить» ушло бы в «ничего не менялось»
  /// — мусор, на котором правила закрыли запись клиники, остался бы в
  /// документе, а владельцу не из чего было бы понять, что его надо стереть.
  late bool _unlimited =
      widget.clinic.paidUntil == null && !widget.clinic.paidUntilUnreadable;

  /// Последний оплаченный день — календарная дата по Бишкеку
  /// ([clinicDate]: `DateTime.utc(г, м, д)`), как её и показывают клинике.
  late DateTime? _lastDay = _lastPaidDayOf(widget.clinic);
  bool _saving = false;

  /// «Сегодня» — по Бишкеку, а не по часам устройства владельца: от него
  /// считаются «+1 мес.» и предупреждение «срок уже прошёл».
  static DateTime _today() => clinicToday();

  /// [d] + [months] месяцев; день, которого нет в целевом месяце, прижимается
  /// к его последнему дню (31.01 + 1 мес. = 28/29.02, а не 03.03).
  static DateTime _addMonths(DateTime d, int months) {
    final first = DateTime.utc(d.year, d.month + months);
    final lastDay = DateTime.utc(first.year, first.month + 1, 0).day;
    return DateTime.utc(
      first.year,
      first.month,
      d.day > lastDay ? lastDay : d.day,
    );
  }

  /// Начало нового периода: первый неоплаченный день, если он ещё впереди
  /// (продление без разрыва), иначе сегодня (оплата после перерыва идёт с
  /// даты оплаты). Всё — календарными датами по Бишкеку.
  DateTime get _extendBase {
    final today = _today();
    final current = _lastPaidDayOf(widget.clinic);
    if (current == null) return today;
    final firstUnpaid = current.add(const Duration(days: 1));
    return firstUnpaid.isAfter(today) ? firstUnpaid : today;
  }

  void _extend(int months) {
    final firstUnpaid = _addMonths(_extendBase, months);
    setState(() {
      _unlimited = false;
      _lastDay = firstUnpaid.subtract(const Duration(days: 1));
    });
  }

  Future<void> _pickDate() async {
    final today = _today();
    final first = DateTime.utc(2020);
    final last = DateTime.utc(today.year + 10, 12, 31);
    var initial = _lastDay ?? _addMonths(today, 1);
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      // Отметка «сегодня» в календаре — тоже по Бишкеку.
      currentDate: today,
      helpText: 'Оплачено по (включительно)',
    );
    if (picked != null && mounted) {
      setState(() {
        _unlimited = false;
        _lastDay = clinicDate(picked);
      });
    }
  }

  /// Доступ, который будет у клиники после сохранения (`null` — дата ещё не
  /// выбрана).
  ClinicAccess? get _preview {
    final d = _lastDay;
    if (!_unlimited && d == null) return null;
    return ClinicAccess.of(
      active: widget.clinic.active,
      paidUntil: _unlimited ? null : paidBoundaryFor(d!),
      now: DateTime.now(),
    );
  }

  Future<void> _save() async {
    final preview = _preview;
    if (preview == null) return;
    final was = _lastPaidDayOf(widget.clinic);
    // Нераспознанное значение изменено всегда: и дата, и «без ограничения»
    // его перезаписывают (репозиторий сверяет с сырым полем и удалит мусор).
    final unchanged =
        !widget.clinic.paidUntilUnreadable &&
        (_unlimited
            ? was == null
            : was != null &&
                  _lastDay != null &&
                  was.isAtSameMomentAs(_lastDay!));
    if (unchanged) {
      // Ничего не меняли — не пишем и не рапортуем «сохранено».
      Navigator.pop(context);
      return;
    }
    final lockedNow =
        preview.level == ClinicAccessLevel.readOnly ||
        preview.level == ClinicAccessLevel.grace;
    if (lockedNow) {
      final ok = await confirmDialog(
        context,
        title: 'Срок уже прошёл',
        message: preview.level == ClinicAccessLevel.readOnly
            ? 'С этой датой клиника «${widget.clinic.name}» сразу перейдёт '
                  'в режим «только просмотр»: новые записи вноситься не '
                  'будут. Сохранить?'
            : 'С этой датой у клиники «${widget.clinic.name}» сразу начнётся '
                  'льготный период (${preview.days ?? '—'} дн.), затем — '
                  'только просмотр. Сохранить?',
        confirmLabel: 'Сохранить',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(clinicsRepositoryProvider)
          .setPaidUntil(widget.clinic.id, _unlimited ? null : _lastDay);
      if (mounted) Navigator.pop(context, true);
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

  @override
  Widget build(BuildContext context) {
    final current = _accessBadge(widget.clinic.access());
    final preview = _preview;
    final previewBadge = preview == null ? null : _accessBadge(preview);
    final lastDay = _lastDay;
    final extendsFromCurrent = !_extendBase.isAtSameMomentAs(_today());
    return AlertDialog(
      title: const Text('Оплата клиники'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.clinic.name,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Сейчас:', style: TextStyle(fontSize: 13)),
                  StatusBadge(current.label, kind: current.kind),
                ],
              ),
              if (widget.clinic.paidUntilUnreadable) ...[
                const SizedBox(height: 6),
                const Text(
                  'В поле оплаты записано значение, которое не читается как '
                  'дата (вписано руками в консоли). Правила на нём закрывают '
                  'клинике внесение записей. Выберите дату или «Без '
                  'ограничения» и сохраните — значение будет перезаписано.',
                  style: TextStyle(fontSize: 12, color: AppColors.red),
                ),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Без ограничения'),
                subtitle: const Text(
                  'Срок не задан: ни предупреждений, ни блокировки.',
                ),
                value: _unlimited,
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _unlimited = v),
              ),
              if (!_unlimited) ...[
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: _saving ? null : _pickDate,
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text(
                    lastDay == null
                        ? 'Выбрать дату «оплачено по»'
                        : 'Оплачено по ${_dmy(lastDay)} включительно',
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  extendsFromCurrent
                      ? 'Продлить от текущего срока:'
                      : 'Оплатить с сегодняшнего дня:',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final m in const [1, 3, 6, 12])
                      ActionChip(
                        label: Text('+$m мес.'),
                        onPressed: _saving ? null : () => _extend(m),
                      ),
                  ],
                ),
              ],
              if (previewBadge != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'После сохранения:',
                      style: TextStyle(fontSize: 13),
                    ),
                    StatusBadge(previewBadge.label, kind: previewBadge.kind),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              const Text(
                'Клиника работает по выбранный день включительно (до полуночи '
                'по Бишкеку). За '
                '$kPaymentWarnDays дн. до конца её сотрудники видят '
                'предупреждение, после конца — $kPaymentGraceDays дн. '
                'льготного периода, затем только просмотр и печать: новые '
                'записи не вносятся. Данные не удаляются.',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: (_saving || preview == null) ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}
