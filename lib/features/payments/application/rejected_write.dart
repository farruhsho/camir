/// Денежная запись, ушедшая в очередь без связи и ПОЗЖЕ отвергнутая
/// сервером, — след в журнале ошибок и в журнале действий.
///
/// ЗАЧЕМ. Без связи `addConfirmed` отвечает «в очереди, уйдёт сама, не
/// повторяйте» — и кассир не повторяет. Если же сервер потом отклонит запись
/// (смену тем временем закрыли на другом рабочем месте, а правила пускают
/// деньги только в открытую смену), документ молча исчезает из кэша: изъятие
/// или расход, по которому деньги из ящика уже выданы, не оставлял ни строки
/// в журнале ошибок, и при сверке недостачу было не объяснить.
///
/// Платёж, возврат, внесение и корректировка долго считались «уже со
/// следом» — но след уходил только в журнал ошибок, а тот намеренно не
/// хранит ни суммы, ни ФИО. В журнале действий при этом оставалась запись
/// «Проведён платёж (без связи, ожидает отправки)», которую потом никто не
/// поправлял: платёж исчезал, приём снова «ждал оплаты», а деньги лежали в
/// ящике без документа — и пациента могли списать второй раз.
///
/// После волны 5 след С СУММОЙ и тем, что делать, оставляют через этот
/// обработчик: платёж (`PaymentsRepository.create`), возврат
/// (`RefundsRepository.refund`), внесение и корректировка
/// (`CashAdjustmentsRepository`), изъятие (`CashRepository.withdraw`),
/// расход (`ExpensesRepository.addExpense`) и выплата процента
/// (`payoutRejectedHandler` в payroll_repository.dart — в раздел журнала
/// «Выработка и процент», рядом с её записью «ожидает отправки»). Счёт
/// («В долг») пишет запись с суммой своим обработчиком в
/// invoices_repository.dart.
///
/// ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ. Обработчик срабатывает, только пока жива вкладка,
/// из которой писали. Если вкладку перезагрузили или закрыли до возврата
/// связи, запись из очереди (IndexedDB) уйдёт при следующем запуске, но
/// Future её записи уже потерян: `onRejected` НЕ сработает, отказ не
/// попадёт ни в один журнал, а в журнале действий останется «без связи,
/// ожидает отправки». Надёжного учёта неподтверждённых денежных записей
/// (список id на устройстве со сверкой с сервером при запуске) пока нет —
/// при сверке смены такое расхождение объясняют вручную.
library;

import 'dart:async';

import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/unconfirmed_money.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';

/// Журнал ошибок — по форме [reportError] (подменяется в тестах).
typedef RejectedErrorSink =
    Future<void> Function(
      Object error, {
      required String module,
      required String operation,
      StackTrace? stack,
    });

/// Журнал действий — по форме [logAudit] (подменяется в тестах).
typedef RejectedAuditSink =
    Future<void> Function({
      required String module,
      required String entity,
      String? entityId,
      required String action,
      String? summary,
      Map<String, dynamic>? changes,
      String? clinicId,
    });

/// Код действия журнала: «запись отклонена сервером».
const String kAuditActionRejected = 'rejected';

/// Обработчик для `onRejected` у `addConfirmed`: ошибка — в журнал ошибок
/// (`[module]/[operation]`), запись — в журнал действий с кодом
/// [kAuditActionRejected], текстом [summary] (сумма и что делать) и
/// [changes].
///
/// [module] — раздел журнала, ТОТ ЖЕ, куда легла запись «… (без связи,
/// ожидает отправки)» об этой операции. Раньше раздел был жёстко «Касса»,
/// и отказ выплаты процента уходил туда, а сама выплата в очереди — в
/// «Выработку и процент»: с фильтром по разделу руководитель видел выплату,
/// но не её отказ.
///
/// [clinicId] берётся В МОМЕНТ ЗАПИСИ, а не при отказе: отказ приходит
/// позже, когда сотрудник мог уже выйти или переключить клинику, и запись
/// журнала ушла бы не в ту клинику.
///
/// Обработчик помечен как денежный ([tagMoneyHandler]) подписью [exitLabel]
/// (по умолчанию — вид записи и сумма из [changes]): если подтверждение не
/// пришло вовремя, `awaitWriteConfirmed` вносит запись в реестр
/// неподтверждённых, и экран выхода назовёт её (фаза 5г, ТЗ 5.12).
void Function(Object error) rejectedMoneyWrite({
  required String operation,
  required String entity,
  required String summary,
  required String? clinicId,
  String module = 'payments',
  Map<String, dynamic>? changes,
  String? exitLabel,
  RejectedErrorSink report = reportError,
  RejectedAuditSink audit = logAudit,
}) {
  // Оба журнала best-effort (сами глотают свои сбои): отказ приходит в
  // фоне, когда экрана операции уже нет, и ронять ему нечего.
  return tagMoneyHandler((Object error) {
    unawaited(report(error, module: module, operation: operation));
    unawaited(
      audit(
        module: module,
        entity: entity,
        action: kAuditActionRejected,
        summary: summary,
        changes: changes,
        clinicId: clinicId,
      ),
    );
  }, exitLabel ?? moneyExitLabel(entity: entity, amount: changes?['amount']));
}

/// Подпись денежной записи для экрана выхода: «Платёж · Иванов · 1 500 сом».
/// [patientName] пустое — без пациента; [amount] не число — без суммы.
String moneyExitLabel({
  required String entity,
  Object? amount,
  String? patientName,
}) {
  final kind = switch (entity) {
    'payment' => 'Платёж',
    'refund' || 'payment_refund' => 'Возврат',
    'withdrawal' || 'cash_withdrawal' => 'Изъятие',
    'expense' || 'cash_expense' => 'Расход',
    'invoice' => 'Счёт',
    'cash_adjustment' => 'Корректировка кассы',
    'payout' || 'salary_payout' => 'Выплата процента',
    _ => 'Денежная запись',
  };
  final who = (patientName ?? '').trim();
  return <String>[
    kind,
    if (who.isNotEmpty) who,
    if (amount is num) formatMoney(amount.toString()),
  ].join(' · ');
}

/// Что сказать в журнале действий, когда сервер ПОЗЖЕ отклонил платёж,
/// ушедший в очередь без связи.
///
/// Главное в тексте — не «ошибка», а что делать кассиру: деньги с пациента
/// УЖЕ взяты (платёж проводили при нём), документа же нет. Повторно с
/// пациента брать нельзя; провести оплату заново нужно в открытой смене —
/// тогда ящик и документы сойдутся. [visit] — платёж за приём (тем же
/// пакетом откатилась и отметка «оплачен»), [invoice] — оплата долга (долг
/// по счёту не уменьшился).
///
/// Для приёма причину отказа не различить: сервер отвечает одним «нет
/// прав» и когда смену закрыли на другом месте, и когда приём там УЖЕ
/// оплатили. Раньше текст утверждал «Приём снова ждёт оплаты … проведите
/// оплату заново» — во втором случае это вело к третьему платежу, хотя
/// пациент уже заплатил дважды и нужен возврат. Теперь текст, как и окно
/// регистратуры (`receptionPaymentRejectedText`), называет обе
/// возможности и говорит, что делать в каждой.
String rejectedPaymentSummary({
  required String patientName,
  required num total,
  required String methodLabel,
  bool visit = false,
  bool invoice = false,
  String? overrideReason,
}) {
  final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
  final override = (overrideReason ?? '').trim().isEmpty
      ? ''
      : ' · без смены: ${overrideReason!.trim()}';
  final head =
      'Платёж НЕ принят сервером после восстановления связи: $name · '
      '${formatMoney(total.toString())} · $methodLabel$override.';
  if (visit) {
    return '$head Важно: деньги уже взяты, повторно с пациента не брать. '
        'Почему отклонён, точно неизвестно: смену могли закрыть на другом '
        'рабочем месте или приём там уже оплатили. Проверьте приём в очереди. '
        'Приём снова ждёт оплаты? Тогда проведите оплату заново в открытой '
        'смене. Приём уже оплачен на другом месте? Тогда деньги взяты дважды '
        '— новую оплату НЕ проводите и возврат в программе НЕ оформляйте '
        '(принятый платёж настоящий, а у отклонённого документа нет). Верните '
        'пациенту деньги отклонённой оплаты: наличные — из ящика (это и есть '
        'излишек без документа), карта — отменой операции на терминале.';
  }
  final what = invoice ? 'Долг по счёту не уменьшился' : 'Платежа в кассе нет';
  return '$head $what — деньги уже взяты, повторно с пациента не брать; '
      'проведите оплату заново в открытой смене.';
}

/// То же для возврата: деньги пациенту уже выданы из ящика, а документа
/// возврата нет — при сверке это недостача без объяснения.
String rejectedRefundSummary({
  required String patientName,
  required num amount,
  required String reason,
}) {
  final name = patientName.trim().isEmpty ? 'Без карты' : patientName.trim();
  return 'Возврат НЕ принят сервером после восстановления связи: $name · '
      '${formatMoney(amount.toString())} · ${reason.trim()}. Деньги пациенту '
      'уже выданы, а записи о возврате нет — оформите возврат заново в '
      'открытой смене или объясните расхождение при сверке.';
}

/// То же для внесения и корректировки. [what] — «Внесение» или подпись
/// типа корректировки; [deposit] — наличные уже лежат в ящике (без записи
/// при сверке это излишек).
String rejectedAdjustmentSummary({
  required String what,
  required num amount,
  required String reason,
  bool deposit = false,
  String? methodLabel,
}) {
  final method = (methodLabel ?? '').isEmpty ? '' : ' · $methodLabel';
  final tail = deposit
      ? 'Наличные уже в ящике, а записи о внесении нет — оформите внесение '
            'заново в открытой смене или объясните излишек при сверке.'
      : 'Записи о корректировке нет — оформите её заново.';
  return '$what ${formatMoney(amount.toString())}$method — запись НЕ принята '
      'сервером после восстановления связи (смену, вероятно, уже закрыли) · '
      '${reason.trim()}. $tail';
}
