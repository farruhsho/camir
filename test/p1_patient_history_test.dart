// Фаза 1 «Ибн Сина»: разделы «Посещения» и «Платежи и долги» карты
// пациента (сценарий 12 требований — «повторное открытие истории пациента»).
//
// Firestore в тестах нет: чтения подменены целиком. Проверяется то, что
// человек увидит: возвращённый визит — не «Оплачено», усечённая история
// говорит, что она усечена, разделы без права или модуля не появляются и
// ничего не запрашивают.

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/patients/presentation/patient_history_cards.dart';
import 'package:cadmir/features/payments/data/invoices_repository.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visit_journal/data/visit_journal_repository.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal_status.dart';
import 'package:cadmir/features/visit_journal/domain/visit_lab_status.dart';
import 'package:cadmir/features/visit_journal/presentation/visit_row_parts.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Visit visit(String id, String status, {String day = '2026-12-01'}) => Visit(
  id: id,
  patientId: 'pat1',
  mrn: '00012',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceName: 'ОАК',
  servicePrice: 1500,
  status: status,
  day: day,
  paymentId: status == kVisitPaid ? 'pay_$id' : null,
);

Payment payment(String visitId, {num? refunded, String status = kPayPaid}) =>
    Payment.fromMap(<String, dynamic>{
      'id': 'pay_$visitId',
      'visit_id': visitId,
      'patient_id': 'pat1',
      'patient_name': 'Асанова Айгуль',
      'items': <Map<String, dynamic>>[
        <String, dynamic>{'service': 'ОАК', 'price': 1500, 'qty': 1},
      ],
      'total': 1500,
      'method': kPayCash,
      'status': status,
      'day': '2026-12-01',
      'clinic_id': 'c1',
      'refunded_amount': ?refunded,
    });

AuthUser user(List<String> perms) => AuthUser(
  id: 'u1',
  email: 'u@c.kg',
  fullName: 'Сотрудник',
  permissions: perms,
);

const _cashierPerms = <String>[
  'patients.read',
  'visits.read',
  'visits.update',
  'payments.read',
  'payments.create',
];

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(() => ClinicScope.current = null);

  Widget app(
    Widget child, {
    required AuthUser u,
    required _FakeRepo repo,
    _FakeInvoices? invoices,
    Set<String>? modules,
  }) => ProviderScope(
    overrides: <Override>[
      authControllerProvider.overrideWith(() => _FakeAuth(u)),
      currentClinicProvider.overrideWith(
        (ref) => Stream<Clinic?>.value(
          Clinic(
            id: 'c1',
            name: 'Ибн Сина',
            type: 'hepatology',
            subtitle: '',
            modules: modules ?? kAllModules.toSet(),
          ),
        ),
      ),
      visitJournalRepositoryProvider.overrideWithValue(repo),
      invoicesRepositoryProvider.overrideWithValue(invoices ?? _FakeInvoices()),
    ],
    child: MaterialApp(
      home: Scaffold(body: ListView(children: [child])),
    ),
  );

  testWidgets('посещения: возвращённый визит — «Возвращено», усечённая '
      'история — словами и с «Показать ещё»', (tester) async {
    final repo = _FakeRepo(
      visits: <Visit>[visit('v1', kVisitPaid), visit('v2', kVisitPaid)],
      hasMore: true,
      payments: <Payment>[payment('v1', refunded: 1500), payment('v2')],
    );
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Посещения'), findsOneWidget);
    expect(find.widgetWithText(VisitStatusBadge, 'Возвращено'), findsOneWidget);
    expect(find.widgetWithText(VisitStatusBadge, 'Оплачен'), findsOneWidget);
    expect(
      find.text('Показаны последние 2 посещений — есть более ранние.'),
      findsOneWidget,
    );
    expect(find.text('Показать ещё'), findsOneWidget);
  });

  testWidgets('посещения: регистратор без кассы — «возвраты не проверены», '
      'а не «Оплачен»', (tester) async {
    final repo = _FakeRepo(visits: <Visit>[visit('v1', kVisitPaid)]);
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(<String>['patients.read', 'visits.read']),
        repo: repo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(VisitStatusBadge, 'Оплачен'), findsNothing);
    expect(find.textContaining('возвраты не проверены'), findsOneWidget);
    expect(find.text('Посещений в этой клинике не было'), findsNothing);
  });

  // Сверка 09.12, §2 строка 2: этап результатов в карте пациента.
  const approvedLab = <String, VisitLabFacts>{
    'v1': VisitLabFacts.known(
      <LabOrder>[
        LabOrder(
          id: 'o1',
          patientId: 'pat1',
          patientName: 'Пациент',
          visitId: 'v1',
          kind: kOrderKindAnalysis,
          analysisTypeName: 'ОАК',
          status: kOrderResulted,
          day: '2026-12-01',
          resultId: 'a1',
        ),
      ],
      results: <String, LabResultFact>{'a1': LabResultFact(status: 'approved')},
    ),
  };
  final labPerms = <String>[..._cashierPerms, 'orders.read', 'analyses.read'];

  testWidgets('посещения: без «Лабораторного процесса» — назначения не '
      'спрашиваются, прежний «Оплачен»', (tester) async {
    final plain = _FakeRepo(
      visits: <Visit>[visit('v1', kVisitPaid)],
      payments: <Payment>[payment('v1')],
    )..lab = approvedLab;
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(labPerms),
        repo: plain,
        modules: kAllModules.toSet()..remove(kModLabWorkflow),
      ),
    );
    await tester.pumpAndSettle();
    expect(plain.labOnAsked, isFalse);
    expect(find.widgetWithText(VisitStatusBadge, 'Оплачен'), findsOneWidget);
    expect(find.byKey(const Key('patient-visit-lab-line')), findsNothing);
  });

  testWidgets('посещения: результаты утверждены — «Результаты готовы»', (
    tester,
  ) async {
    final repo =
        _FakeRepo(
            visits: <Visit>[visit('v1', kVisitPaid)],
            payments: <Payment>[payment('v1')],
          )
          ..lab = <String, VisitLabFacts>{
            'v1': const VisitLabFacts.known(
              <LabOrder>[
                LabOrder(
                  id: 'o1',
                  patientId: 'pat1',
                  patientName: 'Пациент',
                  visitId: 'v1',
                  kind: kOrderKindAnalysis,
                  analysisTypeName: 'ОАК',
                  status: kOrderResulted,
                  day: '2026-12-01',
                  resultId: 'a1',
                ),
              ],
              results: <String, LabResultFact>{
                'a1': LabResultFact(status: 'approved'),
              },
            ),
          };
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(labPerms),
        repo: repo,
      ),
    );
    await tester.pumpAndSettle();
    expect(repo.labOnAsked, isTrue);
    expect(
      find.widgetWithText(VisitStatusBadge, 'Результаты готовы'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('patient-visit-lab-line')), findsOneWidget);
  });

  testWidgets('посещения: без права или без модуля Регистратуры — раздела '
      'нет и запроса нет', (tester) async {
    final repo = _FakeRepo(visits: <Visit>[visit('v1', kVisitPaid)]);
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(<String>['patients.read']),
        repo: repo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Посещения'), findsNothing);
    expect(repo.visitCalls, 0);

    // Новое дерево: иначе состояние раздела переживёт перерисовку, и второй
    // случай проверял бы не первый запуск, а ничего.
    await tester.pumpWidget(const SizedBox());
    final repo2 = _FakeRepo(visits: <Visit>[visit('v1', kVisitPaid)]);
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo2,
        modules: kAllModules.toSet()..remove(kModReception),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Посещения'), findsNothing);
    expect(repo2.visitCalls, 0);
  });

  testWidgets('посещения: сбой — «это не «пусто»», не «не было»', (
    tester,
  ) async {
    final repo = _FakeRepo(error: StateError('нет связи'));
    await tester.pumpWidget(
      app(
        const PatientVisitsCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('это не «пусто»'), findsOneWidget);
    expect(find.text('Посещений в этой клинике не было'), findsNothing);
  });

  testWidgets('платежи и долги: возврат частичный и полный, открытый долг', (
    tester,
  ) async {
    final repo = _FakeRepo(
      payments: <Payment>[
        payment('v1', refunded: 500),
        payment('v2', refunded: 1500, status: kPayRefunded),
      ],
    );
    final invoices = _FakeInvoices(
      list: <InvoiceBalance>[
        InvoiceBalance(
          invoice: Invoice.fromMap(<String, dynamic>{
            'id': 'inv1',
            'patient_id': 'pat1',
            'patient_name': 'Асанова Айгуль',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{'service': 'УЗИ', 'price': 2000, 'qty': 1},
            ],
            'total': 2000,
            'status': kInvoiceOpen,
            'day': '2026-11-30',
          }),
          paid: 500,
        ),
      ],
    );
    await tester.pumpWidget(
      app(
        const PatientMoneyCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
        invoices: invoices,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Платежи и долги'), findsOneWidget);
    expect(find.textContaining('Возвращено'), findsOneWidget);
    expect(find.textContaining('Возвращён полностью'), findsOneWidget);
    expect(find.textContaining('Долг:'), findsOneWidget);
    expect(find.textContaining('осталось'), findsOneWidget);
    expect(invoices.calls, 1);
  });

  testWidgets('платежи и долги: регистратор без кассы — раздела нет, '
      'запросов нет', (tester) async {
    final repo = _FakeRepo(payments: <Payment>[payment('v1')]);
    final invoices = _FakeInvoices();
    await tester.pumpWidget(
      app(
        const PatientMoneyCard(patientId: 'pat1'),
        u: user(<String>['patients.read', 'visits.read']),
        repo: repo,
        invoices: invoices,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Платежи и долги'), findsNothing);
    expect(repo.paymentCalls, 0);
    expect(invoices.calls, 0);
  });

  testWidgets('платежи: без модуля «Долги» счета не запрашиваются', (
    tester,
  ) async {
    final repo = _FakeRepo(payments: <Payment>[payment('v1')]);
    final invoices = _FakeInvoices();
    await tester.pumpWidget(
      app(
        const PatientMoneyCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
        invoices: invoices,
        modules: kAllModules.toSet()..remove(kModDebts),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Платежи и долги'), findsOneWidget);
    expect(invoices.calls, 0);
    expect(find.textContaining('Долг'), findsNothing);
  });

  // Интеграция фазы 1: счета из кэша устройства раньше давали уверенное
  // «Долгов нет» — оплата или новый счёт с другого компьютера в кэше могли
  // не быть.
  testWidgets('долги из кэша устройства — не «Долгов нет», а со словами', (
    tester,
  ) async {
    final repo = _FakeRepo(payments: <Payment>[payment('v1')]);
    await tester.pumpWidget(
      app(
        const PatientMoneyCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
        invoices: _FakeInvoices(fromCache: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Долгов нет'), findsNothing);
    expect(
      find.text('На этом устройстве открытых долгов нет — сервер не проверен.'),
      findsOneWidget,
    );
    expect(find.textContaining('долги по данным этого устройства'), findsOne);
  });

  testWidgets('долги с сервера — «Долгов нет» без оговорки', (tester) async {
    final repo = _FakeRepo(payments: <Payment>[payment('v1')]);
    await tester.pumpWidget(
      app(
        const PatientMoneyCard(patientId: 'pat1'),
        u: user(_cashierPerms),
        repo: repo,
        invoices: _FakeInvoices(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Долгов нет'), findsOneWidget);
    expect(
      find.textContaining('долги по данным этого устройства'),
      findsNothing,
    );
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.u);

  final AuthUser u;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, u);
}

class _FakeInvoices implements InvoicesRepository {
  _FakeInvoices({this.list = const <InvoiceBalance>[], this.fromCache = false});

  final List<InvoiceBalance> list;

  /// Ответ «из кэша устройства» — как настоящий forPatient без связи.
  final bool fromCache;
  int calls = 0;

  @override
  Future<List<InvoiceBalance>> forPatient(
    String patientId, {
    void Function()? onFromCache,
  }) async {
    calls++;
    if (fromCache) onFromCache?.call();
    return list;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRepo implements VisitJournalRepository {
  _FakeRepo({
    this.visits = const <Visit>[],
    this.hasMore = false,
    this.payments = const <Payment>[],
    this.error,
  });

  final List<Visit> visits;
  final bool hasMore;
  final List<Payment> payments;
  final Object? error;
  int visitCalls = 0;
  int paymentCalls = 0;

  @override
  Future<JournalPage> patientPage(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    visitCalls++;
    if (error != null) throw error!;
    return JournalPage(
      visits: visits,
      hasMore: hasMore,
      cursor: null,
      offline: false,
    );
  }

  @override
  Future<Map<String, VisitMoneyFacts>> moneyFor(
    Iterable<Visit> visits, {
    required bool cashModuleOn,
    required bool canReadPayments,
  }) async => <String, VisitMoneyFacts>{
    for (final v in visits)
      if (visitNeedsMoneyFacts(v, cashModuleOn: cashModuleOn))
        v.id: canReadPayments
            ? VisitMoneyFacts.known(payments)
            : const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess),
  };

  @override
  Future<PaymentsPage> patientPayments(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    paymentCalls++;
    return PaymentsPage(
      payments: payments,
      unreadable: 0,
      hasMore: false,
      cursor: null,
      offline: false,
    );
  }

  @override
  Future<JournalPage> periodPage(
    DateRange range, {
    Set<String>? statuses,
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) => throw UnimplementedError();

  @override
  Future<JournalPage> patientPeriodPage(
    String patientId,
    DateRange range, {
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) => throw UnimplementedError();

  @override
  Future<Map<String, String>?> staffNames() async => null;

  /// Назначения посещений (этап результатов); `labOn` — что спросила карта.
  Map<String, VisitLabFacts> lab = const <String, VisitLabFacts>{};
  bool? labOnAsked;

  @override
  Future<Map<String, VisitLabFacts>> labFor(
    Iterable<Visit> visits, {
    required bool labOn,
    required bool canReadOrders,
    required bool canReadAnalyses,
  }) async {
    labOnAsked = labOn;
    return labOn && canReadOrders ? lab : const <String, VisitLabFacts>{};
  }

  @override
  Future<({Map<String, LabResultFact> facts, LabApprovalGap? gap})> resultFacts(
    List<String> ids,
  ) async => (facts: const <String, LabResultFact>{}, gap: null);
  @override
  Stream<({Map<String, LabResultFact> facts, LabApprovalGap? gap})>
  watchResultFacts(List<String> ids) =>
      Stream.value((facts: const <String, LabResultFact>{}, gap: null));
}
