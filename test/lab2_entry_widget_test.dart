// Фаза 2 «Ибн Сина», группа E: сценарий 8 владельца — ввод результатов всех
// видов значений — на настоящем поле ввода панели ([PanelResultField]).
//
// До фазы 2 внутри панели принимались только числа: из двадцати строк
// бланка мочи шестнадцать внести было нельзя, а результат прибора «<0,10»
// — никак. Здесь бланк мочи вносится целиком, вычисляемый показатель
// пересчитывается и говорит «не вычислено», а не 0, норма с бумаги не
// появляется на экране ни в каком состоянии, и без утверждённой версии
// экран пишет «референсные значения не утверждены». Клиника без модуля
// видит прежнее поле.

import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/presentation/panel_result_field.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

LabBlankTemplate _tpl(String code) =>
    kLabBlankTemplates.firstWhere((t) => t.code == code);

/// Все тексты на экране (Text и подсказки полей) — для поиска нормы с бумаги.
List<String> _allScreenText(WidgetTester tester) {
  final out = <String>[];
  for (final e in find.byType(Text).evaluate()) {
    final w = e.widget as Text;
    out.add(w.data ?? w.textSpan?.toPlainText() ?? '');
  }
  for (final e in find.byType(RichText).evaluate()) {
    out.add((e.widget as RichText).text.toPlainText());
  }
  for (final e in find.byType(EditableText).evaluate()) {
    out.add((e.widget as EditableText).controller.text);
  }
  return out;
}

Future<void> _pump(
  WidgetTester tester, {
  required AnalysisType type,
  required LabNorms norms,
  String? sex,
  int? age = 40,
  List<AnalysisValue> initial = const <AnalysisValue>[],
  required List<List<AnalysisValue>> emitted,
}) async {
  tester.view.physicalSize = const Size(1400, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PanelResultField(
            type: type,
            norms: norms,
            patientSex: sex,
            age: age,
            initial: initial,
            showFibrosisIndexes: false,
            onChanged: emitted.add,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pick(WidgetTester tester, String code, String answer) async {
  await tester.tap(find.byKey(ValueKey('opt_$code')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(answer).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('сценарий 8: бланк мочи вносится целиком — все 20 строк', (
    tester,
  ) async {
    final tpl = _tpl('URINE');
    const norms = LabNorms.notApproved();
    final type = labEntryType(tpl.toType(), norms);
    expect(type.components, hasLength(20));
    final emitted = <List<AnalysisValue>>[];
    await _pump(tester, type: type, norms: norms, emitted: emitted);

    // Без утверждённой версии — словами, над бланком.
    expect(
      find.textContaining('Референсные значения не утверждены'),
      findsOneWidget,
    );

    for (final c in type.components) {
      switch (labInputKindOf(c)) {
        case LabInputKind.options:
          await _pick(tester, c.code, c.answerOptions.last);
        case LabInputKind.text:
          await tester.enterText(
            find.byKey(ValueKey('text_${c.code}')),
            '2–3 в п/з',
          );
        case LabInputKind.number:
          if (c.options.isNotEmpty) {
            // Белок и глюкоза мочи: словом вместо числа.
            await tester.tap(find.byKey(ValueKey('word_${c.code}')));
            await tester.pumpAndSettle();
            await tester.tap(find.text(c.options.first).last);
            await tester.pumpAndSettle();
          } else {
            await tester.enterText(
              find.byKey(ValueKey('num_${c.code}')),
              '1,015',
            );
          }
        case LabInputKind.calculated:
        case null:
          fail('в бланке мочи нет строки ${c.code} такого вида');
      }
      await tester.pump();
    }

    final values = emitted.last;
    final filled = values.where((v) => v.hasValue).toList();
    expect(filled, hasLength(20), reason: 'каждая из 20 строк внесена');
    // Ни одной нормы и ни одного флага — версия не утверждена.
    for (final v in filled) {
      expect(v.flag, isNull, reason: v.code);
      expect(v.refLabel, isNull, reason: v.code);
    }
    expect(valueByCode(values, 'U_PRO')!.text, 'отсутствует');
    expect(valueByCode(values, 'U_PRO')!.value, isNull);
    expect(valueByCode(values, 'U_SG')!.value, 1.015);
    expect(valueByCode(values, 'U_KET')!.text, '+++');
    expect(valueByCode(values, 'U_COLOR')!.text, '2–3 в п/з');

    // Норма с бумаги не видна нигде на экране.
    final screen = _allScreenText(tester).join('\n');
    for (final c in tpl.toType().components) {
      expect(screen, isNot(contains(c.paperLabel!)), reason: c.code);
    }
    for (final r in tpl.rows.where((r) => r.printedNorm.length >= 3)) {
      expect(screen, isNot(contains(r.printedNorm)), reason: r.code);
    }
  });

  testWidgets(
    'черновик с нормами: на экране ввода их нет, пока не утверждены',
    (tester) async {
      // Специалист завёл нормы в черновике, но не утвердил. Экран их не
      // показывает и по ним не оценивает.
      final draft = _tpl('RENAL').toType();
      final withDraftNorms = draft.copyWith(
        components: [
          for (final c in draft.components)
            c.copyWith(
              refs: const [RefRule(low: 1, high: 2)],
              printLabel: 'ЧЕРНОВАЯ НОРМА',
            ),
        ],
      );
      const norms = LabNorms.notApproved();
      final emitted = <List<AnalysisValue>>[];
      await _pump(
        tester,
        type: labEntryType(withDraftNorms, norms),
        norms: norms,
        sex: kSexMale,
        emitted: emitted,
      );
      await tester.enterText(find.byKey(const ValueKey('num_CREA')), '500');
      await tester.pump();
      expect(find.textContaining('ЧЕРНОВАЯ НОРМА'), findsNothing);
      expect(find.textContaining('норма 1'), findsNothing);
      expect(find.text('выше нормы'), findsNothing);
      expect(valueByCode(emitted.last, 'CREA')!.flag, isNull);
      final screen = _allScreenText(tester).join('\n');
      for (final c in draft.components) {
        expect(screen, isNot(contains(c.paperLabel!)), reason: c.code);
      }
    },
  );

  testWidgets('строка не берёт норму показателя мимо снимка версии', (
    tester,
  ) async {
    // Вторая линия защиты: даже если бланк с черновыми нормами попадёт в
    // поле НЕ через labEntryType, строка показывает только норму из
    // снимка значения — а без утверждённой версии её нет.
    final draft = _tpl('HUMA_FIA').toType();
    final leaky = draft.copyWith(
      components: [
        for (final c in draft.components)
          c.copyWith(
            refs: const [RefRule(low: 1, high: 2)],
            printLabel: 'ЧЕРНОВАЯ НОРМА',
            normalOptions: const ['да'],
          ),
      ],
    );
    final emitted = <List<AnalysisValue>>[];
    await _pump(
      tester,
      type: leaky,
      norms: const LabNorms.notApproved(),
      sex: kSexMale,
      emitted: emitted,
    );
    await tester.enterText(find.byKey(const ValueKey('num_CRP')), '50');
    await tester.pump();
    expect(find.textContaining('ЧЕРНОВАЯ НОРМА'), findsNothing);
    expect(find.textContaining('1–2'), findsNothing);
    expect(find.text('выше нормы'), findsNothing);
    final screen = _allScreenText(tester).join('\n');
    for (final c in leaky.components) {
      expect(screen, isNot(contains(c.paperLabel!)), reason: c.code);
    }
  });

  testWidgets('утверждённая версия: число, «<», вычисляемое, «+/−», пол', (
    tester,
  ) async {
    final draft = _tpl('LIVER_TEST').toType();
    // «Утверждённая» версия теста: числовые нормы у билирубинов и АСТ по
    // полу, нормальный ответ у формоловой пробы. Непрямой — вычисляемый.
    final approvedDraft = draft.copyWith(
      components: [
        for (final c in draft.components)
          switch (c.code) {
            'TBIL' => c.copyWith(refs: const [RefRule(low: 3, high: 17)]),
            'IBIL' => c.copyWith(
              valueType: kValueCalculated,
              formula: 'TBIL - DBIL',
              refs: const [RefRule(high: 13)],
            ),
            'AST' => c.copyWith(
              refs: const [
                RefRule(sex: kSexMale, high: 40),
                RefRule(sex: kSexFemale, high: 32),
              ],
            ),
            'FORMOL' => c.copyWith(normalOptions: const ['отрицательно']),
            _ => c,
          },
      ],
    );
    final snapshot = AnalysisType.fromMap(<String, dynamic>{
      ...draftSnapshotMap(approvedDraft),
      'id': 'liver',
    });
    final norms = LabNorms.approved(snapshot, 2);
    final type = labEntryType(approvedDraft, norms);
    final emitted = <List<AnalysisValue>>[];
    await _pump(tester, type: type, norms: norms, sex: null, emitted: emitted);

    expect(find.textContaining('утверждённая версия 2'), findsOneWidget);
    // Пол не указан, а у АСТ нормы по полу — предупреждение словами.
    expect(find.textContaining('пол не указан'), findsWidgets);

    // Вычисляемое до ввода — «не вычислено», а не 0.
    expect(find.byKey(const ValueKey('calc_IBIL')), findsOneWidget);
    expect(
      (tester.widget(find.byKey(const ValueKey('calc_IBIL'))) as Text).data,
      startsWith('не вычислено'),
    );

    await tester.enterText(find.byKey(const ValueKey('num_TBIL')), '20');
    await tester.pump();
    expect(
      (tester.widget(find.byKey(const ValueKey('calc_IBIL'))) as Text).data,
      'не вычислено: нет DBIL',
    );
    await tester.enterText(find.byKey(const ValueKey('num_DBIL')), '5');
    await tester.pump();
    expect(
      (tester.widget(find.byKey(const ValueKey('calc_IBIL'))) as Text).data,
      '15 мкмоль/л',
    );
    var values = emitted.last;
    expect(valueByCode(values, 'IBIL')!.value, 15);
    expect(valueByCode(values, 'IBIL')!.flag, kFlagHigh);
    expect(valueByCode(values, 'TBIL')!.flag, kFlagHigh);
    expect(find.text('выше нормы'), findsWidgets);

    // Предел прибора: «<» и число.
    await tester.tap(find.byKey(const ValueKey('qual_DBIL')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('<').last);
    await tester.pumpAndSettle();
    values = emitted.last;
    expect(valueByCode(values, 'DBIL')!.qualifier, '<');
    // Предел прибора в формулу не идёт — непрямой снова не вычислен.
    expect(valueByCode(values, 'IBIL')!.hasValue, isFalse);

    // АСТ без пола — «оценка невозможна», а не флаг.
    await tester.enterText(find.byKey(const ValueKey('num_AST')), '45');
    await tester.pump();
    values = emitted.last;
    expect(valueByCode(values, 'AST')!.flag, isNull);
    expect(valueByCode(values, 'AST')!.flagNote, kFlagNoteSexUnknown);
    expect(find.text(kFlagNoteSexUnknown), findsOneWidget);

    // «+/−»: выбор и флаг по нормальному ответу версии.
    await _pick(tester, 'FORMOL', 'положительно');
    values = emitted.last;
    expect(valueByCode(values, 'FORMOL')!.flag, kFlagAbnormalOption);
    expect(find.text('вне нормы'), findsOneWidget);

    // Норма с бумаги — нигде.
    final screen = _allScreenText(tester).join('\n');
    for (final c in draft.components) {
      expect(screen, isNot(contains(c.paperLabel!)), reason: c.code);
    }
  });

  testWidgets('правка черновика: поле заполнено сохранённым и молчит', (
    tester,
  ) async {
    final draft = _tpl('HUMA_FIA').toType();
    const norms = LabNorms.notApproved();
    final type = labEntryType(draft, norms);
    final emitted = <List<AnalysisValue>>[];
    await _pump(
      tester,
      type: type,
      norms: norms,
      initial: const [
        AnalysisValue(
          code: 'TROP',
          name: 'Тропонин',
          value: 0.1,
          qualifier: '<',
        ),
        AnalysisValue(code: 'CRP', name: 'СРБ', value: 0.125),
      ],
      emitted: emitted,
    );
    // Значения на месте и не округлены по «знакам после запятой».
    expect(find.text('0.1'), findsOneWidget);
    expect(find.text('0.125'), findsOneWidget);
    // Правка без изменений ничего не отдаёт наружу — сохранённое не
    // переоценивается.
    expect(emitted, isEmpty);
    await tester.enterText(find.byKey(const ValueKey('num_CRP')), '4');
    await tester.pump();
    final v = emitted.last;
    expect(valueByCode(v, 'TROP')!.qualifier, '<');
    expect(valueByCode(v, 'TROP')!.value, 0.1);
    expect(valueByCode(v, 'CRP')!.value, 4);
  });

  testWidgets('клиника без модуля: прежнее поле ОАК — нормы справочника', (
    tester,
  ) async {
    const type = AnalysisType(
      id: 'cbc',
      name: 'ОАК',
      resultType: kResultPanel,
      components: kCbcComponents,
    );
    final emitted = <List<AnalysisValue>>[];
    await _pump(
      tester,
      type: type,
      norms: const LabNorms.legacy(),
      sex: kSexFemale,
      emitted: emitted,
    );
    // Ни квалификатора, ни плашки «не утверждены» — прежний вид.
    expect(find.byKey(const ValueKey('qual_HGB')), findsNothing);
    expect(find.textContaining('не утверждены'), findsNothing);
    final hgb = kCbcComponents.firstWhere((c) => c.code == 'HGB');
    final rule = hgb.ruleFor(patientSex: kSexFemale, age: 40)!;
    expect(find.text('норма ${rule.rangeLabel}'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '100');
    await tester.pump();
    final v = valueByCode(emitted.last, kCbcComponents.first.code)!;
    expect(
      v.toMap(),
      AnalysisValue.measure(
        kCbcComponents.first,
        value: 100,
        patientSex: kSexFemale,
        age: 40,
      ).toMap(),
    );
  });
}
