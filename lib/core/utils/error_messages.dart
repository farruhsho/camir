import 'package:firebase_auth/firebase_auth.dart';

import '../auth/clinic_scope.dart';
import '../auth/clinic_types.dart';
import '../auth/platform_med_access.dart'
    show PlatformMedClosed, kPlatformMedClosedText;
import '../auth/session_verdict.dart';
import '../auth/temp_rights.dart' show TempRightEndingSoon;
import 'server_ack.dart';

/// Переводит технические исключения (Firebase Auth / Firestore и пр.) в понятное
/// пользователю русское сообщение. Единая точка: все catch-блоки экранов и
/// [AsyncValueWidget] прогоняют ошибку через [friendlyError], чтобы сотрудник
/// клиники «Цадмир» никогда не видел англоязычные коды вида
/// `[cloud_firestore/permission-denied] ...`.
///
/// [AuthException] (RU-текст уже в `toString()`) и любые уже-человеческие строки
/// проходят как есть.
String friendlyError(Object? error) {
  if (error == null) return 'Произошла неизвестная ошибка.';

  // Своё сообщение — уже написанное для кассира и уже точное. Ставим его до
  // всех разборов кода, чтобы никакое совпадение по ключевому слову не
  // подменило его общей фразой «нет связи»: разница между «нет связи» и «не
  // проводите повторно» здесь стоит двойного списания.
  if (error is WriteNotConfirmed) return error.toString();
  // Временное право кончается (5е): свой текст, ничего не записано.
  if (error is TempRightEndingSoon) return error.toString();
  // Медданные чужой клиники закрыты для владельца платформы (5ж): запрос
  // не делался, причина — словами, не «Недостаточно прав».
  if (error is PlatformMedClosed) return error.toString();

  if (error is FirebaseAuthException) {
    return switch (error.code) {
      'invalid-email' => 'Некорректный email.',
      'user-disabled' =>
        'Учётная запись отключена. Обратитесь к администратору.',
      'user-not-found' ||
      'wrong-password' ||
      'invalid-credential' => 'Неверный email или пароль.',
      'email-already-in-use' => 'Этот email уже занят.',
      'weak-password' => 'Слишком простой пароль (минимум 6 символов).',
      'operation-not-allowed' =>
        'Вход по email/паролю отключён в настройках Firebase.',
      'too-many-requests' => 'Слишком много попыток. Повторите позже.',
      'network-request-failed' =>
        'Нет связи с сервером. Проверьте интернет-соединение.',
      _ => error.message ?? 'Ошибка аутентификации (${error.code}).',
    };
  }

  if (error is FirebaseException) {
    return switch (error.code) {
      'permission-denied' =>
        SessionEnd.reason ??
            _foreignClinicMessage() ??
            _clinicLockMessage() ??
            'Недостаточно прав для этого действия.',
      'unavailable' || 'network-request-failed' =>
        'Нет связи с сервером. Проверьте интернет-соединение.',
      'not-found' => 'Запись не найдена (возможно, уже удалена).',
      'already-exists' => 'Такая запись уже существует.',
      'deadline-exceeded' => 'Сервер не ответил вовремя. Повторите попытку.',
      'resource-exhausted' => 'Превышен лимит запросов. Повторите позже.',
      // Firestore отвечает failed-precondition и когда запросу НУЖЕН
      // индекс, которого нет или который ещё строится (несколько минут после
      // выкатки). Фраза «операция невозможна в текущем состоянии данных»
      // тут вводила в заблуждение: с данными всё в порядке, и человек начинал
      // искать, что он сделал не так.
      'failed-precondition' when _isIndexError(error) =>
        'Сервер ещё готовит данные для этого раздела (строится индекс). '
            'Обычно это занимает несколько минут — повторите чуть позже.',
      'failed-precondition' =>
        'Операция невозможна в текущем состоянии данных.',
      'unauthenticated' => 'Сессия истекла. Войдите заново.',
      _ => error.message ?? 'Ошибка сервера (${error.code}).',
    };
  }

  // Fallback: тип не распознан. На Flutter web ошибки Firebase иногда приходят
  // не типизированными (обёртка JS-Future «Dart exception thrown from converted
  // Future…»), поэтому распознаём известные коды/слова прямо в тексте, чтобы
  // сотрудник всё равно увидел понятное русское сообщение, а не англ. код.
  final raw = error.toString();
  final lower = raw.toLowerCase();
  if (lower.contains('permission-denied') ||
      lower.contains('insufficient permission')) {
    // Сеанс закрыт вердиктом (доступ закрыт, вход закончился) — причина, а
    // не «Недостаточно прав»: открытые экраны успевают получить отказ правил
    // за мгновение до выхода (ТЗ фазы 5, 5.2).
    return SessionEnd.reason ??
        _foreignClinicMessage() ??
        _clinicLockMessage() ??
        'Недостаточно прав. Проверьте роль сотрудника и правила доступа '
            'Firestore (см. README → Bootstrap).';
  }
  if (lower.contains('unauthenticated')) {
    return 'Сессия истекла. Войдите заново.';
  }
  if (lower.contains('unavailable') ||
      lower.contains('network') ||
      lower.contains('offline')) {
    return 'Нет связи с сервером. Проверьте интернет-соединение.';
  }
  if (lower.contains('failed-precondition') || lower.contains('index')) {
    return 'Операция временно недоступна: возможно, ещё строится индекс '
        'Firestore. Повторите чуть позже.';
  }
  if (lower.contains('not-found')) {
    return 'Запись не найдена (возможно, уже удалена).';
  }
  if (lower.contains('converted future')) {
    return 'Не удалось выполнить операцию. Проверьте доступ и соединение.';
  }

  // AuthException.toString() и прочие уже дают человеко-читаемый текст; срезаем
  // возможный технический префикс вида `Error: ` / `[plugin/code] `.
  final text = raw
      .replaceFirst(RegExp(r'^Error:\s*'), '')
      .replaceFirst(RegExp(r'^\[[^\]]+\]\s*'), '');
  return text.isEmpty ? 'Произошла ошибка. Повторите попытку.' : text;
}

/// Текст отказа правил для владельца платформы в ЧУЖОЙ клинике
/// ([ClinicScope.isForeign]) или `null`.
///
/// ЗАЧЕМ. Владелец, переключившийся в клинику-арендатора, видел там кнопки
/// записи, а сервер отвечал «Недостаточно прав для этого действия» — человек
/// с самыми широкими правами в системе читал, что прав у него нет, и не
/// узнавал настоящей причины: операционные данные правила дают писать
/// только в домашнюю клинику (`createSameClinic()`), чужую — только читать.
/// Текст говорит, ЧТО закрыто и КУДА переключиться, и не обещает, что дело
/// в записи: отказ мог быть и на чтении выключенного модуля.
const String kForeignClinicDeniedMessage =
    'Сервер отказал: вы смотрите чужую клинику как владелец платформы — '
    'здесь только просмотр. Записи пациентов, приёмов, денег и справочников '
    'вносятся только в вашей домашней клинике; сотрудников, настройки '
    'клиники и реестр клиник можно вести и отсюда.';

String? _foreignClinicMessage() {
  if (!ClinicScope.isForeign) return null;
  // Медданные этой клиники закрыты для владельца (5ж): отказ чтения —
  // скорее всего, из-за этого; сказано обе причины.
  return ClinicScope.medicalClosed
      ? '$kForeignClinicDeniedMessage $kPlatformMedClosedText'
      : kForeignClinicDeniedMessage;
}

/// Причина отказа правил, если клиника закрыта на запись целиком.
///
/// Правила отклоняют запись неоплаченной или приостановленной клиники тем же
/// permission-denied, что и нехватку права. Раньше сотрудник читал
/// «Недостаточно прав» и шёл к администратору выяснять роль, хотя дело в
/// оплате платформы. Владельца платформы правила не ограничивают — его отказ
/// означает настоящую нехватку права, и ему причину не подменяем.
///
/// Что именно отклонено (запись или чтение выключенного модуля), из ответа не
/// узнать, поэтому текст называет режим клиники, а не угадывает действие.
String? _clinicLockMessage() {
  if (ClinicScope.isPlatformAdmin) return null;
  return switch (ClinicScope.accessLevel) {
    ClinicAccessLevel.readOnly when ClinicScope.paidUntilUnreadable =>
      'Срок оплаты клиники не распознан — внесение записей закрыто. '
          'Обратитесь к владельцу платформы.',
    ClinicAccessLevel.readOnly =>
      'Оплата платформы истекла — клиника в режиме только просмотра: новые '
          'записи и изменения не вносятся. Обратитесь к владельцу платформы.',
    ClinicAccessLevel.suspended =>
      'Доступ клиники приостановлен — обратитесь к владельцу платформы.',
    _ => null,
  };
}

/// Отказ из-за отсутствующего или строящегося индекса.
bool _isIndexError(FirebaseException e) {
  final m = (e.message ?? '').toLowerCase();
  return m.contains('index');
}
