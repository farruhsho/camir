import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/date_range.dart';
import '../../analyses/data/analyses_repository.dart';
import '../../fibroscan/data/fibroscan_repository.dart';
import '../../fibroscan_refs/data/fibroscan_refs_repository.dart';
import '../../fibroscan_refs/domain/fibro_ref.dart';
import '../../therapy/data/courses_repository.dart';
import '../../therapy/domain/treatment_course.dart';
import '../domain/followup.dart';
import '../../../core/utils/error_reporter.dart';

/// Насколько глубоко смотрим в прошлое, собирая последние наблюдения.
///
/// Два года: пациент, у которого последнее исследование старше, из активного
/// наблюдения выпал — его возвращают не звонком из recall-листа, а отдельной
/// кампанией. Ограничение держит выборку конечной: без него запрос вырастал бы
/// вместе с архивом.
const int kFollowUpLookbackMonths = 24;

final followUpRepositoryProvider = Provider<FollowUpRepository>(
  (ref) => FollowUpRepository(ref),
);

/// Recall-лист: кого звать на контроль.
///
/// Читает журналы анализов и фиброскана за [kFollowUpLookbackMonths] и считает
/// план наблюдения (см. `followup.dart`). Своих коллекций не заводит: все даты
/// уже лежат в существующих записях, а ФИО и телефон денормализованы в них же,
/// поэтому картотеку целиком вычитывать не нужно.
class FollowUpRepository {
  FollowUpRepository(this._ref);

  final Ref _ref;

  Future<List<FollowUpTask>> tasks({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final range = DateRange(
      DateTime(today.year, today.month - kFollowUpLookbackMonths, today.day),
      today,
    );

    final analyses = await _ref
        .read(analysesRepositoryProvider)
        .listForPeriod(range);
    final fibroscans = await _ref
        .read(fibroscanRepositoryProvider)
        .listForPeriod(range.fromIso, range.toIso);

    // Справочник референсов нужен, чтобы определить стадию фиброза: от неё
    // зависит показание к АФП-скринингу. Если он недоступен, стадию НЕ
    // выдумываем — просто не будет задач на скрининг.
    List<FibroRef> refs = const <FibroRef>[];
    try {
      refs = await _ref.read(fibroscanRefsRepositoryProvider).list();
    } catch (e) {
      await reportError(e, module: 'followup', operation: 'fibro_refs');
    }

    final observations = collectObservations(
      analyses: analyses,
      fibroscans: fibroscans,
      stageOf: refs.isEmpty ? null : (lsm) => stageForLsm(lsm, refs),
    );

    final tasks = buildFollowUpTasks(observations, today: today);

    // SVR12 приходит из КУРСОВ терапии, а не из истории анализов: его дата
    // отсчитывается от окончания лечения. Сбой этого источника не должен
    // ронять весь recall-лист — остальные задачи остаются на месте.
    try {
      final courses = await _ref
          .read(coursesRepositoryProvider)
          .openAndRecent();
      final points =
          <
            ({
              String patientId,
              String patientName,
              String? phone,
              String dueIso,
              String regimen,
            })
          >[];
      for (final c in courses) {
        for (final p in coursePoints(c)) {
          if (p.kind != kPointSvr12) continue;
          points.add((
            patientId: c.patientId,
            patientName: c.patientName,
            // Телефон в курсе не денормализован: его возьмут из карты при
            // звонке. Подставлять сюда пусто честнее, чем гадать.
            phone: null,
            dueIso: p.dueIso,
            regimen: c.regimen,
          ));
        }
      }
      tasks.addAll(buildSvr12Tasks(points: points, today: today));
    } catch (e) {
      await reportError(e, module: 'followup', operation: 'courses');
    }

    // Пересортировка после слияния двух источников: просроченное вперёд.
    tasks.sort((a, b) => b.daysLate.compareTo(a.daysLate));
    return tasks;
  }
}

/// Задачи наблюдения на сегодня. keep-alive: экран обновляется кнопкой, а
/// пересчёт стоит нескольких запросов — дёргать его на каждую перерисовку
/// незачем.
final followUpTasksProvider = FutureProvider<List<FollowUpTask>>(
  (ref) => ref.watch(followUpRepositoryProvider).tasks(),
);
