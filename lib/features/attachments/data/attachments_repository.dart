import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/attachment.dart';
import '../../../core/auth/platform_med_access.dart';

final attachmentsRepositoryProvider = Provider<AttachmentsRepository>(
  (ref) => AttachmentsRepository(FirebaseFirestore.instance),
);

/// Вложения пациента. Метаданные — в Firestore (`attachments`), файлы — в
/// Firebase Storage по пути `clinics/{clinic}/patients/{patient}/{id}`.
///
/// Клиника зашита и в документ, и в путь файла: правила Storage не видят
/// Firestore-документ вложения, поэтому изоляцию они проверяют по пути, сверяя
/// его с живым профилем сотрудника. Совпадение обеспечивается здесь.
final patientAttachmentsProvider = FutureProvider.autoDispose
    .family<List<Attachment>, String>(
      (ref, patientId) =>
          ref.watch(attachmentsRepositoryProvider).forPatient(patientId),
    );

class AttachmentsRepository {
  AttachmentsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('attachments');

  /// Все вложения пациента, свежие сверху. Скрытые (`deleted`) отфильтрованы на
  /// КЛИЕНТЕ — иначе документы без этого поля выпали бы из выборки.
  Future<List<Attachment>> forPatient(String patientId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    final items = snap.docs.map(_map).where((a) => !a.deleted).toList()
      ..sort((a, b) => b.day.compareTo(a.day));
    return items;
  }

  /// Вложения конкретного приёма/результата — из уже загруженного списка
  /// пациента, без второго запроса.
  static List<Attachment> ownedBy(
    List<Attachment> all,
    String ownerKind,
    String ownerId,
  ) => all
      .where((a) => a.ownerKind == ownerKind && a.ownerId == ownerId)
      .toList();

  /// Загружает файл и заводит его метаданные.
  ///
  /// Порядок важен: СНАЧАЛА файл в Storage, ПОТОМ документ в Firestore. При
  /// обратном порядке сбой загрузки оставил бы в карте пациента запись о
  /// вложении, которого нет — врач видел бы ссылку в никуда. Осиротевший файл
  /// без документа, наоборот, невидим и безвреден.
  Future<Attachment> upload({
    required String patientId,
    required String ownerKind,
    required String ownerId,
    required String fileName,
    required Uint8List bytes,
    String? note,
    String? uploadedByName,
  }) async {
    if (bytes.length > kAttachmentMaxBytes) {
      throw AttachmentException(
        'Файл больше ${kAttachmentMaxBytes ~/ (1024 * 1024)} МБ '
        '(${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} МБ). '
        'Отсканируйте с меньшим разрешением или разбейте на части.',
      );
    }
    final contentType = contentTypeForExtension(fileName);
    if (contentType.isEmpty) {
      throw const AttachmentException(
        'Такой тип файла загружать нельзя. Разрешены PDF, сканы и снимки '
        '(JPG, PNG, HEIC, WEBP, DICOM), документы Word и Excel.',
      );
    }

    final clinic = ClinicScope.current;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = _col.doc(); // id заранее — он же имя объекта в Storage
    final path = 'clinics/$clinic/patients/$patientId/${ref.id}';

    await FirebaseStorage.instance
        .ref(path)
        .putData(
          bytes,
          SettableMetadata(
            contentType: contentType,
            // Имя кладём в метаданные объекта: в путь его брать нельзя, а при
            // прямом скачивании из консоли Storage хочется понимать, что это.
            customMetadata: <String, String>{'name': fileName},
          ),
        );

    final day = _isoToday();
    await ref.set(<String, dynamic>{
      'clinic_id': clinic,
      'patient_id': patientId,
      'owner_kind': ownerKind,
      'owner_id': ownerId,
      'name': fileName,
      'size': bytes.length,
      'content_type': contentType,
      'storage_path': path,
      'day': day,
      'note': ?_blankToNull(note),
      'uploaded_by_name': ?uploadedByName,
      'deleted': false,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });

    await logAudit(
      module: 'attachments',
      entity: 'attachment',
      entityId: ref.id,
      action: 'create',
      summary: 'Загружен файл: $fileName',
      changes: <String, dynamic>{
        'patient_id': patientId,
        'owner_kind': ownerKind,
        'owner_id': ownerId,
        'size': bytes.length,
        'content_type': contentType,
      },
    );

    final doc = await ref.get();
    return _map(doc);
  }

  /// Ссылка для скачивания/просмотра.
  ///
  /// Берётся по требованию, а не сохраняется в документе: токен ссылки можно
  /// отозвать, и сохранённый URL после этого молча перестал бы работать.
  Future<String> downloadUrl(Attachment a) =>
      FirebaseStorage.instance.ref(a.storagePath).getDownloadURL();

  /// Скрывает вложение (мягкое удаление). Сам файл остаётся.
  ///
  /// Медицинское вложение могло быть основанием для решения врача: стереть его
  /// бесследно значит переписать историю. Причина обязательна — «скрыл, потому
  /// что захотел» в карте пациента недопустимо.
  Future<void> hide(Attachment a, {required String reason}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (reason.trim().isEmpty) {
      throw const AttachmentException('Укажите причину — она попадёт в аудит.');
    }
    await _col.doc(a.id).update(<String, dynamic>{
      'deleted': true,
      'deleted_reason': reason.trim(),
      'deleted_by': uid,
      'deleted_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'attachments',
      entity: 'attachment',
      entityId: a.id,
      action: 'hide',
      summary: 'Скрыт файл: ${a.name}',
      changes: <String, dynamic>{
        'patient_id': a.patientId,
        'reason': reason.trim(),
      },
    );
  }

  Attachment _map(DocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data() ?? const <String, dynamic>{};
    return Attachment(
      id: doc.id,
      patientId: (d['patient_id'] as String?) ?? '',
      ownerKind: (d['owner_kind'] as String?) ?? Attachment.kOwnerPatient,
      ownerId: (d['owner_id'] as String?) ?? '',
      name: (d['name'] as String?) ?? 'файл',
      size: (d['size'] as num?)?.toInt() ?? 0,
      contentType: (d['content_type'] as String?) ?? '',
      storagePath: (d['storage_path'] as String?) ?? '',
      day: (d['day'] as String?) ?? '',
      note: d['note'] as String?,
      uploadedByName: d['uploaded_by_name'] as String?,
      createdAt: (d['created_at'] as Timestamp?)?.toDate(),
      deleted: d['deleted'] == true,
      deletedReason: d['deleted_reason'] as String?,
    );
  }

  String? _blankToNull(String? v) =>
      (v == null || v.trim().isEmpty) ? null : v.trim();

  String _isoToday() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }
}

/// Ошибка работы с вложениями с уже человеческим текстом (как
/// `WarehouseException` на складе) — `friendlyError` отдаёт её как есть.
class AttachmentException implements Exception {
  const AttachmentException(this.message);

  final String message;

  @override
  String toString() => message;
}
