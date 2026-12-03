// Фаза 2 «Ибн Сина», группа E: печать результата (L6) и то, что норма с
// бумажного бланка (`paper_label`) не попадает ни на один документ.
//
// Результат без утверждённой версии норм в клинике с «Лабораторным
// процессом» печатается ТОЛЬКО внутренним черновиком: водяной знак
// «ЧЕРНОВИК: единицы и нормы не утверждены», без номера бланка, без норм и
// отклонений. Иначе пациент получил бы цифровой бланк с единицами,
// переписанными с бумаги, где они заведомо неверны (HUMA FIA). С
// утверждённой версией и в клинике без модуля — печать как раньше.

import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analyses/presentation/analysis_pdf.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

const _brand = PdfBrand(title: 'Лаборатория', subtitle: 'Тест');

pw.Font _font() {
  final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
  return pw.Font.ttf(ByteData.view(bytes.buffer));
}

/// Все напечатанные на бумаге нормы шести бланков — то, чего не должно
/// быть ни на одном документе.
final List<String> _paperLabels = <String>[
  for (final t in kLabBlankTemplates)
    for (final c in t.toType().components)
      if ((c.paperLabel ?? '').isNotEmpty) c.paperLabel!,
];

/// Напечатанная норма каждой строки без обрамления «На бланке: …» — сама
/// цифра с бумаги («5-10», «<550,00»).
final List<String> _printedNorms = <String>[
  for (final t in kLabBlankTemplates)
    for (final r in t.rows)
      if (r.printedNorm.trim().length >= 3) r.printedNorm.trim(),
];

/// Запись по бланку [t] со значениями во всех строках.
AnalysisRecord _recordFor(
  AnalysisType draft, {
  required LabNorms norms,
  int? templateVersion,
}) {
  final entry = labEntryType(draft, norms);
  final inputs = <String, LabInput>{
    for (final c in entry.components)
      c.code: switch (labInputKindOf(c)) {
        LabInputKind.options => LabInput(text: c.answerOptions.first),
        LabInputKind.text => const LabInput(text: 'единичные'),
        _ => const LabInput(number: 7),
      },
  };
  final values = measureLabValues(
    entry.components,
    inputs,
    norms: norms,
    patientSex: kSexMale,
    age: 40,
  ).where((v) => v.hasValue).toList();
  return AnalysisRecord.fromJson(<String, dynamic>{
    'id': 'r',
    'full_name': 'Тестов Тест',
    'birth_year': 1986,
    'analysis_type': draft.name,
    'analysis_type_id': 'id_${draft.code}',
    'template_version': templateVersion,
    'results': [for (final v in values) v.toMap()],
    'date': '2026-12-04',
  });
}

/// Черновик бланка с НОРМАМИ, внесёнными специалистом, — для «утверждённой
/// версии» в тесте: правило на каждой строке и печатная норма.
AnalysisType _withApprovedNorms(AnalysisType t) => t.copyWith(
  components: [
    for (final c in t.components)
      c.copyWith(
        refs: const [RefRule(low: 1, high: 5)],
        printLabel: 'утв. 1–5',
      ),
  ],
);

AnalysisType _snapshotOf(AnalysisType draft) => AnalysisType.fromMap(
  <String, dynamic>{...draftSnapshotMap(draft), 'id': 'v'},
);

Future<List<String>> _buildQuietly(AnalysisPdfContent c) async {
  final printed = <String>[];
  await runZoned(
    () => buildAnalysisPdf(
      c,
      brand: _brand,
      font: _font(),
      printedDateLabel: '04.12.2026',
    ),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => printed.add(line),
    ),
  );
  return printed;
}

void main() {
  test('у шести бланков есть нормы с бумаги — проверке есть что ловить', () {
    expect(kLabBlankTemplates, hasLength(6));
    expect(_paperLabels.length, greaterThan(30));
  });

  group('Черновик: нормы не утверждены', () {
    for (final t in kLabBlankTemplates) {
      test(
        '«${t.name}»: знак, без номера, без норм, без бумажной нормы',
        () async {
          final draft = t.toType();
          final r = _recordFor(draft, norms: const LabNorms.notApproved());
          expect(r.normsNotApproved, isTrue);
          expect(analysisPrintsAsDraft(r, labWorkflow: true), isTrue);
          final c = analysisPdfContent(
            r,
            draft,
            labWorkflow: true,
            documentNumber: 'А-0001',
          );
          expect(c.draft, isTrue);
          expect(c.documentNumber, isNull, reason: 'черновик номера не несёт');
          final all = c.allText.join('\n');
          expect(all, contains(kAnalysisDraftWatermark));
          expect(all, isNot(contains('А-0001')));
          expect(c.allText, isNot(contains('Норма')));
          expect(c.allText, isNot(contains('Отклонение')));
          for (final p in _paperLabels) {
            expect(all, isNot(contains(p)), reason: p);
          }
          for (final n in _printedNorms) {
            expect(all, isNot(contains(n)), reason: n);
          }
          // Вёрстка собирается и не жалуется на шрифт без кириллицы.
          final warnings = await _buildQuietly(c);
          expect(warnings.where((w) => w.contains('Unicode')), isEmpty);
        },
      );
    }

    test(
      'запись из клиники с модулем — черновик и после выключения модуля',
      () {
        final r = _recordFor(
          kLabBlankTemplates.first.toType(),
          norms: const LabNorms.notApproved(),
        );
        expect(analysisPrintsAsDraft(r, labWorkflow: false), isTrue);
      },
    );

    test('ячейка журнала у черновика говорит «не утверждены»', () {
      final r = _recordFor(
        kLabBlankTemplates.first.toType(),
        norms: const LabNorms.notApproved(),
      );
      expect(
        journalResultCell(r, null, labWorkflow: true),
        contains('референсные значения не утверждены'),
      );
    });
  });

  group('Утверждённая версия — печать как раньше, по снимку', () {
    for (final t in kLabBlankTemplates) {
      test(
        '«${t.name}»: нормы версии, номер, ни одной бумажной нормы',
        () async {
          final draft = _withApprovedNorms(t.toType());
          final norms = LabNorms.approved(_snapshotOf(draft), 3);
          final r = _recordFor(draft, norms: norms, templateVersion: 3);
          expect(analysisPrintsAsDraft(r, labWorkflow: true), isFalse);
          final c = analysisPdfContent(
            r,
            draft,
            labWorkflow: true,
            documentNumber: 'А-0002',
          );
          expect(c.draft, isFalse);
          expect(c.documentNumber, 'А-0002');
          final all = c.allText.join('\n');
          expect(all, isNot(contains(kAnalysisDraftWatermark)));
          expect(c.allText, contains('Норма'));
          // Число со строки — оценено по норме версии (7 при 1–5 — выше).
          if (r.results.any((v) => v.value != null)) {
            expect(all, contains('утв. 1–5'));
            expect(all, contains('выше нормы'));
          }
          for (final p in _paperLabels) {
            expect(all, isNot(contains(p)), reason: p);
          }
          final warnings = await _buildQuietly(c);
          expect(warnings.where((w) => w.contains('Unicode')), isEmpty);
        },
      );
    }
  });

  group('Клиника без модуля — бланк как раньше', () {
    test('панель: норма и отклонение из снимка, номер, без знака', () {
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'r',
        'full_name': 'Иванов Иван',
        'birth_year': 1970,
        'phone': '+996700000000',
        'analysis_type': 'ОАК',
        'results': <Map<String, dynamic>>[
          <String, dynamic>{
            'code': 'HGB',
            'name': 'Гемоглобин',
            'value': 100,
            'unit': 'г/л',
            'flag': 'low',
            'ref': '130–170',
          },
          <String, dynamic>{'code': 'PLT', 'name': 'Тромбоциты', 'value': 200},
        ],
        'date': '2026-11-30',
      });
      final c = analysisPdfContent(
        r,
        null,
        labWorkflow: false,
        documentNumber: 'Б-7',
      );
      expect(c.draft, isFalse);
      expect(c.documentNumber, 'Б-7');
      expect(c.fileName, 'Анализ_ОАК_Иванов_Иван');
      expect(c.patientRows.map((e) => '${e.label} ${e.value}'), [
        'Пациент (ФИО): Иванов Иван',
        'Год рождения: 1970',
        'Телефон: +996700000000',
      ]);
      expect(c.analysisRows.map((e) => '${e.label} ${e.value}'), [
        'Вид анализа: ОАК',
        'Дата анализа: 30.11.2026',
      ]);
      expect(c.panel.map((p) => [p.name, p.result, p.norm, p.flag]), [
        ['Гемоглобин', '100 г/л', '130–170', 'ниже нормы'],
        ['Тромбоциты', '200', '—', '—'],
      ]);
      expect(c.notes, isEmpty);
      expect(c.allText.join(), isNot(contains('ЧЕРНОВИК')));
    });

    test('одиночный: результат, норма и заключение по справочнику', () {
      const alt = AnalysisType(
        id: 'alt',
        name: 'АЛТ',
        resultType: kResultQuantitative,
        unit: 'Ед/л',
        refLow: 0,
        refHigh: 40,
      );
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'r',
        'full_name': 'И',
        'birth_year': 1970,
        'analysis_type': 'АЛТ',
        'result': '55',
        'date': '2026-11-30',
      });
      final c = analysisPdfContent(r, alt, labWorkflow: false);
      expect(c.resultRows.map((e) => '${e.label} ${e.value} ${e.strong}'), [
        'Результат: 55 Ед/л true',
        'Референс (норма): 0–40 Ед/л false',
        'Заключение: выше нормы true',
      ]);
      expect(c.notes, isEmpty);
    });

    test('без результата — «ожидается», как раньше', () {
      final r = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'r',
        'full_name': 'И',
        'birth_year': 1970,
        'analysis_type': 'АЛТ',
        'date': '2026-11-30',
      });
      final c = analysisPdfContent(r, null, labWorkflow: false);
      expect(c.resultRows.single.value, 'ожидается');
    });
  });

  test('одиночный в клинике с модулем без версии — без нормы справочника', () {
    const alt = AnalysisType(
      id: 'alt',
      name: 'АЛТ',
      resultType: kResultQuantitative,
      unit: 'Ед/л',
      refHigh: 40,
    );
    final value = measureLabValue(
      singleLabComponent(alt),
      const LabInput(number: 55),
      norms: const LabNorms.notApproved(),
    );
    final r = AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r',
      'full_name': 'И',
      'birth_year': 1970,
      'analysis_type': 'АЛТ',
      'analysis_type_id': 'alt',
      'result': labResultString(value),
      'result_value': value.toMap(),
      'template_version': null,
      'date': '2026-11-30',
    });
    final c = analysisPdfContent(r, alt, labWorkflow: true);
    expect(c.draft, isTrue);
    final all = c.allText.join('\n');
    expect(all, contains('55 Ед/л'));
    expect(all, isNot(contains('40')));
    expect(all, isNot(contains('выше нормы')));
  });

  test('квалификатор печатается перед числом: «<0.1»', () {
    const v = AnalysisValue(
      code: 'TROP',
      name: 'Тропонин',
      value: 0.1,
      qualifier: kQualifierLess,
    );
    expect(v.display, '<0.1');
  });
}
