import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisComponent _hgb() => kCbcComponents.firstWhere((c) => c.code == 'HGB');

void main() {
  group('RefRule — выбор правила по полу и возрасту', () {
    const rules = <RefRule>[
      RefRule(low: 1, high: 10), // для всех
      RefRule(sex: kSexFemale, low: 2, high: 8),
      RefRule(sex: kSexFemale, ageFrom: 18, ageTo: 45, low: 3, high: 7),
    ];

    test('побеждает самое специфичное подходящее правило', () {
      final r = pickRefRule(rules, patientSex: kSexFemale, age: 30);
      expect(r?.low, 3, reason: 'женщина 30 лет → правило с возрастом');
    });

    test('вне возрастного окна берётся правило по полу', () {
      expect(pickRefRule(rules, patientSex: kSexFemale, age: 60)?.low, 2);
    });

    test('мужчине правила «для женщин» не подходят', () {
      expect(pickRefRule(rules, patientSex: kSexMale, age: 30)?.low, 1);
    });

    test('без указанного пола правила по полу НЕ применяются', () {
      // Иначе система молча применила бы мужскую норму к женщине.
      final r = pickRefRule(rules, patientSex: null, age: 30);
      expect(r?.low, 1);
      expect(
        pickRefRule(const [RefRule(sex: kSexMale, low: 5)], patientSex: null),
        isNull,
        reason: 'подходящего правила нет — флаг не ставится вовсе',
      );
    });
  });

  group('RefRule — классификация', () {
    test('критические границы приоритетнее обычных', () {
      const r = RefRule(low: 120, high: 150, criticalLow: 70);
      expect(r.classify(140), kFlagNormal);
      expect(r.classify(100), kFlagLow);
      expect(r.classify(65), kFlagCriticalLow);
      expect(r.classify(160), kFlagHigh);
    });

    test('границы включительны для критических значений', () {
      const r = RefRule(low: 4, high: 9, criticalLow: 1.5, criticalHigh: 30);
      expect(r.classify(1.5), kFlagCriticalLow);
      expect(r.classify(30), kFlagCriticalHigh);
    });

    test('подпись диапазона', () {
      expect(const RefRule(low: 120, high: 150).rangeLabel, '120–150');
      expect(const RefRule(low: 12).rangeLabel, '≥ 12');
      expect(const RefRule(high: 40).rangeLabel, '≤ 40');
      expect(const RefRule().rangeLabel, '');
    });

    test('флаги отличают отклонение от критического', () {
      expect(isAbnormalFlag(kFlagNormal), isFalse);
      expect(isAbnormalFlag(kFlagHigh), isTrue);
      expect(isCriticalFlag(kFlagHigh), isFalse);
      expect(isCriticalFlag(kFlagCriticalHigh), isTrue);
    });
  });

  group('AnalysisValue — снимок интерпретации', () {
    test('гемоглобин 125 — норма для женщины и «ниже нормы» для мужчины', () {
      final f = AnalysisValue.measure(
        _hgb(),
        value: 125,
        patientSex: kSexFemale,
      );
      final m = AnalysisValue.measure(_hgb(), value: 125, patientSex: kSexMale);
      expect(f.flag, kFlagNormal);
      expect(m.flag, kFlagLow);
      expect(f.refLabel, '120–150');
      expect(m.refLabel, '130–170');
    });

    test('без пола флаг не ставится, а не берётся чужая норма', () {
      final v = AnalysisValue.measure(_hgb(), value: 125);
      expect(v.flag, isNull);
      expect(v.value, 125);
    });

    test('флаг переживает round-trip и не пересчитывается', () {
      final v = AnalysisValue.measure(_hgb(), value: 60, patientSex: kSexMale);
      expect(v.flag, kFlagCriticalLow);
      final back = AnalysisValue.fromMap(v.toMap());
      expect(back.flag, kFlagCriticalLow);
      expect(back.refLabel, '130–170');
      expect(back.isCritical, isTrue);
    });

    test('пустое значение не считается заполненным', () {
      expect(const AnalysisValue(code: 'X', name: 'X').hasValue, isFalse);
      expect(
        const AnalysisValue(code: 'X', name: 'X', text: 'обнаружено').hasValue,
        isTrue,
      );
    });
  });

  group('AnalysisType — панель', () {
    final cbc = AnalysisType(
      id: 'cbc',
      name: 'ОАК',
      resultType: kResultPanel,
      components: kCbcComponents,
    );

    test('панель распознаётся и находит показатель по коду', () {
      expect(cbc.isPanel, isTrue);
      expect(cbc.component('PLT')?.name, 'Тромбоциты');
      expect(cbc.component('НЕТ_ТАКОГО'), isNull);
    });

    test('round-trip панели через Firestore-карту', () {
      final back = AnalysisType.fromMap({...cbc.toMap(), 'id': cbc.id});
      expect(back.isPanel, isTrue);
      expect(back.components.length, kCbcComponents.length);
      expect(back.component('HGB')?.refs.length, 2, reason: 'М и Ж');
    });

    test('старый одиночный тип читается без изменений', () {
      final t = AnalysisType.fromMap(<String, dynamic>{
        'id': 'alt',
        'name': 'АЛТ',
        'result_type': kResultQuantitative,
        'ref_low': 0,
        'ref_high': 41,
      });
      expect(t.isPanel, isFalse);
      expect(t.isQuantitative, isTrue);
      expect(t.legacyRule?.classify(50), kFlagHigh);
      expect(t.legacyRule?.classify(20), kFlagNormal);
    });

    test('тип без референсов не даёт правила — флага не будет', () {
      final t = AnalysisType.fromMap(<String, dynamic>{
        'id': 'x',
        'name': 'Свободный',
        'result_type': kResultQuantitative,
      });
      expect(t.legacyRule, isNull);
    });
  });

  group('AnalysisRecord — панельный результат', () {
    test('старая запись со строковым результатом читается как прежде', () {
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'a1',
        'full_name': 'Иванов Иван',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'result': '35',
        'date': '2026-08-02',
      });
      expect(r.isPanel, isFalse);
      expect(r.hasResult, isTrue);
      expect(r.results, isEmpty);
    });

    test('панель: сводка отклонений и критических значений', () {
      final r = AnalysisRecord(
        id: 'a2',
        fullName: 'Петров',
        birthYear: 1970,
        analysisType: 'ОАК',
        date: '2026-08-02',
        results: <AnalysisValue>[
          AnalysisValue.measure(_hgb(), value: 60, patientSex: kSexMale),
          AnalysisValue.measure(
            kCbcComponents.firstWhere((c) => c.code == 'PLT'),
            value: 200,
          ),
        ],
      );
      expect(r.isPanel, isTrue);
      expect(r.hasResult, isTrue);
      expect(r.abnormal.length, 1);
      expect(r.hasCritical, isTrue);
    });

    test('пустая панель — «результат ожидается»', () {
      final r = AnalysisRecord(
        id: 'a3',
        fullName: 'Сидоров',
        birthYear: 1990,
        analysisType: 'ОАК',
        date: '2026-08-02',
        results: <AnalysisValue>[
          AnalysisValue.measure(_hgb(), patientSex: kSexMale),
        ],
      );
      expect(r.hasResult, isFalse);
    });

    test('ссылка на назначение переживает round-trip', () {
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'a9',
        'full_name': 'Иванов',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'result': '35',
        'order_id': 'ord-1',
        'date': '2026-08-07',
      });
      expect(r.orderId, 'ord-1');
      expect(AnalysisRecord.fromJson(r.toJson()).orderId, 'ord-1');
    });

    test('запись без назначения не пишет пустое поле', () {
      // Журнальный ввод без назначения остаётся допустимым.
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'a10',
        'full_name': 'Петров',
        'birth_year': 1980,
        'analysis_type': 'АЛТ',
        'date': '2026-08-07',
      });
      expect(r.orderId, isNull);
      expect(r.toJson().containsKey('order_id'), isFalse);
    });

    test('round-trip панели через toJson/fromJson', () {
      final r = AnalysisRecord(
        id: 'a4',
        fullName: 'Иванов',
        birthYear: 1980,
        analysisType: 'ОАК',
        date: '2026-08-02',
        results: <AnalysisValue>[
          AnalysisValue.measure(_hgb(), value: 140, patientSex: kSexMale),
        ],
      );
      final back = AnalysisRecord.fromJson(r.toJson());
      expect(back.results.single.code, 'HGB');
      expect(back.results.single.flag, kFlagNormal);
      expect(back.results.single.display, '140 г/л');
    });
  });

  group('FIB-4', () {
    // Контрольный расчёт: (50 × 80) / (150 × √40) = 4000 / 948.68 ≈ 4.22.
    test('считается по формуле', () {
      final r = calcFib4(age: 50, ast: 80, alt: 40, plt: 150);
      expect(r, isNotNull);
      expect(r!.value, closeTo(4.216, 0.01));
      expect(r.band, FibrosisBand.high);
    });

    test('пороги 1.45 и 3.25 разделяют три зоны', () {
      expect(
        calcFib4(age: 40, ast: 20, alt: 30, plt: 250)!.band,
        FibrosisBand.low,
      );
      expect(
        calcFib4(age: 50, ast: 45, alt: 40, plt: 200)!.band,
        FibrosisBand.intermediate,
      );
    });

    test('вне валидированного возраста добавляется оговорка', () {
      expect(calcFib4(age: 50, ast: 80, alt: 40, plt: 150)!.caveat, isNull);
      final young = calcFib4(age: 25, ast: 80, alt: 40, plt: 150);
      expect(young!.caveat, isNotNull);
      expect(young.caveat, contains('35'));
    });

    test('неполные или нулевые данные → null, а не деление на ноль', () {
      expect(calcFib4(age: 50, ast: null, alt: 40, plt: 150), isNull);
      expect(calcFib4(age: 50, ast: 80, alt: 40, plt: 0), isNull);
      expect(calcFib4(age: 50, ast: 80, alt: 0, plt: 150), isNull);
      expect(calcFib4(age: 0, ast: 80, alt: 40, plt: 150), isNull);
    });
  });

  group('APRI', () {
    // (80 / 40) × 100 / 200 = 1.0 → серая зона.
    test('считается от верхней границы нормы АСТ', () {
      final r = calcApri(ast: 80, astUpperLimit: 40, plt: 200);
      expect(r!.value, closeTo(1.0, 0.001));
      expect(r.band, FibrosisBand.intermediate);
    });

    test('без верхней границы нормы индекс не считается', () {
      expect(calcApri(ast: 80, astUpperLimit: null, plt: 200), isNull);
    });
  });

  group('Оба индекса по показателям панелей', () {
    final values = <AnalysisValue>[
      const AnalysisValue(
        code: 'AST',
        name: 'АСТ',
        value: 80,
        unit: 'Ед/л',
        refLabel: '0–40',
      ),
      const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 40, unit: 'Ед/л'),
      const AnalysisValue(code: 'PLT', name: 'Тромбоциты', value: 150),
    ];

    test('считаются оба индекса', () {
      final out = calcFibrosisIndexes(values: values, age: 50);
      expect(out.map((i) => i.name), containsAll(<String>['FIB-4', 'APRI']));
    });

    test('без тромбоцитов не считается ничего', () {
      final out = calcFibrosisIndexes(
        values: values.where((v) => v.code != 'PLT').toList(),
        age: 50,
      );
      expect(out, isEmpty);
    });

    test('без возраста FIB-4 отпадает, APRI остаётся', () {
      final out = calcFibrosisIndexes(values: values, age: null);
      expect(out.map((i) => i.name), <String>['APRI']);
    });
  });

  group('Сид панелей', () {
    test('коды показателей уникальны', () {
      for (final panel in <List<AnalysisComponent>>[
        kCbcComponents,
        kLiverComponents,
      ]) {
        final codes = panel.map((c) => c.code).toList();
        expect(codes.toSet().length, codes.length);
      }
    });

    test('ОАК содержит тромбоциты — вход FIB-4 и APRI', () {
      expect(kCbcComponents.any((c) => c.code == 'PLT'), isTrue);
    });

    test('биохимия содержит АСТ и АЛТ с нормами по полу', () {
      final ast = kLiverComponents.firstWhere((c) => c.code == 'AST');
      expect(ast.refs.length, 2);
      expect(ast.ruleFor(patientSex: kSexFemale)?.high, 32);
      expect(ast.ruleFor(patientSex: kSexMale)?.high, 40);
    });

    test('у каждого показателя есть название и единица либо осознанно нет', () {
      for (final c in [...kCbcComponents, ...kLiverComponents]) {
        expect(c.code, isNotEmpty);
        expect(c.name, isNotEmpty);
      }
    });
  });

  group('Почему индекс не посчитан — говорится вслух', () {
    AnalysisValue v(String code, num value, {String? ref}) =>
        AnalysisValue(code: code, name: code, value: value, refLabel: ref);

    test('значения ОДНОЙ панели не дают FIB-4 — и это названо', () {
      // Тромбоциты заведены в ОАК, АЛТ и АСТ — в панели печени. Значения
      // одной записи не содержат всех трёх НИКОГДА, и раньше блок индексов
      // просто исчезал: врач не мог отличить «не посчитан» от «всё хорошо».
      final liverOnly = [v('ALT', 40, ref: '0–40'), v('AST', 35, ref: '0–40')];
      expect(calcFibrosisIndexes(values: liverOnly, age: 50), isEmpty);
      final gaps = fibrosisIndexGaps(values: liverOnly, age: 50);
      expect(gaps, isNotEmpty);
      expect(gaps.first, contains('тромбоциты'));
      expect(gaps.first, contains('ОАК'));
    });

    test('все три показателя вместе — индексы считаются', () {
      final all = [
        v('ALT', 40, ref: '0–40'),
        v('AST', 35, ref: '0–40'),
        v('PLT', 200),
      ];
      final idx = calcFibrosisIndexes(values: all, age: 50);
      expect(idx.map((i) => i.name), containsAll(<String>['FIB-4', 'APRI']));
      expect(fibrosisIndexGaps(values: all, age: 50), isEmpty);
    });

    test('без возраста FIB-4 не считается, и причина отдельная', () {
      final all = [
        v('ALT', 40, ref: '0–40'),
        v('AST', 35, ref: '0–40'),
        v('PLT', 200),
      ];
      final gaps = fibrosisIndexGaps(values: all, age: null);
      expect(gaps.any((g) => g.contains('возраст')), isTrue);
      // APRI возраста не требует и считается.
      expect(calcFibrosisIndexes(values: all, age: null).map((i) => i.name), [
        'APRI',
      ]);
    });

    test('без референса АСТ APRI не считается — и это названо', () {
      final noRef = [v('ALT', 40), v('AST', 35), v('PLT', 200)];
      final names = calcFibrosisIndexes(
        values: noRef,
        age: 50,
      ).map((i) => i.name).toList();
      expect(names, ['FIB-4'], reason: 'APRI без границы нормы не показываем');
      expect(
        fibrosisIndexGaps(
          values: noRef,
          age: 50,
        ).any((g) => g.contains('APRI')),
        isTrue,
      );
    });

    test('посторонний анализ молчит, а не жалуется на нехватку', () {
      // Подпись про индексы фиброза под посевом мочи — шум, который заставит
      // перестать читать подписи там, где они важны.
      expect(fibrosisIndexGaps(values: [v('WBC', 6.0)], age: 50), isEmpty);
      expect(fibrosisIndexGaps(values: const [], age: 50), isEmpty);
    });

    test('возраст по году рождения — приближённо, но не выдуман', () {
      final now = DateTime(2026, 8, 11);
      expect(approximateAge(birthYear: 1980, now: now), 46);
      // Мусор и будущее не превращаются в число: лучше без индекса, чем с
      // индексом по выдуманному возрасту.
      expect(approximateAge(birthYear: null, now: now), isNull);
      expect(approximateAge(birthYear: 0, now: now), isNull);
      expect(approximateAge(birthYear: 2030, now: now), isNull);
      expect(approximateAge(birthYear: 2026, now: now), isNull);
    });
  });
}
