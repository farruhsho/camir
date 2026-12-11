// Сверка 09.12.2026: поля шапки бланка, «Адрес» и подписи шаблона.
//
// Раньше поля шапки («Кем направлен», «Учреждение», «Дата регистрации»,
// «Метод», «Анализатор») настраивались в шаблоне, но их нельзя было ни
// ввести, ни увидеть на бланке; подписи шаблона («Директор») не печатались;
// поле «Адрес» с бланка сахара выпало. Здесь — снимок, содержание бланка
// (общее для PDF и Word), сверка дубликата и поля записи результата.

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

const _header = <String, String>{
  'referred_by': 'Терапевт Асанова',
  'institution': 'ЦСМ № 3',
  'registered_at': '04.12.2026',
};

AnalysisType _template({
  List<String> header = const <String>[
    'referred_by',
    'address',
    'material',
    'institution',
    'method',
  ],
  List<String> signers = const <String>['Исполнитель лаборант', 'Директор'],
}) => urineVersion().type.copyWith(headerFields: header, signers: signers);

AnalysisRecord _record({Map<String, String> header = _header}) =>
    approvedRecord(
      doc: <String, dynamic>{...approvedAnalysisDoc(), 'header': header},
    );

Patient _cardWithAddress() => Patient.fromMap(const <String, dynamic>{
  'id': 'p1',
  'mrn': '00042',
  'last_name': 'Иванов',
  'first_name': 'Иван',
  'sex': kSexMale,
  'birth_date': '1980-03-15',
  'birth_year': 1980,
  'address': 'Бишкек, ул. Примерная, 5',
});

const _brandWithDirector = PdfBrand(
  title: 'Ибн Сина',
  subtitle: 'Лабораторная клиника',
  directorName: 'Директорова Д. Д.',
);

Map<String, dynamic> _snap({
  AnalysisRecord? record,
  AnalysisType? template,
  Patient? card,
  PdfBrand brand = _brandWithDirector,
}) => labBlankSnapshot(
  record: record ?? _record(),
  template: template ?? _template(),
  patient: LabBlankPatient.fromPatient(card ?? _cardWithAddress()),
  brand: brand,
);

LabBlankContent _content(Map<String, dynamic> s) => labBlankContent(
  s,
  mode: LabBlankMode.issue,
  number: '2026-000001',
  issuedDateLabel: '05.12.2026',
  printedDateLabel: '05.12.2026',
);

void main() {
  group('снимок', () {
    test('шапка — в порядке шаблона; «Биоматериал» не дублируется', () {
      final h = _snap()['header'] as List;
      expect(h.map((e) => (e as Map)['key']).toList(), <String>[
        'referred_by',
        'address',
        'institution',
        'method',
      ]);
      expect(h[0], <String, dynamic>{
        'key': 'referred_by',
        'label': 'Кем направлен',
        'value': 'Терапевт Асанова',
      });
      // «Адрес» — из карты пациента, а не из записи.
      expect((h[1] as Map)['value'], 'Бишкек, ул. Примерная, 5');
      // Не внесено — ключа value нет (бланк скажет «не указано»).
      expect((h[3] as Map).containsKey('value'), isFalse);
    });

    test('дополнительные подписи шаблона: «Директор» с ФИО из реквизитов', () {
      expect(_snap()['sign_lines'], <Map<String, dynamic>>[
        <String, dynamic>{'label': 'Директор', 'name': 'Директорова Д. Д.'},
      ]);
      // Без ФИО директора — строка под подпись от руки.
      final noName = _snap(brand: kIbnBrand)['sign_lines'] as List;
      expect(noName.single, <String, dynamic>{'label': 'Директор'});
    });

    test('подписи исполнителя и утвердившего не дублируются строкой', () {
      for (final l in <String>[
        'Исследование выполнила',
        'Исполнитель Лаборант',
        'Анализ проводил(а)',
        'Исследование провела',
        'Подпись',
      ]) {
        expect(labSignLabelIsPerformer(l), isTrue, reason: l);
      }
      expect(labSignLabelIsApprover('Утвердил'), isTrue);
      expect(labSignLabelIsPerformer('Директор'), isFalse);
      expect(labSignLabelIsApprover('Директор'), isFalse);
    });

    test('шаблон без шапки и подписей — снимок прежний (ключей нет)', () {
      final s = _snap(
        template: _template(header: const [], signers: const []),
      );
      expect(s.containsKey('header'), isFalse);
      expect(s.containsKey('sign_lines'), isFalse);
      final none = labBlankSnapshot(
        record: _record(),
        template: null,
        patient: LabBlankPatient.fromPatient(_cardWithAddress()),
        brand: kIbnBrand,
      );
      expect(none.containsKey('header'), isFalse);
    });

    test('адрес из карты не попадает на бланк, если шаблон его не просит', () {
      final s = _snap(template: _template(header: const ['referred_by']));
      expect(s.toString(), isNot(contains('Примерная')));
    });

    test('бланк сахара (фото 7) просит «Адрес»', () {
      final sugar = kLabBlankTemplates.firstWhere((t) => t.code == 'GLU');
      expect(sugar.headerFields, contains(kLabHeaderAddress));
    });
  });

  group('содержание бланка (PDF и Word)', () {
    test('адрес — к пациенту, остальное — к исследованию, «не указано»', () {
      final c = _content(_snap());
      expect(c.patientRows, contains(('Адрес:', 'Бишкек, ул. Примерная, 5')));
      expect(c.studyRows, contains(('Кем направлен:', 'Терапевт Асанова')));
      expect(c.studyRows, contains(('Учреждение:', 'ЦСМ № 3')));
      expect(c.studyRows, contains(('Метод:', 'не указано')));
    });

    test('«Директор» печатается в подвале, без факсимиле', () {
      final c = _content(_snap());
      final extra = c.signers.where((s) => s.role == kLabBlankExtraSigner);
      expect(extra.single.label, 'Директор');
      expect(extra.single.text, 'Директорова Д. Д.');
      expect(extra.single.uid, isNull);
      expect(c.allText, contains('Директор: Директорова Д. Д.'));
    });

    test('старый снимок без шапки печатается как раньше', () {
      final s = _snap()
        ..remove('header')
        ..remove('sign_lines');
      final c = _content(s);
      expect(c.signers.map((e) => e.role), <String>['performer', 'approver']);
      expect(c.studyRows.map((r) => r.$1), isNot(contains('Кем направлен:')));
    });
  });

  group('сверка дубликата', () {
    test('шапка совпадает — расхождений нет', () {
      expect(labSnapshotMismatches(_snap(), _record()), isEmpty);
    });

    test('подменённое значение шапки — «шапка»', () {
      final s = _snap();
      ((s['header'] as List)[0] as Map)['value'] = 'Подставной';
      expect(labSnapshotMismatches(s, _record()), contains('шапка'));
    });

    test('адрес из карты законно отличается от живой карты', () {
      final s = _snap();
      ((s['header'] as List)[1] as Map)['value'] = 'Старый адрес';
      expect(labSnapshotMismatches(s, _record()), isEmpty);
    });

    test('подменённая подпись поля шапки или чужой ключ — «шапка»', () {
      final relabel = _snap();
      ((relabel['header'] as List)[1] as Map)['label'] = 'Диагноз';
      expect(labSnapshotMismatches(relabel, _record()), contains('шапка'));
      final foreign = _snap();
      (foreign['header'] as List).add(<String, dynamic>{
        'key': 'diagnosis',
        'label': 'Диагноз',
        'value': 'x',
      });
      expect(labSnapshotMismatches(foreign, _record()), contains('шапка'));
    });

    test('подписи шаблона: подставной подписант — «подписи шаблона»', () {
      final forged = _snap()
        ..['sign_lines'] = <Map<String, dynamic>>[
          <String, dynamic>{'label': 'Главный врач', 'name': 'Подставной'},
        ];
      expect(
        labSnapshotMismatches(forged, _record()),
        contains('подписи шаблона'),
      );
      final asPerformer = _snap()
        ..['sign_lines'] = <Map<String, dynamic>>[
          <String, dynamic>{'label': 'Исполнитель'},
        ];
      expect(
        labSnapshotMismatches(asPerformer, _record()),
        contains('подписи шаблона'),
      );
      expect(labSnapshotMismatches(_snap(), _record()), isEmpty);
    });

    test('снимок без шапки (выдан до сверки) — действителен', () {
      final s = _snap()..remove('header');
      expect(labSnapshotMismatches(s, _record()), isEmpty);
    });
  });

  group('запись результата', () {
    test('шапка из записи читается и пишется', () {
      final r = _record();
      expect(r.header, _header);
      expect(r.toJson()['header'], _header);
      expect(approvedRecord().header, isEmpty);
      expect(approvedRecord().toJson().containsKey('header'), isFalse);
    });

    test('чистка: только вносимые ключи, без пустых, до 200 знаков', () {
      expect(
        labHeaderClean(<String, String>{
          'referred_by': '  Терапевт  ',
          'address': 'не вносится',
          'material': 'не вносится',
          'method': '   ',
          'analyzer': 'x' * 250,
        }),
        <String, String>{'referred_by': 'Терапевт', 'analyzer': 'x' * 200},
      );
    });

    test('создание: шапка пишется, пустая — нет', () {
      const signer = ResultSigner(uid: 'u1', name: 'Лаборантова');
      final withHeader = labResultCreateFields(
        status: kResultDraft,
        signer: signer,
        header: const {'institution': 'ЦСМ № 3'},
        serverTime: 'ts',
      );
      expect(withHeader['header'], const {'institution': 'ЦСМ № 3'});
      final empty = labResultCreateFields(
        status: kResultDraft,
        signer: signer,
        header: const {'institution': ' '},
        serverTime: 'ts',
      );
      expect(empty.containsKey('header'), isFalse);
    });

    test('правка: шапка — только если изменилась; исполнитель не меняется', () {
      const signer = ResultSigner(uid: 'u2', name: 'Другая');
      final done = approvedRecord(
        doc: <String, dynamic>{
          ...approvedAnalysisDoc(status: kResultDone),
          'header': _header,
        },
      );
      Map<String, dynamic> edit(Map<String, String> h) => labResultEditFields(
        current: done,
        markDone: false,
        valuesChanged: false,
        signer: signer,
        header: h,
        serverTime: 'ts',
        editorAdded: (u) => u,
      );
      expect(edit(_header), isEmpty);
      final changed = edit(<String, String>{..._header, 'method': 'ИФА'});
      expect(changed.keys, <String>['header']);
      // Стёрли всё — поле удаляется (пустую карту правила не берут).
      final cleared = labResultEditFields(
        current: done,
        markDone: false,
        valuesChanged: false,
        signer: signer,
        header: const <String, String>{},
        headerCleared: 'DELETE',
        serverTime: 'ts',
        editorAdded: (u) => u,
      );
      expect(cleared, <String, dynamic>{'header': 'DELETE'});
      expect(
        labResultEditIsEmpty(
          current: done,
          markDone: false,
          valuesChanged: false,
          header: <String, String>{..._header, 'method': 'ИФА'},
        ),
        isFalse,
      );
      expect(
        labResultEditIsEmpty(
          current: done,
          markDone: false,
          valuesChanged: false,
          header: _header,
        ),
        isTrue,
      );
    });

    test('поля, которые просит шаблон: только вносимые, в порядке шаблона', () {
      expect(labHeaderAsked(_template()), <String>[
        'referred_by',
        'institution',
        'method',
      ]);
    });
  });
}
