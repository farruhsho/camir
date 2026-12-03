import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../../core/charts/charts.dart';
import '../../domain/finance_ledger.dart';
import '../../domain/ledger_operation.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';
import 'overview_widgets.dart';

/// Графики по времени: поступления/начисления, доходы и расходы с
/// результатом, динамика пациентов.
///
/// Каждый столбец и каждая точка — строка `FinanceLedger.buckets` разреза по
/// времени; нажатие открывает `ledger.drill` той же строки, отобранный по
/// ряду (столбец «Расходы» — только расходы), поэтому сумма расшифровки
/// равна высоте столбца.
///
/// Вид — общего набора графиков (`core/charts`), как в отчётах: одна ось,
/// сетка тонкой сплошной линией, подписаны только максимум и последний
/// столбец, «ещё идёт» — штриховкой. Раньше прошлый период стоял вторым
/// серым столбцом рядом с каждым текущим: за 31 день это 62 палочки, и
/// глаз не находил, где сегодня. Теперь прошлый период — тонкая ступенчатая
/// линия на той же оси.

/// Ряд таблицы по времени.
class BarSeriesSpec {
  const BarSeriesSpec({
    required this.label,
    required this.color,
    required this.valueOf,
    this.previous = false,
  });

  final String label;
  final Color color;

  /// Ряд прошлого периода: подсказка подписывает его датой прошлого периода.
  final bool previous;

  /// Значение ряда в точке; `null` — значения нет (прошлый период короче) и
  /// столбец не рисуется. Это не ноль.
  final num? Function(TimeSlot s) valueOf;
}

/// Таблица вместо графика: те же точки и те же значения, строка нажимается
/// и открывает ту же расшифровку, что и столбец. Значение прошлого периода
/// нажимается отдельно — расшифровка прошлого периода (на графике прошлый
/// период — линия, в неё пальцем не попасть).
class TimeTable extends StatelessWidget {
  const TimeTable({
    super.key,
    required this.slots,
    required this.series,
    required this.onTap,
    this.onTapPrevious,
    this.format = financeMoney,
  });

  final List<TimeSlot> slots;
  final List<BarSeriesSpec> series;
  final void Function(int slot) onTap;
  final void Function(int slot)? onTapPrevious;
  final String Function(num? v) format;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final style = ChartText.body(12.5, color: p.ink, tabular: true);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: slots.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: p.grid),
        // Свежие сверху — как в расшифровке.
        itemBuilder: (context, idx) {
          final i = slots.length - 1 - idx;
          final s = slots[i];
          return InkWell(
            onTap: () => onTap(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      s.current.label,
                      style: ChartText.body(
                        13,
                        color: p.ink,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final sp in series)
                        if (sp.previous && onTapPrevious != null)
                          InkWell(
                            onTap: s.previous == null
                                ? null
                                : () => onTapPrevious!(i),
                            child: Text(
                              '${sp.label}: ${format(sp.valueOf(s))}',
                              style: style.copyWith(color: p.sub),
                            ),
                          )
                        else
                          Text(
                            '${sp.label}: ${format(sp.valueOf(s))}',
                            style: sp.previous
                                ? style.copyWith(color: p.sub)
                                : style,
                          ),
                    ],
                  ),
                  Icon(Icons.chevron_right, size: 18, color: p.muted),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Выбор шага времени: День / Неделя / Месяц / Год.
class TimeGroupPicker extends StatelessWidget {
  const TimeGroupPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final LedgerGroup value;
  final ValueChanged<LedgerGroup> onChanged;

  @override
  Widget build(BuildContext context) => ChartSegmented<LedgerGroup>(
    semanticLabel: 'Шаг графика',
    options: <(LedgerGroup, String)>[
      for (final g in kTimeGroupLabels.keys) (g, kTimeGroupLabels[g]!),
    ],
    value: value,
    onChanged: onChanged,
  );
}

/// Общее состояние карточки по времени: шаг (пока не выбран вручную — по
/// длине периода) и вид «график/таблица». Смена периода сбрасывает ручной
/// выбор шага: «по дням» для года не то, о чём просили.
mixin _TimeCardState<T extends StatefulWidget> on State<T> {
  LedgerGroup? _chosen;
  bool table = false;

  FinanceLedger get ledgerOf;

  LedgerGroup get group => _chosen ?? defaultTimeGroup(ledgerOf.range);

  void choose(LedgerGroup g) => setState(() => _chosen = g);

  void resetIfRangeChanged(FinanceLedger old) {
    if (old.range != ledgerOf.range) _chosen = null;
  }

  List<Widget> actions() => <Widget>[
    TimeGroupPicker(value: group, onChanged: choose),
    TableToggle(table: table, onChanged: (v) => setState(() => table = v)),
  ];
}

/// Подпись шага в подзаголовке: «по дням, сом».
String _stepCaption(LedgerGroup g) => switch (g) {
  LedgerGroup.day => 'по дням',
  LedgerGroup.week => 'по неделям',
  LedgerGroup.month => 'по месяцам',
  _ => 'по годам',
};

/// Телефон: график ниже, чтобы под ним было видно легенду и пометки.
bool _phone(BuildContext context) =>
    MediaQuery.sizeOf(context).width < kOverviewPhone;

/// Нет значения хоть у одной точки — значит, раздел не загрузился. Пустых
/// осей не рисуем: пишем словами, что именно не пришло.
Widget? timeChartProblem(
  FinanceLedger l,
  List<TimeSlot> slots,
  List<num? Function(TimeSlot s)> current,
  Set<String> sections,
) {
  final failed = slots.any((s) => current.any((f) => f(s) == null));
  if (failed) {
    return ChartMessage(
      financeEmptyText(l.completeness, sections: sections),
      problem: true,
    );
  }
  final empty =
      slots.isEmpty ||
      slots.every((s) => current.every((f) => (f(s) ?? 0) == 0));
  if (empty) {
    const complete = 'За период нет данных';
    final text = financeEmptyText(
      l.completeness,
      sections: sections,
      complete: complete,
    );
    return ChartMessage(text, problem: text != complete);
  }
  return null;
}

/// Подвал графика: неполнота данных и несопоставленные с прошлым периодом
/// строки (недели с разным числом дней) — словами, под графиком.
Widget? timeChartFooter(Widget? partial, String? unmatched) {
  if (unmatched == null) return partial;
  final note = PartialNote(unmatched);
  if (partial == null) return note;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [partial, const SizedBox(height: 6), note],
  );
}

/// Подпись о неполноте под графиком.
Widget? timeChartPartial(FinanceLedger l, Set<String> sections) =>
    sections.any(l.completeness.isPartial)
    ? const PartialNote('Данные неполные — суммы не меньше показанных.')
    : null;

/// Прошлый период короче текущего (в нём меньше строк): линия прошлого
/// периода обрывается раньше — словами, а не молча. `null` — не короче.
String? shorterPreviousNote(List<TimeSlot> slots) {
  var lastPrev = -1;
  for (var i = 0; i < slots.length; i++) {
    if (slots[i].previous != null || slots[i].unmatched != null) lastPrev = i;
  }
  if (lastPrev < 0 || lastPrev == slots.length - 1) return null;
  return 'В прошлом периоде меньше строк (${lastPrev + 1} из '
      '${slots.length}) — линия прошлого периода обрывается раньше. Это не '
      'ноль.';
}

String? _joinNotes(String? a, String? b) {
  if (a == null) return b;
  if (b == null) return a;
  return '$a $b';
}

/// Прошлый период прочитан, но раздел показателя [m] в нём — нет: линии
/// сравнения не будет, и это сказано словами. Раньше линия просто
/// пропадала, а легенда и подзаголовок продолжали обещать «линия — прошлый
/// период». `null` — прошлого периода нет или показатель посчитан.
String? previousFailedNote(FinanceLedger? previous, LedgerMetric m) =>
    previous != null && previous.isFailed(m)
    ? 'Прошлый период не загрузился для «${kLedgerMetricLabels[m]}» — линии '
          'сравнения нет. Это НЕ ноль.'
    : null;

// ─────────────────────────────────────────────────────────────────────────────
// (а) Поступления / начисления
// ─────────────────────────────────────────────────────────────────────────────

/// Поступления или начисления по времени: столбец — две части одного тона
/// (прямые продажи и оплата долгов, или продажи и счета в долг), прошлый
/// период — тонкая ступенчатая линия, «ещё идёт» — штриховка.
class RevenueTimeCard extends StatefulWidget {
  const RevenueTimeCard({
    super.key,
    required this.current,
    required this.previous,
    required this.periodLabel,
    required this.previousLabel,
    this.today,
  });

  final FinanceLedger current;

  /// `null` — сравнение выключено или прошлый период не загружен.
  final FinanceLedger? previous;
  final String periodLabel;
  final String previousLabel;

  /// Сегодня — какая строка «ещё идёт»; `null` — не помечать.
  final DateTime? today;

  @override
  State<RevenueTimeCard> createState() => _RevenueTimeCardState();
}

class _RevenueTimeCardState extends State<RevenueTimeCard>
    with _TimeCardState<RevenueTimeCard> {
  bool _accrued = false;

  // Части столбцов считаются расшифровкой каждой строки — не на каждый
  // кадр наведения, а один раз на расчёт, шаг и вид.
  Object? _partsKey;
  List<(num?, num?)> _parts = const <(num?, num?)>[];

  @override
  FinanceLedger get ledgerOf => widget.current;

  @override
  void didUpdateWidget(RevenueTimeCard old) {
    super.didUpdateWidget(old);
    resetIfRangeChanged(old.current);
  }

  List<(num?, num?)> _partsOf(LedgerGroup g, List<TimeSlot> slots) {
    final key = (widget.current, g, _accrued);
    if (_partsKey != key) {
      _partsKey = key;
      _parts = <(num?, num?)>[
        for (final s in slots)
          revenueParts(widget.current, g, s.current, accrued: _accrued),
      ];
    }
    return _parts;
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final g = group;
    final slots = alignTimeSlots(widget.current, widget.previous, g);
    num? cur(TimeSlot s) => _accrued ? s.current.accrued : s.current.received;
    num? prev(TimeSlot s) =>
        _accrued ? s.previous?.accrued : s.previous?.received;
    final label = _accrued ? 'Начислено' : 'Поступило';
    final (firstLabel, secondLabel) = _accrued
        ? ('Продажи', 'Счета в долг')
        : ('Прямые продажи', 'Оплата долгов');
    final (c1, c2) = _accrued
        ? (p.accrued, p.accruedInvoices)
        : (p.income, p.debtPayments);
    final keep = _accrued ? opAccrual : opIncome;
    final sections = _accrued
        ? const <String>{kSecPayments, kSecInvoices}
        : const <String>{kSecPayments};
    final prevFailed = previousFailedNote(
      widget.previous,
      _accrued ? LedgerMetric.accrued : LedgerMetric.received,
    );
    // Прошлый период есть, но его раздел не прочитан — линии нет, и
    // легенда её не обещает (пометка — в подвале).
    final hasPrev = widget.previous != null && prevFailed == null;

    void open(int i) {
      final s = slots[i];
      showOperations(
        context,
        filterDrill(
          widget.current.drill(g, s.current.key),
          keep,
          title: '$label · ${s.current.label}',
        ),
        subtitle: widget.periodLabel,
      );
    }

    void openPrevious(int i) {
      final pb = slots[i].previous;
      final pl = widget.previous;
      if (pb == null || pl == null) return;
      showOperations(
        context,
        filterDrill(pl.drill(g, pb.key), keep, title: '$label · ${pb.label}'),
        subtitle: 'прошлый период · ${widget.previousLabel}',
      );
    }

    final problem = timeChartProblem(
      widget.current,
      slots,
      <num? Function(TimeSlot)>[cur],
      sections,
    );
    final switcher = ChartSegmented<bool>(
      semanticLabel: 'Что показать',
      options: const <(bool, String)>[
        (false, 'Поступило'),
        (true, 'Начислено'),
      ],
      value: _accrued,
      onChanged: (v) => setState(() => _accrued = v),
    );

    Widget body;
    if (problem != null) {
      body = problem;
    } else {
      final parts = _partsOf(g, slots);
      final columns = <ColumnDatum>[
        for (var i = 0; i < slots.length; i++)
          ColumnDatum(
            label: timeAxisLabelOf(slots[i].current),
            above: <num?>[parts[i].$1, parts[i].$2],
            previous: hasPrev ? prev(slots[i]) : null,
            running: isRunningBucket(slots[i].current, widget.today),
          ),
      ];
      final running = columns.any((c) => c.running);
      final legend = <ChartLegendItem>[
        ChartLegendItem(firstLabel, c1),
        ChartLegendItem(secondLabel, c2),
        // Подписи легенды — короткие: пункт легенды набора не переносится
        // по словам, и «Прошлый период · 05.10.2026 – 03.11.2026» вылезал
        // за край на телефоне. Даты прошлого периода — в подзаголовке.
        if (hasPrev)
          ChartLegendItem(
            'Прошлый период',
            p.previous,
            kind: ChartLegendKind.line,
          ),
        if (running)
          ChartLegendItem('ещё идёт', c1, kind: ChartLegendKind.running),
      ];
      ChartTip tip(int i) {
        final s = slots[i];
        return ChartTip(s.current.label, <ChartTipLine>[
          ChartTipLine('$label: ${financeMoney(cur(s))}', strong: true),
          ChartTipLine('$firstLabel: ${financeMoney(parts[i].$1)}', swatch: c1),
          ChartTipLine(
            '$secondLabel: ${financeMoney(parts[i].$2)}',
            swatch: c2,
          ),
          if (hasPrev && s.previous != null)
            ChartTipLine(
              'Прошлый период (${s.previous!.label}): '
              '${financeMoney(prev(s))}',
              swatch: p.previous,
            ),
          if (columns[i].running) const ChartTipLine('ещё идёт'),
        ]);
      }

      final table = this.table;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChartLegend(items: legend, compact: _phone(context)),
          const SizedBox(height: 10),
          if (table)
            TimeTable(
              slots: slots,
              series: <BarSeriesSpec>[
                BarSeriesSpec(label: label, color: c1, valueOf: cur),
                BarSeriesSpec(
                  label: firstLabel,
                  color: c1,
                  valueOf: (s) => parts[slots.indexOf(s)].$1,
                ),
                BarSeriesSpec(
                  label: secondLabel,
                  color: c2,
                  valueOf: (s) => parts[slots.indexOf(s)].$2,
                ),
                if (hasPrev)
                  BarSeriesSpec(
                    label: 'Прошлый период',
                    color: p.previous,
                    valueOf: prev,
                    previous: true,
                  ),
              ],
              onTap: open,
              onTapPrevious: hasPrev ? openPrevious : null,
            )
          else
            ColumnChart(
              series: <ColumnSeries>[
                ColumnSeries(firstLabel, c1),
                ColumnSeries(secondLabel, c2),
              ],
              columns: columns,
              height: _phone(context) ? 200 : 260,
              tipOf: tip,
              onTap: open,
            ),
        ],
      );
    }

    return OverviewCard(
      key: const ValueKey<String>('chart-revenue'),
      title: 'Поступления и начисления',
      subtitle:
          // Касание сначала показывает подсказку («Подробнее ›» — операции),
          // щелчок мышью — сразу операции: «нажмите — операции» было
          // неправдой на телефоне.
          '${_stepCaption(g)}, сом · нажмите столбец — подсказка и операции'
          '${hasPrev ? ' · линия — прошлый период ${widget.previousLabel}' : ''}',
      actions: actions(),
      footer: problem == null
          ? timeChartFooter(
              timeChartPartial(widget.current, sections),
              hasPrev
                  ? _joinNotes(
                      unmatchedSlotsNote(slots),
                      shorterPreviousNote(slots),
                    )
                  : prevFailed,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(alignment: Alignment.centerLeft, child: switcher),
          const SizedBox(height: 12),
          body,
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// (б) Доходы, расходы и результат
// ─────────────────────────────────────────────────────────────────────────────

class FlowTimeCard extends StatefulWidget {
  const FlowTimeCard({
    super.key,
    required this.current,
    required this.periodLabel,
    this.today,
  });

  final FinanceLedger current;
  final String periodLabel;
  final DateTime? today;

  @override
  State<FlowTimeCard> createState() => _FlowTimeCardState();
}

class _FlowTimeCardState extends State<FlowTimeCard>
    with _TimeCardState<FlowTimeCard> {
  @override
  FinanceLedger get ledgerOf => widget.current;

  @override
  void didUpdateWidget(FlowTimeCard old) {
    super.didUpdateWidget(old);
    resetIfRangeChanged(old.current);
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final g = group;
    final slots = alignTimeSlots(widget.current, null, g);
    const sections = <String>{kSecPayments, kSecRefunds, kSecExpenses};
    final series = <BarSeriesSpec>[
      BarSeriesSpec(
        label: 'Чистые поступления',
        color: p.income,
        valueOf: (s) => s.current.net,
      ),
      BarSeriesSpec(
        label: 'Расходы',
        color: p.expense,
        valueOf: (s) => s.current.expenses,
      ),
      BarSeriesSpec(
        label: 'Результат',
        color: p.result,
        valueOf: (s) => s.current.result,
      ),
    ];
    const keeps = <bool Function(LedgerOperation)>[opNet, opExpense, opResult];

    void open(int i, int j) {
      final b = slots[i].current;
      final v = series[j].valueOf(slots[i]);
      showOperations(
        context,
        filterDrill(
          widget.current.drill(g, b.key),
          keeps[j],
          title: '${series[j].label} · ${b.label}',
        ),
        subtitle: v == null
            ? widget.periodLabel
            : '${widget.periodLabel} · ${series[j].label.toLowerCase()} '
                  '${j == 1 ? financeMoney(v) : financeMoneySigned(v)}',
      );
    }

    final problem = timeChartProblem(
      widget.current,
      slots,
      <num? Function(TimeSlot)>[for (final s in series) s.valueOf],
      sections,
    );
    Widget body;
    if (problem != null) {
      body = problem;
    } else {
      final points = <FlowPoint>[
        for (final s in slots)
          FlowPoint(
            label: timeAxisLabelOf(s.current),
            net: s.current.net,
            expenses: s.current.expenses,
            result: s.current.result,
            running: isRunningBucket(s.current, widget.today),
          ),
      ];
      final legend = <ChartLegendItem>[
        ChartLegendItem('Чистые поступления', p.income),
        ChartLegendItem('Расходы (вниз от нуля)', p.expense),
        ChartLegendItem('Результат', p.result, kind: ChartLegendKind.line),
        if (points.any((x) => x.running))
          ChartLegendItem('ещё идёт', p.income, kind: ChartLegendKind.running),
      ];
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChartLegend(items: legend, compact: _phone(context)),
          const SizedBox(height: 10),
          if (table)
            TimeTable(slots: slots, series: series, onTap: (i) => open(i, 2))
          else
            FlowColumnChart(
              points: points,
              height: _phone(context) ? 200 : 260,
              onTap: (i, part) => open(i, part.index),
              tipOf: (i) {
                final s = slots[i].current;
                return ChartTip(s.label, <ChartTipLine>[
                  ChartTipLine(
                    // Неизвестный результат — «—», а не «0 сом»: сейчас
                    // такой точки на графике не бывает (раздел не
                    // загрузился — вместо графика сообщение), но `?? 0`
                    // напечатал бы ноль, едва это правило ослабнет.
                    'Результат: ${s.result == null ? '—' : financeMoneySigned(s.result!)}',
                    strong: true,
                    swatch: p.result,
                  ),
                  ChartTipLine(
                    'Чистые поступления: ${financeMoney(s.net)}',
                    swatch: p.income,
                  ),
                  ChartTipLine(
                    'Расходы: ${financeMoney(s.expenses)}',
                    swatch: p.expense,
                  ),
                  if (points[i].running) const ChartTipLine('ещё идёт'),
                ]);
              },
            ),
        ],
      );
    }
    return OverviewCard(
      key: const ValueKey<String>('chart-flow'),
      title: 'Доходы, расходы и результат',
      subtitle:
          '${_stepCaption(g)}, сом · одна ось: результат = чистые '
          'поступления − расходы',
      actions: actions(),
      footer: problem == null
          ? timeChartPartial(widget.current, sections)
          : null,
      child: body,
    );
  }
}

/// Точка графика «Доходы, расходы и результат».
@immutable
class FlowPoint {
  const FlowPoint({
    required this.label,
    required this.net,
    required this.expenses,
    required this.result,
    this.running = false,
  });

  final String label;

  /// Чистые поступления, расходы, результат строки ledger; `null` — не
  /// посчитано (штриховка «—», а не ноль).
  final num? net;
  final num? expenses;
  final num? result;
  final bool running;
}

/// Что открыть по нажатию на точку: часть над нулём, под нулём или точку
/// результата.
enum FlowPart { net, expenses, result }

/// Расходящиеся столбцы: чистые поступления — вверх от нуля, расходы — вниз,
/// «Результат» — линия с кружками на ТОЙ ЖЕ оси (не третий столбец и не
/// вторая ось). Видно, что результат = верх − низ.
///
/// ЗАЧЕМ СВОЙ ВИДЖЕТ. Здесь раньше было сказано, что `ColumnChart` не умеет
/// линию результата с точками, — это неправда: `ColumnDatum.marker` и
/// `markerColor` рисуют ровно её. Свой виджет остался по другой причине:
/// нажатие открывает операции ЧАСТИ столбца (чистые поступления, расходы
/// или точку результата — [FlowPart]), а `ColumnChart.onTap` знает только
/// столбец. Всё остальное — детали набора и его правила: касание выбирает
/// столбец и показывает подсказку с «Подробнее ›» (раньше первое же
/// касание открывало операции — не так, как соседний график «Обзора»),
/// ширина оси — замером подписей ([ColumnChart.gutterFor]; раньше 34/48 px),
/// делений не больше 5 на узком и 7 на широком, подписи не ложатся на
/// столбцы, точки и линию результата. Раньше здесь стояли три столбца рядом
/// в каждой точке — 93 палочки за месяц.
///
/// Чистые поступления бывают отрицательными (в день только возвраты): такая
/// часть рисуется вниз тем же цветом, а не пропадает — иначе день с
/// возвратом без продаж выглядел бы нулём.
class FlowColumnChart extends StatefulWidget {
  const FlowColumnChart({
    super.key,
    required this.points,
    required this.onTap,
    this.tipOf,
    this.height = 260,
    this.minSlot = 18,
  });

  final List<FlowPoint> points;
  final void Function(int index, FlowPart part) onTap;
  final ChartTip? Function(int index)? tipOf;
  final double height;
  final double minSlot;

  /// Столбцы для общей геометрии: над нулём — положительные чистые
  /// поступления; под нулём — расходы и отрицательные чистые поступления.
  static List<ColumnDatum> columnsOf(List<FlowPoint> points) => <ColumnDatum>[
    for (final x in points)
      ColumnDatum(
        label: x.label,
        above: <num?>[x.net == null ? null : math.max<num>(0, x.net!)],
        below: <num?>[x.expenses, if (x.net != null && x.net! < 0) -x.net!],
        running: x.running,
      ),
  ];

  @override
  State<FlowColumnChart> createState() => _FlowColumnChartState();
}

class _FlowColumnChartState extends State<FlowColumnChart> {
  int? _hover;

  /// Столбец и часть, выбранные касанием: подсказка закреплена, «Подробнее
  /// ›» открывает операции этой части.
  int? _selected;
  FlowPart _selectedPart = FlowPart.result;

  /// Прокрутка вбок (сдвиг 0 — правый край): по её сдвигу прячутся подписи
  /// оси, которые край окна резал бы пополам, и подсказка держится в окне.
  /// Контроллер, а не сдвиг из уведомлений — как у ColumnChart: новая
  /// прокрутка (30 дней → 7 → 30) открывается на нуле без уведомления, и
  /// старый сдвиг резал подпись у края.
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  static const double _top = ColumnChart.topPad;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final pts = widget.points;
    final last = pts.lastIndexWhere((x) => x.result != null);
    return Semantics(
      container: true,
      label:
          'Точек: ${pts.length}'
          '${last < 0 ? '' : '; ${pts[last].label}: результат ${chartMoney(pts[last].result!, signed: true)}'}'
          '. Все значения — в таблице.',
      child: ExcludeSemantics(
        child: TapRegion(
          // Касание мимо графика скрывает закреплённую подсказку.
          onTapOutside: (_) {
            if (_selected != null) setState(() => _selected = null);
          },
          child: LayoutBuilder(
            builder: (context, c) {
              final narrow = c.maxWidth < 520;
              final cols = FlowColumnChart.columnsOf(pts);
              final maxTicks = ColumnChart.maxTicksFor(narrow: narrow);
              // Ось — замером подписей делений, как у ColumnChart: раньше
              // постоянные 34/48 px, и «−100 тыс» заходила в область.
              final axisW = ColumnChart.gutterFor(
                columns: cols,
                narrow: narrow,
                base: DefaultTextStyle.of(context).style,
                scaler: MediaQuery.textScalerOf(context),
              );
              final viewW = math.max(0.0, c.maxWidth - axisW);
              final n = pts.length;
              final scroll = n * widget.minSlot > viewW;
              final contentW = scroll ? n * widget.minSlot : viewW;
              final plotH = math.max(
                40.0,
                widget.height - _top - ColumnChart.axisBand,
              );
              final geo = ColumnGeometry.compute(
                columns: cols,
                size: Size(contentW, plotH),
                labels: ColumnLabels.none,
                maxTicks: maxTicks,
              );
              final tickStyle = DefaultTextStyle.of(context).style.merge(
                ColumnChart.tickStyle(const TextStyle(), p, narrow),
              );
              final tickH = chartTextSize(context, '0', tickStyle).height;
              final axis = SizedBox(
                width: axisW,
                height: widget.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final t in geo.scale.ticks)
                      Positioned(
                        right: 6,
                        left: 0,
                        top: _top + geo.y(t) - tickH / 2,
                        child: Text(
                          chartAxisCompact(t),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.visible,
                          style: tickStyle,
                        ),
                      ),
                  ],
                ),
              );
              final plot = SizedBox(
                width: contentW,
                height: widget.height,
                child: _plot(
                  context,
                  p,
                  geo,
                  cols,
                  contentW,
                  plotH,
                  narrow,
                  window: scroll ? viewW : null,
                ),
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  axis,
                  Expanded(
                    child: scroll
                        ? SingleChildScrollView(
                            controller: _scroll,
                            scrollDirection: Axis.horizontal,
                            // Открывается на самых свежих датах.
                            reverse: true,
                            child: plot,
                          )
                        : plot,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _plot(
    BuildContext context,
    ChartPalette p,
    ColumnGeometry geo,
    List<ColumnDatum> cols,
    double contentW,
    double plotH,
    bool narrow, {
    double? window,
  }) {
    final pts = widget.points;
    final n = pts.length;
    final labelStyle = DefaultTextStyle.of(context).style.merge(
      ChartText.body(narrow ? 10 : 11, color: p.sub, tabular: true),
    );
    // Ширина подписи — замером (раньше «символов × 5,6 px»).
    var widest = 0.0;
    for (final x in pts) {
      widest = math.max(
        widest,
        chartTextSize(context, x.label, labelStyle).width,
      );
    }
    final labelW = widest + 10;
    final every = math.max(1, (labelW / math.max(geo.slot, 1)).ceil());
    // (подпись, левый и правый край её текста).
    final labelBoxes = <(Widget, double, double)>[
      for (var i = 0; i < n; i++)
        if ((n - 1 - i) % every == 0)
          () {
            final w = math.max(labelW, geo.slot);
            final left = (geo.x(i) - w / 2)
                .clamp(0.0, math.max(0.0, contentW - w))
                .toDouble();
            final tw = math.min(
              w,
              chartTextSize(context, pts[i].label, labelStyle).width,
            );
            final inkL = left + (w - tw) / 2;
            return (
              Positioned(
                left: left,
                width: w,
                top: _top + plotH + 6,
                child: Text(
                  pts[i].label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style: labelStyle,
                ),
              ),
              inkL,
              inkL + tw,
            );
          }(),
    ];
    // Прокрутка: подпись, которую край окна резал бы пополам, не
    // показывается — как у ColumnChart. Раньше график открывался на
    // последних датах, и первая видимая подпись читалась обрубком «11»
    // вместо «18.11».
    final win = window;
    final Widget xLabels = win == null
        ? Stack(
            clipBehavior: Clip.none,
            children: [for (final l in labelBoxes) l.$1],
          )
        : ListenableBuilder(
            listenable: _scroll,
            builder: (context, _) {
              final visR =
                  contentW - (_scroll.hasClients ? _scroll.offset : 0.0);
              final visL = visR - win;
              bool cut(double a, double b, double edge) =>
                  a < edge - 0.5 && b > edge + 0.5;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final l in labelBoxes)
                    if (!cut(l.$2, l.$3, visL) && !cut(l.$2, l.$3, visR)) l.$1,
                ],
              );
            },
          );
    // Подписи: наибольшие чистые поступления (над столбцом) и последний
    // результат (над его точкой). Остальное — в подсказке и таблице.
    //
    // Стиль — уже слитый с DefaultTextStyle: им же меряем и рисуем. Иначе
    // Text наследовал межстрочный интервал темы (1,43), а замер — нет, и
    // подпись выходила на треть выше расчётной и задевала соседей.
    final valueStyle = DefaultTextStyle.of(context).style.merge(
      ChartText.body(
        narrow ? 10.5 : 11,
        color: p.ink,
        weight: FontWeight.w700,
        tabular: true,
      ),
    );
    final labels = <(double x, double y, String text)>[];
    int? maxI;
    num maxV = 0;
    for (var i = 0; i < n; i++) {
      final v = pts[i].net;
      if (v != null && v > maxV) {
        maxV = v;
        maxI = i;
      }
    }
    final lastR = pts.lastIndexWhere((x) => x.result != null);
    String? latestText;
    if (lastR >= 0) {
      final r = pts[lastR].result!;
      latestText = chartCompact(r).startsWith('−') || r == 0
          ? chartCompact(r)
          : '+${chartCompact(r)}';
      labels.add((geo.x(lastR), _top + geo.y(r) - 22, latestText));
    }
    if (maxI != null) {
      labels.add((geo.x(maxI), _top + geo.y(maxV) - 17, chartCompact(maxV)));
    }
    final placed = <Rect>[];
    final valueLabels = <Widget>[];
    final scaler = MediaQuery.textScalerOf(context);
    // Препятствия подписей — столбцы и точки результата в координатах
    // стопки. Подпись шире своей колонки: раньше «+16,8 тыс» над низкой
    // точкой «сегодня» ложилась на соседний высокий столбец чёрным по
    // бирюзе (видно на снимке «Обзора»). Теперь подпись поднимается над
    // всем, на что легла бы.
    // Препятствия — как у ColumnChart ([ColumnObstacle]): части столбцов,
    // точки результата и ОТРЕЗКИ линии результата между ними. Раньше
    // линии среди препятствий не было, и подпись ложилась на неё.
    final dots = <Offset>[
      for (var i = 0; i < n; i++)
        if (pts[i].result != null)
          Offset(geo.x(i), _top + geo.y(pts[i].result!)),
    ];
    final obstacles = <ColumnObstacle>[
      for (final m in geo.marks)
        ColumnObstacle.rect(m.rect.shift(const Offset(0, _top))),
      for (final d in dots)
        ColumnObstacle.rect(Rect.fromCircle(center: d, radius: 6)),
      for (var i = 1; i < n; i++)
        if (pts[i - 1].result != null && pts[i].result != null)
          ColumnObstacle.segment(
            Offset(geo.x(i - 1), _top + geo.y(pts[i - 1].result!)),
            Offset(geo.x(i), _top + geo.y(pts[i].result!)),
          ),
    ];
    Rect lift(Rect r) {
      var out = r;
      // Подъём над одним препятствием может положить подпись на точку
      // выше — повторяем, пока не ляжет свободно (не больше раз, чем
      // препятствий).
      for (var pass = 0; pass <= obstacles.length; pass++) {
        double? top;
        for (final o in obstacles) {
          final t = o.topWithin(out);
          if (t != null) top = top == null ? t : math.min(top, t);
        }
        if (top == null) break;
        out = out.shift(Offset(0, top - 3 - out.bottom));
      }
      return out.top < 0 ? out.shift(Offset(0, -out.top)) : out;
    }

    // Выноска: подпись последнего результата, поднятая над соседними
    // столбцами больше чем на 8 px, уже не «сидит» на своей точке — по
    // какой из точек это число, приходилось угадывать. Тонкая (1 px)
    // черта от подписи к точке это говорит.
    Widget? leader;
    for (final (x, y, text) in labels) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: valueStyle),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = tp.width.ceilToDouble() + 1;
      final h = tp.height;
      tp.dispose();
      final rect = lift(
        Rect.fromLTWH(
          (x - w / 2).clamp(0.0, math.max(0.0, contentW - w)).toDouble(),
          math.max(0.0, y),
          w,
          h,
        ),
      );
      if (placed.any((r) => r.inflate(2).overlaps(rect))) continue;
      placed.add(rect);
      final natural = math.max(0.0, y);
      if (lastR >= 0 &&
          x == geo.x(lastR) &&
          text == latestText &&
          natural - rect.top > 8) {
        final r = pts[lastR].result!;
        final dotR = geo.slot >= 14 ? 4.0 : 3.0;
        // До кольца точки (радиус + 2 px цвета фона), не на саму точку.
        final dotTop = _top + geo.y(r) - dotR - 2;
        final from = rect.bottom + 1;
        if (dotTop - from >= 2) {
          leader = Positioned(
            key: const ValueKey<String>('flow-leader'),
            left: x - 0.5,
            top: from,
            width: 1,
            height: dotTop - from,
            child: ColoredBox(color: p.muted),
          );
        }
      }
      valueLabels.add(
        Positioned(
          left: rect.left,
          top: rect.top,
          width: w,
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.visible,
            style: valueStyle,
          ),
        ),
      );
    }
    final selected = _selected != null && _selected! < n ? _selected : null;
    final hover = selected ?? (_hover != null && _hover! < n ? _hover : null);
    final tip = hover == null ? null : widget.tipOf?.call(hover);
    final pinned = selected != null && hover == selected;
    const tipW = 230.0;
    void open(int i, FlowPart part) {
      setState(() => _selected = null);
      widget.onTap(i, part);
    }

    FlowPart partAt(int i, double dy) {
      final r = pts[i].result;
      final y = dy - _top;
      if (r != null && (y - geo.y(r)).abs() <= 12) return FlowPart.result;
      return y <= geo.y(0) ? FlowPart.net : FlowPart.expenses;
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (hover != null)
          Positioned(
            left: geo.slot * hover,
            width: geo.slot,
            top: _top,
            height: plotH,
            child: ColoredBox(
              color: p.grid.withValues(alpha: p.dark ? 0.6 : 0.8),
            ),
          ),
        Positioned.fill(
          child: CustomPaint(
            painter: _FlowPainter(geo: geo, points: pts, palette: p, top: _top),
          ),
        ),
        ?leader,
        ...valueLabels,
        Positioned.fill(child: xLabels),
        Positioned.fill(
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (e) {
              final i = geo.indexAt(e.localPosition.dx, n);
              if (i != _hover) setState(() => _hover = i);
            },
            onExit: (_) => setState(() => _hover = null),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (n == 0) return;
                final i = geo.indexAt(d.localPosition.dx, n);
                final part = partAt(i, d.localPosition.dy);
                final mouse =
                    d.kind == PointerDeviceKind.mouse ||
                    d.kind == PointerDeviceKind.trackpad;
                // Мышь: подсказка уже видна при наведении — щелчок открывает
                // операции. Касание: выбор столбца и подсказка с «Подробнее
                // ›» — как у ColumnChart. Раньше первое касание сразу
                // открывало операции, а соседний график «Обзора» — подсказку.
                if (mouse || widget.tipOf == null) {
                  widget.onTap(i, part);
                  return;
                }
                setState(() {
                  if (_selected == i) {
                    _selected = null;
                  } else {
                    _selected = i;
                    _selectedPart = part;
                  }
                });
              },
              onLongPressStart: (d) {
                if (n == 0) return;
                final i = geo.indexAt(d.localPosition.dx, n);
                setState(() {
                  _selected = i;
                  _selectedPart = partAt(i, d.localPosition.dy);
                });
              },
            ),
          ),
        ),
        // Как у ColumnChart: в прокрутке — в видимом окне, закреплённая —
        // не ниже графика, чтобы «Подробнее ›» было видно и нажимаемо.
        if (tip != null && hover != null)
          chartTooltipLayer(
            x: geo.x(hover),
            contentW: contentW,
            tipW: tipW,
            window: window,
            scroll: _scroll,
            builder: (w) => pinned
                ? Align(
                    alignment: Alignment.topCenter,
                    child: ChartTooltipBox(
                      tip: tip,
                      maxWidth: w,
                      maxHeight: widget.height,
                      actionLabel: ColumnChart.moreLabel,
                      onAction: () => open(hover, _selectedPart),
                    ),
                  )
                : IgnorePointer(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ChartTooltipBox(tip: tip, maxWidth: w),
                    ),
                  ),
          ),
      ],
    );
  }
}

class _FlowPainter extends CustomPainter {
  _FlowPainter({
    required this.geo,
    required this.points,
    required this.palette,
    required this.top,
  });

  final ColumnGeometry geo;
  final List<FlowPoint> points;
  final ChartPalette palette;
  final double top;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    canvas.save();
    canvas.translate(0, top);
    final w = geo.size.width;
    for (final t in geo.scale.ticks) {
      if (t == 0) continue;
      final y = geo.y(t).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(0, y),
        Offset(w, y),
        Paint()
          ..color = p.grid
          ..strokeWidth = 1,
      );
    }
    for (final m in geo.marks) {
      final color = m.series < 0
          ? p.unknownStripe
          : (m.below ? (m.series == 0 ? p.expense : p.income) : p.income);
      final r = math.min(4.0, math.min(m.rect.width / 2, m.rect.height));
      final radius = Radius.circular(r);
      final rrect = m.kind == ColumnMarkKind.unknown
          ? RRect.fromRectAndRadius(m.rect, const Radius.circular(3))
          : (m.roundEnd
                ? (m.below
                      ? RRect.fromRectAndCorners(
                          m.rect,
                          bottomLeft: radius,
                          bottomRight: radius,
                        )
                      : RRect.fromRectAndCorners(
                          m.rect,
                          topLeft: radius,
                          topRight: radius,
                        ))
                : RRect.fromRectAndRadius(m.rect, Radius.zero));
      switch (m.kind) {
        case ColumnMarkKind.solid:
          canvas.drawRRect(rrect, Paint()..color = color);
        case ColumnMarkKind.running:
          paintHatch(
            canvas,
            rrect,
            background: p.runningTint(color),
            stripe: color,
          );
        case ColumnMarkKind.unknown:
          paintUnknownHatch(canvas, rrect, p);
      }
    }
    final zy = geo.y(0).roundToDouble() + 0.5;
    canvas.drawLine(
      Offset(0, zy),
      Offset(w, zy),
      Paint()
        ..color = p.zero
        ..strokeWidth = 1,
    );
    // Результат — линия 2 px и кружки 8 px с кольцом цвета фона 2 px.
    final line = Paint()
      ..color = p.result
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    Path? path;
    final dots = <Offset>[];
    for (var i = 0; i < points.length; i++) {
      final r = points[i].result;
      if (r == null) {
        if (path != null) canvas.drawPath(path, line);
        path = null;
        continue;
      }
      final o = Offset(geo.x(i), geo.y(r));
      dots.add(o);
      if (path == null) {
        path = Path()..moveTo(o.dx, o.dy);
      } else {
        path.lineTo(o.dx, o.dy);
      }
    }
    if (path != null) canvas.drawPath(path, line);
    final dotR = geo.slot >= 14 ? 4.0 : 3.0;
    for (final o in dots) {
      canvas.drawCircle(o, dotR + 2, Paint()..color = p.surface);
      canvas.drawCircle(o, dotR, Paint()..color = p.result);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FlowPainter old) =>
      old.geo != geo ||
      old.points != points ||
      old.palette != palette ||
      old.top != top;
}

// ─────────────────────────────────────────────────────────────────────────────
// (в) Пациенты
// ─────────────────────────────────────────────────────────────────────────────

class PatientsTimeCard extends StatefulWidget {
  const PatientsTimeCard({
    super.key,
    required this.current,
    required this.previous,
    required this.periodLabel,
    required this.previousLabel,
  });

  final FinanceLedger current;
  final FinanceLedger? previous;
  final String periodLabel;
  final String previousLabel;

  @override
  State<PatientsTimeCard> createState() => _PatientsTimeCardState();
}

class _PatientsTimeCardState extends State<PatientsTimeCard>
    with _TimeCardState<PatientsTimeCard> {
  @override
  FinanceLedger get ledgerOf => widget.current;

  @override
  void didUpdateWidget(PatientsTimeCard old) {
    super.didUpdateWidget(old);
    resetIfRangeChanged(old.current);
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final g = group;
    final slots = alignTimeSlots(widget.current, widget.previous, g);
    const sections = <String>{kSecPayments, kSecVisits};
    final prevFailed = previousFailedNote(
      widget.previous,
      LedgerMetric.patients,
    );
    // Прошлый период есть, но пациентов в нём не посчитать — линии нет, и
    // легенда её не обещает (пометка — в подвале).
    final hasPrev = widget.previous != null && prevFailed == null;
    final series = <BarSeriesSpec>[
      BarSeriesSpec(
        label: 'Пациентов',
        color: p.accrued,
        valueOf: (s) => s.current.patients,
      ),
      if (hasPrev)
        BarSeriesSpec(
          label: 'Прошлый период',
          color: p.previous,
          valueOf: (s) => s.previous?.patients,
          previous: true,
        ),
    ];

    void open(int i, {bool previous = false}) {
      final s = slots[i];
      final l = previous ? widget.previous : widget.current;
      final b = previous ? s.previous : s.current;
      if (l == null || b == null) return;
      showOperations(
        context,
        filterDrill(
          l.drill(g, b.key),
          opIncome,
          title: 'Пациенты · ${b.label}',
        ),
        subtitle:
            'пациентов: ${b.patients ?? '—'} (по платежам и приёмам) · ниже '
            '— платежи; приёмы без оплаты здесь не показаны',
      );
    }

    String count(num? v) => v == null ? '—' : v.round().toString();
    final problem = timeChartProblem(
      widget.current,
      slots,
      <num? Function(TimeSlot)>[series.first.valueOf],
      sections,
    );
    return OverviewCard(
      key: const ValueKey<String>('chart-patients'),
      title: 'Динамика пациентов',
      subtitle:
          '${_stepCaption(g)} · уникальные пациенты в точке'
          '${hasPrev ? ' · серая линия — прошлый период ${widget.previousLabel}' : ''}',
      actions: actions(),
      footer: problem == null
          ? timeChartFooter(
              timeChartPartial(widget.current, sections),
              hasPrev
                  ? _joinNotes(
                      unmatchedSlotsNote(slots),
                      shorterPreviousNote(slots),
                    )
                  : prevFailed,
            )
          : null,
      child:
          problem ??
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ChartLegend(
                compact: _phone(context),
                items: <ChartLegendItem>[
                  ChartLegendItem(
                    'Пациентов',
                    p.accrued,
                    kind: ChartLegendKind.line,
                  ),
                  if (hasPrev)
                    ChartLegendItem(
                      'Прошлый период',
                      p.previous,
                      kind: ChartLegendKind.line,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (table)
                TimeTable(
                  slots: slots,
                  series: series,
                  onTap: open,
                  onTapPrevious: hasPrev
                      ? (i) => open(i, previous: true)
                      : null,
                  format: count,
                )
              else
                _PatientsLine(
                  slots: slots,
                  showPrevious: hasPrev,
                  height: _phone(context) ? 190 : 220,
                  onTap: open,
                ),
            ],
          ),
    );
  }
}

/// Линия пациентов: 2 px, лёгкая заливка, точки — только когда их мало;
/// прошлый период — тонкая СПЛОШНАЯ серая линия (пунктир читался как
/// прогноз). Последняя точка отмечена кружком и подписана числом
/// (выборочная подпись: остальные значения — в подсказке и таблице).
/// Раньше кружок стоял без числа, и «сколько сейчас» читалось только из
/// подсказки, о которой на телефоне не узнать.
class _PatientsLine extends StatelessWidget {
  const _PatientsLine({
    required this.slots,
    required this.showPrevious,
    required this.onTap,
    required this.height,
  });

  final List<TimeSlot> slots;
  final bool showPrevious;
  final double height;
  final void Function(int slot, {bool previous}) onTap;

  /// Поля осей графика: по ним же считается место подписи последней точки
  /// (fl_chart отдаёт под подписи ровно `reservedSize`).
  static const double _axisLeft = 36;
  static const double _axisBottom = 24;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final n = slots.length;
    num maxV = 0;
    for (final s in slots) {
      maxV = math.max(maxV, s.current.patients ?? 0);
      if (showPrevious) maxV = math.max(maxV, s.previous?.patients ?? 0);
    }
    final step = math
        .max(1.0, chartNiceStep(maxV == 0 ? 1 : maxV))
        .ceilToDouble();
    final maxY = math.max(step, (maxV / step).ceil() * step);
    final textStyle = ChartText.body(11, color: p.sub, tabular: true);
    final lastI = slots.lastIndexWhere((s) => s.current.patients != null);
    return LayoutBuilder(
      builder: (context, c) {
        final every = math.max(1, (n / ((c.maxWidth - 40) / 52)).ceil());
        final current = <FlSpot>[
          for (var i = 0; i < n; i++)
            slots[i].current.patients == null
                ? FlSpot.nullSpot
                : FlSpot(i.toDouble(), slots[i].current.patients!.toDouble()),
        ];
        // Пропуск прошлого периода — разрыв линии (nullSpot), а не пропуск
        // точки. Раньше точки без значения просто выбрасывались, и линия
        // соединяла соседей через слот, где сравнения нет (несопоставимая
        // неделя, прошлый период короче) — рисовала изменение, которого
        // никто не считал.
        final previous = <FlSpot>[
          for (var i = 0; i < n; i++)
            slots[i].previous?.patients == null
                ? FlSpot.nullSpot
                : FlSpot(i.toDouble(), slots[i].previous!.patients!.toDouble()),
        ];
        final bars = <LineChartBarData>[
          LineChartBarData(
            spots: current,
            color: p.accrued,
            barWidth: 2,
            isStrokeCapRound: true,
            dotData: FlDotData(
              show: true,
              checkToShowDot: (spot, _) => n <= 45 || spot.x == lastI,
              getDotPainter: (spot, _, _, _) => FlDotCirclePainter(
                radius: 4,
                color: p.accrued,
                strokeWidth: 2,
                strokeColor: p.surface,
              ),
            ),
            belowBarData: BarAreaData(
              show: true,
              color: p.accrued.withValues(alpha: 0.08),
            ),
          ),
          if (showPrevious && previous.any((s) => !s.isNull()))
            LineChartBarData(
              spots: previous,
              color: p.previous,
              barWidth: 1.5,
              dotData: const FlDotData(show: false),
            ),
        ];
        final chart = LineChart(
          duration: const Duration(milliseconds: 200),
          LineChartData(
            minX: -0.5,
            maxX: n - 0.5,
            minY: 0,
            maxY: maxY.toDouble(),
            borderData: FlBorderData(show: false),
            gridData: FlGridData(
              drawVerticalLine: false,
              horizontalInterval: step,
              getDrawingHorizontalLine: (v) =>
                  FlLine(color: v == 0 ? p.zero : p.grid, strokeWidth: 1),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: _axisLeft,
                  interval: step,
                  getTitlesWidget: (v, meta) => Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      v.round().toString(),
                      style: textStyle,
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                ),
              ),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: _axisBottom,
                  interval: 1,
                  getTitlesWidget: (v, meta) {
                    if (v != v.roundToDouble()) {
                      return const SizedBox.shrink();
                    }
                    final i = v.round();
                    if (i < 0 || i >= n || (n - 1 - i) % every != 0) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        timeAxisLabelOf(slots[i].current),
                        style: textStyle,
                      ),
                    );
                  },
                ),
              ),
            ),
            lineTouchData: LineTouchData(
              // Точку выбирает ближайшая по горизонтали колонка: попасть
              // пальцем в кружок в 4 точки на телефоне невозможно.
              touchSpotThreshold: 40,
              touchCallback: (event, response) {
                if (event is! FlTapUpEvent) return;
                final spots = response?.lineBarSpots;
                if (spots == null || spots.isEmpty) return;
                final s = spots.first;
                final i = s.x.round();
                if (i < 0 || i >= n) return;
                onTap(i, previous: s.barIndex == 1);
              },
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => p.tooltipBg,
                tooltipBorderRadius: BorderRadius.circular(10),
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                maxContentWidth: 200,
                getTooltipItems: (spots) => <LineTooltipItem?>[
                  for (final s in spots)
                    LineTooltipItem(
                      s.barIndex == 0
                          ? '${slots[s.x.round()].current.label}\n'
                                'Пациентов: ${s.y.round()}'
                          : 'Прошлый период: ${s.y.round()}',
                      ChartText.body(
                        12,
                        color: s.barIndex == 0 ? p.tooltipFg : p.tooltipMuted,
                        weight: s.barIndex == 0
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                ],
              ),
            ),
            lineBarsData: bars,
          ),
        );
        // Выборочная подпись последнего значения — над его точкой. Если
        // линия входит в точку сверху (предыдущее значение больше) и снизу
        // хватает места — под точкой: иначе линия перечёркивала бы число.
        // Место — по той же геометрии, что у графика: поля осей
        // [_axisLeft]/[_axisBottom], x от −0,5 до n − 0,5, y от 0 до maxY.
        Widget? lastLabel;
        if (lastI >= 0 && n > 0) {
          final v = slots[lastI].current.patients!;
          final text = chartCount(v);
          // Стиль — уже слитый с DefaultTextStyle: им же меряем и рисуем
          // (иначе межстрочный интервал темы сдвигал бы подпись).
          final style = DefaultTextStyle.of(context).style.merge(
            ChartText.body(
              11,
              color: p.ink,
              weight: FontWeight.w700,
              tabular: true,
            ),
          );
          final tp = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          final w = tp.width.ceilToDouble() + 1;
          final h = tp.height;
          tp.dispose();
          final plotW = math.max(0.0, c.maxWidth - _axisLeft);
          final plotH = math.max(0.0, height - _axisBottom);
          final x = _axisLeft + (lastI + 0.5) / n * plotW;
          final y = (1 - v / maxY) * plotH;
          // Радиус точки 4 + кольцо 2 + зазор 2.
          const gap = 8.0;
          final before = lastI > 0 ? slots[lastI - 1].current.patients : null;
          final fromAbove = before != null && before > v;
          var top = y - gap - h;
          if ((fromAbove || top < 0) && y + gap + h <= plotH) top = y + gap;
          lastLabel = Positioned(
            left: (x - w / 2)
                .clamp(0.0, math.max(0.0, c.maxWidth - w))
                .toDouble(),
            top: math.max(0.0, top),
            width: w,
            child: IgnorePointer(
              child: Text(
                text,
                key: const ValueKey<String>('patients-last-label'),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                style: style,
              ),
            ),
          );
        }
        return SizedBox(
          height: height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: chart),
              ?lastLabel,
            ],
          ),
        );
      },
    );
  }
}
