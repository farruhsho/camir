import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/auth/module_access.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/widgets/pay_method_selector.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/cabinets/data/cabinets_repository.dart';
import 'package:cadmir/features/cabinets/domain/cabinet.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/refunds_repository.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/payments/presentation/cash_operation_tile.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/payments/presentation/receipt_print.dart';
import 'package:cadmir/features/payments/presentation/receipt_refund_dialog.dart';
import 'package:cadmir/features/reception/presentation/reception_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';

// Исполнитель P, волна 7: повторная печать чека и ККМ по модулю.
//
// Чек нужен и потом: пациент вернулся за бумагой, лента замялась, деньги
// вернули. Касса (платёж и возврат), карточка смены, история и
// Регистратура (оплаченный приём) печатают чек, перечитав платёж с сервера, —
// чтобы возвращённый платёж не вышел действующим. А клиника без модуля
// «ККМ» нигде не видит пометок и кнопок ККМ.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Платежи с сервера без Firestore.
class _FakePayments implements PaymentsRepository {
  _FakePayments(this.byIdResult, {this.error});

  final Map<String, Payment> byIdResult;
  final Object? error;
  final reads = <(String, bool)>[];

  @override
  Future<Payment?> byId(String id, {bool fromServer = false}) async {
    reads.add((id, fromServer));
    final e = error;
    if (e != null) throw e;
    return byIdResult[id];
  }

  @override
  String newPaymentId() => 'p-new';

  /// Оплата приёма в Регистратуре: платёж «проведён и подтверждён».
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
  }) async => Payment(
    id: paymentId ?? 'p-new',
    patientName: patientName,
    mrn: mrn,
    visitId: visitId,
    items: items,
    total: items.fold<num>(0, (s, i) => s + i.subtotal),
    method: method,
    status: kPayPaid,
    day: _today,
    createdBy: 'u1',
    createdAt: _now,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRefunds implements RefundsRepository {
  _FakeRefunds(this.refunds);

  final List<PaymentRefund> refunds;

  @override
  Future<List<PaymentRefund>> forPayment(
    String paymentId, {
    bool fromServer = false,
  }) async => refunds.where((r) => r.paymentId == paymentId).toList();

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
final _at = _now.subtract(const Duration(minutes: 20));

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 0,
  openedAt: _now.subtract(const Duration(hours: 1)),
  openedBy: 'u1',
  status: kShiftOpen,
);

/// Платёж картой без номера чека ККМ, частично возвращённый.
Payment _card({num? refunded}) => Payment(
  id: 'p1',
  patientName: 'Асанова Айгуль',
  items: const <PaymentItem>[PaymentItem(service: 'Фиброскан', price: 1500)],
  total: 1500,
  method: kPayCard,
  status: kPayPaid,
  day: _today,
  shiftId: 's1',
  createdAt: _at,
  createdBy: 'u1',
  refundedAmount: refunded,
);

final _refund = PaymentRefund(
  id: 'r1',
  paymentId: 'p1',
  amount: 500,
  amounts: const MethodAmounts(card: 500),
  reason: 'Отказ от услуги',
  refundDay: _today,
  shiftId: 's1',
  createdAt: _at,
  createdBy: 'u1',
);

CashSummaryView _view({required bool kkm}) {
  final docs = ShiftDocs(
    payments: <Payment>[_card(refunded: 500)],
    refunds: <PaymentRefund>[_refund],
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
    ],
  );
  return CashSummaryView(
    shift: _shift,
    docs: docs,
    summary: CashSummary.of(
      shift: _shift,
      payments: docs.payments,
      refunds: const <Payment>[],
      withdrawals: const [],
      expenses: docs.expenses,
      refundDocs: docs.refunds,
      kkm: kkm,
    ),
  );
}

List<Override> _printing(FakeReceiptPrinter printer) => <Override>[
  receiptPrinterProvider.overrideWithValue(printer),
  workstationPrefsProvider.overrideWithValue(WorkstationPrefs()),
  pdfBrandProvider.overrideWithValue(PdfBrand.fallback),
];

Widget _cash({
  required bool kkm,
  required FakeReceiptPrinter printer,
  required _FakePayments payments,
  List<PaymentRefund> refunds = const <PaymentRefund>[],
}) => ProviderScope(
  overrides: <Override>[
    authControllerProvider.overrideWith(() => _FakeAuth(_cashier)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    kkmEnabledProvider.overrideWithValue(kkm),
    cashAvailabilityProvider.overrideWithValue(
      CashAvailability(status: CashStatus.open, shift: _shift),
    ),
    currentCashSummaryProvider.overrideWithValue(AsyncData(_view(kkm: kkm))),
    staleOpenShiftsProvider.overrideWith(
      (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
    ),
    specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
    paymentsRepositoryProvider.overrideWithValue(payments),
    refundsRepositoryProvider.overrideWithValue(_FakeRefunds(refunds)),
    ..._printing(printer),
  ],
  child: const MaterialApp(home: PaymentsScreen()),
);

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  expect(f, findsOneWidget, reason: key);
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('Касса: модуль ККМ', () {
    testWidgets('выключен — ни пометок, ни кнопок, ни меню ККМ', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cash(
          kkm: false,
          printer: FakeReceiptPrinter(),
          payments: _FakePayments(const {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('ККМ'), findsNothing);
      expect(find.byTooltip('ККМ: фискальные смены и Z-отчёты'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Чек ККМ'), findsNothing);
      // Деталь платежа — без строк «Чек ККМ».
      await tester.tap(find.text('Асанова Айгуль').first);
      await tester.pumpAndSettle();
      expect(find.text('Платёж'), findsOneWidget);
      expect(find.textContaining('ККМ'), findsNothing);
      // Печать чека есть и в детали.
      expect(find.text('Печать чека'), findsWidgets);
    });

    testWidgets('зеркало: включён — «без чека ККМ», «Чек ККМ», меню ККМ', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(
        _cash(
          kkm: true,
          printer: FakeReceiptPrinter(),
          payments: _FakePayments(const {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('без чека ККМ'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Чек ККМ'), findsOneWidget);
      expect(
        find.byTooltip('ККМ: фискальные смены и Z-отчёты'),
        findsOneWidget,
      );
    });
  });

  group('Касса: повторная печать', () {
    testWidgets('«Печать чека» у платежа — с сервера, с пометкой возврата', (
      tester,
    ) async {
      _wide(tester);
      final printer = FakeReceiptPrinter();
      final payments = _FakePayments(<String, Payment>{
        // На сервере возвращено уже больше, чем в списке на экране:
        // на бумагу идёт серверное.
        'p1': _card(refunded: 700),
      });
      await tester.pumpWidget(
        _cash(kkm: false, printer: printer, payments: payments),
      );
      await tester.pumpAndSettle();
      await _tapKey(tester, 'cash-payment-receipt-p1');
      expect(payments.reads, <(String, bool)>[('p1', true)]);
      final d = printer.docs.single;
      expect(d.kind, ReceiptKind.sale);
      expect(d.refundState?.refunded, 700);
      expect(d.refundState?.full, isFalse);
      expect(d.kkmOn, isFalse);
      expect(d.cashier, 'Иванова Айгуль');
      expect(find.text(kReceiptSentMessage), findsOneWidget);
    });

    testWidgets('«Печать чека возврата» у возврата в операциях кассы', (
      tester,
    ) async {
      _wide(tester);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        _cash(
          kkm: false,
          printer: printer,
          payments: _FakePayments(<String, Payment>{
            'p1': _card(refunded: 500),
          }),
          refunds: <PaymentRefund>[_refund],
        ),
      );
      await tester.pumpAndSettle();
      // У расхода печати чека нет.
      expect(find.byKey(const Key('cash-op-receipt-e1')), findsNothing);
      expect(find.text('Печать чека возврата'), findsOneWidget);
      await _tapKey(tester, 'cash-op-receipt-r1');
      final d = printer.docs.single;
      expect(d.kind, ReceiptKind.refund);
      expect(d.refundId, 'r1');
      expect(d.total, 500);
      expect(d.amounts, const MethodAmounts(card: 500));
      expect(find.text('Чек возврата отправлен на печать'), findsOneWidget);
    });

    testWidgets('нет связи — чек не печатается, сказано почему', (
      tester,
    ) async {
      _wide(tester);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        _cash(
          kkm: false,
          printer: printer,
          payments: _FakePayments(
            const {},
            error: FirebaseException(
              plugin: 'cloud_firestore',
              code: 'unavailable',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapKey(tester, 'cash-payment-receipt-p1');
      expect(printer.docs, isEmpty);
      expect(find.text(kReceiptOfflineMessage), findsOneWidget);
    });

    testWidgets('платёж на сервере не найден — не печатаем по копии экрана', (
      tester,
    ) async {
      _wide(tester);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        _cash(kkm: false, printer: printer, payments: _FakePayments(const {})),
      );
      await tester.pumpAndSettle();
      await _tapKey(tester, 'cash-payment-receipt-p1');
      expect(printer.docs, isEmpty);
      expect(find.text(kReceiptNotFoundMessage), findsOneWidget);
    });

    testWidgets('настройки «Печать чеков» — из шапки Кассы', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _cash(
          kkm: false,
          printer: FakeReceiptPrinter(),
          payments: _FakePayments(const {}),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip('Печать чеков: бумага, копии, автопечать'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Печать чеков'), findsOneWidget);
      expect(find.byKey(const Key('receipt-test-print')), findsOneWidget);
    });
  });

  group('строка операции', () {
    Widget tile(LedgerOperation op) => ProviderScope(
      child: MaterialApp(
        home: Scaffold(body: CashOperationTile(op: op)),
      ),
    );

    testWidgets('оплата — «Печать чека», возврат — «Печать чека возврата», '
        'расход — без печати', (tester) async {
      await tester.pumpWidget(
        tile(
          const LedgerOperation(
            type: LedgerOpType.sale,
            day: '2026-12-03',
            amount: 100,
            collection: 'payments',
            docId: 'p9',
          ),
        ),
      );
      expect(find.text('Печать чека'), findsOneWidget);
      await tester.pumpWidget(
        tile(
          const LedgerOperation(
            type: LedgerOpType.refund,
            day: '2026-12-03',
            amount: 100,
            collection: 'payment_refunds',
            docId: 'r9',
            paymentId: 'p9',
          ),
        ),
      );
      expect(find.text('Печать чека возврата'), findsOneWidget);
      await tester.pumpWidget(
        tile(
          const LedgerOperation(
            type: LedgerOpType.expense,
            day: '2026-12-03',
            amount: 100,
            collection: 'cash_expenses',
            docId: 'e9',
          ),
        ),
      );
      expect(find.textContaining('Печать'), findsNothing);
    });
  });

  group('после возврата — предложение печати чека возврата', () {
    testWidgets('«Печать чека возврата» (Enter), затем «Готово»', (
      tester,
    ) async {
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            authControllerProvider.overrideWith(() => _FakeAuth(_cashier)),
            kkmEnabledProvider.overrideWithValue(false),
            // На сервере — платёж с отметкой возврата и документ возврата
            // со временем, которое поставил сервер.
            paymentsRepositoryProvider.overrideWithValue(
              _FakePayments(<String, Payment>{'p1': _card(refunded: 500)}),
            ),
            refundsRepositoryProvider.overrideWithValue(
              _FakeRefunds(<PaymentRefund>[_refund]),
            ),
            ..._printing(printer),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  // Так возврат приходит из RefundsRepository.refund():
                  // без created_at (его ставит сервер) и с платежом ДО
                  // возврата.
                  onPressed: () => showRefundDoneDialog(
                    context,
                    _card(),
                    PaymentRefund(
                      id: 'r1',
                      paymentId: 'p1',
                      amount: 500,
                      amounts: const MethodAmounts(card: 500),
                      reason: 'Отказ от услуги',
                      refundDay: _today,
                      shiftId: 's1',
                      createdBy: 'u1',
                    ),
                  ),
                  child: const Text('открыть'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть'));
      await tester.pumpAndSettle();
      expect(find.text('Возврат оформлен'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final d = printer.docs.single;
      expect(d.kind, ReceiptKind.refund);
      expect(d.refundId, 'r1');
      expect(d.cashier, 'Иванова Айгуль');
      // Время возврата — с сервера, а не «время не записано».
      expect(d.at, _at);
      expect(receiptMoment(d.at, d.day), isNot(contains('время не записано')));
      expect(find.text('Чек возврата отправлен на печать'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Возврат оформлен'), findsNothing);
      expect(printer.docs, hasLength(1));
    });
  });

  group('Регистратура: чек оплаченного приёма', () {
    Future<void> loadFonts() async {
      Future<ByteData> read(String path) async {
        final bytes = await File(path).readAsBytes();
        return ByteData.view(bytes.buffer);
      }

      await (FontLoader(
        AppTypography.golos,
      )..addFont(read('fonts/GolosText.ttf'))).load();
      await (FontLoader(
        AppTypography.manrope,
      )..addFont(read('fonts/Manrope.ttf'))).load();
    }

    setUpAll(loadFonts);

    final visits = <Visit>[
      Visit(
        id: 'v1',
        mrn: '000123',
        patientName: 'Асанова Айгуль',
        birthYear: 1980,
        serviceName: 'Фиброскан',
        servicePrice: 1500,
        status: kVisitPaid,
        queueNumber: 1,
        day: _today,
        paymentId: 'p1',
      ),
      Visit(
        id: 'v2',
        mrn: '000124',
        patientName: 'Токтогулов Бакыт',
        birthYear: 1975,
        serviceName: 'Приём',
        servicePrice: 900,
        status: kVisitAwaitingPayment,
        queueNumber: 2,
        day: _today,
        // Приём нового потока (с кассой): проверка «не оплачен ли уже» перед
        // окном оплаты ему не нужна.
        registerId: 'reg1',
      ),
    ];

    Widget reception(
      AuthUser user,
      FakeReceiptPrinter printer, {
      bool kkm = false,
      String method = kPayCash,
    }) => ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith(() => _FakeAuth(user)),
        lastPayMethodProvider.overrideWith((ref) => method),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(null),
        ),
        kkmEnabledProvider.overrideWithValue(kkm),
        cashAvailabilityProvider.overrideWithValue(
          CashAvailability(status: CashStatus.open, shift: _shift),
        ),
        todayVisitsProvider.overrideWith(
          (ref) => Stream<List<Visit>>.value(visits),
        ),
        activeServicesProvider.overrideWith(
          (ref) async => const <ServiceItem>[],
        ),
        cabinetsProvider.overrideWith((ref) async => const <Cabinet>[]),
        specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
        paymentsRepositoryProvider.overrideWithValue(
          _FakePayments(<String, Payment>{'p1': _card()}),
        ),
        ..._printing(printer),
      ],
      child: MaterialApp(
        theme: KozTheme.light(),
        home: const Scaffold(body: ReceptionScreen()),
      ),
    );

    const registrar = AuthUser(
      id: 'u1',
      email: 'r@c.kg',
      fullName: 'Иванова Айгуль',
      permissions: <String>[
        'visits.read',
        'visits.update',
        'payments.read',
        'payments.create',
      ],
    );

    testWidgets('у оплаченного — «Печать чека», у ждущего оплаты — нет', (
      tester,
    ) async {
      _wide(tester);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(reception(registrar, printer));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('reception-receipt-v1')), findsOneWidget);
      expect(find.byKey(const Key('reception-receipt-v2')), findsNothing);
      await _tapKey(tester, 'reception-receipt-v1');
      final d = printer.docs.single;
      expect(d.paymentId, 'p1');
      expect(d.kkmOn, isFalse);
      expect(find.text(kReceiptSentMessage), findsOneWidget);
    });

    // Перевод — главный случай: раньше окно «Чек» открывалось только ради
    // номера ККМ (наличные и карта), и при оплате переводом пациент уходил
    // без бумаги.
    for (final (kkm, method) in <(bool, String)>[
      (false, kPayCash),
      (false, kPayTransfer),
      (true, kPayCash),
      (true, kPayTransfer),
    ]) {
      testWidgets('оплата приёма (${kPayMethodLabels[method]}) — окно «Чек» с '
          'печатью (модуль ККМ ${kkm ? 'включён' : 'выключен'})', (
        tester,
      ) async {
        _wide(tester);
        final printer = FakeReceiptPrinter();
        await tester.pumpWidget(
          reception(registrar, printer, kkm: kkm, method: method),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Оплатить'));
        await tester.pumpAndSettle();
        final confirm = find.ancestor(
          of: find.textContaining('Оплатить ·'),
          matching: find.byType(FilledButton),
        );
        expect(confirm, findsOneWidget);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        // Окно «Чек» открылось после оплаты и в Регистратуре.
        expect(find.text('Чек'), findsOneWidget);
        if (kkm && method == kPayCash) {
          // Наличные при модуле ККМ — поле номера, как раньше.
          expect(find.text('Номер чека ККМ'), findsOneWidget);
        } else {
          expect(find.byType(TextField), findsNothing);
          expect(find.textContaining('ККМ'), findsNothing);
        }
        // «Печать чека» в самом окне (у оплаченного приёма в очереди под
        // окном — своя такая же кнопка).
        await tester.tap(
          find.ancestor(
            of: find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('Печать чека'),
            ),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          ),
        );
        await tester.pumpAndSettle();
        final d = printer.docs.single;
        expect(d.paymentId, 'p-new');
        expect(d.kkmOn, kkm);
        expect(d.patientName, 'Токтогулов Бакыт');
        expect(d.amounts.toBreakdown().keys.single, method);
      });
    }

    testWidgets('телефон 375 px: кнопка под плиткой без переполнения', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(reception(registrar, printer));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final tab = find.textContaining('Очередь');
      if (tab.evaluate().isNotEmpty) {
        await tester.tap(tab.first);
        await tester.pumpAndSettle();
      }
      await _tapKey(tester, 'reception-receipt-v1');
      expect(tester.takeException(), isNull);
      expect(printer.docs.single.paymentId, 'p1');
    });

    testWidgets('без права читать платежи — кнопки нет', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        reception(
          const AuthUser(
            id: 'u3',
            email: 'd@c.kg',
            fullName: 'Врач',
            permissions: <String>['visits.read', 'visits.update'],
          ),
          FakeReceiptPrinter(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reception-receipt-v1')), findsNothing);
    });
  });
}
