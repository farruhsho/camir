import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/session_checks.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Окно «Заблокировать» / «Деактивировать» и разблокировка (фаза 5б,
/// ТЗ 5.6): вид, причина, текст о том, как быстро закрывается доступ.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _Repo extends Fake implements StaffRepository {
  final blocked = <({String uid, StaffDisableKind kind, String reason})>[];
  final unblocked = <({String uid, String reason})>[];

  @override
  Future<void> block(
    String uid, {
    required StaffDisableKind kind,
    required String reason,
  }) async => blocked.add((uid: uid, kind: kind, reason: reason));

  @override
  Future<void> unblock(String uid, {required String reason}) async =>
      unblocked.add((uid: uid, reason: reason));

  @override
  Future<List<StaffMember>> list() async => const <StaffMember>[];
}

const _super = AuthUser(
  id: 'boss',
  email: 'boss@clinic.kg',
  fullName: 'Директор',
  isSuperuser: true,
  clinicId: 'c1',
);

Widget _app(_Repo repo, StaffMember staff) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_super)),
    staffRepositoryProvider.overrideWithValue(repo),
    currentClinicProvider.overrideWith(
      (ref) => Stream<Clinic?>.value(
        Clinic(
          id: 'c1',
          name: 'Цадмир',
          type: 'hepatology',
          subtitle: 'Гепатология',
          modules: kAllModules.toSet(),
        ),
      ),
    ),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: StaffTile(staff: staff, isSelf: false),
      ),
    ),
  ),
);

StaffMember _m({bool disabled = false, String? kind}) =>
    StaffMember.fromMap(<String, dynamic>{
      'uid': 's1',
      'email': 's1@clinic.kg',
      'full_name': 'Кассир Один',
      'role': 'Кассир',
      'clinic_id': 'c1',
      'disabled': disabled,
      'disabled_kind': ?kind,
      'blocked_reason': ?(kind == null ? null : 'нарушение'),
      'blocked_by_name': ?(kind == null ? null : 'Директор'),
      'permissions': <String>['payments.create'],
    });

void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('блокировка: вид, причина и текст о сроке — затем запись', (
    tester,
  ) async {
    _tall(tester);
    final repo = _Repo();
    await tester.pumpWidget(_app(repo, _m()));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отключить доступ…'));
    await tester.pumpAndSettle();
    // Окно вида: обе кнопки и текст ТЗ 5.6.
    expect(find.text('Заблокировать'), findsOneWidget);
    expect(find.text('Деактивировать'), findsOneWidget);
    expect(find.text(kStaffBlockEffectText), findsOneWidget);
    await tester.tap(find.text('Деактивировать'));
    await tester.pumpAndSettle();
    // Окно причины.
    expect(find.text('Деактивировать «Кассир Один»?'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'уволен');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Деактивировать'));
    await tester.pumpAndSettle();
    expect(repo.blocked, hasLength(1));
    expect(repo.blocked.single.kind, StaffDisableKind.deactivated);
    expect(repo.blocked.single.reason, 'уволен');
  });

  testWidgets('отмена на виде — ничего не пишется', (tester) async {
    _tall(tester);
    final repo = _Repo();
    await tester.pumpWidget(_app(repo, _m()));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отключить доступ…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(repo.blocked, isEmpty);
  });

  testWidgets('разблокировка — только с причиной', (tester) async {
    _tall(tester);
    final repo = _Repo();
    await tester.pumpWidget(_app(repo, _m(disabled: true, kind: 'blocked')));
    await tester.pumpAndSettle();
    // Плитка называет вид.
    expect(find.text('Заблокирован'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разблокировать…'));
    await tester.pumpAndSettle();
    // Фаза 5г: текст окна — по итогу проверки V1 (session_checks.dart), без
    // твёрдого «не оживут», пока V1 не «держит».
    expect(find.text(unblockEffectText()), findsOneWidget);
    expect(find.textContaining('не оживут'), findsNothing);
    expect(find.textContaining('может снова заработать'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'разобрались');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Разблокировать'));
    await tester.pumpAndSettle();
    expect(repo.unblocked.single.reason, 'разобрались');
  });

  test('подпись и строка карточки по виду отключения', () {
    expect(
      staffDisabledLabel(_m(disabled: true, kind: 'blocked')),
      'Заблокирован',
    );
    expect(
      staffDisabledLabel(_m(disabled: true, kind: 'deactivated')),
      'Неактивен',
    );
    // До 5б вид не записан — так и сказано.
    expect(staffDisabledLabel(_m(disabled: true)), 'Отключён');
    expect(
      staffDisabledDetail(_m(disabled: true)),
      'Отключён — вид и причина не записаны',
    );
    final d = staffDisabledDetail(_m(disabled: true, kind: 'blocked'));
    expect(d, contains('причина: нарушение'));
    expect(d, contains('кто: Директор'));
    expect(staffDisabledDetail(_m()), 'Активен');
  });

  test('текст окна — из ТЗ 5.6', () {
    expect(
      kStaffBlockEffectText,
      'К новым данным сотрудник теряет доступ сразу. Вкладки на связи '
      'закроются в течение нескольких секунд; на компьютере без связи уже '
      'загруженное остаётся видно, пока он не выйдет в сеть.',
    );
  });
}
