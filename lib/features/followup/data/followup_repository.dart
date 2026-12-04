import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart'
    show kModAnalyses, kModFibroscan, kModTherapy;
import '../../../core/auth/module_access.dart';
import '../../../core/utils/date_range.dart';
import '../../analyses/data/analyses_repository.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../fibroscan/data/fibroscan_repository.dart';
import '../../fibroscan/domain/fibroscan_record.dart';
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

/// Какие источники recall-листа подключены клинике: модули «Лаборатория»,
/// «Фиброскан» и «Противовирусная терапия».
typedef FollowUpSources = ({bool analyses, bool fibroscan, bool therapy});

/// Все источники подключены — как у гепатологического центра.
const FollowUpSources kAllFollowUpSources = (
  analyses: true,
  fibroscan: true,
  therapy: true,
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

  /// [sources] — подключённые модули-источники. Не подключённый источник НЕ
  /// читается и сбоем НЕ считается: его коллекцию закрывают правила, и
  /// раньше отказ по ней ронял весь список (анализы, фибросканы) или вешал
  /// красную плашку «не прочитано» (курсы, справочник стадий) — у клиники,
  /// которая эту функцию просто не покупала. Задач из такого источника нет,
  /// и это не «все в срок по нему», а «этот контроль клиника не ведёт».
  /// Сбой ПОДКЛЮЧЁННОГО источника по-прежнему делает список неполным.
  Future<FollowUpList> tasks({
    DateTime? now,
    FollowUpSources sources = kAllFollowUpSources,
  }) async {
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
    //
    // Не подключённый модуль подставляет пустую выборку, а не запрос:
    // справочник стадий — часть модуля «Фиброскан» и без него не нужен.
    final read = await Future.wait<Object?>(<Future<Object?>>[
      sources.analyses
          ? _ref.read(analysesRepositoryProvider).listForPeriod(range)
          : Future.value(AnalysisRecordList(<AnalysisRecord>[])),
      sources.fibroscan
          ? _ref
                .read(fibroscanRepositoryProvider)
                .listForPeriod(range.fromIso, range.toIso)
          : Future.value(FibroscanRecordList(<FibroscanRecord>[])),
      sources.fibroscan
          ? _ref.read(fibroscanRefsRepositoryProvider).list().catchError((
              Object e,
            ) {
              unawaited(
                reportError(e, module: 'followup', operation: 'fibro_refs'),
              );
              return <FibroRef>[];
            })
          : Future.value(const <FibroRef>[]),
      sources.therapy ? _readCourses() : Future.value(null),
    ]);

    final analyses = read[0] as AnalysisRecordList;
    final fibroscans = read[1] as FibroscanRecordList;
    final refs = read[2] as List<FibroRef>;
    // null — курсы НЕ прочитались (см. [_readCourses]) или модуль терапии не
    // подключён; различаем ниже по [sources].
    final courses = read[3] as List<TreatmentCourse>?;

    // Упор в потолок — по признаку выборки, а не по длине разобранного
    // списка: если хоть один документ не разобрался, длина меньше потолка,
    // и усечение раньше пропускалось.
    final analysesShort =
        analyses.truncated || analyses.length >= kPeriodScanCeiling;
    final fibroscansShort =
        fibroscans.truncated || fibroscans.length >= kPeriodScanCeiling;
    if (analysesShort) {
      failed.add(
        'история анализов (прочитаны только последние $kPeriodScanCeiling '
        'записей — самые давние пациенты могли не попасть в список)',
      );
    }
    if (fibroscansShort) {
      failed.add('история фибросканов (прочитаны не все записи)');
    }
    // Нечитаемые документы выпадают из выборки: пациент, у которого
    // единственный анализ повреждён, молча пропал бы из recall-листа.
    final unreadable = analyses.unreadable + fibroscans.unreadable;
    if (unreadable > 0) {
      failed.add('повреждённые записи — $unreadable шт.');
    }
    // Записи без карты пациента в контроль не попадают: контроль ведётся по
    // карте. Но это НЕ сбой чтения, и в [failed] они больше не идут. Раньше
    // шли — а разовая запись без карты штатна (Фиброскан «Разовая запись»,
    // ручной ввод анализа), поэтому в любой работающей клинике плашка
    // «Список НЕПОЛНЫЙ … Обновите экран» горела всегда: обновление её не
    // убирало, «Никого звать не нужно» не появлялось никогда. К красной
    // плашке привыкали, и настоящий сбой (курсы SVR12, справочник стадий)
    // терялся лишним пунктом той же фразы. Теперь записи без карты едут
    // отдельным списком: экран показывает их спокойной плашкой с кнопкой
    // «Привязать» — не прячет, но и не выдаёт за сбой.
    // Погашенный и заменённый редакцией (фаза 4) из учёта выбыли —
    // привязывать их к карте незачем.
    final unlinkedAnalyses = <AnalysisRecord>[
      for (final r in analyses)
        if (!r.outOfUse && (r.patientId ?? '').isEmpty) r,
    ];
    final unlinkedFibroscans = <FibroscanRecord>[
      for (final r in fibroscans)
        if (!r.voided && (r.patientId ?? '').isEmpty) r,
    ];
    // Пустой справочник — сбой, только если фиброскан подключён: без модуля
    // справочник не читали, и стадии считать не из чего.
    if (sources.fibroscan && refs.isEmpty) {
      failed.add('справочник стадий фиброза');
    }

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
    //
    // Модуль терапии не подключён — курсы не читались (`null`), задач SVR12
    // нет, и это не сбой.
    if (sources.therapy && courses == null) {
      failed.add('курсы терапии (контроль SVR12)');
    } else if (courses != null) {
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
    return FollowUpList(
      tasks: tasks,
      failedSources: failed,
      unlinkedAnalyses: unlinkedAnalyses,
      unlinkedFibroscans: unlinkedFibroscans,
      // Выборка усечена или часть документов не разобралась — записей без
      // карты может быть больше, чем найдено: экран скажет «не меньше».
      unlinkedIsLowerBound: analysesShort || fibroscansShort || unreadable > 0,
    );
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
  const FollowUpList({
    required this.tasks,
    this.failedSources = const [],
    this.unlinkedAnalyses = const [],
    this.unlinkedFibroscans = const [],
    this.unlinkedIsLowerBound = false,
  });

  final List<FollowUpTask> tasks;

  /// Человекочитаемые названия источников, которые НЕ прочитались или
  /// прочитались не полностью. Только сбои: записи без карты сюда не входят
  /// (см. [unlinkedAnalyses]).
  final List<String> failedSources;

  /// Непогашенные анализы окна наблюдения, не привязанные к карте. В контроле
  /// они не учтены — контроль ведётся по карте, — но это прочитанные записи,
  /// а не сбой: экран показывает их отдельно и даёт привязать.
  final List<AnalysisRecord> unlinkedAnalyses;

  /// То же для исследований фиброскана.
  final List<FibroscanRecord> unlinkedFibroscans;

  /// Выборка была неполной, и записей без карты может быть больше найденных.
  final bool unlinkedIsLowerBound;

  int get unlinkedCount => unlinkedAnalyses.length + unlinkedFibroscans.length;

  bool get isComplete => failedSources.isEmpty;
}

/// Задачи наблюдения на сегодня. keep-alive: экран обновляется кнопкой, а
/// пересчёт стоит нескольких запросов — дёргать его на каждую перерисовку
/// незачем.
///
/// Источники — по модулям клиники (см. [FollowUpRepository.tasks]); смена
/// модулей пересчитывает список.
final followUpTasksProvider = FutureProvider<FollowUpList>((ref) {
  final FollowUpSources sources = (
    analyses: ref.watch(moduleOnProvider(kModAnalyses)),
    fibroscan: ref.watch(moduleOnProvider(kModFibroscan)),
    therapy: ref.watch(moduleOnProvider(kModTherapy)),
  );
  return ref.watch(followUpRepositoryProvider).tasks(sources: sources);
});
