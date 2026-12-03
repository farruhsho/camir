import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Модуль «ККМ» выключен — у клиники без кассового аппарата программа не
// упоминает ККМ нигде, в том числе в «Правах» сотрудника. Право kkm.manage
// шаблоны ролей дают кассиру, регистратору, администратору, директору и
// бухгалтеру, и подпись «ККМ: фискальные смены и Z-отчёты» стояла почти у
// всех. Право при этом не стирается: включат модуль — оно на месте.

const _cashier = StaffMember(
  uid: 'u1',
  email: 'kassa@clinic.kg',
  fullName: 'Иванова Айгуль',
  role: 'Кассир',
  clinicId: 'c1',
  permissions: <String>['payments.read', 'payments.create', 'kkm.manage'],
);

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(() => ClinicScope.current = null);

  group('hiddenStaffPermissions', () {
    test('модуль выключен — право ККМ скрыто', () {
      expect(hiddenStaffPermissions(_cashier, kkmOn: false), {'kkm.manage'});
    });

    test('зеркало: модуль включён — ничего не скрыто', () {
      expect(hiddenStaffPermissions(_cashier, kkmOn: true), isEmpty);
    });

    test('сотрудник другой клиники (смешанный список владельца платформы) — '
        'модули его клиники неизвестны, ничего не скрыто', () {
      ClinicScope.current = 'c2';
      expect(hiddenStaffPermissions(_cashier, kkmOn: false), isEmpty);
    });
  });

  group('карточка сотрудника: строка «Права»', () {
    Future<void> open(WidgetTester tester, Set<String> hidden) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showStaffDetail(
                  context,
                  _cashier,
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

    testWidgets('модуль выключен — ни слова о ККМ', (tester) async {
      await open(tester, {'kkm.manage'});
      expect(find.textContaining('ККМ'), findsNothing);
      expect(find.textContaining('2:'), findsOneWidget);
    });

    testWidgets('зеркало: модуль включён — право ККМ в списке', (tester) async {
      await open(tester, const <String>{});
      expect(find.textContaining('ККМ: фискальные смены'), findsOneWidget);
      expect(find.textContaining('3:'), findsOneWidget);
    });
  });
}
