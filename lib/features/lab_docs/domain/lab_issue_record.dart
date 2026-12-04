/// Запись реестра выданных бланков (`document_issues`) — для экрана
/// «Выданные бланки» и печати дубликата.
library;

import '../../../core/pdf/document_number.dart'
    show kLabIssueKind, kLabReprintKind;
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../analyses/domain/analysis_record.dart';
import 'lab_blank_snapshot.dart' show labSnapshotMismatches;

/// Запись о выдаче бланка.
///
/// В реестре клиники лежат и записи ПРЕЖНЕГО пути (`issueDocumentNumber`:
/// бланки, выданные до «Лабораторного процесса», фиброскан, приёмы) — без
/// снимка. Они видны как есть, но дубликат по ним не печатается: печатать
/// было бы не из чего, кроме живой записи, а это уже не тот бланк.
class LabIssueRecord {
  const LabIssueRecord({
    required this.id,
    required this.number,
    required this.kind,
    this.refIssueId,
    this.analysisId,
    this.patientId,
    this.issuedBy,
    this.issuedByName,
    this.issuedAt,
    this.snapshot,
    this.legacyPatientName,
    this.legacyKind,
  });

  final String id;
  final String number;

  /// [kLabIssueKind], [kLabReprintKind] или вид прежнего пути
  /// (`analysis_result` и т. п.).
  final String kind;
  final String? refIssueId;
  final String? analysisId;
  final String? patientId;
  final String? issuedBy;
  final String? issuedByName;

  /// Серверное время выдачи; `null` — запись ещё не подтверждена сервером.
  final DateTime? issuedAt;

  /// Снимок бланка (только у [kLabIssueKind]).
  final Map<String, dynamic>? snapshot;

  /// ФИО из записи прежнего пути (`patient_name`).
  final String? legacyPatientName;
  final String? legacyKind;

  bool get isIssue => kind == kLabIssueKind;
  bool get isReprint => kind == kLabReprintKind;

  /// Запись прежнего пути — без снимка.
  bool get isLegacy => !isIssue && !isReprint;

  /// По какой выдаче печатается дубликат: сама выдача или та, на которую
  /// ссылается дубликат; `null` — дубликат не печатается (прежний путь,
  /// выдача без снимка).
  String? get duplicateSourceId {
    if (isIssue) return snapshot == null ? null : id;
    if (isReprint) return refIssueId;
    return null;
  }

  Map<String, dynamic> _sub(String key) {
    final v = snapshot?[key];
    return v is Map
        ? <String, dynamic>{for (final e in v.entries) '${e.key}': e.value}
        : const <String, dynamic>{};
  }

  /// ФИО пациента на бланке; `null` — неизвестно.
  String? get patientName {
    final n = _sub('patient')['full_name'];
    if (n is String && n.trim().isNotEmpty) return n.trim();
    final l = legacyPatientName?.trim() ?? '';
    return l.isEmpty ? null : l;
  }

  /// Название исследования на бланке; `null` — неизвестно (дубликат и
  /// прежний путь его не хранят).
  String? get analysisTitle {
    final t = _sub('analysis')['title'];
    return t is String && t.trim().isNotEmpty ? t.trim() : null;
  }

  /// Номер исследования на бланке.
  String? get studyNumber {
    final n = _sub('study')['number'];
    return n is String && n.trim().isNotEmpty ? n.trim() : null;
  }

  factory LabIssueRecord.fromMap(String id, Map<String, dynamic> m) {
    String? str(dynamic v) {
      if (v is! String) return null;
      final s = v.trim();
      return s.isEmpty ? null : s;
    }

    final kind = str(m['kind']) ?? '';
    final snap = m['snapshot'];
    return LabIssueRecord(
      id: id,
      number: str(m['number']) ?? '',
      kind: kind,
      refIssueId: str(m['ref_issue_id']),
      analysisId: str(m['analysis_id']) ?? str(m['entity_id']),
      patientId: str(m['patient_id']),
      issuedBy: str(m['issued_by']),
      issuedByName: str(m['issued_by_name']),
      issuedAt: _moment(m['issued_at']),
      snapshot: snap is Map
          ? <String, dynamic>{for (final e in snap.entries) '${e.key}': e.value}
          : null,
      legacyPatientName: str(m['patient_name']),
      legacyKind: kind == kLabIssueKind || kind == kLabReprintKind
          ? null
          : kind,
    );
  }
}

/// Серверное время из документа; иное — `null` (время неизвестно, а не
/// «сейчас»).
DateTime? _moment(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  return null;
}

/// Подходит ли запись под строку поиска: номер бланка, номер исследования,
/// ФИО пациента (без учёта регистра, ё/е и кыргызских букв — как поиск
/// картотеки). Пустой запрос — подходит всё.
///
/// [original] — исходная выдача дубликата [r]: у записи о дубликате снимка
/// нет, и без исходной она не находилась по ФИО и номеру исследования
/// (интеграция фазы 3).
bool labIssueMatches(
  LabIssueRecord r,
  String query, {
  LabIssueRecord? original,
}) {
  final words = normalizeForSearch(
    query,
  ).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return true;
  final haystack = normalizeForSearch(
    <String?>[
      r.number,
      r.studyNumber ?? original?.studyNumber,
      r.patientName ?? original?.patientName,
      r.analysisTitle ?? original?.analysisTitle,
    ].whereType<String>().join(' '),
  );
  return words.every(haystack.contains);
}

/// Исходные выдачи среди [items] по id — чтобы дубликат показывал ФИО и
/// исследование своей выдачи (у записи о дубликате снимка нет).
Map<String, LabIssueRecord> labIssueOriginals(Iterable<LabIssueRecord> items) =>
    <String, LabIssueRecord>{
      for (final r in items)
        if (r.isIssue) r.id: r,
    };

/// Действителен ли выданный бланк — по его результату, перечитанному с
/// сервера.
enum LabIssueValidityKind {
  /// Результат действует, снимок с ним сходится.
  valid,

  /// Результат погашен после выдачи — бланк недействителен.
  voided,

  /// Снимок бланка не сходится с утверждённым результатом — бланк
  /// недействителен (запись реестра изменённого клиента).
  mismatch,

  /// Результата нет (или он другой клиники) — действительность не
  /// подтверждена.
  missing,
}

class LabIssueValidity {
  const LabIssueValidity(this.kind, [this.text]);

  final LabIssueValidityKind kind;

  /// Что сказать на плитке реестра; `null` — у действующего.
  final String? text;

  bool get valid => kind == LabIssueValidityKind.valid;
}

/// Действительность выдачи (или дубликата) [r] по результату [a].
///
/// ЗАЧЕМ (ревью фазы 3). Реестр показывал «Выдан» зелёным и тогда, когда
/// результат после выдачи погасили как ошибочный: предъявленный бланк,
/// проверенный по номеру, «сходился» с реестром, а пометка о гашении,
/// которая обязана ехать с документом, всплывала только отказом при
/// попытке печатать дубликат. Здесь же — сверка снимка выдачи с
/// утверждённым результатом ([labSnapshotMismatches]): выдача с
/// подменённым снимком тоже недействительна. У дубликата своего снимка
/// нет — сверяется гашение.
LabIssueValidity labIssueValidity(LabIssueRecord r, AnalysisRecord? a) {
  if (a == null) {
    return const LabIssueValidity(
      LabIssueValidityKind.missing,
      'Результат бланка не найден — действительность не подтверждена.',
    );
  }
  if (a.voided) {
    final why = a.voidReason == null ? '' : ' (причина: ${a.voidReason})';
    return LabIssueValidity(
      LabIssueValidityKind.voided,
      'Результат погашен$why — бланк недействителен, дубликат не '
      'печатается.',
    );
  }
  final snap = r.snapshot;
  if (r.isIssue && snap != null) {
    final m = labSnapshotMismatches(snap, a);
    if (m.isNotEmpty) {
      return LabIssueValidity(
        LabIssueValidityKind.mismatch,
        'Снимок бланка не совпадает с утверждённым результатом '
        '(${m.join(', ')}) — бланк недействителен. Сообщите администратору.',
      );
    }
  }
  return const LabIssueValidity(LabIssueValidityKind.valid);
}

/// Похоже ли на номер бланка «ГГГГ-NNNNNN» — тогда реестр ищет его
/// запросом во ВСЁМ реестре, а не только среди загруженных за период.
bool looksLikeDocumentNumber(String raw) =>
    RegExp(r'^\d{4}-\d{6,}$').hasMatch(raw.trim());
