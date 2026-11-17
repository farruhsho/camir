import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/fibroscan/data/fibroscan_repository.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:cadmir/features/fibroscan_refs/data/fibroscan_refs_repository.dart';
import 'package:cadmir/features/fibroscan_refs/domain/fibro_ref.dart';
import 'package:cadmir/features/followup/data/followup_repository.dart';
import 'package:cadmir/features/therapy/data/courses_repository.dart';
import 'package:cadmir/features/therapy/domain/treatment_course.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Analyses implements AnalysesRepository {
  _Analyses(this.records, {this.truncated = false});
  final List<AnalysisRecord> records;
  final bool truncated;
  @override
  Future<AnalysisRecordList> listForPeriod(
    DateRange range, {
    int limit = 0,
  }) async => AnalysisRecordList(
    List<AnalysisRecord>.of(records),
    truncated: truncated,
  );
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Fibro implements FibroscanRepository {
  _Fibro(this.records);
  final List<FibroscanRecord> records;
  @override
  Future<FibroscanRecordList> listForPeriod(String a, String b) async =>
      FibroscanRecordList(List<FibroscanRecord>.of(records));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Refs implements FibroscanRefsRepository {
  @override
  Future<List<FibroRef>> list() async => List<FibroRef>.from(kDefaultFibroRefs);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Courses implements CoursesRepository {
  _Courses(this.fail);
  final bool fail;
  @override
  Future<List<TreatmentCourse>> openAndRecent() async {
    if (fail) throw Exception('permission-denied');
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

ProviderContainer _c({
  required bool coursesFail,
  List<AnalysisRecord> analyses = const [],
  bool analysesTruncated = false,
  List<FibroscanRecord> fibroscans = const [],
}) => ProviderContainer(
  overrides: [
    analysesRepositoryProvider.overrideWithValue(
      _Analyses(analyses, truncated: analysesTruncated),
    ),
    fibroscanRepositoryProvider.overrideWithValue(_Fibro(fibroscans)),
    fibroscanRefsRepositoryProvider.overrideWithValue(_Refs()),
    coursesRepositoryProvider.overrideWithValue(_Courses(coursesFail)),
  ],
);

AnalysisRecord _analysis(
  String id, {
  String? patientId,
  bool voided = false,
  String date = '2026-10-01',
}) => AnalysisRecord(
  id: id,
  patientId: patientId,
  fullName: 'Омурбеков Азамат',
  birthYear: 1980,
  analysisType: 'АЛТ',
  result: '40',
  date: date,
  voided: voided,
  voidReason: voided ? 'ошибка ввода' : null,
);

FibroscanRecord _scan(String id, {String? patientId, bool voided = false}) =>
    FibroscanRecord(
      id: id,
      patientId: patientId,
      fullName: 'Разовый Пациент',
      birthYear: 1975,
      date: '2026-09-15',
      diagnosis: 'ВГС',
      lsm: 6.1,
      voided: voided,
      voidReason: voided ? 'ошибка ввода' : null,
    );

Future<FollowUpList> _tasks(ProviderContainer c) =>
    c.read(followUpRepositoryProvider).tasks(now: DateTime(2026, 11, 17));

void main() {
  test('сбой чтения курсов -> список неполный', () async {
    final c = _c(coursesFail: true);
    addTearDown(c.dispose);
    final list = await _tasks(c);
    expect(list.isComplete, isFalse);
    expect(list.failedSources.single, contains('курсы терапии'));
  });
  test('курсы прочитаны, их нет -> список полный', () async {
    final c = _c(coursesFail: false);
    addTearDown(c.dispose);
    final list = await _tasks(c);
    expect(list.isComplete, isTrue);
    expect(list.tasks, isEmpty);
    expect(list.unlinkedCount, 0);
  });

  // Разовая запись без карты — штатный сценарий (Фиброскан «Разовая запись»,
  // ручной ввод анализа). Раньше она попадала в failedSources, и плашка
  // «Список НЕПОЛНЫЙ … Обновите экран» горела в любой работающей клинике
  // всегда — настоящий сбой чтения терялся в ней лишним пунктом.
  test('записи без карты — НЕ сбой чтения: список полный, но они '
      'перечислены отдельно', () async {
    final c = _c(
      coursesFail: false,
      analyses: [
        _analysis('a-free'),
        _analysis('a-linked', patientId: 'p1'),
        // Погашенная запись без карты — не «потерянный пациент»: она
        // аннулирована и в контроль не должна была попасть.
        _analysis('a-voided', voided: true),
      ],
      fibroscans: [
        _scan('f-free'),
        _scan('f-linked', patientId: 'p2'),
        _scan('f-voided', voided: true),
      ],
    );
    addTearDown(c.dispose);
    final list = await _tasks(c);
    expect(list.isComplete, isTrue);
    expect(list.failedSources, isEmpty);
    expect(list.unlinkedCount, 2);
    expect(list.unlinkedAnalyses.map((r) => r.id), ['a-free']);
    expect(list.unlinkedFibroscans.map((r) => r.id), ['f-free']);
    expect(list.unlinkedIsLowerBound, isFalse);
  });

  test('настоящий сбой не смешан с записями без карты', () async {
    final c = _c(
      coursesFail: true,
      analyses: [_analysis('a-free')],
      fibroscans: [_scan('f-free')],
    );
    addTearDown(c.dispose);
    final list = await _tasks(c);
    expect(list.isComplete, isFalse);
    // В перечне сбоев — только курсы, без «записей без карты».
    expect(list.failedSources.single, contains('курсы терапии'));
    expect(list.unlinkedCount, 2);
  });

  test(
    'усечённая выборка -> число записей без карты — нижняя граница',
    () async {
      final c = _c(
        coursesFail: false,
        analyses: [_analysis('a-free')],
        analysesTruncated: true,
      );
      addTearDown(c.dispose);
      final list = await _tasks(c);
      expect(list.isComplete, isFalse);
      expect(list.failedSources.single, contains('история анализов'));
      expect(list.unlinkedCount, 1);
      expect(list.unlinkedIsLowerBound, isTrue);
    },
  );
}
