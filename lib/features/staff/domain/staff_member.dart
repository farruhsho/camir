import 'package:cloud_firestore/cloud_firestore.dart';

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
    this.disabled = false,
    this.permissions = const <String>[],
    this.signaturePng,
    this.position,
    this.createdAt,
    this.salaryPercent,
  });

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

  /// Доступ отозван: такой сотрудник не пускается в приложение (проверка при
  /// входе в `AuthRepository._userFromUid`).
  final bool disabled;

  /// Гранулярные permission-коды сотрудника (`patients.read`, `payments.refund`
  /// …). Обычно вычисляются из роли ([permissionsForRole]), но платформенный
  /// владелец может точечно переопределить их (редактор «Права»). У супер-админа
  /// полный доступ идёт через [isSuperuser] — этот список для него не важен.
  final List<String> permissions;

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
      disabled: map['disabled'] == true,
      permissions: rawPerms is List
          ? rawPerms.map((e) => e.toString()).toList()
          : const <String>[],
      signaturePng: (map['signature_png']?.toString().trim().isEmpty ?? true)
          ? null
          : map['signature_png'].toString(),
      position: (map['position']?.toString().trim().isEmpty ?? true)
          ? null
          : map['position'].toString().trim(),
      createdAt: readTs(map['created_at']),
      salaryPercent: map['salary_percent'] as num?,
    );
  }
}
