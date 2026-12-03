import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;
// С префиксом: у приёма есть свой геттер `referralLabel`, и без префикса
// вызов общей функции внутри класса разрешился бы в него.
import '../../referrals/domain/referral_kind.dart' as referrals;

/// Статусы приёма клиники «Цадмир» (регистратура → касса → специалист).
///
/// Поток: регистрация создаёт приём в [kVisitAwaitingPayment]; касса
/// (инлайн в регистратуре) проводит оплату → [kVisitPaid]; после направления к
/// специалисту приём закрывается → [kVisitDone]. Прежняя «доска очереди»
/// (waiting/in_progress) упразднена.
///
/// Терминальные ветки: [kVisitCancelled] — приём отменён (ошибка регистратуры
/// или отказ пациента), [kVisitNoShow] — пациент не пришёл. Без них ошибочно
/// заведённый приём висел в списке навсегда: репозиторий умел только
/// create/markPaid/markDone, а удалять визиты из приложения нельзя.
/// Отмена ТРЕБУЕТ причину и пишется в аудит — иначе «отмена» превращается в
/// способ прятать приёмы из отчётности.
const String kVisitAwaitingPayment = 'awaiting_payment';
const String kVisitPaid = 'paid';
const String kVisitDone = 'done';
const String kVisitCancelled = 'cancelled';
const String kVisitNoShow = 'no_show';

/// Статус приёма → русская подпись.
const Map<String, String> kVisitStatusLabels = <String, String>{
  kVisitAwaitingPayment: 'Ожидает оплаты',
  kVisitPaid: 'Оплачено',
  kVisitDone: 'Завершён',
  kVisitCancelled: 'Отменён',
  kVisitNoShow: 'Не явился',
};

/// Статус → семантический цвет [StatusBadge] (см. [BadgeKind]).
const Map<String, BadgeKind> kVisitStatusKind = <String, BadgeKind>{
  kVisitAwaitingPayment: BadgeKind.warning,
  kVisitPaid: BadgeKind.info,
  kVisitDone: BadgeKind.success,
  kVisitCancelled: BadgeKind.neutral,
  kVisitNoShow: BadgeKind.danger,
};

/// Статусы, из которых приём ещё можно закрыть отменой или неявкой.
///
/// Оплаченный приём отменить нельзя: деньги уже в кассе, и «отмена» разошлась
/// бы с кассовым отчётом. Для оплаченного правильный путь — возврат в кассе.
const Set<String> kVisitCancellableFrom = <String>{kVisitAwaitingPayment};

/// Приём пациента клиники «Цадмир».
///
/// Простой immutable-класс с [fromMap]/[toMap] под коллекцию Firestore
/// `visits` (по образцу [Patient]). Ключи документа — snake_case. Часть полей
/// пациента денормализована в приём (`patient_name`, `mrn`, `birth_year`,
/// `phone`, `referral`), чтобы список рисовался без доп. чтения карты. Услуга,
/// за которую платит пациент, хранится прямо в приёме (`service_name`,
/// `service_price`). `queue_number` — необязательный посуточный порядковый номер
/// (доска очереди упразднена, но поле оставлено для сортировки/справки).
class Visit {
  const Visit({
    required this.id,
    this.patientId,
    required this.mrn,
    required this.patientName,
    required this.birthYear,
    this.phone,
    this.referral,
    this.referralName,
    this.serviceId,
    this.serviceName,
    this.servicePrice,
    required this.status,
    this.queueNumber = 0,
    required this.day,
    this.note,
    this.cabinetId,
    this.cabinetName,
    this.calledAt,
    this.doctorId,
    this.doctorName,
    this.createdBy,
    this.createdAt,
    this.paidAt,
    this.doneAt,
    this.closedAt,
    this.cancelReason,
    this.registerId,
    this.paymentId,
    this.overrideReason,
  });

  final String id;

  /// id карты пациента (`patients/{id}`); может быть пустым для карт-заглушек.
  final String? patientId;

  /// № карты пациента (денормализовано из [Patient.mrn]).
  final String mrn;

  /// ФИО пациента одной строкой (денормализовано).
  final String patientName;
  final int birthYear;
  final String? phone;

  /// Ключ направления (`ReferralKind.key`): `fibroscan`, `vaccination`, …
  /// Старые приёмы могут нести снятое `analyses`.
  final String? referral;

  /// Название направления на момент записи приёма (`referral_name`). Снимок,
  /// как [serviceName]: переименование направления в справочнике клиники не
  /// переписывает историю. У приёмов до справочника — `null`.
  final String? referralName;

  /// Ссылка на услугу прайса (`services/{id}`) — `null` для «своей услуги».
  /// Нужна, чтобы платёж, созданный из приёма, нёс `service_id` и выручка
  /// раскладывалась по прайсу, а не по совпадению названий.
  final String? serviceId;

  /// Название услуги, за которую платит пациент (из прайса или своя).
  final String? serviceName;

  /// Цена услуги в KGS «сом».
  final num? servicePrice;

  /// Один из [kVisitAwaitingPayment] / [kVisitPaid] / [kVisitDone].
  final String status;

  /// Посуточный номер приёма (счётчик `counters/queue-YYYY-MM-DD`) — справочный.
  final int queueNumber;

  /// Дата приёма в ISO `YYYY-MM-DD`.
  final String day;

  /// Заметка (напр. консультация из регистратуры).
  final String? note;

  /// Кабинет, в который вызвали пациента, и момент вызова.
  ///
  /// `null` — ещё не вызывали. Вызов не меняет статус приёма: пациента могут
  /// позвать, а он отойдёт, и звать придётся снова — статус тут ни при чём.
  final String? cabinetId;
  final String? cabinetName;
  final DateTime? calledAt;

  final String? createdBy;
  final DateTime? createdAt;

  /// Когда приём оплачен (`awaiting_payment` → `paid`).
  final DateTime? paidAt;

  /// Когда приём завершён (`paid` → `done`).
  final DateTime? doneAt;

  /// Когда приём закрыт отменой или неявкой.
  final DateTime? closedAt;

  /// Причина отмены (обязательна при [kVisitCancelled], см. репозиторий).
  final String? cancelReason;

  /// Касса, при открытой смене которой записан платный приём
  /// (`register_id`). Правила требуют её у платного приёма клиники с
  /// «Кассой»: иначе пациента записывали на услугу, оплатить которую
  /// некому, и он стоял у закрытой кассы. `null` у бесплатных приёмов, у
  /// клиник без кассы и у приёмов, записанных до появления касс.
  final String? registerId;

  /// Платёж, которым оплачен приём (`payment_id`). Ставится ТОЛЬКО тем же
  /// пакетом, что и платёж: раньше приём становился «оплаченным» без денег
  /// (правом регистратуры), и «оплаченные услуги» по статусу были вымыслом.
  final String? paymentId;

  /// Причина записи платного приёма при ЗАКРЫТОЙ кассе (исключение по праву
  /// `cash.override`). Правило причину не требует, но без неё исключение в
  /// журнале и в карточке приёма не объяснить.
  final String? overrideReason;

  /// Специалист, к которому направлен приём (`staff/{uid}`), и его ФИО
  /// денормализацией — чтобы список и отчёты рисовались без чтения профиля.
  ///
  /// До этого поля врача в системе не существовало вообще: у приёма был только
  /// `created_by` (то есть регистратор), поэтому любая аналитика по врачам,
  /// направлениям и выработке была невозможна в принципе.
  final String? doctorId;
  final String? doctorName;

  /// Русская подпись статуса.
  String get statusLabel => kVisitStatusLabels[status] ?? status;

  /// Семантический цвет статуса для [StatusBadge].
  BadgeKind get statusKind => kVisitStatusKind[status] ?? BadgeKind.neutral;

  /// Русская подпись направления (или `null`, если направления нет).
  ///
  /// Снимок [referralName] важнее справочника; без снимка — подписи прежних
  /// версий и стандартного набора, для неизвестного ключа — «Направление
  /// «key»», а не голый английский слаг (см. [referralLabelIn]).
  String? get referralLabel =>
      referralLabelIn(const <referrals.ReferralKind>[]);

  /// То же, с поиском по справочнику клиники [kinds] (включая скрытые) —
  /// для экранов, у которых справочник загружен.
  String? referralLabelIn(Iterable<referrals.ReferralKind> kinds) {
    if (referral == null || referral!.trim().isEmpty) return null;
    final snap = referralName?.trim();
    if (snap != null && snap.isNotEmpty) return snap;
    return referrals.referralLabel(referral, kinds);
  }

  /// Приём ждёт оплаты.
  bool get isAwaitingPayment => status == kVisitAwaitingPayment;

  /// Приём оплачен (можно направлять к специалисту / завершать).
  bool get isPaid => status == kVisitPaid;

  /// Приём завершён (терминальный статус).
  bool get isDone => status == kVisitDone;

  /// Приём отменён.
  bool get isCancelled => status == kVisitCancelled;

  /// Пациент не явился.
  bool get isNoShow => status == kVisitNoShow;

  /// Приём закрыт (дальше по нему ничего не происходит).
  bool get isClosed => isDone || isCancelled || isNoShow;

  /// Можно ли ещё отменить приём или отметить неявку.
  bool get canCancel => kVisitCancellableFrom.contains(status);

  /// Инициалы для аватара (первые буквы двух первых слов ФИО).
  String get initials {
    final parts = patientName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '—';
    final list = parts.toList();
    final a = list[0][0];
    final b = list.length > 1 ? list[1][0] : '';
    return '$a$b'.toUpperCase();
  }

  factory Visit.fromMap(Map<String, dynamic> map) {
    DateTime? readTs(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      if (v is String) return DateTime.tryParse(v);
      return null;
    }

    int readInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('${v ?? ''}') ?? 0;
    }

    num? readNum(dynamic v) {
      if (v is num) return v;
      return num.tryParse('${v ?? ''}');
    }

    String? str(dynamic v) {
      final s = v?.toString();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Visit(
      id: map['id']?.toString() ?? '',
      patientId: str(map['patient_id']),
      mrn: map['mrn']?.toString() ?? '',
      patientName: map['patient_name']?.toString() ?? '',
      birthYear: readInt(map['birth_year']),
      phone: str(map['phone']),
      referral: str(map['referral']),
      referralName: str(map['referral_name']),
      serviceId: str(map['service_id']),
      serviceName: str(map['service_name']),
      servicePrice: readNum(map['service_price']),
      status: str(map['status']) ?? kVisitAwaitingPayment,
      queueNumber: readInt(map['queue_number']),
      day: map['day']?.toString() ?? '',
      note: str(map['note']),
      cabinetId: str(map['cabinet_id']),
      cabinetName: str(map['cabinet_name']),
      calledAt: readTs(map['called_at']),
      doctorId: str(map['doctor_id']),
      doctorName: str(map['doctor_name']),
      createdBy: str(map['created_by']),
      createdAt: readTs(map['created_at']),
      paidAt: readTs(map['paid_at']),
      doneAt: readTs(map['done_at']),
      closedAt: readTs(map['closed_at']),
      cancelReason: str(map['cancel_reason']),
      registerId: str(map['register_id']),
      paymentId: str(map['payment_id']),
      overrideReason: str(map['override_reason']),
    );
  }

  /// Поля для записи в Firestore (без `id`/серверных таймстампов — их ставит
  /// репозиторий). Пустые необязательные поля опускаются.
  Map<String, dynamic> toMap() => <String, dynamic>{
    if (patientId != null && patientId!.isNotEmpty) 'patient_id': patientId,
    'mrn': mrn,
    'patient_name': patientName,
    'birth_year': birthYear,
    if (phone != null && phone!.isNotEmpty) 'phone': phone,
    if (referral != null && referral!.isNotEmpty) 'referral': referral,
    if (referral != null &&
        referral!.isNotEmpty &&
        referralName != null &&
        referralName!.isNotEmpty)
      'referral_name': referralName,
    if (serviceId != null && serviceId!.isNotEmpty) 'service_id': serviceId,
    if (serviceName != null && serviceName!.isNotEmpty)
      'service_name': serviceName,
    if (servicePrice != null) 'service_price': servicePrice,
    if (doctorId != null && doctorId!.isNotEmpty) 'doctor_id': doctorId,
    if (doctorName != null && doctorName!.isNotEmpty) 'doctor_name': doctorName,
    'status': status,
    'queue_number': queueNumber,
    'day': day,
    if (note != null && note!.isNotEmpty) 'note': note,
  };
}
