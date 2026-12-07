import 'dart:async';

import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart' show BadgeKind;
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Подэтап 5а (docs/ibn_sina/PHASE5_TZ.md, 5.2): подписка на свой
/// профиль, чистая пересборка `AuthUser`, вердикт и выход с причиной.
///
/// Репозиторий входа подменён: поток событий профиля — в руках теста, а
/// `currentUser()` ведёт себя как настоящий `_startSession` — ставит
/// `ClinicScope` в клинику ПРОФИЛЯ. Именно поэтому пересборка через него
/// и была бы дефектом.
class _Repo extends Fake implements AuthRepository {
  _Repo(this.uid, this.profile);

  /// Кто войдёт следующим `login()` (и чей профиль отдают чтения).
  String uid;
  Map<String, dynamic> profile;

  final events = StreamController<OwnProfileEvent>.broadcast();
  int logouts = 0;
  int subscriptions = 0;

  /// Если задан — `readOwnProfile()` ждёт его (чтение по сети).
  Completer<void>? gate;

  /// Вошёл ли кто-то в Firebase (сеанс восстановлен или вход, до выхода).
  bool signedIn = false;

  /// Выход сверяет вход Firebase прямо перед `signOut`.
  @override
  String? get currentUid => signedIn ? uid : null;

  @override
  Future<AuthUser?> currentUser() async {
    signedIn = true;
    final u = authUserFromProfile(uid, profile);
    ClinicScope.current = u.clinicId;
    ClinicScope.isPlatformAdmin = u.isPlatformAdmin;
    ClinicScope.homeClinic = u.clinicId;
    return u;
  }

  /// Вход — как настоящий `_startSession`: сессия в клинику профиля.
  @override
  Future<AuthUser> login(String email, String password) async =>
      (await currentUser())!;

  @override
  Future<OwnProfileSnapshot?> readOwnProfile() async {
    // Как настоящее чтение: чей профиль читать, решено В НАЧАЛЕ запроса.
    final who = uid;
    final g = gate;
    if (g != null) await g.future;
    return OwnProfileSnapshot(uid: who, data: profile, fromCache: false);
  }

  @override
  Stream<OwnProfileEvent> watchOwnProfile() {
    subscriptions++;
    return events.stream;
  }

  /// Очередь записей ушла сразу (связь есть).
  @override
  Future<bool> settlePendingWrites(Duration timeout) async => true;

  /// Выходы без `signOut` (вход Firebase уже чужой).
  int localEnds = 0;

  @override
  Future<void> endLocalSession() async {
    localEnds++;
    ClinicScope.clear();
  }

  @override
  Future<void> logout() async {
    logouts++;
    // Выход по кругу (свой signOut прислал «никто не вошёл», а тот запустил
    // новый выход) — отказ сразу, а не бесконечная петля: без этого тест
    // зависал, а не краснел.
    if (logouts > 3) {
      throw StateError('выход по кругу: $logouts выходов подряд');
    }
    ClinicScope.clear();
    signedIn = false;
    // Настоящий signOut присылает «никто не вошёл» в ту же подписку — и
    // событие может дойти раньше, чем signOut вернёт управление: здесь оно
    // доходит, пока выход ещё идёт.
    events.add(const OwnProfileSignedOut());
    await Future<void>.delayed(Duration.zero);
  }

  void emit(Map<String, dynamic>? data, {bool fromCache = false, String? id}) =>
      events.add(
        OwnProfileSnapshot(uid: id ?? uid, data: data, fromCache: fromCache),
      );
}

Map<String, dynamic> _ownerProfile() => <String, dynamic>{
  'full_name': 'Владелец',
  'email': 'owner@clinic.kg',
  'role': roleSuperadmin,
  'is_superuser': true,
  'is_platform_admin': true,
  'clinic_id': 'A',
  'permissions': <String>['clinics.manage'],
};

Map<String, dynamic> _cashierProfile() => <String, dynamic>{
  'full_name': 'Кассир',
  'email': 'k@clinic.kg',
  'role': roleCashier,
  'clinic_id': 'A',
  'permissions': <String>['payments.read', 'payments.create'],
};

Future<(ProviderContainer, _Repo, List<AuthState>)> _signedIn(
  Map<String, dynamic> profile, {
  String uid = 'u1',
}) async {
  final repo = _Repo(uid, profile);
  final c = ProviderContainer(
    overrides: [authRepositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(c.dispose);
  final changes = <AuthState>[];
  c.listen<AuthState>(authControllerProvider, (_, next) => changes.add(next));
  await pumpEventQueue();
  expect(c.read(authControllerProvider).isAuthenticated, isTrue);
  changes.clear();
  return (c, repo, changes);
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

  group('подписка на свой профиль', () {
    test('провайдер подписки — в списке сброса сессии', () {
      expect(kClinicScopedProviders, contains(ownStaffProvider));
    });

    test('тот же профиль — состояние сессии не меняется', () async {
      final (c, repo, changes) = await _signedIn(_cashierProfile());
      final before = c.read(authControllerProvider);
      repo.emit(_cashierProfile());
      repo.emit(_cashierProfile());
      await pumpEventQueue();
      // Ни одного нового состояния: провайдеры, следящие за сессией без
      // select (финансы, касса), не перечитывают данные.
      expect(changes, isEmpty);
      expect(identical(c.read(authControllerProvider), before), isTrue);
    });

    test('смена прав администратором — сразу в can()', () async {
      final (c, repo, changes) = await _signedIn(_cashierProfile());
      expect(
        c.read(authControllerProvider).user!.can('payments.refund'),
        isFalse,
      );
      repo.emit(<String, dynamic>{
        ..._cashierProfile(),
        'permissions': <String>['payments.read', 'payments.refund'],
      });
      await pumpEventQueue();
      final user = c.read(authControllerProvider).user!;
      expect(user.can('payments.refund'), isTrue);
      expect(user.can('payments.create'), isFalse);
      expect(changes, hasLength(1));
    });

    test(
      'владелец переключён в B: событие подписки не возвращает его в A',
      () async {
        final (c, repo, _) = await _signedIn(_ownerProfile());
        // switchActiveClinic: владелец работает изнутри клиники B.
        ClinicScope.current = 'B';
        repo.emit(<String, dynamic>{
          ..._ownerProfile(),
          'position': 'гепатолог',
        });
        await pumpEventQueue();
        expect(ClinicScope.current, 'B');
        expect(ClinicScope.homeClinic, 'A');
        expect(ClinicScope.isPlatformAdmin, isTrue);
        // Профиль при этом пересобран.
        expect(c.read(authControllerProvider).user!.position, 'гепатолог');
      },
    );

    test(
      'владелец в B сохранил «Мою подпись»: refresh клинику не меняет',
      () async {
        final (c, repo, _) = await _signedIn(_ownerProfile());
        ClinicScope.current = 'B';
        repo.profile = <String, dynamic>{
          ..._ownerProfile(),
          'signature_png': 'iVBORw0KGgo=',
        };
        await c.read(authControllerProvider.notifier).refresh();
        expect(ClinicScope.current, 'B');
        expect(
          c.read(authControllerProvider).user!.signaturePng,
          'iVBORw0KGgo=',
        );
      },
    );

    test('выход во время refresh не отменяется', () async {
      final (c, repo, _) = await _signedIn(_ownerProfile());
      final gate = repo.gate = Completer<void>();
      final notifier = c.read(authControllerProvider.notifier);
      final pending = notifier.refresh();
      await notifier.logout();
      gate.complete();
      await pending;
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(ClinicScope.current, isNull);
    });

    // Раньше снимок чужого uid считался «от прежней подписки» и
    // отбрасывался. Но поток профиля отменяет прежнюю подписку при каждом
    // событии входа, так что чужой uid в нём — это вход Firebase, который
    // в этом браузере сменился (другая вкладка). Сессия закрывается БЕЗ
    // signOut: вход Firebase общий, и выход отсюда выкинул бы и другого
    // сотрудника. Живой поток — test/p5a_session_edges_test.dart.
    test(
      'снимок другого uid — вход сменился: сессия закрыта без signOut',
      () async {
        final (c, repo, _) = await _signedIn(_cashierProfile());
        repo.emit(_cashierProfile(), id: 'u2');
        await pumpEventQueue();
        final s = c.read(authControllerProvider);
        expect(s.isAuthenticated, isFalse);
        expect(s.exitReason, startsWith(kOtherUserSignedInText));
        expect(repo.logouts, 0);
        expect(repo.localEnds, 1);
      },
    );

    test('опоздавший refresh под прежним сотрудником — не наш', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      final notifier = c.read(authControllerProvider.notifier);
      final gate = repo.gate = Completer<void>();
      final pending = notifier.refresh(); // начат под u1
      await pumpEventQueue();
      repo.gate = null;
      await notifier.logout();
      await pumpEventQueue();
      repo
        ..uid = 'u2'
        ..profile = <String, dynamic>{..._cashierProfile(), 'full_name': 'Б'};
      await notifier.login('b@clinic.kg', 'secret');
      await pumpEventQueue();
      gate.complete();
      await pending;
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isTrue, reason: s.exitReason);
      expect(s.user!.id, 'u2');
      expect(repo.localEnds, 0);
    });

    // Переподписка (вход, выход, смена клиники — провайдер в списке
    // сброса) переводит провайдер в «загрузку», но Riverpod оставляет в ней
    // ПРЕЖНЕЕ событие (`valueOrNull`). Обрабатывать его заново нельзя: это
    // старый снимок или чужой «никто не вошёл».
    test('вход другого сотрудника после «Выйти» в той же вкладке — его не '
        'выкидывает прежним «никто не вошёл»', () async {
      final (c, repo, _) = await _signedIn(_ownerProfile());
      final notifier = c.read(authControllerProvider.notifier);
      await notifier.logout();
      await pumpEventQueue();
      // Выход пересоздал подписку, и настоящий `authStateChanges` сразу
      // присылает новому слушателю текущее «никто не вошёл» — с ним
      // подписка и стоит, пока на экране вход.
      repo.events.add(const OwnProfileSignedOut());
      await pumpEventQueue();
      repo
        ..uid = 'u2'
        ..profile = _cashierProfile();
      await notifier.login('k@clinic.kg', 'secret');
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isTrue, reason: s.exitReason);
      expect(s.user!.id, 'u2');
      expect(s.exitReason, isNull);
      expect(repo.logouts, 1);
    });

    test('переподписка не откатывает профиль к прежнему снимку', () async {
      final (c, repo, _) = await _signedIn(_ownerProfile());
      repo.emit(_ownerProfile());
      await pumpEventQueue();
      // «Моя подпись» сохранена и перечитана — подписка ещё не догнала.
      repo.profile = <String, dynamic>{
        ..._ownerProfile(),
        'signature_png': 'iVBORw0KGgo=',
      };
      await c.read(authControllerProvider.notifier).refresh();
      expect(c.read(authControllerProvider).user!.signaturePng, isNotNull);
      // Смена клиники: switchActiveClinic сбрасывает список.
      invalidateClinicScoped(c.invalidate);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).user!.signaturePng, 'iVBORw0KGgo=');
    });

    test('после восстановления сессии подписка начинается заново', () async {
      final (_, repo, _) = await _signedIn(_cashierProfile());
      // Первая — при создании контроллера, вторая — после восстановления.
      expect(repo.subscriptions, 2);
    });
  });

  group('вердикт «не ok» — выход с причиной', () {
    test('отключение, подтверждённое сервером → выход, причина, кэш', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      repo.emit(<String, dynamic>{..._cashierProfile(), 'disabled': true});
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, contains('Доступ закрыт администратором'));
      expect(s.exitReason, contains('Причина не записана'));
      expect(repo.logouts, 1);
      // Тот же путь, что «Выйти»: отметка «стереть кэш» на следующем старте.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('cadmir_cache_clear_pending'), isTrue);
      // Собственный signOut прислал «никто не вошёл» — причину он не
      // подменил и второго выхода не было.
      expect(s.exitReason, isNot(kSignedOutElsewhereText));
    });

    test('отключение из кэша — не выход (ждём сервер)', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      repo.emit(<String, dynamic>{
        ..._cashierProfile(),
        'disabled': true,
      }, fromCache: true);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      expect(repo.logouts, 0);
    });

    test('профиля нет на сервере → выход', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      repo.emit(null);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      expect(
        c.read(authControllerProvider).exitReason,
        'Профиль сотрудника не найден. Обратитесь к администратору.',
      );
    });

    test('выход в другой вкладке → выход и здесь', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      repo.events.add(const OwnProfileSignedOut());
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      // Вход уже не наш: очередь X не проверить (ТЗ 5.12) — про записи
      // говорит заметка экрана входа («могли остаться»), причина — своя.
      expect(s.exitReason, kSignedOutElsewhereText);
      expect(
        await c.read(unsentWritesNoteProvider.future),
        kUnsentWritesMaybeKeptText,
      );
      // Вход Firebase уже ничей — signOut не нужен (и мог бы закрыть вход
      // того, кто успел войти в другой вкладке).
      expect(repo.logouts, 0);
      expect(repo.localEnds, 1);
    });

    test('выход по кнопке — без причины, один выход', () async {
      final (c, repo, _) = await _signedIn(_cashierProfile());
      await c.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();
      // Собственное «никто не вошёл» пришло во время выхода: оно не
      // запустило второй выход и не подменило выход по кнопке «выходом в
      // другой вкладке».
      expect(repo.logouts, 1);
      expect(c.read(authControllerProvider).exitReason, isNull);
      expect(SessionEnd.reason, isNull);
    });

    test('permission-denied после вердикта — причиной, а не «Недостаточно '
        'прав»', () async {
      final denied = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
      expect(friendlyError(denied), 'Недостаточно прав для этого действия.');
      final (_, repo, _) = await _signedIn(_cashierProfile());
      repo.emit(<String, dynamic>{
        ..._cashierProfile(),
        'disabled': true,
        'blocked_reason': 'увольнение',
      });
      await pumpEventQueue();
      expect(friendlyError(denied), contains('Причина: увольнение.'));
      expect(
        friendlyError(Exception('permission-denied')),
        contains('увольнение'),
      );
    });

    test('следующий вход на том же компьютере — снова «Недостаточно прав», '
        'а не чужая причина блокировки', () async {
      // Причина живёт до успешного входа. Иначе следующий сотрудник за этим
      // же компьютером на каждом отказе правил читал бы «Доступ закрыт…
      // Причина: увольнение» — чужую блокировку вместо своей нехватки прав.
      final denied = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
      );
      final (c, repo, _) = await _signedIn(_cashierProfile());
      repo.emit(<String, dynamic>{
        ..._cashierProfile(),
        'disabled': true,
        'blocked_reason': 'увольнение',
      });
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isFalse);
      repo
        ..uid = 'u2'
        ..profile = <String, dynamic>{..._cashierProfile(), 'full_name': 'Б'};
      await c
          .read(authControllerProvider.notifier)
          .login('b@clinic.kg', 'secret');
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      expect(friendlyError(denied), 'Недостаточно прав для этого действия.');
    });
  });

  group('sessionVerdict — таблица случаев', () {
    test('нет профиля / disabled == true / прочее', () {
      expect(sessionVerdict(null), isA<SessionDisabled>());
      expect((sessionVerdict(null) as SessionDisabled).profileMissing, isTrue);
      expect(
        sessionVerdict(<String, dynamic>{'disabled': true}),
        isA<SessionDisabled>(),
      );
      // Правила: `s.get('disabled', false) != true` — строка и 1 не
      // отключают; клиент не выкидывает того, кого правила пускают.
      for (final v in <Object?>[false, null, 'true', 1]) {
        expect(
          sessionVerdict(<String, dynamic>{'disabled': v}),
          isA<SessionOk>(),
          reason: '$v',
        );
      }
      expect(sessionVerdict(const <String, dynamic>{}), isA<SessionOk>());
    });

    test('поля блокировки (5б) — словами, с временем и причиной', () {
      final at = DateTime(2026, 12, 7, 9, 5);
      final v =
          sessionVerdict(<String, dynamic>{
                'disabled': true,
                'disabled_kind': 'blocked',
                'blocked_reason': 'утеря пароля.',
                'blocked_by_name': 'Админ',
                'blocked_at': Timestamp.fromDate(at),
              })
              as SessionDisabled;
      expect(
        sessionEndText(v),
        'Доступ закрыт администратором 07.12 09:05. Причина: утеря пароля. '
        'Обратитесь к администратору.',
      );
      final d =
          sessionVerdict(<String, dynamic>{
                'disabled': true,
                'disabled_kind': 'deactivated',
              })
              as SessionDisabled;
      expect(
        sessionEndText(d),
        'Учётная запись деактивирована (когда — не записано). Причина не '
        'записана. Обратитесь к администратору.',
      );
    });
  });

  group('чистые функции профиля', () {
    test('authUserFromProfile не трогает ClinicScope', () {
      ClinicScope.current = 'B';
      ClinicScope.homeClinic = 'A';
      ClinicScope.isPlatformAdmin = true;
      final u = authUserFromProfile('u9', <String, dynamic>{
        'clinic_id': 'C',
        'is_platform_admin': false,
        'permissions': <String>['patients.read'],
      });
      expect(u.clinicId, 'C');
      expect(ClinicScope.current, 'B');
      expect(ClinicScope.homeClinic, 'A');
      expect(ClinicScope.isPlatformAdmin, isTrue);
    });

    test('rightsChangedBetween: только права, порядок не важен', () {
      const a = AuthUser(
        id: 'u',
        email: '',
        fullName: '',
        permissions: ['x', 'y'],
      );
      expect(
        rightsChangedBetween(a, a.copyWith(permissions: ['y', 'x'])),
        isFalse,
      );
      expect(rightsChangedBetween(a, a.copyWith(position: 'врач')), isFalse);
      expect(rightsChangedBetween(a, a.copyWith(permissions: ['x'])), isTrue);
      expect(rightsChangedBetween(a, a.copyWith(isSuperuser: true)), isTrue);
      expect(rightsChangedBetween(a, a.copyWith(id: 'v')), isFalse);
      expect(rightsChangedBetween(null, a), isFalse);
    });

    test('auth_time: целое, дробное (web), строка, нет клейма', () {
      expect(
        authTimeSecFromClaims(<String, dynamic>{'auth_time': 1765000000}),
        1765000000,
      );
      expect(
        authTimeSecFromClaims(<String, dynamic>{'auth_time': 1765000000.0}),
        1765000000,
      );
      expect(
        authTimeSecFromClaims(<String, dynamic>{'auth_time': '1765000000'}),
        1765000000,
      );
      expect(authTimeSecFromClaims(<String, dynamic>{}), isNull);
      expect(authTimeSecFromClaims(null), isNull);
      expect(
        authTimeSecFromClaims(<String, dynamic>{'auth_time': true}),
        isNull,
      );
    });

    test('поток профиля переключается между входами', () async {
      final users = StreamController<({String uid, String? email})?>();
      final perUid = <String, StreamController<OwnProfileSnapshot>>{};
      final got = <String>[];
      final sub =
          ownProfileEvents(users.stream, (uid, _) {
            final ctrl = perUid[uid] = StreamController<OwnProfileSnapshot>();
            return ctrl.stream;
          }).listen(
            (e) => got.add(switch (e) {
              OwnProfileSignedOut() => 'out',
              OwnProfileSnapshot(:final uid) => 'snap $uid',
            }),
          );
      users.add((uid: 'a', email: null));
      await pumpEventQueue();
      perUid['a']!.add(
        const OwnProfileSnapshot(uid: 'a', data: {}, fromCache: false),
      );
      await pumpEventQueue();
      // Выход в другой вкладке: подписка на профиль a не кончается, и
      // asyncExpand его бы не заметил.
      users.add(null);
      await pumpEventQueue();
      expect(perUid['a']!.hasListener, isFalse);
      users.add((uid: 'b', email: null));
      await pumpEventQueue();
      perUid['b']!.add(
        const OwnProfileSnapshot(uid: 'b', data: {}, fromCache: false),
      );
      await pumpEventQueue();
      expect(got, <String>['snap a', 'out', 'snap b']);
      await sub.cancel();
      expect(perUid['b']!.hasListener, isFalse);
    });
  });

  group('гард: полоса «Ваши права изменены администратором»', () {
    final clinic = Clinic(
      id: 'A',
      name: 'Цадмир',
      type: 'hepatology',
      subtitle: '',
      modules: kAllModules.toSet(),
    );
    const before = AuthUser(
      id: 'u',
      email: '',
      fullName: '',
      roles: [roleCashier],
      permissions: ['payments.read', 'payments.create', 'visits.read'],
    );
    final after = before.copyWith(permissions: ['visits.read']);

    test('право на открытый раздел снято — домой с отметкой', () {
      final to = redirectAfterRightsChange(
        '/payments',
        after,
        clinic,
        rightsChanged: true,
      );
      expect(to, isNotNull);
      final uri = Uri.parse(to!);
      expect(uri.queryParameters[kRightsChangedParam], kRightsChangedValue);
      expect(uri.path, homeFor(after, clinic.modules));
    });

    test('раздел по-прежнему разрешён — остаёмся, без полосы', () {
      expect(
        redirectAfterRightsChange(
          '/payments',
          before,
          clinic,
          rightsChanged: true,
        ),
        isNull,
      );
    });

    test('прямая ссылка на чужой раздел — домой, но без полосы', () {
      final to = redirectAfterRightsChange(
        '/payments',
        after,
        clinic,
        rightsChanged: false,
      );
      expect(Uri.parse(to!).queryParameters, isEmpty);
    });

    test('полоса складывается с другой и не смягчает её тон', () {
      expect(withRightsChangedNotice(null, changed: false), isNull);
      final n = withRightsChangedNotice(null, changed: true)!;
      expect(n.text, startsWith('Ваши права изменены администратором'));
      expect(n.text, kRightsChangedNoticeText);
      expect(n.kind, BadgeKind.warning);
      // Рядом с красной полосой (клиника приостановлена) — обе строки, и
      // полоса остаётся красной: смена прав её не заслоняет и не смягчает.
      const danger = ClinicAccessNotice(
        'Клиника приостановлена.',
        BadgeKind.danger,
      );
      final both = withRightsChangedNotice(danger, changed: true)!;
      expect(both.text, contains(kRightsChangedNoticeText));
      expect(both.text, contains('Клиника приостановлена.'));
      expect(both.kind, BadgeKind.danger);
      const info = ClinicAccessNotice('Чужая клиника.', BadgeKind.info);
      expect(
        withRightsChangedNotice(info, changed: true)!.kind,
        BadgeKind.warning,
      );
      expect(
        identical(withRightsChangedNotice(danger, changed: false), danger),
        isTrue,
      );
    });
  });
}
