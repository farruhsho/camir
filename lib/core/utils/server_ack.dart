import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'unconfirmed_money.dart';

/// Сколько ждать подтверждения от сервера, прежде чем сказать кассиру правду.
///
/// Десять секунд — компромисс: на медленном мобильном интернете запись успевает
/// пройти, а зависший на минуту экран кассир уже трактует как «не сработало» и
/// нажимает второй раз.
const Duration kServerAckTimeout = Duration(seconds: 10);

/// Запись не подтверждена сервером в отведённое время.
///
/// Текст написан для кассира, стоящего перед пациентом, и говорит ровно то, что
/// есть: документ уже в очереди и уйдёт сам. Соблазн написать «платёж не
/// проведён» велик — но это неправда, и по такой формулировке пациента спишут
/// дважды.
class WriteNotConfirmed implements Exception {
  const WriteNotConfirmed(this.what);

  /// Что именно писали, в винительном падеже: «платёж», «возврат», «счёт».
  final String what;

  @override
  String toString() =>
      'Сервер не подтвердил $what — похоже, пропала связь.\n\n'
      'НЕ печатайте чек и НЕ проводите повторно: запись уже поставлена в '
      'очередь и уйдёт на сервер сама, как только связь появится. Повторное '
      'проведение спишет с пациента дважды.\n\n'
      'Дождитесь связи и проверьте список — запись появится там сама.';
}

/// Ждёт, пока запись [ref] будет ПОДТВЕРЖДЕНА СЕРВЕРОМ.
///
/// ЗАЧЕМ ЭТО ВООБЩЕ НУЖНО. Firestore с включённой офлайн-персистентностью
/// (`main.dart`) завершает `add()`/`set()` СРАЗУ, как только запись легла в
/// локальный кэш, — не дожидаясь сервера и не сообщая, что до сервера она не
/// дошла. Для кассы это худший из возможных сценариев: интерфейс рапортует
/// «проведено», печатается чек, пациент уходит, а платежа на сервере нет — и
/// узнают об этом при сверке смены, когда исправлять уже поздно.
///
/// `metadata.hasPendingWrites == false` — это и есть «сервер принял». Слушаем
/// метаданные документа, пока флаг не снимется, либо пока не истечёт [timeout].
///
/// Бросает [WriteNotConfirmed] по таймауту. Документ при этом НЕ откатывается:
/// откатить его нельзя, он уйдёт сам, — и именно поэтому текст исключения
/// запрещает повторное проведение, а не предлагает его.
Future<void> awaitServerAck(
  DocumentReference<Object?> ref, {
  required String what,
  Duration timeout = kServerAckTimeout,
}) async {
  try {
    await ref
        .snapshots(includeMetadataChanges: true)
        .firstWhere((s) => !s.metadata.hasPendingWrites)
        .timeout(timeout);
  } on TimeoutException {
    throw WriteNotConfirmed(what);
  }
}

/// Создаёт документ и ЖДЁТ подтверждения сервером — с таймаутом.
///
/// Future, который возвращают `set()`/`update()`, завершается по
/// подтверждению СЕРВЕРА: успехом, если запись принята, и ОШИБКОЙ, если
/// отвергнута (правила, валидация). Без связи он не завершается вовсе.
/// Поэтому ждём именно его — но ограниченное время:
///
///  * принят сервером → возвращаем ссылку;
///  * отвергнут → пробрасываем НАСТОЯЩУЮ ошибку (permission-denied и т.п.),
///    и человек видит причину, а не «успех»;
///  * нет ответа за [timeout] → [WriteNotConfirmed]: запись в очереди, уйдёт
///    сама, повторять нельзя.
///
/// ПОЧЕМУ НЕ СЛУШАТЕЛЬ МЕТАДАННЫХ, как было раньше. Признак
/// `hasPendingWrites == false` выставляется и при подтверждении, и при ОТКАТЕ
/// отвергнутой записи. Прежняя версия принимала отказ сервера за успех: смена
/// «открывалась», экран говорил «Смена открыта», а документа не было — и
/// кнопка «Открыть смену» оставалась на месте без единого объяснения.
///
/// Идентификатор берётся ЛОКАЛЬНО (`col.doc()` сети не требует), так что
/// ссылка известна сразу, даже если подтверждение не придёт.
Future<DocumentReference<Map<String, dynamic>>> addConfirmed(
  CollectionReference<Map<String, dynamic>> col,
  Map<String, dynamic> data, {
  required String what,
  Duration timeout = kServerAckTimeout,
  void Function(Object error)? onRejected,
}) async {
  final ref = col.doc();
  await awaitWriteConfirmed(ref.set(data), what, timeout, onRejected);
  return ref;
}

/// То же для правки существующего документа.
Future<void> updateConfirmed(
  DocumentReference<Map<String, dynamic>> ref,
  Map<String, dynamic> data, {
  required String what,
  Duration timeout = kServerAckTimeout,
  void Function(Object error)? onRejected,
}) => awaitWriteConfirmed(ref.update(data), what, timeout, onRejected);

/// Ядро: ждёт завершения записи [write] с таймаутом. Вынесено публично, чтобы
/// поведение при отказе и при отсутствии связи проверялось тестом без
/// Firestore — именно здесь и жила ошибка «отказ выглядит как успех».
Future<void> awaitWriteConfirmed(
  Future<void> write,
  String what,
  Duration timeout,
  void Function(Object error)? onRejected,
) async {
  try {
    await write.timeout(timeout);
  } on TimeoutException {
    // Денежная запись (обработчик помечен `rejectedMoneyWrite`) — в реестр
    // неподтверждённых: экран выхода назовёт её суммой и пациентом, если
    // сеанс закончится раньше ответа сервера (фаза 5г, ТЗ 5.12).
    final money = moneyLabelOf(onRejected);
    if (money != null) UnconfirmedMoneyWrites.track(write, money);
    // Запись осталась в очереди. Если сервер отвергнет её ПОЗЖЕ, когда связь
    // появится, ошибка не должна пропасть необработанной — она уходит в
    // onRejected (обычно в журнал ошибок), иначе документ исчез бы молча.
    unawaited(
      write.catchError((Object e) {
        if (onRejected != null) onRejected(e);
      }),
    );
    throw WriteNotConfirmed(what);
  }
}
