// Наблюдение у клиники без части модулей-источников.
//
// ЗАЧЕМ. Выключенный модуль закрыт в правилах, и запрос к его коллекции даёт
// отказ. Раньше recall-лист читал все четыре источника всегда: отказ по
// анализам или фибросканам ронял весь список, а по курсам и справочнику
// стадий вешал красную «Список НЕПОЛНЫЙ» — у клиники, которая эту функцию
// просто не покупала. Не подключённый источник не читается и сбоем не
// считается; сбой подключённого — по-прежнему неполный список.
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/analyses/data/analyses_repository.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/fibroscan/data/fibroscan_repository.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:cadmir/features/fibroscan_refs/data/fibroscan_refs_repository.dart';
import 'package:cadmir/features/fibroscan_refs/domain/fibro_ref.dart';
import 'package:cadmir/features/followup/data/followup_repository.dart';
import 'package:cadmir/features/therapy/data/courses_repository.dart';
import 'package:cadmir/features/therapy/domain/treatment_course.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:flutter_test/flutter_test.dart';

/// Какие коллекции закрыты «правилами» и какие запросы были сделаны.
class _Rules {
  _Rules(this.closed);
  final Set<String> closed;
  final calls = <String>[];

  void hit(String collection) {
    calls.add(collection);
    if (closed.contains(collection)) {
      throw Exception('permission-denied: $collection');
    }
  }
}

class _Analyses implements AnalysesRepository {
  _Analyses(this.rules);
  final _Rules rules;
  @override
  Future<AnalysisRecordList> listForPeriod(
    DateRange range, {
    int limit = 0,
  }) async {
    rules.hit('analyses');
    return AnalysisRecordList(<AnalysisRecord>[]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Fibro implements FibroscanRepository {
  _Fibro(this.rules);
  final _Rules rules;
  @override
  Future<FibroscanRecordList> listForPeriod(String a, String b) async {
    rules.hit('fibroscan');
    return FibroscanRecordList(<FibroscanRecord>[]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Refs implements FibroscanRefsRepository {
  _Refs(this.rules);
  final _Rules rules;
  @override
  Future<List<FibroRef>> list() async {
    rules.hit('fibroscan_refs');
    return List<FibroRef>.from(kDefaultFibroRefs);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Courses implements CoursesRepository {
  _Courses(this.rules);
  final _Rules rules;
  @override
  Future<List<TreatmentCourse>> openAndRecent() async {
    rules.hit('treatment_courses');
    return <TreatmentCourse>[];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

ProviderContainer _c(_Rules rules, {Clinic? clinic}) => ProviderContainer(
  overrides: [
    analysesRepositoryProvider.overrideWithValue(_Analyses(rules)),
    fibroscanRepositoryProvider.overrideWithValue(_Fibro(rules)),
    fibroscanRefsRepositoryProvider.overrideWithValue(_Refs(rules)),
    coursesRepositoryProvider.overrideWithValue(_Courses(rules)),
    if (clinic != null)
      currentClinicProvider.overrideWith((ref) => Stream.value(clinic)),
  ],
);

final _now = DateTime(2026, 11, 17);

void main() {
  test('только анализы: фиброскан, справочник и курсы не читаются, '
      'список полный', () async {
    final rules = _Rules({'fibroscan', 'fibroscan_refs', 'treatment_courses'});
    final c = _c(rules);
    addTearDown(c.dispose);
    final list = await c
        .read(followUpRepositoryProvider)
        .tasks(
          now: _now,
          sources: (analyses: true, fibroscan: false, therapy: false),
        );
    expect(rules.calls, ['analyses']);
    expect(list.isComplete, isTrue);
    expect(list.failedSources, isEmpty);
  });

  test('без лаборатории: анализы не читаются, остальное — да', () async {
    final rules = _Rules({'analyses'});
    final c = _c(rules);
    addTearDown(c.dispose);
    final list = await c
        .read(followUpRepositoryProvider)
        .tasks(
          now: _now,
          sources: (analyses: false, fibroscan: true, therapy: true),
        );
    expect(rules.calls, isNot(contains('analyses')));
    expect(
      rules.calls,
      containsAll(<String>['fibroscan', 'fibroscan_refs', 'treatment_courses']),
    );
    expect(list.isComplete, isTrue);
  });

  // Обратная сторона: подключённый источник, который не прочитался, —
  // по-прежнему неполный список, а не «модуль выключен».
  test('сбой ПОДКЛЮЧЁННЫХ курсов -> список неполный', () async {
    final rules = _Rules({'treatment_courses'});
    final c = _c(rules);
    addTearDown(c.dispose);
    final list = await c
        .read(followUpRepositoryProvider)
        .tasks(now: _now, sources: kAllFollowUpSources);
    expect(list.isComplete, isFalse);
    expect(list.failedSources.single, contains('курсы терапии'));
  });

  test('провайдер берёт источники из модулей клиники', () async {
    final rules = _Rules({'fibroscan', 'fibroscan_refs', 'treatment_courses'});
    // Явный список версии 2: всё, кроме фиброскана и терапии.
    final clinic = Clinic.fromMap(<String, dynamic>{
      'id': 'c1',
      'name': 'Глазной центр',
      'type': 'ophthalmology',
      'modules': <String>[
        for (final k in kAllModules)
          if (k != kModFibroscan && k != kModTherapy) k,
      ],
      'modules_v': kModulesSchemaVersion,
    });
    expect(clinic.has(kModFibroscan), isFalse);
    expect(clinic.has(kModTherapy), isFalse);
    // Модули берутся только у клиники ТЕКУЩЕЙ сессии (module_access.dart).
    final prevScope = ClinicScope.current;
    ClinicScope.current = 'c1';
    addTearDown(() => ClinicScope.current = prevScope);
    final c = _c(rules, clinic: clinic);
    addTearDown(c.dispose);
    // Сначала — документ клиники: пока он не загружен, модули считаются
    // включёнными (как и меню), и это проверяет другой слой — правила.
    await c.read(currentClinicProvider.future);
    final list = await c.read(followUpTasksProvider.future);
    expect(rules.calls, ['analyses']);
    expect(list.isComplete, isTrue);
  });
}
