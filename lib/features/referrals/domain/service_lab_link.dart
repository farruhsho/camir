/// Связь услуги прайса с видами анализов (фаза 3 «Ибн Сина», контракт P1).
///
/// По `services.analysis_type_ids` регистрация в клинике с «Лабораторным
/// процессом» создаёт назначения в лабораторию — по одному на вид. Здесь —
/// чистые функции для «Направлений и услуг»: что предлагать в выборе, как
/// назвать связанные виды на строке услуги и что сказать, если связи нет.
library;

import '../../analysis_types/domain/analysis_type.dart';
import '../../payments/domain/service_item.dart';

/// Пометка услуги-анализа без связи — одна на экран, диалог и тесты.
const String kServiceNoLabLinkNote =
    'не связана с видами анализов — назначения в лабораторию не создаются';

/// Сколько видов анализов можно связать с одной услугой — ровно предел
/// правил (`serviceFieldsOk`: `analysis_type_ids.size() <= 20`).
///
/// ЗАЧЕМ ЗДЕСЬ. Окно выбора пропускало больше, и 21-й вид сохранялся
/// отказом правил: «Недостаточно прав для этого действия» читалось как
/// ошибка роли, а не «не больше 20 видов» (найдено проверкой интеграции
/// фазы 3). Сверяет тест `lab3_orders_test.dart` с текстом правил.
const int kServiceAnalysisTypesMax = 20;

/// Отметить ещё один вид нельзя: уже [kServiceAnalysisTypesMax].
bool serviceAnalysisTypesFull(List<String> ids) =>
    ids.length >= kServiceAnalysisTypesMax;

/// Виды для выбора: только включённые и не в архиве ([AnalysisType.pickable]),
/// по названию; [query] — подстрока названия или кода бланка без учёта
/// регистра и «ё/е». Пустой запрос — все.
List<AnalysisType> pickerAnalysisTypes(
  Iterable<AnalysisType> all,
  String query,
) {
  String norm(String v) => v.toLowerCase().replaceAll('ё', 'е').trim();
  final q = norm(query);
  final list = <AnalysisType>[
    for (final t in all)
      if (t.pickable &&
          (q.isEmpty ||
              norm(t.name).contains(q) ||
              norm(t.code ?? '').contains(q)))
        t,
  ]..sort((a, b) => norm(a.name).compareTo(norm(b.name)));
  return list;
}

/// Как назвать связанный вид [id] на строке услуги: название; архивный —
/// с пометкой; отсутствующий в справочнике — словами, а не голым id.
String linkedTypeLabel(String id, Map<String, AnalysisType> byId) {
  final t = byId[id];
  if (t == null) return 'вид не найден в справочнике';
  final name = t.name.trim().isEmpty ? 'без названия' : t.name.trim();
  if (t.archived) return '$name (в архиве)';
  if (!t.active) return '$name (выключен)';
  return name;
}

/// Строка «Анализы: …» под услугой в клинике с «Лабораторным процессом».
///
/// `null` — сказать нечего: у услуги нет связей и она не анализ
/// (консультация, процедура — лаборатории не касаются).
String? serviceLabLinkLine(ServiceItem s, Map<String, AnalysisType> byId) {
  if (s.analysisTypeIds.isEmpty) {
    if (s.kind == kServiceKindAnalysis) return kServiceNoLabLinkNote;
    return null;
  }
  final names = [for (final id in s.analysisTypeIds) linkedTypeLabel(id, byId)];
  return 'Анализы: ${names.join(', ')}';
}

/// Связь «требует внимания»: услуга-анализ без связи или связанный вид,
/// которого нет в справочнике, в архиве или выключен.
bool serviceLabLinkNeedsAttention(
  ServiceItem s,
  Map<String, AnalysisType> byId,
) {
  if (s.analysisTypeIds.isEmpty) return s.kind == kServiceKindAnalysis;
  return s.analysisTypeIds.any((id) {
    final t = byId[id];
    return t == null || !t.pickable;
  });
}
