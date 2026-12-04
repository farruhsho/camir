/// Отмена назначений лаборатории после возврата строк платежа посещения
/// (фаза 4б «Ибн Сина», K1).
///
/// ЗАЧЕМ ОТДЕЛЬНЫМ ШАГОМ, А НЕ В ПАКЕТЕ ВОЗВРАТА. Пакет возврата — самый
/// узкий денежный путь правил (запас выражений считан в
/// `docs/ibn_sina/budget.md`), и отказ по одному назначению (лаборатория
/// взяла материал секунду назад) не должен отменять возврат денег. Поэтому
/// деньги возвращаются прежним путём, а назначения — СЛЕДУЮЩЕЙ записью:
/// одним пакетом по веткe правил `orders` «возврат строки отменяет её
/// назначения» (её дают держателю `payments.refund` — у кассира
/// `orders.write` нет), с причиной «Возврат оплаты: <причина>», ссылкой на
/// документ возврата и номером его строки. Не получилось (нет связи,
/// отказ, назначения не прочитаны) — это сказано словами: какие назначения
/// не отменены и что сообщить в лабораторию.
///
/// Назначения, материал по которым уже взят, не отменяются никогда: это
/// решает лаборатория (см. [kRefundOrderKeptText]).
library;

import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../orders/domain/lab_order.dart';
import '../domain/payment.dart';
import '../domain/refund_lines.dart';

/// Итог шага «назначения после возврата».
class RefundOrdersOutcome {
  const RefundOrdersOutcome({
    required this.plan,
    this.cancelled = const <LabOrder>[],
    this.failed = const <LabOrder>[],
    this.failedReason,
    this.blocked,
  });

  final RefundOrdersPlan plan;
  final List<LabOrder> cancelled;
  final List<LabOrder> failed;
  final String? failedReason;

  /// Отменять не стали вовсе — почему.
  final String? blocked;

  /// Всё, что надо было отменить, отменено, и взятых нет.
  bool get clean => blocked == null && failed.isEmpty && plan.kept.isEmpty;

  /// Что сказать кассиру (и передать лаборатории).
  String get text => refundOrdersSummary(
    plan: plan,
    cancelled: cancelled,
    failed: failed,
    failedReason: failedReason,
    blocked: blocked,
  );
}

/// Отменяет назначения строк [lines], возвращённых документом [refundId] по
/// платежу [payment] посещения, — или говорит, почему нет.
///
/// [lines] — строки В ПОРЯДКЕ документа возврата: номер строки в его
/// `items` уходит в назначение (`cancel_refund_line`).
///
/// `null` — говорить не о чем: платёж не за посещение, строки не выбраны,
/// у клиники нет «Назначений».
///
/// [canRead] — право `orders.read`: без него назначения не перечислить.
/// [listForVisit] — `OrdersRepository.listForVisit`; [cancelBatch] —
/// `RefundsRepository.cancelOrdersForRefund` (передаются, чтобы шаг
/// проверял тест без Firestore).
Future<RefundOrdersOutcome?> cancelOrdersAfterRefund({
  required Payment payment,
  required String refundId,
  required List<RefundLine> lines,
  required String refundReason,
  required bool ordersOn,
  required bool canRead,
  required Future<List<LabOrder>> Function(String visitId) listForVisit,
  required Future<void> Function(
    String refundId,
    String reason,
    List<({String orderId, int line})> cancels,
  )
  cancelBatch,
}) async {
  final visitId = payment.visitId;
  if (visitId == null || visitId.isEmpty || lines.isEmpty || !ordersOn) {
    return null;
  }
  final empty = RefundOrdersPlan(
    toCancel: const <LabOrder>[],
    kept: const <LabOrder>[],
    reason: refundCancelReason(refundReason),
  );
  if (!canRead) {
    return RefundOrdersOutcome(
      plan: empty,
      blocked: 'назначения вашей роли не видны',
    );
  }
  final List<LabOrder> orders;
  try {
    orders = await listForVisit(visitId);
  } catch (e) {
    return RefundOrdersOutcome(
      plan: empty,
      blocked: 'назначения посещения не прочитались (${friendlyError(e)})',
    );
  }
  final plan = planRefundOrderCancels(
    visitId: visitId,
    orders: orders,
    lines: lines,
    refundReason: refundReason,
  );
  if (plan.toCancel.isEmpty) return RefundOrdersOutcome(plan: plan);
  try {
    await cancelBatch(refundId, plan.reason, <({String orderId, int line})>[
      for (final o in plan.toCancel)
        (orderId: o.id, line: plan.refundLineOf[o.id]!),
    ]);
    return RefundOrdersOutcome(plan: plan, cancelled: plan.toCancel);
  } on WriteNotConfirmed {
    return RefundOrdersOutcome(
      plan: plan,
      failed: plan.toCancel,
      failedReason:
          'сервер не подтвердил отмену (нет связи) — она в очереди и уйдёт '
          'сама; проверьте назначения позже',
    );
  } catch (e) {
    // Пакет — «всё или ничего». Первая версия на этом и останавливалась:
    // если лаборатория взяла материал по ОДНОМУ назначению между чтением и
    // записью, правила отклоняли весь пакет, и кассир читал «НЕ удалось
    // отменить: <все> — Недостаточно прав» — без настоящей причины, а
    // назначения, по которым материал не брали, оставались «назначено».
    // Теперь — перечитать назначения и отменить по одному: взятые за это
    // время называются взятыми, остальные отменяются.
    return _oneByOne(
      plan: plan,
      visitId: visitId,
      refundId: refundId,
      listForVisit: listForVisit,
      cancelBatch: cancelBatch,
      batchError: e,
    );
  }
}

/// Отмена назначений плана [plan] по одному после отказа общего пакета
/// ([batchError]): назначения перечитываются, «назначено» отменяются
/// отдельными записями, ставшие «взятыми» — в [RefundOrdersPlan.kept].
Future<RefundOrdersOutcome> _oneByOne({
  required RefundOrdersPlan plan,
  required String visitId,
  required String refundId,
  required Future<List<LabOrder>> Function(String visitId) listForVisit,
  required Future<void> Function(
    String refundId,
    String reason,
    List<({String orderId, int line})> cancels,
  )
  cancelBatch,
  required Object batchError,
}) async {
  final List<LabOrder> fresh;
  try {
    fresh = await listForVisit(visitId);
  } catch (_) {
    // Перечитать не вышло — причина та, что дал пакет.
    return RefundOrdersOutcome(
      plan: plan,
      failed: plan.toCancel,
      failedReason: friendlyError(batchError),
    );
  }
  final now = <String, LabOrder>{for (final o in fresh) o.id: o};
  final cancelled = <LabOrder>[];
  final failed = <LabOrder>[];
  final takenMeanwhile = <LabOrder>[];
  String? reason;
  for (final o in plan.toCancel) {
    final cur = now[o.id];
    if (cur == null) {
      failed.add(o);
      reason ??= 'назначение не найдено при повторном чтении';
      continue;
    }
    // Уже отменено (руками или другим возвратом) — цель достигнута.
    if (cur.status == kOrderCancelled) {
      cancelled.add(o);
      continue;
    }
    if (cur.status != kOrderOrdered) {
      takenMeanwhile.add(cur);
      continue;
    }
    try {
      await cancelBatch(refundId, plan.reason, <({String orderId, int line})>[
        (orderId: o.id, line: plan.refundLineOf[o.id]!),
      ]);
      cancelled.add(o);
    } on WriteNotConfirmed {
      failed.add(o);
      reason ??=
          'сервер не подтвердил отмену (нет связи) — она в очереди и уйдёт '
          'сама; проверьте назначения позже';
    } catch (e) {
      failed.add(o);
      reason ??= friendlyError(e);
    }
  }
  return RefundOrdersOutcome(
    plan: RefundOrdersPlan(
      toCancel: plan.toCancel,
      kept: <LabOrder>[...plan.kept, ...takenMeanwhile],
      reason: plan.reason,
      refundLineOf: plan.refundLineOf,
    ),
    cancelled: cancelled,
    failed: failed,
    failedReason: reason,
  );
}
