import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/clinic_roles.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/domain/staff_rights.dart';
import 'package:cadmir/features/staff/presentation/staff_screen.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Подэтап 5а, клиент: кнопки и экран «Сотрудники» по правам ИЗ ПРОФИЛЯ
/// (docs/ibn_sina/PHASE5_TZ.md, 5.1 и 5.3 в части 5а).
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Репозиторий сотрудников: записывает, что пытались сохранить.
class _FakeStaffRepo extends Fake implements StaffRepository {
  final savedPermissions = <List<String>>[];
  final savedRoles = <String>[];

  final savedReasons = <String?>[];

  @override
  Future<void> updatePermissions(
    String uid,
    List<String> permissions, {
    String? reason,
  }) async {
    savedPermissions.add(permissions);
    savedReasons.add(reason);
  }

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

const _owner = AuthUser(
  id: 'owner',
  email: 'owner@clinic.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  clinicId: 'c1',
  permissions: <String>['clinics.manage'],
);

Widget _app(_FakeStaffRepo repo, StaffMember staff) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_owner)),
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

/// Рецепшен OM22rc №2 из снимка прода: 18 из 29 кодов роли.
const List<String> _receptionCut = <String>[
  'patients.read',
  'patients.create',
  'patients.update',
  'visits.create',
  'visits.read',
  'visits.update',
  'analyses.read',
  'analyses.write',
  'fibroscan.read',
  'fibroscan.write',
  'payments.read',
  'payments.create',
  'payments.refund',
  'services.read',
  'services.manage',
  'audit.read',
  'catalog.manage',
  'kkm.manage',
];

StaffMember _member(
  String role,
  List<String>? permissions, {
  bool superuser = false,
  bool platform = false,
}) => StaffMember.fromMap(<String, dynamic>{
  'uid': 's1',
  'email': 's1@clinic.kg',
  'full_name': 'Сотрудник Один',
  'role': role,
  'clinic_id': 'c1',
  'is_superuser': superuser,
  'is_platform_admin': platform,
  'permissions': ?permissions,
});

/// Высокое окно: в редакторе прав 41 галочка, в выборе роли — 15 ролей;
/// в стандартных 800×600 нижние вне экрана и нажатие «промахивается».
void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

AuthUser _user(String id, List<String> perms) =>
    AuthUser(id: id, email: '$id@c.kg', fullName: id, permissions: perms);

/// Код [src] без строк-комментариев (`//`, `///`), где соседние строковые
/// литералы `'…' '…'` (и через перевод строки) склеены в одну фразу — как
/// её увидит человек на экране.
String _uiStrings(String src) => src
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n')
    .replaceAll(RegExp(r"'\s+'"), '');

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(ClinicScope.clear);

  group('анализы «Цадмир»: действия по правам для всех клиник (5.1)', () {
    // Запись без статуса — все записи «Цадмир» (модуль выключен).
    final legacy = AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'c1',
      'full_name': 'Иванов',
      'birth_year': 1970,
      'analysis_type': 'АЛТ',
      'result': '42',
      'date': '2026-12-01',
    });

    test('без analyses.write — нет «Изменить» / «Погасить» / «Привязать»', () {
      // До 5а здесь кнопки видел каждый, кто открыл экран: права клиента
      // шли из РОЛИ и могли разойтись с базой. Теперь права — из базы, и
      // кнопка, которой правила откажут, — дефект.
      for (final role in [roleDoctor, roleDirector]) {
        final u = _user(role, permissionsForRole(role));
        expect(canEdit(legacy, u, labWorkflow: false), isFalse, reason: role);
        expect(canVoid(legacy, u, labWorkflow: false), isFalse, reason: role);
        expect(
          canLinkToCard(legacy, u, labWorkflow: false),
          isFalse,
          reason: role,
        );
      }
    });

    test('Врач с «Анализы: ввод результатов» галочкой — кнопки есть', () {
      final u = _user('doc', [
        ...permissionsForRole(roleDoctor),
        'analyses.write',
      ]);
      expect(canEdit(legacy, u, labWorkflow: false), isTrue);
      expect(canVoid(legacy, u, labWorkflow: false), isTrue);
      expect(canLinkToCard(legacy, u, labWorkflow: false), isTrue);
    });

    test('Ресепшен «Цадмир» (Rr71jv) — как раньше', () {
      final u = _user('rec', permissionsForRole(roleReception));
      expect(canEdit(legacy, u, labWorkflow: false), isTrue);
      expect(canVoid(legacy, u, labWorkflow: false), isTrue);
    });
  });

  group('тексты, которые после 5а стали бы ложью', () {
    test('подсказка у явного права не обещает «экран пока не откроет»', () {
      // Раньше: «Галочка у сотрудника другой роли экран пока не откроет —
      // назначьте роль». С 5а экран открывается по галочке.
      expect(kExplicitPermissionHint, isNot(contains('пока не откроет')));
      expect(
        kExplicitPermissionHint,
        contains('флаг супер-админа его не даёт'),
      );
      // Оговорка у супер-админа: прежний хвост «экран пока не откроет —
      // назначьте роль» был неправдой и для самого супер-админа (вход
      // стирал ему галочку). Теперь — кто её ставит.
      final note = superuserPermissionsNote();
      expect(note, isNot(contains('пока не откроет')));
      expect(note, isNot(contains('назначьте роль')));
      expect(
        note,
        contains('её ставит другой супер-админ или владелец платформы'),
      );
      expect(note, contains('они не даются флагом супер-админа'));
      expect(note, contains('действуют только по галочке'));
    });

    test('ни один текст в lib не отправляет к убранной кнопке «Привести '
        'права к ролям»', () {
      // Кнопку убрали (5.3), а отказ правил в проверке/утверждении анализа
      // (`resultStepDeniedText`) ещё отправлял к ней супер-админа. На
      // вкладке, которую после выкатки не перезагрузили, кнопка есть, и
      // её нажатие стирает у всех сотрудников клиники права сверх роли —
      // ровно то, что «Что сделать ПОСЛЕ выкатки», шаг 2, запрещает.
      // Сторож, а не внимательность: текст на экране, который стал ложью,
      // ищется сам. Комментарии кнопку называют намеренно — как историю.
      const phrase = 'Привести права к ролям';
      // Сам сторож: литерал, разбитый на два, находится; комментарий — нет.
      expect(
        _uiStrings(
          "  // «$phrase» — так было до 5а\n"
          "  const t = 'нажмёт «Привести права '\n"
          "      'к ролям» в разделе';\n",
        ),
        contains(phrase),
      );
      expect(
        _uiStrings('  /// «$phrase»\n  // «$phrase»\n'),
        isNot(contains(phrase)),
      );

      final files = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      expect(files.length, greaterThan(100), reason: 'lib не прочитан');
      final offenders = [
        for (final f in files)
          if (_uiStrings(f.readAsStringSync()).contains(phrase)) f.path,
      ];
      expect(offenders, isEmpty);
    });
  });

  group('редактор «Права» сохраняет коды вне мастер-списка (5.3)', () {
    testWidgets('clinics.manage и незнакомый код не стираются при '
        'сохранении', (tester) async {
      _tallView(tester);
      final repo = _FakeStaffRepo();
      final s = _member(roleCashier, <String>[
        'clinics.manage',
        'payments.read',
        'legacy.code',
      ]);
      await tester.pumpWidget(_app(repo, s));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Права'));
      await tester.pumpAndSettle();
      // Добавим одно право галочкой — сохранённые чужие коды не должны
      // пострадать.
      await tester.tap(find.text('Касса: возвраты'));
      await tester.pump();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.savedPermissions, hasLength(1));
      expect(repo.savedPermissions.single.toSet(), <String>{
        'payments.read',
        'payments.refund',
        'clinics.manage',
        'legacy.code',
      });
    });
  });

  group('плитка: индивидуальные права к роли (5.3)', () {
    testWidgets('OM22rc №2 из снимка: «−11 к роли „Ресепшен“»', (tester) async {
      await tester.pumpWidget(
        _app(_FakeStaffRepo(), _member(roleReception, _receptionCut)),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('индивидуальные права: −11 к роли „Ресепшен“'),
        findsOneWidget,
      );
    });

    testWidgets('+2 / −1 к роли „Кассир“', (tester) async {
      final perms = [
        ...permissionsForRole(roleCashier).where((c) => c != 'kkm.manage'),
        'payments.discount',
        'reports.view',
      ];
      await tester.pumpWidget(
        _app(_FakeStaffRepo(), _member(roleCashier, perms)),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('индивидуальные права: +2 / −1 к роли „Кассир“'),
        findsOneWidget,
      );
    });

    testWidgets('права = роль — строки нет', (tester) async {
      await tester.pumpWidget(
        _app(
          _FakeStaffRepo(),
          _member(
            roleReception,
            permissionsForRole(roleReception).reversed.toList(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('индивидуальные права'), findsNothing);
    });

    testWidgets('владелец: clinics.manage по флагу — не «индивидуальное»', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          _FakeStaffRepo(),
          _member(
            roleSuperadmin,
            const <String>['clinics.manage'],
            superuser: true,
            platform: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('индивидуальные права'), findsNothing);
    });

    // Супер-флаг даёт всё, кроме явных кодов утверждения: обычные коды в
    // списке супера ничего не меняют. Ревью живой выкатки: отключённый
    // владелец rdqeee (снимок прода, 21 старый обычный код) показывался в
    // «Сотрудниках» как «индивидуальные права: +21 к роли „Супер-админ“» —
    // плитка говорила об отличиях, которые ничего не дают.
    testWidgets('супер с обычными кодами (rdqeee из снимка) — строки нет', (
      tester,
    ) async {
      const rdqeee = <String>[
        'patients.read', 'patients.create', 'patients.update', //
        'visits.create', 'visits.read', 'visits.update', 'dashboard.view',
        'inventory.read', 'inventory.manage', 'inventory.write_off',
        'analyses.read', 'analyses.write', 'fibroscan.read',
        'fibroscan.write', 'payments.read', 'payments.create',
        'payments.refund', 'services.read', 'services.manage', 'audit.read',
        'catalog.manage',
      ];
      final m = _member(
        roleSuperadmin,
        rdqeee,
        superuser: true,
        platform: true,
      );
      expect(individualRightsLine(m), isNull);
      await tester.pumpWidget(_app(_FakeStaffRepo(), m));
      await tester.pumpAndSettle();
      expect(find.textContaining('индивидуальные права'), findsNothing);
    });

    testWidgets('супер с явным кодом утверждения — «+1 к роли „Супер-админ“»', (
      tester,
    ) async {
      // Явный код флаг НЕ даёт — его отличие от роли и есть индивидуальное
      // право. Обычный код рядом с ним в счёт не идёт.
      final m = _member(roleSuperadmin, const <String>[
        'payments.refund',
        kAnalysesApprovePermission,
      ], superuser: true);
      expect(
        individualRightsLine(m),
        'индивидуальные права: +1 к роли „Супер-админ“',
      );
      await tester.pumpWidget(_app(_FakeStaffRepo(), m));
      await tester.pumpAndSettle();
      expect(
        find.text('индивидуальные права: +1 к роли „Супер-админ“'),
        findsOneWidget,
      );
    });

    testWidgets('поля permissions нет — «права не записаны — назначьте роль»', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(_FakeStaffRepo(), _member(roleCashier, null)),
      );
      await tester.pumpAndSettle();
      expect(find.text('права не записаны — назначьте роль'), findsOneWidget);
    });
  });

  group('экран «Сотрудники»: массового «Привести права к ролям» нет (5.3)', () {
    // До 5а здесь висела плашка «у N сотрудников права в базе расходятся
    // с ролью … правила откажут, хотя кнопки видны» с кнопкой «Привести
    // права к ролям», которая молча стирала все отличия разом. С 5а
    // кнопки и правила читают один список, а отличие — настройка (решение
    // владельца 1): оно видно на плитке у человека.
    testWidgets('OM22rc №2 и Ресепшен как в роли: плашки нет, отличие — на '
        'плитке', (tester) async {
      _tallView(tester);
      final cut = StaffMember.fromMap(<String, dynamic>{
        'uid': 'om22rc',
        'email': 'r2@clinic.kg',
        'full_name': 'Ресепшен два',
        'role': roleReception,
        'clinic_id': 'c1',
        'disabled': true,
        'permissions': _receptionCut,
      });
      final full = StaffMember.fromMap(<String, dynamic>{
        'uid': 'rr71jv',
        'email': 'r1@clinic.kg',
        'full_name': 'Ресепшен один',
        'role': roleReception,
        'clinic_id': 'c1',
        'permissions': permissionsForRole(roleReception),
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_owner)),
            staffRepositoryProvider.overrideWithValue(_FakeStaffRepo()),
            staffListProvider.overrideWith((ref) async => [cut, full]),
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
          child: const MaterialApp(home: StaffScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ресепшен один'), findsOneWidget);
      expect(find.text('Привести права к ролям'), findsNothing);
      expect(find.textContaining('расходятся с ролью'), findsNothing);
      expect(
        find.text('индивидуальные права: −11 к роли „Ресепшен“'),
        findsOneWidget,
      );
    });
  });

  group('окно смены роли: «+X / −Y» перед записью (5.3)', () {
    Future<void> pickRole(WidgetTester tester, String role) async {
      _tallView(tester);
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сменить роль'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(role).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
    }

    testWidgets('Ресепшен → Кассир: что снимется, без записи до '
        'подтверждения', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleReception, permissionsForRole(roleReception))),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleCashier);
      // Кассиру из 29 кодов Ресепшена остаётся 9 — 20 снимется, ничего
      // не добавится.
      expect(find.textContaining('+0 / −20'), findsOneWidget);
      expect(find.textContaining('Снимется (20)'), findsOneWidget);
      expect(repo.savedRoles, isEmpty);
      await tester.tap(find.text('Сменить роль').last);
      await tester.pumpAndSettle();
      expect(repo.savedRoles, <String>[roleCashier]);
    });

    testWidgets('отмена в окне — роль не меняется', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleReception, permissionsForRole(roleReception))),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleCashier);
      await tester.tap(find.text('Отмена').last);
      await tester.pumpAndSettle();
      expect(repo.savedRoles, isEmpty);
    });

    testWidgets('супер-админ → Кассир: «снимет полный доступ»', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleSuperadmin, const <String>[], superuser: true)),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleCashier);
      expect(
        find.text('Смена роли снимет полный доступ супер-админа.'),
        findsOneWidget,
      );
    });

    testWidgets('Кассир → Супер-админ: «даст полный доступ»', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleCashier, permissionsForRole(roleCashier))),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleSuperadmin);
      expect(
        find.text('Смена роли даст полный доступ супер-админа.'),
        findsOneWidget,
      );
    });

    // Ревью 5а: окно сравнивало СОХРАНЁННЫЕ списки и не видело супер-флага.
    // Rr71jv («Ресепшен», 29 кодов) → «Супер-админ» показывал «+0 / −28» и
    // 28 кодов «Снимется», хотя получает полный доступ; ofT5Vf (супер,
    // список пуст) → «Регистратор» — «+11 / −0», хотя теряет полный доступ.
    // Числа — что сотрудник СМОЖЕТ делать до и после (effectivePermissions).
    testWidgets('Rr71jv: Ресепшен → Супер-админ — строка супера первой, '
        '«+9 / −0», ничего не «снимется»', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleReception, permissionsForRole(roleReception))),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleSuperadmin);
      final superLine = find.text(
        'Смена роли даст полный доступ супер-админа.',
      );
      final summary = find.textContaining('«Ресепшен» → «Супер-админ»');
      expect(superLine, findsOneWidget);
      expect(summary, findsOneWidget);
      expect(
        tester.getTopLeft(superLine).dy,
        lessThan(tester.getTopLeft(summary).dy),
        reason: 'строка о супер-флаге — первой',
      );
      // Фаза 5д: +2 — staff.manage и settings.manage, супер держит их флагом.
      expect(find.textContaining('+9 / −0'), findsOneWidget);
      expect(find.textContaining('Добавится (9)'), findsOneWidget);
      expect(find.textContaining('Снимется'), findsNothing);
    });

    testWidgets('ofT5Vf: Супер-админ (список пуст) → Регистратор — строка '
        'супера первой, «+0 / −27»', (tester) async {
      final repo = _FakeStaffRepo();
      await tester.pumpWidget(
        _app(repo, _member(roleSuperadmin, const <String>[], superuser: true)),
      );
      await tester.pumpAndSettle();
      await pickRole(tester, roleRegistrar);
      final superLine = find.text(
        'Смена роли снимет полный доступ супер-админа.',
      );
      final summary = find.textContaining('«Супер-админ» → «Регистратор»');
      expect(superLine, findsOneWidget);
      expect(
        tester.getTopLeft(superLine).dy,
        lessThan(tester.getTopLeft(summary).dy),
      );
      expect(find.textContaining('+0 / −27'), findsOneWidget);
      expect(find.textContaining('Снимется (27)'), findsOneWidget);
      expect(find.textContaining('Добавится'), findsNothing);
      // Смотрит владелец платформы: вернуть роль он может сам — строки «вернуть
      // сможет только владелец» у него нет (у супера клиники она есть —
      // test/p5a_super_by_owner_test.dart).
      expect(find.textContaining('Вернуть роль'), findsNothing);
      await tester.tap(find.text('Сменить роль').last);
      await tester.pumpAndSettle();
      expect(repo.savedRoles, <String>[roleRegistrar]);
    });
  });

  group(
    'roleChangePreview: что сотрудник сможет делать, с учётом супер-флага',
    () {
      // Числа считаются по мастер-списку (41 код с фазы 5д: + staff.manage
      // и settings.manage): у супер-админа действуют все, кроме трёх явных
      // кодов утверждения (38); у Ресепшен — 29 по каталогу, у
      // Регистратора — 11.
      test(
        'фикстура каталога: 41 / 3 явных / Ресепшен 29 / Регистратор 11',
        () {
          expect(kAssignablePermissions, hasLength(41));
          expect(kExplicitOnlyPermissions, hasLength(3));
          expect(permissionsForRole(roleReception), hasLength(29));
          expect(permissionsForRole(roleRegistrar), hasLength(11));
          expect(
            effectivePermissions(const <String>[], superuser: true),
            hasLength(38),
          );
        },
      );

      test('Rr71jv → Супер-админ: +9 / −0 (у «Цадмир» без ККМ и '
          '«Лабораторного процесса» — тоже +9 / −0)', () {
        final rr = _member(roleReception, permissionsForRole(roleReception));
        final p = roleChangePreview(rr, roleSuperadmin);
        expect(p.superChange, isTrue);
        expect(p.diff.full, '+9 / −0');
        expect(p.diff.added.toSet(), <String>{
          'staff.manage',
          'settings.manage',
          'dashboard.view',
          'encounters.write',
          'finance.view',
          'finance.export',
          'cash.adjust',
          'cash.override',
          'payroll.manage',
        });
        // «Цадмир (основная)»: ККМ и «Лабораторный процесс» выключены —
        // их коды скрыты (hiddenStaffPermissions).
        final tsadmir = roleChangePreview(
          rr,
          roleSuperadmin,
          hidden: <String>{'kkm.manage', ...kLabWorkflowPermissions},
        );
        expect(tsadmir.diff.full, '+9 / −0');
      });

      test('ofT5Vf (супер, список пуст) → Регистратор: +0 / −27', () {
        final of = _member(roleSuperadmin, const <String>[], superuser: true);
        final p = roleChangePreview(of, roleRegistrar);
        expect(p.superChange, isFalse);
        expect(p.diff.full, '+0 / −27');
        expect(p.diff.removed, isNot(contains('patients.read')));
        expect(p.diff.removed, contains('payments.create'));
        expect(p.diff.removed, isNot(contains(kAnalysesApprovePermission)));
      });

      test('супер с явным кодом → супер (пересохранение): снимется только '
          'явный код; обычные роли — как раньше', () {
        final s = _member(roleSuperadmin, const <String>[
          kAnalysesApprovePermission,
        ], superuser: true);
        final p = roleChangePreview(s, roleSuperadmin);
        expect(p.superChange, isNull);
        expect(p.diff.full, '+0 / −1');
        expect(p.diff.removed, <String>[kAnalysesApprovePermission]);
        // Без супер-флага с обеих сторон — прежнее сравнение списков.
        final rec = _member(roleReception, permissionsForRole(roleReception));
        expect(roleChangePreview(rec, roleCashier).diff.full, '+0 / −20');
      });
    },
  );
}
