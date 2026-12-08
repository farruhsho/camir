import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../audit/data/audit_writer.dart';
import '../../audit/domain/audit_diff.dart';

/// Единый писатель изменений сотрудника (фаза 5б «Ибн Сина», ТЗ 4.2, 5.10).
///
/// ЗАЧЕМ. С 5б правила принимают правку ЧУЖОГО профиля `staff/{uid}` и его
/// создание только вместе с записью журнала в том же пакете:
/// * `change_id` профиля — id записи `audit`, созданной ЭТИМ пакетом
///   (`!exists` до, `getAfter` после);
/// * запись — `module == 'staff'`, `entity_id == uid`, `clinic_id` —
///   клиника профиля ПОСЛЕ записи (перевод — журнал клиники, КУДА);
/// * «было/стало» ключей прав (`permissions`, `is_superuser`,
///   `is_platform_admin`, `disabled`, `role_ids`, `clinic_id`,
///   `salary_percent`, `sessions_valid_after`, `disabled_kind`) — ровно те
///   значения, что лежали в профиле и лягут в него (`pairOk`);
/// * разблокировка — с причиной (`reason`, от 3 знаков).
///
/// До 5б профиль писался `update()`, а журнал — следом, без гарантии: смена
/// прав могла пройти без строки в журнале, а строка — нести «права: [...]»
/// без того, что было до.
///
/// В пакете — ОДНА запись `staff` и одна запись журнала (ТЗ 5.8: пара на
/// пакет держит предел обращений правил). Зеркало `specialists` — отдельной
/// записью ПОСЛЕ пакета: правило зеркала читает профиль, каким он был до
/// пакета (ТЗ 5.6).
///
/// Другие записи в `staff` в `lib` — только своя узкая ветка «подпись и
/// должность» (`StaffRepository.setOwnSignature`). Сторож —
/// `test/p5b_staff_writer_guard_test.dart`.

/// Изменение профиля [uid] с записью журнала — чистая функция.
///
/// [before] — профиль, каким он лежит в базе (`null` — создание).
/// [fields] — новые значения; `null` в правке — удалить поле (в журнале
/// `to: null`, как его увидят правила). `FieldValue` (время сервера)
/// пишется в профиль, но в «было/стало» не идёт.
AuditedChange staffChange({
  required String uid,
  required Map<String, dynamic>? before,
  required Map<String, Object?> fields,
  required String action,
  required String summary,
  String? reason,
  required String? actorUid,
  String? roleChangeId,
}) {
  final create = before == null;
  final data = <String, dynamic>{};
  if (create) {
    for (final e in fields.entries) {
      if (e.value != null) data[e.key] = e.value;
    }
    data['created_at'] = FieldValue.serverTimestamp();
    data['created_by'] = actorUid;
  } else {
    for (final e in fields.entries) {
      data[e.key] = e.value ?? FieldValue.delete();
    }
    data['updated_by'] = actorUid;
    data['updated_at'] = FieldValue.serverTimestamp();
  }
  final after = <String, Object?>{...?before, ...fields};
  final clinicAfter = after['clinic_id']?.toString();
  final changes = auditDiff(before, after, only: fields.keys);
  // Ключ лежит в профиле со значением null, и его удаляют: для auditDiff
  // это «то же самое», а для правил — изменённый ключ (`affectedKeys`
  // различает null и «нет ключа»), и пара прав для него обязательна. Без
  // неё такая правка получила бы отказ.
  if (before != null) {
    for (final e in fields.entries) {
      if (e.value == null &&
          before.containsKey(e.key) &&
          before[e.key] == null &&
          !kAuditDiffServiceKeys.contains(e.key)) {
        changes[e.key] = <String, Object?>{'from': null, 'to': null};
      }
    }
  }
  return AuditedChange(
    target: PlannedWrite(
      collection: 'staff',
      id: uid,
      data: data,
      create: create,
    ),
    audit: AuditDraft(
      clinicId: clinicAfter,
      module: 'staff',
      entity: 'staff',
      entityId: uid,
      action: action,
      summary: summary,
      changes: changes,
      reason: reason,
      roleChangeId: roleChangeId,
    ),
  );
}

/// Правка ЧУЖОГО профиля [uid] одним пакетом с журналом — по профилю,
/// прочитанному в транзакции (иначе «было» в журнале разошлось бы с тем,
/// что сверяют правила, и правка получила бы отказ).
///
/// Ничего не меняется (те же значения) — не пишет ничего и возвращает
/// `false`. Профиля нет — тоже `false`.
///
/// [summary] получает профиль «до» — описание строится по нему.
///
/// [fieldsOf] — поля, которые зависят от профиля «до» (метка сеансов 5г
/// только растёт: новая считается по лежащей); добавляются к [fields].
///
/// [fieldsFrom] (фаза 5д) — поля целиком по профилю «до» вместо [fields] и
/// [fieldsOf]: разнос правки роли клиники носителю считает его новые права
/// по лежащим (его «+» и «−» сохраняются). `null` из [fieldsFrom] — этому
/// профилю писать нечего. [roleChangeId] — ссылка записи журнала на запись
/// правки роли (`role_change_id`).
Future<bool> writeStaffChange(
  FirebaseFirestore db, {
  required String uid,
  Map<String, Object?> fields = const <String, Object?>{},
  required String action,
  required String Function(Map<String, dynamic> before) summary,
  String? reason,
  Map<String, Object?> Function(Map<String, dynamic> before)? fieldsOf,
  Map<String, Object?>? Function(Map<String, dynamic> before)? fieldsFrom,
  String? roleChangeId,
}) {
  final actor = FirebaseAuth.instance.currentUser?.uid;
  return commitAuditedTransaction(
    db,
    collection: 'staff',
    id: uid,
    plan: (current) {
      if (current == null) return null;
      final Map<String, Object?> all;
      if (fieldsFrom != null) {
        final p = fieldsFrom(current);
        if (p == null) return null;
        all = p;
      } else {
        all = <String, Object?>{...fields, ...?fieldsOf?.call(current)};
      }
      final change = staffChange(
        uid: uid,
        before: current,
        fields: all,
        action: action,
        summary: summary(current),
        reason: reason,
        actorUid: actor,
        roleChangeId: roleChangeId,
      );
      // Пусто в «было/стало» и не блокировка — значения те же, писать
      // нечего (блокировка пишет время сервера, его в разнице нет).
      if ((change.audit.changes?.isEmpty ?? true) &&
          !all.values.any((v) => v is FieldValue)) {
        return null;
      }
      return change;
    },
  );
}

/// Создание профиля [uid] одним пакетом с записью журнала (`create`).
///
/// Создание не читает профиль: его нет, а правило чтения `staff` ссылается
/// на `resource.data` — чтение несуществующего профиля супером было бы
/// отказом.
Future<void> createStaffProfile(
  FirebaseFirestore db, {
  required String uid,
  required Map<String, Object?> fields,
  required String summary,
}) => commitAuditedChange(
  db,
  staffChange(
    uid: uid,
    before: null,
    fields: fields,
    action: 'create',
    summary: summary,
    actorUid: FirebaseAuth.instance.currentUser?.uid,
  ),
);

/// Вид отключения доступа (ТЗ 3.1, 5.6).
enum StaffDisableKind {
  /// «Заблокирован» — нарушение, спорная ситуация; снимается разблокировкой.
  blocked('blocked', 'Заблокировать', 'Блокировка'),

  /// «Неактивен» — уволен, ушёл, длительное отсутствие.
  deactivated('deactivated', 'Деактивировать', 'Деактивация');

  const StaffDisableKind(this.code, this.verb, this.noun);

  /// Значение `disabled_kind`.
  final String code;

  /// Кнопка.
  final String verb;

  /// Существительное для журнала.
  final String noun;

  static StaffDisableKind? fromCode(Object? v) {
    for (final k in values) {
      if (k.code == v) return k;
    }
    return null;
  }
}

/// Поля блокировки — одним набором (правило `blockFieldsOk`): вид,
/// причина 3–500, кто (uid, ФИО и супер-флаг из СВОЕГО профиля — правила
/// сверяют их с ним), время сервера. Метка сеансов сюда НЕ входит: её
/// ставит разблокировка (5г, `StaffRepository.unblock`), и блокировка не
/// зависит ни от часов компьютера, ни от связи с сервером входа.
Map<String, Object?> staffBlockFields({
  required StaffDisableKind kind,
  required String reason,
  required String? actorUid,
  required String actorName,
  required bool actorIsSuperuser,
}) => <String, Object?>{
  'disabled': true,
  'disabled_kind': kind.code,
  'blocked_reason': reason.trim(),
  'blocked_at': FieldValue.serverTimestamp(),
  'blocked_by': actorUid,
  'blocked_by_name': actorName.trim(),
  'blocked_by_super': actorIsSuperuser,
};

/// Причина блокировки и разблокировки — от 3 до 500 знаков (правила).
const int kBlockReasonMin = 3;
const int kBlockReasonMax = 500;
