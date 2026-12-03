import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/analysis_types/domain/template_validation.dart';
import 'package:cadmir/features/analysis_types/presentation/panel_template_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Редактор шаблона бланка в клинике с «Лабораторным процессом»: разделы
/// (добавить, переименовать, переставить, убрать), шапка, подписи, строки
/// (добавить, в раздел, вид значения, варианты, нормальные ответы, формула
/// с проверкой по кодам панели, строгие границы, норма словами).

class _FakeTypes implements AnalysisTypesRepository {
  final created = <AnalysisType>[];
  final saved = <(AnalysisType, AnalysisType)>[];

  @override
  Future<String> createTemplate(AnalysisType draft) async {
    created.add(draft);
    return 'new';
  }

  @override
  Future<void> saveTemplate(AnalysisType before, AnalysisType after) async =>
      saved.add((before, after));

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> _open(
  WidgetTester tester,
  _FakeTypes repo, {
  AnalysisType? existing,
  List<AnalysisType> all = const [],
}) async {
  tester.view.physicalSize = const Size(1400, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [analysisTypesRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: PanelTemplateEditor(
          existing: existing,
          initialName: existing == null ? 'Биохимия крови' : null,
          lab: true,
          allTypes: all,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _addSection(WidgetTester tester, String name) async {
  await _tapVisible(tester, find.text('Добавить раздел'));
  await tester.enterText(
    find.widgetWithText(TextField, 'Название раздела'),
    name,
  );
  await tester.tap(find.text('Готово'));
  await tester.pumpAndSettle();
}

Future<void> _pickDropdown(
  WidgetTester tester,
  String label,
  String item,
) async {
  final field = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((w) => w is DropdownButtonFormField),
  );
  await _tapVisible(tester, field.first);
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

Future<void> _fillRow(
  WidgetTester tester, {
  required String name,
  required String code,
}) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Название строки'),
    name,
  );
  await tester.enterText(
    find.widgetWithText(TextField, 'Код показателя'),
    code,
  );
}

void main() {
  testWidgets('новый бланк: шапка, подписи, разделы и строки по разделам', (
    tester,
  ) async {
    final repo = _FakeTypes();
    await _open(tester, repo);

    await tester.enterText(find.widgetWithText(TextField, 'Код бланка'), 'BIO');
    await tester.enterText(
      find.widgetWithText(TextField, 'Заголовок как на бланке'),
      'Биохимический анализ крови',
    );
    await _tapVisible(tester, find.text('Кем направлен'));
    await _tapVisible(tester, find.text('Анализатор'));
    await _tapVisible(tester, find.text('Добавить подпись'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Подпись 1'),
      'Исполнитель',
    );

    await _addSection(tester, 'Микроскопия');
    await _addSection(tester, 'Химия');
    // «Химия» — выше «Микроскопии».
    await _tapVisible(tester, find.byTooltip('Выше').at(1));
    expect(find.text('1. Химия'), findsOneWidget);

    // Строка в раздел «Химия» — кнопкой раздела.
    final chemAdd = find.descendant(
      of: find
          .ancestor(of: find.text('Химия'), matching: find.byType(Row))
          .first,
      matching: find.text('Строка в раздел'),
    );
    await _tapVisible(tester, chemAdd);
    await _fillRow(tester, name: 'Билирубин общий', code: 'TBIL');
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();

    // Строка без раздела.
    await _tapVisible(tester, find.text('Добавить показатель'));
    await _fillRow(tester, name: 'Билирубин прямой', code: 'DBIL');
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();

    // Переименование раздела переносит и строки.
    await _tapVisible(tester, find.byTooltip('Переименовать раздел').first);
    await tester.enterText(
      find.widgetWithText(TextField, 'Название раздела'),
      'Биохимия',
    );
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();

    await _tapVisible(tester, find.text('Сохранить'));
    expect(repo.created, hasLength(1));
    final t = repo.created.single;
    expect(t.name, 'Биохимия крови');
    expect(t.code, 'BIO');
    expect(t.paperTitle, 'Биохимический анализ крови');
    expect(t.headerFields, <String>['referred_by', 'analyzer']);
    expect(t.signers, <String>['Исполнитель']);
    expect(t.sections, <String>['Биохимия', 'Микроскопия']);
    // Порядок: сначала без раздела, затем по разделам; order — номер строки.
    expect(t.components.map((c) => c.code), <String>['DBIL', 'TBIL']);
    expect(t.components.map((c) => c.section), <String?>[null, 'Биохимия']);
    expect(t.components.map((c) => c.order), <int>[1, 2]);
    expect(t.currentVersion, isNull);
  });

  // Напечатанный порядок шапки у мочи и почечных тестов — «Дата
  // регистрации» перед «Учреждением». Первая версия редактора пересобирала
  // header_fields в порядке kLabHeaderFields: «Сохранить» без единой правки
  // менял документ, и утверждённый бланк показывал «черновик изменён после
  // версии N» — заведующему пришлось бы утверждать заново ни из-за чего.
  for (final code in ['URINE', 'RENAL']) {
    testWidgets('сохранение без правок не меняет шаблон бланка $code', (
      tester,
    ) async {
      final repo = _FakeTypes();
      final blank = kLabBlankTemplates.firstWhere((t) => t.code == code);
      final existing = AnalysisType.fromMap(<String, dynamic>{
        ...blank.toType().toMap(),
        'id': 'x__$code',
      });
      expect(existing.headerFields, <String>[
        'registered_at',
        'institution',
      ], reason: 'печатный порядок шапки (PLAN §4.3, §4.4)');
      await _open(tester, repo, existing: existing);
      await _tapVisible(tester, find.text('Сохранить'));
      final (before, after) = repo.saved.single;
      expect(after.headerFields, before.headerFields);
      expect(draftDiffersFromVersion(after, draftSnapshotMap(before)), isFalse);
      expect(templateUpdateFields(before, after).clear, isEmpty);
    });
  }

  testWidgets('убрать раздел: его строки остаются без раздела', (tester) async {
    final repo = _FakeTypes();
    await _open(
      tester,
      repo,
      existing: const AnalysisType(
        id: 't1',
        name: 'Моча',
        resultType: kResultPanel,
        sections: ['Микроскопия'],
        components: [
          AnalysisComponent(
            code: 'U_RBC',
            name: 'Эритроциты',
            section: 'Микроскопия',
          ),
        ],
      ),
    );
    await _tapVisible(tester, find.byTooltip('Убрать раздел'));
    await tester.tap(find.text('Убрать'));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.text('Сохранить'));
    final (before, after) = repo.saved.single;
    expect(before.sections, <String>['Микроскопия']);
    expect(after.sections, isEmpty);
    expect(after.components.single.section, isNull);
    expect(after.components.single.code, 'U_RBC');
    expect(
      templateUpdateFields(before, after).clear,
      contains('sections'),
      reason: 'список разделов стирается из документа',
    );
  });

  testWidgets(
    'формула проверяется по кодам панели; выбор с нормальными ответами',
    (tester) async {
      final repo = _FakeTypes();
      await _open(
        tester,
        repo,
        existing: const AnalysisType(
          id: 't1',
          name: 'Печёночный тест',
          resultType: kResultPanel,
          components: [
            AnalysisComponent(code: 'TBIL', name: 'Билирубин общий'),
            AnalysisComponent(code: 'DBIL', name: 'Билирубин прямой'),
          ],
        ),
      );
      // Сохранённый код строки не меняется.
      await _tapVisible(tester, find.byTooltip('Изменить строку').first);
      final codeField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Код показателя'),
      );
      expect(codeField.enabled, isFalse);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();

      // Вычисляемая строка с опечаткой в коде — не принимается.
      await _tapVisible(tester, find.text('Добавить показатель'));
      await _fillRow(tester, name: 'Билирубин непрямой', code: 'IBIL');
      await _pickDropdown(tester, 'Вид значения', 'Вычисляется по формуле');
      await tester.enterText(
        find.widgetWithText(TextField, 'Формула'),
        'TBIL - DBlL',
      );
      await tester.pump();
      expect(find.textContaining('Нет показателя с кодом DBlL'), findsWidgets);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      expect(
        find.text('Новая строка бланка'),
        findsOneWidget,
        reason: 'не закрыто',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Формула'),
        'TBIL - DBIL',
      );
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      expect(find.text('Новая строка бланка'), findsNothing);

      // Выбор: варианты и нормальный ответ; норма словами.
      await _tapVisible(tester, find.text('Добавить показатель'));
      await _fillRow(tester, name: 'Цвет', code: 'U_COLOR');
      await _pickDropdown(tester, 'Вид значения', 'Выбор из вариантов');
      await tester.enterText(
        find.widgetWithText(TextField, 'Варианты ответа (по одному в строке)'),
        'соломенно-жёлтый\nкрасный',
      );
      await tester.pump();
      await _tapVisible(
        tester,
        find.widgetWithText(FilterChip, 'соломенно-жёлтый'),
      );
      await _tapVisible(tester, find.text('Добавить норму'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Норма словами'),
        'Соломенно-жёлтый',
      );
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();

      // Число со строгой верхней границей.
      await _tapVisible(tester, find.text('Добавить показатель'));
      await _fillRow(tester, name: 'Д-димер', code: 'DDIMER');
      await tester.enterText(
        find.widgetWithText(TextField, 'Единица'),
        'нг/мл',
      );
      await _tapVisible(tester, find.text('Добавить норму'));
      await tester.enterText(find.widgetWithText(TextField, 'Норма до'), '285');
      await _tapVisible(tester, find.byType(Checkbox).last);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();

      await _tapVisible(tester, find.text('Сохранить'));
      final after = repo.saved.single.$2;
      final ibil = after.component('IBIL')!;
      expect(ibil.valueType, kValueCalculated);
      expect(ibil.formula, 'TBIL - DBIL');
      final color = after.component('U_COLOR')!;
      expect(color.valueType, kValueChoice);
      expect(color.options, <String>['соломенно-жёлтый', 'красный']);
      expect(color.normalOptions, <String>['соломенно-жёлтый']);
      expect(color.unit, isNull);
      expect(color.refs.single.refText, 'Соломенно-жёлтый');
      final dd = after.component('DDIMER')!;
      expect(dd.unit, 'нг/мл');
      expect(dd.refs.single.high, 285);
      expect(dd.refs.single.highStrict, isTrue);
      expect(dd.refs.single.classify(285), kFlagHigh);
      expect(after.components.map((c) => c.order), <int>[1, 2, 3, 4, 5]);
    },
  );

  testWidgets(
    'ошибки строки не дают закрыть окно: пустое правило, дубль кода',
    (tester) async {
      final repo = _FakeTypes();
      await _open(
        tester,
        repo,
        existing: const AnalysisType(
          id: 't1',
          name: 'П',
          resultType: kResultPanel,
          components: [AnalysisComponent(code: 'A', name: 'А')],
        ),
      );
      await _tapVisible(tester, find.text('Добавить показатель'));
      await _fillRow(tester, name: 'Дубль', code: 'A');
      await _tapVisible(tester, find.text('Добавить норму'));
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      expect(find.textContaining('уже у другой строки'), findsOneWidget);
      expect(find.textContaining('пустое правило'), findsOneWidget);
      expect(find.text('Новая строка бланка'), findsOneWidget);
      // Две нормы, первую (пустую) убрать — вторая остаётся со своим числом.
      await _tapVisible(tester, find.text('Добавить норму'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Норма от').last,
        '7',
      );
      await _tapVisible(tester, find.byTooltip('Убрать норму').first);
      expect(find.byTooltip('Убрать норму'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Код показателя'),
        'B',
      );
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      expect(find.text('Новая строка бланка'), findsNothing);
      // Подпись: добавить и убрать.
      await _tapVisible(tester, find.text('Добавить подпись'));
      await _tapVisible(tester, find.byTooltip('Убрать подпись'));
      await _tapVisible(tester, find.text('Сохранить'));
      final after = repo.saved.single.$2;
      expect(after.component('B')!.refs.single.low, 7);
      expect(after.signers, isEmpty);
    },
  );

  testWidgets('код бланка не повторяет код другого вида', (tester) async {
    final repo = _FakeTypes();
    await _open(
      tester,
      repo,
      all: const [
        AnalysisType(
          id: 'u',
          name: 'Анализ мочи',
          resultType: kResultPanel,
          code: 'URINE',
        ),
      ],
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Код бланка'),
      'urine',
    );
    await _tapVisible(tester, find.text('Добавить показатель'));
    await _fillRow(tester, name: 'Цвет', code: 'C');
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.text('Сохранить'));
    expect(
      find.textContaining('Код бланка urine уже у вида «Анализ мочи»'),
      findsOneWidget,
    );
    expect(repo.created, isEmpty);
  });

  test('правило с одной лишь критической границей — отказ словами; с нормой '
      '— допустимо', () {
    // Критическая граница без нормы заслоняла бы более общее правило с
    // нормой, и значения вне нормы получали бы «норма» (повторная проверка
    // «Цадмир», фаза 2). У всех норм cbc_panel.dart есть диапазон.
    expect(
      validateRefRule(const RefRule(criticalLow: 50)).join(),
      contains('критическая граница без нормы'),
    );
    expect(
      validateRefRule(const RefRule(low: 4, high: 9, criticalLow: 1.5)),
      isEmpty,
    );
    expect(validateRefRule(const RefRule(refText: 'Отсутствует')), isEmpty);
    expect(validateRefRule(const RefRule()), isNotEmpty);
  });
}
