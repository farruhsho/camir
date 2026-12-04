// Фаза 3 «Ибн Сина», группа D: номерной бланк лаборатории — номер и
// запись о выдаче ОДНИМ пакетом (контракт P4), дубликат — тот же номер.
//
// Транзакцию без эмулятора не запустить, поэтому проверены чистые части,
// из которых она состоит: что именно пишется (ключи — против
// firestore.rules), какой номер и id, и решение «выдавать ли» по
// прочитанному в транзакции результату — с обеих сторон: каждому отказу —
// зеркальное «да» с одним изменённым условием.

import 'dart:io';

import 'package:cadmir/core/pdf/document_number.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_plan.dart';
import 'package:cadmir/features/lab_refs/domain/analysis_type_version.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

const Object _marker = 'SERVER_TIME';

LabIssueWrites _writes({int? counter}) => buildLabIssueWrites(
  clinicId: 'ibn',
  year: 2026,
  counterSeq: counter,
  analysisId: 'an1',
  patientId: 'p1',
  snapshot: const <String, dynamic>{'k': 'v'},
  layoutVersion: kLabBlankLayoutVersion,
  issuedBy: 'u_reg',
  issuedByName: ' Регистратор Р. Р. ',
  serverTime: _marker,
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

LabIssuePlan _plan({
  Map<String, dynamic>? analysis,
  bool noAnalysis = false,
  Map<String, dynamic>? staff = const <String, dynamic>{
    'full_name': 'Регистратор Р. Р.',
  },
  AnalysisTypeVersion? version,
  bool noVersion = false,
  bool noPatient = false,
  String clinicId = 'ibn',
}) => planLabIssue(
  analysisId: 'an1',
  analysis: noAnalysis ? null : (analysis ?? approvedAnalysisDoc()),
  staff: staff,
  clinicId: clinicId,
  version: noVersion ? null : (version ?? urineVersion()),
  patient: noPatient ? null : LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumberOf: (y, n) => 'IBS-${y % 100}-$n',
);

void main() {
  group('Пакет выдачи: счётчик + запись о выдаче', () {
    test('счётчика за год нет — номер 1, id и номер по формату', () {
      final w = _writes();
      expect(w.seq, 1);
      expect(w.counterId, 'ibn__docs-2026');
      expect(w.counterDoc, <String, dynamic>{'seq': 1});
      expect(w.issueId, 'ibn__docs-2026__1');
      expect(w.number, '2026-000001');
    });

    test('счётчик 41 — номер 42: ровно следующий, тот же формат, что у '
        'прежних бланков', () {
      final w = _writes(counter: 41);
      expect(w.seq, 42);
      expect(w.counterDoc['seq'], 42);
      expect(w.issueId, 'ibn__docs-2026__42');
      expect(w.number, formatDocumentNumber(2026, 42));
      expect(w.issueDoc['number'], '2026-000042');
    });

    test('документ выдачи: все поля P4', () {
      final d = _writes(counter: 41).issueDoc;
      expect(d, <String, dynamic>{
        'clinic_id': 'ibn',
        'number': '2026-000042',
        'seq': 42,
        'year': 2026,
        'kind': 'issue',
        'analysis_id': 'an1',
        'patient_id': 'p1',
        'revision': 1,
        'format': 'pdf',
        'layout_version': kLabBlankLayoutVersion,
        'snapshot': const <String, dynamic>{'k': 'v'},
        'issued_by': 'u_reg',
        // Как в профиле, без краёв: правила сверяют full_name.trim().
        'issued_by_name': 'Регистратор Р. Р.',
        'issued_at': _marker,
      });
      expect(d.keys.toSet(), kLabIssueDocKeys.toSet());
    });

    test('дубликат: тот же номер, ссылка на выдачу, без снимка и без '
        'шага счётчика', () {
      final issue = _writes(counter: 41);
      final d = buildLabReprintDoc(
        issueId: issue.issueId,
        issue: issue.issueDoc,
        layoutVersion: kLabBlankLayoutVersion,
        issuedBy: 'u_tech',
        issuedByName: 'Лаборантова Л. Л.',
        serverTime: _marker,
      );
      expect(d, <String, dynamic>{
        'clinic_id': 'ibn',
        'number': '2026-000042',
        'kind': 'reprint',
        'ref_issue_id': 'ibn__docs-2026__42',
        'analysis_id': 'an1',
        'patient_id': 'p1',
        'format': 'pdf',
        'layout_version': kLabBlankLayoutVersion,
        'issued_by': 'u_tech',
        'issued_by_name': 'Лаборантова Л. Л.',
        'issued_at': _marker,
      });
      expect(d.keys.toSet(), kLabReprintDocKeys.toSet());
      expect(d.containsKey('snapshot'), isFalse);
      expect(labReprintDocId(issue.issueId, 2), 'ibn__docs-2026__42__dup2');
    });

    test('номер дубликата — наибольший записанный + 1, чужие id не в счёт', () {
      const id = 'ibn__docs-2026__42';
      expect(nextLabReprintIndex(id, const <String>[]), 1);
      expect(nextLabReprintIndex(id, ['${id}__dup1', '${id}__dup2']), 3);
      expect(nextLabReprintIndex(id, ['${id}__dup3', '${id}__dup1']), 4);
      expect(
        nextLabReprintIndex(id, [
          'ibn__docs-2026__4__dup9',
          'ibn__docs-2026__420__dup7',
          '${id}__dupX',
        ]),
        1,
      );
    });

    test(
      'ключи и форматы совпадают с firestore.rules (ветка lab_workflow)',
      () {
        final rules = File('firestore.rules').readAsStringSync();
        expect(
          _quoted(_rulesFunction(rules, 'issueKeys()')),
          kLabIssueDocKeys.toSet(),
          reason: 'issueKeys() в правилах и kLabIssueDocKeys разошлись',
        );
        expect(
          _quoted(_rulesFunction(rules, 'reprintKeys()')),
          kLabReprintDocKeys.toSet(),
          reason: 'reprintKeys() в правилах и kLabReprintDocKeys разошлись',
        );
        // id выдачи: '<клиника>__docs-<год>__<seq>' — так его собирают
        // правила (labIssueOk), и счётчик — '<клиника>__docs-<год>'.
        final ok = _rulesFunction(rules, 'labIssueOk(');
        expect(ok, contains("d.clinic_id + '__docs-' + string(d.year) + '__'"));
        expect(
          ok,
          contains(
            "counterStepTo(d.clinic_id + '__docs-' + string(d.year), d.seq)",
          ),
        );
        expect(rules, contains(r"iid.matches('.+__dup[1-9][0-9]{0,3}')"));
        expect(rules, contains("get('kind', '') == 'issue'"));
        expect(rules, contains("get('kind', '') == 'reprint'"));
        expect(kLabIssueKind, 'issue');
        expect(kLabReprintKind, 'reprint');
      },
    );
  });

  group('Решение «выдавать ли номерной бланк» — с обеих сторон', () {
    test('утверждён, версия норм, карта, своя клиника — выдаётся', () {
      final p = _plan();
      expect(p.refusal, isNull);
      expect(p.patientId, 'p1');
      expect(p.issuedByName, 'Регистратор Р. Р.');
      final s = p.snapshot!;
      expect((s['study'] as Map)['number'], 'IBS-26-123');
      // Выдающий (регистратор) НЕ подписант: подписи — из результата.
      expect(s.toString(), isNot(contains('Регистратор')));
      expect(
        [for (final x in s['signers'] as List) (x as Map)['name']],
        ['Лаборантова Л. Л.', 'Заведующая З. З.'],
      );
    });

    final refusals = <String, LabIssuePlan Function()>{
      'результата нет': () => _plan(noAnalysis: true),
      'чужая клиника': () => _plan(clinicId: 'default'),
      'погашен': () => _plan(analysis: approvedAnalysisDoc(voided: true)),
      'черновик': () => _plan(analysis: approvedAnalysisDoc(status: 'draft')),
      'внесён, не проверен': () =>
          _plan(analysis: approvedAnalysisDoc(status: 'done')),
      'проверен, не утверждён': () =>
          _plan(analysis: approvedAnalysisDoc(status: 'verified')),
      'статус не вёлся': () =>
          _plan(analysis: approvedAnalysisDoc()..remove('status')),
      'статус не из списка': () =>
          _plan(analysis: approvedAnalysisDoc(status: 'APPROVED')),
      'нормы не утверждены (template_version null)': () =>
          _plan(analysis: approvedAnalysisDoc(templateVersion: null)),
      'старая запись без ключа версии': () =>
          _plan(analysis: approvedAnalysisDoc(withTemplateKey: false)),
      'утвердивший не записан': () =>
          _plan(analysis: approvedAnalysisDoc(approvedBy: null)),
      'нет карты в записи': () =>
          _plan(analysis: approvedAnalysisDoc(patientId: null)),
      'карта не прочитана': () => _plan(noPatient: true),
      'версия норм не прочитана': () => _plan(noVersion: true),
      'прочитана другая версия': () => _plan(version: urineVersion(version: 2)),
      'версия другого вида': () => _plan(version: urineVersion(typeId: 'x')),
    };
    for (final e in refusals.entries) {
      test('отказ словами: ${e.key}', () {
        final p = e.value();
        expect(p.refusal, isNotNull);
        expect(p.refusal, isNotEmpty);
        expect(p.snapshot, isNull);
        expect(p.patientId, isNull);
      });
    }

    test('отказ «не утверждён» объясняет и предлагает предварительный', () {
      final r = _plan(analysis: approvedAnalysisDoc(status: 'done')).refusal!;
      expect(r, contains('не утверждён'));
      expect(r, contains('предварительный'));
    });

    test('ФИО выдающего пустое в профиле — выдача не блокируется (так '
        'сверяют правила), в реестре — пусто', () {
      final p = _plan(staff: const <String, dynamic>{});
      expect(p.refusal, isNull);
      expect(p.issuedByName, '');
    });

    test('предварительный бланк — причина словами', () {
      expect(labBlankDraftReason(approvedRecord()), isNull);
      expect(
        labBlankDraftReason(
          approvedRecord(doc: approvedAnalysisDoc(status: 'verified')),
        ),
        contains('не утверждён'),
      );
      expect(
        labBlankDraftReason(
          approvedRecord(doc: approvedAnalysisDoc(templateVersion: null)),
        ),
        'референсные значения этого вида не утверждены',
      );
    });
  });

  test('бренд без настроек — снимок без реквизитов, но не чужих', () {
    final p = planLabIssue(
      analysisId: 'an1',
      analysis: approvedAnalysisDoc(),
      staff: const <String, dynamic>{'full_name': 'Р'},
      clinicId: 'ibn',
      version: urineVersion(),
      patient: LabBlankPatient.fromPatient(cardIvanov()),
      brand: const PdfBrand(title: 'Ибн Сина', subtitle: ''),
      studyNumberOf: (y, n) => null,
    );
    expect((p.snapshot!['clinic'] as Map), <String, dynamic>{
      'title': 'Ибн Сина',
    });
    expect(p.snapshot!['study'], <String, dynamic>{'seq': 123, 'year': 2026});
  });
}
