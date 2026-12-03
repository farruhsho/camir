import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../finance_colors.dart';
import '../../reports/report_engine.dart';

/// Ширина области отчёта, с которой строки показываются таблицей, а не
/// карточками.
const double kReportTableBreakpoint = 760;

/// Пикселей на единицу [ReportColumn.effectiveWidth] в таблице.
const double _kUnitPx = 8.6;

/// Стиль ячейки — цвет текста из темы: светлый `AppColors.ink` на тёмной
/// таблице был бы не виден.
TextStyle _cellStyleOf(BuildContext context) => TextStyle(
  fontSize: 13,
  color: context.fc.ink,
  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
);

TextAlign _textAlign(ReportColumn c) => switch (c.effectiveAlign) {
  ReportAlign.end => TextAlign.end,
  ReportAlign.center => TextAlign.center,
  ReportAlign.start => TextAlign.start,
};

/// Широкий экран: таблица с закреплённой шапкой и итоговой строкой внизу,
/// с прокруткой вбок, если колонки не помещаются.
///
/// Шапка и итог закреплены намеренно: в отчёте на сотню строк бухгалтер
/// иначе листает вверх, чтобы вспомнить, какая колонка — «возвраты», и
/// вниз — чтобы увидеть итог.
class ReportTableView extends StatefulWidget {
  const ReportTableView({
    super.key,
    required this.table,
    required this.onSort,
    required this.onRowTap,
  });

  final ReportTable table;
  final void Function(ReportColumn column) onSort;
  final void Function(ReportRow row) onRowTap;

  @override
  State<ReportTableView> createState() => _ReportTableViewState();
}

class _ReportTableViewState extends State<ReportTableView> {
  final ScrollController _h = ScrollController();
  final ScrollController _v = ScrollController();

  @override
  void dispose() {
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.table;
    final cols = t.columns;
    return LayoutBuilder(
      builder: (context, box) {
        final base = <double>[
          for (final c in cols) math.max(72, c.effectiveWidth * _kUnitPx),
        ];
        final need = base.fold<double>(0, (s, w) => s + w) + 24;
        // Колонки растягиваются на всю ширину, если места больше, чем
        // нужно; если меньше — таблица уезжает вбок, а не сжимает суммы
        // до многоточий.
        final scale = need < box.maxWidth ? box.maxWidth / need : 1.0;
        final widths = <double>[for (final w in base) w * scale];
        final width = math.max(need, box.maxWidth);
        return Scrollbar(
          controller: _h,
          thumbVisibility: need > box.maxWidth,
          notificationPredicate: (n) => n.depth == 0,
          child: SingleChildScrollView(
            controller: _h,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              height: box.maxHeight,
              child: Column(
                children: [
                  _HeaderRow(
                    columns: cols,
                    widths: widths,
                    view: t.view,
                    onSort: widget.onSort,
                  ),
                  Expanded(
                    child: Scrollbar(
                      controller: _v,
                      child: ListView.builder(
                        controller: _v,
                        itemCount: t.lines.length,
                        itemBuilder: (context, i) => _LineRow(
                          line: t.lines[i],
                          columns: cols,
                          widths: widths,
                          onTap: widget.onRowTap,
                          zebra: i.isOdd,
                        ),
                      ),
                    ),
                  ),
                  if (t.hasSummable)
                    _TotalsRow(
                      label: 'Итого (${t.totals.count})',
                      totals: t.totals,
                      columns: cols,
                      widths: widths,
                      grand: true,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({
    required this.columns,
    required this.widths,
    required this.view,
    required this.onSort,
  });

  final List<ReportColumn> columns;
  final List<double> widths;
  final ReportViewState view;
  final void Function(ReportColumn) onSort;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: context.fc.accentBg,
        border: Border(bottom: BorderSide(color: context.fc.line)),
      ),
      // IntrinsicHeight: ячейки шапки одной высоты (длинная подпись в три
      // строки не оставляет соседние кнопки сортировки «короткими»).
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < columns.length; i++)
              SizedBox(
                width: widths[i],
                child: _HeaderCell(
                  column: columns[i],
                  sorted: view.sortKey == columns[i].key,
                  ascending: view.ascending,
                  onTap: columns[i].sortable ? () => onSort(columns[i]) : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HeaderCell extends StatelessWidget {
  const _HeaderCell({
    required this.column,
    required this.sorted,
    required this.ascending,
    this.onTap,
  });

  final ReportColumn column;
  final bool sorted;
  final bool ascending;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final end = column.effectiveAlign == ReportAlign.end;
    final text = Flexible(
      child: Text(
        column.label,
        textAlign: _textAlign(column),
        maxLines: 3,
        style: TextStyle(
          fontFamily: AppTypography.golos,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          fontVariations: const <FontVariation>[FontVariation.weight(700)],
          color: context.fc.accentFg,
          height: 1.2,
        ),
      ),
    );
    final arrow = Icon(
      sorted
          ? (ascending ? Icons.arrow_upward : Icons.arrow_downward)
          : Icons.unfold_more,
      size: 14,
      color: sorted ? context.fc.accentFg : context.fc.muted,
    );
    return Semantics(
      button: onTap != null,
      label: sorted
          ? '${column.label}, сортировка ${ascending ? 'по возрастанию' : 'по убыванию'}'
          : null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          child: Row(
            mainAxisAlignment: end
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              if (end && onTap != null) ...[arrow, const SizedBox(width: 2)],
              text,
              if (!end && onTap != null) ...[const SizedBox(width: 2), arrow],
            ],
          ),
        ),
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    required this.line,
    required this.columns,
    required this.widths,
    required this.onTap,
    required this.zebra,
  });

  final ReportLine line;
  final List<ReportColumn> columns;
  final List<double> widths;
  final void Function(ReportRow) onTap;
  final bool zebra;

  @override
  Widget build(BuildContext context) {
    switch (line.kind) {
      case ReportLineKind.group:
        final t = line.totals!;
        return Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 12, 6),
          decoration: BoxDecoration(
            color: context.fc.line2,
            border: Border(bottom: BorderSide(color: context.fc.line)),
          ),
          child: Text(
            '${line.label}  ·  строк: ${t.count + t.voidedCount}',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: context.fc.ink,
            ),
          ),
        );
      case ReportLineKind.subtotal:
        return _TotalsRow(
          label: 'Итого: ${line.label}',
          totals: line.totals!,
          columns: columns,
          widths: widths,
        );
      case ReportLineKind.row:
        return _DataRow(
          row: line.row!,
          columns: columns,
          widths: widths,
          zebra: zebra,
          onTap: onTap,
        );
    }
  }
}

class _DataRow extends StatelessWidget {
  const _DataRow({
    required this.row,
    required this.columns,
    required this.widths,
    required this.zebra,
    required this.onTap,
  });

  final ReportRow row;
  final List<ReportColumn> columns;
  final List<double> widths;
  final bool zebra;
  final void Function(ReportRow) onTap;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final tappable = r.drill != null || r.details != null;
    // Погашенное видно, но перечёркнуто: в итоги и подытоги оно не входит.
    final style = r.voided
        ? _cellStyleOf(context).copyWith(
            color: context.fc.muted,
            decoration: TextDecoration.lineThrough,
          )
        : _cellStyleOf(context);
    final marks = <String>[
      if (r.voided)
        'погашено — не в итогах'
            '${(r.voidReason ?? '').isEmpty ? '' : ': ${r.voidReason}'}',
      for (final m in r.marks)
        if (!m.startsWith('погашено')) m,
    ];
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: zebra
            ? context.fc.canvas.withValues(alpha: 0.45)
            : context.fc.surface,
        border: Border(bottom: BorderSide(color: context.fc.line2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < columns.length; i++)
            SizedBox(
              width: widths[i],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                child: Column(
                  crossAxisAlignment: _cross(columns[i]),
                  children: [
                    Text(
                      reportCellText(r, columns[i]),
                      textAlign: _textAlign(columns[i]),
                      style: _signedColor(r, columns[i], style),
                    ),
                    if (i == _marksColumn(columns) && marks.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          marks.join(' · '),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: r.voided ? AppColors.red : AppColors.amber,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (!tappable) return content;
    return Semantics(
      button: true,
      label: r.voided ? 'Погашенная строка' : null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onTap(r),
          hoverColor: context.fc.accentBg,
          child: content,
        ),
      ),
    );
  }
}

/// Пометки строки — под главной колонкой (или под первой).
int _marksColumn(List<ReportColumn> cols) {
  for (var i = 0; i < cols.length; i++) {
    if (cols[i].primary) return i;
  }
  return 0;
}

CrossAxisAlignment _cross(ReportColumn c) => switch (c.effectiveAlign) {
  ReportAlign.end => CrossAxisAlignment.end,
  ReportAlign.center => CrossAxisAlignment.center,
  ReportAlign.start => CrossAxisAlignment.start,
};

TextStyle _signedColor(ReportRow r, ReportColumn c, TextStyle base) {
  if (r.voided || !c.signed) return base;
  final v = r[c.key];
  if (v is! num || v == 0) return base;
  return base.copyWith(
    color: v < 0 ? AppColors.red : AppColors.green,
    fontWeight: FontWeight.w700,
  );
}

class _TotalsRow extends StatelessWidget {
  const _TotalsRow({
    required this.label,
    required this.totals,
    required this.columns,
    required this.widths,
    this.grand = false,
  });

  final String label;
  final ReportTotals totals;
  final List<ReportColumn> columns;
  final List<double> widths;
  final bool grand;

  @override
  Widget build(BuildContext context) {
    final style = _cellStyleOf(
      context,
    ).copyWith(fontWeight: FontWeight.w800, fontSize: grand ? 13.5 : 12.5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: grand ? context.fc.accentBg : context.fc.canvas,
        border: Border(
          top: BorderSide(
            color: grand ? context.fc.accentFg : context.fc.line,
            width: grand ? 1.2 : 1,
          ),
          bottom: BorderSide(color: context.fc.line),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < columns.length; i++)
            SizedBox(
              width: widths[i],
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 10,
                ),
                child: Text(
                  i == 0
                      ? label
                      : (columns[i].summable
                            ? formatReportTotal(totals, columns[i])
                            : ''),
                  textAlign: i == 0 ? TextAlign.start : _textAlign(columns[i]),
                  style: i > 0 && totals.isPartial(columns[i].key)
                      ? style.copyWith(color: AppColors.amber)
                      : style,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Телефон: карточки строк
// ─────────────────────────────────────────────────────────────────────────────

/// Главная сумма карточки — первая суммируемая денежная колонка.
ReportColumn? reportLeadColumn(List<ReportColumn> cols) {
  for (final c in cols) {
    if (c.type == ReportValueType.money && c.summable) return c;
  }
  for (final c in cols) {
    if (c.type == ReportValueType.money) return c;
  }
  return null;
}

ReportColumn _primary(List<ReportColumn> cols) {
  for (final c in cols) {
    if (c.primary) return c;
  }
  return cols.first;
}

/// Карточка строки отчёта (телефон): заголовок — главная колонка, справа —
/// главная сумма, ниже — остальные колонки «подпись: значение».
class ReportRowCard extends StatelessWidget {
  const ReportRowCard({
    super.key,
    required this.row,
    required this.columns,
    required this.onTap,
  });

  final ReportRow row;
  final List<ReportColumn> columns;
  final void Function(ReportRow) onTap;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final primary = _primary(columns);
    final lead = reportLeadColumn(columns);
    final strike = r.voided ? TextDecoration.lineThrough : null;
    final leadApplies = lead != null && r.applies(lead.key);
    // Неприменимые колонки (у возврата нет «Прихода») не показываются вовсе;
    // неизвестные — показываются «—»: это не ноль.
    final rest = <ReportColumn>[
      for (final c in columns)
        if (c != primary && (c != lead || !leadApplies) && r.applies(c.key)) c,
    ];
    final marks = <String>[
      if (r.voided)
        'погашено — не в итогах'
            '${(r.voidReason ?? '').isEmpty ? '' : ': ${r.voidReason}'}',
      for (final m in r.marks)
        if (!m.startsWith('погашено')) m,
    ];
    final tappable = r.drill != null || r.details != null;
    final card = Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: context.fc.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: context.fc.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  reportCellText(r, primary),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                    color: r.voided ? context.fc.muted : context.fc.ink,
                    decoration: strike,
                  ),
                ),
              ),
              if (leadApplies) ...[
                const SizedBox(width: 10),
                Text(
                  reportCellText(r, lead, currency: true),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                    color: r.voided ? context.fc.muted : context.fc.ink,
                    decoration: strike,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (tappable)
                Padding(
                  padding: EdgeInsets.only(left: 4, top: 1),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: context.fc.muted,
                  ),
                ),
            ],
          ),
          if (leadApplies)
            Text(
              lead.label,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 11, color: context.fc.muted),
            ),
          if (rest.isNotEmpty) const SizedBox(height: 6),
          for (final c in rest)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 5,
                    child: Text(
                      c.label,
                      style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 6,
                    child: Text(
                      reportCellText(r, c, currency: true),
                      textAlign: c.isNumeric ? TextAlign.end : TextAlign.start,
                      style: _signedColor(
                        r,
                        c,
                        _cellStyleOf(context).copyWith(
                          fontSize: 12.5,
                          color: r.voided ? context.fc.muted : context.fc.ink,
                          decoration: strike,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (marks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final m in marks)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: r.voided ? context.fc.redBg : context.fc.amberBg,
                        borderRadius: BorderRadius.circular(AppColors.rPill),
                      ),
                      child: Text(
                        m,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: r.voided ? AppColors.red : AppColors.amber,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
    if (!tappable) return card;
    return Semantics(
      button: true,
      label: r.voided ? 'Погашенная строка' : null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppColors.rField),
          onTap: () => onTap(r),
          child: card,
        ),
      ),
    );
  }
}

/// Итоги карточкой: группы (подытог) и весь отчёт.
class ReportTotalsCard extends StatelessWidget {
  const ReportTotalsCard({
    super.key,
    required this.label,
    required this.totals,
    required this.columns,
    this.grand = false,
  });

  final String label;
  final ReportTotals totals;
  final List<ReportColumn> columns;
  final bool grand;

  @override
  Widget build(BuildContext context) {
    final sums = columns.where((c) => c.summable).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: grand ? context.fc.accentBg : context.fc.line2,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(
          color: grand
              ? context.fc.accentFg.withValues(alpha: 0.4)
              : context.fc.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: context.fc.ink,
            ),
          ),
          for (final c in sums)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.label,
                      style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                    ),
                  ),
                  Text(
                    formatReportTotal(totals, c, currency: true),
                    style: _cellStyleOf(context).copyWith(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: totals.isPartial(c.key)
                          ? AppColors.amber
                          : context.fc.ink,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Телефон: строки карточками, группы — заголовками с подытогом.
class ReportCardsView extends StatelessWidget {
  const ReportCardsView({
    super.key,
    required this.table,
    required this.onRowTap,
    this.header,
    this.empty,
  });

  final ReportTable table;
  final void Function(ReportRow) onRowTap;

  /// Шапка отчёта (фильтры, поиск, итоги) — прокручивается вместе со
  /// строками: на телефоне закреплённая шапка съела бы весь экран.
  final Widget? header;

  /// Что показать вместо строк, когда их нет (с честной причиной).
  final Widget? empty;

  @override
  Widget build(BuildContext context) {
    final t = table;
    final lines = empty == null ? t.lines : const <ReportLine>[];
    // Шапка и сообщение «ничего не найдено» — ОДНИМ элементом списка, шапка
    // всегда первым ребёнком колонки (поле поиска не теряет фокус). Раньше
    // сообщение было отдельным элементом: под высокой шапкой с плитками и
    // графиком список его не строил, и под полем поиска было пусто.
    final lead = header == null ? (empty == null ? 0 : 1) : 1;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      itemCount: lines.length + lead,
      itemBuilder: (context, index) {
        if (header != null && index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [header!, ?empty],
          );
        }
        if (empty != null && index == lead - 1) return empty!;
        final line = lines[index - lead];
        switch (line.kind) {
          case ReportLineKind.group:
            final g = line.totals!;
            return Padding(
              padding: const EdgeInsets.fromLTRB(2, 14, 2, 6),
              child: Text(
                '${line.label}  ·  ${g.count + g.voidedCount}',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                  color: context.fc.accentFg,
                ),
              ),
            );
          case ReportLineKind.subtotal:
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: t.hasSummable
                  ? ReportTotalsCard(
                      label: 'Итого: ${line.label}',
                      totals: line.totals!,
                      columns: t.columns,
                    )
                  : const SizedBox.shrink(),
            );
          case ReportLineKind.row:
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ReportRowCard(
                row: line.row!,
                columns: t.columns,
                onTap: onRowTap,
              ),
            );
        }
      },
    );
  }
}
