// Решение владельца D3 (04.12.2026), docs/ibn_sina/PHASE4A.md §11:
// «результат не этого пациента / ошибка назначения».
//
// Редакция не меняет ни пациента, ни назначение, ни исследование, и после
// D1 («выданный утверждённый не гасится») у выданного результата ЧУЖОГО
// пациента (перепутаны пробирки) честного выхода не было: обход «редакция →
// погасить её черновик» оставлял бланк «Заменён», и его дубликат печатался.
// Теперь такой результат гасится с категорией `void_kind: 'wrong_patient'`
// (правила — блок «D3» test/rules/rules.test.js), и:
//  * его бланк — и, если это последняя редакция цепочки, бланки всех
//    прежних редакций исследования — «Недействителен»: ни дубликата, ни
//    Word-копии; цепочку не прочитать — «не подтверждено», а не «Заменён»;
//  * запись выбывает из расчётов, графиков, выгрузки и печати (outOfUse —
//    как любое гашение), а категория видна рядом с причиной;
//  * карточка выданного предлагает «Результат не этого пациента…»
//    вторичным действием рядом с «Исправить (новая редакция)», окно
//    гашения редакции с выданным предшественником — выбор «обычное / не
//    этого пациента»;
//  * «Цадмир» — без изменений: категорию у записи без статуса клиент не
//    читает.

import 'dart:io';

import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart' show AppCard;
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:cadmir/features/analyses/domain/lab_revision.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_docs/data/lab_documents_repository.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx_save.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/presentation/issued_documents_tab.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

// ── Фикстуры ────────────────────────────────────────────────────────────────

const _wp = kVoidKindWrongPatient;
const _why = 'Пробирка Петрова подписана как Иванова';

AuthUser _user(String id, List<String> perms) =>
    AuthUser(id: id, email: '$id@c.kg', fullName: id, permissions: perms);

final _head = _user('head', permissionsForRole(roleLabHead));
final _tech = _user('tech', permissionsForRole(roleLabTech));
final _super = _user('super', const <String>[
  'analyses.read',
  'analyses.write',
  'orders.read',
  'orders.write',
]);

/// Запись лаборатории без карты, по назначению `o-<id>`.
AnalysisRecord _r(
  String id, {
  String status = 'approved',
  String? supersedesId,
  int? revision,
  String? supersededById,
  String? ancestor,
  bool voided = false,
  String? kind,
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'full_name': 'Пациент $id',
  'birth_year': 1980,
  'analysis_type': 'Глюкоза',
  'result': '5.0',
  'date': '2026-12-01',
  'analysis_type_id': 'glu',
  'template_version': null,
  'order_id': 'o-$id',
  'status': status,
  'supersedes_id': ?supersedesId,
  'revision': ?revision,
  if (supersedesId != null) 'correction_reason': 'Опечатка в значении',
  'superseded_by_id': ?supersededById,
  'issued_ancestor_id': ?ancestor,
  if (voided) ...<String, dynamic>{'voided': true, 'void_reason': _why},
  'void_kind': ?kind,
  if (status == 'approved') ...<String, dynamic>{
    'approved_by': 'head2',
    'approved_by_name': 'Заведующая Ольга',
    'approved_position': 'Заведующая лабораторией',
    'approved_at': DateTime.utc(2026, 12, 1, 6),
    'performed_by': 'tech',
    'performed_by_name': 'Лаборант Аня',
    'performed_at': DateTime.utc(2026, 12, 1, 5),
  },
});

/// Запись «Цадмир» прежней формы (статуса нет).
AnalysisRecord _live({bool voided = false, String? kind}) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'live',
      'full_name': 'Асанова',
      'birth_year': 1984,
      'analysis_type': 'АЛТ',
      'result': '40',
      'date': '2026-12-01',
      if (voided) ...<String, dynamic>{'voided': true, 'void_reason': _why},
      'void_kind': ?kind,
    });

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Репозиторий: что сервер ответит на «выдан ли бланк» и что погашено (с
/// какой категорией). [orders] — результаты назначения для истории
/// редакций (`listForOrder`); [ordersFail] — она не читается.
class _FakeRepo implements AnalysesRepository {
  _FakeRepo(
    this.fact, {
    this.orders = const <String, List<AnalysisRecord>>{},
    this.ordersFail = false,
  });

  final IssuedBlankFact fact;
  final Map<String, List<AnalysisRecord>> orders;
  final bool ordersFail;
  var asked = 0;
  var ordersAsked = 0;
  final voided = <String, String?>{};

  @override
  Future<IssuedBlankFact> issuedBlankFact(String analysisId) async {
    asked++;
    return fact;
  }

  // История редакций: по [orders]; нет назначения — пустая (цепочка
  // «неполная», и карточка говорит это словами). С ревью D3 от неё зависит
  // выбор «обычное / не этого пациента» у редакции.
  @override
  Future<AnalysisRecordList> listForOrder(String orderId) async {
    ordersAsked++;
    if (ordersFail) throw Exception('нет связи');
    return AnalysisRecordList(orders[orderId] ?? const <AnalysisRecord>[]);
  }

  @override
  Future<void> voidRecord(
    String id, {
    required String reason,
    String? kind,
  }) async {
    voided[id] = kind;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
  refLow: 3.3,
  refHigh: 5.5,
);

Widget _screen(
  _FakeRepo repo, {
  required List<AnalysisRecord> records,
  AuthUser? user,
  bool lab = true,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user ?? _head)),
    labWorkflowStateProvider.overrideWithValue(
      lab ? LabWorkflowState.on : LabWorkflowState.off,
    ),
    labWorkflowOnProvider.overrideWithValue(lab),
    activeAnalysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysesListProvider.overrideWith(
      (ref) async => AnalysisRecordList(records),
    ),
    analysesRepositoryProvider.overrideWithValue(repo),
    pdfBrandProvider.overrideWithValue(
      const PdfBrand(title: 'Клиника', subtitle: ''),
    ),
    studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
  ],
  child: const MaterialApp(home: AnalysesScreen()),
);

Future<void> _wide(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _open(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

Future<void> _reason(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('reason-dialog-field')), _why);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
  await tester.pumpAndSettle();
}

const _issued42 = IssuedBlankFact.issued(number: '2026-000042');

// ── Реестр ──────────────────────────────────────────────────────────────────

Map<String, dynamic> _snap(AnalysisRecord r) => labBlankSnapshot(
  record: r,
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

/// Результат an1 бланка № 42: утверждён; [superseded] — заменён an2;
/// [over] — поверх документа.
AnalysisRecord _an1({bool superseded = false, Map<String, dynamic>? over}) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      ...approvedAnalysisDoc(),
      if (superseded) 'superseded_by_id': 'an2',
      if (superseded) 'superseded_at': DateTime.utc(2026, 12, 5, 4),
      if (superseded) 'superseded_by': 'u_tech',
      ...?over,
      'id': 'an1',
    });

LabIssueRecord _issue42() =>
    LabIssueRecord.fromMap('ibn__docs-2026__42', <String, dynamic>{
      'clinic_id': 'ibn',
      'number': '2026-000042',
      'seq': 42,
      'year': 2026,
      'kind': 'issue',
      'analysis_id': 'an1',
      'patient_id': 'p1',
      'revision': 1,
      'issued_by_name': 'Лаборантова Л. Л.',
      'issued_at': DateTime.utc(2026, 12, 4, 9),
      'snapshot': _snap(_an1()),
    });

/// Результат внесён заново (an3) после цепочки и выдан № 77 взамен № 42.
LabIssueRecord _issue77() =>
    LabIssueRecord.fromMap('ibn__docs-2026__77', <String, dynamic>{
      'clinic_id': 'ibn',
      'number': '2026-000077',
      'seq': 77,
      'year': 2026,
      'kind': 'replacement',
      'analysis_id': 'an3',
      'patient_id': 'p1',
      'revision': 1,
      'issued_by_name': 'Лаборантова Л. Л.',
      'issued_at': DateTime.utc(2026, 12, 6, 9),
      'snapshot': _snap(_an3()),
      'replaces_issue_id': 'ibn__docs-2026__42',
      'replaces_number': '2026-000042',
    });

AnalysisRecord _an3() => AnalysisRecord.fromJson(<String, dynamic>{
  ...approvedAnalysisDoc(),
  'issued_ancestor_id': 'an1',
  'id': 'an3',
});

/// Результат назначения o1 для [resolveBlankReplacement].
AnalysisRecord _res(
  String id, {
  int? revision,
  String? supersedes,
  String? next,
  bool voided = false,
  String? kind,
  String status = 'approved',
}) => AnalysisRecord.fromJson(<String, dynamic>{
  ...approvedAnalysisDoc(status: status),
  'id': id,
  'supersedes_id': ?supersedes,
  'revision': ?revision,
  if (supersedes != null) 'correction_reason': 'Опечатка',
  'superseded_by_id': ?next,
  if (voided) ...<String, dynamic>{'voided': true, 'void_reason': _why},
  'void_kind': ?kind,
});

Future<LabBlankReplacement> _resolve(
  List<AnalysisRecord> results,
  Map<String, String> issued, {
  String? direct,
}) => resolveBlankReplacement(
  revision: 2,
  supersededById: 'r2',
  orderId: 'o1',
  direct: () async => direct == null
      ? null
      : LabIssueRecord(id: 'i-$direct', number: direct, kind: 'replacement'),
  resultsOfOrder: (_) async => results,
  issuedNumberOf: (id) async => issued[id],
);

Future<void> _pumpRegister(
  WidgetTester tester, {
  required List<LabIssueRecord> items,
  required Map<String, AnalysisRecord?> analyses,
  required Object Function(LabReplacementKey k) resolve,
  List<LabReplacementKey>? asked,
}) async {
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        labIssuesForPeriodProvider.overrideWith(
          (ref, range) async => LabIssuesPage(items: items, truncated: false),
        ),
        labIssueAnalysisProvider.overrideWith((ref, id) async => analyses[id]),
        labBlankReplacementProvider.overrideWith((ref, k) async {
          asked?.add(k);
          final v = resolve(k);
          if (v is Exception) throw v;
          return v as LabBlankReplacement;
        }),
      ],
      child: const MaterialApp(home: Scaffold(body: IssuedDocumentsTab())),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _tile(String number) => find.ancestor(
  of: find.text('Бланк № $number'),
  matching: find.byType(AppCard),
);

/// Исходник без переводов строк Windows.
String _code(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Тело метода, начинающегося с [head], — до следующего метода класса.
String _body(String src, String head) {
  final a = src.indexOf(head);
  expect(a, greaterThan(0), reason: '«$head» не найден — сторож слеп');
  final b = src.indexOf('\n  }\n', a);
  expect(b, greaterThan(a));
  return src.substring(a, b);
}

void main() {
  // ══ Модель ═════════════════════════════════════════════════════════════════

  group('D3: категория гашения в записи', () {
    test('void_kind разобран; «не этого пациента» — только у погашенного '
        'утверждённого и редакции лаборатории', () {
      expect(_r('a', voided: true, kind: _wp).voidKind, _wp);
      expect(_r('a', voided: true, kind: _wp).wrongPatientVoid, isTrue);
      expect(
        _r(
          'rd',
          status: 'draft',
          supersedesId: 'a',
          revision: 2,
          voided: true,
          kind: _wp,
        ).wrongPatientVoid,
        isTrue,
        reason: 'черновик редакции гасится той же веткой правил',
      );
      // Обычное гашение, не погашен, чужое слово — не категория.
      expect(_r('a', voided: true).wrongPatientVoid, isFalse);
      expect(_r('a', kind: _wp).wrongPatientVoid, isFalse);
      expect(_r('a', voided: true, kind: 'other').wrongPatientVoid, isFalse);
      // Черновик без редакции правила с категорией не гасят — ключ у него
      // ничего не значит.
      expect(
        _r('d', status: 'draft', voided: true, kind: _wp).wrongPatientVoid,
        isFalse,
      );
      // «Цадмир»: прежняя правка ключ не запрещает (правила — «ограничение»
      // блока D3), но у записи без статуса он не читается.
      expect(_live(voided: true, kind: _wp).wrongPatientVoid, isFalse);
    });

    test('сериализация и копии: категория едет с записью, у ячейки '
        'выгрузки снимается вместе с пометкой гашения', () {
      final a = _r('a', voided: true, kind: _wp);
      expect(a.toJson()['void_kind'], _wp);
      expect(_r('b').toJson().containsKey('void_kind'), isFalse);
      expect(a.copyWith(result: '6').wrongPatientVoid, isTrue);
      expect(a.withoutRetirementMarks().voidKind, isNull);
    });

    test('выбывает из FIB-4/APRI, как любое погашенное (outOfUse — не '
        'новая ветка, а прежняя)', () {
      AnalysisRecord liver({required bool voided}) =>
          AnalysisRecord.fromJson(<String, dynamic>{
            'id': 'liver',
            'patient_id': 'p1',
            'full_name': 'Иванов Иван',
            'birth_year': 1970,
            'analysis_type': 'Биохимия печени',
            'analysis_type_id': 'liver',
            'template_version': 1,
            'date': '2026-12-01',
            'order_id': 'o1',
            'status': 'approved',
            'results': [
              for (final c in ['ALT', 'AST', 'PLT'])
                AnalysisValue(code: c, name: c, value: 90).toMap(),
            ],
            if (voided) ...<String, dynamic>{
              'voided': true,
              'void_reason': _why,
              'void_kind': _wp,
            },
          });
      final wrong = liver(voided: true);
      expect(wrong.outOfUse, isTrue);
      expect(wrong.isUsable, isFalse);
      expect(
        collectFibrosisInputs(records: [wrong], asOfIso: '2026-12-31').values,
        isEmpty,
      );
      // Зеркало: та же запись, не погашенная, — в расчёте.
      expect(
        collectFibrosisInputs(
          records: [liver(voided: false)],
          asOfIso: '2026-12-31',
        ).values,
        hasLength(3),
      );
    });
  });

  // ══ Решения и тексты ═══════════════════════════════════════════════════════

  group('D3: кому и когда предлагать «результат не этого пациента»', () {
    test('держатель analyses.approve, утверждённый или редакция, в '
        'клинике с лабораторией; остальным — нет', () {
      bool can(AnalysisRecord r, AuthUser u, {bool lab = true}) =>
          canVoidWrongPatient(r, u, labWorkflow: lab);
      expect(can(_r('a'), _head), isTrue);
      expect(
        can(_r('rd', status: 'draft', supersedesId: 'a', revision: 2), _head),
        isTrue,
      );
      expect(can(_r('a'), _tech), isFalse, reason: 'лаборант');
      expect(can(_r('a'), _super), isFalse, reason: 'без явного права');
      expect(can(_r('a'), _head, lab: false), isFalse, reason: 'без модуля');
      expect(can(_r('d', status: 'draft'), _head), isFalse);
      expect(can(_r('a', voided: true), _head), isFalse);
      expect(can(_r('s', supersededById: 'r'), _head), isFalse);
      expect(can(_live(), _head), isFalse, reason: '«Цадмир»');
    });

    test('выданный предшественник у редакции — по issued_ancestor_id', () {
      expect(
        chainHasIssuedBlank(
          _r(
            'r',
            status: 'draft',
            supersedesId: 'a',
            revision: 2,
            ancestor: 'a',
          ),
        ),
        isTrue,
      );
      expect(
        chainHasIssuedBlank(
          _r('r', status: 'draft', supersedesId: 'a', revision: 2),
        ),
        isFalse,
      );
      // Результат заново (не редакция) — его «цепочки» нет.
      expect(chainHasIssuedBlank(_r('q', ancestor: 'a')), isFalse);
    });

    test('отказ в обычном гашении выданного называет действие «не этого '
        'пациента»', () {
      final t = issuedVoidText(_issued42);
      expect(t, startsWith('Погасить нельзя'));
      expect(t, contains('«Исправить (новая редакция)»'));
      // Условие названо словами, а не только кнопкой: заведующий должен
      // понять, КОГДА это действие (мутант DM22 менял одно условие).
      expect(t, contains('Если же результат не этого пациента'));
      expect(t, contains('«$kWrongPatientAction»'));
      expect(t, contains('перепутаны пробирки'));
    });

    test('окно: когда применять, что будет с бланками и расчётами, что с '
        'назначением — только то, что система умеет', () {
      final t = wrongPatientVoidText(number: '2026-000042');
      expect(t, contains('ДРУГОМУ пациенту'));
      expect(t, contains('перепутаны пробирки'));
      expect(t, contains('Любую другую ошибку исправляют новой редакцией'));
      expect(t, contains('FIB-4/APRI'));
      expect(t, contains('бланк № 2026-000042 станет'));
      expect(t, contains('«Недействителен»'));
      expect(t, contains('дубликатов'));
      expect(t, contains('«взамен № 2026-000042»'));
      // Отменить назначение с внесённым результатом система не даёт
      // (правила: из resulted перехода нет) — текст не обещает отмену.
      expect(t, contains('назначение с внесённым результатом не отменяется'));
      expect(t, isNot(contains('отмените назначение')));
      expect(t, contains('Причина обязательна'));
      final chain = wrongPatientVoidText(chain: true);
      expect(chain, contains('бланки прежних редакций'));
      expect(chain, contains('«взамен» прежнего'));
    });

    test('строка причины: категория у «не этого пациента», у прочих и у '
        '«Цадмир» — прежняя байт в байт', () {
      expect(
        voidReasonLine(_r('a', voided: true, kind: _wp)),
        'Причина: результат не этого пациента — $_why',
      );
      expect(voidReasonLine(_r('a', voided: true)), 'Причина: $_why');
      expect(voidReasonLine(_live(voided: true, kind: _wp)), 'Причина: $_why');
      expect(
        journalRetiredMark(_r('a', voided: true, kind: _wp)),
        'ПОГАШЕНО (результат не этого пациента): $_why',
      );
      expect(journalRetiredMark(_r('a', voided: true)), 'ПОГАШЕНО: $_why');
      expect(
        journalRetiredMark(_live(voided: true, kind: _wp)),
        'ПОГАШЕНО: $_why',
      );
      expect(
        revisionChainRow(
          _r('r', supersedesId: 'a', revision: 2, voided: true, kind: _wp),
        ),
        contains('погашена (результат не этого пациента)'),
      );
    });

    test('«Учёт» у заменённого: конец цепочки «не этого пациента» — бланк '
        '«Недействителен»; цепочки нет — не «заменённый» наугад', () {
      final a = _r('a', supersededById: 'r');
      final wrong = revisionChain(a, [
        a,
        _r('r', supersedesId: 'a', revision: 2, voided: true, kind: _wp),
      ]);
      expect(supersededUseText(wrong), contains('«Недействителен»'));
      expect(supersededUseText(wrong), isNot(contains('заменённый')));
      final plain = revisionChain(a, [
        a,
        _r('r', supersedesId: 'a', revision: 2, voided: true),
      ]);
      expect(supersededUseText(plain), contains('как заменённый'));
      expect(supersededUseText(null), contains('прочитана не полностью'));
      expect(supersededUseText(null), isNot(contains('как заменённый')));
    });

    test('ввод заново после «не этого пациента»: сказано, что вносится '
        'результат этого пациента, бланк — «взамен», и что делать, если '
        'ошибочно назначение', () {
      final p = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_r('a', voided: true, kind: _wp)],
        orderResultId: 'a',
      );
      expect(p.isCreate, isTrue);
      expect(p.note, contains('«результат не этого пациента»'));
      expect(p.note, contains('«взамен»'));
      expect(p.note, contains('назначение с внесённым результатом не '));
      // Обычное гашение — прежняя строка.
      final q = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_r('a', voided: true)],
        orderResultId: 'a',
      );
      expect(q.note, startsWith('Прежний результат по назначению погашен — '));
    });
  });

  // ══ Реестр ═════════════════════════════════════════════════════════════════

  group('D3: реестр — бланк «Недействителен» по всей цепочке', () {
    test('погашен сам результат бланка — «Недействителен», категория '
        'словами; обычное гашение — прежний текст', () {
      final v = labIssueValidity(
        _issue42(),
        _an1(
          over: <String, dynamic>{
            'voided': true,
            'void_reason': _why,
            'void_kind': _wp,
          },
        ),
      );
      expect(v.kind, LabIssueValidityKind.wrongPatient);
      expect(v.invalid, isTrue);
      expect(v.text, contains('Результат не этого пациента'));
      expect(v.text, contains(_why));
      expect(v.text, contains('дубликат и Word-копия не выдаются'));
      final plain = labIssueValidity(
        _issue42(),
        _an1(over: <String, dynamic>{'voided': true, 'void_reason': _why}),
      );
      expect(plain.kind, LabIssueValidityKind.voided);
      expect(plain.text, startsWith('Результат погашен (причина: '));
    });

    test('цепочка: последняя редакция «не этого пациента» — бланк '
        'заменённого «Недействителен», а не «Заменён»', () async {
      final rep = await _resolve(
        [
          _res('r1', next: 'r2'),
          _res('r2', revision: 2, supersedes: 'r1', voided: true, kind: _wp),
        ],
        {'r2': '2026-000050'},
        direct: '2026-000050',
      );
      expect(rep.wrongPatient, isTrue);
      expect(rep.lookupFailed, isFalse);
      expect(rep.voidedRevision, 2);
      expect(rep.wrongPatientLine, contains('редакция 2'));
      expect(rep.wrongPatientLine, contains('Действующего результата'));
      final v = labIssueValidity(
        _issue42(),
        _an1(superseded: true),
        replacement: rep,
      );
      expect(v.kind, LabIssueValidityKind.wrongPatient);
      expect(v.invalid, isTrue);
      expect(v.text, isNot(startsWith('Заменён')));
      // Обычное гашение редакции — как раньше: «Заменён … погашена».
      final plain = await _resolve([
        _res('r1', next: 'r2'),
        _res('r2', revision: 2, supersedes: 'r1', voided: true),
      ], {});
      expect(plain.wrongPatient, isFalse);
      expect(plain.voidedRevision, 2);
      expect(
        labIssueValidity(
          _issue42(),
          _an1(superseded: true),
          replacement: plain,
        ).kind,
        LabIssueValidityKind.replaced,
      );
    });

    test('после «не этого пациента» результат внесён заново и выдан — бланк '
        'старого остаётся «Недействителен», действующий назван', () async {
      final rep = await _resolve(
        [
          _res('r1', next: 'r2'),
          _res('r2', revision: 2, supersedes: 'r1', voided: true, kind: _wp),
          _res('r3'),
        ],
        {'r3': '2026-000077'},
      );
      expect(rep.wrongPatient, isTrue);
      expect(rep.currentNumber, '2026-000077');
      expect(rep.currentReentered, isTrue);
      expect(
        rep.wrongPatientLine,
        contains(
          'Действующий бланк исследования '
          '— № 2026-000077',
        ),
      );
      // Внесён, но ещё не выдан.
      final pending = await _resolve([
        _res('r1', next: 'r2'),
        _res('r2', revision: 2, supersedes: 'r1', voided: true, kind: _wp),
        _res('r3', status: 'draft'),
      ], {});
      expect(pending.wrongPatientLine, contains('ещё не выдан'));
      // Два действующих — «не прочитан», а не догадка.
      final two = await _resolve([
        _res('r1', next: 'r2'),
        _res('r2', revision: 2, supersedes: 'r1', voided: true, kind: _wp),
        _res('r3'),
        _res('r4'),
      ], {});
      expect(two.lookupFailed, isTrue);
    });

    test('цепочка не прочитана или ещё не спрошена — «не подтверждено», не '
        '«Заменён» и не «действителен»', () {
      for (final rep in <LabBlankReplacement?>[
        null,
        const LabBlankReplacement(revision: 2, lookupFailed: true),
      ]) {
        final v = labIssueValidity(
          _issue42(),
          _an1(superseded: true),
          replacement: rep,
        );
        expect(v.kind, LabIssueValidityKind.unconfirmed, reason: '$rep');
        expect(v.valid, isFalse);
        expect(v.text, contains('не подтверждено'));
        expect(v.text, contains('не этого пациента'));
      }
    });

    test('Word-копия: «не этого пациента» и непрочитанная цепочка — отказ '
        'словами; прочитанная обычная замена — копия «ЗАМЕНЁН»', () {
      final direct = planLabBlankDocx(
        requested: _issue42(),
        original: _issue42(),
        analysis: _an1(
          over: <String, dynamic>{
            'voided': true,
            'void_reason': _why,
            'void_kind': _wp,
          },
        ),
      );
      expect(direct.issue, isNull);
      expect(direct.refusal, contains('Результат не этого пациента'));
      expect(direct.refusal, contains('Word-копия не формируется'));
      final chain = planLabBlankDocx(
        requested: _issue42(),
        original: _issue42(),
        analysis: _an1(superseded: true),
        replacement: const LabBlankReplacement(
          revision: 2,
          wrongPatient: true,
          voidedRevision: 2,
          voidReason: _why,
        ),
      );
      expect(chain.issue, isNull);
      expect(chain.refusal, contains('недействителен'));
      final unknown = planLabBlankDocx(
        requested: _issue42(),
        original: _issue42(),
        analysis: _an1(superseded: true),
        replacement: const LabBlankReplacement(revision: 2, lookupFailed: true),
      );
      expect(unknown.issue, isNull);
      expect(unknown.refusal, contains('не подтверждено'));
      final ok = planLabBlankDocx(
        requested: _issue42(),
        original: _issue42(),
        analysis: _an1(superseded: true),
        replacement: const LabBlankReplacement(revision: 2),
      );
      expect(ok.issue, isNotNull);
      expect(ok.replaced, isNotNull);
    });

    testWidgets('плитка: результат «не этого пациента» — «Недействителен», '
        'ни дубликата, ни Word-копии', (tester) async {
      await _pumpRegister(
        tester,
        items: [_issue42()],
        analyses: {
          'an1': _an1(
            over: <String, dynamic>{
              'voided': true,
              'void_reason': _why,
              'void_kind': _wp,
            },
          ),
        },
        resolve: (k) => throw StateError('не спрашивается'),
      );
      expect(find.text('Недействителен'), findsOneWidget);
      expect(
        find.textContaining('Результат не этого пациента'),
        findsOneWidget,
      );
      expect(find.text('Печать дубликата'), findsNothing);
      expect(find.text('Word-копия'), findsNothing);
    });

    testWidgets('плитка заменённого: цепочка «не этого пациента» — '
        '«Недействителен» без дубликата, хотя бланк взамен в периоде '
        'действует (результат внесён заново)', (tester) async {
      final asked = <LabReplacementKey>[];
      await _pumpRegister(
        tester,
        items: [_issue77(), _issue42()],
        analyses: {'an1': _an1(superseded: true), 'an3': _an3()},
        asked: asked,
        resolve: (k) => LabBlankReplacement(
          byNumber: '2026-000077',
          revision: k.revision,
          wrongPatient: true,
          voidedRevision: 2,
          voidReason: _why,
          currentNumber: '2026-000077',
          currentRevision: 1,
          currentReentered: true,
        ),
      );
      // Бланк «взамен» в периоде действует, но это НЕ прямая редакция
      // результата бланка — цепочка спрошена, а не угадана по нему.
      expect(asked, isNotEmpty);
      final old = _tile('2026-000042');
      expect(
        find.descendant(of: old, matching: find.text('Недействителен')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: old, matching: find.text('Заменён')),
        findsNothing,
      );
      expect(
        find.descendant(of: old, matching: find.text('Печать дубликата')),
        findsNothing,
      );
      expect(
        find.descendant(of: old, matching: find.text('Word-копия')),
        findsNothing,
      );
      // Бланк результата этого пациента — действует и говорит «Взамен».
      final neu = _tile('2026-000077');
      expect(
        find.descendant(of: neu, matching: find.text('Выдан')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: neu,
          matching: find.textContaining('Взамен № 2026-000042'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('плитка заменённого: цепочку не прочитать — «Не подтверждён», '
        'не «Заменён»', (tester) async {
      await _pumpRegister(
        tester,
        items: [_issue42()],
        analyses: {'an1': _an1(superseded: true)},
        resolve: (k) => Exception('offline'),
      );
      expect(find.text('Не подтверждён'), findsOneWidget);
      expect(find.text('Заменён'), findsNothing);
      expect(find.textContaining('не подтверждено'), findsOneWidget);
    });
  });

  // ══ Экран «Анализы» ════════════════════════════════════════════════════════

  group('D3: карточка и окна гашения', () {
    testWidgets('выданный утверждённый: «Исправить (новая редакция)» первым, '
        '«Результат не этого пациента…» — вторым; гашение записано с '
        'категорией', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(_issued42);
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент a');
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      final revise = find.byKey(const ValueKey('detail_revise'));
      final wrong = find.byKey(const ValueKey('detail_wrong_patient'));
      expect(revise, findsOneWidget);
      expect(wrong, findsOneWidget);
      expect(
        tester.getTopLeft(revise).dy,
        lessThan(tester.getTopLeft(wrong).dy),
        reason: 'исправление редакцией — первое действие',
      );
      await tester.tap(wrong);
      await tester.pumpAndSettle();
      expect(find.text('Результат не этого пациента'), findsOneWidget);
      expect(find.textContaining('ДРУГОМУ пациенту'), findsOneWidget);
      expect(find.textContaining('бланк № 2026-000042 станет'), findsOneWidget);
      await _reason(tester);
      expect(repo.voided, {'a': _wp});
    });

    testWidgets('лаборант — без «не этого пациента»; невыданный '
        'утверждённый — без него, «Погасить» обычный', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(_issued42);
      await tester.pumpWidget(_screen(repo, records: [_r('a')], user: _tech));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент a');
      expect(find.byKey(const ValueKey('detail_wrong_patient')), findsNothing);

      final repo2 = _FakeRepo(const IssuedBlankFact.notIssued());
      await tester.pumpWidget(_screen(repo2, records: [_r('b')]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент b');
      expect(find.byKey(const ValueKey('detail_wrong_patient')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      // Окна выбора нет: выданного бланка у исследования нет.
      expect(find.byKey(const ValueKey('void_choice_ordinary')), findsNothing);
      await _reason(tester);
      expect(repo2.voided, {'b': null});
    });

    testWidgets('черновик редакции выданного: «Погасить» — выбор; «не этого '
        'пациента» — с категорией, «обычное» — без', (tester) async {
      await _wide(tester);
      AnalysisRecord rd(String id) => _r(
        id,
        status: 'draft',
        supersedesId: 'x',
        revision: 2,
        ancestor: 'x',
      );
      // Ряд каждой редакции прочитан: выданный x — её прежняя редакция
      // (ревью D3: выбор — только когда бланк выдан в ЭТОМ ряду).
      final repo = _FakeRepo(
        const IssuedBlankFact.notIssued(),
        orders: {
          for (final id in ['r1', 'r2'])
            'o-$id': [_r('x', supersededById: id), rd(id)],
        },
      );
      await tester.pumpWidget(_screen(repo, records: [rd('r1'), rd('r2')]));
      await tester.pumpAndSettle();
      // Карточка тоже предлагает вторичное действие.
      await _open(tester, 'Пациент r1');
      expect(
        find.byKey(const ValueKey('detail_wrong_patient')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      expect(find.text('Как погасить редакцию 2?'), findsOneWidget);
      expect(find.text(kOrdinaryChainVoidText), findsOneWidget);
      expect(find.text(kWrongPatientChainChoiceText), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('void_choice_wrong_patient')));
      await tester.pumpAndSettle();
      expect(find.textContaining('бланки прежних редакций'), findsOneWidget);
      await _reason(tester);
      expect(repo.voided, {'r1': _wp});

      // Меню «⋮» — тот же выбор.
      await tester.tap(find.byKey(const ValueKey('tile_menu_r2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Погасить').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('void_choice_ordinary')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('погашение НЕ вернёт результат'),
        findsOneWidget,
      );
      await _reason(tester);
      expect(repo.voided['r2'], isNull);
      expect(repo.voided.containsKey('r2'), isTrue);
    });

    testWidgets('погашенный «не этого пациента»: категория в журнале и в '
        'карточке, «Дальше» — про назначение', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(const IssuedBlankFact.notIssued());
      await tester.pumpWidget(
        _screen(repo, records: [_r('v', voided: true, kind: _wp)]),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Причина: результат не этого пациента — $_why'),
        findsOneWidget,
      );
      await _open(tester, 'Пациент v');
      expect(find.text(kWrongPatientCategory), findsOneWidget);
      expect(
        find.text(wrongPatientNextText(_r('v', voided: true, kind: _wp))),
        findsOneWidget,
      );
      // «Учёт» — бланк «Недействителен» (и «Дальше» называет его так же).
      expect(
        find.text(voidedUseText(_r('v', voided: true, kind: _wp))),
        findsOneWidget,
      );
      expect(find.textContaining('«Недействителен»'), findsNWidgets(2));
    });

    testWidgets('«Цадмир»: запись без статуса с ключом void_kind — строка '
        'причины прежняя, категории нет', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(const IssuedBlankFact.notIssued());
      await tester.pumpWidget(
        _screen(repo, records: [_live(voided: true, kind: _wp)], lab: false),
      );
      await tester.pumpAndSettle();
      expect(find.text('Причина: $_why'), findsOneWidget);
      expect(find.textContaining('не этого пациента'), findsNothing);
      expect(repo.asked, 0);
    });
  });

  // ══ Проводка (сторожа по тексту) ═══════════════════════════════════════════

  group('D3: проводка', () {
    test('voidRecord: категория — тем же переходом, проверка выдачи '
        'пропускает выданный только с ней, журнал её называет', () {
      final body = _body(
        _code('lib/features/analyses/data/analyses_repository.dart'),
        'Future<void> voidRecord(',
      );
      expect(
        body,
        contains(
          "if (data?['status'] == kResultApproved && kind != "
          'kVoidKindWrongPatient) {',
        ),
      );
      expect(
        body,
        contains(
          "'void_kind': ?(stray == StrayVoidKind.clear ? FieldValue.delete() "
          ': kind),',
        ),
      );
      expect(
        body,
        contains(
          "changes: <String, dynamic>{'void_reason': text, "
          "'void_kind': ?kind}",
        ),
      );
      expect(body, contains(r'как «$kWrongPatientShort»'));
    });

    test('карта пациента: строка записи и детальный лист называют '
        'категорию (функции — выше, здесь — что карта их зовёт)', () {
      final src = _code(
        'lib/features/patients/presentation/patients_screen.dart',
      );
      expect(
        _body(
          src,
          'String _analysisSummary(AnalysisRecord r, SupersededChains chains)',
        ),
        contains('if (r.voided) return voidReasonLine(r);'),
      );
      final detail = _body(src, 'void _showAnalysisDetail(');
      expect(detail, contains('if (r.wrongPatientVoid)'));
      expect(detail, contains("DetailRow('Категория', kWrongPatientCategory"));
    });

    test('дубликат: «не этого пациента» и непрочитанная цепочка — отказ ДО '
        'записи дубликата', () {
      final body = _body(
        _code('lib/features/lab_docs/presentation/lab_blank_print.dart'),
        'Future<void> _duplicateOf(',
      );
      final reprint = body.indexOf('await _docs.reprint(');
      expect(reprint, greaterThan(0));
      // Каждый отказ — целиком: условие, сообщение и return. Сторож не
      // успокоится словом рядом, если условие испорчено.
      final gates = <RegExp>[
        RegExp(
          r'if \(fresh\.voided\) \{\s*_say\(\s*fresh\.wrongPatientVoid\s*\?'
          r"\s*'Бланк № \$\{issue\.number\}: '\s*"
          r"'\$\{wrongPatientBlankText\(reason: fresh\.voidReason\)\}'",
        ),
        RegExp(
          r'if \(replaced != null && replaced\.wrongPatient\) \{\s*_say\(\s*'
          r"'Бланк № \$\{issue\.number\}: \$\{replaced\.wrongPatientLine\}',"
          r'\s*error: true,\s*\);\s*return;\s*\}',
        ),
        RegExp(
          r'if \(replaced != null && replaced\.lookupFailed\) \{\s*_say\(\s*'
          r"'Бланк № \$\{issue\.number\}: '\s*"
          r"'\$\{unconfirmedReplacementText\([^\n]*\)\} '\s*"
          r"'Дубликат не напечатан\.',\s*error: true,\s*\);\s*return;\s*\}",
        ),
      ];
      for (final g in gates) {
        final m = g.firstMatch(body);
        expect(m, isNotNull, reason: g.pattern);
        expect(m!.start, lessThan(reprint), reason: '${g.pattern} — до записи');
      }
    });
  });

  // ══ Ревью D3: что нашли проверка и ревью после интеграции ════════════════
  //
  // Каждый тест — находка проверки или ревью D3 (PHASE4A.md §11, «Ревью
  // D3»), и каждый проверен поломкой (мутант в lib краснит именно его).

  group('Ревью D3: выбор при гашении редакции — по ЭТОМУ ряду', () {
    // A0 выдан и погашен, по назначению внесён заново E (его выданный
    // предшественник — A0, вне ряда), E исправлен редакцией E2. Ряд E2 —
    // [E, E2]: бланка в нём нет, бланк A0 и так «Недействителен».
    final e = _r('e', supersededById: 'e2', ancestor: 'a0');
    final e2 = _r(
      'e2',
      status: 'draft',
      supersedesId: 'e',
      revision: 2,
      ancestor: 'a0',
    );

    test('issuedBlankInChain: предшественник в ряду — да; вне ряда — нет; '
        'ряд не прочитан или оборван до него — не известно', () {
      final a = _r('a', supersededById: 'r');
      final r = _r(
        'r',
        status: 'draft',
        supersedesId: 'a',
        revision: 2,
        ancestor: 'a',
      );
      expect(issuedBlankInChain(r, revisionChain(r, [a, r])), isTrue);
      expect(issuedBlankInChain(e2, revisionChain(e2, [e, e2])), isFalse);
      expect(issuedBlankInChain(r, null), isNull);
      // Ряд оборван раньше, чем нашёлся предшественник, — «не известно».
      expect(issuedBlankInChain(r, revisionChain(r, [r])), isNull);
      // Выданного предшественника нет — читать нечего.
      final plain = _r('p', status: 'draft', supersedesId: 'a', revision: 2);
      expect(issuedBlankInChain(plain, null), isFalse);
    });

    testWidgets('предшественник вне ряда: ни «не этого пациента…», ни выбора '
        '— обычное гашение', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(
        const IssuedBlankFact.notIssued(),
        orders: {
          'o-e2': [e, e2],
        },
      );
      await tester.pumpWidget(_screen(repo, records: [e2]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент e2');
      expect(find.byKey(const ValueKey('detail_wrong_patient')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('void_choice_ordinary')), findsNothing);
      expect(find.text(kOrdinaryChainVoidText), findsNothing);
      await _reason(tester);
      expect(repo.voided, {'e2': null});
    });

    testWidgets('ряд не прочитан: карточка без «Погасить» и говорит почему; '
        '«⋮» — отказ словами, гашения нет', (tester) async {
      await _wide(tester);
      final rd = _r(
        'r1',
        status: 'draft',
        supersedesId: 'x',
        revision: 2,
        ancestor: 'x',
      );
      final repo = _FakeRepo(
        const IssuedBlankFact.notIssued(),
        ordersFail: true,
      );
      await tester.pumpWidget(_screen(repo, records: [rd]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент r1');
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(find.byKey(const ValueKey('detail_wrong_patient')), findsNothing);
      expect(
        find.textContaining('Не удалось прочитать историю редакций'),
        findsOneWidget,
      );
      // «⋮» журнала — тот же отказ (экран заново: карточка открыта).
      await tester.pumpWidget(_screen(repo, records: [rd]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tile_menu_r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Погасить').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('void_choice_ordinary')), findsNothing);
      expect(
        find.textContaining('Не удалось прочитать историю редакций'),
        findsOneWidget,
      );
      expect(repo.voided, isEmpty);
    });
  });

  group('Ревью D3: тексты — только то, что будет', () {
    test('выдача фазы 3 без маркера: окно не обещает «взамен № N»', () {
      final t = wrongPatientVoidText(number: '2026-000042', markerless: true);
      expect(t, contains('новым номером без пометки «взамен»'));
      expect(t, contains('бланк № 2026-000042 выдан до того'));
      expect(t, isNot(contains('«взамен № 2026-000042»')));
      // С маркером — прежнее обещание.
      expect(
        wrongPatientVoidText(number: '2026-000042'),
        contains('«взамен № 2026-000042»'),
      );
    });

    testWidgets('карточка выдачи без маркера передаёт это окну', (
      tester,
    ) async {
      await _wide(tester);
      final repo = _FakeRepo(
        const IssuedBlankFact.issued(number: '2026-000042', markerless: true),
      );
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент a');
      await tester.tap(find.byKey(const ValueKey('detail_wrong_patient')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('новым номером без пометки «взамен»'),
        findsOneWidget,
      );
    });

    test('ввод заново: у черновика редакции выданного бланк выйдет «взамен» '
        'наверняка; «закройте это окно», а не «закройте бланк»', () {
      final lock = _r(
        'r',
        status: 'draft',
        supersedesId: 'a',
        revision: 2,
        ancestor: 'a',
        voided: true,
        kind: _wp,
      );
      final p = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [
          _r('a', supersededById: 'r'),
          lock,
        ],
        orderResultId: 'r',
      );
      expect(p.note, contains('выйдет только «взамен» последнего выданного'));
      expect(p.note, isNot(contains('Если по погашенному был выдан бланк')));
      expect(p.note, contains('закройте это окно'));
      expect(p.note, isNot(contains('закройте бланк')));
      // Предшественника нет — условием, и сказано, что иначе — обычный.
      final q = planLabEntry(
        orderStatus: 'resulted',
        forOrder: [_r('a', voided: true, kind: _wp)],
        orderResultId: 'a',
      );
      expect(q.note, contains('Если по погашенному был выдан бланк'));
      expect(q.note, contains('если не выдавался — обычным бланком'));
    });

    test('«Дальше» погашенного — как решат правила', () {
      final withAncestor = wrongPatientNextText(
        _r(
          'r',
          status: 'draft',
          supersedesId: 'a',
          revision: 2,
          ancestor: 'a',
          voided: true,
          kind: _wp,
        ),
      );
      expect(withAncestor, contains('только «взамен» последнего выданного'));
      final plain = wrongPatientNextText(_r('a', voided: true, kind: _wp));
      expect(plain, contains('Если по погашенному был выдан бланк'));
      expect(plain, contains('назначение с внесённым результатом не'));
    });
  });

  group('Ревью D3: «ЗАМЕНЁН» ряда «не этого пациента» в журнале и карте', () {
    final a = _r('a', supersededById: 'r');
    AnalysisRecord head({bool wp = true}) => _r(
      'r',
      supersedesId: 'a',
      revision: 2,
      voided: true,
      kind: wp ? _wp : null,
    );

    test('ряд кончается «не этого пациента» — приписка; иначе — прежняя '
        'пометка; конец ряда не прочитан — так и сказано', () {
      final wrong = SupersededChains.of([a, head()]);
      expect(wrong.wrongPatient(a), isTrue);
      expect(
        journalRetiredMark(a, chains: wrong),
        'ЗАМЕНЁН РЕДАКЦИЕЙ 2 (ряд редакций погашен как «результат не этого '
        'пациента»)',
      );
      expect(
        journalResultCell(a, null, labWorkflow: true, chains: wrong),
        contains('ряд редакций погашен как «результат не этого пациента»'),
      );
      // Обычное гашение конца, действующий конец — пометка прежняя.
      final plain = SupersededChains.of([a, head(wp: false)]);
      expect(journalRetiredMark(a, chains: plain), 'ЗАМЕНЁН РЕДАКЦИЕЙ 2');
      final live = SupersededChains.of([
        a,
        _r('r', status: 'draft', supersedesId: 'a', revision: 2),
      ]);
      expect(journalRetiredMark(a, chains: live), 'ЗАМЕНЁН РЕДАКЦИЕЙ 2');
      // Конца ряда среди прочитанных нет.
      final lost = SupersededChains.of([a]);
      expect(
        journalRetiredMark(a, chains: lost),
        'ЗАМЕНЁН РЕДАКЦИЕЙ 2 (последняя редакция ряда не прочитана)',
      );
      // Без рядов (прежние вызовы) — прежняя пометка; «Цадмир» — никогда.
      expect(journalRetiredMark(a), 'ЗАМЕНЁН РЕДАКЦИЕЙ 2');
      expect(SupersededChains.of([_live()]).note(_live()), '');
    });

    test('журнал PDF, выгрузка Excel и карта пациента передают ряды', () {
      final pdf = _code(
        'lib/features/analyses/presentation/analyses_journal_pdf.dart',
      );
      expect(pdf, contains('final chains = SupersededChains.of(records);'));
      expect(pdf, contains('chains: chains,'));
      final screen = _code(
        'lib/features/analyses/presentation/analyses_screen.dart',
      );
      expect(screen, contains('final chains = SupersededChains.of(filtered);'));
      expect(screen, contains('journalRetiredMark(r, chains: chains)'));
      final card = _code(
        'lib/features/patients/presentation/patients_screen.dart',
      );
      expect(card, contains('final chains = SupersededChains.of(items);'));
      expect(
        _body(
          card,
          'String _analysisSummary(AnalysisRecord r, SupersededChains chains)',
        ),
        contains(r"'${chains.note(r)}'"),
      );
      expect(
        _body(card, 'void _showAnalysisDetail('),
        contains(
          r"'Заменён редакцией ${r.replacedByRevisionNo}${chains.note(r)}'",
        ),
      );
    });
  });

  group('Ревью D3: дубликат ряда — согласие с правилами', () {
    test('kReprintChainHops — ровно столько шагов, сколько проходят правила; '
        'последний шаг ряд длиннее не пропускает', () {
      final rules = _code('firestore.rules');
      final hops = RegExp(
        r'function reprintChain(\d+)\(',
      ).allMatches(rules).map((m) => int.parse(m.group(1)!)).toList();
      expect(hops, List<int>.generate(kReprintChainHops, (i) => i + 1));
      final last = rules.indexOf('function reprintChain$kReprintChainHops(');
      final lastBody = rules.substring(last, rules.indexOf('}', last));
      expect(lastBody, contains("e.get('superseded_by_id', null) == null;"));
      expect(rules, contains('&& reprintResultOk('));
    });

    test(
      'resolveBlankReplacement считает редакции ряда; отказ — словами',
      () async {
        final one = await _resolve([_res('r2', revision: 2)], {});
        expect(one.chainHops, 1);
        final four = await _resolve([
          _res('r2', revision: 2, next: 'r3'),
          _res('r3', revision: 3, supersedes: 'r2', next: 'r4'),
          _res('r4', revision: 4, supersedes: 'r3', next: 'r5'),
          _res('r5', revision: 5, supersedes: 'r4'),
        ], {});
        expect(four.chainHops, 4);
        final wp = await _resolve([
          _res('r2', revision: 2, voided: true, kind: _wp),
        ], {});
        expect(wp.chainHops, 1);
        final voided = await _resolve([
          _res('r2', revision: 2, voided: true),
        ], {});
        expect(voided.chainHops, 1);
        final t = reprintChainTooLongText(4);
        expect(t, contains('длиннее $kReprintChainHops'));
        expect(t, contains('прочитано: 4'));
        expect(t, contains('дубликат такого бланка не записывается'));
      },
    );

    test('дубликат: ряд длиннее, чем проходят правила, — отказ ДО записи', () {
      final body = _body(
        _code('lib/features/lab_docs/presentation/lab_blank_print.dart'),
        'Future<void> _duplicateOf(',
      );
      final reprint = body.indexOf('await _docs.reprint(');
      final gate = RegExp(
        r'final hops = replaced\?\.chainHops;\s*'
        r'if \(hops != null && hops > kReprintChainHops\) \{\s*_say\(\s*'
        r"'Бланк № \$\{issue\.number\}: \$\{reprintChainTooLongText\(hops\)\}',"
        r'\s*error: true,\s*\);\s*return;\s*\}',
      ).firstMatch(body);
      expect(gate, isNotNull);
      expect(gate!.start, lessThan(reprint));
    });
  });

  group('Ревью D3: посторонний ключ void_kind', () {
    test('обычное гашение утверждённого и редакции снимает ключ; с '
        'категорией — отказ; прежняя ветка — не трогает', () {
      Map<String, dynamic> doc(Map<String, dynamic> over) => <String, dynamic>{
        'void_kind': 'x',
        ...over,
      };
      expect(strayVoidKind(doc({'status': 'approved'})), StrayVoidKind.clear);
      expect(
        strayVoidKind(doc({'status': 'draft', 'supersedes_id': 'a'})),
        StrayVoidKind.clear,
      );
      expect(
        strayVoidKind(doc({'status': 'approved'}), kind: _wp),
        StrayVoidKind.refuse,
      );
      // Ключа нет — ничего.
      expect(
        strayVoidKind(<String, dynamic>{'status': 'approved'}),
        StrayVoidKind.none,
      );
      // «Цадмир» и черновик без редакции — прежняя ветка: её набор ключей
      // закрыт, снимать ключ там нельзя (и не нужно).
      expect(strayVoidKind(doc({})), StrayVoidKind.none);
      expect(strayVoidKind(doc({'status': 'draft'})), StrayVoidKind.none);
      expect(kStrayVoidKindText, contains('в обход приложения'));
    });

    test('voidRecord: отказ — до записи, снятие ключа — тем же переходом', () {
      final body = _body(
        _code('lib/features/analyses/data/analyses_repository.dart'),
        'Future<void> voidRecord(',
      );
      final update = body.indexOf('await _col.doc(id).update(');
      final refuse = RegExp(
        r'final stray = strayVoidKind\(data, kind: kind\);\s*'
        r'if \(stray == StrayVoidKind\.refuse\) \{\s*'
        r'throw const LabResultRefused\(kStrayVoidKindText\);\s*\}',
      ).firstMatch(body);
      expect(refuse, isNotNull);
      expect(refuse!.start, lessThan(update));
    });
  });

  // ══ Окончательная интеграция D3 (ревью клиента) ═══════════════════════════

  group('Окончательная интеграция D3: журнал на экране', () {
    // Журнал «Анализы» на экране — главный рабочий список лаборатории.
    // Первая версия D3 несла приписку о ряде «не этого пациента» только в
    // PDF, Excel и карте пациента: на экране заменённый показывал «Заменён
    // редакцией 2» и прежнее значение — как значение ЭТОГО пациента,
    // исправленное позже.
    final a = _r('a', supersededById: 'r');
    AnalysisRecord head({bool wp = true}) => _r(
      'r',
      supersedesId: 'a',
      revision: 2,
      voided: true,
      kind: wp ? _wp : null,
    );
    String line(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('tile_superseded_a')))
        .data!;

    testWidgets('заменённый ряда «не этого пациента» — с припиской', (
      tester,
    ) async {
      await _wide(tester);
      final repo = _FakeRepo(const IssuedBlankFact.notIssued());
      await tester.pumpWidget(_screen(repo, records: [head(), a]));
      await tester.pumpAndSettle();
      expect(line(tester), startsWith('Заменён редакцией 2'));
      expect(
        line(tester),
        endsWith('(ряд редакций погашен как «результат не этого пациента»)'),
      );
    });

    testWidgets('конец ряда погашен обычным гашением или действует — строка '
        'прежняя, без приписки', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo(const IssuedBlankFact.notIssued());
      await tester.pumpWidget(_screen(repo, records: [head(wp: false), a]));
      await tester.pumpAndSettle();
      expect(line(tester), startsWith('Заменён редакцией 2'));
      expect(line(tester), isNot(contains('ряд редакций')));
      expect(line(tester), isNot(contains('не прочитана')));
      final live = _r('r', status: 'draft', supersedesId: 'a', revision: 2);
      await tester.pumpWidget(_screen(repo, records: [live, a]));
      await tester.pumpAndSettle();
      expect(line(tester), isNot(contains('(')));
    });
  });

  group('Окончательная интеграция D3: окна гашения говорят всё, что будет', () {
    test('«не этого пациента», ряд не прочитан: сказано и о бланках прежних '
        'редакций — «если они есть»', () {
      expect(
        wrongPatientVoidText(number: '2026-000042', chain: null),
        contains(
          'бланк № 2026-000042 и выданные бланки прежних редакций этого '
          'исследования (если они есть: историю редакций прочитать не '
          'удалось) станут в реестре «Недействителен»',
        ),
      );
      expect(
        wrongPatientVoidText(chain: null),
        contains('выданный по ней бланк и выданные бланки прежних редакций'),
      );
      // Ряд прочитан — как раньше.
      expect(
        wrongPatientVoidText(number: '2026-000042'),
        contains('бланк № 2026-000042 станет в реестре «Недействителен»'),
      );
      expect(
        wrongPatientVoidText(number: '2026-000042', chain: true),
        contains(
          'бланк № 2026-000042 и бланки прежних редакций этого исследования '
          'станут',
        ),
      );
    });

    testWidgets('выданная утверждённая редакция, историю не прочитать: окно '
        '«не этого пациента» говорит о бланках прежних редакций', (
      tester,
    ) async {
      await _wide(tester);
      final rv = _r('rv', supersedesId: 'x', revision: 2, ancestor: 'x');
      final repo = _FakeRepo(_issued42, ordersFail: true);
      await tester.pumpWidget(_screen(repo, records: [rv]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент rv');
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('detail_wrong_patient')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'бланк № 2026-000042 и выданные бланки прежних редакций',
        ),
        findsOneWidget,
      );
      await _reason(tester);
      expect(repo.voided, {'rv': _wp});
    });

    // Ряд s0 → s1 → … → s<last>: s0 выдан (выданный предшественник всех
    // редакций), s<last> — черновик, его и гасят.
    List<AnalysisRecord> run(int last) => [
      for (var i = 0; i <= last; i++)
        _r(
          's$i',
          status: i == last ? 'draft' : 'approved',
          supersedesId: i == 0 ? null : 's${i - 1}',
          revision: i == 0 ? null : i + 1,
          supersededById: i == last ? null : 's${i + 1}',
          ancestor: i == 0 ? null : 's0',
        ),
    ];

    test('«Обычное гашение»: дубликат бланка прежней редакции обещан, только '
        'если ряд после него не длиннее, чем проходят правила', () {
      final r3 = run(3);
      final c3 = revisionChain(r3.last, r3);
      expect(issuedAncestorHops(r3.last, c3), 3);
      expect(ordinaryChainVoidText(r3.last, c3), kOrdinaryChainVoidText);
      final r4 = run(4);
      final c4 = revisionChain(r4.last, r4);
      expect(issuedAncestorHops(r4.last, c4), 4);
      final t = ordinaryChainVoidText(r4.last, c4);
      expect(t, isNot(contains('дубликат печатается')));
      expect(
        t,
        contains(
          'дубликат печататься не будет: редакций после него '
          '— 4',
        ),
      );
      expect(t, contains('не дальше $kReprintChainHops редакций'));
      // Предшественника в ряду нет — прежний текст (окна выбора тогда нет).
      expect(issuedAncestorHops(r4.last, null), isNull);
    });

    testWidgets('окно выбора у редакции, за выданным бланком которой четыре '
        'редакции: «обычное» не обещает дубликат', (tester) async {
      await _wide(tester);
      final r4 = run(4);
      final repo = _FakeRepo(
        const IssuedBlankFact.notIssued(),
        orders: {'o-s4': r4},
      );
      await tester.pumpWidget(_screen(repo, records: [r4.last]));
      await tester.pumpAndSettle();
      await _open(tester, 'Пациент s4');
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      expect(find.text('Как погасить редакцию 5?'), findsOneWidget);
      expect(find.text(kOrdinaryChainVoidText), findsNothing);
      expect(
        find.textContaining('дубликат печататься не будет'),
        findsOneWidget,
      );
    });
  });

  group('Окончательная интеграция D3: реестр — дубликат длинного ряда', () {
    LabBlankReplacement rep(int hops) => LabBlankReplacement(
      byNumber: '2026-000077',
      revision: 2,
      chainHops: hops,
    );

    testWidgets('ряд длиннее, чем проходят правила: «Печать дубликата» нет, '
        'сказано почему; Word-копия есть', (tester) async {
      await _pumpRegister(
        tester,
        items: [_issue42()],
        analyses: {'an1': _an1(superseded: true)},
        resolve: (k) => rep(kReprintChainHops + 1),
      );
      expect(find.text('Заменён'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsNothing);
      expect(find.text('Word-копия'), findsOneWidget);
      expect(
        find.text(reprintChainTooLongText(kReprintChainHops + 1)),
        findsOneWidget,
      );
    });

    testWidgets('ряд не длиннее предела: «Печать дубликата» есть', (
      tester,
    ) async {
      await _pumpRegister(
        tester,
        items: [_issue42()],
        analyses: {'an1': _an1(superseded: true)},
        resolve: (k) => rep(kReprintChainHops),
      );
      expect(find.text('Заменён'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsOneWidget);
      expect(
        find.textContaining('Ряд редакций за результатом бланка длиннее'),
        findsNothing,
      );
    });
  });
}
