// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'auth_user.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_AuthUser _$AuthUserFromJson(Map<String, dynamic> json) => _AuthUser(
  id: json['id'] as String,
  email: json['email'] as String,
  fullName: json['full_name'] as String,
  isSuperuser: json['is_superuser'] as bool? ?? false,
  branchId: json['branch_id'] as String?,
  cabinet: json['cabinet'] as String?,
  permissions:
      (json['permissions'] as List<dynamic>?)
          ?.map((e) => e as String)
          .toList() ??
      const <String>[],
  roles:
      (json['roles'] as List<dynamic>?)?.map((e) => e as String).toList() ??
      const <String>[],
  clinicId: json['clinic_id'] as String?,
  isPlatformAdmin: json['is_platform_admin'] as bool? ?? false,
  position: json['position'] as String?,
  signaturePng: json['signature_png'] as String?,
  tempUntil:
      (json['temp_until'] as Map<String, dynamic>?)?.map(
        (k, e) => MapEntry(k, DateTime.parse(e as String)),
      ) ??
      const <String, DateTime>{},
);

Map<String, dynamic> _$AuthUserToJson(_AuthUser instance) => <String, dynamic>{
  'id': instance.id,
  'email': instance.email,
  'full_name': instance.fullName,
  'is_superuser': instance.isSuperuser,
  'branch_id': instance.branchId,
  'cabinet': instance.cabinet,
  'permissions': instance.permissions,
  'roles': instance.roles,
  'clinic_id': instance.clinicId,
  'is_platform_admin': instance.isPlatformAdmin,
  'position': instance.position,
  'signature_png': instance.signaturePng,
  'temp_until': instance.tempUntil.map(
    (k, e) => MapEntry(k, e.toIso8601String()),
  ),
};
