import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/update/build_id.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/domain/staff_profile.dart' show authTimeSecFromClaims;
import 'audit_platform.dart';

/// Запись журнала `audit` — общая часть для [logAudit] (одиночная запись) и
/// пакетного писателя ([commitAuditedChange], [commitAuditedTransaction]):
/// фаза 5б «Ибн Сина», ТЗ 3.3, 4.2, 5.10.
///
/// Здесь — ВСЁ, что кладётся в запись журнала: набор её ключей закрыт
/// правилом `audit create` (`keys().hasOnly([...])`), и сторож
/// `test/p5b_audit_keys_guard_test.dart` сверяет ключи [auditDocData] со
/// списком в firestore.rules. Писатель журнала один — эта карта.

/// Кто пишет и откуда — для записи журнала.
///
/// ЗАЧЕМ СТАТИК. [logAudit] — функция верхнего уровня без `ref` (её зовут
/// сотни мест), а имя автора раньше читалось из `staff/{uid}` на КАЖДУЮ
/// запись журнала — лишнее чтение из общей квоты. С 5а свой профиль и так
/// живой (`ownStaffProvider`); `AuthController` кладёт сюда его ФИО и
/// супер-флаг при каждом новом состоянии сессии, роутер — раздел.
class AuditSession {
  AuditSession._();

  /// uid, чьё ФИО лежит в [authorName]. Другой вошедший uid — имя не его.
  static String? authorUid;

  /// `full_name.trim()` своего профиля — ровно то, с чем правило
  /// `audit create` сверяет `created_by_name`, а правило блокировки —
  /// `blocked_by_name`. Пусто — ФИО в профиле нет.
  static String authorName = '';

  /// У автора `is_superuser` — для `blocked_by_super` (правила сверяют с
  /// профилем автора).
  static bool authorIsSuperuser = false;

  /// Раздел приложения — маршрут без параметров (`/staff`), его ставит
  /// роутер ([auditSectionOf]).
  static String? section;

  /// Автор сессии: [uid] и его профиль.
  static void setAuthor({
    required String? uid,
    required String fullName,
    required bool isSuperuser,
  }) {
    authorUid = uid;
    authorName = fullName.trim();
    authorIsSuperuser = isSuperuser;
  }

  /// Сброс при выходе.
  static void clear() {
    authorUid = null;
    authorName = '';
    authorIsSuperuser = false;
  }
}

/// Имя автора для `created_by_name`: ФИО из подписки на свой профиль, а если
/// оно не того uid или пусто — сам uid (правило принимает и его).
String? auditAuthorName(String? uid) {
  if (uid == null) return null;
  if (AuditSession.authorUid == uid && AuditSession.authorName.isNotEmpty) {
    return AuditSession.authorName;
  }
  return uid;
}

/// Раздел для записи журнала из шаблона маршрута go_router (`fullPath`):
/// путь до первого параметра, без запроса. `/patients/:id` → `/patients`.
/// Id пациента в журнал не попадает — только раздел.
String? auditSectionOf(String? fullPath) {
  if (fullPath == null) return null;
  var p = fullPath.split('?').first.split('#').first;
  final param = p.indexOf('/:');
  if (param >= 0) p = p.substring(0, param);
  if (p.isEmpty) p = '/';
  return p.length > 120 ? p.substring(0, 120) : p;
}

/// Сколько ждать токен для `session_id`. Без связи и с истёкшим токеном
/// `getIdTokenResult()` идёт за новым в сеть — запись журнала не должна
/// висеть из-за этого: по таймауту пишем без `session_id` (правило это
/// разрешает — старая вкладка тоже пишет без него).
const Duration kAuditSessionIdTimeout = Duration(seconds: 3);

/// `uid__auth_time` ТЕКУЩЕГО входа — то, с чем правило сверяет
/// `session_id` (`request.auth.uid + '__' + string(token.auth_time)`).
///
/// Берётся из `getIdTokenResult()` ПЕРЕД КАЖДОЙ записью, а не хранится в
/// сессии: продление паролем (`reauthenticateWithCredential`) меняет
/// `auth_time` без выхода, и сохранённое значение молча роняло бы журнал
/// всех модулей. Токен без сети и без клейма — `null` (пишем без поля).
Future<String?> currentAuditSessionId({
  Duration timeout = kAuditSessionIdTimeout,
}) async {
  try {
    final u = FirebaseAuth.instance.currentUser;
    if (u == null) return null;
    final token = await u.getIdTokenResult().timeout(timeout);
    final at = authTimeSecFromClaims(token.claims);
    return at == null ? null : '${u.uid}__$at';
  } catch (_) {
    return null;
  }
}

/// Отказ правил (`permission-denied`). На web ошибка из транзакции приходит
/// из JS-обёртки нетипизированной — смотрим и на текст.
bool isPermissionDenied(Object e) {
  if (e is FirebaseException && e.code == 'permission-denied') return true;
  final s = e.toString().toLowerCase();
  return s.contains('permission-denied') ||
      s.contains('permission_denied') ||
      s.contains('insufficient permission');
}

/// Журнал ошибок — по форме [reportError] (подменяется в тестах).
typedef AuditErrorSink =
    Future<void> Function(
      Object error, {
      required String module,
      required String operation,
      StackTrace? stack,
    });

/// Сбой записи журнала — для журнала ошибок. Только коды: ни описания, ни
/// ФИО, ни id пациента (журнал ошибок читают разработчики).
class AuditWriteFailure implements Exception {
  const AuditWriteFailure(this.text);

  final String text;

  @override
  String toString() => text;
}

/// Код ошибки без её текста (текст Firestore может нести путь документа).
String auditErrorCode(Object e) {
  if (e is FirebaseException) return e.code;
  return isPermissionDenied(e) ? 'permission-denied' : e.runtimeType.toString();
}

/// Запись с `session_id`; отказ правил — ОДИН повтор без него и строка в
/// журнал ошибок (ТЗ 3.3, 5.10).
///
/// [sessionId] вызывается ПЕРЕД КАЖДОЙ записью (каждым вызовом этой
/// функции). Отказ при `session_id == null` или не отказ правил (сеть) —
/// пробрасывается как есть: повтор без поля его не лечит.
///
/// [what] — коды для журнала ошибок («staff/update»), без персональных
/// данных.
Future<T> withSessionFallback<T>({
  required Future<String?> Function() sessionId,
  required Future<T> Function(String? sessionId) attempt,
  required String what,
  AuditErrorSink report = reportError,
}) async {
  final sid = await sessionId();
  try {
    return await attempt(sid);
  } catch (e) {
    if (sid == null || !isPermissionDenied(e)) rethrow;
    unawaited(
      report(
        AuditWriteFailure(
          'Запись журнала с session_id отклонена (${auditErrorCode(e)}) — '
          'повтор без session_id. $what',
        ),
        module: 'audit',
        operation: 'session_retry',
      ),
    );
    return attempt(null);
  }
}

/// Карта записи журнала — ЕДИНСТВЕННОЕ место, где собираются её ключи
/// (сторож: ключи ⊆ `hasOnly` правила `audit create`).
///
/// Пустые и `null` значения не пишутся: «нет ключа» — это «не задано».
/// `created_at` — время сервера (правило требует `== request.time`).
Map<String, dynamic> auditDocData({
  required String? clinicId,
  required String module,
  required String entity,
  String? entityId,
  required String action,
  String? summary,
  Map<String, dynamic>? changes,
  String? reason,
  required String? createdBy,
  String? createdByName,
  String? sessionId,
  String? section,
  String? userAgent,
  String? buildId,
  String? roleChangeId,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'module': module,
  'entity': entity,
  if (entityId != null && entityId.isNotEmpty) 'entity_id': entityId,
  'action': action,
  if (summary != null && summary.isNotEmpty) 'summary': summary,
  if (changes != null && changes.isNotEmpty) 'changes': changes,
  if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
  'created_by': createdBy,
  if (createdByName != null && createdByName.isNotEmpty)
    'created_by_name': createdByName,
  'created_at': FieldValue.serverTimestamp(),
  if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
  if (section != null && section.isNotEmpty) 'section': section,
  if (userAgent != null && userAgent.isNotEmpty)
    'user_agent': userAgent.length > 300
        ? userAgent.substring(0, 300)
        : userAgent,
  if (buildId != null && buildId.isNotEmpty) 'build_id': buildId,
  // Фаза 5д (ТЗ 3.3, 5.8): запись о разносе правки роли клиники носителю
  // ссылается на запись журнала самой правки роли.
  if (roleChangeId != null && roleChangeId.isNotEmpty)
    'role_change_id': roleChangeId,
};

/// Запись журнала без того, что знает только момент записи (`session_id`,
/// время сервера).
class AuditDraft {
  const AuditDraft({
    required this.clinicId,
    required this.module,
    required this.entity,
    this.entityId,
    required this.action,
    this.summary,
    this.changes,
    this.reason,
    this.roleChangeId,
  });

  final String? clinicId;
  final String module;
  final String entity;
  final String? entityId;
  final String action;
  final String? summary;
  final Map<String, dynamic>? changes;
  final String? reason;

  /// Id записи журнала правки роли клиники, которую разносят этому
  /// носителю (`role_change_id`, фаза 5д).
  final String? roleChangeId;

  /// Готовая карта записи: автор, раздел, браузер, сборка и [sessionId].
  Map<String, dynamic> toData({
    required String? createdBy,
    required String? sessionId,
  }) => auditDocData(
    clinicId: clinicId,
    module: module,
    entity: entity,
    entityId: entityId,
    action: action,
    summary: summary,
    changes: changes,
    reason: reason,
    createdBy: createdBy,
    createdByName: auditAuthorName(createdBy),
    sessionId: sessionId,
    section: AuditSession.section,
    userAgent: _userAgent,
    buildId: kEmbeddedBuildId,
    roleChangeId: roleChangeId,
  );
}

String? _cachedUserAgent;
String get _userAgent => _cachedUserAgent ??= auditUserAgent();

/// Один документ, который пишется в пакете вместе с записью журнала.
class PlannedWrite {
  const PlannedWrite({
    required this.collection,
    required this.id,
    required this.data,
    this.create = false,
  });

  final String collection;
  final String id;

  /// Поля записи (без `change_id` — его ставит писатель).
  final Map<String, dynamic> data;

  /// `set` нового документа; иначе — `update` существующего.
  final bool create;
}

/// Изменение «документ + запись журнала о нём» — ОДНА пара на пакет
/// (ТЗ 4.0 п. 7, 5.8): при самом строгом подсчёте обращений правил это не
/// больше 10.
class AuditedChange {
  const AuditedChange({required this.target, required this.audit});

  final PlannedWrite target;
  final AuditDraft audit;
}

/// Куда раскладываются записи пакета (`WriteBatch`, `Transaction` или
/// запись в тесте).
abstract class AuditWriteSink {
  void set(String collection, String id, Map<String, dynamic> data);
  void update(String collection, String id, Map<String, dynamic> data);
}

/// Раскладывает [change] в [sink]: документ с `change_id` = [auditId] и
/// запись журнала с этим id. Правила проверяют, что запись журнала создана
/// ЭТИМ пакетом (`!exists` до, `getAfter` после).
void stageAuditedChange(
  AuditWriteSink sink,
  AuditedChange change, {
  required String auditId,
  required String? createdBy,
  required String? sessionId,
}) {
  final t = change.target;
  final data = <String, dynamic>{...t.data, 'change_id': auditId};
  if (t.create) {
    sink.set(t.collection, t.id, data);
  } else {
    sink.update(t.collection, t.id, data);
  }
  sink.set(
    'audit',
    auditId,
    change.audit.toData(createdBy: createdBy, sessionId: sessionId),
  );
}

class _BatchSink implements AuditWriteSink {
  _BatchSink(this.db, this.batch);

  final FirebaseFirestore db;
  final WriteBatch batch;

  @override
  void set(String collection, String id, Map<String, dynamic> data) =>
      batch.set(db.collection(collection).doc(id), data);

  @override
  void update(String collection, String id, Map<String, dynamic> data) =>
      batch.update(db.collection(collection).doc(id), data);
}

class _TxSink implements AuditWriteSink {
  _TxSink(this.db, this.tx);

  final FirebaseFirestore db;
  final Transaction tx;

  @override
  void set(String collection, String id, Map<String, dynamic> data) =>
      tx.set(db.collection(collection).doc(id), data);

  @override
  void update(String collection, String id, Map<String, dynamic> data) =>
      tx.update(db.collection(collection).doc(id), data);
}

/// Пишет [change] одним пакетом с записью журнала. Отказ правил с
/// `session_id` — один повтор без него (тот же id записи журнала: первый
/// пакет не записал ничего).
///
/// [auditId] — id записи журнала, если его надо знать заранее (фаза 5д:
/// создание роли клиники возвращает его вызывающему).
Future<void> commitAuditedChange(
  FirebaseFirestore db,
  AuditedChange change, {
  AuditErrorSink report = reportError,
  String? auditId,
}) {
  final aid = auditId ?? db.collection('audit').doc().id;
  final uid = FirebaseAuth.instance.currentUser?.uid;
  return withSessionFallback<void>(
    sessionId: currentAuditSessionId,
    what: '${change.audit.module}/${change.audit.action}',
    report: report,
    attempt: (sid) {
      final batch = db.batch();
      stageAuditedChange(
        _BatchSink(db, batch),
        change,
        auditId: aid,
        createdBy: uid,
        sessionId: sid,
      );
      return batch.commit();
    },
  );
}

/// Новый id записи журнала — заранее, для [commitAuditedTransaction]
/// (`auditId`), когда его надо знать до записи (фаза 5д: правка роли
/// клиники — `role_change_id` разноса носителям). Ссылка на коллекцию
/// журнала — только в этом файле (сторож test/p5b_audit_keys_guard_test.dart).
String newAuditId(FirebaseFirestore db) => db.collection('audit').doc().id;

/// То же, что [commitAuditedChange], но изменение строится по документу,
/// ПРОЧИТАННОМУ в транзакции: «было» в журнале — ровно то, что лежит в
/// документе (правила сверяют пары с ним). [plan] получает текущие данные
/// документа `collection/id` (`null` — документа нет) и возвращает
/// изменение или `null` — писать нечего. Возвращает, было ли что писать.
///
/// [auditId] — id записи журнала, если его надо знать заранее (фаза 5д:
/// запись правки роли клиники — `role_change_id` разноса носителям).
Future<bool> commitAuditedTransaction(
  FirebaseFirestore db, {
  required String collection,
  required String id,
  required AuditedChange? Function(Map<String, dynamic>? current) plan,
  AuditErrorSink report = reportError,
  String? auditId,
}) {
  final aid = auditId ?? db.collection('audit').doc().id;
  final uid = FirebaseAuth.instance.currentUser?.uid;
  return withSessionFallback<bool>(
    sessionId: currentAuditSessionId,
    what: '$collection/update',
    report: report,
    attempt: (sid) => db.runTransaction<bool>((tx) async {
      final snap = await tx.get(db.collection(collection).doc(id));
      final change = plan(snap.exists ? snap.data() : null);
      if (change == null) return false;
      assert(change.target.collection == collection && change.target.id == id);
      stageAuditedChange(
        _TxSink(db, tx),
        change,
        auditId: aid,
        createdBy: uid,
        sessionId: sid,
      );
      return true;
    }),
  );
}

/// Ввод-вывод одиночной записи журнала ([logAudit]) — подменяется в тестах.
class AuditIo {
  const AuditIo({
    required this.uid,
    required this.sessionId,
    required this.add,
    required this.report,
  });

  /// Вошедший uid (`created_by`).
  final String? Function() uid;

  /// `session_id` текущего входа — перед каждой записью.
  final Future<String?> Function() sessionId;

  /// Добавить запись в `audit`.
  final Future<void> Function(Map<String, dynamic> data) add;

  final AuditErrorSink report;
}

String? _firebaseUid() => FirebaseAuth.instance.currentUser?.uid;

Future<void> _firebaseAdd(Map<String, dynamic> data) =>
    FirebaseFirestore.instance.collection('audit').add(data);

/// Настоящий ввод-вывод: Firebase.
const AuditIo kFirebaseAuditIo = AuditIo(
  uid: _firebaseUid,
  sessionId: currentAuditSessionId,
  add: _firebaseAdd,
  report: reportError,
);

/// Текущий ввод-вывод [logAudit].
@visibleForTesting
AuditIo auditIo = kFirebaseAuditIo;

/// Одиночная запись журнала — тело [logAudit]. Никогда не бросает.
Future<void> writeAuditEntry(AuditDraft draft, {AuditIo? io}) async {
  final x = io ?? auditIo;
  try {
    final uid = x.uid();
    await withSessionFallback<void>(
      sessionId: x.sessionId,
      what: '${draft.module}/${draft.action}',
      report: x.report,
      attempt: (sid) => x.add(draft.toData(createdBy: uid, sessionId: sid)),
    );
  } catch (e) {
    // Best-effort: журнал НИКОГДА не ломает логируемую операцию. Но и не
    // пропадает молча (раньше ошибка глоталась без следа) — коды в журнал
    // ошибок, без описания и имён.
    unawaited(
      x.report(
        AuditWriteFailure(
          'Запись журнала не удалась (${auditErrorCode(e)}). '
          '${draft.module}/${draft.action}',
        ),
        module: 'audit',
        operation: 'write',
      ),
    );
  }
}

/// Клиника записи по умолчанию — клиника текущей сессии.
String? defaultAuditClinic() => ClinicScope.current;
