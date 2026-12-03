import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../../../core/utils/date_range.dart';
import '../../../payments/domain/payment.dart' show sameMoney;
import '../../domain/finance_ledger.dart';
import 'kpi_cards.dart';
import 'overview_data.dart';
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

/// Группы строк блока сравнения: деньги периода, долги «на дату», счётчики.
const List<(String, List<LedgerMetric>)> kComparedGroups =
    <(String, List<LedgerMetric>)>[
      (
        'Деньги',
        <LedgerMetric>[
          LedgerMetric.accrued,
          LedgerMetric.received,
          LedgerMetric.refunds,
          LedgerMetric.netReceipts,
          LedgerMetric.expenses,
          LedgerMetric.result,
          LedgerMetric.averageCheck,
        ],
      ),
      (
        'Долги',
        <LedgerMetric>[LedgerMetric.receivables, LedgerMetric.unpaidServices],
      ),
      (
        'Пациенты и услуги',
        <LedgerMetric>[LedgerMetric.patients, LedgerMetric.paidServices],
      ),
    ];

/// Блок «Этот период vs прошлый».
///
/// Суммы и счётчики в одной таблице на общую ось не положить, поэтому это
/// таблица — но у каждой строки короткая полоса изменения в процентах
/// (до ±100 %, дальше — стрелка за краем): рост и падение видно, не читая
/// чисел. Цвет полосы — смысловой (рост расходов — плохо) и всегда вместе со
/// стрелкой и словами.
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
    final p = ChartPalette.of(context);
    final prev = previous;
    Widget body;
    if (prev == null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            state ?? 'Сравнение выключено.',
            style: ChartText.body(13, color: p.sub, height: 1.35),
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
      final cp = p;
      final rows = <Widget>[
        for (final (title, metrics) in kComparedGroups) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(
              title,
              style: ChartText.body(12, color: cp.sub, weight: FontWeight.w800),
            ),
          ),
          for (final m in metrics)
            _CompareRow(
              spec: kOverviewKpis.firstWhere((s) => s.metric == m),
              current: current,
              previous: prev,
            ),
        ],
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
                      _Head('Разница', flex: 5),
                      const SizedBox(width: _kDeltaBarW + 10),
                    ],
                  ),
                ),
              for (final r in rows)
                if (r is _CompareRow) ...[
                  Divider(height: 1, color: p.grid),
                  r,
                ] else
                  r,
            ],
          );
        },
      );
    }
    return OverviewCard(
      key: const ValueKey<String>('compare-block'),
      title: 'Этот период vs прошлый',
      subtitle: '$periodLabel · $previousLabel',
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
      style: ChartText.body(
        11.5,
        color: ChartPalette.of(context).sub,
        weight: FontWeight.w700,
      ),
    ),
  );
}

/// Ширина полосы изменения в строке сравнения.
const double _kDeltaBarW = 72;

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
    final p = ChartPalette.of(context);
    final d = current.delta(spec.metric, previous);
    final a = d.absolute;
    final tone = a == null ? KpiTone.flat : kpiTone(spec.trend, a);
    final color = switch (tone) {
      KpiTone.good => p.goodText,
      KpiTone.bad => p.badText,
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
    final numStyle = ChartText.body(13, color: p.ink, tabular: true);
    final label = Text(
      partial ? '${spec.label} *' : spec.label,
      style: ChartText.body(13, color: p.ink, weight: FontWeight.w600),
    );
    // Стрелка — в том же тексте: отдельный значок при переносе строки
    // уезжал к соседней колонке.
    final arrow = a == null || sameMoney(a, 0) ? '' : (a > 0 ? '↑ ' : '↓ ');
    final delta = Text(
      '$arrow$deltaText',
      textAlign: TextAlign.right,
      // Вес — через ChartText (вес + ось wght): `copyWith(fontWeight:)`
      // оставлял ось 400 от numStyle, и «жирная» дельта рисовалась
      // дорисованной жирностью поверх обычного начертания.
      style: ChartText.body(
        13,
        color: color,
        tabular: true,
        weight: tone == KpiTone.flat ? FontWeight.w500 : FontWeight.w700,
      ),
    );
    // Полоса — только когда процент есть и данные полные: по неполным
    // данным длина полосы утверждала бы точность, которой нет.
    final bar = _DeltaBar(
      percent: partial || a == null || sameMoney(a, 0) ? null : pct,
      tone: tone,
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
                  Expanded(flex: 5, child: delta),
                  const SizedBox(width: 10),
                  bar,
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
                      style: ChartText.body(
                        13,
                        color: p.ink,
                        tabular: true,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'было $prev',
                        style: ChartText.body(12, color: p.sub, tabular: true),
                      ),
                    ),
                    Flexible(child: delta),
                    const SizedBox(width: 8),
                    bar,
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

/// Полоса изменения в процентах: от середины вправо — рост, влево —
/// падение; до ±100 %, дальше — шеврон за краем. `null` — полосы нет (нет
/// данных, без изменений, было 0 или данные неполные).
class _DeltaBar extends StatelessWidget {
  const _DeltaBar({required this.percent, required this.tone});

  final double? percent;
  final KpiTone tone;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final pct = percent;
    final color = switch (tone) {
      KpiTone.good => ChartHex.good,
      KpiTone.bad => ChartHex.bad,
      KpiTone.flat => p.muted,
    };
    return SizedBox(
      width: _kDeltaBarW,
      height: 14,
      child: CustomPaint(
        painter: _DeltaBarPainter(
          percent: pct,
          color: color,
          zero: p.zero,
          track: p.track,
        ),
      ),
    );
  }
}

class _DeltaBarPainter extends CustomPainter {
  _DeltaBarPainter({
    required this.percent,
    required this.color,
    required this.zero,
    required this.track,
  });

  final double? percent;
  final Color color;
  final Color zero;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.width / 2;
    final cy = size.height / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, cy - 3, size.width, 6),
        const Radius.circular(3),
      ),
      Paint()..color = track,
    );
    final pct = percent;
    if (pct != null) {
      final over = pct.abs() > 100;
      final room = mid - (over ? 6 : 1);
      final len = (pct.abs().clamp(0, 100) / 100 * room).clamp(2.0, room);
      final left = pct >= 0 ? mid : mid - len;
      final rect = Rect.fromLTWH(left, cy - 4, len.toDouble(), 8);
      canvas.drawRRect(
        pct >= 0
            ? RRect.fromRectAndCorners(
                rect,
                topRight: const Radius.circular(4),
                bottomRight: const Radius.circular(4),
              )
            : RRect.fromRectAndCorners(
                rect,
                topLeft: const Radius.circular(4),
                bottomLeft: const Radius.circular(4),
              ),
        Paint()..color = color,
      );
      if (over) {
        // Шеврон «дальше края»: +250 % не влезает и не должен сжимать
        // остальные строки.
        final x = pct >= 0 ? size.width - 4 : 4.0;
        final dir = pct >= 0 ? 1 : -1;
        final path = Path()
          ..moveTo(x - 3 * dir, cy - 4)
          ..lineTo(x, cy)
          ..lineTo(x - 3 * dir, cy + 4);
        canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    canvas.drawLine(
      Offset(mid, 0),
      Offset(mid, size.height),
      Paint()
        ..color = zero
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_DeltaBarPainter old) =>
      old.percent != percent ||
      old.color != color ||
      old.zero != zero ||
      old.track != track;
}
