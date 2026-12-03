import 'package:flutter/material.dart';

import '../../../../core/utils/date_range.dart';
import '../../../payments/domain/payment.dart' show sameMoney;
import '../../domain/finance_ledger.dart';
import 'kpi_cards.dart';
import 'overview_data.dart';
import 'overview_palette.dart';
import 'overview_widgets.dart';

/// Показатели, которые сравниваются в блоке «Этот период vs прошлый».
/// Остатка наличных здесь нет: это величина «на сейчас», у прошлого
/// периода её нет по устройству.
const List<LedgerMetric> kComparedMetrics = <LedgerMetric>[
  LedgerMetric.accrued,
  LedgerMetric.received,
  LedgerMetric.refunds,
  LedgerMetric.netReceipts,
  LedgerMetric.expenses,
  LedgerMetric.result,
  LedgerMetric.receivables,
  LedgerMetric.averageCheck,
  LedgerMetric.patients,
  LedgerMetric.paidServices,
  LedgerMetric.unpaidServices,
];

/// Блок «Этот период vs прошлый».
///
/// [previous] — расчёт прошлого периода; [state] — что сказать, если его нет
/// («сравнение выключено», «загружается», «не загрузился»); [onEnable] —
/// включить сравнение (кнопка видна только при выключенном).
class ComparisonCard extends StatelessWidget {
  const ComparisonCard({
    super.key,
    required this.current,
    required this.previous,
    required this.periodLabel,
    required this.previousLabel,
    required this.running,
    required this.today,
    this.sameDays = false,
    this.state,
    this.onEnable,
    this.onRetry,
  });

  final FinanceLedger current;
  final FinanceLedger? previous;
  final String periodLabel;
  final String previousLabel;

  /// Период ещё идёт: текущий короче прошлого, и это надо сказать словами.
  final bool running;

  /// Прошлый период взят за те же прошедшие дни (D-4), а не целиком.
  final bool sameDays;
  final DateTime today;
  final String? state;
  final VoidCallback? onEnable;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final prev = previous;
    Widget body;
    if (prev == null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            state ?? 'Сравнение выключено.',
            style: TextStyle(color: p.sub, height: 1.3),
          ),
          if (onEnable != null) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: onEnable,
              icon: const Icon(Icons.compare_arrows, size: 18),
              label: const Text('Сравнивать с прошлым периодом'),
            ),
          ],
          if (onRetry != null) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Повторить'),
            ),
          ],
        ],
      );
    } else {
      final rows = <Widget>[
        for (final m in kComparedMetrics)
          _CompareRow(
            spec: kOverviewKpis.firstWhere((s) => s.metric == m),
            current: current,
            previous: prev,
          ),
      ];
      body = LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 520;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wide)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      const Expanded(flex: 4, child: SizedBox()),
                      _Head('Этот период', flex: 3),
                      _Head('Прошлый', flex: 3),
                      _Head('Разница', flex: 4),
                    ],
                  ),
                ),
              for (final r in rows) ...[Divider(height: 1, color: p.line), r],
            ],
          );
        },
      );
    }
    return OverviewCard(
      key: const ValueKey<String>('compare-block'),
      title: 'Этот период vs прошлый',
      subtitle: '$periodLabel ↔ $previousLabel',
      footer: prev != null && running
          ? PartialNote(
              sameDays
                  ? 'Период ещё идёт: в нём дни по ${DateRange.dmy(today)}, и '
                        'прошлый период взят за те же дни — сравниваются '
                        'одинаковые отрезки.'
                  : 'Период ещё идёт: в нём дни по ${DateRange.dmy(today)}, а '
                        'прошлый период взят целиком — суммы текущего пока '
                        'меньше.',
            )
          : null,
      child: body,
    );
  }
}

class _Head extends StatelessWidget {
  const _Head(this.text, {required this.flex});

  final String text;
  final int flex;

  @override
  Widget build(BuildContext context) => Expanded(
    flex: flex,
    child: Text(
      text,
      textAlign: TextAlign.right,
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        color: FinancePalette.of(context).sub,
      ),
    ),
  );
}

class _CompareRow extends StatelessWidget {
  const _CompareRow({
    required this.spec,
    required this.current,
    required this.previous,
  });

  final KpiSpec spec;
  final FinanceLedger current;
  final FinanceLedger previous;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final d = current.delta(spec.metric, previous);
    final a = d.absolute;
    final tone = a == null ? KpiTone.flat : kpiTone(spec.trend, a);
    final color = switch (tone) {
      KpiTone.good => p.good,
      KpiTone.bad => p.bad,
      KpiTone.flat => p.sub,
    };
    final pct = d.percent;
    final deltaText = a == null
        ? 'нет данных'
        : sameMoney(a, 0)
        ? 'без изменений'
        : '${kpiSignedText(spec, a)}'
              '${pct == null ? '' : ' (${pct >= 0 ? '+' : '−'}${percentText(pct)}%)'}';
    final partial =
        current.isPartial(spec.metric) || previous.isPartial(spec.metric);
    final cur = kpiValueText(spec, d.current);
    final prev = kpiValueText(spec, d.previous);
    final numStyle = TextStyle(
      fontSize: 13,
      color: p.ink,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final label = Text(
      partial ? '${spec.label} *' : spec.label,
      style: TextStyle(fontWeight: FontWeight.w600, color: p.ink, fontSize: 13),
    );
    final delta = Text(
      deltaText,
      textAlign: TextAlign.right,
      style: numStyle.copyWith(
        color: color,
        fontWeight: tone == KpiTone.flat ? FontWeight.w500 : FontWeight.w700,
      ),
    );
    return Tooltip(
      message: partial
          ? 'Данные одного из периодов неполные — сравнение приблизительное.'
          : spec.definition,
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= 520) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(flex: 4, child: label),
                  Expanded(
                    flex: 3,
                    child: Text(
                      cur,
                      textAlign: TextAlign.right,
                      style: numStyle,
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(
                      prev,
                      textAlign: TextAlign.right,
                      style: numStyle.copyWith(color: p.sub),
                    ),
                  ),
                  Expanded(flex: 4, child: delta),
                ],
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: label),
                    Text(
                      cur,
                      style: numStyle.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'было $prev',
                        style: TextStyle(fontSize: 12, color: p.sub),
                      ),
                    ),
                    Flexible(child: delta),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
