/// Печать лабораторного бланка: номерная выдача, дубликат, предварительный
/// бланк (фаза 3 «Ибн Сина», контракт P4).
///
/// Правило, ради которого этот файл: номер на бланке появляется ТОЛЬКО
/// вместе с записью о выдаче, записанной на сервере тем же пакетом, что шаг
/// счётчика. Нет связи, отказ правил, результат не утверждён — номерного
/// бланка нет, и человек читает причину словами. Прежний путь
/// (`issueDocumentNumber`) печатал бланк с номером и тогда, когда запись о
/// выдаче не легла, — у «Цадмир» он остаётся, здесь его нет.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show clinicToday;
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_fonts.dart';
import '../../../core/utils/error_messages.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinic_settings/data/clinic_settings_repository.dart';
import '../../clinic_settings/domain/clinic_settings.dart';
import '../../lab_refs/data/analysis_type_versions_repository.dart';
import '../../lab_refs/domain/analysis_type_version.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../orders/domain/study_number.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../data/lab_documents_repository.dart';
import '../domain/lab_blank_snapshot.dart';
import '../domain/lab_issue_plan.dart';
import '../domain/lab_issue_record.dart';
import 'lab_blank_pdf.dart';

/// Печатает бланк результата [record] клиники с «Лабораторным процессом».
///
/// * Результат утверждён и внесён по утверждённой версии норм — номерной
///   бланк: если по результату бланк уже выдан, печатается ДУБЛИКАТ той
///   выдачи (тот же номер, из сохранённого снимка); иначе одной
///   транзакцией номер и запись о выдаче со снимком, затем печать.
/// * Иначе — предварительный бланк: водяной знак «ПРЕДВАРИТЕЛЬНЫЙ, НЕ
///   УТВЕРЖДЁН», без номера, без QR и без факсимиле (строки подписи и
///   «М.П.» остаются пустыми — пациенту такой бланк не выдаётся).
/// * Погашенный результат не печатается вовсе.
Future<void> printLabBlank(
  BuildContext context,
  WidgetRef ref,
  AnalysisRecord record,
) => labBlankPrinter(context, ref).print(record);

/// Печатает дубликат выдачи [issueId] (запись о дубликате — тот же номер,
/// пометка «Дубликат», содержание — из снимка исходной выдачи).
Future<void> printLabBlankDuplicate(
  BuildContext context,
  WidgetRef ref,
  String issueId,
) => labBlankPrinter(context, ref).duplicate(issueId);

/// Печать с зависимостями, снятыми СЕЙЧАС, пока экран жив: кнопка печати
/// бывает в снэке, который переживает уход с экрана (так устроена печать
/// результата в «Анализах»).
LabBlankPrinter labBlankPrinter(BuildContext context, WidgetRef ref) {
  final settings = ref.read(clinicSettingsProvider);
  return LabBlankPrinter._(
    db: FirebaseFirestore.instance,
    user: ref.read(authControllerProvider).user,
    brand: ref.read(pdfBrandProvider),
    settings: settings.valueOrNull,
    settingsKnown: settings.hasValue,
    labState: ref.read(labWorkflowStateProvider),
    docs: ref.read(labDocumentsRepositoryProvider),
    accessLog: ref.read(accessLogRepositoryProvider),
    patients: ref.read(patientsRepositoryProvider),
    versions: ref.read(analysisTypeVersionsRepositoryProvider),
    messenger: ScaffoldMessenger.of(context),
    errorColor: Theme.of(context).colorScheme.error,
  );
}

/// Результаты, бланк по которым печатается прямо сейчас: двойное нажатие
/// «Печать» не должно выдать одному результату два номера.
final Set<String> _busy = <String>{};

/// Печать лабораторного бланка — см. [printLabBlank].
class LabBlankPrinter {
  LabBlankPrinter._({
    required FirebaseFirestore db,
    required AuthUser? user,
    required PdfBrand brand,
    required ClinicSettings? settings,
    required bool settingsKnown,
    required LabWorkflowState labState,
    required LabDocumentsRepository docs,
    required AccessLogRepository accessLog,
    required PatientsRepository patients,
    required AnalysisTypeVersionsRepository versions,
    required ScaffoldMessengerState messenger,
    required Color errorColor,
  }) : _db = db,
       _user = user,
       _brand = brand,
       _settings = settings,
       _settingsKnown = settingsKnown,
       _labState = labState,
       _docs = docs,
       _accessLog = accessLog,
       _patients = patients,
       _versions = versions,
       _messenger = messenger,
       _errorColor = errorColor;

  final FirebaseFirestore _db;
  final AuthUser? _user;
  final PdfBrand _brand;
  final ClinicSettings? _settings;
  final bool _settingsKnown;
  final LabWorkflowState _labState;
  final LabDocumentsRepository _docs;
  final AccessLogRepository _accessLog;
  final PatientsRepository _patients;
  final AnalysisTypeVersionsRepository _versions;
  final ScaffoldMessengerState _messenger;
  final Color _errorColor;

  /// Короткий код клиники — только из настроек ЭТОЙ клиники.
  String? get _shortCode {
    final s = _settings;
    return s != null && s.clinicId == ClinicScope.current ? s.shortCode : null;
  }

  void _say(String text, {bool error = false}) => _messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      backgroundColor: error ? _errorColor : null,
      duration: Duration(seconds: error ? 8 : 5),
    ),
  );

  /// Отказ печатать до чтения чего-либо — словами; `null` — можно.
  String? _gateRefusal() => switch (_labState) {
    LabWorkflowState.on => null,
    LabWorkflowState.unknown => kLabWorkflowUnknownPrintText,
    LabWorkflowState.off =>
      'Бланк лаборатории печатается только в клинике с модулем '
          '«Лабораторный процесс».',
  };

  Future<void> print(AnalysisRecord record) async {
    if (record.voided) {
      _say(
        'Запись погашена — бланк по ней не выдаётся. Если нужен бланк, '
        'внесите анализ заново.',
        error: true,
      );
      return;
    }
    final gate = _gateRefusal();
    if (gate != null) {
      _say(gate, error: true);
      return;
    }
    if (!_busy.add(record.id)) return;
    try {
      await _print(record.id);
    } catch (e) {
      _say('Бланк не напечатан: ${friendlyError(e)}', error: true);
    } finally {
      _busy.remove(record.id);
    }
  }

  Future<void> _print(String analysisId) async {
    // Статус — С СЕРВЕРА: офлайн-кэш показал бы «утверждено» раньше сервера,
    // а предварительный бланк по кэшу — устаревшие значения.
    final snap = await _db
        .collection('analyses')
        .doc(analysisId)
        .get(const GetOptions(source: Source.server));
    final data = snap.data();
    if (!snap.exists || data == null) {
      _say('Результат не найден — бланк не напечатан.', error: true);
      return;
    }
    final record = AnalysisRecord.fromJson(<String, dynamic>{
      ...data,
      'id': snap.id,
    });
    if (record.voided) {
      _say('Запись погашена — бланк по ней не выдаётся.', error: true);
      return;
    }
    final draftReason = labBlankDraftReason(record);

    // Версия норм, по которой внесён результат: название, разделы, порядок
    // строк. Не прочитана — не печатаем и черновик: без неё строки и
    // разделы были бы не те, что в бланке.
    AnalysisTypeVersion? version;
    final v = record.templateVersion;
    final typeId = record.analysisTypeId;
    if (v != null && typeId != null) {
      try {
        version = await _versions.getVersion(typeId, v);
      } catch (_) {
        version = null;
      }
      if (version == null) {
        _say(
          'Утверждённая версия норм № $v, по которой внесён результат, не '
          'прочитана — бланк не напечатан. Повторите печать.',
          error: true,
        );
        return;
      }
    }

    // Карта пациента — ФИО, дата рождения, пол и номер карты на момент
    // печати. Карты нет или не прочитана — у номерного бланка отказ
    // (planLabIssue), у предварительного — данные из самой записи.
    Patient? card;
    var cardFailed = false;
    final pid = record.patientId;
    if (pid != null && pid.isNotEmpty) {
      try {
        final p = await _patients.byId(pid);
        card = (p.mrn.isEmpty && p.fullName.trim().isEmpty) ? null : p;
      } catch (_) {
        card = null;
        cardFailed = true;
      }
    }
    // Карта есть, но не прочиталась — это не «нет карты»: прежде номерной
    // бланк отказывал словами «у результата нет карты пациента», и человек
    // искал несуществующую ошибку в записи (интеграция фазы 3).
    if (cardFailed && draftReason == null) {
      _say(
        'Карта пациента не прочитана — номерной бланк не выдан. Проверьте '
        'связь и повторите печать.',
        error: true,
      );
      return;
    }
    final patient = card != null
        ? LabBlankPatient.fromPatient(card)
        : (draftReason != null ? LabBlankPatient.fromRecord(record) : null);

    final today = labDateLabel(DateTime.now());
    String? studyNumberOf(int year, int seq) =>
        formatStudyNo(_shortCode, year, seq);

    if (draftReason != null) {
      final snapshot = labBlankSnapshot(
        record: record,
        template: version?.type,
        patient: patient!,
        brand: _brand,
        shortCode: _shortCode,
        studyNumber: record.studyNo != null && record.studyYear != null
            ? studyNumberOf(record.studyYear!, record.studyNo!)
            : null,
      );
      await _render(
        labBlankContent(
          snapshot,
          mode: LabBlankMode.draft,
          printedDateLabel: today,
          logoPng: _brand.logoPng,
          stampPng: _brand.stampPng,
        ),
      );
      // Только после того, как PDF собран и окно печати открыто.
      _log(record.patientId, record.id);
      _say(
        'Напечатан ПРЕДВАРИТЕЛЬНЫЙ бланк без номера: $draftReason. Пациенту '
        'он не выдаётся.',
      );
      return;
    }

    if (ClinicScope.isForeign) {
      _say(
        'Это не ваша домашняя клиника: номерной бланк выдаёт сотрудник '
        'клиники. Ничего не напечатано.',
        error: true,
      );
      return;
    }
    final user = _user;
    if (user == null) {
      _say('Вход не выполнен — бланк не выдан.', error: true);
      return;
    }
    // Реквизиты на бланке остаются навсегда (снимок): пока настройки
    // клиники не пришли, шапка вышла бы без юрлица, ИНН и лицензии.
    if (!_settingsKnown) {
      _say(
        'Настройки клиники ещё не загрузились — реквизиты бланка неизвестны. '
        'Номер не выдан: подождите несколько секунд и повторите печать.',
        error: true,
      );
      return;
    }

    // Бланк по этому результату уже выдан — тот же номер, дубликат.
    final existing = await _docs.issueForAnalysis(record.id);
    if (existing != null) {
      await _duplicateOf(existing, user: user, record: record);
      return;
    }

    final clinicId = ClinicScope.current ?? '';
    final outcome = await _docs.issue(
      clinicId: clinicId,
      year: clinicToday().year,
      uid: user.id,
      analysisId: record.id,
      layoutVersion: kLabBlankLayoutVersion,
      plan: (analysis, staff) => planLabIssue(
        analysisId: record.id,
        analysis: analysis,
        staff: staff,
        clinicId: clinicId,
        version: version,
        patient: patient,
        brand: _brand,
        shortCode: _shortCode,
        studyNumberOf: studyNumberOf,
      ),
    );
    final w = outcome.writes;
    if (w == null) {
      _say(outcome.refusal ?? 'Бланк не выдан.', error: true);
      return;
    }
    // Печатается ТО, что легло в реестр (ревью фазы 3): запись о выдаче
    // перечитывается с сервера, и дата выдачи с QR — её серверное
    // issued_at, а не часы этого рабочего места (иначе подлинный бланк не
    // сходился с реестром и со своим дубликатом). Не перечиталась — номер
    // уже выдан, бланк печатается дубликатом из реестра.
    LabIssueRecord? stored;
    try {
      stored = await _docs.getIssue(w.issueId);
    } catch (_) {
      stored = null;
    }
    final content = stored == null
        ? null
        : labBlankContentFromIssue(
            stored,
            duplicate: false,
            printedDateLabel: today,
            logoPng: _brand.logoPng,
            stampPng: _brand.stampPng,
          );
    if (content == null) {
      _say(
        'Бланк № ${w.number} выдан и записан в реестр, но запись о выдаче не '
        'перечитана с сервера — бланк не напечатан, чтобы дата и QR на бумаге '
        'не разошлись с реестром. Напечатайте его из «Выданные бланки» — '
        'кнопкой «Печать дубликата».',
        error: true,
      );
      return;
    }
    try {
      await _render(content);
    } catch (e) {
      // Номер уже выдан и записан — второй выдавать нельзя. Бланк
      // печатается дубликатом из реестра. В журнал доступа «напечатал» не
      // пишется: ничего не напечатано (прежде писалось в finally).
      _say(
        'Бланк № ${w.number} выдан и записан в реестр, но PDF не собрался '
        '(${friendlyError(e)}). Напечатайте его из «Выданные бланки» — '
        'кнопкой «Печать дубликата».',
        error: true,
      );
      return;
    }
    _log(record.patientId, w.number);
    _say('Выдан бланк № ${w.number}.');
  }

  /// Печатает дубликат выдачи [issueId].
  Future<void> duplicate(String issueId) async {
    final gate = _gateRefusal();
    if (gate != null) {
      _say(gate, error: true);
      return;
    }
    if (ClinicScope.isForeign) {
      _say(
        'Это не ваша домашняя клиника: дубликат печатает сотрудник клиники.',
        error: true,
      );
      return;
    }
    final user = _user;
    if (user == null) {
      _say('Вход не выполнен — дубликат не напечатан.', error: true);
      return;
    }
    if (!_busy.add('dup:$issueId')) return;
    try {
      var issue = await _docs.getIssue(issueId);
      if (issue != null && issue.isReprint && issue.refIssueId != null) {
        issue = await _docs.getIssue(issue.refIssueId!);
      }
      if (issue == null) {
        _say(
          'Запись о выдаче не найдена — дубликат не напечатан.',
          error: true,
        );
        return;
      }
      await _duplicateOf(issue, user: user);
    } catch (e) {
      _say('Дубликат не напечатан: ${friendlyError(e)}', error: true);
    } finally {
      _busy.remove('dup:$issueId');
    }
  }

  /// Дубликат выдачи [issue]: запись о дубликате (тот же номер), затем
  /// печать из СНИМКА выдачи. [record] — уже прочитанный с сервера
  /// результат (при печати из «Анализов»), иначе он читается здесь.
  Future<void> _duplicateOf(
    LabIssueRecord issue, {
    required AuthUser user,
    AnalysisRecord? record,
  }) async {
    final snapshot = issue.snapshot;
    if (!issue.isIssue || snapshot == null) {
      _say(
        'Бланк № ${issue.number} выдан прежним путём — его снимка нет, и '
        'дубликат не печатается: печатать пришлось бы из живой записи, а это '
        'уже не тот бланк.',
        error: true,
      );
      return;
    }
    // Результат — С СЕРВЕРА (при печати из «Анализов» он уже перечитан).
    final analysisId = issue.analysisId;
    var fresh = record;
    if (fresh == null && analysisId != null) {
      final a = await _db
          .collection('analyses')
          .doc(analysisId)
          .get(const GetOptions(source: Source.server));
      final data = a.data();
      fresh = data == null
          ? null
          : AnalysisRecord.fromJson(<String, dynamic>{...data, 'id': a.id});
    }
    if (fresh == null) {
      _say(
        'Результат, по которому выдан бланк № ${issue.number}, не найден — '
        'дубликат не печатается: действительность бланка не подтверждена.',
        error: true,
      );
      return;
    }
    // Результат погашен после выдачи — дубликат ошибочного бланка не
    // выдаётся: по нему могли бы назначить лечение.
    if (fresh.voided) {
      _say(
        'Результат, по которому выдан бланк № ${issue.number}, погашен — '
        'дубликат не выдаётся.',
        error: true,
      );
      return;
    }
    // Снимок сверяется с утверждённым результатом (ревью фазы 3): правила
    // содержание снимка не проверяют, и выдача, записанная изменённым
    // клиентом с подменёнными значениями или подписантами, печаталась бы
    // «Дубликатом» под настоящим номером.
    final mismatch = labSnapshotMismatches(snapshot, fresh);
    if (mismatch.isNotEmpty) {
      _say(
        'Снимок бланка № ${issue.number} не совпадает с утверждённым '
        'результатом (${mismatch.join(', ')}) — бланк недействителен, '
        'дубликат не печатается. Сообщите администратору.',
        error: true,
      );
      return;
    }
    // PDF собирается ДО записи о дубликате: раньше запись ложилась первой, и
    // при сбое сборки в реестре оставался дубликат, которого никто не
    // печатал (интеграция фазы 3). Снимок уже на руках — номер не нужен.
    final content = labBlankContentFromIssue(
      issue,
      duplicate: true,
      printedDateLabel: labDateLabel(DateTime.now()),
      logoPng: _brand.logoPng,
      stampPng: _brand.stampPng,
    );
    if (content == null) {
      _say(
        'У выдачи бланка № ${issue.number} нет подтверждённого сервером '
        'времени выдачи — дубликат не печатается. Повторите через минуту.',
        error: true,
      );
      return;
    }
    final bytes = await _build(content);
    await _docs.reprint(issue, uid: user.id);
    await _layout(bytes, content.fileName);
    _log(issue.patientId, issue.number);
    _say(
      record != null
          ? 'Бланк по этому результату уже выдан (№ ${issue.number}) — '
                'напечатан дубликат с тем же номером.'
          : 'Напечатан дубликат бланка № ${issue.number}.',
    );
  }

  /// Собирает PDF и открывает системный диалог печати/сохранения.
  ///
  /// Факсимиле ищется по uid подписантов из СНИМКА, а не у того, кто нажал
  /// «Печать»; у предварительного бланка факсимиле нет вовсе.
  Future<void> _render(LabBlankContent content) async =>
      _layout(await _build(content), content.fileName);

  /// Окно печати/сохранения для готового PDF.
  Future<void> _layout(Uint8List bytes, String name) =>
      Printing.layoutPdf(onLayout: (_) async => bytes, name: name);

  /// PDF бланка [content] с факсимиле подписантов снимка.
  Future<Uint8List> _build(LabBlankContent content) async {
    String? performer;
    String? approver;
    if (!content.draft) {
      for (final s in content.signers) {
        final uid = s.uid;
        if (uid == null) continue;
        final png = uid == _user?.id
            ? _user?.signaturePng
            : await _docs.signatureOf(uid);
        if (s.role == 'performer') performer = png;
        if (s.role == 'approver') approver = png;
      }
    }
    return buildLabBlankPdf(
      content,
      font: await loadPdfCyrillicFont(),
      performerFacsimile: performer,
      approverFacsimile: approver,
    );
  }

  void _log(String? patientId, String objectId) {
    if (patientId == null || patientId.isEmpty) return;
    unawaited(
      _accessLog.log(
        patientId: patientId,
        action: kAccessPrint,
        objectId: objectId,
      ),
    );
  }
}
