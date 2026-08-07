import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;

/// Статусы заказа исследования.
///
/// Поток: врач/регистратура НАЗНАЧАЕТ ([kOrderOrdered]) → касса проводит оплату
/// ([kOrderPaid]) → лаборатория берёт в работу ([kOrderInProgress]) → результат
/// внесён и связан с заказом ([kOrderResulted]). Ошибочный заказ закрывается
/// отменой ([kOrderCancelled]) с обязательной причиной.
///
/// Зачем это вообще. До сих пор запись в `analyses` была ОДНОВРЕМЕННО заказом и
/// результатом: сущности «назначение» не существовало. Из-за этого нельзя было
/// ответить ни на один рабочий вопрос — что назначено, но не оплачено; что
/// оплачено, но не выполнено; сколько исследований в работе прямо сейчас.
/// «Результат ожидается» вычислялся из пустого поля `result`, а единственным
/// «направлением» была строка `referral` в карте, ни с чем не связанная.
const String kOrderOrdered = 'ordered';
const String kOrderPaid = 'paid';
const String kOrderInProgress = 'in_progress';
const String kOrderResulted = 'resulted';
const String kOrderCancelled = 'cancelled';

const Map<String, String> kOrderStatusLabels = <String, String>{
  kOrderOrdered: 'Назначено',
  kOrderPaid: 'Оплачено',
  kOrderInProgress: 'В работе',
  kOrderResulted: 'Результат внесён',
  kOrderCancelled: 'Отменено',
};

const Map<String, BadgeKind> kOrderStatusKind = <String, BadgeKind>{
  kOrderOrdered: BadgeKind.warning,
  kOrderPaid: BadgeKind.info,
  kOrderInProgress: BadgeKind.info,
  kOrderResulted: BadgeKind.success,
  kOrderCancelled: BadgeKind.neutral,
};

/// Разрешённые переходы статуса.
///
/// Зеркалится в `firestore.rules`: клиент не должен быть единственным местом,
/// где известно, что из `resulted` выхода нет. Оплату можно пропустить
/// (`ordered → in_progress`) — так работают исследования по договору и
/// доделки, когда оплата уже проведена одним чеком за пакет.
const Map<String, Set<String>> kOrderTransitions = <String, Set<String>>{
  kOrderOrdered: <String>{kOrderPaid, kOrderInProgress, kOrderCancelled},
  kOrderPaid: <String>{kOrderInProgress, kOrderCancelled},
  kOrderInProgress: <String>{kOrderResulted, kOrderCancelled},
  kOrderResulted: <String>{},
  kOrderCancelled: <String>{},
};

bool canTransitionOrder(String from, String to) =>
    kOrderTransitions[from]?.contains(to) ?? false;

/// Вид исследования — определяет, куда ведёт заказ и чем закрывается.
const String kOrderKindAnalysis = 'analysis';
const String kOrderKindFibroscan = 'fibroscan';

const Map<String, String> kOrderKindLabels = <String, String>{
  kOrderKindAnalysis: 'Лабораторный анализ',
  kOrderKindFibroscan: 'Эластометрия',
};

/// Срочность. `cito` поднимается наверх рабочего списка.
const String kOrderRoutine = 'routine';
const String kOrderCito = 'cito';

/// Заказ (назначение) исследования — коллекция Firestore `orders`.
class LabOrder {
  const LabOrder({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.mrn,
    this.visitId,
    required this.kind,
    this.analysisTypeId,
    required this.analysisTypeName,
    this.serviceId,
    this.priority = kOrderRoutine,
    required this.status,
    required this.day,
    this.paymentId,
    this.resultId,
    this.orderedBy,
    this.orderedByName,
    this.orderedAt,
    this.cancelReason,
    this.note,
  });

  final String id;

  /// Карта пациента. Заказ БЕЗ карты не создаётся: назначение должно попадать
  /// в историю конкретного пациента, иначе оно не отличается от записи в
  /// журнале, ради замены которой всё и делается.
  final String patientId;
  final String patientName;
  final String? mrn;

  /// Приём, в рамках которого назначено (если назначала регистратура).
  final String? visitId;

  /// [kOrderKindAnalysis] / [kOrderKindFibroscan].
  final String kind;

  /// Вид анализа из справочника + денормализованное название: заказ должен
  /// читаться и после переименования вида.
  final String? analysisTypeId;
  final String analysisTypeName;

  /// Услуга прайса — связь с деньгами.
  final String? serviceId;

  final String priority;
  final String status;

  /// День назначения `YYYY-MM-DD` — рабочий список лаборатории строится по нему.
  final String day;

  /// Платёж, которым заказ оплачен.
  final String? paymentId;

  /// Документ результата (`analyses/{id}` или `fibroscan/{id}`).
  final String? resultId;

  final String? orderedBy;
  final String? orderedByName;
  final DateTime? orderedAt;

  final String? cancelReason;
  final String? note;

  String get statusLabel => kOrderStatusLabels[status] ?? status;
  BadgeKind get statusKind => kOrderStatusKind[status] ?? BadgeKind.neutral;
  String get kindLabel => kOrderKindLabels[kind] ?? kind;

  bool get isCito => priority == kOrderCito;
  bool get isOpen => status != kOrderResulted && status != kOrderCancelled;

  /// Ждёт оплаты — это и есть «потерянные деньги», если заказ повис.
  bool get awaitsPayment => status == kOrderOrdered;

  /// Готов к выполнению лабораторией.
  bool get readyForWork => status == kOrderPaid || status == kOrderOrdered;

  bool canMoveTo(String next) => canTransitionOrder(status, next);

  factory LabOrder.fromMap(Map<String, dynamic> m) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return LabOrder(
      id: m['id']?.toString() ?? '',
      patientId: m['patient_id']?.toString() ?? '',
      patientName: m['patient_name']?.toString() ?? '',
      mrn: str(m['mrn']),
      visitId: str(m['visit_id']),
      kind: str(m['kind']) ?? kOrderKindAnalysis,
      analysisTypeId: str(m['analysis_type_id']),
      analysisTypeName: m['analysis_type_name']?.toString() ?? '',
      serviceId: str(m['service_id']),
      priority: str(m['priority']) ?? kOrderRoutine,
      status: str(m['status']) ?? kOrderOrdered,
      day: m['day']?.toString() ?? '',
      paymentId: str(m['payment_id']),
      resultId: str(m['result_id']),
      orderedBy: str(m['ordered_by']),
      orderedByName: str(m['ordered_by_name']),
      orderedAt: ts(m['ordered_at']),
      cancelReason: str(m['cancel_reason']),
      note: str(m['note']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'patient_id': patientId,
    'patient_name': patientName,
    if (mrn != null) 'mrn': mrn,
    if (visitId != null) 'visit_id': visitId,
    'kind': kind,
    if (analysisTypeId != null) 'analysis_type_id': analysisTypeId,
    'analysis_type_name': analysisTypeName,
    if (serviceId != null) 'service_id': serviceId,
    'priority': priority,
    'status': status,
    'day': day,
    if (paymentId != null) 'payment_id': paymentId,
    if (resultId != null) 'result_id': resultId,
    if (note != null) 'note': note,
  };
}

/// Сортировка рабочего списка: сначала cito, потом самые давние.
///
/// Именно в таком порядке лаборатория и работает: срочное вперёд, остальное —
/// по очереди поступления, чтобы заказ не «залёживался» из-за того, что
/// сегодняшние всё время оказываются сверху.
int compareOrdersForWorklist(LabOrder a, LabOrder b) {
  if (a.isCito != b.isCito) return a.isCito ? -1 : 1;
  final byDay = a.day.compareTo(b.day);
  if (byDay != 0) return byDay;
  return a.patientName.compareTo(b.patientName);
}
