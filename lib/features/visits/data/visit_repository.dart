import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/visit.dart';
import '../../../core/constants/period_scan.dart';

final visitRepositoryProvider = Provider<VisitRepository>(
  (ref) => VisitRepository(FirebaseFirestore.instance),
);

/// Приёмы клиники «Цадмир» в **Firestore** (коллекция `visits`) — без бэкенда,
/// клиент пишет/читает напрямую (по образцу `patients_repository`). Ключи
/// документов — snake_case, как ждёт [Visit]. Порядковый номер приёма
/// (`queue_number`) выдаётся последовательно из посуточного счётчика
/// `counters/{clinic_id}__queue-YYYY-MM-DD` в транзакции (счётчик — свой на
/// клинику и на день).
///
/// Мульти-клиничность: каждый приём штампуется `clinic_id` активной сессии
/// ([ClinicScope.current]); список за день дополнительно фильтруется по нему.
class VisitRepository {
  VisitRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('visits');

  /// Сегодняшняя дата в ISO `YYYY-MM-DD` (день приёма).
  static String todayIso() {
    final n = DateTime.now();
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  /// Создаёт приём в статусе `awaiting_payment`: атомарно выдаёт `queue_number`
  /// из счётчика `counters/{clinic_id}__queue-{день}` и пишет документ с денорм.
  /// полями пациента и выбранной услугой (`service_name`/`service_price`).
  /// Штампует `created_by`/`created_at`.
  Future<Visit> create({
    String? patientId,
    required String mrn,
    required String patientName,
    required int birthYear,
    String? phone,
    String? referral,
    String? serviceId,
    String? serviceName,
    num? servicePrice,
    String? note,
  }) async {
    final day = todayIso();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final docRef = _col.doc();
    var queueNumber = 0;
    await _db.runTransaction((tx) async {
      final counterRef = _db
          .collection('counters')
          .doc('${ClinicScope.current}__queue-$day');
      final snap = await tx.get(counterRef);
      final current = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      queueNumber = next;
      tx.set(counterRef, <String, dynamic>{
        'seq': next,
      }, SetOptions(merge: true));
      tx.set(docRef, <String, dynamic>{
        if (_clean(patientId) != null) 'patient_id': _clean(patientId),
        'mrn': mrn,
        'patient_name': patientName,
        'birth_year': birthYear,
        if (_clean(phone) != null) 'phone': _clean(phone),
        if (_clean(referral) != null) 'referral': _clean(referral),
        if (_clean(serviceId) != null) 'service_id': _clean(serviceId),
        if (_clean(serviceName) != null) 'service_name': _clean(serviceName),
        'service_price': ?servicePrice,
        'status': kVisitAwaitingPayment,
        'queue_number': next,
        'day': day,
        if (_clean(note) != null) 'note': _clean(note),
        'clinic_id': ClinicScope.current,
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    });
    final doc = await docRef.get();
    final visit = Visit.fromMap({...?doc.data(), 'id': doc.id});
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: docRef.id,
      action: 'create',
      summary: 'Регистрация приёма № $queueNumber — $patientName',
    );
    return visit;
  }

  /// Запрос «приёмы за сегодня» (по возрастанию `queue_number`). Общий для
  /// разового чтения и для живой подписки, чтобы они не разошлись.
  Query<Map<String, dynamic>> _todayQuery() => _col
      .where('clinic_id', isEqualTo: ClinicScope.current)
      .where('day', isEqualTo: todayIso())
      .orderBy('queue_number');

  List<Visit> _parseVisits(
    QuerySnapshot<Map<String, dynamic>> snap,
    Set<String>? statuses,
  ) {
    var visits = snap.docs
        .map((d) => Visit.fromMap({...d.data(), 'id': d.id}))
        .toList();
    if (statuses != null && statuses.isNotEmpty) {
      visits = visits.where((v) => statuses.contains(v.status)).toList();
    }
    return visits;
  }

  /// Приёмы за сегодня, по возрастанию `queue_number`. [statuses] —
  /// опциональный фильтр по статусам (на клиенте), чтобы не плодить составные
  /// индексы.
  Future<List<Visit>> listToday({Set<String>? statuses}) async {
    final snap = await _todayQuery().get();
    return _parseVisits(snap, statuses);
  }

  /// Живая подписка на приёмы за сегодня — тот же запрос, что [listToday], но
  /// через `snapshots()`.
  ///
  /// Нужна потому, что регистратура — многопользовательский экран: два
  /// регистратора за соседними окнами видели рассинхронизированные списки до
  /// тех пор, пока кто-нибудь не нажмёт «Обновить». Подписка не требует ни
  /// сервера, ни новых зависимостей, ни изменения модели.
  Stream<List<Visit>> watchToday({Set<String>? statuses}) =>
      _todayQuery().snapshots().map((snap) => _parseVisits(snap, statuses));

  /// Приёмы за период (обе границы включительно) — источник журнала приёмов и
  /// отчёта стойки (записей / отменено / неявки). Индекс
  /// `(clinic_id, day, queue_number)` уже есть; порядок `orderBy` начинается с
  /// поля диапазона, как требует Firestore. [statuses] фильтруется на клиенте,
  /// чтобы не плодить индексы под каждую комбинацию.
  Future<List<Visit>> listForPeriod(
    DateRange range, {
    Set<String>? statuses,
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .orderBy('queue_number')
        .limit(limit)
        .get();
    return _parseVisits(snap, statuses);
  }

  /// Закрывает приём отменой ([kVisitCancelled]) или неявкой ([kVisitNoShow]).
  ///
  /// [reason] обязательна для отмены: без причины «отмена» становится способом
  /// молча убрать приём из отчётности. Для неявки причина необязательна.
  /// Отменить можно только НЕОПЛАЧЕННЫЙ приём ([Visit.canCancel]): по
  /// оплаченному деньги уже в кассе, и правильный путь — возврат, иначе отчёт
  /// кассы разойдётся со списком приёмов.
  Future<void> close(
    Visit visit, {
    required String status,
    String? reason,
  }) async {
    if (status != kVisitCancelled && status != kVisitNoShow) {
      throw ArgumentError.value(
        status,
        'status',
        'Недопустимый статус закрытия',
      );
    }
    if (!visit.canCancel) {
      throw StateError(
        'Приём в статусе «${visit.statusLabel}» закрыть нельзя. '
        'Для оплаченного приёма оформите возврат в кассе.',
      );
    }
    final r = reason?.trim();
    if (status == kVisitCancelled && (r == null || r.isEmpty)) {
      throw ArgumentError.value(reason, 'reason', 'Укажите причину отмены');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(visit.id).update(<String, dynamic>{
      'status': status,
      'closed_at': FieldValue.serverTimestamp(),
      if (r != null && r.isNotEmpty) 'cancel_reason': r,
      'clinic_id': ClinicScope.current,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    final label = kVisitStatusLabels[status] ?? status;
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: visit.id,
      action: 'status_change',
      summary: r == null || r.isEmpty
          ? 'Приём закрыт: $label · талон №${visit.queueNumber}'
          : 'Приём закрыт: $label · талон №${visit.queueNumber} · $r',
      changes: <String, dynamic>{
        'status': status,
        if (r != null && r.isNotEmpty) 'cancel_reason': r,
      },
    );
  }

  /// Переводит приём в статус `paid` (после инкассации в регистратуре).
  /// Штампует `paid_at` + `updated_by`/`updated_at`.
  Future<void> markPaid(String id) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(id).update(<String, dynamic>{
      'status': kVisitPaid,
      'paid_at': FieldValue.serverTimestamp(),
      'clinic_id': ClinicScope.current,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: id,
      action: 'mark_paid',
      summary: 'Приём оплачен',
      changes: <String, dynamic>{'status': kVisitPaid},
    );
  }

  /// Завершает приём (`paid` → `done`) — напр. после направления к специалисту.
  /// Штампует `done_at` + `updated_by`/`updated_at`.
  Future<void> markDone(String id) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(id).update(<String, dynamic>{
      'status': kVisitDone,
      'done_at': FieldValue.serverTimestamp(),
      'clinic_id': ClinicScope.current,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'visits',
      entity: 'visit',
      entityId: id,
      action: 'mark_done',
      summary: 'Приём завершён',
      changes: <String, dynamic>{'status': kVisitDone},
    );
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Приёмы на сегодня (все статусы, по возрастанию номера) — ЖИВАЯ подписка.
///
/// `StreamProvider`, а не `FutureProvider`: список обновляется у всех
/// открытых регистратур сразу, без нажатия «Обновить». Сохранённые
/// `ref.invalidate(todayVisitsProvider)` остаются валидными (пересоздают
/// подписку) и нужны при смене клиники и при переходе суток.
final todayVisitsProvider = StreamProvider<List<Visit>>(
  (ref) => ref.watch(visitRepositoryProvider).watchToday(),
);
