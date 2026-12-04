import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/fibrosis_index.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/followup/domain/followup.dart';
import 'package:flutter_test/flutter_test.dart';

/// Заменённый редакцией результат выбывает из расчётов, графиков, контроля
/// наблюдения и выгрузки ТАК ЖЕ, как погашенный (фаза 4, PLAN §2.5).
///
/// Врач, исправивший АЛТ 900 на 90, не должен увидеть 900 на кривой, во
/// входе FIB-4/APRI или в журнале без пометки: по этим цифрам решают о
/// терапии. Утверждённая редакция встаёт на место заменённой; пока она не
/// утверждена, не считается ничего (как у любого результата лаборатории).

AnalysisValue _v(String code, num value) =>
    AnalysisValue(code: code, name: code, value: value);

/// Утверждённая запись лаборатории с панелью [values].
AnalysisRecord _lab({
  required String id,
  required String date,
  required List<AnalysisValue> values,
  String status = 'approved',
  String type = 'Биохимия печени',
  String? supersededById,
  String? supersedesId,
  int? revision,
  bool voided = false,
}) => AnalysisRecord.fromJson(<String, dynamic>{
  'id': id,
  'patient_id': 'p1',
  'full_name': 'Иванов Иван',
  'birth_year': 1970,
  'analysis_type': type,
  'analysis_type_id': 'liver',
  'template_version': 1,
  'date': date,
  'order_id': 'o1',
  'status': status,
  'results': [for (final v in values) v.toMap()],
  'voided': voided,
  'superseded_by_id': ?supersededById,
  'supersedes_id': ?supersedesId,
  'revision': ?revision,
  'correction_reason': supersedesId == null ? null : 'ошибка ввода',
});

void main() {
  final old = _lab(
    id: 'r1',
    date: '2026-12-01',
    values: [_v('ALT', 900), _v('AST', 50)],
    supersededById: 'r2',
  );
  final revApproved = _lab(
    id: 'r2',
    date: '2026-12-01',
    values: [_v('ALT', 90), _v('AST', 50)],
    supersedesId: 'r1',
    revision: 2,
  );
  final revDraft = _lab(
    id: 'r2',
    date: '2026-12-01',
    values: [_v('ALT', 90), _v('AST', 50)],
    status: 'draft',
    supersedesId: 'r1',
    revision: 2,
  );
  final cbc = _lab(
    id: 'cbc',
    date: '2026-12-01',
    type: 'ОАК',
    values: [_v('PLT', 150)],
  );

  group('Вход FIB-4/APRI', () {
    test('заменённое значение не берётся; утверждённая редакция — берётся', () {
      final fib = collectFibrosisInputs(
        records: [old, revApproved, cbc],
        asOfIso: '2026-12-02',
      );
      final alt = fib.values.firstWhere((v) => v.code.toUpperCase() == 'ALT');
      expect(alt.value, 90);
    });

    test('редакция ещё не утверждена — АЛТ нет вовсе (не 900)', () {
      final fib = collectFibrosisInputs(
        records: [old, revDraft, cbc],
        asOfIso: '2026-12-02',
      );
      expect(fib.values.where((v) => v.code.toUpperCase() == 'ALT'), isEmpty);
    });
  });

  group('График динамики', () {
    test('точки заменённого на кривой нет', () {
      final series = buildTrendSeries(
        analyses: [
          old,
          revApproved,
          _lab(id: 'r0', date: '2026-06-01', values: [_v('ALT', 120)]),
        ],
        fibroscans: const [],
        labWorkflow: true,
      );
      final alt = series.firstWhere((s) => s.code == 'ALT');
      expect(alt.points.map((p) => p.value), unorderedEquals([120, 90]));
    });

    test('без утверждённой редакции — только прежние утверждённые точки', () {
      final series = buildTrendSeries(
        analyses: [old, revDraft],
        fibroscans: const [],
        labWorkflow: true,
      );
      expect(series.where((s) => s.code == 'ALT'), isEmpty);
    });
  });

  group('Контроль наблюдения', () {
    test('заменённый не считается последним контролем трансаминаз', () {
      final obs = collectObservations(
        analyses: [old, revDraft],
        fibroscans: const [],
      );
      expect(obs.where((o) => o.lastTransaminaseIso != null), isEmpty);
      final withRev = collectObservations(
        analyses: [old, revApproved],
        fibroscans: const [],
      );
      expect(withRev.single.lastTransaminaseIso, '2026-12-01');
    });
  });

  group('Журнал анализов (PDF и Excel)', () {
    test('заменённый — пометка вместо значения, как у погашенного', () {
      expect(
        journalResultCell(old, null, labWorkflow: true),
        'ЗАМЕНЁН РЕДАКЦИЕЙ 2',
      );
      expect(journalRetiredMark(old), 'ЗАМЕНЁН РЕДАКЦИЕЙ 2');
      final voided = _lab(
        id: 'rv',
        date: '2026-12-01',
        values: [_v('ALT', 1)],
        voided: true,
      );
      expect(journalRetiredMark(voided), startsWith('ПОГАШЕНО'));
      expect(journalRetiredMark(revApproved), isNull);
    });

    test('Excel: значение рядом с пометкой — из копии без пометок', () {
      final cell = journalResultCell(
        old.withoutRetirementMarks(),
        null,
        labWorkflow: true,
      );
      expect(cell, contains('900'));
      expect(cell, isNot(contains('ЗАМЕНЁН')));
    });

    test('редакция названа номером — рядом в журнале стоит заменённая', () {
      expect(
        journalResultCell(revApproved, null, labWorkflow: true),
        endsWith('РЕДАКЦИЯ 2'),
      );
      expect(
        journalResultCell(revDraft, null, labWorkflow: true),
        allOf(contains('НЕ УТВЕРЖДЁН'), endsWith('РЕДАКЦИЯ 2')),
      );
    });
  });
}
