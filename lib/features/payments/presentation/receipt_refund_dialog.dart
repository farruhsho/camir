import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../finance/domain/payment_refund.dart';
import '../domain/payment.dart';
import 'cash_ui_logic.dart';
import 'receipt_print.dart';

/// Окно «Возврат оформлен» с предложением напечатать чек возврата.
///
/// ЗАЧЕМ. Возврат раньше заканчивался всплывашкой «Возврат оформлен», и
/// пациент уходил с деньгами, но без бумаги о возврате. Печать здесь —
/// главное действие (Enter), «Закрыть» — без печати: возвраты редки, и
/// одно лишнее окно на них дешевле, чем спор о возврате без документа.
Future<void> showRefundDoneDialog(
  BuildContext context,
  Payment payment,
  PaymentRefund refund,
) => showDialog<void>(
  context: context,
  builder: (_) => _RefundDoneDialog(payment: payment, refund: refund),
);

class _RefundDoneDialog extends StatefulWidget {
  const _RefundDoneDialog({required this.payment, required this.refund});

  final Payment payment;
  final PaymentRefund refund;

  @override
  State<_RefundDoneDialog> createState() => _RefundDoneDialogState();
}

class _RefundDoneDialogState extends State<_RefundDoneDialog> {
  bool _printing = false;
  ReceiptPrintResult? _result;

  Future<void> _print() async {
    if (_printing) return;
    setState(() => _printing = true);
    final r = await printFreshRefundReceipt(
      receiptContainer(context),
      widget.payment,
      widget.refund,
    );
    if (!mounted) return;
    setState(() {
      _printing = false;
      _result = r;
    });
  }

  void _primary() {
    if (_printing) return;
    if (_result?.sent ?? false) {
      Navigator.pop(context);
    } else {
      _print();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final sent = r?.sent ?? false;
    final name = widget.payment.patientName.trim();
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter): _primary,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _primary,
      },
      child: Focus(
        autofocus: true,
        child: AlertDialog(
          title: const Text('Возврат оформлен'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Вернули ${cashMoney(widget.refund.amount)}'
                  '${name.isEmpty ? '' : ' · $name'}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Напечатайте пациенту чек возврата.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
                if (_printing) ...[
                  const SizedBox(height: 10),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                if (r != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    r.message,
                    key: const Key('refund-receipt-status'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: r.status == ReceiptPrintStatus.failed
                          ? AppColors.red
                          : (sent ? AppColors.green : AppColors.amber),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: sent
              ? [
                  TextButton.icon(
                    onPressed: _printing ? null : _print,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('Печать ещё раз'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Готово'),
                  ),
                ]
              : [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Закрыть'),
                  ),
                  FilledButton.icon(
                    key: const Key('refund-receipt-print'),
                    onPressed: _printing ? null : _print,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('Печать чека возврата'),
                  ),
                ],
        ),
      ),
    );
  }
}
