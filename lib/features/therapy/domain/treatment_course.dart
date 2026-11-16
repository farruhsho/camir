/// Курс противовирусной терапии (ПВТ) и его контрольные точки.
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ СУЩНОСТЬ, а не строка в плане приёма. ПВТ при гепатите C —
/// это не назначение на сегодня, а курс на 8–24 недели с обязательными
/// контрольными точками, растянутыми на полгода. Врач держит их в голове или в
/// тетради, и теряется ровно последняя и самая важная — SVR12.
///
/// SVR12 (устойчивый вирусологический ответ через 12 недель после окончания
/// терапии) — это и есть КРИТЕРИЙ ИЗЛЕЧЕНИЯ. Пациент допил таблетки, чувствует
/// себя хорошо и перестаёт ходить; через 12 недель ему нужно сдать ПЦР, чтобы
/// врач вообще имел право назвать его излеченным. Без напоминания этот анализ
/// не сдаётся, и исход терапии остаётся неизвестным — при том, что лечение уже
/// оплачено и проведено.
///
/// Родительский проект (KO'Z SHIFO) знает назначения в рамках ОДНОГО визита —
/// для офтальмологии этого хватает. Для гепатологии нет: там курс, а не приём.
library;

/// Статусы курса.
const String kCourseePlanned = 'planned';
const String kCourseActive = 'active';
const String kCourseCompleted = 'completed';
const String kCourseStopped = 'stopped';

const Map<String, String> kCourseStatusLabels = <String, String>{
  kCourseePlanned: 'Запланирован',
  kCourseActive: 'Идёт',
  kCourseCompleted: 'Завершён',
  kCourseStopped: 'Прерван',
};

/// Разрешённые переходы. Из завершённого и прерванного выхода нет: курс —
/// свершившийся факт лечения, и «воскресить» его значит переписать историю.
/// Повторную терапию оформляют НОВЫМ курсом.
const Map<String, Set<String>> kCourseTransitions = <String, Set<String>>{
  kCourseePlanned: <String>{kCourseActive, kCourseStopped},
  kCourseActive: <String>{kCourseCompleted, kCourseStopped},
  kCourseCompleted: <String>{},
  kCourseStopped: <String>{},
};

bool canTransitionCourse(String from, String to) =>
    kCourseTransitions[from]?.contains(to) ?? false;

/// Типичные длительности ПВТ в неделях.
///
/// Не жёсткий список: схема зависит от генотипа, стадии фиброза и опыта
/// предыдущего лечения, поэтому произвольное число тоже принимается. Это
/// подсказка для ввода, а не медицинское правило — правило устанавливает врач.
const List<int> kCommonCourseWeeks = <int>[8, 12, 16, 24];

/// Курс терапии (коллекция Firestore `treatment_courses`).
class TreatmentCourse {
  const TreatmentCourse({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.mrn,
    required this.regimen,
    required this.weeks,
    required this.startIso,
    required this.status,
    this.icdCode,
    this.genotype,
    this.doctorUid,
    this.doctorName,
    this.stopReason,
    this.note,
    this.createdAt,
    this.actualEndIso,
  });

  final String id;
  final String patientId;
  final String patientName;
  final String? mrn;

  /// Схема терапии — препараты и дозы, как их назначил врач.
  ///
  /// Свободный текст намеренно: справочник схем ПВТ меняется быстрее, чем
  /// обновляется софт, и жёсткий список заставил бы врача выбирать «похожее»
  /// вместо того, что он действительно назначил.
  final String regimen;

  /// Длительность в неделях.
  final int weeks;

  /// Дата начала, ISO `YYYY-MM-DD`.
  final String startIso;

  final String status;

  /// Диагноз, по которому назначена терапия (МКБ-10).
  final String? icdCode;

  /// Генотип вируса — от него зависит схема и длительность.
  final String? genotype;

  final String? doctorUid;
  final String? doctorName;

  /// Причина прерывания — обязательна при [kCourseStopped].
  final String? stopReason;

  final String? note;
  final DateTime? createdAt;

  /// ФАКТИЧЕСКАЯ дата окончания терапии (`YYYY-MM-DD`), если курс закрыт.
  ///
  /// `null` у активных курсов и у закрытых до появления поля — тогда в расчёт
  /// идёт плановая дата, и расхождение остаётся неизвестным, а не выдумывается.
  final String? actualEndIso;

  String get statusLabel => kCourseStatusLabels[status] ?? status;

  bool get isActive => status == kCourseActive;
  bool get isCompleted => status == kCourseCompleted;
  bool get isStopped => status == kCourseStopped;

  /// ПЛАНОВАЯ дата окончания терапии (EOT) — от даты старта и числа недель.
  String get plannedEndIso => _addDays(startIso, weeks * 7);

  /// Дата окончания терапии, по которой считают SVR12.
  ///
  /// Фактическая, если курс закрыли и дата зафиксирована; иначе плановая.
  ///
  /// ЗАЧЕМ ФАКТИЧЕСКАЯ. Раньше была только плановая, и SVR12 всегда
  /// отсчитывался от неё. Курс редко заканчивается ровно в срок: препарат не
  /// пришёл, пациент пропустил приём, схему продлили. Отсчёт от плановой даты
  /// назначает контрольный ПЦР раньше, чем пройдут двенадцать недель от
  /// реального окончания, — и такой анализ для суждения об излечении
  /// НЕПРИГОДЕН. Пациента при этом объявят вылеченным или нет по негодной
  /// пробе.
  String get endIso => actualEndIso ?? plannedEndIso;

  /// Дата контроля SVR12 — через 12 недель ПОСЛЕ окончания терапии.
  ///
  /// Считается от окончания, а не от начала: это разные даты, и ошибка здесь
  /// означает анализ, сданный не вовремя, то есть непригодный для суждения об
  /// излечении.
  String get svr12Iso => _addDays(endIso, 12 * 7);

  /// Расходится ли фактическое окончание с плановым — на экране это стоит
  /// показать: по разнице видно, насколько курс сдвинулся.
  bool get endShifted => actualEndIso != null && actualEndIso != plannedEndIso;

  bool canMoveTo(String next) => canTransitionCourse(status, next);
}

/// Контрольная точка курса.
class CoursePoint {
  const CoursePoint({
    required this.kind,
    required this.dueIso,
    required this.label,
    required this.why,
  });

  final String kind;
  final String dueIso;
  final String label;

  /// Зачем эта точка — врачу и регистратуре нужно понимать, что они зовут
  /// пациента не «на всякий случай».
  final String why;
}

const String kPointWeek4 = 'week4';
const String kPointEot = 'eot';
const String kPointSvr12 = 'svr12';

/// Контрольные точки курса.
///
/// SVR12 появляется ТОЛЬКО у завершённого курса. У прерванного его нет по
/// определению: терапия не доведена до конца, и понятия «устойчивый ответ
/// через 12 недель после окончания» для неё не существует. Показать такую
/// точку значило бы позвать пациента на анализ, который нечего интерпретировать.
List<CoursePoint> coursePoints(TreatmentCourse c) {
  if (c.isStopped) return const <CoursePoint>[];
  return <CoursePoint>[
    CoursePoint(
      kind: kPointWeek4,
      dueIso: _addDays(c.startIso, 28),
      label: 'ПЦР на 4-й неделе',
      why: 'ранний вирусологический ответ — подтверждает, что схема работает',
    ),
    CoursePoint(
      kind: kPointEot,
      dueIso: c.endIso,
      label: 'ПЦР на окончании терапии',
      why: 'фиксирует ответ на момент завершения курса',
    ),
    if (c.isCompleted)
      CoursePoint(
        kind: kPointSvr12,
        dueIso: c.svr12Iso,
        label: 'ПЦР SVR12',
        why: 'КРИТЕРИЙ ИЗЛЕЧЕНИЯ: без него исход терапии остаётся неизвестным',
      ),
  ];
}

/// Проверяет курс перед сохранением.
String? validateCourse({
  required String regimen,
  required int weeks,
  required String startIso,
}) {
  if (regimen.trim().length < 3) {
    return 'Укажите схему терапии — препараты и дозы.';
  }
  if (weeks <= 0) return 'Длительность курса должна быть больше нуля.';
  // Верхняя граница — защита от опечатки «120» вместо «12»: курс длиннее года
  // это не ПВТ, а ошибка ввода, и она сдвинула бы SVR12 на годы вперёд.
  if (weeks > 72) {
    return 'Курс длиннее 72 недель — похоже на опечатку в числе недель.';
  }
  if (DateTime.tryParse(startIso) == null) {
    return 'Неверная дата начала курса.';
  }
  return null;
}

/// Причина прерывания обязательна: прерванный курс меняет тактику лечения, и
/// «почему» здесь важнее, чем сам факт.
bool isValidStopReason(String? reason) => (reason ?? '').trim().length >= 3;

/// Прибавляет дни к ISO-дате. Возвращает ISO `YYYY-MM-DD`.
String _addDays(String iso, int days) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  final r = DateTime(d.year, d.month, d.day + days);
  return '${r.year.toString().padLeft(4, '0')}-'
      '${r.month.toString().padLeft(2, '0')}-'
      '${r.day.toString().padLeft(2, '0')}';
}
