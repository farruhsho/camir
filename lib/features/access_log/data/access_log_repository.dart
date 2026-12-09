import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../audit/data/audit_writer.dart';
import '../domain/access_log_entry.dart';
import '../../../core/auth/platform_med_access.dart';

/// Журнал доступа к медданным. Обычный `Provider` (не keep-alive с данными
/// клиники): в нём лишь отметки «когда писали просмотр», и ключ отметки
/// содержит клинику и сотрудника — следующему вошедшему они ничего не
/// гасят.
///
/// С фазы 5в журнал ведётся в КАЖДОЙ клинике, а не только с «Лабораторным
/// процессом»: решение владельца 06.12.2026 (ТЗ фазы 5, раздел 9, ответ 3).
final accessLogRepositoryProvider = Provider<AccessLogRepository>((ref) {
  return AccessLogRepository(
    () => FirebaseFirestore.instance,
    clinicId: () => ClinicScope.current,
    uid: () => ref.read(authControllerProvider).user?.id,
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

/// Страница журнала вместе с признаком «прочитаны не все».
class AccessLogPage {
  const AccessLogPage({required this.entries, required this.truncated});

  final List<AccessLogEntry> entries;
  final bool truncated;
}

/// Журнал доступа к медицинским данным (`access_log`, контракт P5).
///
/// До фазы 5в писался только в клинике с «Лабораторным процессом»; с 5в —
/// в каждой клинике (решение владельца 06.12.2026, ТЗ раздел 9, ответ 3):
/// около одной записи на открытие карты, повтор за минуту не пишется. Сбой
/// записи не мешает работе — журнал не должен останавливать приём; сбой
/// уходит в отчёт об ошибках.
///
/// `session_id` текущего входа (фаза 5б приняла его в правилах, клиент 5в
/// его кладёт) — тем же способом, что журнал изменений: берётся перед
/// каждой записью, отказ правил — один повтор без него и строка в журнал
/// ошибок ([withSessionFallback]).
class AccessLogRepository {
  /// [db] — лениво: без пациента или без входа [log] к базе не обращается
  /// вовсе (и экран карты пациента в тестах без Firebase не падает на
  /// журнале). [add] и [addAll] — запись одной и многих записей (по
  /// умолчанию — Firestore), [sessionId] — `uid__auth_time` текущего
  /// входа, [report] — журнал ошибок; подменяются в тестах.
  AccessLogRepository(
    FirebaseFirestore Function() db, {
    required String? Function() clinicId,
    required String? Function() uid,
    Future<String?> Function()? sessionId,
    Future<void> Function(Map<String, dynamic> entry)? add,
    Future<void> Function(List<Map<String, dynamic>> entries)? addAll,
    AuditErrorSink? report,
    AccessLogThrottle? throttle,
  }) : _dbOf = db,
       _clinicId = clinicId,
       _uid = uid,
       _sessionId = sessionId ?? currentAuditSessionId,
       _addOverride = add,
       _addAllOverride = addAll,
       _report = report ?? reportError,
       _throttle = throttle ?? AccessLogThrottle();

  final FirebaseFirestore Function() _dbOf;

  FirebaseFirestore get _db => _dbOf();
  final String? Function() _clinicId;
  final String? Function() _uid;
  final Future<String?> Function() _sessionId;
  final Future<void> Function(Map<String, dynamic> entry)? _addOverride;
  final Future<void> Function(List<Map<String, dynamic>> entries)?
  _addAllOverride;
  final AuditErrorSink _report;
  final AccessLogThrottle _throttle;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('access_log');

  Future<void> _add(Map<String, dynamic> e) =>
      _addOverride?.call(e) ?? _col.add(e).then<void>((_) {});

  /// Пакетами по 400 (предел пакета — 500).
  Future<void> _addAll(List<Map<String, dynamic>> entries) async {
    final custom = _addAllOverride;
    if (custom != null) return custom(entries);
    final commits = <Future<void>>[];
    for (var i = 0; i < entries.length; i += 400) {
      final batch = _db.batch();
      for (final e in entries.skip(i).take(400)) {
        batch.set(_col.doc(), e);
      }
      commits.add(batch.commit());
    }
    await Future.wait(commits);
  }

  /// Запись с `session_id` и повтором без него; любой сбой — в журнал
  /// ошибок (только коды). Никогда не бросает.
  Future<void> _write(
    List<Map<String, dynamic>> entries, {
    required String what,
  }) async {
    try {
      await withSessionFallback<void>(
        sessionId: _sessionId,
        what: 'access_log/$what',
        report: _report,
        attempt: (sid) {
          final withSid = <Map<String, dynamic>>[
            for (final e in entries)
              <String, dynamic>{
                ...e,
                if (sid != null && sid.isNotEmpty) 'session_id': sid,
              },
          ];
          return withSid.length == 1 ? _add(withSid.single) : _addAll(withSid);
        },
      );
    } catch (e) {
      unawaited(
        _report(
          AuditWriteFailure(
            'Запись журнала доступа не удалась (${auditErrorCode(e)}). $what',
          ),
          module: 'access_log',
          operation: 'write',
        ),
      );
    }
  }

  /// Записывает, что сотрудник [action] ([kAccessActions]) медданные
  /// пациента [patientId]; [objectId] — id результата или номер бланка.
  ///
  /// Ничего не делает: без пациента; без клиники или входа; повторный
  /// просмотр того же (карты, вложения) в течение минуты. Владелец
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
    if (!_throttle.shouldLog(
      clinicId: clinic,
      uid: uid,
      patientId: pid,
      action: action,
      objectId: objectId,
    )) {
      return;
    }
    unawaited(
      _write(<Map<String, dynamic>>[
        buildAccessLogEntry(
          clinicId: clinic,
          uid: uid,
          patientId: pid,
          action: action,
          objectId: objectId,
          serverTime: FieldValue.serverTimestamp(),
        ),
      ], what: action),
    );
  }

  /// Выгрузка медданных многих пациентов (журнал анализов PDF/Excel): по
  /// записи на КАЖДОГО пациента — журнал отвечает на вопрос «кто видел
  /// данные этого пациента», и одна запись «выгружен журнал» на него не
  /// ответила бы. Записи журнала без карты пациента (внесены вручную) —
  /// одной строкой без пациента: «без карты: N» (правила допускают пустого
  /// пациента только у выгрузки). Пакетами по 400 (предел пакета — 500).
  /// Не ждёт сервер, как и [log].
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
    unawaited(_write(entries, what: kAccessExport));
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
