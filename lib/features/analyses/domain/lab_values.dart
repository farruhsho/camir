/// Ввод и оценка значений результата по шаблону бланка — чистая логика
/// (фаза 2 «Ибн Сина», модуль «Лабораторный процесс», `lab_workflow`).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНА. Кто ставит флаг и откуда берётся норма — это
/// медицинское решение, и проверять его надо тестом, а не глазами. Правило
/// одно: в клинике с «Лабораторным процессом» норма и флаг значения берутся
/// ТОЛЬКО из утверждённой версии норм вида (`analysis_type_versions`).
/// Черновик справочника (в том числе норма, напечатанная на бумажном бланке
/// — `paper_label`) не применяется никогда: на бумаге ошибки в единицах и
/// нормах, и автоматический флаг закрепил бы их. В клинике без модуля всё
/// как раньше — нормы справочника ([LabNorms.legacy]).
library;

import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../analysis_types/domain/lab_formula.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../patients/domain/patient.dart' show kSexFemale, kSexMale;
import 'analysis_record.dart';
import 'analysis_value.dart';

/// Откуда берутся нормы при вводе результата.
enum LabNormsMode {
  /// Клиника без «Лабораторного процесса»: нормы — из самого справочника,
  /// как было всегда.
  legacy,

  /// Утверждённая версия норм: нормы и флаги — из её снимка.
  approved,

  /// Клиника с модулем, утверждённой версии нет: ни норм, ни флагов.
  notApproved,
}

/// Нормы, по которым вносится (или вносился) результат.
class LabNorms {
  const LabNorms.legacy()
    : mode = LabNormsMode.legacy,
      snapshot = null,
      version = null;

  const LabNorms.notApproved()
    : mode = LabNormsMode.notApproved,
      snapshot = null,
      version = null;

  const LabNorms.approved(AnalysisType this.snapshot, int this.version)
    : mode = LabNormsMode.approved;

  final LabNormsMode mode;

  /// Шаблон ИЗ СНИМКА утверждённой версии (`AnalysisTypeVersion.type`).
  final AnalysisType? snapshot;

  /// Номер утверждённой версии — уходит в `template_version` результата.
  final int? version;

  bool get isLegacy => mode == LabNormsMode.legacy;
  bool get isApproved => mode == LabNormsMode.approved;
  bool get isNotApproved => mode == LabNormsMode.notApproved;

  /// Клиника с «Лабораторным процессом» (утверждено или нет).
  bool get isLab => !isLegacy;
}

/// Слова у значения, которое нельзя оценить без пола пациента.
const String kFlagNoteSexUnknown = 'оценка невозможна: пол не указан';

/// Слова у значения, которое нельзя оценить без возраста пациента.
const String kFlagNoteAgeUnknown = 'оценка невозможна: возраст не указан';

/// Слова у значения, для которого в утверждённой версии нет нормы этому
/// пациенту (норма задана только для другого пола или возраста).
const String kFlagNoteNoRule =
    'оценка невозможна: нет утверждённой нормы '
    'для пола и возраста пациента';

/// Слова у значения за пределом измерения прибора, которое по норме не
/// оценить однозначно («<5» при норме до 3).
const String kFlagNoteQualifier =
    'оценка невозможна: значение за пределом '
    'измерения прибора';

/// Вычисляемое значение не посчитано (нет входного показателя).
const String kNotCalculatedText = 'не вычислено';

/// Слова у числа, для которого в утверждённой версии нормы нет вовсе (или
/// она только словами): флага нет, и это сказано, а не «—» без причины.
const String kFlagNoteNoNumericNorm =
    'не оценивается: в утверждённой версии нет числовой нормы';

/// Слова у ответа (выбор, «+/−», шкала, слово вместо числа), для которого в
/// утверждённой версии не заданы нормальные ответы.
const String kFlagNoteNoNormalOptions =
    'не оценивается: нормальные ответы не утверждены';

/// Значение формулы, округлённое до знаков строки бланка.
///
/// Без округления разность 17,3 − 4,1 печаталась «13.200000000000001
/// мкмоль/л» — на экране, в журнале и на номерном бланке пациента. Флаг
/// ставится по округлённому: по тому числу, которое человек видит.
///
/// Целое после округления — целым (`15`, а не `15.0`): значение хранится
/// числом и показывается как есть, и до округления 19 − 4 печаталось «15».
num? roundCalculated(num? v, int decimals) {
  if (v == null) return null;
  if (decimals <= 0) return v.round();
  final r = double.parse(v.toDouble().toStringAsFixed(decimals));
  return r == r.truncateToDouble() ? r.toInt() : r;
}

/// Связь НОВОЙ записи с шаблоном лаборатории (контракт L5): ключ
/// `template_version` пишется ТОЛЬКО в клинике с «Лабораторным процессом»
/// ([labOn]) — номером утверждённой версии [norms] или null («нормы не
/// утверждены»). Без модуля ключа нет вовсе: запись «Цадмир» остаётся
/// старой формы, с флагами из справочника и номерным бланком.
///
/// Вынесено из экрана, потому что ошибка здесь (ключ у каждой новой записи
/// «Цадмир») превратила бы все её свежие анализы в «черновики без номера», а
/// экран без Firebase не проверить.
({bool trackTemplate, int? templateVersion}) newResultTemplateLink({
  required bool labOn,
  LabNorms? norms,
}) => labOn
    ? (trackTemplate: true, templateVersion: norms?.version)
    : (trackTemplate: false, templateVersion: null);

/// Значения бланка измерены НЕ по тем нормам, с которыми запись сейчас
/// уйдёт (`true` — сохранять нельзя).
///
/// [measuredWith] — версия норм сетки, в которой их вводили (`0` — без
/// утверждённой версии, `null` — не бланком лаборатории); [current] —
/// версия, которую получит запись (`null` — без утверждённой). Пустой бланк
/// устареть не может.
bool labValuesStale({
  required List<AnalysisValue> values,
  required int? measuredWith,
  required int? current,
}) => values.isNotEmpty && measuredWith != (current ?? 0);

/// Отказ сохранить при [labValuesStale] — словами.
String labNormsChangedText(int? current) => current == null
    ? 'Пока вы вносили результат, нормы вида изменились — бланк обновлён, '
          'внесённые значения не перенесены. Внесите их заново: ничего не '
          'сохранено.'
    : 'Пока вы вносили результат, утверждена версия № $current норм вида — '
          'бланк обновлён, внесённые значения не перенесены. Внесите их '
          'заново: ничего не сохранено.';

/// Значения панели после правки: из сетки [edited] — по строкам сетки
/// [gridCodes]; сохранённые значения строк, которых в сетке НЕТ (строку
/// убрали из черновика или сменили ей код после ввода), остаются как были.
///
/// Первая версия писала только то, что вернула сетка, а правка заменяет
/// массив results целиком: исправив один показатель записи без утверждённой
/// версии, лаборант молча стирал другие (видно было только в «было»
/// журнала аудита).
List<AnalysisValue> mergeEditedLabValues({
  required List<AnalysisValue> stored,
  required List<AnalysisValue> edited,
  required Iterable<String> gridCodes,
}) {
  final grid = gridCodes.toSet();
  return <AnalysisValue>[
    ...edited,
    for (final v in stored)
      if (!grid.contains(v.code)) v,
  ];
}

/// Что сотрудник ввёл в строку бланка.
class LabInput {
  const LabInput({this.number, this.qualifier, this.text});

  /// Число ([kValueNumber]).
  final num? number;

  /// [kQualifierLess] / [kQualifierGreater] — «за пределом прибора».
  final String? qualifier;

  /// Текст, выбранный ответ или слово вместо числа («отсутствует»).
  final String? text;

  static const LabInput empty = LabInput();

  /// Ввод из сохранённого значения — для правки черновика.
  factory LabInput.fromValue(AnalysisValue? v) => v == null
      ? empty
      : LabInput(number: v.value, qualifier: v.qualifier, text: v.text);
}

/// Бланк, по которому ВНОСИТСЯ результат, — всегда панелью (одиночный вид —
/// панель из одной строки, [singleLabPanel]).
///
/// Утверждённая версия задаёт бланк целиком: строки, порядок, единицы, виды
/// значений. Результат по версии N ложится ровно в бланк версии N, даже если
/// черновик справочника с тех пор правили. Без утверждённой версии — строки
/// черновика (единицы в нём черновые; где на бумаге единица заведомо
/// неверна, её в черновике нет), а нормы черновика не читаются вовсе.
AnalysisType labEntryType(AnalysisType draft, LabNorms norms) {
  final source = norms.isApproved
      ? norms.snapshot!
      : (norms.isNotApproved ? withoutDraftNorms(draft) : draft);
  // Снимок версии не несёт id (он в имени документа версии) — берём id
  // черновика, чтобы ключи полей ввода и связь записи с видом не терялись.
  final withId = source.id.isEmpty
      ? AnalysisType.fromMap(<String, dynamic>{
          ...source.toMap(),
          'id': draft.id,
        })
      : source;
  return withId.isPanel ? withId : singleLabPanel(withId);
}

/// Одиночный (не панельный) вид как одна строка бланка — чтобы вводить и
/// оценивать его тем же путём, что и показатель панели.
///
/// Количественный — число с единицей и правилом из `ref_low`/`ref_high`;
/// качественный — выбор из вариантов (нормальных ответов у одиночного вида
/// нет, поэтому флага у него не бывает).
AnalysisComponent singleLabComponent(AnalysisType type) => AnalysisComponent(
  code: (type.code ?? '').trim().isNotEmpty ? type.code!.trim() : type.id,
  name: type.name,
  unit: type.isQuantitative ? type.unit : null,
  decimals: 2,
  refs: type.isQuantitative && type.legacyRule != null
      ? <RefRule>[type.legacyRule!]
      : const <RefRule>[],
  valueType: type.isQualitative ? kValueChoice : kValueNumber,
  options: type.isQualitative
      ? (type.options.isNotEmpty ? type.options : kDefaultQualitativeOptions)
      : const <String>[],
);

/// Вид как панель из одной строки [singleLabComponent] — для ввода
/// одиночного результата в клинике с «Лабораторным процессом».
AnalysisType singleLabPanel(AnalysisType type) => AnalysisType(
  id: type.id,
  name: type.name,
  resultType: kResultPanel,
  components: <AnalysisComponent>[singleLabComponent(type)],
  code: type.code,
  currentVersion: type.currentVersion,
  currentVersionId: type.currentVersionId,
);

/// Черновик БЕЗ норм: правила, текст нормы для печати, нормальные ответы,
/// напечатанная на бумаге норма, границы одиночного вида.
///
/// Нормы черновика не действуют, пока их не утвердили, — и чтобы ни один
/// экран не показал их «по ошибке», они вырезаются до того, как бланк
/// попадёт на экран ввода. Строки, порядок, виды значений и единицы
/// остаются.
AnalysisType withoutDraftNorms(AnalysisType draft) => draft.copyWith(
  clearRefLow: true,
  clearRefHigh: true,
  components: [
    for (final c in draft.components)
      c.copyWith(
        refs: const <RefRule>[],
        normalOptions: const <String>[],
        clearPrintLabel: true,
        clearPaperLabel: true,
      ),
  ],
);

/// Строит значения бланка по вводу [inputs] (код → ввод).
///
/// Вычисляемые показатели считаются ПОСЛЕ ввода остальных — по их числам
/// (значение с квалификатором «<0,10» в формулу не идёт: это не измерение).
/// Не хватает входа — значение пустое («не вычислено»), а не ноль.
List<AnalysisValue> measureLabValues(
  List<AnalysisComponent> components,
  Map<String, LabInput> inputs, {
  required LabNorms norms,
  String? patientSex,
  int? age,
}) {
  // В формулу идёт только измеренное число: слово вместо числа
  // («отсутствует») и предел прибора («<0,10») — не измерение.
  num? measured(LabInput? i) =>
      i == null || i.qualifier != null || (i.text ?? '').trim().isNotEmpty
      ? null
      : i.number;
  final numbers = <String, num?>{
    for (final c in components)
      if (!c.isCalculated) c.code: measured(inputs[c.code]),
  };
  return <AnalysisValue>[
    for (final c in components)
      measureLabValue(
        c,
        c.isCalculated
            ? LabInput(
                number: roundCalculated(
                  evaluateLabFormula(c.formula ?? '', numbers),
                  c.decimals,
                ),
              )
            : (inputs[c.code] ?? LabInput.empty),
        norms: norms,
        patientSex: patientSex,
        age: age,
      ),
  ];
}

/// Одно значение со СНИМКОМ оценки (единица, норма, флаг) по [norms].
AnalysisValue measureLabValue(
  AnalysisComponent c,
  LabInput input, {
  required LabNorms norms,
  String? patientSex,
  int? age,
}) {
  final text = input.text?.trim();
  final hasText = text != null && text.isNotEmpty;
  final takesNumber = c.isNumber || c.isCalculated;
  // Число и слово вместо числа взаимоисключающи: «отсутствует» — это ответ,
  // а не ноль.
  final num? number = takesNumber && !hasText ? input.number : null;
  final String? answer = hasText ? text : null;
  final qualifier =
      number != null && c.isNumber && kQualifiers.contains(input.qualifier)
      ? input.qualifier
      : null;

  // Клиника без модуля: числовой показатель — ровно прежний путь
  // [AnalysisValue.measure] (нормы справочника), чтобы ОАК и биохимия
  // «Цадмир» оценивались байт в байт как раньше.
  if (norms.isLegacy && c.isNumber && answer == null && qualifier == null) {
    return AnalysisValue.measure(
      c,
      value: number,
      patientSex: patientSex,
      age: age,
    );
  }

  final base = AnalysisValue(
    code: c.code,
    name: c.name,
    value: number,
    text: answer,
    unit: c.unit,
    qualifier: qualifier,
  );
  if (!base.hasValue) return base;
  // Нет утверждённой версии — ни нормы, ни флага, ни границы для APRI.
  // Черновая норма справочника сюда не попадает ни при каких условиях.
  if (norms.isNotApproved) return base;

  // Дальше — нормы из утверждённой версии (или, без модуля, из справочника
  // для нечисловых показателей, которых у «Цадмир» нет).
  if (answer != null) return _withOptionFlag(base, c, answer, patientSex, age);
  return _withNumberFlag(base, c, number!, qualifier, patientSex, age);
}

/// Флаг ответа-слова: по списку нормальных ответов версии.
AnalysisValue _withOptionFlag(
  AnalysisValue v,
  AnalysisComponent c,
  String answer,
  String? sex,
  int? age,
) {
  final normal = c.optionIsNormal(answer);
  final rule = c.ruleFor(patientSex: sex, age: age);
  final ruleLabel = rule?.displayLabel ?? '';
  final label =
      _printLabel(c) ??
      (ruleLabel.isNotEmpty
          ? ruleLabel
          : (c.normalOptions.isNotEmpty ? c.normalOptions.join(' / ') : null));
  return _copy(
    v,
    // Нормальные ответы не заданы — оценить не по чему. Это НЕ «норма».
    flag: normal == null ? null : (normal ? kFlagNormal : kFlagAbnormalOption),
    refLabel: label,
    // …и это сказано словами. Свободный текст (цвет мочи) не оценивается
    // по устройству — у него пометки нет.
    flagNote: normal == null && c.valueType != kValueText
        ? kFlagNoteNoNormalOptions
        : null,
  );
}

/// Флаг числа: по правилу версии для пола и возраста пациента.
AnalysisValue _withNumberFlag(
  AnalysisValue v,
  AnalysisComponent c,
  num number,
  String? qualifier,
  String? sex,
  int? age,
) {
  final rule = c.ruleFor(patientSex: sex, age: age);
  final printLabel = _printLabel(c);
  if (rule == null) {
    if (c.refs.isEmpty) {
      return _copy(v, refLabel: printLabel, flagNote: kFlagNoteNoNumericNorm);
    }
    return _copy(
      v,
      refLabel: printLabel,
      flagNote: _whyNoRule(c.refs, sex, age),
    );
  }
  final ruleLabel = rule.displayLabel;
  final label = printLabel ?? (ruleLabel.isEmpty ? null : ruleLabel);
  // Правило только словами («Отсутствует») — у числа его не оценить. Флаг
  // «норма» по пустому правилу был бы выдумкой: RefRule.classify без границ
  // отвечает «норма» на любое число.
  if (!rule.hasRange && !rule.hasCritical) {
    return _copy(
      v,
      refLabel: label,
      refHigh: rule.high,
      flagNote: kFlagNoteNoNumericNorm,
    );
  }
  final flag = qualifier == null
      ? rule.classify(number)
      : qualifiedFlag(rule, qualifier, number);
  // Только критические границы, нормы нет. Было: classify отвечал «норма»
  // на любое число ниже «критически высоко 500», и номерной бланк печатал
  // «норма» в колонке «Отклонение», хотя нормального диапазона никто не
  // утверждал (а экран утверждения обещал, что флага не будет). Теперь —
  // только утверждённое: критический флаг за границей, иначе «не
  // оценивается» словами.
  if (!rule.hasRange) {
    final critical = isCriticalFlag(flag) ? flag : null;
    return _copy(
      v,
      flag: critical,
      refLabel: label,
      flagNote: critical == null ? kFlagNoteNoNumericNorm : null,
    );
  }
  return _copy(
    v,
    flag: flag,
    refLabel: label,
    refHigh: rule.high,
    flagNote: flag == null ? kFlagNoteQualifier : null,
  );
}

/// Флаг значения «за пределом прибора» — только когда он однозначен.
///
/// «<0,10» при норме «<0,1» — норма: настоящее значение меньше 0,10. «<5»
/// при норме до 3 — неизвестно: значение может быть и 2, и 4. Неоднозначное
/// — `null` (оценка невозможна), а не догадка в любую сторону. Критические
/// границы оцениваются так же: только если предел их однозначно пересёк.
///
/// «Норма» — только при утверждённой границе НОРМЫ ([RefRule.hasRange]):
/// «<5» при одной критической границе 500 — не «норма», а «нормы нет»
/// (раньше отвечало «норма»).
String? qualifiedFlag(RefRule rule, String qualifier, num bound) {
  if (qualifier == kQualifierLess) {
    // Настоящее значение v < bound.
    final cl = rule.criticalLow;
    if (cl != null && bound <= cl) return kFlagCriticalLow;
    final low = rule.low;
    if (low != null && bound <= low) return kFlagLow;
    final ch = rule.criticalHigh;
    if (ch != null && bound > ch) return null;
    final high = rule.high;
    // v < bound ≤ high: выше нормы быть не может (при строгой верхней
    // границе v < bound ≤ high тем более).
    final notHigh = high == null || bound <= high;
    if (!notHigh) return null;
    // Ниже нормы не исключено, если нижняя граница есть и bound выше неё.
    if (low != null || cl != null) return null;
    // Верхней границы нормы нет — нормы нет вовсе (только критическая).
    return high != null ? kFlagNormal : null;
  }
  if (qualifier == kQualifierGreater) {
    // Настоящее значение v > bound.
    final ch = rule.criticalHigh;
    if (ch != null && bound >= ch) return kFlagCriticalHigh;
    final high = rule.high;
    if (high != null && bound >= high) return kFlagHigh;
    final cl = rule.criticalLow;
    if (cl != null && bound < cl) return null;
    final low = rule.low;
    final notLow = low == null || bound >= low;
    if (!notLow) return null;
    if (high != null || ch != null) return null;
    // Нижней границы нормы нет — нормы нет вовсе (только критическая).
    return low != null ? kFlagNormal : null;
  }
  return null;
}

/// Почему ни одно правило не подошло — словами.
String _whyNoRule(List<RefRule> refs, String? sex, int? age) {
  final bySex = refs.any((r) => r.sex == kSexMale || r.sex == kSexFemale);
  if (bySex && sex == null) return kFlagNoteSexUnknown;
  final byAge = refs.any((r) => r.ageFrom != null || r.ageTo != null);
  if (byAge && age == null) return kFlagNoteAgeUnknown;
  return kFlagNoteNoRule;
}

String? _printLabel(AnalysisComponent c) {
  final p = c.printLabel?.trim() ?? '';
  return p.isEmpty ? null : p;
}

AnalysisValue _copy(
  AnalysisValue v, {
  String? flag,
  String? refLabel,
  num? refHigh,
  String? flagNote,
}) => AnalysisValue(
  code: v.code,
  name: v.name,
  value: v.value,
  text: v.text,
  unit: v.unit,
  qualifier: v.qualifier,
  flag: flag,
  refLabel: refLabel,
  refHigh: refHigh,
  flagNote: flagNote,
);

/// Каким полем вводится строка бланка.
enum LabInputKind {
  /// Число (с квалификатором «<»/«>» и словом вместо числа, если задано).
  number,

  /// Свободный текст.
  text,

  /// Выбор ответа из списка.
  options,

  /// Только для чтения: вычисляется по формуле.
  calculated,
}

/// Поле ввода для показателя [c]; `null` — вид значения неизвестен.
///
/// Выбор, у которого варианты ещё не утверждены (цвет, прозрачность, запах
/// мочи — на бумаге варианты не напечатаны, и выдумывать их нельзя),
/// вводится текстом: иначе строку не внести вовсе — список был бы пуст.
///
/// ЗАЧЕМ `switch` С `null`. Новый вид значения в `kValueTypes`, забытый
/// здесь, молча вводился бы числом. Сторож `lab2_results_test.dart`
/// проходит по всему `kValueTypes` и краснеет на `null`.
LabInputKind? labInputKindOf(AnalysisComponent c) => switch (c.valueType) {
  kValueNumber => LabInputKind.number,
  kValueText => LabInputKind.text,
  kValueChoice || kValuePosNeg || kValueSemiQuant =>
    c.answerOptions.isEmpty ? LabInputKind.text : LabInputKind.options,
  kValueCalculated => LabInputKind.calculated,
  _ => null,
};

/// Нужен ли этим показателям пол пациента для оценки (есть правило по полу).
bool labNeedsSex(List<AnalysisComponent> components) => components.any(
  (c) => c.refs.any((r) => r.sex == kSexMale || r.sex == kSexFemale),
);

/// Почему вычисляемый показатель не посчитан: коды входов без числа.
List<String> missingFormulaInputs(
  AnalysisComponent c,
  Map<String, LabInput> inputs,
) {
  if (!c.isCalculated) return const <String>[];
  return [
    for (final code in labFormulaCodes(c.formula ?? ''))
      if (inputs[code]?.number == null ||
          inputs[code]?.qualifier != null ||
          (inputs[code]?.text ?? '').trim().isNotEmpty)
        code,
  ];
}

/// Одиночный результат одной строкой для поля `result` записи: «<0.1»,
/// «42», «отрицательно». `null` — значения нет.
String? labResultString(AnalysisValue v) {
  if (v.value != null) return '${v.qualifier ?? ''}${v.value}';
  final t = v.text?.trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Какие нормы загружать для ЗАПИСИ (просмотр и правка черновика).
///
/// Запись оценивается по той версии, по которой её внесли
/// ([AnalysisRecord.templateVersion]), — а не по текущей: утверждение новой
/// версии и правка черновика не переписывают уже внесённый результат.
sealed class LabNormsSource {
  const LabNormsSource();
}

/// Нормы справочника (клиника без модуля).
class LegacyNormsSource extends LabNormsSource {
  const LegacyNormsSource();
}

/// Утверждённых норм нет — оценки не будет.
class NoApprovedNormsSource extends LabNormsSource {
  const NoApprovedNormsSource();
}

/// Загрузить утверждённую версию [version] вида [typeId].
class ApprovedNormsSource extends LabNormsSource {
  const ApprovedNormsSource(this.typeId, this.version);
  final String typeId;
  final int version;
}

/// Источник норм для правки записи [r].
LabNormsSource labNormsSourceForRecord(
  AnalysisRecord r, {
  required bool labWorkflow,
}) {
  final v = r.templateVersion;
  final id = r.analysisTypeId;
  if (v != null && id != null && id.isNotEmpty) {
    return ApprovedNormsSource(id, v);
  }
  if (labWorkflow || r.templateTracked) return const NoApprovedNormsSource();
  return const LegacyNormsSource();
}

/// Источник норм для ВВОДА нового результата по виду [type] в клинике с
/// «Лабораторным процессом»: действующая утверждённая версия вида или «не
/// утверждено».
LabNormsSource labNormsSourceForEntry(AnalysisType type) {
  final v = type.currentVersion;
  if (v != null && type.id.isNotEmpty) return ApprovedNormsSource(type.id, v);
  return const NoApprovedNormsSource();
}
