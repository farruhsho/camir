import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/clinic_roles.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_screen.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Решение владельца 07.12.2026: супер-админа заводит и повышает ТОЛЬКО
/// владелец платформы (docs/ibn_sina/PHASE5_TZ.md, раздел 0 и 4.0 п. 8;
/// docs/ibn_sina/PHASE5A.md).
///
/// ЗАЧЕМ. Запрет 5а «себе» закрывал запись в СВОЙ профиль, а не получение
/// прав: супер клиники обычным «Добавить сотрудника» (роль «Супер-админ»
/// была в выпадашке) заводил супера на второй адрес и им выдавал первому
/// явные коды утверждения. Граница — правила `staff` (тесты эмулятора,
/// блок «Решение владельца 07.12.2026» в test/rules/rules.test.js). Этот
/// файл держит две вещи, которых эмулятор не видит:
/// * строка роли в правилах — ровно [roleSuperadmin] (переименуй роль в
///   Dart — правила перестанут её узнавать, и закрытие молча откроется);
/// * клиент не предлагает того, что правила откажут: «Супер-админ» в
///   выпадашках — только владельцу платформы, и супер-флаг клиент пишет
///   только вместе с этой ролью.
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Текст оператора `allow` правил `staff`, начинающегося с [head], — до `;`.
/// Пусто — оператора нет (это проверяет тест «ветки найдены»: `expect` вне
/// теста не вызывают).
String _allow(String rules, String head) {
  final at = rules.indexOf(head);
  if (at < 0) return '';
  final end = rules.indexOf(';', at);
  return rules.substring(at, end);
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeStaffRepo extends Fake implements StaffRepository {
  final savedRoles = <String>[];

  /// Фаза 5д: смена роли идёт списком ролей ([StaffRepository.updateRoles]);
  /// записываем первую (её имя ложится в `role`).
  @override
  Future<void> updateRoles(
    String uid,
    List<RoleRef> roles, {
    String? reason,
  }) async {
    savedRoles.add(roles.isEmpty ? '' : roles.first.label);
  }
}

/// Владелец платформы (4EjN6S, SQOkmA в снимке прода).
const _owner = AuthUser(
  id: 'owner',
  email: 'owner@clinic.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  clinicId: 'c1',
  permissions: <String>['clinics.manage'],
);

/// Супер-админ клиники (ofT5Vf в снимке: супер, список пуст).
const _clinicSuper = AuthUser(
  id: 'super1',
  email: 'super1@clinic.kg',
  fullName: 'Супер клиники',
  isSuperuser: true,
  clinicId: 'c1',
);

StaffMember _member(
  String uid,
  String role, {
  required List<String> permissions,
  bool superuser = false,
}) => StaffMember.fromMap(<String, dynamic>{
  'uid': uid,
  'email': '$uid@clinic.kg',
  'full_name': 'Сотрудник $uid',
  'role': role,
  'clinic_id': 'c1',
  'is_superuser': superuser,
  'permissions': permissions,
});

List<Override> _overrides(AuthUser viewer, _FakeStaffRepo repo) => [
  authControllerProvider.overrideWith(() => _FakeAuth(viewer)),
  staffRepositoryProvider.overrideWithValue(repo),
  currentClinicProvider.overrideWith(
    (ref) => Stream<Clinic?>.value(
      Clinic(
        id: 'c1',
        name: 'Ибн Сина',
        type: 'hepatology',
        subtitle: 'Гепатология',
        modules: kAllModules.toSet(),
      ),
    ),
  ),
];

Widget _tile(AuthUser viewer, _FakeStaffRepo repo, StaffMember s) =>
    ProviderScope(
      overrides: _overrides(viewer, repo),
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StaffTile(staff: s, isSelf: false),
          ),
        ),
      ),
    );

/// Высокое окно: в выборе роли 13 ролей.
void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openRoleDialog(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Сменить роль'));
  await tester.pumpAndSettle();
}

VoidCallback? _saveButton(WidgetTester tester) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, 'Сохранить'))
    .onPressed;

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(ClinicScope.clear);

  final rules = _read(
    Platform.environment['CADMIR_RULES'] ?? 'firestore.rules',
  );
  // Ветки, которые решение меняет: создание и главная правка `staff`.
  final create = _allow(
    rules,
    'allow create: if (isPlatform()\n        || (isSuper()',
  );
  final update = _allow(
    rules,
    'allow update: if (isPlatform()\n        || (isSuper()',
  );

  group(
    'правила: супер клиники не ставит никому флаг и роль «Супер-админ»',
    () {
      test('ветки найдены (иначе проверки ниже ничего не проверяли бы)', () {
        expect(create, isNotEmpty, reason: 'нет allow create staff');
        expect(update, isNotEmpty, reason: 'нет главной allow update staff');
        expect(create, contains('createServiceKeysFree'));
        expect(update, contains('staffUpdCommon(uid)'));
      });

      test('владелец платформы — без условий решения (isPlatform() первым '
          'в «или»)', () {
        // Условия стоят внутри ветки супера: у владельца платформы их нет.
        // Если бы их вынесли за скобки, владелец не завёл бы супера и
        // второго супера «Ибн Сина» заводить стало бы некому.
        for (final branch in [create, update]) {
          // Скобка группы супера и парная ей.
          final open = branch.indexOf('|| (isSuper()') + 3;
          var depth = 0;
          var close = open;
          for (; close < branch.length; close++) {
            if (branch[close] == '(') depth++;
            if (branch[close] == ')' && --depth == 0) break;
          }
          final head = branch.substring(0, open - 3);
          final group = branch.substring(open, close + 1);
          final tail = branch.substring(close + 1);
          // До группы супера — только «isPlatform() ||».
          expect(
            head.replaceAll(RegExp(r'\s+'), ' ').trim(),
            endsWith('if (isPlatform()'),
          );
          expect(group, contains("'$roleSuperadmin'"));
          expect(group, contains("get('is_superuser', false) != true"));
          // После группы — ничего про флаг и роль: владельца они не держат.
          expect(tail, isNot(contains('is_superuser')));
          expect(tail, isNot(contains("'role'")));
        }
      });

      test(
        'создание: ни флага, ни роли «$roleSuperadmin» — каждое условием',
        () {
          expect(
            create,
            contains(
              "request.resource.data.get('is_superuser', false) != true",
            ),
          );
          expect(
            create,
            contains(
              "request.resource.data.get('role', '') != '$roleSuperadmin'",
            ),
          );
        },
      );

      test('правка: флаг и роль после записи — только если были до неё', () {
        final flat = update.replaceAll(RegExp(r'\s+'), ' ');
        expect(
          flat,
          contains(
            "(request.resource.data.get('is_superuser', false) != true "
            "|| resource.data.get('is_superuser', false) == true)",
          ),
        );
        expect(
          flat,
          contains(
            "(request.resource.data.get('role', '') != '$roleSuperadmin' "
            "|| resource.data.get('role', '') == '$roleSuperadmin')",
          ),
        );
      });

      test('каждая строка роли в ветках решения — ровно roleSuperadmin', () {
        // Опечатка или переименование роли в одном месте — и правило
        // сравнивало бы с ролью, которой клиент не пишет.
        final literals = <String>[
          for (final b in [create, update])
            for (final m in RegExp(
              r"get\('role', ''\) [!=]= '([^']*)'",
            ).allMatches(b))
              m.group(1)!,
        ];
        expect(literals, hasLength(3));
        expect(literals.toSet(), <String>{roleSuperadmin});
      });
    },
  );

  group('клиент предлагает только то, что правила примут', () {
    test('«Супер-админ» в выборе роли — только владельцу платформы', () {
      for (final lab in [true, false]) {
        final forSuper = roleChoicesFor(
          labWorkflowOn: lab,
          superadminAllowed: false,
        );
        expect(forSuper.keys, isNot(contains(roleSuperadmin)));
        // Остальные роли — как раньше: обычного сотрудника супер заводит.
        expect(forSuper.keys, contains(roleRegistrar));
        expect(forSuper.keys, contains(roleDirector));
        final forOwner = roleChoicesFor(
          labWorkflowOn: lab,
          superadminAllowed: true,
        );
        expect(forOwner.keys, contains(roleSuperadmin));
        expect(
          roleChoiceEnabled(roleSuperadmin, superadminAllowed: true),
          isTrue,
        );
      }
    });

    test('текущий «Супер-админ» чужого супера виден, но не выбирается; '
        'обычные роли — выбираются', () {
      final m = roleChoicesFor(
        labWorkflowOn: true,
        current: roleSuperadmin,
        superadminAllowed: false,
      );
      expect(m.keys, contains(roleSuperadmin));
      expect(
        roleChoiceEnabled(roleSuperadmin, superadminAllowed: false),
        isFalse,
      );
      for (final r in m.keys.where((r) => r != roleSuperadmin)) {
        expect(
          roleChoiceEnabled(r, superadminAllowed: false),
          isTrue,
          reason: r,
        );
      }
    });

    test(
      'каждая выбираемая суперу клиники роль даёт запись, которую правила '
      'примут: is_superuser = isSuperRole(role) — false, роль — не «$roleSuperadmin»',
      () {
        // Запись клиента: createStaff и inviteStaff пишут флаг ровно из роли.
        final src = _read('lib/features/staff/data/staff_repository.dart');
        expect(src, contains('final isSuper = isSuperRole(role);'));
        expect(src, contains("'is_superuser': isSuper,"));
        // Фаза 5д: смена роли (updateRole → updateRoles) пишет флаг через
        // roleAssignmentFields — супер ровно при единственной роли
        // «Супер-админ» каталога (её правила проверяют как раньше).
        final roles = _read('lib/features/staff/domain/clinic_roles.dart');
        expect(roles, contains("'is_superuser': superuser,"));
        expect(
          roles,
          contains(
            'final superuser = roles.length == 1 && roles.single.isSuper;',
          ),
        );
        expect(
          RegExp("'is_superuser':").allMatches(roles).length,
          1,
          reason: 'новая запись супер-флага в staff — проверь её против правил',
        );
        // Фаза 5в: вторая запись в репозитории — приглашение письмом
        // (inviteStaff), тем же флагом из роли и из той же выпадашки.
        expect(
          RegExp("'is_superuser':").allMatches(src).length,
          2,
          reason: 'новая запись супер-флага в staff — проверь её против правил',
        );
        expect(
          RegExp("'is_superuser': isSuper,").allMatches(src).length,
          2,
          reason: 'createStaff и inviteStaff — флаг ровно из роли',
        );
        final offered = roleChoicesFor(
          labWorkflowOn: true,
          current: roleSuperadmin,
          superadminAllowed: false,
        ).keys.where((r) => roleChoiceEnabled(r, superadminAllowed: false));
        for (final r in offered) {
          // Условия веток супера в правилах для записи с этой ролью.
          expect(isSuperRole(r), isFalse, reason: r);
          expect(r, isNot(roleSuperadmin));
        }
      },
    );

    test('каждый вызов roleChoicesFor в lib решает про «Супер-админ» явно', () {
      // Умолчание `superadminAllowed: true` оставлено для старых тестов;
      // вызов без аргумента в lib снова предложил бы суперу клиники роль,
      // которой правила откажут.
      var calls = 0;
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final src = _read(f.path);
        for (final m in RegExp(r'roleChoicesFor\(').allMatches(src)) {
          final before = src.substring(0, m.start);
          if (before.endsWith('Map<String, String> ')) continue; // объявление
          var depth = 0;
          var i = m.end - 1;
          for (; i < src.length; i++) {
            if (src[i] == '(') depth++;
            if (src[i] == ')' && --depth == 0) break;
          }
          calls++;
          expect(
            src.substring(m.start, i),
            contains('superadminAllowed:'),
            reason: '${f.path}: roleChoicesFor без superadminAllowed',
          );
        }
      }
      expect(calls, greaterThanOrEqualTo(2), reason: 'вызовы не найдены');
    });
  });

  group('экран: супер клиники', () {
    testWidgets('«Добавить сотрудника»: «Супер-админ» нет, сказано почему; у '
        'владельца — есть', (tester) async {
      _tallView(tester);
      for (final (viewer, offered) in [(_clinicSuper, false), (_owner, true)]) {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              ..._overrides(viewer, _FakeStaffRepo()),
              staffListProvider.overrideWith((ref) async => <StaffMember>[]),
            ],
            child: const MaterialApp(home: StaffScreen()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Добавить'));
        await tester.pumpAndSettle();
        expect(find.text('Новый сотрудник'), findsOneWidget);
        expect(
          find.text(kSuperadminByOwnerNote),
          offered ? findsNothing : findsOneWidget,
        );
        await tester.tap(find.byType(DropdownButtonFormField<String>).last);
        await tester.pumpAndSettle();
        expect(find.text(roleRegistrar), findsWidgets);
        expect(
          find.text(roleSuperadmin),
          offered ? findsWidgets : findsNothing,
          reason: viewer.id,
        );
      }
    });

    testWidgets('чужой супер: роль видна, «Сохранить» закрыта, пока не '
        'выбрана обычная; понизить — можно', (tester) async {
      _tallView(tester);
      final repo = _FakeStaffRepo();
      // ofT5Vf из снимка: супер, список прав пуст.
      final other = _member(
        'ofT5Vf',
        roleSuperadmin,
        permissions: const <String>[],
        superuser: true,
      );
      await tester.pumpWidget(_tile(_clinicSuper, repo, other));
      await tester.pumpAndSettle();
      await _openRoleDialog(tester);
      // Текущее значение в выпадашке окна (на плитке за окном — ещё бейдж).
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(roleSuperadmin),
        ),
        findsOneWidget,
      );
      expect(find.text(kSuperadminByOwnerNote), findsOneWidget);
      expect(_saveButton(tester), isNull);
      // Выбрать «Супер-админ» заново нельзя: пункт закрыт.
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(roleSuperadmin).last, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(_saveButton(tester), isNull);
      // Понизить до обычной роли — как раньше.
      if (find.text(roleRegistrar).evaluate().isEmpty) {
        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(roleRegistrar).last);
      await tester.pumpAndSettle();
      expect(_saveButton(tester), isNotNull);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(
        find.text('Смена роли снимет полный доступ супер-админа.'),
        findsOneWidget,
      );
      // Ревью 07.12: понижение другого супера для супера клиники — дверь в
      // одну сторону (вернуть флаг и роль правила ему не дадут). Окно
      // говорило только «снимет полный доступ» — без того, что вернуть
      // сможет лишь владелец платформы.
      expect(
        find.text(
          'Вернуть роль «Супер-админ» сможет только владелец платформы.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Сменить роль').last);
      await tester.pumpAndSettle();
      expect(repo.savedRoles, <String>[roleRegistrar]);
    });

    testWidgets('обычный сотрудник: «Супер-админ» в выборе роли нет', (
      tester,
    ) async {
      _tallView(tester);
      final rec = _member(
        'Rr71jv',
        roleReception,
        permissions: permissionsForRole(roleReception),
      );
      await tester.pumpWidget(_tile(_clinicSuper, _FakeStaffRepo(), rec));
      await tester.pumpAndSettle();
      await _openRoleDialog(tester);
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      expect(find.text(roleCashier), findsWidgets);
      expect(find.text(roleSuperadmin), findsNothing);
    });

    testWidgets('владелец платформы: «Супер-админ» выбирается, «Сохранить» '
        'открыта', (tester) async {
      _tallView(tester);
      final repo = _FakeStaffRepo();
      final rec = _member(
        'Rr71jv',
        roleReception,
        permissions: permissionsForRole(roleReception),
      );
      await tester.pumpWidget(_tile(_owner, repo, rec));
      await tester.pumpAndSettle();
      await _openRoleDialog(tester);
      expect(find.text(kSuperadminByOwnerNote), findsNothing);
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(roleSuperadmin).last);
      await tester.pumpAndSettle();
      expect(_saveButton(tester), isNotNull);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сменить роль').last);
      await tester.pumpAndSettle();
      expect(repo.savedRoles, <String>[roleSuperadmin]);
    });
  });
}
