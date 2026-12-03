/// Утверждённая версия норм вида анализа — документ
/// `analysis_type_versions/<typeId>__v<N>` (фаза 2 «Ибн Сина», PLAN §2.5,
/// контракт L3).
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ НЕИЗМЕННАЯ КОЛЛЕКЦИЯ. Нормы черновика бланка правит любой
/// держатель `catalog.manage`, а на бумажных бланках «Зелёного Мира» заведомые
/// ошибки (единицы HUMA FIA скопированы с коагулограммы, колонка норм
/// почечных съехала на строку). Флаг «выше/ниже нормы» и норма на бланке
/// пациента берутся ТОЛЬКО из версии, которую утвердил держатель явного права
/// `lab.refs.approve` — с источником (документ, лот, версия) и своим именем.
/// Версия не правится и не удаляется никем (правила: update/delete false):
/// результат, внесённый по версии N, навсегда объясним этой версией.
library;

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import '../../analysis_types/domain/analysis_type.dart';

/// Вид источника нормы → подпись на экране (ключи — список правил:
/// `ref_source_kind in [...]`).
///
/// «Бумажного бланка лаборатории» здесь НЕТ намеренно (PLAN §2.5, «Проверка
/// плана» п. 29): на бланках раздела 4 ошибки в единицах и нормах, и бланк,
/// записанный источником, превратил бы ошибку в «утверждённую норму».
const Map<String, String> kRefSourceKinds = <String, String>{
  'reagent_insert': 'Инструкция к набору реагентов (вкладыш)',
  'analyzer_manual': 'Руководство к анализатору',
  'guideline': 'Клинические рекомендации',
  'lab_validation': 'Собственная валидация лаборатории',
};

/// Пределы полей версии — те же, что проверяют правила (L3). Клиент
/// проверяет их до записи, чтобы человек видел, ЧТО исправить, а не
/// «Недостаточно прав».
const int kRefSourceMin = 3;
const int kRefSourceMax = 300;
const int kChangeNoteMax = 500;
const int kApproverNameMax = 120;

/// Ключи документа версии — закрытый набор правил (L3). Ровно их пишет
/// пакет утверждения (`buildApprovalWrites`).
const List<String> kVersionDocKeys = <String>[
  'clinic_id',
  'analysis_type_id',
  'version',
  'snapshot',
  'ref_source',
  'ref_source_kind',
  'change_note',
  'approved_by',
  'approved_by_name',
  'approved_at',
];

/// Id документа версии: `<typeId>__v<N>`. Тот же вид строки пишется в
/// `analysis_types.current_version_id` и проверяется правилами.
String versionDocId(String typeId, int version) => '${typeId}__v$version';

/// Утверждённая версия норм вида анализа.
class AnalysisTypeVersion {
  const AnalysisTypeVersion({
    required this.id,
    required this.clinicId,
    required this.analysisTypeId,
    required this.version,
    required this.snapshot,
    required this.type,
    required this.refSource,
    required this.refSourceKind,
    required this.changeNote,
    required this.approvedBy,
    required this.approvedByName,
    required this.approvedAt,
  });

  /// Id документа (`<typeId>__v<N>`).
  final String id;
  final String clinicId;
  final String analysisTypeId;

  /// Номер версии (с 1).
  final int version;

  /// Снимок шаблона на момент утверждения — ровно то, что лежит в
  /// документе (`draftSnapshotMap` черновика, без `paper_label`).
  final Map<String, dynamic> snapshot;

  /// [snapshot], разобранный как вид анализа: по нему считают флаг, печатают
  /// норму и единицу. Id — [analysisTypeId].
  final AnalysisType type;

  /// Документ-источник: название, лот или версия.
  final String refSource;

  /// Вид источника — ключ [kRefSourceKinds].
  final String refSourceKind;

  /// Что изменилось относительно прошлой версии (может быть пустым).
  final String changeNote;

  /// uid и имя утвердившего — имя печатается на бланке.
  final String approvedBy;
  final String approvedByName;

  /// Время утверждения (серверное). `null` — запись ещё не подтверждена
  /// сервером (локальный кэш): время неизвестно, а не «сейчас».
  final DateTime? approvedAt;

  /// Подпись вида источника; неизвестный ключ показывается как есть.
  String get refSourceKindLabel =>
      kRefSourceKinds[refSourceKind] ?? refSourceKind;

  /// Разбирает документ версии. Повреждённый документ (нет вида, номера или
  /// снимка) — [FormatException]: показать «версия N» без норм было бы хуже,
  /// чем сказать, что её не прочитать.
  factory AnalysisTypeVersion.fromMap(
    Map<String, dynamic> map, {
    required String id,
  }) {
    final typeId = map['analysis_type_id'];
    final rawVersion = map['version'];
    final rawSnapshot = map['snapshot'];
    if (typeId is! String || typeId.isEmpty) {
      throw FormatException('версия $id: нет analysis_type_id');
    }
    if (rawVersion is! num ||
        rawVersion != rawVersion.roundToDouble() ||
        rawVersion < 1) {
      throw FormatException('версия $id: номер не целое ≥ 1');
    }
    if (rawSnapshot is! Map) {
      throw FormatException('версия $id: нет снимка шаблона');
    }
    final snapshot = <String, dynamic>{
      for (final e in rawSnapshot.entries) e.key.toString(): e.value,
    };
    final at = map['approved_at'];
    String str(dynamic v) => v is String ? v : '';
    return AnalysisTypeVersion(
      id: id,
      clinicId: str(map['clinic_id']),
      analysisTypeId: typeId,
      version: rawVersion.toInt(),
      snapshot: snapshot,
      type: AnalysisType.fromMap(<String, dynamic>{...snapshot, 'id': typeId}),
      refSource: str(map['ref_source']),
      refSourceKind: str(map['ref_source_kind']),
      changeNote: str(map['change_note']),
      approvedBy: str(map['approved_by']),
      approvedByName: str(map['approved_by_name']),
      approvedAt: at is Timestamp ? at.toDate() : (at is DateTime ? at : null),
    );
  }
}

/// Версии по убыванию номера (новая сверху) — порядок истории на экране.
///
/// Сортирует клиент, а не запрос: `orderBy` вместе с двумя фильтрами
/// равенства потребовал бы составного индекса, а версий у вида единицы.
List<AnalysisTypeVersion> sortVersionsNewestFirst(
  Iterable<AnalysisTypeVersion> versions,
) => versions.toList()..sort((a, b) => b.version.compareTo(a.version));
