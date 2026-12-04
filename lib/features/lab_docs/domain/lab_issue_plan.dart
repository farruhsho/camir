/// Решение «выдавать ли номерной бланк» — чистая функция шага транзакции
/// выдачи (фаза 3 «Ибн Сина», контракт P4).
///
/// ЗАЧЕМ ЧИСТАЯ. Что именно уходит пациенту с номером, — медицинское
/// решение, и проверять его надо тестом, а не глазами: транзакцию без
/// эмулятора не запустить. Транзакция (`issueLabDocumentNumber`) только
/// читает документы и пишет то, что решено здесь.
library;

import '../../../core/pdf/document_number.dart' show LabIssuePlan;
import '../../../core/pdf/pdf_brand.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analyses/domain/result_status.dart' show resultStatusLabel;
import '../../lab_refs/domain/analysis_type_version.dart';
import 'lab_blank_snapshot.dart';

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
