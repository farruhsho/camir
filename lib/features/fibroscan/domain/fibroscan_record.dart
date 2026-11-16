import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'fibroscan_record.freezed.dart';
part 'fibroscan_record.g.dart';

/// Запись исследования на фиброскане (эластография печени). Учётный минимум —
/// дата · ФИО · год рождения · диагноз — дополнен измерениями прибора:
/// LSM (жёсткость печени, кПа) и CAP (контролируемый параметр затухания, дБ/м).
/// По ним экран выводит стадию фиброза (F0..F4) и степень стеатоза (S0..S3)
/// через справочник референсов (`fibroscan_refs`). Денежная логика тут не
/// ведётся — это журнал исследований.
@freezed
abstract class FibroscanRecord with _$FibroscanRecord {
  const factory FibroscanRecord({
    required String id,
    // Пациент из базы (если исследование привязано к карте); журнал допускает и
    // разовые записи без карты — тогда patientId отсутствует, а ФИО вводится вручную.
    String? patientId,
    required String fullName,
    // Год рождения (только год — дата рождения целиком в этом журнале не нужна).
    required int birthYear,
    // Дата исследования. Хранится строкой в ISO-формате `YYYY-MM-DD` (как во
    // всех коллекциях); на экран выводится как ДД.ММ.ГГГГ.
    required String date,
    // Диагноз из справочника [kFibroscanDiagnoses].
    required String diagnosis,
    // LSM — жёсткость печени (Liver Stiffness Measurement), кПа. По нему через
    // [stageForLsm] выводится стадия фиброза. Необязателен (старые записи и
    // разовый учёт могут его не содержать).
    num? lsm,
    // CAP — контролируемый параметр затухания (дБ/м). По нему через
    // [gradeForCap] выводится степень стеатоза. Необязателен.
    num? cap,
    // IQR/Med (%) — межквартильный размах, нормированный на медиану LSM; мера
    // надёжности измерения жёсткости. Клинически валидным сканом печени обычно
    // считают IQR/Med ≤ 30%. Необязателен (старые/разовые записи без него).
    num? iqrMed,
    // Число валидных измерений (обычно прибор набирает 10). Косвенно отражает
    // качество серии. Необязателен.
    int? validMeasurements,
    // Когда запись создана (`created_at` из Firestore). Только для отображения в
    // детальном просмотре — на запись не влияет (штампует репозиторий).
    @FibroTimestampConverter() DateTime? createdAt,
    // Запись погашена: заведена ошибочно и аннулирована с указанием причины.
    // Раньше такую запись УДАЛЯЛИ, и измерение, по которому уже выставили
    // стадию фиброза, исчезало бесследно. Теперь оно остаётся в карте —
    // перечёркнутым и с причиной, — но выбывает из расчётов и графиков.
    @Default(false) bool voided,
    @JsonKey(name: 'void_reason') String? voidReason,
    // СНИМОК заключения на момент выдачи: стадия фиброза по LSM и степень
    // стеатоза по CAP, как они были истолкованы ДЕЙСТВУЮЩИМ ТОГДА
    // справочником `fibroscan_refs`.
    //
    // Зачем снимок. Пороги стадий правятся без кода — это справочник клиники.
    // Пока стадия выводилась из живого справочника при каждом показе и печати,
    // правка порога ПЕРЕПИСЫВАЛА уже выданные заключения: пациент держит в
    // руках бланк с F2, а система показывает F3, и понять, что изменилось —
    // диагноз или справочник, — невозможно. Ровно от этого в журнале анализов
    // уже защищён `AnalysisValue.refLabel`: справочник задаёт правило в момент
    // внесения результата, а выданный бланк остаётся неизменным.
    //
    // У записей, заведённых до появления снимка, поля пусты — тогда стадия
    // выводится из текущего справочника, и это РАСКРЫВАЕТСЯ на экране и в
    // бланке, а не умалчивается.
    @JsonKey(name: 'stage_label') String? stageLabel,
    @JsonKey(name: 'steatosis_label') String? steatosisLabel,
  }) = _FibroscanRecord;

  const FibroscanRecord._();

  factory FibroscanRecord.fromJson(Map<String, dynamic> json) =>
      _$FibroscanRecordFromJson(json);

  /// Стадия фиброза для показа и печати: снимок, если он есть.
  ///
  /// [liveStage] — что сказал бы ТЕКУЩИЙ справочник. Возвращает пару
  /// «подпись, это снимок?»: вызывающий обязан показать оговорку, когда
  /// снимка нет и значение выведено по сегодняшним порогам.
  ({String label, bool fromSnapshot}) stageForDisplay(String liveStage) =>
      _snapshotOr(stageLabel, liveStage);

  ({String label, bool fromSnapshot}) steatosisForDisplay(String liveGrade) =>
      _snapshotOr(steatosisLabel, liveGrade);

  /// Снимок, если он содержательный, иначе живое значение с признаком.
  ///
  /// Обрезка пробелов не косметика: документ Firestore может нести строку из
  /// пробелов вместо отсутствия поля, и такой «снимок» выглядел бы
  /// зафиксированным заключением, которого на самом деле нет. Поймано
  /// тестом — проверка на `isNotEmpty` это пропускала.
  static ({String label, bool fromSnapshot}) _snapshotOr(
    String? snapshot,
    String live,
  ) {
    final s = snapshot?.trim();
    return (s != null && s.isNotEmpty)
        ? (label: s, fromSnapshot: true)
        : (label: live, fromSnapshot: false);
  }

  /// Годна ли запись для расчёта стадии, графиков и когорт.
  ///
  /// Отдельный признак, а не «есть LSM»: у погашенной записи измерение как раз
  /// ЕСТЬ — именно поэтому её нельзя молча оставить в выборке.
  bool get isUsable => !voided;
}

/// Конвертер Firestore `Timestamp` ⇄ [DateTime] для полей-штампов времени.
///
/// Коллекция пишет `created_at` серверным временем (`Timestamp`), а
/// json_serializable сам его не разберёт — этот конвертер приводит `Timestamp`
/// (а также `DateTime`/ISO-строку/миллисекунды на всякий случай) к [DateTime].
/// `toJson` возвращает ISO-строку, но фактически не используется: репозиторий
/// пишет документы вручную, а не через `toJson`.
class FibroTimestampConverter implements JsonConverter<DateTime?, Object?> {
  const FibroTimestampConverter();

  @override
  DateTime? fromJson(Object? json) {
    if (json == null) return null;
    if (json is Timestamp) return json.toDate();
    if (json is DateTime) return json;
    if (json is int) return DateTime.fromMillisecondsSinceEpoch(json);
    if (json is String) return DateTime.tryParse(json);
    return null;
  }

  @override
  Object? toJson(DateTime? object) => object?.toIso8601String();
}

/// Порог надёжности измерения LSM по IQR/Med (%). Валидным сканом печени
/// клинически считают серию с IQR/Med ≤ 30%. Хранится здесь, чтобы экран и
/// PDF-заключение использовали один порог.
const num kFibroIqrMedReliableMax = 30;

/// Признак надёжного измерения LSM по IQR/Med (%): `true` при `iqr <= 30`.
bool isFibroIqrReliable(num iqrMed) => iqrMed <= kFibroIqrMedReliableMax;

/// Годится ли серия для ВЫВОДА СТАДИИ, когда IQR/Med может быть неизвестен.
///
/// Отличается от [isFibroIqrReliable] обращением с `null`, и это главное
/// решение здесь. Разовые и старые записи заведены без IQR/Med, и трактовать
/// отсутствие метрики как ненадёжность значило бы снять пациента со
/// наблюдения: без стадии не возникает показания к АФП-скринингу ГЦК. Для
/// скрининга рака печени ложноотрицательный исход дороже ложноположительного,
/// поэтому неизвестная надёжность стадию НЕ отменяет — отменяет только явно
/// плохая серия (> 30 %).
bool isFibroStageDerivable(num? iqrMed) =>
    iqrMed == null || isFibroIqrReliable(iqrMed);

/// Текстовая метка надёжности по IQR/Med (%): «надёжно» при ≤ 30 %, иначе
/// «низкая надёжность».
String fibroReliabilityLabel(num iqrMed) =>
    isFibroIqrReliable(iqrMed) ? 'надёжно' : 'низкая надёжность';

/// Справочник диагнозов фиброскана — РОВНО эти шесть кодов (гепатиты и жировая/
/// неалкогольная болезнь печени). Используется выпадающим списком формы.
const List<String> kFibroscanDiagnoses = <String>[
  'ВГВ', // вирусный гепатит B
  'ВГС', // вирусный гепатит C
  'ВГД', // вирусный гепатит D
  'ВГА', // вирусный гепатит A
  'ЖГ', // жировой гепатоз
  'НГ', // неалкогольный гепатоз
];
