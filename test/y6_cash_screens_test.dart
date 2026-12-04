import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/cash_history_repository.dart';
import 'package:cadmir/features/payments/data/invoices_repository.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/fiscal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_history_screen.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/payments/presentation/debts_screen.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель Y, волна 6 — экраны:
// 3. Касса: привязка чека без связи показывала снэком «Нажмите «Позже»», а
//    окно ввода номера к этому моменту уже закрыто и кнопки «Позже» нет.
// 4. Долги: «100,555» и «0,001» проходили окно оплаты; строки платежа
//    округлялись до тыйына, и проведённое расходилось с введённым (а 0,001
//    давал платёж без строк).
// 7. История кассы: «Требуют внимания: N» — точное число и «смен с
//    расхождением… нет» даже тогда, когда пересчёт со снимком не строился
//    (данные периода неполные).

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Платежи без Firestore: привязка чека и проведение оплаты долга.
class _FakePayments implements PaymentsRepository {
  _FakePayments({this.attachError});

  final Object? attachError;
  final attached = <(String, String)>[];
  final created = <List<PaymentItem>>[];

  @override
  String newPaymentId() => 'attempt-1';

  @override
  Future<void> attachFiscalNumber(String id, String number) async {
    attached.add((id, number));
    final e = attachError;
    if (e != null) throw e;
  }

  @override
  Future<Payment> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    required String method,
    Map<String, num>? splits,
    String? note,
    String? fiscalNumber,
    String? discountReason,
    String? invoiceId,
    String? paymentId,
    String? overrideReason,
    void Function(Object error)? onRejectedLater,
    VisitDebt? visitDebt,
  }) async {
    created.add(items);
    return Payment(
      id: paymentId ?? 'p-new',
      patientName: patientName,
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: method,
      status: kPayPaid,
      day: DateRange.iso(DateTime.now()),
      invoiceId: invoiceId,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeInvoices implements InvoicesRepository {
  _FakeInvoices(this.balance);

  final InvoiceBalance balance;

  @override
  Future<InvoiceBalance> balanceOf(String invoiceId) async => balance;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _cashier = AuthUser(
  id: 'u1',
  email: 'c@c.kg',
  fullName: 'Иванова Айгуль',
  permissions: <String>[
    'payments.read',
    'payments.create',
    'payments.refund',
    'kkm.manage',
  ],
);

final _now = DateTime.now();
final _today = DateRange.iso(_now);

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 0,
  openedAt: _now.subtract(const Duration(hours: 1)),
  openedBy: 'u1',
  status: kShiftOpen,
);

const _openCash = CashStatus.open;

CashAvailability get _cash =>
    CashAvailability(status: _openCash, shift: _shift);

List<Override> _base() => <Override>[
  authControllerProvider.overrideWith(() => _FakeAuth(_cashier)),
  currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
  cashAvailabilityProvider.overrideWithValue(_cash),
  specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
];

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

// ── 3. Касса: привязка номера чека ─────────────────────────────────────────

/// Платёж картой без номера чека — у него в списке кнопка «Чек ККМ».
final _cardPayment = Payment(
  id: 'p1',
  patientName: 'Асанова Айгуль',
  items: const <PaymentItem>[PaymentItem(service: 'Фиброскан', price: 1500)],
  total: 1500,
  method: kPayCard,
  status: kPayPaid,
  day: _today,
  shiftId: 's1',
  createdAt: _now.subtract(const Duration(minutes: 10)),
);

CashSummaryView _view() {
  final docs = ShiftDocs(payments: <Payment>[_cardPayment]);
  return CashSummaryView(
    shift: _shift,
    docs: docs,
    summary: CashSummary.of(
      shift: _shift,
      payments: docs.payments,
      refunds: const <Payment>[],
      withdrawals: const [],
      expenses: const [],
    ),
  );
}

Future<void> _attachInCash(WidgetTester tester, _FakePayments fake) async {
  _wide(tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        ..._base(),
        currentCashSummaryProvider.overrideWithValue(AsyncData(_view())),
        staleOpenShiftsProvider.overrideWith(
          (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
        ),
        paymentsRepositoryProvider.overrideWithValue(fake),
      ],
      child: const MaterialApp(home: PaymentsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  final button = find.widgetWithText(TextButton, 'Чек ККМ');
  expect(button, findsOneWidget);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField), '000777');
  await tester.tap(find.widgetWithText(FilledButton, 'Привязать'));
  await tester.pumpAndSettle();
  expect(fake.attached, <(String, String)>[('p1', '000777')]);
}

// ── 4. Долги: окно оплаты ──────────────────────────────────────────────────

final _debt = InvoiceBalance(
  invoice: const Invoice(
    id: 'inv1',
    patientName: 'Токтогулов Бакыт',
    items: <PaymentItem>[
      PaymentItem(
        service: 'Фиброскан',
        price: 3000,
        performerId: 'doc-a',
        performerName: 'Асанова',
      ),
      PaymentItem(
        service: 'Приём',
        price: 2000,
        performerId: 'doc-b',
        performerName: 'Бекова',
      ),
    ],
    total: 5000,
    status: kInvoiceOpen,
    day: '2026-12-01',
  ),
  paid: 0,
);

Future<_FakePayments> _openDebtDialog(WidgetTester tester) async {
  _wide(tester);
  final payments = _FakePayments();
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        ..._base(),
        debtsProvider.overrideWith(
          (ref) async => DebtsReport(items: <InvoiceBalance>[_debt]),
        ),
        invoicesRepositoryProvider.overrideWithValue(_FakeInvoices(_debt)),
        paymentsRepositoryProvider.overrideWithValue(payments),
      ],
      child: const MaterialApp(home: DebtsScreen()),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  await tester.tap(find.text('Принять оплату'));
  await tester.pumpAndSettle();
  expect(find.text('Оплата по счёту'), findsOneWidget);
  return payments;
}

Finder get _accept => find.ancestor(
  of: find.text('Принять'),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

bool _enabled(WidgetTester tester, Finder f) =>
    tester.widget<ButtonStyleButton>(f).onPressed != null;

// ── 7. История кассы ───────────────────────────────────────────────────────

/// Закрытая смена без расхождения при закрытии: «требует внимания» она
/// только если пересчёт по операциям разошёлся со снимком.
final _closed = CashShift(
  id: 'old',
  day: DateRange.iso(_now.subtract(const Duration(days: 1))),
  openingAmount: 0,
  openedAt: _now.subtract(const Duration(days: 1, hours: 3)),
  closedAt: _now.subtract(const Duration(days: 1)),
  openedBy: 'u1',
  status: kShiftClosed,
  countedAmount: 0,
  difference: 0,
);

Widget _history(Set<String> truncated) => ProviderScope(
  overrides: <Override>[
    ..._base(),
    cashHistoryProvider.overrideWith(
      (ref, range) async => CashHistory(
        range: range,
        payments: const <Payment>[],
        refunds: const <Payment>[],
        withdrawals: const [],
        expenses: const [],
        shifts: <CashShift>[_closed],
        truncated: truncated,
      ),
    ),
  ],
  child: const MaterialApp(home: CashHistoryScreen()),
);

void main() {
  group('3. Касса: чек без связи — без «Позже»', () {
    testWidgets('сценарий: нет связи — снэк говорит про «Чек ККМ»', (
      tester,
    ) async {
      await _attachInCash(
        tester,
        _FakePayments(
          attachError: const PaymentException(kFiscalOfflineMessage),
        ),
      );
      expect(find.text(kFiscalOfflineCashMessage), findsOneWidget);
      expect(find.textContaining('Позже'), findsNothing);
      // Кнопка, о которой говорит текст, действительно есть у платежа.
      expect(find.widgetWithText(TextButton, 'Чек ККМ'), findsOneWidget);
    });

    testWidgets('зеркало: связь есть — «Чек № … привязан»', (tester) async {
      await _attachInCash(tester, _FakePayments());
      expect(find.text('Чек № 000777 привязан'), findsOneWidget);
      expect(find.text(kFiscalOfflineCashMessage), findsNothing);
    });

    testWidgets('другая ошибка — как есть', (tester) async {
      await _attachInCash(
        tester,
        _FakePayments(
          attachError: const PaymentException('У платежа уже есть чек № 5.'),
        ),
      );
      expect(find.text('У платежа уже есть чек № 5.'), findsOneWidget);
    });
  });

  group('4. Долги: сумма до тыйына', () {
    for (final bad in <String>['100,555', '0,001']) {
      testWidgets('сценарий: «$bad» — отказ словами, кнопка неактивна', (
        tester,
      ) async {
        final payments = await _openDebtDialog(tester);
        await tester.enterText(find.byType(TextField).first, bad);
        await tester.pump();
        expect(find.text(kMoneyDecimalsMessage), findsOneWidget);
        expect(_enabled(tester, _accept), isFalse);
        expect(payments.created, isEmpty);
      });
    }

    testWidgets('зеркало: «100,55» — проведено, строки = 100,55 точно', (
      tester,
    ) async {
      final payments = await _openDebtDialog(tester);
      await tester.enterText(find.byType(TextField).first, '100,55');
      await tester.pump();
      expect(find.text(kMoneyDecimalsMessage), findsNothing);
      expect(_enabled(tester, _accept), isTrue);
      await tester.tap(_accept);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final items = payments.created.single;
      expect(items, isNotEmpty);
      final sum = items.fold<num>(0, (s, i) => s + i.subtotal);
      expect((sum * 100).round(), 10055);
      expect((sum - 100.55).abs() < 1e-9, isTrue);
      // Доли — с исполнителями строк счёта (3000 : 2000).
      expect(items.map((i) => i.performerId), <String>['doc-a', 'doc-b']);
    });
  });

  group('7. История кассы: «требуют внимания» — честно', () {
    testWidgets('сценарий: платежи усечены — «не меньше 0» и оговорка', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(_history(const <String>{'платежи'}));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Пересчёт со снимком не строился — число только нижняя граница.
      expect(find.text('Требуют внимания: не меньше 0'), findsOneWidget);
      expect(find.text('Требуют внимания: 0'), findsNothing);
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Среди загруженного таких смен нет — но пересчёт со снимком не '
          'сверялся: данные периода неполные.',
        ),
        findsOneWidget,
      );
      // Прежнее «ничего не найдено» без оговорки.
      expect(find.textContaining('Смен с расхождением'), findsNothing);
    });

    testWidgets('смены усечены — «не меньше», смены загружены не все', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(_history(const <String>{'смены'}));
      await tester.pumpAndSettle();
      expect(find.text('Требуют внимания: не меньше 0'), findsOneWidget);
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Среди загруженного таких смен нет — но смены загружены не все.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('зеркало: данные полные — точное «0» и «за период нет»', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(_history(const <String>{}));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Требуют внимания: 0'), findsOneWidget);
      await tester.tap(find.byType(FilterChip));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Смен с расхождением, поправками или открытых больше суток за '
          'период нет.',
        ),
        findsOneWidget,
      );
    });
  });
}
