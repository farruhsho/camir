import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;

/// Статусы заказа исследования.
///
/// Поток: врач/регистратура НАЗНАЧАЕТ ([kOrderOrdered]) → материал взят
/// ([kOrderCollected]) → лаборатория в работе ([kOrderInProgress]) → результат
/// внесён и связан с заказом ([kOrderResulted]). Ошибочный заказ закрывается
/// отменой ([kOrderCancelled]) с обязательной причиной.
///
/// ХРАНИМОГО «ОПЛАЧЕНО» БОЛЬШЕ НЕТ (фаза 0 «Ибн Сина»). Раньше переход
/// ordered → paid разрешался любому с `orders.write` — регистратору, врачу,
/// лаборанту, у которых нет ни одного права кассы: назначение становилось
/// «оплаченным» без единого платежа, а ordered → in_progress пропускал оплату
/// вовсе. Теперь «материал взят» правила разрешают только у назначения,
/// чей приём ОПЛАЧЕН (или в клинике без «Кассы»), а в работу — только из
/// «материал взят». [kOrderPaid] остался ради старых документов: из него
/// можно выйти, войти в него нельзя.
///
/// Зачем это вообще. До сих пор запись в `analyses` была ОДНОВРЕМЕННО заказом и
/// результатом: сущности «назначение» не существовало. Из-за этого нельзя было
/// ответить ни на один рабочий вопрос — что назначено, но не оплачено; что
/// оплачено, но не выполнено; сколько исследований в работе прямо сейчас.
/// «Результат ожидается» вычислялся из пустого поля `result`, а единственным
/// «направлением» была строка `referral` в карте, ни с чем не связанная.
const String kOrderOrdered = 'ordered';
const String kOrderCollected = 'collected';

/// Устаревший хранимый статус (см. выше) — только для чтения старых записей.
const String kOrderPaid = 'paid';
const String kOrderInProgress = 'in_progress';
const String kOrderResulted = 'resulted';
const String kOrderCancelled = 'cancelled';

const Map<String, String> kOrderStatusLabels = <String, String>{
  kOrderOrdered: 'Назначено',
  kOrderCollected: 'Материал взят',
  kOrderPaid: 'Оплачено',
  kOrderInProgress: 'В работе',
  kOrderResulted: 'Результат внесён',
  kOrderCancelled: 'Отменено',
};

const Map<String, BadgeKind> kOrderStatusKind = <String, BadgeKind>{
  kOrderOrdered: BadgeKind.warning,
  kOrderCollected: BadgeKind.info,
  kOrderPaid: BadgeKind.info,
  kOrderInProgress: BadgeKind.info,
  kOrderResulted: BadgeKind.success,
  kOrderCancelled: BadgeKind.neutral,
};

/// Разрешённые переходы статуса.
///
/// Зеркалится в `firestore.rules` (orderStepOk): клиент не должен быть
/// единственным местом, где известно, что из `resulted` выхода нет. Оплату
/// пропустить нельзя: раньше здесь стояло «ordered → in_progress — так
/// работают исследования по договору», и именно этим путём назначение уходило
/// в работу без денег. Условие «приём оплачен» у ordered → collected
/// проверяют правила (клиенту-лаборанту приём недоступен для чтения).
const Map<String, Set<String>> kOrderTransitions = <String, Set<String>>{
  kOrderOrdered: <String>{kOrderCollected, kOrderCancelled},
  kOrderCollected: <String>{kOrderInProgress, kOrderCancelled},
  // Старый «оплачено» — только выход.
  kOrderPaid: <String>{kOrderInProgress, kOrderCancelled},
  kOrderInProgress: <String>{kOrderResulted, kOrderCancelled},
  kOrderResulted: <String>{},
  kOrderCancelled: <String>{},
};

bool canTransitionOrder(String from, String to) =>
    kOrderTransitions[from]?.contains(to) ?? false;

/// Ошибка перехода заказа с готовым русским текстом: `toString()` —
/// сообщение как есть.
///
/// Раньше здесь бросался `StateError`, и [friendlyError] показывал
/// лаборанту «Bad state: Материал … взять нельзя» — тот же дефект, ради
/// которого у приёма заведён `VisitException`.
class OrderException implements Exception {
  const OrderException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Отказ правил «нет прав» — по коду ошибки ИЛИ по тексту.
///
/// На Flutter web ошибка Firestore иногда приходит не типизированной
/// (обёртка JS-Future, см. запасную ветку [friendlyError]): `on
/// FirebaseException` её не ловит, и лаборант вместо «приём не оплачен»
/// видел общее «Недостаточно прав». Поэтому смотрим и на текст.
bool isPermissionDenied(Object error) {
  if (error is FirebaseException) return error.code == 'permission-denied';
  final lower = error.toString().toLowerCase();
  return lower.contains('permission-denied') ||
      lower.contains('insufficient permission');
}

/// Текст для лаборанта, когда правила не дали отметить «материал взят»
/// (приём назначения не оплачен, возвращён или назначение без приёма).
String orderCollectDeniedMessage(String analysisTypeName) =>
    'Материал по назначению «$analysisTypeName» взять нельзя: приём '
    'назначения не оплачен (или оплата возвращена), либо назначение не '
    'связано с приёмом. Сначала оплата в кассе.';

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
    this.studyNo,
    this.studyYear,
    this.collectedAt,
    this.collectedBy,
    this.collectedByName,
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

  /// Номер исследования (фаза 3 «Ибн Сина», контракт P2): порядковый номер
  /// [studyNo] за год [studyYear] из счётчика `counters/<клиника>__lab-<ГГГГ>`.
  /// Присваивается ОДИН раз — транзакцией взятия материала — и не меняется.
  /// `null` — номера нет: материал не взят, взят до фазы 3 или клиника без
  /// «Лабораторного процесса». Отсутствие номера не подменяется ничем.
  final int? studyNo;
  final int? studyYear;

  /// Когда и кем взят материал (время — серверное, имя — из профиля в той
  /// же транзакции). `null` — не взят или взят без отметки (до фазы 3).
  final DateTime? collectedAt;
  final String? collectedBy;
  final String? collectedByName;

  /// Номер исследования есть (оба числа).
  bool get hasStudyNo => studyNo != null && studyYear != null;

  String get statusLabel => kOrderStatusLabels[status] ?? status;
  BadgeKind get statusKind => kOrderStatusKind[status] ?? BadgeKind.neutral;
  String get kindLabel => kOrderKindLabels[kind] ?? kind;

  bool get isCito => priority == kOrderCito;
  bool get isOpen => status != kOrderResulted && status != kOrderCancelled;

  /// Материал ещё не взят. Оплачен ли приём, отсюда не видно: это решают
  /// правила по приёму назначения, и экран не должен утверждать «не
  /// оплачено» по статусу заказа.
  bool get awaitsPayment => status == kOrderOrdered;

  /// Можно ли взять в работу — сразу или через «материал взят».
  bool get canTakeInWork =>
      status == kOrderOrdered ||
      status == kOrderCollected ||
      status == kOrderPaid;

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
      // Только целые: номер, записанный строкой или дробью (ручная правка
      // в консоли), — не номер исследования, и показывать его как номер
      // нельзя.
      studyNo: _intOrNull(m['study_no']),
      studyYear: _intOrNull(m['study_year']),
      collectedAt: ts(m['collected_at']),
      collectedBy: str(m['collected_by']),
      collectedByName: str(m['collected_by_name']),
    );
  }

  static int? _intOrNull(dynamic v) {
    if (v is int) return v;
    if (v is num && v == v.roundToDouble() && v.isFinite) return v.toInt();
    return null;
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
    if (studyNo != null) 'study_no': studyNo,
    if (studyYear != null) 'study_year': studyYear,
    if (collectedBy != null) 'collected_by': collectedBy,
    if (collectedByName != null) 'collected_by_name': collectedByName,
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
