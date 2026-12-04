import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Право «Утверждение референсных значений (норм)» в «Сотрудниках».
///
/// Две вещи. У клиники без «Лабораторного процесса» («Цадмир (основная)»)
/// галочки нет — экран «Права» выглядит как раньше. И супер-админу больше
/// не обещают «полный доступ» без оговорки: это право флагом не даётся,
/// и фраза «независимо от этих прав» была бы неправдой.
void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(() => ClinicScope.current = null);

  const head = StaffMember(
    uid: 'u1',
    email: 'head@clinic.kg',
    fullName: 'Иванова Анна',
    role: roleLabHead,
    clinicId: 'c1',
    permissions: <String>['analyses.read', 'lab.refs.approve'],
  );
  const superAdmin = StaffMember(
    uid: 'u2',
    email: 'admin@clinic.kg',
    fullName: 'Админ',
    role: roleSuperadmin,
    clinicId: 'c1',
    isSuperuser: true,
  );

  group('hiddenStaffPermissions — модуль «Лабораторный процесс»', () {
    test('модуль выключен (или клиника неизвестна) — галочек нет', () {
      // Фаза 3: и проверки/утверждения результатов — у «Цадмир» статусов
      // нет, экран «Права» выглядит как раньше.
      expect(hiddenStaffPermissions(head, kkmOn: true, labWorkflowOn: false), {
        'lab.refs.approve',
        'analyses.verify',
        'analyses.approve',
      });
    });

    test('модуль включён — галочка есть', () {
      expect(
        hiddenStaffPermissions(head, kkmOn: true, labWorkflowOn: true),
        isEmpty,
      );
    });

    test('прежний вызов (только ККМ) — ничего сверх прежнего', () {
      expect(hiddenStaffPermissions(head, kkmOn: true), isEmpty);
    });

    test('сотрудник другой клиники — модули её неизвестны, не скрываем', () {
      ClinicScope.current = 'c2';
      expect(
        hiddenStaffPermissions(head, kkmOn: false, labWorkflowOn: false),
        isEmpty,
      );
    });
  });

  group('оговорка у супер-админа', () {
    test('права скрыты (модуля нет) — прежняя фраза', () {
      expect(
        superuserPermissionsNote(hidden: kLabWorkflowPermissions),
        'Супер-админ имеет полный доступ независимо от этих прав.',
      );
    });

    test('права видны — «КРОМЕ» с названиями прав и как их получить', () {
      final note = superuserPermissionsNote();
      expect(note, contains('КРОМЕ «Утверждение референсных значений (норм)»'));
      expect(note, contains('«Проверка результатов анализов»'));
      expect(note, contains('«Утверждение результатов анализов»'));
      expect(note, contains('они не даются флагом'));
      expect(note, contains('Заведующий лабораторией'));
    });

    Future<void> open(
      WidgetTester tester,
      StaffMember s,
      Set<String> hidden,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStaffDetail(
                  context,
                  s,
                  isSelf: false,
                  hiddenPermissions: hidden,
                ),
                child: const Text('открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть'));
      await tester.pumpAndSettle();
    }

    testWidgets('карточка: «полный доступ, кроме утверждения норм»', (
      tester,
    ) async {
      await open(tester, superAdmin, const <String>{});
      expect(
        find.textContaining(
          'Полный доступ (супер-админ); кроме: Утверждение референсных '
          'значений (норм), Проверка результатов анализов, Утверждение '
          'результатов анализов — только явным правом',
        ),
        findsOneWidget,
      );
    });

    testWidgets('карточка без модуля — как раньше', (tester) async {
      await open(tester, superAdmin, kLabWorkflowPermissions);
      expect(find.text('Полный доступ (супер-админ)'), findsOneWidget);
    });

    testWidgets('супер-админ с явным правом — «явно выдано»', (tester) async {
      const withCode = StaffMember(
        uid: 'u3',
        email: 'a3@clinic.kg',
        fullName: 'Админ с правом',
        role: roleSuperadmin,
        clinicId: 'c1',
        isSuperuser: true,
        permissions: <String>[
          'lab.refs.approve',
          'analyses.verify',
          'analyses.approve',
        ],
      );
      await open(tester, withCode, const <String>{});
      expect(
        find.textContaining(
          'явно выдано: Утверждение референсных значений (норм)',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('кроме'), findsNothing);
    });

    testWidgets('заведующий — право в списке прав по подписи', (tester) async {
      await open(tester, head, const <String>{});
      expect(
        find.textContaining('Утверждение референсных значений (норм)'),
        findsOneWidget,
      );
    });
  });

  test('роль «Заведующий лабораторией» — в выпадашке ролей', () {
    expect(kRoleChoices.keys, contains(roleLabHead));
    // Порядок — как kCadmirRoles: после лаборанта.
    final keys = kRoleChoices.keys.toList();
    expect(keys.indexOf(roleLabHead), keys.indexOf(roleLabTech) + 1);
  });
}
