import 'dart:async';

// K4 фазы 4б «Ибн Сина»: вкладка «К оплате» «Кассы» — посещения, ждущие
// оплаты, для отдельного кассира. Оплата — общим путём (K3).
//
// Firestore нет: список посещений, платежи, касса и хранилище подменены.

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/awaiting_visits_repository.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/pending_payment_attempts.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/awaiting_payment_tab.dart';
import 'package:cadmir/features/payments/presentation/payments_screen.dart';
import 'package:cadmir/features/payments/presentation/pending_payments_banner.dart';
import 'package:cadmir/features/payments/presentation/receipt_print.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';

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
  permissions: <String>[
    'payments.read',
    'payments.create',
    'payments.refund',
    'visits.read',
    'visits.update',
    'services.read',
  ],
);

const _ibn = 'ibn';
const _today = '2026-12-04';

Clinic _clinic({required bool labReception, String id = _ibn}) => Clinic(
  id: id,
  name: labReception ? 'Ибн Сина' : 'Цадмир',
  type: 'lab',
  subtitle: 'Лаборатория',
  modules: kAllModules.toSet()
    ..remove(kModKkm)
    ..remove(kModLabWorkflow)
    ..removeWhere((m) => !labReception && m == kModLabReception),
);

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 0,
  openedAt: DateTime(2026, 12, 4, 8),
  openedBy: 'u1',
  status: kShiftOpen,
);

CashSummaryView _view() {
  const docs = ShiftDocs(payments: <Payment>[]);
  return CashSummaryView(
    shift: _shift,
    docs: docs,
    summary: CashSummary.of(
      shift: _shift,
      payments: const <Payment>[],
      refunds: const <Payment>[],
      withdrawals: const <CashWithdrawal>[],
      expenses: const <CashExpense>[],
    ),
  );
}

Visit _visit(String id, {int no = 3, String day = _today}) => Visit(
  id: id,
  patientId: 'pat-$id',
  mrn: '0001$no',
  patientName: 'Пациент $id',
  birthYear: 1985,
  serviceName: 'ОАК, Глюкоза',
  servicePrice: 700,
  status: kVisitAwaitingPayment,
  queueNumber: no,
  day: day,
  registerId: 'reg1',
  items: const <VisitItem>[
    VisitItem(serviceId: 'oak', name: 'ОАК', price: 300),
    VisitItem(serviceId: 'glu', name: 'Глюкоза', price: 200, qty: 2),
  ],
);

class _Payments implements PaymentsRepository {
  final calls = <Map<String, Object?>>[];
  var _n = 0;

  @override
  String newPaymentId() => 'p-${++_n}';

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
    calls.add(<String, Object?>{
      'visit_id': visitId,
      'payment_id': paymentId,
      'items': items,
      'override_reason': overrideReason,
    });
    return Payment(
      id: paymentId ?? 'p-new',
      patientName: patientName,
      visitId: visitId,
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: method,
      status: kPayPaid,
      day: _today,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app({
  required Clinic? clinic,
  required AwaitingVisitsPage Function(int days) page,
  Stream<AwaitingVisitsPage> Function(int days)? stream,
  _Payments? payments,
  CashAvailability? cash,
  List<int>? requested,
  AuthUser user = _cashier,
}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(clinic)),
    cashAvailabilityProvider.overrideWithValue(
      cash ?? CashAvailability(status: CashStatus.open, shift: _shift),
    ),
    currentCashSummaryProvider.overrideWithValue(AsyncData(_view())),
    staleOpenShiftsProvider.overrideWith(
      (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
    ),
    specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
    awaitingVisitsProvider.overrideWith((ref, days) {
      requested?.add(days);
      return stream?.call(days) ?? Stream<AwaitingVisitsPage>.value(page(days));
    }),
    pendingVisitPaymentsProvider.overrideWith(
      (ref) async => const PendingAttemptsLoad(<PendingVisitPayment>[]),
    ),
    paymentsRepositoryProvider.overrideWithValue(payments ?? _Payments()),
    receiptPrinterProvider.overrideWithValue(FakeReceiptPrinter()),
    workstationPrefsProvider.overrideWithValue(WorkstationPrefs()),
    pdfBrandProvider.overrideWithValue(PdfBrand.fallback),
  ],
  child: const MaterialApp(home: PaymentsScreen()),
);

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() {
    ClinicScope.current = _ibn;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  tearDown(ClinicScope.clear);

  AwaitingVisitsPage one(int _) => AwaitingVisitsPage(
    visits: <Visit>[_visit('v1')],
    scanned: 5,
    truncated: false,
  );

  testWidgets('«Цадмир» (без lab_reception) — вкладки «К оплате» нет', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(clinic: _clinic(labReception: false), page: one),
    );
    await tester.pumpAndSettle();
    expect(find.text('К оплате'), findsNothing);
    expect(find.byType(TabBar), findsNothing);
  });

  testWidgets('клиника ещё неизвестна — вкладки нет (закрыто при '
      'неизвестности)', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_app(clinic: null, page: one));
    await tester.pumpAndSettle();
    expect(find.text('К оплате'), findsNothing);
  });

  testWidgets('документ ЧУЖОЙ клиники — вкладки нет', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true, id: 'other'),
        page: one,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('К оплате'), findsNothing);
  });

  testWidgets('«Ибн Сина»: список, оплата одним платежом со строками '
      'посещения, после оплаты посещение уходит из списка', (tester) async {
    _wide(tester);
    final pay = _Payments();
    await tester.pumpWidget(
      _app(clinic: _clinic(labReception: true), page: one, payments: pay),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.text('Пациент v1'), findsOneWidget);
    expect(find.textContaining('Талон № 3'), findsOneWidget);
    await tester.tap(find.byKey(const Key('awaiting-pay-v1')));
    await tester.pumpAndSettle();
    // Окно оплаты: строки посещения и сумма.
    expect(find.text('Оплата посещения'), findsOneWidget);
    await tester.tap(find.byKey(const Key('visit-pay-submit')));
    await tester.pumpAndSettle();
    expect(pay.calls, hasLength(1));
    expect(pay.calls.single['visit_id'], 'v1');
    final items = pay.calls.single['items']! as List<PaymentItem>;
    expect(items.map((i) => i.service), <String>['ОАК', 'Глюкоза']);
    expect(items.map((i) => i.qty), <int>[1, 2]);
    // Окно «Чек» — как после оплаты в Регистратуре.
    final done = find.text('Готово');
    await tester.tap(
      done.evaluate().isNotEmpty ? done : find.text('Закрыть').last,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('awaiting-visit-v1')), findsNothing);
  });

  // Интеграция фазы 4б: первая версия читала список один раз, и отдельный
  // кассир видел «ждущих оплаты нет», пока не нажмёт «Обновить», хотя
  // пациента уже записали. Сломать: вернуть разовое чтение
  // (FutureProvider) — подмена подписки в этом тесте перестанет
  // собираться, тест покраснеет; вкладка, берущая из подписки только первый
  // ответ, — тоже (второй ответ до экрана не дойдёт).
  testWidgets('список живой: записанный после открытия вкладки пациент '
      'появляется сам, «нет» сменяется списком', (tester) async {
    _wide(tester);
    final pages = StreamController<AwaitingVisitsPage>();
    addTearDown(pages.close);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: one,
        stream: (_) => pages.stream,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pump();
    pages.add(
      const AwaitingVisitsPage(visits: <Visit>[], scanned: 0, truncated: false),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('awaiting-empty')), findsOneWidget);
    pages.add(one(1));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('awaiting-empty')), findsNothing);
    expect(find.text('Пациент v1'), findsOneWidget);
  });

  testWidgets('список не загрузился — причина словами, без текста '
      'исключения, и «это НЕ ноль»', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: one,
        stream: (_) => Stream<AwaitingVisitsPage>.error(
          Exception(
            '[cloud_firestore/permission-denied] Missing or insufficient '
            'permissions.',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.textContaining('это НЕ ноль'), findsOneWidget);
    expect(find.textContaining('Недостаточно прав'), findsOneWidget);
    expect(find.textContaining('cloud_firestore'), findsNothing);
  });

  testWidgets('касса закрыта — кнопки «Оплатить» нет, сказано почему', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: one,
        cash: const CashAvailability(status: CashStatus.closed),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.text('Пациент v1'), findsOneWidget);
    expect(find.byKey(const Key('awaiting-pay-v1')), findsNothing);
    expect(find.text(kAwaitingCashClosed), findsOneWidget);
  });

  testWidgets('без права оплаты — список без кнопки и со словами', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: one,
        user: const AuthUser(
          id: 'u2',
          email: 'd@c.kg',
          fullName: 'Директор',
          permissions: <String>['payments.read', 'visits.read'],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('awaiting-pay-v1')), findsNothing);
    expect(find.textContaining('у вашей роли их нет'), findsOneWidget);
  });

  testWidgets('усечённая выборка — словами; пустая усечённая — «прочитаны '
      'не все», а не «нет»', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: (_) => const AwaitingVisitsPage(
          visits: <Visit>[],
          scanned: 1500,
          truncated: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('awaiting-truncated')), findsOneWidget);
    expect(find.textContaining('Прочитаны последние 1500'), findsOneWidget);
    expect(find.textContaining('прочитаны не все'), findsOneWidget);
    expect(find.textContaining('за период «Сегодня» нет'), findsNothing);
  });

  testWidgets('фильтр периода — запрос за выбранные дни', (tester) async {
    _wide(tester);
    final requested = <int>[];
    await tester.pumpWidget(
      _app(
        clinic: _clinic(labReception: true),
        page: (d) => AwaitingVisitsPage(
          visits: d == 1
              ? const <Visit>[]
              : <Visit>[_visit('old', day: '2026-12-02', no: 9)],
          scanned: 3,
          truncated: false,
        ),
        requested: requested,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('К оплате'));
    await tester.pumpAndSettle();
    expect(find.textContaining('за период «Сегодня» нет'), findsOneWidget);
    await tester.tap(find.byKey(const Key('awaiting-period-3')));
    await tester.pumpAndSettle();
    expect(requested, containsAllInOrder(<int>[1, 3]));
    expect(find.text('Пациент old'), findsOneWidget);
    expect(find.textContaining('02.12.2026'), findsOneWidget);
  });

  group('отбор «ждёт оплаты»', () {
    test('только платные awaiting_payment', () {
      final list = awaitingPaymentOf(<Visit>[
        _visit('a'),
        Visit(
          id: 'free',
          mrn: '1',
          patientName: 'Б',
          birthYear: 1990,
          status: kVisitAwaitingPayment,
          day: _today,
        ),
        Visit(
          id: 'paid',
          mrn: '2',
          patientName: 'В',
          birthYear: 1990,
          servicePrice: 500,
          status: kVisitPaid,
          day: _today,
        ),
      ]);
      expect(list.map((v) => v.id), <String>['a']);
    });
  });
}
