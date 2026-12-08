import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/auth/session_clock.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/core/utils/unconfirmed_money.dart';
import 'package:cadmir/core/widgets/session_expiry_bar.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:cadmir/features/auth/presentation/login_screen.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/clinics/presentation/session_max_hours_dialog.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/login_history.dart';
import 'package:cadmir/features/staff/domain/staff_status.dart'
    show kLoginTrackingSince;
import 'package:cadmir/features/staff/presentation/staff_sessions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Экраны 5г (docs/ibn_sina/PHASE5_TZ.md 5.7, 5.12) и выход контроллера по
/// метке: подтверждение срока сеанса в «Клиниках», полоса «Продлить»,
/// «Входы, которые ещё могут действовать», окно «Завершить все сеансы»,
/// список неподтверждённых денежных записей на экране входа, выход с
/// причиной «Сеанс завершён администратором …».

class _Clinics extends Fake implements ClinicsRepository {
  _Clinics(this.stored);

  int? stored;
  final writes = <int?>[];

  @override
  Future<int?> readSessionMaxHours(String clinicId) async => stored;

  @override
  Future<bool> setSessionMaxHours(String clinicId, int? hours) async {
    if (hours == stored) return false;
    writes.add(hours);
    stored = hours;
    return true;
  }
}

class _Staff extends Fake implements StaffRepository {
  _Staff(this.events);

  final List<LoginEvent> events;

  @override
  Future<List<LoginEvent>> clinicLoginHistory(
    String clinicId, {
    int limit = kClinicLoginScanLimit,
  }) async => events;
}

/// Репозиторий входа для контроллера: поток своего профиля — в руках теста,
/// токен отдаёт [claims].
class _Repo extends Fake implements AuthRepository {
  _Repo(this.profile, this.claims);

  final String uid = 'u1';
  Map<String, dynamic> profile;
  Map<String, dynamic> claims;
  final events = StreamController<OwnProfileEvent>.broadcast();
  bool signedIn = false;
  int logouts = 0;

  @override
  String? get currentUid => signedIn ? uid : null;

  @override
  Future<AuthUser?> currentUser() async {
    signedIn = true;
    final u = authUserFromProfile(uid, profile);
    ClinicScope.current = u.clinicId;
    ClinicScope.homeClinic = u.clinicId;
    return u;
  }

  @override
  Future<OwnProfileSnapshot?> readOwnProfile() async =>
      OwnProfileSnapshot(uid: uid, data: profile, fromCache: false);

  @override
  Stream<OwnProfileEvent> watchOwnProfile() => events.stream;

  @override
  Future<({String uid, Map<String, dynamic>? claims})?> currentTokenClaims({
    bool forceRefresh = false,
  }) async => (uid: uid, claims: claims);

  @override
  Future<bool> settlePendingWrites(Duration timeout) async => true;

  @override
  Future<void> endLocalSession() async => ClinicScope.clear();

  @override
  Future<void> logout() async {
    logouts++;
    if (logouts > 3) throw StateError('выход по кругу');
    ClinicScope.clear();
    signedIn = false;
    events.add(const OwnProfileSignedOut());
    await Future<void>.delayed(Duration.zero);
  }

  void emit(Map<String, dynamic> data, {bool fromCache = false}) => events.add(
    OwnProfileSnapshot(uid: uid, data: data, fromCache: fromCache),
  );
}

Map<String, dynamic> _cashier([Map<String, dynamic> extra = const {}]) =>
    <String, dynamic>{
      'full_name': 'Кассир',
      'email': 'k@clinic.kg',
      'role': roleCashier,
      'clinic_id': 'A',
      'permissions': <String>['payments.read', 'payments.create'],
      ...extra,
    };

const int _login = 1765260000;

class _SignedOut extends AuthController {
  @override
  AuthState build() => const AuthState(AuthStatus.unauthenticated);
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
    SessionClock.clear();
    SessionClock.localNow = DateTime.now;
    UnconfirmedMoneyWrites.clearAll();
  });

  group('контроллер: метка «сеансы завершены»', () {
    Future<(ProviderContainer, _Repo)> signedIn() async {
      final repo = _Repo(_cashier(), <String, dynamic>{
        'auth_time': _login,
        'iat': _login + 60,
      });
      final c = ProviderContainer(
        overrides: [authRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(c.dispose);
      c.listen<AuthState>(authControllerProvider, (_, _) {});
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      // Восстановление сеанса узнало время входа у токена.
      expect(SessionClock.uid, 'u1');
      expect(SessionClock.authTimeSec, _login);
      return (c, repo);
    }

    test('метка администратора не раньше входа — выход с причиной', () async {
      final (c, repo) = await signedIn();
      repo.emit(
        _cashier({
          'sessions_valid_after': _login,
          'sessions_valid_after_by': 'boss',
        }),
      );
      await pumpEventQueue();
      final s = c.read(authControllerProvider);
      expect(s.isAuthenticated, isFalse);
      expect(s.exitReason, startsWith('Сеанс завершён администратором'));
      expect(repo.logouts, 1);
      // Выход стёр время входа: следующий вход его узнает заново.
      expect(SessionClock.uid, isNull);
    });

    test('своя метка — «Вы вышли на всех устройствах»', () async {
      final (c, repo) = await signedIn();
      repo.emit(
        _cashier({
          'sessions_valid_after': _login + 5,
          'sessions_valid_after_by': 'u1',
        }),
      );
      await pumpEventQueue();
      expect(
        c.read(authControllerProvider).exitReason,
        startsWith('Вы вышли на всех устройствах'),
      );
    });

    test('метка из кэша — не выходим (вчерашний кэш)', () async {
      final (c, repo) = await signedIn();
      repo.emit(_cashier({'sessions_valid_after': _login}), fromCache: true);
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
    });

    test('метка раньше входа — работаем дальше', () async {
      final (c, repo) = await signedIn();
      repo.emit(_cashier({'sessions_valid_after': _login - 1}));
      await pumpEventQueue();
      expect(c.read(authControllerProvider).isAuthenticated, isTrue);
      expect(repo.logouts, 0);
    });

    test('срок вышел — выход с «Сеанс истёк: вход был …»', () async {
      final (c, _) = await signedIn();
      await c
          .read(authControllerProvider.notifier)
          .endExpiredSession(
            SessionExpired(loginAt: DateTime(2026, 12, 9, 8, 0), hours: 14),
          );
      await pumpEventQueue();
      expect(
        c.read(authControllerProvider).exitReason,
        'Сеанс истёк: вход был 09.12 08:00, срок сеанса клиники — 14 ч. '
        'Войдите заново.',
      );
    });
  });

  group('окно «Срок сеанса» в «Клиниках»', () {
    Future<_Clinics> open(
      WidgetTester tester, {
      required int? stored,
      List<LoginEvent> events = const [],
    }) async {
      final clinics = _Clinics(stored);
      final clinic = Clinic.fromMap(<String, dynamic>{
        'id': 'ibn',
        'name': 'Ибн Сина',
        kSessionMaxHoursField: ?stored,
      });
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clinicsRepositoryProvider.overrideWithValue(clinics),
            staffRepositoryProvider.overrideWithValue(_Staff(events)),
          ],
          child: MaterialApp(
            home: Scaffold(body: SessionMaxHoursDialog(clinic: clinic)),
          ),
        ),
      );
      return clinics;
    }

    LoginEvent ev(String id, DateTime at) => LoginEvent(
      id: id,
      uid: 'k',
      outcome: 'ok',
      at: at,
      authTime: at.millisecondsSinceEpoch ~/ 1000,
    );

    testWidgets('задать впервые — подтверждение с K, отмена ничего не пишет', (
      tester,
    ) async {
      final now = DateTime.now();
      final clinics = await open(
        tester,
        stored: null,
        events: [
          ev('old1', now.subtract(const Duration(hours: 20))),
          ev('old2', now.subtract(const Duration(hours: 15))),
          ev('new', now.subtract(const Duration(hours: 1))),
        ],
      );
      await tester.enterText(
        find.byKey(const Key('session-max-hours-field')),
        '14',
      );
      await tester.tap(find.byKey(const Key('session-max-hours-save')));
      await tester.pumpAndSettle();
      final text = tester
          .widget<Text>(find.byKey(const Key('session-limit-confirm-text')))
          .data!;
      expect(text, contains('Все входы старше 14 ч'));
      expect(text, contains('по истории входов: 2'));
      expect(text, contains('только при закрытой клинике'));
      await tester.tap(find.text('Отмена').last);
      await tester.pumpAndSettle();
      expect(clinics.writes, isEmpty);
      // Подтвердить — записано.
      await tester.tap(find.byKey(const Key('session-max-hours-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Задать срок'));
      await tester.pumpAndSettle();
      expect(clinics.writes, [14]);
    });

    testWidgets('увеличение — без подтверждения', (tester) async {
      final clinics = await open(tester, stored: 14);
      await tester.enterText(
        find.byKey(const Key('session-max-hours-field')),
        '24',
      );
      await tester.tap(find.byKey(const Key('session-max-hours-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('session-limit-confirm-text')), findsNothing);
      expect(clinics.writes, [24]);
    });

    testWidgets('вне 8–72 — ошибка, без записи', (tester) async {
      final clinics = await open(tester, stored: null);
      await tester.enterText(
        find.byKey(const Key('session-max-hours-field')),
        '5',
      );
      await tester.tap(find.byKey(const Key('session-max-hours-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('от 8 до 72'), findsOneWidget);
      expect(clinics.writes, isEmpty);
    });
  });

  testWidgets('полоса «Продлить»: текст и кнопка', (tester) async {
    var renewed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionExpiryBanner(
            phase: SessionPhase.moneyStopped,
            deadline: DateTime(2026, 12, 9, 22, 0),
            onRenew: () => renewed++,
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('session-expiry-bar')), findsOneWidget);
    expect(find.textContaining('Сеанс закончится в 22:00'), findsOneWidget);
    await tester.tap(find.byKey(const Key('session-renew')));
    expect(renewed, 1);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionExpiryBanner(
            phase: SessionPhase.ok,
            deadline: DateTime(2026, 12, 9, 22, 0),
            onRenew: () {},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('session-expiry-bar')), findsNothing);
  });

  group('«Входы, которые ещё могут действовать»', () {
    Future<void> pumpBlock(WidgetTester tester, int? markSec) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ActiveLoginsBlock(
                history: AsyncValue.data(<LoginEvent>[
                  const LoginEvent(
                    id: 'e',
                    uid: 'k',
                    outcome: 'ok',
                    authTime: 4102444800, // 2100 год — позже любой метки
                    userAgent: 'Mozilla/5.0 (Windows NT 10.0) Chrome/120',
                  ),
                ]),
                markSec: markSec,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('метки нет — полоса «Список неполный» и подписи', (
      tester,
    ) async {
      await pumpBlock(tester, null);
      expect(find.byKey(const Key('active-logins-incomplete')), findsOneWidget);
      expect(find.textContaining('вход '), findsWidgets);
      expect(find.textContaining('Добровольные выходы'), findsOneWidget);
      expect(find.textContaining('не проверено'), findsWidgets);
    });

    testWidgets('метка после начала учёта — список полный', (tester) async {
      final mark =
          kLoginTrackingSince
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch ~/
          1000;
      await pumpBlock(tester, mark);
      expect(find.byKey(const Key('active-logins-incomplete')), findsNothing);
      expect(find.textContaining('Сеансы завершены:'), findsOneWidget);
    });
  });

  testWidgets('окно «Завершить все сеансы»: галочка письма смены пароля', (
    tester,
  ) async {
    ({bool sendReset})? answer;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              answer = await showDialog<({bool sendReset})>(
                context: context,
                builder: (_) => const EndSessionsDialog(
                  title: 'Завершить все сеансы «Кассир»?',
                  text: 'текст',
                  confirmLabel: 'Завершить все сеансы',
                  resetLabel: 'Отправить письмо для смены пароля на k@x',
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('end-sessions-reset')));
    await tester.pump();
    await tester.tap(find.text('Завершить все сеансы'));
    await tester.pumpAndSettle();
    expect(answer?.sendReset, isTrue);
  });

  testWidgets('экран входа: неподтверждённые денежные записи — списком', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<void>();
    UnconfirmedMoneyWrites.track(pending.future, 'Платёж · Иванов · 1 500 сом');
    final rejected = Completer<void>();
    UnconfirmedMoneyWrites.track(rejected.future, 'Возврат · Петров · 300 сом');
    rejected.completeError(Exception('permission-denied'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authControllerProvider.overrideWith(_SignedOut.new)],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('login-unconfirmed-money')), findsOneWidget);
    expect(find.text(kUnconfirmedMoneyTitle), findsOneWidget);
    expect(
      find.text(
        'Возврат · Петров · 300 сом — НЕ записан: проведите заново после '
        'входа.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('НЕ проводите повторно'), findsOneWidget);
  });

  testWidgets('экран входа: реестр пуст — блока нет', (tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authControllerProvider.overrideWith(_SignedOut.new)],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('login-unconfirmed-money')), findsNothing);
  });
}
