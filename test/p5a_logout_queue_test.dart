// Подделки Firestore реализуют запечатанные классы SDK — как и
// test/p5a_auth_fakes.dart.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/core/utils/cache_reset.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p5a_auth_fakes.dart';

/// «Выйти» не стирает неотправленную очередь записей (решение владельца
/// 07.12.2026, вопрос 2 в docs/ibn_sina/PHASE5A.md).
///
/// ДЕФЕКТ. «Выйти» ставил отметку «стереть кэш Firestore на следующем
/// старте», а старт перед `clearPersistence` ждал очередь записей только
/// ТЕКУЩЕГО входа — после выхода ничьего. Очередь вышедшего сотрудника (в
/// вебе — в IndexedDB, своя у каждого uid) стёрлась бы целиком: платёж,
/// проведённый без связи («запись уйдёт сама, не проводите повторно»), и
/// затем «Выйти» — пропал бы молча.
///
/// ТЕПЕРЬ. Выход, пока вход ещё наш, ограниченно ждёт очередь. Не дождался
/// (или очередь не проверить: вход уже не этой вкладки) — кэш к очистке не
/// помечается, а uid запоминается на этом компьютере (только uid). Старт не
/// чистит кэш, пока помнит хоть один uid; uid забывается, когда этот
/// сотрудник снова вошёл и его очередь подтверждённо ушла.
///
/// Вход и профиль — живые, как в test/p5a_session_edges_test.dart: новому
/// слушателю `authStateChanges` сразу текущий вход, вход Firebase у вкладок
/// одного браузера общий ([_Auth.set] — и «другая вкладка», и своя).
/// Ожидание очереди — как в SDK: смена входа его отменяет («'waitForPendingWrites'
/// promise is rejected due to a user change», @firebase/firestore 4.8.0).
typedef _U = ({String uid, String? email});

class _Auth {
  _U? current;
  final _ctrls = <StreamController<_U?>>[];

  Stream<_U?> changes() {
    late final StreamController<_U?> c;
    c = StreamController<_U?>(
      onListen: () => c.add(current),
      onCancel: () => _ctrls.remove(c),
    );
    _ctrls.add(c);
    return c.stream;
  }

  void set(_U? u) {
    current = u;
    for (final c in List.of(_ctrls)) {
      c.add(u);
    }
  }
}

class _Docs {
  final data = <String, Map<String, dynamic>?>{};
  final _ctrls = <String, List<StreamController<OwnProfileSnapshot>>>{};

  Stream<OwnProfileSnapshot> snapshots(String uid, String? email) {
    late final StreamController<OwnProfileSnapshot> c;
    c = StreamController<OwnProfileSnapshot>(
      onListen: () => c.add(
        OwnProfileSnapshot(
          uid: uid,
          data: data[uid],
          fromCache: false,
          authEmail: email,
        ),
      ),
      onCancel: () => _ctrls[uid]?.remove(c),
    );
    _ctrls.putIfAbsent(uid, () => []).add(c);
    return c.stream;
  }

  void put(String uid, Map<String, dynamic>? d) {
    data[uid] = d;
    for (final c in List.of(_ctrls[uid] ?? const [])) {
      c.add(OwnProfileSnapshot(uid: uid, data: d, fromCache: false));
    }
  }
}

class _Repo extends Fake implements AuthRepository {
  /// [auth] — вход Firebase, общий с другой вкладкой того же браузера
  /// (ревью 07.12: две вкладки, у одной очередь в IndexedDB, у другой — в
  /// памяти). По умолчанию — свой.
  _Repo({_Auth? auth}) : auth = auth ?? _Auth();

  final _Auth auth;
  final docs = _Docs();

  /// Выходы с `signOut` (закрыт вход Firebase — у ВСЕХ вкладок браузера).
  int logouts = 0;

  /// Выходы без `signOut` (закрыта только сессия этой вкладки).
  int localEnds = 0;

  /// Порядок: `settle`, `logout`, `local`.
  final order = <String>[];

  /// С каким сроком ждали очередь — по порядку.
  final settleTimeouts = <Duration>[];

  /// Ответы ожидания очереди по порядку; кончились — [settleDefault].
  final settleAnswers = <bool>[];
  bool settleDefault = true;

  /// Если задан — ожидание очереди висит, пока его не завершат.
  Completer<void>? settleGate;

  /// Восстановление сеанса не прочитает профиль (нет связи и кэша).
  bool failRestore = false;

  /// Что успеет случиться в других вкладках прямо перед `signOut` этой.
  Future<void> Function()? beforeSignOut;

  /// Если задано — следующий `signOut` падает с этой ошибкой (один раз).
  Object? signOutError;

  /// Вызывается при каждом чтении [currentUid] (сверке входа Firebase).
  void Function()? onCurrentUid;

  @override
  String? get currentUid {
    onCurrentUid?.call();
    return auth.current?.uid;
  }

  AuthUser _start(String uid, String? email) {
    final u = authUserFromProfile(uid, docs.data[uid]!, fallbackEmail: email);
    ClinicScope.current = u.clinicId;
    ClinicScope.homeClinic = u.clinicId;
    ClinicScope.isPlatformAdmin = u.isPlatformAdmin;
    return u;
  }

  @override
  Future<AuthUser?> currentUser() async {
    if (failRestore) throw StateError('unavailable');
    final u = auth.current;
    return u == null ? null : _start(u.uid, u.email);
  }

  @override
  Future<AuthUser> login(String email, String password) async {
    final uid = email.split('@').first;
    auth.set((uid: uid, email: email));
    await Future<void>.delayed(Duration.zero); // чтение профиля по сети
    return _start(uid, email);
  }

  @override
  Stream<OwnProfileEvent> watchOwnProfile() =>
      ownProfileEvents(auth.changes(), docs.snapshots);

  @override
  Future<bool> settlePendingWrites(Duration timeout) async {
    order.add('settle');
    settleTimeouts.add(timeout);
    final who = auth.current?.uid;
    final g = settleGate;
    if (g != null) await g.future;
    // Как SDK: смена входа отвергает ожидание очереди прежнего входа.
    if (auth.current?.uid != who) return false;
    return settleAnswers.isNotEmpty ? settleAnswers.removeAt(0) : settleDefault;
  }

  @override
  Future<void> endLocalSession() async {
    localEnds++;
    order.add('local');
    ClinicScope.clear();
  }

  @override
  Future<void> logout() async {
    logouts++;
    order.add('logout');
    if (logouts > 5) throw StateError('выход по кругу');
    final error = signOutError;
    if (error != null) {
      signOutError = null;
      throw error;
    }
    await beforeSignOut?.call();
    ClinicScope.clear();
    auth.set(null);
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, dynamic> _profile(String name) => <String, dynamic>{
  'full_name': name,
  'role': 'Кассир',
  'clinic_id': 'A',
  'permissions': <String>['payments.read', 'payments.create'],
};

const _mark = 'cadmir_cache_clear_pending';
String _key(String uid) => 'cadmir_unsent_writes__$uid';

Future<SharedPreferences> _prefs() async {
  final p = await SharedPreferences.getInstance();
  await p.reload();
  return p;
}

/// Подмены вкладки: вход и (если [watch] задан) проверка брошенного выхода —
/// по умолчанию она только в вебе, а тесты идут на виртуальной машине.
List<Override> _overrides(_Repo repo, AbandonedExitWatch? watch) => [
  authRepositoryProvider.overrideWithValue(repo),
  if (watch != null) abandonedExitWatchProvider.overrideWithValue(watch),
];

/// Контейнер с подменённым входом. [uid] — кто восстановлен из сеанса
/// Firebase на старте (`null` — никто, на экране вход). [settle] — первые
/// ответы ожидания очереди (восстановленный и запомненный uid проверяется
/// сразу после восстановления).
Future<(ProviderContainer, _Repo)> _app({
  String? uid = 'X',
  Map<String, Object> prefs = const <String, Object>{},
  List<bool> settle = const <bool>[],
  AbandonedExitWatch? watch,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final repo = _Repo()..settleAnswers.addAll(settle);
  repo.docs.data['X'] = _profile('Кассир X');
  repo.docs.data['Y'] = _profile('Кассир Y');
  if (uid != null) repo.auth.current = (uid: uid, email: '$uid@k.kg');
  final c = ProviderContainer(overrides: _overrides(repo, watch));
  addTearDown(c.dispose);
  c.listen<AuthState>(authControllerProvider, (_, _) {});
  await pumpEventQueue();
  expect(c.read(authControllerProvider).user?.id, uid);
  return (c, repo);
}

Future<String?> _note(ProviderContainer c) =>
    c.read(unsentWritesNoteProvider.future);

/// Вторая вкладка того же браузера: вход Firebase общий с [auth],
/// хранилище браузера — то же (SharedPreferences не сбрасываются). [settle]
/// — её собственная очередь: у вкладки на кэше в памяти она пуста и
/// «уходит» сразу, как бы ни было со связью.
Future<(ProviderContainer, _Repo)> _tab(
  _Auth auth, {
  bool settle = true,
  AbandonedExitWatch? watch,
}) async {
  final repo = _Repo(auth: auth)..settleDefault = settle;
  repo.docs.data['X'] = _profile('Кассир X');
  repo.docs.data['Y'] = _profile('Кассир Y');
  final c = ProviderContainer(overrides: _overrides(repo, watch));
  addTearDown(c.dispose);
  c.listen<AuthState>(authControllerProvider, (_, _) {});
  await pumpEventQueue();
  return (c, repo);
}

/// Следующий старт приложения в этом браузере: вход Firebase сохранён
/// ([uid]), хранилище браузера — прежнее. Прежняя вкладка закрыта: её вход
/// сюда не подключён.
Future<(ProviderContainer, _Repo)> _restart({String? uid = 'X'}) async {
  final repo = _Repo();
  repo.docs.data['X'] = _profile('Кассир X');
  repo.docs.data['Y'] = _profile('Кассир Y');
  if (uid != null) repo.auth.current = (uid: uid, email: '$uid@k.kg');
  final c = ProviderContainer(
    overrides: [authRepositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(c.dispose);
  c.listen<AuthState>(authControllerProvider, (_, _) {});
  await pumpEventQueue();
  return (c, repo);
}

/// Отметка «X нажал „Выйти“, выход ещё не закончился» (ревью 07.12).
String _exitKey(String uid) => 'cadmir_exit_requested__$uid';

/// Отметка «Выйти», поставленная [ago] назад (значение — время, как пишет
/// `markExitRequested`).
Future<void> _markExit(String uid, Duration ago) async {
  final p = await _prefs();
  await p.setInt(
    _exitKey(uid),
    DateTime.now().subtract(ago).millisecondsSinceEpoch,
  );
}

/// Проверка брошенного выхода в тестах: шаг 5 мс, порог 40 мс.
const _fast = AbandonedExitWatch(
  every: Duration(milliseconds: 5),
  after: Duration(milliseconds: 40),
);

/// Ждать (настоящим временем — проверка идёт по таймеру), пока [done] не
/// станет истинным, но не дольше 3 с: дальше утверждения теста скажут, что
/// не так.
Future<void> _until(bool Function() done) async {
  final sw = Stopwatch()..start();
  while (!done() && sw.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Вход Firebase, который во время ожидания очереди сменила другая вкладка
/// (вошёл Y). `signOut` выкидывает того, кто вошёл, — как настоящий.
class _OtherTabAuth extends FakeFirebaseAuth {
  User? other;

  @override
  User? get currentUser => other ?? super.currentUser;

  @override
  Future<void> signOut() {
    other = null;
    return super.signOut();
  }
}

/// Таймер проверки брошенного выхода, который сам не срабатывает: шаг
/// делает тест ([fire]) — порядок событий внутри шага тогда известен.
class _ManualTimer implements Timer {
  _ManualTimer(this._onTick);

  final void Function(Timer) _onTick;
  bool _active = true;

  void fire() => _onTick(this);

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SessionEnd.reason = null);
  tearDown(() {
    ClinicScope.clear();
    SessionEnd.reason = null;
  });

  group('«Выйти» по кнопке: сначала очередь, пока вход ещё наш', () {
    test('очередь ушла — как раньше: signOut и отметка очистки; ожидание '
        'ограничено', () async {
      final (c, repo) = await _app();
      await c.read(authControllerProvider.notifier).logout();
      expect(repo.order.first, 'settle', reason: 'выход не ждал очередь');
      expect(repo.order.last, 'logout');
      expect(repo.logouts, 1);
      expect(repo.settleTimeouts.first, kExitPendingWritesWait);
      for (final t in repo.settleTimeouts) {
        expect(t <= kExitPendingWritesWait, isTrue, reason: '$t');
      }
      final p = await _prefs();
      expect(p.getBool(_mark), isTrue);
      expect(p.getString(_key('X')), isNull);
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, isNull);
      expect(await _note(c), isNull);
    });

    test('очередь НЕ ушла — signOut, но кэш к очистке НЕ помечен, uid '
        'запомнен, экран входа говорит', () async {
      final (c, repo) = await _app();
      repo.settleDefault = false;
      await c.read(authControllerProvider.notifier).logout();
      expect(repo.logouts, 1);
      final p = await _prefs();
      expect(
        p.getBool(_mark),
        isNull,
        reason: 'очередь X стёрлась бы на старте',
      );
      expect(p.getString(_key('X')), 'pending');
      // Только uid — ни ФИО, ни адреса в хранилище браузера.
      expect(p.getKeys().where((k) => k.contains('@')), isEmpty);
      expect(
        p
            .getKeys()
            .map(p.get)
            .whereType<String>()
            .where((v) => v.contains('@')),
        isEmpty,
      );
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(await _note(c), kUnsentWritesKeptText);
    });

    test('вторая проверка очереди (записи, сделанные во время ожидания) не '
        'прошла — тоже не помечаем', () async {
      final (c, repo) = await _app();
      repo.settleAnswers.addAll([true, false]);
      await c.read(authControllerProvider.notifier).logout();
      expect(repo.order.where((e) => e == 'settle'), hasLength(2));
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'pending');
    });

    test('двойное нажатие «Выйти» во время ожидания — один выход', () async {
      final (c, repo) = await _app();
      final gate = repo.settleGate = Completer<void>();
      final n = c.read(authControllerProvider.notifier);
      final first = n.logout();
      final second = n.logout();
      await pumpEventQueue();
      gate.complete();
      await Future.wait([first, second]);
      await pumpEventQueue();
      expect(repo.logouts, 1);
      expect(repo.localEnds, 0);
    });
  });

  group('автоматический выход, пока вход наш (отключён, профиля нет)', () {
    test('отключён, очередь не ушла — signOut без отметки очистки, uid '
        'запомнен', () async {
      final (c, repo) = await _app();
      repo.settleDefault = false;
      repo.docs.put('X', <String, dynamic>{
        ...repo.docs.data['X']!,
        'disabled': true,
      });
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(repo.logouts, 1);
      expect(s.exitReason, startsWith('Доступ закрыт администратором'));
      // Про записи — отдельной заметкой экрана входа, а не хвостом причины.
      expect(s.exitReason, isNot(contains('\n')));
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'pending');
      expect(await _note(c), kUnsentWritesKeptText);
    });

    test('профиля нет, очередь ушла — отметка очистки, прежняя запись о X '
        'забыта', () async {
      // Восстановление X: очередь ещё не ушла — X пока помнится.
      final (c, repo) = await _app(
        prefs: {_key('X'): 'pending'},
        settle: [false],
      );
      expect((await _prefs()).getString(_key('X')), 'pending');
      repo.docs.put('X', null);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(repo.logouts, 1);
      final p = await _prefs();
      expect(p.getBool(_mark), isTrue);
      expect(p.getString(_key('X')), isNull);
      expect(await _note(c), isNull);
    });
  });

  group('вход Firebase уже не этой вкладки — очередь X неизвестна', () {
    test(
      'выход в другой вкладке — без отметки очистки, X «неизвестно»',
      () async {
        final (c, repo) = await _app();
        repo.auth.set(null);
        await pumpEventQueue();
        expect(c.read(authControllerProvider).isAuthenticated, isFalse);
        expect(repo.order, <String>['local']);
        final p = await _prefs();
        expect(p.getBool(_mark), isNull);
        expect(p.getString(_key('X')), 'unknown');
        expect(await _note(c), kUnsentWritesMaybeKeptText);
      },
    );

    test('в другой вкладке вошёл Y — без отметки, X «неизвестно», вход Y не '
        'тронут', () async {
      final (c, repo) = await _app();
      repo.auth.set((uid: 'Y', email: 'Y@k.kg'));
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(repo.auth.current?.uid, 'Y');
      expect(repo.logouts, 0);
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'unknown');
    });

    test('«остались» не понижается до «неизвестно»', () async {
      final (c, repo) = await _app(
        prefs: {_key('X'): 'pending'},
        settle: [false],
      );
      repo.auth.set(null);
      await pumpEventQueue();
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'pending');
      expect(await _note(c), kUnsentWritesKeptText);
    });
  });

  group('пока ждали очередь, вход Firebase сменился — signOut не того '
      'сотрудника', () {
    // Ревью 5а: signedInHere фиксировался в начале выхода, а события
    // другого uid во время ожидания отбрасывались (_endingFor). Вошёл Y в
    // другой вкладке за эти 5 с — и выход X делал signOut... уже Y.
    test('отключение X: за время ожидания в другой вкладке вошёл Y — Y не '
        'выкидываем', () async {
      final (c, repo) = await _app();
      final gate = repo.settleGate = Completer<void>();
      repo.docs.put('X', <String, dynamic>{
        ...repo.docs.data['X']!,
        'disabled': true,
      });
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      repo.auth.set((uid: 'Y', email: 'Y@k.kg'));
      await pumpEventQueue();
      gate.complete();
      await pumpEventQueue();
      expect(repo.auth.current?.uid, 'Y', reason: 'выход X выкинул Y');
      expect(repo.logouts, 0);
      expect(repo.localEnds, 1);
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, startsWith('Доступ закрыт администратором'));
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'unknown');
    });

    test('«Выйти» X: за время ожидания в другой вкладке вошёл Y — Y не '
        'выкидываем', () async {
      final (c, repo) = await _app();
      final gate = repo.settleGate = Completer<void>();
      final out = c.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      repo.auth.set((uid: 'Y', email: 'Y@k.kg'));
      await pumpEventQueue();
      gate.complete();
      await out;
      await pumpEventQueue();
      expect(repo.auth.current?.uid, 'Y', reason: '«Выйти» X выкинул Y');
      expect(repo.logouts, 0);
      expect(repo.localEnds, 1);
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'unknown');
    });

    test('«Выйти» X: за время ожидания X вышел в другой вкладке — без '
        'signOut, X «неизвестно»', () async {
      final (c, repo) = await _app();
      final gate = repo.settleGate = Completer<void>();
      final out = c.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      repo.auth.set(null);
      await pumpEventQueue();
      gate.complete();
      await out;
      await pumpEventQueue();
      expect(repo.logouts, 0);
      expect(repo.localEnds, 1);
      final p = await _prefs();
      expect(p.getBool(_mark), isNull);
      expect(p.getString(_key('X')), 'unknown');
    });
  });

  group('старт приложения: clearCacheIfPending', () {
    test('отметка есть, uid запомнен — кэш НЕ стирается, Firestore не '
        'трогается, отметка остаётся', () async {
      SharedPreferences.setMockInitialValues({
        _mark: true,
        _key('X'): 'unknown',
      });
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0, reason: 'очередь X стёрта на старте');
      expect(db.pendingWaits, 0);
      final p = await _prefs();
      expect(p.getBool(_mark), isTrue);
      expect(p.getString(_key('X')), 'unknown');
    });

    test('отметка есть, никого не запомнено, очередь пуста — стирается, как '
        'раньше', () async {
      SharedPreferences.setMockInitialValues({_mark: true});
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isTrue);
      expect(db.clears, 1);
      expect((await _prefs()).getBool(_mark), isNull);
    });

    test('очередь текущего входа не ушла — не стирается, как раньше', () async {
      SharedPreferences.setMockInitialValues({_mark: true});
      final db = FakeStaffDb()
        ..pendingWrites = () =>
            Future<void>.error(TimeoutException('нет связи'));
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0);
      expect((await _prefs()).getBool(_mark), isTrue);
    });

    test('отметки нет — ничего не делает', () async {
      SharedPreferences.setMockInitialValues({_key('X'): 'pending'});
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears + db.pendingWaits, 0);
    });
  });

  group('повторный вход запомненного сотрудника', () {
    test('X вошёл снова, очередь ушла — X забыт; до того экран входа '
        'говорил о записях', () async {
      final (c, repo) = await _app(
        uid: null,
        prefs: {_key('X'): 'pending', _mark: true},
      );
      expect(await _note(c), kUnsentWritesKeptText);
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      expect(c.read(authControllerProvider).user?.id, 'X');
      await pumpEventQueue();
      final p = await _prefs();
      expect(p.getString(_key('X')), isNull);
      // Отметку очистки вход не трогает: её исполнит старт.
      expect(p.getBool(_mark), isTrue);
      // Выход с ушедшей очередью — и на экране входа заметки уже нет.
      await c.read(authControllerProvider.notifier).logout();
      expect(await _note(c), isNull);
    });

    test('вход не ждёт очередь: ожидание идёт в фоне', () async {
      final (c, repo) = await _app(uid: null, prefs: {_key('X'): 'pending'});
      repo.settleGate = Completer<void>(); // связи нет — очередь висит
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      expect(c.read(authControllerProvider).user?.id, 'X');
      await pumpEventQueue();
      expect(repo.order, contains('settle'));
      expect((await _prefs()).getString(_key('X')), 'pending');
    });

    test('X вошёл, очередь не ушла — X остаётся запомненным', () async {
      final (c, repo) = await _app(uid: null, prefs: {_key('X'): 'pending'});
      repo.settleDefault = false;
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      await pumpEventQueue();
      expect(repo.order, contains('settle'));
      expect((await _prefs()).getString(_key('X')), 'pending');
    });

    test('восстановление сеанса X на старте, очередь ушла — X забыт', () async {
      final (_, repo) = await _app(prefs: {_key('X'): 'unknown'});
      await pumpEventQueue();
      expect(repo.order, contains('settle'));
      expect((await _prefs()).getString(_key('X')), isNull);
    });

    test('вошёл ДРУГОЙ (Y) — запись о X не трогается, и его «Выйти» не даёт '
        'стереть очередь X на старте', () async {
      final (c, repo) = await _app(uid: null, prefs: {_key('X'): 'pending'});
      final n = c.read(authControllerProvider.notifier);
      await n.login('Y@k.kg', 'p');
      await pumpEventQueue();
      expect((await _prefs()).getString(_key('X')), 'pending');
      await n.logout(); // очередь Y ушла — кэш помечен к очистке
      final p = await _prefs();
      expect(p.getBool(_mark), isTrue);
      expect(p.getString(_key('X')), 'pending');
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0, reason: 'выход Y стёр бы очередь X');
      expect(repo.logouts, 1);
    });

    test('никого не запомнено — после входа очередь не ждём', () async {
      final (c, repo) = await _app(uid: null);
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      await pumpEventQueue();
      expect(repo.order, isNot(contains('settle')));
    });
  });

  group('сеанс Firebase остался, а сессия не началась', () {
    // Восстановление на старте не прочитало профиль (нет связи и нет кэша):
    // на экране вход, а вход Firebase — всё ещё X, и с ним очередь X.
    // Выхода не будет; войдёт другой — очередь сменится, не стираясь, но
    // его «Выйти» с ушедшей очередью поставил бы отметку, и старт стёр бы
    // очередь X. Раньше uid X нигде не запоминался.
    test('профиль не прочитался — uid «неизвестно», заметка на экране '
        'входа', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final repo = _Repo()
        ..failRestore = true
        ..docs.data['X'] = _profile('Кассир X');
      repo.auth.current = (uid: 'X', email: 'X@k.kg');
      final c = ProviderContainer(
        overrides: [authRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(c.dispose);
      c.listen<AuthState>(authControllerProvider, (_, _) {});
      await pumpEventQueue();
      expect(c.read(authControllerProvider).status, AuthStatus.unauthenticated);
      expect((await _prefs()).getString(_key('X')), 'unknown');
      expect(await _note(c), kUnsentWritesMaybeKeptText);
    });
  });

  group('отказ во входе (профиль не пускает): очередь до signOut', () {
    Future<(FakeStaffDb, FakeFirebaseAuth)> refuse() async {
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/u1': <String, dynamic>{
          'role': 'Кассир',
          'clinic_id': 'A',
          'disabled': true,
        },
      });
      final auth = FakeFirebaseAuth();
      await expectLater(
        AuthRepository(auth, db).login('u1@clinic.kg', 'secret'),
        throwsA(isA<AuthException>()),
      );
      expect(auth.signOuts, 1);
      expect(auth.currentUser, isNull);
      return (db, auth);
    }

    test('очередь не ушла — uid запомнен; ожидание было ДО signOut', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/u1': <String, dynamic>{
          'role': 'Кассир',
          'clinic_id': 'A',
          'disabled': true,
        },
      });
      final auth = FakeFirebaseAuth();
      int? signOutsAtWait;
      db.pendingWrites = () {
        signOutsAtWait = auth.signOuts;
        return Future<void>.error(TimeoutException('нет связи'));
      };
      await expectLater(
        AuthRepository(auth, db).login('u1@clinic.kg', 'secret'),
        throwsA(isA<AuthException>()),
      );
      expect(auth.signOuts, 1);
      expect(signOutsAtWait, 0, reason: 'очередь ждали уже после signOut');
      expect((await _prefs()).getString(_key('u1')), 'pending');
    });

    test('очередь ушла — прежняя запись об uid забыта', () async {
      SharedPreferences.setMockInitialValues({_key('u1'): 'pending'});
      final (db, _) = await refuse();
      expect(db.pendingWaits, greaterThan(0));
      expect((await _prefs()).getString(_key('u1')), isNull);
    });

    // Ревью 07.12: отказ ждёт очередь до 5 с, а `signOut` после ожидания
    // делался без сверки входа. Вошёл за эти секунды Y в другой вкладке —
    // отказ X выкидывал Y (сверка перед `signOut` была только у «Выйти»).
    test('пока ждали очередь, в другой вкладке вошёл Y — отказ X его не '
        'выкидывает; очередь X «неизвестно»', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/u1': <String, dynamic>{
          'role': 'Кассир',
          'clinic_id': 'A',
          'disabled': true,
        },
      });
      final auth = _OtherTabAuth();
      db.pendingWrites = () {
        auth.other = FakeUser(auth, 'Y', 'y@clinic.kg');
        return Future<void>.error(TimeoutException('нет связи'));
      };
      await expectLater(
        AuthRepository(auth, db).login('u1@clinic.kg', 'secret'),
        throwsA(isA<AuthException>()),
      );
      expect(auth.signOuts, 0, reason: 'отказ X выкинул вошедшего Y');
      expect(auth.currentUser?.uid, 'Y');
      expect((await _prefs()).getString(_key('u1')), 'unknown');
    });
  });

  // Ревью 07.12 (средняя). «Выйти» до 5 с ждёт очередь, пока вход ещё наш,
  // и только потом делает `signOut`. Закрыл человек вкладку в эти секунды
  // (так делают сразу после «Выйти») — `signOut` не случался, вход Firebase
  // X оставался в браузере, и следующий, кто откроет приложение на этом
  // компьютере, работал бы под X: с его правами и его `created_by`. До
  // решения 07.12.2026 «Выйти» начинался с `signOut`, и такого окна не было.
  group('«Выйти», а вкладку закрыли, пока выход ждал очередь', () {
    test('следующий старт заканчивает выход: вход X закрыт, сессия X не '
        'восстановлена, записи X — «неизвестно»', () async {
      final (c1, r1) = await _app();
      r1.settleGate = Completer<void>(); // связи нет; вкладку закрыли
      unawaited(c1.read(authControllerProvider.notifier).logout());
      await pumpEventQueue();
      expect(r1.auth.current?.uid, 'X', reason: 'signOut ещё не было');
      expect(r1.logouts, 0);

      final (c2, r2) = await _restart();
      final s = c2.read(authControllerProvider);
      expect(
        s.isAuthenticated,
        isFalse,
        reason: 'следующий за X работал бы под X',
      );
      expect(r2.logouts, 1);
      expect(r2.auth.current, isNull);
      final p = await _prefs();
      expect(p.getString(_key('X')), 'unknown');
      expect(p.getBool(_mark), isNull, reason: 'очередь X не проверена');
      expect(p.get(_exitKey('X')), isNull, reason: 'выход закончен');
      expect(await _note(c2), kUnsentWritesMaybeKeptText);
    });

    test('выход закончился сам — отметки нет, и сеанс X после нового входа '
        'восстанавливается как обычно', () async {
      final (c, _) = await _app();
      await c.read(authControllerProvider.notifier).logout();
      expect(
        (await _prefs()).getKeys().where(
          (k) => k.startsWith('cadmir_exit_requested__'),
        ),
        isEmpty,
      );
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      final (c2, r2) = await _restart();
      expect(c2.read(authControllerProvider).user?.id, 'X');
      expect(r2.logouts, 0);
    });

    test('отметка X осталась, X вошёл снова — вход её снимает, сеанс X '
        'восстанавливается', () async {
      final (c, _) = await _app(uid: null, prefs: {_exitKey('X'): true});
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      expect((await _prefs()).get(_exitKey('X')), isNull);
      final (c2, r2) = await _restart();
      expect(c2.read(authControllerProvider).user?.id, 'X');
      expect(r2.logouts, 0);
    });

    test('отметка X, а в браузере вошёл Y — Y восстанавливается, его не '
        'выкидываем', () async {
      SharedPreferences.setMockInitialValues({_exitKey('X'): true});
      final (c, r) = await _restart(uid: 'Y');
      expect(c.read(authControllerProvider).user?.id, 'Y');
      expect(r.logouts, 0);
    });
  });

  // Ревью 07.12. Сохранение в IndexedDB у нас однооконное: вторая вкладка
  // работает на кэше в памяти, и её очередь пуста, даже когда первая
  // вкладка держит неотправленный платёж X. Проверка очереди во второй
  // вкладке «проходит» сразу — и она забывала X, хотя очередь X лежит у
  // первой.
  group('две вкладки: очередь X у одной, «Выйти» — в другой', () {
    test('первая ещё ждёт очередь, вторая вышла с «пустой» очередью — X не '
        'забыт, старт кэш не стирает', () async {
      final (c1, r1) = await _app();
      final (c2, r2) = await _tab(r1.auth); // кэш в памяти: очередь пуста
      final gate = r1.settleGate = Completer<void>(); // очередь X не уходит
      final out1 = c1.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      expect(c2.read(authControllerProvider).user?.id, 'X');
      await c2.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      expect(r2.logouts, 1);
      gate.complete(); // ожидание первой отвергнуто сменой входа
      await out1;
      await pumpEventQueue();
      expect(r1.logouts, 0);
      final p = await _prefs();
      expect(
        p.getString(_key('X')),
        'unknown',
        reason: 'X забыт, а его очередь осталась в первой вкладке',
      );
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0);
      expect(await _note(c1), kUnsentWritesMaybeKeptText);
    });

    test('первая открыта, X вышел во второй — первая запоминает X, и вторая '
        'этого не стирает', () async {
      final (c1, r1) = await _app();
      final (c2, r2) = await _tab(r1.auth);
      await c2.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      expect(r2.logouts, 1);
      expect(c1.read(authControllerProvider).isAuthenticated, isFalse);
      expect(r1.localEnds, 1);
      final p = await _prefs();
      expect(
        p.getString(_key('X')),
        'unknown',
        reason: 'вторая забыла X после того, как первая его запомнила',
      );
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0);
    });
  });

  group('отметка «Выйти» хранит время', () {
    test('markExitRequested пишет время (только uid в ключе), '
        'exitRequestedAt его читает, clearExitRequested снимает', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final before = DateTime.now().millisecondsSinceEpoch;
      await markExitRequested('X');
      final p = await _prefs();
      expect(p.get(_exitKey('X')), isA<int>());
      expect(p.getKeys().where((k) => k.contains('@')), isEmpty);
      final at = await exitRequestedAt('X');
      expect(at, isNotNull);
      expect(at!.millisecondsSinceEpoch, greaterThanOrEqualTo(before));
      expect(
        at.millisecondsSinceEpoch,
        lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch),
      );
      expect(await isExitRequested('X'), isTrue);
      await clearExitRequested('X');
      expect(await exitRequestedAt('X'), isNull);
      expect(await isExitRequested('X'), isFalse);
    });

    test('отметка прежней сборки (`true`) — «очень давно», и выход по ней '
        'по-прежнему заканчивается', () async {
      SharedPreferences.setMockInitialValues({_exitKey('X'): true});
      expect(
        await exitRequestedAt('X'),
        DateTime.fromMillisecondsSinceEpoch(0),
      );
      expect(await isExitRequested('X'), isTrue);
    });
  });

  // Ревью дельты 07.12 (средняя, вторая вкладка). X нажал «Выйти» во
  // вкладке A без связи и закрыл её за эти ≤5 с: `signOut` не случился, и
  // общий вход Firebase остался X. Вкладка B того же браузера события входа
  // не получала, а отметку «Выйти» читал только старт приложения — B
  // оставалась в сессии X, и следующий за этим компьютером работал в ней
  // под X, с его правами и его `created_by`. Теперь B замечает отметку
  // старше порога и заканчивает выход сама.
  group('«Выйти» в одной вкладке, её закрыли, а вторая открыта', () {
    test('вторая вкладка заканчивает выход сама: вход X закрыт, сессия X '
        'закрыта с причиной, записи X — «неизвестно»', () async {
      final (c1, r1) = await _app(watch: _fast);
      final (c2, r2) = await _tab(r1.auth, watch: _fast);
      expect(c2.read(authControllerProvider).user?.id, 'X');
      r1.settleGate = Completer<void>(); // связи нет — очередь X не уходит
      unawaited(c1.read(authControllerProvider.notifier).logout());
      await pumpEventQueue();
      expect((await _prefs()).containsKey(_exitKey('X')), isTrue);
      c1.dispose(); // вкладку A закрыли посреди ожидания
      expect(r1.auth.current?.uid, 'X', reason: 'signOut ещё не было');

      await _until(() => !c2.read(authControllerProvider).isAuthenticated);
      final s = c2.read(authControllerProvider);
      expect(
        s.isAuthenticated,
        isFalse,
        reason: 'следующий за X работал бы во второй вкладке под X',
      );
      expect(s.exitReason, kAbandonedExitFinishedText);
      expect(SessionEnd.reason, kAbandonedExitFinishedText);
      expect(r2.logouts, 1, reason: 'вход Firebase X остался в браузере');
      expect(r2.auth.current, isNull);
      expect(r1.logouts, 0);
      final p = await _prefs();
      expect(p.getString(_key('X')), 'unknown');
      expect(p.getBool(_mark), isNull, reason: 'очередь X не проверена');
      expect(p.containsKey(_exitKey('X')), isFalse, reason: 'выход закончен');
      expect(await _note(c2), kUnsentWritesMaybeKeptText);
    });

    test('первая вкладка жива и ещё выходит — вторая до порога не '
        'вмешивается; первая закончила сама — вторая выходит по событию, '
        'без своего signOut', () async {
      const slow = AbandonedExitWatch(
        every: Duration(milliseconds: 5),
        after: Duration(minutes: 1),
      );
      final (c1, r1) = await _app(watch: slow);
      final (c2, r2) = await _tab(r1.auth, watch: slow);
      final gate = r1.settleGate = Completer<void>();
      final out1 = c1.read(authControllerProvider.notifier).logout();
      // Около 20 проверок второй вкладки, пока первая ждёт очередь.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(c2.read(authControllerProvider).user?.id, 'X');
      expect(r1.logouts + r2.logouts, 0);
      gate.complete(); // связь появилась — очередь ушла
      await out1;
      await pumpEventQueue();
      expect(r1.logouts, 1);
      expect(r2.logouts, 0, reason: 'второй signOut');
      final s = c2.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, kSignedOutElsewhereText);
      expect((await _prefs()).containsKey(_exitKey('X')), isFalse);
    });

    test('первая вкладка зависла дольше порога и потом ожила — вторая уже '
        'закончила выход; второго signOut нет, X «неизвестно»', () async {
      final (c1, r1) = await _app(watch: _fast);
      final (c2, r2) = await _tab(r1.auth, watch: _fast);
      final gate = r1.settleGate = Completer<void>();
      final out1 = c1.read(authControllerProvider.notifier).logout();
      await _until(() => !c2.read(authControllerProvider).isAuthenticated);
      expect(
        c2.read(authControllerProvider).exitReason,
        kAbandonedExitFinishedText,
      );
      expect(r2.logouts, 1);
      gate.complete(); // первая ожила: её ожидание отвергнуто сменой входа
      await out1;
      await pumpEventQueue();
      expect(
        r1.logouts,
        0,
        reason: 'второй signOut — выкинул бы того, кто успел войти',
      );
      expect(r1.localEnds, 1);
      expect(c1.read(authControllerProvider).isAuthenticated, isFalse);
      final p = await _prefs();
      expect(p.getString(_key('X')), 'unknown');
      expect(p.getBool(_mark), isNull);
      expect(p.containsKey(_exitKey('X')), isFalse);
    });

    // Вход Firebase у вкладок общий, но о `signOut` другой вкладки эта
    // узнаёт не сразу: сверка входа в опоздавшей первой вкладке ещё видит
    // X (здесь у неё своя копия входа, вторая её не трогает). Без проверки
    // своей отметки первая, чья очередь ушла, забыла бы X и пометила кэш к
    // очистке — а очередь второй вкладки, закончившей выход, никто не
    // проверял — и сделала бы второй `signOut`.
    test('опоздавшая первая вкладка ещё видит вход X, а выход уже закончила '
        'вторая — первая X не забывает, кэш не помечает, второго signOut '
        'нет', () async {
      final (c1, r1) = await _app(watch: _fast);
      final (c2, r2) = await _tab(
        _Auth()..current = (uid: 'X', email: 'X@k.kg'),
        watch: _fast,
      );
      expect(c2.read(authControllerProvider).user?.id, 'X');
      final gate = r1.settleGate = Completer<void>();
      final out1 = c1.read(authControllerProvider.notifier).logout();
      await _until(() => !c2.read(authControllerProvider).isAuthenticated);
      expect(r2.logouts, 1);
      expect(r1.auth.current?.uid, 'X', reason: 'первая ещё не узнала');
      gate.complete(); // очередь первой вкладки ушла
      await out1;
      await pumpEventQueue();
      expect(r1.logouts, 0, reason: 'второй signOut');
      expect(r1.localEnds, 1);
      expect(c1.read(authControllerProvider).isAuthenticated, isFalse);
      final p = await _prefs();
      expect(
        p.getString(_key('X')),
        'unknown',
        reason: 'X забыт, а очередь второй вкладки не проверена',
      );
      expect(p.getBool(_mark), isNull);
      expect(p.containsKey(_exitKey('X')), isFalse);
    });

    // Самый поздний порядок, который допускают проверки в живой первой
    // вкладке: она увидела свою отметку (ещё не забранную) и вход X, её
    // очередь ушла, а её «забыть X» и отметка очистки кэша легли уже во
    // время `signOut` этой вкладки — после того, как эта запомнила X.
    // Очередь этой вкладки никто не проверял.
    test('живая первая вкладка забыла X прямо перед signOut второй — X всё '
        'равно «неизвестно», старт кэш не стирает', () async {
      final (c, r) = await _app(watch: _fast);
      await _markExit('X', const Duration(hours: 1));
      r.beforeSignOut = () async {
        await forgetUnsentWrites('X');
        await markCacheClearPending();
      };
      await _until(() => !c.read(authControllerProvider).isAuthenticated);
      expect(r.logouts, 1);
      expect(
        (await _prefs()).getString(_key('X')),
        'unknown',
        reason: 'X забыт, а очередь этой вкладки не проверена',
      );
      final db = FakeStaffDb();
      expect(await clearCacheIfPending(db), isFalse);
      expect(db.clears, 0);
    });

    test('отметка X давняя, а вход Firebase уже Y (вкладка ещё не узнала) — '
        'Y не выкидываем; вход снова X — выход заканчивается', () async {
      final (c, r) = await _app(watch: _fast);
      await _markExit('X', const Duration(hours: 1));
      r.auth.current = (uid: 'Y', email: 'Y@k.kg'); // без события
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(r.logouts, 0, reason: 'выход X выкинул Y');
      expect(r.auth.current?.uid, 'Y');
      expect(c.read(authControllerProvider).user?.id, 'X');
      expect((await _prefs()).containsKey(_exitKey('X')), isTrue);
      // Зеркало: та же отметка при входе X — проверка жива.
      r.auth.current = (uid: 'X', email: 'X@k.kg');
      await _until(() => !c.read(authControllerProvider).isAuthenticated);
      expect(r.logouts, 1);
      expect(r.auth.current, isNull);
    });

    test('X вошёл снова — давняя отметка его не выкидывает; отметка прежней '
        'сборки после входа — выкидывает', () async {
      final (c, r) = await _app(
        uid: null,
        watch: _fast,
        prefs: {
          _exitKey('X'): DateTime.now()
              .subtract(const Duration(hours: 1))
              .millisecondsSinceEpoch,
        },
      );
      await c.read(authControllerProvider.notifier).login('X@k.kg', 'p');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(c.read(authControllerProvider).user?.id, 'X');
      expect(r.logouts, 0, reason: 'старая отметка выкинула вошедшего X');
      // Зеркало: отметка `true` прежней сборки — «очень давно».
      await (await _prefs()).setBool(_exitKey('X'), true);
      await _until(() => !c.read(authControllerProvider).isAuthenticated);
      expect(r.logouts, 1);
      expect(
        c.read(authControllerProvider).exitReason,
        kAbandonedExitFinishedText,
      );
    });

    test('свой «Выйти» здесь же не закончился (signOut упал) — проверка '
        'заканчивает его без слов о другой вкладке', () async {
      final (c, r) = await _app(watch: _fast);
      r.signOutError = StateError('нет связи с Firebase Auth');
      await expectLater(
        c.read(authControllerProvider.notifier).logout(),
        throwsStateError,
      );
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      await _until(() => !c.read(authControllerProvider).isAuthenticated);
      expect(r.logouts, 2);
      expect(r.auth.current, isNull);
      expect(c.read(authControllerProvider).exitReason, isNull);
    });

    // Шаг проверки уже решил заканчивать выход (отметка давняя, вход X), а
    // X в эти мгновения снова вошёл в другой вкладке: вход снимает
    // отметку, вход Firebase — снова X. `signOut` отсюда выкинул бы только
    // что вошедшего X.
    test('X вошёл снова, когда эта вкладка уже начала заканчивать выход — '
        'выход отменён, вход X не тронут', () async {
      _ManualTimer? timer;
      final (c, r) = await runZoned(
        () => _app(watch: _fast),
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, period, f) =>
              timer = _ManualTimer(zone.bindUnaryCallback(f)),
        ),
      );
      final p = await _prefs();
      await _markExit('X', const Duration(hours: 1));
      var reads = 0;
      r.onCurrentUid = () {
        // Второе чтение за шаг — сверка после чтения отметки: решение уже
        // принято, дальше — выход.
        if (++reads == 2) unawaited(p.remove(_exitKey('X')));
      };
      timer!.fire();
      await pumpEventQueue();
      expect(reads, greaterThanOrEqualTo(3), reason: 'выход не начинался');
      expect(r.logouts + r.localEnds, 0, reason: 'выкинул вошедшего снова X');
      expect(c.read(authControllerProvider).user?.id, 'X');
      expect(r.auth.current?.uid, 'X');
      // Зеркало: тот же шаг без повторного входа выход заканчивает.
      r.onCurrentUid = null;
      await _markExit('X', const Duration(hours: 1));
      timer!.fire();
      await pumpEventQueue();
      expect(r.logouts, 1);
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
    });

    // Таймеры скрытой вкладки браузер вправе откладывать (до раза в минуту),
    // а сессию ушедшего увидит тот, кто на неё переключился.
    test('вкладку вернули на экран — проверка сразу, не дожидаясь шага '
        'таймера', () async {
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      final (c, r) = await runZoned(
        () => _app(watch: _fast),
        zoneSpecification: ZoneSpecification(
          // Шаг таймера не наступает сам — проверяет только возврат.
          createPeriodicTimer: (self, parent, zone, period, f) =>
              _ManualTimer(zone.bindUnaryCallback(f)),
        ),
      );
      await _markExit('X', const Duration(hours: 1));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).user?.id, 'X');
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(r.logouts, 1);
      expect(
        c.read(authControllerProvider).exitReason,
        kAbandonedExitFinishedText,
      );
    });

    test('по умолчанию (не веб) проверки нет — таймер не заводится; '
        'включённая заводит один и гасит его с вкладкой', () async {
      expect(kIsWeb, isFalse);
      expect(kAbandonedExitAfter > kExitPendingWritesWait, isTrue);
      expect(kAbandonedExitCheckEvery < kAbandonedExitAfter, isTrue);
      final periodic = <Timer>[];
      final spec = ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, period, f) {
          final t = parent.createPeriodicTimer(zone, period, f);
          periodic.add(t);
          return t;
        },
      );
      final (c, r) = await runZoned(() => _app(), zoneSpecification: spec);
      expect(c.read(abandonedExitWatchProvider), isNull);
      expect(periodic, isEmpty);
      // Зеркало: счёт таймеров работает.
      final (c2, _) = await runZoned(
        () => _tab(r.auth, watch: _fast),
        zoneSpecification: spec,
      );
      expect(periodic, hasLength(1));
      c2.dispose();
      expect(
        periodic.single.isActive,
        isFalse,
        reason: 'таймер пережил вкладку',
      );
      // И давняя отметка без проверки сессию не трогает.
      await _markExit('X', const Duration(hours: 1));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.read(authControllerProvider).user?.id, 'X');
      expect(r.logouts, 0);
    });
  });
}
