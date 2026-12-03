/// Касса глазами регистратуры: что можно сделать с платным приёмом и с его
/// оплатой при данном состоянии кассы.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНА. Раньше регистратура о кассе не знала вовсе:
/// платный приём записывался при закрытой кассе, пациент стоял у окна, где
/// оплату принять некому, а оплата падала отказом правил с текстом
/// «недостаточно прав». Решение «можно / только исключением / нельзя» —
/// чистая функция: так её проверяет тест, и экран не придумывает своё.
///
/// Граница — по-прежнему правила Firestore (`visitCashOk`, `cashOpenOk`):
/// клиент лишь говорит заранее и словами то, что сервер всё равно скажет
/// отказом.
library;

import '../../finance/domain/payment_refund.dart' show kOverrideReasonMinLength;
import '../../payments/application/cash_availability.dart';
import '../../../core/utils/formatters.dart';
import '../../payments/domain/payment.dart';
import '../../visits/data/visit_repository.dart'
    show VisitException, VisitFailure, VisitPaidPayments;

/// Что регистратура может сделать с деньгами прямо сейчас.
enum ReceptionCashGate {
  /// Можно: касса открыта, денег операция не касается (бесплатный приём,
  /// клиника без «Кассы») или состояние кассы неизвестно — тогда решают
  /// правила, а экран не запрещает по догадке.
  allowed,

  /// Касса закрыта, у сотрудника есть `cash.override`: операция возможна
  /// только как исключение — с подтверждением и причиной от
  /// [kOverrideReasonMinLength] символов, которая уходит в документ и журнал.
  needsOverride,

  /// Касса закрыта, исключения нет: операция недоступна до открытия смены.
  blocked,

  /// Касса закрыта, но клиника разрешила платную ЗАПИСЬ без смены
  /// (`register_priced_when_cash_closed`, C6) — утренний забор крови до
  /// прихода кассира. Записать можно, оплатить — нет: посещение ждёт оплаты
  /// в очереди, деньги принимает только открытая смена. Только у записи
  /// ([registrationGate], [registrationFormGate]); у оплаты
  /// ([paymentGate]) такого состояния нет.
  registerOnly,
}

/// Можно ли записать приём с ценой [servicePrice].
///
/// Бесплатный приём (цены нет или она не больше нуля) и клиника без «Кассы»
/// от кассы не зависят никогда — правило `visitCashOk` их пропускает, и
/// экран не должен их останавливать.
///
/// [registerPricedWhenCashClosed] — флаг клиники (C6): при закрытой кассе
/// запись не запрещена, а идёт без оплаты ([ReceptionCashGate.registerOnly]).
/// Нет флага — как было: закрыто или только исключением.
ReceptionCashGate registrationGate({
  required bool paymentsOn,
  required num? servicePrice,
  required CashAvailability cash,
  bool registerPricedWhenCashClosed = false,
}) {
  if (!paymentsOn || (servicePrice ?? 0) <= 0) return ReceptionCashGate.allowed;
  return _registration(_gateOf(cash), registerPricedWhenCashClosed);
}

/// Касса для формы записи — до того, как выбрана услуга.
///
/// В клинике с «Кассой» услуга в форме обязательна и в прайсе всегда дороже
/// нуля, поэтому любая запись здесь платная: состояние кассы касается каждой
/// (то же, что [registrationGate] с ценой).
ReceptionCashGate registrationFormGate({
  required bool paymentsOn,
  required CashAvailability cash,
  bool registerPricedWhenCashClosed = false,
}) => paymentsOn
    ? _registration(_gateOf(cash), registerPricedWhenCashClosed)
    : ReceptionCashGate.allowed;

/// Закрытая касса у клиники с флагом «платная запись без смены» — запись
/// без оплаты, а не запрет и не исключение. Исключение «без смены» тогда
/// не нужно для ЗАПИСИ (её разрешает сама клиника); оплату исключением
/// держатель права по-прежнему проводит с плитки.
ReceptionCashGate _registration(ReceptionCashGate g, bool registerPriced) {
  if (!registerPriced) return g;
  return g == ReceptionCashGate.allowed
      ? ReceptionCashGate.allowed
      : ReceptionCashGate.registerOnly;
}

/// Можно ли принять оплату приёма.
///
/// Приём, записанный до закрытия кассы, остаётся в очереди «ждёт оплаты»:
/// медицинская работа по нему идёт, а оплатить его можно после открытия
/// смены (или исключением, если есть право).
ReceptionCashGate paymentGate(CashAvailability cash) => _gateOf(cash);

ReceptionCashGate _gateOf(CashAvailability cash) {
  if (cash.blocksMoney) return ReceptionCashGate.blocked;
  if (cash.requiresOverrideReason) return ReceptionCashGate.needsOverride;
  return ReceptionCashGate.allowed;
}

/// Проверка причины исключения «при закрытой кассе»: `null` — годится.
///
/// Длина сверяется по `trim()`, как в правилах: «          » из пробелов
/// причиной не считается.
String? validateCashOverrideReason(String? reason) {
  final r = reason?.trim() ?? '';
  if (r.isEmpty) return 'Укажите причину — без неё исключение не провести';
  if (r.length < kOverrideReasonMinLength) {
    return 'Причина — не короче $kOverrideReasonMinLength символов';
  }
  return null;
}

/// Строка «касса закрыта» со ссылкой на кассу — в снэке.
const String kReceptionCashClosed = 'Касса закрыта — откройте смену в Кассе.';

/// Подпись кнопки записи, когда касса закрыта, а клиника разрешила платную
/// запись без смены ([ReceptionCashGate.registerOnly]).
const String kReceptionRegisterWithoutPayment = 'Записать без оплаты';

/// Почему запись идёт без оплаты ([ReceptionCashGate.registerOnly]).
const String kReceptionRegistrationWithoutPayment =
    'Касса закрыта — оплату примут после открытия смены. Пациента можно '
    'записать без оплаты: посещение встанет в очередь «ждёт оплаты», и '
    'оплату проведут, когда кассир откроет смену. Так решено для этой '
    'клиники.';

/// Подпись неактивной кнопки «Зарегистрировать» при закрытой кассе.
///
/// Короткая намеренно: объяснение и переход в кассу — в плашке прямо над
/// кнопкой, а [kReceptionCashClosed] на телефоне 375 px в кнопку не
/// помещался (подпись уходила за край на 11–19 px).
const String kReceptionButtonCashClosed = 'Касса закрыта';

/// Почему нельзя записать платный приём при закрытой кассе.
const String kReceptionRegistrationClosed =
    'Касса закрыта — откройте смену в Кассе. Платный приём можно записать '
    'только при открытой смене: иначе пациент придёт к окну, где оплату '
    'принять некому. Медицинская работа — приёмы врача, анализы, фиброскан, '
    'карты — идёт как обычно.';

/// Почему платную запись сервер пока не примет: касса ещё не заведена.
///
/// Бывает сразу после обновления, пока миграция не завела кассу: смена
/// старой схемы открыта, а правило записи читает документ кассы. Сотруднику
/// кассы программа заводит её сама; остальным — эта строка.
const String kReceptionRegistrationNoRegister =
    'Касса ещё не заведена в системе (после обновления): платную запись '
    'сервер пока не примет. Попросите кассира провести любую операцию в Кассе '
    '— открыть смену, принять оплату или оформить расход — и повторите запись. '
    'Медицинская работа идёт как обычно.';

/// Текст отказа в записи приёма для формы регистратуры — по ПРИЧИНЕ
/// ([VisitFailure]), а не по началу текста.
///
/// Раньше экран сравнивал сообщение слоя данных с «Касса закрыта» по
/// префиксу: переформулировка там молча ломала подмену, и регистратор читал
/// совет «запишите приём без услуги», которого в клинике с кассой выполнить
/// нельзя (услуга в форме обязательна).
String receptionVisitError(VisitException e) => switch (e.failure) {
  VisitFailure.cashClosed => kReceptionRegistrationClosed,
  VisitFailure.cashNotSetUp => kReceptionRegistrationNoRegister,
  VisitFailure.cashUnknown || VisitFailure.other => e.message,
};

/// Предложение привязать уже проведённый платёж к приёму «ждёт оплаты»
/// вместо второго платежа (см. `VisitRepository.findPaidPayments`).
///
/// Говорит, ЧТО найдено (сумма, день, способ) и почему так бывает, — чтобы
/// кассир не принял второй раз деньги, которые уже лежат в кассе. Несколько
/// проведённых платежей — отдельной строкой: деньги, похоже, взяли дважды, и
/// лишний возвращают в Кассе.
String visitLinkOfferText(VisitPaidPayments found) {
  final p = found.toLink;
  if (p == null) return '';
  final method = kPayMethodLabels[p.method] ?? p.method;
  final day = _dmy(p.day);
  final b = StringBuffer(
    'По этому приёму уже проведена оплата: ${formatMoney(p.total.toString())}'
    '${day.isEmpty ? '' : ' от $day'}${method.isEmpty ? '' : ' ($method)'}. '
    'Скорее всего, до обновления программы отметка «оплачен» не дошла до '
    'приёма. Привязать эту оплату к приёму? Второй раз деньги брать не нужно.',
  );
  if (found.duplicated) {
    b.write(
      ' Внимание: проведённых оплат по приёму ${found.payments.length} — '
      'деньги, похоже, взяли дважды. Привяжется первая; лишнюю верните в '
      'Кассе.',
    );
  }
  return b.toString();
}

String _dmy(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
}

/// Оплата приёма ушла в очередь без связи, а сервер ПОЗЖЕ её отклонил.
///
/// Раньше это не говорилось нигде: платёж молча исчезал, приём снова «ждал
/// оплаты», а плитка так и стояла «в очереди». Деньги же с пациента уже
/// взяты — главное в тексте именно это: второй раз не брать. Почему
/// отклонил, точно неизвестно (смену закрыли на другом месте или приём там
/// уже оплатили), поэтому экран не утверждает «ждёт оплаты», а просит
/// проверить плитку.
///
/// Номер приёма — только настоящий (больше нуля), как в снэке успешной
/// оплаты: у старого приёма без `queue_number` он читается как 0, и диалог
/// писал «Оплата приёма № 0».
/// « № N» для текста о приёме — или пусто, если у старого приёма номера
/// талона нет (0): «Приём № 0» читается как ошибка программы.
String visitNoSuffix(int? queueNumber) {
  final q = queueNumber ?? 0;
  return q > 0 ? ' № $q' : '';
}

String receptionPaymentRejectedText({
  required int? queueNumber,
  required String patientName,
  required num amount,
}) {
  final no = visitNoSuffix(queueNumber);
  final name = patientName.trim().isEmpty ? '' : ' (${patientName.trim()})';
  return 'Оплата приёма$no$name на ${formatMoney(amount.toString())} НЕ '
      'принята сервером, когда вернулась связь: смену, вероятно, уже закрыли '
      'или приём оплатили на другом рабочем месте.\n\n'
      'Деньги с пациента УЖЕ взяты — повторно НЕ берите.\n\n'
      'Проверьте приём в очереди: если он снова «ждёт оплаты», проведите '
      'оплату заново в открытой смене. Если он уже оплачен на другом месте — '
      'деньги взяты дважды: в программе ничего не оформляйте, верните '
      'пациенту деньги этой оплаты (наличные — из ящика, карта — отменой на '
      'терминале). Запись об отказе — в журнале действий.';
}

/// Почему в очереди нет кнопки «Оплатить».
const String kReceptionPaymentClosed =
    'Касса закрыта — оплата приёмов после открытия смены. Приёмы, записанные '
    'раньше, ждут в очереди; медицинская работа по ним идёт как обычно.';

/// Предупреждение перед записью платного приёма исключением.
const String kReceptionRegistrationOverride =
    'Касса закрыта. Записать платный приём можно только как исключение: '
    'укажите причину (не короче $kOverrideReasonMinLength символов) — она '
    'попадёт в приём и в журнал действий.';

/// Предупреждение перед оплатой исключением «без смены».
const String kReceptionPaymentOverride =
    'Касса закрыта. Оплата пройдёт как исключение «без смены»: причина '
    '(не короче $kOverrideReasonMinLength символов) попадёт в платёж, отчёты '
    'и журнал.';
