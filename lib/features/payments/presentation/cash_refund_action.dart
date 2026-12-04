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

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/server_ack.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart' show currentClinicProvider;
import '../../finance/domain/payment_refund.dart';
import '../../orders/data/orders_repository.dart';
import '../../reception/domain/reception_lines.dart' show labReceptionEnabled;
import '../application/refund_orders.dart';
import '../data/refunds_repository.dart';
import '../domain/payment.dart';
import '../domain/refund_lines.dart';
import 'cash_dialogs.dart';
import 'cash_ui_logic.dart';
import 'receipt_refund_dialog.dart';

/// Возврат по строкам (K1) в окне возврата платежа [p]: платёж из
/// нескольких строк и клиника СЕССИИ с `lab_reception` (закрыто, пока
/// документ клиники неизвестен или чужой). У «Цадмир (основная)» окно
/// возврата — прежнее, только суммой.
bool lineRefundOn(WidgetRef ref, Payment p) =>
    lineRefundApplies(p) &&
    labReceptionEnabled(
      clinic: ref.read(currentClinicProvider).valueOrNull,
      sessionClinicId: ClinicScope.current,
      moduleOn: ref.read(moduleOnProvider(kModLabReception)),
    );

/// Пояснение окна возврата платежа [p]: решение [access] и — у оплаты
/// ЧАСТИ посещения (K2) — что возврат не гасит долг по счёту остатка.
///
/// Правила возврата счёт остатка не трогают (возврат — по платежу), и без
/// этих слов кассир вернул бы часть, считая, что «всё отменено», а долг
/// остался бы висеть в «Долгах» на пациенте. У «Цадмир» оплат части нет —
/// пояснение прежнее.
String? refundDialogNote(RefundAccess access, Payment p) {
  if (!p.leftVisitDebt) return access.note;
  final debt =
      'Это оплата ЧАСТИ посещения (${p.note}). Возврат этой оплаты долг по '
      'счёту остатка НЕ гасит: если остаток платить не будут, счёт '
      'аннулируют в «Долгах».';
  final base = access.note;
  return base == null ? debt : '$base\n$debt';
}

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
  final byLines = lineRefundOn(ref, p);
  // Строки, возвращённые этим окном (K1) — для шага с назначениями.
  List<RefundLine>? refunded;
  String? refundReason;
  final done = await showDialog<PaymentRefund>(
    context: context,
    builder: (_) => CashRefundDialog(
      needsOverride: access.needsOverride,
      note: refundDialogNote(access, p),
      load: () => repo.refundable(p.id),
      onRefund: (payment, amounts, reason, override) => repo.refund(
        payment: payment,
        amounts: amounts,
        reason: reason,
        overrideReason: override,
        refundId: refundId,
      ),
      loadLines: byLines ? () => repo.refundedLines(p.id) : null,
      onRefundLines: byLines
          ? (payment, amounts, reason, override, lines) async {
              final PaymentRefund r;
              try {
                r = await repo.refund(
                  payment: payment,
                  amounts: amounts,
                  reason: reason,
                  overrideReason: override,
                  refundId: refundId,
                  lines: lines,
                );
              } on WriteNotConfirmed catch (e) {
                // Возврат в очереди без связи — назначения следующей
                // записью сейчас не отменить: говорим это в том же окне.
                throw _RefundQueuedOrdersKept(e.what, lines);
              }
              refunded = lines;
              refundReason = reason;
              return r;
            }
          : null,
    ),
  );
  // Назначения возвращённых строк отменяются СРАЗУ после подтверждения
  // возврата, ещё до окна «Возврат оформлен»: каждая секунда — шанс, что
  // лаборатория возьмёт материал по оплате, которой больше нет. Раньше шаг
  // шёл после окна чека и только при живом экране: закрыли раздел, пока
  // окно открыто, — отмена молча не выполнялась вовсе. Теперь всё нужное
  // берётся здесь, а окно итога — только если экран ещё открыт.
  final lines = refunded;
  final cancels = done != null && lines != null
      ? _cancelRefundedOrders(
          ref,
          p,
          done.id,
          lines,
          refundReason ?? done.reason,
        )
      : null;
  if (done != null && context.mounted) {
    await showRefundDoneDialog(context, p, done);
  }
  if (cancels != null) {
    final outcome = await cancels;
    if (context.mounted) await _showOrdersOutcome(context, outcome);
  }
  return done;
}

/// После возврата строк посещения — назначения лаборатории этих строк (см.
/// [cancelOrdersAfterRefund]). Деньги уже возвращены: любой сбой здесь
/// возврат не отменяет, а говорит, что сообщить лаборатории.
Future<RefundOrdersOutcome?> _cancelRefundedOrders(
  WidgetRef ref,
  Payment p,
  String refundId,
  List<RefundLine> lines,
  String reason,
) {
  final user = ref.read(authControllerProvider).user;
  final orders = ref.read(ordersRepositoryProvider);
  final refunds = ref.read(refundsRepositoryProvider);
  return cancelOrdersAfterRefund(
    payment: p,
    refundId: refundId,
    lines: lines,
    refundReason: reason,
    ordersOn: ref.read(moduleOnProvider(kModOrders)),
    canRead: user?.can('orders.read') ?? false,
    listForVisit: orders.listForVisit,
    cancelBatch: (rid, r, cancels) => refunds.cancelOrdersForRefund(
      refundId: rid,
      reason: r,
      cancels: cancels,
    ),
  );
}

/// Итог отмены назначений — словами, для кассира и лаборатории.
Future<void> _showOrdersOutcome(
  BuildContext context,
  RefundOrdersOutcome? outcome,
) async {
  // Назначений по строкам нет и сказать нечего (клиника без
  // «Лабораторного процесса», услуги без анализов) — окна нет.
  if (outcome == null || !context.mounted) return;
  if (outcome.plan.isEmpty && outcome.blocked == null) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Назначения лаборатории'),
      content: SizedBox(
        width: 420,
        child: CashNote(
          key: const Key('refund-orders-outcome'),
          text: outcome.text,
          tone: outcome.clean ? CashTone.success : CashTone.warning,
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Понятно'),
        ),
      ],
    ),
  );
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

/// Возврат по строкам ушёл в очередь без связи: к обычному «не проводите
/// повторно» — что назначения этих строк НЕ отменены.
class _RefundQueuedOrdersKept extends WriteNotConfirmed {
  const _RefundQueuedOrdersKept(super.what, this.lines);

  final List<RefundLine> lines;

  @override
  String toString() =>
      '${super.toString()}\n\nНазначения лаборатории по возвращённым '
      'строкам (${lines.map((l) => l.name).join(', ')}) НЕ отменены: без '
      'связи это невозможно. Сообщите в лабораторию, чтобы материал по ним '
      'не брали.';
}
