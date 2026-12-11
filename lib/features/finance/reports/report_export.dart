import 'dart:typed_data';

import 'package:excel/excel.dart' as xls;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import 'report_engine.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Выгрузка отчёта: книга Excel и PDF — из той же [ReportTable], что на
/// экране.
///
/// ЗАЧЕМ ТАК. Файл уходит из системы и живёт своей жизнью: его пересылают,
/// печатают, сверяют. Поэтому в нём едет всё, что на экране делает цифру
/// честной: период, фильтры и поиск, кто и когда сформировал, пометка
/// неполноты и пометка «погашено» у строки. Файл, где недействительное
/// выглядит действующим, опаснее отсутствия файла.
///
/// Книга и документ СОБИРАЮТСЯ здесь, а сохраняются и печатаются на экране —
/// чтобы сборку можно было проверить тестом без записи на диск.

/// Шапка выгрузки.
class ReportExportMeta {
  const ReportExportMeta({
    required this.title,
    required this.clinic,
    required this.period,
    required this.generatedAt,
    required this.generatedBy,
    this.filters = const <(String, String)>[],
    this.warnings = const <String>[],
    this.notes = const <String>[],
    this.summary = const <ReportFigure>[],
  });

  /// «1. Доходы».
  final String title;
  final String clinic;

  /// «декабрь 2026».
  final String period;
  final DateTime generatedAt;

  /// ФИО того, кто сформировал.
  final String generatedBy;

  /// Отбор: («Разрез», «По дням»), («Поиск», «иванова»), …
  final List<(String, String)> filters;

  /// Неполнота словами. Пусто — данные полные.
  final List<String> warnings;
  final List<String> notes;
  final List<ReportFigure> summary;

  bool get incomplete => warnings.isNotEmpty;

  String get generatedLabel {
    String two(int v) => v.toString().padLeft(2, '0');
    final d = generatedAt;
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:'
        '${two(d.minute)}';
  }
}

/// Имя листа Excel: до 31 символа, без `: \ / ? * [ ]`.
String safeSheetName(String name) {
  final clean = name.replaceAll(RegExp(r'[:\\/?*\[\]]'), ' ').trim();
  final s = clean.isEmpty ? 'Отчёт' : clean;
  return s.length <= 31 ? s : s.substring(0, 31).trim();
}

/// Имя файла: «Отчёт_1_Доходы_2026-12-01_2026-12-31» — без символов,
/// которые не любят файловые системы.
String reportFileName(String title, String fromIso, String toIso) {
  final slug = title
      .replaceAll(RegExp(r'[\\/:*?"<>|().,«»]'), '')
      .trim()
      .replaceAll(RegExp(r'\s+'), '_');
  return fromIso == toIso
      ? 'Отчёт_${slug}_$fromIso'
      : 'Отчёт_${slug}_${fromIso}_$toIso';
}

/// Пометки строки для выгрузки. Погашенное — ПРОПИСНЫМИ и с причиной:
/// перечёркивания в Excel нет, а без пометки строка выглядела бы
/// действующей.
String exportMarks(ReportRow r) {
  final parts = <String>[
    if (r.voided)
      'ПОГАШЕНО — не входит в итоги'
          '${(r.voidReason ?? '').trim().isEmpty ? '' : ': ${r.voidReason!.trim()}'}',
    for (final m in r.marks)
      if (!m.startsWith('погашено')) m,
  ];
  return parts.join('; ');
}

bool _hasMarks(ReportTable t) =>
    t.rows.any((r) => r.voided || r.marks.isNotEmpty) ||
    t.totals.partial.isNotEmpty ||
    t.totals.upper.isNotEmpty;

/// Пометка к итогу: какие графы — границы и почему. В Excel итог лежит
/// числом (его складывают дальше), поэтому «не менее» / «не более» стоит в
/// колонке «Пометки» той же строки; без неё «не более» вклада терялось бы
/// в файле.
///
/// Раньше причина «не менее» была одна — «есть строки без суммы», — хотя
/// итог бывает «не менее» и оттого, что раздел прочитан не весь, а строк с
/// «—» нет вовсе. И в список попадали графы, чей итог «—» (неизвестен
/// целиком), а не граница.
///
/// Причина — по графе, из [ReportTotals]: раньше любое «не менее» шло с
/// фразой «раздел прочитан не весь или есть строки без суммы», и у
/// расходников отчёта 15 («не менее» из-за позиции нормы без цены) файл
/// называл причины, которых не было, — при полностью прочитанных разделах
/// и числе в каждой строке. А «не более» вклада из-за возвратов без
/// разбивки объяснялось бы границами строк, которых нет.
String _partialNote(ReportTotals t, List<ReportColumn> cols) {
  bool bound(ReportColumn c) => c.summable && t[c.key] != null;
  final lowGap = <String>[], lowRow = <String>[], highRow = <String>[];
  final highWhy = <String, List<String>>{};
  for (final c in cols) {
    if (!bound(c)) continue;
    if (t.isPartial(c.key)) {
      final row = t.rowBounds.contains(c.key);
      if (row) lowRow.add(c.label);
      // Причина не записана — прежняя формулировка, а не молчание.
      if (t.gaps.contains(c.key) || !row) lowGap.add(c.label);
    }
    if (t.isUpper(c.key)) {
      final why = t.upperReasons[c.key];
      if (why != null) (highWhy[why] ??= <String>[]).add(c.label);
      if (t.rowBounds.contains(c.key) || why == null) highRow.add(c.label);
    }
  }
  return <String>[
    if (lowGap.isNotEmpty)
      'не менее: раздел прочитан не весь или есть строки без суммы '
          '(${lowGap.join(', ')})',
    if (lowRow.isNotEmpty)
      'не менее: у части строк известна только нижняя граница '
          '(${lowRow.join(', ')})',
    if (highRow.isNotEmpty)
      'не более: у части строк известна только верхняя граница '
          '(${highRow.join(', ')})',
    for (final e in highWhy.entries)
      'не более: ${e.key} (${e.value.join(', ')})',
  ].join('; ');
}

/// Строка сводки в PDF: цифра с «не менее» / «не более» и оговоркой — как
/// на листе «Параметры» Excel. Раньше PDF печатал «Уникальных пациентов: 5»
/// и «Средний чек: 2 800 сом» без «не менее» и без «по неполным данным —
/// может измениться в любую сторону»: файл уходит из системы, и нижняя
/// граница в нём читалась точным числом, а общая плашка «суммы не меньше»
/// о среднем говорила неправду (оно может сдвинуться в любую сторону).
@visibleForTesting
String reportPdfSummaryLine(ReportFigure f) =>
    '${f.label}: ${_figureText(f)}${f.hint == null ? '' : ' (${f.hint})'}';

/// Пометка к итогу с границами — для выгрузки и тестов.
@visibleForTesting
String reportPartialTotalsNote(ReportTotals t, List<ReportColumn> cols) =>
    _partialNote(t, cols);

/// Цифра шапки выгрузки — с оговоркой у самого числа ([reportFigureText]:
/// «не менее» / «не более», как на плитке и в чипе); не посчитано — «—».
String _figureText(ReportFigure f) =>
    f.value == null ? '—' : reportFigureText(f);

// ─────────────────────────────────────────────────────────────────────────────
// Excel
// ─────────────────────────────────────────────────────────────────────────────

/// Лист параметров выгрузки.
const String kReportParamsSheet = 'Параметры';

/// Цвет шрифта погашенной строки в книге Excel (тот же приглушённый, что в
/// PDF).
const String kReportExportMutedHex = '#8C9C97';

/// Собирает книгу: лист отчёта (шапка, колонки, строки, подытоги, итог) и
/// лист «Параметры» (период, отбор, кто сформировал, предупреждения).
xls.Excel buildReportWorkbook(ReportTable table, ReportExportMeta meta) {
  final book = xls.Excel.createExcel();
  final defaultSheet = book.getDefaultSheet();
  final name = safeSheetName(meta.title);
  final sheet = book[name];
  final cols = table.columns;
  final marks = _hasMarks(table);
  final markCol = cols.length;

  final bold = xls.CellStyle(bold: true);
  final titleStyle = xls.CellStyle(bold: true, fontSize: 14);
  final warnStyle = xls.CellStyle(
    bold: true,
    fontColorHex: xls.ExcelColor.fromHexString('#B3261E'),
  );
  final headStyle = xls.CellStyle(
    bold: true,
    backgroundColorHex: xls.ExcelColor.fromHexString('#EAF5F3'),
    textWrapping: xls.TextWrapping.WrapText,
    verticalAlign: xls.VerticalAlign.Center,
  );
  // Приглушённый цвет погашенного — у ВСЕХ ячеек строки: раньше серели
  // только текстовые, а сумма и дата погашенного расхода выглядели как у
  // действующего. Зачёркивания у CellStyle пакета excel нет; пометка
  // «ПОГАШЕНО — не входит в итоги» стоит в колонке «Пометки».
  final muted = xls.ExcelColor.fromHexString(kReportExportMutedHex);
  // Стиль на тип, жирность и погашенность — один объект: реестр за месяц —
  // это тысячи ячеек, и по стилю на каждую книга распухала бы.
  final numStyles = <String, xls.CellStyle>{};
  xls.CellStyle numStyle(
    ReportColumn c, {
    bool strong = false,
    bool voided = false,
  }) => numStyles.putIfAbsent(
    '${c.type.name}/$strong/$voided',
    () => xls.CellStyle(
      bold: strong,
      fontColorHex: voided ? muted : xls.ExcelColor.black,
      horizontalAlign: xls.HorizontalAlign.Right,
      numberFormat: switch (c.type) {
        ReportValueType.money => xls.NumFormat.standard_4,
        ReportValueType.percent => xls.NumFormat.standard_10,
        _ => xls.NumFormat.standard_3,
      },
    ),
  );
  xls.CellStyle dateCellStyle({bool voided = false}) => xls.CellStyle(
    fontColorHex: voided ? muted : xls.ExcelColor.black,
    numberFormat: const xls.CustomDateTimeNumFormat(formatCode: 'dd.mm.yyyy'),
    horizontalAlign: xls.HorizontalAlign.Left,
  );
  final dateStyle = dateCellStyle();
  final voidedDateStyle = dateCellStyle(voided: true);
  final mutedStyle = xls.CellStyle(fontColorHex: muted);

  var row = 0;
  void put(int col, xls.CellValue? v, [xls.CellStyle? s]) => sheet.updateCell(
    xls.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
    v,
    cellStyle: s,
  );
  xls.CellValue text(String s) => xls.TextCellValue(s);

  /// Значение ячейки: деньги и количества — числом (Excel их сложит), дни —
  /// датой, неизвестное — «—» текстом (не ноль), неприменимое — пусто.
  void value(int col, ReportRow r, ReportColumn c, {bool voided = false}) {
    if (!r.applies(c.key)) return;
    final v = r[c.key];
    if (v == null) {
      put(col, text('—'), voided ? mutedStyle : null);
      return;
    }
    if (c.isNumeric && v is num) {
      final n = c.type == ReportValueType.percent ? v / 100 : v;
      put(
        col,
        n is int ? xls.IntCellValue(n) : xls.DoubleCellValue(n.toDouble()),
        numStyle(c, voided: voided),
      );
      return;
    }
    if (c.type == ReportValueType.date) {
      final d = DateTime.tryParse(v.toString());
      if (d != null) {
        put(
          col,
          xls.DateCellValue(year: d.year, month: d.month, day: d.day),
          voided ? voidedDateStyle : dateStyle,
        );
        return;
      }
    }
    put(col, text(formatReportValue(v, c)), voided ? mutedStyle : null);
  }

  void totals(String label, ReportTotals t) {
    put(0, text(label), bold);
    for (var i = 0; i < cols.length; i++) {
      final c = cols[i];
      if (!c.summable || i == 0) continue;
      // Графа не применима ни к одной строке — ячейка пустая, как у строк,
      // а не 0 ([ReportColumn.blankTotalIfNoneApply]).
      if (t.isInapplicable(c.key)) continue;
      final v = t[c.key];
      if (v == null) {
        put(i, text('—'), bold);
      } else {
        final n = c.type == ReportValueType.percent ? v / 100 : v;
        put(
          i,
          n is int ? xls.IntCellValue(n) : xls.DoubleCellValue(n.toDouble()),
          numStyle(c, strong: true),
        );
      }
    }
    if (marks) {
      final note = _partialNote(t, cols);
      if (note.isNotEmpty) put(markCol, text(note), warnStyle);
    }
  }

  // ── Шапка ──────────────────────────────────────────────────────────────
  put(0, text(meta.clinic), bold);
  row++;
  put(0, text(meta.title), titleStyle);
  row++;
  put(0, text('Период: ${meta.period}'));
  row++;
  put(0, text('Сформировано: ${meta.generatedLabel} · ${meta.generatedBy}'));
  row++;
  if (meta.filters.isNotEmpty) {
    put(
      0,
      text('Отбор: ${meta.filters.map((f) => '${f.$1}: ${f.$2}').join('; ')}'),
    );
    row++;
  }
  if (meta.incomplete) {
    put(
      0,
      text(
        'ВНИМАНИЕ: данные неполные — суммы не окончательные. Подробности — '
        'на листе «$kReportParamsSheet».',
      ),
      warnStyle,
    );
    row++;
  }
  row++;

  // ── Колонки ────────────────────────────────────────────────────────────
  for (var i = 0; i < cols.length; i++) {
    put(i, text(cols[i].label), headStyle);
  }
  if (marks) put(markCol, text('Пометки'), headStyle);
  row++;

  // ── Строки ─────────────────────────────────────────────────────────────
  for (final line in table.lines) {
    switch (line.kind) {
      case ReportLineKind.group:
        put(
          0,
          text(
            '${line.label} (${line.totals!.count + line.totals!.voidedCount})',
          ),
          bold,
        );
      case ReportLineKind.subtotal:
        totals('Итого: ${line.label}', line.totals!);
      case ReportLineKind.row:
        final r = line.row!;
        for (var i = 0; i < cols.length; i++) {
          value(i, r, cols[i], voided: r.voided);
        }
        if (marks) {
          final m = exportMarks(r);
          if (m.isNotEmpty) put(markCol, text(m), r.voided ? warnStyle : null);
        }
    }
    row++;
  }
  // Строк нет — итога нет, как в PDF («Строк нет.»). Раньше Excel писал
  // «ИТОГО (строк: 0)» с числом 0 в суммовых графах — и при упавшем разделе
  // (отчёт 6 по дням с отбором «Оплаты», платежи не загрузились) выходил 0
  // там, где сумма неизвестна.
  if (table.isEmpty) {
    put(0, text('Строк нет.'), bold);
  } else if (table.hasSummable) {
    totals(
      'ИТОГО (строк: ${table.totals.count}'
      '${table.totals.voidedCount > 0 ? ', погашенных вне итога: ${table.totals.voidedCount}' : ''})',
      table.totals,
    );
  } else {
    put(0, text('Строк: ${table.totals.count}'), bold);
  }

  // ── Ширины ─────────────────────────────────────────────────────────────
  for (var i = 0; i < cols.length; i++) {
    final c = cols[i];
    var w = c.effectiveWidth;
    if (c.type == ReportValueType.text) {
      var longest = c.label.length.toDouble() * 0.6;
      for (final r in table.rows) {
        final len = reportCellText(r, c).length.toDouble();
        if (len > longest) longest = len;
      }
      w = longest.clamp(10, 50).toDouble();
    }
    sheet.setColumnWidth(i, w + 2);
  }
  if (marks) sheet.setColumnWidth(markCol, 40);

  // ── Параметры ──────────────────────────────────────────────────────────
  final p = book[kReportParamsSheet];
  var pr = 0;
  void param(String k, String v, [xls.CellStyle? s]) {
    p.updateCell(
      xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: pr),
      text(k),
      cellStyle: bold,
    );
    p.updateCell(
      xls.CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: pr),
      text(v),
      cellStyle: s,
    );
    pr++;
  }

  param('Отчёт', meta.title);
  param('Клиника', meta.clinic);
  param('Период', meta.period);
  param('Сформировано', meta.generatedLabel);
  param('Сформировал', meta.generatedBy);
  param('Строк в выгрузке', '${table.rowCount} из ${table.sourceCount}');
  for (final f in meta.filters) {
    param(f.$1, f.$2);
  }
  param(
    'Полнота данных',
    meta.incomplete ? 'НЕПОЛНЫЕ — см. ниже' : 'полные',
    meta.incomplete ? warnStyle : null,
  );
  for (final w in meta.warnings) {
    param('Предупреждение', w, warnStyle);
  }
  for (final f in meta.summary) {
    param(f.label, '${_figureText(f)}${f.hint == null ? '' : ' (${f.hint})'}');
  }
  for (final n in meta.notes) {
    param('Пояснение', n);
  }
  p.setColumnWidth(0, 24);
  p.setColumnWidth(1, 100);

  if (defaultSheet != null &&
      defaultSheet != name &&
      defaultSheet != kReportParamsSheet) {
    book.delete(defaultSheet);
  }
  book.setDefaultSheet(name);
  return book;
}

/// Байты книги — для сохранения ([saveXlsxBytes]) и тестов.
List<int> encodeReportWorkbook(ReportTable table, ReportExportMeta meta) {
  final bytes = buildReportWorkbook(table, meta).encode();
  if (bytes == null || bytes.isEmpty) {
    throw StateError('Не удалось сформировать файл Excel.');
  }
  return bytes;
}

// ─────────────────────────────────────────────────────────────────────────────
// PDF
// ─────────────────────────────────────────────────────────────────────────────

const int _teal = 0xFF0B7468;
const int _tealBg = 0xFFEAF5F3;
const int _sub = 0xFF5C6F6A;
const int _muted = 0xFF8C9C97;
const int _line = 0xFFE4EAE7;
const int _amberBg = 0xFFFFF4E2;
const int _amber = 0xFFE0962A;
const int _red = 0xFFB3261E;

const String _kPdfVowels = 'аеёиоуыэюяАЕЁИОУЫЭЮЯaeiouyAEIOUY';

/// С этих букв строка не начинается: «ь», «ъ», «й» остаются в слоге слева.
const String _kPdfNoStart = 'ьъйЬЪЙ';

final RegExp _kPdfLetter = RegExp('[A-Za-zА-Яа-яЁё]');

/// Слоги слова для переноса заголовка таблицы PDF — по простым правилам
/// русского переноса: между гласной и «согласная + гласная» (на-чис-лен),
/// между двумя согласными (Мар-жи), «ь», «ъ», «й» — в слог слева (наль-
/// ность); слог из одной буквы не отрывается, у каждого слога — гласная.
/// Слова без двух слогов, числа, сокращения и знаки не делятся. Короткие
/// слова (до 7 знаков) — тоже: в любую графу они влезают целиком, а пакет
/// переносит по слогу и в конце строки, где «по вкла-|ду» читается хуже,
/// чем «вкладу» строкой ниже.
///
/// ЗАЧЕМ. При 11+ колонках PDF идёт кеглем 6,5 и узкими графами, и пакет
/// `pdf`, когда слово не влезает, рвал его посреди без дефиса:
/// «Маржинал|ьность» в отчёте 15, «Доля начислен|ного» и «Изм.
/// начисленног|о, %» в отчёте 10 — в документе, который уходит из системы.
/// С этой функцией перенос — по слогу и с дефисом: «Маржи-|нальность».
/// Раскладывает подпись по строкам [reportPdfHeaderLines], а не пакет:
/// одного `hyphenation` пакету мало (см. там).
@visibleForTesting
List<String> reportPdfSyllables(String word) {
  final ch = word.split('');
  final n = ch.length;
  if (n < 8) return <String>[word];
  bool vowel(int i) => _kPdfVowels.contains(ch[i]);
  bool anyVowel(int from, int to) {
    for (var i = from; i < to; i++) {
      if (vowel(i)) return true;
    }
    return false;
  }

  final out = <String>[];
  var last = 0;
  // Разрыв ПЕРЕД буквой i: слева и справа не меньше двух знаков.
  for (var i = 2; i <= n - 2; i++) {
    if (i - last < 2) continue;
    if (!_kPdfLetter.hasMatch(ch[i - 1]) || !_kPdfLetter.hasMatch(ch[i])) {
      continue;
    }
    if (_kPdfNoStart.contains(ch[i])) continue;
    if (!anyVowel(last, i) || !anyVowel(i, n)) continue;
    final vcv = vowel(i - 1) && !vowel(i) && vowel(i + 1);
    final cc = !vowel(i - 1) && !vowel(i);
    if (!vcv && !cc) continue;
    out.add(word.substring(last, i));
    last = i;
  }
  out.add(word.substring(last));
  return out;
}

/// Строки заголовка графы шириной [maxWidth]: [widthOf] — ширина строки из
/// слов так, как её меряет пакет `pdf` (продвижение слов с пробелами плюс
/// ширина последнего).
///
/// ЗАЧЕМ СВОЙ ПЕРЕНОС. Пакет пробует `hyphenation` только там, где слово
/// началось. В отчёте 10 со сравнением и пометками (13 граф, кегль 6,5)
/// «Доля начисленного» он делил в «Доля на-», а остаток «численного» —
/// шире всей графы — на новой строке уже не делил по слогам, а резал
/// посреди без дефиса: «Доля на- / численно / го». Здесь остаток делится
/// заново с начала каждой строки, и посреди слова строка кончается только
/// дефисом. Пакет получает готовые строки через «\n» и сам больше не
/// переносит: каждая строка в графу влезает.
///
/// Из двух раскладок — «делить у конца строки» (как пакет: «Изм. начис- /
/// ленного, %») и «переносить слово целиком, делить только не влезающее в
/// строку» («Доля / начислен- / ного») — берётся та, где меньше строк, а
/// при равенстве — меньше дефисов.
@visibleForTesting
List<String> reportPdfHeaderLines(
  String label,
  double maxWidth,
  double Function(List<String> words) widthOf,
) {
  bool fits(List<String> words) => widthOf(words) <= maxWidth;
  final words = <String>[
    for (final w in label.split(RegExp(r'\s+')))
      if (w.isNotEmpty) w,
  ];
  final atEnd = _wrapPdfHeader(words, fits, breakAtLineEnd: true);
  final whole = _wrapPdfHeader(words, fits, breakAtLineEnd: false);
  int hyphens(List<String> lines) =>
      lines.take(lines.length - 1).where((l) => l.endsWith('-')).length;
  if (whole.length < atEnd.length) return whole;
  if (whole.length == atEnd.length && hyphens(whole) <= hyphens(atEnd)) {
    return whole;
  }
  return atEnd;
}

/// Раскладка [words] по строкам. [breakAtLineEnd] — слово, не влезающее в
/// остаток строки, делится по слогам прямо там; иначе оно переносится
/// целиком, а делится только слово шире всей строки.
List<String> _wrapPdfHeader(
  List<String> words,
  bool Function(List<String> words) fits, {
  required bool breakAtLineEnd,
}) {
  final lines = <String>[];
  var cur = <String>[];
  void close() {
    lines.add(cur.join(' '));
    cur = <String>[];
  }

  final queue = <String>[...words];
  while (queue.isNotEmpty) {
    final w = queue.removeAt(0);
    if (fits(<String>[...cur, w])) {
      cur.add(w);
      continue;
    }
    if (cur.isNotEmpty && !breakAtLineEnd) {
      close();
      queue.insert(0, w);
      continue;
    }
    final syllables = reportPdfSyllables(w);
    var head = '';
    for (var i = 0; i < syllables.length - 1; i++) {
      final next = head + syllables[i];
      if (!fits(<String>[...cur, '$next-'])) break;
      head = next;
    }
    if (head.isNotEmpty) {
      cur.add('$head-');
      close();
      queue.insert(0, w.substring(head.length));
      continue;
    }
    if (cur.isNotEmpty) {
      // Ни слога в остаток строки — делить заново с начала следующей. Пакет
      // в этом месте резал слово без дефиса.
      close();
      queue.insert(0, w);
      continue;
    }
    // Даже первый слог с дефисом шире графы, или слово не делится (число,
    // короткое слово): как есть — лучше пакет не сделает.
    cur.add(w);
  }
  if (cur.isNotEmpty) close();
  return lines;
}

/// Заголовок колонки таблицы PDF: слово, которое не влезает в графу,
/// переносится по слогу и с дефисом ([reportPdfSyllables]), а не рвётся
/// посреди. [label] обычно уже разложен по строкам
/// ([reportPdfHeaderLines]); перенос пакета — запасной.
@visibleForTesting
pw.RichText reportPdfHeaderText(
  String label,
  pw.TextStyle style,
  pw.TextAlign align,
) => pw.RichText(
  text: pw.TextSpan(text: label, style: style),
  textAlign: align,
  hyphenation: reportPdfSyllables,
);

/// Собирает многостраничный PDF: шапка клиники, название, период, кто и
/// когда сформировал, отбор, пометка неполноты, таблица с повтором
/// заголовка на каждой странице, итог, номера страниц.
///
/// [font] — кириллический шрифт (`loadPdfCyrillicFont`): встроенные шрифты
/// PDF кириллицы не содержат.
Future<Uint8List> buildReportPdf({
  required ReportTable table,
  required ReportExportMeta meta,
  required PdfBrand brand,
  required pw.Font font,
}) async {
  final cols = table.columns;
  final marks = _hasMarks(table);
  final n = cols.length + (marks ? 1 : 0);
  final landscape = n > 6;
  final size = n > 10 ? 6.5 : (n > 8 ? 7.0 : (n > 6 ? 7.8 : 8.6));
  final doc = pw.Document(
    title: meta.title,
    author: meta.generatedBy,
    theme: pdfThemeWith(font),
  );

  final cell = pw.TextStyle(fontSize: size);
  final strong = pw.TextStyle(fontSize: size, fontWeight: pw.FontWeight.bold);
  final voidedStyle = pw.TextStyle(
    fontSize: size,
    color: PdfColor.fromInt(_muted),
    decoration: pw.TextDecoration.lineThrough,
  );
  final head = pw.TextStyle(
    fontSize: size,
    fontWeight: pw.FontWeight.bold,
    color: PdfColor.fromInt(_teal),
  );
  const pad = pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3);
  final pageFormat = landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;
  const margin = pw.EdgeInsets.fromLTRB(28, 26, 28, 30);

  // Доли граф — те же, что у таблицы ниже (FlexColumnWidth): по ним
  // считается ширина заголовка для переноса.
  final flex = <double>[for (final c in cols) c.effectiveWidth, if (marks) 20];
  final flexTotal = flex.fold<double>(0, (a, b) => a + b);
  // Шрифт документа — тот же объект, что пакет возьмёт при вёрстке
  // (`Font.getFont` кэширует его на документ): мерки совпадают.
  final metricsFont = font.getFont(pw.Context(document: doc.document));
  final space = (metricsFont.stringMetrics(' ') * size).advanceWidth;
  // Ширина строки так, как её проверяет пакет (text.dart, _buildLines):
  // продвижение предыдущих слов с пробелом плюс ширина очередного — для
  // каждого слова по очереди.
  double lineWidth(List<String> words) {
    var x = 0.0, widest = 0.0;
    for (final w in words) {
      final m = metricsFont.stringMetrics(w) * size;
      if (x + m.width > widest) widest = x + m.width;
      x += m.advanceWidth + space;
    }
    return widest;
  }

  pw.Widget header(int i, String label, pw.TextAlign a) {
    // Запас 0,01 пт — против расхождения округлений с пакетом.
    final width =
        flex[i] / flexTotal * (pageFormat.width - margin.horizontal) -
        pad.horizontal -
        0.01;
    return pw.Padding(
      padding: pad,
      child: reportPdfHeaderText(
        reportPdfHeaderLines(label, width, lineWidth).join('\n'),
        head,
        a,
      ),
    );
  }

  pw.TextAlign align(ReportColumn c) => switch (c.effectiveAlign) {
    ReportAlign.end => pw.TextAlign.right,
    ReportAlign.center => pw.TextAlign.center,
    ReportAlign.start => pw.TextAlign.left,
  };
  pw.Widget txt(
    String s,
    pw.TextStyle st, [
    pw.TextAlign a = pw.TextAlign.left,
  ]) => pw.Padding(
    padding: pad,
    child: pw.Text(s, style: st, textAlign: a),
  );

  pw.TableRow totalsRow(String label, ReportTotals t, {bool grand = false}) {
    final note = _partialNote(t, cols);
    return pw.TableRow(
      decoration: pw.BoxDecoration(
        color: grand ? PdfColor.fromInt(_tealBg) : null,
        border: pw.Border(
          top: pw.BorderSide(
            color: PdfColor.fromInt(grand ? _teal : _line),
            width: grand ? 1 : .5,
          ),
        ),
      ),
      children: <pw.Widget>[
        for (var i = 0; i < cols.length; i++)
          i == 0
              ? txt(label, strong)
              : txt(
                  cols[i].summable ? formatReportTotal(t, cols[i]) : '',
                  strong,
                  align(cols[i]),
                ),
        if (marks)
          txt(
            note,
            pw.TextStyle(fontSize: size, color: PdfColor.fromInt(_red)),
          ),
      ],
    );
  }

  final rows = <pw.TableRow>[
    pw.TableRow(
      repeat: true,
      decoration: pw.BoxDecoration(color: PdfColor.fromInt(_tealBg)),
      children: <pw.Widget>[
        for (var i = 0; i < cols.length; i++)
          header(i, cols[i].label, align(cols[i])),
        if (marks) header(cols.length, 'Пометки', pw.TextAlign.left),
      ],
    ),
  ];
  for (final line in table.lines) {
    switch (line.kind) {
      case ReportLineKind.group:
        rows.add(
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: PdfColors.grey100),
            children: <pw.Widget>[
              txt(
                '${line.label} (${line.totals!.count + line.totals!.voidedCount})',
                strong,
              ),
              for (var i = 1; i < n; i++) pw.SizedBox(),
            ],
          ),
        );
      case ReportLineKind.subtotal:
        rows.add(totalsRow('Итого: ${line.label}', line.totals!));
      case ReportLineKind.row:
        final r = line.row!;
        final st = r.voided ? voidedStyle : cell;
        rows.add(
          pw.TableRow(
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(
                  color: PdfColor.fromInt(_line),
                  width: .4,
                ),
              ),
            ),
            children: <pw.Widget>[
              for (final c in cols) txt(reportCellText(r, c), st, align(c)),
              if (marks)
                txt(
                  exportMarks(r),
                  pw.TextStyle(
                    fontSize: size,
                    color: PdfColor.fromInt(r.voided ? _red : _sub),
                  ),
                ),
            ],
          ),
        );
    }
  }
  if (table.hasSummable) {
    rows.add(
      totalsRow('ИТОГО (${table.totals.count})', table.totals, grand: true),
    );
  }

  final widths = <int, pw.TableColumnWidth>{
    for (var i = 0; i < flex.length; i++) i: pw.FlexColumnWidth(flex[i]),
  };

  doc.addPage(
    pw.MultiPage(
      pageFormat: pageFormat,
      margin: margin,
      footer: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 6),
        child: pw.Row(
          children: <pw.Widget>[
            pw.Expanded(
              child: pw.Text(
                '${meta.title} · ${meta.period} · сформировано '
                '${meta.generatedLabel}'
                '${meta.incomplete ? ' · ДАННЫЕ НЕПОЛНЫЕ' : ''}',
                style: pw.TextStyle(
                  fontSize: 7.5,
                  color: PdfColor.fromInt(meta.incomplete ? _red : _muted),
                ),
              ),
            ),
            pw.Text(
              'Стр. ${context.pageNumber} из ${context.pagesCount}',
              style: pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(_muted)),
            ),
          ],
        ),
      ),
      build: (context) => <pw.Widget>[
        pdfBrandHeader(brand),
        pw.SizedBox(height: 6),
        pw.Text(
          meta.title,
          style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 3),
        pw.Text(
          'Период: ${meta.period}',
          style: pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(_sub)),
        ),
        pw.Text(
          'Сформировано: ${meta.generatedLabel} · ${meta.generatedBy}',
          style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(_sub)),
        ),
        if (meta.filters.isNotEmpty)
          pw.Text(
            'Отбор: ${meta.filters.map((f) => '${f.$1}: ${f.$2}').join('; ')}',
            style: pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(_sub)),
          ),
        if (meta.incomplete) ...<pw.Widget>[
          pw.SizedBox(height: 6),
          pw.Container(
            padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 6),
            decoration: pw.BoxDecoration(
              color: PdfColor.fromInt(_amberBg),
              border: pw.Border(
                left: pw.BorderSide(color: PdfColor.fromInt(_amber), width: 3),
              ),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: <pw.Widget>[
                pw.Text(
                  'ДАННЫЕ НЕПОЛНЫЕ — суммы не окончательные',
                  style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColor.fromInt(_red),
                  ),
                ),
                for (final w in meta.warnings)
                  pw.Text('• $w', style: const pw.TextStyle(fontSize: 8)),
              ],
            ),
          ),
        ],
        if (meta.summary.isNotEmpty) ...<pw.Widget>[
          pw.SizedBox(height: 6),
          pw.Wrap(
            spacing: 14,
            runSpacing: 3,
            children: <pw.Widget>[
              for (final f in meta.summary)
                pw.Text(
                  reportPdfSummaryLine(f),
                  style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
            ],
          ),
        ],
        pw.SizedBox(height: 8),
        if (table.isEmpty)
          pw.Text(
            'Строк нет.',
            style: pw.TextStyle(fontSize: 10, color: PdfColor.fromInt(_sub)),
          )
        else
          pw.Table(
            columnWidths: widths,
            defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
            children: rows,
          ),
        if (!table.hasSummable && !table.isEmpty)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 6),
            child: pw.Text(
              'Строк: ${table.totals.count}',
              style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
            ),
          ),
        if (meta.notes.isNotEmpty) ...<pw.Widget>[
          pw.SizedBox(height: 10),
          for (final note in meta.notes)
            pw.Text(
              note,
              style: pw.TextStyle(fontSize: 7.5, color: PdfColor.fromInt(_sub)),
            ),
        ],
      ],
    ),
  );
  return doc.save();
}
