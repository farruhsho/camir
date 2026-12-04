import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../domain/access_log_entry.dart';

/// Журнал доступа к медданным. Обычный `Provider` (не keep-alive с данными
/// клиники): в нём лишь отметки «когда писали просмотр», и ключ отметки
/// содержит клинику и сотрудника — следующему вошедшему они ничего не
/// гасят.
final accessLogRepositoryProvider = Provider<AccessLogRepository>((ref) {
  return AccessLogRepository(
    () => FirebaseFirestore.instance,
    clinicId: () => ClinicScope.current,
    uid: () => ref.read(authControllerProvider).user?.id,
    labWorkflowOn: () => _labWorkflowOnNow(ref),
  );
});

/// Журнал за период — экран «Журнал доступа к медданным». [patientId] —
/// только этот пациент (`null` — все).
final accessLogForPeriodProvider = FutureProvider.autoDispose
    .family<AccessLogPage, ({DateRange range, String? patientId})>(
      (ref, q) => ref
          .watch(accessLogRepositoryProvider)
          .forPeriod(q.range, patientId: q.patientId),
    );

/// Включён ли «Лабораторный процесс» у клиники сессии — ждёт документ
/// клиники, если он ещё не пришёл (первые секунды после входа), но не
/// дольше 15 секунд: дольше — «нет», и запись не пишется. Пропустить
/// запись лаборатории в эти секунды лучше, чем написать лишнюю у
/// «Цадмир», у которой модуля нет и журнала быть не должно.
Future<bool> _labWorkflowOnNow(Ref ref) => accessLogGateOpen(
  state: ref.read(labWorkflowStateProvider),
  clinic: () => ref.read(currentClinicProvider.future),
  sessionClinicId: () => ClinicScope.current,
);

/// Ворота журнала: писать ли запись — по состоянию модуля [state]; пока
/// оно неизвестно — по документу клиники [clinic], но не дольше [timeout].
///
/// Вынесено из провайдера ради теста: ворота, которые держат «Цадмир» без
/// единой записи журнала, раньше не проверял ни один тест — поломка
/// `off → true` оставляла зелёными все 116 тестов журнала (проверка
/// интеграции фазы 3). При `off` документ клиники не читается вовсе.
Future<bool> accessLogGateOpen({
  required LabWorkflowState state,
  required Future<Clinic?> Function() clinic,
  required String? Function() sessionClinicId,
  Duration timeout = const Duration(seconds: 15),
}) async {
  switch (state) {
    case LabWorkflowState.on:
      return true;
    case LabWorkflowState.off:
      return false;
    case LabWorkflowState.unknown:
      try {
        final c = await clinic().timeout(timeout);
        return labWorkflowEnabled(
          clinic: c,
          sessionClinicId: sessionClinicId(),
        );
      } catch (_) {
        return false;
      }
  }
}

/// Страница журнала вместе с признаком «прочитаны не все».
class AccessLogPage {
  const AccessLogPage({required this.entries, required this.truncated});

  final List<AccessLogEntry> entries;
  final bool truncated;
}

/// Журнал доступа к медицинским данным (`access_log`, контракт P5).
///
/// Пишется ТОЛЬКО в клинике с «Лабораторным процессом»: у «Цадмир
/// (основная)» ни одной лишней записи и ни одного лишнего чтения на
/// ежедневных путях (открытие карты, печать). Сбой записи не мешает работе
/// — журнал не должен останавливать приём; сбой уходит в отчёт об ошибках.
class AccessLogRepository {
  /// [db] — лениво: вне лаборатории [log] к базе не обращается вовсе (и
  /// экран карты пациента в тестах без Firebase не падает на журнале).
  AccessLogRepository(
    FirebaseFirestore Function() db, {
    required String? Function() clinicId,
    required String? Function() uid,
    required Future<bool> Function() labWorkflowOn,
    AccessLogThrottle? throttle,
  }) : _dbOf = db,
       _clinicId = clinicId,
       _uid = uid,
       _labWorkflowOn = labWorkflowOn,
       _throttle = throttle ?? AccessLogThrottle();

  final FirebaseFirestore Function() _dbOf;

  FirebaseFirestore get _db => _dbOf();
  final String? Function() _clinicId;
  final String? Function() _uid;
  final Future<bool> Function() _labWorkflowOn;
  final AccessLogThrottle _throttle;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('access_log');

  /// Записывает, что сотрудник [action] ([kAccessActions]) медданные
  /// пациента [patientId]; [objectId] — id результата или номер бланка.
  ///
  /// Ничего не делает: вне клиники с «Лабораторным процессом»; без
  /// пациента; повторный просмотр той же карты в течение минуты. Владелец
  /// платформы в чужой клинике пишется ТОЖЕ: его доступ к медданным
  /// клиники — ровно то, что журнал обязан ей показать (правила это
  /// разрешают).
  ///
  /// Не ждёт сервер: с офлайн-персистентностью ожидание подтверждения
  /// без связи не кончилось бы, а открытие карты не должно ждать журнала.
  Future<void> log({
    required String patientId,
    required String action,
    String? objectId,
  }) async {
    final pid = patientId.trim();
    if (pid.isEmpty || !kAccessActions.contains(action)) return;
    final clinic = _clinicId();
    final uid = _uid();
    if (clinic == null || clinic.isEmpty || uid == null || uid.isEmpty) {
      return;
    }
    if (!await _labWorkflowOn()) return;
    // Клиника могла смениться, пока ждали документ клиники.
    if (_clinicId() != clinic) return;
    if (!_throttle.shouldLog(
      clinicId: clinic,
      uid: uid,
      patientId: pid,
      action: action,
    )) {
      return;
    }
    unawaited(
      _col
          .add(
            buildAccessLogEntry(
              clinicId: clinic,
              uid: uid,
              patientId: pid,
              action: action,
              objectId: objectId,
              serverTime: FieldValue.serverTimestamp(),
            ),
          )
          .then<void>((_) {}, onError: _report),
    );
  }

  /// Выгрузка медданных многих пациентов (журнал анализов PDF/Excel): по
  /// записи на КАЖДОГО пациента — журнал отвечает на вопрос «кто видел
  /// данные этого пациента», и одна запись «выгружен журнал» на него не
  /// ответила бы. Записи журнала без карты пациента (внесены вручную) —
  /// одной строкой без пациента: «без карты: N» (правила допускают пустого
  /// пациента только у выгрузки). Пакетами по 400 (предел пакета — 500).
  Future<void> logExport({
    required Iterable<String?> patientIds,
    required String objectId,
  }) async {
    final ids = <String>{};
    var withoutCard = 0;
    for (final p in patientIds) {
      final t = p?.trim() ?? '';
      if (t.isEmpty) {
        withoutCard++;
      } else {
        ids.add(t);
      }
    }
    if (ids.isEmpty && withoutCard == 0) return;
    final clinic = _clinicId();
    final uid = _uid();
    if (clinic == null || clinic.isEmpty || uid == null || uid.isEmpty) {
      return;
    }
    if (!await _labWorkflowOn()) return;
    if (_clinicId() != clinic) return;
    final entries = <Map<String, dynamic>>[
      for (final pid in ids)
        buildAccessLogEntry(
          clinicId: clinic,
          uid: uid,
          patientId: pid,
          action: kAccessExport,
          objectId: objectId,
          serverTime: FieldValue.serverTimestamp(),
        ),
      if (withoutCard > 0)
        buildAccessLogEntry(
          clinicId: clinic,
          uid: uid,
          patientId: '',
          action: kAccessExport,
          objectId: '$objectId · без карты пациента: $withoutCard',
          serverTime: FieldValue.serverTimestamp(),
        ),
    ];
    for (var i = 0; i < entries.length; i += 400) {
      final batch = _db.batch();
      for (final e in entries.skip(i).take(400)) {
        batch.set(_col.doc(), e);
      }
      unawaited(batch.commit().then<void>((_) {}, onError: _report));
    }
  }

  void _report(Object e) {
    unawaited(reportError(e, module: 'access_log', operation: 'write'));
  }

  /// Записи за период [range], новые сверху; [patientId] — только по этому
  /// пациенту.
  ///
  /// Индексы: `access_log (clinic_id ↑, at ↓)` и
  /// `(clinic_id ↑, patient_id ↑, at ↓)`. Каждый запрос — отдельным
  /// оператором: сторож индексов читает цепочку до «;».
  Future<AccessLogPage> forPeriod(
    DateRange range, {
    String? patientId,
    int limit = 500,
  }) async {
    final r = range.normalized();
    final from = Timestamp.fromDate(DateTime.parse('${r.fromIso}T00:00:00'));
    final to = Timestamp.fromDate(DateTime.parse('${r.toIso}T23:59:59'));
    final QuerySnapshot<Map<String, dynamic>> snap;
    if (patientId == null) {
      snap = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('at', isGreaterThanOrEqualTo: from)
          .where('at', isLessThanOrEqualTo: to)
          .orderBy('at', descending: true)
          .limit(limit + 1)
          .get();
    } else {
      snap = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('patient_id', isEqualTo: patientId)
          .where('at', isGreaterThanOrEqualTo: from)
          .where('at', isLessThanOrEqualTo: to)
          .orderBy('at', descending: true)
          .limit(limit + 1)
          .get();
    }
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    return AccessLogPage(
      entries: [for (final d in docs) AccessLogEntry.fromMap(d.id, d.data())],
      truncated: truncated,
    );
  }
}
