import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show clinicTodayIso;
import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart';
import '../../service_costing/data/service_materials_repository.dart';
import '../../service_costing/domain/auto_writeoff.dart';
import '../domain/lab_order.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/error_messages.dart';

final ordersRepositoryProvider = Provider<OrdersRepository>(
  (ref) => OrdersRepository(FirebaseFirestore.instance, ref),
);

/// Открытые заказы (всё, что ещё не закрыто результатом или отменой).
///
/// Живая подписка: рабочий список лаборатории меняется от действий кассы и
/// врача на других рабочих местах — обновлять его вручную бессмысленно.
final openOrdersProvider = StreamProvider<OrdersWorklist>(
  (ref) => ref.watch(ordersRepositoryProvider).watchOpen(),
);

/// Заказы исследований в **Firestore** (коллекция `orders`).
///
/// Замыкает цепочку «назначил → оплатили → выполнили → выдали». Переходы
/// статусов проверяются и здесь, и в `firestore.rules`: клиент не может быть
/// единственным местом, где известно, что из `resulted` выхода нет.
class OrdersRepository {
  OrdersRepository(this._db, this._ref);

  final FirebaseFirestore _db;
  final Ref _ref;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('orders');

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// День назначения `YYYY-MM-DD` — «сегодня» ПО БИШКЕКУ ([clinicTodayIso]),
  /// как у приёма, к которому оно относится.
  ///
  /// Раньше — по поясу устройства: назначение с компьютера с чужим поясом
  /// около полуночи по Бишкеку получало соседний день и расходилось по дате
  /// с приёмом, к которому относится.
  static String todayIso([DateTime? now]) => clinicTodayIso(now);

  /// Назначает исследование. Возвращает созданный заказ.
  Future<LabOrder> create({
    required String patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required String kind,
    String? analysisTypeId,
    required String analysisTypeName,
    String? serviceId,
    String priority = kOrderRoutine,
    String? orderedByName,
    String? note,
  }) async {
    if (patientId.trim().isEmpty) {
      // Заказ без карты нельзя ни найти в истории, ни закрыть результатом.
      throw ArgumentError('Назначение возможно только для карты пациента');
    }
    final order = LabOrder(
      id: '',
      patientId: patientId,
      patientName: patientName,
      mrn: mrn,
      visitId: visitId,
      kind: kind,
      analysisTypeId: analysisTypeId,
      analysisTypeName: analysisTypeName,
      serviceId: serviceId,
      priority: priority,
      status: kOrderOrdered,
      day: todayIso(),
      note: note,
    );
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      ...order.toMap(),
      'ordered_by': _uid,
      if (orderedByName != null && orderedByName.isNotEmpty)
        'ordered_by_name': orderedByName,
      'ordered_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'orders',
      entity: 'order',
      entityId: ref.id,
      action: 'create',
      summary: 'Назначено: $analysisTypeName — $patientName',
    );
    final doc = await ref.get();
    return LabOrder.fromMap({...?doc.data(), 'id': doc.id});
  }

  /// Потолок рабочего списка.
  ///
  /// Подписка была БЕЗ лимита: открытые назначения копятся (пациент не дошёл,
  /// заказ бросили), и через полгода лаборант получал в поток сотни мёртвых
  /// записей, а сегодняшние пробирки уезжали вниз за ними. Экран обязан
  /// сказать, если упёрся в потолок, — молчаливое усечение читается как
  /// «вот вся работа».
  static const int kWorklistCeiling = 300;

  Query<Map<String, dynamic>> _openQuery() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      // Открытые статусы перечисляем явно: `whereNotIn` по двум закрытым
      // статусам стоил бы дороже и требовал бы отдельного индекса.
      // collected — «материал взят», paid — устаревший статус старых
      // документов (выйти из него можно, войти нельзя).
      .where(
        'status',
        whereIn: <String>[
          kOrderOrdered,
          kOrderCollected,
          kOrderPaid,
          kOrderInProgress,
        ],
      )
      // Свежие сверху: при упоре в потолок отрезается ХВОСТ — самые старые
      // брошенные назначения, а не сегодняшняя работа. Клиент затем
      // пересортировывает список по правилам рабочего списка.
      // Поле `ordered_at`, а НЕ `created_at`: документы заказов несут именно
      // его (см. create() ниже). Firestore исключает из результата документы,
      // в которых поля сортировки нет, поэтому сортировка по несуществующему
      // полю возвращала бы ПУСТОЙ набор всегда — без ошибки, без плашки, с
      // надписью «Открытых назначений нет» при полном штативе пробирок.
      .orderBy('ordered_at', descending: true)
      // На одну больше потолка: ровно 300 открытых назначений — это ВСЕ
      // назначения, и плашка «показаны не все» была бы ложной.
      .limit(kWorklistCeiling + 1);

  List<LabOrder> _parse(QuerySnapshot<Map<String, dynamic>> snap) {
    final out = <LabOrder>[];
    for (final d in snap.docs) {
      try {
        out.add(LabOrder.fromMap({...d.data(), 'id': d.id}));
      } catch (e) {
        unawaited(reportError(e, module: 'orders', operation: 'parse_order'));
      }
    }
    out.sort(compareOrdersForWorklist);
    return out;
  }

  /// Живая подписка на открытые заказы (рабочий список) вместе с признаком
  /// усечения: упор в потолок означает, что открытых назначений больше, и
  /// пустое место внизу списка — не конец работы.
  Stream<OrdersWorklist> watchOpen() => _openQuery().snapshots().map((snap) {
    final all = _parse(snap);
    final truncated = all.length > kWorklistCeiling;
    return OrdersWorklist(
      orders: truncated ? all.sublist(0, kWorklistCeiling) : all,
      truncated: truncated,
    );
  });

  Future<List<LabOrder>> listOpen() async => _parse(await _openQuery().get());

  /// Рабочий список с признаком неполноты.

  /// Заказы пациента — для карты и для связывания результата.
  Future<List<LabOrder>> listForPatient(String patientId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    return _parse(snap);
  }

  /// Заказы за период — для отчёта «назначено / выполнено / отменено».
  Future<List<LabOrder>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .limit(limit)
        .get();
    return _parse(snap);
  }

  /// Переводит заказ в [next]. Проверяет маршрут ДО записи, чтобы вместо
  /// непрозрачного permission-denied пришла понятная ошибка.
  Future<void> _move(
    LabOrder order,
    String next, {
    Map<String, dynamic> extra = const <String, dynamic>{},
    required String summary,
  }) async {
    if (!order.canMoveTo(next)) {
      throw OrderException(
        'Из статуса «${order.statusLabel}» перейти в '
        '«${kOrderStatusLabels[next] ?? next}» нельзя.',
      );
    }
    try {
      await _col.doc(order.id).update(<String, dynamic>{
        'status': next,
        ...extra,
        'clinic_id': ClinicScope.current,
        'updated_by': _uid,
        'updated_at': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      // «Материал взят» правила пропускают только у оплаченного (и не
      // возвращённого) приёма или в клинике без «Кассы». Лаборант приём
      // прочитать не может, поэтому проверить заранее нечем — а голое
      // «недостаточно прав» читалось бы как поломка, а не как «пациент ещё
      // не оплатил». Код смотрим и по тексту (isPermissionDenied): на web
      // ошибка бывает не типизированной.
      if (next == kOrderCollected && isPermissionDenied(e)) {
        throw OrderException(orderCollectDeniedMessage(order.analysisTypeName));
      }
      rethrow;
    }
    await logAudit(
      module: 'orders',
      entity: 'order',
      entityId: order.id,
      action: 'status_change',
      summary: summary,
      changes: <String, dynamic>{'status': next, ...extra},
    );
  }

  // markPaid удалён (фаза 0 «Ибн Сина»): хранимого «оплачено» больше нет,
  // правила этот переход отклоняют. Об оплате говорит приём назначения.

  /// Материал взят (пробирка у лаборатории). Правила пропускают, только если
  /// приём назначения оплачен или у клиники нет «Кассы».
  Future<void> collect(LabOrder order) => _move(
    order,
    kOrderCollected,
    summary: 'Материал взят: ${order.analysisTypeName}',
  );

  /// Лаборатория взяла заказ в работу.
  ///
  /// Из «назначено» — через «материал взят»: в работу правила пускают только
  /// оттуда. Пробирка в руках у лаборанта и есть взятый материал, поэтому
  /// отдельного нажатия не требуется; в журнале остаются оба события.
  Future<void> takeInWork(LabOrder order) async {
    var current = order;
    if (current.status == kOrderOrdered) {
      await collect(current);
      current = LabOrder.fromMap({
        ...current.toMap(),
        'id': current.id,
        'status': kOrderCollected,
      });
    }
    await _move(
      current,
      kOrderInProgress,
      summary: 'Взято в работу: ${order.analysisTypeName}',
    );
  }

  /// Закрывает заказ внесённым результатом.
  ///
  /// [resultId] — документ `analyses/{id}` или `fibroscan/{id}`. Именно эта
  /// связь и делает цепочку замкнутой: по заказу видно, каким документом он
  /// закрыт, а по результату — по какому назначению он сделан.
  Future<void> attachResult(LabOrder order, {required String resultId}) =>
      _move(
        order,
        kOrderResulted,
        extra: <String, dynamic>{'result_id': resultId},
        summary: 'Результат внесён: ${order.analysisTypeName}',
      );

  /// Закрывает заказ результатом, пройдя недостающие шаги маршрута.
  ///
  /// Результат вносится из статуса «в работе», но лаборант часто вносит его
  /// сразу, не нажимая «В работу» отдельно. Прогонять его через лишний клик
  /// ради формальности бессмысленно, поэтому недостающий переход выполняется
  /// здесь — маршрут при этом соблюдён, а в аудите остаются оба события.
  /// Закрывает заказ результатом и списывает расходники по нормам.
  ///
  /// Возвращает итог списания либо `null`, если списывать было нечего.
  Future<WriteOffOutcome?> closeWithResult(
    LabOrder order, {
    required String resultId,
  }) async {
    var current = order;
    if (current.canTakeInWork) {
      await takeInWork(current);
      current = LabOrder.fromMap({
        ...current.toMap(),
        'id': current.id,
        'status': kOrderInProgress,
      });
    }
    await attachResult(current, resultId: resultId);

    // Списываем расходники по нормам ПОСЛЕ того, как результат уже привязан.
    // Порядок принципиален: сбой склада не должен отменять внесённый
    // результат — анализ выполнен, и учёт не имеет права это зачеркнуть.
    // Поэтому же вся операция в try/catch и её исход возвращается, а не
    // бросается.
    return _writeOffMaterials(current);
  }

  /// Автосписание по нормам услуги заказа.
  ///
  /// `null` — списывать нечего: у заказа нет ссылки на услугу прайса, а без
  /// неё непонятно, какие нормы применять. Угадывать по названию нельзя —
  /// переименование позиции в прайсе списало бы не то.
  Future<WriteOffOutcome?> _writeOffMaterials(LabOrder order) async {
    final serviceId = order.serviceId;
    if (serviceId == null || serviceId.isEmpty) return null;
    try {
      return await _ref
          .read(serviceMaterialsRepositoryProvider)
          .writeOffFor(
            serviceId: serviceId,
            reason: 'По норме: ${order.analysisTypeName}',
          );
    } catch (e) {
      // Списание не прошло, а результат уже выдан: остаток на складе
      // разойдётся с реальностью. РАНЬШЕ здесь возвращался `null` — то же
      // самое, что «норм расхода не задано», — и отказ по правам проходил как
      // «нечего списывать»: экран рапортовал об успехе. Теперь сбой назван и
      // доходит до оператора словами.
      await reportError(e, module: 'orders', operation: 'auto_writeoff');
      return WriteOffOutcome(
        written: const <WriteOffLine>[],
        failed: const <({WriteOffLine line, String reason})>[],
        error: friendlyError(e),
      );
    }
  }

  /// Единственный открытый заказ пациента на данный вид исследования.
  ///
  /// `null`, если подходящих нет ИЛИ их несколько: угадывать, какой из двух
  /// одинаковых назначений закрыл результат, нельзя — ошибка тут молча свяжет
  /// документ не с тем назначением.
  Future<LabOrder?> findOpenMatch({
    required String patientId,
    required String analysisTypeName,
  }) async {
    final all = await listForPatient(patientId);
    final matches = all
        .where(
          (o) =>
              o.isOpen &&
              o.analysisTypeName.trim().toLowerCase() ==
                  analysisTypeName.trim().toLowerCase(),
        )
        .toList();
    return matches.length == 1 ? matches.first : null;
  }

  /// Отменяет заказ. Причина обязательна — иначе отмена превращается в способ
  /// молча убрать назначение из отчётности.
  /// Заказ по id — для скана штрихкода с пробирки.
  ///
  /// Точечное чтение, а не поиск по списку: рабочий список показывает только
  /// ОТКРЫТЫЕ заказы за период, а отсканировать могут пробирку недельной
  /// давности или уже закрытый заказ — и об этом надо сказать прямо, а не
  /// «не найдено».
  ///
  /// Чужая клиника отсекается ЗДЕСЬ ЖЕ, а не только правилами: правила вернут
  /// permission-denied, но по нему нельзя отличить «нет доступа» от «нет
  /// документа», а лаборанту нужен внятный ответ. Настоящая граница всё равно
  /// в firestore.rules — эта проверка лишь для сообщения.
  Future<LabOrder?> byId(String id) async {
    final doc = await _col.doc(id).get();
    if (!doc.exists) return null;
    final data = doc.data() ?? const <String, dynamic>{};
    if (data['clinic_id'] != ClinicScope.current) return null;
    return LabOrder.fromMap({...data, 'id': doc.id});
  }

  Future<void> cancel(LabOrder order, {required String reason}) {
    final r = reason.trim();
    if (r.isEmpty) {
      throw ArgumentError.value(reason, 'reason', 'Укажите причину отмены');
    }
    return _move(
      order,
      kOrderCancelled,
      extra: <String, dynamic>{'cancel_reason': r},
      summary: 'Заказ отменён: ${order.analysisTypeName} · $r',
    );
  }
}

/// Рабочий список лаборатории вместе с признаком усечения.
class OrdersWorklist {
  const OrdersWorklist({required this.orders, required this.truncated});

  final List<LabOrder> orders;

  /// Открытых назначений больше, чем поместилось в выборку.
  final bool truncated;
}
