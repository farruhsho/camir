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
