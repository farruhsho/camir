import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show kModAudit;
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../data/staff_repository.dart';
import '../domain/platform_marks.dart';

/// Отметки «создан или повышен владельцем платформы» для «Сотрудников»
/// супер-админа клиники (фаза 5ж, ТЗ 5.11) — по журналу клиники.
///
/// Только супер-админу своей клиники (не владельцу платформы: отметки — о
/// его же действиях, и правила журнала чужой клиники ему без разрешения
/// отдают записи о сотрудниках и так). `null` — не показывать.
///
/// Одно чтение на открытие «Сотрудников»: последние [kPlatformMarksScan]
/// записей о сотрудниках (индекс `audit (clinic_id, module, created_at ↓)`).
final platformOwnerMarksProvider =
    FutureProvider.autoDispose<PlatformOwnerMarks?>((ref) async {
      final user = ref.watch(authControllerProvider.select((s) => s.user));
      if (user == null || !user.isSuperuser || user.isPlatformAdmin) {
        return null;
      }
      final clinicId = ClinicScope.current;
      if (clinicId == null || clinicId.isEmpty) return null;
      // Модуль журнала выключен — правило чтения audit (moduleOn('audit'))
      // откажет и суперу; не спрашивать и сказать причину честно, а не
      // «не удалось прочитать» (ревью 5ж).
      if (!ref.watch(moduleOnProvider(kModAudit))) {
        return const PlatformOwnerMarks.auditModuleOff();
      }
      final staff = await ref.watch(staffListProvider.future);
      final page = await ref
          .watch(auditRepositoryProvider)
          .staffModuleRecent(clinicId: clinicId, limit: kPlatformMarksScan);
      return platformOwnerMarksOf(
        entries: page.entries,
        staff: staff,
        clinicId: clinicId,
        truncated: page.truncated,
      );
    });

/// Полоса на плитке профиля, если владелец платформы его завёл или повысил.
class PlatformOwnerMarkBand extends ConsumerWidget {
  const PlatformOwnerMarkBand({super.key, required this.uid});

  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mark = ref.watch(platformOwnerMarksProvider).valueOrNull?.marks[uid];
    if (mark == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        platformOwnerMarkText(mark),
        style: const TextStyle(fontSize: 12, color: AppColors.amber),
      ),
    );
  }
}

/// Пометка над списком: отметки неполны или не проверены.
class PlatformOwnerMarksNote extends ConsumerWidget {
  const PlatformOwnerMarksNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(platformOwnerMarksProvider);
    final String? text = v.when(
      data: (m) => (m?.auditModuleOff ?? false)
          ? kPlatformMarksAuditOffNote
          : (m?.truncated ?? false)
          ? kPlatformMarksTruncatedNote
          : null,
      loading: () => null,
      error: (_, _) => kPlatformMarksFailedNote,
    );
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        text,
        style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
      ),
    );
  }
}
