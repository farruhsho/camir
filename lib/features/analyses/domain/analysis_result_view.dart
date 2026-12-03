import '../../analysis_types/domain/analysis_type.dart';

/// Помощники отображения результата анализа поверх справочника видов
/// ([AnalysisType]). Чистый Dart (без Flutter) — используется и экраном, и
/// построителем PDF.
///
/// Флаг отклонения НЕ хранится в записи ([AnalysisRecord] не имеет поля-флага):
/// он вычисляется на лету из привязанного вида анализа (единица + референс),
/// поэтому смена границ в справочнике сразу отражается на старых записях и не
/// требует миграции данных / регенерации freezed.

/// Находит вид анализа в справочнике по названию (без учёта регистра и крайних
/// пробелов). Возвращает `null`, если вид не найден (запись по «свободному»/
/// легаси-типу вне справочника).
///
/// АРХИВНЫЙ вид тоже находится: виды больше не удаляют, а архивируют (фаза 0
/// «Ибн Сина»), и старые результаты обязаны по-прежнему показывать единицу,
/// норму и флаг. Раньше удалённый вид не находился — и флаг у всех его
/// результатов молча пропадал. Если в справочнике есть и действующий, и
/// архивный вид с тем же названием, берётся действующий — ровно то, что
/// нашлось бы раньше, когда старый вид удаляли.
AnalysisType? findAnalysisType(List<AnalysisType> types, String? name) {
  final needle = name?.trim().toLowerCase() ?? '';
  if (needle.isEmpty) return null;
  AnalysisType? archived;
  for (final t in types) {
    if (t.name.trim().toLowerCase() != needle) continue;
    if (!t.archived) return t;
    archived ??= t;
  }
  return archived;
}

/// Названия видов для выпадашки «Вид анализа» в правке СУЩЕСТВУЮЩЕЙ записи.
///
/// Берутся все виды, кроме архивных (отключённые остаются: запись могла быть
/// внесена по виду, который потом отключили, и правка не должна его
/// терять), плюс текущее значение записи, если его нет в списке. Повторы
/// убираются.
///
/// Раньше список строился из ВСЕХ видов. После архива видов (фаза 0
/// «Ибн Сина») это стало дефектом: архивный вид снова предлагался к выбору,
/// а после «старый АЛТ в архив, завёл новый АЛТ» название шло в список
/// дважды — DropdownButtonFormField с двумя одинаковыми значениями падает
/// проверкой в отладочной сборке, а в рабочей показывает два «АЛТ».
/// Архивный вид, на который уже ссылается запись, остаётся выбранным — его
/// добавляет [current].
///
/// [fallback] — список по умолчанию, когда справочник пуст (как раньше).
List<String> editableAnalysisTypeNames(
  List<AnalysisType> all,
  String? current, {
  List<String> fallback = const <String>[],
}) {
  final names = <String>[];
  final seen = <String>{};
  void add(String n) {
    if (seen.add(n)) names.add(n);
  }

  if (all.isNotEmpty) {
    for (final t in all) {
      if (!t.archived) add(t.name);
    }
  } else {
    fallback.forEach(add);
  }
  if (current != null) add(current);
  return names;
}

/// Разбирает строковый результат в число (запятая = десятичный разделитель).
/// `null`, если результат пуст или не число.
num? parseResultNum(String? result) {
  final t = result?.trim().replaceAll(',', '.');
  if (t == null || t.isEmpty) return null;
  return num.tryParse(t);
}

/// Флаг отклонения количественного результата: «норма» / «выше нормы» /
/// «ниже нормы». Пусто, если вид не количественный, не найден, результат не
/// число или референс не задан.
String resultFlag(String? result, AnalysisType? type) {
  if (type == null || !type.isQuantitative) return '';
  final value = parseResultNum(result);
  if (value == null) return '';
  return classify(value, type.refLow, type.refHigh);
}

/// Результат вместе с единицей измерения для отображения: «42 Ед/л».
/// Единица добавляется только для количественного вида. Пустой результат → ''.
String resultWithUnit(String? result, AnalysisType? type) {
  final r = result?.trim() ?? '';
  if (r.isEmpty) return '';
  final unit = _unitOf(type);
  return unit.isEmpty ? r : '$r $unit';
}

/// Референсный диапазон для отображения: «10–40 Ед/л», «≥ 10», «≤ 40» или ''.
/// Только для количественного вида с заданными границами.
String referenceRange(AnalysisType? type) {
  if (type == null || !type.isQuantitative) return '';
  final low = type.refLow;
  final high = type.refHigh;
  final unit = _unitOf(type);
  String core;
  if (low != null && high != null) {
    core = '${_fmtNum(low)}–${_fmtNum(high)}';
  } else if (low != null) {
    core = '≥ ${_fmtNum(low)}';
  } else if (high != null) {
    core = '≤ ${_fmtNum(high)}';
  } else {
    return '';
  }
  return unit.isEmpty ? core : '$core $unit';
}

String _unitOf(AnalysisType? type) =>
    (type != null && type.isQuantitative) ? (type.unit ?? '').trim() : '';

/// Число без «.0» у целых значений (40.0 → «40», 3.5 → «3.5»).
String _fmtNum(num n) =>
    n == n.roundToDouble() ? n.toInt().toString() : n.toString();
