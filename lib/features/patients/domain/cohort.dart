/// Когортный регистр по нозологии.
///
/// ЗАЧЕМ. «Сколько у нас пациентов с ВГС на терапии» — операционная единица
/// работы гепатоцентра: от неё зависит закупка препаратов, планирование
/// контрольных точек и разговор с минздравом. Вопрос был назван неотвечаемым
/// ещё в первом разборе конкурента и остался таким.
///
/// Формально фильтр по коду МКБ на экране картотеки существовал, но считал он
/// по ЗАГРУЖЕННЫМ 300 картам: «ВГС: 12» означало «12 среди первых трёхсот».
/// Это тот же класс молчаливой лжи, что был в поиске, и для цифры, которую
/// несут наружу, он опаснее — на неё ссылаются.
///
/// Поэтому счётчики здесь считаются АГРЕГАЦИЕЙ на сервере, а не длиной
/// загруженного списка.
library;

/// Строка регистра: нозология, сколько пациентов и сколько из них на терапии.
class CohortLine {
  const CohortLine({
    required this.icdCode,
    required this.title,
    required this.patients,
    required this.onTherapy,
  });

  final String icdCode;

  /// Человеческое название из справочника МКБ; при отсутствии — сам код.
  final String title;

  /// Всего пациентов с этим диагнозом.
  final int patients;

  /// Из них с ИДУЩИМ курсом терапии.
  ///
  /// `null` — курсы посчитать не удалось. Ноль здесь был бы ложью: «никто не
  /// лечится» и «мы не смогли посмотреть» — разные утверждения, и второе
  /// нельзя выдавать за первое в цифре, которую понесут в отчёт.
  final int? onTherapy;

  /// Доля пациентов когорты, получающих терапию.
  double? get therapyShare {
    final t = onTherapy;
    if (t == null || patients == 0) return null;
    return t / patients;
  }

  bool get hasTherapyData => onTherapy != null;
}

/// Собирает регистр из серверных счётчиков.
///
/// [patientsByIcd] — сколько карт с каждым кодом (агрегация `count()`).
/// [activeCoursesByIcd] — сколько ИДУЩИХ курсов с каждым кодом; `null`, если
/// источник недоступен.
/// [titleOf] — название кода из справочника.
///
/// Коды, по которым нет ни одного пациента, в регистр не попадают: нулевая
/// строка в списке нозологий — это шум, а не информация.
List<CohortLine> buildCohorts({
  required Map<String, int> patientsByIcd,
  Map<String, int>? activeCoursesByIcd,
  required String Function(String code) titleOf,
}) {
  final out = <CohortLine>[
    for (final e in patientsByIcd.entries)
      if (e.value > 0)
        CohortLine(
          icdCode: e.key,
          title: titleOf(e.key),
          patients: e.value,
          onTherapy:
              activeCoursesByIcd?[e.key] ??
              (activeCoursesByIcd == null ? null : 0),
        ),
  ];
  // Самая крупная когорта сверху: с неё начинается любой разговор о загрузке
  // центра и о закупке препаратов.
  out.sort((a, b) => b.patients.compareTo(a.patients));
  return out;
}

/// Итог по регистру.
class CohortSummary {
  const CohortSummary({
    required this.withDiagnosis,
    required this.onTherapy,
    required this.cohorts,
  });

  /// Пациентов с проставленным диагнозом.
  final int withDiagnosis;

  /// Из них на терапии. `null` — курсы недоступны.
  final int? onTherapy;

  final int cohorts;
}

CohortSummary summarizeCohorts(List<CohortLine> lines) {
  var patients = 0;
  var therapy = 0;
  var therapyKnown = false;
  for (final l in lines) {
    patients += l.patients;
    final t = l.onTherapy;
    if (t != null) {
      therapy += t;
      therapyKnown = true;
    }
  }
  return CohortSummary(
    withDiagnosis: patients,
    onTherapy: therapyKnown ? therapy : null,
    cohorts: lines.length,
  );
}
