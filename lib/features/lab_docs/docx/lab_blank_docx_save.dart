/// «Word-копия» выданного лабораторного бланка (фаза 4 «Ибн Сина»,
/// контракт Q5): чтение записи о выдаче С СЕРВЕРА, проверка
/// действительности, сборка .docx из снимка и сохранение файлом.
///
/// Копия — НЕ выдача: номер не берётся, в реестр ничего не пишется. В
/// журнал доступа к медданным пишется «выгрузил» (`export`): файл с
/// результатом пациента ушёл из системы, и журнал обязан это показать.
///
/// Копия бланка, который недействителен (результат погашен, снимок не
/// сходится с утверждённым результатом), не формируется — по той же
/// причине, по которой у него нет дубликата. Бланк, заменённый
/// исправленной редакцией, копируется с пометкой «ЗАМЕНЁН» и номером
/// нового бланка.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/utils/error_messages.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart' show kAccessExport;
import '../../analyses/domain/analysis_record.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../data/lab_documents_repository.dart';
import '../domain/lab_blank_snapshot.dart' show labDateLabel;
import '../domain/lab_issue_record.dart';
import '../presentation/lab_blank_pdf.dart' show LabBlankMode, labBlankContent;
import 'lab_blank_docx.dart';

/// Сохраняет Word-копию бланка по записи реестра [issueId] (выдача, выдача
/// взамен или дубликат — у дубликата копия из снимка исходной выдачи).
Future<void> saveLabBlankDocx(
  BuildContext context,
  WidgetRef ref,
  String issueId,
) => labBlankDocxExporter(context, ref).export(issueId);

/// Экспорт с зависимостями, снятыми СЕЙЧАС, пока экран жив: кнопка «Word-
/// копия» бывает в снэке печати, который переживает уход с экрана.
///
/// Бренд (логотип, печать) и пользователь (своё факсимиле из сессии) —
/// те же, что берёт печать PDF (сверка 09.12.2026): картинки в Word-копии
/// совпадают с картинками PDF.
LabBlankDocxExporter labBlankDocxExporter(
  BuildContext context,
  WidgetRef ref,
) => LabBlankDocxExporter(
  brand: ref.read(pdfBrandProvider),
  user: ref.read(authControllerProvider).user,
  docs: ref.read(labDocumentsRepositoryProvider),
  accessLog: ref.read(accessLogRepositoryProvider),
  labState: ref.read(labWorkflowStateProvider),
  messenger: ScaffoldMessenger.of(context),
  errorColor: Theme.of(context).colorScheme.error,
);

/// Что положить в Word-копию — или почему её нет.
class LabBlankDocxPlan {
  const LabBlankDocxPlan.refused(String this.refusal)
    : issue = null,
      duplicate = false,
      replaced = null;

  const LabBlankDocxPlan.ready({
    required LabIssueRecord this.issue,
    required this.duplicate,
    this.replaced,
  }) : refusal = null;

  final String? refusal;

  /// Выдача (первичная или взамен), из СНИМКА которой собирается копия.
  final LabIssueRecord? issue;

  /// Копия запрошена по записи о дубликате — пометка «Дубликат».
  final bool duplicate;

  /// Бланк заменён исправленной редакцией — пометка «ЗАМЕНЁН».
  final LabBlankReplacement? replaced;
}

/// Решение по записям, прочитанным с сервера: [requested] — запись, у
/// которой нажали «Word-копия»; [original] — выдача, на которую ссылается
/// дубликат (у выдачи — она сама); [analysis] — результат бланка;
/// [replacement] — что известно о новом бланке, если результат заменён.
LabBlankDocxPlan planLabBlankDocx({
  required LabIssueRecord? requested,
  required LabIssueRecord? original,
  required AnalysisRecord? analysis,
  LabBlankReplacement? replacement,
}) {
  if (requested == null) {
    return const LabBlankDocxPlan.refused(
      'Запись о выдаче не найдена — Word-копия не сформирована.',
    );
  }
  final src = original;
  if (src == null || !src.isNumberedIssue || src.snapshot == null) {
    return LabBlankDocxPlan.refused(
      'Бланк № ${requested.number.isEmpty ? 'без номера' : requested.number} '
      'выдан прежним путём — снимка нет, а Word-копия собирается только из '
      'снимка выданного бланка.',
    );
  }
  if (src.issuedAt == null || src.number.isEmpty) {
    return LabBlankDocxPlan.refused(
      'У выдачи бланка № ${src.number} нет подтверждённого сервером времени '
      'выдачи — Word-копия не сформирована. Повторите через минуту.',
    );
  }
  final validity = labIssueValidity(src, analysis, replacement: replacement);
  if (validity.kind == LabIssueValidityKind.missing) {
    return LabBlankDocxPlan.refused(
      'Результат бланка № ${src.number} не найден — действительность не '
      'подтверждена, Word-копия не сформирована.',
    );
  }
  if (validity.invalid) {
    return LabBlankDocxPlan.refused(
      '${validity.text} Word-копия не формируется.',
    );
  }
  // Цепочка редакций не прочитана (решение владельца D3): копия с пометкой
  // «ЗАМЕНЁН» могла бы оказаться копией бланка чужого результата.
  if (validity.kind == LabIssueValidityKind.unconfirmed) {
    return LabBlankDocxPlan.refused(
      '${validity.text} Word-копия не сформирована.',
    );
  }
  return LabBlankDocxPlan.ready(
    issue: src,
    duplicate: requested.isReprint,
    replaced: validity.kind == LabIssueValidityKind.replaced
        ? (replacement ??
              LabBlankReplacement(revision: analysis?.replacedByRevisionNo))
        : null,
  );
}

/// Сохранение файла — подменяется в тестах.
typedef LabBlankDocxSaveFile =
    Future<void> Function(Uint8List bytes, String fileName);

Future<void> _saveWithFileSaver(Uint8List bytes, String fileName) async {
  await FileSaver.instance.saveFile(
    name: fileName.endsWith('.docx')
        ? fileName.substring(0, fileName.length - '.docx'.length)
        : fileName,
    bytes: bytes,
    ext: 'docx',
    mimeType: MimeType.microsoftWord,
  );
}

/// Word-копии, которые собираются прямо сейчас: двойное нажатие не
/// скачивает два файла и не пишет две строки журнала.
final Set<String> _busy = <String>{};

/// «Word-копия» — см. [saveLabBlankDocx].
class LabBlankDocxExporter {
  LabBlankDocxExporter({
    required PdfBrand brand,
    AuthUser? user,
    required LabDocumentsRepository docs,
    required AccessLogRepository accessLog,
    required LabWorkflowState labState,
    required ScaffoldMessengerState messenger,
    required Color errorColor,
    LabBlankDocxSaveFile? saveFile,
  }) : _brand = brand,
       _user = user,
       _docs = docs,
       _accessLog = accessLog,
       _labState = labState,
       _messenger = messenger,
       _errorColor = errorColor,
       _saveFile = saveFile ?? _saveWithFileSaver;

  final PdfBrand _brand;
  final AuthUser? _user;
  final LabDocumentsRepository _docs;
  final AccessLogRepository _accessLog;
  final LabWorkflowState _labState;
  final ScaffoldMessengerState _messenger;
  final Color _errorColor;
  final LabBlankDocxSaveFile _saveFile;

  void _say(String text, {bool error = false}) => _messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error ? _errorColor : null,
      duration: Duration(seconds: error ? 8 : 6),
    ),
  );

  Future<void> export(String issueId) async {
    switch (_labState) {
      case LabWorkflowState.on:
        break;
      case LabWorkflowState.unknown:
        _say(kLabWorkflowUnknownPrintText, error: true);
        return;
      case LabWorkflowState.off:
        _say(
          'Word-копия бланка лаборатории — только в клинике с модулем '
          '«Лабораторный процесс».',
          error: true,
        );
        return;
    }
    if (!_busy.add(issueId)) return;
    try {
      await _export(issueId);
    } catch (e) {
      _say('Word-копия не сформирована: ${friendlyError(e)}', error: true);
    } finally {
      _busy.remove(issueId);
    }
  }

  /// Факсимиле исполнителя и утвердившего для копии — как у печати PDF
  /// (`LabBlankPrinter._build`, сверка 09.12.2026): по uid подписантов из
  /// СНИМКА, а не того, кто нажал «Word-копия»; из `staff_media`, иначе из
  /// профиля. Не нашлось или чтение упало — копия с линией для подписи, а
  /// не отказ: без факсимиле копия всё равно нужна (у PDF так же).
  Future<({String? performer, String? approver})> _facsimiles(
    Map<String, dynamic> snapshot,
    String number,
  ) async {
    String? performer;
    String? approver;
    final notes = <String>{};
    try {
      final content = labBlankContent(
        snapshot,
        mode: LabBlankMode.issue,
        number: number,
        printedDateLabel: '',
      );
      for (final s in content.signers) {
        final uid = s.uid;
        if (uid == null) continue;
        final found = await _docs.facsimileOf(
          uid,
          self: uid == _user?.id,
          ownProfileSignature: _user?.signaturePng,
        );
        final note = found.note;
        if (note != null) notes.add(note);
        if (s.role == 'performer') performer = found.png;
        if (s.role == 'approver') approver = found.png;
      }
    } catch (_) {
      // Сбой поиска — копия без факсимиле (то, что уже найдено, остаётся).
    }
    // Не «факсимиле нет», а почему его нет (ТЗ 4.3) — как у печати.
    for (final n in notes) {
      _say(n);
    }
    return (performer: performer, approver: approver);
  }

  Future<void> _export(String issueId) async {
    // Запись о выдаче и результат — С СЕРВЕРА: копия бланка, результат
    // которого погасили после выдачи, по кэшу выглядела бы действующей.
    final LabIssueRecord? requested;
    LabIssueRecord? original;
    try {
      requested = await _docs.getIssue(issueId);
      original = requested;
      final ref = requested?.refIssueId;
      if (requested != null && requested.isReprint && ref != null) {
        original = await _docs.getIssue(ref);
      }
    } catch (e) {
      _say(
        'Word-копия не сформирована: запись о выдаче не прочитана с сервера '
        '(${friendlyError(e)}). Проверьте связь и повторите.',
        error: true,
      );
      return;
    }
    final aid = original?.analysisId;
    AnalysisRecord? analysis;
    if (original != null && original.isNumberedIssue && aid != null) {
      try {
        analysis = await _docs.analysisOf(aid);
      } catch (e) {
        _say(
          'Word-копия не сформирована: результат бланка не прочитан с '
          'сервера (${friendlyError(e)}) — действительность бланка не '
          'проверена. Проверьте связь и повторите.',
          error: true,
        );
        return;
      }
    }
    final LabBlankReplacement? replacement =
        analysis != null && analysis.isSuperseded && original != null
        ? await _docs.replacementInfo(
            original.id,
            revision: analysis.replacedByRevisionNo,
            supersededById: analysis.supersededById,
            orderId: analysis.orderId,
          )
        : null;
    final plan = planLabBlankDocx(
      requested: requested,
      original: original,
      analysis: analysis,
      replacement: replacement,
    );
    final issue = plan.issue;
    if (issue == null) {
      _say(plan.refusal ?? 'Word-копия не сформирована.', error: true);
      return;
    }
    final facsimiles = await _facsimiles(issue.snapshot!, issue.number);
    final bytes = buildLabBlankDocx(
      issue.snapshot!,
      number: issue.number,
      duplicate: plan.duplicate,
      replacesNumber: issue.isReplacement ? issue.replacesNumber : null,
      replaced: plan.replaced,
      issuedDateLabel: labDateLabel(issue.issuedAt!),
      logoPng: _brand.logoPng,
      stampPng: _brand.stampPng,
      performerFacsimile: facsimiles.performer,
      approverFacsimile: facsimiles.approver,
    );
    final name = labBlankDocxFileName(
      issue.number,
      replaced: plan.replaced != null,
      duplicate: plan.duplicate,
    );
    await _saveFile(bytes, name);
    // Журнал — после того, как файл отдан: несохранённая копия «выгрузкой»
    // не считается. Клиника могла смениться, пока шло чтение, — журнал сам
    // пишет только в клинику сессии.
    final pid = issue.patientId;
    if (pid != null && pid.isNotEmpty && ClinicScope.current != null) {
      unawaited(
        _accessLog.log(
          patientId: pid,
          action: kAccessExport,
          objectId: 'Word-копия бланка № ${issue.number}',
        ),
      );
    }
    _say(
      'Word-копия бланка № ${issue.number} сохранена ($name). Выданным '
      'документом остаётся PDF № ${issue.number}; правка копии бланк не '
      'меняет.'
      '${plan.replaced == null ? '' : ' Бланк заменён — в копии пометка «ЗАМЕНЁН».'}',
    );
  }
}
