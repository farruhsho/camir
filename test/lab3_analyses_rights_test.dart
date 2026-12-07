import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/presentation/analyses_screen.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран «Анализы» прячет действия, которые правила отклонят, — и только
/// их (фаза 3, PLAN «экран анализов прячет действия по правам»). Обе
/// клиники: «Цадмир» (без статусов — по `analyses.write`, с фазы 5а и
/// форма, и действия) и лаборатория (статусы: утверждённое не правится,
/// гасит его только держатель явного права утверждения).

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

AuthUser _user(String id, List<String> perms, {bool superuser = false}) =>
    AuthUser(
      id: id,
      email: '$id@c.kg',
      fullName: id,
      isSuperuser: superuser,
      permissions: perms,
    );

final _tech = _user('tech', permissionsForRole(roleLabTech));
final _head = _user('head', permissionsForRole(roleLabHead));
final _doctor = _user('doc', permissionsForRole(roleDoctor));
final _readOnlyTech = _user('ro', const ['analyses.read']);
final _director = _user('dir', permissionsForRole(roleDirector));
final _super = _user('super', const [], superuser: true);

const _glu = AnalysisType(
  id: 'glu',
  name: 'Глюкоза',
  resultType: kResultQuantitative,
  unit: 'ммоль/л',
  refLow: 3.3,
  refHigh: 5.5,
);

/// Запись без карты: карточка не читает историю пациента (FIB-4) —
/// Firebase в тесте нет.
AnalysisRecord _r(String id, {String? status, bool lab = true}) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': id,
      'full_name': 'Пациент $id',
      'birth_year': 1980,
      'analysis_type': 'Глюкоза',
      'result': '5.0',
      'date': '2026-12-01',
      'analysis_type_id': 'glu',
      if (lab) 'template_version': null,
      'status': ?status,
      if (status == 'approved') ...<String, dynamic>{
        'approved_by': 'head',
        'approved_by_name': 'Заведующая Ольга',
        'approved_position': 'Заведующая лабораторией',
        'approved_at': DateTime.utc(2026, 12, 1, 6),
        'performed_by': 'tech',
        'performed_by_name': 'Лаборант Аня',
        'performed_at': DateTime.utc(2026, 12, 1, 5),
      },
    });

/// Репозиторий: бланк по результату не выдавался (решение владельца
/// 04.12.2026, D1 — карточка утверждённого спрашивает это с сервера, прежде
/// чем предложить «Погасить»; выданный — test/lab4_owner_decisions_test.dart).
class _NotIssuedRepo implements AnalysesRepository {
  var asked = 0;

  @override
  Future<IssuedBlankFact> issuedBlankFact(String analysisId) async {
    asked++;
    return const IssuedBlankFact.notIssued();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Widget _screen({
  required AuthUser user,
  required LabWorkflowState state,
  required List<AnalysisRecord> records,
  AnalysesRepository? repo,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    if (repo != null) analysesRepositoryProvider.overrideWithValue(repo),
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    labWorkflowStateProvider.overrideWithValue(state),
    labWorkflowOnProvider.overrideWithValue(state == LabWorkflowState.on),
    activeAnalysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysisTypesProvider.overrideWith((ref) async => const [_glu]),
    analysesListProvider.overrideWith(
      (ref) async => AnalysisRecordList(records),
    ),
    pdfBrandProvider.overrideWithValue(
      const PdfBrand(title: 'Клиника', subtitle: ''),
    ),
    studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
  ],
  child: const MaterialApp(home: AnalysesScreen()),
);

Future<void> _wide(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1400, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Пункты меню «⋮» записи [id].
Future<Set<String>> _menu(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('tile_menu_$id')));
  await tester.pumpAndSettle();
  final items = <String>{
    for (final t in ['Привязать к карте', 'Изменить', 'Печать', 'Погасить'])
      if (find.text(t).evaluate().isNotEmpty) t,
  };
  // Закрыть меню.
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
  return items;
}

void main() {
  group('«Цадмир» (без «Лабораторного процесса») — по правам', () {
    testWidgets('лаборант с вводом: форма и все действия; статусов нет', (
      tester,
    ) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.off,
          records: [_r('c', lab: false)],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Новая запись'), findsOneWidget);
      expect(find.text('Сохранить'), findsOneWidget);
      expect(find.text(kAnalysesReadOnlyText), findsNothing);
      // Статусов у «Цадмир» нет — и «статус не вёлся» у каждой записи был
      // бы шумом.
      expect(find.text('статус не вёлся'), findsNothing);
      expect(await _menu(tester, 'c'), {
        'Привязать к карте',
        'Изменить',
        'Печать',
        'Погасить',
      });
    });

    // Фаза 5а (ТЗ 5.1): права клиента — сохранённые staff.permissions, те
    // же, что у правил. До 5а здесь форма и все действия были у каждого,
    // кто открыл экран: права клиента шли из РОЛИ, и врач с «Анализы: ввод
    // результатов» по галочке иначе потерял бы форму (ревью фазы 3).
    // Теперь кнопка без права — та, которой правила откажут.
    for (final state in [LabWorkflowState.off, LabWorkflowState.unknown]) {
      for (final (label, user) in [
        ('врач', _doctor),
        ('директор', _director),
        ('лаборант без права ввода', _readOnlyTech),
      ]) {
        testWidgets('$label (${state.name}): без права ввода — просмотр и '
            'печать, как у лаборатории', (tester) async {
          await _wide(tester);
          await tester.pumpWidget(
            _screen(user: user, state: state, records: [_r('c', lab: false)]),
          );
          await tester.pumpAndSettle();
          expect(find.text('Новая запись'), findsNothing);
          expect(find.text(kAnalysesReadOnlyText), findsOneWidget);
          expect(await _menu(tester, 'c'), {'Печать'});
        });
      }
    }

    testWidgets('врач с «Анализы: ввод результатов» галочкой: форма и все '
        'действия — клиент видит галочку сам', (tester) async {
      await _wide(tester);
      final doctorWithWrite = _user('doc2', [
        ...permissionsForRole(roleDoctor),
        'analyses.write',
      ]);
      await tester.pumpWidget(
        _screen(
          user: doctorWithWrite,
          state: LabWorkflowState.off,
          records: [_r('c', lab: false)],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Новая запись'), findsOneWidget);
      expect(find.text('Сохранить'), findsOneWidget);
      expect(await _menu(tester, 'c'), {
        'Привязать к карте',
        'Изменить',
        'Печать',
        'Погасить',
      });
    });

    testWidgets('карточка записи «Цадмир» у врача без права ввода: ни '
        '«Изменить», ни «Погасить», ни «Привязать к карте»', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _doctor,
          state: LabWorkflowState.off,
          records: [_r('c', lab: false)],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Пациент c'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail_edit')), findsNothing);
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(find.text('Привязать к карте'), findsNothing);
    });
  });

  group('Лаборатория: по правам', () {
    testWidgets('врач в клинике с «Лабораторным процессом»: формы нет, '
        '«здесь у вас — просмотр и печать»; в меню — только «Печать»', (
      tester,
    ) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _doctor,
          state: LabWorkflowState.on,
          records: [
            _r('d', status: 'draft'),
            _r('n'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Новая запись'), findsNothing);
      expect(find.text(kAnalysesReadOnlyText), findsOneWidget);
      // С фазы 5а клиент знает права из профиля, а не роль: «по вашей
      // роли» стало бы неправдой о галочках сверх роли. «Здесь у вас» —
      // верно и для владельца в чужой клинике, у которого право есть.
      expect(kAnalysesReadOnlyText, isNot(contains('роли')));
      expect(
        kAnalysesReadOnlyText,
        contains('Здесь у вас — просмотр и печать'),
      );
      expect(await _menu(tester, 'd'), {'Печать'});
      expect(await _menu(tester, 'n'), {'Печать'});
    });
  });

  // Ревью фазы 3: модуль выключили (пауза, откат) — запись процесса
  // уходила прежним путём бланком С НОМЕРОМ и подписью печатающего, хотя
  // её никто не утверждал.
  group('Печать записи процесса при выключенном модуле', () {
    test('путь печати: запись со статусом прежним путём — никогда', () {
      for (final st in kResultStatusKeys) {
        final r = _r('x', status: st);
        expect(
          analysisPrintRoute(r, LabWorkflowState.off),
          AnalysisPrintRoute.labModuleOff,
          reason: st,
        );
        expect(
          analysisPrintRoute(r, LabWorkflowState.on),
          AnalysisPrintRoute.lab,
        );
        expect(
          analysisPrintRoute(r, LabWorkflowState.unknown),
          AnalysisPrintRoute.lab,
        );
      }
      // Запись «Цадмир» — как раньше.
      final c = _r('c', lab: false);
      expect(
        analysisPrintRoute(c, LabWorkflowState.off),
        AnalysisPrintRoute.legacy,
      );
      expect(
        analysisPrintRoute(c, LabWorkflowState.on),
        AnalysisPrintRoute.lab,
      );
      expect(
        analysisPrintRoute(c, LabWorkflowState.unknown),
        AnalysisPrintRoute.unknown,
      );
      // Запись лаборатории без статуса (до модуля) — по ключу версии.
      expect(
        analysisPrintRoute(_r('n'), LabWorkflowState.unknown),
        AnalysisPrintRoute.lab,
      );
    });

    testWidgets('«Готово» при выключенном модуле: «Печать» — отказ словами, '
        'номер не берётся', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.off,
          records: [_r('d', status: 'done')],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tile_menu_d')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Печать'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Прежний путь здесь звал бы issueDocumentNumber (Firebase в тесте
      // нет — была бы ошибка связи, а не этот отказ).
      expect(find.text(kLabResultModuleOffPrintText), findsOneWidget);
    });
  });

  group('Лаборатория: статусы и неизменность утверждённого', () {
    testWidgets('формы нет — результат вносится по назначению; статусы '
        'словами, «статус не вёлся» — не «утверждено»', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [
            _r('a', status: 'approved'),
            _r('d', status: 'draft'),
            _r('n'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Новая запись'), findsNothing);
      expect(find.text(kAnalysesLabEntryText), findsOneWidget);
      expect(find.text('Утверждено'), findsOneWidget);
      expect(find.text('Черновик'), findsOneWidget);
      expect(find.text('статус не вёлся'), findsOneWidget);
    });

    testWidgets('лаборант: утверждённое — только «Печать»; черновик — '
        'правка, печать, гашение', (tester) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [
            _r('a', status: 'approved'),
            _r('d', status: 'draft'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'a'), {'Печать'});
      // Пациент результата лаборатории закреплён правилами (он из
      // назначения) — «Привязать к карте» у него нет даже без карты.
      expect(await _menu(tester, 'd'), {'Изменить', 'Печать', 'Погасить'});
    });

    testWidgets('проверенное не правится никем; утверждённое гасит только '
        'держатель явного права утверждения', (tester) async {
      await _wide(tester);
      final records = [
        _r('a', status: 'approved'),
        _r('v', status: 'verified'),
      ];
      await tester.pumpWidget(
        _screen(user: _head, state: LabWorkflowState.on, records: records),
      );
      await tester.pumpAndSettle();
      // Утверждённый в меню «⋮» не гасится НИКЕМ (решение владельца
      // 04.12.2026, D1): выданный не гасится вовсе, а выдан ли, меню не
      // знает. Гашение невыданного — из карточки (тест ниже).
      expect(await _menu(tester, 'a'), {'Печать'});
      expect(await _menu(tester, 'v'), {'Печать', 'Погасить'});

      // Супер-админ без явного кода: правка живого — да (флаг), гашение
      // утверждённого — нет.
      await tester.pumpWidget(
        _screen(user: _super, state: LabWorkflowState.on, records: records),
      );
      await tester.pumpAndSettle();
      expect(await _menu(tester, 'a'), {'Печать'});
      expect(await _menu(tester, 'v'), {'Печать', 'Погасить'});
    });

    testWidgets('карточка утверждённого: подписи из записи, «Изменить» нет, '
        'не выданный гасит только держатель явного права утверждения', (
      tester,
    ) async {
      await _wide(tester);
      final repo = _NotIssuedRepo();
      await tester.pumpWidget(
        _screen(
          user: _head,
          state: LabWorkflowState.on,
          records: [_r('a', status: 'approved')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Пациент a'));
      await tester.pumpAndSettle();
      expect(find.text('Утверждено'), findsWidgets);
      expect(
        find.textContaining('Заведующая Ольга · Заведующая лабораторией'),
        findsOneWidget,
      );
      expect(find.textContaining('Лаборант Аня'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail_edit')), findsNothing);
      // Раньше — «Погасить (исправить)»: гашение было путём исправления
      // (фаза 3). С фазы 4 исправляют редакцией; гашение — заведённого по
      // ошибке и только пока бланк не выдан (D1, выдача — с сервера).
      expect(repo.asked, 1);
      expect(find.byKey(const ValueKey('detail_void')), findsOneWidget);
      expect(find.text('Погасить'), findsOneWidget);
      expect(find.text('Погасить (исправить)'), findsNothing);

      // Супер-админ без явного кода: кнопки нет, выдача не читается.
      final superRepo = _NotIssuedRepo();
      await tester.pumpWidget(
        _screen(
          user: _super,
          state: LabWorkflowState.on,
          records: [_r('a', status: 'approved')],
          repo: superRepo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Пациент a'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail_void')), findsNothing);
      expect(superRepo.asked, 0);
    });

    testWidgets('карточка черновика: «бланк пациенту не выдаётся»', (
      tester,
    ) async {
      await _wide(tester);
      await tester.pumpWidget(
        _screen(
          user: _tech,
          state: LabWorkflowState.on,
          records: [_r('d', status: 'draft')],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Пациент d'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('не выдаётся, пока результат не утверждён'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('detail_edit')), findsOneWidget);
    });
  });
}
