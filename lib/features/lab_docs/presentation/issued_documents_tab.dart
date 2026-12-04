import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../data/lab_documents_repository.dart';
import '../domain/lab_blank_snapshot.dart' show labDateTimeLabel;
import '../domain/lab_issue_record.dart';
import 'lab_blank_print.dart';

/// Записи реестра с номером [number] — во всём реестре клиники.
final labIssuesByNumberProvider = FutureProvider.autoDispose
    .family<List<LabIssueRecord>, String>(
      (ref, number) =>
          ref.watch(labDocumentsRepositoryProvider).byNumber(number),
    );

/// Вкладка «Выданные бланки» экрана «Лаборатория» — реестр выданных
/// документов клиники (PLAN §2.6).
///
/// До фазы 3 `document_issues` не читал никто: номер на бланке не с чем
/// было сверить. Здесь — выдачи за период (новые сверху), поиск по номеру
/// бланка (во ВСЁМ реестре) и по ФИО / номеру исследования (среди
/// прочитанных за период — это сказано), и «Печать дубликата»: тот же
/// номер, из сохранённого снимка.
class IssuedDocumentsTab extends ConsumerStatefulWidget {
  const IssuedDocumentsTab({super.key});

  @override
  ConsumerState<IssuedDocumentsTab> createState() => _IssuedDocumentsTabState();
}

class _IssuedDocumentsTabState extends ConsumerState<IssuedDocumentsTab> {
  /// Неделя: «выдавали ли вчера бланк Иванову» — самый частый вопрос.
  DateRange _range = DateRange.lastDays(7);
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim();
    final byNumber = looksLikeDocumentNumber(q);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _filters(),
        Expanded(child: byNumber ? _numberResults(q) : _periodResults(q)),
      ],
    );
  }

  Widget _filters() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in const <({String label, int days})>[
              (label: 'Сегодня', days: 1),
              (label: '7 дней', days: 7),
              (label: '30 дней', days: 30),
            ])
              ChoiceChip(
                label: Text(p.label),
                selected: _range == DateRange.lastDays(p.days),
                onSelected: (_) =>
                    setState(() => _range = DateRange.lastDays(p.days)),
              ),
            ActionChip(
              avatar: const Icon(Icons.date_range, size: 16),
              label: Text(_isPreset() ? 'Период…' : _range.label),
              onPressed: _pickRange,
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          decoration: const InputDecoration(
            labelText: 'Номер бланка (2026-000042), ФИО или № исследования',
            prefixIcon: Icon(Icons.search, size: 18),
            isDense: true,
          ),
          onChanged: (v) => setState(() => _query = v),
        ),
      ],
    ),
  );

  bool _isPreset() =>
      _range == DateRange.lastDays(1) ||
      _range == DateRange.lastDays(7) ||
      _range == DateRange.lastDays(30);

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
      helpText: 'Период реестра',
      saveText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() => _range = DateRange(picked.start, picked.end));
  }

  Widget _numberResults(String number) {
    final value = ref.watch(labIssuesByNumberProvider(number));
    return AsyncValueWidget<List<LabIssueRecord>>(
      value: value,
      onRetry: () => ref.invalidate(labIssuesByNumberProvider(number)),
      builder: (items) => items.isEmpty
          // Искали во всём реестре клиники — «не выдавали» здесь правда.
          ? _empty(
              'Бланка № $number в реестре клиники нет — такой номер не '
              'выдавался.',
            )
          : _list(items, note: 'Поиск по номеру — во всём реестре клиники.'),
    );
  }

  Widget _periodResults(String query) {
    final value = ref.watch(labIssuesForPeriodProvider(_range));
    return AsyncValueWidget<LabIssuesPage>(
      value: value,
      onRetry: () => ref.invalidate(labIssuesForPeriodProvider(_range)),
      builder: (page) {
        final originals = labIssueOriginals(page.items);
        final items = [
          for (final r in page.items)
            if (labIssueMatches(
              r,
              query,
              original: originals[r.refIssueId ?? ''],
            ))
              r,
        ];
        final notes = <String>[
          if (page.truncated)
            'Выдач ${_range.label} больше, чем прочитано (${page.items.length} '
                'самых свежих). Если нужного бланка здесь нет, это НЕ значит, '
                'что его не выдавали: сузьте период или ищите по номеру.',
          if (page.unreadable > 0)
            'Не прочитано записей: ${page.unreadable} (повреждены) — в '
                'список не вошли.',
        ];
        if (items.isEmpty) {
          final text = query.isEmpty
              ? 'Выдач ${_range.label} нет.'
              : 'Среди выдач ${_range.label} совпадений нет. Поиск по ФИО и '
                    'номеру исследования идёт только по выбранному периоду; '
                    'по номеру бланка — во всём реестре.';
          return _empty([...notes, text].join('\n\n'), warn: notes.isNotEmpty);
        }
        return _list(items, warnings: notes);
      },
    );
  }

  Widget _empty(String text, {bool warn = false}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: warn ? AppColors.amber : AppColors.sub),
      ),
    ),
  );

  Widget _list(
    List<LabIssueRecord> items, {
    List<String> warnings = const <String>[],
    String? note,
  }) {
    final originals = labIssueOriginals(items);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Плашка об усечении — ПЕРВОЙ, до списка: узнать о неполноте надо до
        // того, как начнёшь искать.
        for (final w in warnings)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.amberBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Text(
              w,
              style: const TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              note,
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ),
        for (final r in items) ...[
          _IssueTile(record: r, original: originals[r.refIssueId ?? '']),
          const SizedBox(height: 10),
        ],
      ],
    );
  }
}

class _IssueTile extends ConsumerWidget {
  const _IssueTile({required this.record, this.original});

  final LabIssueRecord record;

  /// Исходная выдача дубликата, если она среди прочитанных: ФИО и
  /// исследование у дубликата — её (своего снимка у него нет).
  final LabIssueRecord? original;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = record;
    // Действителен ли бланк — по его результату с сервера (ревью фазы 3):
    // погашенный после выдачи результат и снимок, не сходящийся с
    // утверждённым, делают бланк недействительным, и это сказано на
    // плитке, а не только отказом «Печать дубликата».
    final aid = r.analysisId;
    final checked = !r.isLegacy && aid != null
        ? ref.watch(labIssueAnalysisProvider(aid))
        : null;
    final validity = checked?.whenOrNull(data: (a) => labIssueValidity(r, a));
    final invalid =
        validity != null &&
        validity.kind != LabIssueValidityKind.valid &&
        validity.kind != LabIssueValidityKind.missing;
    final source = invalid ? null : r.duplicateSourceId;
    final (badge, kind) = invalid
        ? ('Недействителен', BadgeKind.danger)
        : r.isIssue
        ? ('Выдан', BadgeKind.success)
        : r.isReprint
        ? ('Дубликат', BadgeKind.info)
        : ('Прежний путь', BadgeKind.neutral);
    final checkLine = checked == null
        ? null
        : checked.isLoading
        ? 'Действительность проверяется…'
        : checked.hasError
        ? 'Действительность не проверена (результат не прочитан) — '
              'проверьте связь и обновите список.'
        : validity?.text;
    final when = labDateTimeLabel(r.issuedAt) ?? 'время ещё не подтверждено';
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Бланк № ${r.number.isEmpty ? 'без номера' : r.number}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusBadge(badge, kind: kind),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  r.patientName ??
                      original?.patientName ??
                      (r.isReprint
                          ? 'ФИО — в исходной выдаче (за период её нет)'
                          : 'ФИО в записи не указано'),
                  style: const TextStyle(fontSize: 13),
                ),
                Text(
                  <String>[
                    r.analysisTitle ??
                        original?.analysisTitle ??
                        (r.isReprint
                            ? 'дубликат выдачи ${r.refIssueId ?? ''}'
                            : 'исследование не указано'),
                    if ((r.studyNumber ?? original?.studyNumber) != null)
                      'исследование № ${r.studyNumber ?? original?.studyNumber}',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                Text(
                  '$when · выдал: ${r.issuedByName ?? 'не указано'}',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                if (checkLine != null)
                  Padding(
                    key: ValueKey('issue_validity_${r.id}'),
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      checkLine,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: invalid ? FontWeight.w700 : null,
                        color:
                            invalid ||
                                validity?.kind == LabIssueValidityKind.missing
                            ? AppColors.red
                            : AppColors.sub,
                      ),
                    ),
                  ),
                if (r.duplicateSourceId == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text(
                      'Выдан прежним путём — снимка нет, дубликат не '
                      'печатается.',
                      style: TextStyle(fontSize: 12, color: AppColors.muted),
                    ),
                  ),
              ],
            ),
          ),
          if (source != null)
            TextButton.icon(
              icon: const Icon(Icons.print_outlined, size: 18),
              label: const Text('Печать дубликата'),
              onPressed: () async {
                await printLabBlankDuplicate(context, ref, source);
                // Дубликат — новая запись реестра: список её покажет.
                ref.invalidate(labIssuesForPeriodProvider);
                ref.invalidate(labIssuesByNumberProvider);
              },
            ),
        ],
      ),
    );
  }
}
