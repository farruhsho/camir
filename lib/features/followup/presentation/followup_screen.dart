import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/followup_repository.dart';
import '../../messaging/domain/patient_message.dart';
import '../../messaging/presentation/send_message_dialog.dart';
import '../../patients/data/patients_repository.dart';
import '../domain/followup.dart';

/// Экран «Наблюдение» — recall-лист диспансерного наблюдения.
///
/// Отвечает на вопрос, которого нет ни в одном модуле D-Clinics: «кого звать на
/// этой неделе». Их напоминания — про предстоящий приём, то есть про того, кто
/// УЖЕ записался; здесь система сама находит тех, кто НЕ записался, хотя по
/// протоколу должен был. Непришедший пациент — это одновременно потерянный
/// клинический результат и потерянный чек.
class FollowUpScreen extends ConsumerStatefulWidget {
  const FollowUpScreen({super.key});

  @override
  ConsumerState<FollowUpScreen> createState() => _FollowUpScreenState();
}

class _FollowUpScreenState extends ConsumerState<FollowUpScreen> {
  /// Показывать только просроченные (по умолчанию — да: список для обзвона).
  bool _onlyOverdue = true;

  /// Фильтр по виду наблюдения; `null` — все.
  FollowUpKind? _kind;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('followup.view') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Наблюдение')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к плану наблюдения.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final tasks = ref.watch(followUpTasksProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Наблюдение'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(followUpTasksProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<FollowUpList>(
          value: tasks,
          onRetry: () => ref.invalidate(followUpTasksProvider),
          builder: (list) {
            final all = list.tasks;
            final overdue = all.where((t) => t.isOverdue).toList();
            final filtered = all
                .where((t) => !_onlyOverdue || t.isOverdue)
                .where((t) => _kind == null || t.kind == _kind)
                .toList();

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Неполнота — ДО сводки. «Все контроли в срок» на
                        // экране, собранном не из всех источников, означает,
                        // что пациента не вернут на контрольный ПЦР и об этом
                        // никто не узнает.
                        if (!list.isComplete)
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
                                'Список НЕПОЛНЫЙ: не прочитано — '
                                '${list.failedSources.join(', ')}. Часть '
                                'контролей сюда не попала, и пустой список не '
                                'означает, что всё в срок. Обновите экран.',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.red,
                                ),
                              ),
                            ),
                          ),
                        _summary(all.length, overdue.length),
                        const SizedBox(height: 12),
                        _filters(all),
                        const SizedBox(height: 16),
                        if (filtered.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Никого звать не нужно — все контроли в срок.',
                                style: TextStyle(color: AppColors.sub),
                              ),
                            ),
                          )
                        else
                          for (final t in filtered) _TaskTile(task: t),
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

  Widget _summary(int total, int overdue) => AppCard(
    child: Row(
      children: [
        const Icon(Icons.event_repeat, size: 22, color: AppColors.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                overdue == 0
                    ? 'Просроченных контролей нет'
                    : 'Просрочено контролей: $overdue',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: overdue == 0 ? AppColors.green : AppColors.red,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Всего в плане на ближайший месяц: $total',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _filters(List<FollowUpTask> all) {
    // В фильтре показываем только те виды, которые реально встречаются —
    // пустые кнопки сбивают с толку.
    final kinds = <FollowUpKind>{for (final t in all) t.kind}.toList()
      ..sort((a, b) => a.index.compareTo(b.index));

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilterChip(
          label: const Text('Только просроченные'),
          selected: _onlyOverdue,
          onSelected: (v) => setState(() => _onlyOverdue = v),
        ),
        ChoiceChip(
          label: const Text('Все виды'),
          selected: _kind == null,
          onSelected: (_) => setState(() => _kind = null),
        ),
        for (final k in kinds)
          ChoiceChip(
            label: Text(k.label),
            selected: _kind == k,
            onSelected: (_) => setState(() => _kind = k),
          ),
      ],
    );
  }
}

class _TaskTile extends ConsumerWidget {
  const _TaskTile({required this.task});

  final FollowUpTask task;

  /// Открыть мессенджер с приглашением на контроль.
  ///
  /// Карту пациента читаем ТОЧЕЧНО здесь, а не тащим согласие через весь
  /// recall-лист: список строится из анализов и фибросканов, пациентов в нём
  /// нет, и поле «согласие» приехало бы в каждую задачу пустым — то есть
  /// система показывала бы «согласие не отмечено» даже там, где оно есть.
  Future<void> _message(BuildContext context, WidgetRef ref) async {
    bool? consent;
    String? phone = task.phone;
    try {
      final p = await ref.read(patientsRepositoryProvider).byId(task.patientId);
      consent = p.messagingConsent;
      phone = p.phone ?? phone;
    } catch (e) {
      // Карта недоступна — пишем с тем, что есть в задаче, и с честным
      // предупреждением «согласие не отмечено»: молча подставить «согласен»
      // значило бы выдать догадку за факт.
      debugPrint('followup: карта ${task.patientId} недоступна: $e');
    }
    if (!context.mounted) return;
    await showSendMessageDialog(
      context,
      ref,
      patientId: task.patientId,
      patientName: task.patientName,
      phone: phone,
      consent: consent,
      template: MessageTemplate.followupInvite,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (Color fg, Color bg) = task.isOverdue
        ? (AppColors.red, AppColors.redBg)
        : (AppColors.amber, AppColors.amberBg);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        // Тап ведёт в карту пациента: оттуда видно динамику и историю, по
        // которой оператор понимает, о чём говорить.
        onTap: () => context.go('/patients'),
        child: Row(
          children: [
            InitialsAvatar(_initials(task.patientName), size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.patientName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    task.kind.label,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.sub,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          task.dueLabel,
                          style: TextStyle(
                            fontSize: 11,
                            color: fg,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Pill(label: 'последний раз ${_dmy(task.lastDateIso)}'),
                      if (task.note != null) Pill(label: task.note!),
                    ],
                  ),
                ],
              ),
            ),
            if (canMessage(task.phone))
              IconButton(
                tooltip: 'Написать в WhatsApp',
                icon: const Icon(Icons.chat_outlined, size: 18),
                onPressed: () => _message(context, ref),
              ),
            if ((task.phone ?? '').isNotEmpty)
              IconButton(
                tooltip: 'Скопировать телефон',
                icon: const Icon(Icons.copy_outlined, size: 18),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: task.phone!));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Телефон ${task.phone}')),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '—';
    final l = parts.toList();
    return '${l[0][0]}${l.length > 1 ? l[1][0] : ''}'.toUpperCase();
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}
