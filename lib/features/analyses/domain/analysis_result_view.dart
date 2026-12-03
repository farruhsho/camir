import '../../analysis_types/domain/analysis_type.dart';
import 'analysis_record.dart';
import 'analysis_value.dart';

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

/// Вид анализа ЗАПИСИ: по id справочника, если запись его знает, иначе по
/// названию — как раньше.
///
/// Запись, внесённая до появления `analysis_type_id`, ищет вид только по
/// названию ([findAnalysisType]) — её поведение не меняется. Новая запись
/// находит свой вид и после переименования: раньше переименование молча
/// отрывало от старых результатов единицу, норму и флаг. Если вида с таким
/// id в справочнике нет (не загрузился), — запасной поиск по названию.
AnalysisType? findAnalysisTypeFor(
  List<AnalysisType> types,
  AnalysisRecord record,
) {
  final id = record.analysisTypeId;
  if (id != null && id.isNotEmpty) {
    for (final t in types) {
      if (t.id == id) return t;
    }
  }
  return findAnalysisType(types, record.analysisType);
}

/// Показ ОДИНОЧНОГО результата (не панели): строка значения, норма,
/// заключение и — если заключения нет по причине — эта причина словами.
class SingleResultView {
  const SingleResultView({
    required this.text,
    required this.reference,
    required this.flag,
    this.note,
  });

  /// Значение с единицей; '' — результата нет.
  final String text;

  /// Норма для показа и печати; '' — показывать нечего.
  final String reference;

  /// Заключение по норме («выше нормы», «норма», «вне нормы»); '' — нет.
  final String flag;

  /// Почему заключения нет («нормы не утверждены», «пол не указан»).
  final String? note;
}

/// Слова, которые показываются у результата без утверждённых норм —
/// на экране ввода, в просмотре, в журнале и на черновой печати.
const String kNormsNotApprovedText = 'референсные значения не утверждены';

/// Записаны ли нормы этой записи БЕЗ утверждённой версии — одно правило для
/// экрана, журнала (PDF, Excel) и печати.
///
/// Либо запись внесена по шаблону лаборатории без утверждённых норм
/// (`template_version: null`, даже если модуль потом выключили), либо это
/// клиника с «Лабораторным процессом», а у записи версии нет вовсе (ключа
/// нет: внесена до включения модуля, старым клиентом или в первые секунды
/// входа, пока документ клиники не пришёл). Первая версия проверяла второй
/// случай только на печати: бланк выходил черновиком, а журнал и карточка
/// показывали флаги, поставленные по черновым нормам справочника.
bool analysisNormsUnapproved(AnalysisRecord r, {required bool labWorkflow}) =>
    r.normsNotApproved || (labWorkflow && r.templateVersion == null);

/// Запись для ПОКАЗА: при [analysisNormsUnapproved] — без норм, флагов и
/// верхней границы (APRI) у значений, сколько бы их ни было записано.
/// Иначе — та же запись.
///
/// У записей «Цадмир» (клиника без модуля, ключа версии нет) ничего не
/// меняется — флаги из справочника, как раньше.
AnalysisRecord withoutUnapprovedNorms(
  AnalysisRecord r, {
  required bool labWorkflow,
}) {
  if (!analysisNormsUnapproved(r, labWorkflow: labWorkflow)) return r;
  AnalysisValue bare(AnalysisValue v) => AnalysisValue(
    code: v.code,
    name: v.name,
    value: v.value,
    text: v.text,
    unit: v.unit,
    qualifier: v.qualifier,
  );
  final rv = r.resultValue;
  return r.copyWith(
    results: [for (final v in r.results) bare(v)],
    resultValue: rv == null ? null : bare(rv),
  );
}

/// Одиночный результат для показа.
///
/// * Есть снимок ([AnalysisRecord.resultValue], клиника с «Лабораторным
///   процессом»): единица, норма и заключение — из снимка, сделанного по
///   УТВЕРЖДЁННОЙ версии норм в момент ввода. Справочник не читается: правка
///   нормы потом не меняет выданное.
/// * [labWorkflow] или запись из такой клиники без снимка: нормы и
///   заключения НЕТ — черновые нормы справочника не применяются никогда.
/// * Иначе (клиника без модуля) — ровно как раньше: единица, норма и флаг
///   по текущему справочнику ([resultWithUnit], [referenceRange],
///   [resultFlag]).
SingleResultView singleResultView(
  AnalysisRecord record,
  AnalysisType? type, {
  required bool labWorkflow,
}) {
  final unapproved = analysisNormsUnapproved(record, labWorkflow: labWorkflow);
  final raw = record.result?.trim() ?? '';
  final snap = unapproved
      ? withoutUnapprovedNorms(record, labWorkflow: labWorkflow).resultValue
      : record.resultValue;
  if (snap != null) {
    return SingleResultView(
      text: raw.isEmpty && !snap.hasValue
          ? ''
          : (snap.hasValue ? snap.display : raw),
      reference: snap.refLabel ?? '',
      flag: snap.flagLabel,
      note: unapproved ? kNormsNotApprovedText : snap.flagNote,
    );
  }
  if (labWorkflow || record.templateTracked) {
    return SingleResultView(
      text: raw,
      reference: '',
      flag: '',
      note: raw.isEmpty
          ? null
          : (record.templateVersion == null
                ? kNormsNotApprovedText
                : 'оценка нормы не сохранена'),
    );
  }
  return SingleResultView(
    text: resultWithUnit(record.result, type),
    reference: referenceRange(type),
    flag: resultFlag(record.result, type),
  );
}

/// Названия видов для выпадашки «Вид анализа» в форме НОВОЙ записи.
///
/// Справочник пуст — у клиники без «Лабораторного процесса» стандартный
/// гепатологический список [kAnalysisTypes], как раньше. В клинике с модулем
/// — ПУСТО: экран говорит «справочник анализов не заполнен». Чужой список
/// подсунул бы лаборатории «ПЦР ВГД» с нормами из кода, которых она не
/// утверждала. Текущее значение [current] всегда в списке: выпадашка без
/// своего значения падает.
List<String> entryAnalysisTypeNames(
  List<AnalysisType> active,
  String? current, {
  required bool labWorkflow,
}) {
  final names = active.isNotEmpty
      ? active.map((t) => t.name).toList()
      : (labWorkflow ? <String>[] : List<String>.from(kAnalysisTypes));
  if (current != null && !names.contains(current)) names.add(current);
  return names;
}

/// Слова для пустого справочника в клинике с «Лабораторным процессом».
const String kLabCatalogEmptyText =
    'Справочник анализов не заполнен — заполните его в «Справочнике '
    'анализов». Стандартный список с нормами из программы в лаборатории не '
    'применяется: нормы действуют только после утверждения.';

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
