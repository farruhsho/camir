import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../domain/finance_ledger.dart';
import '../../domain/ledger_operation.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'overview_data.dart';
import 'overview_palette.dart';
import 'overview_widgets.dart';

/// Графики по времени: поступления/начисления, доходы и расходы с
/// результатом, динамика пациентов.
///
/// Каждый столбец и каждая точка — строка `FinanceLedger.buckets` разреза по
/// времени; нажатие открывает `ledger.drill` той же строки, отобранный по
/// ряду (столбец «Расходы» — только расходы), поэтому сумма расшифровки
/// равна высоте столбца.

/// Ряд столбчатого графика по времени.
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

/// Столбчатый график по времени: группы столбцов по точкам, ось в «сом»,
/// подсказка при наведении, нажатие — [onTap] (точка, ряд).
///
/// Если столбцы не помещаются в ширину (365 дней на телефоне), график
/// прокручивается вбок и открывается на последних датах — самых свежих.
class OverviewBarChart extends StatelessWidget {
  const OverviewBarChart({
    super.key,
    required this.slots,
    required this.group,
    required this.series,
    required this.onTap,
    this.height = 230,
  });

  final List<TimeSlot> slots;
  final LedgerGroup group;
  final List<BarSeriesSpec> series;
  final void Function(int slot, int series) onTap;
  final double height;

  static const double leftReserved = 50;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final n = slots.length;
    final k = series.length;
    final values = <List<num?>>[
      for (final s in slots) <num?>[for (final sp in series) sp.valueOf(s)],
    ];
    num maxV = 0, minV = 0;
    for (final row in values) {
      for (final v in row) {
        if (v == null) continue;
        if (v > maxV) maxV = v;
        if (v < minV) minV = v;
      }
    }
    final step = niceStep(maxV - minV == 0 ? 1 : maxV - minV);
    var maxY = maxV <= 0 ? 0.0 : (maxV / step).ceil() * step;
    final minY = minV >= 0 ? 0.0 : (minV / step).floor() * step;
    if (maxY <= minY) maxY = minY + step;

    return LayoutBuilder(
      builder: (context, c) {
        final avail = c.maxWidth;
        final minGroup = k * 6.0 + (k - 1) * 2 + 8;
        final scroll = n * minGroup > avail - leftReserved;
        final chartW = scroll ? n * minGroup + leftReserved : avail;
        final groupW = (chartW - leftReserved) / math.max(n, 1);
        final rodW = ((groupW * 0.72 - (k - 1) * 2) / k).clamp(4.0, 22.0);
        final every = math.max(1, (n / ((chartW - leftReserved) / 52)).ceil());
        final textStyle = TextStyle(fontSize: 10.5, color: p.sub);

        final data = BarChartData(
          alignment: BarChartAlignment.spaceAround,
          maxY: maxY,
          minY: minY,
          borderData: FlBorderData(show: false),
          gridData: FlGridData(
            drawVerticalLine: false,
            horizontalInterval: step,
            getDrawingHorizontalLine: (v) => FlLine(
              color: v == 0 ? p.muted : p.line,
              strokeWidth: v == 0 ? 1 : 0.8,
              dashArray: v == 0 ? null : <int>[3, 3],
            ),
          ),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: leftReserved,
                interval: step,
                getTitlesWidget: (v, meta) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    compactSom(v),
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
                reservedSize: 24,
                interval: 1,
                getTitlesWidget: (v, meta) {
                  final i = v.round();
                  if (i < 0 || i >= n || i % every != 0) {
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
          barTouchData: BarTouchData(
            // Нажимается вся колонка от нуля до верха оси, а не только
            // столбец: в столбец высотой в три точки иначе не попасть.
            allowTouchBarBackDraw: true,
            touchExtraThreshold: const EdgeInsets.symmetric(horizontal: 3),
            mouseCursorResolver: (event, response) => response?.spot == null
                ? MouseCursor.defer
                : SystemMouseCursors.click,
            touchCallback: (event, response) {
              final spot = response?.spot;
              if (event is! FlTapUpEvent || spot == null) return;
              final i = spot.touchedBarGroupIndex;
              final j = spot.touchedRodDataIndex;
              if (i < 0 || i >= n || j < 0 || j >= k) return;
              if (values[i][j] == null) return;
              onTap(i, j);
            },
            touchTooltipData: BarTouchTooltipData(
              getTooltipColor: (_) => p.tooltipBg,
              fitInsideHorizontally: true,
              fitInsideVertically: true,
              maxContentWidth: 220,
              tooltipBorderRadius: BorderRadius.circular(8),
              tooltipPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              getTooltipItem: (g, gi, rod, ri) {
                if (gi >= n || ri >= k) return null;
                final v = values[gi][ri];
                if (v == null) return null;
                final s = slots[gi];
                final when = series[ri].previous
                    ? (s.previous?.label ?? '')
                    : s.current.label;
                return BarTooltipItem(
                  '$when\n',
                  TextStyle(color: p.tooltipFg, fontSize: 11.5),
                  textAlign: TextAlign.left,
                  children: <TextSpan>[
                    TextSpan(
                      text: '${series[ri].label}: ${financeMoney(v)}',
                      style: TextStyle(
                        color: p.tooltipFg,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          barGroups: <BarChartGroupData>[
            for (var i = 0; i < n; i++)
              BarChartGroupData(
                x: i,
                barsSpace: 2,
                barRods: <BarChartRodData>[
                  for (var j = 0; j < k; j++)
                    BarChartRodData(
                      fromY: 0,
                      toY: (values[i][j] ?? 0).toDouble(),
                      width: rodW,
                      color: values[i][j] == null
                          ? Colors.transparent
                          : series[j].color,
                      borderRadius: (values[i][j] ?? 0) >= 0
                          ? const BorderRadius.vertical(top: Radius.circular(3))
                          : const BorderRadius.vertical(
                              bottom: Radius.circular(3),
                            ),
                      backDrawRodData: BackgroundBarChartRodData(
                        fromY: 0,
                        toY: maxY,
                      ),
                    ),
                ],
              ),
          ],
        );
        final chart = SizedBox(
          width: chartW,
          height: height,
          child: BarChart(data, duration: const Duration(milliseconds: 200)),
        );
        if (!scroll) return chart;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          reverse: true,
          child: chart,
        );
      },
    );
  }
}

/// Таблица вместо графика: те же точки и те же значения, строка нажимается
/// и открывает ту же расшифровку, что и столбец первого ряда.
class TimeTable extends StatelessWidget {
  const TimeTable({
    super.key,
    required this.slots,
    required this.series,
    required this.onTap,
    this.format = financeMoney,
  });

  final List<TimeSlot> slots;
  final List<BarSeriesSpec> series;
  final void Function(int slot) onTap;
  final String Function(num? v) format;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: slots.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: p.line),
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
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: p.ink,
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final sp in series)
                        Text(
                          '${sp.label}: ${format(sp.valueOf(s))}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: p.ink,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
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
  Widget build(BuildContext context) => SegmentedButton<LedgerGroup>(
    showSelectedIcon: false,
    style: SegmentedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    ),
    segments: <ButtonSegment<LedgerGroup>>[
      for (final g in kTimeGroupLabels.keys)
        ButtonSegment<LedgerGroup>(value: g, label: Text(kTimeGroupLabels[g]!)),
    ],
    selected: <LedgerGroup>{value},
    onSelectionChanged: (s) => onChanged(s.first),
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

// ─────────────────────────────────────────────────────────────────────────────
// (а) Поступления / начисления
// ─────────────────────────────────────────────────────────────────────────────

/// Поступления или начисления по времени с наложением прошлого периода.
class RevenueTimeCard extends StatefulWidget {
  const RevenueTimeCard({
    super.key,
    required this.current,
    required this.previous,
    required this.periodLabel,
    required this.previousLabel,
  });

  final FinanceLedger current;

  /// `null` — сравнение выключено или прошлый период не загружен.
  final FinanceLedger? previous;
  final String periodLabel;
  final String previousLabel;

  @override
  State<RevenueTimeCard> createState() => _RevenueTimeCardState();
}

class _RevenueTimeCardState extends State<RevenueTimeCard>
    with _TimeCardState<RevenueTimeCard> {
  bool _accrued = false;

  @override
  FinanceLedger get ledgerOf => widget.current;

  @override
  void didUpdateWidget(RevenueTimeCard old) {
    super.didUpdateWidget(old);
    resetIfRangeChanged(old.current);
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final g = group;
    final slots = alignTimeSlots(widget.current, widget.previous, g);
    num? cur(TimeSlot s) => _accrued ? s.current.accrued : s.current.received;
    num? prev(TimeSlot s) =>
        _accrued ? s.previous?.accrued : s.previous?.received;
    final label = _accrued ? 'Начислено' : 'Поступило';
    final keep = _accrued ? opAccrual : opIncome;
    final sections = _accrued
        ? const <String>{kSecPayments, kSecInvoices}
        : const <String>{kSecPayments};
    final series = <BarSeriesSpec>[
      BarSeriesSpec(
        label: label,
        color: _accrued ? p.accrued : p.income,
        valueOf: cur,
      ),
      if (widget.previous != null)
        BarSeriesSpec(
          label: 'Прошлый период',
          color: p.previous,
          valueOf: prev,
          previous: true,
        ),
    ];

    void open(int i, int j) {
      final s = slots[i];
      if (j == 0) {
        showOperations(
          context,
          filterDrill(
            widget.current.drill(g, s.current.key),
            keep,
            title: '$label · ${s.current.label}',
          ),
          subtitle: widget.periodLabel,
        );
        return;
      }
      final pb = s.previous;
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
    return OverviewCard(
      key: const ValueKey<String>('chart-revenue'),
      title: 'Поступления и начисления',
      subtitle: '${_stepCaption(g)}, сом · нажмите столбец — операции',
      actions: actions(),
      footer: problem == null
          ? timeChartFooter(
              timeChartPartial(widget.current, sections),
              widget.previous == null ? null : unmatchedSlotsNote(slots),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              segments: const <ButtonSegment<bool>>[
                ButtonSegment<bool>(value: false, label: Text('Поступило')),
                ButtonSegment<bool>(value: true, label: Text('Начислено')),
              ],
              selected: <bool>{_accrued},
              onSelectionChanged: (s) => setState(() => _accrued = s.first),
            ),
          ),
          const SizedBox(height: 10),
          if (problem != null)
            problem
          else ...[
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                LegendItem(
                  color: series.first.color,
                  label: '$label · ${widget.periodLabel}',
                ),
                if (widget.previous != null)
                  LegendItem(
                    color: p.previous,
                    label: 'прошлый период · ${widget.previousLabel}',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (table)
              TimeTable(slots: slots, series: series, onTap: (i) => open(i, 0))
            else
              OverviewBarChart(
                slots: slots,
                group: g,
                series: series,
                onTap: open,
              ),
          ],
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
  });

  final FinanceLedger current;
  final String periodLabel;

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
    final p = FinancePalette.of(context);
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
    return OverviewCard(
      key: const ValueKey<String>('chart-flow'),
      title: 'Доходы, расходы и результат',
      subtitle:
          '${_stepCaption(g)}, сом · результат = чистые поступления − расходы',
      actions: actions(),
      footer: problem == null
          ? timeChartPartial(widget.current, sections)
          : null,
      child:
          problem ??
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  for (final s in series)
                    LegendItem(color: s.color, label: s.label),
                ],
              ),
              const SizedBox(height: 8),
              if (table)
                TimeTable(
                  slots: slots,
                  series: series,
                  onTap: (i) => open(i, 2),
                )
              else
                OverviewBarChart(
                  slots: slots,
                  group: g,
                  series: series,
                  onTap: open,
                ),
            ],
          ),
    );
  }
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
    final p = FinancePalette.of(context);
    final g = group;
    final slots = alignTimeSlots(widget.current, widget.previous, g);
    const sections = <String>{kSecPayments, kSecVisits};
    final series = <BarSeriesSpec>[
      BarSeriesSpec(
        label: 'Пациентов',
        color: p.patients,
        valueOf: (s) => s.current.patients,
      ),
      if (widget.previous != null)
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
      subtitle: '${_stepCaption(g)} · уникальные пациенты в точке',
      actions: actions(),
      footer: problem == null
          ? timeChartFooter(
              timeChartPartial(widget.current, sections),
              widget.previous == null ? null : unmatchedSlotsNote(slots),
            )
          : null,
      child:
          problem ??
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  LegendItem(
                    color: p.patients,
                    label: 'Пациентов · ${widget.periodLabel}',
                    line: true,
                  ),
                  if (widget.previous != null)
                    LegendItem(
                      color: p.previous,
                      label: 'прошлый период · ${widget.previousLabel}',
                      line: true,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (table)
                TimeTable(
                  slots: slots,
                  series: series,
                  onTap: open,
                  format: count,
                )
              else
                _PatientsLine(
                  slots: slots,
                  group: g,
                  showPrevious: widget.previous != null,
                  onTap: open,
                ),
            ],
          ),
    );
  }
}

class _PatientsLine extends StatelessWidget {
  const _PatientsLine({
    required this.slots,
    required this.group,
    required this.showPrevious,
    required this.onTap,
  });

  final List<TimeSlot> slots;
  final LedgerGroup group;
  final bool showPrevious;
  final void Function(int slot, {bool previous}) onTap;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final n = slots.length;
    num maxV = 0;
    for (final s in slots) {
      maxV = math.max(maxV, s.current.patients ?? 0);
      if (showPrevious) maxV = math.max(maxV, s.previous?.patients ?? 0);
    }
    final step = math.max(1.0, niceStep(maxV == 0 ? 1 : maxV)).ceilToDouble();
    final maxY = math.max(step, (maxV / step).ceil() * step);
    final textStyle = TextStyle(fontSize: 10.5, color: p.sub);
    return LayoutBuilder(
      builder: (context, c) {
        final every = math.max(1, (n / ((c.maxWidth - 40) / 52)).ceil());
        final current = <FlSpot>[
          for (var i = 0; i < n; i++)
            FlSpot(i.toDouble(), (slots[i].current.patients ?? 0).toDouble()),
        ];
        final previous = <FlSpot>[
          for (var i = 0; i < n; i++)
            if (slots[i].previous?.patients != null)
              FlSpot(i.toDouble(), slots[i].previous!.patients!.toDouble()),
        ];
        final bars = <LineChartBarData>[
          LineChartBarData(
            spots: current,
            color: p.patients,
            barWidth: 2,
            isStrokeCapRound: true,
            dotData: FlDotData(show: n <= 45),
            belowBarData: BarAreaData(
              show: true,
              color: p.patients.withValues(alpha: 0.08),
            ),
          ),
          if (showPrevious && previous.isNotEmpty)
            LineChartBarData(
              spots: previous,
              color: p.previous,
              barWidth: 2,
              dashArray: const <int>[5, 4],
              dotData: const FlDotData(show: false),
            ),
        ];
        return SizedBox(
          height: 200,
          child: LineChart(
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
                getDrawingHorizontalLine: (v) => FlLine(
                  color: v == 0 ? p.muted : p.line,
                  strokeWidth: v == 0 ? 1 : 0.8,
                  dashArray: v == 0 ? null : <int>[3, 3],
                ),
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 36,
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
                    reservedSize: 24,
                    interval: 1,
                    getTitlesWidget: (v, meta) {
                      if (v != v.roundToDouble()) {
                        return const SizedBox.shrink();
                      }
                      final i = v.round();
                      if (i < 0 || i >= n || i % every != 0) {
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
                        TextStyle(
                          color: p.tooltipFg,
                          fontSize: 11.5,
                          fontWeight: s.barIndex == 0
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
              lineBarsData: bars,
            ),
          ),
        );
      },
    );
  }
}
