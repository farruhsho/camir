import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/ref_rule.dart';

/// Флаг «ответ вне нормы» у показателя-ВЫБОРА (выбор из списка, «+/−»,
/// полуколичественный «+/++/+++»).
///
/// У такого показателя нет «выше» и «ниже»: ответ либо входит в список
/// нормальных ответов УТВЕРЖДЁННОЙ версии норм, либо нет. Писать сюда
/// `high`/`low` значило бы печатать «выше нормы» у «мутная».
const String kFlagAbnormalOption = 'abnormal';

/// Квалификатор значения прибора: «меньше предела» / «больше предела».
///
/// Результат вида «<0,10» — это не число 0,10, а «ниже порога измерения
/// прибора». Раньше такой результат было не ввести вовсе (поле принимало
/// только число), а введённый как 0,10 он выдавал бы измерение, которого не
/// было.
const String kQualifierLess = '<';
const String kQualifierGreater = '>';
const List<String> kQualifiers = <String>[kQualifierLess, kQualifierGreater];

/// Одно измеренное значение внутри панели (строка бланка).
///
/// Хранит СНИМОК интерпретации на момент выпуска: единицу, применённый
/// референсный диапазон и флаг отклонения. Это принципиально: до сих пор флаг
/// «норма/выше/ниже» вычислялся на лету от ТЕКУЩЕГО справочника, поэтому правка
/// референсных границ задним числом меняла трактовку всех ранее выданных
/// заключений — и никто этого не видел. Теперь справочник задаёт правило только
/// в момент внесения результата, а выданный бланк остаётся неизменным.
///
/// Поля [qualifier], [refHigh] и [flagNote] появились с модулем «Лабораторный
/// процесс» (`lab_workflow`) и пишутся только при нём; у записей «Цадмир» их
/// нет, и такая запись читается и пишется ровно как раньше.
class AnalysisValue {
  const AnalysisValue({
    required this.code,
    required this.name,
    this.value,
    this.text,
    this.unit,
    this.flag,
    this.refLabel,
    this.qualifier,
    this.refHigh,
    this.flagNote,
  });

  /// Код показателя ([AnalysisComponent.code]) — связь со справочником,
  /// с прибором и с точкой на графике динамики.
  final String code;

  /// Название на момент выпуска (переименование в справочнике не должно
  /// переписывать уже выданный бланк).
  final String name;

  /// Числовое значение. `null`, если показатель не измеряли или он текстовый.
  final num? value;

  /// Текстовое значение — для качественных показателей внутри панели
  /// (например «обнаружено»), выбора из списка и «+/−».
  final String? text;

  final String? unit;

  /// Флаг отклонения ([kFlagNormal] и др.) либо `null`, если применить было
  /// нечего (у пациента не указан пол, а все правила заданы по полу; нормы
  /// не утверждены).
  final String? flag;

  /// Применённый диапазон нормы строкой («120–150») — для печати бланка.
  final String? refLabel;

  /// [kQualifierLess] / [kQualifierGreater] — значение за пределом измерения
  /// прибора («<0,10»); `null` — обычное измерение.
  final String? qualifier;

  /// Верхняя граница нормы ЧИСЛОМ — из правила УТВЕРЖДЁННОЙ версии норм, по
  /// которому выставлен флаг.
  ///
  /// Нужна APRI: прежде верхняя граница АСТ доставалась разбором подписи
  /// [refLabel] («0–40» → 40). В клинике с утверждёнными нормами подпись —
  /// это печатный текст специалиста («М 53–97 / Ж 44–80»), и разбор взял бы
  /// из неё чужую, женскую, границу. Число из правила разбирать не нужно.
  final num? refHigh;

  /// Почему у значения НЕТ флага, словами («оценка невозможна: пол не
  /// указан»). Снимок момента ввода: пол в карте могут заполнить потом, но
  /// выданный результат оценивался без него.
  final String? flagNote;

  bool get isAbnormal => isAbnormalFlag(flag);
  bool get isCritical => isCriticalFlag(flag);

  /// Причина, по которой внесённое значение НЕ оценено («оценка
  /// невозможна: пол не указан»), — когда флага нет, а причина записана.
  /// `null` — значение оценено, его нет или причины нет (записи «Цадмир»
  /// причину не пишут вовсе).
  ///
  /// Нужна везде, где значение уходит без экрана (журнал PDF и Excel,
  /// плитка журнала): без неё неоценённые 150 мкмоль/л читались бы как
  /// нормальные.
  String? get unevaluatedNote {
    if (flag != null || !hasValue) return null;
    final n = flagNote?.trim() ?? '';
    return n.isEmpty ? null : n;
  }

  /// Есть ли вообще значение (числовое или текстовое).
  bool get hasValue => value != null || (text ?? '').trim().isNotEmpty;

  /// Значение с единицей для показа: «12.5 г/л», «<0.1 нг/мл».
  String get display {
    final v = value != null
        ? '${qualifier ?? ''}${value.toString()}'
        : (text ?? '');
    if (v.isEmpty) return '—';
    return (unit == null || unit!.isEmpty) ? v : '$v $unit';
  }

  /// Русская подпись флага (пустая, если флага нет).
  String get flagLabel {
    if (flag == null) return '';
    if (flag == kFlagAbnormalOption) return 'вне нормы';
    return kFlagLabels[flag] ?? flag!;
  }

  /// Строит значение по показателю справочника, применяя референс пациента.
  ///
  /// Флаг считается ОДИН раз — здесь — и дальше только хранится.
  ///
  /// Это путь клиник БЕЗ «Лабораторного процесса»: нормы берутся из самого
  /// справочника. В клинике с модулем значение строит `measureLabValue`
  /// (`lab_values.dart`) — только по утверждённой версии норм.
  factory AnalysisValue.measure(
    AnalysisComponent component, {
    num? value,
    String? text,
    String? patientSex,
    int? age,
  }) {
    final rule = component.ruleFor(patientSex: patientSex, age: age);
    return AnalysisValue(
      code: component.code,
      name: component.name,
      value: value,
      text: text,
      unit: component.unit,
      flag: (value != null && rule != null) ? rule.evaluate(value) : null,
      refLabel: rule?.rangeLabel.isEmpty ?? true ? null : rule!.rangeLabel,
    );
  }

  /// Псевдонимы для freezed/json_serializable: генератор ищет именно
  /// `fromJson`/`toJson`, а по всему проекту принято `fromMap`/`toMap`.
  factory AnalysisValue.fromJson(Map<String, dynamic> j) =>
      AnalysisValue.fromMap(j);

  Map<String, dynamic> toJson() => toMap();

  factory AnalysisValue.fromMap(Map<String, dynamic> m) {
    num? readNum(dynamic v) {
      if (v is num) return v;
      if (v is String) return num.tryParse(v.trim().replaceAll(',', '.'));
      return null;
    }

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    final q = str(m['qualifier']);
    return AnalysisValue(
      code: m['code']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      value: readNum(m['value']),
      text: str(m['text']),
      unit: str(m['unit']),
      flag: str(m['flag']),
      refLabel: str(m['ref']),
      // Только два известных знака: посторонний символ из старой или битой
      // записи не должен печататься перед числом как «предел прибора».
      qualifier: kQualifiers.contains(q) ? q : null,
      refHigh: readNum(m['ref_high']),
      flagNote: str(m['flag_note']),
    );
  }

  /// Ключи новых полей пишутся ТОЛЬКО при значении: запись клиники без
  /// модуля «Лабораторный процесс» сохраняется байт в байт как раньше.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'code': code,
    'name': name,
    if (value != null) 'value': value,
    if (text != null && text!.isNotEmpty) 'text': text,
    if (unit != null && unit!.isNotEmpty) 'unit': unit,
    if (flag != null) 'flag': flag,
    if (refLabel != null && refLabel!.isNotEmpty) 'ref': refLabel,
    if (qualifier != null) 'qualifier': qualifier,
    if (refHigh != null) 'ref_high': refHigh,
    if (flagNote != null && flagNote!.isNotEmpty) 'flag_note': flagNote,
  };
}

/// Ищет значение по коду в списке (для FIB-4, APRI и графиков динамики).
AnalysisValue? valueByCode(List<AnalysisValue> values, String code) {
  for (final v in values) {
    if (v.code == code) return v;
  }
  return null;
}

/// Числовое значение показателя по коду, либо `null`.
///
/// Значение с квалификатором («<0,10») — НЕ измерение, а порог прибора:
/// подставить его в FIB-4 значило бы посчитать индекс по числу, которого
/// никто не измерял. Поэтому для расчётов его нет.
num? numByCode(List<AnalysisValue> values, String code) {
  final v = valueByCode(values, code);
  if (v == null || v.qualifier != null) return null;
  return v.value;
}
