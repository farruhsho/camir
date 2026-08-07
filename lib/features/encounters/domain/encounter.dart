import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/widgets/koz_widgets.dart' show BadgeKind;

/// Статусы врачебного приёма.
///
/// [kEncounterDraft] — черновик, врач ещё правит. [kEncounterSigned] —
/// подписан: с этого момента запись НЕИЗМЕНЯЕМА.
///
/// Неизменяемость подписанного — не формальность. Медицинская запись, которую
/// можно переписать задним числом, не годится ни как основание для лечения, ни
/// как доказательство в споре: нельзя показать, что именно видел врач в момент
/// решения. Поэтому правка после подписи запрещена и в репозитории, и в
/// правилах Firestore; ошибку исправляют НОВЫМ приёмом со ссылкой на прежний,
/// как это делается с бумажной историей болезни.
const String kEncounterDraft = 'draft';
const String kEncounterSigned = 'signed';

const Map<String, String> kEncounterStatusLabels = <String, String>{
  kEncounterDraft: 'Черновик',
  kEncounterSigned: 'Подписан',
};

const Map<String, BadgeKind> kEncounterStatusKind = <String, BadgeKind>{
  kEncounterDraft: BadgeKind.warning,
  kEncounterSigned: BadgeKind.success,
};

/// Врачебный приём — документ коллекции Firestore `encounters`.
///
/// Первая настоящая электронная медицинская карта в системе: до неё «историей»
/// пациента были два плоских журнала (анализы и фиброскан), а осмотра, жалоб,
/// анамнеза, диагноза и назначений не существовало вовсе.
class Encounter {
  const Encounter({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.mrn,
    this.visitId,
    this.doctorUid,
    this.doctorName,
    required this.day,
    this.complaints,
    this.anamnesis,
    this.exam,
    this.diagnosisText,
    this.icdCode,
    this.plan,
    this.recommendations,
    required this.status,
    this.startedAt,
    this.signedAt,
    this.signedByName,
    this.supersedesId,
  });

  final String id;
  final String patientId;
  final String patientName;
  final String? mrn;

  /// Приём регистратуры, в рамках которого проходил осмотр.
  final String? visitId;

  final String? doctorUid;
  final String? doctorName;

  /// День приёма `YYYY-MM-DD`.
  final String day;

  /// Жалобы пациента.
  final String? complaints;

  /// Анамнез заболевания и жизни.
  final String? anamnesis;

  /// Данные объективного осмотра.
  final String? exam;

  /// Диагноз словами (уточнение к коду: генотип, фаза, активность).
  final String? diagnosisText;

  /// Код МКБ-10 — то, по чему считаются когорты и строится отчётность.
  final String? icdCode;

  /// План обследования и лечения.
  final String? plan;

  /// Рекомендации пациенту — попадают в выписку.
  final String? recommendations;

  final String status;
  final DateTime? startedAt;
  final DateTime? signedAt;
  final String? signedByName;

  /// Приём, который этот документ ИСПРАВЛЯЕТ.
  ///
  /// Подписанную запись править нельзя, поэтому ошибка исправляется новым
  /// приёмом со ссылкой на прежний — так в истории видно и что было написано
  /// изначально, и чем это заменено.
  final String? supersedesId;

  bool get isSigned => status == kEncounterSigned;
  bool get isDraft => status == kEncounterDraft;

  String get statusLabel => kEncounterStatusLabels[status] ?? status;
  BadgeKind get statusKind => kEncounterStatusKind[status] ?? BadgeKind.neutral;

  /// Есть ли хоть что-то, кроме шапки: пустой приём подписывать бессмысленно.
  bool get hasContent => <String?>[
    complaints,
    anamnesis,
    exam,
    diagnosisText,
    plan,
    recommendations,
  ].any((s) => (s ?? '').trim().isNotEmpty);

  /// Готов ли приём к подписи.
  ///
  /// Диагноз обязателен: приём без диагноза не даёт ни повода для назначений,
  /// ни строки в отчётность. Код МКБ-10 или текст — достаточно одного, потому
  /// что не всякое состояние сразу укладывается в классификатор.
  bool get canSign =>
      isDraft &&
      hasContent &&
      ((icdCode ?? '').trim().isNotEmpty ||
          (diagnosisText ?? '').trim().isNotEmpty);

  /// Краткая сводка для списка: диагноз либо первые слова жалоб.
  String get summary {
    final d = (diagnosisText ?? '').trim();
    if (d.isNotEmpty) return d;
    final c = (complaints ?? '').trim();
    if (c.isNotEmpty) return c.length <= 80 ? c : '${c.substring(0, 77)}…';
    return 'без описания';
  }

  Encounter copyWith({
    String? complaints,
    String? anamnesis,
    String? exam,
    String? diagnosisText,
    String? icdCode,
    String? plan,
    String? recommendations,
    String? status,
  }) => Encounter(
    id: id,
    patientId: patientId,
    patientName: patientName,
    mrn: mrn,
    visitId: visitId,
    doctorUid: doctorUid,
    doctorName: doctorName,
    day: day,
    complaints: complaints ?? this.complaints,
    anamnesis: anamnesis ?? this.anamnesis,
    exam: exam ?? this.exam,
    diagnosisText: diagnosisText ?? this.diagnosisText,
    icdCode: icdCode ?? this.icdCode,
    plan: plan ?? this.plan,
    recommendations: recommendations ?? this.recommendations,
    status: status ?? this.status,
    startedAt: startedAt,
    signedAt: signedAt,
    signedByName: signedByName,
    supersedesId: supersedesId,
  );

  factory Encounter.fromMap(Map<String, dynamic> m) {
    DateTime? ts(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Encounter(
      id: m['id']?.toString() ?? '',
      patientId: m['patient_id']?.toString() ?? '',
      patientName: m['patient_name']?.toString() ?? '',
      mrn: str(m['mrn']),
      visitId: str(m['visit_id']),
      doctorUid: str(m['doctor_uid']),
      doctorName: str(m['doctor_name']),
      day: m['day']?.toString() ?? '',
      complaints: str(m['complaints']),
      anamnesis: str(m['anamnesis']),
      exam: str(m['exam']),
      diagnosisText: str(m['diagnosis_text']),
      icdCode: str(m['icd_code']),
      plan: str(m['plan']),
      recommendations: str(m['recommendations']),
      status: str(m['status']) ?? kEncounterDraft,
      startedAt: ts(m['started_at']),
      signedAt: ts(m['signed_at']),
      signedByName: str(m['signed_by_name']),
      supersedesId: str(m['supersedes_id']),
    );
  }

  /// Поля документа. Пустые необязательные не пишутся: `null` и пустая строка
  /// в медицинской записи означают одно и то же — «не заполнено».
  Map<String, dynamic> toMap() => <String, dynamic>{
    'patient_id': patientId,
    'patient_name': patientName,
    if (mrn != null) 'mrn': mrn,
    if (visitId != null) 'visit_id': visitId,
    if (doctorUid != null) 'doctor_uid': doctorUid,
    if (doctorName != null) 'doctor_name': doctorName,
    'day': day,
    if (complaints != null) 'complaints': complaints,
    if (anamnesis != null) 'anamnesis': anamnesis,
    if (exam != null) 'exam': exam,
    if (diagnosisText != null) 'diagnosis_text': diagnosisText,
    if (icdCode != null) 'icd_code': icdCode,
    if (plan != null) 'plan': plan,
    if (recommendations != null) 'recommendations': recommendations,
    'status': status,
    if (supersedesId != null) 'supersedes_id': supersedesId,
  };
}
