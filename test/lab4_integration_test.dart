import 'dart:io';

import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_revision.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analyses/presentation/lab_result_entry.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/service_costing/data/service_materials_repository.dart';
import 'package:cadmir/features/service_costing/domain/auto_writeoff.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Интеграция фазы 4а «Ибн Сина»: что нашли проверяющие после сборки
/// трёх групп (редакции, документы, правила) и как это закрыто на клиенте.
/// Каждая проверка — дефект, который был в собранном коде; сторожа
/// проверены поломкой (scratchpad интеграции, `integ/dmut`).
///
/// * Повторное списание материалов: с фазы 4 у создания результата правка
///   назначения есть всегда (замок `result_id`), и списание по «нужна ли
///   правка назначения» шло второй раз за одну пробирку.
/// * Редакция без изменений выводила утверждённый результат из учёта ради
///   его же копии.
/// * Черновик редакции гасил лаборант без `analyses.approve` — и тем самым
///   утверждённый результат, который гасить ему нельзя.
/// * Прежний бланк говорил «бланк по исправленной редакции ещё не выдан»,
///   когда бланк выдан по более поздней редакции или редакция погашена.
/// * Пометка «Заменён» на дубликате и в Word-копии не была ничем закреплена.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeRepo implements AnalysesRepository {
  _FakeRepo({required this.link, this.forOrder = const []});

  final ResultOrderLink link;
  final List<AnalysisRecord> forOrder;
  final saves = <bool>[];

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
    saves.add(done);
    return 'new-id';
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeMaterials implements ServiceMaterialsRepository {
  final writeOffs = <String>[];

  @override
  Future<WriteOffOutcome> writeOffFor({
    required String serviceId,
    required String reason,
    int times = 1,
  }) async {
    writeOffs.add(serviceId);
    return const WriteOffOutcome(written: [], failed: []);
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

const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
);

LabOrder _order(String status) => LabOrder(
  id: 'o1',
  patientId: 'p1',
  patientName: 'Иванов Иван',
  kind: kOrderKindAnalysis,
  analysisTypeId: 'glu',
  analysisTypeName: 'Глюкоза',
  status: status,
  day: '2026-12-01',
);

ResultOrderLink _link(String status, {String? resultId}) => ResultOrderLink(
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
  serviceId: 'svc-glu',
  resultId: resultId,
);

AnalysisRecord _rec(Map<String, dynamic> over) =>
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
      'status': 'approved',
      ...over,
    });

Future<_FakeMaterials> _enterDone(
  WidgetTester tester, {
  required String orderStatus,
  List<AnalysisRecord> forOrder = const [],
  String? lockId,
}) async {
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = _FakeRepo(
    link: _link(orderStatus, resultId: lockId),
    forOrder: forOrder,
  );
  final materials = _FakeMaterials();
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_tech)),
        analysesRepositoryProvider.overrideWithValue(repo),
        patientsRepositoryProvider.overrideWithValue(_FakePatients()),
        serviceMaterialsRepositoryProvider.overrideWithValue(materials),
        analysisTypesProvider.overrideWith((ref) async => const [_glu]),
        studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () =>
                  openLabResultEntry(context, ref, order: _order(orderStatus)),
              child: const Text('открыть'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('открыть'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, '7,2');
  await tester.tap(find.byKey(const ValueKey('lab_entry_done')));
  await tester.pumpAndSettle();
  expect(repo.saves, [true], reason: 'результат «Готово» записан');
  return materials;
}

/// Код без строк-комментариев — сторожа читают исходник.
String _code(String path) => File(path)
    .readAsStringSync()
    .replaceAll('\r\n', '\n')
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

/// Тело метода [name] файла [code] — от сигнатуры до следующего члена класса
/// с тем же отступом.
String _body(String code, String signature) {
  final start = code.indexOf(signature);
  if (start < 0) throw StateError('нет «$signature»');
  final rest = code.substring(start + signature.length);
  final end = RegExp(
    r'\n  (Future|void|bool|String|static|final|[A-Z]\w*[<( ])',
  ).firstMatch(rest);
  return rest.substring(0, end?.start ?? rest.length);
}

/// Проблемы проводки пометки «Заменён» в печати дубликата и Word-копии.
List<String> replacedWiringProblems({
  required String printCode,
  required String docxSaveCode,
}) {
  final problems = <String>[];
  final dup = _body(printCode, 'Future<void> _duplicateOf(');
  if (!RegExp(
    r'labBlankContentFromIssue\([^;]*replaced:\s*replaced',
  ).hasMatch(dup)) {
    problems.add('дубликат: пометка «Заменён» не передана в содержание');
  }
  if (!RegExp(
    r'replacementInfo\([^;]*supersededById:\s*fresh\.supersededById',
  ).hasMatch(dup)) {
    problems.add('дубликат: цепочка редакций не передана (supersededById)');
  }
  if (!RegExp(
    r'replacementInfo\([^;]*orderId:\s*fresh\.orderId',
  ).hasMatch(dup)) {
    problems.add('дубликат: назначение исследования не передано (orderId)');
  }
  if (!RegExp(
    r'buildLabBlankDocx\([^;]*replaced:\s*plan\.replaced',
  ).hasMatch(docxSaveCode)) {
    problems.add('Word-копия: пометка «Заменён» не передана');
  }
  if (!RegExp(
    r'replacementInfo\([^;]*supersededById:\s*analysis\.supersededById',
  ).hasMatch(docxSaveCode)) {
    problems.add('Word-копия: цепочка редакций не передана (supersededById)');
  }
  if (!RegExp(
    r'replacementInfo\([^;]*orderId:\s*analysis\.orderId',
  ).hasMatch(docxSaveCode)) {
    problems.add('Word-копия: назначение исследования не передано (orderId)');
  }
  return problems;
}

/// Проблемы проводки выданного предшественника (`issued_ancestor_id`, ревью
/// фазы 4а) в репозитории анализов. Пакеты пишутся в Firestore и юнит-тестом
/// не запускаются; без этой проводки правила отклоняют результат, вносимый
/// заново после погашенного выданного, и редакцию выданного.
List<String> ancestorWiringProblems(String repoCode) {
  final problems = <String>[];
  final save = _body(repoCode, 'Future<String> saveLabResult(');
  if (!RegExp(r"'issued_ancestor_id':\s*\?issuedAncestorId").hasMatch(save)) {
    problems.add('результат заново: предшественник не пишется');
  }
  final fresh = _body(repoCode, '_freshOrderForCreate(String orderId)');
  if (!RegExp(
    r'issuedAncestorAfter\(\s*prev,\s*prevIssued:\s*await _issued\(prev\.id\)',
  ).hasMatch(fresh)) {
    problems.add('результат заново: маркер погашенного не читается');
  }
  final rev = _body(repoCode, 'Future<String> saveLabRevision(');
  if (!rev.contains('final oldIssued = await _issued(fresh.id);') ||
      !RegExp(r'oldIssued:\s*oldIssued').hasMatch(rev)) {
    problems.add('редакция: маркер исправляемого не читается');
  }
  return problems;
}

void main() {
  group('Выданный предшественник — проводка репозитория (ревью фазы 4а)', () {
    final repo = _code('lib/features/analyses/data/analyses_repository.dart');

    test('проводка на месте', () {
      expect(ancestorWiringProblems(repo), isEmpty);
    });

    test('сторож видит поломку (самопроверка)', () {
      expect(
        ancestorWiringProblems(
          repo.replaceFirst(
            RegExp(r"'issued_ancestor_id':\s*\?issuedAncestorId,"),
            '',
          ),
        ),
        contains(contains('не пишется')),
      );
      expect(
        ancestorWiringProblems(
          repo.replaceFirst(
            RegExp(r'oldIssued:\s*oldIssued'),
            'oldIssued: false',
          ),
        ),
        contains(contains('редакция')),
      );
      expect(
        ancestorWiringProblems(
          repo.replaceFirst('await _issued(prev.id)', 'false'),
        ),
        contains(contains('маркер погашенного')),
      );
    });
  });

  group('Списание материалов — одно на назначение', () {
    test('закрывает назначение только переход в «результат внесён»', () {
      for (final s in ['collected', 'paid', 'in_progress']) {
        expect(
          orderClosedByResult(orderStatus: s, done: true),
          isTrue,
          reason: s,
        );
        expect(orderClosedByResult(orderStatus: s, done: false), isFalse);
      }
      // Назначение уже закрыто прежним (погашенным) результатом или
      // исправляется редакцией — замок переставляется, но списания нет.
      expect(orderClosedByResult(orderStatus: 'resulted', done: true), isFalse);
      expect(
        orderClosedByResult(orderStatus: 'cancelled', done: true),
        isFalse,
      );
    });

    testWidgets('внесён заново после гашения по закрытому назначению — '
        'материалы НЕ списываются второй раз', (tester) async {
      final voided = _rec(<String, dynamic>{
        'id': 'r0',
        'status': 'done',
        'voided': true,
        'void_reason': 'Внесено по ошибке',
      });
      final m = await _enterDone(
        tester,
        orderStatus: 'resulted',
        forOrder: [voided],
        lockId: 'r0',
      );
      expect(m.writeOffs, isEmpty);
    });

    testWidgets('зеркало: «Готово» закрывает назначение — списание одно', (
      tester,
    ) async {
      final m = await _enterDone(tester, orderStatus: 'collected');
      expect(m.writeOffs, ['svc-glu']);
    });
  });

  group('Редакция без изменений не заводится', () {
    final old = _rec(<String, dynamic>{
      'lab_comment': 'Гемолиз',
      'results': [
        {'code': 'ALT', 'name': 'АЛТ', 'value': 90},
      ],
    });

    test(
      'те же значения и комментарий — «ничего не меняет»; иначе — меняет',
      () {
        expect(
          revisionChangesNothing(
            old,
            RevisionValues.copyOf(old),
            labComment: ' Гемолиз ',
          ),
          isTrue,
        );
        expect(
          revisionChangesNothing(
            old,
            RevisionValues.copyOf(old),
            labComment: 'Без гемолиза',
          ),
          isFalse,
        );
        expect(
          revisionChangesNothing(
            old,
            RevisionValues(
              result: old.result,
              results: const [
                AnalysisValue(code: 'ALT', name: 'АЛТ', value: 9),
              ],
            ),
            labComment: 'Гемолиз',
          ),
          isFalse,
        );
        expect(
          revisionChangesNothing(
            old,
            const RevisionValues(result: '5.2'),
            labComment: 'Гемолиз',
          ),
          isFalse,
        );
      },
    );

    test('сборка пакета отказывает словами', () {
      final plan = buildRevisionWrites(
        old,
        RevisionValues.copyOf(old),
        'ошибка ввода',
        const ResultSigner(uid: 'tech', name: 'Лаборант Аня'),
        newId: 'r2',
        order: _link('resulted', resultId: 'r1'),
        forOrder: [old],
        clinicId: 'ibs',
        done: true,
        serverTime: 0,
        oldIssued: false,
        labComment: 'Гемолиз',
      );
      expect(plan.refusal, kRevisionUnchangedText);
      expect(plan.newResult, isNull);
    });
  });

  group('Гашение редакции — как утверждённого', () {
    final draftRevision = _rec(<String, dynamic>{
      'id': 'r2',
      'status': 'draft',
      'supersedes_id': 'r1',
      'revision': 2,
      'correction_reason': 'Ошибка ввода',
    });
    final draft = _rec(<String, dynamic>{'id': 'r3', 'status': 'draft'});

    test('лаборант редакцию не гасит, заведующий — гасит; обычный черновик '
        'лаборант гасит', () {
      expect(canVoid(draftRevision, _tech, labWorkflow: true), isFalse);
      expect(canVoid(draftRevision, _head, labWorkflow: true), isTrue);
      expect(canVoid(draft, _tech, labWorkflow: true), isTrue);
    });
  });

  group('Прежний бланк после исправления — что сказано', () {
    test('действующий бланк выдан без «взамен» этого — его номер', () {
      const r = LabBlankReplacement(
        revision: 2,
        currentNumber: '2026-000077',
        currentRevision: 3,
      );
      expect(r.registerLine, contains('№ 2026-000077 (редакция 3)'));
      expect(r.registerLine, contains('без пометки «взамен»'));
      expect(r.registerLine, isNot(contains('ещё не выдан')));
      expect(r.blankLine, contains('№ 2026-000077'));
    });

    test('исправившая редакция погашена — «действующего результата нет»', () {
      const r = LabBlankReplacement(
        revision: 2,
        voidedRevision: 2,
        voidReason: 'Редакция начата по ошибке',
      );
      expect(r.registerLine, contains('редакция 2 погашена'));
      expect(r.registerLine, contains('Редакция начата по ошибке'));
      expect(r.registerLine, contains('действующего результата'));
      expect(r.registerLine, isNot(contains('ещё не выдан')));
      expect(r.blankLine, contains('погашена'));
    });

    test('ничего дальше нет — «ещё не выдан» (как раньше)', () {
      expect(
        const LabBlankReplacement(revision: 2).registerLine,
        contains('ещё не выдан'),
      );
    });
  });

  // Ревью фазы 4а: путь по цепочке редакций останавливался на первом
  // выданном бланке и на погашенной редакции. Теперь — все результаты
  // назначения: действующий бланк — только у действующего результата.
  group('Что с исследованием сейчас (resolveBlankReplacement)', () {
    // r1 — результат бланка A (заменён r2).
    AnalysisRecord res(
      String id, {
      int? revision,
      String? supersedes,
      String? next,
      bool voided = false,
      String status = 'approved',
    }) => _rec(<String, dynamic>{
      'id': id,
      'status': status,
      'supersedes_id': ?supersedes,
      'revision': ?revision,
      'superseded_by_id': ?next,
      if (voided) ...<String, dynamic>{
        'voided': true,
        'void_reason': 'Редакция начата по ошибке',
      },
    });
    Future<LabBlankReplacement> resolve(
      List<AnalysisRecord> results,
      Map<String, String> issued, {
      String? direct,
      String? orderId = 'o1',
      int limit = 20,
    }) => resolveBlankReplacement(
      revision: 2,
      supersededById: 'r2',
      orderId: orderId,
      direct: () async => direct == null
          ? null
          : LabIssueRecord(
              id: 'i-$direct',
              number: direct,
              kind: 'replacement',
            ),
      resultsOfOrder: (_) async => results,
      issuedNumberOf: (id) async => issued[id],
      limit: limit,
    );
    final r1 = res('r1', next: 'r2');

    test('r2 → r3 (выдан № 77, заменён r4) → r4 (выдан № 99): действующий '
        '— № 99, а не № 77', () async {
      final r = await resolve(
        [
          r1,
          res('r2', revision: 2, supersedes: 'r1', next: 'r3'),
          res('r3', revision: 3, supersedes: 'r2', next: 'r4'),
          res('r4', revision: 4, supersedes: 'r3'),
        ],
        {'r3': '2026-000077', 'r4': '2026-000099'},
        direct: '2026-000077',
      );
      expect(r.currentNumber, '2026-000099');
      expect(r.currentRevision, 4);
      expect(r.registerLine, contains('выдан № 2026-000077 взамен'));
      expect(
        r.registerLine,
        contains('действующий бланк — № 2026-000099 (редакция 4)'),
      );
      expect(
        r.registerLine,
        isNot(contains('действующий бланк — № 2026-000077')),
      );
      expect(r.blankLine, contains('№ 2026-000099'));
    });

    test('редакция погашена, результат внесён заново и выдан — его номер, '
        'а не «действующего результата нет»', () async {
      final results = [
        r1,
        res('r2', revision: 2, supersedes: 'r1', voided: true),
        res('r3'),
      ];
      final issued = await resolve(results, {
        'r3': '2026-000080',
      }, direct: '2026-000080');
      expect(issued.byNumber, '2026-000080');
      expect(issued.currentReentered, isTrue);
      expect(issued.registerLine, contains('выдан № 2026-000080'));
      expect(issued.registerLine, contains('внесён заново'));
      expect(issued.registerLine, isNot(contains('действующего результата')));
      expect(issued.blankLine, isNot(contains('действующего результата')));
      // Ещё не выдан — так и сказано, но действующий результат есть.
      final pending = await resolve(results, {});
      expect(pending.currentRevision, 1);
      expect(pending.registerLine, contains('результат внесён заново'));
      expect(pending.registerLine, contains('ещё не выдан'));
      expect(pending.registerLine, isNot(contains('действующего результата')));
    });

    test(
      'погашена и ничего не внесено — «действующего результата нет», с '
      'причиной; бланк погашенной «взамен» назван, но не действующим',
      () async {
        final results = [
          r1,
          res('r2', revision: 2, supersedes: 'r1', voided: true),
        ];
        final none = await resolve(results, {});
        expect(none.voidedRevision, 2);
        expect(none.registerLine, contains('редакция 2 погашена'));
        expect(none.registerLine, contains('Редакция начата по ошибке'));
        expect(none.registerLine, contains('действующего результата'));
        final withBlank = await resolve(results, {
          'r2': '2026-000078',
        }, direct: '2026-000078');
        expect(withBlank.registerLine, contains('выдан № 2026-000078 взамен'));
        expect(withBlank.registerLine, contains('действующего результата'));
        expect(withBlank.registerLine, isNot(contains('действующий бланк')));
      },
    );

    test('конец цепочки без бланка — «ещё не выдан»', () async {
      final r = await resolve([
        r1,
        res('r2', revision: 2, supersedes: 'r1', status: 'draft'),
      ], {});
      expect(r.lookupFailed, isFalse);
      expect(r.currentNumber, isNull);
      expect(r.currentRevision, 2);
      expect(r.registerLine, contains('ещё не выдан'));
    });

    test('два действующих, оборванная цепочка, петля, длинно, нет назначения '
        '— «не прочитан», а не догадка', () async {
      expect(
        (await resolve([
          r1,
          res('r2', revision: 2, supersedes: 'r1'),
          res('rx'),
        ], {})).lookupFailed,
        isTrue,
      );
      expect((await resolve([r1], {})).lookupFailed, isTrue);
      expect(
        (await resolve([
          r1,
          res('r2', revision: 2, next: 'r3'),
          res('r3', revision: 3, next: 'r2'),
        ], {})).lookupFailed,
        isTrue,
      );
      expect(
        (await resolve(
          [
            r1,
            res('r2', revision: 2, next: 'r3'),
            res('r3', revision: 3, next: 'r4'),
            res('r4', revision: 4),
          ],
          {},
          limit: 2,
        )).lookupFailed,
        isTrue,
      );
      final noOrder = await resolve(
        [r1],
        {},
        orderId: null,
        direct: '2026-000050',
      );
      expect(noOrder.lookupFailed, isTrue);
      expect(noOrder.registerLine, contains('не прочитан'));
    });
  });

  group('Пометка «Заменён» доходит до дубликата и Word-копии', () {
    final printCode = _code(
      'lib/features/lab_docs/presentation/lab_blank_print.dart',
    );
    final docxCode = _code(
      'lib/features/lab_docs/docx/lab_blank_docx_save.dart',
    );

    test('проводка на месте', () {
      expect(
        replacedWiringProblems(printCode: printCode, docxSaveCode: docxCode),
        isEmpty,
      );
    });

    test('сторож видит поломку (самопроверка)', () {
      final noDupMark = printCode.replaceFirst(
        RegExp(r'replaced:\s*replaced,'),
        '',
      );
      expect(
        replacedWiringProblems(printCode: noDupMark, docxSaveCode: docxCode),
        contains(contains('дубликат: пометка')),
      );
      final noDocxMark = docxCode.replaceFirst(
        RegExp(r'replaced:\s*plan\.replaced,'),
        '',
      );
      expect(
        replacedWiringProblems(printCode: printCode, docxSaveCode: noDocxMark),
        contains(contains('Word-копия: пометка')),
      );
      final noChain = printCode.replaceFirst(
        RegExp(r'supersededById:\s*fresh\.supersededById,'),
        '',
      );
      expect(
        replacedWiringProblems(printCode: noChain, docxSaveCode: docxCode),
        contains(contains('цепочка')),
      );
      final noOrder = docxCode.replaceFirst(
        RegExp(r'orderId:\s*analysis\.orderId,'),
        '',
      );
      expect(
        replacedWiringProblems(printCode: printCode, docxSaveCode: noOrder),
        contains(contains('назначение исследования')),
      );
    });
  });
}
