import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../auth/application/auth_controller.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../../staff/presentation/staff_tile.dart';
import '../domain/clinic.dart';

/// Сотрудники ОДНОЙ клиники — открывается из экрана «Клиники» (действие
/// «Сотрудники» в меню плитки). Платформенный владелец видит здесь «какой
/// сотрудник из какой клиники» и управляет ими (роль/права/доступ) теми же
/// диалогами, что и на общем экране «Сотрудники» (через общий [StaffTile]).
///
/// Список берётся из общего `staffListProvider` (владелец получает всех) и
/// фильтруется по `clinic_id` этой клиники — отдельного запроса не нужно.
class ClinicStaffScreen extends ConsumerWidget {
  const ClinicStaffScreen({super.key, required this.clinic});

  final Clinic clinic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(authControllerProvider).user?.id;
    final staff = ref.watch(staffListProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: Text('Сотрудники — ${clinic.name}'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(staffListProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            ?_accessNote(clinic),
            Expanded(child: _list(ref, staff, userId)),
          ],
        ),
      ),
    );
  }

  /// Почему сотрудники этой клиники сейчас работают не в полную силу.
  /// Владелец открывает этот список, разбираясь с жалобой «не можем войти /
  /// не сохраняется» — причина должна быть видна здесь же, а не только на
  /// экране «Клиники». `null` — ограничений нет.
  Widget? _accessNote(Clinic c) {
    final a = c.access();
    final days = a.days ?? '—';
    final (String, Color, Color)? note = switch (a.level) {
      ClinicAccessLevel.suspended => (
        'Клиника приостановлена: её сотрудники не могут работать. '
            'Данные сохранены.',
        AppColors.sub,
        AppColors.line2,
      ),
      ClinicAccessLevel.readOnly => (
        'Оплата закончилась: сотрудники только просматривают и печатают, '
            'новые записи не вносятся.',
        AppColors.red,
        AppColors.redBg,
      ),
      ClinicAccessLevel.grace => (
        'Оплата закончилась, идёт льготный период ($days дн.): сотрудники '
            'ещё работают, затем — только просмотр.',
        AppColors.red,
        AppColors.redBg,
      ),
      ClinicAccessLevel.expiringSoon => (
        'Оплата скоро закончится: осталось $days дн.',
        AppColors.amber,
        AppColors.amberBg,
      ),
      ClinicAccessLevel.full => null,
    };
    if (note == null) return null;
    final (text, fg, bg) = note;
    return Container(
      width: double.infinity,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(
        text,
        style: TextStyle(color: fg, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _list(
    WidgetRef ref,
    AsyncValue<List<StaffMember>> staff,
    String? userId,
  ) {
    return AsyncValueWidget<List<StaffMember>>(
      value: staff,
      onRetry: () => ref.invalidate(staffListProvider),
      builder: (all) {
        final items = all.where((s) => s.clinicId == clinic.id).toList();
        if (items.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(28),
              child: Text(
                'В этой клинике пока нет сотрудников.',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  children: [
                    for (final s in items)
                      StaffTile(staff: s, isSelf: s.uid == userId),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
