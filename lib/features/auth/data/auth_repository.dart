import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/cache_reset.dart';
import '../domain/auth_user.dart';
import '../domain/password_reset.dart';
import '../domain/staff_profile.dart';
import 'login_events.dart';

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(FirebaseAuth.instance, FirebaseFirestore.instance),
);

/// Живая подписка на СВОЙ профиль `staff/{uid}` (ТЗ фазы 5, 5.2) — по
/// образцу `currentClinicProvider`.
///
/// ЗАЧЕМ. Раньше профиль читался один раз при входе: смена прав и
/// отключение доходили до открытой вкладки только после перезапуска, а до
/// того кнопки говорили одно, а правила — другое. Чтение своего профиля
/// правила разрешают всегда (`request.auth.uid == uid`), поэтому подписка
/// работает и у отключённого — через неё клиент узнаёт причину и выходит
/// сам. Слушает её `AuthController`.
///
/// Вход Firebase здесь же (`authStateChanges`): выход в другой вкладке
/// того же браузера приходит событием [OwnProfileSignedOut].
///
/// keep-alive и в `kClinicScopedProviders`: вход, выход и смена клиники
/// пересоздают подписку под нового сотрудника. Пересоздание тут же
/// присылает снимок; одинаковый профиль состояние сессии не меняет.
final ownStaffProvider = StreamProvider<OwnProfileEvent>(
  (ref) => ref.watch(authRepositoryProvider).watchOwnProfile(),
);

/// Аутентификация на **Firebase** (email/пароль) + профиль сотрудника в
/// Firestore (коллекция `staff`, документ по uid). Без бэкенда и JWT: клиент
/// логинится напрямую, а права берёт из СОХРАНЁННОГО `staff/{uid}.permissions`
/// — тем же списком, что проверяют правила ([profilePermissions]).
class AuthRepository {
  AuthRepository(
    this._auth,
    this._db, {
    Duration resetTimeout = kPasswordResetTimeout,
    LoginEventRecorder? loginEvents,
  }) : _resetTimeout = resetTimeout,
       _loginEvents = loginEvents ?? LoginEventRecorder(_db);

  final FirebaseAuth _auth;
  final FirebaseFirestore _db;
  final Duration _resetTimeout;

  /// История входов (фаза 5в): пишется только из [login], не из
  /// восстановления сеанса.
  final LoginEventRecorder _loginEvents;

  CollectionReference<Map<String, dynamic>> get _staff =>
      _db.collection('staff');

  /// Вход по email/паролю. После успешной аутентификации собирает [AuthUser]
  /// из профиля staff/{uid}. Кидает [AuthException] с RU-текстом при ошибке.
  ///
  /// Фаза 5в: настоящий вход пишет запись `login_events` и СВОЙ
  /// `last_login_at` (своя узкая ветка правил) — без ожидания сервера, сбой
  /// входу не мешает ([LoginEventRecorder]). Попытка отключённого — запись
  /// `blocked` перед выходом. Восстановление сеанса ([currentUser]) не
  /// пишет ничего: это не вход.
  ///
  /// Других записей в `staff` вход не делает. Раньше здесь стоял `_ensureStaffFields`:
  /// при расхождении он переписывал `role`, `permissions` и `is_superuser`
  /// «по роли». Правила пропускали это только суперу и владельцу — и именно
  /// у них вход молча стирал права, выданные сверх роли (у «Супер-админа»
  /// шаблон пуст, так что явные коды утверждения исчезали при каждом
  /// входе). С фазы 5а права — только из профиля, а запись своих ключей прав
  /// правила запрещают всем.
  Future<AuthUser> login(String email, String password) async {
    final UserCredential cred;
    try {
      cred = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
    } on FirebaseAuthException catch (e) {
      throw _mapAuthError(e);
    }
    final u = cred.user!;
    return _startSession(u.uid, u.email, freshLogin: u);
  }

  /// Текущий вошедший сотрудник по сохранённой Firebase-сессии, либо `null`,
  /// если никто не залогинен.
  Future<AuthUser?> currentUser() async {
    final u = _auth.currentUser;
    if (u == null) return null;
    return _startSession(u.uid, u.email);
  }

  /// Свой профиль одним чтением — БЕЗ установки сессии (`ClinicScope` не
  /// трогается). `null` — никто не вошёл.
  Future<OwnProfileSnapshot?> readOwnProfile() async {
    final u = _auth.currentUser;
    if (u == null) return null;
    final doc = await _staff.doc(u.uid).get();
    return OwnProfileSnapshot(
      uid: u.uid,
      data: doc.data(),
      fromCache: doc.metadata.isFromCache,
      authEmail: u.email,
    );
  }

  /// Поток событий своего профиля для [ownStaffProvider].
  Stream<OwnProfileEvent> watchOwnProfile() => ownProfileEvents(
    _auth.authStateChanges().map(
      (u) => u == null ? null : (uid: u.uid, email: u.email),
    ),
    // includeMetadataChanges: подтверждение сервером ТОГО ЖЕ документа, что
    // лежит в кэше, иначе не приходит вовсе (QueryListener.shouldRaiseEvent,
    // @firebase/firestore 4.8.0: смена одного «из кэша → с сервера» без
    // метаданных не поднимается). А отключение из кэша AuthController
    // нарочно не исполняет и ждёт сервер: без метаданных отключение,
    // пришедшее, пока сессия восстанавливалась, пересозданная подписка
    // отдавала только из кэша — и сотрудник оставался в сессии (ревью 5а).
    // Лишние события метаданных дают равный AuthUser и состояние не меняют.
    (uid, email) => _staff
        .doc(uid)
        .snapshots(includeMetadataChanges: true)
        .map(
          (d) => OwnProfileSnapshot(
            uid: uid,
            data: d.data(),
            fromCache: d.metadata.isFromCache,
            authEmail: email,
          ),
        ),
  );

  /// Время текущего входа (`auth_time` токена, целые секунды Unix) или
  /// `null`, если никто не вошёл или клейма нет.
  ///
  /// [refresh] — сначала принудительно обновить токен (`getIdToken(true)`).
  /// Это проверка V1 (ТЗ, раздел 6): владелец входит тем же аккаунтом на
  /// втором компьютере и на первом жмёт «Обновить сведения о входе» —
  /// изменилось ли время входа старого сеанса, решает, как будет работать
  /// «Завершить все сеансы» (5г).
  Future<int?> currentAuthTimeSec({bool refresh = false}) async {
    final u = _auth.currentUser;
    if (u == null) return null;
    if (refresh) await u.getIdToken(true);
    final token = await u.getIdTokenResult();
    return authTimeSecFromClaims(token.claims);
  }

  /// Клеймы токена текущего входа (`auth_time`, `iat` …) или `null`, если
  /// никто не вошёл (фаза 5г: вердикт сеанса и серверное «сейчас»).
  ///
  /// [forceRefresh] — сначала получить свежий токен у сервера: тогда `iat`
  /// — «сейчас» сервера, и из него берётся поправка часов
  /// (`SessionClock`). Без связи такой вызов не отвечает — зовущий решает,
  /// сколько ждать.
  Future<({String uid, Map<String, dynamic>? claims})?> currentTokenClaims({
    bool forceRefresh = false,
  }) async {
    final u = _auth.currentUser;
    if (u == null) return null;
    final token = await u.getIdTokenResult(forceRefresh);
    return (uid: u.uid, claims: token.claims);
  }

  /// Продление сеанса повторным вводом пароля (фаза 5г, ТЗ 4.4, 5.7):
  /// `reauthenticateWithCredential` обновляет `auth_time` без выхода и без
  /// потери введённого на экране (проверено на эмуляторе, P8). Возвращает
  /// клеймы нового токена. Неверный пароль — [AuthException] словами.
  Future<Map<String, dynamic>?> reauthenticate(String password) async {
    final u = _auth.currentUser;
    final email = u?.email;
    if (u == null || email == null || email.isEmpty) {
      throw const AuthException('Не выполнен вход — продлевать нечего.');
    }
    try {
      await u.reauthenticateWithCredential(
        EmailAuthProvider.credential(email: email, password: password),
      );
    } on FirebaseAuthException catch (e) {
      throw _mapAuthError(e);
    }
    final token = await u.getIdTokenResult(true);
    return token.claims;
  }

  /// uid текущего входа Firebase в этом браузере (`null` — никто не вошёл).
  ///
  /// Вход у вкладок одного браузера общий: пока эта вкладка ждала очередь
  /// записей, в другой могли выйти или войти другим сотрудником. Выход
  /// сверяет этот uid прямо перед `signOut` (`AuthController`).
  String? get currentUid => _auth.currentUser?.uid;

  Future<void> logout() async {
    ClinicScope.clear();
    await _auth.signOut();
  }

  /// Конец сессии ЭТОЙ вкладки без выхода из Firebase.
  ///
  /// Вход Firebase у вкладок одного браузера общий: когда в другой вкладке
  /// вошёл другой сотрудник, эта вкладка закрывает свою сессию, но
  /// `signOut` выкинул бы и его (`AuthController`, `kOtherUserSignedInText`).
  Future<void> endLocalSession() async {
    ClinicScope.clear();
  }

  /// Ограниченно ждёт, пока очередь записей Firestore текущего входа уйдёт
  /// на сервер (подтверждена или отвергнута). `true` — ушла; `false` — не
  /// ушла за [timeout] или ожидание сорвалось (смена входа его отменяет).
  ///
  /// Для выхода — по кнопке, по вердикту (отключён) и по отказу во входе:
  /// пока вход ещё наш, открытые окна получают ответ сервера на свои
  /// записи, а выход узнаёт, можно ли помечать кэш к очистке (ТЗ 5.12,
  /// решение владельца 07.12.2026). И после повторного входа — чтобы забыть
  /// uid, чья очередь была оставлена на этом компьютере.
  ///
  /// Видит очередь только ТЕКУЩЕГО входа (у Firestore она своя на каждый
  /// uid) и не ждёт записей, сделанных после вызова.
  Future<bool> settlePendingWrites(Duration timeout) async {
    try {
      await _db.waitForPendingWrites().timeout(timeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// «Забыли пароль?»: письмо со ссылкой для нового пароля на [rawEmail].
  ///
  /// Никогда не бросает: исход и слова для экрана — в [PasswordResetResult].
  /// Ответ не выдаёт, есть ли сотрудник с таким адресом: «нет такого» и
  /// «отправлено» — один и тот же текст (см. `password_reset.dart`).
  ///
  /// Язык письма — русский: шаблон Firebase берёт язык из `languageCode`
  /// экземпляра, а без него письмо уходило бы на языке проекта по
  /// умолчанию (английском). Не выставился язык (платформа не умеет) —
  /// письмо всё равно отправляем: лучше английское письмо, чем никакого.
  Future<PasswordResetResult> requestPasswordReset(String rawEmail) async {
    final invalid = validateResetEmail(rawEmail);
    if (invalid != null) {
      return PasswordResetResult(PasswordResetOutcome.invalidEmail, invalid);
    }
    final email = rawEmail.trim();
    try {
      try {
        await _auth.setLanguageCode('ru');
      } catch (_) {
        // Язык письма — удобство, не условие отправки.
      }
      await _auth.sendPasswordResetEmail(email: email).timeout(_resetTimeout);
      return kPasswordResetSent;
    } on TimeoutException {
      return kPasswordResetTimedOut;
    } on FirebaseAuthException catch (e) {
      return passwordResetResultForCode(e.code);
    } catch (e) {
      // Не Firebase и не таймаут — всё равно словами, а не красным
      // исключением: экран входа открыт до входа, и `reportError` писать
      // некуда (журнал сбоев требует вошедшего сотрудника).
      return PasswordResetResult(
        PasswordResetOutcome.failed,
        'Письмо не отправлено: непредвиденная ошибка ($e). Сообщите '
        'администратору клиники.',
      );
    }
  }

  /// Начало сессии по профилю: прочитать `staff/{uid}`, решить, пускать ли
  /// ([signInRefusal]), собрать [AuthUser] ([authUserFromProfile]) и
  /// поставить клинику сессии.
  ///
  /// `ClinicScope` ставится ЗДЕСЬ и только здесь (вход и восстановление):
  /// пересборка из подписки и `AuthController.refresh` его не трогают —
  /// иначе владелец, переключённый в другую клинику, возвращался бы в
  /// домашнюю на каждом событии своего профиля.
  ///
  /// Отказ закрывает и вход Firebase. Раньше отключённый сотрудник получал
  /// «Учётная запись отключена», а сессия Firebase оставалась в браузере и
  /// на следующем старте снова упиралась в тот же отказ.
  ///
  /// Перед этим `signOut` — очередь записей ([_settleBeforeRefusal]): сеанс,
  /// восстановленный на старте, мог оставить в ней записи прошлой смены
  /// (браузер закрыли без связи), а после выхода их не проверить.
  ///
  /// [freshLogin] — учётная запись НАСТОЯЩЕГО входа (пароль введён сейчас);
  /// `null` — восстановление сеанса: тогда история входов не пишется.
  Future<AuthUser> _startSession(
    String uid,
    String? email, {
    User? freshLogin,
  }) async {
    final doc = await _staff.doc(uid).get();
    final data = doc.data();
    final refusal = signInRefusal(data);
    if (refusal != null) {
      // Попытка войти в отключённую учётку (ТЗ 4.3, 5.7): запись `blocked`
      // ДО ожидания очереди — ожидание ниже её и отправит, а после
      // `signOut` запись этого uid уже не ушла бы.
      if (freshLogin != null && data != null && data['disabled'] == true) {
        await _loginEvents.recordBlocked(
          freshLogin,
          clinicId: (data['clinic_id'] as String?)?.trim() ?? '',
        );
      }
      await _settleBeforeRefusal(uid);
      // Вход сверяется прямо перед `signOut`, как у «Выйти» (ревью
      // 07.12.2026). Ожидание очереди выше длится до 5 с, а вход у вкладок
      // одного браузера общий: вошёл за эти секунды Y в другой вкладке —
      // `signOut` после отказа X выкидывал бы Y. Вход уже не X — его и не
      // закрываем: X в нём нет.
      if (_auth.currentUser?.uid == uid) {
        try {
          await _auth.signOut();
        } catch (_) {
          // Отказ уже решён профилем; выход — уборка, его сбой не меняет
          // ответа человеку.
        }
      }
      throw AuthException(refusal);
    }
    final user = authUserFromProfile(uid, data!, fallbackEmail: email);
    // Проставляем активную клинику сессии ПЕРЕД возвратом: репозитории берут
    // её из ClinicScope для фильтрации/штампа clinic_id.
    ClinicScope.current = user.clinicId;
    ClinicScope.isPlatformAdmin = user.isPlatformAdmin;
    // Домашняя клиника — по ней ClinicScope.isForeign узнаёт, что владелец
    // платформы смотрит чужую клинику (там запись правила не примут).
    ClinicScope.homeClinic = user.clinicId;
    if (freshLogin != null) {
      unawaited(
        _loginEvents.recordOk(freshLogin, clinicId: user.clinicId ?? ''),
      );
    }
    return user;
  }

  /// Очередь записей [uid] перед выходом по отказу во входе — то же правило,
  /// что у «Выйти» (`AuthController`, решение владельца 07.12.2026): пока
  /// вход ещё его, ограниченно ждём; ушла — uid забыт, не ушла — запомнен, и
  /// старт не сотрёт кэш вместе с этой очередью (`clearCacheIfPending`).
  /// Сначала запоминаем «неизвестно»: прервись всё посреди ожидания — uid
  /// уже записан.
  Future<void> _settleBeforeRefusal(String uid) async {
    await rememberUnsentWrites(uid);
    final drained = await settlePendingWrites(kPendingWritesWait);
    if (_auth.currentUser?.uid != uid) return; // вход сменился — «неизвестно»
    if (drained) {
      await forgetUnsentWrites(uid);
    } else {
      await rememberUnsentWrites(uid, confirmedPending: true);
    }
  }

  /// Оборачивает [FirebaseAuthException] в понятное пользователю RU-сообщение.
  AuthException _mapAuthError(FirebaseAuthException e) {
    final message = switch (e.code) {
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
      _ => e.message ?? 'Ошибка аутентификации (${e.code}).',
    };
    return AuthException(message);
  }
}

/// Понятная пользователю ошибка входа/регистрации (RU-текст в [message]).
class AuthException implements Exception {
  const AuthException(this.message);

  final String message;

  @override
  String toString() => message;
}
