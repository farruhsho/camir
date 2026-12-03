import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/role_catalog.dart';
import '../domain/auth_user.dart';
import '../domain/password_reset.dart';

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(FirebaseAuth.instance, FirebaseFirestore.instance),
);

/// Аутентификация на **Firebase** (email/пароль) + профиль сотрудника в
/// Firestore (коллекция `staff`, документ по uid). Без бэкенда и JWT: клиент
/// логинится напрямую, а роль читает из `staff/{uid}.role` и раскрывает в
/// permission-коды через [permissionsForRole].
class AuthRepository {
  AuthRepository(
    this._auth,
    this._db, {
    Duration resetTimeout = kPasswordResetTimeout,
  }) : _resetTimeout = resetTimeout;

  final FirebaseAuth _auth;
  final FirebaseFirestore _db;
  final Duration _resetTimeout;

  CollectionReference<Map<String, dynamic>> get _staff =>
      _db.collection('staff');

  /// Вход по email/паролю. После успешной аутентификации собирает [AuthUser]
  /// из профиля staff/{uid}. Кидает [AuthException] с RU-текстом при ошибке.
  Future<AuthUser> login(String email, String password) async {
    try {
      final cred = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = await _userFromUid(cred.user!.uid, cred.user!.email);
      // Best-effort: досоздать поля прав в staff/{uid}, чтобы firestore.rules
      // могли гейтить по is_superuser/permissions. Пишется, только если поля
      // отличаются; под прод-правилами разрешено лишь супер-админам (иначе
      // отказ проглатывается, права уже проставлены при повышении через консоль).
      await _ensureStaffFields(cred.user!.uid, user);
      return user;
    } on FirebaseAuthException catch (e) {
      throw _mapAuthError(e);
    }
  }

  /// Текущий вошедший сотрудник по сохранённой Firebase-сессии, либо `null`,
  /// если никто не залогинен.
  Future<AuthUser?> currentUser() async {
    final u = _auth.currentUser;
    if (u == null) return null;
    return _userFromUid(u.uid, u.email);
  }

  Future<void> logout() async {
    ClinicScope.clear();
    await _auth.signOut();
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

  /// Собирает [AuthUser] из документа staff/{uid}. Понятная ошибка, если
  /// профиль/роль не заведены. Супер-флаг берётся ИСКЛЮЧИТЕЛЬНО из серверного
  /// поля `is_superuser` (его выставляет супер-админ через консоль) — НЕ из
  /// имени роли: иначе самостоятельно записанная роль `Супер-админ` подняла бы
  /// клиентскую сессию до супера (см. защиту self-create в firestore.rules).
  /// Супер входит даже без заполненного `role` (bootstrap первого админа).
  Future<AuthUser> _userFromUid(String uid, String? email) async {
    final doc = await _staff.doc(uid).get();
    final data = doc.data();
    if (data == null) {
      throw const AuthException(
        'Профиль сотрудника не найден. Обратитесь к администратору для '
        'создания учётной записи и назначения роли.',
      );
    }
    if (data['disabled'] == true) {
      throw const AuthException(
        'Учётная запись отключена. Обратитесь к администратору.',
      );
    }
    final role = (data['role'] as String?)?.trim() ?? '';
    final isSuper = data['is_superuser'] == true;
    // Платформенный админ — ТОЛЬКО по явному флагу.
    //
    // Раньше здесь стояло «|| isSuper», и комментарий уверял, что изоляция
    // данных пациентов сохраняется. Это было неправдой: правила читают
    // операционные коллекции как `sameClinic() || isPlatform()`, поэтому флаг
    // снимал изоляцию ЧТЕНИЯ, а не только открывал реестр клиник. Супер-админ
    // клиники-арендатора видел картотеку соседней клиники.
    //
    // Разграничение: is_superuser — полная власть ВНУТРИ своей клиники,
    // is_platform_admin — власть НАД клиниками (реестр, заведение админов
    // арендаторам). Арендатору второй флаг не выдаётся никогда.
    final isPlatformAdmin = data['is_platform_admin'] == true;
    final clinicId = (data['clinic_id'] as String?)?.trim() ?? '';
    // Мульти-клиничность: без назначенной клиники нет доступа к данным. Супер и
    // платформенный админ входят и без клиники (bootstrap / управление
    // клиниками); их операционные запросы всё равно ограничены ClinicScope.
    if (clinicId.isEmpty && !isSuper && !isPlatformAdmin) {
      throw const AuthException(
        'Сотруднику не назначена клиника. Обратитесь к администратору.',
      );
    }
    // Роль обязательна для обычных сотрудников. Супер и платформенный админ
    // входят и без роли (bootstrap первого админа / управление клиниками).
    if (role.isEmpty && !isSuper && !isPlatformAdmin) {
      throw const AuthException(
        'Сотруднику не назначена роль. Обратитесь к администратору.',
      );
    }
    // Платформенному админу динамически выдаём право на управление клиниками —
    // в каталоге ролей оно НЕ прописано (см. role_catalog.dart).
    final basePerms = permissionsForRole(role);
    final permissions = isPlatformAdmin && !basePerms.contains('clinics.manage')
        ? <String>[...basePerms, 'clinics.manage']
        : basePerms;
    // Проставляем активную клинику сессии ПЕРЕД возвратом: репозитории берут её
    // из ClinicScope для фильтрации/штампа clinic_id.
    ClinicScope.current = clinicId.isEmpty ? null : clinicId;
    ClinicScope.isPlatformAdmin = isPlatformAdmin;
    // Домашняя клиника — по ней ClinicScope.isForeign узнаёт, что владелец
    // платформы смотрит чужую клинику (там запись правила не примут).
    ClinicScope.homeClinic = clinicId.isEmpty ? null : clinicId;
    return AuthUser(
      id: uid,
      email: (data['email'] as String?) ?? email ?? '',
      fullName: (data['full_name'] as String?) ?? '',
      roles: role.isEmpty ? const <String>[] : <String>[role],
      permissions: permissions,
      isSuperuser: isSuper,
      clinicId: clinicId.isEmpty ? null : clinicId,
      isPlatformAdmin: isPlatformAdmin,
      position: _trimmedOrNull(data['position']),
      signaturePng: _trimmedOrNull(data['signature_png']),
    );
  }

  /// Непустая обрезанная строка либо `null` (поля профиля необязательны).
  static String? _trimmedOrNull(dynamic v) {
    final s = v?.toString().trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  /// Best-effort синхронизация полей прав в staff/{uid} (role, permissions,
  /// is_superuser), чтобы firestore.rules могли гейтить по ним. Пишет только при
  /// расхождении и НЕ роняет вход при отказе (под прод-правилами обновлять чужой/
  /// свой staff-док может лишь супер-админ; обычным сотрудникам права уже
  /// проставил супер-админ при повышении через консоль). Штампует
  /// updated_by/updated_at по контракту.
  Future<void> _ensureStaffFields(String uid, AuthUser user) async {
    try {
      final snap = await _staff.doc(uid).get();
      final data = snap.data() ?? const <String, dynamic>{};
      final storedPerms = (data['permissions'] as List?)?.cast<Object?>();
      final storedSuper = data['is_superuser'] == true;
      final wantPerms = user.permissions;
      final samePerms =
          storedPerms != null &&
          storedPerms.length == wantPerms.length &&
          storedPerms.map((e) => '$e').toSet().containsAll(wantPerms);
      if (samePerms && storedSuper == user.isSuperuser) return; // уже синхронно
      await _staff.doc(uid).set(<String, dynamic>{
        'role': user.roles.isEmpty ? '' : user.roles.first,
        'permissions': wantPerms,
        'is_superuser': user.isSuperuser,
        'updated_by': uid,
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {
      // Отказ правил/офлайн — вход не блокируем.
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
