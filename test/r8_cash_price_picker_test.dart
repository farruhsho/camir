import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Касса, «Из прайса»: услуга без цены видна со словами «цена не задана» и
/// не отмечается. Раньше `ServiceItem.fromMap` подставлял 0, и такая услуга
/// уходила строкой чека «0 сом» — бесплатной, мимо кассы.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _cashier = AuthUser(
  id: 'u1',
  email: 'c@c.kg',
  fullName: 'Кассир',
  permissions: <String>['payments.read', 'payments.create', 'services.read'],
);

final _now = DateTime.now();
final _today =
    '${_now.year.toString().padLeft(4, '0')}-'
    '${_now.month.toString().padLeft(2, '0')}-'
    '${_now.day.toString().padLeft(2, '0')}';

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 0,
  openedAt: _now.subtract(const Duration(hours: 1)),
  openedBy: 'u1',
  status: kShiftOpen,
);

const _priced = ServiceItem(
  id: 'a',
  name: 'Консультация гепатолога',
  price: 800,
  referral: 'consultation',
);
const _unpriced = ServiceItem(
  id: 'b',
  name: 'Вакцина от гепатита B',
  price: null,
  referral: 'vaccination',
);

Widget _app() => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_cashier)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    cashAvailabilityProvider.overrideWithValue(
      CashAvailability(status: CashStatus.open, shift: _shift),
    ),
    currentCashSummaryProvider.overrideWithValue(
      AsyncData(
        CashSummaryView(
          shift: _shift,
          docs: const ShiftDocs(),
          summary: CashSummary.of(
            shift: _shift,
            payments: const <Payment>[],
            refunds: const <Payment>[],
            withdrawals: const <CashWithdrawal>[],
            expenses: const <CashExpense>[],
          ),
        ),
      ),
    ),
    staleOpenShiftsProvider.overrideWith(
      (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
    ),
    specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
    activeServicesProvider.overrideWith(
      (ref) async => const <ServiceItem>[_priced, _unpriced],
    ),
  ],
  child: const MaterialApp(home: PaymentsScreen()),
);

void main() {
  testWidgets('без цены — «цена не задана», не отмечается; с ценой — '
      'отмечается', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новый платёж'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Из прайса'));
    await tester.pumpAndSettle();
    expect(find.text('Выберите услуги'), findsOneWidget);

    expect(find.text(_unpriced.name), findsOneWidget);
    expect(find.text('цена не задана'), findsOneWidget);
    final picker = find.ancestor(
      of: find.text('Выберите услуги'),
      matching: find.byType(AlertDialog),
    );
    expect(
      find.descendant(of: picker, matching: find.text(formatMoney('0'))),
      findsNothing,
    );
    expect(
      find.descendant(of: picker, matching: find.text(formatMoney('800'))),
      findsOneWidget,
    );

    await tester.tap(find.text(_unpriced.name));
    await tester.pumpAndSettle();
    // Ничего не отмечено — кнопка без счётчика и неактивна.
    expect(find.text('Добавить (1)'), findsNothing);

    await tester.tap(find.text(_priced.name));
    await tester.pumpAndSettle();
    expect(find.text('Добавить (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
