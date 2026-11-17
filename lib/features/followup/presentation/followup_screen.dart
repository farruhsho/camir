import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/followup_repository.dart';
import '../../messaging/domain/patient_message.dart';
import '../../messaging/presentation/send_message_dialog.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/presentation/open_patient_card.dart';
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
            // После «Обновить» выбранного вида может не остаться. Раньше его
            // чип пропадал, а фильтр продолжал действовать невидимо — и
            // пустой экран выдавался за «никого звать не нужно». Сброс прямо
            // здесь: эта же сборка ниже уже читает обновлённое значение.
            if (_kind != null && !all.any((t) => t.kind == _kind)) {
              _kind = null;
            }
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
                        _summary(
                          all.length,
                          overdue.length,
                          complete: list.isComplete,
                        ),
                        const SizedBox(height: 12),
                        _filters(all),
                        const SizedBox(height: 16),
                        if (filtered.isEmpty)
                          _empty(
                            total: all.length,
                            overdue: overdue.length,
                            complete: list.isComplete,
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

  /// Сводка над списком.
  ///
  /// При неполном списке числа — нижняя граница, а «просроченных нет» —
  /// только среди прочитанного. Раньше под красной плашкой «список НЕПОЛНЫЙ»
  /// стояло зелёное «Просроченных контролей нет», и глаз читал зелёное.
  Widget _summary(int total, int overdue, {required bool complete}) {
    final String headline;
    final Color color;
    if (overdue > 0) {
      headline = complete
          ? 'Просрочено контролей: $overdue'
          : 'Просрочено контролей: не меньше $overdue';
      color = AppColors.red;
    } else if (complete) {
      headline = 'Просроченных контролей нет';
      color = AppColors.green;
    } else {
      headline = 'Среди прочитанного просроченных нет — список неполный';
      color = AppColors.amber;
    }
    return AppCard(
      child: Row(
        children: [
          const Icon(Icons.event_repeat, size: 22, color: AppColors.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  complete
                      ? 'Всего в плане на ближайший месяц: $total'
                      : 'В плане на ближайший месяц: не меньше $total',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Пустой список под фильтрами.
  ///
  /// ЗАЧЕМ ТРИ ТЕКСТА. Раньше любой пустой результат подписывался «Никого
  /// звать не нужно — все контроли в срок»: и при фильтре «АФП» рядом с
  /// просроченным ПЦР, и под плашкой «список НЕПОЛНЫЙ». По этой фразе
  /// регистратура закрывает обзвон. Теперь она звучит только тогда, когда
  /// фильтры ничего не прячут и все источники прочитаны.
  Widget _empty({
    required int total,
    required int overdue,
    required bool complete,
  }) {
    final List<Widget> children;
    if (total > 0) {
      // Задачи есть — их прячет фильтр. Говорим, сколько скрыто, и даём
      // показать всё одним нажатием, а не искать, какой чип включён.
      children = [
        Text(
          'По выбранному фильтру задач нет. Всего в списке: $total, '
          'из них просрочено: $overdue.'
          '${complete ? '' : ' Список при этом неполный — см. выше.'}',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.sub),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => setState(() {
            _onlyOverdue = false;
            _kind = null;
          }),
          child: Text('Показать все ($total)'),
        ),
      ];
    } else {
      children = [
        Text(
          complete
              ? 'Никого звать не нужно — все контроли в срок.'
              : 'Среди прочитанного задач нет, но список неполный — это не '
                    'значит, что все контроли в срок. Обновите экран.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.sub),
        ),
      ];
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
  }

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
    final canOpenCard =
        ref.watch(authControllerProvider).user?.can('patients.read') ?? false;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        // Тап открывает карту ЭТОГО пациента поверх списка: оттуда видно
        // динамику и историю, по которой оператор понимает, о чём говорить.
        // Раньше тап вёл в общий раздел «Пациенты» с пустым поиском —
        // фамилию набирали заново, а отфильтрованный список обзвона терялся.
        // Без права читать карты тап не делает ничего: правила всё равно
        // отказали бы, и человек получил бы ошибку вместо карты.
        onTap: canOpenCard
            ? () => openPatientCard(context, ref, task.patientId)
            : null,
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
