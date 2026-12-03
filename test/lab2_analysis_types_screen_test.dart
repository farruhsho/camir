import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:cadmir/features/analysis_types/presentation/analysis_types_screen.dart';
import 'package:cadmir/features/analysis_types/presentation/lab_blank_seed_dialog.dart';
import 'package:cadmir/features/analysis_types/presentation/panel_template_editor.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/data/analysis_type_versions_repository.dart';
import 'package:cadmir/features/lab_refs/domain/analysis_type_version.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Справочник анализов» в двух клиниках (фаза 2 «Ибн Сина», L7/L8).
///
/// «Цадмир (основная)» — без «Лабораторного процесса»: экран прежний,
/// кнопка стандартного списка на месте, лабораторных полей и состояния норм
/// нет, правка панели ОАК сохраняет её показатели и нормы байт в байт.
/// «Ибн Сина» — с модулем: стандартного списка с нормами из кода нет,
/// есть черновики бумажных бланков (без норм) и состояние норм у вида.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _reception = AuthUser(
  id: 'u1',
  email: 'r@c.kg',
  fullName: 'Ресепшен',
  permissions: <String>['catalog.manage', 'analyses.read'],
);

/// Справочник в памяти: что прочитано и что записано.
class _FakeTypes implements AnalysisTypesRepository {
  _FakeTypes(this.items);

  List<AnalysisType> items;
  var seededDefaults = 0;
  final seededLab = <List<String>>[];
  final created = <AnalysisType>[];
  final saved = <(AnalysisType, AnalysisType)>[];

  @override
  Future<List<AnalysisType>> list({bool activeOnly = false}) async =>
      activeOnly ? pickableAnalysisTypes(items) : items;

  @override
  Future<int> seedDefaults() async {
    seededDefaults++;
    return 0;
  }

  @override
  Future<LabBlankSeedResult> seedLabBlankDrafts(
    List<LabBlankTemplate> chosen,
  ) async {
    seededLab.add([for (final t in chosen) t.code]);
    return LabBlankSeedResult(
      added: [for (final t in chosen) t.name],
      skipped: const <String>[],
    );
  }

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

const _cadmir = Clinic(
  id: 'default',
  name: 'Цадмир (основная)',
  type: 'hepatology',
  subtitle: 'Гепатология',
  modules: <String>{kModAnalyses},
);

const _ibnSina = Clinic(
  id: 'ibs',
  name: 'Ибн Сина',
  type: 'laboratory',
  subtitle: 'Лаборатория',
  modules: <String>{kModAnalyses, kModLabWorkflow},
);

AnalysisType _cbc() => AnalysisType.fromMap(<String, dynamic>{
  'id': 'cbc',
  'name': 'ОАК (панель)',
  'result_type': kResultPanel,
  'options': <String>[],
  'components': kCbcComponents.map((c) => c.toMap()).toList(),
  'active': true,
});

const _alt = AnalysisType(
  id: 'alt',
  name: 'АЛТ',
  resultType: kResultQuantitative,
  unit: 'Ед/л',
  refLow: 0,
  refHigh: 41,
);

AnalysisType _urine({int? version}) => AnalysisType.fromMap(<String, dynamic>{
  ...kLabBlankTemplates.firstWhere((t) => t.code == 'URINE').toType().toMap(),
  'id': 'ibs__URINE',
  'current_version': ?version,
  if (version != null) 'current_version_id': 'ibs__URINE__v$version',
});

AnalysisTypeVersion _version(AnalysisType t, int n) => AnalysisTypeVersion(
  id: '${t.id}__v$n',
  clinicId: 'ibs',
  analysisTypeId: t.id,
  version: n,
  snapshot: draftSnapshotMap(t),
  type: t,
  refSource: 'Инструкция к набору, лот 1',
  refSourceKind: 'reagent_insert',
  changeNote: '',
  approvedBy: 'head',
  approvedByName: 'Заведующая',
  approvedAt: DateTime(2026, 12, 4),
);

Widget _app(
  _FakeTypes repo, {
  required Stream<Clinic?> clinic,
  Map<String, AnalysisTypeVersion?> versions = const {},
}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_reception)),
    currentClinicProvider.overrideWith((ref) => clinic),
    analysisTypesRepositoryProvider.overrideWithValue(repo),
    currentApprovedVersionProvider.overrideWith(
      (ref, typeId) => Stream<AnalysisTypeVersion?>.value(versions[typeId]),
    ),
  ],
  child: const MaterialApp(home: AnalysisTypesScreen()),
);

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(1400, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() => ClinicScope.current = null);

  group('«Цадмир» без «Лабораторного процесса» — как раньше', () {
    setUp(() => ClinicScope.current = 'default');

    testWidgets(
      'пустой справочник: стандартный список, бланков лаборатории нет',
      (tester) async {
        final repo = _FakeTypes([]);
        await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
        expect(find.text('Заполнить из стандартного списка'), findsOneWidget);
        expect(find.text(kLabBlankSeedLabel), findsNothing);
        expect(find.text(kLabCatalogEmpty), findsNothing);
        await tester.tap(find.text('Заполнить из стандартного списка'));
        await tester.pumpAndSettle();
        expect(repo.seededDefaults, 1);
      },
    );

    testWidgets('карточки без состояния норм и без лабораторной полосы', (
      tester,
    ) async {
      final repo = _FakeTypes([_alt, _cbc()]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      expect(find.text('АЛТ'), findsOneWidget);
      expect(find.text('ОАК (панель)'), findsOneWidget);
      expect(find.textContaining('нормы не утверждены'), findsNothing);
      expect(find.textContaining('утверждена версия'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsNothing);
      expect(
        find.textContaining('показателей: ${kCbcComponents.length}'),
        findsOneWidget,
      );
    });

    testWidgets('правка ОАК: редактор без полей бланка, нормы сохраняются', (
      tester,
    ) async {
      final repo = _FakeTypes([_cbc()]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      await tester.tap(find.text('ОАК (панель)'));
      await tester.pumpAndSettle();
      expect(find.byType(PanelTemplateEditor), findsOneWidget);
      // Лабораторных полей у «Цадмир» нет: им нечем пользоваться.
      expect(find.text('Код бланка'), findsNothing);
      expect(find.text('Разделы'), findsNothing);
      expect(find.text('Шапка бланка'), findsNothing);
      expect(find.text(kUnitNotApproved), findsNothing);
      expect(find.text('Тромбоциты'), findsOneWidget);
      // Окно строки: тоже без «как на бумаге» и вида значения.
      await tester.tap(find.byTooltip('Изменить строку').first);
      await tester.pumpAndSettle();
      expect(find.text(kPaperLabelFieldLabel), findsNothing);
      expect(find.text('Вид значения'), findsNothing);
      expect(find.text('Норма от'), findsWidgets);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.saved, hasLength(1));
      final (before, after) = repo.saved.single;
      final w = templateUpdateFields(before, after);
      expect(w.clear, isEmpty);
      expect(
        w.set['components'],
        kCbcComponents.map((c) => c.toMap()).toList(),
        reason: 'показатели, коды и нормы ОАК — ровно как были',
      );
    });

    testWidgets('переименование вида предупреждает о старых записях', (
      tester,
    ) async {
      final repo = _FakeTypes([_alt]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      await tester.tap(find.text('АЛТ'));
      await tester.pumpAndSettle();
      expect(find.text(kRenameWarning), findsNothing);
      final name = find.widgetWithText(TextFormField, 'Название');
      await tester.enterText(name, ' алт ');
      await tester.pump();
      expect(find.text(kRenameWarning), findsNothing, reason: 'регистр');
      await tester.enterText(name, 'Аланинаминотрансфераза');
      await tester.pump();
      expect(find.text(kRenameWarning), findsOneWidget);
    });

    testWidgets('одиночный вид в панель не превращается', (tester) async {
      final repo = _FakeTypes([_alt]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      await tester.tap(find.text('АЛТ'));
      await tester.pumpAndSettle();
      expect(find.text('Правка вида анализа'), findsOneWidget);
      await tester.tap(find.text('Количественный'));
      await tester.pumpAndSettle();
      expect(find.text('Панель показателей'), findsNothing);
    });
  });

  group('клиника неизвестна — ни одной кнопки наполнения', () {
    testWidgets('документ клиники ещё грузится', (tester) async {
      ClinicScope.current = 'ibs';
      final never = StreamController<Clinic?>();
      addTearDown(never.close);
      await _pump(tester, _app(_FakeTypes([]), clinic: never.stream));
      expect(find.text('Заполнить из стандартного списка'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsNothing);
      expect(
        find.textContaining('Загружаем настройки клиники'),
        findsOneWidget,
      );
    });

    testWidgets('документ клиники не прочитался — сказано словами', (
      tester,
    ) async {
      ClinicScope.current = 'ibs';
      await _pump(
        tester,
        _app(
          _FakeTypes([]),
          clinic: Stream<Clinic?>.error(Exception('нет связи')),
        ),
      );
      expect(find.text('Заполнить из стандартного списка'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsNothing);
      expect(
        find.textContaining('Настройки клиники не загрузились'),
        findsOneWidget,
      );
    });

    // currentClinicProvider отвечает null и офлайн с пустым кэшем (новое
    // устройство): первая версия считала это «клиника известна, модуля нет»
    // и показывала «Ибн Сина» кнопку норм из кода.
    testWidgets('документа клиники нет (null) — кнопок наполнения нет', (
      tester,
    ) async {
      ClinicScope.current = 'ibs';
      await _pump(
        tester,
        _app(_FakeTypes([]), clinic: Stream<Clinic?>.value(null)),
      );
      expect(find.text('Заполнить из стандартного списка'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsNothing);
      expect(
        find.textContaining('Настройки клиники не загрузились'),
        findsOneWidget,
      );
    });

    testWidgets('загружен документ ДРУГОЙ клиники (переключение)', (
      tester,
    ) async {
      ClinicScope.current = 'ibs';
      await _pump(tester, _app(_FakeTypes([]), clinic: Stream.value(_cadmir)));
      expect(find.text('Заполнить из стандартного списка'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsNothing);
    });
  });

  group('«Ибн Сина» с «Лабораторным процессом»', () {
    setUp(() => ClinicScope.current = 'ibs');

    testWidgets('пустой справочник: не заполнен; стандартного списка нет', (
      tester,
    ) async {
      final repo = _FakeTypes([]);
      await _pump(tester, _app(repo, clinic: Stream.value(_ibnSina)));
      expect(find.text(kLabCatalogEmpty), findsOneWidget);
      expect(find.text('Заполнить из стандартного списка'), findsNothing);
      expect(find.text(kLabBlankSeedLabel), findsOneWidget);
    });

    testWidgets('черновики: ничего не пишется без галочки и нажатия', (
      tester,
    ) async {
      final repo = _FakeTypes([]);
      await _pump(tester, _app(repo, clinic: Stream.value(_ibnSina)));
      await tester.tap(find.text(kLabBlankSeedLabel));
      await tester.pumpAndSettle();
      expect(find.byType(LabBlankSeedDialog), findsOneWidget);
      expect(find.textContaining('БЕЗ НОРМ'), findsOneWidget);
      for (final t in kLabBlankTemplates) {
        expect(find.text(t.name), findsOneWidget, reason: t.name);
      }
      // Ничего не отмечено — кнопка неактивна.
      final add = find.widgetWithText(FilledButton, 'Завести');
      expect(tester.widget<FilledButton>(add).onPressed, isNull);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(repo.seededLab, isEmpty);

      await tester.tap(find.text(kLabBlankSeedLabel));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Анализ мочи'));
      await tester.tap(find.text('HUMA FIA'));
      await tester.pump();
      await tester.tap(find.text('Завести (2)'));
      await tester.pumpAndSettle();
      expect(repo.seededLab, [
        <String>['URINE', 'HUMA_FIA'],
      ]);
      expect(find.textContaining('Заведено черновиков: 2'), findsOneWidget);
    });

    testWidgets('уже заведённый бланк виден, но не выбирается', (tester) async {
      final repo = _FakeTypes([_urine()]);
      await _pump(tester, _app(repo, clinic: Stream.value(_ibnSina)));
      expect(find.text(kLabBlankSeedLabel), findsOneWidget, reason: 'полоса');
      await tester.tap(find.text(kLabBlankSeedLabel));
      await tester.pumpAndSettle();
      final dialog = find.byType(LabBlankSeedDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('уже есть: «Анализ мочи»'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Отметить все, которых нет (5)'));
      await tester.pump();
      await tester.tap(find.text('Завести (5)'));
      await tester.pumpAndSettle();
      expect(repo.seededLab.single, isNot(contains('URINE')));
      expect(repo.seededLab.single, hasLength(5));
    });

    testWidgets('состояние норм: черновик / утверждена / изменён после', (
      tester,
    ) async {
      final draft = _urine().copyWith(id: 'd1', name: 'Черновик');
      final approved = _urine(version: 1).copyWith(id: 'a1', name: 'Утверждён');
      final changed = _urine(version: 1).copyWith(id: 'c1', name: 'Изменён');
      final repo = _FakeTypes([draft, approved, changed]);
      await _pump(
        tester,
        _app(
          repo,
          clinic: Stream.value(_ibnSina),
          versions: {
            'a1': _version(approved, 1),
            // Версия утверждена с другой нормой — черновик с тех пор правили.
            'c1': _version(changed.copyWith(name: 'Было иначе'), 1),
          },
        ),
      );
      expect(find.text('черновик, нормы не утверждены'), findsOneWidget);
      expect(find.text('утверждена версия 1'), findsOneWidget);
      expect(find.text('черновик изменён после версии 1'), findsOneWidget);
    });

    testWidgets('редактор бланка: поля бланка, «единица не утверждена»', (
      tester,
    ) async {
      final repo = _FakeTypes([_urine()]);
      await _pump(tester, _app(repo, clinic: Stream.value(_ibnSina)));
      await tester.tap(find.text('Анализ мочи'));
      await tester.pumpAndSettle();
      expect(find.text('Код бланка'), findsOneWidget);
      expect(find.text('Шапка бланка'), findsOneWidget);
      expect(find.text('Разделы'), findsOneWidget);
      expect(find.text('Подписи в подвале'), findsOneWidget);
      expect(find.text('Показатели · 20'), findsOneWidget);
      expect(find.textContaining('нормы не утверждены'), findsWidgets);
      // Плотность: единица на бумаге неверна — в черновике её нет.
      expect(find.textContaining(kUnitNotApproved), findsWidgets);
      final density = find.ancestor(
        of: find.text('Плотность'),
        matching: find.byType(Row),
      );
      final edit = find.descendant(
        of: density.first,
        matching: find.byTooltip('Изменить строку'),
      );
      await tester.ensureVisible(edit);
      await tester.pumpAndSettle();
      await tester.tap(edit);
      await tester.pumpAndSettle();
      expect(find.text(kPaperLabelFieldLabel), findsOneWidget);
      // Подсказка с бумаги — в поле «как на бумаге», а не в норме.
      expect(
        find.widgetWithText(
          TextField,
          'На бланке: норма «1,012г/л-1,022г/л», '
          'ед. «г/л»',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Норм нет — флаг «вне нормы» не ставится.'),
        findsOneWidget,
      );
      expect(find.text('Вид значения'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
    });
  });

  group('новая панель больше не создаётся пустой', () {
    setUp(() => ClinicScope.current = 'default');

    testWidgets('«Панель показателей» → редактор → без строк не сохранить', (
      tester,
    ) async {
      final repo = _FakeTypes([_alt]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      await tester.tap(find.text('Вид анализа'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Название'),
        'Липидограмма',
      );
      await tester.tap(find.text('Количественный'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Панель показателей').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Далее: показатели'));
      await tester.pumpAndSettle();
      expect(find.byType(PanelTemplateEditor), findsOneWidget);
      expect(repo.created, isEmpty, reason: 'пустая панель не записана');

      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('В панели нет ни одного показателя'),
        findsOneWidget,
      );
      expect(repo.created, isEmpty);

      await tester.tap(find.text('Добавить показатель'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Название строки'),
        'Холестерин общий',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Код показателя'),
        'CHOL',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Единица'),
        'ммоль/л',
      );
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.created, hasLength(1));
      final t = repo.created.single;
      expect(t.name, 'Липидограмма');
      expect(t.isPanel, isTrue);
      expect(t.components.single.code, 'CHOL');
      expect(t.components.single.unit, 'ммоль/л');
      expect(t.components.single.valueType, kValueNumber);
      expect(t.currentVersion, isNull);
    });

    testWidgets('дубль названия вида не сохраняется', (tester) async {
      final repo = _FakeTypes([_alt, _cbc()]);
      await _pump(tester, _app(repo, clinic: Stream.value(_cadmir)));
      await tester.tap(find.text('Вид анализа'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Название'),
        'оак (панель)',
      );
      await tester.tap(find.text('Количественный'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Панель показателей').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Далее: показатели'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить показатель'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Название строки'),
        'Гемоглобин',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Код показателя'),
        'HGB',
      );
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('уже есть в справочнике'), findsOneWidget);
      expect(repo.created, isEmpty);
    });
  });
}
