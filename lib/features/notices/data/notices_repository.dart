import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/emergency_notice.dart';

final noticesRepositoryProvider = Provider<NoticesRepository>(
  (ref) => NoticesRepository(FirebaseFirestore.instance),
);

/// Журнал извещений.
final noticesProvider = FutureProvider<List<EmergencyNotice>>(
  (ref) => ref.watch(noticesRepositoryProvider).list(),
);

class NoticesRepository {
  NoticesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('emergency_notices');

  Future<List<EmergencyNotice>> list({int limit = 200}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('detected_at', descending: true)
        .limit(limit)
        .get();
    return noticeOrder(snap.docs.map(_map).toList(), DateTime.now());
  }

  /// Оформляет извещение.
  ///
  /// [detectedAt] — момент УСТАНОВЛЕНИЯ диагноза, а не создания записи: от него
  /// отсчитывается 12-часовой срок подачи. Врач может оформить бланк спустя
  /// часы, и подставлять сюда «сейчас» значило бы обнулить отсчёт и спрятать
  /// уже начавшуюся просрочку.
  Future<EmergencyNotice> create({
    required String patientId,
    required String patientName,
    String? mrn,
    String? sex,
    int? birthYear,
    String? address,
    String? workplace,
    required String icdCode,
    required String diagnosis,
    required DateTime detectedAt,
    String? illnessOnsetIso,
    String? firstVisitIso,
    String? measures,
    String? doctorName,
  }) async {
    final error = validateNotice(icdCode: icdCode, patientId: patientId);
    if (error != null) throw NoticeException(error);

    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'patient_id': patientId,
      'patient_name': patientName,
      'mrn': ?mrn,
      'sex': ?sex,
      'birth_year': ?birthYear,
      'address': ?address,
      'workplace': ?_blank(workplace),
      'icd_code': icdCode.trim(),
      'diagnosis': diagnosis.trim(),
      'detected_at': Timestamp.fromDate(detectedAt),
      'illness_onset_iso': ?illnessOnsetIso,
      'first_visit_iso': ?firstVisitIso,
      'measures': ?_blank(measures),
      'status': kNoticeDraft,
      'doctor_name': ?doctorName,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'notices',
      entity: 'emergency_notice',
      entityId: ref.id,
      action: 'create',
      summary: 'Оформлено извещение ф.058/у: $patientName · ${icdCode.trim()}',
      changes: <String, dynamic>{
        'patient_id': patientId,
        'icd_code': icdCode.trim(),
      },
    );
    final doc = await ref.get();
    return _map(doc);
  }

  /// Отмечает извещение отправленным.
  ///
  /// Момент отправки фиксируется СЕРВЕРНЫМ временем: по нему потом судят,
  /// уложились ли в 12 часов, и позволить клиенту назначить эту метку значило
  /// бы дать возможность закрыть просрочку задним числом.
  Future<void> markSent(
    EmergencyNotice notice, {
    required String sentToName,
    String? registrationNo,
  }) async {
    if (notice.isSent) {
      throw const NoticeException('Извещение уже отправлено.');
    }
    if (sentToName.trim().isEmpty) {
      throw const NoticeException('Укажите, куда отправлено извещение.');
    }
    await _col.doc(notice.id).update(<String, dynamic>{
      'status': kNoticeSent,
      'sent_at': FieldValue.serverTimestamp(),
      'sent_to_name': sentToName.trim(),
      'registration_no': ?_blank(registrationNo),
      'sent_by': FirebaseAuth.instance.currentUser?.uid,
    });
    await logAudit(
      module: 'notices',
      entity: 'emergency_notice',
      entityId: notice.id,
      action: 'status_change',
      summary:
          'Извещение отправлено: ${notice.patientName} → ${sentToName.trim()}'
          '${notice.isOverdue(DateTime.now()) ? ' (С НАРУШЕНИЕМ СРОКА)' : ''}',
      changes: <String, dynamic>{
        'sent_to_name': sentToName.trim(),
        'registration_no': ?_blank(registrationNo),
      },
    );
  }

  EmergencyNotice _map(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    DateTime? ts(dynamic v) => v is Timestamp ? v.toDate() : null;
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return EmergencyNotice(
      id: doc.id,
      patientId: (d['patient_id'] as String?) ?? '',
      patientName: (d['patient_name'] as String?) ?? '',
      mrn: str(d['mrn']),
      sex: str(d['sex']),
      birthYear: (d['birth_year'] as num?)?.toInt(),
      address: str(d['address']),
      workplace: str(d['workplace']),
      icdCode: (d['icd_code'] as String?) ?? '',
      diagnosis: (d['diagnosis'] as String?) ?? '',
      detectedAt: ts(d['detected_at']) ?? DateTime.now(),
      illnessOnsetIso: str(d['illness_onset_iso']),
      firstVisitIso: str(d['first_visit_iso']),
      measures: str(d['measures']),
      status: (d['status'] as String?) ?? kNoticeDraft,
      sentAt: ts(d['sent_at']),
      sentToName: str(d['sent_to_name']),
      registrationNo: str(d['registration_no']),
      doctorName: str(d['doctor_name']),
      createdAt: ts(d['created_at']),
    );
  }

  static String? _blank(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка извещения с готовым русским текстом.
class NoticeException implements Exception {
  const NoticeException(this.message);

  final String message;

  @override
  String toString() => message;
}
