// Фаза 4 «Ибн Сина», группа D: реестр «Выданные бланки» и бланк после
// исправления результата редакцией (контракт Q4).
//
// Что проверено:
//  * запись выдачи взамен разбирается (вид, номер заменённого, редакция) и
//    ведёт себя как выдача: снимок, дубликат, поиск;
//  * действительность: заменённый редакцией — «Заменён» (не
//    «Недействителен»: его дубликат печатается для архива), с номером
//    нового бланка, «не выдан» или «не прочитан» — словами; погашенный и с
//    подменённым снимком — по-прежнему «Недействителен», и замена этого не
//    перекрывает;
//  * плитки: старый бланк — «Заменён: выдан № <новый>», новый — «Взамен №
//    <старый>»; у обоих «Печать дубликата» и «Word-копия»;
//  * бланк: «Выдан взамен № …» у выдачи взамен, «ЗАМЕНЁН» у дубликата
//    заменённого — в содержании и в напечатанном PDF; сверка снимка
//    (labSnapshotMismatches) работает для обоих.

import 'dart:async';

import 'package:cadmir/core/widgets/koz_widgets.dart' show AppCard;
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/lab_docs/data/lab_documents_repository.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/presentation/issued_documents_tab.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

/// Первая редакция an1 — утверждена, бланк № 42 выдан, затем исправлена
/// редакцией an2.
AnalysisRecord _old({bool superseded = true, Map<String, dynamic>? over}) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      ...approvedAnalysisDoc(),
      if (superseded) 'superseded_by_id': 'an2',
      if (superseded) 'superseded_at': DateTime.utc(2026, 12, 5, 4),
      if (superseded) 'superseded_by': 'u_tech',
      ...?over,
      'id': 'an1',
    });

/// Редакция 2 (an2), утверждена — бланк № 50 выдан взамен № 42.
AnalysisRecord _new() => AnalysisRecord.fromJson(<String, dynamic>{
  ...approvedAnalysisDoc(),
  'supersedes_id': 'an1',
  'revision': 2,
  'correction_reason': 'Опечатка в белке',
  'id': 'an2',
});

Map<String, dynamic> _snap(AnalysisRecord r) => labBlankSnapshot(
  record: r,
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

LabIssueRecord _oldIssue() =>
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
      'snapshot': _snap(_old(superseded: false)),
    });

LabIssueRecord _newIssue() =>
    LabIssueRecord.fromMap('ibn__docs-2026__50', <String, dynamic>{
      'clinic_id': 'ibn',
      'number': '2026-000050',
      'seq': 50,
      'year': 2026,
      'kind': 'replacement',
      'analysis_id': 'an2',
      'patient_id': 'p1',
      'revision': 2,
      'issued_by_name': 'Лаборантова Л. Л.',
      'issued_at': DateTime.utc(2026, 12, 5, 6),
      'snapshot': _snap(_new()),
      'replaces_issue_id': 'ibn__docs-2026__42',
      'replaces_number': '2026-000042',
    });

Future<void> _pump(
  WidgetTester tester, {
  required List<LabIssueRecord> items,
  required Map<String, AnalysisRecord?> analyses,
  FutureOr<LabIssueRecord?> Function(String issueId)? replacementOf,
  LabBlankReplacement Function(LabReplacementKey k)? resolve,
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
          if (resolve != null) return resolve(k);
          final r = replacementOf == null
              ? null
              : await replacementOf(k.issueId);
          return LabBlankReplacement(byNumber: r?.number, revision: k.revision);
        }),
      ],
      child: const MaterialApp(home: Scaffold(body: IssuedDocumentsTab())),
    ),
  );
  await tester.pumpAndSettle();
}

/// Плитка реестра бланка [number].
Finder _tile(String number) => find.ancestor(
  of: find.text('Бланк № $number'),
  matching: find.byType(AppCard),
);

void main() {
  group('Запись выдачи взамен', () {
    test('разбор: вид, номер заменённого, редакция; ведёт себя как выдача', () {
      final r = _newIssue();
      expect(r.isReplacement, isTrue);
      expect(r.isIssue, isFalse);
      expect(r.isNumberedIssue, isTrue);
      expect(r.isLegacy, isFalse);
      expect(r.legacyKind, isNull);
      expect(r.replacesIssueId, 'ibn__docs-2026__42');
      expect(r.replacesNumber, '2026-000042');
      expect(r.revision, 2);
      expect(r.duplicateSourceId, r.id);
      expect(r.patientName, 'Иванов Иван Петрович');
      // Дубликат выдачи взамен находит её как исходную (ФИО, исследование).
      final dup = LabIssueRecord.fromMap('${r.id}__dup1', <String, dynamic>{
        'number': '2026-000050',
        'kind': 'reprint',
        'ref_issue_id': r.id,
      });
      final originals = labIssueOriginals([r, dup]);
      expect(originals[dup.refIssueId], same(r));
      expect(labIssueMatches(dup, 'иванов', original: r), isTrue);
    });

    test('ссылка на замену — только у вида replacement', () {
      final forged = LabIssueRecord.fromMap('x', <String, dynamic>{
        'number': '2026-000001',
        'kind': 'issue',
        'replaces_number': '2026-000000',
        'replaces_issue_id': 'y',
      });
      expect(forged.replacesNumber, isNull);
      expect(forged.replacesIssueId, isNull);
    });

    test('выдачи взамен по id заменённой — для плитки старого бланка', () {
      final m = labIssueReplacements([_oldIssue(), _newIssue()]);
      expect(m.keys, ['ibn__docs-2026__42']);
      expect(m['ibn__docs-2026__42']!.number, '2026-000050');
    });
  });

  group('Действительность после исправления', () {
    test('заменён редакцией: номер нового бланка словами', () {
      final v = labIssueValidity(
        _oldIssue(),
        _old(),
        replacement: const LabBlankReplacement(
          byNumber: '2026-000050',
          revision: 2,
        ),
      );
      expect(v.kind, LabIssueValidityKind.replaced);
      expect(v.invalid, isFalse);
      expect(v.valid, isFalse);
      expect(
        v.text,
        'Заменён: выдан № 2026-000050 — результат исправлен (редакция 2).',
      );
    });

    test('новый бланк не выдан / не прочитан — сказано, что именно', () {
      final none = labIssueValidity(
        _oldIssue(),
        _old(),
        replacement: const LabBlankReplacement(revision: 2),
      );
      expect(none.kind, LabIssueValidityKind.replaced);
      expect(none.text, contains('редакция 2'));
      expect(none.text, contains('ещё не выдан'));
      // Решение владельца D3: цепочку не прочитать (или ещё не спросили) —
      // это не «Заменён»: её конец мог быть погашен как «результат не
      // этого пациента», и тогда бланк недействителен. Раньше незнание
      // выдавалось за заменённый бланк.
      for (final rep in <LabBlankReplacement?>[
        null,
        const LabBlankReplacement(revision: 2, lookupFailed: true),
      ]) {
        final failed = labIssueValidity(_oldIssue(), _old(), replacement: rep);
        expect(failed.kind, LabIssueValidityKind.unconfirmed);
        expect(failed.text, contains('не прочитано'));
        expect(failed.text, isNot(contains('не выдан')));
      }
    });

    test('без замены — действителен (зеркало)', () {
      expect(
        labIssueValidity(_oldIssue(), _old(superseded: false)).valid,
        isTrue,
      );
      expect(labIssueValidity(_newIssue(), _new()).valid, isTrue);
    });

    test('погашен или снимок подменён — «Недействителен», замена этого не '
        'перекрывает', () {
      final voided = labIssueValidity(
        _oldIssue(),
        _old(over: <String, dynamic>{'voided': true, 'void_reason': 'Ошибка'}),
      );
      expect(voided.kind, LabIssueValidityKind.voided);
      expect(voided.invalid, isTrue);
      final forged = labIssueValidity(
        _oldIssue(),
        _old(over: <String, dynamic>{'conclusion': 'Норма'}),
      );
      expect(forged.kind, LabIssueValidityKind.mismatch);
      expect(forged.invalid, isTrue);
    });

    test('сверка снимка работает для обоих: заменённый и редакция', () {
      expect(labSnapshotMismatches(_oldIssue().snapshot!, _old()), isEmpty);
      expect(labSnapshotMismatches(_newIssue().snapshot!, _new()), isEmpty);
      // Снимок старого бланка с результатом новой редакции не сходится.
      expect(
        labSnapshotMismatches(_oldIssue().snapshot!, _new()),
        contains('другой результат'),
      );
    });
  });

  group('Бланк: «Выдан взамен» и «ЗАМЕНЁН»', () {
    test('выдача взамен — «Выдан взамен № …» из записи реестра, и у её '
        'дубликата тоже', () {
      for (final dup in [false, true]) {
        final c = labBlankContentFromIssue(
          _newIssue(),
          duplicate: dup,
          printedDateLabel: '06.12.2026',
        )!;
        expect(c.replacesLine, 'Выдан взамен № 2026-000042');
        expect(c.allText, contains('Выдан взамен № 2026-000042'));
        expect(c.replaced, isFalse);
      }
      // Первичная выдача — без строки «взамен».
      final first = labBlankContentFromIssue(
        _oldIssue(),
        duplicate: false,
        printedDateLabel: '04.12.2026',
      )!;
      expect(first.replacesLine, isNull);
    });

    test('дубликат заменённого — «ЗАМЕНЁН» и номер нового; у выданного '
        'сейчас и у предварительного — никогда', () {
      const rep = LabBlankReplacement(byNumber: '2026-000050', revision: 2);
      final dup = labBlankContentFromIssue(
        _oldIssue(),
        duplicate: true,
        printedDateLabel: '06.12.2026',
        replaced: rep,
      )!;
      expect(dup.replaced, isTrue);
      expect(dup.allText, contains(kLabBlankReplacedMark));
      expect(dup.allText, contains(rep.blankLine));
      expect(dup.fileName, contains('ЗАМЕНЁН'));
      expect(dup.number, '2026-000042');

      final notDup = labBlankContentFromIssue(
        _oldIssue(),
        duplicate: false,
        printedDateLabel: '04.12.2026',
        replaced: rep,
      )!;
      expect(notDup.replaced, isFalse);

      final draft = labBlankContent(
        _snap(_old(superseded: false)),
        mode: LabBlankMode.draft,
        printedDateLabel: '04.12.2026',
        replacesNumber: '2026-000041',
        replaced: rep,
      );
      expect(draft.replacesLine, isNull);
      expect(draft.replaced, isFalse);
    });

    test('напечатанный PDF: «Выдан взамен» и «ЗАМЕНЁН» на бумаге, без '
        '«квадратов»', () async {
      const rep = LabBlankReplacement(byNumber: '2026-000050', revision: 2);
      final c = labBlankContent(
        _snap(_new()),
        mode: LabBlankMode.duplicate,
        number: '2026-000050',
        issuedDateLabel: '05.12.2026',
        printedDateLabel: '06.12.2026',
        replacesNumber: '2026-000042',
        replaced: rep,
      );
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
      );
      final text = pdfPagesText(
        bytes,
      ).join(' ').replaceAll(RegExp(r'\s+'), ' ');
      expect(text, contains('Выдан взамен № 2026-000042'));
      expect(text, contains(kLabBlankReplacedMark));
      expect(text, contains('выдан бланк № 2026-000050'));
    });
  });

  group('Реестр: плитки старого и нового бланка', () {
    testWidgets('оба в периоде: «Заменён: выдан № 50» и «Взамен № 42»; у '
        'обоих дубликат и Word-копия', (tester) async {
      var asked = 0;
      await _pump(
        tester,
        items: [_newIssue(), _oldIssue()],
        analyses: {'an1': _old(), 'an2': _new()},
        replacementOf: (id) {
          asked++;
          return null;
        },
      );
      final old = _tile('2026-000042');
      expect(
        find.descendant(of: old, matching: find.text('Заменён')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: old,
          matching: find.text(
            'Заменён: выдан № 2026-000050 — результат исправлен (редакция 2).',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: old, matching: find.text('Печать дубликата')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: old, matching: find.text('Word-копия')),
        findsOneWidget,
      );
      // Новая выдача найдена среди прочитанных — сервер не спрашивали.
      expect(asked, 0);

      final neu = _tile('2026-000050');
      expect(
        find.descendant(of: neu, matching: find.text('Выдан')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: neu,
          matching: find.text(
            'Взамен № 2026-000042 — результат исправлен (редакция 2).',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: neu, matching: find.text('Word-копия')),
        findsOneWidget,
      );
    });

    // Ревью фазы 4а: бланк «взамен» среди прочитанных назывался заменой и
    // тогда, когда его редакцию погасили: плитка нового — «Недействителен»,
    // плитка старого — «Заменён: выдан № 50», дубликат старого — другое.
    testWidgets('оба в периоде, редакция бланка взамен погашена — плитка '
        'старого не называет его действующей заменой, спрашивает исследование', (
      tester,
    ) async {
      final keys = <LabReplacementKey>[];
      final voidedNew = AnalysisRecord.fromJson(<String, dynamic>{
        ..._new().toJson(),
        'voided': true,
        'void_reason': 'Редакция начата по ошибке',
      });
      await _pump(
        tester,
        items: [_newIssue(), _oldIssue()],
        analyses: {'an1': _old(), 'an2': voidedNew},
        resolve: (k) {
          keys.add(k);
          return LabBlankReplacement(
            byNumber: '2026-000050',
            revision: k.revision,
            voidedRevision: 2,
            voidReason: 'Редакция начата по ошибке',
          );
        },
      );
      expect(keys, isNotEmpty, reason: 'исследование не спрошено');
      expect(keys.last.orderId, _old().orderId);
      expect(keys.last.issueId, 'ibn__docs-2026__42');
      final old = _tile('2026-000042');
      expect(
        find.descendant(
          of: old,
          matching: find.text(
            'Заменён: выдан № 2026-000050 — результат исправлен (редакция 2).',
          ),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: old,
          matching: find.textContaining('действующего результата'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _tile('2026-000050'),
          matching: find.text('Недействителен'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('нового бланка нет в периоде — номер из реестра', (
      tester,
    ) async {
      final asked = <String>[];
      await _pump(
        tester,
        items: [_oldIssue()],
        analyses: {'an1': _old()},
        replacementOf: (id) {
          asked.add(id);
          return _newIssue();
        },
      );
      expect(asked, ['ibn__docs-2026__42']);
      expect(
        find.textContaining('Заменён: выдан № 2026-000050'),
        findsOneWidget,
      );
    });

    testWidgets('реестр о новом бланке не прочитан — «не прочитан», а не «не '
        'выдан»', (tester) async {
      await _pump(
        tester,
        items: [_oldIssue()],
        analyses: {'an1': _old()},
        replacementOf: (id) => throw Exception('offline'),
      );
      // Решение владельца D3: не «Заменён», а «не подтверждён» — ряд
      // редакций мог быть погашен как «результат не этого пациента».
      expect(find.textContaining('не прочитано'), findsOneWidget);
      expect(find.textContaining('ещё не выдан'), findsNothing);
      expect(find.text('Заменён'), findsNothing);
      expect(find.text('Не подтверждён'), findsOneWidget);
    });

    testWidgets('новый бланк не выдан — так и сказано; дубликат старого '
        'остаётся', (tester) async {
      await _pump(
        tester,
        items: [_oldIssue()],
        analyses: {'an1': _old()},
        replacementOf: (id) => null,
      );
      expect(find.textContaining('ещё не выдан'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsOneWidget);
      expect(find.text('Word-копия'), findsOneWidget);
    });

    testWidgets('погашенный — «Недействителен», ни дубликата, ни Word-копии', (
      tester,
    ) async {
      await _pump(
        tester,
        items: [_oldIssue()],
        analyses: {
          'an1': _old(
            superseded: false,
            over: <String, dynamic>{'voided': true, 'void_reason': 'Ошибка'},
          ),
        },
      );
      expect(find.text('Недействителен'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsNothing);
      expect(find.text('Word-копия'), findsNothing);
    });
  });
}
