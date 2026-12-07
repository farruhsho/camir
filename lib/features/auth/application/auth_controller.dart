import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_session.dart';
import '../../../core/auth/session_verdict.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/auth_repository.dart';
import '../domain/auth_user.dart';
import '../domain/staff_profile.dart';
import '../../../core/utils/cache_reset.dart';

enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState(this.status, [this.user, this.exitReason]);

  final AuthStatus status;
  final AuthUser? user;

  /// Почему сессия закрыта без нажатия «Выйти» (доступ закрыт, вход
  /// закончился в другой вкладке, профиль не пускает) — экран входа
  /// показывает это словами. `null` — выход по кнопке или входа не было.
  final String? exitReason;

  bool get isAuthenticated => status == AuthStatus.authenticated;
}

/// Сколько выход по вердикту (отключён, профиля нет) ждёт очередь записей
/// Firestore, пока вход ещё наш (ТЗ 5.12). Столько же ждёт очистка кэша на
/// старте (`kPendingWritesWait`): при живой связи очередь уходит почти
/// сразу, а дольше держать на экране сессию, которой база уже отказывает,
/// незачем.
const Duration kExitPendingWritesWait = Duration(seconds: 5);

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    // Свой профиль — живой (ТЗ фазы 5, 5.2): смена прав доходит до кнопок,
    // отключение — до выхода, за секунды, а не после перезапуска.
    ref.listen<AsyncValue<OwnProfileEvent>>(ownStaffProvider, (_, next) {
      // Только СВЕЖЕЕ событие. Пересоздание подписки (вход, выход, смена
      // клиники — провайдер в списке сброса) переводит её в «загрузку», а
      // Riverpod держит в ней ПРЕЖНЕЕ событие (`valueOrNull`). Без этой
      // проверки оно обрабатывалось заново: «никто не вошёл», оставшееся
      // от прошлого «Выйти», выкидывало следующего сотрудника сразу после
      // входа на том же компьютере, а старый снимок откатывал только что
      // сохранённую «Мою подпись». Ошибка подписки (сеть, токен) — тоже не
      // вердикт: остаёмся как есть, граница всё равно в правилах.
      if (next.isLoading || next.hasError) return;
      final event = next.valueOrNull;
      if (event != null) _onOwnProfile(event);
    });
    // Restore any persisted Firebase session on startup.
    Future.microtask(_restore);
    return const AuthState(AuthStatus.unknown);
  }

  AuthRepository get _repo => ref.read(authRepositoryProvider);

  /// Идёт выход: события подписки (наш же `signOut` присылает «никто не
  /// вошёл», и иногда раньше, чем `signOut` вернул управление) не должны
  /// запускать второй выход и подменять его причину.
  bool _ending = false;

  /// Чья сессия закрывается по вердикту прямо сейчас ([_endSession] ждёт
  /// очередь записей). События ЕЁ профиля в это время выход не повторяют и
  /// причину не подменяют; сессию другого сотрудника, вошедшего за это
  /// время в этой вкладке, они не касаются.
  String? _endingFor;

  /// Смена сессии (вход/восстановление/выход) меняет `ClinicScope.current` —
  /// сбрасываем keep-alive-кэш документа активной клиники, чтобы сайдбар и
  /// модульная навигация «перевоплотились» под клинику нового пользователя.
  void _reloadClinicIdentity() => ref.invalidate(currentClinicProvider);

  /// On startup: if Firebase already has a signed-in user (and their staff
  /// profile resolves), go straight to authenticated; otherwise show login.
  Future<void> _restore() async {
    try {
      final user = await _repo.currentUser();
      if (user != null) SessionEnd.reason = null;
      state = user != null
          ? AuthState(AuthStatus.authenticated, user)
          : const AuthState(AuthStatus.unauthenticated);
    } on AuthException catch (e) {
      // Профиль не пускает (отключён, нет роли и прав…): причина — на
      // экране входа. Раньше восстановление молча показывало пустой вход,
      // и отключённый сотрудник не узнавал, почему его «выкинуло».
      state = AuthState(AuthStatus.unauthenticated, null, e.message);
    } catch (_) {
      // No session, missing profile, or offline — land on the login screen.
      state = const AuthState(AuthStatus.unauthenticated);
    }
    _reloadClinicIdentity();
    // Подписка могла начаться до того, как сессия восстановилась, и её
    // события тогда пропущены (состояние было «неизвестно») — начинаем её
    // заново под восстановленного сотрудника.
    ref.invalidate(ownStaffProvider);
  }

  /// Перечитывает профиль текущего сотрудника из Firestore.
  ///
  /// Нужен там, где сотрудник меняет СВОИ данные (реквизиты для бланков):
  /// печать не должна ждать события подписки. Сбой перечитывания не
  /// разлогинивает — остаётся прежний профиль.
  ///
  /// Обновляет ПРОФИЛЬ, а не скоуп сессии: собирает [AuthUser] той же
  /// чистой функцией, что и подписка ([authUserFromProfile]), и
  /// `ClinicScope` не трогает. Раньше refresh шёл через `currentUser()`,
  /// который ставил `ClinicScope.current` в домашнюю клинику: у владельца
  /// платформы, переключённого в клинику B, сохранение своей подписи молча
  /// возвращало скоуп в A, а документ клиники и keep-alive списки оставались
  /// от B — новые записи штамповались `clinic_id` клиники A поверх данных B
  /// на экране. Тогда скоуп восстанавливали после чтения; теперь его просто
  /// не трогают.
  ///
  /// Снимок применяется, только если он профиля ТЕКУЩЕЙ сессии. Чтение,
  /// начатое под прежним сотрудником (пока оно шло, в этой вкладке нажали
  /// «Выйти» и вошёл другой), опоздало, а не говорит о смене входа: с тех
  /// пор как чужой uid подписки закрывает сессию ([_onOwnProfile]), без
  /// этой сверки оно выкидывало бы нового сотрудника.
  Future<void> refresh() async {
    final OwnProfileSnapshot? snap;
    try {
      snap = await _repo.readOwnProfile();
    } catch (_) {
      // Сеть/права — оставляем текущее состояние, экран покажет свою ошибку.
      return;
    }
    if (snap != null && snap.uid == state.user?.id) _onOwnProfile(snap);
  }

  /// Событие своего профиля → состояние сессии (ТЗ фазы 5, 5.2).
  ///
  /// * Никто не вошёл в Firebase (выход в другой вкладке этого браузера) —
  ///   выход и здесь, с причиной.
  /// * Снимок ДРУГОГО uid — вход Firebase в этом браузере сменился на
  ///   другого сотрудника (ревью 5а). Поток профиля отменяет прежнюю
  ///   подписку при каждом событии входа, так что «от прежней подписки»
  ///   такой снимок быть не может — а раньше он так и считался и
  ///   отбрасывался: вкладка показывала X, а запросы и `created_by` шли от
  ///   имени Y. Сессия закрывается без `signOut`: вход Firebase общий.
  /// * Отключён или профиля нет — выход с причиной, но только по снимку,
  ///   который ПОДТВЕРДИЛ СЕРВЕР: кэш браузера мог остаться от вчерашней
  ///   блокировки, уже снятой, — выкинуть работающего по устаревшему кэшу
  ///   нельзя. Офлайн правила всё равно ничего не отдадут, а со связью
  ///   придёт серверный снимок.
  /// * Иначе — новый [AuthUser] из снимка, и только если он НЕ РАВЕН
  ///   текущему. Каждое новое состояние перезапускает провайдеры, которые
  ///   следят за сессией без `select` (финансы, касса), и они заново читают
  ///   данные из общей квоты: событие с тем же профилем (переподписка при
  ///   смене клиники, своя подпись) не должно стоить ничего.
  void _onOwnProfile(OwnProfileEvent event) {
    if (_ending) return;
    final session = state.isAuthenticated ? state.user : null;
    if (session == null) return;
    if (_endingFor == session.id) return;
    switch (event) {
      case OwnProfileSignedOut():
        unawaited(_endSession(kSignedOutElsewhereText, signedInHere: false));
      case OwnProfileSnapshot(
        :final uid,
        :final data,
        :final fromCache,
        :final authEmail,
      ):
        if (uid != session.id) {
          unawaited(_endSession(kOtherUserSignedInText, signedInHere: false));
          return;
        }
        final verdict = sessionVerdict(data);
        if (verdict is SessionDisabled) {
          if (!fromCache) unawaited(_endSession(sessionEndText(verdict)));
          return;
        }
        final next = authUserFromProfile(uid, data!, fallbackEmail: authEmail);
        if (next == session) return;
        state = AuthState(AuthStatus.authenticated, next);
    }
  }

  /// Закрыть сессию не по кнопке, а по вердикту: тот же путь, что
  /// [logout] (сброс провайдеров, отметка «стереть кэш»), плюс причина —
  /// на экран входа и в [SessionEnd] для `friendlyError`. Повторный вызов
  /// во время выхода отсекает [_onOwnProfile] (`_endingFor`, `_ending`).
  ///
  /// Очередь записей (ТЗ 5.12). Офлайн-персистентность: запись ложится в
  /// очередь и уходит на сервер позже. Раньше выход по вердикту был
  /// мгновенным: окно оплаты исчезало вместе с ответом сервера на свою
  /// запись, а экран выхода молчал, что что-то могло не дойти, — и кассир
  /// считал оплату проведённой.
  /// * [signedInHere] — вход Firebase ещё наш (отключён, профиля нет):
  ///   ограниченно ждём очередь, пока экран на месте — открытые окна
  ///   получают ответ сервера на свои записи (отказ правил — причиной, через
  ///   [SessionEnd]). Не ушла за [kExitPendingWritesWait] — экран выхода
  ///   говорит об этом ([kUnsentWritesText]). Выход — с `signOut`.
  /// * Иначе (выход или вход другого в другой вкладке) — очередь прежнего
  ///   входа не дождаться и не проверить: сказано «если были»
  ///   ([kUnsentWritesUnknownText]), а `signOut` не нужен — вход Firebase
  ///   уже не наш, и выход отсюда закрыл бы вход того, кто вошёл.
  /// Какие именно ДЕНЕЖНЫЕ записи не дошли (список «НЕ записан: проведите
  /// заново») — подэтап 5г; клиент 5а этого не знает и не придумывает.
  Future<void> _endSession(String reason, {bool signedInHere = true}) async {
    final sessionId = state.user?.id;
    _endingFor = sessionId;
    SessionEnd.reason = reason;
    try {
      var shown = '$reason\n\n$kUnsentWritesUnknownText';
      if (signedInHere) {
        final settled = await _repo.settlePendingWrites(kExitPendingWritesWait);
        // Пока ждали, в этой вкладке нажали «Выйти» и вошёл ДРУГОЙ
        // сотрудник: его сессию этот вердикт не касается.
        if (state.isAuthenticated && state.user?.id != sessionId) return;
        shown = settled ? reason : '$reason\n\n$kUnsentWritesText';
      }
      await logout(reason: shown, signOut: signedInHere);
    } finally {
      if (_endingFor == sessionId) _endingFor = null;
    }
  }

  /// Throws [AuthException] on failure (handled by the login screen).
  Future<void> login(String email, String password) async {
    // Причина прошлого выхода к новой попытке входа не относится: отказ
    // правил теперь — снова «недостаточно прав», а не «доступ закрыт».
    SessionEnd.reason = null;
    final user = await _repo.login(email, password);
    state = AuthState(AuthStatus.authenticated, user);
    _resetSessionScope();
  }

  /// [reason] — почему сессия закрыта не по кнопке «Выйти» ([_endSession]).
  ///
  /// [signOut] `false` — закрыть только сессию этой вкладки: вход Firebase
  /// уже не наш (выход или вход другого сотрудника в другой вкладке того же
  /// браузера), и `signOut` отсюда закрыл бы и его вход.
  Future<void> logout({String? reason, bool signOut = true}) async {
    _ending = true;
    try {
      await (signOut ? _repo.logout() : _repo.endLocalSession());
    } finally {
      _ending = false;
    }
    state = AuthState(AuthStatus.unauthenticated, null, reason);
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
  ///
  /// Через КОНТЕЙНЕР, а не `ref.invalidate`. Отладочная проверка Riverpod
  /// в `ref.invalidate` сначала СОЗДАЁТ каждый провайдер списка, чтобы
  /// искать круговую зависимость, — а пятеро из них (дашборд, касса,
  /// финансы, достройка индекса) следят за этим же контроллером. В
  /// отладочной сборке выход падал с CircularDependencyError, а с фазы 5а
  /// сюда же ведёт выход по вердикту подписки (отключение, выход в другой
  /// вкладке) — его не проверить тестом, который падает на самой проверке.
  /// Контейнер сбрасывает только созданные провайдеры, как и задумано
  /// списком («no-op, если не активны»), и в выпускной сборке поведение то
  /// же.
  void _resetSessionScope() {
    final container = ref.container;
    container.invalidate(currentClinicProvider);
    invalidateClinicScoped(container.invalidate);
  }
}
