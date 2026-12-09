import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show clinicTodayIso;
import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/encounter.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/auth/platform_med_access.dart';

final encountersRepositoryProvider = Provider<EncountersRepository>(
  (ref) => EncountersRepository(FirebaseFirestore.instance),
);

/// Приёмы одного пациента (свежие сверху) — секция «Приёмы врача» в карте.
final patientEncountersProvider = FutureProvider.autoDispose
    .family<List<Encounter>, String>(
      (ref, patientId) =>
          ref.watch(encountersRepositoryProvider).listForPatient(patientId),
    );

/// Врачебные приёмы в **Firestore** (коллекция `encounters`).
///
/// Ключевое правило: ПОДПИСАННЫЙ приём неизменяем. Оно продублировано в
/// `firestore.rules` — репозиторий даёт понятную ошибку, правила гарантируют,
/// что запись не изменить в обход приложения.
class EncountersRepository {
  EncountersRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('encounters');

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// День врачебного приёма `YYYY-MM-DD` — «сегодня» ПО БИШКЕКУ
  /// ([clinicTodayIso]), как у приёма регистратуры.
  ///
  /// Раньше — по поясу устройства: приём, открытый на компьютере с чужим
  /// поясом около полуночи по Бишкеку, датировался соседним днём, и в карте
  /// пациента визит врача расходился по дате с записью в регистратуре, по
  /// которой он пришёл.
  static String todayIso([DateTime? now]) => clinicTodayIso(now);

  /// Открывает приём (черновик).
  Future<Encounter> create({
    required String patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    String? doctorName,
    String? supersedesId,
  }) async {
    if (patientId.trim().isEmpty) {
      throw ArgumentError('Приём открывается только для карты пациента');
    }
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'patient_id': patientId,
      'patient_name': patientName,
      if (mrn != null && mrn.isNotEmpty) 'mrn': mrn,
      if (visitId != null && visitId.isNotEmpty) 'visit_id': visitId,
      'doctor_uid': _uid,
      if (doctorName != null && doctorName.isNotEmpty)
        'doctor_name': doctorName,
      'day': todayIso(),
      'status': kEncounterDraft,
      if (supersedesId != null && supersedesId.isNotEmpty)
        'supersedes_id': supersedesId,
      'started_at': FieldValue.serverTimestamp(),
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'encounters',
      entity: 'encounter',
      entityId: ref.id,
      action: 'create',
      summary: supersedesId == null
          ? 'Открыт приём — $patientName'
          : 'Открыт исправляющий приём — $patientName',
    );
    final doc = await ref.get();
    return Encounter.fromMap({...?doc.data(), 'id': doc.id});
  }

  /// Сохраняет черновик. Подписанный приём править нельзя.
  Future<void> saveDraft(
    Encounter encounter, {
    String? complaints,
    String? anamnesis,
    String? exam,
    String? diagnosisText,
    String? icdCode,
    String? plan,
    String? recommendations,
  }) async {
    _assertEditable(encounter);
    String? clean(String? v) {
      final t = v?.trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    await _col.doc(encounter.id).update(<String, dynamic>{
      'complaints': clean(complaints),
      'anamnesis': clean(anamnesis),
      'exam': clean(exam),
      'diagnosis_text': clean(diagnosisText),
      'icd_code': clean(icdCode),
      'plan': clean(plan),
      'recommendations': clean(recommendations),
      'clinic_id': ClinicScope.current,
      'status': kEncounterDraft,
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'encounters',
      entity: 'encounter',
      entityId: encounter.id,
      action: 'update',
      summary: 'Черновик приёма сохранён — ${encounter.patientName}',
    );
  }

  /// Подписывает приём: с этого момента запись неизменяема.
  Future<void> sign(Encounter encounter, {String? doctorName}) async {
    _assertEditable(encounter);
    if (!encounter.canSign) {
      throw StateError(
        'Приём нельзя подписать: заполните осмотр и укажите диагноз.',
      );
    }
    // Имя подписавшего ОБЯЗАТЕЛЬНО: подписанный приём неизменяем, и документ
    // с подписью «неизвестно кто» не годится ни как основание для лечения, ни
    // как доказательство. Правила Firestore требуют того же, но узнать об этом
    // из понятной фразы лучше, чем из permission-denied.
    final name = doctorName?.trim() ?? '';
    if (name.isEmpty) {
      throw StateError(
        'В профиле врача не указано ФИО — подписать приём нельзя. '
        'ФИО заполняется в разделе «Сотрудники».',
      );
    }
    await _col.doc(encounter.id).update(<String, dynamic>{
      'status': kEncounterSigned,
      'signed_at': FieldValue.serverTimestamp(),
      'signed_by': _uid,
      'signed_by_name': name,
      'clinic_id': ClinicScope.current,
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'encounters',
      entity: 'encounter',
      entityId: encounter.id,
      action: 'status_change',
      summary: 'Приём подписан — ${encounter.patientName}',
      changes: <String, dynamic>{'status': kEncounterSigned},
    );
  }

  void _assertEditable(Encounter e) {
    if (e.isSigned) {
      throw StateError(
        'Приём подписан и не редактируется. Чтобы исправить запись, откройте '
        'новый приём — он сошлётся на этот.',
      );
    }
  }

  List<Encounter> _parse(QuerySnapshot<Map<String, dynamic>> snap) {
    final out = <Encounter>[];
    for (final d in snap.docs) {
      try {
        out.add(Encounter.fromMap({...d.data(), 'id': d.id}));
      } catch (e) {
        debugPrint('encounters: пропущен документ ${d.id}: $e');
      }
    }
    // Свежие сверху: врач начинает с последнего приёма.
    out.sort((a, b) => b.day.compareTo(a.day));
    return out;
  }

  Future<List<Encounter>> listForPatient(String patientId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    return _parse(snap);
  }

  /// Приёмы за период — источник отчёта по врачам и выработке.
  Future<List<Encounter>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isGreaterThanOrEqualTo: r.fromIso)
        .where('day', isLessThanOrEqualTo: r.toIso)
        .orderBy('day', descending: true)
        .limit(limit)
        .get();
    return _parse(snap);
  }
}
