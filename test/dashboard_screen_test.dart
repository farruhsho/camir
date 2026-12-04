import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/dashboard/data/dashboard_repository.dart';
import 'package:cadmir/features/dashboard/presentation/dashboard_screen.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Дашборд на телефоне и на широком экране: деньги — из единого расчёта,
/// а их отсутствие — словами (нет доступа, не загрузилось), а не нулями.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _director = AuthUser(
  id: 'dir',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: <String>['dashboard.view', 'payments.read', 'visits.read'],
);

DashboardData _data(DashboardMoneyResult money) => DashboardData(
  money: money,
  newPatientsToday: 3,
  totalPatients: 120,
  analysesToday: 5,
  fibroscanToday: 2,
  visitsCountToday: 7,
  visitsByStatus: const <String, int>{'done': 4, 'awaiting_payment': 3},
  inventoryLowCount: 0,
  inventoryExpiryCount: 0,
);

DashboardMoney _unknownCash() {
  final now = DateTime.now();
  return dashboardMoneyOf(
    LedgerInput(
      range: dashboardWindow(now),
      today: now,
      cashStateUnknown: true,
    ),
    now: now,
  );
}

DashboardMoney _money({bool failPayments = false}) {
  final now = DateTime.now();
  final today = DateRange.iso(now);
  final shift = CashShift(
    id: 's1',
    day: today,
    openedAt: DateTime(now.year, now.month, now.day),
    openingAmount: 1000,
    status: kShiftOpen,
  );
  return dashboardMoneyOf(
    LedgerInput(
      range: dashboardWindow(now),
      today: now,
      payments: <Payment>[
        Payment(
          id: 'p1',
          clinicId: 'c1',
          patientId: 'A',
          patientName: 'Иванова Анна',
          items: const <PaymentItem>[
            PaymentItem(service: 'Фиброскан', price: 2500),
          ],
          total: 2500,
          method: kPayCash,
          status: kPayPaid,
          day: today,
          shiftId: 's1',
          createdAt: DateTime(now.year, now.month, now.day, 0, 30),
        ),
      ],
      shifts: <CashShift>[shift],
      openShift: shift,
      completeness: failPayments
          ? const LedgerCompleteness(failed: {kSecPayments})
          : const LedgerCompleteness(),
    ),
    now: now,
  );
}

Widget _app(DashboardData data) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_director)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    dashboardProvider.overrideWith((ref) async => data),
  ],
  child: const MaterialApp(home: DashboardScreen()),
);

void main() {
  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    final w = size.width.toInt();

    testWidgets('деньги из единого расчёта — $w px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_data(DashboardMoneyResult(money: _money()))),
      );
      await tester.pumpAndSettle();
      expect(find.text('Поступило сегодня'), findsOneWidget);
      expect(find.text(formatMoney('2500')), findsWidgets);
      // Смена открыта: «В кассе» = 1000 + 2500 — формулой кассы.
      expect(find.text('В кассе (наличные)'), findsOneWidget);
      expect(find.text(formatMoney('3500')), findsOneWidget);
      expect(find.text('Поступления за 7 дней'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('нет права на кассу — слова, а не нули — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_data(const DashboardMoneyResult(denied: kDashboardMoneyDenied))),
      );
      await tester.pumpAndSettle();
      expect(find.text(kDashboardMoneyDenied), findsOneWidget);
      expect(find.text('Поступило сегодня'), findsNothing);
      expect(find.text(formatMoney('0')), findsNothing);
      // Остальное дашборда работает.
      expect(find.text('Новых пациентов'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('платежи не загрузились — прочерк и объяснение — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_data(DashboardMoneyResult(money: _money(failPayments: true)))),
      );
      await tester.pumpAndSettle();
      expect(find.text('Поступило сегодня'), findsOneWidget);
      expect(find.text('—'), findsWidgets);
      expect(find.textContaining('не загрузились'), findsWidgets);
      expect(find.text(formatMoney('0')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('смена закрыта — движение за день словами — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final now = DateTime.now();
      final closed = dashboardMoneyOf(
        LedgerInput(range: dashboardWindow(now), today: now),
        now: now,
      );
      expect(closed.cashState, CashState.closed);
      await tester.pumpWidget(_app(_data(DashboardMoneyResult(money: closed))));
      await tester.pumpAndSettle();
      // Раньше подпись «смена не открыта» стояла в плашке и на телефоне
      // переполняла строку плитки.
      expect(find.text('Наличные за день · смена не открыта'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('касса не прочиталась — «состояние неизвестно» — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_data(DashboardMoneyResult(money: _unknownCash()))),
      );
      await tester.pumpAndSettle();
      // M2: не «смена не открыта» и не движение за день на месте остатка.
      expect(find.text('Касса: состояние неизвестно'), findsOneWidget);
      expect(find.textContaining('смена не открыта'), findsNothing);
      expect(find.textContaining('Наличные за день'), findsNothing);
      // Продаж сегодня нет — словами, и на телефоне без переполнения.
      expect(find.text('Средний чек · продаж нет'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('«Выручка по направлениям» — тем, кто видит деньги — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_data(DashboardMoneyResult(money: _money()))),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Выручка по направлениям'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Выручка по направлениям'), findsOneWidget);
      // У этого директора нет права на прайс: разбивки нет — словами, без
      // строк и без нулей, а прайс не запрашивается вовсе (иначе тест без
      // Firebase увидел бы «не загрузился»).
      expect(find.textContaining('прайс скрыт правами'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Деньги скрыты правами — карточки нет вовсе. Новый ключ — новый
      // ProviderScope: подмену провайдера на месте Riverpod не перечитывает.
      await tester.pumpWidget(
        KeyedSubtree(
          key: UniqueKey(),
          child: _app(
            _data(const DashboardMoneyResult(denied: kDashboardMoneyDenied)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Выручка по направлениям'), findsNothing);
    });
  }
}
