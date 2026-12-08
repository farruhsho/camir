import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/password_reset.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_password_reset.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Отправить ссылку для сброса пароля» в «Сотрудниках»: тот же запрос и те
/// же слова, что «Забыли пароль?» на входе; письмо — на e-mail самого
/// сотрудника, и администратор это видит до отправки.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeAuthRepo implements AuthRepository {
  _FakeAuthRepo(this.result);

  final PasswordResetResult result;
  final asked = <String>[];

  @override
  Future<PasswordResetResult> requestPasswordReset(String rawEmail) async {
    asked.add(rawEmail);
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _super = AuthUser(
  id: 'admin',
  email: 'admin@ibs.kg',
  fullName: 'Супер',
  isSuperuser: true,
  clinicId: 'ibs',
);

const _cashier = StaffMember(
  uid: 'k1',
  email: 'kassir@ibs.kg',
  fullName: 'Кассир Айгуль',
  role: 'Кассир',
  clinicId: 'ibs',
);

Widget _app(_FakeAuthRepo repo, StaffMember staff) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_super)),
    authRepositoryProvider.overrideWithValue(repo),
    currentClinicProvider.overrideWith(
      (ref) => Stream<Clinic?>.value(
        Clinic(
          id: 'ibs',
          name: 'Ибн Сина',
          type: 'laboratory',
          subtitle: 'Лаборатория',
          modules: kAllModules.toSet(),
        ),
      ),
    ),
  ],
  child: MaterialApp(
    home: Scaffold(body: StaffTile(staff: staff, isSelf: false)),
  ),
);

void main() {
  setUp(() => ClinicScope.current = 'ibs');
  tearDown(ClinicScope.clear);

  testWidgets('письмо — на e-mail сотрудника, ответ — словами экрана входа', (
    tester,
  ) async {
    final repo = _FakeAuthRepo(kPasswordResetSent);
    await tester.pumpWidget(_app(repo, _cashier));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStaffPasswordResetAction));
    await tester.pumpAndSettle();
    // До отправки сказано, куда уйдёт письмо.
    expect(
      find.textContaining(
        'уйдёт на e-mail сотрудника «Кассир Айгуль»: '
        'kassir@ibs.kg',
      ),
      findsOneWidget,
    );
    expect(repo.asked, isEmpty);
    await tester.tap(find.text('Отправить письмо'));
    await tester.pumpAndSettle();
    expect(repo.asked, <String>['kassir@ibs.kg']);
    expect(find.text(kPasswordResetSentMessage), findsOneWidget);
  });

  testWidgets('отмена — запроса нет', (tester) async {
    final repo = _FakeAuthRepo(kPasswordResetSent);
    await tester.pumpWidget(_app(repo, _cashier));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStaffPasswordResetAction));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(repo.asked, isEmpty);
  });

  testWidgets('сбой — «не отправлено» и причина, а не «отправлено»', (
    tester,
  ) async {
    final repo = _FakeAuthRepo(kPasswordResetTimedOut);
    await tester.pumpWidget(_app(repo, _cashier));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kStaffPasswordResetAction));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отправить письмо'));
    await tester.pumpAndSettle();
    expect(find.text('Письмо не отправлено'), findsOneWidget);
    expect(find.text(kPasswordResetTimeoutMessage), findsOneWidget);
  });

  testWidgets('отключённому сотруднику пункта нет', (tester) async {
    final repo = _FakeAuthRepo(kPasswordResetSent);
    await tester.pumpWidget(
      _app(
        repo,
        const StaffMember(
          uid: 'k2',
          email: 'old@ibs.kg',
          fullName: 'Уволенный',
          role: 'Кассир',
          clinicId: 'ibs',
          disabled: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text(kStaffPasswordResetAction), findsNothing);
    // С 5б пункт — «Разблокировать…» (с причиной).
    expect(find.text('Разблокировать…'), findsOneWidget);
  });
}
