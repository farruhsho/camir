import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/lab_revision.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_tab.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Редакции на экранах (фаза 4): «Исправить (новая редакция)» у
/// утверждённого результата лаборатории — причина, бланк со значениями
/// исправляемого, запись; заменённый в журнале перечёркнут, «Заменён
/// редакцией N (дата, кто)», без печати и меню, со ссылкой на редакцию;
/// редакция — «Редакция N — исправление: …» в журнале и в «Результатах».
/// «Цадмир» (без «Лабораторного процесса») — ни кнопки, ни пункта меню.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _RevisionCall {
  _RevisionCall(this.old, this.done, this.reason, this.values, this.comment);
  final AnalysisRecord old;
  final bool done;
  final String reason;
  final RevisionValues values;
  final String? comment;
}

class _FakeRepo implements AnalysesRepository {
  _FakeRepo(this.records, {this.link});

  final List<AnalysisRecord> records;
  final ResultOrderLink? link;
  final revisions = <_RevisionCall>[];

  @override
  Future<AnalysisRecord?> byId(String id) async {
    for (final r in records) {
      if (r.id == id) return r;
    }
    return null;
  }

  @override
  Future<AnalysisRecordList> listForOrder(String orderId) async =>
      AnalysisRecordList([
        for (final r in records)
          if (r.orderId == orderId) r,
      ]);

  @override
  Future<AnalysisRecordList> listForPatient(
    String patientId, {
    String? fullName,
  }) async => AnalysisRecordList(records);

  @override
  Future<ResultOrderLink?> orderLink(String orderId) async => link;

  @override
  Future<ResultSigner?> currentSigner() async =>
      const ResultSigner(uid: 'tech2', name: 'Лаборант Белла');

  @override
  Future<String> saveLabRevision({
    required AnalysisRecord old,
    required ResultSigner signer,
    required bool done,
    required String reason,
    required RevisionValues values,
    String? labComment,
    Map<String, String>? header,
    Duration ackTimeout = kServerAckTimeout,
  }) async {
    revisions.add(_RevisionCall(old, done, reason, values, labComment));
    return 'r2';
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

AuthUser _user(String id, List<String> perms) => AuthUser(
  id: id,
  email: '$id@c.kg',
  fullName: 'ФИО $id',
  permissions: perms,
);

final _tech = _user('tech2', permissionsForRole(roleLabTech));
final _doctor = _user('doc', permissionsForRole(roleDoctor));

const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
);

/// Результат лаборатории по назначению o1 (нормы не утверждены — бланк
/// без версии норм, чтобы тест не читал версию).
AnalysisRecord _lab(
  String id, {
  String status = 'approved',
  String? supersededById,
  String? supersedesId,
  int? revision,
  String result = '5.0',
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'patient_id': 'p1',
  'full_name': 'Иванов Иван',
  'birth_year': 1980,
  'analysis_type': 'Глюкоза',
  'analysis_type_id': 'glu',
  'template_version': null,
  'result': result,
  'date': '2026-12-01',
  'order_id': 'o1',
  'visit_id': 'v1',
  'study_no': 123,
  'study_year': 2026,
  'status': status,
  'voided': false,
  'performed_by': 'tech',
  'performed_by_name': 'Лаборант Аня',
  if (status == 'approved') ...<String, dynamic>{
    'approved_by': 'head',
    'approved_by_name': 'Заведующая Ольга',
    'approved_at': DateTime.utc(2026, 12, 1, 6),
  },
  if (supersededById != null) ...<String, dynamic>{
    'superseded_by_id': supersededById,
    'superseded_by': 'tech2',
    'superseded_at': DateTime.utc(2026, 12, 2, 4, 30),
  },
  if (supersedesId != null) ...<String, dynamic>{
    'supersedes_id': supersedesId,
    'correction_reason': 'ошибка ввода: 50 вместо 5,0',
  },
  'revision': ?revision,
});

/// Запись «Цадмир»: без статуса и ключа версии.
AnalysisRecord _cadmir(String id) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'full_name': 'Пациент $id',
  'birth_year': 1980,
  'analysis_type': 'Глюкоза',
  'result': '5.0',
  'date': '2026-12-01',
  'analysis_type_id': 'glu',
});

const _link = ResultOrderLink(
  orderId: 'o1',
  status: 'resulted',
  patientId: 'p1',
  patientName: 'Иванов Иван',
  visitId: 'v1',
  studyNo: 123,
  studyYear: 2026,
  analysisTypeId: 'glu',
  analysisTypeName: 'Глюкоза',
  resultId: 'r1',
);

Widget _screen({
  required AuthUser user,
  required LabWorkflowState state,
  required List<AnalysisRecord> records,
  _FakeRepo? repo,
  Widget? home,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    labWorkflowStateProvider.overrideWithValue(state),
    labWorkflowOnProvider.overrideWithValue(state == LabWorkflowState.on),
    activeAnalysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysesListProvider.overrideWith(
      (ref) async => AnalysisRecordList(records),
    ),
    analysesRepositoryProvider.overrideWithValue(
      repo ?? _FakeRepo(records, link: _link),
    ),
    patientsRepositoryProvider.overrideWithValue(_FakePatients()),
    pdfBrandProvider.overrideWithValue(
      const PdfBrand(title: 'Клиника', subtitle: ''),
    ),
    studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
    labResultsWorklistProvider.overrideWith(
      (ref) async => AnalysisRecordList([
        for (final r in records)
          if (r.status == 'draft' || r.status == 'done') r,
      ]),
    ),
  ],
  child: MaterialApp(
    home: home == null ? const AnalysesScreen() : Scaffold(body: home),
  ),
);

Future<void> _wide(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 2200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const _reviseLabel = 'Исправить (новая редакция)';

Future<Set<String>> _menu(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('tile_menu_$id')));
  await tester.pumpAndSettle();
  final items = <String>{
    for (final t in [
      'Привязать к карте',
      'Изменить',
      'Печать',
      'Погасить',
      _reviseLabel,
    ])
      if (find.text(t).evaluate().isNotEmpty) t,
  };
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
  return items;
}

void main() {
  group('Лаборатория: «Исправить (новая редакция)»', () {
    testWidgets('у утверждённого лаборант видит пункт меню и кнопку '
        'карточки; врач без ввода — нет', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(user: _tech, state: LabWorkflowState.on, records: [_lab('r1')]),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'r1'), {'Печать', _reviseLabel});
      await tester.tap(find.text('Иванов Иван'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail_revise')), findsOneWidget);

      await tester.pumpWidget(
        _screen(
          user: _doctor,
          state: LabWorkflowState.on,
          records: [_lab('r1')],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'r1'), {'Печать'});
    });

    testWidgets('черновик и «готово» исправлять редакцией нечего — они '
        'правятся на месте', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [_lab('d', status: 'draft')],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'd'), isNot(contains(_reviseLabel)));
    });

    testWidgets('причина → бланк со значениями исправляемого → «Готово»: '
        'редакция записана с причиной и значениями', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo([_lab('r1')], link: _link);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [_lab('r1')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tile_menu_r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_reviseLabel));
      await tester.pumpAndSettle();
      // Причина короче 5 символов не принимается (как в правилах).
      await tester.enterText(
        find.byKey(const Key('reason-dialog-field')),
        'ош',
      );
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('reason-dialog-confirm')),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const Key('reason-dialog-field')),
        'ошибка ввода',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
      await tester.pumpAndSettle();
      // Бланк редакции: номер, причина, что исправляется.
      expect(
        find.textContaining('Исправление: Глюкоза — редакция 2'),
        findsOneWidget,
      );
      expect(
        find.textContaining('2 — исправление: ошибка ввода'),
        findsOneWidget,
      );
      expect(
        find.textContaining('утвердил(а) Заведующая Ольга'),
        findsOneWidget,
      );
      expect(find.text('Черновик редакции'), findsOneWidget);
      // «Готово» без единой правки — отказ словами, ничего не записано
      // (интеграция фазы 4а): редакция сразу вывела бы утверждённый
      // результат из учёта ради его же копии.
      await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
      await tester.pumpAndSettle();
      expect(repo.revisions, isEmpty);
      expect(
        find.textContaining('Редакция не отличается от утверждённого'),
        findsOneWidget,
      );
      // Исправлен комментарий — редакция записывается.
      await tester.enterText(
        find.byKey(const ValueKey('lab_entry_comment')),
        'Гемолиз',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
      await tester.pumpAndSettle();
      final call = repo.revisions.single;
      expect(call.old.id, 'r1');
      expect(call.done, isTrue);
      expect(call.reason, 'ошибка ввода');
      // Бланк не трогали — значения исправляемого как есть.
      expect(call.values.result, '5.0');
      expect(call.comment, 'Гемолиз');
      expect(find.textContaining('Редакция 2 записана'), findsOneWidget);
    });

    testWidgets('исправлено значение — в редакцию уходит новое (строка и '
        'снимок одиночного), черновиком', (tester) async {
      // Ветка «бланк правили» _saveRevision (проверка интеграции фазы 4а:
      // была без теста).
      await _wide(tester);
      final repo = _FakeRepo([_lab('r1')], link: _link);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [_lab('r1')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tile_menu_r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_reviseLabel));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('reason-dialog-field')),
        'ошибка ввода',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '6,1');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('lab_entry_save_draft')));
      await tester.pumpAndSettle();
      final call = repo.revisions.single;
      expect(call.done, isFalse);
      expect(call.values.result, '6.1');
      expect(call.values.resultValue?.value, 6.1);
      expect(call.values.results, isEmpty);
    });
  });

  group('Заменённый и редакция в журнале', () {
    final old = _lab('r1', supersededById: 'r2');
    final rev = _lab('r2', status: 'draft', supersedesId: 'r1', revision: 2);

    testWidgets('заменённый перечёркнут, «Заменён редакцией 2 · дата · '
        'кто», меню нет; у редакции — номер и причина', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(user: _tech, state: LabWorkflowState.on, records: [old, rev]),
      );
      await tester.pumpAndSettle();
      expect(find.text('заменён'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tile_superseded_r1')))
            .data,
        // 04:30 UTC — 10:30 по Бишкеку; начал редакцию вошедший.
        'Заменён редакцией 2 · 02.12.2026 10:30 · ФИО tech2',
      );
      expect(find.byKey(const ValueKey('tile_menu_r1')), findsNothing);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tile_revision_r2')))
            .data,
        'Редакция 2 — исправление: ошибка ввода: 50 вместо 5,0',
      );
      // Перечёркнутое имя у заменённого.
      final names = tester.widgetList<Text>(find.text('Иванов Иван')).toList();
      expect(
        names.where((t) => t.style?.decoration == TextDecoration.lineThrough),
        hasLength(1),
      );
    });

    testWidgets('карточка заменённого: «Заменён» первым, учёт словами, '
        'печати нет, ссылка на редакцию и история редакций', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(user: _tech, state: LabWorkflowState.on, records: [old]),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Иванов Иван'));
      await tester.pumpAndSettle();
      expect(find.text('Заменён редакцией 2'), findsWidgets);
      expect(
        find.textContaining(
          'Не участвует в расчётах, графиках, выгрузке и '
          'печати',
        ),
        findsOneWidget,
      );
      expect(find.text('Печать'), findsNothing);
      expect(find.byKey(const ValueKey('detail_revise')), findsNothing);
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(
        find.byKey(const ValueKey('detail_open_revision')),
        findsOneWidget,
      );
      expect(find.text('История редакций'), findsOneWidget);
    });

    testWidgets('«Результаты»: редакция в работе — с номером и причиной', (
      tester,
    ) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [old, rev],
          home: const LabResultsTab(),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Редакция 2 — исправление: ошибка ввода'),
        findsOneWidget,
      );
    });
  });

  group('«Цадмир» — без изменений', () {
    testWidgets('запись «Цадмир»: ни пункта меню, ни кнопки карточки, ни '
        'строк редакций', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.off,
          records: [_cadmir('c')],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'c'), {
        'Привязать к карте',
        'Изменить',
        'Печать',
        'Погасить',
      });
      await tester.tap(find.text('Пациент c'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail_revise')), findsNothing);
      expect(find.textContaining('Редакция'), findsNothing);
      expect(find.textContaining('Заменён'), findsNothing);
      expect(find.text('История редакций'), findsNothing);
    });

    testWidgets('модуль выключен: и у утверждённой записи лаборатории '
        'пункта «Исправить» нет', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.off,
          records: [_lab('r1')],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'r1'), isNot(contains(_reviseLabel)));
    });

    test('модель «Цадмир»: ни одного ключа редакции, учёт — как раньше', () {
      final c = _cadmir('c');
      final j = c.toJson();
      for (final k in [
        'supersedes_id',
        'superseded_by_id',
        'superseded_at',
        'superseded_by',
        'revision',
        'correction_reason',
      ]) {
        expect(j.containsKey(k), isFalse, reason: k);
      }
      expect(c.isSuperseded, isFalse);
      expect(c.isRevision, isFalse);
      expect(c.outOfUse, isFalse);
      expect(c.isUsable, isTrue);
      expect(revisionLine(c), isNull);
      expect(supersededLine(c), isNull);
      expect(canStartRevision(c, _tech, labWorkflow: false), isFalse);
      // Погашенная запись «Цадмир» выбывает как раньше.
      expect(c.copyWith(voided: true).outOfUse, isTrue);
    });
  });
}
