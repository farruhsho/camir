import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModMessaging;
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../analyses/data/analyses_repository.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../auth/application/auth_controller.dart';
import '../../fibroscan/data/fibroscan_repository.dart';
import '../../fibroscan/domain/fibroscan_record.dart';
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
                        // Записи без карты — отдельно от сбоев и спокойнее:
                        // это прочитанные разовые записи, а не «не
                        // прочитано». Раньше они шли в красную плашку, и та
                        // горела всегда — настоящий сбой в ней терялся.
                        if (list.unlinkedCount > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _UnlinkedNotice(list: list),
                          ),
                        _summary(
                          all.length,
                          overdue.length,
                          complete: list.isComplete,
                          unlinked: list.unlinkedCount,
                        ),
                        const SizedBox(height: 12),
                        _filters(all),
                        const SizedBox(height: 16),
                        if (filtered.isEmpty)
                          _empty(
                            total: all.length,
                            overdue: overdue.length,
                            complete: list.isComplete,
                            unlinked: list.unlinkedCount,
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
  ///
  /// Записи без карты ([unlinked]) в контроле не учтены, поэтому «нет» при
  /// них — только «по картам»: иначе разовая запись снова пряталась бы.
  Widget _summary(
    int total,
    int overdue, {
    required bool complete,
    required int unlinked,
  }) {
    final String headline;
    final Color color;
    if (overdue > 0) {
      headline = complete
          ? 'Просрочено контролей: $overdue'
          : 'Просрочено контролей: не меньше $overdue';
      color = AppColors.red;
    } else if (complete) {
      headline = unlinked > 0
          ? 'По картам просроченных контролей нет'
          : 'Просроченных контролей нет';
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
  /// фильтры ничего не прячут и все источники прочитаны. А при записях без
  /// карты — «по картам все в срок» с их числом: они прочитаны, но в
  /// контроле не учтены, и молча исчезнуть не должны.
  Widget _empty({
    required int total,
    required int overdue,
    required bool complete,
    required int unlinked,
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
          !complete
              ? 'Среди прочитанного задач нет, но список неполный — это не '
                    'значит, что все контроли в срок. Обновите экран.'
              : unlinked > 0
              ? 'По картам все контроли в срок; записей без карты не учтено: '
                    '$unlinked (см. выше).'
              : 'Никого звать не нужно — все контроли в срок.',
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
    // Кнопка WhatsApp — модуль «Сообщения пациентам». Без него остаётся
    // копирование телефона: обзвон идёт и без мессенджера.
    final messagingOn = ref.watch(moduleOnProvider(kModMessaging));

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
            if (messagingOn && canMessage(task.phone))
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

/// Плашка «записи без карты не учтены в контроле».
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ КРАСНОЙ. Раньше число таких записей стояло в красной
/// «Список НЕПОЛНЫЙ: не прочитано — …» с советом «Обновите экран». Записи
/// при этом прочитаны, обновление ничего не меняло, а разовая запись без
/// карты есть в любой работающей клинике — плашка горела всегда, к ней
/// привыкали, и настоящий сбой (курсы SVR12, справочник стадий) терялся в
/// ней лишним пунктом. Теперь здесь — число, что оно значит, и куда идти
/// привязывать; красная плашка снова означает только сбой чтения.
class _UnlinkedNotice extends StatelessWidget {
  const _UnlinkedNotice({required this.list});

  final FollowUpList list;

  @override
  Widget build(BuildContext context) {
    final n = list.unlinkedCount;
    final a = list.unlinkedAnalyses.length;
    final f = list.unlinkedFibroscans.length;
    final parts = [
      if (a > 0) 'анализов — $a',
      if (f > 0) 'фиброскана — $f',
    ].join(', ');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Записей без карты за $kFollowUpLookbackMonths мес.: '
            '${list.unlinkedIsLowerBound ? 'не меньше ' : ''}$n ($parts). '
            'В контроле наблюдения они не учтены: контроль ведётся по карте. '
            'Разовым пациентам привязка не нужна; если это пациент клиники — '
            'привяжите запись к его карте.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.link, size: 18),
              label: const Text('Показать и привязать'),
              onPressed: () => _openUnlinked(context, list),
            ),
          ),
        ],
      ),
    );
  }
}

/// Открывает список записей без карты и, если что-то привязали, перечитывает
/// recall-лист и журналы.
///
/// Контейнер берётся ДО ожидания диалога: за время диалога плашка может
/// исчезнуть из дерева, и обращаться к её `ref` после этого нельзя — а
/// пропустить обновление значило бы оставить привязанную запись в списке
/// «без карты».
Future<void> _openUnlinked(BuildContext context, FollowUpList list) async {
  final container = ProviderScope.containerOf(context, listen: false);
  var linked = 0;
  await showDialog<void>(
    context: context,
    builder: (_) => _UnlinkedDialog(list: list, onLinked: () => linked++),
  );
  if (linked > 0) {
    container.invalidate(followUpTasksProvider);
    container.invalidate(analysesListProvider);
    container.invalidate(fibroscanListProvider);
  }
}

/// Записи без карты окна наблюдения — с «Привязать» у каждой.
///
/// ЗАЧЕМ ЗДЕСЬ. Журналы «Анализов» и «Фиброскана» показывают последние 200
/// записей, и ручная запись старше них была недостижима: ни найти, ни
/// привязать. Здесь эти записи уже прочитаны (их и считает плашка), поэтому
/// привязать можно прямо из списка. Перед привязкой — что к чему: ошибка
/// переносит медицинскую запись в чужую карту.
class _UnlinkedDialog extends ConsumerStatefulWidget {
  const _UnlinkedDialog({required this.list, required this.onLinked});

  final FollowUpList list;
  final VoidCallback onLinked;

  @override
  ConsumerState<_UnlinkedDialog> createState() => _UnlinkedDialogState();
}

class _UnlinkedDialogState extends ConsumerState<_UnlinkedDialog> {
  late final List<AnalysisRecord> _analyses = [...widget.list.unlinkedAnalyses]
    ..sort((a, b) => b.date.compareTo(a.date));
  late final List<FibroscanRecord> _scans = [...widget.list.unlinkedFibroscans]
    ..sort((a, b) => b.date.compareTo(a.date));

  /// Запись, которая сейчас привязывается (кнопки остальных заблокированы,
  /// чтобы не открыть два выбора карты поверх друг друга).
  String? _busyId;
  String? _error;
  String? _done;

  Future<void> _link({
    required String id,
    required bool isAnalysis,
    required String what,
    required String fullName,
    required int birthYear,
  }) async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    final yearDiffers =
        p.birthYear > 0 && birthYear > 0 && p.birthYear != birthYear;
    final ok = await confirmDialog(
      context,
      title: isAnalysis
          ? 'Привязать анализ к карте?'
          : 'Привязать исследование к карте?',
      message:
          '$what: $fullName, $birthYear г.р.\n'
          'Карта № ${p.mrn}: ${p.fullName}'
          '${p.birthYear > 0 ? ', ${p.birthYear} г.р.' : ''}.'
          '${yearDiffers ? '\n\nГод рождения в записи и в карте РАЗНЫЙ — '
                    'проверьте, тот ли это пациент.' : ''}',
      confirmLabel: 'Привязать',
      danger: yearDiffers,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busyId = id;
      _error = null;
      _done = null;
    });
    try {
      final label = '№ ${p.mrn} (${p.fullName})';
      if (isAnalysis) {
        await ref
            .read(analysesRepositoryProvider)
            .linkToPatient(id, patientId: p.id, patientLabel: label);
      } else {
        await ref
            .read(fibroscanRepositoryProvider)
            .linkToPatient(id, patientId: p.id, patientLabel: label);
      }
      widget.onLinked();
      if (!mounted) return;
      setState(() {
        if (isAnalysis) {
          _analyses.removeWhere((r) => r.id == id);
        } else {
          _scans.removeWhere((r) => r.id == id);
        }
        _busyId = null;
        _done = '$fullName — привязано к карте № ${p.mrn}.';
      });
    } on StateError catch (e) {
      // «Уже привязана» / «погашена» — запись изменили, пока список был
      // открыт. Говорим словами; список обновится по «Обновить» на экране.
      if (mounted) {
        setState(() {
          _busyId = null;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busyId = null;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    // Выбор карты читает картотеку: без права читать карты окно поиска
    // получило бы отказ правил вместо списка.
    final canSearch = user?.can('patients.read') ?? false;
    final canAnalyses = canSearch && (user?.can('analyses.write') ?? false);
    final canScans = canSearch && (user?.can('fibroscan.write') ?? false);

    return AlertDialog(
      title: const Text('Записи без карты'),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Непогашенные записи за $kFollowUpLookbackMonths мес., не '
              'привязанные к карте. Контроль наблюдения их не видит. '
              'Привязывайте только к карте того же человека — сверьте ФИО и '
              'год рождения.',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            if (widget.list.unlinkedIsLowerBound)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Прочитаны не все записи периода — здесь могут быть не все '
                  'записи без карты (см. плашку «Список НЕПОЛНЫЙ»).',
                  style: TextStyle(fontSize: 12.5, color: AppColors.red),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.red,
                  ),
                ),
              ),
            if (_done != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _done!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.green,
                  ),
                ),
              ),
            if (_analyses.isEmpty && _scans.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 16),
                child: Text('Все записи из этого списка привязаны.'),
              ),
            if (_analyses.isNotEmpty) ...[
              _section('Анализы — ${_analyses.length}'),
              if (!canAnalyses)
                _hint(
                  'Привязать анализ может сотрудник с правом ввода анализов: '
                  '«Анализы» → фильтр «Только без карты».',
                ),
              for (final r in _analyses)
                _row(
                  id: r.id,
                  title: r.fullName,
                  subtitle:
                      '${r.birthYear} г.р.  ·  «${r.analysisType}»  ·  '
                      '${_TaskTile._dmy(r.date)}',
                  canLink: canAnalyses,
                  onLink: () => _link(
                    id: r.id,
                    isAnalysis: true,
                    what:
                        'Анализ «${r.analysisType}» от '
                        '${_TaskTile._dmy(r.date)}',
                    fullName: r.fullName,
                    birthYear: r.birthYear,
                  ),
                ),
            ],
            if (_scans.isNotEmpty) ...[
              _section('Фиброскан — ${_scans.length}'),
              if (!canScans)
                _hint(
                  'Привязать исследование может сотрудник с правом ввода '
                  'фиброскана: «Фиброскан» → фильтр «Только без карты».',
                ),
              for (final r in _scans)
                _row(
                  id: r.id,
                  title: r.fullName,
                  subtitle:
                      '${r.birthYear} г.р.  ·  ${r.diagnosis}  ·  '
                      '${_TaskTile._dmy(r.date)}',
                  canLink: canScans,
                  onLink: () => _link(
                    id: r.id,
                    isAnalysis: false,
                    what: 'Исследование от ${_TaskTile._dmy(r.date)}',
                    fullName: r.fullName,
                    birthYear: r.birthYear,
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _section(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.ink),
    ),
  );

  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: const TextStyle(fontSize: 12, color: AppColors.sub),
    ),
  );

  Widget _row({
    required String id,
    required String title,
    required String subtitle,
    required bool canLink,
    required VoidCallback onLink,
  }) {
    final busy = _busyId == id;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle),
      trailing: !canLink
          ? null
          : busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(
              onPressed: _busyId != null ? null : onLink,
              child: const Text('Привязать'),
            ),
    );
  }
}
