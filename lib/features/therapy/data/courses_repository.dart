import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/treatment_course.dart';
import '../../../core/auth/platform_med_access.dart';

final coursesRepositoryProvider = Provider<CoursesRepository>(
  (ref) => CoursesRepository(FirebaseFirestore.instance),
);

/// Курсы терапии одного пациента.
final patientCoursesProvider = FutureProvider.autoDispose
    .family<List<TreatmentCourse>, String>(
      (ref, patientId) =>
          ref.watch(coursesRepositoryProvider).forPatient(patientId),
    );

/// Все незакрытые и недавно завершённые курсы — источник контрольных точек
/// для recall-листа.
final activeCoursesProvider = FutureProvider<List<TreatmentCourse>>(
  (ref) => ref.watch(coursesRepositoryProvider).openAndRecent(),
);

class CoursesRepository {
  CoursesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('treatment_courses');

  Future<List<TreatmentCourse>> forPatient(String patientId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    return snap.docs.map(_map).toList()
      // Свежие курсы сверху: врач смотрит текущую терапию, а не архив.
      ..sort((a, b) => b.startIso.compareTo(a.startIso));
  }

  /// Курсы, по которым ещё могут быть контрольные точки.
  ///
  /// Прерванные исключены на КЛИЕНТЕ, а не запросом: у них нет контрольных
  /// точек вовсе (см. `coursePoints`), и тащить их в recall незачем.
  /// Завершённые нужны — именно у них появляется SVR12, и он наступает уже
  /// после окончания терапии.
  Future<List<TreatmentCourse>> openAndRecent() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where(
          'status',
          whereIn: <String>[kCourseePlanned, kCourseActive, kCourseCompleted],
        )
        .get();
    return snap.docs.map(_map).toList();
  }

  /// Сколько ИДУЩИХ курсов по каждому коду МКБ.
  ///
  /// Один запрос на все активные курсы и группировка на клиенте: курсов в
  /// работе у центра единицы-десятки, и агрегация на каждый код была бы
  /// дороже самой выборки.
  Future<Map<String, int>> activeCountByIcd() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('status', isEqualTo: kCourseActive)
        .get();
    final out = <String, int>{};
    for (final d in snap.docs) {
      final code = (d.data()['icd_code'] as String?)?.trim();
      if (code == null || code.isEmpty) continue;
      out[code] = (out[code] ?? 0) + 1;
    }
    return out;
  }

  Future<TreatmentCourse> create({
    required String patientId,
    required String patientName,
    String? mrn,
    required String regimen,
    required int weeks,
    required String startIso,
    String? icdCode,
    String? genotype,
    String? doctorName,
    String? note,
  }) async {
    final error = validateCourse(
      regimen: regimen,
      weeks: weeks,
      startIso: startIso,
    );
    if (error != null) throw CourseException(error);

    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'patient_id': patientId,
      'patient_name': patientName,
      'mrn': ?mrn,
      'regimen': regimen.trim(),
      'weeks': weeks,
      'start_iso': startIso,
      'status': kCourseePlanned,
      'icd_code': ?icdCode,
      'genotype': ?genotype,
      'doctor_uid': uid,
      'doctor_name': ?doctorName,
      'note': ?_blankToNull(note),
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'therapy',
      entity: 'treatment_course',
      entityId: ref.id,
      action: 'create',
      summary: 'Назначен курс: ${regimen.trim()} · $weeks нед.',
      changes: <String, dynamic>{
        'patient_id': patientId,
        'regimen': regimen.trim(),
        'weeks': weeks,
        'start_iso': startIso,
      },
    );
    final doc = await ref.get();
    return _map(doc);
  }

  /// Меняет статус курса по разрешённому маршруту.
  ///
  /// Прерывание требует причины: прерванный курс меняет тактику лечения, и
  /// «почему» здесь важнее самого факта.
  Future<void> setStatus(
    TreatmentCourse course,
    String next, {
    String? stopReason,

    /// Фактическая дата окончания (`YYYY-MM-DD`). Не задана — берётся
    /// сегодняшняя: курс закрывают в тот же день, когда он закончился, а
    /// подставить плановую дату значило бы вернуть исходный дефект.
    String? actualEndIso,
  }) async {
    if (!course.canMoveTo(next)) {
      throw CourseException(
        'Из состояния «${course.statusLabel}» этот переход невозможен.',
      );
    }
    if (next == kCourseStopped && !isValidStopReason(stopReason)) {
      throw const CourseException(
        'Укажите причину прерывания курса — она меняет тактику лечения.',
      );
    }
    await _col.doc(course.id).update(<String, dynamic>{
      'status': next,
      if (next == kCourseStopped) 'stop_reason': stopReason!.trim(),
      // ФАКТИЧЕСКАЯ дата окончания терапии. От неё отсчитывается SVR12, и
      // раньше её не сохраняли вовсе: контроль назначался от ПЛАНОВОЙ даты.
      // Курс редко заканчивается ровно в срок — препарат не пришёл, пациент
      // пропустил приём, схему продлили, — и отсчёт от плана назначал ПЦР
      // раньше, чем пройдут двенадцать недель от реального окончания. Такая
      // проба для суждения об излечении непригодна, а пациента по ней
      // объявляют вылеченным или нет.
      //
      // Для прерванного курса дата тоже нужна: прерывание — это и есть
      // окончание терапии, и контроль считают от него.
      if (next == kCourseCompleted || next == kCourseStopped)
        'actual_end_iso': _blankToNull(actualEndIso) ?? _todayIso(),
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'therapy',
      entity: 'treatment_course',
      entityId: course.id,
      action: 'status_change',
      summary:
          'Курс: ${course.statusLabel} → ${kCourseStatusLabels[next] ?? next}'
          '${next == kCourseStopped ? ' · ${stopReason!.trim()}' : ''}',
      changes: <String, dynamic>{
        'status': next,
        if (next == kCourseStopped) 'stop_reason': stopReason!.trim(),
      },
    );
  }

  TreatmentCourse _map(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    return TreatmentCourse(
      id: doc.id,
      patientId: (d['patient_id'] as String?) ?? '',
      patientName: (d['patient_name'] as String?) ?? '',
      mrn: d['mrn'] as String?,
      regimen: (d['regimen'] as String?) ?? '',
      weeks: (d['weeks'] as num?)?.toInt() ?? 0,
      startIso: (d['start_iso'] as String?) ?? '',
      status: (d['status'] as String?) ?? kCourseePlanned,
      icdCode: d['icd_code'] as String?,
      genotype: d['genotype'] as String?,
      doctorUid: d['doctor_uid'] as String?,
      doctorName: d['doctor_name'] as String?,
      stopReason: d['stop_reason'] as String?,
      note: d['note'] as String?,
      actualEndIso: _blankToNull(d['actual_end_iso'] as String?),
      createdAt: (d['created_at'] as Timestamp?)?.toDate(),
    );
  }

  /// Сегодняшняя дата в ISO — день закрытия курса по умолчанию.
  static String _todayIso() {
    final n = DateTime.now();
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка курса терапии с готовым русским текстом.
class CourseException implements Exception {
  const CourseException(this.message);

  final String message;

  @override
  String toString() => message;
}
