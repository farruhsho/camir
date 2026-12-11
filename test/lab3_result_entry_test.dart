import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analyses/presentation/lab_result_entry.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analyses/presentation/panel_result_field.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ввод результата по назначению (`openLabResultEntry`, P3/P6) без
/// Firebase: что подставлено из назначения, когда ввод запрещён словами,
/// что уходит в запись и что сказано, если сервер не подтвердил.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _SaveCall {
  _SaveCall(this.done, this.order, this.existing, this.result, this.comment);

  final bool done;
  final ResultOrderLink? order;
  final AnalysisRecord? existing;
  final String? result;
  final String? comment;
}

class _FakeRepo implements AnalysesRepository {
  _FakeRepo({required this.link, this.forOrder = const []});

  final ResultOrderLink? link;
  final List<AnalysisRecord> forOrder;
  final saves = <_SaveCall>[];
  Object? saveError;

  @override
  Future<ResultOrderLink?> orderLink(String orderId) async => link;

  @override
  Future<AnalysisRecordList> listForOrder(String orderId) async =>
      AnalysisRecordList(forOrder);

  @override
  Future<ResultSigner?> currentSigner() async =>
      const ResultSigner(uid: 'tech', name: 'Лаборант Аня');

  @override
  Future<String> saveLabResult({
    AnalysisRecord? existing,
    required ResultSigner signer,
    required bool done,
    ResultOrderLink? order,
    Future<void> Function()? takeInWork,
    String? patientId,
    String? fullName,
    int? birthYear,
    String? phone,
    String? analysisType,
    String? analysisTypeId,
    int? templateVersion,
    String? date,
    String? result,
    List<AnalysisValue>? results,
    AnalysisValue? resultValue,
    bool clearResultValue = false,
    String? labComment,
    Map<String, String>? header,
    Duration ackTimeout = kServerAckTimeout,
  }) async {
    saves.add(_SaveCall(done, order, existing, result, labComment));
    final e = saveError;
    if (e != null) throw e;
    return 'new-id';
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakePatients implements PatientsRepository {
  @override
  Future<Patient> byId(String id) async => Patient(
    id: id,
    mrn: '17',
    lastName: 'Иванов',
    firstName: 'Иван',
    sex: kSexMale,
    birthDate: DateTime(1980, 5, 4),
  );

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

AuthUser _user(String id, List<String> perms) =>
    AuthUser(id: id, email: '$id@c.kg', fullName: id, permissions: perms);

final _tech = _user('tech', permissionsForRole(roleLabTech));
final _head = _user('head', permissionsForRole(roleLabHead));

/// Одиночный вид без утверждённой версии норм — ввод без норм и флагов.
const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
);

const _order = LabOrder(
  id: 'o1',
  patientId: 'p1',
  patientName: 'Иванов Иван',
  kind: kOrderKindAnalysis,
  analysisTypeId: 'glu',
  analysisTypeName: 'Глюкоза',
  status: kOrderCollected,
  day: '2026-12-01',
);

ResultOrderLink _link(String status) => ResultOrderLink(
  orderId: 'o1',
  status: status,
  patientId: 'p1',
  patientName: 'Иванов Иван',
  studyNo: 123,
  studyYear: 2026,
  collectedAtRaw: 'raw',
  collectedAt: DateTime.utc(2026, 12, 1, 3, 15),
  analysisTypeId: 'glu',
  analysisTypeName: 'Глюкоза',
);

AnalysisRecord _existing(String status) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r1',
      'patient_id': 'p1',
      'full_name': 'Иванов Иван',
      'birth_year': 1980,
      'analysis_type': 'Глюкоза',
      'analysis_type_id': 'glu',
      'template_version': null,
      'result': '5.1',
      'date': '2026-12-01',
      'order_id': 'o1',
      'status': status,
    });

Widget _app(_FakeRepo repo, AuthUser user) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    analysesRepositoryProvider.overrideWithValue(repo),
    patientsRepositoryProvider.overrideWithValue(_FakePatients()),
    analysisTypesProvider.overrideWith((ref) async => const [_glu]),
    studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: Consumer(
        builder: (context, ref, _) => TextButton(
          onPressed: () => openLabResultEntry(context, ref, order: _order),
          child: const Text('открыть'),
        ),
      ),
    ),
  ),
);

Future<void> _open(WidgetTester tester, _FakeRepo repo, AuthUser user) async {
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(repo, user));
  await tester.tap(find.text('открыть'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('из назначения подставлены пациент, номер исследования, '
      'время взятия; кнопки «Сохранить черновик» и «Готово»', (tester) async {
    final repo = _FakeRepo(link: _link('collected'));
    await _open(tester, repo, _tech);
    expect(find.textContaining('Иванов Иван'), findsWidgets);
    expect(find.textContaining('Исследование: IBS-26-000123'), findsOneWidget);
    // 03:15 UTC — 09:15 по Бишкеку.
    expect(
      find.textContaining('Материал взят: 01.12.2026 09:15'),
      findsOneWidget,
    );
    expect(find.textContaining('Дата рождения: 04.05.1980'), findsOneWidget);
    expect(find.byType(PanelResultField), findsOneWidget);
    expect(find.byKey(const ValueKey('lab_entry_save_draft')), findsOneWidget);
    expect(find.byKey(const ValueKey('lab_entry_done')), findsOneWidget);
    expect(find.byKey(const ValueKey('lab_entry_comment')), findsOneWidget);
  });

  testWidgets('«Готово» уходит с назначением, значением и комментарием', (
    tester,
  ) async {
    final repo = _FakeRepo(link: _link('collected'));
    await _open(tester, repo, _tech);
    await tester.enterText(
      find
          .descendant(
            of: find.byType(PanelResultField),
            matching: find.byType(TextField),
          )
          .first,
      '7,2',
    );
    await tester.enterText(
      find.byKey(const ValueKey('lab_entry_comment')),
      'гемолиз',
    );
    await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
    await tester.pumpAndSettle();
    final s = repo.saves.single;
    expect(s.done, isTrue);
    expect(s.order?.orderId, 'o1');
    expect(s.order?.studyNo, 123);
    expect(s.existing, isNull);
    expect(s.result, '7.2');
    expect(s.comment, 'гемолиз');
    // Диалог закрыт: записано.
    expect(find.byType(PanelResultField), findsNothing);
  });

  testWidgets('«Готово» без значения — отказ словами, ничего не записано', (
    tester,
  ) async {
    final repo = _FakeRepo(link: _link('collected'));
    await _open(tester, repo, _tech);
    await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
    await tester.pumpAndSettle();
    expect(repo.saves, isEmpty);
    expect(
      find.text('Нет ни одного значения — отметить «Готово» нечего.'),
      findsOneWidget,
    );
  });

  testWidgets('сервер не подтвердил — НЕ «записано»: запись в очереди, '
      'повторять нельзя; диалог остаётся', (tester) async {
    final repo = _FakeRepo(link: _link('in_progress'))
      ..saveError = const WriteNotConfirmed('результат');
    await _open(tester, repo, _tech);
    await tester.enterText(
      find
          .descendant(
            of: find.byType(PanelResultField),
            matching: find.byType(TextField),
          )
          .first,
      '5',
    );
    await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
    await tester.pumpAndSettle();
    expect(find.text(kLabSavePendingText), findsOneWidget);
    expect(find.byType(PanelResultField), findsOneWidget);
  });

  testWidgets('по назначению уже утверждённый — отказ: исправление новой '
      'редакцией (фаза 4)', (tester) async {
    final repo = _FakeRepo(
      link: _link('resulted'),
      forOrder: [_existing('approved')],
    );
    await _open(tester, repo, _tech);
    expect(find.byKey(const ValueKey('lab_entry_refusal')), findsOneWidget);
    expect(find.textContaining('Исправить (новая редакция)'), findsOneWidget);
    expect(find.byType(PanelResultField), findsNothing);
  });

  testWidgets('материал не взят — отказ', (tester) async {
    final repo = _FakeRepo(link: _link('ordered'));
    await _open(tester, repo, _tech);
    expect(find.text(kOrderNotCollectedText), findsOneWidget);
  });

  testWidgets('действующий черновик открывается на правку, а не второй '
      'результат', (tester) async {
    final repo = _FakeRepo(
      link: _link('in_progress'),
      forOrder: [_existing('draft')],
    );
    await _open(tester, repo, _tech);
    expect(find.textContaining('Статус: Черновик'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
    await tester.pumpAndSettle();
    expect(repo.saves.single.existing?.id, 'r1');
    expect(repo.saves.single.done, isTrue);
  });

  // Интеграция фазы 3: «Заведующий лабораторией» получил назначения (PLAN
  // 2.7 п. 9), и «Готово» по «материал взят» у него работает. Отказ без
  // права назначений проверяется на сотруднике, у которого его нет.
  testWidgets('без права назначений «материал взят» не двинуть — кнопки '
      'погашены; у заведующего оно есть', (tester) async {
    final noOrders = _user('no-orders', [
      for (final p in permissionsForRole(roleLabHead))
        if (!p.startsWith('orders.')) p,
    ]);
    final repo = _FakeRepo(link: _link('collected'));
    await _open(tester, repo, noOrders);
    final done = tester.widget<FilledButton>(
      find.byKey(const ValueKey('lab_entry_done')),
    );
    expect(done.onPressed, isNull);
  });

  testWidgets('заведующий двигает «материал взят» результатом', (tester) async {
    final repo = _FakeRepo(link: _link('collected'));
    await _open(tester, repo, _head);
    final done = tester.widget<FilledButton>(
      find.byKey(const ValueKey('lab_entry_done')),
    );
    expect(done.onPressed, isNotNull);
  });
}
