import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/data/clinic_roles_repository.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/clinic_roles.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/clinic_roles_screen.dart';
import 'package:cadmir/features/staff/presentation/staff_roles_ui.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фаза 5д, экран: «Роли клиники» и плитка сотрудника глазами управляющего
/// клиникой (PHASE5_TZ 5.3, 5.8).
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

final AuthUser _manager = AuthUser(
  id: 'mgr',
  email: 'mgr@clinic.kg',
  fullName: 'Управляющий',
  clinicId: 'c1',
  permissions: permissionsForRole(roleClinicManager),
);

const ClinicRole _senior = ClinicRole(
  id: 'c1__rsenior',
  clinicId: 'c1',
  key: 'rsenior',
  name: 'Старший кассир',
  permissions: <String>['payments.read', 'payments.create'],
  baseRole: roleCashier,
);

StaffMember _member(
  String uid,
  String role, {
  bool superuser = false,
  List<String>? roleIds,
}) => StaffMember(
  uid: uid,
  email: '$uid@clinic.kg',
  fullName: 'Сотрудник $uid',
  role: role,
  clinicId: 'c1',
  isSuperuser: superuser,
  permissions: superuser ? const <String>[] : permissionsForRole(role),
  roleIds: roleIds,
);

List<Override> _overrides(AuthUser user, List<StaffMember> staff) => [
  authControllerProvider.overrideWith(() => _FakeAuth(user)),
  clinicRolesProvider.overrideWith((ref) async => const <ClinicRole>[_senior]),
  staffListProvider.overrideWith((ref) async => staff),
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
];

void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(() => ClinicScope.current = null);

  testWidgets('«Роли клиники»: свои роли с носителями, каталог — только '
      'чтение, «на основе» — не у «Супер-админа»', (tester) async {
    _tall(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(_manager, [
          // Подпись = название первой роли (так пишет клиент 5д;
          // «Кассир» при role_ids роли клиники — устаревший ключ).
          _member(
            'a',
            'Старший кассир',
            roleIds: const <String>['c1__rsenior'],
          ),
          _member('b', roleCashier),
        ]),
        child: const MaterialApp(home: ClinicRolesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Старший кассир'), findsOneWidget);
    expect(find.text('Носителей: 1'), findsOneWidget);
    expect(find.text('на основе «$roleCashier»'), findsOneWidget);
    for (final r in kCadmirRoles) {
      expect(find.text(r), findsWidgets, reason: r);
    }
    // «Создать на основе…» — у каждой роли каталога, кроме супер-админа.
    expect(
      find.text('Создать на основе…'),
      findsNWidgets(kCadmirRoles.length - 1),
    );
    // Удаления роли нет — только архив.
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    expect(find.text('В архив'), findsOneWidget);
    expect(find.textContaining('Удалить'), findsNothing);
  });

  // Ревью 5д: основная роль клиники не разобралась (роли не загружены;
  // сотрудник другой клиники в списке владельца) — окно «Сменить роль» не
  // открывается, иначе «Сохранить» молча выбросил бы роль из role_ids.
  Future<void> openRoles(
    WidgetTester tester,
    AuthUser user,
    StaffMember s, {
    Future<List<ClinicRole>>? roles,
  }) async {
    _tall(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._overrides(user, [s]),
          if (roles != null) clinicRolesProvider.overrideWith((ref) => roles),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              // Экран «Сотрудники» держит роли клиники подписанными.
              builder: (context, ref, _) {
                ref.watch(clinicRolesProvider);
                return TextButton(
                  onPressed: () => changeStaffRoles(context, ref, s),
                  child: const Text('Открыть'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
  }

  testWidgets('«Сменить роль»: роли клиники не загружены — окно не '
      'открывается, роль не теряется', (tester) async {
    final s = StaffMember(
      uid: 'x',
      email: 'x@clinic.kg',
      fullName: 'Старший',
      role: 'Старший кассир',
      clinicId: 'c1',
      permissions: const <String>['payments.read', 'payments.create'],
      roleIds: const <String>['c1__rsenior', 'catalog:$roleCashier'],
    );
    // Роли ещё грузятся (Future не завершён).
    await openRoles(
      tester,
      _manager,
      s,
      roles: Completer<List<ClinicRole>>().future,
    );
    expect(find.text(rolesNotLoadedNote(s)), findsOneWidget);
    expect(find.text('Сохранить'), findsNothing);
    await tester.tap(find.text('Понятно'));
    await tester.pumpAndSettle();
  });

  testWidgets('«Сменить роль»: сотрудник другой клиники с ролью клиники у '
      'владельца платформы — окно не открывается', (tester) async {
    final owner = AuthUser(
      id: 'own',
      email: 'own@clinic.kg',
      fullName: 'Владелец',
      clinicId: 'c1',
      isSuperuser: true,
      isPlatformAdmin: true,
    );
    final s = StaffMember(
      uid: 'y',
      email: 'y@clinic.kg',
      fullName: 'Чужой',
      role: 'Роль Б',
      clinicId: 'c2',
      permissions: const <String>['patients.read'],
      roleIds: const <String>['c2__rb'],
    );
    await openRoles(tester, owner, s);
    expect(find.text(rolesNotLoadedNote(s)), findsOneWidget);
    expect(find.textContaining('этой клиники'), findsOneWidget);
    expect(find.text('Сохранить'), findsNothing);
  });

  testWidgets('«Сменить роль»: роли загружены — окно открыто, основная роль '
      'клиники выбрана', (tester) async {
    final s = StaffMember(
      uid: 'z',
      email: 'z@clinic.kg',
      fullName: 'Старший',
      role: 'Старший кассир',
      clinicId: 'c1',
      permissions: const <String>['payments.read', 'payments.create'],
      roleIds: const <String>['c1__rsenior'],
    );
    await openRoles(tester, _manager, s);
    expect(find.text(rolesNotLoadedNote(s)), findsNothing);
    expect(find.text('Сохранить'), findsOneWidget);
    expect(find.text('Старший кассир (роль клиники)'), findsWidgets);
  });

  testWidgets('управляющий: у супер-админа на плитке нет действий, у кассира '
      '— есть', (tester) async {
    _tall(tester);
    Widget tile(StaffMember s) => ProviderScope(
      overrides: _overrides(_manager, [s]),
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StaffTile(staff: s, isSelf: false),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      tile(_member('boss', roleSuperadmin, superuser: true)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuButton<String>), findsNothing);

    await tester.pumpWidget(tile(_member('cash', roleCashier)));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);
  });

  testWidgets('редактор роли у управляющего: «на основе Директора» — без '
      'кодов, которые он не выдаёт', (tester) async {
    _tall(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(_manager, const <StaffMember>[]),
        child: const MaterialApp(home: ClinicRolesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    // Кнопки «Создать на основе…» идут в порядке kCadmirRoles без супера.
    final i = kCadmirRoles
        .where((r) => !isSuperRole(r))
        .toList()
        .indexOf(roleDirector);
    await tester.ensureVisible(find.text('Создать на основе…').at(i));
    await tester.tap(find.text('Создать на основе…').at(i));
    await tester.pumpAndSettle();
    expect(find.text('Новая роль на основе «$roleDirector»'), findsOneWidget);
    // cash.adjust — у Директора есть, управляющему закрыт: галочка снята и
    // недоступна.
    final adjust = find.widgetWithText(
      CheckboxListTile,
      kPermissionLabels['cash.adjust']!,
    );
    expect(adjust, findsOneWidget);
    final cb = tester.widget<CheckboxListTile>(adjust);
    expect(cb.value, isFalse);
    expect(cb.onChanged, isNull);
    final pay = tester.widget<CheckboxListTile>(
      find.widgetWithText(
        CheckboxListTile,
        kPermissionLabels['payments.create']!,
      ),
    );
    expect(pay.value, isTrue);
    expect(pay.onChanged, isNotNull);
  });
}
