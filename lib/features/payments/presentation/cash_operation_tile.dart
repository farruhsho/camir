import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../finance/domain/ledger_operation.dart';
import 'cash_ui_logic.dart';
import 'receipt_print.dart';

/// Знак операции для КАССЫ: в ящик/в доход (+), из ящика/из дохода (−),
/// счёт в долг — без знака (денег не было).
int cashOperationSign(LedgerOperation op) => switch (op.type) {
  LedgerOpType.sale ||
  LedgerOpType.debtPayment ||
  LedgerOpType.deposit ||
  LedgerOpType.correctionIn => 1,
  LedgerOpType.refund ||
  LedgerOpType.expense ||
  LedgerOpType.withdrawal ||
  LedgerOpType.correctionOut => -1,
  LedgerOpType.invoice => 0,
};

/// Подпись «кто» по uid: имя, если известно, иначе хвост id — не сырой uid.
String cashStaffName(String? uid, Map<String, String> names) {
  if (uid == null || uid.isEmpty) return '—';
  final n = names[uid];
  if (n != null && n.trim().isNotEmpty) return n;
  final tail = uid.length <= 4 ? uid : uid.substring(uid.length - 4);
  return 'Сотрудник без имени · $tail';
}

String _hm(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)} ${two(l.hour)}:${two(l.minute)}';
}

/// Одна операция кассы/смены: тип, время, о чём, сумма со знаком.
///
/// Погашенная — перечёркнута, с причиной: она видна, но в суммах не
/// участвует (принцип проекта). Операция «без смены» и старой схемы —
/// с пометкой: в отчётах они читаются иначе.
///
/// У оплаты — «Печать чека», у возврата — «Печать чека возврата»: повторная
/// печать нужна там, где кассир видит операцию, — в Кассе, в карточке смены
/// и в истории. Раньше чек существовал только на экране сразу после оплаты.
class CashOperationTile extends StatelessWidget {
  const CashOperationTile({
    super.key,
    required this.op,
    this.names = const <String, String>{},
    this.action,
    this.showReceipt = true,
  });

  final LedgerOperation op;
  final Map<String, String> names;

  /// Кнопка действия (например, «Сторно»).
  final Widget? action;

  /// Показывать кнопку печати чека у оплат и возвратов.
  final bool showReceipt;

  @override
  Widget build(BuildContext context) {
    final sign = cashOperationSign(op);
    final (Color fg, Color bg) = switch (sign) {
      1 => (AppColors.green, AppColors.greenBg),
      -1 => (AppColors.red, AppColors.redBg),
      _ => (AppColors.blue, AppColors.blueBg),
    };
    final what = <String>[
      if ((op.patientName ?? '').isNotEmpty) op.patientName!,
      if ((op.category ?? '').isNotEmpty) op.category!,
      if ((op.note ?? '').isNotEmpty) op.note!,
    ].join(' · ');
    final amount = op.effectiveAmount;
    final reprint = showReceipt ? receiptPrintFor(op) : null;
    final amountText = sign > 0
        ? '+${cashMoney(amount)}'
        : sign < 0
        ? '−${cashMoney(amount)}'
        : cashMoney(amount);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border.all(color: AppColors.line),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _tag(op.typeLabel, fg, bg),
                      Text(
                        _hm(op.at),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.sub,
                        ),
                      ),
                      if (op.voided)
                        _tag('погашено', AppColors.sub, AppColors.line2),
                      if (op.isOverride)
                        _tag('без смены', AppColors.amber, AppColors.amberBg),
                      if (op.legacy)
                        _tag('старая схема', AppColors.sub, AppColors.line2),
                      if (op.shiftInferred)
                        _tag(
                          'к смене по времени',
                          AppColors.sub,
                          AppColors.line2,
                        ),
                    ],
                  ),
                  if (what.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      what,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.ink,
                        decoration: op.voided
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ],
                  if (op.voided && (op.voidReason ?? '').isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        'Сторно: ${op.voidReason}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ),
                  if (op.by != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        cashStaffName(op.by, names),
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  if (reprint != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: ReceiptPrintButton(
                        key: Key('cash-op-receipt-${op.docId}'),
                        label: op.type == LedgerOpType.refund
                            ? 'Печать чека возврата'
                            : 'Печать чека',
                        onPrint: reprint,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amountText,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: op.voided ? AppColors.muted : fg,
                    decoration: op.voided ? TextDecoration.lineThrough : null,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  op.methodLabel,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
                ?action,
              ],
            ),
          ],
        ),
      ),
    );
  }

  static Widget _tag(String label, Color fg, Color bg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
    ),
  );
}
