/// Печать бланка в ПРОСТОМ режиме лаборатории (модуль `lab_blank`, решение
/// владельца 16.12.2026 для «Ибн Сина»).
///
/// Что печатается: настоящий бланк лаборатории — шапка клиники, поля шапки
/// шаблона, разделы, нормы и отклонения, дополнительные подписи шаблона —
/// по шаблону СПРАВОЧНИКА и значениям записи прежней формы (без статуса).
/// Номер — прежним путём `issueDocumentNumber` (как у «Цадмир»): шаг
/// счётчика и запись о выдаче, без снимка в реестре. Word-копия — тут же,
/// из того же содержания, что ушло на печать.
///
/// Чего НЕТ и почему: утверждения и «предварительного» бланка (в простом
/// режиме вносит и выдаёт один человек — владелец так решил), дубликата из
/// реестра (снимок не хранится: повторная печать — новый номер, как у
/// «Цадмир»).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/pdf/document_number.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_fonts.dart';
import '../../../core/utils/error_messages.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinic_settings/data/clinic_settings_repository.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../staff/data/staff_media_repository.dart';
import '../docx/lab_blank_docx.dart';
import '../domain/lab_blank_snapshot.dart';
import 'lab_blank_pdf.dart';

/// Печатает ли простой режим бланк записи [r] вида [type]: только у
/// вида-панели из справочника (бланки лаборатории — панели; одиночный вид
/// без строки-снимка не несёт ни единицы, ни нормы) и только у действующей
/// записи прежней формы (не погашенной и не заменённой редакцией).
bool labBlankSimplePrints(AnalysisRecord r, AnalysisType? type) =>
    type != null &&
    type.isPanel &&
    type.id.isNotEmpty &&
    !r.statusTracked &&
    !r.outOfUse;

/// Принтер с зависимостями, снятыми СЕЙЧАС (кнопка печати живёт в снэке,
/// который переживает уход с экрана).
LabBlankSimplePrinter labBlankSimplePrinter(
  BuildContext context,
  WidgetRef ref,
) {
  final settings = ref.read(clinicSettingsProvider).valueOrNull;
  return LabBlankSimplePrinter(
    db: FirebaseFirestore.instance,
    user: ref.read(authControllerProvider).user,
    brand: ref.read(pdfBrandProvider),
    shortCode: settings != null && settings.clinicId == ClinicScope.current
        ? settings.shortCode
        : null,
    patients: ref.read(patientsRepositoryProvider),
    media: ref.read(staffMediaRepositoryProvider),
    accessLog: ref.read(accessLogRepositoryProvider),
    messenger: ScaffoldMessenger.of(context),
    errorColor: Theme.of(context).colorScheme.error,
  );
}

/// Записи, бланк по которым печатается прямо сейчас: двойное нажатие не
/// берёт два номера.
final Set<String> _busy = <String>{};

/// Сохранение Word-файла — подменяется в тестах.
typedef LabBlankSimpleSaveFile =
    Future<void> Function(Uint8List bytes, String fileName);

Future<void> _saveDocx(Uint8List bytes, String fileName) async {
  await FileSaver.instance.saveFile(
    name: fileName.endsWith('.docx')
        ? fileName.substring(0, fileName.length - '.docx'.length)
        : fileName,
    bytes: bytes,
    ext: 'docx',
    mimeType: MimeType.microsoftWord,
  );
}

/// Печать бланка простого режима — см. библиотеку.
class LabBlankSimplePrinter {
  LabBlankSimplePrinter({
    required FirebaseFirestore db,
    required AuthUser? user,
    required PdfBrand brand,
    required String? shortCode,
    required PatientsRepository patients,
    required StaffMediaRepository media,
    required AccessLogRepository accessLog,
    required ScaffoldMessengerState messenger,
    required Color errorColor,
    LabBlankSimpleSaveFile? saveFile,
  }) : _db = db,
       _user = user,
       _brand = brand,
       _shortCode = shortCode,
       _patients = patients,
       _media = media,
       _accessLog = accessLog,
       _messenger = messenger,
       _errorColor = errorColor,
       _saveFile = saveFile ?? _saveDocx;

  final FirebaseFirestore _db;
  final AuthUser? _user;
  final PdfBrand _brand;
  final String? _shortCode;
  final PatientsRepository _patients;
  final StaffMediaRepository _media;
  final AccessLogRepository _accessLog;
  final ScaffoldMessengerState _messenger;
  final Color _errorColor;
  final LabBlankSimpleSaveFile _saveFile;

  void _say(String text, {bool error = false, SnackBarAction? action}) =>
      _messenger.showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? _errorColor : null,
          duration: Duration(seconds: error ? 8 : (action != null ? 12 : 5)),
          action: action,
        ),
      );

  /// Печатает бланк записи [record] по шаблону [type].
  Future<void> print(AnalysisRecord record, AnalysisType type) async {
    if (!labBlankSimplePrints(record, type)) {
      _say(
        'Бланк лаборатории печатается только по виду-панели из справочника.',
        error: true,
      );
      return;
    }
    if (!_busy.add(record.id)) return;
    try {
      await _print(record, type);
    } catch (e) {
      _say('Бланк не напечатан: ${friendlyError(e)}', error: true);
    } finally {
      _busy.remove(record.id);
    }
  }

  Future<void> _print(AnalysisRecord record, AnalysisType type) async {
    // Карта пациента — ФИО, дата рождения, пол, № карты и адрес на момент
    // печати; карты нет (пациент вписан вручную) — то, что в записи.
    Patient? card;
    final pid = record.patientId;
    if (pid != null && pid.isNotEmpty) {
      try {
        final p = await _patients.byId(pid);
        card = p.fullName.trim().isEmpty ? null : p;
      } catch (_) {
        card = null;
      }
    }
    final patient = card != null
        ? LabBlankPatient.fromPatient(card)
        : LabBlankPatient.fromRecord(record);
    final me = _user;
    final snapshot = labBlankSimpleSnapshot(
      record: record,
      template: type,
      patient: patient,
      brand: _brand,
      shortCode: _shortCode,
      performerUid: me?.id,
      performerName: me?.fullName,
      performerPosition: me?.position,
    );
    // Номер — в момент печати и с записью о выдаче (прежний путь). Не
    // присвоился — бланк всё равно печатается, без номера и QR: пациент у
    // окна важнее полноты журнала (так же у «Цадмир»).
    final number = await issueDocumentNumber(
      _db,
      kind: 'analysis_result',
      entity: 'analysis',
      entityId: record.id,
      patientName: patient.fullName,
      mrn: patient.mrn,
    );
    final today = labDateLabel(DateTime.now());
    final content = labBlankContent(
      snapshot,
      mode: LabBlankMode.issue,
      number: number,
      issuedDateLabel: number == null ? null : today,
      printedDateLabel: today,
      logoPng: _brand.logoPng,
      stampPng: _brand.stampPng,
    );
    final facsimile = await _media.ownFacsimile(me);
    final bytes = await buildLabBlankPdf(
      content,
      font: await loadPdfCyrillicFont(),
      performerFacsimile: facsimile.png,
    );
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: content.fileName,
    );
    final patientId = record.patientId;
    if (patientId != null && patientId.isNotEmpty) {
      unawaited(
        _accessLog.log(
          patientId: patientId,
          action: kAccessPrint,
          objectId: number ?? record.id,
        ),
      );
    }
    if (number == null) {
      _say(
        'Бланк напечатан БЕЗ НОМЕРА: номер не присвоился (нет связи с '
        'сервером). Word-копия — только у бланка с номером: повторите печать.',
        error: true,
      );
      return;
    }
    _say(
      'Выдан бланк № $number.',
      action: SnackBarAction(
        label: 'Word-копия',
        onPressed: () => unawaited(
          _word(content, number, today, facsimile.png, patientId),
        ),
      ),
    );
  }

  Future<void> _word(
    LabBlankContent content,
    String number,
    String today,
    String? facsimilePng,
    String? patientId,
  ) async {
    try {
      final bytes = buildLabBlankDocxFromContent(
        content,
        madeDateLabel: today,
        performerFacsimile: facsimilePng,
      );
      final name = labBlankDocxFileName(number);
      await _saveFile(bytes, name);
      if (patientId != null && patientId.isNotEmpty) {
        unawaited(
          _accessLog.log(
            patientId: patientId,
            action: kAccessExport,
            objectId: 'Word-копия бланка № $number',
          ),
        );
      }
      _say(
        'Word-копия бланка № $number сохранена ($name). Выданным документом '
        'остаётся PDF № $number; правка копии бланк не меняет.',
      );
    } catch (e) {
      _say('Word-копия не сформирована: ${friendlyError(e)}', error: true);
    }
  }
}
