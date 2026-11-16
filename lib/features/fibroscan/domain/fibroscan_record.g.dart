// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'fibroscan_record.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_FibroscanRecord _$FibroscanRecordFromJson(Map<String, dynamic> json) =>
    _FibroscanRecord(
      id: json['id'] as String,
      patientId: json['patient_id'] as String?,
      fullName: json['full_name'] as String,
      birthYear: (json['birth_year'] as num).toInt(),
      date: json['date'] as String,
      diagnosis: json['diagnosis'] as String,
      lsm: json['lsm'] as num?,
      cap: json['cap'] as num?,
      iqrMed: json['iqr_med'] as num?,
      validMeasurements: (json['valid_measurements'] as num?)?.toInt(),
      createdAt: const FibroTimestampConverter().fromJson(json['created_at']),
      voided: json['voided'] as bool? ?? false,
      voidReason: json['void_reason'] as String?,
      stageLabel: json['stage_label'] as String?,
      steatosisLabel: json['steatosis_label'] as String?,
    );

Map<String, dynamic> _$FibroscanRecordToJson(_FibroscanRecord instance) =>
    <String, dynamic>{
      'id': instance.id,
      'patient_id': instance.patientId,
      'full_name': instance.fullName,
      'birth_year': instance.birthYear,
      'date': instance.date,
      'diagnosis': instance.diagnosis,
      'lsm': instance.lsm,
      'cap': instance.cap,
      'iqr_med': instance.iqrMed,
      'valid_measurements': instance.validMeasurements,
      'created_at': const FibroTimestampConverter().toJson(instance.createdAt),
      'voided': instance.voided,
      'void_reason': instance.voidReason,
      'stage_label': instance.stageLabel,
      'steatosis_label': instance.steatosisLabel,
    };
