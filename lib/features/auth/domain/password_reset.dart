/// Сброс пароля по письму: проверка адреса, исход запроса и слова для экрана.
///
/// ЗАЧЕМ. До этого в «Цадмир» не было сброса пароля вовсе
/// (`sendPasswordResetEmail` не вызывался нигде, docs/ibn_sina/audit/
/// architecture.md §4): забывший пароль сотрудник шёл к владельцу платформы,
/// а тот без Admin SDK мог только завести ему новую учётную запись.
/// `sendPasswordResetEmail` работает на тарифе Spark без сервера.
///
/// ГЛАВНОЕ ПРАВИЛО: ответ НЕ ГОВОРИТ, есть ли такой сотрудник. Экран входа
/// открыт любому, кто подошёл к компьютеру регистратуры; «такого адреса нет»
/// превратило бы его в справочную «кто здесь работает». Поэтому «нет такого
/// пользователя» и «письмо ушло» дают ОДИН И ТОТ ЖЕ текст, а различаются
/// только ошибки, не зависящие от существования учётной записи: адрес
/// записан с ошибкой, нет связи, сервер ограничил частоту запросов.
///
/// Отсутствие данных — не ноль: если сервер не ответил вовремя, мы НЕ знаем,
/// ушло ли письмо, — и так и говорим, а не «отправлено» и не «ошибка».
library;

/// Чем закончился запрос письма.
enum PasswordResetOutcome {
  /// Сервер принял запрос. Существует ли учётная запись — не сообщается.
  sent,

  /// Адрес записан с ошибкой (проверено на устройстве или сервером).
  invalidEmail,

  /// Сервер ограничил частоту запросов (`too-many-requests`).
  tooManyRequests,

  /// Нет связи с сервером: отправку подтвердить не удалось.
  network,

  /// Сервер не ответил за отведённое время — ушло ли письмо, неизвестно.
  timeout,

  /// Прочий отказ сервера (код — в тексте, для администратора).
  failed,
}

/// Исход запроса и текст для человека.
class PasswordResetResult {
  const PasswordResetResult(this.outcome, this.message);

  final PasswordResetOutcome outcome;
  final String message;

  bool get sent => outcome == PasswordResetOutcome.sent;
}

/// Сколько ждать ответа сервера, прежде чем сказать «неизвестно».
const Duration kPasswordResetTimeout = Duration(seconds: 20);

/// Текст успеха — ОН ЖЕ ответ на «нет такого адреса».
///
/// Не «письмо отправлено»: про несуществующий адрес это была бы неправда, а
/// «такого адреса нет» выдало бы, кто зарегистрирован.
const String kPasswordResetSentMessage =
    'Если такой адрес зарегистрирован, письмо отправлено. Откройте почту '
    'этого адреса и перейдите по ссылке из письма, чтобы задать новый '
    'пароль. Письма нет несколько минут — проверьте папку «Спам».';

const String kPasswordResetInvalidEmailMessage =
    'Адрес e-mail записан с ошибкой. Проверьте его: нужен адрес вида '
    'name@mail.kg — без пробелов, с «@» и доменом.';

const String kPasswordResetTooManyMessage =
    'Слишком много запросов на сброс пароля — сервер временно их не '
    'принимает. Подождите несколько минут и попробуйте снова. Если письмо '
    'уже приходило, воспользуйтесь ссылкой из самого последнего.';

const String kPasswordResetNetworkMessage =
    'Нет связи с сервером: отправку письма подтвердить не удалось. '
    'Проверьте интернет и нажмите «Отправить письмо» ещё раз.';

const String kPasswordResetTimeoutMessage =
    'Сервер не ответил вовремя, поэтому неизвестно, ушло ли письмо. '
    'Проверьте почту через несколько минут; если письма нет — отправьте '
    'запрос ещё раз.';

/// Пояснение под полем ввода: письмо уходит в НАСТОЯЩИЙ почтовый ящик.
///
/// Логин сотрудника — адрес e-mail, но ящика за ним может и не быть: адрес
/// задаёт тот, кто заводит сотрудника, и существование ящика никто не
/// проверяет (docs/ibn_sina/PLAN.md §2.9, вопрос 7). Письмо на такой адрес
/// не дойдёт никогда, и человек ждал бы его вечно — поэтому это сказано
/// заранее, а не после.
const String kPasswordResetMailboxNote =
    'Письмо придёт в настоящий почтовый ящик этого адреса. Если такого ящика '
    'нет (адрес для входа выдуман), письмо не дойдёт — тогда обратитесь к '
    'администратору клиники.';

/// Проверка адреса ДО запроса к серверу: `null` — адрес годится, иначе текст
/// ошибки для поля ввода.
String? validateResetEmail(String? raw) {
  final email = (raw ?? '').trim();
  if (email.isEmpty) return 'Введите e-mail, с которым входите в «Цадмир»';
  if (!_emailShape.hasMatch(email)) return kPasswordResetInvalidEmailMessage;
  return null;
}

/// Одна «@», непустые части, точка в домене, без пробелов. Строже здесь не
/// надо: окончательно адрес проверяет сервер (`invalid-email`).
final RegExp _emailShape = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

/// Исход по коду ошибки Firebase Auth (`FirebaseAuthException.code`).
///
/// `user-not-found` и `user-disabled` — это УСПЕХ для экрана: иначе ответ
/// выдавал бы, есть ли сотрудник с таким адресом (см. заголовок файла).
PasswordResetResult passwordResetResultForCode(String code) => switch (code) {
  'user-not-found' || 'user-disabled' => const PasswordResetResult(
    PasswordResetOutcome.sent,
    kPasswordResetSentMessage,
  ),
  'invalid-email' || 'missing-email' => const PasswordResetResult(
    PasswordResetOutcome.invalidEmail,
    kPasswordResetInvalidEmailMessage,
  ),
  'too-many-requests' => const PasswordResetResult(
    PasswordResetOutcome.tooManyRequests,
    kPasswordResetTooManyMessage,
  ),
  'network-request-failed' => const PasswordResetResult(
    PasswordResetOutcome.network,
    kPasswordResetNetworkMessage,
  ),
  _ => PasswordResetResult(
    PasswordResetOutcome.failed,
    'Письмо не отправлено: сервер отказал (код «$code»). Сообщите этот '
    'код администратору клиники.',
  ),
};

/// Исход успешного запроса.
const PasswordResetResult kPasswordResetSent = PasswordResetResult(
  PasswordResetOutcome.sent,
  kPasswordResetSentMessage,
);

/// Исход «сервер не ответил вовремя».
const PasswordResetResult kPasswordResetTimedOut = PasswordResetResult(
  PasswordResetOutcome.timeout,
  kPasswordResetTimeoutMessage,
);
