import '../../../core/auth/role_catalog.dart' show roleSuperadmin;
import '../../audit/domain/audit_entry.dart';
import 'staff_member.dart';

/// Полоса «Профиль создан или повышен владельцем платформы ДД.ММ» у
/// супер-админа клиники (фаза 5ж, ТЗ 5.11; раздел 0, «Чего правила не
/// могут»).
///
/// ЗАЧЕМ. Разрешение на медданные — мера с журналом, а не стена: владелец
/// платформы может завести себе учётную запись в клинике или повысить там
/// сотрудника до супер-админа и читать клинику как её сотрудник. С 5б такое
/// заведение и повышение правила принимают только вместе с записью журнала
/// клиники — здесь эта запись становится видна суперу клиники на плитке
/// профиля, а не только в журнале.
///
/// КАК ОПРЕДЕЛЁН ВЛАДЕЛЕЦ. Записать журнал о сотруднике ЭТОЙ клиники может
/// её сотрудник или владелец платформы (`createSameClinic() ||
/// isPlatform()`). Автора, которого нет среди сотрудников клиники, оставил
/// владелец платформы: свой профиль он держит в домашней клинике. (Перевести
/// сотрудника в другую клинику тоже может только владелец — такой автор
/// попал бы сюда же; это тоже его действие.)
///
/// В ДОМАШНЕЙ клинике владельца («Цадмир») он — её сотрудник и заводит
/// профили как её администратор; там отметок нет: полоса — о действиях
/// владельца в ЧУЖОЙ клинике, где он мог бы обойти разрешение на медданные.

/// Сколько последних записей журнала о сотрудниках читать за открытие
/// «Сотрудников» (индекс `audit (clinic_id, module, created_at ↓)`).
const int kPlatformMarksScan = 300;

/// Отметка профиля: что сделал владелец платформы и когда.
class PlatformOwnerMark {
  const PlatformOwnerMark({
    required this.created,
    required this.promoted,
    this.at,
    this.byName,
  });

  /// Профиль заведён владельцем платформы.
  final bool created;

  /// Профиль повышен владельцем до супер-админа.
  final bool promoted;

  /// Последнее такое действие (время сервера).
  final DateTime? at;

  /// ФИО владельца из записи журнала.
  final String? byName;
}

/// Отметки по сотрудникам клиники и признак неполноты.
class PlatformOwnerMarks {
  const PlatformOwnerMarks({
    required this.marks,
    required this.truncated,
    this.auditModuleOff = false,
  });

  /// Модуль «Журнал изменений» у клиники выключен (ревью 5ж): правила не
  /// отдают журнал и супер-админу, запрос не делается, отметки не
  /// проверяются — [kPlatformMarksAuditOffNote].
  const PlatformOwnerMarks.auditModuleOff()
    : marks = const <String, PlatformOwnerMark>{},
      truncated = false,
      auditModuleOff = true;

  /// uid сотрудника → отметка.
  final Map<String, PlatformOwnerMark> marks;

  /// Прочитаны не все записи о сотрудниках: более ранние действия
  /// владельца могли не попасть.
  final bool truncated;

  /// См. [PlatformOwnerMarks.auditModuleOff].
  final bool auditModuleOff;
}

/// Новое значение поля из «было/стало» записи журнала: с 5б — `{from, to}`,
/// до 5б — пара `[было, стало]`.
Object? _to(Object? change) {
  if (change is Map) return change['to'];
  if (change is List && change.length == 2) return change[1];
  return null;
}

/// Запись — заведение профиля или повышение до супер-админа.
bool _isCreateOrPromotion(AuditEntry e) {
  if (e.action == 'create') return true;
  if (_to(e.changes['is_superuser']) == true) return true;
  return _to(e.changes['role']) == roleSuperadmin;
}

/// Чистая функция: отметки по записям журнала [entries] (модуль `staff`
/// клиники [clinicId], свежие сверху) и сотрудникам [staff] (список
/// «Сотрудников» супера — сотрудники его клиники).
PlatformOwnerMarks platformOwnerMarksOf({
  required List<AuditEntry> entries,
  required List<StaffMember> staff,
  required String clinicId,
  bool truncated = false,
}) {
  final inClinic = <String, StaffMember>{
    for (final s in staff)
      if (s.clinicId == clinicId) s.uid: s,
  };
  bool byOwner(String? uid) =>
      uid != null && uid.isNotEmpty && !inClinic.containsKey(uid);

  final marks = <String, PlatformOwnerMark>{};
  // Свежие сверху: первая подходящая запись — самая поздняя; более ранние
  // только добавляют вид действия.
  for (final e in entries) {
    if (e.module != 'staff') continue;
    final target = e.entityId;
    if (target == null || target.isEmpty) continue;
    if (!_isCreateOrPromotion(e) || !byOwner(e.createdBy)) continue;
    final was = marks[target];
    final created = e.action == 'create';
    marks[target] = PlatformOwnerMark(
      created: (was?.created ?? false) || created,
      promoted: (was?.promoted ?? false) || !created,
      at: was?.at ?? e.createdAt,
      byName: was?.byName ?? e.createdByName,
    );
  }
  return PlatformOwnerMarks(marks: marks, truncated: truncated);
}

String _two(int v) => v.toString().padLeft(2, '0');

/// Текст полосы: «Профиль создан владельцем платформы ДД.ММ» /
/// «… повышен до супер-админа …» / «… создан и повышен …».
String platformOwnerMarkText(PlatformOwnerMark m) {
  final what = m.created && m.promoted
      ? 'создан и повышен до супер-админа'
      : m.created
      ? 'создан'
      : 'повышен до супер-админа';
  final at = m.at;
  final when = at == null
      ? ''
      : ' ${_two(at.toLocal().day)}.${_two(at.toLocal().month)}';
  final name = (m.byName ?? '').trim();
  final who = name.isEmpty ? '' : ' ($name)';
  return 'Профиль $what владельцем платформы$who$when';
}

/// Пометка над списком, если прочитаны не все записи о сотрудниках.
const String kPlatformMarksTruncatedNote =
    'Отметки «создан или повышен владельцем платформы» — по последним '
    '$kPlatformMarksScan записям журнала о сотрудниках; более ранние '
    'действия смотрите в «Журнале изменений».';

/// Отметки не проверены: у клиники выключен модуль «Журнал изменений»
/// (его включает владелец платформы в окне «Клиники»). Не сбой связи.
const String kPlatformMarksAuditOffNote =
    'Модуль «Журнал изменений» у клиники выключен — отметки «создан или '
    'повышен владельцем платформы» не проверяются, и записей о действиях '
    'владельца платформы клиника не видит. Модуль включает владелец '
    'платформы в окне «Клиники».';

/// Отметки не проверены: журнал не прочитался.
const String kPlatformMarksFailedNote =
    'Не удалось прочитать журнал о сотрудниках — отметки «создан или '
    'повышен владельцем платформы» не проверены.';
