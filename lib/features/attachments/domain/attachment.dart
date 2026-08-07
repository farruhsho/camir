/// Вложение — файл, прикреплённый к пациенту, приёму врача или результату.
///
/// В Firestore лежат только МЕТАДАННЫЕ (`attachments`), сам файл — в Firebase
/// Storage. Base64 в документе, как у факсимиле, здесь не годится: документ
/// Firestore ограничен 1 MiB, а выписка из стационара или снимок УЗИ спокойно
/// весит десятки мегабайт.
class Attachment {
  const Attachment({
    required this.id,
    required this.patientId,
    required this.ownerKind,
    required this.ownerId,
    required this.name,
    required this.size,
    required this.contentType,
    required this.storagePath,
    required this.day,
    this.note,
    this.uploadedByName,
    this.createdAt,
    this.deleted = false,
    this.deletedReason,
  });

  final String id;

  /// Пациент, к чьей карте относится файл. Заполнен ВСЕГДА, даже когда вложение
  /// висит на приёме: без этого нельзя ни показать все файлы пациента, ни
  /// проверить права на чтение одним условием.
  final String patientId;

  /// К чему прикреплено: [kOwnerPatient], [kOwnerEncounter], [kOwnerAnalysis].
  final String ownerKind;

  /// Id владельца. Для [kOwnerPatient] совпадает с [patientId].
  final String ownerId;

  /// Исходное имя файла — то, что увидит пользователь при скачивании.
  final String name;

  /// Размер в байтах.
  final int size;

  final String contentType;

  /// Путь в Storage. Имя файла в путь НЕ входит: кириллица, пробелы и слэши в
  /// именах ломают ссылки, поэтому в Storage файл лежит под id вложения, а
  /// человеческое имя хранится метаданными.
  final String storagePath;

  /// День загрузки, ISO `YYYY-MM-DD`.
  final String day;

  final String? note;
  final String? uploadedByName;
  final DateTime? createdAt;

  /// Мягкое удаление. Медицинское вложение не стирается: файл мог быть
  /// основанием для решения врача, и бесследно убрать его — значит переписать
  /// историю. Скрытая запись остаётся видна в аудите вместе с причиной.
  final bool deleted;
  final String? deletedReason;

  /// Человеческий размер: «2,4 МБ».
  String get sizeLabel {
    if (size < 1024) return '$size Б';
    if (size < 1024 * 1024) return '${(size / 1024).round()} КБ';
    return '${(size / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} МБ';
  }

  /// Картинку можно показать превью, всё остальное — только скачать.
  bool get isImage => contentType.startsWith('image/');

  bool get isPdf => contentType == 'application/pdf';

  String get kindLabel => kAttachmentOwnerLabels[ownerKind] ?? ownerKind;

  static const String kOwnerPatient = 'patient';
  static const String kOwnerEncounter = 'encounter';
  static const String kOwnerAnalysis = 'analysis';
}

const Map<String, String> kAttachmentOwnerLabels = <String, String>{
  Attachment.kOwnerPatient: 'Карта пациента',
  Attachment.kOwnerEncounter: 'Приём врача',
  Attachment.kOwnerAnalysis: 'Результат исследования',
};

/// Потолок размера файла — 20 МБ.
///
/// Ограничение дублируется в `storage.rules`: проверка на клиенте — это подсказка
/// пользователю ДО долгой загрузки, а не защита. Настоящая граница — в правилах,
/// иначе её обошёл бы любой, кто дёрнет Storage мимо приложения.
const int kAttachmentMaxBytes = 20 * 1024 * 1024;

/// Что разрешено грузить.
///
/// Список закрытый и намеренно узкий: карта пациента — не файлопомойка, а
/// произвольные типы (архивы, исполняемые файлы) в медицинском хранилище это
/// лишний способ распространить что угодно внутри клиники.
const List<String> kAttachmentExtensions = <String>[
  'pdf',
  'jpg',
  'jpeg',
  'png',
  'heic',
  'webp',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'dcm',
];

/// MIME-типы, соответствующие [kAttachmentExtensions]. Дублируются в
/// `storage.rules` — клиент подсказывает, правила запрещают.
const List<String> kAttachmentContentTypes = <String>[
  'application/pdf',
  'image/jpeg',
  'image/png',
  'image/heic',
  'image/webp',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/dicom',
];

/// MIME по расширению. Отдельная таблица нужна, потому что `file_picker` на
/// части платформ MIME не отдаёт вовсе, а правила Storage проверяют именно
/// `contentType`: отправить `application/octet-stream` значит получить отказ.
String contentTypeForExtension(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final ext = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'pdf' => 'application/pdf',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'heic' => 'image/heic',
    'webp' => 'image/webp',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'dcm' => 'application/dicom',
    // Пустая строка, а не «октет-стрим»: пусть загрузка честно упрётся в
    // проверку типа, а не уедет в Storage безымянным двоичным комком.
    _ => '',
  };
}
