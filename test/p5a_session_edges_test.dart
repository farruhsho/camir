// Подделки Firestore реализуют запечатанные классы SDK — как и
// test/p5a_auth_fakes.dart.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p5a_auth_fakes.dart';

/// Подэтап 5а, края сеанса, найденные ревью клиента и живой выкатки
/// (07.12.2026): вход Firebase сменился в другой вкладке без «никто не
/// вошёл», автоматический выход при непустой очереди записей, отмена
/// потока профиля, серверное подтверждение кэшированного снимка.
///
/// Поток профиля здесь — НАСТОЯЩИЙ [ownProfileEvents], а вход и документ
/// ведут себя как во FlutterFire и Firestore: новому слушателю
/// `authStateChanges` сразу отдаёт текущего пользователя (firebase_auth_web
/// 6.2.5, `yield currentUser`), снимок документа — текущий документ.
/// Вход Firebase у вкладок одного браузера общий ([_LiveAuth.set] — это и
/// «другая вкладка», и своя).
typedef _U = ({String uid, String? email});

class _LiveAuth {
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

class _LiveDocs {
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

class _LiveRepo extends Fake implements AuthRepository {
  final auth = _LiveAuth();
  final docs = _LiveDocs();

  /// Выходы с `signOut` (закрыт вход Firebase — у ВСЕХ вкладок браузера).
  int logouts = 0;

  /// Выходы без `signOut` (закрыта только сессия этой вкладки).
  int localEnds = 0;

  /// Порядок событий выхода: `settle`, `logout`, `local`.
  final order = <String>[];

  /// Что ответит ожидание очереди записей и сколько его ждут.
  bool settleResult = true;
  Completer<void>? settleGate;
  Completer<void>? readGate;

  AuthUser _start(String uid, String? email) {
    final u = authUserFromProfile(uid, docs.data[uid]!, fallbackEmail: email);
    ClinicScope.current = u.clinicId;
    ClinicScope.homeClinic = u.clinicId;
    ClinicScope.isPlatformAdmin = u.isPlatformAdmin;
    return u;
  }

  @override
  Future<AuthUser?> currentUser() async {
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
  Future<OwnProfileSnapshot?> readOwnProfile() async {
    // Как настоящее чтение: чей профиль читать, решено В НАЧАЛЕ запроса.
    final u = auth.current;
    if (u == null) return null;
    final g = readGate;
    if (g != null) await g.future;
    return OwnProfileSnapshot(
      uid: u.uid,
      data: docs.data[u.uid],
      fromCache: false,
      authEmail: u.email,
    );
  }

  @override
  Stream<OwnProfileEvent> watchOwnProfile() =>
      ownProfileEvents(auth.changes(), docs.snapshots);

  @override
  String? get currentUid => auth.current?.uid;

  @override
  Future<bool> settlePendingWrites(Duration timeout) async {
    order.add('settle');
    final g = settleGate;
    if (g != null) await g.future;
    return settleResult;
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
    ClinicScope.clear();
    auth.set(null);
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, dynamic> _profile(String name, List<String> perms) =>
    <String, dynamic>{
      'full_name': name,
      'role': 'Кассир',
      'clinic_id': 'A',
      'permissions': perms,
    };

Future<(ProviderContainer, _LiveRepo)> _restoredAs(String uid) async {
  final repo = _LiveRepo();
  repo.docs.data['X'] = _profile('Кассир X', [
    'payments.read',
    'payments.create',
  ]);
  repo.docs.data['Y'] = _profile('Кассир Y', ['payments.read']);
  repo.auth.current = (uid: uid, email: '$uid@k.kg');
  final c = ProviderContainer(
    overrides: [authRepositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(c.dispose);
  c.listen<AuthState>(authControllerProvider, (_, _) {});
  await pumpEventQueue();
  expect(c.read(authControllerProvider).user?.id, uid);
  return (c, repo);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SessionEnd.reason = null;
  });
  tearDown(() {
    ClinicScope.clear();
    SessionEnd.reason = null;
  });

  group('вход Firebase сменился в другой вкладке (X → Y без «никто не '
      'вошёл»)', () {
    // Две вкладки на одном компьютере регистратуры. В другой вкладке X
    // вышел и вошёл Y; эта вкладка в фоне опрашивает IndexedDB раз в
    // 800 мс (и реже, если скрыта) и видит сразу итог — Y. Раньше снимок
    // чужого uid считался «от прежней подписки» и отбрасывался: вкладка
    // показывала X с его меню и кнопками, а запросы и created_by шли
    // токеном Y.
    test(
      'сессия X закрыта с причиной; вход Y в другой вкладке не тронут',
      () async {
        final (c, repo) = await _restoredAs('X');
        repo.auth.set((uid: 'Y', email: 'Y@k.kg'));
        await pumpEventQueue();
        final s = c.read(authControllerProvider);
        expect(s.isAuthenticated, isFalse);
        expect(s.exitReason, startsWith(kOtherUserSignedInText));
        // signOut отсюда закрыл бы вход Y и в его вкладке: вход Firebase у
        // вкладок общий.
        expect(repo.auth.current?.uid, 'Y');
        expect(repo.logouts, 0);
        expect(repo.localEnds, 1);
        expect(ClinicScope.current, isNull);
        // Очередь X уже не проверить (вход не наш): кэш к очистке НЕ
        // помечен, uid X запомнен «неизвестно» — старт не сотрёт его
        // неотправленные записи (решение владельца 07.12.2026). Раньше
        // здесь ставилась отметка очистки.
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        expect(prefs.getBool('cadmir_cache_clear_pending'), isNull);
        expect(prefs.getString('cadmir_unsent_writes__X'), 'unknown');
      },
    );

    test('X → «никто не вошёл» → Y — выход с причиной, как раньше', () async {
      final (c, repo) = await _restoredAs('X');
      repo.auth.set(null);
      await pumpEventQueue();
      repo.auth.set((uid: 'Y', email: 'Y@k.kg'));
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, startsWith(kSignedOutElsewhereText));
      // Вход Firebase уже ничей — закрыта только эта вкладка: signOut
      // отсюда мог бы закрыть вход Y, успевшего войти в другой вкладке.
      expect(repo.logouts, 0);
      expect(repo.localEnds, 1);
      expect(repo.auth.current?.uid, 'Y');
    });

    test('«Выйти» и вход Y в ЭТОЙ вкладке — Y работает', () async {
      final (c, repo) = await _restoredAs('X');
      final n = c.read(authControllerProvider.notifier);
      await n.logout();
      await pumpEventQueue();
      await n.login('Y@k.kg', 'p');
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isTrue, reason: s.exitReason);
      expect(s.user!.id, 'Y');
      expect(s.exitReason, isNull);
      expect(repo.logouts, 1);
      expect(repo.localEnds, 0);
    });

    test('смена клиники (сброс списка) — сессия та же', () async {
      final (c, repo) = await _restoredAs('X');
      final before = c.read(authControllerProvider);
      invalidateClinicScoped(c.invalidate);
      await pumpEventQueue();
      expect(identical(c.read(authControllerProvider), before), isTrue);
      expect(repo.logouts + repo.localEnds, 0);
    });

    // Чтение «Моей подписи», начатое под X, дочиталось, когда в этой же
    // вкладке уже «Выйти» и вход Y. Его снимок чужой — но это не смена
    // входа в другой вкладке, а опоздавший ответ: выкидывать Y им нельзя.
    test('refresh() X дочитался после «Выйти» и входа Y — Y не выкидывает '
        'и не подменяет', () async {
      final (c, repo) = await _restoredAs('X');
      final n = c.read(authControllerProvider.notifier);
      final gate = repo.readGate = Completer<void>();
      final pending = n.refresh();
      await pumpEventQueue();
      repo.readGate = null;
      await n.logout();
      await pumpEventQueue();
      await n.login('Y@k.kg', 'p');
      await pumpEventQueue();
      gate.complete();
      await pending;
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isTrue, reason: s.exitReason);
      expect(s.user!.id, 'Y');
      expect(s.user!.fullName, 'Кассир Y');
      expect(repo.logouts, 1);
      expect(repo.localEnds, 0);
    });
  });

  group('автоматический выход и очередь записей (ТЗ 5.12)', () {
    // Офлайн-персистентность: запись ложится в очередь и уходит на сервер
    // позже. Раньше выход по вердикту (отключён) закрывал сессию сразу:
    // окно оплаты исчезало вместе с ответом сервера на свою запись, а
    // экран выхода молчал о том, что что-то могло не дойти.
    test('отключение: сначала ограниченно ждём очередь (вход ещё наш), '
        'потом выход', () async {
      final (c, repo) = await _restoredAs('X');
      repo.docs.put('X', <String, dynamic>{
        ...repo.docs.data['X']!,
        'disabled': true,
      });
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      // Две проверки очереди (вторая — записи, сделанные во время первой),
      // потом signOut.
      expect(repo.order, <String>['settle', 'settle', 'logout']);
      expect(s.exitReason, startsWith('Доступ закрыт администратором'));
      // Про записи — не хвостом причины, а заметкой экрана входа.
      expect(s.exitReason, isNot(contains('\n')));
      // Для friendlyError — сама причина.
      expect(SessionEnd.reason, startsWith('Доступ закрыт администратором'));
      expect(SessionEnd.reason, isNot(contains('\n')));
      // Очередь ушла — кэш помечен к очистке, как раньше.
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getBool('cadmir_cache_clear_pending'), isTrue);
    });

    test('очередь не ушла за отведённое время — кэш не помечен, uid '
        'запомнен, экран входа говорит про записи', () async {
      final (c, repo) = await _restoredAs('X');
      repo.settleResult = false;
      repo.docs.put('X', null); // профиль удалён — тот же путь вердикта
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(repo.logouts, 1);
      expect(
        s.exitReason,
        'Профиль сотрудника не найден. Обратитесь к администратору.',
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getBool('cadmir_cache_clear_pending'), isNull);
      expect(prefs.getString('cadmir_unsent_writes__X'), 'pending');
      expect(
        await c.read(unsentWritesNoteProvider.future),
        kUnsentWritesKeptText,
      );
    });

    test('вход уже не наш (выход в другой вкладке) — очередь не ждём, но '
        'говорим, что записи могли остаться', () async {
      final (c, repo) = await _restoredAs('X');
      repo.auth.set(null);
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(repo.order, <String>['local']);
      expect(s.exitReason, kSignedOutElsewhereText);
      expect(
        await c.read(unsentWritesNoteProvider.future),
        kUnsentWritesMaybeKeptText,
      );
    });

    test(
      'пока ждём очередь, второе событие не начинает второй выход',
      () async {
        final (c, repo) = await _restoredAs('X');
        final gate = repo.settleGate = Completer<void>();
        repo.docs.put('X', <String, dynamic>{
          ...repo.docs.data['X']!,
          'disabled': true,
          'blocked_reason': 'увольнение',
        });
        await pumpEventQueue();
        // Ждём очередь: на экране ещё X, окно оплаты получает ответ
        // сервера на свою запись — и отказ правил показан причиной.
        expect(c.read(authControllerProvider).isAuthenticated, isTrue);
        expect(SessionEnd.reason, contains('Причина: увольнение.'));
        repo.docs.put('X', <String, dynamic>{
          ...repo.docs.data['X']!,
          'blocked_reason': 'увольнение (уточнено)',
        });
        await pumpEventQueue();
        gate.complete();
        await pumpEventQueue();
        final s = c.read(authControllerProvider);
        expect(s.isAuthenticated, isFalse);
        expect(repo.logouts, 1);
        expect(s.exitReason, contains('Причина: увольнение.'));
      },
    );

    // «Выйти» по кнопке, пока выход по вердикту ждёт очередь, — тот же
    // выход, а не второй. Раньше кнопка выходила сразу, и в этой же вкладке
    // мог войти Y до конца ожидания; теперь экран на месте, пока выход не
    // кончится. Вход Y в ДРУГОЙ вкладке за это время —
    // test/p5a_logout_queue_test.dart («signOut не того сотрудника»).
    test('«Выйти» во время ожидания — тот же выход: один signOut, причина '
        'вердикта', () async {
      final (c, repo) = await _restoredAs('X');
      final gate = repo.settleGate = Completer<void>();
      repo.docs.put('X', <String, dynamic>{
        ...repo.docs.data['X']!,
        'disabled': true,
      });
      await pumpEventQueue();
      final out = c.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      gate.complete();
      await out;
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(repo.logouts, 1);
      expect(s.exitReason, startsWith('Доступ закрыт администратором'));
    });
  });

  group('поток профиля: отмена без утечки подписки', () {
    // Пересоздание ownStaffProvider (вход, выход, смена клиники) отменяет
    // поток. Раньше он ждал отмену подписки на профиль, а поток входа был
    // ещё подписан: событие входа в это окно открывало подписку на
    // staff/{uid}, которую не отменял уже никто.
    test(
      'событие входа во время отмены — подписка на профиль не остаётся',
      () async {
        final users = StreamController<({String uid, String? email})?>();
        final active = <String, int>{};
        final cancelGate = Completer<void>();
        Stream<OwnProfileSnapshot> profileOf(String uid, String? email) {
          late final StreamController<OwnProfileSnapshot> c;
          c = StreamController<OwnProfileSnapshot>(
            onListen: () => active[uid] = (active[uid] ?? 0) + 1,
            // Отмена слушателя Firestore — асинхронная (канал платформы).
            onCancel: () async {
              await cancelGate.future;
              active[uid] = active[uid]! - 1;
            },
          );
          return c.stream;
        }

        final sub = ownProfileEvents(users.stream, profileOf).listen((_) {});
        users.add((uid: 'X', email: null));
        await pumpEventQueue();
        expect(active['X'], 1);
        final cancelling = sub.cancel();
        users.add((uid: 'Y', email: null));
        await pumpEventQueue();
        cancelGate.complete();
        await cancelling;
        await pumpEventQueue();
        expect(active['X'], 0);
        expect(active['Y'] ?? 0, 0, reason: 'подписка на staff/Y осталась');
      },
    );
  });

  group('подписка на свой профиль: серверное подтверждение кэша', () {
    // Firestore без includeMetadataChanges НЕ присылает события, когда
    // меняется только «из кэша → подтверждено сервером» (QueryListener
    // .shouldRaiseEvent, @firebase/firestore 4.8.0). Контроллер же
    // отключение из кэша нарочно не исполняет и ждёт сервер — без
    // метаданных он ждал бы вечно: отключение, пришедшее, пока сессия
    // восстанавливалась, пересозданная подписка отдавала только из кэша.
    test('кэшированный снимок отключения подтверждается сервером', () async {
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/u1': <String, dynamic>{
          'role': 'Кассир',
          'clinic_id': 'A',
          'disabled': true,
        },
      })..cachedFirst = true;
      final auth = FakeFirebaseAuth(signedIn: true);
      final repo = AuthRepository(auth, db);
      final got = <OwnProfileSnapshot>[];
      final sub = repo.watchOwnProfile().listen((e) {
        if (e is OwnProfileSnapshot) got.add(e);
      });
      await pumpEventQueue();
      await sub.cancel();
      expect(got.map((e) => e.fromCache), containsAllInOrder([true, false]));
      expect(got.last.data?['disabled'], isTrue);
    });
  });

  group(
    'AuthRepository.settlePendingWrites — ограниченное ожидание очереди',
    () {
      AuthRepository repoWith(Future<void> Function()? pending) =>
          AuthRepository(
            FakeFirebaseAuth(signedIn: true),
            FakeStaffDb()..pendingWrites = pending,
          );

      test('очередь ушла — true', () async {
        expect(
          await repoWith(null).settlePendingWrites(const Duration(seconds: 1)),
          isTrue,
        );
      });

      test('очередь не уходит (нет связи) — false по истечении срока, а не '
          'вечное ожидание', () async {
        final never = Completer<void>();
        expect(
          await repoWith(
            () => never.future,
          ).settlePendingWrites(const Duration(milliseconds: 50)),
          isFalse,
        );
      });

      test('ожидание сорвалось (смена входа его отменяет) — false', () async {
        expect(
          await repoWith(
            () => Future<void>.error(StateError('user changed')),
          ).settlePendingWrites(const Duration(seconds: 1)),
          isFalse,
        );
      });
    },
  );
}
