import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/auth/temp_rights.dart' show tempRightsOf;

/// Сотрудник клиники «Цадмир» — документ коллекции Firestore `staff/{uid}`.
///
/// Простой immutable-класс с [fromMap] (по образцу [Patient]). Ключи документа —
/// snake_case. Права (`permissions`) и супер-флаг (`is_superuser`) хранятся в
/// документе, чтобы по ним гейтили firestore.rules; в UI роль показывается
/// человеко-читаемо ([displayRole]).
class StaffMember {
  const StaffMember({
    required this.uid,
    required this.email,
    required this.fullName,
    required this.role,
    this.clinicId = '',
    this.isSuperuser = false,
    this.isPlatformAdmin = false,
    this.disabled = false,
    this.permissions = const <String>[],
    this.permissionsRecorded = true,
    this.signaturePng,
    this.position,
    this.createdAt,
    this.salaryPercent,
    this.disabledKind,
    this.blockedReason,
    this.blockedByName,
    this.blockedAt,
    this.phone,
    this.invitedAt,
    this.inviteSentAt,
    this.lastLoginAt,
    this.sessionsValidAfter,
    this.sessionsValidAfterBy,
    this.sessionsMarkPresent = false,
    this.roleIds,
    this.blockedBySuper,
    this.tempUntil = const <String, DateTime>{},
  });

  /// Временные права (`temp_until`, фаза 5е): код → срок, КАК ЗАПИСАНЫ —
  /// истёкшие тоже (их снимает таймер на экране и правила в базе, а из
  /// карты — следующая запись). Действующие — срок позже «сейчас»
  /// (`activeTempRights`). Коды, которые временными не бывают, и значения
  /// не-отметки времени не берутся: права они не дают.
  final Map<String, DateTime> tempUntil;

  /// Отключил супер-админ (`blocked_by_super`, фаза 5б). `null` — ключа нет
  /// (отключён до 5б): такого включает только супер (правила 5д).
  final bool? blockedBySuper;

  /// Роли сотрудника (`role_ids`, фаза 5д): `catalog:<имя>` или
  /// `<клиника>__<ключ>`, до 5 штук. `null` — ключа нет (профиль до 5д или
  /// с одной ролью каталога — тогда роль одна, [role]). Правами не являются:
  /// права — только [permissions].
  final List<String>? roleIds;

  /// Телефон (фаза 5в, ≤ 40 знаков). `null` — не записан.
  final String? phone;

  /// Заведён приглашением письмом (фаза 5в): время сервера при создании.
  final DateTime? invitedAt;

  /// Письмо-приглашение ушло (фаза 5в). Нет при [invitedAt] — письмо не
  /// отправлено: статус «Приглашён (письмо не отправлено)».
  final DateTime? inviteSentAt;

  /// Последний вход, записанный приложением (фаза 5в, без гарантии:
  /// пишется своей веткой при настоящем входе, сбой входу не мешает).
  final DateTime? lastLoginAt;

  /// Метка «сеансы до этого момента недействительны» (`sessions_valid_after`,
  /// фаза 5г) КАК ЗАПИСАНА: целые секунды Unix, `null` — ключа нет. Не
  /// число (в обход приложения) — тоже как есть: правила на ней падают, и
  /// экран это говорит, а не прячет.
  final Object? sessionsValidAfter;

  /// Кто поставил метку (uid).
  final String? sessionsValidAfterBy;

  /// Ключ `sessions_valid_after` в профиле есть (даже `null`: для правил
  /// это не «нет метки», а метка, на которой они падают).
  final bool sessionsMarkPresent;

  /// Метка секундами или `null` (ключа нет или не число).
  int? get sessionsValidAfterSec {
    final v = sessionsValidAfter;
    return v is num ? v.toInt() : null;
  }

  /// Вид отключения (фаза 5б): `blocked` | `deactivated`; `null` — не
  /// записан (отключён до 5б или включён).
  final String? disabledKind;

  /// Причина ПОСЛЕДНЕЙ блокировки или деактивации. После разблокировки
  /// поля `blocked_*` остаются как были — история в журнале.
  final String? blockedReason;

  /// Кто отключил (ФИО из его профиля в момент блокировки).
  final String? blockedByName;

  /// Когда отключён (время сервера).
  final DateTime? blockedAt;

  /// UID Firebase Auth (он же id документа staff).
  final String uid;
  final String email;
  final String fullName;

  /// Роль (значение из `kCadmirRoles`) либо пустая строка — «без роли».
  final String role;

  /// Клиника сотрудника (`clinics/{id}`). Пустая строка — у старых профилей,
  /// заведённых до мульти-клиничности (бэкфилл назначает `default`).
  final String clinicId;

  /// Полный доступ (проставляется только супер-админом/в консоли).
  final bool isSuperuser;

  /// Владелец платформы (`is_platform_admin`): ведёт реестр клиник, и его не
  /// останавливают ни модули, ни оплата, ни приостановка.
  ///
  /// ЗАЧЕМ ПОЛЕ В СПИСКЕ СОТРУДНИКОВ. Профиль владельца лежит в его домашней
  /// клинике (обычно `default`), и супер-админ этой клиники видит его в
  /// «Сотрудниках» наравне с остальными. Раньше модель флага не знала, и
  /// меню предлагало директору «Отключить» владельца: правила это пропускали,
  /// после чего у владельца пропадали и реестр клиник, и персонал, а вернуть
  /// профиль можно было только через консоль Firebase. Теперь правила
  /// профиль владельца клиническому супер-админу не отдают, а интерфейс по
  /// этому полю не предлагает действий, которые правила отклонят.
  final bool isPlatformAdmin;

  /// Доступ отозван: правила отказывают такому сотруднику на каждом запросе,
  /// вход его не пускает (`signInRefusal`), а открытая вкладка выходит по
  /// подписке на свой профиль.
  final bool disabled;

  /// Гранулярные permission-коды сотрудника (`patients.read`, `payments.refund`
  /// …) — ЕДИНСТВЕННЫЙ источник его прав (фаза 5а): их проверяют правила, по
  /// ним же строятся кнопки. Роль задаёт шаблон при заведении и смене роли,
  /// редактор «Права» правит список точечно. У супер-админа полный доступ
  /// идёт через [isSuperuser]; из списка для него важны только явные коды
  /// утверждения (`kExplicitOnlyPermissions`).
  final List<String> permissions;

  /// Есть ли в документе поле `permissions` списком.
  ///
  /// Для правил «поля нет» = пустой список, а для администратора разница
  /// есть: отсутствие значит, что права никто не назначал (ТЗ фазы 5, 3.6) —
  /// плитка говорит «права не записаны — назначьте роль», а не молчит.
  final bool permissionsRecorded;

  /// Факсимиле подписи специалиста: PNG в base64. Печатается на бланках,
  /// которые пациент уносит с собой. НЕ является электронной подписью — это
  /// реквизит бумажного документа.
  final String? signaturePng;

  /// Должность для бланка («врач-гепатолог»). Роль в системе и должность в
  /// документе — разные вещи: «Лаборант» в правах и «врач клинической
  /// лабораторной диагностики» на заключении.
  final String? position;

  final DateTime? createdAt;

  /// Ставка процента от выработки.
  ///
  /// `null` — ставка НЕ задана (специалист на окладе либо про него забыли);
  /// `0` — задана и равна нулю. Разница существенная: в первом случае система
  /// не начисляет ничего и говорит об этом, во втором — начисляет ноль
  /// осознанно. Свести их к нулю значило бы молча не заплатить человеку.
  final num? salaryPercent;

  /// Инициалы для аватара.
  String get initials {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) {
      return email.isNotEmpty ? email[0].toUpperCase() : '—';
    }
    if (parts.length == 1) {
      return parts.first
          .substring(0, parts.first.length >= 2 ? 2 : 1)
          .toUpperCase();
    }
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  /// Человеко-читаемая роль для списка.
  String get displayRole {
    if (isSuperuser) return 'Супер-админ';
    if (role.isEmpty) return 'Без роли';
    return role;
  }

  factory StaffMember.fromMap(Map<String, dynamic> map) {
    DateTime? readTs(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    final rawPerms = map['permissions'];

    return StaffMember(
      uid: map['uid']?.toString() ?? '',
      email: map['email']?.toString() ?? '',
      fullName: map['full_name']?.toString() ?? '',
      role: map['role']?.toString() ?? '',
      clinicId: map['clinic_id']?.toString() ?? '',
      isSuperuser: map['is_superuser'] == true,
      isPlatformAdmin: map['is_platform_admin'] == true,
      disabled: map['disabled'] == true,
      permissions: rawPerms is List
          ? rawPerms.map((e) => e.toString()).toList()
          : const <String>[],
      permissionsRecorded: rawPerms is List,
      signaturePng: (map['signature_png']?.toString().trim().isEmpty ?? true)
          ? null
          : map['signature_png'].toString(),
      position: (map['position']?.toString().trim().isEmpty ?? true)
          ? null
          : map['position'].toString().trim(),
      createdAt: readTs(map['created_at']),
      salaryPercent: map['salary_percent'] as num?,
      disabledKind: map['disabled_kind']?.toString(),
      blockedReason: map['blocked_reason']?.toString(),
      blockedByName: map['blocked_by_name']?.toString(),
      blockedAt: readTs(map['blocked_at']),
      phone: (map['phone']?.toString().trim().isEmpty ?? true)
          ? null
          : map['phone'].toString().trim(),
      invitedAt: readTs(map['invited_at']),
      inviteSentAt: readTs(map['invite_sent_at']),
      lastLoginAt: readTs(map['last_login_at']),
      sessionsValidAfter: map['sessions_valid_after'],
      sessionsMarkPresent: map.containsKey('sessions_valid_after'),
      sessionsValidAfterBy: map['sessions_valid_after_by'] is String
          ? map['sessions_valid_after_by'] as String
          : null,
      blockedBySuper: map['blocked_by_super'] is bool
          ? map['blocked_by_super'] as bool
          : null,
      tempUntil: tempRightsOf(map['temp_until']),
      roleIds: map['role_ids'] is List
          ? (map['role_ids'] as List).map((e) => e.toString()).toList()
          : null,
    );
  }
}
