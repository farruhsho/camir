import 'ref_rule.dart';

/// Как вносится значение показателя (`value_type`, фаза 2 «Ибн Сина»).
///
/// ЗАЧЕМ. До фазы 2 внутри панели принимались только числа, и из двадцати
/// строк бланка мочи шестнадцать внести было нельзя: цвет, запах, кетоны
/// «+/++», эритроциты «2–3 в п/з». Ключа нет в документе — это [kValueNumber]:
/// так работают все панели «Цадмир» (ОАК, биохимия печени), и их поведение
/// не меняется.
const String kValueNumber = 'number';

/// Свободный текст («2–3 в п/з», «единичные»).
const String kValueText = 'text';

/// Выбор одного ответа из [AnalysisComponent.options] (цвет, прозрачность).
const String kValueChoice = 'choice';

/// «Положительно / отрицательно» (формоловая проба). Ответы — из
/// [AnalysisComponent.options], а если они не заданы — [kPosNegOptions].
const String kValuePosNeg = 'posneg';

/// Полуколичественная шкала «− / + / ++ / +++» (кетоны в моче).
const String kValueSemiQuant = 'semi_quant';

/// Вычисляется по формуле из других показателей той же панели
/// ([AnalysisComponent.formula]), например непрямой билирубин.
const String kValueCalculated = 'calculated';

/// Все допустимые значения `value_type` — тот же список, что проверяют
/// правила Firestore.
const List<String> kValueTypes = <String>[
  kValueNumber,
  kValueText,
  kValueChoice,
  kValuePosNeg,
  kValueSemiQuant,
  kValueCalculated,
];

/// `value_type` → подпись в редакторе бланка.
const Map<String, String> kValueTypeLabels = <String, String>{
  kValueNumber: 'Число',
  kValueText: 'Текст',
  kValueChoice: 'Выбор из вариантов',
  kValuePosNeg: 'Положительно / отрицательно',
  kValueSemiQuant: 'Шкала − / + / ++ / +++',
  kValueCalculated: 'Вычисляется по формуле',
};

/// Типы, у которых ответ выбирается из списка [AnalysisComponent.options] и
/// у которых «норма» — это список ответов [AnalysisComponent.normalOptions].
const Set<String> kOptionValueTypes = <String>{
  kValueChoice,
  kValuePosNeg,
  kValueSemiQuant,
};

/// Ответы «+/−» по умолчанию — смысл самого типа, а не норма: какой из них
/// нормален, решает утверждающий ([AnalysisComponent.normalOptions]).
const List<String> kPosNegOptions = <String>['отрицательно', 'положительно'];

/// Пределы длины — те же, что проверяют правила Firestore у
/// `analysis_types.components[]` (docs/ibn_sina/PLAN.md §2.5, контракт L2).
const int kComponentFormulaMax = 200;
const int kComponentPaperLabelMax = 300;
const int kComponentPrintLabelMax = 200;
const int kComponentSectionMax = 100;
const int kComponentCodeMax = 20;

/// Показатель внутри панели (строка бланка ОАК, биохимии и т.п.).
///
/// До появления панелей ОАК был заведён в справочнике ОДНОЙ строкой со
/// свободным текстовым результатом. Из-за этого было невозможно всё сразу:
/// посчитать FIB-4 и APRI (нужны тромбоциты числом), построить график динамики
/// показателя, принять выгрузку с анализатора (прибор отдаёт 22 значения —
/// приземлять их было некуда), отметить критическое значение и применить
/// референс по полу и возрасту.
///
/// Фаза 2 «Ибн Сина» добавила необязательные поля шаблона бланка: раздел,
/// порядок, вид значения, варианты ответа, формулу, напечатанную на бумаге
/// норму ([paperLabel]) и утверждённый текст нормы для печати ([printLabel]).
/// У показателей «Цадмир» этих ключей нет — они читаются и пишутся как раньше.
class AnalysisComponent {
  const AnalysisComponent({
    required this.code,
    required this.name,
    this.unit,
    this.decimals = 1,
    this.refs = const <RefRule>[],
    this.section,
    this.order,
    this.valueType = kValueNumber,
    this.options = const <String>[],
    this.normalOptions = const <String>[],
    this.formula,
    this.paperLabel,
    this.printLabel,
  });

  /// Машинный код показателя (`HGB`, `PLT`, `ALT`). По нему результат
  /// связывается со справочником, со значением прибора и с точкой на графике —
  /// поэтому код не должен меняться при переименовании показателя.
  final String code;

  /// Название для бланка («Гемоглобин»).
  final String name;

  /// Единица измерения («г/л»). `null` в черновике бланка значит «единица не
  /// утверждена» — так заведены строки, где единица на бумаге заведомо
  /// неверна (PLAN §4: HUMA FIA, мочевина, холестерин, плотность мочи).
  final String? unit;

  /// Сколько знаков после запятой показывать и вводить.
  final int decimals;

  /// Референсные правила по полу и возрасту (см. [pickRefRule]).
  final List<RefRule> refs;

  /// Раздел бланка, к которому относится строка (одно из
  /// `AnalysisType.sections`). `null` — без раздела.
  final String? section;

  /// Номер строки на бланке (с 1). Истина порядка — позиция в списке
  /// `components`; редактор пишет `order` равным ей, чтобы порядок был виден и
  /// тому, кто читает документ без списка. `null` — у панелей до фазы 2.
  final int? order;

  /// Вид значения — один из [kValueTypes]. Нет ключа — [kValueNumber].
  final String valueType;

  /// Варианты ответа. Для [kOptionValueTypes] — список выбора; для
  /// [kValueNumber] — слова, допустимые ВМЕСТО числа (моча: белок «число или
  /// «отсутствует»»), чтобы «не обнаружено» не вносили нулём.
  final List<String> options;

  /// Какие ответы считаются нормой (подмножество [answerOptions]). Это НОРМА:
  /// флаг по ней ставится только из утверждённой версии шаблона.
  final List<String> normalOptions;

  /// Формула над кодами показателей этой же панели («TBIL - DBIL») — только
  /// у [kValueCalculated]. Разбор и проверка — `lab_formula.dart`.
  final String? formula;

  /// Норма и единица ТОЧНО как напечатаны на бумажном бланке — подсказка
  /// утверждающему специалисту, а НЕ норма. На экране ввода результата и на
  /// бланке пациента не показывается никогда, в утверждённый снимок версии не
  /// попадает (`draftSnapshotMap`). Бумажный бланк источником нормы не
  /// является: на нём ошибки в единицах и нормах (PLAN §4).
  final String? paperLabel;

  /// Утверждённый текст нормы для печати («М 53–97 / Ж 44–80»). Действует
  /// только из утверждённой версии шаблона.
  final String? printLabel;

  /// Значение вводится числом (в т.ч. панели «Цадмир» без `value_type`).
  bool get isNumber => valueType == kValueNumber;

  /// Ответ выбирается из списка.
  bool get isOptionType => kOptionValueTypes.contains(valueType);

  /// Значение вычисляется по формуле.
  bool get isCalculated => valueType == kValueCalculated;

  /// Варианты ответа с учётом умолчания «+/−» ([kPosNegOptions]).
  List<String> get answerOptions =>
      (valueType == kValuePosNeg && options.isEmpty) ? kPosNegOptions : options;

  /// Нормален ли ответ [answer] по [normalOptions]. `null` — нормальные
  /// ответы не заданы, оценить не по чему (это не «норма»).
  bool? optionIsNormal(String answer) {
    if (normalOptions.isEmpty) return null;
    final a = answer.trim().toLowerCase();
    return normalOptions.any((o) => o.trim().toLowerCase() == a);
  }

  /// Правило для конкретного пациента (или `null`, если подходящего нет).
  RefRule? ruleFor({String? patientSex, int? age}) =>
      pickRefRule(refs, patientSex: patientSex, age: age);

  /// Форматирует число по [decimals] («12.5», «150»).
  String format(num v) => decimals <= 0
      ? v.round().toString()
      : v.toDouble().toStringAsFixed(decimals);

  /// Копия с заменой полей. Необязательные строки сбрасываются в `null`
  /// флагами `clear…` — `copyWith(unit: null)` значил бы «не менять».
  AnalysisComponent copyWith({
    String? code,
    String? name,
    String? unit,
    bool clearUnit = false,
    int? decimals,
    List<RefRule>? refs,
    String? section,
    bool clearSection = false,
    int? order,
    bool clearOrder = false,
    String? valueType,
    List<String>? options,
    List<String>? normalOptions,
    String? formula,
    bool clearFormula = false,
    String? paperLabel,
    bool clearPaperLabel = false,
    String? printLabel,
    bool clearPrintLabel = false,
  }) => AnalysisComponent(
    code: code ?? this.code,
    name: name ?? this.name,
    unit: clearUnit ? null : (unit ?? this.unit),
    decimals: decimals ?? this.decimals,
    refs: refs ?? this.refs,
    section: clearSection ? null : (section ?? this.section),
    order: clearOrder ? null : (order ?? this.order),
    valueType: valueType ?? this.valueType,
    options: options ?? this.options,
    normalOptions: normalOptions ?? this.normalOptions,
    formula: clearFormula ? null : (formula ?? this.formula),
    paperLabel: clearPaperLabel ? null : (paperLabel ?? this.paperLabel),
    printLabel: clearPrintLabel ? null : (printLabel ?? this.printLabel),
  );

  factory AnalysisComponent.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    List<String> strings(dynamic v) => v is List
        ? v
              .map((e) => e?.toString().trim() ?? '')
              .where((s) => s.isNotEmpty)
              .toList()
        : const <String>[];

    // Неизвестный вид значения читается как число — прежнее поведение
    // панели. Записать такой правила не дадут (список kValueTypes).
    final rawType = m['value_type']?.toString();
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
      section: str(m['section']),
      order: (m['order'] as num?)?.toInt(),
      valueType: kValueTypes.contains(rawType) ? rawType! : kValueNumber,
      options: strings(m['options']),
      normalOptions: strings(m['normal_options']),
      formula: str(m['formula']),
      paperLabel: str(m['paper_label']),
      printLabel: str(m['print_label']),
    );
  }

  /// Новые ключи пишутся только заданными: показатель «Цадмир», прошедший
  /// через редактор, ложится в документ той же формой, что и был.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'code': code,
    'name': name,
    if (unit != null && unit!.isNotEmpty) 'unit': unit,
    'decimals': decimals,
    if (refs.isNotEmpty) 'refs': refs.map((r) => r.toMap()).toList(),
    if (section != null && section!.isNotEmpty) 'section': section,
    if (order != null) 'order': order,
    if (valueType != kValueNumber) 'value_type': valueType,
    if (options.isNotEmpty) 'options': List<String>.of(options),
    if (normalOptions.isNotEmpty)
      'normal_options': List<String>.of(normalOptions),
    if (formula != null && formula!.isNotEmpty) 'formula': formula,
    if (paperLabel != null && paperLabel!.isNotEmpty) 'paper_label': paperLabel,
    if (printLabel != null && printLabel!.isNotEmpty) 'print_label': printLabel,
  };
}
