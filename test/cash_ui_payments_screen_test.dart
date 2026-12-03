import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран кассы без Firebase: шапка состояния (открыта / закрыта /
/// исключение), суммы из сводки смены (одна формула), частичный возврат у
/// платежа, погашенное — перечёркнуто, кнопки только по правам. На
/// телефоне и на широком экране — без переполнений.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _cashier = AuthUser(
  id: 'u1',
  email: 'c@c.kg',
  fullName: 'Иванова Айгуль',
  permissions: <String>[
    'payments.read',
    'payments.create',
    'payments.refund',
    'cash.adjust',
    'kkm.manage',
  ],
);

final _now = DateTime.now();
final _opened = _now.subtract(const Duration(hours: 1));
final _at = _now.subtract(const Duration(minutes: 30));
final _today =
    '${_now.year.toString().padLeft(4, '0')}-'
    '${_now.month.toString().padLeft(2, '0')}-'
    '${_now.day.toString().padLeft(2, '0')}';

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 1000,
  openedAt: _opened,
  openedBy: 'u1',
  status: kShiftOpen,
);

Payment _pay(String id, num total, {num? refunded}) => Payment(
  id: id,
  patientName: 'Пациент $id',
  items: <PaymentItem>[PaymentItem(service: 'Приём', price: total)],
  total: total,
  method: kPayCash,
  status: refunded != null && refunded >= total ? kPayRefunded : kPayPaid,
  day: _today,
  shiftId: 's1',
  createdAt: _at,
  refundedAmount: refunded,
  fiscalNumber: 'F-$id',
);

CashSummaryView _view({CashShift? shift}) {
  final docs = ShiftDocs(
    payments: <Payment>[
      _pay('p1', 500, refunded: 100),
      _pay('p2', 300, refunded: 300),
      _pay('p3', 700),
    ],
    refunds: <PaymentRefund>[
      PaymentRefund(
        id: 'r1',
        paymentId: 'p1',
        amount: 100,
        amounts: const MethodAmounts(cash: 100),
        reason: 'Отказ',
        refundDay: _today,
        shiftId: 's1',
        createdAt: _at,
      ),
      PaymentRefund(
        id: 'r2',
        paymentId: 'p2',
        amount: 300,
        amounts: const MethodAmounts(cash: 300),
        reason: 'Отказ',
        refundDay: _today,
        shiftId: 's1',
        createdAt: _at,
      ),
    ],
    expenses: <CashExpense>[
      CashExpense(
        id: 'e1',
        amount: 50,
        category: 'Вода',
        method: kPayCash,
        day: _today,
        shiftId: 's1',
        createdAt: _at,
      ),
      CashExpense(
        id: 'e2',
        amount: 999,
        category: 'Ошибочный расход',
        method: kPayCash,
        day: _today,
        shiftId: 's1',
        createdAt: _at,
        voided: true,
        voidReason: 'проведено дважды',
      ),
    ],
    withdrawals: <CashWithdrawal>[
      CashWithdrawal(
        id: 'w1',
        amount: 200,
        reason: 'инкассация',
        day: _today,
        shiftId: 's1',
        createdAt: _at,
      ),
    ],
    adjustments: <CashAdjustment>[
      CashAdjustment(
        id: 'a1',
        type: kAdjDeposit,
        amount: 100,
        method: kPayCash,
        reason: 'размен',
        day: _today,
        shiftId: 's1',
        createdAt: _at,
      ),
    ],
  );
  return CashSummaryView(
    shift: shift,
    docs: docs,
    summary: CashSummary.of(
      shift: shift,
      payments: docs.payments,
      refunds: const <Payment>[],
      withdrawals: docs.withdrawals,
      expenses: docs.expenses,
      refundDocs: docs.refunds,
      adjustments: docs.adjustments,
    ),
  );
}

Widget _app(CashAvailability a, CashSummaryView view, {AuthUser? user}) =>
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(user ?? _cashier)),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(null),
        ),
        cashAvailabilityProvider.overrideWithValue(a),
        currentCashSummaryProvider.overrideWithValue(AsyncData(view)),
        staleOpenShiftsProvider.overrideWith(
          (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
        ),
        specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
      ],
      child: const MaterialApp(home: PaymentsScreen()),
    );

/// Кнопка с подписью [text] (у `.icon`-вариантов свой тип — ищем по
/// предку-кнопке, а не по точному типу). Подписи кнопок совпадают с
/// подписями типов операций («Возврат», «Внесение»), поэтому текст сам по
/// себе ничего не доказывает.
Finder _btn(String text) => find.ancestor(
  of: find.text(text),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

void main() {
  for (final size in <Size>[const Size(375, 812), const Size(1400, 1000)]) {
    testWidgets('смена открыта — ${size.width.toInt()} px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final view = _view(shift: _shift);
      await tester.pumpWidget(
        _app(CashAvailability(status: CashStatus.open, shift: _shift), view),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Шапка: с какого времени, кассир, остаток на начало.
      expect(find.textContaining('Смена открыта с'), findsOneWidget);
      expect(find.textContaining('кассир Иванова Айгуль'), findsOneWidget);
      expect(find.textContaining('на начало ${cashMoney(1000)}'), findsWidgets);
      for (final b in <String>[
        'Закрыть смену',
        'Внесение',
        'Изъять',
        'Расход',
        'Корректировка',
      ]) {
        expect(_btn(b), findsOneWidget, reason: b);
      }
      expect(find.text('Новый платёж'), findsOneWidget);

      // «В кассе» — ожидаемый остаток из сводки смены (одна формула):
      // 1000 + 1500 − 400 − 50 − 200 + 100 = 1950.
      expect(view.report.expectedCash, 1950);
      expect(find.text(cashMoney(1950)), findsOneWidget);

      // Частичный возврат — словами; полный — перечёркнут.
      expect(
        find.text('возвращено ${cashMoney(100)} из ${cashMoney(500)}'),
        findsOneWidget,
      );
      expect(find.text('Возвращён'), findsOneWidget);
      // Возврат доступен только у не возвращённых полностью.
      expect(_btn('Возврат'), findsNWidgets(2));

      // Погашенный расход виден с пометкой; сторно — у активных.
      await tester.scrollUntilVisible(
        find.textContaining('Ошибочный расход'),
        300,
      );
      expect(find.text('погашено'), findsOneWidget);
      expect(_btn('Сторно'), findsNWidgets(2));
    });
  }

  testWidgets('касса закрыта — денежных кнопок нет, сказано что работает', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(const CashAvailability(status: CashStatus.closed), _view()),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Касса закрыта'), findsOneWidget);
    expect(find.text(kCashClosedBlocked), findsOneWidget);
    expect(find.text(kCashClosedWorks), findsOneWidget);
    expect(_btn('Открыть смену'), findsOneWidget);
    expect(find.text('Новый платёж'), findsNothing);
    expect(find.text('Провести без смены'), findsNothing);
    expect(_btn('Возврат'), findsNothing);
    expect(_btn('Изъять'), findsNothing);
    expect(find.textContaining('Наличные за день'), findsWidgets);
  });

  testWidgets('закрыта, есть cash.override — «Провести без смены»', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        const CashAvailability(
          status: CashStatus.closedWithOverride,
          canOverride: true,
        ),
        _view(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Провести без смены'), findsOneWidget);
    expect(find.text('Изъятие без смены'), findsOneWidget);
    expect(find.text('Расход без смены'), findsOneWidget);
    // Возврат как исключение — кнопка есть, причина спросится в окне.
    expect(_btn('Возврат'), findsWidgets);
  });

  testWidgets('без права проводить деньги — только просмотр', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const reader = AuthUser(
      id: 'u2',
      email: 'd@c.kg',
      fullName: 'Директор',
      permissions: <String>['payments.read'],
    );
    await tester.pumpWidget(
      _app(
        CashAvailability(status: CashStatus.open, shift: _shift),
        _view(shift: _shift),
        user: reader,
      ),
    );
    await tester.pumpAndSettle();
    for (final b in <String>[
      'Закрыть смену',
      'Внесение',
      'Изъять',
      'Корректировка',
      'Новый платёж',
      'Возврат',
      'Сторно',
    ]) {
      expect(_btn(b), findsNothing, reason: b);
    }
  });
}
