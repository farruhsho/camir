import 'dart:async';

import 'package:cadmir/core/auth/session_clock.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/core/utils/unconfirmed_money.dart';
import 'package:cadmir/features/auth/data/session_mark.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/clinics/presentation/session_max_hours_dialog.dart';
import 'package:cadmir/features/payments/application/rejected_write.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/staff/data/staff_change.dart';
import 'package:cadmir/features/staff/domain/login_history.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// Подэтап 5г, клиентская часть (docs/ibn_sina/PHASE5_TZ.md: 4.4, 5.2,
/// 5.6, 5.7, 5.12; раздел 7 «5г — готово, когда»): вердикт сеанса по
/// метке и сроку, серверное «сейчас», полоса продления и денежный запрет,
/// метка из `iat`, записи метки, «Входы, которые ещё могут действовать»,
/// подтверждение срока, неподтверждённые денежные записи.

/// Секунды Unix от даты (местное время теста не важно — всё в секундах).
int _sec(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;

final DateTime _t0 = DateTime(2026, 12, 9, 8, 0);
final int _login = _sec(_t0);

Map<String, dynamic> _profile([Map<String, dynamic> extra = const {}]) =>
    <String, dynamic>{
      'full_name': 'Кассир',
      'clinic_id': 'ibn',
      'permissions': <String>['payments.create'],
      ...extra,
    };

class _NoDb extends Fake implements FirebaseFirestore {}

void main() {
  tearDown(() {
    SessionClock.clear();
    SessionClock.localNow = DateTime.now;
    SessionGuard.deadline = null;
    UnconfirmedMoneyWrites.clearAll();
  });

  group('sessionVerdict — метка sessions_valid_after (sessOk)', () {
    test('метки нет — ok', () {
      expect(
        sessionVerdict(_profile(), authTimeSec: _login, uid: 'u1'),
        isA<SessionOk>(),
      );
    });

    test('вход позже метки — ok; та же секунда — завершён (строгое >)', () {
      expect(
        sessionVerdict(
          _profile({'sessions_valid_after': _login - 1}),
          authTimeSec: _login,
        ),
        isA<SessionOk>(),
      );
      final same = sessionVerdict(
        _profile({'sessions_valid_after': _login}),
        authTimeSec: _login,
      );
      expect(same, isA<SessionEnded>());
      expect((same as SessionEnded).markSec, _login);
      expect(
        sessionVerdict(
          _profile({'sessions_valid_after': _login + 60}),
          authTimeSec: _login,
        ),
        isA<SessionEnded>(),
      );
    });

    test('метка дробным числом (web) сравнивается как число', () {
      expect(
        sessionVerdict(
          _profile({'sessions_valid_after': _login + 0.0}),
          authTimeSec: _login,
        ),
        isA<SessionEnded>(),
      );
    });

    test('метка не числом — «записана неверно» (правила падают)', () {
      for (final bad in <Object?>[null, '123', Timestamp.now()]) {
        final v = sessionVerdict(
          _profile({'sessions_valid_after': bad}),
          authTimeSec: _login,
        );
        expect(v, isA<SessionEnded>(), reason: '$bad');
        expect((v as SessionEnded).broken, isTrue);
        expect(sessionEndedText(v), contains('записана неверно'));
      }
    });

    test('время входа неизвестно — метку не судим (решают правила)', () {
      expect(
        sessionVerdict(_profile({'sessions_valid_after': _login + 60})),
        isA<SessionOk>(),
      );
    });

    test(
      'сам поставил — «Вы вышли на всех устройствах», иначе администратор',
      () {
        final self =
            sessionVerdict(
                  _profile({
                    'sessions_valid_after': _login,
                    'sessions_valid_after_by': 'u1',
                  }),
                  authTimeSec: _login,
                  uid: 'u1',
                )
                as SessionEnded;
        expect(self.bySelf, isTrue);
        expect(
          sessionEndedText(self),
          startsWith('Вы вышли на всех устройствах'),
        );
        final admin =
            sessionVerdict(
                  _profile({
                    'sessions_valid_after': _login,
                    'sessions_valid_after_by': 'boss',
                  }),
                  authTimeSec: _login,
                  uid: 'u1',
                )
                as SessionEnded;
        expect(admin.bySelf, isFalse);
        expect(
          sessionEndedText(admin),
          startsWith('Сеанс завершён администратором'),
        );
        expect(sessionEndedText(admin), endsWith('Войдите заново.'));
      },
    );

    test('отключение важнее метки', () {
      expect(
        sessionVerdict(
          _profile({'disabled': true, 'sessions_valid_after': _login + 5}),
          authTimeSec: _login,
        ),
        isA<SessionDisabled>(),
      );
    });
  });

  group('sessionVerdict — срок сеанса клиники', () {
    test('без серверного «сейчас» по сроку НЕ выходит', () {
      expect(
        sessionVerdict(_profile(), authTimeSec: _login, sessionMaxHours: 8),
        isA<SessionOk>(),
      );
    });

    test('граница: до конца — ok, ровно конец и позже — истёк', () {
      final end = _t0.add(const Duration(hours: 14));
      SessionVerdict at(DateTime now) => sessionVerdict(
        _profile(),
        authTimeSec: _login,
        sessionMaxHours: 14,
        serverNow: now,
      );
      expect(at(end.subtract(const Duration(seconds: 1))), isA<SessionOk>());
      final v = at(end);
      expect(v, isA<SessionExpired>());
      expect(at(end.add(const Duration(hours: 1))), isA<SessionExpired>());
      expect(
        sessionExpiredText(v as SessionExpired),
        'Сеанс истёк: вход был 09.12 08:00, срок сеанса клиники — 14 ч. '
        'Войдите заново.',
      );
    });

    test('владельца платформы срок не ограничивает', () {
      expect(
        sessionVerdict(
          _profile({'is_platform_admin': true}),
          authTimeSec: _login,
          sessionMaxHours: 8,
          serverNow: _t0.add(const Duration(days: 3)),
        ),
        isA<SessionOk>(),
      );
    });

    test('срока нет («Цадмир») — не выходит никогда', () {
      expect(
        sessionVerdict(
          _profile(),
          authTimeSec: _login,
          serverNow: _t0.add(const Duration(days: 30)),
        ),
        isA<SessionOk>(),
      );
    });

    test('sessionMaxHoursOf: только целые положительные', () {
      expect(sessionMaxHoursOf(14), 14);
      expect(sessionMaxHoursOf(14.0), 14);
      expect(sessionMaxHoursOf(14.5), isNull);
      expect(sessionMaxHoursOf('14'), isNull);
      expect(sessionMaxHoursOf(0), isNull);
      expect(sessionMaxHoursOf(null), isNull);
      expect(
        Clinic.fromMap(<String, dynamic>{
          'id': 'c',
          'name': 'x',
        }).sessionMaxHours,
        isNull,
      );
      expect(
        Clinic.fromMap(<String, dynamic>{
          'id': 'c',
          'name': 'x',
          kSessionMaxHoursField: 14,
        }).sessionMaxHours,
        14,
      );
    });
  });

  group('SessionClock — серверное «сейчас»', () {
    test('поправка — из iat СВЕЖЕГО токена; из кэша её нет', () {
      final local = DateTime(2026, 12, 9, 10, 0);
      SessionClock.localNow = () => local;
      // Часы компьютера отстают на 3 минуты.
      final iat = _sec(local) + 180;
      SessionClock.note(
        <String, dynamic>{'auth_time': _login, 'iat': iat},
        forUid: 'u1',
        fresh: false,
      );
      expect(SessionClock.authTimeSec, _login);
      expect(SessionClock.serverNow(), isNull);
      SessionClock.note(
        <String, dynamic>{'auth_time': _login, 'iat': iat},
        forUid: 'u1',
        fresh: true,
      );
      expect(SessionClock.skew, const Duration(minutes: 3));
      expect(SessionClock.serverNow(), local.add(const Duration(minutes: 3)));
    });

    test('дробные клеймы (web) — целые секунды', () {
      SessionClock.note(
        <String, dynamic>{'auth_time': _login + 0.0, 'iat': '${_login + 5}'},
        forUid: 'u1',
        fresh: true,
        localAt: DateTime.fromMillisecondsSinceEpoch(_login * 1000),
      );
      expect(SessionClock.authTimeSec, _login);
      expect(SessionClock.skew, const Duration(seconds: 5));
    });

    test('нелепая поправка (> 2 суток) — не поправка', () {
      SessionClock.note(
        <String, dynamic>{'iat': _login},
        forUid: 'u1',
        fresh: true,
        localAt: _t0.add(const Duration(days: 5)),
      );
      expect(SessionClock.skew, isNull);
    });

    test(
      'время входа заменяет только новый вход/продление (V1 «переносится»)',
      () {
        SessionClock.note(
          <String, dynamic>{'auth_time': _login},
          forUid: 'u1',
          fresh: false,
        );
        // Обновлённый токен принёс время чужого входа — не берём.
        SessionClock.note(
          <String, dynamic>{'auth_time': _login + 3600},
          forUid: 'u1',
          fresh: true,
        );
        expect(SessionClock.authTimeSec, _login);
        // Продление паролем — новое время входа.
        SessionClock.note(
          <String, dynamic>{'auth_time': _login + 7200},
          forUid: 'u1',
          fresh: true,
          newLogin: true,
        );
        expect(SessionClock.authTimeSec, _login + 7200);
      },
    );

    test('другой сотрудник — всё узнанное сбрасывается', () {
      SessionClock.note(
        <String, dynamic>{'auth_time': _login, 'iat': _login},
        forUid: 'u1',
        fresh: true,
        localAt: _t0,
      );
      SessionClock.note(const <String, dynamic>{}, forUid: 'u2', fresh: false);
      expect(SessionClock.uid, 'u2');
      expect(SessionClock.authTimeSec, isNull);
      expect(SessionClock.skew, isNull);
    });
  });

  group('полоса продления и запрет денег за 5 минут', () {
    final deadline = _t0.add(const Duration(hours: 14));
    SessionPhase at(Duration left) =>
        sessionPhase(deadline: deadline, serverNow: deadline.subtract(left));

    test('фазы по оставшемуся времени', () {
      expect(at(const Duration(hours: 1)), SessionPhase.ok);
      expect(at(const Duration(minutes: 31)), SessionPhase.ok);
      expect(at(const Duration(minutes: 30)), SessionPhase.renewSoon);
      expect(at(const Duration(minutes: 6)), SessionPhase.renewSoon);
      expect(at(const Duration(minutes: 5)), SessionPhase.moneyStopped);
      expect(at(const Duration(seconds: 1)), SessionPhase.moneyStopped);
      expect(at(Duration.zero), SessionPhase.expired);
      expect(
        sessionPhase(deadline: deadline, serverNow: null),
        SessionPhase.unknown,
      );
      expect(
        sessionPhase(deadline: null, serverNow: deadline),
        SessionPhase.unknown,
      );
    });

    test('sessionDeadline: вход + срок; без срока — null', () {
      expect(
        sessionDeadline(authTimeSec: _login, sessionMaxHours: 14),
        deadline,
      );
      expect(sessionDeadline(authTimeSec: _login), isNull);
      expect(sessionDeadline(sessionMaxHours: 14), isNull);
    });

    test('ensureSessionAllowsMoney: за 5 минут и после — отказ словами', () {
      ensureSessionAllowsMoney(
        deadline: deadline,
        serverNow: deadline.subtract(const Duration(minutes: 6)),
      );
      for (final left in [const Duration(minutes: 5), Duration.zero]) {
        expect(
          () => ensureSessionAllowsMoney(
            deadline: deadline,
            serverNow: deadline.subtract(left),
          ),
          throwsA(
            isA<SessionEndingSoon>().having(
              (e) => e.toString(),
              'текст',
              allOf(contains('22:00'), contains('ничего не записано')),
            ),
          ),
        );
      }
    });

    test('без срока или без серверного «сейчас» — запрета нет', () {
      SessionGuard.deadline = null;
      ensureSessionAllowsMoney(serverNow: deadline);
      SessionGuard.deadline = deadline;
      // Поправки часов нет (SessionClock пуст) — решают правила.
      ensureSessionAllowsMoney();
    });

    test('lockForMoney не начинает денежную операцию за 5 минут', () async {
      SessionGuard.deadline = deadline;
      SessionClock.uid = 'u1';
      SessionClock.skew = Duration.zero;
      SessionClock.localNow = () =>
          deadline.subtract(const Duration(minutes: 2));
      // База-пустышка: до неё дело не доходит (Fake упал бы на обращении).
      final repo = CashRegisterRepository(_NoDb(), uid: () => 'u1');
      await expectLater(repo.lockForMoney(), throwsA(isA<SessionEndingSoon>()));
    });

    test(
      'сторож: запрет — первая строка lockForMoney (сломай — покраснеет)',
      () {
        // Проверка поломкой: без вызова в lockForMoney тест выше получил бы
        // UnimplementedError от базы-пустышки, а не SessionEndingSoon.
        expect(
          () =>
              ensureSessionAllowsMoney(deadline: deadline, serverNow: deadline),
          throwsA(isA<SessionEndingSoon>()),
        );
      },
    );
  });

  group('метка — из iat свежего токена, а не из часов компьютера', () {
    test('freshSessionMarkSec: принудительное обновление, iat', () async {
      final auth = FakeFirebaseAuth(signedIn: true)
        ..claims = <String, dynamic>{'auth_time': 100, 'iat': 100}
        ..refreshedClaims = <String, dynamic>{
          'auth_time': 100,
          'iat': 1765270000,
        };
      SessionClock.localNow = () =>
          DateTime.fromMillisecondsSinceEpoch(1765270000 * 1000 - 90000);
      final mark = await freshSessionMarkSec(auth.currentUser);
      expect(mark, 1765270000);
      expect(auth.forcedRefreshes, 1);
      // Заодно — поправка часов этой вкладки (часы отстают на 90 с).
      expect(SessionClock.skew, const Duration(seconds: 90));
    });

    test('без связи — отказ словами, не зависание', () async {
      final auth = FakeFirebaseAuth(signedIn: true)..tokenHangs = true;
      await expectLater(
        freshSessionMarkSec(
          auth.currentUser,
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(
          isA<SessionMarkUnavailable>().having(
            (e) => e.message,
            'текст',
            contains('ничего не записано'),
          ),
        ),
      );
    });

    test('нет входа или нет iat — отказ', () async {
      await expectLater(
        freshSessionMarkSec(null),
        throwsA(isA<SessionMarkUnavailable>()),
      );
      final auth = FakeFirebaseAuth(signedIn: true)
        ..claims = <String, dynamic>{'auth_time': 1};
      await expectLater(
        freshSessionMarkSec(auth.currentUser),
        throwsA(isA<SessionMarkUnavailable>()),
      );
    });

    test('sessionMarkFields: только растёт; неверный тип чинится', () {
      expect(sessionMarkFields(iat: 500, before: const {}, actorUid: 'a'), {
        'sessions_valid_after': 500,
        'sessions_valid_after_by': 'a',
      });
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 400},
          actorUid: 'a',
        )['sessions_valid_after'],
        500,
      );
      // Кто-то поставил метку в ту же секунду (или позже) — пишется она же:
      // правила допускают равную, а «+1 с» могло бы быть «будущим».
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 500},
          actorUid: 'a',
        )['sessions_valid_after'],
        500,
      );
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 503},
          actorUid: 'a',
        )['sessions_valid_after'],
        503,
      );
      // Разблокировка: правило требует ИЗМЕНЁННУЮ метку — на секунду позже.
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 500},
          actorUid: 'a',
          mustChange: true,
        )['sessions_valid_after'],
        501,
      );
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 400},
          actorUid: 'a',
          mustChange: true,
        )['sessions_valid_after'],
        500,
      );
      expect(
        sessionMarkFields(
          iat: 500,
          before: const {'sessions_valid_after': 'плохо'},
          actorUid: 'a',
        )['sessions_valid_after'],
        500,
      );
    });
  });

  group('записи метки — ключи и пара «было/стало» (staffChange)', () {
    final before = <String, dynamic>{
      'full_name': 'Кассир',
      'clinic_id': 'ibn',
      'disabled': true,
      'disabled_kind': 'blocked',
      'sessions_valid_after': 400,
    };

    test('разблокировка: disabled + метка, пара sessions_valid_after', () {
      final c = staffChange(
        uid: 'k1',
        before: before,
        fields: <String, Object?>{
          'disabled': false,
          ...sessionMarkFields(iat: 500, before: before, actorUid: 'boss'),
        },
        action: 'unblock',
        summary: 's',
        reason: 'вернулся из отпуска',
        actorUid: 'boss',
      );
      expect(c.target.data.keys.toSet(), {
        'disabled',
        'sessions_valid_after',
        'sessions_valid_after_by',
        'updated_by',
        'updated_at',
      });
      expect(c.target.data['sessions_valid_after'], 500);
      expect(c.audit.changes!['sessions_valid_after'], {
        'from': 400,
        'to': 500,
      });
      expect(c.audit.changes!['disabled'], {'from': true, 'to': false});
      expect(c.audit.reason, 'вернулся из отпуска');
      expect(c.audit.clinicId, 'ibn');
    });

    test('«Завершить все сеансы» / своя метка — только ключи метки', () {
      final c = staffChange(
        uid: 'k1',
        before: const <String, dynamic>{'clinic_id': 'ibn'},
        fields: sessionMarkFields(
          iat: 500,
          before: const <String, dynamic>{},
          actorUid: 'k1',
        ),
        action: 'sessions_end',
        summary: 's',
        actorUid: 'k1',
      );
      // Своя узкая ветка правил: sessions_valid_after(_by), updated_*,
      // change_id (его ставит пакет) — и ничего больше.
      expect(c.target.data.keys.toSet(), {
        'sessions_valid_after',
        'sessions_valid_after_by',
        'updated_by',
        'updated_at',
      });
      expect(c.audit.changes!['sessions_valid_after'], {
        'from': null,
        'to': 500,
      });
      expect(c.audit.action, 'sessions_end');
    });
  });

  group('«Входы, которые ещё могут действовать»', () {
    LoginEvent ev(String id, int authTime, {String outcome = 'ok'}) =>
        LoginEvent(
          id: id,
          uid: 'k1',
          outcome: outcome,
          authTime: authTime,
          at: DateTime.fromMillisecondsSinceEpoch(authTime * 1000),
        );
    final events = [
      ev('a', _login - 20 * 3600),
      ev('b', _login - 3600),
      ev('c', _login),
      ev('d', _login + 10, outcome: 'blocked'),
    ];

    test('после метки и не старше срока; заблокированные — нет', () {
      expect(possiblyActiveLogins(events).map((e) => e.id), ['a', 'b', 'c']);
      expect(
        possiblyActiveLogins(events, markSec: _login - 3600).map((e) => e.id),
        ['c'],
      );
      expect(
        possiblyActiveLogins(
          events,
          maxHours: 14,
          now: _t0.add(const Duration(minutes: 1)),
        ).map((e) => e.id),
        ['b', 'c'],
      );
      expect(possiblyActiveLogins(events, markBroken: true), isEmpty);
    });

    test('«Список неполный» — пока метки нет или она раньше учёта', () {
      final since = DateTime(2026, 12, 8, 21, 30);
      expect(
        activeLoginsIncomplete(markSec: null, trackingSince: since),
        isTrue,
      );
      expect(
        activeLoginsIncomplete(markSec: _sec(since) - 1, trackingSince: since),
        isTrue,
      );
      expect(
        activeLoginsIncomplete(markSec: _sec(since), trackingSince: since),
        isFalse,
      );
      expect(
        activeLoginsIncompleteText(trackingSince: since),
        allOf(contains('Список неполный'), contains('Завершить все сеансы')),
      );
    });

    test('подписи — всегда, оговорка V1 — по итогу', () {
      final n = activeLoginsNotes(
        authTimeCaveat: null,
        passwordChangeText: 'по документации — так',
      );
      expect(n, hasLength(3));
      expect(n.last, 'По документации — так.');
      expect(
        activeLoginsNotes(authTimeCaveat: 'X', passwordChangeText: 'y'),
        hasLength(4),
      );
    });

    test('loginsOlderThan — K для подтверждения срока', () {
      expect(
        loginsOlderThan(
          events,
          hours: 14,
          now: _t0.add(const Duration(minutes: 1)),
        ),
        1,
      );
      expect(loginsOlderThan(events, hours: 72, now: _t0), 0);
    });

    test('StaffMember читает метку как есть', () {
      final s = StaffMember.fromMap(<String, dynamic>{
        'uid': 'k1',
        'sessions_valid_after': 500,
        'sessions_valid_after_by': 'boss',
      });
      expect(s.sessionsMarkPresent, isTrue);
      expect(s.sessionsValidAfterSec, 500);
      expect(s.sessionsValidAfterBy, 'boss');
      final bad = StaffMember.fromMap(<String, dynamic>{
        'uid': 'k1',
        'sessions_valid_after': 'x',
      });
      expect(bad.sessionsMarkPresent, isTrue);
      expect(bad.sessionsValidAfterSec, isNull);
      expect(
        StaffMember.fromMap(const <String, dynamic>{
          'uid': 'k1',
        }).sessionsMarkPresent,
        isFalse,
      );
    });
  });

  group('подтверждение срока сеанса в «Клиниках»', () {
    test('впервые или уменьшение — подтверждение; увеличение/снятие — нет', () {
      expect(sessionLimitNeedsConfirm(was: null, next: 14), isTrue);
      expect(sessionLimitNeedsConfirm(was: 24, next: 14), isTrue);
      expect(sessionLimitNeedsConfirm(was: 14, next: 14), isFalse);
      expect(sessionLimitNeedsConfirm(was: 14, next: 24), isFalse);
      expect(sessionLimitNeedsConfirm(was: 14, next: null), isFalse);
      expect(sessionLimitNeedsConfirm(was: null, next: null), isFalse);
    });

    test('текст: N ч, K по истории, «только при закрытой клинике»', () {
      final t = sessionLimitConfirmText(hours: 14, k: 3);
      expect(
        t,
        startsWith('Все входы старше 14 ч в этой клинике завершатся сразу'),
      );
      expect(t, contains('по истории входов: 3'));
      expect(t, contains('только при закрытой клинике'));
      expect(t, contains('добровольные выходы не учитываются'));
      expect(
        sessionLimitConfirmText(hours: 14, k: null),
        contains('по истории входов: не прочитано'),
      );
    });
  });

  group('неподтверждённые денежные записи при выходе (5.12)', () {
    test('денежный обработчик помечен; не денежный — нет', () {
      final h = rejectedMoneyWrite(
        operation: 'payment',
        entity: 'payment',
        summary: 's',
        clinicId: 'c',
        exitLabel: 'Платёж · Иванов · 1 500 сом',
        report: (e, {required module, required operation, stack}) async {},
        audit:
            ({
              required module,
              required entity,
              entityId,
              required action,
              summary,
              changes,
              clinicId,
            }) async {},
      );
      expect(moneyLabelOf(h), 'Платёж · Иванов · 1 500 сом');
      expect(moneyLabelOf((Object _) {}), isNull);
      expect(moneyLabelOf(null), isNull);
    });

    test('moneyExitLabel: вид, пациент, сумма', () {
      expect(
        moneyExitLabel(entity: 'refund', amount: 1500, patientName: ' Иванов '),
        startsWith('Возврат · Иванов · '),
      );
      expect(moneyExitLabel(entity: 'zzz'), 'Денежная запись');
    });

    test(
      'таймаут подтверждения — в реестр; отказ сервера — «НЕ записан»',
      () async {
        final write = Completer<void>();
        final h = tagMoneyHandler((Object _) {}, 'Платёж · Иванов · 1 500 сом');
        await expectLater(
          awaitWriteConfirmed(
            write.future,
            'Платёж',
            const Duration(milliseconds: 10),
            h,
          ),
          throwsA(isA<WriteNotConfirmed>()),
        );
        expect(UnconfirmedMoneyWrites.entries, hasLength(1));
        final e = UnconfirmedMoneyWrites.entries.single;
        expect(unconfirmedMoneyLine(e), contains('НЕ проводите повторно'));
        write.completeError(Exception('permission-denied'));
        await pumpEventQueue();
        expect(e.state, UnconfirmedMoneyState.rejected);
        expect(
          unconfirmedMoneyLine(e),
          'Платёж · Иванов · 1 500 сом — НЕ записан: проведите заново после '
          'входа.',
        );
        // Новый вход: показанные отказы уходят.
        UnconfirmedMoneyWrites.clearResolved();
        expect(UnconfirmedMoneyWrites.entries, isEmpty);
      },
    );

    test('сервер подтвердил позже — запись уходит из реестра', () async {
      final write = Completer<void>();
      await expectLater(
        awaitWriteConfirmed(
          write.future,
          'Платёж',
          const Duration(milliseconds: 10),
          tagMoneyHandler((Object _) {}, 'Платёж'),
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      write.complete();
      await pumpEventQueue();
      expect(UnconfirmedMoneyWrites.entries, isEmpty);
    });

    test('не денежная запись в реестр не попадает', () async {
      await expectLater(
        awaitWriteConfirmed(
          Completer<void>().future,
          'Визит',
          const Duration(milliseconds: 10),
          (Object _) {},
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      expect(UnconfirmedMoneyWrites.entries, isEmpty);
    });
  });
}
