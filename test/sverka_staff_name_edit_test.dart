import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_card_extras.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сверка 09.12.2026, §2 п. 5 и §3: администратор правит ФИО и должность
/// ДРУГОГО сотрудника из приложения. Правила это уже разрешали (главная
/// ветка `staff` и ветка `staff.manage`, тесты в rules.test.js: «супер
/// клиники правит ДРУГОГО супера как раньше: ФИО и должность…»,
/// «переименовать заведующего с analyses.approve — да…»), интерфейса не было.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _Repo extends Fake implements StaffRepository {
  final calls = <({String uid, String fullName, String? position})>[];

  @override
  Future<bool> updateNameAndPosition(
    String uid, {
    required String fullName,
    String? position,
  }) async {
    calls.add((uid: uid, fullName: fullName, position: position));
    return true;
  }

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

Widget _app(_Repo repo, StaffMember staff, {bool isSelf = false}) =>
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_super)),
        staffRepositoryProvider.overrideWithValue(repo),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(
            Clinic(
              id: 'c1',
              name: 'Клиника',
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
            child: StaffTile(staff: staff, isSelf: isSelf),
          ),
        ),
      ),
    );

StaffMember _m({String? position}) => StaffMember.fromMap(<String, dynamic>{
  'uid': 's1',
  'email': 's1@clinic.kg',
  'full_name': 'Лаборант Тестовый',
  'role': 'Лаборант',
  'clinic_id': 'c1',
  'position': ?position,
  'permissions': <String>['analyses.read'],
});

void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert));
  await tester.pumpAndSettle();
  await tester.tap(find.text(kEditStaffNameAction));
  await tester.pumpAndSettle();
}

void main() {
  group('окно «ФИО и должность…»', () {
    testWidgets(
      'поля заполнены текущими значениями; сохранение — в репозиторий',
      (tester) async {
        _tall(tester);
        final repo = _Repo();
        await tester.pumpWidget(_app(repo, _m(position: 'Лаборант')));
        await tester.pumpAndSettle();
        await _openDialog(tester);
        final nameField = find.byKey(const ValueKey('staff_edit_full_name'));
        final posField = find.byKey(const ValueKey('staff_edit_position'));
        expect(
          tester.widget<TextField>(nameField).controller!.text,
          'Лаборант Тестовый',
        );
        expect(tester.widget<TextField>(posField).controller!.text, 'Лаборант');
        await tester.enterText(nameField, '  Лаборант Исправленный  ');
        await tester.enterText(posField, ' Врач-лаборант ');
        await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
        await tester.pumpAndSettle();
        expect(repo.calls, hasLength(1));
        expect(repo.calls.single.uid, 's1');
        // Обрезку делает репозиторий; окно передаёт введённое.
        expect(repo.calls.single.fullName.trim(), 'Лаборант Исправленный');
        expect(repo.calls.single.position?.trim(), 'Врач-лаборант');
        expect(find.text('ФИО и должность сохранены'), findsOneWidget);
      },
    );

    testWidgets('пустое ФИО — ошибка в окне, записи нет', (tester) async {
      _tall(tester);
      final repo = _Repo();
      await tester.pumpWidget(_app(repo, _m()));
      await tester.pumpAndSettle();
      await _openDialog(tester);
      await tester.enterText(
        find.byKey(const ValueKey('staff_edit_full_name')),
        '   ',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Укажите ФИО сотрудника.'), findsOneWidget);
      expect(repo.calls, isEmpty);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(repo.calls, isEmpty);
    });

    testWidgets('у своей плитки пункта нет (меню скрыто)', (tester) async {
      _tall(tester);
      await tester.pumpWidget(_app(_Repo(), _m(), isSelf: true));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.more_vert), findsNothing);
      expect(find.text(kEditStaffNameAction), findsNothing);
    });
  });

  group('staffNameProblem', () {
    test('ФИО обязательно и с пределом; должность — с пределом', () {
      expect(staffNameProblem('Иван Иванов', null), isNull);
      expect(staffNameProblem('Иван Иванов', ''), isNull);
      expect(staffNameProblem('  ', 'врач'), 'Укажите ФИО сотрудника.');
      expect(staffNameProblem('а' * kStaffNameMax, null), isNull);
      expect(staffNameProblem('а' * (kStaffNameMax + 1), null), isNotNull);
      expect(staffNameProblem('Имя', 'д' * kStaffPositionMax), isNull);
      expect(staffNameProblem('Имя', 'д' * (kStaffPositionMax + 1)), isNotNull);
    });
  });

  group('staffNameFields — только изменённые ключи', () {
    test('ничего не изменилось — null', () {
      expect(
        staffNameFields(
          {'full_name': 'Иван', 'position': 'Врач'},
          fullName: ' Иван ',
          position: ' Врач ',
        ),
        isNull,
      );
      // Должности нет и не задана — пустой записи нет.
      expect(
        staffNameFields({'full_name': 'Иван'}, fullName: 'Иван', position: ''),
        isNull,
      );
      expect(
        staffNameFields(
          {'full_name': 'Иван', 'position': null},
          fullName: 'Иван',
          position: null,
        ),
        isNull,
      );
    });

    test('ФИО — обрезанное; должность — только если изменилась', () {
      expect(
        staffNameFields(
          {'full_name': 'Иван', 'position': 'Врач'},
          fullName: '  Пётр  ',
          position: 'Врач',
        ),
        {'full_name': 'Пётр'},
      );
      expect(
        staffNameFields(
          {'full_name': 'Иван'},
          fullName: 'Иван',
          position: ' Заведующий ',
        ),
        {'position': 'Заведующий'},
      );
    });

    test('пустая должность при заданной — стереть (null)', () {
      expect(
        staffNameFields(
          {'full_name': 'Иван', 'position': 'Врач'},
          fullName: 'Иван',
          position: '  ',
        ),
        {'position': null},
      );
    });

    test('ключей прав и служебных ключей в правке нет', () {
      final f = staffNameFields(
        {'full_name': 'Иван', 'role': 'Врач', 'permissions': <String>[]},
        fullName: 'Пётр',
        position: 'Врач',
      )!;
      // Ветка staff.manage (mgrUpdOk) пускает full_name и position; главная
      // ветка — любые не служебные ключи. Больше окно не пишет ничего.
      expect(f.keys.toSet().difference({'full_name', 'position'}), isEmpty);
    });
  });
}
