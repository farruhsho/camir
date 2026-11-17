import '../../analyses/domain/analysis_record.dart';
import '../../fibroscan/domain/fibroscan_record.dart';
import '../../fibroscan_refs/domain/fibro_ref.dart';

/// План диспансерного наблюдения и recall-лист «кого звать».
///
/// Зачем это здесь. Пациент с хроническим гепатитом наблюдается годами по
/// протоколу: контрольная эластометрия раз в год, ПЦР на терапии каждые
/// 3–6 месяцев, АЛТ/АСТ каждые полгода, при выраженном фиброзе — АФП-скрининг
/// ГЦК. Пациент, не пришедший на контроль, — это одновременно потерянный
/// клинический результат и потерянный чек.
///
/// Ни один из 34 модулей D-Clinics такого не содержит: их «напоминания» — про
/// ПРЕДСТОЯЩИЙ приём, то есть про того, кто уже записался. Здесь наоборот —
/// система сама находит тех, кто НЕ записался и должен был.
///
/// Данные для расчёта уже есть: дата последнего фиброскана и его стадия, даты
/// последних анализов по видам. Ничего нового собирать не нужно.

/// Что именно просрочено.
enum FollowUpKind {
  /// Контрольная эластометрия (фиброскан).
  elastography,

  /// Контроль вирусной нагрузки (ПЦР).
  viralLoad,

  /// Контроль трансаминаз (АЛТ/АСТ).
  transaminases,

  /// АФП-скрининг гепатоцеллюлярной карциномы при выраженном фиброзе.
  afpScreening,

  /// Повтор эластометрии: последняя серия не годится для вывода стадии.
  ///
  /// Отдельный вид, а не «просроченная эластометрия», потому что причина
  /// другая и срок другой: исследование СДЕЛАНО, но IQR/Med вышел за 30 % —
  /// асцит, ожирение, узкие межрёберья. Ждать год до планового контроля
  /// нельзя: именно по стадии решают, нужен ли пациенту скрининг рака печени.
  unreliableElastography,

  /// SVR12 — ПЦР через 12 недель после окончания противовирусной терапии.
  ///
  /// Единственная точка, которая не выводится из истории анализов: она
  /// привязана к КУРСУ терапии, а не к предыдущему исследованию. Пациент допил
  /// таблетки, чувствует себя хорошо и перестаёт ходить — а без этого анализа
  /// врач не имеет права назвать его излеченным, при том что лечение уже
  /// проведено и оплачено.
  svr12,
}

extension FollowUpKindInfo on FollowUpKind {
  String get label => switch (this) {
    FollowUpKind.elastography => 'Контрольная эластометрия',
    FollowUpKind.viralLoad => 'Контроль вирусной нагрузки (ПЦР)',
    FollowUpKind.transaminases => 'Контроль АЛТ/АСТ',
    FollowUpKind.afpScreening => 'АФП-скрининг ГЦК',
    FollowUpKind.unreliableElastography =>
      'Повтор эластометрии — серия ненадёжна',
    FollowUpKind.svr12 => 'ПЦР SVR12 — подтверждение излечения',
  };

  /// Интервал наблюдения в месяцах.
  ///
  /// Значения — типовые для хронических вирусных гепатитов. Клиника может
  /// вести пациента по другому протоколу, поэтому это НАПОМИНАНИЕ, а не
  /// назначение: система подсказывает, кого стоит позвать, решение за врачом.
  int get months => switch (this) {
    FollowUpKind.elastography => 12,
    FollowUpKind.viralLoad => 6,
    FollowUpKind.transaminases => 6,
    FollowUpKind.afpScreening => 6,
    // Повтор зовут сразу: исследование уже сделано, но стадию по нему вывести
    // нельзя, а от стадии зависит показание к скринингу ГЦК. Ноль означает
    // «срок наступил в день исследования».
    FollowUpKind.unreliableElastography => 0,
    // SVR12 не «через N месяцев после прошлого раза»: его дата берётся из
    // курса терапии (окончание + 12 недель), а не считается от предыдущего
    // анализа. Значение здесь техническое и в расчёте не участвует.
    FollowUpKind.svr12 => 0,
  };
}

/// Насколько срочно звать.
enum FollowUpUrgency {
  /// Срок прошёл.
  overdue,

  /// Подходит в ближайшие 30 дней.
  soon,
}

/// Одна задача recall-листа.
class FollowUpTask {
  const FollowUpTask({
    required this.patientId,
    required this.patientName,
    this.phone,
    required this.kind,
    required this.lastDateIso,
    required this.dueDateIso,
    required this.daysLate,
    this.note,
  });

  final String patientId;
  final String patientName;
  final String? phone;
  final FollowUpKind kind;

  /// Когда исследование делали в последний раз.
  final String lastDateIso;

  /// Когда его следовало повторить.
  final String dueDateIso;

  /// Дней просрочки; отрицательное — срок ещё не наступил.
  final int daysLate;

  /// Уточнение («стадия F4» и т.п.).
  final String? note;

  bool get isOverdue => daysLate > 0;

  FollowUpUrgency get urgency =>
      isOverdue ? FollowUpUrgency.overdue : FollowUpUrgency.soon;

  /// Подпись срока: «просрочено на 42 дня» / «через 12 дней».
  String get dueLabel {
    if (daysLate > 0) return 'просрочено на $daysLate ${_days(daysLate)}';
    if (daysLate == 0) return 'срок сегодня';
    final left = -daysLate;
    return 'через $left ${_days(left)}';
  }

  static String _days(int n) {
    final n100 = n % 100;
    if (n100 >= 11 && n100 <= 14) return 'дней';
    return switch (n % 10) {
      1 => 'день',
      2 || 3 || 4 => 'дня',
      _ => 'дней',
    };
  }
}

/// Стадии фиброза, при которых нужен АФП-скрининг ГЦК.
///
/// Остались для записей, где ЧИСЛА нет, а подпись стадии есть (снимок
/// заключения без LSM, перенос из бумажного журнала). Как основной критерий
/// подписи не годятся — см. [kAdvancedFibrosisLsmMin].
const Set<String> kAdvancedFibrosisStages = <String>{'F3', 'F4'};

/// Порог жёсткости печени (кПа), с которого показан АФП-скрининг ГЦК.
///
/// ПОЧЕМУ ЧИСЛО, А НЕ НАЗВАНИЕ СТАДИИ. Показание проверялось строгим
/// сравнением подписи бэнда: `kAdvancedFibrosisStages.contains(label)`, где
/// label — это `FibroRef.label` из справочника клиники. Справочник правится
/// без кода, и администратор, переименовавший «F3» в «F3 (выраженный)», МОЛЧА
/// отключал скрининг рака печени всем таким пациентам. Ни ошибки, ни пустого
/// списка — просто задачи перестали появляться.
///
/// 9.5 кПа — нижняя граница F3 для вирусных гепатитов, та же, что в
/// `kDefaultFibroRefs`. Это клиническое решение, выраженное в единицах
/// прибора, а не в названии, которое кто-то может переписать.
const num kAdvancedFibrosisLsmMin = 9.5;

/// Показан ли АФП-скрининг по последней эластометрии.
///
/// Решает ЧИСЛО, когда оно есть; подпись стадии — только когда числа нет.
/// Направление подстраховки выбрано осознанно: лишняя задача на скрининг
/// стоит одного визита, пропущенная — пропущенного рака печени.
bool needsAfpScreening({
  required num? lsm,
  required String? stageLabel,
  num threshold = kAdvancedFibrosisLsmMin,
}) {
  if (lsm != null) return lsm >= threshold;
  return stageLabel != null && kAdvancedFibrosisStages.contains(stageLabel);
}

/// Порог скрининга ГЦК с учётом справочника клиники.
///
/// ЗАЧЕМ. Константа 9.5 кПа не знала о справочнике: если клиника опустила
/// нижнюю границу F3 (другой аппарат, гепатит B — пороги ниже), пациент с LSM
/// 9.0 получал подпись «F3», а скрининга рака печени — нет. Подпись и
/// показание расходились в опасную сторону.
///
/// Справочник может ПОНИЗИТЬ порог, но не поднять выше 9.5: для скрининга ГЦК
/// пропущенный пациент обходится дороже лишнего визита. Если клиника подняла
/// границу F3, пациенты с LSM от 9.5 всё равно остаются под скринингом.
///
/// Бэнд F3 ищется по подписи, а если её переименовали — по положению: второй
/// сверху бэнд фиброза. На подпись одну полагаться нельзя — с этого дефект и
/// начинался.
num afpScreeningThreshold(List<FibroRef> refs) {
  final bands =
      refs.where((r) => r.kind == kFibroKindFibrosis && r.min != null).toList()
        ..sort((a, b) => a.min!.compareTo(b.min!));
  if (bands.isEmpty) return kAdvancedFibrosisLsmMin;
  final byLabel = bands.where(
    (b) => b.label.trim().toUpperCase().replaceAll(' ', '').startsWith('F3'),
  );
  final num? clinicF3 = byLabel.isNotEmpty
      ? byLabel.first.min
      : (bands.length >= 3 ? bands[bands.length - 2].min : null);
  if (clinicF3 == null || clinicF3 <= 0) return kAdvancedFibrosisLsmMin;
  return clinicF3 < kAdvancedFibrosisLsmMin
      ? clinicF3
      : kAdvancedFibrosisLsmMin;
}

/// Наблюдения одного пациента, из которых считается план.
class PatientObservations {
  const PatientObservations({
    required this.patientId,
    required this.patientName,
    this.phone,
    this.lastElastographyIso,
    this.lastFibrosisLsm,
    this.unreliableElastographyIso,
    this.lastFibrosisStage,
    this.lastViralLoadIso,
    this.lastTransaminaseIso,
    this.lastAfpIso,
  });

  final String patientId;
  final String patientName;
  final String? phone;

  final String? lastElastographyIso;

  /// Стадия последнего фиброскана (`F0-F1`…`F4`) — от неё зависит, нужен ли
  /// АФП-скрининг.
  final String? lastFibrosisStage;

  /// Дата последней эластометрии, серия которой НЕ ГОДИТСЯ для вывода стадии
  /// (IQR/Med > 30 %). `null` — последняя серия надёжна.
  final String? unreliableElastographyIso;

  /// Жёсткость печени (кПа) последней эластометрии.
  ///
  /// Хранится рядом с подписью стадии, потому что показание к скринингу
  /// решается ЧИСЛОМ: подпись правится в справочнике клиники, число — нет.
  final num? lastFibrosisLsm;

  final String? lastViralLoadIso;
  final String? lastTransaminaseIso;
  final String? lastAfpIso;
}

/// Строит задачи SVR12 из завершённых курсов терапии.
///
/// Отдельная функция, а не ветка в [buildFollowUpTasks]: остальные задачи
/// выводятся из истории ИССЛЕДОВАНИЙ («давно не делали»), а SVR12 привязан к
/// КУРСУ («прошло 12 недель после окончания терапии»). Смешать их в одном
/// цикле — значит начать считать дату SVR12 от последнего ПЦР, а это уже
/// другая, неверная дата.
///
/// [points] — контрольные точки курсов (см. `coursePoints`): прерванные курсы
/// туда не попадают, потому что SVR12 для них не определён.
List<FollowUpTask> buildSvr12Tasks({
  required List<
    ({
      String patientId,
      String patientName,
      String? phone,
      String dueIso,
      String regimen,
    })
  >
  points,
  required DateTime today,
  int horizonDays = 30,
}) {
  final out = <FollowUpTask>[];
  for (final p in points) {
    final due = DateTime.tryParse(p.dueIso);
    if (due == null) continue;
    final daysLate = DateTime(
      today.year,
      today.month,
      today.day,
    ).difference(DateTime(due.year, due.month, due.day)).inDays;
    if (daysLate < -horizonDays) continue; // ещё рано звать
    out.add(
      FollowUpTask(
        patientId: p.patientId,
        patientName: p.patientName,
        phone: p.phone,
        kind: FollowUpKind.svr12,
        // «Последний раз» для SVR12 — это окончание терапии: именно от него
        // отсчитывается срок, и именно его называют пациенту.
        lastDateIso: p.dueIso,
        dueDateIso: p.dueIso,
        daysLate: daysLate,
        note: p.regimen,
      ),
    );
  }
  return out;
}

/// Строит recall-лист.
///
/// [today] передаётся явно — расчёт обязан быть детерминированным и
/// тестируемым. [horizonDays] — насколько вперёд заглядывать (по умолчанию 30:
/// «эта неделя плюс запас», чтобы регистратура успела дозвониться).
///
/// Задача создаётся ТОЛЬКО когда исследование уже делали хотя бы раз: система
/// напоминает о ПОВТОРЕ по протоколу, а не назначает обследование пациенту,
/// которого никто не вёл. Иначе в списке оказалась бы вся картотека.
List<FollowUpTask> buildFollowUpTasks(
  List<PatientObservations> patients, {
  required DateTime today,
  int horizonDays = 30,
  num afpThreshold = kAdvancedFibrosisLsmMin,
}) {
  final out = <FollowUpTask>[];

  void consider(
    PatientObservations p,
    FollowUpKind kind,
    String? lastIso, {
    String? note,
  }) {
    if (lastIso == null || lastIso.isEmpty) return;
    final last = DateTime.tryParse(lastIso);
    if (last == null) return;
    final due = DateTime(last.year, last.month + kind.months, last.day);
    final daysLate = DateTime(
      today.year,
      today.month,
      today.day,
    ).difference(DateTime(due.year, due.month, due.day)).inDays;
    if (daysLate < -horizonDays) return; // ещё рано напоминать
    out.add(
      FollowUpTask(
        patientId: p.patientId,
        patientName: p.patientName,
        phone: p.phone,
        kind: kind,
        lastDateIso: lastIso,
        dueDateIso: _iso(due),
        daysLate: daysLate,
        note: note,
      ),
    );
  }

  for (final p in patients) {
    consider(
      p,
      FollowUpKind.elastography,
      p.lastElastographyIso,
      note: p.lastFibrosisStage == null
          ? null
          : 'последняя стадия ${p.lastFibrosisStage}',
    );
    // Последняя серия ненадёжна — зовём на повтор немедленно, не дожидаясь
    // планового года: без стадии не возникает показания к скринингу ГЦК.
    final bad = p.unreliableElastographyIso;
    if (bad != null) {
      consider(p, FollowUpKind.unreliableElastography, bad);
    }
    consider(p, FollowUpKind.viralLoad, p.lastViralLoadIso);
    consider(p, FollowUpKind.transaminases, p.lastTransaminaseIso);

    // АФП-скрининг — только при выраженном фиброзе. Для F0–F2 он не показан, и
    // тянуть таких пациентов в список значит утопить в шуме тех, кому он нужен.
    if (needsAfpScreening(
      lsm: p.lastFibrosisLsm,
      stageLabel: p.lastFibrosisStage,
      threshold: afpThreshold,
    )) {
      consider(
        p,
        FollowUpKind.afpScreening,
        // Если АФП не сдавали ни разу, отсчитываем от эластометрии, которая и
        // установила выраженный фиброз: именно с неё возникло показание.
        p.lastAfpIso ?? p.lastElastographyIso,
        note: 'стадия ${p.lastFibrosisStage}',
      );
    }
  }

  // Сначала самые просроченные — регистратура звонит сверху вниз.
  out.sort((a, b) {
    final c = b.daysLate.compareTo(a.daysLate);
    return c != 0 ? c : a.patientName.compareTo(b.patientName);
  });
  return out;
}

/// Собирает наблюдения пациентов из журналов анализов и фиброскана.
///
/// [stageOf] вычисляет стадию фиброза по LSM (справочник живёт в Firestore,
/// поэтому передаётся снаружи, а домен остаётся чистым).
/// Записи без привязки к карте пропускаются: позвонить «висячей» записи нельзя.
///
/// [patients] необязателен: ФИО и телефон денормализованы в самих записях, так
/// что recall-лист строится БЕЗ вычитывания всей картотеки. Карта-справочник
/// нужна лишь для актуализации (в карте телефон могли поменять после анализа).
List<PatientObservations> collectObservations({
  required List<AnalysisRecord> analyses,
  required List<FibroscanRecord> fibroscans,
  Map<String, ({String name, String? phone})> patients =
      const <String, ({String name, String? phone})>{},
  String Function(num lsm)? stageOf,
}) {
  final byId = <String, _Acc>{};

  _Acc accFor(String id, {String? fallbackName, String? fallbackPhone}) {
    final p = patients[id];
    return byId.putIfAbsent(
      id,
      () => _Acc(
        name: p?.name ?? fallbackName ?? '—',
        phone: p?.phone ?? fallbackPhone,
      ),
    );
  }

  for (final f in fibroscans) {
    final id = f.patientId;
    if (id == null || id.isEmpty) continue;
    // Погашенная запись не определяет ни дату последней эластометрии, ни
    // стадию. Она аннулирована как ошибочная, а от стадии зависит показание к
    // АФП-скринингу ГЦК: по ней решают, вызывать пациента или нет. Графики
    // динамики погашенное уже отсеивают (trend.dart) — recall-лист отсеивал
    // не везде, и это был пропуск той же правки.
    if (f.voided) continue;
    final a = accFor(id, fallbackName: f.fullName);
    final reliable = isFibroStageDerivable(f.iqrMed);

    // ДАТА последней эластометрии — по любой непогашенной записи: исследование
    // состоялось, и плановый отсчёт идёт от него.
    if (_isNewer(f.date, a.elastography)) {
      a.elastography = f.date;
      // Ненадёжная последняя серия — сама по себе повод позвать на повтор.
      // Раньше этого не было: обещание «вернёт пациента на повторное
      // исследование» жило в комментарии, а кода за ним не стояло.
      a.unreliableScan = reliable ? null : f.date;
    }

    // СТАДИЯ — только по надёжной серии, и считается ОТДЕЛЬНОЙ датой.
    //
    // Раньше стадия писалась в той же ветке, что и дата, то есть более свежий
    // НЕНАДЁЖНЫЙ скан затирал стадию предыдущего надёжного: пациент с циррозом
    // приходил на контроль, серия выходила с IQR/Med 35 % — и он молча
    // пропадал из АФП-скрининга ГЦК до следующего планового напоминания через
    // год. Для наблюдения за раком печени это худший возможный исход.
    final lsm = f.lsm;
    if (reliable && lsm != null && _isNewer(f.date, a.stageDate)) {
      a.stageDate = f.date;
      a.lsm = lsm;
      a.stage = stageOf == null ? null : stageOf(lsm);
    }
  }

  for (final r in analyses) {
    final id = r.patientId;
    if (id == null || id.isEmpty) continue;
    // Пустой результат — исследование назначено, но не выполнено: как точка
    // отсчёта наблюдения оно не годится.
    //
    // Погашенная запись не годится тоже: она аннулирована как ошибочная, и
    // считать её последним контролем значит отложить настоящий вызов
    // пациента на полгода. Для фиброскана этот фильтр добавили, а для
    // анализов пропустили — в домене для обоих есть `isUsable`.
    if (!r.isUsable) continue;
    final a = accFor(id, fallbackName: r.fullName, fallbackPhone: r.phone);
    final t = r.analysisType.toUpperCase();
    if (t.contains('ПЦР')) {
      if (_isNewer(r.date, a.viralLoad)) a.viralLoad = r.date;
    }
    if (t.contains('АЛТ') || t.contains('АСТ') || t.contains('БИОХИМИЯ')) {
      if (_isNewer(r.date, a.transaminases)) a.transaminases = r.date;
    }
    if (t.contains('АФП')) {
      if (_isNewer(r.date, a.afp)) a.afp = r.date;
    }
  }

  return [
    for (final e in byId.entries)
      PatientObservations(
        patientId: e.key,
        patientName: e.value.name,
        phone: e.value.phone,
        lastElastographyIso: e.value.elastography,
        lastFibrosisStage: e.value.stage,
        lastFibrosisLsm: e.value.lsm,
        unreliableElastographyIso: e.value.unreliableScan,
        lastViralLoadIso: e.value.viralLoad,
        lastTransaminaseIso: e.value.transaminases,
        lastAfpIso: e.value.afp,
      ),
  ];
}

class _Acc {
  _Acc({required this.name, this.phone});
  final String name;
  final String? phone;
  String? elastography;

  /// Дата последней НАДЁЖНОЙ серии — отдельно от даты последнего скана.
  /// Стадия принадлежит ей, а не самому свежему исследованию.
  String? stageDate;

  /// Дата последней эластометрии, по которой стадию вывести НЕЛЬЗЯ.
  /// `null` — последняя серия надёжна.
  String? unreliableScan;

  String? stage;

  /// Жёсткость последней НАДЁЖНОЙ эластометрии (кПа). Ненадёжная серия и
  /// погашенная запись сюда не попадают — по ним стадию не выводят.
  num? lsm;
  String? viralLoad;
  String? transaminases;
  String? afp;
}

/// ISO-даты сравниваются лексикографически.
bool _isNewer(String candidate, String? current) =>
    current == null || candidate.compareTo(current) > 0;

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
