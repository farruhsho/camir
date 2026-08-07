import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/ref_rule.dart';

/// Одно измеренное значение внутри панели (строка бланка).
///
/// Хранит СНИМОК интерпретации на момент выпуска: единицу, применённый
/// референсный диапазон и флаг отклонения. Это принципиально: до сих пор флаг
/// «норма/выше/ниже» вычислялся на лету от ТЕКУЩЕГО справочника, поэтому правка
/// референсных границ задним числом меняла трактовку всех ранее выданных
/// заключений — и никто этого не видел. Теперь справочник задаёт правило только
/// в момент внесения результата, а выданный бланк остаётся неизменным.
class AnalysisValue {
  const AnalysisValue({
    required this.code,
    required this.name,
    this.value,
    this.text,
    this.unit,
    this.flag,
    this.refLabel,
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
  /// (например «обнаружено»).
  final String? text;

  final String? unit;

  /// Флаг отклонения ([kFlagNormal] и др.) либо `null`, если применить было
  /// нечего (у пациента не указан пол, а все правила заданы по полу).
  final String? flag;

  /// Применённый диапазон нормы строкой («120–150») — для печати бланка.
  final String? refLabel;

  bool get isAbnormal => isAbnormalFlag(flag);
  bool get isCritical => isCriticalFlag(flag);

  /// Есть ли вообще значение (числовое или текстовое).
  bool get hasValue => value != null || (text ?? '').trim().isNotEmpty;

  /// Значение с единицей для показа: «12.5 г/л».
  String get display {
    final v = value != null ? value.toString() : (text ?? '');
    if (v.isEmpty) return '—';
    return (unit == null || unit!.isEmpty) ? v : '$v $unit';
  }

  /// Русская подпись флага (пустая, если флага нет).
  String get flagLabel => flag == null ? '' : (kFlagLabels[flag] ?? flag!);

  /// Строит значение по показателю справочника, применяя референс пациента.
  ///
  /// Флаг считается ОДИН раз — здесь — и дальше только хранится.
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
      flag: (value != null && rule != null) ? rule.classify(value) : null,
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

    return AnalysisValue(
      code: m['code']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      value: readNum(m['value']),
      text: str(m['text']),
      unit: str(m['unit']),
      flag: str(m['flag']),
      refLabel: str(m['ref']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'code': code,
    'name': name,
    if (value != null) 'value': value,
    if (text != null && text!.isNotEmpty) 'text': text,
    if (unit != null && unit!.isNotEmpty) 'unit': unit,
    if (flag != null) 'flag': flag,
    if (refLabel != null && refLabel!.isNotEmpty) 'ref': refLabel,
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
num? numByCode(List<AnalysisValue> values, String code) =>
    valueByCode(values, code)?.value;
