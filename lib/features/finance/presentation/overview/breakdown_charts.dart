import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../domain/finance_ledger.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';
import 'overview_palette.dart';
import 'overview_widgets.dart';

/// Разрезы «не по времени»: способы оплаты (кольцо) и рейтинги — услуги,
/// исполнители, кассиры, клиники, статьи расходов (горизонтальные столбцы).
///
/// Рейтинги собраны из виджетов, а не из столбчатой диаграммы: длинное
/// название услуги («Эластометрия печени с CAP, повторная…») должно
/// обрезаться многоточием с полной подсказкой, а каждая строка — быть
/// нормальной целью для пальца и для чтения с экрана. Повёрнутая диаграмма
/// подписи осей так не умеет.

// ─────────────────────────────────────────────────────────────────────────────
// (г) Способы оплаты
// ─────────────────────────────────────────────────────────────────────────────

class MethodsCard extends StatefulWidget {
  const MethodsCard({
    super.key,
    required this.current,
    required this.periodLabel,
  });

  final FinanceLedger current;
  final String periodLabel;

  @override
  State<MethodsCard> createState() => _MethodsCardState();
}

class _MethodsCardState extends State<MethodsCard> {
  int _hover = -1;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final l = widget.current;
    final buckets = l.buckets(LedgerGroup.method);
    const sections = <String>{kSecPayments};
    Widget card(Widget child, {Widget? footer}) => OverviewCard(
      key: const ValueKey<String>('chart-methods'),
      title: 'Способы оплаты',
      subtitle: 'поступило по способам, сом и доля',
      footer: footer,
      child: child,
    );

    if (buckets.any((b) => b.received == null)) {
      return card(
        ChartMessage(
          financeEmptyText(l.completeness, sections: sections),
          problem: true,
        ),
      );
    }
    final rows =
        buckets
            .where((b) => (b.received ?? 0) != 0 || (b.refunds ?? 0) != 0)
            .toList()
          ..sort((a, b) => b.received!.compareTo(a.received!));
    final total = rows.fold<num>(
      0,
      (s, b) => b.received! > 0 ? s + b.received! : s,
    );
    if (rows.isEmpty || total <= 0) {
      const complete = 'За период поступлений нет';
      final text = financeEmptyText(
        l.completeness,
        sections: sections,
        complete: complete,
      );
      return card(ChartMessage(text, problem: text != complete));
    }
    final pie = <LedgerBucket>[
      for (final b in rows)
        if (b.received! > 0) b,
    ];

    void open(LedgerBucket b) => showOperations(
      context,
      l.drill(LedgerGroup.method, b.key),
      subtitle: widget.periodLabel,
    );

    final donut = SizedBox(
      width: 170,
      height: 170,
      child: Stack(
        alignment: Alignment.center,
        children: [
          PieChart(
            duration: const Duration(milliseconds: 200),
            PieChartData(
              sectionsSpace: 2,
              centerSpaceRadius: 54,
              startDegreeOffset: -90,
              pieTouchData: PieTouchData(
                mouseCursorResolver: (e, r) =>
                    (r?.touchedSection?.touchedSectionIndex ?? -1) < 0
                    ? MouseCursor.defer
                    : SystemMouseCursors.click,
                touchCallback: (event, response) {
                  final i = response?.touchedSection?.touchedSectionIndex ?? -1;
                  if (event is FlTapUpEvent) {
                    if (i >= 0 && i < pie.length) open(pie[i]);
                    return;
                  }
                  final next = event.isInterestedForInteractions ? i : -1;
                  if (next != _hover) setState(() => _hover = next);
                },
              ),
              sections: <PieChartSectionData>[
                for (var i = 0; i < pie.length; i++)
                  PieChartSectionData(
                    value: pie[i].received!.toDouble(),
                    color: p.method(pie[i].key),
                    radius: i == _hover ? 30 : 24,
                    showTitle: false,
                  ),
              ],
            ),
          ),
          IgnorePointer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 96,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      financeMoney(total),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: p.ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                Text('поступило', style: TextStyle(fontSize: 11, color: p.sub)),
              ],
            ),
          ),
        ],
      ),
    );

    final legend = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final b in rows)
          _MethodRow(
            bucket: b,
            color: p.method(b.key),
            share: b.received! > 0 ? b.received! / total : null,
            onTap: () => open(b),
          ),
      ],
    );

    return card(
      LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= 440) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                donut,
                const SizedBox(width: 16),
                Expanded(child: legend),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: donut),
              const SizedBox(height: 12),
              legend,
            ],
          );
        },
      ),
      footer: l.completeness.isPartial(kSecPayments)
          ? const PartialNote('Платежи прочитаны не все — суммы не меньше.')
          : null,
    );
  }
}

class _MethodRow extends StatelessWidget {
  const _MethodRow({
    required this.bucket,
    required this.color,
    required this.share,
    required this.onTap,
  });

  final LedgerBucket bucket;
  final Color color;
  final double? share;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final refunds = bucket.refunds ?? 0;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    bucket.label,
                    style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                  ),
                  Text(
                    <String>[
                      if (share != null) '${percentText(share! * 100)}%',
                      'чеков: ${bucket.payments}',
                      if (refunds != 0) 'возвраты ${financeMoney(refunds)}',
                    ].join(' · '),
                    style: TextStyle(fontSize: 11.5, color: p.sub),
                  ),
                ],
              ),
            ),
            Text(
              financeMoney(bucket.received),
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: p.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: p.muted),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// (д)–(и) Рейтинги
// ─────────────────────────────────────────────────────────────────────────────

/// Рейтинг строк разреза горизонтальными столбцами: топ и «Прочие», порядок
/// по сумме или по количеству, «показать все», нажатие — расшифровка.
class RankedCard extends StatefulWidget {
  const RankedCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.ledger,
    required this.group,
    required this.value,
    required this.color,
    required this.sections,
    required this.periodLabel,
    this.sortable = false,
    this.extraKey,
    this.extraLabel,
    this.detail,
    this.emptyText = 'За период нет данных',
  });

  final String title;
  final String subtitle;
  final FinanceLedger ledger;
  final LedgerGroup group;

  /// Значение столбца строки (`null` — раздел не загрузился).
  final num? Function(LedgerBucket b) value;
  final Color color;

  /// Разделы, от которых зависит значение, — для честного «пусто».
  final Set<String> sections;
  final String periodLabel;

  /// Есть ли «по количеству» (услуги, исполнители).
  final bool sortable;

  /// Строка вне рейтинга (возвраты без разбивки) и её подпись.
  final String? extraKey;
  final String? extraLabel;

  /// Пояснение под строкой по её строке разреза.
  final String? Function(LedgerBucket b)? detail;

  final String emptyText;

  @override
  State<RankedCard> createState() => _RankedCardState();
}

class _RankedCardState extends State<RankedCard> {
  RankSort _sort = RankSort.value;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final l = widget.ledger;
    final buckets = l.buckets(widget.group);
    final byKey = <String, LedgerBucket>{for (final b in buckets) b.key: b};
    final chart = rankBuckets(
      buckets,
      value: widget.value,
      sort: _sort,
      top: _all ? null : 8,
      extraKey: widget.extraKey,
    );
    final actions = <Widget>[
      if (widget.sortable && !chart.failed && !chart.isEmpty)
        SegmentedButton<RankSort>(
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          segments: const <ButtonSegment<RankSort>>[
            ButtonSegment<RankSort>(
              value: RankSort.value,
              label: Text('По сумме'),
            ),
            ButtonSegment<RankSort>(
              value: RankSort.qty,
              label: Text('По количеству'),
            ),
          ],
          selected: <RankSort>{_sort},
          onSelectionChanged: (s) => setState(() => _sort = s.first),
        ),
    ];

    Widget body;
    if (chart.failed) {
      body = ChartMessage(
        financeEmptyText(l.completeness, sections: widget.sections),
        problem: true,
      );
    } else if (chart.isEmpty) {
      final text = financeEmptyText(
        l.completeness,
        sections: widget.sections,
        complete: widget.emptyText,
      );
      body = ChartMessage(text, problem: text != widget.emptyText);
    } else {
      final maxV = chart.rows.fold<num>(0, (m, r) => math.max(m, r.value));
      final extra = chart.extra;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final r in chart.rows)
            _RankRow(
              row: r,
              color: r.isOthers ? p.previous : widget.color,
              fraction: maxV > 0 ? math.max(0, r.value) / maxV : 0,
              share: chart.shareOf(r),
              showQty: widget.sortable,
              refundsKnown: chart.refundsKnown,
              detail: r.isOthers || widget.detail == null
                  ? null
                  : (byKey[r.keys.single] == null
                        ? null
                        : widget.detail!(byKey[r.keys.single]!)),
              onTap: () => showOperations(
                context,
                drillRankedRow(l, widget.group, r),
                subtitle: widget.periodLabel,
              ),
            ),
          if (chart.hiddenCount > 0 || _all)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _all = !_all),
                child: Text(
                  _all
                      ? 'Свернуть'
                      : 'Показать все (${chart.rows.length - 1 + chart.hiddenCount})',
                ),
              ),
            ),
          if (extra != null)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => showOperations(
                context,
                l.drill(widget.group, extra.keys.single),
                subtitle: widget.periodLabel,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  children: [
                    Icon(Icons.undo, size: 16, color: p.sub),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.extraLabel ?? extra.label,
                        style: TextStyle(fontSize: 12.5, color: p.sub),
                      ),
                    ),
                    Text(
                      financeMoneySigned(-extra.refunds),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: p.ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Icon(Icons.chevron_right, size: 18, color: p.muted),
                  ],
                ),
              ),
            ),
        ],
      );
    }
    return OverviewCard(
      title: widget.title,
      subtitle: widget.subtitle,
      actions: actions,
      footer: !chart.failed && widget.sections.any(l.completeness.isPartial)
          ? const PartialNote('Данные неполные — суммы не меньше показанных.')
          : null,
      child: body,
    );
  }
}

class _RankRow extends StatelessWidget {
  const _RankRow({
    required this.row,
    required this.color,
    required this.fraction,
    required this.share,
    required this.showQty,
    required this.refundsKnown,
    required this.onTap,
    this.detail,
  });

  final RankedRow row;
  final Color color;
  final double fraction;
  final double? share;
  final bool showQty;
  final bool refundsKnown;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final meta = <String>[
      if (share != null) '${percentText(share! * 100)}%',
      if (showQty) 'кол-во: ${row.qty}',
      if (refundsKnown && row.refunds != 0)
        'возвраты ${financeMoney(row.refunds)}',
      ?detail,
    ];
    return Semantics(
      button: true,
      label: '${row.label}: ${financeMoney(row.value)}',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: row.label,
                      child: Text(
                        row.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: p.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    financeMoney(row.value),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: p.ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 16, color: p.muted),
                ],
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Container(
                  height: 8,
                  color: p.line,
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: fraction.clamp(0.0, 1.0),
                    heightFactor: 1,
                    child: Container(color: color),
                  ),
                ),
              ),
              if (meta.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    meta.join(' · '),
                    style: TextStyle(fontSize: 11.5, color: p.sub),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
