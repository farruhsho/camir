// Решения владельца после фазы 4а «Ибн Сина» (04.12.2026),
// docs/ibn_sina/PHASE4A.md §11.
//
// D1. Утверждённый результат, по которому бланк ВЫДАН пациенту, не
// гасится: правила отказывают по маркеру выдачи (эмулятор — блок «Решения
// владельца после 4а» test/rules/rules.test.js), а клиент «Погасить» не
// предлагает, пока не узнал С СЕРВЕРА, что бланк не выдавался, и говорит
// словами, почему нельзя и что вместо этого («Исправить (новая
// редакция)»). Здесь — чистые функции решения, карточка и меню журнала
// «Анализы», перепроверка перед окном причины и проводка в репозитории.
//
// D2. Бланк РЕДАКЦИИ печатает «Редакция N, причина: …» — из снимка выдачи,
// поэтому так же на дубликате, на бланке «взамен №» и в Word-копии, и
// сверка снимка (labSnapshotMismatches) её сличает. Бланк и снимок
// не-редакции — прежние; снимок, выданный до D2, сверяется как прежде.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_plan.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_writes.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'lab3_docs_fixtures.dart';

// ── D1: фикстуры ────────────────────────────────────────────────────────────

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Репозиторий анализов: что сервер ответит на «выдан ли бланк» (по
/// очереди; исключение — сбой чтения) и какие записи погашены.
class _FakeRepo implements AnalysesRepository {
  _FakeRepo(this.answers);

  final List<Object> answers;
  var asked = 0;
  final voided = <String>[];

  @override
  Future<IssuedBlankFact> issuedBlankFact(String analysisId) async {
    final a = answers[asked < answers.length ? asked : answers.length - 1];
    asked++;
    if (a is Exception) throw a;
    return a as IssuedBlankFact;
  }

  @override
  Future<void> voidRecord(
    String id, {
    required String reason,
    String? kind,
  }) async {
    voided.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

AuthUser _user(String id, List<String> perms) =>
    AuthUser(id: id, email: '$id@c.kg', fullName: id, permissions: perms);

final _head = _user('head', permissionsForRole(roleLabHead));

const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
  refLow: 3.3,
  refHigh: 5.5,
);

/// Запись лаборатории без карты (карточка не читает историю пациента), по
/// назначению `o-<id>`: редакция и тексты исправления — только у таких.
AnalysisRecord _r(
  String id, {
  String status = 'approved',
  String? supersedesId,
  int? revision,
  String? supersededById,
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

Widget _screen(
  _FakeRepo repo, {
  required List<AnalysisRecord> records,
  AuthUser? user,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user ?? _head)),
    labWorkflowStateProvider.overrideWithValue(LabWorkflowState.on),
    labWorkflowOnProvider.overrideWithValue(true),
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

Future<void> _open(WidgetTester tester, String id) async {
  await tester.tap(find.text('Пациент $id'));
  await tester.pumpAndSettle();
}

/// Пункты меню «⋮» записи [id].
Future<Set<String>> _menu(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('tile_menu_$id')));
  await tester.pumpAndSettle();
  final items = <String>{
    for (final t in [
      'Изменить',
      'Печать',
      'Погасить',
      'Исправить (новая редакция)',
    ])
      if (find.text(t).evaluate().isNotEmpty) t,
  };
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
  return items;
}

const _issued42 = IssuedBlankFact.issued(number: '2026-000042');

/// Перевод строки Windows и Unix — исходники в рабочей копии бывают с CRLF.
final _crlf = String.fromCharCodes(const [13, 10]);
final _lf = String.fromCharCode(10);

// ── D2: фикстуры ────────────────────────────────────────────────────────────

const String _why = 'Опечатка в лейкоцитах: 7 вместо 70';

/// Документ результата-РЕДАКЦИИ (утверждённой) на основе фикстуры фазы 3.
Map<String, dynamic> _revisionDoc({
  Object? revision = 2,
  Object? reason = _why,
  String? ancestor,
}) => <String, dynamic>{
  ...approvedAnalysisDoc(),
  'supersedes_id': 'an0',
  'revision': ?revision,
  'correction_reason': ?reason,
  'issued_ancestor_id': ?ancestor,
};

AnalysisRecord _revision({Object? revision = 2, Object? reason = _why}) =>
    approvedRecord(
      doc: _revisionDoc(revision: revision, reason: reason),
    );

Map<String, dynamic> _snapOf(AnalysisRecord r) => labBlankSnapshot(
  record: r,
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

LabBlankContent _content(
  Map<String, dynamic> snap, {
  LabBlankMode mode = LabBlankMode.issue,
  String? replacesNumber,
}) => labBlankContent(
  snap,
  mode: mode,
  number: mode == LabBlankMode.draft ? null : '2026-000077',
  issuedDateLabel: '05.12.2026',
  printedDateLabel: '06.12.2026',
  replacesNumber: replacesNumber,
);

const String _w =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

/// Абзацы тела Word-копии вне таблиц — по порядку.
List<String> _docxBody(Uint8List bytes) {
  final a = ZipDecoder().decodeBytes(bytes);
  final f = a.findFile('word/document.xml')!;
  final d = XmlDocument.parse(utf8.decode(f.content as List<int>));
  final body = d.findAllElements('body', namespace: _w).single;
  return <String>[
    for (final p in body.childElements)
      if (p.name.local == 'p')
        p.findAllElements('t', namespace: _w).map((t) => t.innerText).join(),
  ];
}

Future<String> _pdfText(LabBlankContent c) async {
  final warnings = <String>[];
  late List<int> bytes;
  await runZoned(
    () async => bytes = await buildLabBlankPdf(c, font: testFont()),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => warnings.add(line),
    ),
  );
  expect(
    warnings.where(
      (w) => w.contains('Unicode') || w.contains('Unable to find a font'),
    ),
    isEmpty,
    reason: 'кириллица строки редакции — без «квадратов»',
  );
  return pdfPagesText(bytes).join(' ').replaceAll(RegExp(r'\s+'), ' ');
}

void main() {
  // ══ D1 ═════════════════════════════════════════════════════════════════════

  group('D1: решение «гасить или исправлять редакцией» — чистые функции', () {
    test('проверка выдачи нужна только утверждённому и действующему', () {
      expect(voidNeedsIssueCheck(_r('a')), isTrue);
      // Утверждённая редакция — так же: её бланк тоже выдаётся.
      expect(
        voidNeedsIssueCheck(_r('r', supersedesId: 'a', revision: 2)),
        isTrue,
      );
      for (final s in ['draft', 'done', 'verified']) {
        expect(voidNeedsIssueCheck(_r('x', status: s)), isFalse, reason: s);
      }
      // Черновик редакции — гасится как раньше (бланка у него нет).
      expect(
        voidNeedsIssueCheck(
          _r('rd', status: 'draft', supersedesId: 'a', revision: 2),
        ),
        isFalse,
      );
      // Заменённый не гасится вовсе (canVoid), погашенный — уже погашен.
      expect(voidNeedsIssueCheck(_r('s', supersededById: 'r')), isFalse);
      expect(voidNeedsIssueCheck(_r('v').copyWith(voided: true)), isFalse);
      // «Цадмир»: статусов нет — проверки нет, гашение как раньше.
      final live = AnalysisRecord.fromJson(const <String, dynamic>{
        'id': 'l',
        'full_name': 'Асанова',
        'birth_year': 1984,
        'analysis_type': 'АЛТ',
        'result': '40',
        'date': '2026-12-01',
      });
      expect(voidNeedsIssueCheck(live), isFalse);
      expect(
        issuedVoidBlock(live, null, readError: 'нет связи'),
        isNull,
        reason: 'у записи «Цадмир» ничего не читается и не запрещается',
      );
    });

    test('выдан — отказ словами: номер, «Исправить (новая редакция)», '
        '«взамен №»', () {
      final t = issuedVoidBlock(_r('a'), _issued42)!;
      expect(t, startsWith('Погасить нельзя'));
      expect(t, contains('бланк № 2026-000042'));
      expect(t, contains('«Исправить (новая редакция)»'));
      expect(t, contains('«взамен № 2026-000042»'));
      // Номер не прочитан (маркер повреждён) — словами, не пусто.
      final n = issuedVoidBlock(_r('a'), const IssuedBlankFact.issued())!;
      expect(n, contains('номер не прочитан'));
      expect(n, contains('«взамен прежнего»'));
    });

    test(
      'выдан до маркеров (фаза 3) — тоже отказ, но без обещания «взамен»',
      () {
        final t = issuedVoidBlock(
          _r('a'),
          const IssuedBlankFact.issued(number: '2026-000007', markerless: true),
        )!;
        expect(t, startsWith('Погасить нельзя'));
        expect(t, contains('без пометки «взамен»'));
        expect(t, isNot(contains('«взамен №')));
      },
    );

    test(
      'не выдан — гашению ничто не мешает; не прочитано — НЕ «не выдан»',
      () {
        expect(
          issuedVoidBlock(_r('a'), const IssuedBlankFact.notIssued()),
          isNull,
        );
        final u = issuedVoidBlock(_r('a'), null, readError: 'нет связи')!;
        expect(u, startsWith('Не удалось проверить, выдан ли'));
        expect(u, contains('(нет связи)'));
        // Черновик: выдача не мешает в любом случае.
        expect(issuedVoidBlock(_r('d', status: 'draft'), _issued42), isNull);
      },
    );
  });

  group('D1: карточка и меню журнала «Анализы»', () {
    testWidgets('выданный утверждённый: «Погасить» нет, сказано почему и что '
        'делать; «Исправить (новая редакция)» есть', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo([_issued42]);
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'a');
      expect(repo.asked, 1, reason: 'выдача читается с сервера');
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(find.text('Гашение'), findsOneWidget);
      expect(
        find.textContaining(
          'Погасить нельзя: по этому результату пациенту '
          'выдан бланк № 2026-000042',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('detail_revise')), findsOneWidget);
    });

    testWidgets('не выданный утверждённый: «Погасить» есть; окно причины '
        'говорит, что бланк не выдавался; гашение записано', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo([const IssuedBlankFact.notIssued()]);
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'a');
      expect(find.text('Гашение'), findsNothing);
      expect(find.byKey(const ValueKey('detail_void')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      // Перепроверка перед окном причины — второе чтение.
      expect(repo.asked, 2);
      expect(
        find.textContaining('Бланк по этой записи пациенту не выдавался'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('reason-dialog-field')),
        'Внесено не тому пациенту',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
      await tester.pumpAndSettle();
      expect(repo.voided, ['a']);
    });

    testWidgets('выдачу не прочитать — «Погасить» нет, сказано «не удалось '
        'проверить»', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo([
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
      ]);
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'a');
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(
        find.textContaining('Не удалось проверить, выдан ли'),
        findsOneWidget,
      );
      expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
    });

    testWidgets('бланк выдали, пока карточка была открыта: перепроверка — '
        'окно «Погасить нельзя» с переходом к редакции, гашения нет', (
      tester,
    ) async {
      await _wide(tester);
      final repo = _FakeRepo([const IssuedBlankFact.notIssued(), _issued42]);
      await tester.pumpWidget(_screen(repo, records: [_r('a')]));
      await tester.pumpAndSettle();
      await _open(tester, 'a');
      await tester.tap(find.byKey(const ValueKey('detail_void')));
      await tester.pumpAndSettle();
      expect(find.text('Погасить нельзя'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Исправить (новая редакция)'),
        findsOneWidget,
      );
      // Окна причины нет — человек не вписывает причину ради отказа.
      expect(find.byKey(const Key('reason-dialog-field')), findsNothing);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(repo.voided, isEmpty);
    });

    testWidgets('меню «⋮»: у утверждённого «Погасить» нет (меню выдачу не '
        'знает), у черновика и черновика редакции — есть', (tester) async {
      await _wide(tester);
      final repo = _FakeRepo([_issued42]);
      await tester.pumpWidget(
        _screen(
          repo,
          records: [
            _r('a'),
            _r('d', status: 'draft'),
            _r('rd', status: 'draft', supersedesId: 'x', revision: 2),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'a'), {
        'Печать',
        'Исправить (новая редакция)',
      });
      expect(await _menu(tester, 'd'), contains('Погасить'));
      expect(await _menu(tester, 'rd'), contains('Погасить'));
      expect(repo.asked, 0, reason: 'меню ничего не читает');
    });
  });

  group('D1: проводка в репозитории (сторож по тексту)', () {
    test('voidRecord проверяет выдачу утверждённого ДО записи гашения', () {
      final src = File(
        'lib/features/analyses/data/analyses_repository.dart',
      ).readAsStringSync().replaceAll(_crlf, _lf);
      final a = src.indexOf('Future<void> voidRecord(');
      expect(a, greaterThan(0), reason: 'voidRecord не найден — сторож слеп');
      final b = src.indexOf("'voided': true,", a);
      expect(b, greaterThan(a), reason: 'запись гашения не найдена');
      final body = src.substring(a, b);
      expect(body, contains('kResultApproved'));
      expect(body, contains('await issuedBlankFact(id)'));
      expect(body, contains('throw LabResultRefused(issuedVoidText(fact))'));
    });

    test('issuedBlankFact: маркер — по документу, без него — выдачи фазы 3, '
        'с сервера', () {
      final src = File(
        'lib/features/lab_docs/data/lab_documents_repository.dart',
      ).readAsStringSync().replaceAll(_crlf, _lf);
      final a = src.indexOf('Future<IssuedBlankFact> issuedBlankFact(');
      expect(a, greaterThan(0), reason: 'issuedBlankFact не найден');
      final body = src.substring(a, src.indexOf('\n  }\n', a));
      expect(body, contains('_markers'));
      expect(body, contains('d.id != labIssueMarkerId(analysisId)'));
      expect(body, contains('_earliestMarkerlessIssue(analysisId)'));
      expect(body, contains('markerless: true'));
      expect(body, contains('Source.server'));
    });
  });

  // ══ D2 ═════════════════════════════════════════════════════════════════════

  group('D2: строка редакции в снимке', () {
    test('не-редакция: ключей снимка ровно столько же, сколько до D2', () {
      final s = _snapOf(approvedRecord());
      expect(s.keys.toSet(), <String>{
        'clinic',
        'patient',
        'study',
        'analysis',
        'status',
        'dates',
        'sections',
        'lab_comment',
        'conclusion',
        'signers',
      });
      expect(labBlankCorrection(approvedRecord()), isNull);
    });

    test('редакция: номер и причина как записаны', () {
      expect(_snapOf(_revision())['correction'], <String, dynamic>{
        'revision': 2,
        'reason': _why,
      });
    });

    test('номера или причины нет — в снимке их нет (не «1» и не пусто)', () {
      expect(_snapOf(_revision(revision: null))['correction'], {
        'reason': _why,
      });
      expect(_snapOf(_revision(reason: null))['correction'], {'revision': 2});
      expect(
        _snapOf(_revision(revision: null, reason: null))['correction'],
        <String, dynamic>{},
      );
    });

    test('первая выдача и выдача взамен несут строку в снимке', () {
      final plain = planLabBlankIssue(
        analysisId: 'an1',
        analysis: _revisionDoc(),
        staff: const <String, dynamic>{'full_name': 'Лаборантова Л. Л.'},
        clinicId: 'ibn',
        version: urineVersion(),
        patient: LabBlankPatient.fromPatient(cardIvanov()),
        brand: kIbnBrand,
        shortCode: 'IBS',
        studyNumberOf: (y, n) => 'IBS-${y % 100}-$n',
        lookedUpFor: null,
        previous: null,
      );
      expect(plain.refusal, isNull);
      expect(plain.snapshot!['correction'], {'revision': 2, 'reason': _why});
      final repl = planLabBlankIssue(
        analysisId: 'an1',
        analysis: _revisionDoc(ancestor: 'an0'),
        staff: const <String, dynamic>{'full_name': 'Лаборантова Л. Л.'},
        clinicId: 'ibn',
        version: urineVersion(),
        patient: LabBlankPatient.fromPatient(cardIvanov()),
        brand: kIbnBrand,
        shortCode: 'IBS',
        studyNumberOf: (y, n) => 'IBS-${y % 100}-$n',
        lookedUpFor: 'an0',
        previous: const LabIssueMarker(
          analysisId: 'an0',
          issueId: 'ibn__docs-2026__42',
          number: '2026-000042',
        ),
      );
      expect(repl.refusal, isNull);
      expect(repl.replaces?.number, '2026-000042');
      expect(repl.snapshot!['correction'], {'revision': 2, 'reason': _why});
    });
  });

  group('D2: сверка снимка (labSnapshotMismatches)', () {
    test('снимок редакции сходится со своей записью', () {
      expect(labSnapshotMismatches(_snapOf(_revision()), _revision()), isEmpty);
    });

    test('снимок, выданный ДО D2 (без ключа), — по-прежнему действителен', () {
      final old = Map<String, dynamic>.of(_snapOf(_revision()))
        ..remove('correction');
      expect(labSnapshotMismatches(old, _revision()), isEmpty);
      // И снимок не-редакции, выданный до D2, — тоже (ключа нет и не было).
      expect(
        labSnapshotMismatches(_snapOf(approvedRecord()), approvedRecord()),
        isEmpty,
      );
    });

    test(
      'подменённая причина или номер, строка у не-редакции — «редакция»',
      () {
        for (final c in <Object>[
          {'revision': 2, 'reason': 'Другая причина'},
          {'revision': 3, 'reason': _why},
          {'reason': _why},
          <String, dynamic>{},
          'испорчено',
        ]) {
          final s = <String, dynamic>{..._snapOf(_revision()), 'correction': c};
          expect(labSnapshotMismatches(s, _revision()), [
            'редакция',
          ], reason: '$c');
        }
        final plain = <String, dynamic>{
          ..._snapOf(approvedRecord()),
          'correction': {'revision': 2, 'reason': _why},
        };
        expect(labSnapshotMismatches(plain, approvedRecord()), ['редакция']);
      },
    );
  });

  group('D2: бланк PDF и Word-копия', () {
    const line = 'Редакция 2, причина: $_why';

    test('выдача, дубликат, выдача взамен и предварительный — со строкой', () {
      final snap = _snapOf(_revision());
      final issue = _content(snap);
      expect(issue.revisionLine, line);
      expect(issue.allText, contains(line));
      expect(
        _content(snap, mode: LabBlankMode.duplicate).allText,
        contains(line),
      );
      final repl = _content(snap, replacesNumber: '2026-000042');
      expect(repl.allText, containsAll(['Выдан взамен № 2026-000042', line]));
      expect(_content(snap, mode: LabBlankMode.draft).allText, contains(line));
      // Дубликат по записи реестра — из её снимка.
      final dup = labBlankContentFromIssue(
        LabIssueRecord.fromMap('ibn__docs-2026__77', <String, dynamic>{
          'clinic_id': 'ibn',
          'number': '2026-000077',
          'kind': 'replacement',
          'analysis_id': 'an1',
          'replaces_number': '2026-000042',
          'replaces_issue_id': 'ibn__docs-2026__42',
          'snapshot': snap,
          'issued_at': DateTime.utc(2026, 12, 5, 6),
        }),
        duplicate: true,
        printedDateLabel: '06.12.2026',
      )!;
      expect(dup.allText, containsAll(['Выдан взамен № 2026-000042', line]));
    });

    test('не-редакция и снимок до D2 — строки нет', () {
      final plain = _content(_snapOf(approvedRecord()));
      expect(plain.revisionLine, isNull);
      expect(plain.allText.where((t) => t.startsWith('Редакция')), isEmpty);
      final old = Map<String, dynamic>.of(_snapOf(_revision()))
        ..remove('correction');
      expect(_content(old).revisionLine, isNull);
      expect(
        _content(<String, dynamic>{...old, 'correction': null}).revisionLine,
        isNull,
      );
    });

    test('неизвестное — словами: номер не записан, причина не записана', () {
      expect(
        labBlankRevisionLine(const <String, dynamic>{}),
        'Редакция (номер не записан), причина: не записана',
      );
      expect(
        labBlankRevisionLine(const <String, dynamic>{'revision': 3}),
        'Редакция 3, причина: не записана',
      );
      expect(
        labBlankRevisionLine(const <String, dynamic>{'reason': ' x '}),
        'Редакция (номер не записан), причина: x',
      );
      // Повреждённый ключ снимка — строка есть (это редакция), сведений нет.
      final broken = <String, dynamic>{
        ..._snapOf(_revision()),
        'correction': 'испорчено',
      };
      expect(
        _content(broken).revisionLine,
        'Редакция (номер не записан), причина: не записана',
      );
      expect(
        _snapOf(_revision(revision: null))['correction'],
        isNot(contains('revision')),
      );
      expect(
        _content(_snapOf(_revision(revision: null))).revisionLine,
        'Редакция (номер не записан), причина: $_why',
      );
    });

    test(
      'напечатанный PDF: строка на бумаге, кириллица без «квадратов»',
      () async {
        final text = await _pdfText(
          _content(_snapOf(_revision()), replacesNumber: '2026-000042'),
        );
        expect(text, contains(line));
        expect(text, contains('Выдан взамен № 2026-000042'));
        final plain = await _pdfText(_content(_snapOf(approvedRecord())));
        expect(plain, isNot(contains('Редакция')));
      },
    );

    test('Word-копия: строка там же, где на PDF; у не-редакции нет', () {
      final snap = _snapOf(_revision());
      final body = _docxBody(
        buildLabBlankDocx(
          snap,
          number: '2026-000077',
          replacesNumber: '2026-000042',
          issuedDateLabel: '05.12.2026',
          madeDateLabel: '06.12.2026',
        ),
      );
      final i = body.indexOf('Выдан взамен № 2026-000042');
      expect(i, greaterThan(0));
      expect(body[i + 1], line);
      final dup = _docxBody(
        buildLabBlankDocx(
          snap,
          number: '2026-000077',
          duplicate: true,
          issuedDateLabel: '05.12.2026',
          madeDateLabel: '06.12.2026',
        ),
      );
      expect(dup, contains(line));
      final plain = _docxBody(
        buildLabBlankDocx(
          _snapOf(approvedRecord()),
          number: '2026-000042',
          issuedDateLabel: '04.12.2026',
          madeDateLabel: '10.12.2026',
        ),
      );
      expect(plain.where((p) => p.startsWith('Редакция')), isEmpty);
    });
  });
}
