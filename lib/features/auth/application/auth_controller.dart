import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_session.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/auth_repository.dart';
import '../domain/auth_user.dart';
import '../../../core/utils/cache_reset.dart';

enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState(this.status, [this.user]);

  final AuthStatus status;
  final AuthUser? user;

  bool get isAuthenticated => status == AuthStatus.authenticated;
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    // Restore any persisted Firebase session on startup.
    Future.microtask(_restore);
    return const AuthState(AuthStatus.unknown);
  }

  AuthRepository get _repo => ref.read(authRepositoryProvider);

  /// Смена сессии (вход/восстановление/выход) меняет `ClinicScope.current` —
  /// сбрасываем keep-alive-кэш документа активной клиники, чтобы сайдбар и
  /// модульная навигация «перевоплотились» под клинику нового пользователя.
  void _reloadClinicIdentity() => ref.invalidate(currentClinicProvider);

  /// On startup: if Firebase already has a signed-in user (and their staff
  /// profile resolves), go straight to authenticated; otherwise show login.
  Future<void> _restore() async {
    try {
      final user = await _repo.currentUser();
      state = user != null
          ? AuthState(AuthStatus.authenticated, user)
          : const AuthState(AuthStatus.unauthenticated);
    } catch (_) {
      // No session, missing profile, or offline — land on the login screen.
      state = const AuthState(AuthStatus.unauthenticated);
    }
    _reloadClinicIdentity();
  }

  /// Перечитывает профиль текущего сотрудника из Firestore.
  ///
  /// Нужен там, где сотрудник меняет СВОИ данные (реквизиты для бланков):
  /// без этого печать продолжала бы брать реквизиты из сессии, загруженной при
  /// входе. Сбой перечитывания не разлогинивает — остаётся прежний профиль.
  Future<void> refresh() async {
    try {
      final user = await _repo.currentUser();
      if (user != null) state = AuthState(AuthStatus.authenticated, user);
    } catch (_) {
      // Сеть/права — оставляем текущее состояние, экран покажет свою ошибку.
    }
  }

  /// Throws [AuthException] on failure (handled by the login screen).
  Future<void> login(String email, String password) async {
    final user = await _repo.login(email, password);
    state = AuthState(AuthStatus.authenticated, user);
    _resetSessionScope();
  }

  Future<void> logout() async {
    await _repo.logout();
    state = const AuthState(AuthStatus.unauthenticated);
    _resetSessionScope();
    // Инвалидация провайдеров убирает данные ИЗ ПАМЯТИ, но не с диска.
    // Офлайн-персистентность включена без ограничения размера, поэтому каждый
    // прочитанный за смену документ — карты, платежи, результаты — остаётся
    // лежать в IndexedDB (веб) или SQLite (десктоп) после выхода. На общем
    // рабочем месте в регистратуре это картотека клиники на чужом компьютере.
    //
    // Стереть кэш ПРЯМО СЕЙЧАС нельзя: `clearPersistence()` работает только
    // до первого обращения к Firestore либо после `terminate()`, а
    // терминированный экземпляр — синглтон, и следующий вход после него
    // просто не состоялся бы. Поэтому ставим отметку, а чистит её старт
    // приложения (`main.dart`) — до того, как кто-либо успеет что-то
    // прочитать.
    await markCacheClearPending();
  }

  /// Сброс всего, что закешировано под прежнюю сессию.
  ///
  /// Раньше при выходе инвалидировался ТОЛЬКО документ клиники, а живые
  /// подписки на платежи, приёмы, склад и аудит оставались висеть с данными
  /// прежнего пользователя. Для одной клиники это давало показ чужой смены
  /// до перезагрузки стримов; при двух клиниках на одном рабочем месте —
  /// данные соседней клиники. Firestore с включённой офлайн-персистентностью
  /// отдаёт их из локального кэша, не спрашивая сервер, поэтому надеяться на
  /// отказ правил здесь нельзя.
  ///
  /// Тот же список уже применялся при переключении клиники
  /// ([switchActiveClinic]) — выход просто им не пользовался.
  void _resetSessionScope() {
    ref.invalidate(currentClinicProvider);
    invalidateClinicScoped(ref.invalidate);
  }
}
