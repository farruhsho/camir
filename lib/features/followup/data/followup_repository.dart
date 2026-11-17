import 'dart:async';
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
import '../../../core/constants/period_scan.dart';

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

  Future<FollowUpList> tasks({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final range = DateRange(
      DateTime(today.year, today.month - kFollowUpLookbackMonths, today.day),
      today,
    );

    // Источники, которые не прочитались ИЛИ прочитались не полностью. Пустой
    // recall-лист и recall-лист, собранный не из всех источников, выглядят
    // одинаково — и читаются как «все контроли в срок». Для списка, по
    // которому ВОЗВРАЩАЮТ пациентов на контрольный ПЦР и АФП-скрининг, это
    // худший из возможных ответов.
    final failed = <String>[];

    // ЧЕТЫРЕ ИСТОЧНИКА ЧИТАЮТСЯ ОДНОВРЕМЕННО: анализы за 24 месяца,
    // фибросканы, справочник порогов и курсы терапии. Ни один не нужен
    // другому, а шли они по очереди — recall-лист открывался за время их
    // суммы. Теперь ждём самый медленный.
    //
    // Окно recall — 24 месяца, а выборки ограничены потолком и отдают САМЫЕ
    // СВЕЖИЕ записи. Для recall-листа это ровно наоборот нужному:
    // отбрасываются самые старые, то есть пациенты, которых не видели дольше
    // всех — именно те, ради кого список и существует. Молчать нельзя: пустая
    // строка читается как «все контроли в срок».
    final sources = await Future.wait<Object?>(<Future<Object?>>[
      _ref.read(analysesRepositoryProvider).listForPeriod(range),
      _ref
          .read(fibroscanRepositoryProvider)
          .listForPeriod(range.fromIso, range.toIso),
      _ref.read(fibroscanRefsRepositoryProvider).list().catchError((Object e) {
        unawaited(reportError(e, module: 'followup', operation: 'fibro_refs'));
        return <FibroRef>[];
      }),
      _readCourses(),
    ]);

    final analyses = sources[0] as AnalysisRecordList;
    final fibroscans = sources[1] as FibroscanRecordList;
    final refs = sources[2] as List<FibroRef>;
    // null — курсы НЕ прочитались (см. [_readCourses]).
    final courses = sources[3] as List<TreatmentCourse>?;

    // Упор в потолок — по признаку выборки, а не по длине разобранного
    // списка: если хоть один документ не разобрался, длина меньше потолка,
    // и усечение раньше пропускалось.
    if (analyses.truncated || analyses.length >= kPeriodScanCeiling) {
      failed.add(
        'история анализов (прочитаны только последние $kPeriodScanCeiling '
        'записей — самые давние пациенты могли не попасть в список)',
      );
    }
    if (fibroscans.truncated || fibroscans.length >= kPeriodScanCeiling) {
      failed.add('история фибросканов (прочитаны не все записи)');
    }
    // Нечитаемые документы выпадают из выборки: пациент, у которого
    // единственный анализ повреждён, молча пропал бы из recall-листа.
    final unreadable = analyses.unreadable + fibroscans.unreadable;
    if (unreadable > 0) {
      failed.add('повреждённые записи — $unreadable шт.');
    }
    // Записи без карты пациента в контроль не попадают: контроль ведётся по
    // карте. Раньше они пропадали молча — теперь видно, сколько их и что
    // делать.
    final noCard =
        analyses.where((r) => !r.voided && (r.patientId ?? '').isEmpty).length +
        fibroscans
            .where((r) => !r.voided && (r.patientId ?? '').isEmpty)
            .length;
    if (noCard > 0) {
      failed.add(
        'записи без карты пациента — $noCard шт. (контроль ведётся по '
        'карте: привяжите их к картам)',
      );
    }
    if (refs.isEmpty) failed.add('справочник стадий фиброза');

    final observations = collectObservations(
      analyses: analyses,
      fibroscans: fibroscans,
      stageOf: refs.isEmpty ? null : (lsm) => stageForLsm(lsm, refs),
    );

    final tasks = buildFollowUpTasks(
      observations,
      today: today,
      afpThreshold: afpScreeningThreshold(refs),
    );

    // SVR12 приходит из КУРСОВ терапии, а не из истории анализов: его дата
    // отсчитывается от окончания лечения. Сбой этого источника не должен
    // ронять весь recall-лист — остальные задачи остаются на месте, — но
    // обязан попасть в перечень непрочитанного: иначе пустой список без
    // единой задачи SVR12 выглядит как «все контроли в срок».
    if (courses == null) {
      failed.add('курсы терапии (контроль SVR12)');
    } else {
      try {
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
        // Сами курсы прочитаны выше; здесь могла упасть только сборка точек.
        failed.add('контроль SVR12 (курсы терапии)');
        await reportError(e, module: 'followup', operation: 'svr12_points');
      }
    }

    // Пересортировка после слияния двух источников: просроченное вперёд.
    tasks.sort((a, b) => b.daysLate.compareTo(a.daysLate));
    return FollowUpList(tasks: tasks, failedSources: failed);
  }

  /// Курсы терапии для SVR12; `null` — прочитать не удалось.
  ///
  /// ЗАЧЕМ null, А НЕ ПУСТОЙ СПИСОК. Раньше сбой (сеть, правила, индекс)
  /// превращался в `<TreatmentCourse>[]`, а он неотличим от «завершённых
  /// курсов нет». Пометку о неполноте ставил только `catch` вокруг сборки
  /// точек, который сбой ЧТЕНИЯ не видит. Итог: ни одной задачи SVR12, ни
  /// красной плашки, и экран «все контроли в срок» — пациента не звали на
  /// подтверждение излечения, и никто об этом не знал.
  Future<List<TreatmentCourse>?> _readCourses() async {
    try {
      return await _ref.read(coursesRepositoryProvider).openAndRecent();
    } catch (e, st) {
      unawaited(
        reportError(e, module: 'followup', operation: 'courses', stack: st),
      );
      return null;
    }
  }
}

/// Recall-лист вместе с перечнем источников, которые НЕ прочитались.
///
/// Раньше метод отдавал просто список задач, и упавший источник молча исчезал
/// из него: без справочника стадий не появлялись задачи на АФП-скрининг, без
/// курсов — контроль SVR12. Экран при этом говорил «все контроли в срок».
/// Пациент, которого не вернули на контрольный ПЦР, об этом не узнает, и
/// узнать об этом должен был хотя бы врач.
class FollowUpList {
  const FollowUpList({required this.tasks, this.failedSources = const []});

  final List<FollowUpTask> tasks;

  /// Человекочитаемые названия непрочитанных источников.
  final List<String> failedSources;

  bool get isComplete => failedSources.isEmpty;
}

/// Задачи наблюдения на сегодня. keep-alive: экран обновляется кнопкой, а
/// пересчёт стоит нескольких запросов — дёргать его на каждую перерисовку
/// незачем.
final followUpTasksProvider = FutureProvider<FollowUpList>(
  (ref) => ref.watch(followUpRepositoryProvider).tasks(),
);
