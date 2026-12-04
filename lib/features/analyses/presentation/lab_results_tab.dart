/// Вкладка «Результаты» экрана «Лаборатория» (фаза 3 «Ибн Сина», контракт
/// P6): черновики и результаты «Готово» клиники с номерами исследований,
/// самые давние сверху.
///
/// Это рабочий список лаборанта: недописанный черновик и результат, ещё не
/// проверенный заведующим, — работа, которая не должна теряться под
/// сегодняшней. Утверждённые здесь не живут: их бланки — во «Выданных
/// бланках» и в «Анализах».
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/analyses_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/lab_revision.dart';
import '../domain/result_status.dart';
import 'lab_result_entry.dart';
import 'lab_results_providers.dart';

/// Группы вкладки — по статусу, в порядке работы.
const List<(String, String)> kLabResultsGroups = <(String, String)>[
  (kResultDraft, 'Черновики — дописать и отметить «Готово»'),
  (kResultDone, 'Готово — ждут проверки и утверждения'),
];

/// Вкладка «Результаты».
class LabResultsTab extends ConsumerWidget {
  const LabResultsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(labResultsWorklistProvider);
    final shortCode = ref.watch(studyNoShortCodeProvider);
    final user = ref.watch(authControllerProvider).user;
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(labResultsWorklistProvider),
      child: list.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Список не загрузился: ${friendlyError(e)} Это не значит, что '
              'черновиков нет.',
              style: const TextStyle(color: AppColors.red),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => ref.invalidate(labResultsWorklistProvider),
                child: const Text('Повторить'),
              ),
            ),
          ],
        ),
        data: (items) {
          final notices = <Widget>[
            if (items.unreadable > 0)
              _note(
                'Не удалось прочитать записей: ${items.unreadable} — их нет '
                'в списке. Сообщите администратору.',
                AppColors.red,
              ),
            if (items.truncated)
              _note(
                'Показаны ${AnalysesRepository.kLabWorklistCeiling} самых '
                'давних — в работе есть ещё результаты.',
                AppColors.amber,
              ),
          ];
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [
              ...notices,
              if (items.isEmpty)
                _note(
                  notices.isEmpty
                      ? 'Черновиков и результатов, ждущих проверки, нет.'
                      : 'Среди прочитанного черновиков нет — но прочитано '
                            'не всё (см. выше).',
                  AppColors.sub,
                  key: const ValueKey('lab_results_empty'),
                ),
              for (final (status, title) in kLabResultsGroups) ...[
                if (items.any((r) => r.status == status)) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                    child: Text(
                      '$title (${items.where((r) => r.status == status).length})',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                  for (final r
                      in items.where((r) => r.status == status).toList()
                        ..sort(compareForApproval))
                    _ResultTile(
                      key: ValueKey('lab_result_${r.id}'),
                      record: r,
                      shortCode: shortCode,
                      editable: canEdit(r, user, labWorkflow: true),
                    ),
                ],
              ],
            ],
          );
        },
      ),
    );
  }

  static Widget _note(String text, Color color, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        color: color,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _ResultTile extends ConsumerWidget {
  const _ResultTile({
    super.key,
    required this.record,
    required this.shortCode,
    required this.editable,
  });

  final AnalysisRecord record;
  final String? shortCode;
  final bool editable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = record;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text('${r.fullName} · ${r.analysisType}'),
        subtitle: Text(
          [
            // Редакция (фаза 4) — первой: лаборант видит, что дописывает
            // исправление уже выданного результата, и почему.
            ?revisionLine(r),
            studyNoLabel(shortCode, year: r.studyYear, seq: r.studyNo),
            'дата ${_dmy(r.date)}',
            if (r.performedByName != null) 'выполнил(а) ${r.performedByName}',
            if (!r.hasResult) 'значений нет',
          ].join(' · '),
        ),
        trailing: StatusBadge(
          resultStatusLabel(r),
          kind: r.status == kResultDone ? BadgeKind.info : BadgeKind.warning,
        ),
        // Нет права ввода — строка только для просмотра: кнопка, которую
        // правила отклонят, была бы кнопкой без действия.
        onTap: editable
            ? () async {
                final saved = await openLabResultEdit(context, ref, record: r);
                if (saved) ref.invalidate(labResultsWorklistProvider);
              }
            : null,
      ),
    );
  }
}

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
