// Простой режим лаборатории — модуль «Бланк без утверждения» (`lab_blank`,
// решение владельца 16.12.2026 для «Ибн Сина»): запись прежней формы (без
// статуса) по виду-панели печатается НАСТОЯЩИМ бланком лаборатории — с
// шапкой, нормами справочника и одной подписью исполнителя, без строк
// процесса (взятие, утверждение).

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_simple_print.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

/// Ключи процесса лаборатории — у записи простого режима их нет.
const _labOnly = <String>[
  'template_version',
  'status',
  'order_id',
  'visit_id',
  'study_no',
  'study_year',
  'collected_at',
  'performed_by',
  'performed_by_name',
  'performed_at',
  'approved_by',
  'approved_by_name',
  'approved_position',
  'approved_at',
  'lab_comment',
  'conclusion',
];

AnalysisRecord _simpleRecord({Map<String, String>? header}) {
  final doc = <String, dynamic>{...approvedAnalysisDoc()};
  for (final k in _labOnly) {
    doc.remove(k);
  }
  return AnalysisRecord.fromJson(<String, dynamic>{
    ...doc,
    'id': 'an_simple',
    'header': ?header,
  });
}

AnalysisType _template() => urineVersion().type.copyWith(
  headerFields: const <String>['referred_by', 'material', 'method'],
  signers: const <String>['Исполнитель лаборант', 'Утвердил', 'Директор'],
);

Map<String, dynamic> _snap({AnalysisRecord? record}) => labBlankSimpleSnapshot(
  record: record ?? _simpleRecord(header: const {'referred_by': 'Терапевт'}),
  template: _template(),
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  performerUid: 'u_tech',
  performerName: 'Лаборантова Л. Л.',
  performerPosition: 'лаборант',
);

LabBlankContent _content(Map<String, dynamic> s) => labBlankContent(
  s,
  mode: LabBlankMode.issue,
  number: '2026-000007',
  issuedDateLabel: '16.12.2026',
  printedDateLabel: '16.12.2026',
);

void main() {
  group('модуль', () {
    test('действует только без «Лабораторного процесса»', () {
      expect(labBlankSimpleOn(<String>{kModAnalyses, kModLabBlank}), isTrue);
      expect(
        labBlankSimpleOn(<String>{kModAnalyses, kModLabBlank, kModLabWorkflow}),
        isFalse,
      );
      expect(labBlankSimpleOn(<String>{kModAnalyses}), isFalse);
    });

    test('без «Лаборатории» снимается (kClientOnlyRequires)', () {
      expect(
        effectiveModules(<String>{kModPatients, kModLabBlank}),
        isNot(contains(kModLabBlank)),
      );
      expect(
        effectiveModules(<String>{kModPatients, kModAnalyses, kModLabBlank}),
        contains(kModLabBlank),
      );
    });

    test('в каталоге, по умолчанию выключен, без requires', () {
      final info = moduleInfo(kModLabBlank)!;
      expect(info.label, 'Бланк без утверждения');
      expect(info.requires, isEmpty);
      expect(kModulesAddedInV2, isNot(contains(kModLabBlank)));
      for (final t in kClinicTypes) {
        expect(t.modules, isNot(contains(kModLabBlank)), reason: t.key);
      }
    });
  });

  group('снимок простого режима', () {
    test('ключ simple, без статуса, одна дата и один подписант', () {
      final s = _snap();
      expect(s[kLabBlankSimpleKey], isTrue);
      expect(s.containsKey('status'), isFalse);
      expect(s['dates'], <String, dynamic>{'performed': '04.12.2026'});
      expect(s['signers'], <Map<String, dynamic>>[
        <String, dynamic>{
          'role': 'performer',
          'label': 'Исполнитель',
          'uid': 'u_tech',
          'name': 'Лаборантова Л. Л.',
          'position': 'лаборант',
        },
      ]);
    });

    test('шапка из записи, «Директор» — строкой; «Утвердил» не печатается', () {
      final s = _snap();
      final h = s['header'] as List;
      expect((h.first as Map)['value'], 'Терапевт');
      final lines = (s['sign_lines'] as List).map((e) => (e as Map)['label']);
      expect(lines, <String>['Директор']);
    });
  });

  group('содержание бланка', () {
    test('нормы и пометки печатаются; строк процесса нет', () {
      final c = _content(_snap());
      final text = c.allText.join('\n');
      expect(text, isNot(contains(kLabBlankNormsNotApproved)));
      expect(text, isNot(contains('не утверждены')));
      expect(text, isNot(contains('Утверждено:')));
      expect(text, isNot(contains('Взятие материала:')));
      expect(text, isNot(contains('Утвердил')));
      expect(c.studyLine, 'Дата исследования: 04.12.2026');
      expect(c.number, '2026-000007');
      expect(c.draft, isFalse);
      expect(text, contains('Кем направлен:'));
      expect(text, contains('Исполнитель: Лаборантова Л. Л., лаборант'));
      // Хоть одна строка с нормой из справочника, а не «нормы нет».
      final norms = <String>[
        for (final s in c.sections)
          for (final r in s.rows)
            if (!r.notMeasured) r.norm,
      ];
      expect(norms.any((n) => n != kLabBlankNoNorm && n.isNotEmpty), isTrue);
    });

    test('прежний бланк лаборатории без ключа simple — как раньше', () {
      final s = _snap()..remove(kLabBlankSimpleKey);
      final text = _content(s).allText.join('\n');
      expect(text, contains(kLabBlankNormsNotApproved));
      expect(text, contains('Взятие материала:'));
    });

    test('Word-копия собирается из того же содержания', () {
      final bytes = buildLabBlankDocxFromContent(
        _content(_snap()),
        madeDateLabel: '16.12.2026',
      );
      expect(bytes.length, greaterThan(1000));
    });
  });

  group('что печатается бланком', () {
    test('панель прежней формы — да; запись процесса и погашенная — нет', () {
      final t = _template();
      expect(labBlankSimplePrints(_simpleRecord(), t), isTrue);
      expect(labBlankSimplePrints(approvedRecord(), t), isFalse);
      final voided = AnalysisRecord.fromJson(<String, dynamic>{
        ..._simpleRecord().toJson(),
        'voided': true,
      });
      expect(labBlankSimplePrints(voided, t), isFalse);
      expect(labBlankSimplePrints(_simpleRecord(), null), isFalse);
    });
  });

  group('ворота простого режима — закрыты при неизвестности', () {
    Clinic clinic(Set<String> stored, {String id = 'c1'}) => Clinic(
      id: id,
      name: 'Клиника',
      type: 'general',
      subtitle: '',
      modules: effectiveModules(stored),
    );
    final on = clinic({kModAnalyses, kModLabBlank});

    test('модуль у клиники сессии — открыто', () {
      expect(labBlankSimpleEnabled(clinic: on, sessionClinicId: 'c1'), isTrue);
    });
    test('документ не загружен / нет сессии / чужая клиника — закрыто', () {
      expect(
        labBlankSimpleEnabled(clinic: null, sessionClinicId: 'c1'),
        isFalse,
      );
      expect(labBlankSimpleEnabled(clinic: on, sessionClinicId: null), isFalse);
      expect(labBlankSimpleEnabled(clinic: on, sessionClinicId: 'c2'), isFalse);
    });
    test('рядом с «Лабораторным процессом» — закрыто', () {
      expect(
        labBlankSimpleEnabled(
          clinic: clinic({kModAnalyses, kModLabBlank, kModLabWorkflow}),
          sessionClinicId: 'c1',
        ),
        isFalse,
      );
    });
  });

  group('запись', () {
    test('шапка в создании: чистая — пишется, пустая — ключа нет', () {
      expect(
        analysisCreateExtra(
          header: const <String, String>{'method': ' ИФА ', 'analyzer': ''},
        ),
        <String, dynamic>{
          'header': <String, String>{'method': 'ИФА'},
        },
      );
      expect(
        analysisCreateExtra(header: const <String, String>{'method': '  '}),
        isEmpty,
      );
      expect(
        analysisCreateExtra(labFields: const <String, dynamic>{'status': 'x'}),
        <String, dynamic>{'status': 'x'},
      );
    });

    test('шапка простого режима чистится как у лаборатории', () {
      expect(
        labHeaderClean(const <String, String>{
          'referred_by': '  Терапевт ',
          'method': '',
          'address': 'не вносится',
        }),
        <String, String>{'referred_by': 'Терапевт'},
      );
    });
  });

  test('labIsoDayLabel', () {
    expect(labIsoDayLabel('2026-12-16'), '16.12.2026');
    expect(labIsoDayLabel('вчера'), 'вчера');
  });
}
