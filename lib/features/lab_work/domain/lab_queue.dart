/// Рабочие списки экрана «Лаборатория» (фаза 3 «Ибн Сина»): период, группы
/// по посещению, итог взятия пачкой. Чистые функции — их проверяют тесты.
library;

import '../../../core/auth/clinic_types.dart' show clinicToday;
import '../../../core/utils/date_range.dart';
import '../../orders/domain/lab_order.dart';
import '../../orders/domain/study_number.dart';
import '../../orders/presentation/specimen_label_pdf.dart'
    show SpecimenLabelStyle;

/// Период рабочего списка — «сегодня и раньше».
enum LabPeriod { today, threeDays, week, month }

const Map<LabPeriod, String> kLabPeriodLabels = <LabPeriod, String>{
  LabPeriod.today: 'Сегодня',
  LabPeriod.threeDays: '3 дня',
  LabPeriod.week: 'Неделя',
  LabPeriod.month: '30 дней',
};

/// Дни периода [p] по Бишкеку, до сегодняшнего включительно (день
/// назначения — бишкекский день посещения, `orders.day`).
DateRange labPeriodRange(LabPeriod p, {DateTime? now}) {
  final today = clinicToday(now);
  final days = switch (p) {
    LabPeriod.today => 1,
    LabPeriod.threeDays => 3,
    LabPeriod.week => 7,
    LabPeriod.month => 30,
  };
  // clinicToday — дата в UTC без часов; DateRange читает только год, месяц
  // и день, пояс устройства в расчёт не входит.
  final from = today.subtract(Duration(days: days - 1));
  return DateRange(
    DateTime(from.year, from.month, from.day),
    DateTime(today.year, today.month, today.day),
  );
}

/// Статусы вкладки «Ждут взятия».
const List<String> kLabAwaitingStatuses = <String>[kOrderOrdered];

/// Статусы вкладки «Материал взят» — ждут результата.
const List<String> kLabCollectedStatuses = <String>[
  kOrderCollected,
  kOrderInProgress,
];

/// Назначения одного посещения (или одного пациента без посещения).
class LabVisitGroup {
  const LabVisitGroup({
    required this.key,
    required this.visitId,
    required this.patientId,
    required this.patientName,
    required this.mrn,
    required this.day,
    required this.orders,
  });

  /// `v:<visitId>` или `p:<patientId>:<день>` — назначение без посещения.
  final String key;
  final String? visitId;
  final String patientId;
  final String patientName;
  final String? mrn;
  final String day;
  final List<LabOrder> orders;

  bool get hasCito => orders.any((o) => o.isCito);
}

/// Группирует [orders] по посещению.
///
/// Порядок: срочные сверху, затем свежие дни (сегодняшние пациенты стоят у
/// процедурного кабинета, вчерашние висящие назначения — ниже), внутри
/// дня — по времени назначения (кто раньше записан, тот раньше сдаёт), затем
/// по ФИО. Внутри группы — порядок рабочего списка.
List<LabVisitGroup> groupOrdersByVisit(Iterable<LabOrder> orders) {
  final map = <String, List<LabOrder>>{};
  for (final o in orders) {
    final v = o.visitId;
    final key = v != null ? 'v:$v' : 'p:${o.patientId}:${o.day}';
    (map[key] ??= <LabOrder>[]).add(o);
  }
  final groups = <LabVisitGroup>[
    for (final e in map.entries)
      LabVisitGroup(
        key: e.key,
        visitId: e.value.first.visitId,
        patientId: e.value.first.patientId,
        patientName: e.value.first.patientName,
        mrn: e.value.first.mrn,
        day: e.value.first.day,
        orders: List<LabOrder>.of(e.value)..sort(compareOrdersForWorklist),
      ),
  ];
  DateTime? first(LabVisitGroup g) {
    DateTime? best;
    for (final o in g.orders) {
      final at = o.orderedAt;
      if (at != null && (best == null || at.isBefore(best))) best = at;
    }
    return best;
  }

  groups.sort((a, b) {
    if (a.hasCito != b.hasCito) return a.hasCito ? -1 : 1;
    final byDay = b.day.compareTo(a.day);
    if (byDay != 0) return byDay;
    final fa = first(a), fb = first(b);
    if (fa != null && fb != null && fa != fb) return fa.compareTo(fb);
    if (fa != null && fb == null) return -1;
    if (fa == null && fb != null) return 1;
    return a.patientName.compareTo(b.patientName);
  });
  return groups;
}

/// Номер исследования назначения для экрана.
///
/// [style] — стиль этикеток клиники (`null` — настройки не прочитаны): тогда
/// без кода клиники, но с годом, — чтобы не показать «ЛАБ-…» там, где на
/// этикетке будет «IBS-…».
String studyNoLabel(LabOrder o, SpecimenLabelStyle? style) {
  if (!o.hasStudyNo) return '№ исследования не присвоен';
  if (style == null) return '№ ${o.studyNo} за ${o.studyYear}';
  return formatStudyNo(style.shortCode, o.studyYear!, o.studyNo!);
}

/// Итог «взять все анализы пациента»: что взято (с номерами) и что нет — с
/// причиной у каждого.
class BatchCollectReport {
  const BatchCollectReport({
    required this.total,
    required this.done,
    required this.failed,
  });

  final int total;
  final List<LabOrder> done;
  final List<({LabOrder order, String reason})> failed;

  bool get complete => failed.isEmpty && done.length == total;
}

/// Слова к итогу [r]: частичный сбой называется прямо — «взято 3 из 5», и
/// по каждому невзятому — почему.
String batchCollectText(BatchCollectReport r) {
  if (r.complete) {
    return 'Материал взят по всем анализам пациента: ${r.done.length}.';
  }
  final b = StringBuffer('Материал взят: ${r.done.length} из ${r.total}.');
  if (r.failed.isNotEmpty) {
    b.write(' Не взято: ');
    b.write(
      r.failed
          .map((f) => '«${f.order.analysisTypeName}» — ${f.reason}')
          .join('; '),
    );
    b.write('.');
  }
  final rest = r.total - r.done.length - r.failed.length;
  if (rest > 0) {
    b.write(' Не обработано (остановлено): $rest.');
  }
  return b.toString();
}
