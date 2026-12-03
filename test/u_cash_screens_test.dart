import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/cash_history_repository.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/data/refunds_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_history_screen.dart';
import 'package:cadmir/features/payments/presentation/cash_shift_screen.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Экраны кассы после проверки (волна 3):
// U3 — при сбое раздела счётчики «—», а не «0», и «операций не было» не
//      утверждается;
// U5 — шапка не обещает исключение тому, у кого нет кнопки исключения
//      (директор до D-1), и обещает — тому, у кого есть (директор после D-1);
//      главному бухгалтеру — ни обещаний, ни денежных кнопок;
// K2 — «Возврат» у платежа прошлой смены в карточке смены и в истории
//      кассы: из текущей смены, неактивен при закрытой кассе с объяснением.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Возвраты без Firestore: отдаёт «можно вернуть» по переданному платежу.
class _FakeRefunds implements RefundsRepository {
  _FakeRefunds(this.payment);

  final Payment payment;
  int loads = 0;

  @override
  String newRefundId() => 'attempt-1';

  @override
  Future<({Payment payment, List<PaymentRefund> previous, MethodAmounts? left})>
  refundable(String paymentId) async {
    loads++;
    return (
      payment: payment,
      previous: const <PaymentRefund>[],
      left: MethodAmounts(cash: payment.retainedAmount),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AuthUser _user(String name, List<String> perms) => AuthUser(
  id: 'u-$name',
  email: '$name@c.kg',
  fullName: name,
  permissions: perms,
);

/// Директор по каталогу ДО решения D-1: без payments.create/refund.
final _directorBefore = _user('Директор', <String>[
  'dashboard.view',
  'payments.read',
  'finance.view',
  'finance.export',
  'cash.adjust',
  'cash.override',
  'payroll.manage',
  'kkm.manage',
]);

/// Директор после D-1: владелец клиники, полный доступ к финансам.
final _directorAfter = _user('Директор', <String>[
  ..._directorBefore.permissions,
  'payments.create',
  'payments.refund',
  'payments.discount',
]);

/// Главный бухгалтер: корректирует, но не принимает деньги и без исключения.
final _chief = _user('Бухгалтер', <String>[
  'finance.view',
  'finance.export',
  'reports.view',
  'payments.read',
  'cash.adjust',
  'payroll.manage',
  'kkm.manage',
]);

final _cashier = _user('Кассир', <String>[
  'payments.read',
  'payments.create',
  'payments.refund',
  'kkm.manage',
]);

final _now = DateTime.now();
final _today = DateRange.iso(_now);

final _currentShift = CashShift(
  id: 'cur',
  day: _today,
  openingAmount: 500,
  openedAt: _now.subtract(const Duration(hours: 1)),
  openedBy: 'u-Кассир',
  status: kShiftOpen,
);

final _oldShift = CashShift(
  id: 'old',
  day: DateRange.iso(_now.subtract(const Duration(days: 2))),
  openingAmount: 0,
  openedAt: _now.subtract(const Duration(days: 2, hours: 3)),
  closedAt: _now.subtract(const Duration(days: 2)),
  openedBy: 'u-Кассир',
  status: kShiftClosed,
  countedAmount: 700,
);

/// Платёж закрытой смены, из которого уже вернули 300 из 1000.
final _oldPayment = Payment(
  id: 'p-old',
  patientName: 'Асанова Айгуль',
  items: <PaymentItem>[PaymentItem(service: 'Фиброскан', price: 1000)],
  total: 1000,
  method: kPayCash,
  status: kPayPaid,
  day: _oldShift.day,
  shiftId: 'old',
  createdAt: _now.subtract(const Duration(days: 2, hours: 1)),
  refundedAmount: 300,
);

const _open = CashStatus.open;

CashAvailability _cash(CashStatus s, {bool override = false}) =>
    CashAvailability(
      status: s,
      shift: s == _open ? _currentShift : null,
      canOverride: override,
    );

List<Override> _base(AuthUser user, CashAvailability cash) => <Override>[
  authControllerProvider.overrideWith(() => _FakeAuth(user)),
  currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
  cashAvailabilityProvider.overrideWithValue(cash),
  specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
];

Widget _cashScreen(
  AuthUser user,
  CashAvailability cash,
  CashSummaryView view,
) => ProviderScope(
  overrides: <Override>[
    ..._base(user, cash),
    currentCashSummaryProvider.overrideWithValue(AsyncData(view)),
    staleOpenShiftsProvider.overrideWith(
      (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
    ),
  ],
  child: const MaterialApp(home: PaymentsScreen()),
);

CashSummaryView _emptyView({
  CashShift? shift,
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => CashSummaryView(
  shift: shift,
  docs: const ShiftDocs(),
  completeness: completeness,
  summary: CashSummary.of(
    shift: shift,
    payments: const <Payment>[],
    refunds: const <Payment>[],
    withdrawals: const [],
    expenses: const [],
  ),
);

Finder _btn(String text) => find.ancestor(
  of: find.text(text),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('U3: касса при сбое раздела', () {
    testWidgets('платежи и расходы не загрузились — не «0» и не «не было»', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(
        _cashScreen(
          _cashier,
          _cash(_open),
          _emptyView(
            shift: _currentShift,
            completeness: const LedgerCompleteness(
              failed: <String>{kSecPayments, kSecExpenses},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Чеков: 0'), findsNothing);
      expect(find.text('Чеков: —'), findsOneWidget);
      expect(find.text('Платежи смены · 0'), findsNothing);
      expect(find.text('Платежи смены'), findsOneWidget);
      await tester.scrollUntilVisible(find.text(kCashOpsFailed), 300);
      expect(find.text(kCashOpsFailed), findsOneWidget);
      expect(find.text(kCashOpsNone), findsNothing);
      expect(find.text('Операции кассы · 0'), findsNothing);
    });

    testWidgets('все разделы загружены — честный ноль', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        _cashScreen(_cashier, _cash(_open), _emptyView(shift: _currentShift)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Чеков: 0'), findsOneWidget);
      expect(find.text('Платежи смены · 0'), findsOneWidget);
      await tester.scrollUntilVisible(find.text(kCashOpsNone), 300);
      expect(find.text(kCashOpsNone), findsOneWidget);
    });
  });

  group('U5 и роли: шапка не обещает того, чего нет на экране', () {
    testWidgets('директор до D-1: исключение только в «Выработке»', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cashScreen(
          _directorBefore,
          _cash(CashStatus.closedWithOverride, override: true),
          _emptyView(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('вам доступно исключение'), findsNothing);
      expect(find.textContaining('«Выработка»'), findsOneWidget);
      for (final b in <String>[
        'Провести без смены',
        'Изъятие без смены',
        'Расход без смены',
        'Открыть смену',
        'Новый платёж',
      ]) {
        expect(find.text(b), findsNothing, reason: b);
      }
    });

    testWidgets('директор после D-1: обещание и кнопки исключения', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cashScreen(
          _directorAfter,
          _cash(CashStatus.closedWithOverride, override: true),
          _emptyView(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('вам доступно исключение'), findsOneWidget);
      expect(find.text('Провести без смены'), findsOneWidget);
      expect(_btn('Изъятие без смены'), findsOneWidget);
      expect(_btn('Расход без смены'), findsOneWidget);
      expect(_btn('Открыть смену'), findsOneWidget);
    });

    testWidgets('главный бухгалтер: касса закрыта — ни обещаний, ни кнопок', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cashScreen(_chief, _cash(CashStatus.closed), _emptyView()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Касса закрыта'), findsOneWidget);
      expect(find.textContaining('исключени'), findsNothing);
      for (final b in <String>[
        'Открыть смену',
        'Новый платёж',
        'Провести без смены',
        'Изъятие без смены',
        'Корректировка',
      ]) {
        expect(find.text(b), findsNothing, reason: b);
      }
    });

    testWidgets('главный бухгалтер при открытой смене: только корректировка', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cashScreen(_chief, _cash(_open), _emptyView(shift: _currentShift)),
      );
      await tester.pumpAndSettle();
      expect(_btn('Корректировка'), findsOneWidget);
      for (final b in <String>[
        'Закрыть смену',
        'Внесение',
        'Изъять',
        'Расход',
        'Новый платёж',
      ]) {
        expect(find.text(b), findsNothing, reason: b);
      }
    });
  });

  group('K2: возврат платежа прошлой смены', () {
    final details = ShiftDetails(
      shift: _oldShift,
      load: ShiftDocsLoad(docs: ShiftDocs(payments: <Payment>[_oldPayment])),
      recomputed: ShiftDocs(
        payments: <Payment>[_oldPayment],
      ).reportFor(_oldShift, counted: 700),
    );

    Widget card(AuthUser user, CashAvailability cash, _FakeRefunds refunds) =>
        ProviderScope(
          overrides: <Override>[
            ..._base(user, cash),
            shiftDetailsProvider.overrideWith((ref, id) async => details),
            refundsRepositoryProvider.overrideWithValue(refunds),
          ],
          child: const MaterialApp(home: CashShiftScreen(shiftId: 'old')),
        );

    testWidgets('карточка закрытой смены: «Возврат» из текущей смены', (
      tester,
    ) async {
      _phone(tester);
      final refunds = _FakeRefunds(_oldPayment);
      await tester.pumpWidget(card(_cashier, _cash(_open), refunds));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final open = find.byKey(const Key('cash-refund-open-p-old'));
      await tester.scrollUntilVisible(open, 300);
      expect(
        find.text('возвращено ${cashMoney(300)} из ${cashMoney(1000)}'),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(open).onPressed, isNotNull);
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await tester.pumpAndSettle();
      // Окно перечитало платёж и сказало, откуда выдаются деньги.
      expect(refunds.loads, 1);
      expect(find.byKey(const Key('cash-refund-note')), findsOneWidget);
      expect(find.text(kRefundFromCurrentShift), findsOneWidget);
      expect(find.text(cashMoney(700)), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('касса закрыта — кнопка неактивна, объяснение словами', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(
        card(_cashier, _cash(CashStatus.closed), _FakeRefunds(_oldPayment)),
      );
      await tester.pumpAndSettle();
      final open = find.byKey(const Key('cash-refund-open-p-old'));
      await tester.scrollUntilVisible(open, 300);
      expect(tester.widget<TextButton>(open).onPressed, isNull);
      expect(find.text(kRefundNeedsOpenShift), findsOneWidget);
    });

    testWidgets('без права возврата (главный бухгалтер) — кнопки нет', (
      tester,
    ) async {
      _phone(tester);
      await tester.pumpWidget(
        card(_chief, _cash(_open), _FakeRefunds(_oldPayment)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cash-refund-open-p-old')), findsNothing);
      expect(find.text(kRefundNeedsOpenShift), findsNothing);
    });

    testWidgets('история кассы: «Возврат» у платежа прошлого дня', (
      tester,
    ) async {
      _wide(tester);
      final refunds = _FakeRefunds(_oldPayment);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            ..._base(_cashier, _cash(_open)),
            refundsRepositoryProvider.overrideWithValue(refunds),
            cashHistoryProvider.overrideWith(
              (ref, range) async => CashHistory(
                range: range,
                payments: <Payment>[_oldPayment],
                refunds: const <Payment>[],
                withdrawals: const [],
                expenses: const [],
                shifts: <CashShift>[_oldShift],
                truncated: const <String>{},
              ),
            ),
          ],
          child: const MaterialApp(home: CashHistoryScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final open = find.byKey(const Key('cash-refund-open-p-old'));
      expect(open, findsOneWidget);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(refunds.loads, 1);
      expect(find.text(kRefundFromCurrentShift), findsOneWidget);
    });
  });
}
