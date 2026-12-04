// Фаза 3 «Ибн Сина»: исправления по ревью фазы 3 (docs/ibn_sina/PHASE3.md,
// раздел «Ревью фазы 3 и исправления»).
//
// Что проверено здесь:
//  * неутверждённый результат лаборатории не идёт ни в график динамики, ни
//    во вход FIB-4/APRI, ни в контроль наблюдения (isUsable);
//  * снимок выдачи сверяется с утверждённым результатом — подменённые
//    подписант, значение, флаг или заключение видны (labSnapshotMismatches);
//  * реестр: бланк погашенного результата и бланк с чужим снимком —
//    «Недействителен», дубликата нет; действующий — «Выдан»;
//  * дата выдачи и QR первого бланка — серверное issued_at записи реестра,
//    а не часы рабочего места.

import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/lab_docs/data/lab_documents_repository.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/presentation/issued_documents_tab.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:cadmir/features/patients/presentation/patient_trend_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Результат лаборатории в статусе [status]: АЛТ [alt] (флаг high), АСТ и
/// тромбоциты — для FIB-4.
AnalysisRecord _lab(
  String id,
  String? status, {
  num alt = 40,
  String date = '2026-12-01',
  Map<String, dynamic> over = const <String, dynamic>{},
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'patient_id': 'p1',
  'full_name': 'Асанова Айгуль',
  'birth_year': 1970,
  'analysis_type': 'Биохимия',
  'analysis_type_id': 'bio',
  'template_version': 1,
  'date': date,
  'status': ?status,
  'results': <Map<String, dynamic>>[
    <String, dynamic>{
      'code': 'ALT',
      'name': 'АЛТ',
      'value': alt,
      'unit': 'Ед/л',
      'ref': <String, dynamic>{'high': 41},
      'flag': alt > 41 ? 'high' : 'normal',
    },
    <String, dynamic>{'code': 'AST', 'name': 'АСТ', 'value': 30},
    <String, dynamic>{'code': 'PLT', 'name': 'Тромбоциты', 'value': 200},
  ],
  if (status == 'approved') ...<String, dynamic>{
    'performed_by': 'tech',
    'performed_by_name': 'Лаборант Аня',
    'performed_at': DateTime.utc(2026, 12, 1, 5),
    'approved_by': 'head',
    'approved_by_name': 'Заведующая Ольга',
    'approved_position': 'Заведующая лабораторией',
    'approved_at': DateTime.utc(2026, 12, 1, 6),
    'study_no': 123,
    'study_year': 2026,
  },
  ...over,
});

const _brand = PdfBrand(title: 'Ибн Сина', subtitle: '');

Map<String, dynamic> _snapshotOf(AnalysisRecord r) => labBlankSnapshot(
  record: r,
  template: null,
  patient: LabBlankPatient.fromRecord(r),
  brand: _brand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

LabIssueRecord _issueOf(
  Map<String, dynamic> snapshot, {
  String id = 'ibs__docs-2026__42',
  String analysisId = 'a1',
  Object? issuedAt,
}) => LabIssueRecord.fromMap(id, <String, dynamic>{
  'number': '2026-000042',
  'kind': 'issue',
  'analysis_id': analysisId,
  'patient_id': 'p1',
  'issued_by_name': 'Лаборант Аня',
  'issued_at': ?issuedAt,
  'snapshot': snapshot,
});

void main() {
  group('Неутверждённый результат лаборатории в расчёты не идёт', () {
    test('модель: черновик, «готово», «проверено» — не годятся; утверждённый '
        'и запись «Цадмир» — как раньше', () {
      for (final st in ['draft', 'done', 'verified']) {
        final r = _lab('x', st);
        expect(r.unapprovedLabResult, isTrue, reason: st);
        expect(r.isUsable, isFalse, reason: st);
      }
      expect(_lab('x', 'approved').isUsable, isTrue);
      // «Цадмир»: статуса нет — годится, как всегда.
      expect(_lab('x', null).unapprovedLabResult, isFalse);
      expect(_lab('x', null).isUsable, isTrue);
    });

    test('график динамики: точка черновика (АЛТ 999) не рисуется', () {
      final series = buildTrendSeries(
        analyses: [
          _lab('a', 'approved', alt: 30, date: '2026-11-01'),
          _lab('b', 'approved', alt: 35, date: '2026-11-15'),
          _lab('d', 'draft', alt: 999, date: '2026-12-01'),
        ],
        fibroscans: const [],
        labWorkflow: true,
      );
      final alt = series.firstWhere((s) => s.code == 'ALT');
      expect(alt.points.map((p) => p.value), [30, 35]);
    });

    testWidgets('под графиком сказано, сколько неутверждённых не вошло; у '
        '«Цадмир» (0) строки нет', (tester) async {
      const series = [
        TrendSeries(
          code: 'ALT',
          name: 'АЛТ',
          points: [
            TrendPoint(dateIso: '2026-11-01', value: 30),
            TrendPoint(dateIso: '2026-11-15', value: 35),
          ],
        ),
      ];
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PatientTrendCard(series: series, unapprovedLeftOut: 2),
            ),
          ),
        ),
      );
      expect(find.text(trendUnapprovedLeftOutText(2)), findsOneWidget);
      expect(trendUnapprovedLeftOutText(2), contains('2 результата'));
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PatientTrendCard(series: series),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('trend_unapproved_left_out')),
        findsNothing,
      );
    });

    test('вход FIB-4: свежий черновик не заслоняет утверждённое значение', () {
      final inputs = collectFibrosisInputs(
        records: [
          _lab('a', 'approved', alt: 30, date: '2026-11-20'),
          _lab('d', 'done', alt: 999, date: '2026-12-01'),
        ],
        asOfIso: '2026-12-01',
      );
      final alt = inputs.values.firstWhere((v) => v.code == 'ALT');
      expect(alt.value, 30);
      expect(inputs.sources['ALT'], '2026-11-20');
    });
  });

  group('Снимок выдачи сверяется с утверждённым результатом', () {
    final approved = _lab('a1', 'approved', alt: 55);
    final good = _snapshotOf(approved);

    test('снимок по тому же результату — совпадает', () {
      expect(labSnapshotMismatches(good, approved), isEmpty);
    });

    Map<String, dynamic> forged(void Function(Map<String, dynamic>) f) {
      // Глубокая копия «как из Firestore»: карты и списки — новые.
      Object? copy(Object? v) => v is Map
          ? <String, dynamic>{
              for (final e in v.entries) '${e.key}': copy(e.value),
            }
          : v is List
          ? [for (final e in v) copy(e)]
          : v;
      final m = copy(good) as Map<String, dynamic>;
      f(m);
      return m;
    }

    test('подменённый подписант, значение, флаг, заключение — видно, что '
        'именно', () {
      final signer = forged((m) {
        ((m['signers'] as List)[1] as Map)['name'] = 'Главный врач Подставной';
      });
      expect(labSnapshotMismatches(signer, approved), ['подписанты']);

      final value = forged((m) {
        final rows = ((m['sections'] as List).first as Map)['rows'] as List;
        (rows.first as Map)['result'] = '999';
      });
      expect(labSnapshotMismatches(value, approved), ['значения']);

      final flag = forged((m) {
        final rows = ((m['sections'] as List).first as Map)['rows'] as List;
        (rows.first as Map).remove('flag');
      });
      expect(labSnapshotMismatches(flag, approved), ['значения']);

      final extraRow = forged((m) {
        final rows = ((m['sections'] as List).first as Map)['rows'] as List;
        rows.add(<String, dynamic>{
          'code': 'GGT',
          'name': 'ГГТ',
          'result': '5',
        });
      });
      expect(labSnapshotMismatches(extraRow, approved), ['значения']);

      final concl = forged((m) => m['conclusion'] = 'Норма');
      expect(labSnapshotMismatches(concl, approved), ['заключение']);

      final other = forged((m) => (m['analysis'] as Map)['id'] = 'a2');
      expect(labSnapshotMismatches(other, approved), ['другой результат']);
    });

    test('реестр: погашенный результат — бланк недействителен, с причиной', () {
      final issue = _issueOf(good);
      final voided = approved.copyWith(
        voided: true,
        voidReason: 'Ошибка ввода',
      );
      final v = labIssueValidity(issue, voided);
      expect(v.kind, LabIssueValidityKind.voided);
      expect(v.text, contains('Ошибка ввода'));
      expect(v.text, contains('недействителен'));
      expect(labIssueValidity(issue, approved).valid, isTrue);
      expect(labIssueValidity(issue, null).kind, LabIssueValidityKind.missing);
    });
  });

  group('Реестр «Выданные бланки»: действительность на плитке', () {
    final approved = _lab('a1', 'approved', alt: 55);
    final good = _snapshotOf(approved);

    Future<void> pump(
      WidgetTester tester, {
      required LabIssueRecord issue,
      required FutureOr<AnalysisRecord?> Function() analysis,
    }) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            labIssuesForPeriodProvider.overrideWith(
              (ref, range) async =>
                  LabIssuesPage(items: [issue], truncated: false),
            ),
            labIssueAnalysisProvider.overrideWith((ref, id) => analysis()),
          ],
          child: const MaterialApp(home: Scaffold(body: IssuedDocumentsTab())),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('результат погашен после выдачи — «Недействителен», причина '
        'словами, дубликата нет', (tester) async {
      await pump(
        tester,
        issue: _issueOf(good, issuedAt: DateTime.utc(2026, 12, 1, 7)),
        analysis: () =>
            approved.copyWith(voided: true, voidReason: 'Ошибка ввода'),
      );
      expect(find.text('Недействителен'), findsOneWidget);
      expect(find.text('Выдан'), findsNothing);
      expect(find.textContaining('Результат погашен'), findsOneWidget);
      expect(find.textContaining('Ошибка ввода'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsNothing);
    });

    testWidgets('снимок с подменённым подписантом — «Недействителен»', (
      tester,
    ) async {
      final bad = <String, dynamic>{
        ...good,
        'signers': <Map<String, dynamic>>[
          (good['signers'] as List).first as Map<String, dynamic>,
          <String, dynamic>{
            'role': 'approver',
            'label': 'Утвердил',
            'uid': 'head',
            'name': 'Главный врач Подставной',
          },
        ],
      };
      await pump(
        tester,
        issue: _issueOf(bad, issuedAt: DateTime.utc(2026, 12, 1, 7)),
        analysis: () => approved,
      );
      expect(find.text('Недействителен'), findsOneWidget);
      expect(find.textContaining('не совпадает'), findsOneWidget);
      expect(find.text('Печать дубликата'), findsNothing);
    });

    testWidgets('действующий результат — «Выдан» и «Печать дубликата»', (
      tester,
    ) async {
      await pump(
        tester,
        issue: _issueOf(good, issuedAt: DateTime.utc(2026, 12, 1, 7)),
        analysis: () => approved,
      );
      expect(find.text('Выдан'), findsOneWidget);
      expect(find.text('Недействителен'), findsNothing);
      expect(find.text('Печать дубликата'), findsOneWidget);
    });
  });

  group('Дата выдачи и QR — серверное issued_at записи реестра', () {
    final approved = _lab('a1', 'approved', alt: 55);
    final good = _snapshotOf(approved);

    test('первый бланк и дубликат печатают одну дату — дату реестра', () {
      // 03.12 20:30 UTC — это уже 04.12 по Бишкеку.
      final issue = _issueOf(good, issuedAt: DateTime.utc(2026, 12, 3, 20, 30));
      final first = labBlankContentFromIssue(
        issue,
        duplicate: false,
        printedDateLabel: '05.12.2026', // часы рабочего места сбиты
      )!;
      final dup = labBlankContentFromIssue(
        issue,
        duplicate: true,
        printedDateLabel: '10.12.2026',
      )!;
      expect(first.issuedLine, 'Дата выдачи: 04.12.2026');
      expect(first.qrPayload, 'IBS|2026-000042|04.12.2026');
      expect(first.printedLine, 'Дата печати: 04.12.2026');
      expect(dup.qrPayload, first.qrPayload);
      expect(dup.printedLine, 'Дубликат напечатан: 10.12.2026');
    });

    test('время выдачи сервером не подтверждено — печатать нечего', () {
      expect(
        labBlankContentFromIssue(
          _issueOf(good),
          duplicate: false,
          printedDateLabel: '04.12.2026',
        ),
        isNull,
      );
    });

    // Сторож: печать первого бланка не берёт дату с часов рабочего места.
    test('lab_blank_print.dart печатает выдачу из перечитанной записи '
        'реестра', () {
      final src = File(
        'lib/features/lab_docs/presentation/lab_blank_print.dart',
      ).readAsStringSync();
      expect(src, isNot(contains('issuedDateLabel: today')));
      expect(
        RegExp(r'labBlankContentFromIssue\(').allMatches(src).length,
        2,
        reason: 'первый бланк и дубликат — из записи реестра',
      );
      expect(src, contains('_docs.getIssue(w.issueId)'));
    });
  });
}
