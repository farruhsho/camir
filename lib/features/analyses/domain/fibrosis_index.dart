import 'dart:math' as math;

import '../../analysis_types/domain/cbc_panel.dart';
import 'analysis_value.dart';

/// Неинвазивные индексы фиброза печени — **FIB-4** и **APRI**.
///
/// Зачем это здесь. Центр ведёт вирусные гепатиты и фиброз печени, и главный
/// инструментальный показатель — эластометрия (LSM фиброскана). Клинические
/// рекомендации требуют подтверждать стадию вторым, независимым методом, и на
/// практике врач считает FIB-4 на калькуляторе. Все входные данные у системы
/// уже есть: АСТ и АЛТ — в панели биохимии, тромбоциты — в ОАК, возраст — в
/// карте пациента. Ни один из 34 модулей D-Clinics таких индексов не содержит.
///
/// ВАЖНО про ограничения — они не косметические:
///  * FIB-4 валидирован для ВЗРОСЛЫХ (35–75 лет). У молодых он систематически
///    занижает, у пожилых завышает стадию, поэтому вне диапазона мы отдаём
///    значение с явной оговоркой, а не молча.
///  * Индексы НЕ заменяют эластометрию и биопсию: это скрининг, сужающий
///    показания к дообследованию.
///  * Пороги ниже — общепринятые для хронических вирусных гепатитов; при других
///    нозологиях они отличаются.

/// Возрастной диапазон, в котором FIB-4 валидирован.
const int kFib4MinAge = 35;
const int kFib4MaxAge = 75;

/// Пороги FIB-4 для хронических вирусных гепатитов.
const double kFib4LowCutoff = 1.45;
const double kFib4HighCutoff = 3.25;

/// Пороги APRI.
const double kApriLowCutoff = 0.5;
const double kApriHighCutoff = 1.5;

/// Интерпретация индекса: что делать с числом.
enum FibrosisBand {
  /// Значимый фиброз маловероятен — дообследование можно не форсировать.
  low,

  /// Серая зона — нужен второй метод (эластометрия).
  intermediate,

  /// Высокая вероятность выраженного фиброза/цирроза.
  high,
}

extension FibrosisBandLabel on FibrosisBand {
  String get label => switch (this) {
    FibrosisBand.low => 'низкая вероятность',
    FibrosisBand.intermediate => 'серая зона',
    FibrosisBand.high => 'высокая вероятность',
  };
}

/// Результат расчёта индекса.
class FibrosisIndex {
  const FibrosisIndex({
    required this.name,
    required this.value,
    required this.band,
    required this.interpretation,
    this.caveat,
  });

  /// «FIB-4» / «APRI».
  final String name;
  final double value;
  final FibrosisBand band;

  /// Клиническая трактовка одной строкой.
  final String interpretation;

  /// Оговорка, если расчёт вне условий валидации (возраст и т.п.).
  final String? caveat;

  /// Значение с двумя знаками — как принято в заключениях.
  String get display => value.toStringAsFixed(2);
}

/// FIB-4 = (возраст × АСТ) / (тромбоциты × √АЛТ).
///
/// [ast], [alt] — Ед/л; [plt] — 10⁹/л; [age] — полных лет.
/// Возвращает `null`, если каких-то данных нет или они неположительны
/// (деление на ноль и корень из нуля не имеют смысла).
FibrosisIndex? calcFib4({
  required num? age,
  required num? ast,
  required num? alt,
  required num? plt,
}) {
  if (age == null || ast == null || alt == null || plt == null) return null;
  if (age <= 0 || ast <= 0 || alt <= 0 || plt <= 0) return null;

  final v = (age * ast) / (plt * math.sqrt(alt.toDouble()));
  if (!v.isFinite) return null;

  final band = v < kFib4LowCutoff
      ? FibrosisBand.low
      : (v > kFib4HighCutoff ? FibrosisBand.high : FibrosisBand.intermediate);

  final interpretation = switch (band) {
    FibrosisBand.low => 'Выраженный фиброз маловероятен (< $kFib4LowCutoff).',
    FibrosisBand.intermediate =>
      'Серая зона ($kFib4LowCutoff–$kFib4HighCutoff): требуется эластометрия.',
    FibrosisBand.high =>
      'Высокая вероятность выраженного фиброза (> $kFib4HighCutoff).',
  };

  final outOfRange = age < kFib4MinAge || age > kFib4MaxAge;
  return FibrosisIndex(
    name: 'FIB-4',
    value: v,
    band: band,
    interpretation: interpretation,
    caveat: outOfRange
        ? 'Индекс валидирован для возраста $kFib4MinAge–$kFib4MaxAge лет; '
              'у пациента $age — трактовать с осторожностью.'
        : null,
  );
}

/// APRI = (АСТ / верхняя граница нормы АСТ) × 100 / тромбоциты.
///
/// [astUpperLimit] — верхняя граница нормы АСТ той лаборатории, где сдавали
/// анализ. Она РАЗНАЯ у мужчин и женщин и зависит от прибора, поэтому берётся
/// из референса показателя, а не зашивается константой: с чужой границей индекс
/// смещается на десятки процентов.
FibrosisIndex? calcApri({
  required num? ast,
  required num? astUpperLimit,
  required num? plt,
}) {
  if (ast == null || plt == null || astUpperLimit == null) return null;
  if (ast <= 0 || plt <= 0 || astUpperLimit <= 0) return null;

  final v = (ast / astUpperLimit) * 100 / plt;
  if (!v.isFinite) return null;

  final band = v < kApriLowCutoff
      ? FibrosisBand.low
      : (v > kApriHighCutoff ? FibrosisBand.high : FibrosisBand.intermediate);

  final interpretation = switch (band) {
    FibrosisBand.low => 'Значимый фиброз маловероятен (< $kApriLowCutoff).',
    FibrosisBand.intermediate =>
      'Серая зона ($kApriLowCutoff–$kApriHighCutoff): нужен второй метод.',
    FibrosisBand.high => 'Высокая вероятность цирроза (> $kApriHighCutoff).',
  };

  return FibrosisIndex(
    name: 'APRI',
    value: v,
    band: band,
    interpretation: interpretation,
  );
}

/// Считает оба индекса по набору показателей панелей.
///
/// [values] — объединённые значения ОАК и биохимии печени (у пациента могли
/// быть сданы разными записями, поэтому вход — плоский список). Показатели
/// ищутся по кодам [kCbcComponents] / [kLiverComponents], а верхняя граница
/// нормы АСТ берётся из снимка референса в самом результате: именно она
/// действовала на момент выпуска.
List<FibrosisIndex> calcFibrosisIndexes({
  required List<AnalysisValue> values,
  required int? age,
}) {
  final ast = numByCode(values, 'AST');
  final alt = numByCode(values, 'ALT');
  final plt = numByCode(values, 'PLT');

  final out = <FibrosisIndex>[];
  final fib4 = calcFib4(age: age, ast: ast, alt: alt, plt: plt);
  if (fib4 != null) out.add(fib4);

  final apri = calcApri(
    ast: ast,
    astUpperLimit: _upperLimitFromRef(valueByCode(values, 'AST')?.refLabel),
    plt: plt,
  );
  if (apri != null) out.add(apri);
  return out;
}

/// Достаёт верхнюю границу из сохранённой подписи референса («0–40» → 40,
/// «≤ 40» → 40). `null`, если подписи нет или она не разбирается — тогда APRI
/// не считается вовсе: лучше не показать индекс, чем показать неверный.
num? _upperLimitFromRef(String? refLabel) {
  final s = refLabel?.trim();
  if (s == null || s.isEmpty) return null;
  final m = RegExp(r'(\d+(?:[.,]\d+)?)\s*$').firstMatch(s);
  if (m == null) return null;
  return num.tryParse(m.group(1)!.replaceAll(',', '.'));
}

/// Чего не хватает, чтобы посчитать индексы — человеческим текстом.
///
/// ЗАЧЕМ ОТДЕЛЬНАЯ ФУНКЦИЯ. [calcFibrosisIndexes] возвращает пустой список при
/// любой нехватке данных, а экран прятал блок индексов целиком. Врач видел
/// заполненную панель БЕЗ FIB-4 и не мог понять, то ли индекс не показан, то
/// ли у пациента всё хорошо.
///
/// Причём нехватка была гарантированной: тромбоциты (PLT) заведены в панели
/// ОАК, а АЛТ и АСТ — в панели «Биохимия печени». Значения ОДНОЙ записи не
/// содержат всех трёх НИКОГДА, поэтому FIB-4 — заявленное главное отличие
/// системы от конкурентов — не считался ни разу. Возраст при показе записи
/// вообще передавался как `null`, что обнуляло индекс вторично.
///
/// Теперь нехватка называется вслух, и по тексту видно, что именно донести:
/// сдать вторую панель, указать дату рождения, проверить референс АСТ.
List<String> fibrosisIndexGaps({
  required List<AnalysisValue> values,
  required int? age,
}) {
  final ast = numByCode(values, 'AST');
  final alt = numByCode(values, 'ALT');
  final plt = numByCode(values, 'PLT');

  // Если ни одного входа нет — это не «нехватка», а просто другой анализ:
  // молчать здесь правильно, иначе подпись появится под каждым посевом.
  if (ast == null && alt == null && plt == null) return const <String>[];

  final missing = <String>[
    if (ast == null) 'АСТ',
    if (alt == null) 'АЛТ (нужен для FIB-4)',
    if (plt == null) 'тромбоциты (панель ОАК)',
  ];

  final out = <String>[];
  if (missing.isNotEmpty) {
    out.add(
      'Индексы фиброза не посчитаны — не хватает: ${missing.join(', ')}. '
      'FIB-4 и APRI берут АСТ/АЛТ из биохимии печени, а тромбоциты из ОАК: '
      'нужны обе панели.',
    );
  }
  if (age == null && ast != null && alt != null && plt != null) {
    out.add(
      'FIB-4 не посчитан: неизвестен возраст пациента. Он входит в формулу '
      'напрямую, поэтому подставлять его нельзя — укажите дату рождения '
      'в карте.',
    );
  }
  if (plt != null &&
      ast != null &&
      _upperLimitFromRef(valueByCode(values, 'AST')?.refLabel) == null) {
    out.add(
      'APRI не посчитан: у АСТ не сохранена верхняя граница нормы. Она '
      'разная по полу и прибору, и без неё индекс сместился бы на десятки '
      'процентов.',
    );
  }
  return out;
}

/// Возраст полных лет по году рождения — приближённо, с округлением вниз.
///
/// Точной даты рождения в записи анализа нет, только год. Погрешность до
/// одного года; FIB-4 зависит от возраста линейно, поэтому это единицы
/// процентов — приемлемо, когда альтернатива «индекс не показан вовсе».
/// Приближённость РАСКРЫВАЕТСЯ на экране, а не умалчивается.
int? approximateAge({required int? birthYear, required DateTime now}) {
  if (birthYear == null || birthYear <= 1900 || birthYear > now.year) {
    return null;
  }
  final age = now.year - birthYear;
  return age <= 0 ? null : age;
}
