import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/lab_formula.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/analysis_types/domain/template_status.dart';
import 'package:cadmir/features/analysis_types/domain/template_validation.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

/// Модель шаблона бланка (фаза 2 «Ибн Сина», контракт L2).
///
/// Главное, что здесь доказывается: документы «Цадмир» (живая клиника,
/// настоящие пациенты каждый день) читаются, считают флаг, печатают диапазон
/// и ЗАПИСЫВАЮТСЯ обратно ровно той же формой, что и до фазы 2. Новые поля
/// шаблона — только у тех, кто их заполнил.

/// Одиночный количественный вид «Цадмир» — как его пишет
/// AnalysisTypesRepository.add (плюс служебные поля документа).
Map<String, dynamic> _liveQuant() => <String, dynamic>{
  'id': 'alt1',
  'clinic_id': 'default',
  'name': 'АЛТ',
  'result_type': kResultQuantitative,
  'options': <String>[],
  'unit': 'Ед/л',
  'ref_low': 0,
  'ref_high': 41,
  'active': true,
  'created_by': 'u1',
};

/// Качественный вид «Цадмир».
Map<String, dynamic> _liveQual() => <String, dynamic>{
  'id': 'hbs',
  'clinic_id': 'default',
  'name': 'HBsAg маркер',
  'result_type': kResultQualitative,
  'options': kDefaultQualitativeOptions,
  'active': true,
};

/// Панель ОАК «Цадмир» — как её пишет seedDefaults (компоненты из
/// cbc_panel.dart).
Map<String, dynamic> _liveCbc() => <String, dynamic>{
  'id': 'cbc',
  'clinic_id': 'default',
  'name': 'ОАК (панель)',
  'result_type': kResultPanel,
  'options': <String>[],
  'components': kCbcComponents.map((c) => c.toMap()).toList(),
  'active': true,
};

/// toMap() вида ДО фазы 2 — переписан из прежнего кода дословно: с ним
/// сверяется новая форма записи документов «Цадмир».
Map<String, dynamic> _oldToMap(AnalysisType t) => <String, dynamic>{
  'name': t.name.trim(),
  'result_type': t.resultType,
  'options': t.options,
  if (t.unit != null && t.unit!.trim().isNotEmpty) 'unit': t.unit!.trim(),
  if (t.refLow != null) 'ref_low': t.refLow,
  if (t.refHigh != null) 'ref_high': t.refHigh,
  if (t.components.isNotEmpty)
    'components': t.components
        .map(
          (c) => <String, dynamic>{
            'code': c.code,
            'name': c.name,
            if (c.unit != null && c.unit!.isNotEmpty) 'unit': c.unit,
            'decimals': c.decimals,
            if (c.refs.isNotEmpty)
              'refs': c.refs
                  .map(
                    (r) => <String, dynamic>{
                      if (r.sex != null) 'sex': r.sex,
                      if (r.ageFrom != null) 'age_from': r.ageFrom,
                      if (r.ageTo != null) 'age_to': r.ageTo,
                      if (r.low != null) 'low': r.low,
                      if (r.high != null) 'high': r.high,
                      if (r.criticalLow != null) 'critical_low': r.criticalLow,
                      if (r.criticalHigh != null)
                        'critical_high': r.criticalHigh,
                    },
                  )
                  .toList(),
          },
        )
        .toList(),
  'active': t.active,
  if (t.archived) 'archived': true,
  if (t.archived && t.archiveReason != null) 'archive_reason': t.archiveReason,
};

/// Полный шаблон бланка со всеми новыми полями.
Map<String, dynamic> _labTemplate() => <String, dynamic>{
  'name': 'Печёночный тест',
  'result_type': kResultPanel,
  'options': <String>[],
  'components': <Map<String, dynamic>>[
    <String, dynamic>{
      'code': 'TBIL',
      'name': 'Билирубин общий',
      'unit': 'мкмоль/л',
      'decimals': 1,
      'refs': <Map<String, dynamic>>[
        <String, dynamic>{'low': 3.3, 'high': 17, 'high_strict': true},
      ],
      'section': 'Пигменты',
      'order': 1,
      'paper_label': 'На бланке: норма «(3,3-17,0 мкмоль/л)»',
      'print_label': '3,3–17,0',
    },
    <String, dynamic>{
      'code': 'IBIL',
      'name': 'Билирубин непрямой',
      'unit': 'мкмоль/л',
      'decimals': 1,
      'section': 'Пигменты',
      'order': 2,
      'value_type': kValueCalculated,
      'formula': 'TBIL - DBIL',
    },
    <String, dynamic>{
      'code': 'FORMOL',
      'name': 'Формоловая проба',
      'decimals': 1,
      'order': 3,
      'value_type': kValuePosNeg,
      'options': <String>['отрицательно', 'положительно'],
      'normal_options': <String>['отрицательно'],
      'refs': <Map<String, dynamic>>[
        <String, dynamic>{'ref_text': 'Отсутствует'},
      ],
    },
    <String, dynamic>{
      'code': 'DBIL',
      'name': 'Билирубин прямой',
      'unit': 'мкмоль/л',
      'decimals': 1,
      'order': 4,
    },
  ],
  'active': true,
  'code': 'LIVER_TEST',
  'paper_title': 'Анализ крови на печёночный тест',
  'material': 'венозная кровь',
  'sections': <String>['Пигменты'],
  'header_fields': <String>['referred_by', 'registered_at'],
  'signers': <String>['Исполнитель', 'Утвердил'],
};

void main() {
  group('документы «Цадмир» читаются и пишутся как раньше', () {
    test('количественный вид: поля и форма записи не изменились', () {
      final t = AnalysisType.fromMap(_liveQuant());
      expect(t.isQuantitative, isTrue);
      expect(t.unit, 'Ед/л');
      expect(t.refLow, 0);
      expect(t.refHigh, 41);
      expect(t.code, isNull);
      expect(t.paperTitle, isNull);
      expect(t.material, isNull);
      expect(t.sections, isEmpty);
      expect(t.headerFields, isEmpty);
      expect(t.signers, isEmpty);
      expect(t.currentVersion, isNull);
      expect(t.currentVersionId, isNull);
      expect(t.hasApprovedVersion, isFalse);
      expect(t.toMap(), _oldToMap(t));
      expect(t.toMap().keys.toSet(), <String>{
        'name',
        'result_type',
        'options',
        'unit',
        'ref_low',
        'ref_high',
        'active',
      });
    });

    test('качественный вид с вариантами — как раньше', () {
      final t = AnalysisType.fromMap(_liveQual());
      expect(t.isQualitative, isTrue);
      expect(t.options, kDefaultQualitativeOptions);
      expect(t.toMap(), _oldToMap(t));
    });

    test(
      'панель ОАК из cbc_panel.dart: показатели те же, ключей не прибавилось',
      () {
        final t = AnalysisType.fromMap(_liveCbc());
        expect(t.components, hasLength(kCbcComponents.length));
        for (final c in t.components) {
          expect(
            c.valueType,
            kValueNumber,
            reason: '${c.code}: число, как было',
          );
          expect(c.isNumber, isTrue);
          expect(c.section, isNull);
          expect(c.order, isNull);
          expect(c.options, isEmpty);
          expect(c.normalOptions, isEmpty);
          expect(c.formula, isNull);
          expect(c.paperLabel, isNull);
          expect(c.printLabel, isNull);
          for (final r in c.refs) {
            expect(r.refText, isNull);
            expect(r.lowStrict, isFalse);
            expect(r.highStrict, isFalse);
          }
        }
        // Документ, прочитанный и записанный обратно, — ровно та же карта
        // компонентов, что положил seedDefaults: ни одного нового ключа.
        expect(t.toMap()['components'], _liveCbc()['components']);
        expect(t.toMap(), _oldToMap(t));
      },
    );

    test('флаг и подпись нормы правил ОАК/печени не изменились', () {
      // Ожидания — по прежней формуле classify/rangeLabel.
      String oldClassify(RefRule r, num v) {
        if (r.criticalLow != null && v <= r.criticalLow!) {
          return kFlagCriticalLow;
        }
        if (r.criticalHigh != null && v >= r.criticalHigh!) {
          return kFlagCriticalHigh;
        }
        if (r.low != null && v < r.low!) return kFlagLow;
        if (r.high != null && v > r.high!) return kFlagHigh;
        return kFlagNormal;
      }

      String n(num v) {
        final s = v.toString();
        return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
      }

      String oldLabel(RefRule r) {
        if (r.low != null && r.high != null) {
          return '${n(r.low!)}–${n(r.high!)}';
        }
        if (r.low != null) return '≥ ${n(r.low!)}';
        if (r.high != null) return '≤ ${n(r.high!)}';
        return '';
      }

      var checked = 0;
      for (final c in [...kCbcComponents, ...kLiverComponents]) {
        for (final r in c.refs) {
          final back = RefRule.fromMap(r.toMap());
          expect(back.rangeLabel, oldLabel(r), reason: c.code);
          expect(back.displayLabel, oldLabel(r), reason: c.code);
          final probes = <num>[
            if (r.low != null) ...[r.low!, r.low! - 0.01],
            if (r.high != null) ...[r.high!, r.high! + 0.01],
            if (r.criticalLow != null) r.criticalLow!,
            if (r.criticalHigh != null) r.criticalHigh!,
          ];
          for (final v in probes) {
            expect(back.classify(v), oldClassify(r, v), reason: '${c.code} $v');
            checked++;
          }
        }
      }
      expect(checked, greaterThan(60), reason: 'проверка не пустая');
    });

    test('АСТ: верхняя граница для APRI по-прежнему в конце подписи', () {
      final ast = kLiverComponents.firstWhere((c) => c.code == 'AST');
      final m = ast.ruleFor(patientSex: kSexMale)!;
      expect(m.rangeLabel, '0–40');
    });
  });

  group('новые поля шаблона', () {
    test('полный шаблон: чтение и запись по кругу без потерь', () {
      final t = AnalysisType.fromMap(<String, dynamic>{
        ..._labTemplate(),
        'id': 'lt',
      });
      expect(t.code, 'LIVER_TEST');
      expect(t.paperTitle, 'Анализ крови на печёночный тест');
      expect(t.material, 'венозная кровь');
      expect(t.sections, <String>['Пигменты']);
      expect(t.headerFields, <String>['referred_by', 'registered_at']);
      expect(t.signers, <String>['Исполнитель', 'Утвердил']);
      final tbil = t.component('TBIL')!;
      expect(tbil.section, 'Пигменты');
      expect(tbil.order, 1);
      expect(tbil.paperLabel, startsWith('На бланке'));
      expect(tbil.printLabel, '3,3–17,0');
      expect(tbil.refs.single.highStrict, isTrue);
      final ibil = t.component('IBIL')!;
      expect(ibil.isCalculated, isTrue);
      expect(ibil.formula, 'TBIL - DBIL');
      final formol = t.component('FORMOL')!;
      expect(formol.valueType, kValuePosNeg);
      expect(formol.normalOptions, <String>['отрицательно']);
      expect(formol.refs.single.refText, 'Отсутствует');
      expect(t.toMap(), _labTemplate());
    });

    test(
      'номер утверждённой версии читается, но в toMap не пишется НИКОГДА',
      () {
        final t = AnalysisType.fromMap(<String, dynamic>{
          ..._labTemplate(),
          'id': 'lt',
          'current_version': 3,
          'current_version_id': 'lt__v3',
        });
        expect(t.currentVersion, 3);
        expect(t.currentVersionId, 'lt__v3');
        expect(t.hasApprovedVersion, isTrue);
        expect(t.toMap().containsKey('current_version'), isFalse);
        expect(t.toMap().containsKey('current_version_id'), isFalse);
        // copyWith — тоже не способ «переставить» версию.
        final edited = t.copyWith(name: 'Другое');
        expect(edited.currentVersion, 3);
        expect(edited.toMap().containsKey('current_version'), isFalse);
      },
    );

    test('номер версии — только целое ≥ 1', () {
      AnalysisType parse(Object? v) => AnalysisType.fromMap(<String, dynamic>{
        'id': 'x',
        'name': 'X',
        'current_version': v,
      });
      expect(parse(0).currentVersion, isNull);
      expect(parse(-1).currentVersion, isNull);
      expect(parse(1.5).currentVersion, isNull);
      expect(parse('2').currentVersion, isNull);
      expect(parse(2).currentVersion, 2);
      expect(parse(2.0).currentVersion, 2);
    });

    test(
      'неизвестный ключ шапки отбрасывается, неизвестный вид значения = число',
      () {
        final t = AnalysisType.fromMap(<String, dynamic>{
          'id': 'x',
          'name': 'X',
          'result_type': kResultPanel,
          'header_fields': <String>['referred_by', 'patient_phone'],
          'components': <Map<String, dynamic>>[
            <String, dynamic>{'code': 'A', 'name': 'A', 'value_type': 'magic'},
          ],
        });
        expect(t.headerFields, <String>['referred_by']);
        expect(t.components.single.valueType, kValueNumber);
      },
    );

    test(
      '«+/−» без вариантов отвечает умолчанием; нормальность без нормы — null',
      () {
        const c = AnalysisComponent(
          code: 'F',
          name: 'Формоловая',
          valueType: kValuePosNeg,
        );
        expect(c.answerOptions, kPosNegOptions);
        expect(c.optionIsNormal('положительно'), isNull);
        final withNorm = c.copyWith(
          normalOptions: const <String>['отрицательно'],
        );
        expect(withNorm.optionIsNormal('Отрицательно'), isTrue);
        expect(withNorm.optionIsNormal('положительно'), isFalse);
      },
    );

    test('ключи шапки и их подписи — один список', () {
      expect(kLabHeaderFields, <String>[
        'referred_by',
        'institution',
        'registered_at',
        'material',
        'method',
        'analyzer',
        'address',
      ]);
      expect(kLabHeaderFieldLabels.keys.toList(), kLabHeaderFields);
      expect(kValueTypeLabels.keys.toList(), kValueTypes);
      expect(kValueTypes, <String>[
        'number',
        'text',
        'choice',
        'posneg',
        'semi_quant',
        'calculated',
      ]);
    });
  });

  group('строгие границы и норма словами', () {
    test('«<285»: 285 уже выше нормы, 284 — норма', () {
      const r = RefRule(high: 285, highStrict: true);
      expect(r.classify(285), kFlagHigh);
      expect(r.classify(284.9), kFlagNormal);
      expect(r.rangeLabel, '< 285');
      // Без строгости — как раньше: граница включительная.
      expect(const RefRule(high: 285).classify(285), kFlagNormal);
      expect(const RefRule(high: 285).rangeLabel, '≤ 285');
    });

    test('pH «больше 4 и меньше 7»: обе границы вне нормы', () {
      const r = RefRule(low: 4, high: 7, lowStrict: true, highStrict: true);
      expect(r.classify(4), kFlagLow);
      expect(r.classify(4.1), kFlagNormal);
      expect(r.classify(7), kFlagHigh);
      expect(r.rangeLabel, '> 4 и < 7');
      const mixed = RefRule(low: 4, high: 7, lowStrict: true);
      expect(mixed.rangeLabel, '> 4 и ≤ 7');
      expect(mixed.classify(7), kFlagNormal);
      expect(const RefRule(low: 4, lowStrict: true).rangeLabel, '> 4');
    });

    test('норма словами печатается вместо диапазона', () {
      const r = RefRule(refText: 'Отсутствует', high: 0.033);
      expect(r.displayLabel, 'Отсутствует');
      expect(r.rangeLabel, '≤ 0.033');
      expect(const RefRule(low: 1, high: 2).displayLabel, '1–2');
    });

    test('новые ключи правила пишутся только заданными', () {
      expect(const RefRule(low: 1, high: 2).toMap(), <String, dynamic>{
        'low': 1,
        'high': 2,
      });
      final m = const RefRule(
        high: 285,
        highStrict: true,
        refText: ' <285 ',
      ).toMap();
      expect(m, <String, dynamic>{
        'high': 285,
        'ref_text': '<285',
        'high_strict': true,
      });
      final back = RefRule.fromMap(m);
      expect(back.highStrict, isTrue);
      expect(back.lowStrict, isFalse);
      expect(back.refText, '<285');
      expect(
        RefRule.fromMap(<String, dynamic>{'low_strict': 'true'}).lowStrict,
        isFalse,
        reason: 'только настоящее true',
      );
    });
  });

  group('снимок версии и сверка черновика', () {
    final draft = AnalysisType.fromMap(<String, dynamic>{
      ..._labTemplate(),
      'id': 'lt',
      'current_version': 1,
      'current_version_id': 'lt__v1',
      'archived': false,
    });

    test('в снимке нет «как на бумаге», включённости и номера версии', () {
      final snap = draftSnapshotMap(draft);
      expect(snap.containsKey('active'), isFalse);
      expect(snap.containsKey('archived'), isFalse);
      expect(snap.containsKey('current_version'), isFalse);
      expect(snap.containsKey('current_version_id'), isFalse);
      for (final c in (snap['components'] as List).cast<Map>()) {
        expect(c.containsKey('paper_label'), isFalse, reason: '${c['code']}');
      }
      // А «норма для печати» — это и есть утверждаемое: в снимке она есть.
      final tbil = (snap['components'] as List).cast<Map>().first;
      expect(tbil['print_label'], '3,3–17,0');
      expect(snap['code'], 'LIVER_TEST');
      // Снимок не портит сам черновик.
      expect(draft.component('TBIL')!.paperLabel, isNotNull);
    });

    test('черновик равен своему снимку, даже прошедшему через Firestore', () {
      final snap = draftSnapshotMap(draft);
      expect(draftDiffersFromVersion(draft, snap), isFalse);
      // Firestore отдаёт 17 как 17.0, ключи в другом порядке, без пустых.
      Object? roundTrip(Object? v) {
        if (v is Map) {
          final keys = v.keys.toList().reversed;
          return {for (final k in keys) k: roundTrip(v[k])};
        }
        if (v is List) return v.map(roundTrip).toList();
        if (v is int) return v.toDouble();
        return v;
      }

      final fromDb = roundTrip(snap)! as Map;
      expect(draftDiffersFromVersion(draft, fromDb), isFalse);
    });

    test('правка «как на бумаге» и тумблер «включён» — не правка шаблона', () {
      final snap = draftSnapshotMap(draft);
      final paperEdited = draft.copyWith(
        components: [
          draft.components.first.copyWith(paperLabel: 'другой текст'),
          ...draft.components.skip(1),
        ],
      );
      expect(draftDiffersFromVersion(paperEdited, snap), isFalse);
      final off = AnalysisType.fromMap(<String, dynamic>{
        ...draft.toMap(),
        'id': 'lt',
        'active': false,
      });
      expect(draftDiffersFromVersion(off, snap), isFalse);
    });

    test('единица, норма, название, порядок строк — правка шаблона', () {
      final snap = draftSnapshotMap(draft);
      final c0 = draft.components.first;
      final variants = <String, AnalysisType>{
        'единица': draft.copyWith(
          components: [
            c0.copyWith(unit: 'ммоль/л'),
            ...draft.components.skip(1),
          ],
        ),
        'норма': draft.copyWith(
          components: [
            c0.copyWith(refs: const [RefRule(low: 3.3, high: 20.5)]),
            ...draft.components.skip(1),
          ],
        ),
        'строгость': draft.copyWith(
          components: [
            c0.copyWith(refs: const [RefRule(low: 3.3, high: 17)]),
            ...draft.components.skip(1),
          ],
        ),
        'название вида': draft.copyWith(name: 'Печёночные пробы'),
        'порядок строк': draft.copyWith(
          components: draft.components.reversed.toList(),
        ),
        'норма для печати': draft.copyWith(
          components: [
            c0.copyWith(clearPrintLabel: true),
            ...draft.components.skip(1),
          ],
        ),
        'нормальные ответы': draft.copyWith(
          components: [
            for (final c in draft.components)
              c.code == 'FORMOL'
                  ? c.copyWith(normalOptions: const <String>[])
                  : c,
          ],
        ),
      };
      for (final e in variants.entries) {
        expect(draftDiffersFromVersion(e.value, snap), isTrue, reason: e.key);
      }
    });

    test('состояние норм вида словами', () {
      final same = draft.copyWith();
      final plain = AnalysisType.fromMap(<String, dynamic>{
        ..._labTemplate(),
        'id': 'lt',
      });
      expect(
        templateVersionStatus(plain).text,
        'черновик, нормы не утверждены',
      );
      expect(
        templateVersionStatus(plain).state,
        TemplateVersionState.draftOnly,
      );
      final snap = draftSnapshotMap(draft);
      expect(
        templateVersionStatus(same, snapshot: snap).text,
        'утверждена версия 1',
      );
      expect(
        templateVersionStatus(
          draft.copyWith(name: 'Иное'),
          snapshot: snap,
        ).text,
        'черновик изменён после версии 1',
      );
      // Снимок не прочитан — «совпадает» не говорим.
      expect(templateVersionStatus(draft).state, TemplateVersionState.unknown);
      expect(
        templateVersionStatus(draft, failed: true, snapshot: snap).state,
        TemplateVersionState.unknown,
      );
      expect(
        templateVersionStatus(draft, loading: true).state,
        TemplateVersionState.checking,
      );
    });
  });

  group('формула вычисляемого показателя', () {
    test('проверка: коды только этой панели, без ссылки на себя', () {
      final codes = {'TBIL', 'DBIL'};
      expect(validateLabFormula('TBIL - DBIL', codes: codes), isNull);
      expect(validateLabFormula('(TBIL − DBIL) × 1', codes: codes), isNull);
      expect(validateLabFormula('TBlL - DBIL', codes: codes), contains('TBlL'));
      expect(
        validateLabFormula('IBIL + DBIL', codes: codes, selfCode: 'IBIL'),
        contains('сам показатель'),
      );
      expect(
        validateLabFormula('TBIL -', codes: codes),
        contains('разбирается'),
      );
      expect(
        validateLabFormula('(TBIL', codes: codes),
        contains('разбирается'),
      );
      expect(validateLabFormula('2 + 2', codes: codes), contains('ни одного'));
      expect(validateLabFormula('TBIL; DBIL', codes: codes), isNotNull);
      expect(validateLabFormula('', codes: codes), isNotNull);
      expect(
        validateLabFormula('TBIL+${'1' * 200}', codes: codes),
        contains('длиннее'),
      );
      expect(labFormulaCodes('TBIL - DBIL + TBIL'), <String>['TBIL', 'DBIL']);
    });

    // Ввод считает формулу только по измеренным числам (lab_values.dart).
    // Ссылка на текст/выбор или на другую формулу (включая цикл) никогда
    // не даёт значения — строка навсегда «не вычислено». Первая версия
    // validateTemplate такую панель пропускала.
    test('формула — только по числовым строкам: цикл и текст — ошибка', () {
      AnalysisComponent num(String code) =>
          AnalysisComponent(code: code, name: code);
      AnalysisComponent calc(String code, String f) => AnalysisComponent(
        code: code,
        name: code,
        valueType: kValueCalculated,
        formula: f,
      );
      AnalysisType panel(List<AnalysisComponent> rows) => AnalysisType(
        id: 'p',
        name: 'Панель',
        resultType: kResultPanel,
        components: rows,
      );

      expect(
        validateTemplate(
          panel([num('TBIL'), num('DBIL'), calc('IBIL', 'TBIL - DBIL')]),
        ),
        isEmpty,
      );
      final cycle = validateTemplate(
        panel([calc('X', 'Y + 1'), calc('Y', 'X - 1')]),
      );
      expect(cycle, hasLength(2));
      expect(cycle.first, contains('только по числовым'));
      final text = validateTemplate(
        panel([
          const AnalysisComponent(
            code: 'T',
            name: 'Цвет',
            valueType: kValueText,
          ),
          calc('C3', 'T + 1'),
        ]),
      );
      expect(text.single, contains('T — не число'));
    });

    // Правила (textList) отклоняют раздел или подпись с переводом строки;
    // клиент обязан сказать это словами до записи.
    test('раздел и подпись — в одну строку', () {
      const row = AnalysisComponent(code: 'A', name: 'А');
      expect(
        validateTemplate(
          const AnalysisType(
            id: 'p',
            name: 'Панель',
            resultType: kResultPanel,
            sections: ['Микро\nскопия'],
            signers: ['Испол\nнитель'],
            components: [row],
          ),
        ),
        containsAll(<Matcher>[
          contains('Название раздела'),
          contains('Подпись'),
        ]),
      );
      expect(
        validateTemplate(
          const AnalysisType(
            id: 'p',
            name: 'Панель',
            resultType: kResultPanel,
            sections: ['Микроскопия'],
            signers: ['Исполнитель'],
            components: [row],
          ),
        ),
        isEmpty,
      );
    });

    test('вычисление: нет значения — null, а не ноль', () {
      expect(evaluateLabFormula('TBIL - DBIL', {'TBIL': 17, 'DBIL': 4}), 13);
      expect(evaluateLabFormula('TBIL - DBIL', {'TBIL': 17}), isNull);
      expect(
        evaluateLabFormula('TBIL - DBIL', {'TBIL': 17, 'DBIL': null}),
        isNull,
      );
      expect(evaluateLabFormula('A / B', {'A': 1, 'B': 0}), isNull);
      expect(evaluateLabFormula('-A + 2 * (B - 1,5)', {'A': 1, 'B': 2}), 0);
      expect(evaluateLabFormula('A +', {'A': 1}), isNull);
    });
  });

  group('проверка шаблона до записи — те же пределы, что в правилах', () {
    AnalysisType panel({
      List<AnalysisComponent> comps = const [
        AnalysisComponent(code: 'A', name: 'А'),
      ],
      String? code,
      String? paperTitle,
      String? material,
      List<String> sections = const <String>[],
      List<String> headerFields = const <String>[],
      List<String> signers = const <String>[],
    }) => AnalysisType(
      id: 'p',
      name: 'Панель',
      resultType: kResultPanel,
      components: comps,
      code: code,
      paperTitle: paperTitle,
      material: material,
      sections: sections,
      headerFields: headerFields,
      signers: signers,
    );

    bool has(List<String> errors, String part) =>
        errors.any((e) => e.contains(part));

    test('корректный шаблон и панели «Цадмир» проходят', () {
      expect(validateTemplate(panel()), isEmpty);
      expect(validateTemplate(AnalysisType.fromMap(_liveCbc())), isEmpty);
      expect(
        validateTemplate(AnalysisType.fromMap({..._labTemplate(), 'id': 'x'})),
        isEmpty,
      );
      expect(validateTemplate(AnalysisType.fromMap(_liveQuant())), isEmpty);
    });

    test('пределы полей вида', () {
      expect(
        has(validateTemplate(panel(code: 'A' * 21)), 'Код бланка'),
        isTrue,
      );
      expect(validateTemplate(panel(code: 'A' * 20)), isEmpty);
      expect(has(validateTemplate(panel(code: 'МОЧА')), 'латиница'), isTrue);
      expect(
        has(validateTemplate(panel(paperTitle: 'x' * 201)), 'Заголовок'),
        isTrue,
      );
      expect(validateTemplate(panel(paperTitle: 'x' * 200)), isEmpty);
      expect(
        has(validateTemplate(panel(material: 'x' * 101)), 'Биомат'),
        isTrue,
      );
      expect(
        has(
          validateTemplate(panel(sections: List.generate(21, (i) => 'Р$i'))),
          'Разделов',
        ),
        isTrue,
      );
      expect(
        has(validateTemplate(panel(sections: ['x' * 101])), 'длиннее'),
        isTrue,
      );
      expect(
        has(validateTemplate(panel(sections: ['Моча', 'моча'])), 'повторяется'),
        isTrue,
      );
      expect(
        has(validateTemplate(panel(headerFields: ['phone'])), 'шапки'),
        isTrue,
      );
      expect(
        has(
          validateTemplate(panel(signers: ['а', 'б', 'в', 'г', 'д'])),
          'Подписей',
        ),
        isTrue,
      );
      expect(
        has(validateTemplate(panel(signers: ['x' * 61])), 'Подпись'),
        isTrue,
      );
      expect(
        has(validateTemplate(panel(comps: const [])), 'нет ни одного'),
        isTrue,
      );
      expect(
        has(
          validateTemplate(
            panel(
              comps: List.generate(
                kComponentsMax + 1,
                (i) => AnalysisComponent(code: 'C$i', name: 'С$i'),
              ),
            ),
          ),
          'Показателей больше',
        ),
        isTrue,
      );
    });

    test('ошибки строки называют строку и поле', () {
      final errors = validateTemplate(
        panel(
          sections: const ['Микроскопия'],
          comps: const [
            AnalysisComponent(code: 'A', name: 'Альфа'),
            AnalysisComponent(code: 'A', name: 'Дубль'),
            AnalysisComponent(code: '1X', name: 'Плохой код'),
            AnalysisComponent(code: 'S', name: 'Чужой раздел', section: 'Нет'),
            AnalysisComponent(
              code: 'C',
              name: 'Вычисляемый',
              valueType: kValueCalculated,
              formula: 'A + Z',
            ),
            AnalysisComponent(
              code: 'K',
              name: 'Кетоны',
              valueType: kValueSemiQuant,
              options: ['−', '+'],
              normalOptions: ['++'],
            ),
            AnalysisComponent(
              code: 'N',
              name: 'Число с формулой',
              formula: 'A + 1',
            ),
            AnalysisComponent(code: 'P', name: 'Бумага', paperLabel: _long301),
            AnalysisComponent(
              code: 'R',
              name: 'Норма',
              refs: [RefRule(low: 5, high: 1)],
            ),
            AnalysisComponent(
              code: 'Q',
              name: 'Строгая без числа',
              refs: [RefRule(highStrict: true, refText: 'x')],
            ),
            AnalysisComponent(code: 'E', name: 'Пустое', refs: [RefRule()]),
          ],
        ),
      );
      expect(has(errors, 'Код показателя A повторяется'), isTrue);
      expect(has(errors, 'Строка 3 «Плохой код»: код'), isTrue);
      expect(has(errors, 'раздела «Нет» нет в бланке'), isTrue);
      expect(has(errors, 'Нет показателя с кодом Z'), isTrue);
      expect(has(errors, '«++» не входит в варианты'), isTrue);
      expect(has(errors, 'формула задаётся только у вычисляемого'), isTrue);
      expect(has(errors, '«как на бумаге» длиннее 300'), isTrue);
      expect(has(errors, 'нижняя граница не меньше верхней'), isTrue);
      expect(has(errors, 'строгая верхняя граница без числа'), isTrue);
      expect(has(errors, 'пустое правило'), isTrue);
    });

    test('предупреждения: выбор без вариантов, число без единицы', () {
      expect(
        componentWarnings(
          const AnalysisComponent(
            code: 'C',
            name: 'Цвет',
            valueType: kValueChoice,
          ),
        ),
        contains(contains('варианты ответа не заданы')),
      );
      expect(
        componentWarnings(const AnalysisComponent(code: 'U', name: 'Мочевина')),
        contains('единица не утверждена'),
      );
      expect(
        componentWarnings(
          const AnalysisComponent(
            code: 'F',
            name: 'Ф',
            valueType: kValuePosNeg,
          ),
        ),
        isEmpty,
        reason: '«+/−» отвечает умолчанием',
      );
    });
  });
}

const String _long301 =
    '01234567890123456789012345678901234567890123456789'
    '01234567890123456789012345678901234567890123456789'
    '01234567890123456789012345678901234567890123456789'
    '01234567890123456789012345678901234567890123456789'
    '01234567890123456789012345678901234567890123456789'
    '01234567890123456789012345678901234567890123456789'
    '0';
