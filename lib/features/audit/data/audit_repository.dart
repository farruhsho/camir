import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/platform_med_access.dart';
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
  (ref) => ref
      .watch(auditRepositoryProvider)
      .recent(medClosed: !ref.watch(platformMedAccessProvider).readable),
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
      (ref, range) => ref
          .watch(auditRepositoryProvider)
          .forPeriod(
            range,
            // Владелец платформы в чужой клинике без разрешения на медданные
            // (или пока оно не узнано) — только записи о сотрудниках, ролях,
            // клинике и настройках (5ж). Открыли доступ — перечитается сам.
            medClosed: !ref.watch(platformMedAccessProvider).readable,
          ),
    );

/// Страница журнала вместе с признаком «показаны не все».
///
/// Молчание об усечении — это утверждение «больше записей нет». Директор
/// разбирается по журналу, кто неделю назад погасил результат или аннулировал
/// счёт; прокрутив до конца и не найдя записи, он заключал, что операции не
/// было. На деле она просто не поместилась в последние триста.
class AuditPage {
  const AuditPage({
    required this.entries,
    required this.truncated,
    this.medClosed = false,
  });

  final List<AuditEntry> entries;

  /// Записей в журнале больше, чем загружено.
  final bool truncated;

  /// Прочитаны только записи модулей [kPlatformAuditAlwaysModules]:
  /// владелец платформы без разрешения клиники на медданные (фаза 5ж).
  final bool medClosed;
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
  ///
  /// [medClosed] (фаза 5ж) — владелец платформы без разрешения клиники на
  /// медданные: только записи о сотрудниках, ролях, клинике и настройках
  /// (`module in`, индекс `audit (clinic_id, module, created_at ↓)`). Без
  /// фильтра правила такой запрос отклоняют целиком.
  Future<AuditPage> forPeriod(
    DateRange range, {
    int limit = 1500,
    bool medClosed = false,
  }) async {
    final r = range.normalized();
    final from = DateTime.parse('${r.fromIso}T00:00:00');
    final to = DateTime.parse('${r.toIso}T23:59:59');
    final snap = medClosed
        ? await _col
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('module', whereIn: kPlatformAuditAlwaysModules)
              .where(
                'created_at',
                isGreaterThanOrEqualTo: Timestamp.fromDate(from),
              )
              .where('created_at', isLessThanOrEqualTo: Timestamp.fromDate(to))
              .orderBy('created_at', descending: true)
              .limit(limit + 1)
              .get()
        : await _col
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where(
                'created_at',
                isGreaterThanOrEqualTo: Timestamp.fromDate(from),
              )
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
      medClosed: medClosed,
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
      // Клиника без разрешения на медданные (5ж) — только записи о
      // сотрудниках, ролях, клинике и настройках: `module in`.
      var q = feed.medClosed
          ? _col
                .where('clinic_id', isEqualTo: feed.clinicId)
                .where('module', whereIn: kPlatformAuditAlwaysModules)
                .where(
                  'created_at',
                  isGreaterThanOrEqualTo: Timestamp.fromDate(from),
                )
                .where(
                  'created_at',
                  isLessThanOrEqualTo: Timestamp.fromDate(to),
                )
                .orderBy('created_at', descending: true)
          : _col
                .where('clinic_id', isEqualTo: feed.clinicId)
                .where(
                  'created_at',
                  isGreaterThanOrEqualTo: Timestamp.fromDate(from),
                )
                .where(
                  'created_at',
                  isLessThanOrEqualTo: Timestamp.fromDate(to),
                )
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
        medClosed: feed.medClosed,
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

  /// Последние [limit] записей журнала клиники [clinicId] о сотрудниках
  /// (модуль `staff`), свежие сверху — для отметок «создан или повышен
  /// владельцем платформы» у супер-админа клиники (фаза 5ж, ТЗ 5.11).
  /// Индекс `audit (clinic_id, module, created_at ↓)`.
  Future<AuditPage> staffModuleRecent({
    required String clinicId,
    int limit = 300,
  }) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: clinicId)
        .where('module', isEqualTo: 'staff')
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    return AuditPage(
      entries: <AuditEntry>[
        for (final d in docs)
          AuditEntry.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
      ],
      truncated: truncated,
    );
  }

  /// История сотрудника [entityId] для владельца платформы БЕЗ разрешения
  /// клиники [clinicId] на медданные (фаза 5ж): только записи модуля
  /// `staff`. Запрос — по индексу 5ж `audit (clinic_id, module,
  /// created_at ↓)` (составного с `entity_id` нет): последние [scan] записей
  /// о сотрудниках клиники, отбор по сотруднику в памяти. Карточку чужой
  /// клиники владелец открывает редко; квота — не больше [scan] чтений.
  Future<List<AuditEntry>> staffHistoryOf({
    required String clinicId,
    required String entityId,
    int limit = 20,
    int scan = 200,
  }) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: clinicId)
        .where('module', isEqualTo: 'staff')
        .orderBy('created_at', descending: true)
        .limit(scan)
        .get();
    return <AuditEntry>[
      for (final d in snap.docs)
        if (d.data()['entity_id'] == entityId)
          AuditEntry.fromMap(<String, dynamic>{...d.data(), 'id': d.id}),
    ].take(limit).toList();
  }

  /// Последние [limit] записей журнала, свежие сверху (по `created_at`).
  ///
  /// Берём на одну больше запрошенного, чтобы знать, есть ли ещё. Директор
  /// разбирается по этому журналу, кто неделю назад погасил результат или
  /// аннулировал счёт: прокрутив до конца и не найдя записи, он заключал, что
  /// операции не было — а она просто не поместилась в последние триста.
  ///
  /// [medClosed] — как у [forPeriod] (фаза 5ж).
  Future<AuditPage> recent({int limit = 300, bool medClosed = false}) async {
    final snap = medClosed
        ? await _col
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('module', whereIn: kPlatformAuditAlwaysModules)
              .orderBy('created_at', descending: true)
              .limit(limit + 1)
              .get()
        : await _col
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
      medClosed: medClosed,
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
