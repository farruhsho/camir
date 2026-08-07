import 'ref_rule.dart';

/// Показатель внутри панели (строка бланка ОАК, биохимии и т.п.).
///
/// До появления панелей ОАК был заведён в справочнике ОДНОЙ строкой со
/// свободным текстовым результатом. Из-за этого было невозможно всё сразу:
/// посчитать FIB-4 и APRI (нужны тромбоциты числом), построить график динамики
/// показателя, принять выгрузку с анализатора (прибор отдаёт 22 значения —
/// приземлять их было некуда), отметить критическое значение и применить
/// референс по полу и возрасту.
class AnalysisComponent {
  const AnalysisComponent({
    required this.code,
    required this.name,
    this.unit,
    this.decimals = 1,
    this.refs = const <RefRule>[],
  });

  /// Машинный код показателя (`HGB`, `PLT`, `ALT`). По нему результат
  /// связывается со справочником, со значением прибора и с точкой на графике —
  /// поэтому код не должен меняться при переименовании показателя.
  final String code;

  /// Название для бланка («Гемоглобин»).
  final String name;

  /// Единица измерения («г/л»).
  final String? unit;

  /// Сколько знаков после запятой показывать и вводить.
  final int decimals;

  /// Референсные правила по полу и возрасту (см. [pickRefRule]).
  final List<RefRule> refs;

  /// Правило для конкретного пациента (или `null`, если подходящего нет).
  RefRule? ruleFor({String? patientSex, int? age}) =>
      pickRefRule(refs, patientSex: patientSex, age: age);

  /// Форматирует число по [decimals] («12.5», «150»).
  String format(num v) => decimals <= 0
      ? v.round().toString()
      : v.toDouble().toStringAsFixed(decimals);

  factory AnalysisComponent.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    final rawRefs = m['refs'];
    return AnalysisComponent(
      code: m['code']?.toString().trim() ?? '',
      name: m['name']?.toString() ?? '',
      unit: str(m['unit']),
      decimals: (m['decimals'] as num?)?.toInt() ?? 1,
      refs: rawRefs is List
          ? rawRefs
                .whereType<Map>()
                .map((e) => RefRule.fromMap(e.cast<String, dynamic>()))
                .toList()
          : const <RefRule>[],
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'code': code,
    'name': name,
    if (unit != null && unit!.isNotEmpty) 'unit': unit,
    'decimals': decimals,
    if (refs.isNotEmpty) 'refs': refs.map((r) => r.toMap()).toList(),
  };
}
