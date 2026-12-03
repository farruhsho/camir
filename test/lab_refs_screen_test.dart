import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/data/analysis_type_versions_repository.dart';
import 'package:cadmir/features/lab_refs/domain/analysis_type_version.dart';
import 'package:cadmir/features/lab_refs/domain/lab_refs_approval.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cadmir/features/lab_refs/presentation/lab_refs_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран «Утверждение норм»: ворота словами, статусы видов, черновик с «как
/// на бумаге», диалог утверждения и история.
void main() {
  setUp(() => ClinicScope.current = 'ibn');
  tearDown(ClinicScope.clear);

  Future<void> pump(
    WidgetTester tester, {
    required AuthUser user,
    required Stream<Clinic?> Function() clinic,
    List<AnalysisType> types = const <AnalysisType>[],
    Map<(String, int), AnalysisTypeVersion?> versions =
        const <(String, int), AnalysisTypeVersion?>{},
    Widget home = const LabRefsScreen(),
  }) async {
    tester.view.physicalSize = const Size(1280, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(user)),
          currentClinicProvider.overrideWith((ref) => clinic()),
          analysisTypesProvider.overrideWith((ref) async => types),
          approvedVersionProvider.overrideWith(
            (ref, key) async => versions[key],
          ),
          analysisTypeVersionsProvider.overrideWith(
            (ref, typeId) => Stream.value(<AnalysisTypeVersion>[
              for (final v in versions.values)
                if (v != null && v.analysisTypeId == typeId) v,
            ]),
          ),
        ],
        child: MaterialApp(home: home),
      ),
    );
    // Документ клиники, справочник, версии и история приходят асинхронно —
    // по кадру на каждый шаг цепочки.
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
  }

  group('ворота словами', () {
    testWidgets('супер-админ без явного права — закрыто, причина названа', (
      tester,
    ) async {
      await pump(tester, user: _super, clinic: () => Stream.value(_ibnSina));
      expect(
        find.textContaining('Утверждать нормы может только сотрудник'),
        findsOneWidget,
      );
      expect(find.textContaining('не даётся автоматически'), findsOneWidget);
    });

    testWidgets('модуль выключен — так и сказано', (tester) async {
      await pump(
        tester,
        user: _labHead,
        clinic: () => Stream.value(_clinic({kModAnalyses})),
      );
      expect(
        find.textContaining('не включён модуль «Лабораторный процесс»'),
        findsOneWidget,
      );
    });

    testWidgets('клиника не загружена — «загружается», а не «выключен»', (
      tester,
    ) async {
      final never = StreamController<Clinic?>();
      addTearDown(never.close);
      await pump(tester, user: _labHead, clinic: () => never.stream);
      expect(find.textContaining('Клиника ещё загружается'), findsOneWidget);
      expect(find.textContaining('не включён модуль'), findsNothing);
    });

    testWidgets('документ ЧУЖОЙ клиники — закрыто как неизвестное', (
      tester,
    ) async {
      await pump(
        tester,
        user: _labHead,
        clinic: () => Stream.value(_clinic(kAllModules.toSet(), id: 'other')),
      );
      expect(find.textContaining('Клиника ещё загружается'), findsOneWidget);
      expect(find.text('Утверждение норм'), findsOneWidget); // заголовок
      expect(find.byType(ListView), findsNothing);
    });
  });

  group('список видов', () {
    testWidgets('статусы: черновик, утверждена с именем, изменён после', (
      tester,
    ) async {
      final approved = _type('A', 'Сахар крови', currentVersion: 1);
      final changed = _type(
        'B',
        'Почечные тесты',
        currentVersion: 1,
        unit: 'ммоль/л',
      );
      await pump(
        tester,
        user: _labHead,
        clinic: () => Stream.value(_ibnSina),
        types: [_type('C', 'Анализ мочи'), approved, changed],
        versions: {
          ('A', 1): _versionOf(approved),
          ('B', 1): _versionOf(_type('B', 'Почечные тесты', currentVersion: 1)),
        },
      );
      expect(find.text('Черновик — нормы не утверждены'), findsOneWidget);
      expect(find.text('Утверждена версия 1'), findsOneWidget);
      expect(
        find.text('Черновик изменён после версии 1 — действует версия 1'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Утвердил(а): Иванова Анна · '),
        findsNWidgets(2),
      );
    });

    testWidgets('пустой справочник — «не заполнен», а не пустой экран', (
      tester,
    ) async {
      await pump(tester, user: _labHead, clinic: () => Stream.value(_ibnSina));
      expect(
        find.textContaining('Справочник анализов не заполнен'),
        findsOneWidget,
      );
    });
  });

  group('черновик вида', () {
    testWidgets('«как на бумаге» рядом с единицей; пустая единица названа', (
      tester,
    ) async {
      final t = AnalysisType(
        id: 'H',
        name: 'HUMA FIA',
        resultType: kResultPanel,
        components: const [
          AnalysisComponent(
            code: 'DDIMER',
            name: 'Д-димер',
            paperLabel: 'минут; <550,00',
          ),
          AnalysisComponent(
            code: 'CRP',
            name: 'С-реактивный белок',
            unit: 'мг/л',
            refs: [RefRule(high: 5, highStrict: true)],
          ),
        ],
      );
      await pump(
        tester,
        user: _labHead,
        clinic: () => Stream.value(_ibnSina),
        types: [t],
        home: const LabRefsTypeScreen(typeId: 'H'),
      );
      expect(find.textContaining('минут; <550,00'), findsOneWidget);
      expect(find.textContaining('как на бумаге'), findsOneWidget);
      expect(find.textContaining('не указана (не утверждена)'), findsOneWidget);
      expect(find.textContaining('< 5'), findsOneWidget);
      expect(find.text('Утверждённой версии нет'), findsOneWidget);
      expect(find.textContaining('У 1 показателя нет нормы'), findsOneWidget);
      expect(find.text('Утвердить версию 1…'), findsOneWidget);
      expect(find.text('Утверждённых версий нет.'), findsOneWidget);
    });

    testWidgets('после версии: что изменилось и история с источником', (
      tester,
    ) async {
      final v1 = _versionOf(_type('A', 'Сахар крови', currentVersion: 1));
      final draft = _type(
        'A',
        'Сахар крови',
        currentVersion: 1,
        unit: 'ммоль/л',
      );
      await pump(
        tester,
        user: _labHead,
        clinic: () => Stream.value(_ibnSina),
        types: [draft],
        versions: {('A', 1): v1},
        home: const LabRefsTypeScreen(typeId: 'A'),
      );
      expect(find.text('Действует версия 1'), findsOneWidget);
      expect(find.text('Черновик изменён после версии 1:'), findsOneWidget);
      expect(
        find.textContaining('единица не указана → ммоль/л'),
        findsOneWidget,
      );
      expect(find.text('Утвердить версию 2…'), findsOneWidget);
      expect(find.text('Версия 1'), findsOneWidget);
      expect(
        find.textContaining('Инструкция к набору реагентов (вкладыш) — '),
        findsWidgets,
      );
    });
  });

  group('диалог утверждения', () {
    Future<List<String>> openDialog(
      WidgetTester tester, {
      String approver = 'Иванова Анна',
      Future<int> Function(String, String, String)? onApprove,
    }) async {
      final calls = <String>[];
      // Диалог открывается поверх экрана, как в приложении: «Утвердить»
      // закрывает его через Navigator.pop с номером версии.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () async {
                  final n = await showDialog<int>(
                    context: ctx,
                    builder: (_) => ApproveVersionDialog(
                      typeName: 'Сахар крови',
                      version: 2,
                      approverName: approver,
                      warnings: const ['У 1 показателя нет нормы — флаг …'],
                      onApprove:
                          onApprove ??
                          (kind, source, note) async {
                            calls.add('$kind|$source|$note');
                            return 2;
                          },
                    ),
                  );
                  calls.add('closed:$n');
                },
                child: const Text('открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть'));
      await tester.pumpAndSettle();
      return calls;
    }

    FilledButton approveButton(WidgetTester tester) => tester.widget(
      find.ancestor(
        of: find.text('Утвердить'),
        matching: find.byType(FilledButton),
      ),
    );

    testWidgets('ответственность словами, четыре источника, бланка нет', (
      tester,
    ) async {
      await openDialog(tester);
      expect(find.text(kApproveResponsibilityText), findsOneWidget);
      expect(
        kApproveResponsibilityText,
        'Вы утверждаете единицы и нормы этой версии; ваше имя будет стоять в '
        'версии и на бланках.',
      );
      expect(find.text('Утверждает: Иванова Анна'), findsOneWidget);
      for (final label in kRefSourceKinds.values) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byType(RadioListTile<String>), findsNWidgets(4));
      expect(
        find.text('Название документа, номер лота или версия'),
        findsOneWidget,
      );
      expect(find.textContaining('нет нормы'), findsOneWidget);
    });

    testWidgets('«Утвердить» — только с видом и источником', (tester) async {
      final calls = await openDialog(tester);
      expect(approveButton(tester).onPressed, isNull);
      await tester.tap(find.text(kRefSourceKinds['analyzer_manual']!));
      await tester.pump();
      expect(approveButton(tester).onPressed, isNull);
      await tester.enterText(
        find.widgetWithText(TextField, 'Источник норм'),
        'Humalyzer, руководство v3',
      );
      await tester.pump();
      expect(approveButton(tester).onPressed, isNotNull);
      await tester.tap(find.text('Утвердить'));
      await tester.pumpAndSettle();
      expect(calls, ['analyzer_manual|Humalyzer, руководство v3|', 'closed:2']);
    });

    testWidgets('отказ — диалог открыт, причина видна, ввод цел', (
      tester,
    ) async {
      await openDialog(
        tester,
        onApprove: (_, _, _) async => throw const ApprovalException(
          'Пока вы смотрели черновик, утверждена версия 2.',
        ),
      );
      await tester.tap(find.text(kRefSourceKinds['guideline']!));
      await tester.enterText(
        find.widgetWithText(TextField, 'Источник норм'),
        'Рекомендации 2024',
      );
      await tester.pump();
      await tester.tap(find.text('Утвердить'));
      await tester.pumpAndSettle();
      expect(
        find.text('Пока вы смотрели черновик, утверждена версия 2.'),
        findsOneWidget,
      );
      expect(find.text('Рекомендации 2024'), findsOneWidget);
    });

    testWidgets('без ФИО в профиле — утверждать нельзя, сказано почему', (
      tester,
    ) async {
      await openDialog(tester, approver: '  ');
      await tester.tap(find.text(kRefSourceKinds['guideline']!));
      await tester.enterText(
        find.widgetWithText(TextField, 'Источник норм'),
        'Рекомендации 2024',
      );
      await tester.pump();
      expect(find.textContaining('не указано ФИО'), findsOneWidget);
      expect(approveButton(tester).onPressed, isNull);
    });
  });

  test('провайдеры норм сбрасываются при смене клиники и выходе', () {
    // Сторож clinic_scope_guard_test видит только Stream/Future/State-
    // провайдеры без .family: эти три он бы не заметил.
    expect(
      kClinicScopedProviders,
      containsAll(<Object>[
        labWorkflowOnProvider,
        approvedVersionProvider,
        currentApprovedVersionProvider,
      ]),
    );
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

Clinic _clinic(Set<String> stored, {String id = 'ibn'}) => Clinic(
  id: id,
  name: 'Ибн Сина',
  type: 'general',
  subtitle: '',
  modules: effectiveModules(stored),
);

final Clinic _ibnSina = _clinic(kAllModules.toSet());

const AuthUser _super = AuthUser(
  id: 'super',
  email: 's@c.kg',
  fullName: 'Супер',
  isSuperuser: true,
);

final AuthUser _labHead = AuthUser(
  id: 'head',
  email: 'h@c.kg',
  fullName: 'Иванова Анна',
  roles: const <String>[roleLabHead],
  permissions: permissionsForRole(roleLabHead),
);

AnalysisType _type(
  String id,
  String name, {
  int? currentVersion,
  String? unit,
}) => AnalysisType(
  id: id,
  name: name,
  resultType: kResultQuantitative,
  unit: unit,
  currentVersion: currentVersion,
  currentVersionId: currentVersion == null ? null : '${id}__v$currentVersion',
);

AnalysisTypeVersion _versionOf(AnalysisType t) =>
    AnalysisTypeVersion.fromMap(<String, dynamic>{
      'clinic_id': 'ibn',
      'analysis_type_id': t.id,
      'version': t.currentVersion,
      'snapshot': draftSnapshotMap(t),
      'ref_source': 'Вкладыш набора, лот 1',
      'ref_source_kind': 'reagent_insert',
      'change_note': '',
      'approved_by': 'head',
      'approved_by_name': 'Иванова Анна',
      'approved_at': Timestamp.fromDate(DateTime(2026, 12, 4, 10, 15)),
    }, id: versionDocId(t.id, t.currentVersion!));
