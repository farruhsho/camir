import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../finance/domain/shift_report.dart';
import 'cash_ui_logic.dart';

/// Полный отчёт смены на экране — те же строки, что в PDF и Excel
/// (`shiftReportRows`): кассир видит в окне закрытия ровно то, что потом
/// напечатается и сохранится снимком.
class ShiftReportTable extends StatelessWidget {
  const ShiftReportTable({
    super.key,
    required this.report,
    this.hasShift = true,
    this.dense = false,
  });

  final ShiftReport report;

  /// `false` — дневной срез без смены (нет остатка на начало).
  final bool hasShift;

  /// Компактно (в диалоге закрытия).
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final rows = shiftReportRows(report, hasShift: hasShift);
    final pad = dense ? 3.0 : 5.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) _row(rows[i], pad, first: i == 0),
      ],
    );
  }

  Widget _row(CashReportRow r, double pad, {required bool first}) {
    switch (r.kind) {
      case CashReportRowKind.section:
        return Padding(
          padding: EdgeInsets.only(top: first ? 0 : 14, bottom: 4),
          child: Text(
            r.label,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: AppColors.tealDark,
            ),
          ),
        );
      case CashReportRowKind.highlight:
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: pad + 3),
          decoration: BoxDecoration(
            color: AppColors.tealBg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: _line(r, strong: true, color: AppColors.tealDark),
        );
      case CashReportRowKind.subtotal:
        return Container(
          padding: EdgeInsets.symmetric(vertical: pad),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: _line(r, strong: true),
        );
      case CashReportRowKind.item:
        return Padding(
          padding: EdgeInsets.symmetric(vertical: pad),
          child: _line(r),
        );
    }
  }

  Widget _line(CashReportRow r, {bool strong = false, Color? color}) {
    final count = cashReportCountText(r);
    final muted = r.value != null && r.value!.abs() < 0.005 && !strong;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (r.indent) const SizedBox(width: 14),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: r.label),
                if (count != null)
                  TextSpan(
                    text: ' · $count',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
              ],
            ),
            style: TextStyle(
              fontSize: 13,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
              color: color ?? (strong ? AppColors.ink : AppColors.sub),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            cashReportValueText(r),
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              color: color ?? (muted ? AppColors.muted : AppColors.ink),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
