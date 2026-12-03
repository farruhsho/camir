// Фаза 2 «Ибн Сина», группа E: результат по шаблону бланка, флаг ТОЛЬКО по
// утверждённой версии норм, снимок нормы в результате.
//
// Правило владельца — «не придумывать медицинские нормы». В клинике с
// «Лабораторным процессом» норма и флаг значения берутся только из
// утверждённой версии (`analysis_type_versions`); черновик справочника, а
// тем более норма с бумажного бланка (`paper_label`), не применяется
// никогда. Клиника без модуля — «Цадмир (основная)» с живыми пациентами —
// оценивается ровно как раньше; это закреплено здесь же, на её формах:
// панель ОАК, одиночный количественный и качественный анализ.

import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_result_view.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

/// Черновик печёночной панели — с НОРМАМИ В ЧЕРНОВИКЕ (их мог внести
/// специалист до утверждения) и нормой «как на бумаге». Ни то ни другое не
/// должно стать флагом, пока версию не утвердили.
AnalysisType _liverDraft() => const AnalysisType(
  id: 'liver1',
  name: 'Печёночный тест',
  resultType: kResultPanel,
  code: 'LIVER_TEST',
  components: <AnalysisComponent>[
    AnalysisComponent(
      code: 'TBIL',
      name: 'Билирубин общий',
      unit: 'мкмоль/л',
      refs: <RefRule>[RefRule(low: 3.3, high: 17)],
      paperLabel: 'На бланке: норма «(3,3-17,0 мкмоль/л)»',
    ),
    AnalysisComponent(
      code: 'DBIL',
      name: 'Билирубин прямой',
      unit: 'мкмоль/л',
      paperLabel: 'На бланке: норма «(0-?,1 мкмоль/л)»',
    ),
    AnalysisComponent(
      code: 'IBIL',
      name: 'Билирубин непрямой',
      unit: 'мкмоль/л',
      valueType: kValueCalculated,
      formula: 'TBIL - DBIL',
      refs: <RefRule>[RefRule(high: 13)],
    ),
    AnalysisComponent(
      code: 'AST',
      name: 'АСТ',
      unit: 'МЕ/л',
      refs: <RefRule>[
        RefRule(sex: kSexMale, high: 40),
        RefRule(sex: kSexFemale, high: 32),
      ],
      printLabel: 'М до 40 / Ж до 32',
      paperLabel: 'На бланке: норма «(До 31 МЕ/л)»',
    ),
    AnalysisComponent(
      code: 'FORMOL',
      name: 'Формоловая проба',
      valueType: kValuePosNeg,
      normalOptions: <String>['отрицательно'],
      paperLabel: 'На бланке: норма «(отр)»',
    ),
  ],
);

/// «Утверждённая версия»: снимок черновика в том виде, в каком его кладёт
/// пакет утверждения (без `paper_label`), разобранный обратно.
AnalysisType _approvedSnapshot(AnalysisType draft) => AnalysisType.fromMap(
  <String, dynamic>{...draftSnapshotMap(draft), 'id': draft.id},
);

Map<String, LabInput> _in(Map<String, Object?> raw) => <String, LabInput>{
  for (final e in raw.entries)
    e.key: switch (e.value) {
      final num n => LabInput(number: n),
      final String s when s.startsWith('<') || s.startsWith('>') => LabInput(
        number: num.parse(s.substring(1)),
        qualifier: s[0],
      ),
      final String s => LabInput(text: s),
      _ => LabInput.empty,
    },
};

AnalysisRecord _rec(Map<String, dynamic> extra) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r1',
      'full_name': 'Тестов Тест',
      'birth_year': 1970,
      'analysis_type': 'Печёночный тест',
      'date': '2026-12-04',
      ...extra,
    });

void main() {
  group('Клиника без «Лабораторного процесса» — как раньше', () {
    test('панель ОАК: каждая строка оценивается ровно прежним путём', () {
      for (final sex in <String?>[kSexMale, kSexFemale, null]) {
        final inputs = <String, LabInput>{
          for (final c in kCbcComponents) c.code: const LabInput(number: 125),
        };
        final got = measureLabValues(
          kCbcComponents,
          inputs,
          norms: const LabNorms.legacy(),
          patientSex: sex,
          age: 40,
        );
        for (var i = 0; i < kCbcComponents.length; i++) {
          final want = AnalysisValue.measure(
            kCbcComponents[i],
            value: 125,
            patientSex: sex,
            age: 40,
          );
          expect(got[i].toMap(), want.toMap(), reason: '${want.code} $sex');
        }
      }
    });

    test('значение «Цадмир» пишется без новых ключей — байт в байт', () {
      final hgb = kCbcComponents.firstWhere((c) => c.code == 'HGB');
      final v = AnalysisValue.measure(hgb, value: 125, patientSex: kSexMale);
      expect(v.toMap().keys.toSet(), <String>{
        'code',
        'name',
        'value',
        'unit',
        'flag',
        'ref',
      });
    });

    test('старая запись читается и пишется теми же ключами', () {
      final json = <String, dynamic>{
        'id': 'a',
        'patient_id': 'p',
        'full_name': 'Иванов',
        'birth_year': 1980,
        'analysis_type': 'ОАК',
        'results': <Map<String, dynamic>>[
          <String, dynamic>{
            'code': 'HGB',
            'name': 'Гемоглобин',
            'value': 125,
            'unit': 'г/л',
            'flag': 'low',
            'ref': '130–170',
          },
        ],
        'date': '2026-01-01',
      };
      final r = AnalysisRecord.fromJson(json);
      expect(r.analysisTypeId, isNull);
      expect(r.templateTracked, isFalse);
      expect(r.normsNotApproved, isFalse);
      expect(r.resultValue, isNull);
      final back = r.toJson();
      expect(back.containsKey('analysis_type_id'), isFalse);
      expect(back.containsKey('template_version'), isFalse);
      expect(back.containsKey('result_value'), isFalse);
      expect(back['results'], json['results']);
    });

    test('одиночный количественный — норма и флаг по справочнику', () {
      const alt = AnalysisType(
        id: 'alt',
        name: 'АЛТ',
        resultType: kResultQuantitative,
        unit: 'Ед/л',
        refLow: 0,
        refHigh: 40,
      );
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'x',
        'full_name': 'И',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'result': '55',
        'date': '2026-01-01',
      });
      final v = singleResultView(r, alt, labWorkflow: false);
      expect(v.text, resultWithUnit('55', alt));
      expect(v.text, '55 Ед/л');
      expect(v.reference, referenceRange(alt));
      expect(v.flag, resultFlag('55', alt));
      expect(v.flag, 'выше нормы');
      expect(v.note, isNull);
    });

    test('одиночный качественный — значение без нормы и без флага', () {
      const hbs = AnalysisType(
        id: 'hbs',
        name: 'HBSAg маркер',
        resultType: kResultQualitative,
        options: kDefaultQualitativeOptions,
      );
      final r = _rec(<String, dynamic>{
        'analysis_type': 'HBSAg маркер',
        'result': 'положительно',
      });
      final v = singleResultView(r, hbs, labWorkflow: false);
      expect(v.text, 'положительно');
      expect(v.reference, '');
      expect(v.flag, '');
    });

    test('ячейка журнала — та же строка, что печаталась раньше', () {
      const alt = AnalysisType(
        id: 'alt',
        name: 'АЛТ',
        resultType: kResultQuantitative,
        unit: 'Ед/л',
        refHigh: 40,
      );
      final r = _rec(<String, dynamic>{'analysis_type': 'АЛТ', 'result': '55'});
      expect(
        journalResultCell(r, alt, labWorkflow: false),
        '55 Ед/л (выше нормы)',
      );
    });

    test('APRI «Цадмир» — по подписи нормы, как раньше', () {
      final values = <AnalysisValue>[
        const AnalysisValue(
          code: 'AST',
          name: 'АСТ',
          value: 80,
          refLabel: '0–40',
        ),
        const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 60),
        const AnalysisValue(code: 'PLT', name: 'Тр', value: 100),
      ];
      final idx = calcFibrosisIndexes(values: values, age: 50);
      final apri = idx.firstWhere((i) => i.name == 'APRI');
      expect(apri.value, closeTo((80 / 40) * 100 / 100, 1e-9));
      final fib4 = idx.firstWhere((i) => i.name == 'FIB-4');
      expect(fib4.value, calcFib4(age: 50, ast: 80, alt: 60, plt: 100)!.value);
    });

    test('выпадашка вида при пустом справочнике — прежний список', () {
      expect(
        entryAnalysisTypeNames(const [], null, labWorkflow: false),
        kAnalysisTypes,
      );
    });
  });

  group('Лабораторный процесс — нормы не утверждены', () {
    test(
      'черновые нормы и норма с бумаги не становятся ни нормой, ни флагом',
      () {
        const norms = LabNorms.notApproved();
        final entry = labEntryType(_liverDraft(), norms);
        // Норм в бланке ввода нет вовсе — ни правил, ни печатной нормы, ни
        // нормальных ответов, ни нормы «как на бумаге».
        for (final c in entry.components) {
          expect(c.refs, isEmpty, reason: c.code);
          expect(c.printLabel, isNull, reason: c.code);
          expect(c.paperLabel, isNull, reason: c.code);
          expect(c.normalOptions, isEmpty, reason: c.code);
        }
        final values = measureLabValues(
          entry.components,
          _in(<String, Object?>{
            'TBIL': 99,
            'DBIL': 9,
            'AST': 500,
            'FORMOL': 'положительно',
          }),
          norms: norms,
          patientSex: kSexMale,
          age: 50,
        );
        for (final v in values.where((v) => v.hasValue)) {
          expect(v.flag, isNull, reason: v.code);
          expect(v.refLabel, isNull, reason: v.code);
          expect(v.refHigh, isNull, reason: v.code);
        }
        // Вычисляемое считается и без норм — это арифметика, а не норма.
        expect(valueByCode(values, 'IBIL')!.value, 90);
      },
    );

    test('даже показатель С ПРАВИЛАМИ без версии не оценивается', () {
      // Вторая линия защиты: бланк ввода норм не несёт (см. выше), но и
      // сама оценка без утверждённой версии норму не применяет.
      const c = AnalysisComponent(
        code: 'CREA',
        name: 'Креатинин',
        refs: <RefRule>[RefRule(low: 53, high: 97)],
        printLabel: 'М 53–97',
        normalOptions: <String>['отсутствует'],
        options: <String>['отсутствует'],
      );
      for (final input in const [
        LabInput(number: 500),
        LabInput(text: 'отсутствует'),
      ]) {
        final v = measureLabValue(
          c,
          input,
          norms: const LabNorms.notApproved(),
          patientSex: kSexMale,
        );
        expect(v.hasValue, isTrue);
        expect(v.flag, isNull);
        expect(v.refLabel, isNull);
        expect(v.refHigh, isNull);
        expect(v.flagNote, isNull);
      }
    });

    test('запись без версии говорит словами «не утверждены»', () {
      final r = _rec(<String, dynamic>{
        'analysis_type_id': 'liver1',
        'template_version': null,
        'results': <Map<String, dynamic>>[
          <String, dynamic>{'code': 'TBIL', 'name': 'Б', 'value': 99},
        ],
      });
      expect(r.templateTracked, isTrue);
      expect(r.normsNotApproved, isTrue);
      expect(r.toJson().containsKey('template_version'), isTrue);
      expect(r.toJson()['template_version'], isNull);
      expect(
        journalResultCell(r, null, labWorkflow: true),
        contains(kNormsNotApprovedText),
      );
    });

    test(
      'одиночный без снимка в клинике с модулем — без нормы справочника',
      () {
        const alt = AnalysisType(
          id: 'alt',
          name: 'АЛТ',
          resultType: kResultQuantitative,
          unit: 'Ед/л',
          refHigh: 40,
        );
        final r = _rec(<String, dynamic>{
          'analysis_type': 'АЛТ',
          'result': '55',
          'template_version': null,
        });
        final v = singleResultView(r, alt, labWorkflow: true);
        expect(v.reference, '');
        expect(v.flag, '');
        expect(v.note, kNormsNotApprovedText);
      },
    );

    test('пустой справочник — «не заполнен», а не чужой список', () {
      expect(
        entryAnalysisTypeNames(const [], null, labWorkflow: true),
        isEmpty,
      );
      expect(kLabCatalogEmptyText, contains('Справочник анализов не заполнен'));
      expect(kLabCatalogEmptyText, contains('«Справочнике анализов»'));
    });

    test('APRI без утверждённой границы АСТ не считается — и это названо', () {
      final values = <AnalysisValue>[
        // Подпись есть (например, перенесённая когда-то), а числа из
        // утверждённого правила нет: подпись разбирать нельзя.
        const AnalysisValue(
          code: 'AST',
          name: 'АСТ',
          value: 80,
          refLabel: '0–40',
        ),
        const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 60),
        const AnalysisValue(code: 'PLT', name: 'Тр', value: 100),
      ];
      final idx = calcFibrosisIndexes(
        values: values,
        age: 50,
        approvedBoundsOnly: true,
      );
      expect(idx.map((i) => i.name), ['FIB-4']);
      expect(
        fibrosisIndexGaps(
          values: values,
          age: 50,
          approvedBoundsOnly: true,
        ).join(' '),
        contains('УТВЕРЖДЁННОЙ версии норм'),
      );
    });
  });

  group('Лабораторный процесс — утверждённая версия', () {
    final draft = _liverDraft();
    final norms = LabNorms.approved(_approvedSnapshot(draft), 1);
    final entry = labEntryType(draft, norms);

    List<AnalysisValue> measure(Map<String, Object?> raw, {String? sex}) =>
        measureLabValues(
          entry.components,
          _in(raw),
          norms: norms,
          patientSex: sex,
          age: 50,
        );

    test('бланк ввода — из снимка версии, без нормы с бумаги', () {
      expect(entry.id, 'liver1');
      for (final c in entry.components) {
        expect(c.paperLabel, isNull, reason: c.code);
      }
    });

    test('норма по полу: печатный текст версии, флаг и граница для APRI', () {
      final m = valueByCode(measure({'AST': 45}, sex: kSexMale), 'AST')!;
      expect(m.flag, kFlagHigh);
      expect(m.refLabel, 'М до 40 / Ж до 32');
      expect(m.refHigh, 40);
      final f = valueByCode(measure({'AST': 35}, sex: kSexFemale), 'AST')!;
      expect(f.flag, kFlagHigh);
      expect(f.refHigh, 32);
    });

    test('пол не указан — «оценка невозможна», а не флаг', () {
      final v = valueByCode(measure({'AST': 45}), 'AST')!;
      expect(v.flag, isNull);
      expect(v.flagNote, kFlagNoteSexUnknown);
      expect(v.refHigh, isNull, reason: 'граница не выбрана — APRI не считать');
      expect(labNeedsSex(entry.components), isTrue);
    });

    test('вычисляемое: считается по формуле, без входа — «не вычислено»', () {
      final full = measure({'TBIL': 20, 'DBIL': 5});
      final ibil = valueByCode(full, 'IBIL')!;
      expect(ibil.value, 15);
      expect(ibil.flag, kFlagHigh, reason: 'норма версии — до 13');
      final part = measure({'TBIL': 20});
      final missing = valueByCode(part, 'IBIL')!;
      expect(missing.hasValue, isFalse);
      expect(missing.value, isNull, reason: 'не ноль');
      expect(
        missingFormulaInputs(
          entry.components.firstWhere((c) => c.code == 'IBIL'),
          _in({'TBIL': 20}),
        ),
        ['DBIL'],
      );
      // Предел прибора — не измерение: в формулу не идёт.
      final q = valueByCode(measure({'TBIL': 20, 'DBIL': '<5'}), 'IBIL')!;
      expect(q.hasValue, isFalse);
    });

    test('«+/−»: флаг только по нормальным ответам версии', () {
      expect(
        valueByCode(measure({'FORMOL': 'положительно'}), 'FORMOL')!.flag,
        kFlagAbnormalOption,
      );
      final ok = valueByCode(measure({'FORMOL': 'отрицательно'}), 'FORMOL')!;
      expect(ok.flag, kFlagNormal);
      expect(ok.refLabel, 'отрицательно');
      expect(
        AnalysisValue.fromMap(<String, dynamic>{
          'code': 'X',
          'name': 'X',
          'text': 'мутная',
          'flag': kFlagAbnormalOption,
        }).flagLabel,
        'вне нормы',
      );
    });

    test(
      'выбор без нормальных ответов в версии — без флага, это не «норма»',
      () {
        const c = AnalysisComponent(
          code: 'U_COLOR',
          name: 'Цвет',
          valueType: kValueChoice,
          options: <String>['соломенно-жёлтый', 'красный'],
        );
        final v = measureLabValue(
          c,
          const LabInput(text: 'красный'),
          norms: norms,
        );
        expect(v.text, 'красный');
        expect(v.flag, isNull);
      },
    );

    test('шкала «+/++/+++» и слово вместо числа', () {
      const ket = AnalysisComponent(
        code: 'U_KET',
        name: 'Кетоны',
        valueType: kValueSemiQuant,
        options: <String>['−', '+', '++', '+++'],
        normalOptions: <String>['−'],
      );
      expect(
        measureLabValue(ket, const LabInput(text: '++'), norms: norms).flag,
        kFlagAbnormalOption,
      );
      const pro = AnalysisComponent(
        code: 'U_PRO',
        name: 'Белок',
        unit: 'г/л',
        options: <String>['отсутствует'],
        normalOptions: <String>['отсутствует'],
        refs: <RefRule>[RefRule(high: 0.033)],
      );
      final word = measureLabValue(
        pro,
        const LabInput(number: 5, text: 'отсутствует'),
        norms: norms,
      );
      expect(word.value, isNull, reason: 'слово и число взаимоисключающи');
      expect(word.text, 'отсутствует');
      expect(word.flag, kFlagNormal);
      final num1 = measureLabValue(
        pro,
        const LabInput(number: 0.05),
        norms: norms,
      );
      expect(num1.flag, kFlagHigh);
    });

    test('текст — без флага; словесная норма версии печатается', () {
      const rbc = AnalysisComponent(
        code: 'U_RBC',
        name: 'Эритроциты',
        valueType: kValueText,
        refs: <RefRule>[
          RefRule(sex: kSexFemale, refText: 'до 3 в п/з'),
          RefRule(sex: kSexMale, refText: 'единичные в п/з'),
        ],
      );
      final v = measureLabValue(
        rbc,
        const LabInput(text: '2–3 в п/з'),
        norms: norms,
        patientSex: kSexFemale,
      );
      expect(v.flag, isNull);
      expect(v.refLabel, 'до 3 в п/з');
    });

    test('строгая граница «<285»: 285 — уже выше нормы', () {
      const dd = AnalysisComponent(
        code: 'DDIMER',
        name: 'Д-димер',
        refs: <RefRule>[RefRule(high: 285, highStrict: true)],
      );
      expect(
        measureLabValue(dd, const LabInput(number: 285), norms: norms).flag,
        kFlagHigh,
      );
      expect(
        measureLabValue(dd, const LabInput(number: 284.9), norms: norms).flag,
        kFlagNormal,
      );
    });

    test('квалификатор «<»/«>»: флаг только однозначный', () {
      const trop = RefRule(high: 0.1, highStrict: true);
      expect(qualifiedFlag(trop, kQualifierLess, 0.1), kFlagNormal);
      const crp = RefRule(high: 3);
      expect(qualifiedFlag(crp, kQualifierLess, 5), isNull);
      expect(qualifiedFlag(crp, kQualifierGreater, 5), kFlagHigh);
      const ph = RefRule(low: 4, high: 7, lowStrict: true, highStrict: true);
      expect(qualifiedFlag(ph, kQualifierGreater, 5), isNull);
      expect(qualifiedFlag(ph, kQualifierLess, 4), kFlagLow);
      const c = AnalysisComponent(
        code: 'CRP',
        name: 'СРБ',
        refs: <RefRule>[RefRule(high: 3)],
      );
      final v = measureLabValue(
        c,
        const LabInput(number: 5, qualifier: kQualifierLess),
        norms: norms,
      );
      expect(v.qualifier, kQualifierLess);
      expect(v.display, '<5');
      expect(v.flag, isNull);
      expect(v.flagNote, kFlagNoteQualifier);
    });

    test('правило только словами — число по нему не «норма»', () {
      const c = AnalysisComponent(
        code: 'X',
        name: 'X',
        refs: <RefRule>[RefRule(refText: 'Отсутствует')],
      );
      final v = measureLabValue(c, const LabInput(number: 3), norms: norms);
      expect(v.flag, isNull);
      expect(v.refLabel, 'Отсутствует');
    });

    test('APRI берёт границу АСТ из числа правила, а не из подписи', () {
      final values = <AnalysisValue>[
        // Подпись — печатный текст «М до 40 / Ж до 32»: разбор подписи дал
        // бы 32 (женскую) мужчине. Число правила — 40.
        valueByCode(measure({'AST': 80}, sex: kSexMale), 'AST')!,
        const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 60),
        const AnalysisValue(code: 'PLT', name: 'Тр', value: 100),
      ];
      final apri = calcFibrosisIndexes(
        values: values,
        age: 50,
        approvedBoundsOnly: true,
      ).firstWhere((i) => i.name == 'APRI');
      expect(apri.value, closeTo(80 / 40 * 100 / 100, 1e-9));
      final legacyParse = calcFibrosisIndexes(
        values: values,
        age: 50,
      ).firstWhere((i) => i.name == 'APRI');
      expect(
        legacyParse.value,
        isNot(closeTo(apri.value, 1e-9)),
        reason: 'разбор подписи дал бы смещённый индекс — поэтому его нет',
      );
    });

    test('предел прибора не идёт ни в FIB-4, ни на график динамики', () {
      final r = _rec(<String, dynamic>{
        'results': <Map<String, dynamic>>[
          <String, dynamic>{
            'code': 'AST',
            'name': 'АСТ',
            'value': 5,
            'qualifier': '<',
          },
          <String, dynamic>{'code': 'ALT', 'name': 'АЛТ', 'value': 30},
        ],
      });
      expect(numByCode(r.results, 'AST'), isNull);
      final series = buildTrendSeries(
        analyses: [r],
        fibroscans: const [],
        labWorkflow: true,
      );
      expect(series.map((s) => s.code), ['ALT']);
    });
  });

  group('Снимок: правка норм и новая версия не меняют внесённое', () {
    test('запись по версии 1 остаётся при утверждении версии 2', () {
      final draftV1 = _liverDraft();
      final v1 = LabNorms.approved(_approvedSnapshot(draftV1), 1);
      final saved = measureLabValues(
        labEntryType(draftV1, v1).components,
        _in({'TBIL': 15}),
        norms: v1,
        patientSex: kSexMale,
        age: 50,
      ).where((v) => v.hasValue).toList();
      final json = <String, dynamic>{
        'analysis_type_id': 'liver1',
        'template_version': 1,
        'results': [for (final v in saved) v.toMap()],
      };
      expect(valueByCode(saved, 'TBIL')!.flag, kFlagNormal);

      // Специалист правит черновик (верхняя граница 17 → 12) и утверждает
      // версию 2. Вид теперь указывает на версию 2.
      final draftV2 = draftV1.copyWith(
        components: [
          for (final c in draftV1.components)
            c.code == 'TBIL'
                ? c.copyWith(refs: const [RefRule(low: 3.3, high: 12)])
                : c,
        ],
      );
      final v2Type = AnalysisType.fromMap(<String, dynamic>{
        ...draftV2.toMap(),
        'id': 'liver1',
        'current_version': 2,
      });
      expect(v2Type.currentVersion, 2);

      // Сохранённая запись читается со своими флагом и нормой.
      final r = _rec(json);
      expect(valueByCode(r.results, 'TBIL')!.flag, kFlagNormal);
      expect(valueByCode(r.results, 'TBIL')!.refLabel, '3.3–17');
      // Правка записи оценивается по ЕЁ версии (1), а не по текущей (2).
      final src = labNormsSourceForRecord(r, labWorkflow: true);
      expect(src, isA<ApprovedNormsSource>());
      expect((src as ApprovedNormsSource).version, 1);
      // Новый ввод по виду — уже по версии 2.
      final entrySrc = labNormsSourceForEntry(v2Type);
      expect((entrySrc as ApprovedNormsSource).version, 2);
      // И по версии 2 то же значение было бы «выше нормы» — то есть
      // неизменность выше держится снимком, а не совпадением норм.
      final v2 = LabNorms.approved(_approvedSnapshot(draftV2), 2);
      final again = measureLabValues(
        labEntryType(draftV2, v2).components,
        _in({'TBIL': 15}),
        norms: v2,
      );
      expect(valueByCode(again, 'TBIL')!.flag, kFlagHigh);
    });

    test('одиночный: показ — по снимку, а не по текущему справочнику', () {
      final r = _rec(<String, dynamic>{
        'analysis_type': 'АЛТ',
        'result': '45',
        'template_version': 1,
        'analysis_type_id': 'alt',
        'result_value': <String, dynamic>{
          'code': 'ALT',
          'name': 'АЛТ',
          'value': 45,
          'unit': 'Ед/л',
          'flag': 'normal',
          'ref': '≤ 50',
          'ref_high': 50,
        },
      });
      // Справочник с тех пор поменял норму на «до 40».
      const altNow = AnalysisType(
        id: 'alt',
        name: 'АЛТ',
        resultType: kResultQuantitative,
        unit: 'Ед/л',
        refHigh: 40,
      );
      for (final lab in [true, false]) {
        final v = singleResultView(r, altNow, labWorkflow: lab);
        expect(v.flag, 'норма', reason: 'labWorkflow=$lab');
        expect(v.reference, '≤ 50');
        expect(v.text, '45 Ед/л');
      }
      final back = r.toJson();
      expect(back['result_value'], isA<Map<String, dynamic>>());
      expect(back['template_version'], 1);
    });

    test('правка без версии — «не утверждено», без модуля — справочник', () {
      final lab = _rec(<String, dynamic>{'template_version': null});
      expect(
        labNormsSourceForRecord(lab, labWorkflow: false),
        isA<NoApprovedNormsSource>(),
        reason: 'запись из клиники с модулем помнит это и без модуля',
      );
      final old = _rec(<String, dynamic>{});
      expect(
        labNormsSourceForRecord(old, labWorkflow: false),
        isA<LegacyNormsSource>(),
      );
      expect(
        labNormsSourceForRecord(old, labWorkflow: true),
        isA<NoApprovedNormsSource>(),
      );
    });
  });

  group('Связь записи с видом по id', () {
    const types = <AnalysisType>[
      AnalysisType(
        id: 'a1',
        name: 'АЛТ (новое имя)',
        resultType: 'quantitative',
      ),
      AnalysisType(id: 'a2', name: 'АЛТ', resultType: 'quantitative'),
    ];

    test('новая запись находит свой вид и после переименования', () {
      final r = _rec(<String, dynamic>{
        'analysis_type': 'АЛТ',
        'analysis_type_id': 'a1',
      });
      expect(findAnalysisTypeFor(types, r)!.id, 'a1');
    });

    test('старая запись без id — по названию, как раньше', () {
      final r = _rec(<String, dynamic>{'analysis_type': 'АЛТ'});
      expect(findAnalysisTypeFor(types, r)!.id, 'a2');
      expect(
        findAnalysisTypeFor(types, r),
        findAnalysisType(types, r.analysisType),
      );
    });
  });

  group('Сторож: каждый вид значения вводится своим полем', () {
    test('ни один вид из kValueTypes не остался без поля ввода', () {
      // Новый вид значения, добавленный в kValueTypes и забытый в
      // labInputKindOf, молча вводился бы числом.
      for (final t in kValueTypes) {
        final c = AnalysisComponent(
          code: 'X',
          name: 'X',
          valueType: t,
          options: const <String>['a', 'b'],
        );
        expect(labInputKindOf(c), isNotNull, reason: t);
      }
      expect(kValueTypes, hasLength(greaterThanOrEqualTo(6)));
    });

    test('выбор без утверждённых вариантов вводится текстом', () {
      const c = AnalysisComponent(
        code: 'U_COLOR',
        name: 'Цвет',
        valueType: kValueChoice,
      );
      expect(labInputKindOf(c), LabInputKind.text);
      const pn = AnalysisComponent(
        code: 'F',
        name: 'F',
        valueType: kValuePosNeg,
      );
      expect(labInputKindOf(pn), LabInputKind.options);
    });
  });
}
