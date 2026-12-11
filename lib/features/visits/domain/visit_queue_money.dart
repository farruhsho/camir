/// Деньги посещений очереди дня — чтобы плитка не говорила «Оплачено» о
/// посещении, деньги которого вернули (фаза 4б «Ибн Сина»).
///
/// ЗАЧЕМ. Плитка очереди Регистратуры брала подпись из ХРАНИМОГО статуса:
/// `paid` → «Оплачено». Перехода «возвращено» у посещения нет (деньги
/// возвращает платёж, PLAN §2.4), поэтому полностью возвращённое посещение
/// стояло в очереди «Оплачено», хотя журнал посещений и карта пациента о
/// том же посещении уже говорили «Возвращено». Экран утверждал, что деньги
/// в кассе, когда их отдали пациенту, — нарушение главного принципа.
///
/// Теперь статус плитки выводится ТОЙ ЖЕ функцией, что у журнала
/// ([deriveVisitStatus]), по платежам ДНЯ — одной подпиской на всю очередь
/// (тот же запрос, что сводка «Кассы»), а не чтением на каждую плитку.
/// Платежа посещения среди дневных нет (оплачено в другой день), платежи
/// не прочитаны, роль кассу не видит, ответ из кэша без связи — плитка
/// говорит «Оплачено?» / «Завершён?», а не догадку (стадия известна, не
/// проверены только возвраты — так же, как «Оплачен?» / «Завершён?» в
/// журнале). Роли с кассой под значком ещё и «возвраты не проверены — см.
/// кассу»; роли без кассы — нет: «Кассу» ей не открыть, почему не
/// проверено — в деталях по тапу.
library;

import '../../../core/utils/formatters.dart';
import '../../payments/domain/payment.dart';
import '../../visit_journal/domain/visit_journal_status.dart';
import '../../visit_journal/domain/visit_lab_status.dart';
import 'visit.dart';

/// Что сказать под значком плитки, когда возвраты посещения не проверены, —
/// роли, которой «Касса» открывается.
///
/// Ревью фазы 4б: было «оплата: см. кассу» вместо самого значка, и у
/// «Регистратора» без права кассы каждая оплаченная плитка читалась как
/// «пациента — в кассу». Не проверены не деньги вообще, а возвраты.
/// Повторная проверка 4б: и эта строка у «Регистратора» стояла под каждой
/// оплаченной плиткой — теперь роли без `payments.read` её не показывают
/// (см. `VisitTile`).
const String kQueueMoneyUnknown = 'возвраты не проверены — см. кассу';

/// Почему деньги очереди не проверены — подробнее, для деталей плитки.
enum QueueMoneyGap {
  /// Платежи дня ещё читаются.
  loading,

  /// Роль не видит кассу (нет `payments.read`).
  noAccess,

  /// Платежи дня не прочитались.
  failed,

  /// Ответ из кэша устройства: возврат с другого компьютера в нём может
  /// не быть.
  offline,
}

/// Платежи дня для очереди — какими их удалось прочитать.
class QueueDayPayments {
  const QueueDayPayments.known(this.payments) : gap = null;

  const QueueDayPayments.unknown(QueueMoneyGap this.gap)
    : payments = const <Payment>[];

  final List<Payment> payments;
  final QueueMoneyGap? gap;
}

/// Деньги посещения [v] из платежей дня [day] — в той же форме, в какой их
/// читает журнал ([VisitMoneyFacts]).
VisitMoneyFacts queueMoneyFacts(Visit v, QueueDayPayments day) =>
    switch (day.gap) {
      null => VisitMoneyFacts.known(<Payment>[
        for (final p in day.payments)
          if (p.visitId == v.id) p,
      ]),
      QueueMoneyGap.noAccess => const VisitMoneyFacts.unknown(
        VisitMoneyUnknown.noAccess,
      ),
      QueueMoneyGap.offline => const VisitMoneyFacts.unknown(
        VisitMoneyUnknown.offline,
      ),
      QueueMoneyGap.loading || QueueMoneyGap.failed =>
        const VisitMoneyFacts.unknown(VisitMoneyUnknown.failed),
    };

/// Статус посещения [v] очереди — журнальной функцией.
///
/// [cashModuleOn] — модуль «Касса» клиники (без неё платить нечем, и деньги
/// не читаются вовсе). Платежи нужны только оплаченным и завершённым
/// платным посещениям ([visitNeedsMoneyFacts]).
///
/// [lab] — назначения посещения из подписки дня (клиника с «Лабораторным
/// процессом»): этап «Ожидает результатов» / «Результаты готовы».
VisitStatusView queueVisitStatus(
  Visit v, {
  required bool cashModuleOn,
  required QueueDayPayments day,
  VisitLabFacts? lab,
}) => deriveVisitStatus(
  v,
  cashModuleOn: cashModuleOn,
  money: visitNeedsMoneyFacts(v, cashModuleOn: cashModuleOn)
      ? queueMoneyFacts(v, day)
      : null,
  lab: lab,
);

/// Подпись денег посещения для деталей плитки — или `null`, если о деньгах
/// сказать нечего (не оплачивалось, бесплатно, нет «Кассы»).
///
/// [gap] — почему платежи дня не прочитаны (если не прочитаны).
String? queueMoneyDetail(VisitStatusView s, {QueueMoneyGap? gap}) {
  switch (s.refund) {
    case VisitRefund.notApplicable:
      return null;
    case VisitRefund.none:
      return 'Возвратов нет';
    case VisitRefund.partial:
    case VisitRefund.full:
      final r = s.refunded ?? 0;
      final p = s.paid ?? 0;
      return 'Возвращено ${formatMoney(r.toString())} из '
          '${formatMoney(p.toString())}';
    case VisitRefund.unknown:
      final String why;
      switch (gap) {
        case QueueMoneyGap.noAccess:
          // Словами журнала и карты пациента и БЕЗ «см. кассу»: повторная
          // проверка 4б нашла, что строка «(касса вашей роли не видна) —
          // см. кассу» отправляла «Регистратора» на экран, которого у его
          // роли нет.
          return 'Возвраты не проверены — касса вашей роли не видна';
        case QueueMoneyGap.loading:
          why = 'платежи дня ещё загружаются';
        case QueueMoneyGap.offline:
          why = 'нет связи — возврат с другого места мог не дойти';
        case QueueMoneyGap.failed:
          why = 'платежи дня не загрузились';
        case null:
          why = s.unknown == VisitMoneyUnknown.notFound
              ? 'платёж посещения не среди сегодняшних'
              : (kMoneyUnknownText[s.unknown] ?? 'не проверено');
      }
      return 'Возвраты не проверены ($why) — см. кассу';
  }
}
