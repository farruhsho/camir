import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/data/login_events.dart';
import 'package:cadmir/features/staff/domain/login_history.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// История входов (фаза 5в, ТЗ 4.3, 5.7): запись `login_events` только при
/// НАСТОЯЩЕМ входе, свой `last_login_at`, попытка отключённого — `blocked`
/// до выхода, вход без связи не висит; подсказки к истории.
const int _authTime = 1765432100;

Map<String, dynamic> _profile({bool disabled = false}) => <String, dynamic>{
  'clinic_id': 'ibn-sina',
  'role': roleCashier,
  'permissions': <String>['payments.read'],
  if (disabled) 'disabled': true,
};

({
  FakeStaffDb db,
  FakeFirebaseAuth auth,
  AuthRepository repo,
  List<String> errors,
})
_setup({bool disabled = false, bool signedIn = false, bool hangs = false}) {
  final db = FakeStaffDb(<String, Map<String, dynamic>?>{
    'staff/u1': _profile(disabled: disabled),
  });
  final auth = FakeFirebaseAuth(
    claims: <String, dynamic>{'auth_time': _authTime},
    signedIn: signedIn,
  )..db = db;
  auth.tokenHangs = hangs;
  final errors = <String>[];
  final repo = AuthRepository(
    auth,
    db,
    loginEvents: LoginEventRecorder(
      db,
      tokenTimeout: const Duration(milliseconds: 50),
      userAgent: () => 'Mozilla/5.0 (Windows NT 10.0) Chrome/131.0 Safari/537',
      platform: () => 'web',
      report: (e, {required module, required operation, stack}) async =>
          errors.add('$module/$operation'),
    ),
  );
  return (db: db, auth: auth, repo: repo, errors: errors);
}

void main() {
  tearDown(ClinicScope.clear);

  group('настоящий вход', () {
    test(
      'запись login_events: id uid__auth_time, ровно ключи правила',
      () async {
        final s = _setup();
        await s.repo.login('u1@clinic.kg', 'secret');
        await pumpEventQueue();
        final i = s.db.writes.indexOf('set login_events/u1__$_authTime');
        expect(i, isNot(-1), reason: '${s.db.writes}');
        final d = s.db.writeData[i];
        expect(d.keys.toSet(), kLoginEventKeys.toSet());
        expect(d['uid'], 'u1');
        expect(d['clinic_id'], 'ibn-sina');
        expect(d['auth_time'], _authTime);
        expect(d['outcome'], kLoginOk);
        expect(d['platform'], 'web');
        expect(s.errors, isEmpty);
      },
    );

    test('свой профиль — только last_login_at', () async {
      final s = _setup();
      await s.repo.login('u1@clinic.kg', 'secret');
      await pumpEventQueue();
      final i = s.db.writes.indexOf('update staff/u1');
      expect(i, isNot(-1));
      expect(s.db.writeData[i].keys.toSet(), {'last_login_at'});
      expect(s.db.writesBesidesLoginTrail, isEmpty);
    });

    test(
      'восстановление сеанса на старте — не вход: ничего не пишет',
      () async {
        final s = _setup(signedIn: true);
        final u = await s.repo.currentUser();
        expect(u, isNotNull);
        await pumpEventQueue();
        expect(s.db.writes, isEmpty);
      },
    );

    test('токен не приходит (нет связи) — вход не висит, сбой в журнал '
        'ошибок', () async {
      final s = _setup(hangs: true);
      final u = await s.repo
          .login('u1@clinic.kg', 'secret')
          .timeout(const Duration(seconds: 2));
      expect(u.id, 'u1');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(
        s.db.writes.where((w) => w.startsWith('set login_events/')),
        isEmpty,
      );
      expect(s.errors, contains('staff/login_event'));
    });
  });

  group('попытка отключённого', () {
    test('запись blocked уходит ДО выхода, затем выход и отказ', () async {
      final s = _setup(disabled: true);
      await expectLater(
        s.repo.login('u1@clinic.kg', 'secret'),
        throwsA(isA<AuthException>()),
      );
      expect(s.auth.signOuts, 1);
      final i = s.db.writes.indexOf('set login_events/u1__$_authTime');
      expect(i, isNot(-1));
      expect(s.db.writeData[i]['outcome'], kLoginBlocked);
      expect(s.auth.writesAtSignOut.single, greaterThan(i));
      // Отключённому своя отметка входа не пишется.
      expect(s.db.writes, isNot(contains('update staff/u1')));
    });
  });

  group('контракт с правилами', () {
    final rules = File('firestore.rules').readAsStringSync();

    test('ключи login_events — ровно hasOnly правила loginEventOk', () {
      final m = RegExp(
        r'function loginEventOk\(id, d\) \{\s*return d\.keys\(\)\.hasOnly\(\[([^\]]*)\]',
      ).firstMatch(rules);
      expect(m, isNotNull, reason: 'правило loginEventOk не найдено');
      final keys = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(m!.group(1)!).map((x) => x.group(1)).toSet();
      expect(keys, kLoginEventKeys.toSet());
    });

    test('пределы user_agent и build_id, платформы — как в правиле', () {
      expect(rules, contains('d.user_agent.size() <= $kLoginUserAgentMax'));
      expect(rules, contains('d.build_id.size() <= $kLoginBuildIdMax'));
      expect(rules, contains("d.platform in ['web', 'windows', 'other']"));
      final long = buildLoginEvent(
        uid: 'u',
        clinicId: 'c',
        authTime: 1,
        outcome: kLoginOk,
        userAgent: 'x' * 500,
        buildId: 'b' * 200,
        platform: 'web',
        serverTime: 0,
      );
      expect((long['user_agent'] as String).length, kLoginUserAgentMax);
      expect((long['build_id'] as String).length, kLoginBuildIdMax);
    });

    test('платформа словами правила', () {
      expect(loginPlatform(web: true), 'web');
      expect(
        loginPlatform(web: false, target: TargetPlatform.windows),
        'windows',
      );
      expect(
        loginPlatform(web: false, target: TargetPlatform.android),
        'other',
      );
      expect(loginEventId('u1', 42), 'u1__42');
    });
  });

  group('подсказки к истории', () {
    const chrome131 =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
    const chrome132 =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36';
    const firefoxMac =
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 14.1; rv:133.0) '
        'Gecko/20100101 Firefox/133.0';

    LoginEvent ev(String ua, DateTime atUtc, {String outcome = 'ok'}) =>
        LoginEvent(
          id: 'x',
          uid: 'u1',
          outcome: outcome,
          at: atUtc,
          userAgent: ua,
        );

    test('устройство — без номера версии', () {
      expect(loginDeviceFamily(chrome131), 'Chrome · Windows');
      expect(loginDeviceFamily(chrome132), loginDeviceFamily(chrome131));
      expect(loginDeviceFamily(firefoxMac), 'Firefox · macOS');
      expect(loginDeviceFamily(''), 'устройство не записано');
    });

    test('обновился Chrome — не «новое устройство»; другой браузер — новое; '
        'у самого раннего входа подсказки нет', () {
      // Новые сверху; днём по Бишкеку (UTC+6): 06:00 UTC = 12:00.
      final events = <LoginEvent>[
        ev(firefoxMac, DateTime.utc(2026, 12, 12, 6)),
        ev(chrome132, DateTime.utc(2026, 12, 11, 6)),
        ev(chrome131, DateTime.utc(2026, 12, 10, 6)),
      ];
      final h = loginHints(events);
      expect(h[0], {LoginHint.newDevice});
      expect(h[1], isEmpty);
      expect(h[2], isEmpty);
    });

    test('ночью — 00:00–06:00 по Бишкеку; попытка заблокированного', () {
      final events = <LoginEvent>[
        // 20:30 UTC = 02:30 Бишкек.
        ev(chrome131, DateTime.utc(2026, 12, 11, 20, 30), outcome: 'blocked'),
        // 00:30 UTC = 06:30 Бишкек — уже не ночь.
        ev(chrome131, DateTime.utc(2026, 12, 11, 0, 30)),
      ];
      final h = loginHints(events);
      expect(h[0], {LoginHint.night, LoginHint.blocked});
      expect(h[1], isEmpty);
    });

    test('подписи под историей', () {
      expect(
        loginHistoryCaption(trackingSince: DateTime(2026, 12, 9)),
        contains('входы до 09.12.2026 не записывались'),
      );
      expect(kLoginHintsCaption, 'Подсказки приложения, а не защита сервера.');
    });
  });
}
