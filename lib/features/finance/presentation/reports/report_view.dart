import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../../core/export/xlsx_export.dart';
import '../../../../core/pdf/pdf_brand.dart';
import '../../../../core/pdf/pdf_fonts.dart';
import '../../../../core/theme/app_colors.dart';
import '../finance_colors.dart';
import '../../../../core/utils/error_messages.dart';
import '../../../../core/utils/error_reporter.dart';
import '../../../../core/utils/period_presets.dart' show periodLabel;
import '../../../audit/data/audit_repository.dart';
import '../../../auth/application/auth_controller.dart';
import '../../data/finance_load.dart' show FinanceUnavailable;
import '../../domain/finance_ledger.dart' show LedgerCompleteness;
import '../../reports/report_context.dart';
import '../../reports/report_definitions.dart';
import '../../reports/report_engine.dart';
import '../../reports/report_export.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'report_table.dart';

/// Контекст отчётов из данных вкладки: тот же расчёт, что у «Обзора».
ReportContext reportContextOf(FinanceView v, {AuditPage? audit}) {
  final load = v.load;
  return ReportContext(
    ledger: v.current,
    input: load.input,
    periodLabel: periodLabel(v.current.range, bare: true),
    today: load.today,
    clinicLabel: load.isMultiClinic
        ? 'Все клиники (${load.clinics.length})'
        : load.clinics.first.clinicName,
    multiClinic: load.isMultiClinic,
    cashOnHandApplies: load.cashOnHandApplies,
    cashOnHandByClinic: load.cashOnHandByClinic,
    loadNotes: load.allNotes,
    audit: audit,
    kkm: v.kkm,
  );
}

/// Формат выгрузки отчёта.
enum ReportExportKind { excel, pdf, print }

const Map<ReportExportKind, String> _kExportLabels = <ReportExportKind, String>{
  ReportExportKind.excel: 'Excel',
  ReportExportKind.pdf: 'PDF',
  ReportExportKind.print: 'Печать',
};

const Map<ReportExportKind, IconData> _kExportIcons =
    <ReportExportKind, IconData>{
      ReportExportKind.excel: Icons.grid_on_outlined,
      ReportExportKind.pdf: Icons.picture_as_pdf_outlined,
      ReportExportKind.print: Icons.print_outlined,
    };

/// Открытый отчёт: отбор, поиск, таблица (широкий экран) или карточки
/// (телефон), итоги, расшифровка строки и выгрузка.
class ReportView extends ConsumerStatefulWidget {
  const ReportView({
    super.key,
    required this.def,
    required this.view,
    required this.onBack,
    this.initialState,
    this.onStateChanged,
  });

  final ReportDefinition def;
  final FinanceView view;
  final VoidCallback onBack;

  /// Вид отчёта, с которого начать (отбор, поиск, сортировка, группировка):
  /// сохранённый вкладкой, чтобы смена периода и переход между вкладками
  /// его не сбрасывали.
  final ReportViewState? initialState;

  /// Вид отчёта изменился — сохранить его снаружи.
  final ValueChanged<ReportViewState>? onStateChanged;

  @override
  ConsumerState<ReportView> createState() => _ReportViewState();
}

class _ReportViewState extends ConsumerState<ReportView> {
  final TextEditingController _search = TextEditingController();
  ReportViewState _state = const ReportViewState();
  bool _busy = false;
  bool _showNotes = false;

  // Отчёт строится заново только при смене данных или отбора, а не на
  // каждый ввод символа в поиске: разрезы «по услугам» на месяце —
  // тысячи долей операций.
  Object? _memoLedger;
  Object? _memoAudit;
  String? _memoKey;
  ReportData? _memoData;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialState;
    if (initial != null) {
      _state = initial;
      _search.text = initial.query;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  ReportData _dataOf(ReportContext ctx, Map<String, String?> values) {
    final key = values.entries.map((e) => '${e.key}=${e.value}').join('&');
    final cached = _memoData;
    if (cached != null &&
        identical(_memoLedger, ctx.ledger) &&
        identical(_memoAudit, ctx.audit) &&
        _memoKey == key) {
      return cached;
    }
    final data = widget.def.build(ctx, values);
    _memoLedger = ctx.ledger;
    _memoAudit = ctx.audit;
    _memoKey = key;
    _memoData = data;
    return data;
  }

  void _set(ReportViewState s) {
    setState(() => _state = s);
    widget.onStateChanged?.call(s);
  }

  void _reset() {
    _search.clear();
    _set(const ReportViewState());
  }

  @override
  Widget build(BuildContext context) {
    final def = widget.def;
    final v = widget.view;
    AsyncValue<AuditPage>? audit;
    if (def.id == kReportAudit.id) {
      // Журнал читается, только когда открыт этот отчёт: остальным он не
      // нужен, а чтение журнала — это до полутора тысяч документов.
      audit = ref.watch(auditForPeriodProvider(v.current.range));
    }
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= kReportTableBreakpoint;
        if (audit != null && audit.valueOrNull == null) {
          final a = audit;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _Header(def: def, onBack: widget.onBack, actions: null),
              const SizedBox(height: 12),
              if (a.hasError && !a.isLoading)
                FinanceSectionError(
                  error: a.error!,
                  title: 'Журнал изменений',
                  onRetry: () =>
                      ref.invalidate(auditForPeriodProvider(v.current.range)),
                )
              else
                const FinanceSkeleton(tiles: 0, chart: false, rows: 6),
            ],
          );
        }
        final ctx = reportContextOf(v, audit: audit?.valueOrNull);
        final filters = def.filtersOf(ctx);
        final values = effectiveFilterValues(filters, _state.filters);
        final data = _dataOf(ctx, values);
        if (data.isUnavailable) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              _Header(def: def, onBack: widget.onBack, actions: null),
              const SizedBox(height: 12),
              FinanceSectionError(
                // FinanceUnavailable — не сбой, а устройство: без «Повторить».
                error: FinanceUnavailable(data.unavailable!),
                title: 'Отчёт недоступен',
              ),
            ],
          );
        }
        final table = buildReportTable(data, _state);
        final canExport =
            ref.watch(authControllerProvider).user?.can('finance.export') ??
            false;
        final actions = canExport
            ? _ExportActions(
                busy: _busy,
                compact: !wide,
                onExport: (k) => _export(k, ctx, filters, values, data, table),
              )
            : null;
        final top = _TopPanel(
          def: def,
          data: data,
          table: table,
          filters: filters,
          values: values,
          state: _state,
          search: _search,
          loadNotes: ctx.loadNotes,
          showNotes: _showNotes,
          onToggleNotes: () => setState(() => _showNotes = !_showNotes),
          onChange: _set,
          onReset: _reset,
          header: _Header(
            def: def,
            onBack: widget.onBack,
            actions: actions,
            compact: !wide,
          ),
          compact: !wide,
        );
        final empty = table.isEmpty
            ? _EmptyReport(
                def: def,
                data: data,
                table: table,
                filtersActive: _filtersActive(filters, values),
                completeness: ctx.completeness,
                onReset: _reset,
              )
            : null;

        if (wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.55),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: top,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: context.fc.surface,
                      borderRadius: BorderRadius.circular(AppColors.rCard),
                      border: Border.all(color: context.fc.line),
                    ),
                    child:
                        empty ??
                        ReportTableView(
                          table: table,
                          onSort: (c) => _set(_state.toggleSort(c)),
                          onRowTap: _openRow,
                        ),
                  ),
                ),
              ),
            ],
          );
        }
        // Один и тот же список и при строках, и при пустом результате:
        // иначе поиск, не нашедший ничего, перестраивал бы дерево, и поле
        // поиска теряло бы фокус посреди набора.
        return Column(
          children: [
            Expanded(
              child: ReportCardsView(
                table: table,
                onRowTap: _openRow,
                empty: empty,
                header: Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 10),
                  child: top,
                ),
              ),
            ),
            if (empty == null && table.hasSummable) _PinnedTotals(table: table),
          ],
        );
      },
    );
  }

  bool _filtersActive(List<ReportFilter> filters, Map<String, String?> v) =>
      filters.any((f) => !f.isChoice && f.visible(v) && v[f.key] != null);

  void _openRow(ReportRow r) {
    final def = widget.def;
    final subtitle =
        '${def.title} · ${periodLabel(widget.view.current.range, bare: true)}';
    if (r.drill != null) {
      showOperations(context, r.drill!(), subtitle: subtitle);
      return;
    }
    final details = r.details;
    if (details == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(def.title),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (k, val) in details())
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 140,
                          child: Text(
                            k,
                            style: TextStyle(color: context.fc.sub),
                          ),
                        ),
                        Expanded(
                          child: SelectableText(
                            val,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: context.fc.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  /// Отбор словами — едет в шапку и на лист «Параметры».
  List<(String, String)> _metaFilters(
    List<ReportFilter> filters,
    Map<String, String?> values,
    ReportTable table,
  ) {
    final out = <(String, String)>[
      for (final f in filters)
        if (f.visible(values) && (f.isChoice || values[f.key] != null))
          (f.label, f.labelOf(values[f.key])),
    ];
    final q = _state.query.trim();
    if (q.isNotEmpty) out.add(('Поиск', '«$q»'));
    final sort = table.columns.where((c) => c.key == _state.sortKey);
    if (sort.isNotEmpty) {
      out.add((
        'Сортировка',
        '${sort.first.label} — '
            '${_state.ascending ? 'по возрастанию' : 'по убыванию'}',
      ));
    }
    if (table.groupColumn != null) {
      out.add(('Группировка', table.groupColumn!.label));
    }
    return out;
  }

  Future<void> _export(
    ReportExportKind kind,
    ReportContext ctx,
    List<ReportFilter> filters,
    Map<String, String?> values,
    ReportData data,
    ReportTable table,
  ) async {
    if (_busy) return;
    final def = widget.def;
    final user = ref.read(authControllerProvider).user;
    final who = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : (user?.email ?? 'Сотрудник');
    final meta = ReportExportMeta(
      title: def.fullTitle,
      clinic: ctx.clinicLabel,
      period: ctx.periodLabel,
      generatedAt: DateTime.now(),
      generatedBy: who,
      filters: _metaFilters(filters, values, table),
      warnings: <String>{...data.warnings, ...ctx.loadNotes}.toList(),
      notes: data.notes,
      summary: data.summary,
    );
    final fileName = reportFileName(
      def.fullTitle,
      ctx.range.fromIso,
      ctx.range.toIso,
    );
    final messenger = ScaffoldMessenger.of(context);
    final brand = ref.read(pdfBrandProvider);
    setState(() => _busy = true);
    try {
      switch (kind) {
        case ReportExportKind.excel:
          await saveXlsxBytes(
            fileName: fileName,
            bytes: encodeReportWorkbook(table, meta),
          );
        case ReportExportKind.pdf:
        case ReportExportKind.print:
          final bytes = await buildReportPdf(
            table: table,
            meta: meta,
            brand: brand,
            font: await loadPdfCyrillicFont(),
          );
          if (kind == ReportExportKind.pdf) {
            await savePdfBytes(fileName: fileName, bytes: bytes);
          } else {
            await Printing.layoutPdf(
              onLayout: (_) async => bytes,
              name: fileName,
            );
          }
      }
      // Кто и что выгрузил — в журнал: финансовая выгрузка уходит из
      // системы, и разбор «откуда у них эти цифры» без следа невозможен.
      unawaited(
        logAudit(
          module: 'finance',
          entity: 'report',
          entityId: def.id,
          action: 'export',
          summary:
              'Выгрузка «${def.fullTitle}» за ${ctx.periodLabel} — '
              '${_kExportLabels[kind]}, строк: ${table.rowCount}',
        ),
      );
      if (kind != ReportExportKind.print) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              meta.incomplete
                  ? 'Файл сформирован с пометкой «данные неполные».'
                  : 'Файл сформирован.',
            ),
          ),
        );
      }
    } catch (e, st) {
      unawaited(
        reportError(
          e,
          module: 'finance',
          operation: 'report_export',
          stack: st,
        ),
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Выгрузка не удалась: ${friendlyError(e)}')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Шапка, отбор, итоги
// ─────────────────────────────────────────────────────────────────────────────

class _Header extends StatelessWidget {
  const _Header({
    required this.def,
    required this.onBack,
    this.actions,
    this.compact = false,
  });

  final ReportDefinition def;
  final VoidCallback onBack;
  final Widget? actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back, size: 18),
          label: const Text('Все отчёты'),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ReportNumberBadge(number: def.number),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    def.title,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: context.fc.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    def.description,
                    maxLines: compact ? 3 : null,
                    overflow: compact ? TextOverflow.ellipsis : null,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: context.fc.sub,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            if (actions != null) ...[const SizedBox(width: 12), actions!],
          ],
        ),
      ],
    );
  }
}

/// Номер отчёта по PLAN.md §5 — кружком.
class ReportNumberBadge extends StatelessWidget {
  const ReportNumberBadge({super.key, required this.number});

  final int number;

  @override
  Widget build(BuildContext context) => Container(
    width: 34,
    height: 34,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: context.fc.accentBg,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      '$number',
      style: TextStyle(fontWeight: FontWeight.w800, color: context.fc.accentFg),
    ),
  );
}

class _ExportActions extends StatelessWidget {
  const _ExportActions({
    required this.busy,
    required this.compact,
    required this.onExport,
  });

  final bool busy;
  final bool compact;
  final void Function(ReportExportKind) onExport;

  @override
  Widget build(BuildContext context) {
    if (busy) {
      return const Padding(
        padding: EdgeInsets.all(8),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (compact) {
      return PopupMenuButton<ReportExportKind>(
        tooltip: 'Выгрузить отчёт',
        icon: const Icon(Icons.ios_share),
        onSelected: onExport,
        itemBuilder: (_) => <PopupMenuEntry<ReportExportKind>>[
          for (final k in ReportExportKind.values)
            PopupMenuItem<ReportExportKind>(
              value: k,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(_kExportIcons[k]),
                title: Text(
                  k == ReportExportKind.print
                      ? 'Печать'
                      : 'Скачать ${_kExportLabels[k]}',
                ),
              ),
            ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final k in ReportExportKind.values)
          OutlinedButton.icon(
            onPressed: () => onExport(k),
            icon: Icon(_kExportIcons[k], size: 18),
            label: Text(_kExportLabels[k]!),
          ),
      ],
    );
  }
}

class _TopPanel extends StatelessWidget {
  const _TopPanel({
    required this.def,
    required this.data,
    required this.table,
    required this.filters,
    required this.values,
    required this.state,
    required this.search,
    required this.loadNotes,
    required this.showNotes,
    required this.onToggleNotes,
    required this.onChange,
    required this.onReset,
    required this.header,
    this.compact = false,
  });

  final ReportDefinition def;
  final ReportData data;
  final ReportTable table;
  final List<ReportFilter> filters;

  /// Телефон: отбор — одной прокручиваемой строкой, а не столбиком чипов.
  final bool compact;
  final Map<String, String?> values;
  final ReportViewState state;
  final TextEditingController search;
  final List<String> loadNotes;
  final bool showNotes;
  final VoidCallback onToggleNotes;
  final void Function(ReportViewState) onChange;
  final VoidCallback onReset;
  final Widget header;

  @override
  Widget build(BuildContext context) {
    final cols = table.columns;
    // Группировать можно и по колонкам «только для группировки» (неделя,
    // месяц, день недели): в таблице их нет, поэтому список — из данных.
    final groupable = data.columns.where((c) => c.groupable).toList();
    final sortable = cols.where((c) => c.sortable).toList();
    final warnings = <String>{...data.warnings, ...loadNotes}.toList();
    final dirty =
        state.query.isNotEmpty ||
        state.sortKey != null ||
        state.groupKey != null ||
        filters.any((f) => !f.isChoice && values[f.key] != null) ||
        filters.any((f) => f.isChoice && values[f.key] != f.defaultValue);
    final sortCol = cols.where((c) => c.key == state.sortKey).firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (warnings.isNotEmpty) ...[
          const SizedBox(height: 10),
          ReportWarnings(
            warnings: warnings,
            severe: data.failedSections.isNotEmpty,
          ),
        ],
        if (data.summary.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final f in data.summary) _FigureChip(figure: f)],
          ),
        ],
        const SizedBox(height: 12),
        _ChipsRow(
          compact: compact,
          children: [
            for (final f in filters)
              if (f.visible(values) && (f.isChoice || f.options.isNotEmpty))
                _MenuChip(
                  label: '${f.label}: ${f.labelOf(values[f.key])}',
                  active: !f.isChoice && values[f.key] != null,
                  options: <(String?, String)>[
                    if (!f.isChoice) (null, f.allLabel),
                    for (final o in f.options) (o.value, o.label),
                  ],
                  selected: values[f.key],
                  onSelected: (val) => onChange(
                    state.copyWith(
                      filters: <String, String?>{...state.filters, f.key: val},
                    ),
                  ),
                ),
            if (groupable.isNotEmpty)
              _MenuChip(
                label: 'Группировка: ${table.groupColumn?.label ?? 'нет'}',
                icon: Icons.account_tree_outlined,
                active: table.groupColumn != null,
                options: <(String?, String)>[
                  (null, 'Без группировки'),
                  for (final c in groupable) (c.key, c.label),
                ],
                selected: table.groupColumn?.key,
                onSelected: (val) =>
                    onChange(state.copyWith(groupKey: () => val)),
              ),
            if (sortable.isNotEmpty)
              _MenuChip(
                label: sortCol == null
                    ? 'Порядок: как в отчёте'
                    : 'Порядок: ${sortCol.label} '
                          '${state.ascending ? '↑' : '↓'}',
                icon: Icons.sort,
                active: sortCol != null,
                options: <(String?, String)>[
                  (null, 'Как в отчёте'),
                  for (final c in sortable) ...<(String?, String)>[
                    ('${c.key}|asc', '${c.label} ↑'),
                    ('${c.key}|desc', '${c.label} ↓'),
                  ],
                ],
                selected: sortCol == null
                    ? null
                    : '${sortCol.key}|${state.ascending ? 'asc' : 'desc'}',
                onSelected: (val) {
                  if (val == null) {
                    onChange(state.copyWith(sortKey: () => null));
                    return;
                  }
                  final parts = val.split('|');
                  onChange(
                    state.copyWith(
                      sortKey: () => parts.first,
                      ascending: parts.last == 'asc',
                    ),
                  );
                },
              ),
            if (dirty)
              TextButton.icon(
                onPressed: onReset,
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('Сбросить'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: search,
          onChanged: (q) => onChange(state.copyWith(query: q)),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 20),
            hintText: 'Поиск по строкам: пациент, статья, сотрудник, сумма',
            suffixIcon: state.query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить поиск',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () {
                      search.clear();
                      onChange(state.copyWith(query: ''));
                    },
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              table.isFiltered
                  ? 'Найдено строк: ${table.rowCount} из ${table.sourceCount}. '
                        'Итог — по найденным.'
                  : 'Строк: ${table.rowCount}',
              style: TextStyle(fontSize: 12.5, color: context.fc.sub),
            ),
            if (table.totals.voidedCount > 0)
              Text(
                'Погашенных: ${table.totals.voidedCount} — видны '
                'перечёркнутыми, в итоги не входят',
                style: const TextStyle(fontSize: 12.5, color: AppColors.red),
              ),
            if (data.notes.isNotEmpty)
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                onPressed: onToggleNotes,
                icon: Icon(
                  showNotes ? Icons.expand_less : Icons.help_outline,
                  size: 17,
                ),
                label: Text(showNotes ? 'Скрыть пояснения' : 'Как считается'),
              ),
          ],
        ),
        if (showNotes && data.notes.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: context.fc.blueBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final n in data.notes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '• $n',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: context.fc.ink,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Чипы отбора: на широком экране — переносом, на телефоне — одной
/// строкой с прокруткой вбок (пять чипов столбиком съели бы пол-экрана).
class _ChipsRow extends StatelessWidget {
  const _ChipsRow({required this.compact, required this.children});

  final bool compact;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (!compact) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Неполнота отчёта словами — до цифр. Больше трёх — сворачивается.
class ReportWarnings extends StatefulWidget {
  const ReportWarnings({
    super.key,
    required this.warnings,
    this.severe = false,
  });

  final List<String> warnings;

  /// Раздел отчёта не загрузился (а не «загружен не весь»).
  final bool severe;

  @override
  State<ReportWarnings> createState() => _ReportWarningsState();
}

class _ReportWarningsState extends State<ReportWarnings> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final w = widget.warnings;
    final shown = _expanded || w.length <= 3 ? w : w.take(3).toList();
    final color = widget.severe ? AppColors.red : AppColors.amber;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: widget.severe ? context.fc.redBg : context.fc.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border(left: BorderSide(color: color, width: 4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.report_outlined, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.severe
                        ? 'Часть данных отчёта не загрузилась — суммы не '
                              'окончательные'
                        : 'Данные отчёта неполные — проверьте пометки',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: context.fc.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final s in shown)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '• $s',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    color: context.fc.ink,
                  ),
                ),
              ),
            if (w.length > 3)
              TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? 'Свернуть' : 'Ещё ${w.length - 3}'),
              ),
          ],
        ),
      ),
    );
  }
}

class _FigureChip extends StatelessWidget {
  const _FigureChip({required this.figure});

  final ReportFigure figure;

  @override
  Widget build(BuildContext context) {
    final v = figure.value;
    final text = v == null
        ? 'не посчитано'
        : switch (figure.type) {
            ReportValueType.money => reportMoney(
              v,
              currency: true,
              signed: figure.signed,
            ),
            ReportValueType.percent => '${reportNumber(v)} %',
            _ => reportNumber(v),
          };
    return Tooltip(
      message: figure.hint ?? '',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: context.fc.surface,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border.all(color: context.fc.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              figure.label,
              style: TextStyle(fontSize: 11.5, color: context.fc.sub),
            ),
            Text(
              text,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                color: v == null ? context.fc.muted : context.fc.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (figure.hint != null)
              Text(
                figure.hint!,
                style: TextStyle(fontSize: 11, color: context.fc.muted),
              ),
          ],
        ),
      ),
    );
  }
}

/// Чип с выпадающим выбором. Значение `null` — «все» / «нет».
class _MenuChip extends StatelessWidget {
  const _MenuChip({
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.active = false,
    this.icon,
  });

  final String label;
  final List<(String?, String)> options;
  final String? selected;
  final void Function(String?) onSelected;
  final bool active;
  final IconData? icon;

  static const String _all = '\u0000';

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: label,
      initialValue: selected ?? _all,
      onSelected: (v) => onSelected(v == _all ? null : v),
      itemBuilder: (_) => <PopupMenuEntry<String>>[
        for (final (value, text) in options)
          CheckedPopupMenuItem<String>(
            value: value ?? _all,
            checked: value == selected,
            child: Text(text),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? context.fc.accentBg : context.fc.surface,
          borderRadius: BorderRadius.circular(AppColors.rPill),
          border: Border.all(
            color: active ? context.fc.accent : context.fc.line,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: context.fc.sub),
              const SizedBox(width: 6),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? context.fc.accentFg : context.fc.ink,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, size: 18, color: context.fc.sub),
          ],
        ),
      ),
    );
  }
}

/// Пустой отчёт — с честной причиной: не загрузилось, отсечено отбором или
/// действительно пусто.
class _EmptyReport extends StatelessWidget {
  const _EmptyReport({
    required this.def,
    required this.data,
    required this.table,
    required this.filtersActive,
    required this.completeness,
    required this.onReset,
  });

  final ReportDefinition def;
  final ReportData data;
  final ReportTable table;
  final bool filtersActive;
  final LedgerCompleteness completeness;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    Widget msg(String text, {bool reset = false}) => Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off, size: 36, color: context.fc.muted),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.fc.sub),
          ),
          if (reset) ...[
            const SizedBox(height: 10),
            OutlinedButton(onPressed: onReset, child: const Text('Сбросить')),
          ],
        ],
      ),
    );
    if (data.rows.isNotEmpty) {
      return Center(
        child: msg(
          'По запросу «${table.view.query.trim()}» ничего не найдено среди '
          '${table.sourceCount} строк отчёта.',
          reset: true,
        ),
      );
    }
    if (data.failedSections.isEmpty && filtersActive) {
      return Center(
        child: msg(
          'С выбранным отбором строк нет. Снимите фильтр, чтобы увидеть все.',
          reset: true,
        ),
      );
    }
    if (def.sections.isEmpty) {
      return Center(child: msg(data.emptyText));
    }
    return Center(
      child: FinanceEmpty(
        completeness: completeness,
        sections: def.sections,
        text: data.emptyText,
      ),
    );
  }
}

/// Телефон: итог отчёта закреплён внизу — прокрутка длинного списка его не
/// прячет.
class _PinnedTotals extends StatelessWidget {
  const _PinnedTotals({required this.table});

  final ReportTable table;

  @override
  Widget build(BuildContext context) {
    final sums = table.columns.where((c) => c.summable).toList();
    return Material(
      elevation: 6,
      color: context.fc.accentBg,
      child: SafeArea(
        top: false,
        child: InkWell(
          onTap: () => showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            builder: (ctx) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: ReportTotalsCard(
                  label: 'Итого (строк: ${table.totals.count})',
                  totals: table.totals,
                  columns: table.columns,
                  grand: true,
                ),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Text(
                          'Итого (${table.totals.count})',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: context.fc.accentFg,
                          ),
                        ),
                        for (final c in sums.take(3)) ...[
                          const SizedBox(width: 14),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                c.label,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: context.fc.sub,
                                ),
                              ),
                              Text(
                                formatReportTotal(table.totals, c),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                  color: table.totals.isPartial(c.key)
                                      ? AppColors.amber
                                      : context.fc.ink,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                Icon(Icons.expand_less, color: context.fc.sub),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
