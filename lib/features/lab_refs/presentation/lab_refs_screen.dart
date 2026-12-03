import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/role_catalog.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../analysis_types/data/analysis_types_repository.dart';
import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/analysis_type_versions_repository.dart';
import '../domain/analysis_type_version.dart';
import '../domain/lab_refs_approval.dart';
import '../domain/lab_workflow_gate.dart';

/// Экран «Утверждение норм» (модуль «Лабораторный процесс», фаза 2).
///
/// Заведующий лабораторией видит виды анализов клиники со статусом норм,
/// открывает черновик показатель за показателем — единица, норма «как на
/// бумаге» (только подсказка), нормы и текст для бланка, которые он
/// утвердит, что изменилось после действующей версии, — и утверждает
/// версию с источником. История версий — только чтение.
///
/// ВОРОТА. Экран закрыт, пока модуль не включён у клиники сессии (и пока
/// клиника не загружена — `labWorkflowOnProvider`), и без ЯВНОГО права
/// `lab.refs.approve` ([hasExplicitPermission]): супер-админ без него экрана
/// не видит — флагом это право не даётся. Граница — правила версий.
class LabRefsScreen extends ConsumerWidget {
  const LabRefsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final closed = labRefsClosedReason(ref);
    if (closed != null) return _ClosedScaffold(text: closed);

    final types = ref.watch(analysisTypesProvider);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Утверждение норм'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => rereadLabRefs(ref),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<AnalysisType>>(
          value: types,
          onRetry: () => rereadLabRefs(ref),
          builder: (items) {
            final live = items.where((t) => !t.archived).toList();
            final archived = items.length - live.length;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
              children: [
                _Narrow(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _Intro(),
                      const SizedBox(height: 12),
                      if (live.isEmpty)
                        const AppCard(
                          child: Text(
                            'Справочник анализов не заполнен — утверждать '
                            'нечего. Черновики бланков заводятся в '
                            '«Справочнике анализов».',
                            style: TextStyle(color: AppColors.sub),
                          ),
                        ),
                      for (final t in live)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _TypeTile(type: t),
                        ),
                      if (archived > 0)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                          child: Text(
                            'В архиве видов: $archived. Их нормы не '
                            'утверждаются; старые результаты читаются как '
                            'прежде.',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.sub,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// «Обновить» на экранах норм: справочник И версии.
///
/// Версии держат keep-alive провайдеры, и однажды неудачное чтение (минута
/// без связи при открытии списка) оставалось в них ошибкой до выхода из
/// системы: плитка писала «Версия N не прочитана», а кнопка «Обновить»
/// перечитывала только справочник — и ничего не меняла.
void rereadLabRefs(WidgetRef ref) {
  ref.invalidate(analysisTypesProvider);
  ref.invalidate(approvedVersionProvider);
  ref.invalidate(currentApprovedVersionProvider);
}

/// Почему экран закрыт для текущего сотрудника, или `null` — открыт.
///
/// Причины названы по отдельности: «модуль не включён», когда документ
/// клиники ещё не пришёл (или пришёл документ прежней клиники после
/// переключения), было бы неправдой — модуль может быть включён.
String? labRefsClosedReason(WidgetRef ref) {
  final user = ref.watch(authControllerProvider).user;
  if (!ref.watch(labWorkflowOnProvider)) {
    final clinicAsync = ref.watch(currentClinicProvider);
    final clinic = clinicAsync.valueOrNull;
    if (clinic == null || clinic.id != ClinicScope.current) {
      if (clinicAsync.hasError && !clinicAsync.isLoading) {
        return 'Документ клиники не прочитан: '
            '${friendlyError(clinicAsync.error)} Пока неизвестно, включён ли '
            '«Лабораторный процесс», утверждение норм закрыто.';
      }
      return 'Клиника ещё загружается — утверждение норм откроется, когда '
          'станет известно, включён ли у неё «Лабораторный процесс».';
    }
    return 'У клиники не включён модуль «Лабораторный процесс» — утверждения '
        'норм в ней нет. Включает его владелец платформы.';
  }
  if (!hasExplicitPermission(user, kLabRefsApprovePermission)) {
    return 'Утверждать нормы может только сотрудник с правом «Утверждение '
        'референсных значений (норм)» — роль «Заведующий лабораторией». '
        'Супер-админу это право не даётся автоматически.';
  }
  return null;
}

class _ClosedScaffold extends StatelessWidget {
  const _ClosedScaffold({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.bg,
    appBar: AppBar(title: const Text('Утверждение норм')),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.sub),
        ),
      ),
    ),
  );
}

class _Narrow extends StatelessWidget {
  const _Narrow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: child,
    ),
  );
}

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) => const Text(
    'Норма и флаг «выше/ниже нормы» берутся только из утверждённой версии. '
    'До неё результат вносится без флага, а бланк печатается черновиком без '
    'номера. Бумажный бланк лаборатории источником нормы не считается.',
    style: TextStyle(fontSize: 12.5, color: AppColors.sub),
  );
}

// ── Список ─────────────────────────────────────────────────────────────────

class _TypeTile extends ConsumerWidget {
  const _TypeTile({required this.type});

  final AnalysisType type;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = type.currentVersion;
    final current = n == null
        ? const AsyncValue<AnalysisTypeVersion?>.data(null)
        : ref.watch(approvedVersionProvider((type.id, n)));
    final version = current.valueOrNull;
    final kind = typeApprovalStatus(type, version);
    final label = typeStatusLabel(kind, type, versionFailed: current.hasError);
    final badge = switch (kind) {
      TypeApprovalKind.approved => BadgeKind.success,
      TypeApprovalKind.draftOnly => BadgeKind.warning,
      TypeApprovalKind.changedAfterApproval => BadgeKind.warning,
      TypeApprovalKind.versionUnknown =>
        current.hasError ? BadgeKind.danger : BadgeKind.neutral,
    };
    final rows = approvalRows(type).length;
    return AppCard(
      padding: const EdgeInsets.all(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LabRefsTypeScreen(typeId: type.id),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            type.name,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            [
              type.resultTypeLabel,
              if (type.isPanel) 'строк: $rows',
              if ((type.code ?? '').isNotEmpty) 'код ${type.code}',
            ].join(' · '),
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          const SizedBox(height: 8),
          StatusBadge(label, kind: badge),
          if (version != null) ...[
            const SizedBox(height: 4),
            Text(
              'Утвердил(а): ${versionApproverLine(version)}',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Вид: черновик, изменения, утверждение, история ─────────────────────────

/// Черновик одного вида: показатель за показателем, что изменилось после
/// действующей версии, утверждение и история версий.
class LabRefsTypeScreen extends ConsumerWidget {
  const LabRefsTypeScreen({super.key, required this.typeId});

  final String typeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final closed = labRefsClosedReason(ref);
    if (closed != null) return _ClosedScaffold(text: closed);

    final types = ref.watch(analysisTypesProvider);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Нормы вида анализа'),
        actions: [
          IconButton(
            tooltip: 'Перечитать черновик',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => rereadLabRefs(ref),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<AnalysisType>>(
          value: types,
          onRetry: () => rereadLabRefs(ref),
          builder: (items) {
            AnalysisType? type;
            for (final t in items) {
              if (t.id == typeId) type = t;
            }
            if (type == null) {
              return const Center(
                child: Text(
                  'Вида нет в справочнике этой клиники.',
                  style: TextStyle(color: AppColors.sub),
                ),
              );
            }
            return _TypeBody(type: type);
          },
        ),
      ),
    );
  }
}

class _TypeBody extends ConsumerWidget {
  const _TypeBody({required this.type});

  final AnalysisType type;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = type.currentVersion;
    final current = n == null
        ? const AsyncValue<AnalysisTypeVersion?>.data(null)
        : ref.watch(approvedVersionProvider((type.id, n)));
    final history = ref.watch(analysisTypeVersionsProvider(type.id));
    final warnings = approvalWarnings(type);
    final blockers = approvalBlockers(type);
    final foreign = ClinicScope.isForeign;
    final next = (n ?? 0) + 1;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
      children: [
        _Narrow(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _HeaderCard(type: type),
              const SizedBox(height: 10),
              _CurrentCard(type: type, current: current),
              const SizedBox(height: 10),
              _RowsCard(
                title: n == null
                    ? 'Черновик — что будет утверждено'
                    : 'Черновик — что будет утверждено версией $next',
                type: type,
                showPaper: true,
              ),
              const SizedBox(height: 10),
              if (blockers.isNotEmpty)
                _NoteCard(
                  title: 'Утвердить нельзя',
                  lines: blockers,
                  color: AppColors.red,
                ),
              if (warnings.isNotEmpty)
                _NoteCard(
                  title: 'Что следует из этого черновика',
                  lines: warnings,
                  color: AppColors.amber,
                ),
              const SizedBox(height: 4),
              if (foreign)
                const Text(
                  'Это не ваша домашняя клиника: здесь только просмотр.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                )
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.verified_outlined),
                    label: Text('Утвердить версию $next…'),
                    onPressed: blockers.isNotEmpty
                        ? null
                        : () => _approve(context, ref, next, warnings),
                  ),
                ),
              const SizedBox(height: 18),
              _HistoryCard(history: history),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _approve(
    BuildContext context,
    WidgetRef ref,
    int next,
    List<String> warnings,
  ) async {
    final user = ref.read(authControllerProvider).user;
    final done = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ApproveVersionDialog(
        typeName: type.name,
        version: next,
        approverName: user?.fullName ?? '',
        warnings: warnings,
        onApprove: (kind, source, note) => ref
            .read(analysisTypeVersionsRepositoryProvider)
            .approve(
              type,
              refSource: source,
              refSourceKind: kind,
              changeNote: note,
            ),
      ),
    );
    if (done == null || !context.mounted) return;
    ref.invalidate(analysisTypesProvider);
    ref.invalidate(activeAnalysisTypesProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Утверждена версия $done норм «${type.name}». Флаг и норма теперь '
          'берутся из неё.',
        ),
      ),
    );
  }
}

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({required this.type});

  final AnalysisType type;

  @override
  Widget build(BuildContext context) {
    final header = type.headerFields
        .map((k) => kLabHeaderFieldLabels[k] ?? k)
        .join(', ');
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            type.name,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          if ((type.paperTitle ?? '').isNotEmpty)
            _kv('Заголовок на бумаге', '«${type.paperTitle}»'),
          _kv('Вид результата', type.resultTypeLabel),
          if ((type.code ?? '').isNotEmpty) _kv('Код бланка', type.code!),
          _kv(
            'Биоматериал',
            (type.material ?? '').isEmpty ? 'не указан' : type.material!,
          ),
          if (type.sections.isNotEmpty)
            _kv('Разделы', type.sections.join(' · ')),
          if (header.isNotEmpty) _kv('Шапка', header),
          if (type.signers.isNotEmpty) _kv('Подписи', type.signers.join(' · ')),
        ],
      ),
    );
  }
}

Widget _kv(String k, String v) => Padding(
  padding: const EdgeInsets.only(top: 4),
  child: Text.rich(
    TextSpan(
      children: [
        TextSpan(
          text: '$k: ',
          style: const TextStyle(color: AppColors.sub),
        ),
        TextSpan(
          text: v,
          style: const TextStyle(color: AppColors.ink),
        ),
      ],
    ),
    style: const TextStyle(fontSize: 13),
  ),
);

class _CurrentCard extends StatelessWidget {
  const _CurrentCard({required this.type, required this.current});

  final AnalysisType type;
  final AsyncValue<AnalysisTypeVersion?> current;

  @override
  Widget build(BuildContext context) {
    final n = type.currentVersion;
    if (n == null) {
      return const _NoteCard(
        title: 'Утверждённой версии нет',
        lines: <String>[
          'Флаг «выше/ниже нормы» не ставится, на экране ввода — «референсные '
              'значения не утверждены», бланк печатается черновиком без '
              'номера.',
        ],
        color: AppColors.amber,
      );
    }
    return current.when(
      loading: () => const AppCard(
        padding: EdgeInsets.all(14),
        child: Text(
          'Действующая версия загружается…',
          style: TextStyle(color: AppColors.sub),
        ),
      ),
      error: (e, _) => _NoteCard(
        title: 'Версия $n не прочитана',
        lines: <String>[
          friendlyError(e),
          'Что изменилось после неё, сейчас не узнать — это не значит, что '
              'изменений нет.',
        ],
        color: AppColors.red,
      ),
      data: (v) {
        if (v == null) {
          return _NoteCard(
            title: 'Версии $n нет',
            lines: const <String>[
              'У вида указана версия, документа которой нет. Нормы по ней не '
                  'применяются. Сообщите администратору.',
            ],
            color: AppColors.red,
          );
        }
        final changes = describeDraftChanges(type, v);
        return AppCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Действует версия ${v.version}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              _kv('Утвердил(а)', versionApproverLine(v)),
              _kv('Источник', versionSourceLine(v)),
              if (v.changeNote.trim().isNotEmpty)
                _kv('Примечание', v.changeNote.trim()),
              const SizedBox(height: 8),
              if (changes.isEmpty)
                const Text(
                  'Черновик совпадает с этой версией. Новая версия будет '
                  'отличаться только источником и примечанием (например, '
                  'новый лот реагентов).',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                )
              else ...[
                Text(
                  'Черновик изменён после версии ${v.version}:',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.amber,
                  ),
                ),
                for (final c in changes)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('• $c', style: const TextStyle(fontSize: 12.5)),
                  ),
                const SizedBox(height: 4),
                Text(
                  'Пока новая версия не утверждена, действует версия '
                  '${v.version}.',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({
    required this.title,
    required this.lines,
    required this.color,
  });

  final String title;
  final List<String> lines;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontWeight: FontWeight.w700, color: color),
          ),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• $l', style: const TextStyle(fontSize: 12.5)),
            ),
        ],
      ),
    ),
  );
}

/// Строки вида по разделам бланка. [showPaper] — показывать «как на бумаге»
/// (только черновик: в снимке версии этого поля нет).
class _RowsCard extends StatelessWidget {
  const _RowsCard({
    required this.title,
    required this.type,
    required this.showPaper,
  });

  final String title;
  final AnalysisType type;
  final bool showPaper;

  @override
  Widget build(BuildContext context) {
    final rows = approvalRows(type);
    final groups = <String?, List<ApprovalRow>>{};
    for (final s in type.sections) {
      groups[s] = <ApprovalRow>[];
    }
    for (final r in rows) {
      final key = type.sections.contains(r.section) ? r.section : null;
      (groups[key] ??= <ApprovalRow>[]).add(r);
    }
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Показателей нет.',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
          for (final e in groups.entries)
            if (e.value.isNotEmpty) ...[
              if (e.key != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 2),
                  child: Text(
                    e.key!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.sub,
                    ),
                  ),
                ),
              for (final r in e.value) _RowView(row: r, showPaper: showPaper),
            ],
        ],
      ),
    );
  }
}

class _RowView extends StatelessWidget {
  const _RowView({required this.row, required this.showPaper});

  final ApprovalRow row;
  final bool showPaper;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final unit = (r.unit ?? '').trim();
    final numeric =
        r.valueType == kValueNumber || r.valueType == kValueCalculated;
    final norms = [for (final x in r.refs) refRuleSummary(x)];
    final paper = (r.paperLabel ?? '').trim();
    final print = (r.printLabel ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.only(top: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              r.name,
              if (r.code.isNotEmpty) '(${r.code})',
              '· ${kValueTypeLabels[r.valueType] ?? r.valueType}',
            ].join(' '),
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          if (numeric)
            Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'Ед.: ',
                    style: TextStyle(color: AppColors.sub),
                  ),
                  TextSpan(
                    text: unit.isEmpty ? 'не указана (не утверждена)' : unit,
                    style: TextStyle(
                      color: unit.isEmpty ? AppColors.amber : AppColors.ink,
                    ),
                  ),
                  if (showPaper && paper.isNotEmpty) ...[
                    const TextSpan(
                      text: '   как на бумаге: ',
                      style: TextStyle(color: AppColors.muted),
                    ),
                    TextSpan(
                      text: paper,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ],
              ),
              style: const TextStyle(fontSize: 12.5),
            )
          else if (showPaper && paper.isNotEmpty)
            Text(
              'как на бумаге: $paper',
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.muted,
                fontStyle: FontStyle.italic,
              ),
            ),
          if (r.options.isNotEmpty)
            _line('Варианты ответа', r.options.join(', ')),
          if (kOptionValueTypes.contains(r.valueType))
            _line(
              'Нормальные ответы',
              r.normalOptions.isEmpty
                  ? 'не заданы — флага не будет'
                  : r.normalOptions.join(', '),
              warn: r.normalOptions.isEmpty,
            ),
          if (r.valueType == kValueCalculated)
            _line(
              'Формула',
              (r.formula ?? '').trim().isEmpty ? 'не задана' : r.formula!,
              warn: (r.formula ?? '').trim().isEmpty,
            ),
          _line(
            'Нормы',
            norms.isEmpty ? 'нет' : norms.join(' · '),
            warn: norms.isEmpty && numeric,
          ),
          _line(
            'Текст нормы для бланка',
            print.isEmpty ? 'не задан' : '«$print»',
          ),
        ],
      ),
    );
  }

  Widget _line(String k, String v, {bool warn = false}) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$k: ',
            style: const TextStyle(color: AppColors.sub),
          ),
          TextSpan(
            text: v,
            style: TextStyle(color: warn ? AppColors.amber : AppColors.ink),
          ),
        ],
      ),
      style: const TextStyle(fontSize: 12.5),
    ),
  );
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({required this.history});

  final AsyncValue<List<AnalysisTypeVersion>> history;

  @override
  Widget build(BuildContext context) => AppCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'История версий',
          style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.ink),
        ),
        const SizedBox(height: 4),
        ...history.when(
          loading: () => const <Widget>[
            Text('Загружается…', style: TextStyle(color: AppColors.sub)),
          ],
          // Сбой — словами: «версий нет» здесь было бы неправдой.
          error: (e, _) => <Widget>[
            Text(
              'История не прочитана: ${friendlyError(e)}',
              style: const TextStyle(color: AppColors.red),
            ),
          ],
          data: (items) => items.isEmpty
              ? const <Widget>[
                  Text(
                    'Утверждённых версий нет.',
                    style: TextStyle(color: AppColors.sub),
                  ),
                ]
              : <Widget>[
                  for (final v in items)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Версия ${v.version}'),
                      subtitle: Text(
                        [
                          versionApproverLine(v),
                          versionSourceLine(v),
                          if (v.changeNote.trim().isNotEmpty)
                            v.changeNote.trim(),
                        ].join('\n'),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => showVersionDetails(context, v),
                    ),
                ],
        ),
      ],
    ),
  );
}

/// Просмотр утверждённой версии — только чтение: снимок шаблона, источник и
/// кто утвердил. «Как на бумаге» в снимке нет и не показывается.
Future<void> showVersionDetails(BuildContext context, AnalysisTypeVersion v) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Версия ${v.version} · ${v.type.name}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _kv('Утвердил(а)', versionApproverLine(v)),
                _kv('Источник', versionSourceLine(v)),
                if (v.changeNote.trim().isNotEmpty)
                  _kv('Примечание', v.changeNote.trim()),
                const SizedBox(height: 10),
                _RowsCard(title: 'Утверждено', type: v.type, showPaper: false),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );

// ── Диалог утверждения ─────────────────────────────────────────────────────

/// Утверждение версии: вид источника (четыре вида, бумажного бланка среди
/// них нет), документ-источник, примечание и прямое предупреждение о том,
/// что имя утверждающего будет стоять в версии и на бланках.
///
/// Запись идёт ИЗ диалога ([onApprove]): при отказе (гонка, правила) диалог
/// остаётся открытым с причиной, и введённый источник не теряется.
/// Возвращает номер утверждённой версии или `null` (отмена).
class ApproveVersionDialog extends StatefulWidget {
  const ApproveVersionDialog({
    super.key,
    required this.typeName,
    required this.version,
    required this.approverName,
    required this.warnings,
    required this.onApprove,
  });

  final String typeName;
  final int version;
  final String approverName;
  final List<String> warnings;
  final Future<int> Function(String kind, String source, String note) onApprove;

  @override
  State<ApproveVersionDialog> createState() => _ApproveVersionDialogState();
}

class _ApproveVersionDialogState extends State<ApproveVersionDialog> {
  final _source = TextEditingController();
  final _note = TextEditingController();
  String? _kind;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _source.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _ready =>
      !_saving &&
      _kind != null &&
      _source.text.trim().length >= kRefSourceMin &&
      widget.approverName.trim().isNotEmpty;

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final n = await widget.onApprove(_kind!, _source.text, _note.text);
      if (mounted) Navigator.pop(context, n);
    } on ApprovalException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.approverName.trim();
    return AlertDialog(
      title: Text('Утвердить версию ${widget.version}'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.typeName,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              const SizedBox(height: 10),
              const Text(
                kApproveResponsibilityText,
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                name.isEmpty
                    ? 'В вашем профиле не указано ФИО — без него утверждать '
                          'нельзя. Попросите администратора вписать ФИО.'
                    : 'Утверждает: $name',
                style: TextStyle(
                  fontSize: 12.5,
                  color: name.isEmpty ? AppColors.red : AppColors.ink,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Вид источника норм',
                style: TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              RadioGroup<String>(
                groupValue: _kind,
                onChanged: (v) {
                  if (_saving || v == null) return;
                  setState(() => _kind = v);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final e in kRefSourceKinds.entries)
                      RadioListTile<String>(
                        dense: true,
                        value: e.key,
                        contentPadding: EdgeInsets.zero,
                        title: Text(e.value),
                      ),
                  ],
                ),
              ),
              const Text(
                'Бумажный бланк лаборатории источником не считается: на '
                'бланках есть ошибки в единицах и нормах.',
                style: TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _source,
                enabled: !_saving,
                maxLength: kRefSourceMax,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Источник норм',
                  helperText: 'Название документа, номер лота или версия',
                  helperMaxLines: 2,
                ),
              ),
              TextField(
                controller: _note,
                enabled: !_saving,
                maxLength: kChangeNoteMax,
                maxLines: 3,
                minLines: 1,
                decoration: const InputDecoration(
                  labelText: 'Что изменилось (необязательно)',
                ),
              ),
              if (widget.warnings.isNotEmpty) ...[
                const SizedBox(height: 6),
                for (final w in widget.warnings)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '• $w',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.amber,
                      ),
                    ),
                  ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: AppColors.red)),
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
          onPressed: _ready ? _submit : null,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Утвердить'),
        ),
      ],
    );
  }
}

/// Прямое предупреждение в диалоге утверждения (контракт фазы 2).
const String kApproveResponsibilityText =
    'Вы утверждаете единицы и нормы этой версии; ваше имя будет стоять в '
    'версии и на бланках.';
