// Справочник простого режима (жалобы «Ибн Сина» 17.12.2026): нормы с
// бумажных бланков печатаются, а анализы прайса без бланка заведены.

import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_simple_catalog.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisType _type(String code) =>
    labSimpleCatalog().firstWhere((e) => e.code == code).type;

void main() {
  group('нормы бумажных бланков', () {
    test('каждый код нормы — строка бланка клиники', () {
      final codes = <String>{
        for (final t in kLabBlankTemplates)
          for (final r in t.rows) r.code,
      };
      expect(codes, containsAll(kLabPaperNorms.keys));
    });

    test(
      'нечитаемые на бумаге нормы НЕ заведены (прямой билирубин, амилаза)',
      () {
        expect(kLabPaperNorms.containsKey('DBIL'), isFalse);
        expect(kLabPaperNorms.containsKey('AMY'), isFalse);
      },
    );

    test('каждая числовая граница совпадает с напечатанным текстом', () {
      for (final e in kLabPaperNorms.entries) {
        for (final r in e.value.refs) {
          final text = e.value.label.replaceAll(',', '.');
          for (final b in <num?>[r.low, r.high]) {
            if (b == null) continue;
            final asText = b == b.roundToDouble()
                ? b.toInt().toString()
                : b.toString();
            expect(text, contains(asText), reason: e.key);
          }
        }
      }
    });

    test('после «Сохранить» у значения есть норма и флаг', () {
      final liver = _type('LIVER_TEST');
      final v = measureLabValues(liver.components, <String, LabInput>{
        'ALT': const LabInput(number: 43),
      }, norms: const LabNorms.legacy()).firstWhere((v) => v.code == 'ALT');
      expect(v.refLabel, '≤ 31');
      expect(v.isAbnormal, isTrue);
    });

    test('строка без числовой нормы печатает текст бланка', () {
      final urine = _type('URINE');
      final v = measureLabValues(
        urine.components,
        <String, LabInput>{'U_EPI': const LabInput(text: '2-3')},
        norms: const LabNorms.legacy(),
      ).firstWhere((v) => v.code == 'U_EPI');
      expect(v.refLabel, 'До 10-и в поле зрения');
    });

    test('креатинин — норма по полу', () {
      final renal = _type('RENAL');
      AnalysisValue crea(String sex) => measureLabValues(
        renal.components,
        <String, LabInput>{'CREA': const LabInput(number: 90)},
        norms: const LabNorms.legacy(),
        patientSex: sex,
      ).firstWhere((v) => v.code == 'CREA');
      expect(crea(kSexMale).isAbnormal, isFalse);
      expect(crea(kSexFemale).isAbnormal, isTrue);
    });

    test('строгая граница «<285»: 285 уже вне нормы', () {
      final v = measureLabValues(_type('COAG').components, <String, LabInput>{
        'DDIMER': const LabInput(number: 285),
      }, norms: const LabNorms.legacy()).firstWhere((v) => v.code == 'DDIMER');
      expect(v.isAbnormal, isTrue);
    });

    test('дописываются только пустые нормы: вписанное лабораторией цело', () {
      final own = AnalysisType(
        id: 'x',
        name: 'Печёночный тест',
        resultType: kResultPanel,
        components: <AnalysisComponent>[
          const AnalysisComponent(
            code: 'ALT',
            name: 'АЛТ',
            printLabel: 'до 40',
          ),
          const AnalysisComponent(code: 'AST', name: 'АСТ'),
        ],
      );
      expect(paperNormsMissing(own), isTrue);
      final filled = fillPaperNorms(own);
      expect(filled.components[0].printLabel, 'до 40');
      expect(filled.components[1].printLabel, 'до 31 МЕ/л');
      expect(paperNormsMissing(filled), isFalse);
    });
  });

  group('прайс клиники', () {
    test('все позиции прайса без своего бланка есть в справочнике', () {
      final names = labSimpleCatalog().map((e) => e.type.name).toSet();
      for (final n in <String>[
        'ОАК в развёрнутом виде',
        'Определение гемоглобина',
        'Анализ мочи на белок',
        'Анализ мочи по Ничипоренко',
        'Анализ мочи по Зимницкому',
        'Желчные пигменты',
        'Железо',
        'Кальций',
        'Спермограмма',
        'Общий холестерин',
        'Альфа-амилаза крови',
        'Общий белок',
        'АЛТ',
        'АСТ',
        'Креатинин',
        'Мочевина',
        'Остаточный азот',
        'Ревмотесты',
        'СРБ',
        'РФ',
        'АСЛО',
        'ПТИ, МНО',
        'ПТВ (протромбиновое время)',
        'АЧТВ',
        'Бруцеллёз',
        'Альбумин',
        'Д-димер',
        'Прокальцитонин',
        'АЦЦП',
        'Тропонин',
        'Гликогемоглобин',
        'ТТГ',
        'Т4 свободный',
      ]) {
        expect(names, contains(n));
      }
    });

    test(
      'коды уникальны, у прайса — префикс P_, у каждого вида есть строки',
      () {
        final all = labSimpleCatalog();
        expect(all.map((e) => e.code).toSet().length, all.length);
        for (final t in kLabPriceTemplates) {
          expect(t.code, startsWith('P_'));
          expect(t.rows, isNotEmpty);
          final codes = t.rows.map((r) => r.code).toList();
          expect(codes.toSet().length, codes.length, reason: t.code);
        }
        // Названия не совпадают с бланками — иначе planLabBlankSeed счёл бы
        // позицию прайса «уже есть».
        final blankNames = kLabBlankTemplates
            .map((t) => labTemplateNameKey(t.name))
            .toSet();
        for (final t in kLabPriceTemplates) {
          expect(blankNames, isNot(contains(labTemplateNameKey(t.name))));
        }
      },
    );

    test(
      'строка с бланка — с нормой бланка; новая — без нормы и подсказки',
      () {
        final alt = _type('P_ALT').components.single;
        expect(alt.printLabel, 'до 31 МЕ/л');
        final fe = _type('P_FE').components.single;
        expect(fe.printLabel, isNull);
        expect(fe.refs, isEmpty);
        expect(fe.paperLabel, isNull);
      },
    );

    test('черновики «Лабораторного процесса» по-прежнему без норм', () {
      for (final t in kLabBlankTemplates) {
        for (final c in t.toType().components) {
          expect(c.printLabel, isNull);
          expect(c.refs, isEmpty);
        }
      }
    });
  });
}
