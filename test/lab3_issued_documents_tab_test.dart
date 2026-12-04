// Фаза 3 «Ибн Сина», группа D: вкладка «Выданные бланки» (реестр).
//
// Что проверено: усечённый список сказан словами ПЕРВЫМ; у выдачи со
// снимком — «Печать дубликата», у записи прежнего пути — объяснение, почему
// дубликата нет; поиск по ФИО — среди прочитанного за период и это
// сказано; поиск по номеру — во всём реестре, и «не выдавался» говорится
// только там, где искали везде.

import 'dart:async';

import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/lab_docs/data/lab_documents_repository.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/presentation/issued_documents_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

LabIssueRecord _issue(String number, String name, {String id = 'i1'}) =>
    LabIssueRecord.fromMap(id, <String, dynamic>{
      'number': number,
      'kind': 'issue',
      'analysis_id': 'an1',
      'patient_id': 'p1',
      'issued_by_name': 'Регистратор Р.',
      'issued_at': DateTime.utc(2026, 12, 4, 6),
      'snapshot': <String, dynamic>{
        'patient': <String, dynamic>{'full_name': name},
        'analysis': <String, dynamic>{'title': 'Анализ мочи'},
        'study': <String, dynamic>{'number': 'IBS-26-000123'},
      },
    });

final LabIssueRecord _legacy = LabIssueRecord.fromMap('old1', <String, dynamic>{
  'number': '2026-000007',
  'kind': 'analysis_result',
  'entity_id': 'an0',
  'patient_name': 'Сидоров С.',
  'issued_at': DateTime.utc(2026, 12, 3, 6),
});

Future<void> _pump(
  WidgetTester tester, {
  required LabIssuesPage page,
  List<LabIssueRecord> byNumber = const <LabIssueRecord>[],
}) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        labIssuesForPeriodProvider.overrideWith((ref, range) async => page),
        labIssuesByNumberProvider.overrideWith((ref, n) async => byNumber),
        // Действительность бланка (ревью фазы 3) проверяется по результату
        // с сервера; здесь — «ещё проверяется»: этот тест о реестре, а
        // отметки «Недействителен» — в lab3_review_fixes_test.dart.
        labIssueAnalysisProvider.overrideWith(
          (ref, id) => Completer<AnalysisRecord?>().future,
        ),
      ],
      child: const MaterialApp(home: Scaffold(body: IssuedDocumentsTab())),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('усечённый реестр — сказано первым; дубликат только у выдачи '
      'со снимком', (tester) async {
    await _pump(
      tester,
      page: LabIssuesPage(
        items: [_issue('2026-000042', 'Иванов Иван'), _legacy],
        truncated: true,
      ),
    );
    expect(find.textContaining('больше, чем прочитано'), findsOneWidget);
    expect(
      find.textContaining('НЕ значит, что его не выдавали'),
      findsOneWidget,
    );
    expect(find.text('Бланк № 2026-000042'), findsOneWidget);
    expect(find.text('Иванов Иван'), findsOneWidget);
    expect(find.textContaining('исследование № IBS-26-000123'), findsOneWidget);
    expect(find.text('Печать дубликата'), findsOneWidget);
    // Прежний путь: виден, но дубликат не печатается — и сказано почему.
    expect(find.text('Бланк № 2026-000007'), findsOneWidget);
    expect(find.textContaining('Выдан прежним путём'), findsOneWidget);
    // Плашка об усечении стоит ВЫШЕ списка.
    expect(
      tester.getTopLeft(find.textContaining('больше, чем прочитано')).dy,
      lessThan(tester.getTopLeft(find.text('Бланк № 2026-000042')).dy),
    );
  });

  testWidgets('поиск по ФИО — среди прочитанного за период, и это сказано', (
    tester,
  ) async {
    await _pump(
      tester,
      page: LabIssuesPage(
        items: [
          _issue('2026-000042', 'Иванов Иван'),
          _issue('2026-000043', 'Петров Пётр', id: 'i2'),
        ],
        truncated: false,
      ),
    );
    await tester.enterText(find.byType(TextField), 'иванов');
    await tester.pumpAndSettle();
    expect(find.text('Иванов Иван'), findsOneWidget);
    expect(find.text('Петров Пётр'), findsNothing);

    await tester.enterText(find.byType(TextField), 'Сидоров');
    await tester.pumpAndSettle();
    expect(find.textContaining('совпадений нет'), findsOneWidget);
    expect(find.textContaining('только по выбранному периоду'), findsOneWidget);
  });

  testWidgets('поиск по номеру — во всём реестре; «не выдавался» — только '
      'здесь', (tester) async {
    await _pump(
      tester,
      page: const LabIssuesPage(items: <LabIssueRecord>[], truncated: true),
    );
    await tester.enterText(find.byType(TextField), '2026-000099');
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Бланка № 2026-000099 в реестре клиники нет — такой номер не '
        'выдавался.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('номер найден — запись и пометка «во всём реестре»', (
    tester,
  ) async {
    await _pump(
      tester,
      page: const LabIssuesPage(items: <LabIssueRecord>[], truncated: false),
      byNumber: [_issue('2026-000042', 'Иванов Иван')],
    );
    await tester.enterText(find.byType(TextField), '2026-000042');
    await tester.pumpAndSettle();
    expect(find.text('Иванов Иван'), findsOneWidget);
    expect(find.textContaining('во всём реестре клиники'), findsOneWidget);
  });

  testWidgets('пустой период без усечения — «выдач нет»', (tester) async {
    await _pump(
      tester,
      page: const LabIssuesPage(items: <LabIssueRecord>[], truncated: false),
    );
    expect(find.textContaining('Выдач за период'), findsOneWidget);
  });

  test('поиск: номер, ФИО (ё/е, регистр), номер исследования', () {
    final r = _issue('2026-000042', 'Алёшин Пётр');
    expect(labIssueMatches(r, ''), isTrue);
    expect(labIssueMatches(r, 'алешин'), isTrue);
    expect(labIssueMatches(r, '000042'), isTrue);
    expect(labIssueMatches(r, 'IBS-26-000123'), isTrue);
    expect(labIssueMatches(r, 'Иванов'), isFalse);
    expect(looksLikeDocumentNumber('2026-000042'), isTrue);
    expect(looksLikeDocumentNumber(' 2026-1000000 '), isTrue);
    expect(looksLikeDocumentNumber('Иванов'), isFalse);
    expect(looksLikeDocumentNumber('IBS-26-000123'), isFalse);
  });

  test('запись реестра: дубликат ведёт к выдаче, прежний путь — никуда', () {
    final dup = LabIssueRecord.fromMap('i1__dup1', <String, dynamic>{
      'number': '2026-000042',
      'kind': 'reprint',
      'ref_issue_id': 'i1',
    });
    expect(dup.duplicateSourceId, 'i1');
    expect(_issue('2026-000042', 'И').duplicateSourceId, 'i1');
    expect(_legacy.duplicateSourceId, isNull);
    expect(_legacy.isLegacy, isTrue);
    expect(_legacy.patientName, 'Сидоров С.');
    // Выдача без снимка (повреждена) — дубликат не печатается.
    final bare = LabIssueRecord.fromMap('i9', <String, dynamic>{
      'number': '2026-000009',
      'kind': 'issue',
    });
    expect(bare.duplicateSourceId, isNull);
  });
}
