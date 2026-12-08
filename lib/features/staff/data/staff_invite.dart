import 'dart:math';

import '../../auth/domain/password_reset.dart';

/// Приглашение сотрудника письмом (фаза 5в, ТЗ 5.5; ответ владельца 2 от
/// 06.12.2026: у «Ибн Сина» настоящие рабочие e-mail).
///
/// ЗАЧЕМ. Без сервера (тариф Spark, Admin SDK нет) завести учётную запись
/// можно только с паролем. Раньше его задавал администратор и передавал
/// сотруднику — пароль знали двое. Теперь учётная запись заводится со
/// СЛУЧАЙНЫМ паролем из 32 знаков, которого не видит никто (ни на экране,
/// ни в журнале, ни в ответе функции), а сотрудник получает письмо «Сброс
/// пароля» и по ссылке задаёт свой.
///
/// Порядок (ТЗ 5.5):
/// 1. учётная запись со случайным паролем (вторичное приложение);
/// 2. профиль + журнал одним пакетом, `invited_at` — время сервера; сбой —
///    учётная запись удаляется (иначе адрес навсегда «занят»);
/// 3. письмо `sendPasswordResetEmail` на русском;
/// 4. письмо ушло — `invite_sent_at` правкой с журналом. Не ушло — поля
///    нет: статус «Приглашён (письмо не отправлено)» и «Отправить ещё раз»
///    видны и после перезагрузки.

/// Длина случайного пароля приглашения.
const int kInvitePasswordLength = 32;

const String _alphabet =
    'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_.!';

/// Случайный пароль приглашения: [kInvitePasswordLength] знаков из
/// `Random.secure()`. Его не видит никто — он лишь закрывает учётную запись
/// до того, как сотрудник задаст свой пароль по ссылке.
String randomInvitePassword({Random? random}) {
  final r = random ?? Random.secure();
  return String.fromCharCodes(
    List<int>.generate(
      kInvitePasswordLength,
      (_) => _alphabet.codeUnitAt(r.nextInt(_alphabet.length)),
    ),
  );
}

/// Текст окна заведения (ТЗ 5.5).
const String kInviteExplainText =
    'Сотрудник получит письмо «Сброс пароля». По ссылке он задаст свой '
    'пароль. Пароль не увидит никто — ни вы, ни журнал.';

/// Итог приглашения. Пароля здесь нет — нарочно.
class InviteResult {
  const InviteResult({
    required this.uid,
    required this.mail,
    this.sentMarkFailed = false,
  });

  final String uid;

  /// Исход письма словами (тот же, что у «Забыли пароль?»).
  final PasswordResetResult mail;

  /// Письмо ушло, но отметка `invite_sent_at` не записалась: статус покажет
  /// «письмо не отправлено», и «Отправить ещё раз» его поправит.
  final bool sentMarkFailed;

  bool get mailSent => mail.sent;
}

/// Профиль не записан — учётная запись отменена.
class InviteProfileFailed implements Exception {
  const InviteProfileFailed(this.cause);

  final Object cause;

  @override
  String toString() =>
      'Не удалось сохранить профиль сотрудника. Аккаунт отменён — '
      'повторите попытку.';
}

/// Ход приглашения — без Firebase, шаги подставляются (тест держит
/// порядок, откат и то, что пароль никуда, кроме заведения учётной записи,
/// не уходит).
///
/// [createAccount] получает пароль и возвращает uid; [writeProfile] —
/// пакет «профиль + журнал»; [rollbackAccount] — удалить учётную запись
/// (сбой профиля); [sendMail] — письмо; [markSent] — `invite_sent_at` с
/// журналом.
Future<InviteResult> runInvite({
  required Future<String> Function(String password) createAccount,
  required Future<void> Function(String uid) writeProfile,
  required Future<void> Function() rollbackAccount,
  required Future<PasswordResetResult> Function() sendMail,
  required Future<void> Function(String uid) markSent,
  String Function()? password,
}) async {
  final uid = await createAccount((password ?? randomInvitePassword)());
  try {
    await writeProfile(uid);
  } catch (e) {
    try {
      await rollbackAccount();
    } catch (_) {
      // Откат — уборка; ответ человеку тот же.
    }
    throw InviteProfileFailed(e);
  }
  final mail = await sendMail();
  var markFailed = false;
  if (mail.sent) {
    try {
      await markSent(uid);
    } catch (_) {
      markFailed = true;
    }
  }
  return InviteResult(uid: uid, mail: mail, sentMarkFailed: markFailed);
}
