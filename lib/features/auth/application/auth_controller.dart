import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_session.dart';
import '../../../core/auth/session_clock.dart';
import '../../../core/auth/session_verdict.dart';
import '../../../core/auth/temp_rights.dart';
import '../../../core/utils/unconfirmed_money.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/auth_repository.dart';
import '../domain/auth_user.dart';
import '../domain/staff_profile.dart';
import '../../../core/utils/cache_reset.dart';
import '../../audit/data/audit_writer.dart' show AuditSession;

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

/// Сколько выход — по кнопке «Выйти» и по вердикту (отключён, профиля нет)
/// — ждёт очередь записей Firestore, пока вход ещё наш (ТЗ 5.12, решение
/// владельца 07.12.2026). Столько же ждёт очистка кэша на старте
/// (`kPendingWritesWait`): при живой связи очередь уходит почти сразу, а
/// дольше держать на экране сессию, которой база уже отказывает (или из
/// которой человек уже решил выйти), незачем. Это предел ВСЕГО ожидания
/// выхода, вместе с повторной проверкой ([AuthController.logout]).
const Duration kExitPendingWritesWait = Duration(seconds: 5);

/// Как часто вкладка ищет брошенный выход своего сотрудника (ревью
/// 07.12.2026, вторая вкладка): см. [abandonedExitWatchProvider].
const Duration kAbandonedExitCheckEvery = Duration(seconds: 2);

/// Насколько давней должна быть отметка «Выйти», чтобы другая вкладка
/// сочла выход брошенным: всё ожидание выхода ([kExitPendingWritesWait]) и
/// ещё 3 с на `signOut` и записи в хранилище браузера. Раньше нельзя —
/// живая вкладка, которая ещё выходит, должна успеть закончить сама. С
/// шагом проверки [kAbandonedExitCheckEvery] выход заканчивается через 8–10
/// с после нажатия.
final Duration kAbandonedExitAfter =
    kExitPendingWritesWait + const Duration(seconds: 3);

/// Настройка проверки брошенного выхода: шаг [every] и давность отметки
/// [after].
class AbandonedExitWatch {
  const AbandonedExitWatch({required this.every, required this.after});

  final Duration every;
  final Duration after;
}

/// Проверка брошенного выхода — только в вебе (`null` — выключена).
///
/// Вкладки бывают только в браузере: в окне приложения на компьютере
/// другой вкладки, которую закрыли бы посреди выхода, нет, а брошенный
/// выход прошлого запуска заканчивает старт. Тесты на виртуальной машине —
/// не веб: таймер в них не заводится, пока тест не включит проверку сам.
final abandonedExitWatchProvider = Provider<AbandonedExitWatch?>(
  (ref) => kIsWeb
      ? AbandonedExitWatch(
          every: kAbandonedExitCheckEvery,
          after: kAbandonedExitAfter,
        )
      : null,
);

/// Сколько после входа в фоне ждать очередь записей сотрудника, чей uid
/// запомнен «записи могли остаться» (`cache_reset.dart`). Вход это ожидание
/// не держит. Не дождались (связи так и нет) — uid остаётся запомненным до
/// следующей проверки: выхода с ушедшей очередью или нового входа.
const Duration kSignInPendingWritesWait = Duration(minutes: 10);

/// Нижняя граница повторной проверки очереди при выходе: при живой связи
/// и пустой очереди ответ приходит за миллисекунды, но совсем без срока
/// проверка истекла бы раньше ответа и пустая очередь сошла бы за
/// «не ушла».
const Duration _kExitRecheckMin = Duration(milliseconds: 300);

/// Заметка экрана входа: очередь записей хотя бы одного сотрудника НЕ ушла
/// на сервер до его выхода и осталась на этом компьютере (решение владельца
/// 07.12.2026).
///
/// Записи не стираются: очередь Firestore своя у каждого входа и уйдёт,
/// когда этот сотрудник снова войдёт в ЭТОМ браузере (данные лежат в его
/// хранилище) при связи. Ввести их заново — значит провести дважды.
///
/// Кроме вкладки на кэше в памяти (IndexedDB у нас однооконный, вторая
/// вкладка молча работает в памяти): её очередь живёт, только пока она
/// открыта, и уйдёт, только если этот сотрудник снова войдёт В НЕЙ.
/// Закрыли — очередь потеряна, а следующий вход (`_forgetIfQueueSettled`)
/// видит пустую очередь и забывает uid. Узнать отсюда, что вкладка в
/// памяти, нельзя — поэтому правило «работать в одной вкладке» сказано
/// владельцу (docs/ibn_sina/PHASE5A.md, ревью 07.12.2026, Д12).
/// Сотрудник не называется: в хранилище браузера только uid, а заметку
/// видит любой, кто подошёл к экрану, в том числе после перезапуска.
const String kUnsentWritesKeptText =
    'На этом компьютере остались записи, которые не успели уйти на сервер. '
    'Они уйдут сами, когда сотрудник, который их сделал, снова войдёт в этом '
    'браузере при работающей связи. Не вводите их повторно — после входа '
    'проверьте последние операции.';

/// То же, когда очередь проверить было нельзя: сеанс закрылся, когда вход
/// Firebase был уже не этой вкладки (выход или вход другого в другой
/// вкладке), или проверка сорвалась. «Неизвестно» — не «записей нет»,
/// но и не «записи есть».
const String kUnsentWritesMaybeKeptText =
    'На этом компьютере могли остаться записи, которые не успели уйти на '
    'сервер: сеанс закрылся так, что проверить это было нельзя. Если они '
    'есть, они уйдут сами, когда сотрудник, который их сделал, снова войдёт '
    'в этом браузере при работающей связи. Не вводите их повторно — после '
    'входа проверьте последние операции.';

/// Заметка о неотправленных записях для экрана входа (`null` — их нет).
///
/// Из запомненного на компьютере, а не из состояния выхода: так она видна и
/// после перезапуска, и о записях сотрудника, вышедшего раньше, — и
/// пропадает, как только его uid забыт (очередь ушла). autoDispose: экран
/// входа читает её заново при каждом показе.
final unsentWritesNoteProvider = FutureProvider.autoDispose<String?>(
  (ref) async => switch (await unsentWritesOnDevice()) {
    UnsentWrites.none => null,
    UnsentWrites.unknown => kUnsentWritesMaybeKeptText,
    UnsentWrites.pending => kUnsentWritesKeptText,
  },
);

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
    // Брошенный выход своего сотрудника в другой вкладке (ревью дельты
    // 07.12.2026) — [_finishAbandonedExit]. Таймер гаснет вместе с
    // вкладкой; `read`, а не `watch`: смена настройки не должна
    // пересобирать сессию.
    final watch = ref.read(abandonedExitWatchProvider);
    if (watch != null) {
      final timer = Timer.periodic(
        watch.every,
        (t) => unawaited(_finishAbandonedExit(t, watch.after)),
      );
      // Вкладку вернули на экран — проверка сразу, не дожидаясь шага:
      // таймеры скрытой вкладки браузер вправе откладывать (Chrome у
      // свёрнутой дольше 5 минут — до раза в минуту), а сессию ушедшего
      // увидит как раз тот, кто на неё переключился.
      final shown = AppLifecycleListener(
        onResume: () => unawaited(_finishAbandonedExit(timer, watch.after)),
      );
      ref.onDispose(() {
        timer.cancel();
        shown.dispose();
      });
    }
    // Автор записей журнала — из того же живого профиля (фаза 5б, ТЗ
    // 5.10): ФИО и супер-флаг, с которыми правила сверяют `created_by_name`
    // и `blocked_by_*`. Раньше `logAudit` читал профиль на каждую запись.
    //
    // Временные права (фаза 5е, ТЗ 5.9): права сессии — денежному замку
    // ([TempRightsGuard]), и таймер на ближайшее истечение — временный код
    // пропадает с экрана в момент срока, а не при следующем входе или
    // событии профиля (правила его к этому моменту уже не дают).
    listenSelf((_, next) {
      syncAuditAuthor(next.user);
      TempRightsGuard.user = next.isAuthenticated ? next.user : null;
      _scheduleTempExpiry(next);
    });
    ref.onDispose(() {
      _tempTimer?.cancel();
      _tempTimer = null;
    });
    // Restore any persisted Firebase session on startup.
    Future.microtask(_restore);
    return const AuthState(AuthStatus.unknown);
  }

  AuthRepository get _repo => ref.read(authRepositoryProvider);

  /// Таймер ближайшего истечения временного права (5е).
  Timer? _tempTimer;

  /// Ставит [_tempTimer] на срок ближайшего временного кода сессии [s]
  /// (не дальше [kTempRecheckMax]: длинная задержка в браузере
  /// переполнилась бы и сработала сразу). Нет временных кодов или сессии —
  /// таймера нет.
  void _scheduleTempExpiry(AuthState s) {
    _tempTimer?.cancel();
    _tempTimer = null;
    final u = s.isAuthenticated ? s.user : null;
    if (u == null || u.tempUntil.isEmpty) return;
    final delay = tempRecheckDelay(u.tempUntil, tempNow());
    if (delay == null) return;
    _tempTimer = Timer(delay, _onTempTimer);
  }

  /// Срок временного кода (или шаг [kTempRecheckMax]) наступил: снять
  /// истёкшие коды. Ничего не истекло (шаг, ранний таймер) — только новый
  /// таймер; состояние не меняется, провайдеры не перезапускаются.
  void _onTempTimer() {
    final s = state;
    final u = s.isAuthenticated ? s.user : null;
    if (u == null || _ending) return;
    final next = dropExpiredTempRights(u, tempNow());
    if (identical(next, u)) {
      _scheduleTempExpiry(s);
      return;
    }
    state = AuthState(AuthStatus.authenticated, next);
  }

  /// Идёт выход: события подписки (наш же `signOut` присылает «никто не
  /// вошёл», и иногда раньше, чем `signOut` вернул управление) не должны
  /// запускать второй выход и подменять его причину.
  bool _ending = false;

  /// Чья сессия закрывается прямо сейчас ([_exit] ждёт очередь записей —
  /// по кнопке или по вердикту). События ЕЁ профиля в это время выход не
  /// повторяют и причину не подменяют; что за это время стало со входом
  /// Firebase, [_exit] сверяет сам прямо перед `signOut`.
  String? _endingFor;

  /// Идущий выход: второе «Выйти» (двойное нажатие, кнопка во время выхода
  /// по вердикту) ждёт его же, а не начинает второй — со вторым `signOut`
  /// после того, как в этом браузере мог войти уже другой.
  Future<void>? _exitRun;

  /// uid, чью отметку «Выйти» поставила ЭТА вкладка и ещё не сняла (её
  /// выход упал на `signOut`). Такой выход проверка брошенного заканчивает
  /// без слов «в другой вкладке» — нажимали здесь.
  String? _exitMarkedHere;

  /// Идёт проверка брошенного выхода — следующий шаг таймера её не
  /// повторяет.
  bool _watchBusy = false;

  /// Смена сессии (вход/восстановление/выход) меняет `ClinicScope.current` —
  /// сбрасываем keep-alive-кэш документа активной клиники, чтобы сайдбар и
  /// модульная навигация «перевоплотились» под клинику нового пользователя.
  void _reloadClinicIdentity() => ref.invalidate(currentClinicProvider);

  /// On startup: if Firebase already has a signed-in user (and their staff
  /// profile resolves), go straight to authenticated; otherwise show login.
  Future<void> _restore() async {
    try {
      // Выход закончен здесь — состояние и заметку уже обновил [_exit].
      if (!await _finishInterruptedExit()) {
        final user = await _repo.currentUser();
        if (user != null) SessionEnd.reason = null;
        state = user != null
            ? AuthState(AuthStatus.authenticated, user)
            : const AuthState(AuthStatus.unauthenticated);
        if (user != null) {
          unawaited(_forgetIfQueueSettled(user.id));
          // Время входа восстановленного сеанса — из токена в браузере
          // (5г). Не свежий: поправку часов он не даёт.
          unawaited(_noteSessionToken(user.id, fresh: false));
        }
      }
    } on AuthException catch (e) {
      // Профиль не пускает (отключён, нет роли и прав…): причина — на
      // экране входа. Раньше восстановление молча показывало пустой вход,
      // и отключённый сотрудник не узнавал, почему его «выкинуло».
      state = AuthState(AuthStatus.unauthenticated, null, e.message);
      // Отказ мог запомнить uid с неотправленной очередью (репозиторий).
      _refreshUnsentNote();
    } catch (_) {
      // No session, missing profile, or offline — land on the login screen.
      state = const AuthState(AuthStatus.unauthenticated);
      unawaited(_rememberLingeringSignIn());
    }
    _reloadClinicIdentity();
    // Подписка могла начаться до того, как сессия восстановилась, и её
    // события тогда пропущены (состояние было «неизвестно») — начинаем её
    // заново под восстановленного сотрудника.
    ref.invalidate(ownStaffProvider);
  }

  /// «Выйти» нажали, а вкладку закрыли, пока выход ждал очередь записей
  /// (ревью 07.12.2026): `signOut` не случился, и вход Firebase ушедшего
  /// остался в браузере. Раньше старт восстанавливал его сеанс, и следующий
  /// сотрудник за этим компьютером работал под ушедшим. Теперь старт
  /// заканчивает выход: `signOut` без чтения профиля, сеанс не
  /// восстанавливается. `true` — выход закончен здесь.
  ///
  /// Тот же путь, что у открытой второй вкладки ([_finishAbandonedExit]):
  /// [_exit] с `abandonedBy` — без ожидания очереди (очередь ушедшего не
  /// проверить: ожидание оборвалось), uid «неизвестно», отметку очистки
  /// кэша не ставим, `signOut` — только если вход Firebase всё ещё его.
  /// Записи уйдут, когда он снова войдёт в этом браузере. Причины на экране
  /// нет: выход заканчивается тот, что человек сам и просил.
  ///
  /// Порога давности здесь нет: старт — новая вкладка, и та, где нажали
  /// «Выйти», скорее всего закрыта. Если она ещё жива и ждёт очередь,
  /// `signOut` отсюда лишь отвергает её ожидание (смена входа), и её очередь
  /// остаётся «неизвестно» — ничего не стирается.
  Future<bool> _finishInterruptedExit() async {
    final String? uid;
    try {
      uid = _repo.currentUid;
      if (uid == null || !await isExitRequested(uid)) return false;
    } catch (_) {
      // Не узнали — восстанавливаем, как до этой проверки.
      return false;
    }
    await _exitOnce(reason: null, mayWait: false, abandonedBy: uid);
    // Выход не состоялся, если отметка исчезла, а вход — снова его (вошёл
    // заново в другой вкладке): тогда сеанс восстанавливается как обычно.
    return state.status == AuthStatus.unauthenticated;
  }

  /// Брошенный «Выйти» своего сотрудника, нажатый в ДРУГОЙ вкладке этого
  /// браузера (ревью дельты 07.12.2026, вторая вкладка; шаг таймера из
  /// [build]).
  ///
  /// ДЕФЕКТ. X нажал «Выйти» во вкладке A без связи и закрыл её, пока выход
  /// до 5 с ждал очередь: `signOut` не случился, и общий вход Firebase
  /// остался X. Вкладка B того же браузера события входа не получала, а
  /// отметку «Выйти» читал только старт ([_finishInterruptedExit]) — B
  /// оставалась в сессии X, и следующий за этим компьютером работал в ней
  /// под X. В `2015b74` «Выйти» начинался с `signOut`, такого окна не было.
  ///
  /// ТЕПЕРЬ. Отметка хранит время нажатия, и когда она старше [after]
  /// (всё ожидание выхода и запас — [kAbandonedExitAfter]), а здесь сессия
  /// того же uid, вход Firebase всё ещё его и своего выхода не идёт, — эта
  /// вкладка заканчивает выход сама: [_exit] с `abandonedBy`. Очередь не
  /// ждём: очередь закрытой вкладки отсюда не видна (эта может работать на
  /// кэше в памяти), поэтому uid остаётся «неизвестно» — не забываем его и
  /// кэш к очистке не помечаем. Остальные вкладки X получают обычное
  /// событие выхода ([kSignedOutElsewhereText]).
  ///
  /// Каждое условие сверяется заново после каждого ожидания: за это время
  /// здесь мог начаться свой выход, в другой вкладке — войти Y (его не
  /// выкидываем) или снова войти X (вход снимает отметку).
  Future<void> _finishAbandonedExit(Timer watch, Duration after) async {
    // uid сессии этой вкладки, если здесь ничего не идёт и вход Firebase —
    // её. Таймер погашен — вкладка закрыта, состояние уже не трогаем.
    String? quietSession() {
      if (!watch.isActive || _exitRun != null || _ending) return null;
      final uid = state.isAuthenticated ? state.user?.id : null;
      if (uid == null || _repo.currentUid != uid) return null;
      return uid;
    }

    if (_watchBusy) return;
    final uid = quietSession();
    if (uid == null) return;
    _watchBusy = true;
    try {
      final at = await exitRequestedAt(uid);
      if (at == null || DateTime.now().difference(at) < after) return;
      if (quietSession() != uid) return;
      await _exitOnce(
        reason: _exitMarkedHere == uid ? null : kAbandonedExitFinishedText,
        mayWait: false,
        abandonedBy: uid,
      );
    } catch (_) {
      // Не вышло (`signOut` упал) — отметка осталась, следующий шаг
      // таймера попробует снова.
    } finally {
      _watchBusy = false;
    }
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
        // Время своего входа (5г) — если уже узнали его у токена ЭТОГО
        // входа; иначе метку не судим (решают правила), а узнаём и судим
        // снова ниже.
        final authTime = SessionClock.uid == uid
            ? SessionClock.authTimeSec
            : null;
        final verdict = sessionVerdict(data, authTimeSec: authTime, uid: uid);
        if (verdict is SessionDisabled) {
          if (!fromCache) unawaited(_endSession(sessionEndText(verdict)));
          return;
        }
        // Вход раньше метки «сеансы до этого момента недействительны» (5г):
        // администратор завершил сеансы или сам «Выйти на всех
        // устройствах». Как и отключение — только по снимку, который
        // подтвердил сервер.
        if (verdict is SessionEnded) {
          if (!fromCache) unawaited(_endSession(sessionEndedText(verdict)));
          return;
        }
        if (authTime == null &&
            !fromCache &&
            data != null &&
            data.containsKey('sessions_valid_after')) {
          unawaited(_judgeMarkAfterToken(event));
        }
        final next = authUserFromProfile(uid, data!, fallbackEmail: authEmail);
        if (next == session) return;
        state = AuthState(AuthStatus.authenticated, next);
    }
  }

  /// Метка в профиле есть, а время своего входа ещё не узнано (сеанс
  /// восстановлен без связи, токен не ответил): узнаём у токена и судим тот
  /// же снимок снова. Не узнали — решают правила (граница всё равно там).
  Future<void> _judgeMarkAfterToken(OwnProfileSnapshot event) async {
    await _noteSessionToken(event.uid, fresh: false);
    if (SessionClock.uid != event.uid || SessionClock.authTimeSec == null) {
      return;
    }
    _onOwnProfile(event);
  }

  /// Время входа (и, если токен [fresh], поправка часов) — в [SessionClock]
  /// (фаза 5г). Без таймера: ответ токена без связи может не прийти вовсе,
  /// а вход и работа его не ждут; опоздавший ответ другого сотрудника не
  /// применяется.
  Future<void> _noteSessionToken(String uid, {required bool fresh}) async {
    try {
      final t = await _repo.currentTokenClaims();
      if (t == null || t.uid != uid || state.user?.id != uid) return;
      SessionClock.note(t.claims, forUid: uid, fresh: fresh, newLogin: fresh);
    } catch (_) {
      // Сведения о входе — для вердикта и полосы срока; без них клиент
      // просто не выходит сам, а правила решают, как прежде.
    }
  }

  /// Срок сеанса клиники вышел (5г) — выход с причиной. Зовёт полоса
  /// сеанса оболочки ([SessionExpired] она считает по серверному «сейчас»).
  Future<void> endExpiredSession(SessionExpired v) {
    if (!state.isAuthenticated) return Future<void>.value();
    return _endSession(sessionExpiredText(v));
  }

  /// Сеанс продлён паролем (5г): у токена новое время входа и свежий `iat`.
  void noteRenewedToken(Map<String, dynamic>? claims) {
    final uid = state.user?.id;
    if (uid == null) return;
    SessionClock.note(claims, forUid: uid, fresh: true, newLogin: true);
  }

  /// Закрыть сессию не по кнопке, а по вердикту: тот же путь, что
  /// [logout] ([_exit]), плюс причина — на экран входа и в [SessionEnd] для
  /// `friendlyError`. Повторный вызов во время выхода отсекает
  /// [_onOwnProfile] (`_endingFor`, `_ending`), а идущий выход — [_exitOnce].
  ///
  /// [signedInHere] — вход Firebase, по словам события, ещё наш (отключён,
  /// профиля нет): выход ограниченно ждёт очередь записей, пока экран на
  /// месте — открытые окна получают ответ сервера на свои записи (отказ
  /// правил — причиной, через [SessionEnd]). Иначе (выход или вход другого
  /// в другой вкладке) очередь прежнего входа не дождаться и не проверить, а
  /// `signOut` не нужен — вход Firebase уже не наш, и выход отсюда закрыл
  /// бы вход того, кто вошёл.
  ///
  /// Что с очередью — экран входа говорит заметкой из запомненного на
  /// компьютере ([unsentWritesNoteProvider]), а не хвостом причины: так та
  /// же заметка видна и после перезапуска, и пропадает, когда очередь ушла.
  /// Какие именно ДЕНЕЖНЫЕ записи не подтвердил сервер (список «НЕ
  /// записан: проведите заново») — с 5г экран входа берёт из
  /// [UnconfirmedMoneyWrites].
  Future<void> _endSession(String reason, {bool signedInHere = true}) {
    final running = _exitRun;
    if (running != null) return running;
    SessionEnd.reason = reason;
    return _exitOnce(reason: reason, mayWait: signedInHere);
  }

  /// Throws [AuthException] on failure (handled by the login screen).
  Future<void> login(String email, String password) async {
    // Причина прошлого выхода к новой попытке входа не относится: отказ
    // правил теперь — снова «недостаточно прав», а не «доступ закрыт».
    SessionEnd.reason = null;
    SessionClock.clear();
    final AuthUser user;
    try {
      user = await _repo.login(email, password);
    } on AuthException {
      // Отказ во входе ждал очередь и мог запомнить или забыть uid
      // (`AuthRepository`) — заметка на экране входа должна это показать.
      _refreshUnsentNote();
      rethrow;
    }
    // Новый вход — новое решение: прежнее «Выйти», не закончившееся из-за
    // закрытой вкладки, к нему не относится (иначе следующий старт
    // закончил бы тот выход и выкинул бы вошедшего).
    await clearExitRequested(user.id);
    // Список неподтверждённых денежных записей прошлого сеанса показан на
    // экране входа; отвергнутые больше не нужны, ждущие отправки остаются
    // до ответа сервера (5г, ТЗ 5.12).
    UnconfirmedMoneyWrites.clearResolved();
    state = AuthState(AuthStatus.authenticated, user);
    _resetSessionScope();
    unawaited(_forgetIfQueueSettled(user.id));
    // Токен только что выдан сервером входа: время входа и поправка часов.
    unawaited(_noteSessionToken(user.id, fresh: true));
  }

  /// «Выйти» (меню, экран приостановленной клиники).
  ///
  /// Решение владельца 07.12.2026. Раньше «Выйти» сразу делал `signOut` и
  /// ставил отметку «стереть кэш на следующем старте» при ЛЮБОЙ очереди
  /// записей, а старт перед очисткой ждал очередь только текущего входа —
  /// после выхода ничьего. Платёж, проведённый без связи («запись уйдёт
  /// сама, не проводите повторно»), и затем «Выйти» стирался бы молча.
  /// Теперь — [_exit]: пока вход наш, не дольше [kExitPendingWritesWait]
  /// ждём очередь; не ушла — кэш к очистке не помечаем, uid запоминаем, и
  /// экран входа говорит, что записи остались на этом компьютере.
  ///
  /// Второе нажатие во время ожидания ждёт тот же выход.
  Future<void> logout() =>
      _exitOnce(reason: null, mayWait: true, byPerson: true);

  Future<void> _exitOnce({
    required String? reason,
    required bool mayWait,
    bool byPerson = false,
    String? abandonedBy,
  }) {
    final running = _exitRun;
    if (running != null) return running;
    final run = _exit(
      reason: reason,
      mayWait: mayWait,
      byPerson: byPerson,
      abandonedBy: abandonedBy,
    );
    _exitRun = run;
    // Слушатель здесь — только чтобы снять [_exitRun]; ошибку выхода
    // получает тот, кто его ждёт.
    unawaited(
      run.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_exitRun, run)) _exitRun = null;
      }),
    );
    return run;
  }

  /// Выход: очередь записей, `signOut` (или только эта вкладка), отметка
  /// очистки кэша — по правилу владельца (07.12.2026):
  ///
  /// * вход Firebase ещё наш и очередь подтверждённо ушла — `signOut`,
  ///   отметка «стереть кэш на старте», uid забыт (как было до правки);
  /// * очередь не ушла за [kExitPendingWritesWait] — `signOut`, но отметку
  ///   НЕ ставим, uid запоминаем как «остались» (`cache_reset.dart`): старт
  ///   не сотрёт кэш, а с ним и очередь, пока этот сотрудник снова не войдёт
  ///   и его записи не уйдут. Цена — кэш клиники лежит на этом компьютере
  ///   до его следующего входа (принято владельцем);
  /// * вход Firebase уже не наш (вышли или вошли другим в другой вкладке —
  ///   до или во время ожидания) — очередь X не проверить: отметку не
  ///   ставим, uid запоминаем как «неизвестно», `signOut` не делаем.
  ///
  /// uid запоминается ДО ожидания: закрой человек вкладку посреди выхода —
  /// старт всё равно не сотрёт очередь. Только uid, без ФИО и адреса. Там
  /// же, до ожидания, «Выйти» по кнопке ([byPerson]) оставляет отметку
  /// `markExitRequested`: закрытая посреди ожидания вкладка оставила бы вход
  /// Firebase в браузере, и старт по отметке заканчивает выход сам
  /// ([_finishInterruptedExit], ревью 07.12.2026), а открытая вторая
  /// вкладка того же сотрудника — когда отметка станет давней
  /// ([_finishAbandonedExit], ревью дельты 07.12.2026). Выходу по вердикту
  /// она не нужна: такой профиль старт и так не пустит.
  ///
  /// [abandonedBy] — закончить брошенный «Выйти» этого uid (старт или другая
  /// вкладка). Очередь не ждём: очередь той вкладки отсюда не видна. uid
  /// запоминаем «неизвестно» до `signOut` и ещё раз после; отметку
  /// забираем себе до `signOut`; `signOut` — только если вход Firebase всё
  /// ещё его. Отметки уже нет, а вход снова его (вошёл заново) — выход не
  /// нужен, сессия остаётся.
  Future<void> _exit({
    required String? reason,
    required bool mayWait,
    bool byPerson = false,
    String? abandonedBy,
  }) async {
    final sessionUid = state.isAuthenticated ? state.user?.id : null;
    final uid = abandonedBy ?? sessionUid ?? _repo.currentUid;
    _endingFor = sessionUid;
    try {
      var drained = false;
      if (uid != null) {
        await rememberUnsentWrites(uid);
        final waits = mayWait && _repo.currentUid == uid;
        if (waits) {
          if (byPerson && await markExitRequested(uid)) _exitMarkedHere = uid;
          drained = await _settleExitQueue();
        }
        // Не дождались — запоминаем ещё раз, а не полагаемся на запись до
        // ожидания (ревью 07.12.2026). Другая вкладка того же браузера могла
        // за эти секунды uid забыть: у вкладки на кэше в памяти очередь
        // своя и пустая, её «Выйти» проходит проверку сразу и забывает uid,
        // хотя очередь его лежит в IndexedDB у этой вкладки. «Не ушла» —
        // только если ждали и вход всё ещё его; иначе «неизвестно».
        if (!drained) {
          await rememberUnsentWrites(
            uid,
            confirmedPending: waits && _repo.currentUid == uid,
          );
        }
      }
      // Пока ждали, в ЭТОЙ вкладке началась другая сессия — её выход X не
      // касается (uid X запомнен — его очередь старт не сотрёт).
      if (sessionUid != null &&
          state.isAuthenticated &&
          state.user?.id != sessionUid) {
        return;
      }
      // Вход Firebase сверяется прямо перед `signOut`, а не в начале
      // выхода (ревью 5а). Вход у вкладок одного браузера общий; события
      // сессии во время ожидания отбрасываются (`_endingFor`), и раньше,
      // если за эти секунды в другой вкладке входил Y, выход X делал
      // `signOut` уже Y — и выкидывал его из его вкладки. Вход не наш —
      // закрываем только эту вкладку, а очередь X считаем неизвестной
      // (запомнена до ожидания и после него и здесь не забывается).
      //
      // Брошенный выход: забираем отметку себе ДО `signOut`
      // (`takeExitRequested`) — опоздавшая вкладка, где нажали «Выйти»,
      // по её пропаже узнает, что выход забрали (`takenOver` ниже). Отметки
      // уже нет, а вход снова X — X вошёл заново (вход снимает отметку) или
      // выход забрала другая вкладка и сейчас сделает `signOut`: в обоих
      // случаях `signOut` отсюда лишний, а первый выкинул бы только что
      // вошедшего X. Отметки нет, а вход уже не X — выход идёт дальше
      // (только эта вкладка): событие о нём эта вкладка пропустила, пока
      // выходила (`_endingFor`).
      if (abandonedBy != null &&
          !await takeExitRequested(abandonedBy) &&
          _repo.currentUid == abandonedBy) {
        return;
      }
      // Свой «Выйти», а отметку, поставленную здесь, уже забрали: этот
      // выход как брошенный заканчивает другая вкладка или старт (эта долго
      // не отвечала). `signOut` и вывод об очереди — за ними: забыть uid по
      // своей ушедшей очереди нельзя (очередь той вкладки никто не
      // проверял), второй `signOut` не нужен. Сверка входа ниже здесь не
      // поможет: о `signOut` другой вкладки эта узнаёт не сразу.
      final takenOver =
          byPerson &&
          uid != null &&
          _exitMarkedHere == uid &&
          await isExitMarkGone(uid);
      final ours =
          !takenOver &&
          (mayWait || abandonedBy != null) &&
          uid != null &&
          _repo.currentUid == uid;
      final settled = uid != null && drained && ours;
      // Брошенный выход закончил кто-то другой (вход уже ничей) или в
      // браузере уже другой сотрудник — причина та же, что у события
      // входа, а не «закончен здесь».
      final shown = abandonedBy != null && reason != null && !ours
          ? (_repo.currentUid == null
                ? kSignedOutElsewhereText
                : kOtherUserSignedInText)
          : reason;
      // Как у выхода по вердикту ([_endSession]): открытые окна получат
      // отказ правил после `signOut` — пусть `friendlyError` назовёт
      // причину, а не «Недостаточно прав».
      if (abandonedBy != null && shown != null) SessionEnd.reason = shown;
      _ending = true;
      try {
        // Забываем uid ДО `signOut`, а не после (ревью 07.12.2026). Другая
        // вкладка узнаёт о выходе по `signOut` и запоминает uid
        // «неизвестно» — её очередь отсюда не видна. Забытый после
        // `signOut` uid мог стереть уже её запись.
        if (uid != null && settled) await forgetUnsentWrites(uid);
        try {
          await (ours ? _repo.logout() : _repo.endLocalSession());
        } catch (_) {
          // `signOut` не прошёл — забранную отметку возвращаем (со свежим
          // временем): выход закончат следующая проверка или старт.
          if (abandonedBy != null) await markExitRequested(abandonedBy);
          rethrow;
        }
        // Брошенный выход: запоминаем uid ещё раз ПОСЛЕ `signOut` (ревью
        // дельты 07.12.2026) — очередь ЭТОЙ вкладки никто не проверял, и
        // никакое «забыть» другой вкладки не должно лечь последним. Живая
        // вкладка, где нажали «Выйти», забывает uid, только если видит свою
        // отметку (`takenOver`), — то есть до того, как её забрали выше, а
        // её «забыть» идёт сразу за этой проверкой.
        if (abandonedBy != null) await rememberUnsentWrites(abandonedBy);
        // Выход закончен — отметка «Выйти» больше не нужна. Сбой выше
        // (`signOut` не прошёл) оставляет её: старт или проверка брошенного
        // выхода закончат его. Забранную не трогаем: её мог вернуть тот,
        // кто забрал, если его `signOut` не прошёл.
        if (byPerson && uid != null && !takenOver) {
          await clearExitRequested(uid);
        }
        if (_exitMarkedHere == uid) _exitMarkedHere = null;
        if (uid == null || settled) {
          // Инвалидация провайдеров убирает данные ИЗ ПАМЯТИ, но не с
          // диска. Офлайн-персистентность включена без ограничения размера,
          // поэтому каждый прочитанный за смену документ — карты, платежи,
          // результаты — остаётся лежать в IndexedDB (веб) или SQLite
          // (десктоп) после выхода. На общем рабочем месте в регистратуре
          // это картотека клиники на чужом компьютере.
          //
          // Стереть кэш ПРЯМО СЕЙЧАС нельзя: `clearPersistence()` работает
          // только до первого обращения к Firestore либо после
          // `terminate()`, а терминированный экземпляр — синглтон, и
          // следующий вход после него просто не состоялся бы. Поэтому
          // ставим отметку, а чистит её старт приложения (`main.dart`) — до
          // того, как кто-либо успеет что-то прочитать. И только при
          // ушедшей очереди: очистка стирает её вместе с кэшем.
          await markCacheClearPending();
        }
        // Сведения о входе и срок — прежней сессии (5г).
        SessionClock.clear();
        SessionGuard.deadline = null;
        // Состояние — после записей о кэше: экран входа читает заметку о
        // неотправленных при показе, и она не должна быть устаревшей.
        state = AuthState(AuthStatus.unauthenticated, null, shown);
      } finally {
        _ending = false;
      }
      _resetSessionScope();
      _refreshUnsentNote();
    } finally {
      if (_endingFor == sessionUid) _endingFor = null;
    }
  }

  /// Очередь записей перед выходом — не дольше [kExitPendingWritesWait]
  /// всего.
  ///
  /// Проверка дважды: `waitForPendingWrites` ждёт только записи, стоявшие в
  /// очереди в момент вызова, а экран всё это время открыт. Запись,
  /// сделанная во время первого ожидания, без второй проверки уходила бы с
  /// `signOut` в очередь, а кэш помечался бы к очистке — ровно то, что
  /// здесь чинится.
  Future<bool> _settleExitQueue() async {
    final watch = Stopwatch()..start();
    if (!await _repo.settlePendingWrites(kExitPendingWritesWait)) return false;
    final left = kExitPendingWritesWait - watch.elapsed;
    return _repo.settlePendingWrites(
      left > _kExitRecheckMin ? left : _kExitRecheckMin,
    );
  }

  /// После входа (и восстановления сеанса) сотрудника, чей uid запомнен
  /// «записи могли остаться»: его очередь снова его и уходит на сервер.
  /// Подтвердилось, что ушла, — uid забыт, заметка на экране входа
  /// пропадает, и старт снова может чистить кэш. Не ждёт вход — в фоне.
  ///
  /// Почему ожидание видит очередь ИМЕННО этого uid. Firestore меняет
  /// очередь при смене входа в своей очереди задач, а вход (`_startSession`)
  /// перед возвратом читает `staff/{uid}` — чтение встаёт в ту же очередь
  /// задач после смены входа. Ожидание, начатое после него, — уже по
  /// очереди X. Смена входа во время ожидания его отвергает (SDK), а
  /// сверка uid до и после — на случай, если вход сменился между ними.
  Future<void> _forgetIfQueueSettled(String uid) async {
    try {
      if (!await isUnsentWritesRemembered(uid)) return;
      if (_repo.currentUid != uid) return;
      final drained = await _repo.settlePendingWrites(kSignInPendingWritesWait);
      if (!drained) return;
      if (_repo.currentUid != uid || state.user?.id != uid) return;
      await forgetUnsentWrites(uid);
    } catch (_) {
      // Проверка — удобство: не забыли uid — очистка кэша лишь
      // откладывается до следующей проверки.
    }
  }

  /// Восстановление сеанса не удалось (профиль не прочитался: нет связи и
  /// кэша), а вход Firebase остался — и с ним очередь записей этого uid. На
  /// экране вход; войдёт другой — Firestore сменит очередь, не стирая её, но
  /// его «Выйти» с ушедшей очередью поставил бы отметку, и старт стёр бы
  /// очередь этого uid. Её не проверить — запоминаем «неизвестно».
  Future<void> _rememberLingeringSignIn() async {
    try {
      final uid = _repo.currentUid;
      if (uid == null) return;
      await rememberUnsentWrites(uid);
      _refreshUnsentNote();
    } catch (_) {
      // Firebase недоступен вовсе — ни входа, ни очереди.
    }
  }

  /// Экран входа перечитывает заметку о неотправленных записях. Через
  /// контейнер — как [_resetSessionScope].
  void _refreshUnsentNote() =>
      ref.container.invalidate(unsentWritesNoteProvider);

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

/// Автор журнала ([AuditSession]) по состоянию сессии: вошёл — его uid,
/// ФИО и супер-флаг из профиля; нет — сброс.
void syncAuditAuthor(AuthUser? user) {
  if (user == null) {
    AuditSession.clear();
    return;
  }
  AuditSession.setAuthor(
    uid: user.id,
    fullName: user.fullName,
    isSuperuser: user.isSuperuser,
  );
}
