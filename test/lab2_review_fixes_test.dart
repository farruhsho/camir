// Фаза 2 «Ибн Сина»: исправления по перекрёстной проверке (линза
// «медицинская честность»). Каждый тест краснел на коде до исправления.
//
// Общее правило фазы: норма и флаг на экране и на документе пациента — ТОЛЬКО
// из утверждённой версии норм. Здесь закреплены четыре места, где это
// правило нарушалось: флаг «норма» без утверждённой нормы, график динамики,
// журнал без причины «оценка невозможна» и бланк ввода, пока не известно,
// лаборатория ли это.

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_result_view.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:cadmir/features/analyses/presentation/analysis_pdf.dart';
import 'package:cadmir/features/analyses/presentation/panel_result_field.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_refs/domain/lab_refs_approval.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Креатинин, у которого утверждена ТОЛЬКО критическая граница: нормального
/// диапазона специалист не утверждал (редактор такое правило принимает).
const _creaCriticalOnly = AnalysisComponent(
  code: 'CREA',
  name: 'Креатинин',
  unit: 'мкмоль/л',
  refs: <RefRule>[RefRule(criticalHigh: 500)],
);

/// Калий с одной нижней критической границей.
const _kCriticalLowOnly = AnalysisComponent(
  code: 'K',
  name: 'Калий',
  unit: 'ммоль/л',
  refs: <RefRule>[RefRule(criticalLow: 2.5)],
);

/// Креатинин с нормой и критической границей — так, как было и раньше.
const _creaWithRange = AnalysisComponent(
  code: 'CREA',
  name: 'Креатинин',
  unit: 'мкмоль/л',
  refs: <RefRule>[RefRule(low: 44, high: 80, criticalHigh: 500)],
);

AnalysisType _renal(List<AnalysisComponent> comps) => AnalysisType(
  id: 'renal',
  name: 'Почечные тесты',
  resultType: kResultPanel,
  components: comps,
);

AnalysisRecord _rec(Map<String, dynamic> extra) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r1',
      'patient_id': 'p1',
      'full_name': 'Тестов Тест',
      'birth_year': 1970,
      'analysis_type': 'Почечные тесты',
      'date': '2026-12-04',
      ...extra,
    });

/// Панель лаборатории с ключом версии [version] (`null` — ключа нет: запись
/// внесена до включения модуля или старой вкладкой) и сохранённым флагом.
AnalysisRecord _flaggedPanel(
  String date,
  num value, {
  bool tracked = false,
  int? version,
  String flag = kFlagHigh,
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': 'r$date',
  'patient_id': 'p1',
  'full_name': 'Тестов Тест',
  'birth_year': 1970,
  'analysis_type': 'Почечные тесты',
  'date': date,
  if (tracked) 'analysis_type_id': 'renal',
  if (tracked) 'template_version': version,
  'results': <Map<String, dynamic>>[
    <String, dynamic>{
      'code': 'CREA',
      'name': 'Креатинин',
      'value': value,
      'unit': 'мкмоль/л',
      'flag': flag,
      'ref': '44–80',
    },
  ],
});

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _lab = AuthUser(
  id: 'u1',
  email: 'lab@c.kg',
  fullName: 'Лаборант',
  permissions: <String>['analyses.read', 'analyses.write'],
);

/// Почечная панель черновика С НОРМАМИ, вписанными специалистом до
/// утверждения: ни одна из них не должна появиться на экране лаборатории.
const _renalDraft = AnalysisType(
  id: 'renal',
  name: 'Почечные тесты',
  resultType: kResultPanel,
  components: <AnalysisComponent>[
    AnalysisComponent(
      code: 'CREA',
      name: 'Креатинин',
      unit: 'мкмоль/л',
      refs: <RefRule>[RefRule(low: 44, high: 80)],
    ),
  ],
);

/// Экран «Анализы» без Firebase: справочник, журнал и ворота модуля —
/// подменой провайдеров.
Widget _screen({
  required LabWorkflowState state,
  List<AnalysisType> types = const <AnalysisType>[],
  List<AnalysisRecord> records = const <AnalysisRecord>[],
}) => ProviderScope(
  // Новый ключ — новая область: иначе повторный pumpWidget оставил бы
  // справочник и журнал прежнего вызова.
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_lab)),
    labWorkflowStateProvider.overrideWithValue(state),
    labWorkflowOnProvider.overrideWithValue(state == LabWorkflowState.on),
    activeAnalysisTypesProvider.overrideWith((ref) async => types),
    analysisTypesProvider.overrideWith((ref) async => types),
    analysesListProvider.overrideWith(
      (ref) async => AnalysisRecordList(records),
    ),
    pdfBrandProvider.overrideWithValue(
      const PdfBrand(title: 'Ибн Сина', subtitle: 'Лаборатория'),
    ),
  ],
  child: const MaterialApp(home: AnalysesScreen()),
);

Future<void> _pickType(WidgetTester tester, String name) async {
  await tester.tap(find.byType(DropdownButtonFormField<String>).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(name).last);
  await tester.pumpAndSettle();
}

void main() {
  // ── 1. «норма» без утверждённой нормы ──────────────────────────────────
  //
  // Было: у правила с одной критической границей RefRule.classify отвечал
  // «норма» на любое число ниже неё, и номерной бланк пациента печатал
  // «норма» в колонке «Отклонение» — хотя нормального диапазона никто не
  // утверждал, а экран утверждения обещал «флаг ставиться не будет».
  group('Правило только с критической границей', () {
    final norms = LabNorms.approved(_renal(const [_creaCriticalOnly]), 1);

    test('число ниже границы — не «норма», а «не оценивается» словами', () {
      final v = measureLabValue(
        _creaCriticalOnly,
        const LabInput(number: 300),
        norms: norms,
        age: 50,
      );
      expect(v.flag, isNull);
      expect(v.flagLabel, isEmpty);
      expect(v.flagNote, kFlagNoteNoNumericNorm);
    });

    test('за границей — критический флаг (он утверждён)', () {
      final v = measureLabValue(
        _creaCriticalOnly,
        const LabInput(number: 600),
        norms: norms,
        age: 50,
      );
      expect(v.flag, kFlagCriticalHigh);
      expect(v.flagNote, isNull);
      final low = measureLabValue(
        _kCriticalLowOnly,
        const LabInput(number: 2),
        norms: norms,
      );
      expect(low.flag, kFlagCriticalLow);
      final mid = measureLabValue(
        _kCriticalLowOnly,
        const LabInput(number: 4),
        norms: norms,
      );
      expect(mid.flag, isNull);
      expect(mid.flagNote, kFlagNoteNoNumericNorm);
    });

    test('предел прибора: «<5» — не «норма»; «>600» — критическое', () {
      final less = measureLabValue(
        _creaCriticalOnly,
        const LabInput(number: 5, qualifier: kQualifierLess),
        norms: norms,
      );
      expect(less.flag, isNull);
      expect(less.flagNote, kFlagNoteNoNumericNorm);
      final more = measureLabValue(
        _creaCriticalOnly,
        const LabInput(number: 600, qualifier: kQualifierGreater),
        norms: norms,
      );
      expect(more.flag, kFlagCriticalHigh);
      // Сама функция предела: «норма» — только при утверждённой границе нормы.
      expect(
        qualifiedFlag(const RefRule(criticalHigh: 500), kQualifierLess, 5),
        isNull,
      );
      expect(
        qualifiedFlag(const RefRule(criticalLow: 2), kQualifierGreater, 5),
        isNull,
      );
      // С границей нормы — как раньше.
      expect(
        qualifiedFlag(const RefRule(high: 3), kQualifierLess, 2),
        kFlagNormal,
      );
      expect(
        qualifiedFlag(const RefRule(low: 3), kQualifierGreater, 4),
        kFlagNormal,
      );
    });

    test(
      'правило с нормой и критической границей — оценивается как раньше',
      () {
        final n = LabNorms.approved(_renal(const [_creaWithRange]), 1);
        String? flag(num x) =>
            measureLabValue(_creaWithRange, LabInput(number: x), norms: n).flag;
        expect(flag(60), kFlagNormal);
        expect(flag(90), kFlagHigh);
        expect(flag(30), kFlagLow);
        expect(flag(600), kFlagCriticalHigh);
      },
    );

    test('номерной бланк: в «Отклонение» нет «норма», есть причина', () {
      final v = measureLabValue(
        _creaCriticalOnly,
        const LabInput(number: 300),
        norms: norms,
      );
      final r = _rec(<String, dynamic>{
        'analysis_type_id': 'renal',
        'template_version': 1,
        'results': <Map<String, dynamic>>[v.toMap()],
      });
      final pdf = analysisPdfContent(r, null, labWorkflow: true);
      expect(pdf.draft, isFalse);
      expect(pdf.panel.single.flag, kFlagNoteNoNumericNorm);
      expect(pdf.allText, isNot(contains('норма')));
    });

    test('экран утверждения говорит ровно то, что будет на бланке', () {
      final t = _renal(const [_creaCriticalOnly]);
      final row = approvalRows(t).single;
      expect(row.hasFlaggableNorm, isFalse);
      expect(row.hasCriticalOnlyRule, isTrue);
      final w = approvalWarnings(t);
      // Критический флаг ставиться БУДЕТ — «флага не будет» было бы неправдой.
      expect(w.where((x) => x.contains('нет нормы')), isEmpty);
      expect(w, contains(criticalOnlyWarning(1)));
      // Норма с критической границей — без этого предупреждения.
      expect(
        approvalWarnings(_renal(const [_creaWithRange])),
        isNot(contains(criticalOnlyWarning(1))),
      );
    });
  });

  // ── 3. Журнал: причина «оценка невозможна» едет вместе со значением ─────
  //
  // Было: значение утверждённой версии без флага («пол не указан») уходило
  // в журнал PDF и Excel как «Креатинин 150 мкмоль/л» — от нормального его
  // было не отличить, а журнал читают без экрана.
  group('Журнал: значение без оценки несёт причину', () {
    AnalysisRecord approved(AnalysisValue v) => _rec(<String, dynamic>{
      'analysis_type_id': 'renal',
      'template_version': 1,
      'results': <Map<String, dynamic>>[v.toMap()],
    });

    test('панель: «(оценка невозможна: пол не указан)» у значения', () {
      final r = approved(
        const AnalysisValue(
          code: 'CREA',
          name: 'Креатинин',
          value: 150,
          unit: 'мкмоль/л',
          refLabel: 'М 53–97 / Ж 44–80',
          flagNote: kFlagNoteSexUnknown,
        ),
      );
      expect(
        journalResultCell(r, null, labWorkflow: true),
        'Креатинин 150 мкмоль/л ($kFlagNoteSexUnknown)',
      );
      expect(r.unevaluated, hasLength(1));
    });

    test('одиночный: причина из снимка', () {
      final r = _rec(<String, dynamic>{
        'analysis_type': 'Креатинин',
        'analysis_type_id': 'crea',
        'template_version': 1,
        'result': '150',
        'result_value': const AnalysisValue(
          code: 'crea',
          name: 'Креатинин',
          value: 150,
          unit: 'мкмоль/л',
          flagNote: kFlagNoteSexUnknown,
        ).toMap(),
      });
      expect(
        journalResultCell(r, null, labWorkflow: true),
        '150 мкмоль/л ($kFlagNoteSexUnknown)',
      );
    });

    test('с флагом и без причины — как раньше; «Цадмир» — байт в байт', () {
      final r = approved(
        const AnalysisValue(
          code: 'CREA',
          name: 'Креатинин',
          value: 150,
          unit: 'мкмоль/л',
          flag: kFlagHigh,
          refLabel: '44–80',
        ),
      );
      expect(
        journalResultCell(r, null, labWorkflow: true),
        'Креатинин 150 мкмоль/л (выше нормы)',
      );
      expect(r.unevaluated, isEmpty);
      // Запись «Цадмир»: пол не указан, флага нет, причины в записи нет —
      // строка журнала прежняя.
      final legacy = AnalysisRecord.fromJson(<String, dynamic>{
        'id': 'z',
        'full_name': 'Тестов Тест',
        'birth_year': 1970,
        'analysis_type': 'ОАК (панель)',
        'date': '2026-12-04',
        'results': <Map<String, dynamic>>[
          <String, dynamic>{
            'code': 'HGB',
            'name': 'Гемоглобин',
            'value': 140,
            'unit': 'г/л',
          },
        ],
      });
      expect(
        journalResultCell(legacy, null, labWorkflow: false),
        'Гемоглобин 140 г/л',
      );
      expect(legacy.unevaluated, isEmpty);
    });

    test('без утверждённых норм — прежняя пометка, без второй причины', () {
      final r = _rec(<String, dynamic>{
        'analysis_type_id': 'renal',
        'template_version': null,
        'results': <Map<String, dynamic>>[
          const AnalysisValue(
            code: 'CREA',
            name: 'Креатинин',
            value: 150,
            unit: 'мкмоль/л',
          ).toMap(),
        ],
      });
      expect(
        journalResultCell(r, null, labWorkflow: true),
        'Креатинин 150 мкмоль/л — референсные значения не утверждены',
      );
    });
  });

  // ── 2. График динамики — то же правило, что у журнала и печати ─────────
  //
  // Было: buildTrendSeries брал флаг записи как есть, и «Динамика» в карте
  // пациента писала «Последнее: 160 мкмоль/л · выше нормы» по записи
  // лаборатории без утверждённых норм, которую журнал, печать и сводка
  // карты показывали без флагов.
  group('График динамики: флаги только утверждённых норм', () {
    test('лаборатория: запись без ключа версии — точки без флага', () {
      final s = buildTrendSeries(
        analyses: [
          _flaggedPanel('2026-12-01', 150),
          _flaggedPanel('2026-12-02', 160),
        ],
        fibroscans: const [],
        labWorkflow: true,
      ).single;
      expect(s.points.map((p) => p.value), [150, 160]);
      expect(s.points.map((p) => p.flag), [null, null]);
    });

    test('запись «без утверждённых норм» — без флага в любой клинике', () {
      final s = buildTrendSeries(
        analyses: [
          _flaggedPanel('2026-12-01', 150, tracked: true),
          _flaggedPanel('2026-12-02', 160, tracked: true),
        ],
        fibroscans: const [],
        labWorkflow: false,
      ).single;
      expect(s.points.map((p) => p.flag), [null, null]);
    });

    test('утверждённая версия — флаг остаётся', () {
      final s = buildTrendSeries(
        analyses: [
          _flaggedPanel('2026-12-01', 150, tracked: true, version: 1),
          _flaggedPanel(
            '2026-12-02',
            60,
            tracked: true,
            version: 1,
            flag: kFlagNormal,
          ),
        ],
        fibroscans: const [],
        labWorkflow: true,
      ).single;
      expect(s.points.map((p) => p.flag), [kFlagHigh, kFlagNormal]);
    });

    test('«Цадмир» (без модуля) — флаги как раньше', () {
      final s = buildTrendSeries(
        analyses: [
          _flaggedPanel('2026-12-01', 150),
          _flaggedPanel('2026-12-02', 160),
        ],
        fibroscans: const [],
        labWorkflow: false,
      ).single;
      expect(s.points.map((p) => p.flag), [kFlagHigh, kFlagHigh]);
    });

    test('одиночный со снимком в лаборатории без ключа — без флага', () {
      AnalysisRecord single(String date, bool tracked) =>
          AnalysisRecord.fromJson(<String, dynamic>{
            'id': 's$date',
            'full_name': 'Тестов Тест',
            'birth_year': 1970,
            'analysis_type': 'Креатинин',
            'date': date,
            'result': '160',
            if (tracked) 'template_version': 1,
            'result_value': const AnalysisValue(
              code: 'crea',
              name: 'Креатинин',
              value: 160,
              flag: kFlagHigh,
            ).toMap(),
          });
      final lab = buildTrendSeries(
        analyses: [single('2026-12-01', false), single('2026-12-02', false)],
        fibroscans: const [],
        labWorkflow: true,
      ).single;
      expect(lab.points.map((p) => p.flag), [null, null]);
      final approved = buildTrendSeries(
        analyses: [single('2026-12-01', true), single('2026-12-02', true)],
        fibroscans: const [],
        labWorkflow: true,
      ).single;
      expect(approved.points.map((p) => p.flag), [kFlagHigh, kFlagHigh]);
    });
  });

  // ── 4. Пока неизвестно, лаборатория ли это ─────────────────────────────
  //
  // Было: экран ввода, список видов и печать спрашивали закрытый при
  // неизвестности labWorkflowOnProvider («не лаборатория»). У «Ибн Сина» в
  // первые секунды (и навсегда при сбое потока документа клиники) экран
  // показывал прежний бланк с нормами ЧЕРНОВИКА и живыми «выше нормы»,
  // запасной гепатологический список, а печать выдала бы номерной бланк с
  // флагами по черновым нормам.
  group('Ворота неизвестны: ни черновых норм, ни номерного бланка', () {
    test('печать и выгрузка: запись без ключа — нельзя; с ключом — можно', () {
      final keyless = _flaggedPanel('2026-12-01', 150);
      final tracked = _flaggedPanel('2026-12-02', 150, tracked: true);
      final approved = _flaggedPanel(
        '2026-12-03',
        150,
        tracked: true,
        version: 1,
      );
      expect(
        labWorkflowForRecords([keyless], LabWorkflowState.unknown),
        isNull,
      );
      expect(
        labWorkflowForRecords([tracked, keyless], LabWorkflowState.unknown),
        isNull,
      );
      expect(
        labWorkflowForRecords([tracked, approved], LabWorkflowState.unknown),
        isTrue,
      );
      expect(labWorkflowForRecords([keyless], LabWorkflowState.on), isTrue);
      expect(labWorkflowForRecords([keyless], LabWorkflowState.off), isFalse);
      expect(
        labWorkflowForRecords(const <AnalysisRecord>[], LabWorkflowState.off),
        isFalse,
      );
      // Довод «запись с ключом решает сама»: её бланк одинаков при любом
      // ответе ворот — иначе печатать её при неизвестности было бы нельзя.
      for (final r in [tracked, approved]) {
        final a = analysisPdfContent(r, null, labWorkflow: true);
        final b = analysisPdfContent(r, null, labWorkflow: false);
        expect(a.draft, b.draft);
        expect(a.allText, b.allText);
        expect(
          journalResultCell(r, null, labWorkflow: true),
          journalResultCell(r, null, labWorkflow: false),
        );
      }
    });

    testWidgets('ввод: ни бланка с черновыми нормами, ни чужого списка', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // Пустой справочник: не «не заполнен» и не гепатологический список.
      await tester.pumpWidget(_screen(state: LabWorkflowState.unknown));
      await tester.pumpAndSettle();
      expect(find.text(kLabWorkflowLoadingText), findsWidgets);
      expect(find.text(kLabCatalogEmptyText), findsNothing);
      expect(find.text('Вид анализа'), findsNothing);

      // Справочник с черновыми нормами: вид выбрать можно, бланка нет.
      await tester.pumpWidget(
        _screen(state: LabWorkflowState.unknown, types: const [_renalDraft]),
      );
      await tester.pumpAndSettle();
      await _pickType(tester, 'Почечные тесты');
      expect(find.byType(PanelResultField), findsNothing);
      expect(find.textContaining('44–80'), findsNothing);
      expect(
        find.byKey(const ValueKey('lab_workflow_loading')),
        findsOneWidget,
      );
      // И сохранить нельзя — словами (держалось и раньше; закреплено здесь).
      await tester.enterText(
        find.widgetWithText(TextFormField, 'ФИО пациента'),
        'Тестов Тест',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Год рождения'),
        '1970',
      );
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text(kLabWorkflowUnknownSaveText), findsOneWidget);
    });

    testWidgets('«Цадмир» (модуль выключен) — прежний бланк и список', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _screen(state: LabWorkflowState.off, types: const [_renalDraft]),
      );
      await tester.pumpAndSettle();
      await _pickType(tester, 'Почечные тесты');
      expect(find.byType(PanelResultField), findsOneWidget);
      expect(find.text(kLabWorkflowLoadingText), findsNothing);

      // Пустой справочник — прежний запасной список.
      await tester.pumpWidget(_screen(state: LabWorkflowState.off));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      expect(find.text(kAnalysisTypes.first), findsWidgets);
    });

    testWidgets('печать записи без ключа — отказ словами, номера нет', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _screen(
          state: LabWorkflowState.unknown,
          types: const [_renalDraft],
          records: [_flaggedPanel('2026-12-01', 160)],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Действия'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Печать'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Отказ — раньше вызова печати и номера (иначе здесь упало бы на
      // FirebaseFirestore.instance без Firebase).
      expect(find.text(kLabWorkflowUnknownPrintText), findsOneWidget);
    });

    testWidgets('правка записи без ключа — бланка нет, сохранение отказывает', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // Одиночный количественный вид с ЧЕРНОВОЙ нормой: прежний бланк правки
      // показал бы «Норма: 44–80» и флаг по ней.
      const creaSingle = AnalysisType(
        id: 'crea',
        name: 'Креатинин',
        resultType: kResultQuantitative,
        unit: 'мкмоль/л',
        refLow: 44,
        refHigh: 80,
      );
      await tester.pumpWidget(
        _screen(
          state: LabWorkflowState.unknown,
          types: const [creaSingle],
          records: [
            AnalysisRecord.fromJson(<String, dynamic>{
              'id': 'e1',
              'full_name': 'Тестов Тест',
              'birth_year': 1970,
              'analysis_type': 'Креатинин',
              'date': '2026-12-01',
              'result': '160',
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Действия'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Изменить'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.byKey(const ValueKey('lab_workflow_loading')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.textContaining('44')),
        findsNothing,
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Сохранить')),
      );
      await tester.pumpAndSettle();
      expect(find.text(kLabWorkflowUnknownSaveText), findsOneWidget);
    });
  });

  // ── 3б. Плитка журнала: «без оценки» видно без открытия записи ─────────
  testWidgets('плитка: «без оценки: N» у панели, «без оценки» у одиночного', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final panel = _rec(<String, dynamic>{
      'id': 't1',
      'analysis_type_id': 'renal',
      'template_version': 1,
      'results': <Map<String, dynamic>>[
        const AnalysisValue(
          code: 'CREA',
          name: 'Креатинин',
          value: 150,
          unit: 'мкмоль/л',
          flagNote: kFlagNoteSexUnknown,
        ).toMap(),
        const AnalysisValue(
          code: 'UREA',
          name: 'Мочевина',
          value: 5,
          flag: kFlagNormal,
        ).toMap(),
      ],
    });
    final single = _rec(<String, dynamic>{
      'id': 't2',
      'analysis_type': 'Креатинин',
      'analysis_type_id': 'crea',
      'template_version': 1,
      'result': '150',
      'result_value': const AnalysisValue(
        code: 'crea',
        name: 'Креатинин',
        value: 150,
        flagNote: kFlagNoteSexUnknown,
      ).toMap(),
    });
    await tester.pumpWidget(
      _screen(state: LabWorkflowState.on, records: [panel, single]),
    );
    await tester.pumpAndSettle();
    expect(find.text('без оценки: 1'), findsOneWidget);
    expect(find.text('без оценки'), findsOneWidget);

    // «Цадмир»: запись без причины (пол не указан, флага нет) — без плашки,
    // как раньше.
    final legacy = AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'z',
      'full_name': 'Тестов Тест',
      'birth_year': 1970,
      'analysis_type': 'ОАК (панель)',
      'date': '2026-12-04',
      'results': <Map<String, dynamic>>[
        <String, dynamic>{'code': 'HGB', 'name': 'Гемоглобин', 'value': 140},
      ],
    });
    await tester.pumpWidget(
      _screen(state: LabWorkflowState.off, records: [legacy]),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('без оценки'), findsNothing);
  });
}
