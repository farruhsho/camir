import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/auth/session_clock.dart';
import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/core/auth/temp_rights.dart';
import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/audit/presentation/audit_changes_text.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:cadmir/features/payments/data/cash_adjustments_repository.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/staff/data/staff_change.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_roles_ui.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart'
    show kPermissionLabels;
import 'package:cadmir/features/staff/presentation/temp_rights_ui.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Подэтап 5е «Временные права» (docs/ibn_sina/PHASE5_TZ.md 4.6, 5.1,
/// 5.9; раздел 7 «5е — готово, когда», Dart-часть):
/// * `can()` с временным правом и таймер истечения;
/// * запись карты целиком, без пути с точкой;
/// * денежная операция по временному коду не начинается за 15 минут до его
///   истечения.

final _t0 = DateTime(2026, 12, 10, 12, 0);

Timestamp _ts(DateTime d) => Timestamp.fromDate(d);

Map<String, dynamic> _cashier({Map<String, Object?>? temp}) =>
    <String, dynamic>{
      'full_name': 'Кассир',
      'email': 'k@clinic.kg',
      'role': roleCashier,
      'clinic_id': 'A',
      'permissions': <String>['payments.read', 'visits.read'],
      'temp_until': ?temp,
    };

class _NoDb extends Fake implements FirebaseFirestore {}

/// Репозиторий входа: профиль из теста, подписка — в руках теста.
class _Repo extends Fake implements AuthRepository {
  _Repo(this.uid, this.profile);

  final String uid;
  Map<String, dynamic> profile;
  final events = StreamController<OwnProfileEvent>.broadcast();
  bool signedIn = false;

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
  Stream<OwnProfileEvent> watchOwnProfile() => events.stream;

  @override
  Future<bool> settlePendingWrites(Duration timeout) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SessionEnd.reason = null;
  });
  tearDown(() {
    SessionClock.clear();
    SessionClock.localNow = DateTime.now;
    TempRightsGuard.user = null;
    ClinicScope.clear();
  });

  group('формула прав клиента = правила (permAs, третья ветка)', () {
    test('код со сроком в будущем — право есть; в прошлом и в срок — нет', () {
      final p = _cashier(
        temp: {
          'payments.create': _ts(_t0.add(const Duration(hours: 1))),
          'payments.refund': _ts(_t0.subtract(const Duration(minutes: 1))),
          // Ровно в срок права уже нет: у правил `request.time < t`.
          'cash.override': _ts(_t0),
        },
      );
      final perms = profilePermissions(p, now: _t0);
      expect(perms, contains('payments.create'));
      expect(perms, isNot(contains('payments.refund')));
      expect(perms, isNot(contains('cash.override')));
      final u = authUserFromProfile('u1', p, now: _t0);
      expect(u.can('payments.create'), isTrue);
      expect(u.can('payments.refund'), isFalse);
      expect(u.tempUntil.keys, <String>['payments.create']);
    });

    test('коды, которые временными не бывают, и не-время — права не дают', () {
      final p = _cashier(
        temp: {
          'staff.manage': _ts(_t0.add(const Duration(days: 1))),
          'settings.manage': _ts(_t0.add(const Duration(days: 1))),
          'clinics.manage': _ts(_t0.add(const Duration(days: 1))),
          'payments.create': '2100-01-01',
          'payments.refund': 4102444800,
        },
      );
      final u = authUserFromProfile('u1', p, now: _t0);
      for (final c in [
        'staff.manage',
        'settings.manage',
        'clinics.manage',
        'payments.create',
        'payments.refund',
      ]) {
        expect(u.can(c), isFalse, reason: c);
      }
      expect(u.tempUntil, isEmpty);
    });

    test('код и в списке, и в карте — постоянный (не временный)', () {
      final p = <String, dynamic>{
        ..._cashier(
          temp: {'payments.read': _ts(_t0.add(const Duration(hours: 1)))},
        ),
      };
      final u = authUserFromProfile('u1', p, now: _t0);
      expect(u.can('payments.read'), isTrue);
      expect(u.tempUntil, isEmpty);
      expect(holdsPermanently(u, 'payments.read'), isTrue);
    });

    test('временное утверждение — явный код, в том числе у супер-админа', () {
      final until = _ts(_t0.add(const Duration(days: 7)));
      final lab = authUserFromProfile('u1', <String, dynamic>{
        ..._cashier(temp: {kAnalysesApprovePermission: until}),
        'role': roleLabTech,
      }, now: _t0);
      expect(hasExplicitPermission(lab, kAnalysesApprovePermission), isTrue);
      final sup = authUserFromProfile('u2', <String, dynamic>{
        'role': roleSuperadmin,
        'is_superuser': true,
        'clinic_id': 'A',
        'permissions': <String>[],
        'temp_until': {kAnalysesApprovePermission: until},
      }, now: _t0);
      expect(hasExplicitPermission(sup, kAnalysesApprovePermission), isTrue);
      // Через неделю и минуту — нет.
      final later = authUserFromProfile('u2', <String, dynamic>{
        'role': roleSuperadmin,
        'is_superuser': true,
        'clinic_id': 'A',
        'temp_until': {kAnalysesApprovePermission: until},
      }, now: _t0.add(const Duration(days: 7, minutes: 1)));
      expect(hasExplicitPermission(later, kAnalysesApprovePermission), isFalse);
    });

    test('вход: без роли, но с действующим временным правом — пускает', () {
      final p = <String, dynamic>{
        'clinic_id': 'A',
        'temp_until': {'payments.read': _ts(_t0.add(const Duration(hours: 2)))},
      };
      expect(signInRefusal(p, now: _t0), isNull);
      expect(
        signInRefusal(p, now: _t0.add(const Duration(hours: 3))),
        contains('ни роль, ни права'),
      );
    });

    test('управляющий: временный код галочку другому не открывает', () {
      final u = authUserFromProfile('m1', <String, dynamic>{
        'role': roleClinicManager,
        'clinic_id': 'A',
        'permissions': <String>['staff.manage', 'patients.read'],
        'temp_until': {
          'payments.create': _ts(_t0.add(const Duration(hours: 1))),
        },
      }, now: _t0);
      final v = StaffViewer.of(u);
      expect(v.managerOnly, isTrue);
      expect(v.managerPermissions, isNot(contains('payments.create')));
      expect(v.managerPermissions, contains('patients.read'));
    });
  });

  group('таймер истечения', () {
    test('шаг таймера — не дольше 6 часов; в прошлом — сразу; нет — null', () {
      expect(tempRecheckDelay(const {}, _t0), isNull);
      expect(
        tempRecheckDelay({'a': _t0.add(const Duration(days: 31))}, _t0),
        kTempRecheckMax,
      );
      // Задержка таймера браузера — 32 бита миллисекунд (≈ 24,8 суток):
      // шаг обязан быть меньше, иначе 31 день сработал бы сразу.
      expect(kTempRecheckMax.inMilliseconds, lessThan(0x7FFFFFFF));
      expect(
        tempRecheckDelay({
          'a': _t0.add(const Duration(minutes: 5)),
          'b': _t0.add(const Duration(minutes: 2)),
        }, _t0),
        const Duration(minutes: 2),
      );
      expect(
        tempRecheckDelay({'a': _t0.subtract(const Duration(seconds: 1))}, _t0),
        Duration.zero,
      );
    });

    test('dropExpiredTempRights: ничего не истекло — тот же объект', () {
      final u = authUserFromProfile(
        'u1',
        _cashier(
          temp: {'payments.create': _ts(_t0.add(const Duration(hours: 1)))},
        ),
        now: _t0,
      );
      expect(identical(dropExpiredTempRights(u, _t0), u), isTrue);
      final after = dropExpiredTempRights(u, _t0.add(const Duration(hours: 1)));
      expect(after.can('payments.create'), isFalse);
      expect(after.tempUntil, isEmpty);
      expect(after.can('payments.read'), isTrue);
    });

    test('право на 1 день: кнопка пропадает сама в момент срока', () async {
      // Срок — через 400 мс по часам компьютера (поправки нет: tempNow —
      // часы компьютера). Событий профиля нет: снимает таймер.
      final until = DateTime.now().add(const Duration(milliseconds: 400));
      final repo = _Repo('u1', _cashier(temp: {'payments.refund': _ts(until)}));
      final c = ProviderContainer(
        overrides: [authRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(c.dispose);
      final states = <AuthState>[];
      c.listen<AuthState>(authControllerProvider, (_, n) => states.add(n));
      await pumpEventQueue();
      final user = c.read(authControllerProvider).user!;
      expect(user.can('payments.refund'), isTrue);
      expect(TempRightsGuard.user?.tempUntil.keys, contains('payments.refund'));
      states.clear();
      await Future<void>.delayed(const Duration(milliseconds: 700));
      final after = c.read(authControllerProvider).user!;
      expect(after.can('payments.refund'), isFalse);
      expect(after.can('payments.read'), isTrue);
      expect(states, hasLength(1));
      // Денежному замку — тоже новое состояние.
      expect(TempRightsGuard.user?.tempUntil, isEmpty);
    });

    test('продление тем же кодом — права те же, срок новый', () {
      final a = authUserFromProfile(
        'u1',
        _cashier(
          temp: {'payments.create': _ts(_t0.add(const Duration(hours: 1)))},
        ),
        now: _t0,
      );
      final b = authUserFromProfile(
        'u1',
        _cashier(
          temp: {'payments.create': _ts(_t0.add(const Duration(hours: 5)))},
        ),
        now: _t0,
      );
      expect(rightsChangedBetween(a, b), isFalse);
      // Но состояние сессии другое: срок на кнопке и замок денег — новые.
      expect(a == b, isFalse);
    });
  });

  group('запись карты целиком', () {
    final keep = _ts(_t0.add(const Duration(days: 2)));
    final before = <String, dynamic>{
      ..._cashier(
        temp: {
          'payments.create': keep,
          'payments.refund': _ts(_t0.subtract(const Duration(hours: 1))),
          // Истекает через минуту — правило (значение > request.time) на нём
          // могло бы отказать: выбрасывается.
          'cash.override': _ts(_t0.add(const Duration(minutes: 1))),
          // Заложено в обход: такой ключ правила не пропустят.
          'staff.manage': _ts(_t0.add(const Duration(days: 2))),
        },
      ),
    };

    test('выдача: карта одним ключом temp_until, истёкшие выброшены', () {
      final until = _t0.add(const Duration(days: 1));
      final f = tempRightsFields(
        before,
        grant: {'kkm.manage': until},
        revoke: const {},
        now: _t0,
      )!;
      expect(f.keys, <String>['temp_until']);
      final m = f['temp_until']! as Map<String, Object>;
      expect(m.keys.toSet(), {'payments.create', 'kkm.manage'});
      // Неизменённый ключ — то же значение, что лежит (иначе правила
      // сочли бы его изменённым: управляющему — отказ).
      expect(identical(m['payments.create'], keep), isTrue);
      expect(m['kkm.manage'], _ts(until));
    });

    test(
      'пакет: в профиль — карта целиком, без пути с точкой; журнал — пара',
      () {
        final f = tempRightsFields(
          before,
          grant: {'kkm.manage': _t0.add(const Duration(days: 1))},
          revoke: const {},
          now: _t0,
        )!;
        final ch = staffChange(
          uid: 's1',
          before: before,
          fields: f,
          action: 'temp_rights',
          summary: 'x',
          actorUid: 'admin',
        );
        final data = ch.target.data;
        expect(data.keys.toSet(), {'temp_until', 'updated_by', 'updated_at'});
        expect(data.keys.where((k) => k.contains('.')), isEmpty);
        expect(ch.audit.changes!['temp_until'], <String, Object?>{
          'from': before['temp_until'],
          'to': f['temp_until'],
        });
        expect(ch.audit.module, 'staff');
        expect(ch.audit.entityId, 's1');
        expect(ch.audit.clinicId, 'A');
        expect(kAuditActionLabels['temp_rights'], isNotNull);
      },
    );

    test('отзыв последнего — пустая карта {}, а не удаление ключа', () {
      final p = _cashier(
        temp: {'payments.create': _ts(_t0.add(const Duration(days: 1)))},
      );
      final f = tempRightsFields(
        p,
        grant: const {},
        revoke: {'payments.create'},
        now: _t0,
      )!;
      expect(f, <String, Object?>{'temp_until': <String, Object>{}});
    });

    test('писать нечего: карты не было и нет; та же карта', () {
      expect(
        tempRightsFields(_cashier(), grant: const {}, revoke: {'x'}, now: _t0),
        isNull,
      );
      final p = _cashier(temp: {'payments.create': keep});
      expect(
        tempRightsFields(p, grant: const {}, revoke: const {}, now: _t0),
        isNull,
      );
    });

    test('пределы правил — словами до записи', () {
      final far = _t0.add(const Duration(days: 1));
      Matcher fails(String text) => throwsA(
        isA<StaffException>().having((e) => e.message, 'текст', contains(text)),
      );
      expect(
        () => tempRightsFields(
          _cashier(),
          grant: {'payments.create': _t0.add(const Duration(days: 32))},
          revoke: const {},
          now: _t0,
        ),
        fails('не дальше $kTempRightsDays ${tempDaysWord(kTempRightsDays)} '),
      );
      expect(
        () => tempRightsFields(
          _cashier(),
          grant: {'payments.create': _t0.add(const Duration(minutes: 1))},
          revoke: const {},
          now: _t0,
        ),
        fails('позже'),
      );
      expect(
        () => tempRightsFields(
          _cashier(),
          grant: {'staff.manage': far},
          revoke: const {},
          now: _t0,
        ),
        fails('не выдаётся'),
      );
      expect(
        () => tempRightsFields(
          _cashier(),
          grant: {
            for (final c in [
              'payments.create',
              'payments.refund',
              'payments.discount',
              'kkm.manage',
              'cash.override',
              'reports.view',
            ])
              c: far,
          },
          revoke: const {},
          now: _t0,
        ),
        fails('не больше $kTempRightsMax'),
      );
    });

    test('«31 дня», а не «31 дней» — в окне и в ошибке срока', () {
      expect(tempDaysWord(1), 'дня');
      expect(tempDaysWord(21), 'дня');
      expect(tempDaysWord(31), 'дня');
      expect(tempDaysWord(101), 'дня');
      for (final n in [2, 5, 11, 12, 30, 111]) {
        expect(tempDaysWord(n), 'дней', reason: '$n');
      }
      expect(kTempRightsDays, 31);
      expect(kTempRightsDialogNote, contains('Не дольше 31 дня,'));
      expect(kTempRightsDialogNote, isNot(contains('дней')));
      expect(
        () => tempRightsFields(
          _cashier(),
          grant: {'payments.create': _t0.add(const Duration(days: 32))},
          revoke: const {},
          now: _t0,
        ),
        throwsA(
          isA<StaffException>().having(
            (e) => e.message,
            'текст',
            'Срок — не дальше 31 дня от сегодняшнего.',
          ),
        ),
      );
    });

    test('строка журнала: продление — «продлено», новый код — «выдано»', () {
      String label(String c) => kPermissionLabels[c] ?? c;
      final until = DateTime(2026, 12, 15, 18);
      final had = <String, Object?>{
        'payments.create': _ts(DateTime(2026, 12, 12, 18)),
        'payments.refund': _ts(DateTime(2026, 12, 12, 18)),
      };
      // Продление: код уже был в карте «до».
      final ext = tempRightsSummary(
        'Кассир',
        grant: {'payments.create': until},
        revoke: const {},
        before: had,
        label: label,
      );
      expect(
        ext,
        'Временные права «Кассир»: продлено Касса: приём оплаты до 15.12 18:00',
      );
      expect(ext, isNot(contains('выдано')));
      // Новый код — «выдано»; вместе с продлением и снятием — всё словами.
      final mixed = tempRightsSummary(
        'Кассир',
        grant: {'payments.create': until, 'kkm.manage': until},
        revoke: const {'payments.refund'},
        before: had,
        label: label,
      );
      expect(
        mixed,
        'Временные права «Кассир»: выдано ${label('kkm.manage')} до 15.12 '
        '18:00; продлено Касса: приём оплаты до 15.12 18:00; снято '
        'Касса: возвраты',
      );
      // Карты не было — всё «выдано».
      expect(
        tempRightsSummary(
          'Кассир',
          grant: {'payments.create': until},
          revoke: const {},
        ),
        'Временные права «Кассир»: выдано payments.create до 15.12 18:00',
      );
      expect(
        tempRightsSummary('Кассир', grant: const {}, revoke: const {}),
        'Временные права «Кассир»: истёкшие убраны',
      );
      // Писатель передаёт в строку карту «до» из профиля.
      final src = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      expect(src, contains("before: before['temp_until'],"));
    });

    test(
      'сторож: в lib нет пути поля temp_until с точкой (проверен поломкой)',
      () {
        final dotted = RegExp(r'''['"]temp_until\.''');
        final hits = <String>[];
        for (final f in Directory('lib').listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
          if (dotted.hasMatch(f.readAsStringSync())) hits.add(f.path);
        }
        expect(
          hits,
          isEmpty,
          reason: 'запись temp_until путём с точкой: $hits',
        );
        // Поломка: такая строка сторожем находится.
        expect(
          dotted.hasMatch("update({'temp_until.payments.create': t})"),
          isTrue,
        );
      },
    );

    test('сторож: temp_until в lib пишет только updateTempRights', () {
      // Ключ в карте записи — только в tempRightsFields; другие ветки
      // правил ключ не трогают (с 5а) и отказали бы.
      final writes = RegExp(r"""\{\s*['"]temp_until['"]\s*:""");
      final hits = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        // Комментарии не в счёт: там форма записи описана словами.
        final code = f
            .readAsLinesSync()
            .where((l) => !l.trimLeft().startsWith('//'))
            .join(' ');
        final n = writes.allMatches(code).length;
        if (n > 0) hits.add('${f.uri.pathSegments.last}:$n');
      }
      expect(hits, <String>['staff_repository.dart:1']);
      expect(writes.hasMatch("<String, Object?>{'temp_until': next}"), isTrue);
    });
  });

  group('деньги по временному коду: не за 15 минут до срока', () {
    AuthUser userWith(Map<String, Object?> temp, {List<String>? perms}) =>
        authUserFromProfile('u1', <String, dynamic>{
          ..._cashier(temp: temp),
          'permissions': ?perms,
        }, now: _t0);

    test('за 15 минут и меньше — отказ словами, дальше — можно', () {
      final until = _t0.add(const Duration(minutes: 40));
      final u = userWith({'payments.create': _ts(until)});
      ensureTempRightAllowsMoney(
        ['payments.create'],
        user: u,
        now: until.subtract(const Duration(minutes: 16)),
      );
      for (final left in [
        const Duration(minutes: 15),
        const Duration(minutes: 1),
      ]) {
        expect(
          () => ensureTempRightAllowsMoney(
            ['payments.create'],
            user: u,
            now: until.subtract(left),
          ),
          throwsA(
            isA<TempRightEndingSoon>().having(
              (e) => friendlyError(e),
              'текст',
              allOf(contains('12:40'), contains('ничего не записано')),
            ),
          ),
        );
      }
    });

    test('постоянный код, супер-флаг или другой код из «любого» — можно', () {
      final soon = _ts(_t0.add(const Duration(minutes: 5)));
      ensureTempRightAllowsMoney(
        ['payments.create'],
        user: userWith({'payments.create': soon}, perms: ['payments.create']),
        now: _t0,
      );
      final sup = authUserFromProfile('s', <String, dynamic>{
        'is_superuser': true,
        'role': roleSuperadmin,
        'clinic_id': 'A',
        'temp_until': {'cash.adjust': soon},
      }, now: _t0);
      ensureTempRightAllowsMoney(['cash.adjust'], user: sup, now: _t0);
      ensureTempRightAllowsMoney(
        ['payments.create', 'cash.adjust'],
        user: userWith({'payments.create': soon}, perms: ['cash.adjust']),
        now: _t0,
      );
      // Кода нет вовсе — решают правила (кнопки не было бы).
      ensureTempRightAllowsMoney(
        ['payroll.manage'],
        user: userWith({}),
        now: _t0,
      );
    });

    test('lockForMoney не начинает операцию (до обращения к базе)', () async {
      SessionClock.localNow = () => _t0;
      TempRightsGuard.user = userWith({
        'payments.refund': _ts(_t0.add(const Duration(minutes: 10))),
      });
      final repo = CashRegisterRepository(_NoDb(), uid: () => 'u1');
      await expectLater(
        repo.lockForMoney(rights: const ['payments.refund']),
        throwsA(isA<TempRightEndingSoon>()),
      );
      // Поломка: без проверки в замке дело дошло бы до базы-пустышки.
      TempRightsGuard.user = null;
      await expectLater(
        repo.lockForMoney(rights: const ['payments.refund']),
        throwsA(isNot(isA<TempRightEndingSoon>())),
      );
    });

    test(
      'сторно расхода и изъятия: не за 15 минут до срока cash.adjust',
      () async {
        SessionClock.localNow = () => _t0;
        final soon = _ts(_t0.add(const Duration(minutes: 10)));
        final repo = CashAdjustmentsRepository(
          _NoDb(),
          registers: CashRegisterRepository(_NoDb(), uid: () => 'u1'),
        );
        final e = CashExpense(
          id: 'e1',
          amount: 100,
          category: 'Хознужды',
          method: 'cash',
          day: '2026-12-10',
        );
        const w = CashWithdrawal(id: 'w1', amount: 100, day: '2026-12-10');
        const why = 'введено дважды по ошибке';
        TempRightsGuard.user = userWith({'cash.adjust': soon});
        await expectLater(
          repo.voidExpense(e, reason: why),
          throwsA(isA<TempRightEndingSoon>()),
        );
        await expectLater(
          repo.voidWithdrawal(w, reason: why),
          throwsA(isA<TempRightEndingSoon>()),
        );
        // Поломка: без проверки дело дошло бы до базы-пустышки.
        TempRightsGuard.user = userWith(const {}, perms: ['cash.adjust']);
        await expectLater(
          repo.voidExpense(e, reason: why),
          throwsA(isNot(isA<TempRightEndingSoon>())),
        );
        // Сторож по исходнику: проверка в `_void` — до записи.
        final src = File(
          'lib/features/payments/data/cash_adjustments_repository.dart',
        ).readAsStringSync();
        final body = src.substring(src.indexOf('Future<void> _void('));
        final check = body.indexOf(
          "ensureTempRightAllowsMoney(const <String>['cash.adjust'])",
        );
        expect(check, greaterThan(0));
        expect(check, lessThan(body.indexOf('.update(')));
      },
    );

    test('каждая денежная запись передаёт замку свой код', () {
      // Без rights проверка в замке ничего не делает — сторож по исходникам.
      final calls = RegExp(r'lockForMoney\(([^;]*?)\);', dotAll: true);
      for (final path in [
        'lib/features/payments/data/payments_repository.dart',
        'lib/features/payments/data/refunds_repository.dart',
        'lib/features/payments/data/invoices_repository.dart',
        'lib/features/payments/data/cash_repository.dart',
        'lib/features/payments/data/expenses_repository.dart',
        'lib/features/payments/data/cash_adjustments_repository.dart',
        'lib/features/payroll/data/payroll_repository.dart',
      ]) {
        final src = File(path).readAsStringSync();
        final found = calls.allMatches(src).toList();
        expect(found, isNotEmpty, reason: path);
        for (final m in found) {
          expect(
            m.group(1),
            contains('rights:'),
            reason: '$path: ${m.group(0)}',
          );
        }
      }
      expect(
        calls.firstMatch('x.lockForMoney();')!.group(1),
        isNot(contains('rights:')),
      );
    });

    test('срок на кнопке: «(до 18:00)» сегодня, с датой — дальше', () {
      final u = userWith({'payments.create': _ts(DateTime(2026, 12, 10, 18))});
      expect(
        tempRightButtonSuffix(u, 'payments.create', now: _t0),
        ' (до 18:00)',
      );
      final v = userWith({'payments.create': _ts(DateTime(2026, 12, 12, 18))});
      expect(
        tempRightButtonSuffix(v, 'payments.create', now: _t0),
        ' (до 12.12 18:00)',
      );
      expect(tempRightButtonSuffix(u, 'payments.read', now: _t0), '');
    });
  });

  group('экран', () {
    test('плитка: «Касса: приём оплаты до 12.12 18:00», истёкшие не видны', () {
      final s = StaffMember.fromMap(<String, dynamic>{
        'uid': 's1',
        ..._cashier(
          temp: {
            'payments.create': _ts(DateTime(2026, 12, 12, 18)),
            'payments.refund': _ts(_t0.subtract(const Duration(minutes: 1))),
          },
        ),
      });
      expect(
        tempRightsTileLine(s, now: _t0),
        'Временно: Касса: приём оплаты до 12.12 18:00',
      );
      expect(tempRightsTileLine(s, now: DateTime(2026, 12, 13)), isNull);
    });

    test('управляющему предлагаются только свои постоянные коды', () {
      final s = StaffMember.fromMap(<String, dynamic>{
        'uid': 's1',
        ..._cashier(),
      });
      const mgr = StaffViewer(
        superuser: false,
        platformAdmin: false,
        permissions: {
          'staff.manage',
          'payments.create',
          'cash.adjust',
          'payments.read',
        },
      );
      expect(tempCodesOffered(s, mgr), <String>['payments.create']);
      const sup = StaffViewer(
        superuser: true,
        platformAdmin: false,
        permissions: {},
      );
      final offered = tempCodesOffered(s, sup);
      expect(
        offered,
        containsAll(<String>[kAnalysesApprovePermission, 'cash.adjust']),
      );
      expect(offered, isNot(contains('payments.read')));
      for (final c in kTempForbiddenPermissions) {
        expect(offered, isNot(contains(c)));
      }
      // Суперу-цели — только явные коды: остальное даёт флаг.
      final superTarget = StaffMember.fromMap(<String, dynamic>{
        'uid': 's2',
        'is_superuser': true,
        'clinic_id': 'A',
      });
      expect(
        tempCodesOffered(superTarget, sup).toSet(),
        kExplicitOnlyPermissions,
      );
    });

    test('журнал: выданы / срок изменён / сняты словами', () {
      final a = _ts(DateTime(2026, 12, 12, 18));
      final b = _ts(DateTime(2026, 12, 14, 18));
      final text = auditChangeText('temp_until', <String, Object?>{
        'from': {'payments.create': a, 'payments.refund': a},
        'to': {'payments.create': b, 'kkm.manage': a},
      });
      expect(text, contains('выданы: '));
      expect(
        text,
        contains('срок изменён: Касса: приём оплаты до 14.12.2026 18:00'),
      );
      expect(text, contains('сняты: Касса: возвраты'));
      expect(auditFieldLabel('temp_until'), 'Временные права');
    });

    testWidgets('окно: «Снять» пишет отзыв этого кода', (tester) async {
      final s = StaffMember.fromMap(<String, dynamic>{
        'uid': 's1',
        ..._cashier(temp: {'payments.create': _ts(DateTime(2026, 12, 12, 18))}),
      });
      Set<String>? revoked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TempRightsDialog(
              staff: s,
              offered: const ['payments.refund'],
              now: () => _t0,
              write: ({grant = const {}, revoke = const {}}) async {
                revoked = revoke;
                return true;
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('снимается само'), findsOneWidget);
      expect(find.textContaining('до 12.12 18:00'), findsOneWidget);
      expect(find.text('Сейчас: 1 из $kTempRightsMax'), findsOneWidget);
      await tester.tap(find.text('Снять'));
      await tester.pump();
      expect(revoked, {'payments.create'});
    });
  });
}
