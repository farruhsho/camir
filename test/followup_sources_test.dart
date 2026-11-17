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
  @override
  Future<AnalysisRecordList> listForPeriod(
    DateRange range, {
    int limit = 0,
  }) async => AnalysisRecordList(<AnalysisRecord>[]);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Fibro implements FibroscanRepository {
  @override
  Future<FibroscanRecordList> listForPeriod(String a, String b) async =>
      FibroscanRecordList(<FibroscanRecord>[]);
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

ProviderContainer _c({required bool coursesFail}) => ProviderContainer(
  overrides: [
    analysesRepositoryProvider.overrideWithValue(_Analyses()),
    fibroscanRepositoryProvider.overrideWithValue(_Fibro()),
    fibroscanRefsRepositoryProvider.overrideWithValue(_Refs()),
    coursesRepositoryProvider.overrideWithValue(_Courses(coursesFail)),
  ],
);

void main() {
  test('сбой чтения курсов -> список неполный', () async {
    final c = _c(coursesFail: true);
    addTearDown(c.dispose);
    final list = await c
        .read(followUpRepositoryProvider)
        .tasks(now: DateTime(2026, 11, 17));
    expect(list.isComplete, isFalse);
    expect(list.failedSources.single, contains('курсы терапии'));
  });
  test('курсы прочитаны, их нет -> список полный', () async {
    final c = _c(coursesFail: false);
    addTearDown(c.dispose);
    final list = await c
        .read(followUpRepositoryProvider)
        .tasks(now: DateTime(2026, 11, 17));
    expect(list.isComplete, isTrue);
    expect(list.tasks, isEmpty);
  });
}
