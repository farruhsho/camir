import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../domain/all_clinics_audit.dart';
import '../domain/audit_entry.dart';
import 'audit_writer.dart';
import '../../../core/utils/date_range.dart';

export '../domain/audit_diff.dart' show auditDiff;
export 'audit_writer.dart' show AuditSession;

final auditRepositoryProvider = Provider<AuditRepository>(
  (ref) => AuditRepository(FirebaseFirestore.instance),
);

/// Последние записи «Журнала изменений», свежие сверху.
///
/// keep-alive (top-level, НЕ autoDispose) — журнал читают из нескольких мест,
/// незачем перечитывать при каждом входе на экран. Обновление — через
/// `ref.invalidate(auditLogProvider)` (кнопка «Обновить» на экране).
final auditLogProvider = FutureProvider<AuditPage>(
  (ref) => ref.watch(auditRepositoryProvider).recent(),
);

/// Журнал за ВЫБРАННЫЙ период — то, по чему идёт настоящий разбор.
///
/// Экран по умолчанию смотрел последние 300 записей без выбора периода: в
/// работающей клинике это несколько дней, и вопрос «кто это сделал на прошлой
/// неделе» ответа не имел вообще. Теперь период задаёт запрос, а не удача.
///
/// `family` по диапазону + autoDispose: периодов много, держать их все в
/// памяти незачем, а повторный выбор того же диапазона отдаётся из кэша
/// Riverpod мгновенно.
final auditForPeriodProvider = FutureProvider.autoDispose
    .family<AuditPage, DateRange>(
      (ref, range) => ref.watch(auditRepositoryProvider).forPeriod(range),
    );

/// Страница журнала вместе с признаком «показаны не все».
///
/// Молчание об усечении — это утверждение «больше записей нет». Директор
/// разбирается по журналу, кто неделю назад погасил результат или аннулировал
/// счёт; прокрутив до конца и не найдя записи, он заключал, что операции не
/// было. На деле она просто не поместилась в последние триста.
class AuditPage {
  const AuditPage({required this.entries, required this.truncated});

  final List<AuditEntry> entries;

  /// Записей в журнале больше, чем загружено.
  final bool truncated;
}

/// Доступ к журналу аудита в **Firestore** (коллекция `audit`) — только чтение
/// последних записей. Запись выполняется top-level функцией [logAudit] (журнал
/// append-only: правка/удаление запрещены правилами Firestore).
class AuditRepository {
  AuditRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col => _db.collection('audit');

  /// Записи за период [range], свежие сверху.
  ///
  /// Фильтр по `created_at` (серверное время записи) — именно по нему человек
  /// и ищет: «что происходило во вторник». Границы включительно: `to` берётся
  /// концом дня, иначе записи последнего дня периода выпадали бы.
  Future<AuditPage> forPeriod(DateRange range, {int limit = 1500}) async {
    final r = range.normalized();
    final from = DateTime.parse('${r.fromIso}T00:00:00');
    final to = DateTime.parse('${r.toIso}T23:59:59');
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('created_at', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .where('created_at', isLessThanOrEqualTo: Timestamp.fromDate(to))
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    return AuditPage(
      entries: docs
          .map((d) => AuditEntry.fromMap({...d.data(), 'id': d.id}))
          .toList(),
      truncated: truncated,
    );
  }

  /// Порция журнала ОДНОЙ клиники [clinicId] за период — для «Все
  /// клиники» у владельца платформы (фаза 5б). [after] — курсор прошлой
  /// порции ([ClinicAuditFeed.cursor]); `null` — с начала.
  Future<ClinicAuditFeed> clinicPage(
    ClinicAuditFeed feed,
    DateRange range, {
    int limit = kAllClinicsAuditPage,
  }) async {
    final r = range.normalized();
    final from = DateTime.parse('${r.fromIso}T00:00:00');
    final to = DateTime.parse('${r.toIso}T23:59:59');
    try {
      var q = _col
          .where('clinic_id', isEqualTo: feed.clinicId)
          .where('created_at', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
          .where('created_at', isLessThanOrEqualTo: Timestamp.fromDate(to))
          .orderBy('created_at', descending: true);
      final cursor = feed.cursor;
      if (cursor is DocumentSnapshot) q = q.startAfterDocument(cursor);
      final snap = await q.limit(limit + 1).get();
      final more = snap.docs.length > limit;
      final docs = more ? snap.docs.sublist(0, limit) : snap.docs;
      return feed.append(
        [
          for (final d in docs) AuditEntry.fromMap({...d.data(), 'id': d.id}),
        ],
        hasMore: more,
        cursor: docs.isEmpty ? cursor : docs.last,
      );
    } catch (_) {
      return ClinicAuditFeed(
        clinicId: feed.clinicId,
        clinicName: feed.clinicName,
        entries: feed.entries,
        hasMore: feed.hasMore,
        cursor: feed.cursor,
        failed: true,
      );
    }
  }

  /// Последняя запись журнала клиники [clinicId], сделанная сотрудником
  /// [uid] (карточка сотрудника, фаза 5в, ТЗ 5.3); `null` — записей нет.
  /// Индекс `audit (clinic_id ↑, created_by ↑, created_at ↓)`.
  Future<AuditEntry?> lastByAuthor({
    required String clinicId,
    required String uid,
  }) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: clinicId)
        .where('created_by', isEqualTo: uid)
        .orderBy('created_at', descending: true)
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return null;
    final d = snap.docs.first;
    return AuditEntry.fromMap(<String, dynamic>{...d.data(), 'id': d.id});
  }

  /// История изменений записи [entityId] (карточка сотрудника — его uid,
  /// фаза 5в, ТЗ 5.3) в журнале клиники [clinicId], свежие сверху.
  /// Индекс `audit (clinic_id ↑, entity_id ↑, created_at ↓)`.
  Future<List<AuditEntry>> historyOf({
    required String clinicId,
    required String entityId,
    int limit = 20,
  }) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: clinicId)
        .where('entity_id', isEqualTo: entityId)
        .orderBy('created_at', descending: true)
        .limit(limit)
        .get();
    return <AuditEntry>[
      for (final d in snap.docs)
        AuditEntry.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
    ];
  }

  /// Последние [limit] записей журнала, свежие сверху (по `created_at`).
  ///
  /// Берём на одну больше запрошенного, чтобы знать, есть ли ещё. Директор
  /// разбирается по этому журналу, кто неделю назад погасил результат или
  /// аннулировал счёт: прокрутив до конца и не найдя записи, он заключал, что
  /// операции не было — а она просто не поместилась в последние триста.
  Future<AuditPage> recent({int limit = 300}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    return AuditPage(
      entries: docs
          .map((d) => AuditEntry.fromMap({...d.data(), 'id': d.id}))
          .toList(),
      truncated: truncated,
    );
  }
}

/// Пишет запись в журнал аудита (коллекция `audit`).
///
/// **Best-effort по контракту:** НИКОГДА не бросает — падение аудита не
/// должно ломать основную мутацию, которую он логирует. Но и не пропадает
/// молча: отказ уходит в журнал ошибок кодами, без описания и имён
/// ([writeAuditEntry]).
///
/// Штампует автора (`created_by` = текущий `FirebaseAuth` uid,
/// `created_by_name` — ФИО из подписки на свой профиль, [AuditSession]; до
/// фазы 5б — отдельным чтением `staff/{uid}` на КАЖДУЮ запись) и
/// `created_at` серверным временем. С 5б ещё `session_id` (из токена перед
/// каждой записью; отказ — один повтор без него), `section`, `user_agent`,
/// `build_id` (ТЗ 3.3).
///
/// [action]: create|update|delete|void|refund|status_change|role_change|
/// block|unblock|archive и др. — подписи в `kAuditActionLabels`.
///
/// [changes] — с 5б в форме [auditDiff]: `{поле: {from, to}}`.
/// [reason] — причина действия (отдельное поле записи, ТЗ 3.3).
///
/// [clinicId] — в журнал КАКОЙ клиники запись; по умолчанию — клиники
/// текущей сессии ([ClinicScope.current]). Указывать явно, когда действие
/// касается другой клиники: владелец платформы продлевает оплату,
/// приостанавливает или заводит администратора клинике B, сидя в клинике C.
/// Раньше такие записи («Оплата клиники «B»: …», ФИО и email её
/// администратора) ложились в журнал C — их читал директор чужой клиники,
/// а в журнале самой B следа не оставалось. Правило `audit create` владельца
/// пускает в журнал любой клиники (`createSameClinic() || isPlatform()`).
///
/// Записи о СОТРУДНИКАХ сюда не идут: они пишутся одним пакетом с профилем
/// (`writeStaffChange`, ТЗ 5.10).
Future<void> logAudit({
  required String module,
  required String entity,
  String? entityId,
  required String action,
  String? summary,
  Map<String, dynamic>? changes,
  String? clinicId,
  String? reason,
}) => writeAuditEntry(
  AuditDraft(
    clinicId: clinicId ?? ClinicScope.current,
    module: module,
    entity: entity,
    entityId: entityId,
    action: action,
    summary: summary,
    changes: changes,
    reason: reason,
  ),
);
