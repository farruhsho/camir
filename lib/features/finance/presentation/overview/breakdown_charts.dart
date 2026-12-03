import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../domain/finance_ledger.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';
import 'overview_widgets.dart';

/// Разрезы «не по времени»: способы оплаты (полоса долей) и рейтинги —
/// услуги, исполнители, кассиры, клиники, статьи расходов (горизонтальные
/// полосы общего набора `RankedBars`).
///
/// Рейтинги собраны из виджетов, а не из столбчатой диаграммы: длинное
/// название услуги («Эластометрия печени с CAP, повторная…») должно
/// обрезаться многоточием, а каждая строка — быть нормальной целью для
/// пальца и для чтения с экрана. Тот же `RankedBars` стоит в отчётах — «По
/// врачам» на «Обзоре» и в отчёте выглядят одинаково.

// ─────────────────────────────────────────────────────────────────────────────
// (г) Способы оплаты
// ─────────────────────────────────────────────────────────────────────────────

/// Порядок способов — постоянный (наличные, карта, перевод, не распознан):
/// цвет и место следуют способу, а не сумме, и полоса за разные периоды
/// сравнима глазами.
const List<String> kMethodOrder = <String>[
  'cash',
  'card',
  'transfer',
  'unknown',
];

int _methodRank(String key) {
  final i = kMethodOrder.indexOf(key);
  return i < 0 ? kMethodOrder.length : i;
}

/// Способы оплаты: высокая полоса долей (доля — в блоке, если помещается)
/// и строки со способом, числом платежей, возвратами и суммой. Строка
/// нажимается — операции способа.
///
/// Раньше здесь было кольцо: доли 49 % и 34 % на нём не сравнить глазами,
/// а «Перевод» был янтарным, как расходы. Полоса читается слева направо, а
/// цвета — общие для «Обзора», отчётов и дашборда.
class MethodsCard extends StatelessWidget {
  const MethodsCard({
    super.key,
    required this.current,
    required this.periodLabel,
  });

  final FinanceLedger current;
  final String periodLabel;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final l = current;
    final buckets = l.buckets(LedgerGroup.method);
    const sections = <String>{kSecPayments};
    Widget card(Widget child, {String? subtitle, Widget? footer}) =>
        OverviewCard(
          key: const ValueKey<String>('chart-methods'),
          title: 'Способы оплаты',
          subtitle: subtitle ?? 'поступило по способам, сом и доля',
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
          ..sort((a, b) => _methodRank(a.key).compareTo(_methodRank(b.key)));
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

    void open(LedgerBucket b) => showOperations(
      context,
      l.drill(LedgerGroup.method, b.key),
      subtitle: periodLabel,
    );

    Color color(String key) => p.tone(methodTone(key));
    // Платежи прочитаны не все: суммы способов — нижние границы, а доли от
    // неполного целого могли бы оказаться и больше, и меньше. Раньше полоса
    // и строки печатали «27 %», «31 %», «43 %» рядом с «поступило не менее
    // … · доли» — те же доли, которые отчёт 6 по тем же данным пишет «—».
    final partial = l.completeness.isPartial(kSecPayments);

    return card(
      subtitle:
          'поступило ${partial ? 'не менее ' : ''}'
          '${financeMoney(total)}${partial ? '' : ' · доли'}',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedBar(
            sharesHidden: partial,
            segments: <BarSegment>[
              for (final b in rows)
                if (b.received! > 0)
                  BarSegment(
                    b.label,
                    b.received,
                    color(b.key),
                    text: partial
                        ? null
                        : chartPercent(b.received! / total * 100),
                  ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < rows.length; i++)
            _MethodRow(
              bucket: rows[i],
              color: color(rows[i].key),
              share: !partial && rows[i].received! > 0
                  ? rows[i].received! / total
                  : null,
              partial: partial,
              last: i == rows.length - 1,
              onTap: () => open(rows[i]),
            ),
        ],
      ),
      footer: partial
          ? const PartialNote(
              'Платежи прочитаны не все — суммы не меньше показанных, а '
              'доли не посчитаны: от неполной суммы они могли бы оказаться '
              'и больше, и меньше.',
            )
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
    required this.last,
    this.partial = false,
  });

  final LedgerBucket bucket;
  final Color color;
  final double? share;

  /// Платежи прочитаны не все: счёт платежей способа — «не менее».
  final bool partial;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final refunds = bucket.refunds ?? 0;
    final meta = <String>[
      if (share != null) chartPercent(share! * 100),
      'платежей: ${partial ? 'не менее ' : ''}${bucket.payments}',
      if (refunds != 0) 'возвраты −${financeMoney(refunds)}',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
        decoration: BoxDecoration(
          border: last ? null : Border(bottom: BorderSide(color: p.grid)),
        ),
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
                    style: ChartText.body(
                      14,
                      color: p.ink,
                      weight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    meta,
                    style: ChartText.body(12, color: p.sub, tabular: true),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              financeMoney(bucket.received),
              style: ChartText.number(14, color: p.ink),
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

/// Рейтинг строк разреза горизонтальными полосами (`RankedBars`): первые 8 и
/// «Прочие» серым, «Показать все», порядок по сумме или по количеству,
/// нажатие на строку — расшифровка.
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

  /// Значение строки (`null` — раздел не загрузился).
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

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final l = widget.ledger;
    final buckets = l.buckets(widget.group);
    final byKey = <String, LedgerBucket>{for (final b in buckets) b.key: b};
    // Все строки по порядку, без свёртки: «Прочие (N)» и «Показать все»
    // делает `RankedBars`, и сумма показанных строк с «Прочими» равна сумме
    // всех строк.
    final chart = rankBuckets(
      buckets,
      value: widget.value,
      sort: _sort,
      top: null,
      extraKey: widget.extraKey,
    );
    final byQty = widget.sortable && _sort == RankSort.qty;
    final actions = <Widget>[
      if (widget.sortable && !chart.failed && !chart.isEmpty)
        ChartSegmented<RankSort>(
          semanticLabel: 'Порядок рейтинга',
          options: const <(RankSort, String)>[
            (RankSort.value, 'Сумма'),
            (RankSort.qty, 'Кол-во'),
          ],
          value: _sort,
          onChanged: (v) => setState(() => _sort = v),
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
      final rows = chart.rows;
      final extra = chart.extra;
      String? note(RankedRow r) {
        final b = byKey[r.keys.single];
        final text = <String>[
          if (widget.sortable)
            byQty ? financeMoney(r.value) : 'кол-во: ${r.qty}',
          if (chart.refundsKnown && r.refunds != 0)
            'возвраты −${financeMoney(r.refunds)}',
          if (widget.detail != null && b != null) ?widget.detail!(b),
        ].join(' · ');
        return text.isEmpty ? null : text;
      }

      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RankedBars(
            key: ValueKey<RankSort>(_sort),
            color: widget.color,
            // На телефоне — первые 5: восемь строк с пометками занимали
            // полтора экрана, и карточка ниже терялась.
            topN: MediaQuery.sizeOf(context).width < kOverviewPhone ? 5 : 8,
            format: byQty ? chartCount : (v) => financeMoney(v),
            items: <RankedItem>[
              for (final r in rows)
                RankedItem(
                  label: r.label,
                  value: byQty ? r.qty : r.value,
                  note: note(r),
                ),
            ],
            onTap: (i) => showOperations(
              context,
              drillRankedRow(l, widget.group, rows[i]),
              subtitle: widget.periodLabel,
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
              child: Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.fromLTRB(2, 10, 2, 4),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: p.grid)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.undo, size: 16, color: p.sub),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.extraLabel ?? extra.label,
                        style: ChartText.body(13, color: p.sub),
                      ),
                    ),
                    Text(
                      financeMoneySigned(-extra.refunds),
                      style: ChartText.number(13.5, color: p.ink),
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
      subtitle: byQty
          ? '${widget.subtitle} · по количеству услуг'
          : widget.subtitle,
      actions: actions,
      footer: !chart.failed && widget.sections.any(l.completeness.isPartial)
          ? const PartialNote('Данные неполные — суммы не меньше показанных.')
          : null,
      child: body,
    );
  }
}
