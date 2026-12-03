import 'package:intl/intl.dart';

import '../domain/ledger_operation.dart';

/// Движок бухгалтерских отчётов «Финансов» (PLAN.md §5): таблица с
/// колонками, поиском, сортировкой, группировкой, итогами и расшифровкой.
///
/// ЗАЧЕМ ОДИН ДВИЖОК. Пятнадцать отчётов, каждый со своей таблицей, — это
/// пятнадцать мест, где «итого» считается по-своему. Так уже было в
/// кассе: средний чек считался тремя формулами, и сверить экран с выгрузкой
/// было нельзя. Здесь итог, подытог группы, экран, Excel и PDF строятся из
/// ОДНОЙ [ReportTable]: что видно на экране (с поиском, фильтрами,
/// сортировкой и группировкой), то и уходит в файл, с теми же суммами.
///
/// Чистый Dart: без виджетов и Firestore — проверяется тестами.

// ─────────────────────────────────────────────────────────────────────────────
// Колонки и значения
// ─────────────────────────────────────────────────────────────────────────────

/// Тип значения колонки.
enum ReportValueType {
  /// Деньги, сом. Значение — `num`.
  money,

  /// Количество. Значение — `num` (обычно `int`).
  number,

  /// Проценты (12.5 = «12,5 %»). Значение — `num`.
  percent,

  /// День. Значение — строка ISO `YYYY-MM-DD`.
  date,

  /// Текст. Значение — `String` или [ReportText] (подпись + ключ сортировки).
  text,
}

enum ReportAlign { start, center, end }

/// Колонка отчёта.
class ReportColumn {
  const ReportColumn(
    this.key,
    this.label, {
    this.type = ReportValueType.text,
    this.align,
    this.sortable = true,
    this.summable = false,
    this.groupable = false,
    this.groupOnly = false,
    this.signed = false,
    this.primary = false,
    this.width,
    this.unknownBlanksTotal = false,
    this.blankTotalIfNoneApply = false,
  }) : assert(!groupOnly || (groupable && !summable));

  final String key;

  /// Заголовок. У денег — с единицей: «Поступило, сом».
  final String label;
  final ReportValueType type;
  final ReportAlign? align;
  final bool sortable;

  /// Входит ли колонка в итог и подытоги. Остатки на начало и конец,
  /// средние и доли — НЕ суммируются: сумма остатков по сменам — не
  /// остаток, и такая цифра в итоговой строке была бы враньём.
  final bool summable;

  /// Можно ли сгруппировать по колонке.
  final bool groupable;

  /// Колонка только для группировки: в таблице, карточках и выгрузке её нет,
  /// её значение — подпись группы. «Неделя», «Месяц», «День недели» у
  /// отчёта по дням: отдельной графой рядом с датой они бы только
  /// загромождали таблицу, а сгруппировать дни по неделям бухгалтеру нужно.
  final bool groupOnly;

  /// Деньги со знаком («+1 200», «−300»): расхождения, корректировки, сальдо.
  final bool signed;

  /// Главная подпись строки — заголовок карточки на телефоне.
  final bool primary;

  /// Относительная ширина (экран, PDF, Excel). `null` — по типу.
  final double? width;

  /// Строка с неизвестным значением делает итог колонки неизвестным («—»),
  /// а не «не менее суммы известных».
  ///
  /// ЗАЧЕМ. Правило «неизвестное — итог не менее» верно для сумм, которые
  /// не бывают отрицательными: недостающая строка может только прибавить.
  /// Вклад услуги (отчёт 15) бывает и убытком, процент врачам — минусом
  /// (возврат), и неизвестная строка могла бы итог как поднять, так и
  /// опустить: «не менее» было бы неправдой.
  final bool unknownBlanksTotal;

  /// Ни к одной строке итога графа не применима — итог печатается пустым,
  /// как и её ячейки, а не «0».
  ///
  /// ЗАЧЕМ. Сумма по пустому списку — ноль, и в отчётах 1–14 он честен: у
  /// возврата нет «Прихода», и прихода у группы одних возвратов
  /// действительно 0. У отчёта 15 иначе: у остатков («Возвраты без
  /// разбивки», «Не разложено по прайсу») вклад, расходники и процент не
  /// посчитаны, а не равны нулю. Подытог группы ABC «—» и итог поиска «без
  /// разбивки» печатали «Вклад 0» рядом с «Чистая выручка −1 000» — на
  /// экране, в Excel и PDF. Само число итога не меняется (для сводки и
  /// графиков сумма по нулю услуг — 0, и это сказано словами там же).
  final bool blankTotalIfNoneApply;

  bool get isNumeric =>
      type == ReportValueType.money ||
      type == ReportValueType.number ||
      type == ReportValueType.percent;

  ReportAlign get effectiveAlign =>
      align ?? (isNumeric ? ReportAlign.end : ReportAlign.start);

  /// Ширина по умолчанию — в «символах» (Excel) и для пропорций (экран, PDF).
  double get effectiveWidth =>
      width ??
      switch (type) {
        ReportValueType.money => 14,
        ReportValueType.number => 9,
        ReportValueType.percent => 9,
        ReportValueType.date => 11,
        ReportValueType.text => primary ? 26 : 16,
      };
}

/// Текст с отдельным ключом сортировки: «01.12 – 07.12» сортируется по дате
/// понедельника, «Смена 03.12.2026 08:00» — по моменту открытия.
class ReportText implements Comparable<ReportText> {
  const ReportText(this.text, {this.sortKey});

  final String text;
  final String? sortKey;

  String get key => sortKey ?? text.toLowerCase();

  @override
  int compareTo(ReportText other) => key.compareTo(other.key);

  @override
  bool operator ==(Object other) =>
      other is ReportText && other.text == text && other.key == key;

  @override
  int get hashCode => Object.hash(text, key);

  @override
  String toString() => text;
}

/// С какой стороны известна величина-граница.
enum ReportBoundKind {
  /// «не менее X»: настоящее значение X или больше.
  atLeast,

  /// «не более X»: настоящее значение X или меньше.
  atMost,
}

/// Значение ячейки, известное только с одной стороны: «не менее 1 360»,
/// «не более 46 190».
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ ТИП. До отчёта 15 «не менее» жило только в ИТОГЕ колонки
/// ([ReportTotals.partial], [ReportData.partialColumns]), а у ячейки было два
/// состояния: число (точно) или `null` («—»). Вклад услуги, у которой у части
/// позиций нормы нет цены, — это не «—» (верхняя граница известна и полезна)
/// и не число (оно было бы завышенным, как в старой «Марже по услугам», где
/// такой вклад печатался точным). Граница — значение САМОЙ ячейки, поэтому
/// её печатают все, кто печатает ячейку: таблица, карточка телефона, Excel,
/// PDF, — и итог колонки знает, что сумма с такой строкой тоже граница.
class ReportBound implements Comparable<ReportBound> {
  const ReportBound.atLeast(this.value, {this.reason})
    : kind = ReportBoundKind.atLeast;
  const ReportBound.atMost(this.value, {this.reason})
    : kind = ReportBoundKind.atMost;

  final num value;
  final ReportBoundKind kind;

  /// Почему граница — словами, ВМЕСТО числа в ячейке («ставка не задана»).
  ///
  /// ЗАЧЕМ. Процент врачам услуги, у которой ни у одной строки ставка не
  /// известна, — это нижняя граница 0: для итога и вклада она верна («не
  /// менее» + известные = «не менее», вклад «не более»). Но в ячейке «не
  /// менее 0» читалось как измеренная цифра, хотя за ней ноль известных
  /// строк — подставленный ноль, против ТЗ §2 («ставка не задана»). Печать
  /// берёт слово, арифметика (итоги, сортировка, графики) — число.
  final String? reason;

  bool get isAtMost => kind == ReportBoundKind.atMost;

  /// «не менее» / «не более».
  String get word =>
      kind == ReportBoundKind.atLeast ? kReportAtLeast : kReportAtMost;

  @override
  int compareTo(ReportBound other) => value.compareTo(other.value);

  @override
  bool operator ==(Object other) =>
      other is ReportBound &&
      other.value == value &&
      other.kind == kind &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(value, kind, reason);

  @override
  String toString() =>
      reason == null ? '$word $value' : '$word $value ($reason)';
}

/// «не менее» — нижняя граница.
const String kReportAtLeast = 'не менее';

/// «не более» — верхняя граница.
const String kReportAtMost = 'не более';

/// Значение неизвестно — и почему, одним-двумя словами: «нет норм», «скрыто
/// правами», «модуль выключен».
///
/// ЗАЧЕМ. «—» говорит «не посчитано», но не почему; причина жила бы только
/// в шапке отчёта, а выгрузка уносит строку отдельно от шапки. Для итогов,
/// сортировки и графиков это то же «неизвестно», что `null`: в сумму не
/// входит и не превращается в ноль.
class ReportUnknown {
  const ReportUnknown(this.word);

  final String word;

  @override
  bool operator ==(Object other) =>
      other is ReportUnknown && other.word == word;

  @override
  int get hashCode => word.hashCode;

  @override
  String toString() => word;
}

/// Числовое значение ячейки — точное число или граница; `null` — числа нет
/// (неизвестно, слово, текст).
num? reportNumericOf(Object? v) =>
    v is num ? v : (v is ReportBound ? v.value : null);

/// Ключевая цифра отчёта над таблицей («Уникальных пациентов: 14»).
class ReportFigure {
  const ReportFigure(
    this.label,
    this.value, {
    this.type = ReportValueType.money,
    this.hint,
    this.signed = false,
    this.partial = false,
    this.atMost = false,
  }) : assert(!(partial && atMost));

  final String label;

  /// `null` — не посчитано (не ноль).
  final num? value;
  final ReportValueType type;
  final String? hint;
  final bool signed;

  /// Счёт по неполным данным — «не менее». Плитка и чип печатают это у
  /// самого числа.
  ///
  /// Раньше оговорка жила только в [hint] («не менее: данные прочитаны не
  /// все»), а подсказка видна лишь при наведении: на телефоне и в чипе
  /// хвоста ряда «Уникальных пациентов 6» выглядело точным числом.
  final bool partial;

  /// Верхняя граница — «не более» («Вклад всех услуг» при неполной
  /// себестоимости). Печатается у самого числа, как и [partial].
  final bool atMost;
}

/// Цифра [f] текстом с оговоркой у самого числа: «не менее 6», «не более
/// 46 190 сом»; не посчитано — «не посчитано», а не ноль.
///
/// Одна функция для чипа над таблицей и для шапки выгрузки: раньше выгрузка
/// печатала цифру по неполным данным без «не менее» (оговорка оставалась
/// только в подсказке), и файл выглядел точнее экрана.
String reportFigureText(ReportFigure f, {bool currency = true}) {
  final v = f.value;
  if (v == null) return 'не посчитано';
  final pre = f.atMost
      ? '$kReportAtMost '
      : (f.partial ? '$kReportAtLeast ' : '');
  return pre +
      switch (f.type) {
        ReportValueType.money => reportMoney(
          v,
          currency: currency,
          signed: f.signed,
        ),
        ReportValueType.percent => '${reportNumber(v)} %',
        _ => reportNumber(v),
      };
}

/// Строка отчёта.
class ReportRow {
  const ReportRow({
    required this.id,
    required this.values,
    this.drill,
    this.details,
    this.voided = false,
    this.voidReason,
    this.marks = const <String>[],
    this.search = '',
  });

  /// Устойчивый идентификатор строки (ключ разреза, id документа).
  final String id;

  /// Значения по ключам колонок. Два разных «пусто»:
  ///  * ключ есть, значение `null` — НЕИЗВЕСТНО (раздел не загрузился, цена
  ///    не указана): «—» на экране, итог колонки — «не менее»;
  ///  * ключа нет — НЕ ПРИМЕНИМО (у возврата нет графы «Приход»): пустая
  ///    ячейка, итог колонки от этого не становится неполным.
  ///
  /// И два «почти известно» (отчёт 15):
  ///  * [ReportUnknown] — неизвестно, со словом почему («нет норм»): для
  ///    итогов и сортировки — как `null`;
  ///  * [ReportBound] — граница «не менее X» / «не более X»: итог колонки
  ///    с такой строкой — тоже граница ([ReportTotals.upper]).
  final Map<String, Object?> values;

  /// Расшифровка строки до операций. `null` — расшифровки нет.
  final Drilldown Function()? drill;

  /// Подробности строки без операций (приём «ждёт оплаты», запись журнала).
  final List<(String, String)> Function()? details;

  /// Погашено: строка видна перечёркнутой, но в итоги и подытоги не входит.
  final bool voided;
  final String? voidReason;

  /// Пометки словами: «старая схема», «без смены (исключение)».
  final List<String> marks;

  /// Дополнительный текст для поиска (комментарий, причина).
  final String search;

  Object? operator [](String key) => values[key];

  /// Применима ли колонка к строке (см. [values]).
  bool applies(String key) => values.containsKey(key);
}

// ─────────────────────────────────────────────────────────────────────────────
// Фильтры
// ─────────────────────────────────────────────────────────────────────────────

class ReportFilterOption {
  const ReportFilterOption(this.value, this.label);

  final String value;
  final String label;
}

/// Фильтр отчёта. Применяется В САМОМ ОТЧЁТЕ (определение получает
/// значения и строит строки уже с ними), а не прячет строки на экране:
/// фильтр «Наличные» у смешанной оплаты берёт только её наличную часть.
class ReportFilter {
  const ReportFilter({
    required this.key,
    required this.label,
    required this.options,
    this.defaultValue,
    this.allLabel = 'Все',
    this.visibleWhen,
  });

  final String key;
  final String label;
  final List<ReportFilterOption> options;

  /// Значение по умолчанию. Задано — фильтр обязательный (выбор разреза),
  /// пункта «Все» нет.
  final String? defaultValue;
  final String allLabel;

  /// Показывать ли фильтр при текущих значениях (фильтр «Способ» нужен
  /// только в разрезе «По дням»). `null` — всегда.
  final bool Function(Map<String, String?> values)? visibleWhen;

  bool get isChoice => defaultValue != null;

  bool visible(Map<String, String?> values) =>
      visibleWhen == null || visibleWhen!(values);

  /// Действующее значение: выбранное, если оно есть среди вариантов, иначе
  /// значение по умолчанию. Вариант мог исчезнуть при смене периода
  /// (кассир, который в новом периоде не работал), — тогда фильтр
  /// сбрасывается, а не молча отсекает всё.
  String? valueOf(Map<String, String?> values) {
    final v = values[key];
    if (v != null && options.any((o) => o.value == v)) return v;
    return defaultValue;
  }

  String labelOf(String? value) {
    if (value == null) return allLabel;
    for (final o in options) {
      if (o.value == value) return o.label;
    }
    return value;
  }
}

/// Действующие значения всех фильтров отчёта.
Map<String, String?> effectiveFilterValues(
  List<ReportFilter> filters,
  Map<String, String?> raw,
) => <String, String?>{for (final f in filters) f.key: f.valueOf(raw)};

// ─────────────────────────────────────────────────────────────────────────────
// Данные отчёта
// ─────────────────────────────────────────────────────────────────────────────

/// Результат построения отчёта: колонки, строки и правда о полноте.
class ReportData {
  const ReportData({
    required this.columns,
    required this.rows,
    this.warnings = const <String>[],
    this.notes = const <String>[],
    this.summary = const <ReportFigure>[],
    this.unavailable,
    this.failedSections = const <String>[],
    this.emptyText = 'За период строк нет',
    this.partialColumns = const <String>{},
    this.upperColumns = const <String, String>{},
    this.sortPresets = const <ReportSortPreset>[],
  });

  /// Отчёт показать нельзя в принципе (модуль выключен, нет права) — текст.
  const ReportData.unavailable(String message)
    : columns = const <ReportColumn>[],
      rows = const <ReportRow>[],
      warnings = const <String>[],
      notes = const <String>[],
      summary = const <ReportFigure>[],
      unavailable = message,
      failedSections = const <String>[],
      emptyText = '',
      partialColumns = const <String>{},
      upperColumns = const <String, String>{},
      sortPresets = const <ReportSortPreset>[];

  final List<ReportColumn> columns;
  final List<ReportRow> rows;

  /// Неполнота словами: что не загрузилось или загружено не всё. Едет в
  /// выгрузку вместе с цифрами.
  final List<String> warnings;

  /// Пояснения без неполноты: что как считается.
  final List<String> notes;

  /// Ключевые цифры над таблицей.
  final List<ReportFigure> summary;

  final String? unavailable;

  /// Подписи разделов, которые не загрузились: пустая таблица при них — не
  /// «операций не было».
  final List<String> failedSections;

  /// Что сказать о пустой таблице при ПОЛНЫХ данных.
  final String emptyText;

  /// Колонки, чей раздел прочитан не весь: их итог и подытоги — «не менее»,
  /// даже если у каждой показанной строки значение нашлось.
  ///
  /// ЗАЧЕМ. Итог помечался неполным только по «—» в строках. При усечённых
  /// платежах «Итого» «Поступило» печаталось точным, если каждый день
  /// случайно содержал платёж, а один день из одного возврата переключал
  /// его в «не менее»; плитка над таблицей при этом всегда говорила «не
  /// менее». Выгрузка уносила «точный» итог из неполных данных.
  final Set<String> partialColumns;

  /// Колонки, чей итог — «не более» по причине ВНЕ строк: колонка → причина
  /// словами (едет в пометку итога выгрузки).
  ///
  /// ЗАЧЕМ. Отчёт 15: частичный возврат не разложен по услугам («Возвраты
  /// без разбивки»), вклада у этой строки нет — и итог вклада печатался
  /// точным, хотя возврат уменьшает вклад какой-то из услуг. «Итого» вклада
  /// выходило больше «Итого» чистой выручки, а главная цифра, плитка
  /// маржинальности и Excel («данные полные») выдавали завышенный вклад за
  /// точный.
  final Map<String, String> upperColumns;

  /// Порядки строк, названные словами («Растут сильнее всего»): в меню
  /// «Порядок» — первыми, до «колонка ↑/↓».
  final List<ReportSortPreset> sortPresets;

  bool get isUnavailable => unavailable != null;

  /// Названный порядок, совпадающий с выбранным в [view]; `null` — нет.
  ReportSortPreset? sortPresetOf(ReportViewState view) {
    for (final p in sortPresets) {
      if (p.key == view.sortKey && p.ascending == view.ascending) return p;
    }
    return null;
  }

  ReportColumn? column(String key) {
    for (final c in columns) {
      if (c.key == key) return c;
    }
    return null;
  }
}

/// Порядок строк, названный словами: «Растут сильнее всего» — это
/// «изменение начисленного по убыванию».
///
/// ЗАЧЕМ. Меню «Порядок» предлагало только «колонка ↑/↓»: чтобы увидеть
/// падающие услуги, бухгалтеру надо было догадаться, что это «Изм.
/// начисленного, сом ↑». Названный порядок — тот же ключ сортировки, но
/// словами задачи, и в выгрузку уходит его имя.
class ReportSortPreset {
  const ReportSortPreset(this.label, this.key, {this.ascending = false});

  final String label;

  /// Колонка сортировки.
  final String key;
  final bool ascending;
}

// ─────────────────────────────────────────────────────────────────────────────
// Вид: поиск, сортировка, группировка
// ─────────────────────────────────────────────────────────────────────────────

/// Что пользователь сделал с таблицей: поиск, сортировка, группировка,
/// фильтры. Одно и то же состояние строит экран и выгрузку.
class ReportViewState {
  const ReportViewState({
    this.query = '',
    this.sortKey,
    this.ascending = true,
    this.groupKey,
    this.filters = const <String, String?>{},
  });

  final String query;
  final String? sortKey;
  final bool ascending;
  final String? groupKey;
  final Map<String, String?> filters;

  ReportViewState copyWith({
    String? query,
    String? Function()? sortKey,
    bool? ascending,
    String? Function()? groupKey,
    Map<String, String?>? filters,
  }) => ReportViewState(
    query: query ?? this.query,
    sortKey: sortKey != null ? sortKey() : this.sortKey,
    ascending: ascending ?? this.ascending,
    groupKey: groupKey != null ? groupKey() : this.groupKey,
    filters: filters ?? this.filters,
  );

  /// Нажатие на заголовок колонки: первый раз — по возрастанию (у денег —
  /// по убыванию: крупное сверху), второй — обратный порядок.
  ReportViewState toggleSort(ReportColumn c) {
    if (sortKey == c.key) return copyWith(ascending: !ascending);
    return copyWith(sortKey: () => c.key, ascending: !c.isNumeric);
  }
}

/// Итоги по колонкам.
class ReportTotals {
  const ReportTotals({
    required this.values,
    this.partial = const <String>{},
    this.upper = const <String>{},
    this.rowBounds = const <String>{},
    this.gaps = const <String>{},
    this.upperReasons = const <String, String>{},
    this.inapplicable = const <String>{},
    required this.count,
    this.voidedCount = 0,
  });

  /// Сумма по колонке; `null` — ни одного известного значения.
  final Map<String, num?> values;

  /// Колонки, где у части строк значения нет: итог — «не меньше».
  final Set<String> partial;

  /// Колонки, где итог — верхняя граница: у части строк значение «не более»
  /// ([ReportBound.atMost]), остальные точны. «Итого» вклада печатается
  /// «не более 46 190» — а не точным числом, как если бы граница строки
  /// растворилась в сумме.
  final Set<String> upper;

  /// Почему итог — граница; это нужно пометке итога в выгрузке. Раньше
  /// «не менее» объяснялось одной фразой «раздел прочитан не весь или есть
  /// строки без суммы» — и у расходников отчёта 15, ставших «не менее»
  /// из-за позиции нормы без цены, выгрузка называла обе причины, хотя не
  /// было ни той, ни другой.
  ///
  /// [rowBounds] — у части строк в ячейке граница ([ReportBound]) той же
  /// стороны, что итог.
  final Set<String> rowBounds;

  /// [gaps] — «не менее» от «—» в строках или неполного раздела
  /// ([ReportData.partialColumns]).
  final Set<String> gaps;

  /// [upperReasons] — «не более» по причине вне строк
  /// ([ReportData.upperColumns]): колонка → причина словами.
  final Map<String, String> upperReasons;

  /// Графы [ReportColumn.blankTotalIfNoneApply], не применимые ни к одной
  /// строке итога: печатаются пустыми ([formatReportTotal], Excel).
  final Set<String> inapplicable;

  /// Строк в итоге (без погашенных).
  final int count;

  /// Погашенных строк (видны, в итог не входят).
  final int voidedCount;

  num? operator [](String key) => values[key];
  bool isPartial(String key) => partial.contains(key);
  bool isUpper(String key) => upper.contains(key);
  bool isInapplicable(String key) => inapplicable.contains(key);
}

enum ReportLineKind { group, row, subtotal }

/// Строка показа: заголовок группы, строка данных или подытог группы.
class ReportLine {
  const ReportLine.group(this.label, this.totals)
    : kind = ReportLineKind.group,
      row = null;
  const ReportLine.row(ReportRow this.row)
    : kind = ReportLineKind.row,
      label = null,
      totals = null;
  const ReportLine.subtotal(this.label, this.totals)
    : kind = ReportLineKind.subtotal,
      row = null;

  final ReportLineKind kind;
  final ReportRow? row;

  /// Подпись группы.
  final String? label;

  /// Итоги группы (у заголовка — для числа строк, у подытога — суммы).
  final ReportTotals? totals;
}

/// Таблица, готовая к показу и выгрузке.
class ReportTable {
  const ReportTable({
    required this.columns,
    required this.lines,
    required this.totals,
    required this.sourceCount,
    required this.view,
    this.groupColumn,
  });

  final List<ReportColumn> columns;
  final List<ReportLine> lines;

  /// Итог по показанным строкам (без погашенных).
  final ReportTotals totals;

  /// Строк в отчёте до поиска.
  final int sourceCount;

  final ReportViewState view;
  final ReportColumn? groupColumn;

  /// Показанные строки данных, по порядку.
  Iterable<ReportRow> get rows =>
      lines.where((l) => l.kind == ReportLineKind.row).map((l) => l.row!);

  int get rowCount => lines.where((l) => l.kind == ReportLineKind.row).length;

  bool get isEmpty => rowCount == 0;

  bool get hasSummable => columns.any((c) => c.summable);

  bool get isFiltered => view.query.trim().isNotEmpty;
}

/// Строит [ReportTable] из [data] по состоянию [view].
///
/// Порядок: поиск → сортировка → группировка → итоги. Итоги считаются по
/// ПОКАЗАННЫМ строкам: найдено пять — итог по пяти. Погашенные строки
/// остаются видимыми, но в итог и подытоги не входят.
ReportTable buildReportTable(ReportData data, ReportViewState view) {
  final cols = data.columns;
  final q = view.query.trim().toLowerCase();
  final found = <ReportRow>[
    for (final r in data.rows)
      if (q.isEmpty || reportRowMatches(r, cols, q)) r,
  ];

  ReportColumn? find(String? key) {
    if (key == null) return null;
    for (final c in cols) {
      if (c.key == key) return c;
    }
    return null;
  }

  final sortCol = find(view.sortKey);
  if (sortCol != null && sortCol.sortable) {
    // Устойчивая сортировка: равные строки сохраняют исходный порядок
    // (List.sort в Dart устойчивость не обещает).
    final indexed = <(int, ReportRow)>[
      for (var i = 0; i < found.length; i++) (i, found[i]),
    ];
    indexed.sort((a, b) {
      final c = compareReportValues(
        a.$2[sortCol.key],
        b.$2[sortCol.key],
        ascending: view.ascending,
      );
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    found
      ..clear()
      ..addAll(indexed.map((e) => e.$2));
  }

  final requested = find(view.groupKey);
  // Группировать можно только по колонке, помеченной groupable: состояние
  // вида переживает смену разреза, и ключ прошлого разреза мог указать на
  // колонку, которая здесь для группировки не предназначена.
  final groupCol = (requested != null && requested.groupable)
      ? requested
      : null;
  // Колонки «только для группировки» в показ и выгрузку не идут: их
  // значение — подпись группы.
  final shown = <ReportColumn>[
    for (final c in cols)
      if (!c.groupOnly) c,
  ];
  final lines = <ReportLine>[];
  if (groupCol == null) {
    lines.addAll(found.map(ReportLine.row));
  } else {
    final groups = <String, List<ReportRow>>{};
    final groupValue = <String, Object?>{};
    for (final r in found) {
      final label = formatReportValue(r[groupCol.key], groupCol);
      (groups[label] ??= <ReportRow>[]).add(r);
      groupValue.putIfAbsent(label, () => r[groupCol.key]);
    }
    final order = groups.keys.toList();
    // Порядок групп: по значению колонки группировки (даты — по
    // возрастанию, тексты — по алфавиту); если по ней же и сортируют —
    // в выбранном направлении. «—» (нет значения) — в конце.
    final asc = sortCol?.key == groupCol.key ? view.ascending : true;
    final pos = <String, int>{
      for (var i = 0; i < order.length; i++) order[i]: i,
    };
    order.sort((a, b) {
      final c = compareReportValues(
        groupValue[a],
        groupValue[b],
        ascending: asc,
      );
      return c != 0 ? c : pos[a]!.compareTo(pos[b]!);
    });
    for (final label in order) {
      final rows = groups[label]!;
      final t = totalsOf(
        rows,
        shown,
        partialColumns: data.partialColumns,
        upperColumns: data.upperColumns,
      );
      lines.add(ReportLine.group(label, t));
      lines.addAll(rows.map(ReportLine.row));
      lines.add(ReportLine.subtotal(label, t));
    }
  }
  return ReportTable(
    columns: shown,
    lines: lines,
    totals: totalsOf(
      found,
      shown,
      partialColumns: data.partialColumns,
      upperColumns: data.upperColumns,
    ),
    sourceCount: data.rows.length,
    view: view,
    groupColumn: groupCol,
  );
}

/// Итоги строк [rows] по суммируемым колонкам [cols].
///
/// Значение `null` в строке — «неизвестно», а не ноль: итог по такой
/// колонке помечается частичным («не меньше»), а если неизвестны все — сам
/// становится `null`.
///
/// [partialColumns] — колонки неполного раздела ([ReportData.partialColumns]):
/// их известный итог — «не менее», даже если «—» в строках нет.
///
/// [upperColumns] — колонки, чей итог «не более» по причине вне строк
/// ([ReportData.upperColumns]); только когда в колонке есть хоть одна
/// применимая строка: сумма по пустому списку — не граница.
///
/// Границы в строках ([ReportBound]): сумма точных чисел и границ одной
/// стороны — граница той же стороны («не более» + точные = «не более»).
/// Границы РАЗНЫХ сторон в одной колонке (или «не более» рядом с «не менее»
/// неполного раздела) — итог «—»: сумма «не менее 10» и «не более 20» не
/// ограничена ни сверху, ни снизу. У колонки [ReportColumn.unknownBlanksTotal]
/// неизвестная строка делает итог «—».
ReportTotals totalsOf(
  Iterable<ReportRow> rows,
  List<ReportColumn> cols, {
  Set<String> partialColumns = const <String>{},
  Map<String, String> upperColumns = const <String, String>{},
}) {
  final sums = <String, num?>{};
  final partial = <String>{};
  final upper = <String>{};
  final rowBounds = <String>{};
  final gaps = <String>{};
  final upperReasons = <String, String>{};
  final inapplicable = <String>{};
  var count = 0, voided = 0;
  final live = <ReportRow>[];
  for (final r in rows) {
    if (r.voided) {
      voided++;
    } else {
      count++;
      live.add(r);
    }
  }
  for (final c in cols.where((c) => c.summable)) {
    num sum = 0;
    var known = 0, unknown = 0, atLeast = 0, atMost = 0;
    for (final r in live) {
      if (!r.applies(c.key)) continue;
      final v = r[c.key];
      if (v is num) {
        sum += v;
        known++;
      } else if (v is ReportBound) {
        sum += v.value;
        known++;
        if (v.isAtMost) {
          atMost++;
        } else {
          atLeast++;
        }
      } else {
        unknown++;
      }
    }
    num? value = (known == 0 && unknown > 0) ? null : _round2(sum);
    if (c.blankTotalIfNoneApply && known == 0 && unknown == 0 && count > 0) {
      inapplicable.add(c.key);
      sums[c.key] = value;
      continue;
    }
    final blank = unknown > 0 && c.unknownBlanksTotal;
    final gap =
        (unknown > 0 && !c.unknownBlanksTotal) ||
        (value != null && partialColumns.contains(c.key));
    final lowerSide = atLeast > 0 || gap;
    final outside = known > 0 ? upperColumns[c.key] : null;
    final upperSide = atMost > 0 || outside != null;
    if (blank || (lowerSide && upperSide)) value = null;
    if (!blank && !upperSide && lowerSide) {
      partial.add(c.key);
      if (atLeast > 0) rowBounds.add(c.key);
      if (gap) gaps.add(c.key);
    }
    if (value != null && upperSide) {
      upper.add(c.key);
      if (atMost > 0) rowBounds.add(c.key);
      if (outside != null) upperReasons[c.key] = outside;
    }
    sums[c.key] = value;
  }
  return ReportTotals(
    values: sums,
    partial: partial,
    upper: upper,
    rowBounds: rowBounds,
    gaps: gaps,
    upperReasons: upperReasons,
    inapplicable: inapplicable,
    count: count,
    voidedCount: voided,
  );
}

/// Копейки (тыйыны) без хвостов двоичной арифметики: 0.1 + 0.2 — это 0.3.
num _round2(num v) {
  if (v is int) return v;
  final r = (v * 100).roundToDouble() / 100;
  return r == r.roundToDouble() ? r.toInt() : r;
}

/// Сравнение значений колонки; `null` — всегда в конце.
///
/// Граница ([ReportBound]) сравнивается своим числом: «не более 46 190»
/// стоит рядом с 46 190 (о том, что это граница, говорит сама ячейка).
/// Неизвестное со словом ([ReportUnknown]) — как `null`, в конце: иначе
/// слово «нет норм» сравнивалось бы с числами как текст и вставало между
/// ними наугад.
int compareReportValues(Object? a, Object? b, {bool ascending = true}) {
  if (a is ReportUnknown) a = null;
  if (b is ReportUnknown) b = null;
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  final na = reportNumericOf(a);
  final nb = reportNumericOf(b);
  int c;
  if (na != null && nb != null) {
    c = na.compareTo(nb);
  } else if (a is ReportText && b is ReportText) {
    c = a.compareTo(b);
  } else {
    c = _plain(a).toLowerCase().compareTo(_plain(b).toLowerCase());
  }
  return ascending ? c : -c;
}

String _plain(Object v) => v is ReportText ? v.key : v.toString();

/// Подходит ли строка под поиск [q] (в нижнем регистре): текст любой
/// колонки (даты — как на экране), пометки, комментарий — или сумма так, как
/// её диктуют: «12500», «12 500», «12500,5».
bool reportRowMatches(ReportRow r, List<ReportColumn> cols, String q) {
  if (q.isEmpty) return true;
  bool has(String s) => s.toLowerCase().contains(q);
  for (final c in cols) {
    final v = r[c.key];
    if (v is ReportUnknown && has(v.word)) return true;
    if (v is ReportBound && v.reason != null && has(v.reason!)) return true;
    if (v == null || c.isNumeric) continue;
    if (has(formatReportValue(v, c))) return true;
  }
  if (r.marks.any(has) || has(r.search)) return true;
  if (r.voided && has('погашено')) return true;
  final digits = q.replaceAll(RegExp(r'\s'), '').replaceAll(',', '.');
  if (digits.isEmpty || !RegExp(r'^\d+(\.\d*)?$').hasMatch(digits)) {
    return false;
  }
  for (final c in cols) {
    final v = reportNumericOf(r[c.key]);
    if (v == null || c.type == ReportValueType.percent) continue;
    final abs = v.abs();
    final plain = abs == abs.roundToDouble()
        ? abs.toInt().toString()
        : abs.toString();
    if (plain.contains(digits)) return true;
  }
  return false;
}

// ─────────────────────────────────────────────────────────────────────────────
// Формат
// ─────────────────────────────────────────────────────────────────────────────

final NumberFormat _num = NumberFormat.decimalPattern('ru')
  ..maximumFractionDigits = 2;

/// Число с разрядами: «12 500», «12 500,5», «−10,7».
///
/// Минус — знаком «−» (U+2212), как у денег ([reportMoney]) и графиков.
/// NumberFormat ставит дефис: отрицательная маржинальность печаталась
/// «-10,7 %» в таблице, карточках и выгрузке — рядом с «−2 400» в соседней
/// колонке и «−10,7 %» на графике.
String reportNumber(num v) => v < 0 ? '−${_num.format(-v)}' : _num.format(v);

/// Деньги: «12 500» (единица — в заголовке колонки) или «12 500 сом».
String reportMoney(num v, {bool currency = false, bool signed = false}) {
  final abs = _num.format(v.abs());
  final sign = v < 0 ? '−' : (signed && v > 0 ? '+' : '');
  return '$sign$abs${currency ? ' сом' : ''}';
}

/// Число со знаком: «+1», «−33,3», «0».
String _signedNumber(num v) =>
    '${v > 0 ? '+' : (v < 0 ? '−' : '')}${_num.format(v.abs())}';

/// ISO-день → «ДД.ММ.ГГГГ»; иначе как есть.
String reportDate(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// Текст ячейки строки [r]: неприменимая колонка — пусто, неизвестное
/// значение — «—».
String reportCellText(ReportRow r, ReportColumn c, {bool currency = false}) =>
    r.applies(c.key) ? formatReportValue(r[c.key], c, currency: currency) : '';

/// Значение ячейки текстом. `null` — «—»: значения нет, и это не ноль.
String formatReportValue(Object? v, ReportColumn c, {bool currency = false}) {
  if (v == null) return '—';
  // Неизвестное — его словом («нет норм»); граница — с оговоркой у самого
  // числа («не более 46 190»). Через эту функцию печатают таблица,
  // карточки телефона, Excel и PDF — поэтому оговорка едет везде.
  if (v is ReportUnknown) return v.word;
  if (v is ReportBound) {
    final reason = v.reason;
    if (reason != null) return reason;
    return '${v.word} ${formatReportValue(v.value, c, currency: currency)}';
  }
  switch (c.type) {
    case ReportValueType.money:
      return v is num
          ? reportMoney(v, currency: currency, signed: c.signed)
          : v.toString();
    // Количество и проценты со знаком — изменения к прошлому периоду
    // («+1», «−100 %»). Без знака «−700» печаталось через дефис-минус
    // NumberFormat, а рост — без «+», и «33,3 %» роста не отличалось от
    // доли.
    case ReportValueType.number:
      return v is num
          ? (c.signed ? _signedNumber(v) : reportNumber(v))
          : v.toString();
    case ReportValueType.percent:
      return v is num
          ? '${c.signed ? _signedNumber(v) : reportNumber(v)} %'
          : v.toString();
    case ReportValueType.date:
      return reportDate(v.toString());
    case ReportValueType.text:
      final s = v.toString();
      return s.isEmpty ? '—' : s;
  }
}

/// Итог колонки текстом: частичный — «не менее 12 500», верхняя граница —
/// «не более 46 190».
String formatReportTotal(
  ReportTotals t,
  ReportColumn c, {
  bool currency = false,
}) {
  // Графа не применима ни к одной строке — пусто, как её ячейки.
  if (t.isInapplicable(c.key)) return '';
  final v = t[c.key];
  final text = formatReportValue(v, c, currency: currency);
  if (v != null && t.isUpper(c.key)) return '$kReportAtMost $text';
  if (v != null && t.isPartial(c.key)) return '$kReportAtLeast $text';
  return text;
}
