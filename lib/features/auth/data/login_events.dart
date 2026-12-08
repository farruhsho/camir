import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../../core/update/build_id.dart';
import '../../../core/utils/error_reporter.dart';
import '../../audit/data/audit_platform.dart';
import '../../audit/data/audit_writer.dart' show AuditErrorSink;
import '../domain/staff_profile.dart' show authTimeSecFromClaims;

/// История входов, записанных приложением — `login_events/{uid}__{auth_time}`
/// (фаза 5в, ТЗ 3.2, 4.3, 5.7).
///
/// ЧТО ЭТО И ЧЕГО ЭТО НЕ ДАЁТ. Запись пишет КЛИЕНТ и только при НАСТОЯЩЕМ
/// входе (пароль введён на экране входа), а не при восстановлении сеанса на
/// старте: иначе каждое открытие вкладки было бы «входом». Вход в обход
/// приложения или вход, запись которого не дошла, сюда не попадает — экран
/// это говорит. Правила держат то, что могут: запись только о себе, id и
/// `auth_time` — из токена, время — серверное, только создание.
///
/// Первая запись `ok` на проде — проверка V0 (ТЗ раздел 6): правило
/// пропускает её, только если правила видят `auth_time` тем же целым
/// числом, что и клиент.

/// Ключи записи — ровно `hasOnly` правила `loginEventOk`.
const List<String> kLoginEventKeys = <String>[
  'uid',
  'clinic_id',
  'auth_time',
  'at',
  'outcome',
  'user_agent',
  'build_id',
  'platform',
];

/// Исход входа: вошёл.
const String kLoginOk = 'ok';

/// Исход входа: попытка войти в ОТКЛЮЧЁННУЮ учётную запись (профиль есть,
/// `disabled: true`) — приложение не пустило и вышло.
const String kLoginBlocked = 'blocked';

/// Пределы правила: `user_agent` ≤ 300, `build_id` ≤ 80.
const int kLoginUserAgentMax = 300;
const int kLoginBuildIdMax = 80;

/// Id записи — единственный id сеанса, который правила могут проверить:
/// `uid + '__' + string(token.auth_time)`.
String loginEventId(String uid, int authTime) => '${uid}__$authTime';

/// Платформа записи: `web` | `windows` | `other` (список правила).
String loginPlatform({bool? web, TargetPlatform? target}) {
  if (web ?? kIsWeb) return 'web';
  return (target ?? defaultTargetPlatform) == TargetPlatform.windows
      ? 'windows'
      : 'other';
}

String _clip(String s, int max) => s.length <= max ? s : s.substring(0, max);

/// Документ записи входа — только ключи правила.
Map<String, dynamic> buildLoginEvent({
  required String uid,
  required String clinicId,
  required int authTime,
  required String outcome,
  required String userAgent,
  required String buildId,
  required String platform,
  Object? serverTime,
}) => <String, dynamic>{
  'uid': uid,
  'clinic_id': clinicId,
  'auth_time': authTime,
  'at': serverTime ?? FieldValue.serverTimestamp(),
  'outcome': outcome,
  'user_agent': _clip(userAgent, kLoginUserAgentMax),
  'build_id': _clip(buildId, kLoginBuildIdMax),
  'platform': platform,
};

/// Сколько ждать токен с `auth_time`. Вход только что прошёл по сети, токен
/// свежий — ожидание короткое; дольше — запись пропускается, вход не ждёт.
const Duration kLoginTokenTimeout = Duration(seconds: 3);

/// Пишет запись входа и `last_login_at`.
///
/// Никогда не бросает и НЕ ждёт сервер: без связи вход не должен висеть на
/// журнале (ТЗ 5.7 — «сбой не мешает войти и уходит в reportError»).
/// Запись уходит в очередь Firestore; попытку заблокированного выход
/// дожидается сам (очередь перед `signOut`, `AuthRepository`).
class LoginEventRecorder {
  LoginEventRecorder(
    this._db, {
    AuditErrorSink? report,
    Duration tokenTimeout = kLoginTokenTimeout,
    String Function()? userAgent,
    String Function()? platform,
  }) : _report = report ?? reportError,
       _tokenTimeout = tokenTimeout,
       _userAgent = userAgent ?? auditUserAgent,
       _platform = platform ?? loginPlatform;

  final FirebaseFirestore _db;
  final AuditErrorSink _report;
  final Duration _tokenTimeout;
  final String Function() _userAgent;
  final String Function() _platform;

  /// Настоящий вход [user] в клинику [clinicId]: запись `ok` и свой
  /// `last_login_at` (узкая ветка правил `staff`).
  Future<void> recordOk(User user, {required String clinicId}) async {
    await _record(user, clinicId: clinicId, outcome: kLoginOk);
    // Своя узкая ветка правил: только `last_login_at`, временем сервера.
    // Не ждём: подтверждение без связи не пришло бы никогда.
    unawaited(
      writeOwnLastLogin(
        _db,
        user.uid,
      ).then<void>((_) {}, onError: (Object e) => _fail(e, 'last_login')),
    );
  }

  /// Попытка войти в отключённую учётную запись [user]: запись `blocked`.
  /// Вызывать ДО ожидания очереди и `signOut`: после выхода запись этого
  /// uid уже не уйдёт.
  Future<void> recordBlocked(User user, {required String clinicId}) =>
      _record(user, clinicId: clinicId, outcome: kLoginBlocked);

  Future<void> _record(
    User user, {
    required String clinicId,
    required String outcome,
  }) async {
    try {
      if (clinicId.trim().isEmpty) return; // правило требует свою клинику
      final token = await user.getIdTokenResult().timeout(_tokenTimeout);
      final at = authTimeSecFromClaims(token.claims);
      if (at == null) {
        _fail(StateError('в токене нет auth_time'), 'login_event');
        return;
      }
      final data = buildLoginEvent(
        uid: user.uid,
        clinicId: clinicId.trim(),
        authTime: at,
        outcome: outcome,
        userAgent: _userAgent(),
        buildId: kEmbeddedBuildId,
        platform: _platform(),
      );
      unawaited(
        _db
            .collection('login_events')
            .doc(loginEventId(user.uid, at))
            .set(data)
            .then<void>((_) {}, onError: (Object e) => _fail(e, 'login_event')),
      );
    } catch (e) {
      _fail(e, 'login_event');
    }
  }

  void _fail(Object e, String operation) {
    // Модуль «Сотрудники»: история входов — их карточка.
    unawaited(_report(e, module: 'staff', operation: operation));
  }
}

/// Свой последний вход — ЕДИНСТВЕННАЯ запись в `staff` вне писателя 5б в
/// этом файле (своя узкая ветка правил: `touched().hasOnly(['last_login_at'])`,
/// `== request.time`). Сторож `test/p5b_staff_writer_guard_test.dart` знает
/// её по имени.
Future<void> writeOwnLastLogin(FirebaseFirestore db, String uid) => db
    .collection('staff')
    .doc(uid)
    .update(<String, dynamic>{'last_login_at': FieldValue.serverTimestamp()});
