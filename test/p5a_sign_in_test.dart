import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// Подэтап 5а (docs/ibn_sina/PHASE5_TZ.md, 5.1): вход берёт права из
/// ПРОФИЛЯ сотрудника, а не из роли, и ничего не пишет в `staff`.
///
/// ЗАЧЕМ. До 5а кнопки считались по роли (`permissionsForRole`), а база —
/// по сохранённому `staff.permissions`. Галочка «Права», выданная сверх
/// роли, в базе работала, а кнопки не было; снятая — оставляла кнопку,
/// которая отвечала «Недостаточно прав». И при каждом входе супер-админа
/// `_ensureStaffFields` молча переписывал его права обратно «по роли» —
/// стирая выданные ему явные коды утверждения.
///
/// Все случаи — через настоящий `AuthRepository.login` на подделках
/// Firebase: проверяется то, что делает вход, а не копия формулы.
Future<(AuthUser, FakeStaffDb, FakeFirebaseAuth)> _login(
  Map<String, dynamic>? profile, {
  String uid = 'u1',
}) async {
  final db = FakeStaffDb(<String, Map<String, dynamic>?>{
    'staff/$uid': profile,
  });
  final auth = FakeFirebaseAuth(uid: uid);
  final user = await AuthRepository(auth, db).login('u1@clinic.kg', 'secret');
  return (user, db, auth);
}

Future<AuthException> _refused(Map<String, dynamic>? profile) async {
  try {
    await _login(profile);
  } on AuthException catch (e) {
    return e;
  }
  fail('вход должен был получить отказ');
}

void main() {
  tearDown(ClinicScope.clear);

  group('вход не пишет в staff', () {
    test('супер-админ с явным правом утверждения: права не переписываются '
        'ролью', () async {
      // Раньше: роль «Супер-админ» = пустой список, сохранено
      // ['lab.refs.approve'] → `_ensureStaffFields` записывал [] поверх.
      final (user, db, _) = await _login(<String, dynamic>{
        'role': roleSuperadmin,
        'is_superuser': true,
        'clinic_id': 'ibn-sina',
        'permissions': <String>['lab.refs.approve'],
      });
      // Фаза 5в: вход пишет только свой след (login_events и
      // last_login_at своей узкой веткой) — прав не трогает.
      await pumpEventQueue();
      expect(db.writesBesidesLoginTrail, isEmpty);
      expect(hasExplicitPermission(user, 'lab.refs.approve'), isTrue);
    });

    test('Ресепшен с урезанными правами: вход не «приводит к роли»', () async {
      final (_, db, _) = await _login(<String, dynamic>{
        'role': roleReception,
        'clinic_id': 'default',
        'permissions': <String>['patients.read', 'visits.read'],
      });
      // Фаза 5в: вход пишет только свой след (login_events и
      // last_login_at своей узкой веткой) — прав не трогает.
      await pumpEventQueue();
      expect(db.writesBesidesLoginTrail, isEmpty);
    });
  });

  group('права — из профиля (5.1)', () {
    test('сохранённый список, а не шаблон роли', () async {
      final (user, _, _) = await _login(<String, dynamic>{
        'role': roleReception,
        'clinic_id': 'default',
        'permissions': <String>['patients.read', 'payments.read'],
      });
      expect(user.permissions.toSet(), <String>{
        'patients.read',
        'payments.read',
      });
      // Кнопка «Касса: приём оплаты» роли есть, а в базе права нет —
      // её не должно быть и на экране.
      expect(user.can('payments.create'), isFalse);
    });

    test('поля permissions нет — пустой список, без запасного пути '
        '«по роли»', () async {
      final (user, _, _) = await _login(<String, dynamic>{
        'role': roleCashier,
        'clinic_id': 'default',
      });
      expect(user.permissions, isEmpty);
      expect(user.can('payments.create'), isFalse);
    });

    test('владелец платформы: clinics.manage — по флагу, один раз', () async {
      final (empty, _, _) = await _login(<String, dynamic>{
        'role': roleSuperadmin,
        'is_superuser': true,
        'is_platform_admin': true,
        'clinic_id': 'default',
        'permissions': <String>[],
      });
      expect(empty.permissions, <String>['clinics.manage']);
      final (stored, _, _) = await _login(<String, dynamic>{
        'role': roleSuperadmin,
        'is_superuser': true,
        'is_platform_admin': true,
        'clinic_id': 'default',
        'permissions': <String>['clinics.manage'],
      });
      expect(stored.permissions, <String>['clinics.manage']);
    });

    test(
      'clinics.manage в списке у НЕ владельца — не даёт «Клиники»',
      () async {
        // Правила дают реестр клиник только по флагу is_platform_admin;
        // код в списке без флага — кнопка, которой правила откажут.
        final (user, _, _) = await _login(<String, dynamic>{
          'role': roleSuperadmin,
          'is_superuser': true,
          'clinic_id': 'ibn-sina',
          'permissions': <String>['clinics.manage'],
        });
        expect(user.can('clinics.manage'), isFalse);
      },
    );

    test(
      'неизвестные элементы списка (не строки) не становятся правами',
      () async {
        final (user, _, _) = await _login(<String, dynamic>{
          'role': roleCashier,
          'clinic_id': 'default',
          'permissions': <Object?>['payments.read', 42, null],
        });
        expect(user.permissions, <String>['payments.read']);
      },
    );
  });

  group('кого пускает вход (5.1)', () {
    test('без роли, но с правами — входит', () async {
      final (user, _, _) = await _login(<String, dynamic>{
        'clinic_id': 'default',
        'permissions': <String>['patients.read'],
      });
      expect(user.roles, isEmpty);
      expect(user.can('patients.read'), isTrue);
    });

    test('ни роли, ни прав — точный текст ТЗ', () async {
      final e = await _refused(<String, dynamic>{
        'clinic_id': 'default',
        'role': '',
        'permissions': <String>[],
      });
      expect(
        e.message,
        'Сотруднику не назначены ни роль, ни права. Обратитесь к '
        'администратору.',
      );
    });

    test('роль есть, прав нет — входит (дом — «Моя подпись»)', () async {
      final (user, _, _) = await _login(<String, dynamic>{
        'clinic_id': 'default',
        'role': roleCashier,
        'permissions': <String>[],
      });
      expect(user.permissions, isEmpty);
    });

    test(
      'супер-админ без роли и прав — входит (первый администратор)',
      () async {
        final (user, _, _) = await _login(<String, dynamic>{
          'clinic_id': 'ibn-sina',
          'is_superuser': true,
        });
        expect(user.isSuperuser, isTrue);
      },
    );

    test('отказ во входе закрывает сессию Firebase', () async {
      // Раньше отключённый сотрудник получал отказ, а вход Firebase
      // оставался в браузере (signOut на этом пути не вызывался).
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/u1': <String, dynamic>{
          'clinic_id': 'default',
          'role': roleCashier,
          'permissions': <String>['payments.read'],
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
    });

    test('отключённый: причина и время не записаны — так и сказано', () async {
      final e = await _refused(<String, dynamic>{
        'clinic_id': 'default',
        'role': roleCashier,
        'permissions': <String>['payments.read'],
        'disabled': true,
      });
      expect(e.message, contains('Доступ закрыт администратором'));
      expect(e.message, contains('Причина не записана'));
      expect(e.message, contains('Обратитесь к администратору'));
    });
  });
}
