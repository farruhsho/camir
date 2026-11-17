import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../domain/audit_entry.dart';
import '../../../core/utils/date_range.dart';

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
/// **Best-effort по контракту:** обёрнута в try/catch и НИКОГДА не бросает —
/// падение аудита не должно ломать основную мутацию, которую он логирует.
/// Штампует автора (`created_by` = текущий `FirebaseAuth` uid, `created_by_name`
/// — best-effort из staff/{uid}) и `created_at` серверным временем.
///
/// [action]: create|update|delete|void|refund|status_change|role_change|
/// disable|archive.
///
/// [clinicId] — в журнал КАКОЙ клиники запись; по умолчанию — клиники
/// текущей сессии ([ClinicScope.current]). Указывать явно, когда действие
/// касается другой клиники: владелец платформы продлевает оплату,
/// приостанавливает или заводит администратора клинике B, сидя в клинике C.
/// Раньше такие записи («Оплата клиники «B»: …», ФИО и email её
/// администратора) ложились в журнал C — их читал директор чужой клиники,
/// а в журнале самой B следа не оставалось. Правило `audit create` владельца
/// пускает в журнал любой клиники (`createSameClinic() || isPlatform()`).
Future<void> logAudit({
  required String module,
  required String entity,
  String? entityId,
  required String action,
  String? summary,
  Map<String, dynamic>? changes,
  String? clinicId,
}) async {
  try {
    final db = FirebaseFirestore.instance;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final name = await _resolveName(db, uid);
    await db.collection('audit').add(<String, dynamic>{
      'clinic_id': clinicId ?? ClinicScope.current,
      'module': module,
      'entity': entity,
      if (entityId != null && entityId.isNotEmpty) 'entity_id': entityId,
      'action': action,
      if (summary != null && summary.isNotEmpty) 'summary': summary,
      if (changes != null && changes.isNotEmpty) 'changes': changes,
      'created_by': uid,
      if (name != null && name.isNotEmpty) 'created_by_name': name,
      'created_at': FieldValue.serverTimestamp(),
    });
  } catch (_) {
    // Best-effort: аудит НИКОГДА не должен ломать логируемую операцию.
  }
}

/// Имя автора для журнала: `full_name` из staff/{uid}, иначе сам uid.
/// Best-effort — при любой ошибке возвращаем uid (или null, если не залогинен).
/// Сотрудник по правилам Firestore может читать только свой профиль staff/{uid},
/// что и требуется (логируем всегда от имени текущего пользователя).
Future<String?> _resolveName(FirebaseFirestore db, String? uid) async {
  if (uid == null) return null;
  try {
    final doc = await db.collection('staff').doc(uid).get();
    final name = (doc.data()?['full_name'] as String?)?.trim();
    if (name != null && name.isNotEmpty) return name;
  } catch (_) {
    // Нет доступа/офлайн — откатываемся на uid.
  }
  return uid;
}
