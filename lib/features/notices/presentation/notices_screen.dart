import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../auth/application/auth_controller.dart';
import '../data/notices_repository.dart';
import '../domain/emergency_notice.dart';
import 'notice_pdf.dart';

/// Журнал экстренных извещений (ф. 058/у).
///
/// Экран открывают, чтобы УСПЕТЬ: срок подачи — 12 часов с момента установления
/// диагноза. Поэтому наверху счётчик просроченных, а в списке первым идёт то,
/// у чего меньше времени, а не то, что позже создано.
class NoticesScreen extends ConsumerWidget {
  const NoticesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('encounters.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Извещения 058/у')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final canSend = user?.can('encounters.write') ?? false;
    final notices = ref.watch(noticesProvider);
    final now = DateTime.now();

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Извещения 058/у'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(noticesProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<NoticesPage>(
          value: notices,
          onRetry: () => ref.invalidate(noticesProvider),
          builder: (page) {
            final items = page.items;
            // Неотправленные загружены ВСЕ (см. NoticesRepository.list), поэтому
            // счётчик просрочки полон и при усечённом журнале.
            final overdue = overdueCount(items, now);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (overdue > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: AppColors.redBg,
                                borderRadius: BorderRadius.circular(
                                  AppColors.rField,
                                ),
                              ),
                              child: Text(
                                'Просрочено извещений: $overdue. Срок подачи — '
                                '12 часов с момента установления диагноза.',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.red,
                                ),
                              ),
                            ),
                          ),
                        // Оговорка о бланке стоит на экране, а не только в
                        // коде: тот, кто сдаёт форму, должен знать, что её
                        // вид нужно сверить.
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppColors.line2,
                              borderRadius: BorderRadius.circular(
                                AppColors.rField,
                              ),
                            ),
                            child: const Text(
                              'Бланк собран по стандартной форме 058/у. '
                              'Действующий вид бланка и порядок подачи в КР '
                              'сверьте с юристом клиники.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.sub,
                              ),
                            ),
                          ),
                        ),
                        if (items.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Извещений нет.',
                                style: TextStyle(color: AppColors.sub),
                              ),
                            ),
                          )
                        else
                          for (final n in items)
                            _tile(context, ref, n, now, canSend),
                        // Усечение касается только старых ОТПРАВЛЕННЫХ —
                        // поэтому пометка внизу, там, где человек, листая в
                        // поисках давнего извещения, упрётся в конец списка.
                        // Без неё конец списка читался как «больше не было».
                        if (page.truncated)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: AppColors.amberBg,
                                borderRadius: BorderRadius.circular(
                                  AppColors.rField,
                                ),
                              ),
                              child: Text(
                                'Показаны все неотправленные и последние '
                                '${page.recentLimit} извещений. Более ранние '
                                'отправленные здесь не видны — это НЕ значит, '
                                'что их не было.',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.amber,
                                ),
                              ),
                            ),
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

  Widget _tile(
    BuildContext context,
    WidgetRef ref,
    EmergencyNotice n,
    DateTime now,
    bool canSend,
  ) {
    final (Color color, BadgeKind kind) = n.isSent
        ? (
            n.sentLate ? AppColors.red : AppColors.green,
            n.sentLate ? BadgeKind.danger : BadgeKind.success,
          )
        : n.isOverdue(now)
        ? (AppColors.red, BadgeKind.danger)
        : n.isUrgent(now)
        ? (AppColors.amber, BadgeKind.warning)
        : (AppColors.sub, BadgeKind.info);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        n.patientName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${n.diagnosis} · ${n.icdCode}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                  ),
                ),
                StatusBadge(n.statusLabel, kind: kind),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              n.deadlineLabel(now),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            if (n.isSent && n.sentToName != null)
              Text(
                'Куда: ${n.sentToName}'
                '${n.registrationNo != null ? ' · рег. № ${n.registrationNo}' : ''}',
                style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Печать'),
                  onPressed: () => _print(context, ref, n),
                ),
                if (canSend && !n.isSent) ...[
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => _markSent(context, ref, n),
                    child: const Text('Отправлено'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _print(
    BuildContext context,
    WidgetRef ref,
    EmergencyNotice n,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final accessLog = ref.read(accessLogRepositoryProvider);
    try {
      await printEmergencyNotice(n, brand: ref.read(pdfBrandProvider));
      // Журнал доступа (фаза 5в, ТЗ 7): извещение — диагноз пациента на
      // бумаге, ушедшей из системы.
      await accessLog.log(
        patientId: n.patientId,
        action: kAccessPrint,
        objectId: '$kAccessObjNotice${n.id}',
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _markSent(
    BuildContext context,
    WidgetRef ref,
    EmergencyNotice n,
  ) async {
    final to = TextEditingController();
    final reg = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Извещение отправлено'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: to,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Куда отправлено',
                  hintText: 'наименование центра санэпиднадзора',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reg,
                decoration: const InputDecoration(
                  labelText: 'Регистрационный номер (если присвоен)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Момент отправки фиксируется временем сервера — по нему потом '
                'судят, уложились ли в 12 часов.',
                style: TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Отметить'),
          ),
        ],
      ),
    );
    final toName = to.text.trim();
    final regNo = reg.text.trim();
    to.dispose();
    reg.dispose();
    if (ok != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(noticesRepositoryProvider)
          .markSent(n, sentToName: toName, registrationNo: regNo);
      ref.invalidate(noticesProvider);
      messenger.showSnackBar(
        const SnackBar(content: Text('Извещение отмечено отправленным')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}
