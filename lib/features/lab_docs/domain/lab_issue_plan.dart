/// Решение «выдавать ли номерной бланк» — чистая функция шага транзакции
/// выдачи (фаза 3 «Ибн Сина», контракт P4).
///
/// ЗАЧЕМ ЧИСТАЯ. Что именно уходит пациенту с номером, — медицинское
/// решение, и проверять его надо тестом, а не глазами: транзакцию без
/// эмулятора не запустить. Транзакция (`LabDocumentsRepository.issue`)
/// только читает документы и пишет то, что решено здесь.
library;

import '../../../core/pdf/document_number.dart' show LabIssuePlan;
import '../../../core/pdf/pdf_brand.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analyses/domain/result_status.dart' show resultStatusLabel;
import '../../lab_refs/domain/analysis_type_version.dart';
import 'lab_blank_snapshot.dart';
import 'lab_issue_writes.dart';

/// Почему результат печатается только предварительным бланком (без номера,
/// QR и подписей), словами; `null` — номерной бланк выдать можно.
///
/// Номерной бланк пациенту — ТОЛЬКО по результату в статусе «утверждён» с
/// утверждённой версией норм (`template_version`). Ничего не утверждается
/// само: «внесён» и «проверен» — ещё не документ для пациента.
String? labBlankDraftReason(AnalysisRecord r) {
  if (r.templateVersion == null || (r.analysisTypeId ?? '').isEmpty) {
    return 'референсные значения этого вида не утверждены';
  }
  if (!r.isApproved) {
    return 'результат не утверждён (${resultStatusLabel(r).toLowerCase()})';
  }
  if ((r.approvedBy ?? '').isEmpty || (r.approvedByName ?? '').isEmpty) {
    return 'в результате не записано, кто его утвердил';
  }
  return null;
}

/// Шаг транзакции выдачи по документам, прочитанным В НЕЙ: результат
/// [analysis] (`null` — нет) и профиль выдающего [staff].
///
/// [version] — утверждённая версия норм, прочитанная ДО транзакции (версии
/// неизменны); [patient] — карта пациента на момент выдачи; [studyNumberOf]
/// — печатный вид номера исследования (`formatStudyNo` с коротким кодом
/// клиники).
LabIssuePlan planLabIssue({
  required String analysisId,
  required Map<String, dynamic>? analysis,
  required Map<String, dynamic>? staff,
  required String clinicId,
  required AnalysisTypeVersion? version,
  required LabBlankPatient? patient,
  required PdfBrand brand,
  String? shortCode,
  required String? Function(int year, int seq) studyNumberOf,
}) {
  if (analysis == null) {
    return const LabIssuePlan.refused('Результат не найден — бланк не выдан.');
  }
  if (analysis['clinic_id'] != clinicId) {
    return const LabIssuePlan.refused(
      'Результат принадлежит другой клинике — бланк не выдан.',
    );
  }
  final AnalysisRecord record;
  try {
    record = AnalysisRecord.fromJson(<String, dynamic>{
      ...analysis,
      'id': analysisId,
    });
  } catch (_) {
    return const LabIssuePlan.refused(
      'Документ результата повреждён и не читается — бланк не выдан. '
      'Сообщите администратору.',
    );
  }
  if (record.voided) {
    return const LabIssuePlan.refused(
      'Результат погашен — бланк по нему не выдаётся.',
    );
  }
  // Заменён редакцией (фаза 4) — значение признано ошибочным тем, кто его
  // исправил: новый номерной бланк по нему выдать значило бы вручить
  // пациенту заведомо неверную цифру как действующую.
  if (record.isSuperseded) {
    return LabIssuePlan.refused(
      'Результат исправлен редакцией ${record.replacedByRevisionNo} — '
      'бланк по прежней редакции не выдаётся. Печатайте исправленную '
      'редакцию.',
    );
  }
  final draft = labBlankDraftReason(record);
  if (draft != null) {
    return LabIssuePlan.refused(
      'Номерной бланк не выдан: $draft. Можно напечатать только '
      'предварительный бланк без номера.',
    );
  }
  final pid = record.patientId?.trim() ?? '';
  if (pid.isEmpty || patient == null) {
    return const LabIssuePlan.refused(
      'У результата нет карты пациента — номерной бланк выдаётся только по '
      'карте (ФИО, дата рождения и пол — из неё).',
    );
  }
  if (version == null ||
      version.analysisTypeId != record.analysisTypeId ||
      version.version != record.templateVersion) {
    return LabIssuePlan.refused(
      'Утверждённая версия норм № ${record.templateVersion}, по которой '
      'внесён результат, не прочитана — бланк не выдан. Повторите печать.',
    );
  }
  // ФИО выдающего — из профиля, прочитанного в этой транзакции, как есть:
  // правила сверяют ровно его (пустое — если в профиле ФИО нет; на бланке
  // выдающий не печатается, подписывают исполнитель и утвердивший).
  final name = staff?['full_name'];
  final issuer = name is String ? name.trim() : '';
  final seq = record.studyNo;
  final year = record.studyYear;
  return LabIssuePlan.ready(
    patientId: pid,
    issuedByName: issuer,
    snapshot: labBlankSnapshot(
      record: record,
      template: version.type,
      patient: patient,
      brand: brand,
      shortCode: shortCode,
      studyNumber: seq != null && year != null
          ? studyNumberOf(year, seq)
          : null,
    ),
  );
}

/// Шаг транзакции выдачи фазы 4: решение [planLabIssue] плюс вид выдачи
/// (первичная или взамен, [planLabIssueKind]) и редакция результата.
class LabBlankIssueStep {
  const LabBlankIssueStep.refused(String this.refusal)
    : patientId = null,
      snapshot = null,
      issuedByName = null,
      revision = 1,
      replaces = null;

  const LabBlankIssueStep.ready({
    required String this.patientId,
    required Map<String, dynamic> this.snapshot,
    required String this.issuedByName,
    required this.revision,
    this.replaces,
  }) : refusal = null;

  final String? refusal;
  final String? patientId;
  final Map<String, dynamic>? snapshot;
  final String? issuedByName;

  /// Редакция результата (1 — первая).
  final int revision;

  /// Маркер прежней редакции, чей бланк заменяется; `null` — первичная.
  final LabIssueMarker? replaces;
}

/// [planLabIssue] + вид выдачи по результату, прочитанному В транзакции.
///
/// [lookedUpFor] и [previous] — для какого выданного предшественника в
/// транзакции читали маркер выдачи и что прочитали ([planLabIssueKind]).
LabBlankIssueStep planLabBlankIssue({
  required String analysisId,
  required Map<String, dynamic>? analysis,
  required Map<String, dynamic>? staff,
  required String clinicId,
  required AnalysisTypeVersion? version,
  required LabBlankPatient? patient,
  required PdfBrand brand,
  String? shortCode,
  required String? Function(int year, int seq) studyNumberOf,
  required String? lookedUpFor,
  required LabIssueMarker? previous,
}) {
  final base = planLabIssue(
    analysisId: analysisId,
    analysis: analysis,
    staff: staff,
    clinicId: clinicId,
    version: version,
    patient: patient,
    brand: brand,
    shortCode: shortCode,
    studyNumberOf: studyNumberOf,
  );
  if (base.refusal != null) return LabBlankIssueStep.refused(base.refusal!);
  // Документ уже разобран planLabIssue — здесь он разбирается так же.
  final record = AnalysisRecord.fromJson(<String, dynamic>{
    ...analysis!,
    'id': analysisId,
  });
  final kind = planLabIssueKind(
    ancestorId: record.issuedAncestorId,
    lookedUpFor: lookedUpFor,
    previous: previous,
  );
  if (kind.refusal != null) return LabBlankIssueStep.refused(kind.refusal!);
  return LabBlankIssueStep.ready(
    patientId: base.patientId!,
    snapshot: base.snapshot!,
    issuedByName: base.issuedByName!,
    revision: record.revisionNo,
    replaces: kind.replaces,
  );
}
