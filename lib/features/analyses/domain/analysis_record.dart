import 'analysis_value.dart';

/// Запись лабораторного анализа (коллекция Firestore `analyses`).
///
/// Пациент может быть выбран из картотеки ([patientId] заполнен) либо введён
/// вручную (ФИО / год рождения / телефон без ссылки на карту). [result] и
/// [phone] необязательны; [date] хранится строкой в ISO-формате `YYYY-MM-DD`
/// (экран показывает её как ДД.ММ.ГГГГ).
///
/// РЕЗУЛЬТАТ хранится двумя способами:
///  * [result] — одна строка, как было исторически: для одиночных видов
///    анализа (АЛТ, HBSAg маркер) этого достаточно;
///  * [results] — список показателей ПАНЕЛИ ([AnalysisValue]): ОАК, биохимия
///    печени и всё, что прибор отдаёт десятками значений. Без него нельзя было
///    ни посчитать FIB-4, ни построить график динамики показателя, ни принять
///    выгрузку с анализатора.
///
/// Класс написан вручную (`fromJson`/`toJson`), как `Patient`, `Visit` и
/// `Payment`. Раньше он был единственной freezed-моделью среди них — перевод
/// выравнивает модели между собой и снимает зависимость журнала анализов от
/// кодогенерации. Имена `fromJson`/`toJson` и все ключи документа сохранены
/// один-в-один, поэтому репозиторий и существующие тесты не менялись.
class AnalysisRecord {
  const AnalysisRecord({
    required this.id,
    this.patientId,
    required this.fullName,
    required this.birthYear,
    this.phone,
    required this.analysisType,
    this.result,
    this.results = const <AnalysisValue>[],
    this.orderId,
    required this.date,
    this.voided = false,
    this.voidReason,
  });

  final String id;
  final String? patientId;
  final String fullName;
  final int birthYear;
  final String? phone;

  /// Название вида анализа (совпадает с `AnalysisType.name`).
  final String analysisType;

  /// Результат одиночного вида анализа одной строкой.
  final String? result;

  /// Показатели панели со снимком единицы, референса и флага отклонения.
  /// Пустой список — обычный одиночный анализ (значение в [result]).
  final List<AnalysisValue> results;

  /// Назначение (`orders/{id}`), по которому выполнено исследование.
  ///
  /// Обратная сторона связи: по заказу видно, каким документом он закрыт, а по
  /// результату — по какому назначению он сделан. `null` у записей, заведённых
  /// вручную без назначения (журнальный ввод остаётся допустимым).
  final String? orderId;

  final String date;

  /// Запись погашена: заведена ошибочно и аннулирована с указанием причины.
  ///
  /// Раньше такую запись УДАЛЯЛИ, и значение, по которому уже могли посчитать
  /// FIB-4 и назначить терапию, исчезало бесследно. Теперь оно остаётся в
  /// карте — видимым, перечёркнутым и с причиной, — но выбывает из всех
  /// расчётов: см. [isUsable].
  final bool voided;

  /// Почему погашена. Обязательна при гашении (проверяют и правила Firestore).
  final String? voidReason;

  /// Годна ли запись для клинических расчётов и графиков динамики.
  ///
  /// Отдельный признак, а не `hasResult`: результат у погашенной записи как
  /// раз ЕСТЬ — именно поэтому её нельзя молча оставить в выборке.
  bool get isUsable => !voided && hasResult;

  /// Запись — панель (есть хотя бы один показатель).
  bool get isPanel => results.isNotEmpty;

  /// Результат внесён: либо строка, либо хотя бы один показатель панели.
  /// Пустой результат — признак «Результат ожидается» на экране.
  bool get hasResult =>
      (result ?? '').trim().isNotEmpty || results.any((v) => v.hasValue);

  /// Показатели панели одной строкой — для выгрузок (Excel, PDF-журнал).
  ///
  /// `null`, если ни один показатель не внесён. Раньше выгрузки брали только
  /// строку `result`, а у панели её нет — и выполненный ОАК из 18 чисел
  /// уходил в файл как «ожидается»: документ утверждал, что анализа нет.
  String? get panelLine {
    final filled = results.where((v) => v.hasValue);
    if (filled.isEmpty) return null;
    return filled
        .map(
          (v) => [
            v.name,
            v.display,
            if (v.isAbnormal) '(${v.flagLabel})',
          ].join(' '),
        )
        .join('; ');
  }

  /// Показатели с отклонением — для сводки «5 из 22 вне нормы».
  List<AnalysisValue> get abnormal =>
      results.where((v) => v.isAbnormal).toList();

  /// Есть ли критические значения — повод немедленно связаться с врачом.
  bool get hasCritical => results.any((v) => v.isCritical);

  AnalysisRecord copyWith({
    String? id,
    String? patientId,
    String? fullName,
    int? birthYear,
    String? phone,
    String? analysisType,
    String? result,
    List<AnalysisValue>? results,
    String? orderId,
    String? date,
    bool? voided,
    String? voidReason,
  }) => AnalysisRecord(
    id: id ?? this.id,
    patientId: patientId ?? this.patientId,
    fullName: fullName ?? this.fullName,
    birthYear: birthYear ?? this.birthYear,
    phone: phone ?? this.phone,
    analysisType: analysisType ?? this.analysisType,
    result: result ?? this.result,
    results: results ?? this.results,
    orderId: orderId ?? this.orderId,
    date: date ?? this.date,
    voided: voided ?? this.voided,
    voidReason: voidReason ?? this.voidReason,
  );

  /// Разбор документа Firestore.
  ///
  /// Обязательные поля читаются ЖЁСТКО (`as String`, `as num`): на битом
  /// документе разбор обязан бросить, чтобы репозиторий поймал исключение и
  /// пропустил одну запись, а не отрисовал полупустую строку в журнале.
  /// Это поведение зафиксировано тестом `analyses_record_test.dart`.
  factory AnalysisRecord.fromJson(Map<String, dynamic> json) {
    final rawResults = json['results'];
    return AnalysisRecord(
      id: json['id'] as String,
      patientId: json['patient_id'] as String?,
      fullName: json['full_name'] as String,
      birthYear: (json['birth_year'] as num).toInt(),
      phone: json['phone'] as String?,
      analysisType: json['analysis_type'] as String,
      result: json['result'] as String?,
      results: rawResults is List
          ? rawResults
                .whereType<Map>()
                .map((e) => AnalysisValue.fromMap(e.cast<String, dynamic>()))
                .toList()
          : const <AnalysisValue>[],
      orderId: (json['order_id'] as String?)?.trim().isEmpty ?? true
          ? null
          : (json['order_id'] as String).trim(),
      date: json['date'] as String,
      voided: json['voided'] == true,
      voidReason: (json['void_reason'] as String?)?.trim().isEmpty ?? true
          ? null
          : (json['void_reason'] as String).trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'patient_id': patientId,
    'full_name': fullName,
    'birth_year': birthYear,
    'phone': phone,
    'analysis_type': analysisType,
    'result': result,
    if (results.isNotEmpty) 'results': results.map((v) => v.toMap()).toList(),
    if (orderId != null) 'order_id': orderId,
    'date': date,
    if (voided) 'voided': true,
    if (voidReason != null) 'void_reason': voidReason,
  };
}

/// Справочник видов анализов гематологического центра — источник для выпадашки
/// при создании записи. Порядок фиксированный (как задал профиль клиники).
const List<String> kAnalysisTypes = <String>[
  'АЛТ',
  'АСТ',
  'ОАМ',
  'ОАК',
  'Глюкоза крови',
  'HDV маркер',
  'HCV маркер',
  'HBSAg маркер',
  'ПЦР ВГВ количество',
  'ПЦР ВГС количество',
  'ПЦР ВГД количество',
  'Холестерин',
  'Триглицериды',
  'Anti-HBsAg титр',
  'АФП',
  'Альбумин',
  'Креатинин',
  'Мочевина',
  'Азот',
  'Витамин D',
  'Ферритин',
];
