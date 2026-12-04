import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../analyses/domain/trend.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../payments/presentation/cash_ui_logic.dart' show ruPlural;

/// Карточка «Динамика показателей» в карте пациента.
///
/// Для хронического пациента с гепатитом динамика LSM, вирусной нагрузки и
/// трансаминаз за годы наблюдения — главный клинический артефакт визита. До сих
/// пор врач собирал её глазами по плоскому списку записей, хотя все данные и
/// индексы для графика уже были.
///
/// Показываются только ряды минимум с ДВУМЯ точками: одна точка — это не
/// динамика, и рисовать её графиком значит создавать видимость наблюдения там,
/// где его ещё нет.
class PatientTrendCard extends StatefulWidget {
  const PatientTrendCard({
    super.key,
    required this.series,
    this.unapprovedLeftOut = 0,
  });

  final List<TrendSeries> series;

  /// Сколько НЕ утверждённых результатов лаборатории в график не вошло
  /// (ревью фазы 3: до утверждения значение не считается). Не ноль —
  /// сказано строкой под графиком: молча пропавшая свежая точка читалась
  /// бы как «новых анализов не было».
  final int unapprovedLeftOut;

  @override
  State<PatientTrendCard> createState() => _PatientTrendCardState();
}

class _PatientTrendCardState extends State<PatientTrendCard> {
  late String _code = _withDynamics.first.code;

  List<TrendSeries> get _withDynamics =>
      widget.series.where((s) => s.hasDynamics).toList();

  @override
  Widget build(BuildContext context) {
    final available = _withDynamics;
    if (available.isEmpty) return const SizedBox.shrink();

    final current = available.firstWhere(
      (s) => s.code == _code,
      orElse: () => available.first,
    );

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.show_chart, size: 20, color: AppColors.accent),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Динамика показателей',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              ),
              Text(
                '${current.points.length} измерений',
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Переключатель рядов: профильные показатели центра идут первыми
          // (порядок задаёт buildTrendSeries).
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final s in available)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(s.name),
                      selected: s.code == current.code,
                      onSelected: (_) => setState(() => _code = s.code),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _summary(current),
          const SizedBox(height: 12),
          SizedBox(height: 200, child: _chart(current)),
          const SizedBox(height: 8),
          Text(
            '${_dmy(current.points.first.dateIso)} — '
            '${_dmy(current.points.last.dateIso)}',
            style: const TextStyle(fontSize: 11, color: AppColors.sub),
          ),
          if (widget.unapprovedLeftOut > 0) ...[
            const SizedBox(height: 6),
            Text(
              trendUnapprovedLeftOutText(widget.unapprovedLeftOut),
              key: const ValueKey('trend_unapproved_left_out'),
              style: const TextStyle(fontSize: 11.5, color: AppColors.amber),
            ),
          ],
        ],
      ),
    );
  }

  Widget _summary(TrendSeries s) {
    final last = s.last!;
    final unit = s.unit == null ? '' : ' ${s.unit}';
    // Рост показателя не всегда «плохо» (тромбоциты, альбумин), поэтому цвет
    // берём от ФЛАГА последнего измерения, а не от направления изменения.
    final (Color fg, Color bg) = switch (last.flag) {
      kFlagCriticalLow || kFlagCriticalHigh => (AppColors.red, AppColors.redBg),
      kFlagLow || kFlagHigh => (AppColors.amber, AppColors.amberBg),
      kFlagNormal => (AppColors.green, AppColors.greenBg),
      _ => (AppColors.sub, AppColors.line2),
    };

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            'Последнее: ${last.value}$unit'
            '${last.flag == null || last.flag == kFlagNormal ? '' : ' · ${kFlagLabels[last.flag]}'}',
            style: TextStyle(
              fontSize: 12,
              color: fg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (s.deltaLabel.isNotEmpty)
          Pill(label: 'К предыдущему: ${s.deltaLabel}'),
      ],
    );
  }

  Widget _chart(TrendSeries s) {
    final spots = <FlSpot>[
      for (var i = 0; i < s.points.length; i++)
        FlSpot(i.toDouble(), s.points[i].value.toDouble()),
    ];
    final minV = s.minValue.toDouble();
    final maxV = s.maxValue.toDouble();
    // Плоский ряд (все значения равны) дал бы нулевую высоту графика —
    // раздвигаем границы искусственно.
    final pad = (maxV - minV).abs() < 0.0001
        ? (maxV.abs() * 0.1 + 1)
        : (maxV - minV) * 0.15;

    return LineChart(
      LineChartData(
        minY: minV - pad,
        maxY: maxV + pad,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          getDrawingHorizontalLine: (_) =>
              const FlLine(color: AppColors.line2, strokeWidth: 1),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          leftTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: true, reservedSize: 42),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 30,
              interval: 1,
              getTitlesWidget: (value, meta) {
                final i = value.round();
                if (i < 0 || i >= s.points.length) return const SizedBox();
                // На плотном ряду подписываем не каждую точку, иначе даты
                // сливаются в кашу.
                final step = (s.points.length / 5).ceil();
                if (i % step != 0 && i != s.points.length - 1) {
                  return const SizedBox();
                }
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _shortDate(s.points[i].dateIso),
                    style: const TextStyle(fontSize: 9, color: AppColors.sub),
                  ),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (_) => AppColors.tealDark,
            getTooltipItems: (items) => [
              for (final it in items)
                LineTooltipItem(
                  '${_dmy(s.points[it.x.round()].dateIso)}\n'
                  '${s.points[it.x.round()].value}${s.unit == null ? '' : ' ${s.unit}'}',
                  const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: false,
            color: AppColors.accent,
            barWidth: 2,
            dotData: FlDotData(
              show: true,
              getDotPainter: (spot, _, _, _) {
                final p = s.points[spot.x.round()];
                final color = switch (p.flag) {
                  kFlagCriticalLow || kFlagCriticalHigh => AppColors.red,
                  kFlagLow || kFlagHigh => AppColors.amber,
                  _ => AppColors.accent,
                };
                return FlDotCirclePainter(
                  radius: 3.5,
                  color: color,
                  strokeWidth: 0,
                );
              },
            ),
            belowBarData: BarAreaData(
              show: true,
              color: AppColors.tealBg.withValues(alpha: 0.55),
            ),
          ),
        ],
      ),
    );
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }

  /// «08.26» — компактная подпись оси (день не нужен, важен месяц и год).
  static String _shortDate(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(2)}.${m.group(1)!.substring(2)}';
  }
}

/// Подпись под графиком: столько не утверждённых результатов лаборатории
/// в него не вошло.
String trendUnapprovedLeftOutText(int n) =>
    'Не утверждены и в график не вошли: $n '
    '${ruPlural(n, 'результат', 'результата', 'результатов')} лаборатории — '
    'они появятся после утверждения.';
