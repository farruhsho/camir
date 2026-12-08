import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';

import '../../../core/auth/session_clock.dart';

/// Метка «сеансы до этого момента недействительны» — `sessions_valid_after`
/// (фаза 5г, docs/ibn_sina/PHASE5_TZ.md: 3.1, 4.4, 5.6, 5.7).
///
/// ОТКУДА ЗНАЧЕНИЕ. Из серверных часов, а не из часов компьютера: перед
/// записью токен обновляется принудительно (`getIdTokenResult(true)`), и
/// метка = `iat` — секунды выдачи токена сервером. Правила принимают метку
/// в окне `[request.time − 300 с; request.time]`, целым числом. Так метка
/// проходит и на компьютере, чьи часы спешат (часы ПК дали бы «будущее» —
/// отказ), и отсекает входы последних секунд на компьютере, чьи часы
/// отстают. Перечитывать свою запись и писать метку второй раз не нужно.
///
/// Без связи свежего токена нет — метку взять неоткуда: действие
/// («Завершить все сеансы», «Разблокировать») отвечает словами, а не
/// висит.

/// Сколько ждать свежий токен.
const Duration kSessionMarkTimeout = Duration(seconds: 10);

/// Метку взять неоткуда (нет связи с сервером входа или токен без `iat`).
class SessionMarkUnavailable implements Exception {
  const SessionMarkUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Свежая метка — `iat` принудительно обновлённого токена [user].
///
/// Токен — СВОЙ (того, кто пишет метку): заодно он даёт поправку часов этой
/// вкладке ([SessionClock.note], `fresh`).
Future<int> freshSessionMarkSec(
  User? user, {
  Duration timeout = kSessionMarkTimeout,
}) async {
  if (user == null) {
    throw const SessionMarkUnavailable('Не выполнен вход.');
  }
  final IdTokenResult token;
  try {
    token = await user.getIdTokenResult(true).timeout(timeout);
  } on TimeoutException {
    throw const SessionMarkUnavailable(
      'Нет связи с сервером входа: время отметки взять неоткуда, ничего не '
      'записано. Повторите, когда появится связь.',
    );
  }
  final iat = iatSecFromClaims(token.claims);
  if (iat == null) {
    throw const SessionMarkUnavailable(
      'Сервер входа не сообщил время — ничего не записано. Повторите позже.',
    );
  }
  SessionClock.note(token.claims, forUid: user.uid, fresh: true);
  return iat;
}

/// Поля метки для записи в профиль, каким он лежит в базе ([before]).
///
/// Метка только растёт (правило `sessMarkOk`: не меньше прежней, РАВНАЯ
/// допускается, и не позже «сейчас» сервера). Если в профиле уже лежит
/// целая метка не меньше [iat] (её поставил кто-то в эту же секунду или
/// чуть позже), пишется она же: «+1 с» могло бы оказаться «в будущем» по
/// часам сервера, и правила отказали бы. Входы до лежащей метки и так
/// завершены — значение то же, меняется только автор.
///
/// [mustChange] — разблокировка: правило `unblockMarkOk` требует ИЗМЕНЁННУЮ
/// метку. Тогда при лежащей метке не меньше [iat] — на секунду позже неё
/// (редкий случай; если сервер сочтёт это «будущим», будет отказ словами,
/// ничего не записано — повторить через секунду).
///
/// Метка неверного типа (заведённая в обход) чинится целым числом — правила
/// это разрешают.
Map<String, Object?> sessionMarkFields({
  required int iat,
  required Map<String, dynamic> before,
  required String? actorUid,
  bool mustChange = false,
}) {
  final old = before['sessions_valid_after'];
  final int v;
  if (old is int && old >= iat) {
    v = mustChange ? old + 1 : old;
  } else {
    v = iat;
  }
  return <String, Object?>{
    'sessions_valid_after': v,
    'sessions_valid_after_by': actorUid,
  };
}
