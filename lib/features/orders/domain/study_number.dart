/// Номер исследования лаборатории (фаза 3 «Ибн Сина», PLAN §2.5, контракт P2).
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ НОМЕР. Бумажный бланк лаборатории — «Коагулограмма № ___»:
/// у каждого анализа свой номер, по нему лаборант находит пробирку, а
/// пациент — свой бланк. Код пробирки (id назначения) для этого не годится:
/// он длинный и случайный, вслух и от руки его не продиктовать. Номер
/// присваивается ОДИН раз — в момент взятия материала, транзакцией по
/// счётчику `counters/<клиника>__lab-<ГГГГ>` (тот же приём, что MRN, талоны и
/// номера бланков), и после этого не меняется никогда.
///
/// Хранится числами (`study_no`, `study_year`), а строкой только
/// показывается: формат показа может поменяться, а поиск по номеру — нет.
library;

import '../../../core/auth/clinic_types.dart' show clinicToday;

/// Префикс номера, когда у клиники нет короткого кода в настройках.
///
/// НЕ id клиники: id — служебный ключ базы, на бланке и этикетке он читался
/// бы как часть номера, а у «Цадмир (основная)» это ещё и слово `default`.
/// «ЛАБ» честно говорит «номер лаборатории», не выдумывая клинике код.
const String kStudyNoFallbackPrefix = 'ЛАБ';

/// Короткий код клиники — тот же шаблон, что проверяют правила
/// `clinic_settings` (`^[A-Z0-9]{2,6}$`). Значение, которое ему не
/// соответствует (записано в обход формы), на бланк не попадает.
final RegExp kClinicShortCodePattern = RegExp(r'^[A-Z0-9]{2,6}$');

/// Короткий код [shortCode], если он годится для печати, иначе `null`.
String? usableShortCode(String? shortCode) {
  final c = shortCode?.trim();
  if (c == null || !kClinicShortCodePattern.hasMatch(c)) return null;
  return c;
}

/// Номер исследования для показа и печати: `IBS-26-000123`.
///
/// Год — двумя цифрами: счётчик обнуляется каждый год, и без года номера
/// повторялись бы (как у номера бланка `ГГГГ-NNNNNN`). Порядковый — шесть
/// цифр: тысяча исследований в день не переполнит формат за год.
String formatStudyNo(String? shortCode, int year, int seq) {
  final code = usableShortCode(shortCode) ?? kStudyNoFallbackPrefix;
  final yy = (year % 100).toString().padLeft(2, '0');
  return '$code-$yy-${seq.toString().padLeft(6, '0')}';
}

/// Номер исследования для журнала действий.
///
/// Короткий код клиники известен ([settingsKnown]) — ровно как на этикетке
/// и бланке ([formatStudyNo]). Настройки ещё не прочитаны — только общая
/// часть «ГГ-NNNNNN», которая входит в напечатанный номер при любом коде.
/// Раньше журнал писал `formatStudyNo(null, …)` — «ЛАБ-26-000123» у
/// клиники с кодом IBS, номер, не напечатанный нигде, и поиск журнала по
/// номеру с пробирки не находил ничего (интеграция фазы 3).
String studyNoForAudit(
  int year,
  int seq, {
  required bool settingsKnown,
  String? shortCode,
}) {
  final full = formatStudyNo(shortCode, year, seq);
  if (settingsKnown) return full;
  return full.substring(full.indexOf('-') + 1);
}

/// Документ счётчика номеров исследований клиники [clinicId] за [year].
///
/// Отдельный счётчик, а не номер бланка (`__docs-ГГГГ`): номер исследования
/// присваивается при взятии материала, бланк — при выдаче утверждённого
/// результата, и у части исследований бланка не будет вовсе (отменено,
/// материал непригоден). Общий счётчик дал бы дыры в номерах бланков.
String labCounterDocId(String clinicId, int year) => '${clinicId}__lab-$year';

/// Год номера исследования — по Бишкеку ([clinicToday]), как день приёма и
/// назначения. Пояс устройства не участвует: компьютер с поясом UTC в
/// новогоднюю ночь иначе выдал бы январскому исследованию номер прошлого
/// года.
int studyYearFor([DateTime? now]) => clinicToday(now).year;

/// Что ищут по номеру исследования: год и порядковый номер.
class StudyNoQuery {
  const StudyNoQuery({
    required this.year,
    required this.seq,
    required this.yearAssumed,
  });

  final int year;
  final int seq;

  /// Год в запросе не был указан — взят текущий. Экран обязан это сказать:
  /// исследование прошлого года с тем же порядковым номером так не найдётся.
  final bool yearAssumed;
}

/// Разбирает введённый номер исследования.
///
/// Принимает то, что печатается на этикетке и бланке (`IBS-26-000123`,
/// `ЛАБ-26-123`), без кода (`26-123`, `2026-123`) и голый порядковый номер
/// (`123` — тогда год текущий, и [StudyNoQuery.yearAssumed]). Код клиники
/// при поиске не сверяется: искать всё равно можно только в своей клинике,
/// а код мог смениться после печати. `null` — это не номер исследования.
StudyNoQuery? parseStudyNoQuery(String raw, {required int currentYear}) {
  final v = raw.trim().toUpperCase();
  if (v.isEmpty) return null;
  final full = RegExp(
    r'^(?:[A-ZА-ЯЁ0-9]{2,6}[-\s])?(\d{2}|\d{4})[-\s/](\d{1,9})$',
  ).firstMatch(v);
  if (full != null) {
    final y = int.parse(full.group(1)!);
    final seq = int.parse(full.group(2)!);
    if (seq <= 0) return null;
    return StudyNoQuery(
      year: y < 100 ? 2000 + y : y,
      seq: seq,
      yearAssumed: false,
    );
  }
  final bare = RegExp(r'^№?\s*(\d{1,9})$').firstMatch(v);
  if (bare != null) {
    final seq = int.parse(bare.group(1)!);
    if (seq <= 0) return null;
    return StudyNoQuery(year: currentYear, seq: seq, yearAssumed: true);
  }
  return null;
}
