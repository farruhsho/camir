// Фаза 4 «Ибн Сина», группа D: пакет выдачи номерного бланка — маркер
// «один бланк на результат» (контракт Q3) и выдача взамен (Q4).
//
// Транзакцию без эмулятора не запустить, поэтому проверены чистые части,
// из которых она состоит, — с обеих сторон: каждому отказу зеркальное «да»
// с одним изменённым условием; ключи — против firestore.rules; проводка
// транзакции (маркер пишется ТЕМ ЖЕ пакетом, маркеры читаются в ней) —
// сторожем по тексту, который сам проверен поломкой.

import 'dart:io';

import 'package:cadmir/core/pdf/document_number.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_plan.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_writes.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

const Object _t = 'SERVER_TIME';

const LabIssueMarker _prev = LabIssueMarker(
  analysisId: 'an0',
  issueId: 'ibn__docs-2026__41',
  number: '2026-000041',
);

LabBlankIssueWrites _writes({
  int? counter = 41,
  int revision = 1,
  LabIssueMarker? replaces,
}) => buildLabBlankIssueWrites(
  clinicId: 'ibn',
  year: 2026,
  counterSeq: counter,
  analysisId: 'an1',
  patientId: 'p1',
  revision: revision,
  snapshot: const <String, dynamic>{'k': 'v'},
  layoutVersion: kLabBlankLayoutVersion,
  issuedBy: 'u_tech',
  issuedByName: ' Лаборантова Л. Л. ',
  serverTime: _t,
  replaces: replaces,
);

/// Строковые литералы внутри [src].
Set<String> _quoted(String src) =>
    RegExp(r"'([^']*)'").allMatches(src).map((m) => m.group(1)!).toSet();

/// Тело функции правил [name] — до первой `}`.
String _rulesFunction(String rules, String name) {
  final at = rules.indexOf('function $name');
  expect(at, greaterThan(0), reason: 'в firestore.rules нет $name');
  return rules.substring(at, rules.indexOf('}', at));
}

/// Исправленная редакция an1 результата an0 (Q1): тот же документ, что
/// фикстура фазы 3, плюс ключи редакции. [ancestor] — выданный
/// предшественник (`issued_ancestor_id`, ревью фазы 4а): по умолчанию an0 —
/// бланк исправленного выдан.
Map<String, dynamic> _revisionDoc({
  String? supersedes = 'an0',
  int? revision = 2,
  String? supersededBy,
  String? ancestor = 'an0',
}) => <String, dynamic>{
  ...approvedAnalysisDoc(),
  'supersedes_id': ?supersedes,
  'revision': ?revision,
  'correction_reason': 'Опечатка в белке',
  'superseded_by_id': ?supersededBy,
  'issued_ancestor_id': ?ancestor,
};

LabBlankIssueStep _step(
  Map<String, dynamic> doc, {
  String? lookedUpFor,
  LabIssueMarker? previous,
}) => planLabBlankIssue(
  analysisId: 'an1',
  analysis: doc,
  staff: const <String, dynamic>{'full_name': 'Лаборантова Л. Л.'},
  clinicId: 'ibn',
  version: urineVersion(),
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumberOf: (y, n) => 'IBS-${y % 100}-$n',
  lookedUpFor: lookedUpFor,
  previous: previous,
);

/// Тело метода `issue(` репозитория — от сигнатуры до следующего метода.
String _issueBody(String src) {
  final a = src.indexOf('Future<LabBlankIssueOutcome> issue(');
  expect(a, greaterThan(0), reason: 'метод issue( не найден — сторож слеп');
  final b = src.indexOf('Future<String> reprint(', a);
  expect(b, greaterThan(a), reason: 'конец метода issue( не найден');
  return src.substring(a, b);
}

/// Что не так с проводкой транзакции выдачи в [body]; пусто — всё на месте.
List<String> _wiringProblems(String body) => <String>[
  if (!body.contains('_db.runTransaction<LabBlankIssueOutcome>('))
    'выдача не в транзакции',
  if (!body.contains(
    'tx.set(counterRef, w.counterDoc, SetOptions(merge: true));',
  ))
    'нет шага счётчика в транзакции',
  if (!body.contains('tx.set(_col.doc(w.issueId), w.issueDoc);'))
    'нет записи о выдаче в транзакции',
  if (!body.contains('tx.set(_markers.doc(w.markerId), w.markerDoc);'))
    'нет маркера в том же пакете (Q3)',
  if (!body.contains('await tx.get(ownMarkerRef)'))
    'маркер результата не читается в транзакции',
  if (!body.contains('LabBlankIssueOutcome.alreadyIssued('))
    'найденный маркер не ведёт к дубликату',
  if (!body.contains(
    'await tx.get(_markers.doc(labIssueMarkerId(previousId)))',
  ))
    'маркер прежней редакции не читается в транзакции (Q4)',
  // Ревью фазы 4а: «взамен» решает выданный предшественник, а не ссылка
  // редакции на ближайший заменённый (её правила больше не смотрят).
  if (!body.contains('final previousId = labIssuedAncestorIdOf(data);'))
    'взамен решается не по выданному предшественнику (Q4)',
  if (!body.contains('replaces: step.replaces'))
    'выдача взамен не доходит до записи',
];

void main() {
  group('Маркер выдачи (Q3)', () {
    test('документ маркера: ровно ключи контракта, id — id результата', () {
      final w = _writes();
      expect(w.markerId, 'an1');
      expect(labIssueMarkerId('an1'), 'an1');
      expect(w.markerDoc, <String, dynamic>{
        'clinic_id': 'ibn',
        'analysis_id': 'an1',
        'issue_id': 'ibn__docs-2026__42',
        'number': '2026-000042',
        'created_at': _t,
        'created_by': 'u_tech',
      });
      expect(w.markerDoc.keys.toSet(), kLabIssueMarkerKeys.toSet());
      expect(kLabIssueMarkersCollection, 'lab_issue_markers');
      // Репозиторий пишет имя литералом (сторож изоляции клиник читает
      // только литералы) — тем же, что константа.
      expect(
        File(
          'lib/features/lab_docs/data/lab_documents_repository.dart',
        ).readAsStringSync(),
        contains("collection('$kLabIssueMarkersCollection')"),
      );
    });

    test('маркер называет ЭТУ выдачу и её номер — и у выдачи взамен', () {
      for (final w in [_writes(), _writes(revision: 2, replaces: _prev)]) {
        expect(w.markerDoc['issue_id'], w.issueId);
        expect(w.markerDoc['number'], w.number);
        expect(w.markerDoc['number'], w.issueDoc['number']);
      }
    });

    test('разбор маркера: повреждённый (без id выдачи или номера) — null', () {
      final ok = LabIssueMarker.fromMap('an1', <String, dynamic>{
        'analysis_id': 'an1',
        'issue_id': 'ibn__docs-2026__42',
        'number': '2026-000042',
      })!;
      expect(ok.issueId, 'ibn__docs-2026__42');
      expect(ok.number, '2026-000042');
      expect(ok.analysisId, 'an1');
      expect(
        LabIssueMarker.fromMap('an1', <String, dynamic>{'number': '1'}),
        isNull,
      );
      expect(
        LabIssueMarker.fromMap('an1', <String, dynamic>{'issue_id': 'x'}),
        isNull,
      );
      expect(LabIssueMarker.fromMap('an1', null), isNull);
      // Без analysis_id — id документа (id маркера = id результата).
      expect(
        LabIssueMarker.fromMap('an7', <String, dynamic>{
          'issue_id': 'x',
          'number': '1',
        })!.analysisId,
        'an7',
      );
    });
  });

  group('Запись о выдаче (Q3/Q4)', () {
    test('первичная: как в фазе 3, редакция — из результата', () {
      final w = _writes();
      expect(w.isReplacement, isFalse);
      expect(w.issueDoc['kind'], kLabIssueKind);
      expect(w.issueDoc['revision'], 1);
      expect(w.issueDoc.keys.toSet(), kLabIssueDocKeys.toSet());
      expect(w.counterDoc, <String, dynamic>{'seq': 42});
      expect(w.issueId, 'ibn__docs-2026__42');
      expect(w.issueDoc['issued_by_name'], 'Лаборантова Л. Л.');
    });

    test('первичная выдача редакции 2 (прежняя не выдавалась) — revision 2, '
        'без ссылок на замену', () {
      final w = _writes(revision: 2);
      expect(w.issueDoc['kind'], kLabIssueKind);
      expect(w.issueDoc['revision'], 2);
      expect(w.issueDoc.containsKey('replaces_issue_id'), isFalse);
      expect(w.issueDoc.containsKey('replaces_number'), isFalse);
    });

    test('взамен: вид replacement, тот же счётчик и id, ссылки — из маркера '
        'прежней редакции', () {
      final w = _writes(revision: 2, replaces: _prev);
      expect(w.isReplacement, isTrue);
      expect(w.issueDoc, <String, dynamic>{
        'clinic_id': 'ibn',
        'number': '2026-000042',
        'seq': 42,
        'year': 2026,
        'kind': 'replacement',
        'analysis_id': 'an1',
        'patient_id': 'p1',
        'revision': 2,
        'format': 'pdf',
        'layout_version': kLabBlankLayoutVersion,
        'snapshot': const <String, dynamic>{'k': 'v'},
        'issued_by': 'u_tech',
        'issued_by_name': 'Лаборантова Л. Л.',
        'issued_at': _t,
        'replaces_issue_id': 'ibn__docs-2026__41',
        'replaces_number': '2026-000041',
      });
      expect(w.issueDoc.keys.toSet(), kLabReplacementDocKeys.toSet());
      expect(w.counterId, 'ibn__docs-2026');
      expect(w.counterDoc, <String, dynamic>{'seq': 42});
      expect(w.issueId, 'ibn__docs-2026__42');
    });

    test('ключи и вид совпадают с firestore.rules', () {
      // Окончания строк — как в репозитории на Windows (CRLF) или LF:
      // сверяется текст, а не перевод строки.
      final rules = File(
        'firestore.rules',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        _quoted(_rulesFunction(rules, 'replacementKeys()')),
        kLabReplacementDocKeys.toSet(),
        reason:
            'replacementKeys() в правилах и kLabReplacementDocKeys '
            'разошлись',
      );
      expect(
        _quoted(_rulesFunction(rules, 'labMarkerKeys()')),
        kLabIssueMarkerKeys.toSet(),
        reason: 'labMarkerKeys() в правилах и kLabIssueMarkerKeys разошлись',
      );
      expect(
        _quoted(_rulesFunction(rules, 'issueKeys()')),
        kLabIssueDocKeys.toSet(),
      );
      expect(rules, contains('match /lab_issue_markers/{aid}'));
      expect(rules, contains("get('kind', '') == 'replacement'"));
      expect(kLabReplacementKind, 'replacement');
    });
  });

  // Ревью фазы 4а: вид выдачи решает выданный предшественник
  // (issued_ancestor_id), а не ссылка редакции на ближайший заменённый.
  group('Первичная или взамен — с обеих сторон', () {
    test('выданного предшественника нет — первичная', () {
      final k = planLabIssueKind(
        ancestorId: null,
        lookedUpFor: null,
        previous: null,
      );
      expect(k.refusal, isNull);
      expect(k.replaces, isNull);
    });

    test('предшественник выдан — взамен его номера', () {
      final k = planLabIssueKind(
        ancestorId: 'an0',
        lookedUpFor: 'an0',
        previous: _prev,
      );
      expect(k.refusal, isNull);
      expect(k.replaces, same(_prev));
    });

    test('предшественник назван, а его маркера нет — отказ, а не обычный '
        'второй номер', () {
      final k = planLabIssueKind(
        ancestorId: 'an0',
        lookedUpFor: 'an0',
        previous: null,
      );
      expect(k.refusal, contains('не найдена'));
      expect(k.replaces, isNull);
    });

    test('маркер предшественника не прочитан или прочитан не тот — отказ', () {
      for (final looked in <String?>[null, 'an9']) {
        final k = planLabIssueKind(
          ancestorId: 'an0',
          lookedUpFor: looked,
          previous: null,
        );
        expect(k.refusal, contains('Не проверено'), reason: '$looked');
        expect(k.replaces, isNull);
      }
      final wrong = planLabIssueKind(
        ancestorId: 'an0',
        lookedUpFor: 'an0',
        previous: const LabIssueMarker(
          analysisId: 'an9',
          issueId: 'i9',
          number: '2026-000009',
        ),
      );
      expect(wrong.refusal, isNotNull);
      expect(wrong.replaces, isNull);
    });

    test('без предшественника «взамен» не бывает', () {
      final k = planLabIssueKind(
        ancestorId: '  ',
        lookedUpFor: null,
        previous: _prev,
      );
      expect(k.refusal, isNotNull);
    });

    test('issued_ancestor_id из документа: пустое и не строка — нет', () {
      expect(labIssuedAncestorIdOf(null), isNull);
      expect(labIssuedAncestorIdOf(<String, dynamic>{}), isNull);
      expect(
        labIssuedAncestorIdOf(<String, dynamic>{'issued_ancestor_id': ' '}),
        isNull,
      );
      expect(
        labIssuedAncestorIdOf(<String, dynamic>{'issued_ancestor_id': 5}),
        isNull,
      );
      expect(
        labIssuedAncestorIdOf(<String, dynamic>{'issued_ancestor_id': ' an0 '}),
        'an0',
      );
      // Ссылка редакции на заменённый вид выдачи больше не решает.
      expect(
        labIssuedAncestorIdOf(<String, dynamic>{'supersedes_id': 'an0'}),
        isNull,
      );
    });
  });

  group('Шаг транзакции выдачи фазы 4', () {
    test('утверждённая редакция 2, прежняя выдана — взамен, редакция 2', () {
      final s = _step(_revisionDoc(), lookedUpFor: 'an0', previous: _prev);
      expect(s.refusal, isNull);
      expect(s.revision, 2);
      expect(s.replaces, same(_prev));
      expect(s.patientId, 'p1');
      expect(s.snapshot, isNotNull);
    });

    test('та же редакция, прежняя не выдана (предшественника нет) — '
        'первичная', () {
      final s = _step(_revisionDoc(ancestor: null));
      expect(s.refusal, isNull);
      expect(s.revision, 2);
      expect(s.replaces, isNull);
    });

    test('результат заново после погашенного выданного (не редакция) — '
        'взамен его бланка', () {
      final doc = <String, dynamic>{
        ...approvedAnalysisDoc(),
        'issued_ancestor_id': 'an0',
      };
      final s = _step(doc, lookedUpFor: 'an0', previous: _prev);
      expect(s.refusal, isNull);
      expect(s.revision, 1);
      expect(s.replaces, same(_prev));
      // Без прочитанного маркера предшественника — не обычный второй номер.
      expect(_step(doc).refusal, isNotNull);
    });

    test('запись фазы 3 (без ключей редакции) — редакция 1, первичная', () {
      final s = _step(approvedAnalysisDoc());
      expect(s.refusal, isNull);
      expect(s.revision, 1);
      expect(s.replaces, isNull);
    });

    test('заменённый редакцией результат — номерной бланк не выдаётся, '
        'сказано, какой редакцией', () {
      final s = _step(
        _revisionDoc(
          supersedes: null,
          revision: null,
          supersededBy: 'an2',
          ancestor: null,
        ),
      );
      expect(s.refusal, contains('исправлен редакцией 2'));
      expect(s.snapshot, isNull);
      // Зеркало: тот же документ без пометки замены — выдаётся.
      expect(
        _step(
          _revisionDoc(supersedes: null, revision: null, ancestor: null),
        ).refusal,
        isNull,
      );
    });

    test('редакция не утверждена — отказ, как у фазы 3 (ничего не '
        'утверждается само)', () {
      final doc = _revisionDoc()..['status'] = 'done';
      final s = _step(doc, lookedUpFor: 'an0', previous: _prev);
      expect(s.refusal, contains('не утверждён'));
      expect(s.replaces, isNull);
    });
  });

  group('Проводка транзакции выдачи (сторож)', () {
    final src = File(
      'lib/features/lab_docs/data/lab_documents_repository.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('счётчик, выдача и маркер — одним пакетом; маркеры читаются в '
        'транзакции', () {
      expect(_wiringProblems(_issueBody(src)), isEmpty);
    });

    test('сторож видит поломку: без маркера, маркер вне транзакции, без '
        'чтения прежней редакции', () {
      final body = _issueBody(src);
      final bySupersedes = body.replaceAll(
        'labIssuedAncestorIdOf(data)',
        "data?['supersedes_id'] as String?",
      );
      expect(
        _wiringProblems(bySupersedes),
        contains(contains('предшественник')),
      );
      final noMarker = body.replaceAll(
        'tx.set(_markers.doc(w.markerId), w.markerDoc);',
        '',
      );
      expect(_wiringProblems(noMarker), contains(contains('маркера')));
      final outside = body.replaceAll(
        'tx.set(_markers.doc(w.markerId), w.markerDoc);',
        '_markers.doc(w.markerId).set(w.markerDoc);',
      );
      expect(_wiringProblems(outside), isNotEmpty);
      final noPrev = body.replaceAll(
        'await tx.get(_markers.doc(labIssueMarkerId(previousId)))',
        'null',
      );
      expect(_wiringProblems(noPrev), contains(contains('Q4')));
      final noOwn = body.replaceAll('await tx.get(ownMarkerRef)', 'null');
      expect(_wiringProblems(noOwn), isNotEmpty);
    });

    test(
      'прежней функции выдачи без маркера нет — ни определения, ни вызова',
      () {
        // issueLabDocumentNumber (lib/core/pdf/document_number.dart) писала
        // выдачу БЕЗ маркера — после фазы 4 правила её отклоняют. Удалена при
        // интеграции фазы 4а; сторож не даёт ни вернуть её, ни вызвать. Выдача
        // — только LabDocumentsRepository.issue.
        var files = 0;
        for (final f in Directory('lib').listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
          files++;
          final path = f.path.replaceAll('\\', '/');
          final code = f
              .readAsStringSync()
              .split('\n')
              .where((l) => !l.trimLeft().startsWith('//'))
              .join('\n');
          for (final name in ['issueLabDocumentNumber', 'LabIssueOutcome']) {
            expect(
              RegExp('\\b$name\\b').hasMatch(code),
              isFalse,
              reason: '$path: $name — выдача без маркера',
            );
          }
        }
        expect(files, greaterThan(100), reason: 'lib не прочитан');
      },
    );
  });
}
