/// Взятие материала с номером исследования (фаза 3 «Ибн Сина», контракт P2).
///
/// Одно назначение — одна транзакция: шаг счётчика
/// `counters/<клиника>__lab-<ГГГГ>` и перевод назначения `ordered →
/// collected` с этим номером. Порознь их делать нельзя: номер, взятый
/// отдельной транзакцией, при сбое второй записи пропадал бы (дыра в
/// нумерации), а назначение без номера уходило бы в работу с пустой
/// этикеткой. Правила сверяют `study_no` со счётчиком ПОСЛЕ пакета.
///
/// Всё, что решает транзакция, — здесь, чистой функцией по прочитанным в
/// ней документам: что именно записывается, сверяет тест против контракта
/// правил. Отказ возвращается ЗНАЧЕНИЕМ (как `ApprovalTxOutcome` фазы 2): на
/// Flutter web исключение из обработчика транзакции приходило
/// нетипизированным, и лаборант видел «проверьте соединение» вместо причины.
library;

import '../../visits/domain/visit.dart';
import 'lab_order.dart';
import 'study_number.dart';

/// Отказ отметить взятие, пока неизвестно, включён ли у клиники
/// «Лабораторный процесс» (документ клиники ещё грузится): у лаборатории
/// материал берут только с номером исследования, у «Цадмир» — без него, и
/// угадывать нельзя.
const String kOrderLabStateUnknownText =
    'Настройки клиники ещё не загрузились — неизвестно, нужен ли номер '
    'исследования. Материал не отмечен: подождите несколько секунд или '
    'обновите страницу.';

/// Что пишет транзакция взятия.
class CollectionWrites {
  const CollectionWrites({
    required this.counterDocId,
    required this.counterData,
    required this.orderUpdate,
    required this.studyNo,
    required this.studyYear,
  });

  /// `<клиника>__lab-<ГГГГ>` — документ в `counters`.
  final String counterDocId;

  /// `{seq: N, last_order_id: <назначение>}` — ровно следующий номер
  /// (правила `counterStart`/`counterStep`: 1 для нового счётчика, иначе
  /// прежний + 1) и КОМУ он выдан.
  ///
  /// `last_order_id` — интеграция фазы 3: без него правила пропускали пакет
  /// «один шаг счётчика + ДВА назначения с этим номером» — оба назначения
  /// видели «после — n, до — n − 1», и номер одного исследования стоял на
  /// пробирках двух пациентов. Теперь назначение сверяет, что шаг — его
  /// (`labCollectOk`), а шаг — что назначение с этим номером есть в пакете.
  final Map<String, dynamic> counterData;

  /// Правка назначения: статус, номер, кто и когда взял.
  final Map<String, dynamic> orderUpdate;

  final int studyNo;
  final int studyYear;
}

/// Исход шага транзакции: либо записи, либо отказ словами.
class CollectionTxOutcome {
  const CollectionTxOutcome.refused(String this.refusal) : writes = null;
  const CollectionTxOutcome.ready(CollectionWrites this.writes)
    : refusal = null;

  final String? refusal;
  final CollectionWrites? writes;
}

/// Шаг транзакции взятия материала по прочитанным в ней документам.
///
/// [orderData] — назначение (`null` — документа нет), [counterData] —
/// счётчик года (`null` — первого исследования года ещё не было),
/// [staffData] — профиль взявшего: ФИО берётся из него, а не из входа (имя,
/// которое читает человек, — из профиля, как `approved_by_name` фазы 2;
/// переименованный администратором сотрудник иначе получал бы отказ).
CollectionTxOutcome planOrderCollection({
  required String orderId,
  required Map<String, dynamic>? orderData,
  required Map<String, dynamic>? counterData,
  required Map<String, dynamic>? staffData,
  required String clinicId,
  required String uid,
  required int year,
  required Object serverTime,
}) {
  if (orderData == null) {
    return const CollectionTxOutcome.refused('Назначение не найдено.');
  }
  if (orderData['clinic_id'] != clinicId) {
    // Не различаем «нет» и «чужое»: разный ответ подтверждал бы чужое.
    return const CollectionTxOutcome.refused('Назначение не найдено.');
  }
  final order = LabOrder.fromMap(<String, dynamic>{
    ...orderData,
    'id': orderId,
  });
  if (order.status != kOrderOrdered) {
    // Другое рабочее место уже взяло материал (или назначение отменили),
    // пока этот экран показывал «назначено». Второй номер тому же
    // назначению — это две этикетки на одну пробирку.
    final no = order.hasStudyNo
        ? ' (№ исследования ${order.studyNo} за ${order.studyYear})'
        : '';
    return CollectionTxOutcome.refused(
      '«${order.analysisTypeName}» — уже «${order.statusLabel}»$no. '
      'Список обновится сам; второй номер не присваивается.',
    );
  }
  if (order.hasStudyNo) {
    // Номер присваивается один раз и не меняется (P2). Назначение
    // «назначено» с номером — запись в обход клиента; новый номер поверх
    // старого сделал бы напечатанную этикетку чужой.
    return CollectionTxOutcome.refused(
      '«${order.analysisTypeName}»: номер исследования уже присвоен — '
      'второй не присваивается.',
    );
  }
  final rawSeq = counterData?['seq'];
  final int current;
  if (counterData == null) {
    current = 0;
  } else if (rawSeq is num &&
      rawSeq.isFinite &&
      rawSeq >= 0 &&
      rawSeq == rawSeq.roundToDouble()) {
    current = rawSeq.toInt();
  } else {
    // Счётчик есть, но число в нём не читается: продолжать «с нуля» значило
    // бы выдать номера, которые уже стоят на чужих пробирках.
    return const CollectionTxOutcome.refused(
      'Счётчик номеров исследований повреждён — номер не присвоен. '
      'Сообщите администратору клиники.',
    );
  }
  final name = (staffData?['full_name'] ?? '').toString().trim();
  if (name.isEmpty) {
    return const CollectionTxOutcome.refused(
      'В вашем профиле сотрудника нет ФИО — материал не отмечен: без имени '
      'не видно, кто брал материал. Попросите администратора заполнить ФИО.',
    );
  }
  final next = current + 1;
  return CollectionTxOutcome.ready(
    CollectionWrites(
      counterDocId: labCounterDocId(clinicId, year),
      counterData: <String, dynamic>{'seq': next, 'last_order_id': orderId},
      orderUpdate: <String, dynamic>{
        'status': kOrderCollected,
        'study_no': next,
        'study_year': year,
        'collected_at': serverTime,
        'collected_by': uid,
        'collected_by_name': name,
        'clinic_id': clinicId,
        'updated_by': uid,
        'updated_at': serverTime,
      },
      studyNo: next,
      studyYear: year,
    ),
  );
}

/// Можно ли брать материал по приёму назначения — как это видно экрану.
enum CollectGate {
  /// Приём оплачен (или завершён) — брать можно.
  paid,

  /// У клиники нет «Кассы»: денег в системе не берут, материал — сразу.
  noCash,

  /// Приём ждёт оплаты — брать нельзя (правило `orderPaidUp`).
  unpaid,

  /// Приём отменён или пациент не явился — назначения надо отменить.
  closed,

  /// Назначение не связано с приёмом — в клинике с кассой правила откажут.
  noVisit,

  /// Приём прочитан, но документа нет (или он чужой клиники): оплату не
  /// проверить, правила откажут. Раньше это было [unknown] — «приём ещё не
  /// прочитан» при доступной кнопке, и лаборант получал отказ «не оплачен»
  /// (интеграция фазы 3).
  missing,

  /// Приём ещё не прочитан или не прочитался — сказать нечего.
  unknown,
}

/// Состояние оплаты приёма [visit] назначения для экрана взятия.
///
/// Это ПОДСКАЗКА экрану, а не граница: полный возврат меняет статус
/// платежа, а не приёма, и лаборант (без права кассы) его не видит. Правила
/// откажут и в этом случае — и экран скажет это словами
/// ([orderCollectDeniedMessage]).
CollectGate collectGateFor({
  required bool paymentsOn,
  required String? visitId,
  required Visit? visit,
  required bool visitLoaded,
}) {
  if (!paymentsOn) return CollectGate.noCash;
  if (visitId == null || visitId.isEmpty) return CollectGate.noVisit;
  if (!visitLoaded) return CollectGate.unknown;
  if (visit == null) return CollectGate.missing;
  if (visit.isPaid || visit.isDone) return CollectGate.paid;
  if (visit.isCancelled || visit.isNoShow) return CollectGate.closed;
  return CollectGate.unpaid;
}

/// Слова к состоянию [gate] — то, что видит лаборант вместо мёртвой кнопки.
String collectGateText(CollectGate gate) => switch (gate) {
  CollectGate.paid => 'оплачено',
  CollectGate.noCash => 'касса в системе не ведётся',
  CollectGate.unpaid => 'не оплачено — взятие недоступно',
  CollectGate.closed =>
    'приём отменён или пациент не явился — взятие недоступно; назначения '
        'отмените',
  CollectGate.noVisit =>
    'назначение не связано с приёмом — взятие недоступно (оплату не '
        'проверить)',
  CollectGate.missing =>
    'приём назначения не найден в клинике — взятие недоступно (оплату не '
        'проверить); назначение отмените',
  CollectGate.unknown => 'оплата не проверена — приём ещё не прочитан',
};

/// Можно ли нажимать «Взять материал» при состоянии [gate].
///
/// `unknown` — тоже можно: граница — правила, и при неоплаченном приёме они
/// откажут со словами. Запрещать по «не прочитали» значило бы остановить
/// лабораторию при сбое чтения одного приёма.
bool collectAllowed(CollectGate gate) =>
    gate == CollectGate.paid ||
    gate == CollectGate.noCash ||
    gate == CollectGate.unknown;
