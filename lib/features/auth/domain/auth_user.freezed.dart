// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'auth_user.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;

/// @nodoc
mixin _$AuthUser {

 String get id; String get email; String get fullName; bool get isSuperuser; String? get branchId; String? get cabinet; List<String> get permissions; List<String> get roles;// Мульти-клиничность: активная клиника сотрудника (`null` — не назначена) и
// признак платформенного администратора (управление клиниками).
 String? get clinicId; bool get isPlatformAdmin;// Реквизиты для печатных бланков: должность и факсимиле подписи (PNG в
// base64). Держим в сессии, чтобы печать не читала профиль отдельным
// запросом на каждый бланк.
 String? get position; String? get signaturePng; Map<String, DateTime> get tempUntil;
/// Create a copy of AuthUser
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$AuthUserCopyWith<AuthUser> get copyWith => _$AuthUserCopyWithImpl<AuthUser>(this as AuthUser, _$identity);

  /// Serializes this AuthUser to a JSON map.
  Map<String, dynamic> toJson();


@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is AuthUser&&(identical(other.id, id) || other.id == id)&&(identical(other.email, email) || other.email == email)&&(identical(other.fullName, fullName) || other.fullName == fullName)&&(identical(other.isSuperuser, isSuperuser) || other.isSuperuser == isSuperuser)&&(identical(other.branchId, branchId) || other.branchId == branchId)&&(identical(other.cabinet, cabinet) || other.cabinet == cabinet)&&const DeepCollectionEquality().equals(other.permissions, permissions)&&const DeepCollectionEquality().equals(other.roles, roles)&&(identical(other.clinicId, clinicId) || other.clinicId == clinicId)&&(identical(other.isPlatformAdmin, isPlatformAdmin) || other.isPlatformAdmin == isPlatformAdmin)&&(identical(other.position, position) || other.position == position)&&(identical(other.signaturePng, signaturePng) || other.signaturePng == signaturePng)&&const DeepCollectionEquality().equals(other.tempUntil, tempUntil));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode => Object.hash(runtimeType,id,email,fullName,isSuperuser,branchId,cabinet,const DeepCollectionEquality().hash(permissions),const DeepCollectionEquality().hash(roles),clinicId,isPlatformAdmin,position,signaturePng,const DeepCollectionEquality().hash(tempUntil));

@override
String toString() {
  return 'AuthUser(id: $id, email: $email, fullName: $fullName, isSuperuser: $isSuperuser, branchId: $branchId, cabinet: $cabinet, permissions: $permissions, roles: $roles, clinicId: $clinicId, isPlatformAdmin: $isPlatformAdmin, position: $position, signaturePng: $signaturePng, tempUntil: $tempUntil)';
}


}

/// @nodoc
abstract mixin class $AuthUserCopyWith<$Res>  {
  factory $AuthUserCopyWith(AuthUser value, $Res Function(AuthUser) _then) = _$AuthUserCopyWithImpl;
@useResult
$Res call({
 String id, String email, String fullName, bool isSuperuser, String? branchId, String? cabinet, List<String> permissions, List<String> roles, String? clinicId, bool isPlatformAdmin, String? position, String? signaturePng, Map<String, DateTime> tempUntil
});




}
/// @nodoc
class _$AuthUserCopyWithImpl<$Res>
    implements $AuthUserCopyWith<$Res> {
  _$AuthUserCopyWithImpl(this._self, this._then);

  final AuthUser _self;
  final $Res Function(AuthUser) _then;

/// Create a copy of AuthUser
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? id = null,Object? email = null,Object? fullName = null,Object? isSuperuser = null,Object? branchId = freezed,Object? cabinet = freezed,Object? permissions = null,Object? roles = null,Object? clinicId = freezed,Object? isPlatformAdmin = null,Object? position = freezed,Object? signaturePng = freezed,Object? tempUntil = null,}) {
  return _then(_self.copyWith(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,email: null == email ? _self.email : email // ignore: cast_nullable_to_non_nullable
as String,fullName: null == fullName ? _self.fullName : fullName // ignore: cast_nullable_to_non_nullable
as String,isSuperuser: null == isSuperuser ? _self.isSuperuser : isSuperuser // ignore: cast_nullable_to_non_nullable
as bool,branchId: freezed == branchId ? _self.branchId : branchId // ignore: cast_nullable_to_non_nullable
as String?,cabinet: freezed == cabinet ? _self.cabinet : cabinet // ignore: cast_nullable_to_non_nullable
as String?,permissions: null == permissions ? _self.permissions : permissions // ignore: cast_nullable_to_non_nullable
as List<String>,roles: null == roles ? _self.roles : roles // ignore: cast_nullable_to_non_nullable
as List<String>,clinicId: freezed == clinicId ? _self.clinicId : clinicId // ignore: cast_nullable_to_non_nullable
as String?,isPlatformAdmin: null == isPlatformAdmin ? _self.isPlatformAdmin : isPlatformAdmin // ignore: cast_nullable_to_non_nullable
as bool,position: freezed == position ? _self.position : position // ignore: cast_nullable_to_non_nullable
as String?,signaturePng: freezed == signaturePng ? _self.signaturePng : signaturePng // ignore: cast_nullable_to_non_nullable
as String?,tempUntil: null == tempUntil ? _self.tempUntil : tempUntil // ignore: cast_nullable_to_non_nullable
as Map<String, DateTime>,
  ));
}

}


/// Adds pattern-matching-related methods to [AuthUser].
extension AuthUserPatterns on AuthUser {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _AuthUser value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _AuthUser() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _AuthUser value)  $default,){
final _that = this;
switch (_that) {
case _AuthUser():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _AuthUser value)?  $default,){
final _that = this;
switch (_that) {
case _AuthUser() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( String id,  String email,  String fullName,  bool isSuperuser,  String? branchId,  String? cabinet,  List<String> permissions,  List<String> roles,  String? clinicId,  bool isPlatformAdmin,  String? position,  String? signaturePng,  Map<String, DateTime> tempUntil)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _AuthUser() when $default != null:
return $default(_that.id,_that.email,_that.fullName,_that.isSuperuser,_that.branchId,_that.cabinet,_that.permissions,_that.roles,_that.clinicId,_that.isPlatformAdmin,_that.position,_that.signaturePng,_that.tempUntil);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( String id,  String email,  String fullName,  bool isSuperuser,  String? branchId,  String? cabinet,  List<String> permissions,  List<String> roles,  String? clinicId,  bool isPlatformAdmin,  String? position,  String? signaturePng,  Map<String, DateTime> tempUntil)  $default,) {final _that = this;
switch (_that) {
case _AuthUser():
return $default(_that.id,_that.email,_that.fullName,_that.isSuperuser,_that.branchId,_that.cabinet,_that.permissions,_that.roles,_that.clinicId,_that.isPlatformAdmin,_that.position,_that.signaturePng,_that.tempUntil);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( String id,  String email,  String fullName,  bool isSuperuser,  String? branchId,  String? cabinet,  List<String> permissions,  List<String> roles,  String? clinicId,  bool isPlatformAdmin,  String? position,  String? signaturePng,  Map<String, DateTime> tempUntil)?  $default,) {final _that = this;
switch (_that) {
case _AuthUser() when $default != null:
return $default(_that.id,_that.email,_that.fullName,_that.isSuperuser,_that.branchId,_that.cabinet,_that.permissions,_that.roles,_that.clinicId,_that.isPlatformAdmin,_that.position,_that.signaturePng,_that.tempUntil);case _:
  return null;

}
}

}

/// @nodoc
@JsonSerializable()

class _AuthUser extends AuthUser {
  const _AuthUser({required this.id, required this.email, required this.fullName, this.isSuperuser = false, this.branchId, this.cabinet, final  List<String> permissions = const <String>[], final  List<String> roles = const <String>[], this.clinicId, this.isPlatformAdmin = false, this.position, this.signaturePng, final  Map<String, DateTime> tempUntil = const <String, DateTime>{}}): _permissions = permissions,_roles = roles,_tempUntil = tempUntil,super._();
  factory _AuthUser.fromJson(Map<String, dynamic> json) => _$AuthUserFromJson(json);

@override final  String id;
@override final  String email;
@override final  String fullName;
@override@JsonKey() final  bool isSuperuser;
@override final  String? branchId;
@override final  String? cabinet;
 final  List<String> _permissions;
@override@JsonKey() List<String> get permissions {
  if (_permissions is EqualUnmodifiableListView) return _permissions;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_permissions);
}

 final  List<String> _roles;
@override@JsonKey() List<String> get roles {
  if (_roles is EqualUnmodifiableListView) return _roles;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_roles);
}

// Мульти-клиничность: активная клиника сотрудника (`null` — не назначена) и
// признак платформенного администратора (управление клиниками).
@override final  String? clinicId;
@override@JsonKey() final  bool isPlatformAdmin;
// Реквизиты для печатных бланков: должность и факсимиле подписи (PNG в
// base64). Держим в сессии, чтобы печать не читала профиль отдельным
// запросом на каждый бланк.
@override final  String? position;
@override final  String? signaturePng;
 final  Map<String, DateTime> _tempUntil;
@override@JsonKey() Map<String, DateTime> get tempUntil {
  if (_tempUntil is EqualUnmodifiableMapView) return _tempUntil;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableMapView(_tempUntil);
}


/// Create a copy of AuthUser
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$AuthUserCopyWith<_AuthUser> get copyWith => __$AuthUserCopyWithImpl<_AuthUser>(this, _$identity);

@override
Map<String, dynamic> toJson() {
  return _$AuthUserToJson(this, );
}

@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is _AuthUser&&(identical(other.id, id) || other.id == id)&&(identical(other.email, email) || other.email == email)&&(identical(other.fullName, fullName) || other.fullName == fullName)&&(identical(other.isSuperuser, isSuperuser) || other.isSuperuser == isSuperuser)&&(identical(other.branchId, branchId) || other.branchId == branchId)&&(identical(other.cabinet, cabinet) || other.cabinet == cabinet)&&const DeepCollectionEquality().equals(other._permissions, _permissions)&&const DeepCollectionEquality().equals(other._roles, _roles)&&(identical(other.clinicId, clinicId) || other.clinicId == clinicId)&&(identical(other.isPlatformAdmin, isPlatformAdmin) || other.isPlatformAdmin == isPlatformAdmin)&&(identical(other.position, position) || other.position == position)&&(identical(other.signaturePng, signaturePng) || other.signaturePng == signaturePng)&&const DeepCollectionEquality().equals(other._tempUntil, _tempUntil));
}

@JsonKey(includeFromJson: false, includeToJson: false)
@override
int get hashCode => Object.hash(runtimeType,id,email,fullName,isSuperuser,branchId,cabinet,const DeepCollectionEquality().hash(_permissions),const DeepCollectionEquality().hash(_roles),clinicId,isPlatformAdmin,position,signaturePng,const DeepCollectionEquality().hash(_tempUntil));

@override
String toString() {
  return 'AuthUser(id: $id, email: $email, fullName: $fullName, isSuperuser: $isSuperuser, branchId: $branchId, cabinet: $cabinet, permissions: $permissions, roles: $roles, clinicId: $clinicId, isPlatformAdmin: $isPlatformAdmin, position: $position, signaturePng: $signaturePng, tempUntil: $tempUntil)';
}


}

/// @nodoc
abstract mixin class _$AuthUserCopyWith<$Res> implements $AuthUserCopyWith<$Res> {
  factory _$AuthUserCopyWith(_AuthUser value, $Res Function(_AuthUser) _then) = __$AuthUserCopyWithImpl;
@override @useResult
$Res call({
 String id, String email, String fullName, bool isSuperuser, String? branchId, String? cabinet, List<String> permissions, List<String> roles, String? clinicId, bool isPlatformAdmin, String? position, String? signaturePng, Map<String, DateTime> tempUntil
});




}
/// @nodoc
class __$AuthUserCopyWithImpl<$Res>
    implements _$AuthUserCopyWith<$Res> {
  __$AuthUserCopyWithImpl(this._self, this._then);

  final _AuthUser _self;
  final $Res Function(_AuthUser) _then;

/// Create a copy of AuthUser
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? id = null,Object? email = null,Object? fullName = null,Object? isSuperuser = null,Object? branchId = freezed,Object? cabinet = freezed,Object? permissions = null,Object? roles = null,Object? clinicId = freezed,Object? isPlatformAdmin = null,Object? position = freezed,Object? signaturePng = freezed,Object? tempUntil = null,}) {
  return _then(_AuthUser(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,email: null == email ? _self.email : email // ignore: cast_nullable_to_non_nullable
as String,fullName: null == fullName ? _self.fullName : fullName // ignore: cast_nullable_to_non_nullable
as String,isSuperuser: null == isSuperuser ? _self.isSuperuser : isSuperuser // ignore: cast_nullable_to_non_nullable
as bool,branchId: freezed == branchId ? _self.branchId : branchId // ignore: cast_nullable_to_non_nullable
as String?,cabinet: freezed == cabinet ? _self.cabinet : cabinet // ignore: cast_nullable_to_non_nullable
as String?,permissions: null == permissions ? _self._permissions : permissions // ignore: cast_nullable_to_non_nullable
as List<String>,roles: null == roles ? _self._roles : roles // ignore: cast_nullable_to_non_nullable
as List<String>,clinicId: freezed == clinicId ? _self.clinicId : clinicId // ignore: cast_nullable_to_non_nullable
as String?,isPlatformAdmin: null == isPlatformAdmin ? _self.isPlatformAdmin : isPlatformAdmin // ignore: cast_nullable_to_non_nullable
as bool,position: freezed == position ? _self.position : position // ignore: cast_nullable_to_non_nullable
as String?,signaturePng: freezed == signaturePng ? _self.signaturePng : signaturePng // ignore: cast_nullable_to_non_nullable
as String?,tempUntil: null == tempUntil ? _self._tempUntil : tempUntil // ignore: cast_nullable_to_non_nullable
as Map<String, DateTime>,
  ));
}


}

// dart format on
