/// Возврат платежа — одно действие для кассы, карточки смены и истории
/// кассы.
///
/// ЗАЧЕМ ОТДЕЛЬНО. Возврат был только у списка платежей текущей смены
/// (приватная функция экрана кассы): пациент, пришедший за деньгами на
/// следующий день, оставался ни с чем — у платежа прошлой смены кнопки не
/// было нигде. Теперь окно одно (`CashRefundDialog`), решение «можно ли» —
/// одно (`refundAccess` в `cash_ui_logic.dart`), а деньги всегда выдаются из
/// ТЕКУЩЕЙ открытой смены (это решает `RefundsRepository.refund` через замок
/// кассы) или исключением «без смены» с причиной.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../finance/domain/payment_refund.dart';
import '../data/refunds_repository.dart';
import '../domain/payment.dart';
import 'cash_dialogs.dart';
import 'cash_ui_logic.dart';
import 'receipt_refund_dialog.dart';

/// Окно возврата платежа [p] по решению [access] (см. `refundAccess`).
///
/// Идентификатор попытки — один на окно: повтор после сбоя связи не
/// создаёт второй возврат. Платёж и прежние возвраты окно перечитывает с
/// сервера, поэтому уже возвращённое (в том числе частично и с другого
/// устройства минуту назад) в лимит не попадёт.
///
/// После оформления — окно «Возврат оформлен» с печатью чека возврата
/// (раньше — только всплывашка, и пациент уходил без бумаги о возврате).
///
/// Возвращает оформленный возврат или `null` (отмена, кнопка неактивна).
Future<PaymentRefund?> startCashRefund(
  BuildContext context,
  WidgetRef ref,
  Payment p,
  RefundAccess access,
) async {
  if (!access.enabled) return null;
  final repo = ref.read(refundsRepositoryProvider);
  final refundId = repo.newRefundId();
  final done = await showDialog<PaymentRefund>(
    context: context,
    builder: (_) => CashRefundDialog(
      needsOverride: access.needsOverride,
      note: access.note,
      load: () => repo.refundable(p.id),
      onRefund: (payment, amounts, reason, override) => repo.refund(
        payment: payment,
        amounts: amounts,
        reason: reason,
        overrideReason: override,
        refundId: refundId,
      ),
    ),
  );
  if (done != null && context.mounted) {
    await showRefundDoneDialog(context, p, done);
  }
  return done;
}

/// Кнопка «Возврат» у платежа в карточке смены и в истории кассы.
///
/// Неактивная — с объяснением во всплывающей подсказке (и оно же написано
/// плашкой над списком: на телефоне подсказку видно только долгим
/// нажатием). Частично возвращённый платёж — с подписью «возвращено N из
/// M», чтобы кассир видел, что часть денег уже ушла.
class CashRefundButton extends StatelessWidget {
  const CashRefundButton({
    super.key,
    required this.payment,
    required this.access,
    required this.onPressed,
  });

  final Payment payment;
  final RefundAccess access;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (!access.visible) return const SizedBox.shrink();
    final progress = payment.isPartiallyRefunded
        ? refundProgressLabel(payment)
        : null;
    final button = TextButton(
      key: Key('cash-refund-open-${payment.id}'),
      onPressed: access.enabled ? onPressed : null,
      style: TextButton.styleFrom(
        foregroundColor: AppColors.red,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 6),
      ),
      child: const Text('Возврат'),
    );
    // Ширина ограничена: кнопка стоит в правой колонке строки операции под
    // суммой, и подпись «возвращено N из M» без предела растягивала колонку
    // за край экрана телефона.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (progress != null)
            Text(
              progress,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 11, color: AppColors.amber),
            ),
          if (access.enabled || access.note == null)
            button
          else
            Tooltip(message: access.note, child: button),
        ],
      ),
    );
  }
}
