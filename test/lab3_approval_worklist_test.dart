import 'dart:async';

import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/analyses/domain/result_writes.dart';
import 'package:cadmir/features/analyses/presentation/approval_worklist.dart';
import 'package:cadmir/features/analyses/presentation/lab_results_providers.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Рабочий список «На утверждение» (фаза 3, P3/P6) без Firebase: кто видит,
/// в каком порядке, какие кнопки и почему их нет, и что «утверждено»
/// звучит ТОЛЬКО после подтверждения сервером.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser? user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Репозиторий-подделка: шаг утверждения отдаёт будущее, которым управляет
/// тест (сервер ещё не ответил / ответил / отказал / молчит).
class _FakeRepo implements AnalysesRepository {
  final calls = <(String, ResultStep, String?)>[];
  Future<void> Function()? next;

  @override
  Future<void> applyResultStep(
    AnalysisRecord r,
    ResultStep step, {
    required AuthUser? user,
    String? conclusion,
    Duration ackTimeout = kServerAckTimeout,
  }) {
    calls.add((r.id, step, conclusion));
    return next?.call() ?? Future<void>.value();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

AuthUser _user(String id, List<String> perms, {bool superuser = false}) =>
    AuthUser(
      id: id,
      email: '$id@c.kg',
      fullName: id,
      isSuperuser: superuser,
      permissions: perms,
    );

final _head = _user('head', permissionsForRole(roleLabHead));
final _tech = _user('tech', permissionsForRole(roleLabTech));
final _super = _user('super', const [], superuser: true);

AnalysisRecord _r(
  String id, {
  required String status,
  required String date,
  String performedBy = 'tech',
  int? studyNo,
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'patient_id': 'p_$id',
  'full_name': 'Пациент $id',
  'birth_year': 1980,
  'analysis_type': 'Глюкоза',
  'result': '7.2',
  'date': date,
  'analysis_type_id': 'glu',
  'template_version': 1,
  'status': status,
  'performed_by': performedBy,
  'performed_by_name': 'Исполнитель $performedBy',
  'performed_at': DateTime.utc(2026, 12, 1, 4),
  'study_no': ?studyNo,
  'study_year': 2026,
  'result_value': <String, dynamic>{
    'code': 'GLU',
    'name': 'Глюкоза',
    'value': 7.2,
    'unit': 'ммоль/л',
    'ref': '3,3–5,5',
    'flag': 'high',
  },
});

Widget _app({
  required AuthUser? user,
  required List<AnalysisRecord> records,
  required _FakeRepo repo,
  bool fourEyes = true,
}) => ProviderScope(
  key: UniqueKey(),
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    approvalWorklistProvider.overrideWith(
      (ref) async => AnalysisRecordList(records),
    ),
    labResultsWorklistProvider.overrideWith(
      (ref) async => AnalysisRecordList(const <AnalysisRecord>[]),
    ),
    analysesListProvider.overrideWith(
      (ref) async => AnalysisRecordList(const <AnalysisRecord>[]),
    ),
    resultFourEyesProvider.overrideWith((ref) => fourEyes),
    studyNoShortCodeProvider.overrideWith((ref) => 'IBS'),
    analysesRepositoryProvider.overrideWithValue(repo),
  ],
  child: const MaterialApp(home: Scaffold(body: ApprovalWorklist())),
);

Future<void> _tall(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const _confirmedText =
    'Утверждено — сервер подтвердил. Бланк пациенту можно печатать.';

void main() {
  group('Слова состояния шага — чистая функция', () {
    test('«утверждено» — только когда сервер подтвердил', () {
      for (final ui in ResultStepUi.values) {
        final text =
            resultStepUiText(ui, ResultStep.approve, error: 'отказ') ?? '';
        final saysApproved = text.startsWith('Утверждено');
        expect(saysApproved, ui == ResultStepUi.confirmed, reason: '$ui');
        expect(
          resultStepOffersPrint(ui, ResultStep.approve),
          ui == ResultStepUi.confirmed,
          reason: '$ui',
        );
      }
      expect(
        resultStepUiText(ResultStepUi.sending, ResultStep.approve),
        contains('не считается утверждённым'),
      );
      expect(
        resultStepUiText(ResultStepUi.notConfirmed, ResultStep.approve),
        contains('НЕ считается утверждённым, бланк не печатается'),
      );
      // Без утверждённой версии норм — не «можно печатать», а честно:
      // только предварительный бланк без номера.
      final noTpl = resultStepUiText(
        ResultStepUi.confirmed,
        ResultStep.approve,
        templateApproved: false,
      )!;
      expect(noTpl, startsWith('Утверждено'));
      expect(noTpl, isNot(contains('можно печатать')));
      expect(noTpl, contains('без номера'));
      // Транзакция не «в очереди»: обещать «уйдёт сама» нельзя.
      expect(
        resultStepUiText(ResultStepUi.notConfirmed, ResultStep.approve),
        isNot(contains('уйдёт сама')),
      );
      // Проверка печати не открывает.
      expect(
        resultStepOffersPrint(ResultStepUi.confirmed, ResultStep.verify),
        isFalse,
      );
    });
  });

  group('Кто видит список', () {
    testWidgets('лаборант — нет прав, сказано словами', (tester) async {
      await tester.pumpWidget(
        _app(
          user: _tech,
          records: [_r('a', status: 'done', date: '2026-12-01')],
          repo: _FakeRepo(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kApprovalNoRightsText), findsOneWidget);
      expect(find.text('Пациент a · Глюкоза'), findsNothing);
    });

    testWidgets('супер-админ без явных кодов — тоже нет', (tester) async {
      await tester.pumpWidget(
        _app(
          user: _super,
          records: [_r('a', status: 'done', date: '2026-12-01')],
          repo: _FakeRepo(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kApprovalNoRightsText), findsOneWidget);
    });

    testWidgets('пусто — «нет», только когда прочитано всё', (tester) async {
      await tester.pumpWidget(
        _app(user: _head, records: const [], repo: _FakeRepo()),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Результатов, ждущих проверки или утверждения, нет.'),
        findsOneWidget,
      );
    });
  });

  group('Редакция в «Утверждении» (фаза 4)', () {
    testWidgets('утверждающий видит «Редакция N — исправление: причина»; у '
        'первой записи строки нет', (tester) async {
      await _tall(tester);
      final revision = AnalysisRecord.fromJson(<String, dynamic>{
        ..._r('rev', status: 'done', date: '2026-12-02').toJson(),
        'id': 'rev',
        'supersedes_id': 'old',
        'revision': 2,
        'correction_reason': 'Ошибка ввода: 9,0 вместо 7,2',
      });
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [
            revision,
            _r('first', status: 'done', date: '2026-12-01'),
          ],
          repo: _FakeRepo(),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('approval_revision_rev')))
            .data,
        'Редакция 2 — исправление: Ошибка ввода: 9,0 вместо 7,2',
      );
      expect(
        find.byKey(const ValueKey('approval_revision_first')),
        findsNothing,
      );
    });
  });

  group('Заведующий: порядок, значения, кнопки', () {
    testWidgets('самые давние сверху; номер исследования, исполнитель, '
        'значение с нормой и флагом из снимка', (tester) async {
      await _tall(tester);
      // Пришли в произвольном порядке — показаны самые давние сверху.
      final records = [
        _r('new', status: 'done', date: '2026-12-03'),
        _r('old', status: 'verified', date: '2026-11-28', studyNo: 5),
        _r('mid', status: 'done', date: '2026-11-30', studyNo: 9),
      ];
      await tester.pumpWidget(
        _app(user: _head, records: records, repo: _FakeRepo()),
      );
      await tester.pumpAndSettle();
      final yOld = tester.getTopLeft(find.text('Пациент old · Глюкоза')).dy;
      final yMid = tester.getTopLeft(find.text('Пациент mid · Глюкоза')).dy;
      final yNew = tester.getTopLeft(find.text('Пациент new · Глюкоза')).dy;
      expect(yOld < yMid && yMid < yNew, isTrue);
      expect(
        find.textContaining('Исследование: IBS-26-000005'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Исследование: $kStudyNoMissingText'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Выполнил(а): Исполнитель tech'),
        findsNWidgets(3),
      );
      expect(find.text('Проверено — ждёт утверждения'), findsOneWidget);
      expect(find.text('Готово — ждёт проверки'), findsNWidgets(2));
      expect(find.textContaining('норма 3,3–5,5'), findsNWidgets(3));
    });

    testWidgets('«готово» чужое: «Проверить» и «Проверить и утвердить»; '
        '«проверено»: «Утвердить»; заключение — у утверждающего', (
      tester,
    ) async {
      await _tall(tester);
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [
            _r('d', status: 'done', date: '2026-12-01'),
            _r('v', status: 'verified', date: '2026-12-02'),
          ],
          repo: _FakeRepo(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('approval_verify_d')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('approval_verify_approve_d')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('approval_approve_d')), findsNothing);
      expect(find.byKey(const ValueKey('approval_approve_v')), findsOneWidget);
      expect(find.byKey(const ValueKey('approval_verify_v')), findsNothing);
      expect(
        find.byKey(const ValueKey('approval_conclusion_v')),
        findsOneWidget,
      );
    });

    testWidgets('«четыре глаза»: свой результат — без кнопок утверждения и с '
        'объяснением; выключены — можно', (tester) async {
      await _tall(tester);
      final own = _r(
        'own',
        status: 'done',
        date: '2026-12-01',
        performedBy: 'head',
      );
      await tester.pumpWidget(
        _app(user: _head, records: [own], repo: _FakeRepo()),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('approval_verify_approve_own')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('approval_conclusion_own')),
        findsNothing,
      );
      expect(find.text(kFourEyesOwnResultText), findsOneWidget);
      // Проверить свой — можно (P3 ограничивает только утверждение).
      expect(find.byKey(const ValueKey('approval_verify_own')), findsOneWidget);

      await tester.pumpWidget(
        _app(user: _head, records: [own], repo: _FakeRepo(), fourEyes: false),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('approval_verify_approve_own')),
        findsOneWidget,
      );
      expect(find.text(kFourEyesOwnResultText), findsNothing);
    });

    testWidgets('только право проверки — только «Проверить»', (tester) async {
      await _tall(tester);
      final verifier = _user('ver', const ['analyses.read', 'analyses.verify']);
      await tester.pumpWidget(
        _app(
          user: verifier,
          records: [
            _r('d', status: 'done', date: '2026-12-01'),
            _r('v', status: 'verified', date: '2026-12-02'),
          ],
          repo: _FakeRepo(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('approval_verify_d')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('approval_verify_approve_d')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('approval_approve_v')), findsNothing);
      expect(find.byKey(const ValueKey('approval_conclusion_v')), findsNothing);
    });
  });

  group('Подтверждение сервером (awaitServerAck)', () {
    testWidgets('запись в пути — НЕ «утверждено» и без печати; ответил — '
        '«утверждено» и «Печать бланка»', (tester) async {
      await _tall(tester);
      final repo = _FakeRepo();
      final server = Completer<void>();
      repo.next = () => server.future;
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [_r('v', status: 'verified', date: '2026-12-02')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('approval_conclusion_v')),
        'Гипергликемия',
      );
      await tester.tap(find.byKey(const ValueKey('approval_approve_v')));
      await tester.pump();
      expect(repo.calls.single.$2, ResultStep.approve);
      expect(repo.calls.single.$3, 'Гипергликемия');
      expect(find.textContaining('ждём подтверждения'), findsOneWidget);
      expect(find.text(_confirmedText), findsNothing);
      expect(find.textContaining('Утверждено'), findsNothing);
      expect(find.byKey(const ValueKey('approval_print_v')), findsNothing);
      // Повторное нажатие, пока сервер молчит, второго шага не отправляет.
      final approveBtn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('approval_approve_v')),
      );
      expect(approveBtn.onPressed, isNull);

      server.complete();
      await tester.pumpAndSettle();
      expect(find.text(_confirmedText), findsOneWidget);
      expect(find.byKey(const ValueKey('approval_print_v')), findsWidgets);
      expect(
        find.textContaining('Утверждено (сервер подтвердил)'),
        findsOneWidget,
      );
    });

    testWidgets('сервер не подтвердил за отведённое время — НЕ утверждено, '
        'печати нет', (tester) async {
      await _tall(tester);
      final repo = _FakeRepo()
        ..next = () =>
            Future<void>.error(const WriteNotConfirmed('утверждение'));
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [_r('v', status: 'verified', date: '2026-12-02')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('approval_approve_v')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Сервер не подтвердил утверждение'),
        findsOneWidget,
      );
      expect(find.text(_confirmedText), findsNothing);
      expect(find.byKey(const ValueKey('approval_print_v')), findsNothing);
    });

    testWidgets('отказ (например, «четыре глаза» в транзакции) — причина '
        'словами, не утверждено', (tester) async {
      await _tall(tester);
      final repo = _FakeRepo()
        ..next = () =>
            Future<void>.error(const LabResultRefused(kFourEyesOwnResultText));
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [_r('d', status: 'done', date: '2026-12-02')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('approval_verify_approve_d')));
      await tester.pumpAndSettle();
      expect(find.text(kFourEyesOwnResultText), findsOneWidget);
      expect(find.text(_confirmedText), findsNothing);
      expect(find.byKey(const ValueKey('approval_print_d')), findsNothing);
    });

    testWidgets('проверка подтверждена — «проверено», печати нет', (
      tester,
    ) async {
      await _tall(tester);
      final repo = _FakeRepo();
      await tester.pumpWidget(
        _app(
          user: _head,
          records: [_r('d', status: 'done', date: '2026-12-02')],
          repo: repo,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('approval_verify_d')));
      await tester.pumpAndSettle();
      expect(repo.calls.single.$2, ResultStep.verify);
      expect(repo.calls.single.$3, isNull);
      expect(
        find.text('Проверено — сервер подтвердил. Ждёт утверждения.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('approval_print_d')), findsNothing);
    });
  });

  test(
    'awaitWriteConfirmed: молчащий сервер — WriteNotConfirmed, а не успех',
    () async {
      final never = Completer<void>().future;
      await expectLater(
        awaitWriteConfirmed(
          never,
          'утверждение',
          const Duration(milliseconds: 10),
          null,
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
    },
  );
}
