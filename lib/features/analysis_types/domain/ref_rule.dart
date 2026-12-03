import '../../patients/domain/patient.dart' show kSexFemale, kSexMale;

/// Флаг отклонения результата от нормы.
///
/// КЛЮЧЕВОЕ: флаг ХРАНИТСЯ в документе результата на момент выпуска, а не
/// вычисляется каждый раз от текущего справочника. Раньше «норма/выше/ниже»
/// пересчитывалась на лету, поэтому правка референсных границ переписывала
/// трактовку ВСЕХ ранее выданных заключений — задним числом и незаметно. Это
/// одновременно клинический, юридический и доказательственный риск.
const String kFlagNormal = 'normal';
const String kFlagLow = 'low';
const String kFlagHigh = 'high';
const String kFlagCriticalLow = 'critical_low';
const String kFlagCriticalHigh = 'critical_high';

/// Флаг → короткая русская подпись для бланка и списка.
const Map<String, String> kFlagLabels = <String, String>{
  kFlagNormal: 'норма',
  kFlagLow: 'ниже нормы',
  kFlagHigh: 'выше нормы',
  kFlagCriticalLow: 'критически низкий',
  kFlagCriticalHigh: 'критически высокий',
};

/// Предел нормы словами (`ref_text`) — тот же, что проверяют правила.
const int kRefTextMax = 200;

/// Требует ли флаг немедленного внимания (критическое значение).
bool isCriticalFlag(String? flag) =>
    flag == kFlagCriticalLow || flag == kFlagCriticalHigh;

/// Отклонение от нормы (любое, включая критическое).
bool isAbnormalFlag(String? flag) => flag != null && flag != kFlagNormal;

/// Референсное правило: границы нормы для конкретной группы пациентов.
///
/// Одной пары «низ/верх» на весь вид анализа недостаточно: гемоглобин,
/// гематокрит, эритроциты, ферритин, креатинин и СОЭ имеют РАЗНЫЕ нормы у
/// мужчин и женщин, а у детей — ещё и по возрастам. Пока правило было одно,
/// флаг «норма» у половины пациентов был заведомо неверным.
///
/// [sex] `null` — правило подходит любому полу; [ageFrom]/[ageTo] `null` —
/// граница возраста не ограничена. Обе возрастные границы ВКЛЮЧИТЕЛЬНЫ.
///
/// Фаза 2 «Ибн Сина» добавила три НЕОБЯЗАТЕЛЬНЫХ поля ([refText],
/// [lowStrict], [highStrict]). У правил «Цадмир» их нет, и такие правила
/// читаются, считают флаг и печатают диапазон ровно как раньше.
class RefRule {
  const RefRule({
    this.sex,
    this.ageFrom,
    this.ageTo,
    this.low,
    this.high,
    this.criticalLow,
    this.criticalHigh,
    this.refText,
    this.lowStrict = false,
    this.highStrict = false,
  });

  final String? sex;
  final int? ageFrom;
  final int? ageTo;

  /// Границы нормы.
  final num? low;
  final num? high;

  /// Критические границы — значения, при которых лаборатория обязана
  /// немедленно связаться с врачом. Задаются шире нормы.
  final num? criticalLow;
  final num? criticalHigh;

  /// Норма словами — так, как её печатать: «Отсутствует», «До 3-х в п/з для
  /// женщин». Нужна там, где норма не число (моча: кетоны, бактерии), или
  /// где число не передаёт её целиком. `null` — словесной нормы нет.
  final String? refText;

  /// Строгие границы: значение, РАВНОЕ границе, уже вне нормы.
  ///
  /// Без них бланк «Д-димер <285» превращался в «≤ 285», и результат 285
  /// получал «норма», хотя по бумаге он уже выше. `false` (поля нет) —
  /// граница включительная, как у всех правил до фазы 2.
  final bool lowStrict;
  final bool highStrict;

  /// Задан ли нормальный диапазон (хотя бы одна граница НОРМЫ).
  ///
  /// Только он даёт право на флаг «норма» и «выше/ниже нормы». Критическая
  /// граница нормой не является: правило «критически высоко 500» без
  /// диапазона ничего не говорит о том, нормальны ли 300. [classify] такого
  /// различия не делает (без границ нормы отвечает «норма») — поэтому
  /// оценка по утверждённой версии (`lab_values.dart`) и экран утверждения
  /// (`lab_refs_approval.dart`) спрашивают именно этот признак, один на
  /// двоих: иначе экран обещал бы «флага не будет», а бланк печатал «норма».
  bool get hasRange => low != null || high != null;

  /// Задана ли хотя бы одна критическая граница.
  bool get hasCritical => criticalLow != null || criticalHigh != null;

  /// Насколько правило специфично: чем больше заданных условий, тем выше
  /// приоритет при выборе. Правило «женщины 18–45» побеждает правило «женщины»,
  /// а то — правило «для всех».
  int get specificity =>
      (sex != null ? 4 : 0) +
      (ageFrom != null ? 1 : 0) +
      (ageTo != null ? 1 : 0);

  /// Подходит ли правило пациенту. Пол `null` у пациента означает «не указан»:
  /// правила, требующие конкретный пол, ему НЕ подходят — иначе система
  /// молча применила бы мужскую норму к женщине.
  bool matches({String? patientSex, int? age}) {
    if (sex != null && sex != patientSex) return false;
    if (ageFrom != null && (age == null || age < ageFrom!)) return false;
    if (ageTo != null && (age == null || age > ageTo!)) return false;
    return true;
  }

  /// Флаг для значения [v] по этому правилу.
  ///
  /// Критические границы проверяются ПЕРВЫМИ: значение может быть одновременно
  /// «выше нормы» и «критически высоким», и врачу важно второе.
  ///
  /// Строгая граница ([lowStrict]/[highStrict]) относит САМО значение
  /// границы к отклонению: pH «больше 4 и меньше 7» — 4,0 уже ниже нормы.
  String classify(num v) {
    if (criticalLow != null && v <= criticalLow!) return kFlagCriticalLow;
    if (criticalHigh != null && v >= criticalHigh!) return kFlagCriticalHigh;
    if (low != null && (lowStrict ? v <= low! : v < low!)) return kFlagLow;
    if (high != null && (highStrict ? v >= high! : v > high!)) {
      return kFlagHigh;
    }
    return kFlagNormal;
  }

  /// Флаг, который это правило ВПРАВЕ дать значению [v], или `null` —
  /// «не оценивается».
  ///
  /// У правила с границей нормы — ровно [classify] (все нормы «Цадмир» в
  /// коде и в справочнике такие, их флаги не меняются). Без границ нормы —
  /// только критический флаг за критической границей: [classify] на «критически
  /// высоко 1000» ответил бы «норма» любому АЛТ ниже тысячи, и запись,
  /// экран и номерной бланк говорили бы «норма» без всякой нормы. Это путь
  /// клиник без «Лабораторного процесса» (`AnalysisValue.measure`); путь по
  /// утверждённой версии решает то же самое в `lab_values.dart`.
  String? evaluate(num v) {
    final flag = classify(v);
    if (hasRange) return flag;
    return isCriticalFlag(flag) ? flag : null;
  }

  /// Диапазон нормы строкой: «12.0–16.0», «≥ 12.0», «≤ 16.0» либо пусто.
  ///
  /// Для правил без строгих границ — ровно прежний вид: эту строку хранят
  /// результаты «Цадмир», и APRI берёт из неё верхнюю границу АСТ
  /// (`fibrosis_index.dart`). Строгая граница печатается знаком «<»/«>», а
  /// не «≤»/«≥»: иначе «<285» с бланка читалось бы как «до 285 включительно».
  String get rangeLabel {
    String n(num v) {
      final s = v.toString();
      return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
    }

    if (low != null && high != null) {
      if (!lowStrict && !highStrict) return '${n(low!)}–${n(high!)}';
      return '${lowStrict ? '>' : '≥'} ${n(low!)} и '
          '${highStrict ? '<' : '≤'} ${n(high!)}';
    }
    if (low != null) return '${lowStrict ? '>' : '≥'} ${n(low!)}';
    if (high != null) return '${highStrict ? '<' : '≤'} ${n(high!)}';
    return '';
  }

  /// Норма для показа и печати: словесная [refText], если задана, иначе
  /// числовой [rangeLabel]. Пусто — нормы у правила нет вовсе.
  String get displayLabel {
    final t = refText?.trim() ?? '';
    return t.isNotEmpty ? t : rangeLabel;
  }

  /// Кому адресовано правило — для редактора справочника: «Ж, 18–45 лет».
  String get audienceLabel {
    final parts = <String>[];
    if (sex == kSexMale) parts.add('М');
    if (sex == kSexFemale) parts.add('Ж');
    if (ageFrom != null && ageTo != null) {
      parts.add('$ageFrom–$ageTo лет');
    } else if (ageFrom != null) {
      parts.add('от $ageFrom лет');
    } else if (ageTo != null) {
      parts.add('до $ageTo лет');
    }
    return parts.isEmpty ? 'для всех' : parts.join(', ');
  }

  factory RefRule.fromMap(Map<String, dynamic> m) {
    num? readNum(dynamic v) {
      if (v is num) return v;
      if (v is String) return num.tryParse(v.trim().replaceAll(',', '.'));
      return null;
    }

    int? readInt(dynamic v) => readNum(v)?.toInt();

    String? sex(dynamic v) {
      final s = v?.toString().trim().toLowerCase();
      if (s == kSexMale || s == kSexFemale) return s;
      return null;
    }

    String? text(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return RefRule(
      sex: sex(m['sex']),
      ageFrom: readInt(m['age_from']),
      ageTo: readInt(m['age_to']),
      low: readNum(m['low']),
      high: readNum(m['high']),
      criticalLow: readNum(m['critical_low']),
      criticalHigh: readNum(m['critical_high']),
      refText: text(m['ref_text']),
      // Только явное `true`: у правил до фазы 2 поля нет — граница
      // включительная, как и считалась всегда.
      lowStrict: m['low_strict'] == true,
      highStrict: m['high_strict'] == true,
    );
  }

  /// Новые ключи пишутся, только когда заданы: правило «Цадмир», открытое и
  /// сохранённое в редакторе, ложится в документ той же формой, что и было.
  Map<String, dynamic> toMap() => <String, dynamic>{
    if (sex != null) 'sex': sex,
    if (ageFrom != null) 'age_from': ageFrom,
    if (ageTo != null) 'age_to': ageTo,
    if (low != null) 'low': low,
    if (high != null) 'high': high,
    if (criticalLow != null) 'critical_low': criticalLow,
    if (criticalHigh != null) 'critical_high': criticalHigh,
    if (refText != null && refText!.trim().isNotEmpty)
      'ref_text': refText!.trim(),
    if (lowStrict) 'low_strict': true,
    if (highStrict) 'high_strict': true,
  };
}

/// Выбирает подходящее правило из набора: самое СПЕЦИФИЧНОЕ из подходящих.
///
/// `null`, если ни одно правило не подходит (например, у пациента не указан
/// пол, а все правила заданы по полу) — тогда результат сохраняется БЕЗ флага.
/// Это честнее, чем подставить чужую норму: пустой флаг видно, неверный — нет.
RefRule? pickRefRule(List<RefRule> rules, {String? patientSex, int? age}) {
  RefRule? best;
  for (final r in rules) {
    if (!r.matches(patientSex: patientSex, age: age)) continue;
    if (best == null || r.specificity > best.specificity) best = r;
  }
  return best;
}
