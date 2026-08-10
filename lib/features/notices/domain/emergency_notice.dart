/// Экстренное извещение об инфекционном заболевании (ф. 058/у).
///
/// ЗАЧЕМ. Центр выявляет вирусные гепатиты — то есть ровно те состояния, о
/// которых закон требует известить санитарную службу. До сих пор в системе не
/// было ни признака «впервые выявлено», ни печатной формы, ни журнала
/// отправленных извещений: врач заполнял бланк от руки и помнил о сроке сам.
///
/// СРОК — главное в этой форме. Извещение подаётся в течение 12 ЧАСОВ с
/// момента выявления, и просрочка это нарушение, а не досадная мелочь. Поэтому
/// центр модели здесь — часы, а не поля бланка: система обязана показывать,
/// сколько осталось, и кричать, когда время вышло.
///
/// ⚠️ БЛАНК ТРЕБУЕТ СВЕРКИ. Форма собрана по стандартной 058/у, действующей в
/// странах СНГ. Точный вид бланка, перечень подлежащих извещению диагнозов и
/// порядок подачи в Кыргызской Республике должен подтвердить юрист клиники —
/// в коде это отмечено там, где может расходиться.
library;

/// Срок подачи извещения — 12 часов с момента выявления.
///
/// Не «до конца дня» и не «на следующий день»: отсчёт идёт в часах от момента,
/// когда диагноз установлен.
const Duration kNoticeDeadline = Duration(hours: 12);

/// Диагнозы, о которых извещают.
///
/// ⚠️ Перечень профильный и НЕ полный: здесь только то, что выявляет
/// гепатологический центр. Полный список подлежащих извещению инфекций шире и
/// устанавливается нормативным актом — сверить с юристом.
///
/// Хранится префиксами кодов МКБ-10: «B16» покрывает B16.0…B16.9, и уточнение
/// диагноза не выводит случай из-под требования.
const List<String> kNotifiableIcdPrefixes = <String>[
  'B15', // Острый гепатит A
  'B16', // Острый гепатит B
  'B17', // Другие острые вирусные гепатиты (в т.ч. острый C)
  'B18', // Хронические вирусные гепатиты
  'B19', // Вирусный гепатит неуточнённый
];

/// Требует ли диагноз экстренного извещения.
bool isNotifiable(String? icdCode) {
  final c = icdCode?.trim().toUpperCase();
  if (c == null || c.isEmpty) return false;
  return kNotifiableIcdPrefixes.any((p) => c.startsWith(p));
}

/// Статус извещения.
const String kNoticeDraft = 'draft';
const String kNoticeSent = 'sent';

const Map<String, String> kNoticeStatusLabels = <String, String>{
  kNoticeDraft: 'Черновик',
  kNoticeSent: 'Отправлено',
};

/// Экстренное извещение (коллекция Firestore `emergency_notices`).
class EmergencyNotice {
  const EmergencyNotice({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.mrn,
    this.sex,
    this.birthYear,
    this.address,
    this.workplace,
    required this.icdCode,
    required this.diagnosis,
    required this.detectedAt,
    this.illnessOnsetIso,
    this.firstVisitIso,
    this.measures,
    required this.status,
    this.sentAt,
    this.sentToName,
    this.registrationNo,
    this.doctorName,
    this.createdAt,
  });

  final String id;
  final String patientId;
  final String patientName;
  final String? mrn;
  final String? sex;
  final int? birthYear;
  final String? address;

  /// Место работы или учёбы — в бланке обязательно: от него зависит, где
  /// проводить противоэпидемические мероприятия.
  final String? workplace;

  final String icdCode;
  final String diagnosis;

  /// Момент установления диагноза. От него отсчитывается срок подачи.
  final DateTime detectedAt;

  final String? illnessOnsetIso;
  final String? firstVisitIso;

  /// Первичные противоэпидемические мероприятия.
  final String? measures;

  final String status;
  final DateTime? sentAt;

  /// Куда отправлено (наименование центра санэпиднадзора).
  final String? sentToName;

  /// Регистрационный номер, присвоенный принимающей стороной.
  final String? registrationNo;

  final String? doctorName;
  final DateTime? createdAt;

  bool get isSent => status == kNoticeSent;

  String get statusLabel => kNoticeStatusLabels[status] ?? status;

  /// Крайний срок подачи.
  DateTime get dueAt => detectedAt.add(kNoticeDeadline);

  /// Сколько осталось до срока. Отрицательное — просрочено.
  ///
  /// Считается от [detectedAt], а не от создания записи: врач мог оформить
  /// извещение спустя часы после того, как поставил диагноз, и обнулять
  /// отсчёт при этом значило бы прятать просрочку.
  Duration remaining(DateTime now) => dueAt.difference(now);

  /// Извещение просрочено и не отправлено.
  bool isOverdue(DateTime now) => !isSent && remaining(now).isNegative;

  /// Срок поджимает — меньше трети времени.
  bool isUrgent(DateTime now) {
    if (isSent) return false;
    final left = remaining(now);
    return !left.isNegative && left < kNoticeDeadline ~/ 3;
  }

  /// Отправлено с нарушением срока — это остаётся фактом навсегда, поэтому
  /// считается по [sentAt], а не по текущему времени.
  bool get sentLate {
    final s = sentAt;
    return s != null && s.isAfter(dueAt);
  }

  /// Человеческая подпись остатка времени.
  String deadlineLabel(DateTime now) {
    if (isSent) {
      return sentLate ? 'Отправлено с нарушением срока' : 'Отправлено в срок';
    }
    final left = remaining(now);
    if (left.isNegative) {
      final over = -left;
      return over.inHours >= 1
          ? 'ПРОСРОЧЕНО на ${over.inHours} ч'
          : 'ПРОСРОЧЕНО на ${over.inMinutes} мин';
    }
    return left.inHours >= 1
        ? 'Осталось ${left.inHours} ч'
        : 'Осталось ${left.inMinutes} мин';
  }
}

/// Порядок в журнале: сначала неотправленные и самые горящие.
///
/// Отправленные уходят вниз — по ним действие не требуется. Внутри
/// неотправленных первым идёт тот, у кого меньше времени: журнал открывают,
/// чтобы успеть, а не чтобы полюбоваться историей.
List<EmergencyNotice> noticeOrder(List<EmergencyNotice> notices, DateTime now) {
  final out = [...notices];
  out.sort((a, b) {
    if (a.isSent != b.isSent) return a.isSent ? 1 : -1;
    if (a.isSent) {
      final sa = a.sentAt;
      final sb = b.sentAt;
      if (sa == null || sb == null) return 0;
      return sb.compareTo(sa);
    }
    return a.dueAt.compareTo(b.dueAt);
  });
  return out;
}

/// Сколько извещений просрочено.
int overdueCount(List<EmergencyNotice> notices, DateTime now) =>
    notices.where((n) => n.isOverdue(now)).length;

/// Проверяет извещение перед сохранением.
String? validateNotice({required String icdCode, required String patientId}) {
  if (patientId.trim().isEmpty) {
    return 'Извещение оформляется на пациента с картой.';
  }
  if (icdCode.trim().isEmpty) return 'Укажите диагноз по МКБ-10.';
  // Не запрещаем извещать по коду вне перечня: перечень в системе профильный и
  // заведомо неполный, а решение об извещении принимает врач, а не справочник.
  return null;
}
