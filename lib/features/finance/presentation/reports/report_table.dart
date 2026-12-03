import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/charts/chart_palette.dart';
import '../../../../core/charts/chart_text.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../finance_colors.dart';
import '../../domain/finance_ledger.dart' show kUnallocatedRefundKey;
import '../../reports/report_engine.dart';

/// Ширина области отчёта, с которой строки показываются таблицей, а не
/// карточками.
const double kReportTableBreakpoint = 760;

/// Пикселей на единицу [ReportColumn.effectiveWidth] в таблице.
const double _kUnitPx = 8.6;

/// Стиль ячейки — цвет текста из темы: светлый `AppColors.ink` на тёмной
/// таблице был бы не виден.
TextStyle _cellStyleOf(BuildContext context) => TextStyle(
  fontSize: 13,
  color: context.fc.ink,
  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
);

TextAlign _textAlign(ReportColumn c) => switch (c.effectiveAlign) {
  ReportAlign.end => TextAlign.end,
  ReportAlign.center => TextAlign.center,
  ReportAlign.start => TextAlign.start,
};

/// Широкий экран: таблица с закреплённой шапкой и итоговой строкой внизу,
/// с прокруткой вбок, если колонки не помещаются.
///
/// Шапка и итог закреплены намеренно: в отчёте на сотню строк бухгалтер
/// иначе листает вверх, чтобы вспомнить, какая колонка — «возвраты», и
/// вниз — чтобы увидеть итог.
class ReportTableView extends StatefulWidget {
  const ReportTableView({
    super.key,
    required this.table,
    required this.onSort,
    required this.onRowTap,
  });

  final ReportTable table;
  final void Function(ReportColumn column) onSort;
  final void Function(ReportRow row) onRowTap;

  @override
  State<ReportTableView> createState() => _ReportTableViewState();
}

class _ReportTableViewState extends State<ReportTableView> {
  final ScrollController _h = ScrollController();
  final ScrollController _v = ScrollController();

  @override
  void dispose() {
    _h.dispose();
    _v.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.table;
    final cols = t.columns;
    // Колонка не уже самого длинного слова своей шапки (+ поля ячейки 12
    // px и стрелка сортировки 16 px): раньше ширина шла только от «единиц»
    // колонки, и жирная шапка рвала слова — «Количеств/о», «Корректировк/и,
    // сом», «Доля начисленног/о».
    final headStyle = DefaultTextStyle.of(
      context,
    ).style.merge(_headerStyle(context));
    final scaler = MediaQuery.textScalerOf(context);
    double widestWord(String label) {
      var w = 0.0;
      for (final word in label.split(RegExp(r'\s+'))) {
        if (word.isEmpty) continue;
        final tp = TextPainter(
          text: TextSpan(text: word, style: headStyle),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        w = math.max(w, tp.width.ceilToDouble());
        tp.dispose();
      }
      return w;
    }

    return LayoutBuilder(
      builder: (context, box) {
        final base = <double>[
          for (final c in cols)
            math.max(
              math.max(72.0, c.effectiveWidth * _kUnitPx),
              widestWord(c.label) + 12 + 16 + 2,
            ),
        ];
        final need = base.fold<double>(0, (s, w) => s + w) + 24;
        // Колонки растягиваются на всю ширину, если места больше, чем
        // нужно; если меньше — таблица уезжает вбок, а не сжимает суммы
        // до многоточий.
        final scale = need < box.maxWidth ? box.maxWidth / need : 1.0;
        final widths = <double>[for (final w in base) w * scale];
        final width = math.max(need, box.maxWidth);
        return Scrollbar(
          controller: _h,
          thumbVisibility: need > box.maxWidth,
          notificationPredicate: (n) => n.depth == 0,
          child: SingleChildScrollView(
            controller: _h,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              height: box.maxHeight,
              child: Column(
                children: [
                  _HeaderRow(
                    columns: cols,
                    widths: widths,
                    view: t.view,
                    onSort: widget.onSort,
                  ),
                  Expanded(
                    child: Scrollbar(
                      controller: _v,
                      child: ListView.builder(
                        controller: _v,
                        itemCount: t.lines.length,
                        itemBuilder: (context, i) => _LineRow(
                          line: t.lines[i],
                          columns: cols,
                          widths: widths,
                          onTap: widget.onRowTap,
                          zebra: i.isOdd,
                        ),
                      ),
                    ),
                  ),
                  if (t.hasSummable)
                    _TotalsRow(
                      label: 'Итого (${t.totals.count})',
                      totals: t.totals,
                      columns: cols,
                      widths: widths,
                      grand: true,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({
    required this.columns,
    required this.widths,
    required this.view,
    required this.onSort,
  });

  final List<ReportColumn> columns;
  final List<double> widths;
  final ReportViewState view;
  final void Function(ReportColumn) onSort;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: context.fc.accentBg,
        border: Border(bottom: BorderSide(color: context.fc.line)),
      ),
      // IntrinsicHeight: ячейки шапки одной высоты (длинная подпись в три
      // строки не оставляет соседние кнопки сортировки «короткими»).
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < columns.length; i++)
              SizedBox(
                width: widths[i],
                child: _HeaderCell(
                  column: columns[i],
                  sorted: view.sortKey == columns[i].key,
                  ascending: view.ascending,
                  onTap: columns[i].sortable ? () => onSort(columns[i]) : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Стиль шапки таблицы — им же меряется ширина колонки.
TextStyle _headerStyle(BuildContext context) => TextStyle(
  fontFamily: AppTypography.golos,
  fontSize: 12,
  fontWeight: FontWeight.w700,
  fontVariations: AppTypography.weight(FontWeight.w700),
  color: context.fc.accentFg,
  height: 1.2,
);

class _HeaderCell extends StatelessWidget {
  const _HeaderCell({
    required this.column,
    required this.sorted,
    required this.ascending,
    this.onTap,
  });

  final ReportColumn column;
  final bool sorted;
  final bool ascending;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final end = column.effectiveAlign == ReportAlign.end;
    final text = Flexible(
      child: Text(
        column.label,
        textAlign: _textAlign(column),
        maxLines: 3,
        // Ширина — по самой длинной строке, а не на всё место: у шапки в две
        // строки стрелка сортировки стояла далеко слева, у соседней колонки.
        textWidthBasis: TextWidthBasis.longestLine,
        style: _headerStyle(context),
      ),
    );
    final arrow = Icon(
      sorted
          ? (ascending ? Icons.arrow_upward : Icons.arrow_downward)
          : Icons.unfold_more,
      size: 14,
      color: sorted ? context.fc.accentFg : context.fc.muted,
    );
    return Semantics(
      button: onTap != null,
      label: sorted
          ? '${column.label}, сортировка ${ascending ? 'по возрастанию' : 'по убыванию'}'
          : null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          child: Row(
            mainAxisAlignment: end
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              if (end && onTap != null) ...[arrow, const SizedBox(width: 2)],
              text,
              if (!end && onTap != null) ...[const SizedBox(width: 2), arrow],
            ],
          ),
        ),
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    required this.line,
    required this.columns,
    required this.widths,
    required this.onTap,
    required this.zebra,
  });

  final ReportLine line;
  final List<ReportColumn> columns;
  final List<double> widths;
  final void Function(ReportRow) onTap;
  final bool zebra;

  @override
  Widget build(BuildContext context) {
    switch (line.kind) {
      case ReportLineKind.group:
        final t = line.totals!;
        return Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 12, 6),
          decoration: BoxDecoration(
            color: context.fc.line2,
            border: Border(bottom: BorderSide(color: context.fc.line)),
          ),
          child: Text(
            '${line.label}  ·  строк: ${t.count + t.voidedCount}',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontVariations: AppTypography.weight(FontWeight.w800),
              color: context.fc.ink,
            ),
          ),
        );
      case ReportLineKind.subtotal:
        return _TotalsRow(
          label: 'Итого: ${line.label}',
          totals: line.totals!,
          columns: columns,
          widths: widths,
        );
      case ReportLineKind.row:
        return _DataRow(
          row: line.row!,
          columns: columns,
          widths: widths,
          zebra: zebra,
          onTap: onTap,
        );
    }
  }
}

class _DataRow extends StatelessWidget {
  const _DataRow({
    required this.row,
    required this.columns,
    required this.widths,
    required this.zebra,
    required this.onTap,
  });

  final ReportRow row;
  final List<ReportColumn> columns;
  final List<double> widths;
  final bool zebra;
  final void Function(ReportRow) onTap;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final tappable = r.drill != null || r.details != null;
    // Погашенное видно, но перечёркнуто: в итоги и подытоги оно не входит.
    final style = r.voided
        ? _cellStyleOf(context).copyWith(
            color: context.fc.muted,
            decoration: TextDecoration.lineThrough,
          )
        : _cellStyleOf(context);
    final marks = <String>[
      if (r.voided)
        'погашено — не в итогах'
            '${(r.voidReason ?? '').isEmpty ? '' : ': ${r.voidReason}'}',
      for (final m in r.marks)
        if (!m.startsWith('погашено')) m,
    ];
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: zebra
            ? context.fc.canvas.withValues(alpha: 0.45)
            : context.fc.surface,
        border: Border(bottom: BorderSide(color: context.fc.line2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < columns.length; i++)
            SizedBox(
              width: widths[i],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                child: Column(
                  crossAxisAlignment: _cross(columns[i]),
                  children: [
                    Text(
                      reportCellText(r, columns[i]),
                      textAlign: _textAlign(columns[i]),
                      style: _signedColor(context, r, columns[i], style),
                    ),
                    if (i == _marksColumn(columns) && marks.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          marks.join(' · '),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            fontVariations: AppTypography.weight(
                              FontWeight.w600,
                            ),
                            // Текстовые ступени «предупреждения» и «плохо»
                            // палитры: раньше #E0962A (2,3:1 на светлом
                            // жёлтом) — пометка «закрыта до появления
                            // снимка» почти не читалась.
                            color: r.voided
                                ? ChartPalette.of(context).badText
                                : ChartPalette.of(context).warnText,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (!tappable) return content;
    return Semantics(
      button: true,
      label: r.voided ? 'Погашенная строка' : null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onTap(r),
          hoverColor: context.fc.accentBg,
          child: content,
        ),
      ),
    );
  }
}

/// Пометки строки — под главной колонкой (или под первой).
int _marksColumn(List<ReportColumn> cols) {
  for (var i = 0; i < cols.length; i++) {
    if (cols[i].primary) return i;
  }
  return 0;
}

CrossAxisAlignment _cross(ReportColumn c) => switch (c.effectiveAlign) {
  ReportAlign.end => CrossAxisAlignment.end,
  ReportAlign.center => CrossAxisAlignment.center,
  ReportAlign.start => CrossAxisAlignment.start,
};

/// Число со знаком — цветом «хорошо/плохо» ДЛЯ ТЕКСТА палитры графиков
/// (#17895D / #C2453F на светлом, #3CC48A / #F07A73 на тёмном).
///
/// Раньше — AppColors.green #1FA971 (3,0:1 на белом) и AppColors.red
/// #E0564F (3,7:1): цвета значков, а не текста; «+49 410 сом» на карточке
/// телефона читалось плохо.
TextStyle _signedColor(
  BuildContext context,
  ReportRow r,
  ReportColumn c,
  TextStyle base,
) {
  if (r.voided) return base;
  final v = r[c.key];
  // Граница («не более 46 190») — цветом предупреждения, как «не менее» в
  // итоге: число в ней не окончательное, и зелёным/красным «хорошо/плохо»
  // его красить нельзя.
  if (v is ReportBound) {
    return base.copyWith(color: ChartPalette.of(context).warnText);
  }
  if (!c.signed) return base;
  if (v is! num || v == 0) return base;
  final p = ChartPalette.of(context);
  return base.copyWith(
    color: v < 0 ? p.badText : p.goodText,
    fontWeight: FontWeight.w700,
    fontVariations: AppTypography.weight(FontWeight.w700),
  );
}

class _TotalsRow extends StatelessWidget {
  const _TotalsRow({
    required this.label,
    required this.totals,
    required this.columns,
    required this.widths,
    this.grand = false,
  });

  final String label;
  final ReportTotals totals;
  final List<ReportColumn> columns;
  final List<double> widths;
  final bool grand;

  @override
  Widget build(BuildContext context) {
    final style = _cellStyleOf(context).copyWith(
      fontWeight: FontWeight.w800,
      fontVariations: AppTypography.weight(FontWeight.w800),
      fontSize: grand ? 13.5 : 12.5,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: grand ? context.fc.accentBg : context.fc.canvas,
        border: Border(
          top: BorderSide(
            color: grand ? context.fc.accentFg : context.fc.line,
            width: grand ? 1.2 : 1,
          ),
          bottom: BorderSide(color: context.fc.line),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < columns.length; i++)
            SizedBox(
              width: widths[i],
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 10,
                ),
                child: Text(
                  i == 0
                      ? label
                      : (columns[i].summable
                            ? formatReportTotal(totals, columns[i])
                            : ''),
                  textAlign: i == 0 ? TextAlign.start : _textAlign(columns[i]),
                  // «не менее …» / «не более …» — текстовой ступенью
                  // предупреждения (раньше #E0962A, 2,7:1 на белом).
                  style:
                      i > 0 &&
                          (totals.isPartial(columns[i].key) ||
                              totals.isUpper(columns[i].key))
                      ? style.copyWith(color: ChartPalette.of(context).warnText)
                      : style,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Телефон: карточки строк
// ─────────────────────────────────────────────────────────────────────────────

// ── Компактная карточка: что показать в две строки ───────────────────────
//
// ЗАЧЕМ. Раньше карточка строки на телефоне повторяла КАЖДУЮ колонку
// («из них счетами в долг, сом — 0 сом», «из них оплата долгов, сом — 0
// сом» …): под новым графиком страница «Доходов» превращалась в ленту на
// десятки экранов, а нужная цифра дня терялась среди нулей. Макет телефона
// (Phone.dc.html): строка 1 — подпись строки и ГЛАВНАЯ сумма отчёта, строка
// 2 — две приглушённые цифры; всё остальное — по нажатию, на месте.
// Что главное и какие две цифры — решено для каждого отчёта отдельно, ниже.

/// Цифра второй строки компактной карточки (телефон).
@immutable
class ReportCardFigure {
  const ReportCardFigure(
    this.key, {
    this.label = '',
    this.negative = false,
    this.hideZero = false,
    this.plural,
  });

  /// Ключ колонки отчёта.
  final String key;

  /// Подпись перед числом, строчными: «поступило 27 900». Пусто — значение
  /// без подписи (дата, вид операции, способ).
  final String label;

  /// Сумма уменьшает итог (возвраты, расходы): «возвраты −1 500».
  final bool negative;

  /// Известный ноль не показывать — место следующей цифре («возвраты 0»
  /// уступает «5 платежей», как в макете). Неизвестное («—») показывается
  /// ВСЕГДА: спрятать его как ноль значило бы выдать незнание за ноль.
  final bool hideZero;

  /// Счётное слово (один, два, пять): «1 платёж», «3 платежа», «5 платежей».
  final (String, String, String)? plural;
}

/// Сводка карточки отчёта: главная сумма и цифры второй строки.
@immutable
class ReportCardSummary {
  const ReportCardSummary({
    required this.main,
    this.figures = const <ReportCardFigure>[],
    this.totalFigures,
    this.negativeMain = const <String>{},
    this.mainLabel,
    this.mainOf,
    this.mainWords = const <String, String>{},
  });

  /// Подпись у главной суммы из этой колонки: «выручка 1 400 сом».
  ///
  /// ЗАЧЕМ. В отчёте 15 справа — вклад (подпись над карточками «справа —
  /// вклад»), а у остатков («Не разложено по прайсу», «Возвраты без
  /// разбивки») вклада нет, и справа стояла их выручка голым числом. При
  /// скрытых ставках или выключенном модуле норм у всех услуг справа «—», и
  /// единственное число «1 400 сом» читалось как вклад единственной
  /// посчитанной услуги.
  final Map<String, String> mainWords;

  /// Главная колонка для особой строки (вместо [main]); `null` — по [main].
  /// «Возвраты без разбивки» — справа их возвраты («−1 800 сом»), а не «0
  /// сом» начисленного, которого у такой строки не бывает по устройству.
  final String? Function(ReportRow r)? mainOf;

  /// Кандидаты главной суммы по порядку: берётся первая колонка, которая
  /// есть в таблице и применима к строке (у разрезов разные колонки, а в
  /// реестре у операции заполнена одна из трёх). Пусто — суммы нет (журнал).
  final List<String> main;

  /// Кандидаты второй строки по порядку; показываются первые две, которые
  /// есть в таблице и применимы к строке.
  final List<ReportCardFigure> figures;

  /// Цифры под «Итого» закреплённой полосы; `null` — те же [figures] (из
  /// них берутся только суммируемые колонки).
  final List<ReportCardFigure>? totalFigures;

  /// Главные суммы, которые уменьшают итог (расход в реестре): «−300 сом».
  final Set<String> negativeMain;

  /// Что стоит справа, словами, — для подсказки над карточками; `null` —
  /// подпись главной колонки строчными без «, сом».
  final String? mainLabel;
}

const (String, String, String) _kPayments = ('платёж', 'платежа', 'платежей');
const (String, String, String) _kServices = ('услуга', 'услуги', 'услуг');
const (String, String, String) _kOps = ('операция', 'операции', 'операций');

/// Сводки карточек по id отчёта. Отчёт без записи — прежняя карточка со
/// всеми колонками.
const Map<String, ReportCardSummary> kReportCardSummaries =
    <String, ReportCardSummary>{
      // 1. Доходы — как в макете: справа чистые поступления дня, ниже
      // «поступило» и возвраты (нулевые уступают место числу платежей).
      // У разреза «По услугам» поступлений нет — начислено и число услуг.
      'income': ReportCardSummary(
        main: <String>['net'],
        mainOf: _refundsResidualMain,
        negativeMain: <String>{'refunds'},
        figures: <ReportCardFigure>[
          ReportCardFigure('received', label: 'поступило'),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure('checks', plural: _kPayments),
          ReportCardFigure('accrued', label: 'начислено'),
          ReportCardFigure('qty', plural: _kServices),
        ],
      ),
      // 2. Расходы — сумма; ниже наличными / безналичными (у списка — дата и
      // способ).
      'expenses': ReportCardSummary(
        main: <String>['amount'],
        figures: <ReportCardFigure>[
          ReportCardFigure('cash', label: 'наличными', hideZero: true),
          ReportCardFigure('noncash', label: 'безналичными', hideZero: true),
          ReportCardFigure('count', plural: _kOps),
          ReportCardFigure('day'),
          ReportCardFigure('method'),
        ],
      ),
      // 3. Движение денег — сальдо со знаком; ниже что пришло и что ушло.
      'cashflow': ReportCardSummary(
        main: <String>['saldo'],
        figures: <ReportCardFigure>[
          ReportCardFigure('received', label: 'поступило'),
          ReportCardFigure(
            'expenses',
            label: 'расходы',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure(
            'withdrawals',
            label: 'изъятия',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure('deposits', label: 'внесения', hideZero: true),
        ],
      ),
      // 4. Кассовый отчёт — по дням движение, по сменам остаток на конец
      // (уровень строки, не сумма); ниже расхождение и статус смены.
      'cashbook': ReportCardSummary(
        main: <String>['saldo', 'closing'],
        figures: <ReportCardFigure>[
          ReportCardFigure('received', label: 'приход'),
          ReportCardFigure(
            'expenses',
            label: 'расходы',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure('difference', label: 'расхождение'),
          ReportCardFigure('status'),
        ],
      ),
      // 5. По каждой смене — поступило за смену; ниже расхождение при
      // закрытии, расхождение пересчёта со снимком (если есть) и статус.
      'shifts': ReportCardSummary(
        main: <String>['received'],
        figures: <ReportCardFigure>[
          ReportCardFigure('difference', label: 'расхождение'),
          ReportCardFigure('drift', label: 'пересчёт − снимок', hideZero: true),
          ReportCardFigure('status'),
        ],
      ),
      // 6. По способам — чистыми (есть у каждой строки, и у возвратов в
      // разрезе «по видам»); ниже поступило и возвраты.
      'methods': ReportCardSummary(
        main: <String>['net'],
        figures: <ReportCardFigure>[
          ReportCardFigure('kind'),
          ReportCardFigure('received', label: 'поступило'),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure('checks', plural: _kPayments),
          // «доля 0 %» у «Возвратов без разбивки» (начислений нет по
          // устройству) ничего не говорит — точный ноль не показывается.
          ReportCardFigure('share', label: 'доля', hideZero: true),
        ],
      ),
      // 7. Возвраты — сумма возврата; ниже день и вид (полный, частичный).
      'refunds': ReportCardSummary(
        main: <String>['amount'],
        figures: <ReportCardFigure>[
          ReportCardFigure('day'),
          ReportCardFigure('kind'),
          ReportCardFigure('method'),
        ],
      ),
      // 8. Дебиторка — остаток долга; ниже дата и возраст долга.
      'receivables': ReportCardSummary(
        main: <String>['due'],
        figures: <ReportCardFigure>[
          ReportCardFigure('day'),
          ReportCardFigure('age'),
          ReportCardFigure('kind'),
        ],
        totalFigures: <ReportCardFigure>[
          ReportCardFigure('accrued', label: 'начислено'),
          ReportCardFigure('paid', label: 'оплачено'),
        ],
      ),
      // 9–10. Врачи и услуги — начислено; ниже вторая сторона пары
      // (в разрезе «врач × услуга»), число услуг и возвраты.
      'performers': ReportCardSummary(
        main: <String>['accrued'],
        mainOf: _refundsResidualMain,
        negativeMain: <String>{'refunds'},
        figures: <ReportCardFigure>[
          ReportCardFigure('cross'),
          ReportCardFigure('qty', plural: _kServices, hideZero: true),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          // «доля 0 %» у «Возвратов без разбивки» (начислений нет по
          // устройству) ничего не говорит — точный ноль не показывается.
          ReportCardFigure('share', label: 'доля', hideZero: true),
        ],
      ),
      // У «По услугам» со сравнением — ещё изменение к прошлому периоду
      // (колонка `accruedDiff`): на телефоне таблицы нет, и без этой цифры
      // в карточке изменение было бы видно только отметкой на графике.
      // Неизвестное («—») показывается, как всегда; колонки нет (сравнение
      // выключено, разрез «услуга × врач», остатки) — цифра пропускается.
      'services': ReportCardSummary(
        main: <String>['accrued'],
        mainOf: _refundsResidualMain,
        negativeMain: <String>{'refunds'},
        figures: <ReportCardFigure>[
          ReportCardFigure('cross'),
          ReportCardFigure('accruedDiff', label: 'к прошлому'),
          ReportCardFigure('qty', plural: _kServices, hideZero: true),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
          // «доля 0 %» у «Возвратов без разбивки» (начислений нет по
          // устройству) ничего не говорит — точный ноль не показывается.
          ReportCardFigure('share', label: 'доля', hideZero: true),
        ],
      ),
      // 11. Клиники — поступило; ниже способ или день пары, результат и
      // расходы.
      'clinics': ReportCardSummary(
        main: <String>['received'],
        figures: <ReportCardFigure>[
          ReportCardFigure('method'),
          ReportCardFigure('day'),
          ReportCardFigure('result', label: 'результат'),
          ReportCardFigure(
            'expenses',
            label: 'расходы',
            negative: true,
            hideZero: true,
          ),
          ReportCardFigure(
            'refunds',
            label: 'возвраты',
            negative: true,
            hideZero: true,
          ),
        ],
      ),
      // 12. Кассиры — поступило; ниже смена или день пары, наличными и
      // безналичными (как части полосы на графике).
      'cashiers': ReportCardSummary(
        main: <String>['received'],
        figures: <ReportCardFigure>[
          ReportCardFigure('shift'),
          ReportCardFigure('day'),
          ReportCardFigure('cash', label: 'наличными', hideZero: true),
          ReportCardFigure('noncash', label: 'безналичными', hideZero: true),
          ReportCardFigure('checks', plural: _kPayments),
        ],
      ),
      // 13. Реестр — у операции заполнена одна из трёх денежных колонок:
      // приход, расход (со знаком минус) или счёт в долг; ниже вид и время.
      'registry': ReportCardSummary(
        main: <String>['amount', 'inflow', 'outflow', 'debt'],
        negativeMain: <String>{'outflow'},
        mainLabel: 'сумма операции',
        figures: <ReportCardFigure>[
          ReportCardFigure('type'),
          ReportCardFigure('when'),
        ],
        totalFigures: <ReportCardFigure>[
          ReportCardFigure('outflow', label: 'расход', negative: true),
          ReportCardFigure('debt', label: 'в долг', hideZero: true),
        ],
      ),
      // 14. Аудит — сумм нет: описание, ниже время и сотрудник.
      'audit': ReportCardSummary(
        main: <String>[],
        figures: <ReportCardFigure>[
          ReportCardFigure('when'),
          ReportCardFigure('who'),
        ],
      ),
      // 15. Прибыльность услуг — вклад (граница печатается своей
      // оговоркой: «не более 46 190 сом»); у остатков вклада нет — справа их
      // чистая выручка. Ниже — выручка и изменение к прошлому периоду (нет
      // колонки — маржинальность, число услуг). Под «Итого» — выручка и
      // расходники: из них вклад и сложен.
      'service_kpi': ReportCardSummary(
        main: <String>['contribution', 'net'],
        mainWords: <String, String>{'net': 'выручка'},
        figures: <ReportCardFigure>[
          ReportCardFigure('net', label: 'выручка'),
          ReportCardFigure('contributionDiff', label: 'к прошлому'),
          ReportCardFigure('margin', label: 'маржинальность'),
          ReportCardFigure('qty', plural: _kServices, hideZero: true),
        ],
        totalFigures: <ReportCardFigure>[
          ReportCardFigure('net', label: 'выручка'),
          ReportCardFigure('materials', label: 'расходники'),
          ReportCardFigure('percent', label: 'процент врачам'),
        ],
      ),
      // 16. Отклонение цены от прайса — отклонение строки (со знаком); у
      // «своей услуги» его нет — справа сумма строки. Ниже — как сверилась
      // строка, документ и цена в строке против прайса.
      'price_deviation': ReportCardSummary(
        main: <String>['diffTotal', 'amount'],
        figures: <ReportCardFigure>[
          ReportCardFigure('state'),
          ReportCardFigure('document'),
          ReportCardFigure('linePrice', label: 'в строке'),
          ReportCardFigure('listPrice', label: 'в прайсе'),
        ],
        totalFigures: <ReportCardFigure>[
          ReportCardFigure('amount', label: 'сумма строк'),
        ],
      ),
    };

/// Сводка карточки отчёта [id]; `null` — карточка прежняя, со всеми
/// колонками.
ReportCardSummary? reportCardSummaryFor(String id) => kReportCardSummaries[id];

ReportColumn? _columnOf(List<ReportColumn> cols, String key) {
  for (final c in cols) {
    if (c.key == key) return c;
  }
  return null;
}

/// Главная колонка карточки строки [r]: первый кандидат сводки, который есть
/// в таблице и применим к строке; `null` — суммы справа нет.
ReportColumn? reportCardMainColumn(
  ReportRow r,
  List<ReportColumn> cols,
  ReportCardSummary s,
) {
  final special = s.mainOf?.call(r);
  if (special != null) {
    final c = _columnOf(cols, special);
    if (c != null && r.applies(special)) return c;
  }
  for (final k in s.main) {
    final c = _columnOf(cols, k);
    if (c != null && !c.primary && r.applies(k)) return c;
  }
  return null;
}

/// Строка «Возвраты без разбивки» (и её пары в разрезе «× услуга»): справа
/// — её возвраты.
String? _refundsResidualMain(ReportRow r) =>
    r.id == kUnallocatedRefundKey || r.id.startsWith('$kUnallocatedRefundKey|')
    ? 'refunds'
    : null;

/// Главная колонка итога: первый суммируемый кандидат сводки в таблице.
///
/// [totals] — итог, к которому подбирается главная графа: графа, не
/// применимая ни к одной его строке ([ReportTotals.isInapplicable]),
/// пропускается. Иначе поиск «без разбивки» в отчёте 15 закреплял внизу
/// «вклад» с пустым числом (а раньше — с «0»), хотя у найденной строки есть
/// только выручка.
ReportColumn? reportCardTotalColumn(
  List<ReportColumn> cols,
  ReportCardSummary s, {
  ReportTotals? totals,
}) {
  for (final k in s.main) {
    final c = _columnOf(cols, k);
    if (c == null || !c.summable) continue;
    if (totals != null && totals.isInapplicable(c.key)) continue;
    return c;
  }
  return null;
}

/// Подпись главной суммы словами: «чистые поступления».
String reportCardMainLabel(ReportColumn c) {
  var t = c.label;
  if (t.endsWith(', сом')) t = t.substring(0, t.length - ', сом'.length);
  return t.isEmpty ? t : t[0].toLowerCase() + t.substring(1);
}

/// Главная сумма текстом: «27 900 сом», расход — «−300 сом», неизвестно —
/// «—» (не ноль).
String reportCardMainText(ReportRow r, ReportColumn c, ReportCardSummary s) {
  final v = r[c.key];
  final word = s.mainWords[c.key];
  final text = (v is num && v > 0 && s.negativeMain.contains(c.key))
      ? '−${reportMoney(v, currency: c.type == ReportValueType.money)}'
      : reportCellText(r, c, currency: true);
  return word == null ? text : '$word $text';
}

String _pluralWord(num n, (String, String, String) forms) {
  final (one, few, many) = forms;
  if (n != n.roundToDouble()) return many;
  final i = n.round().abs();
  final m10 = i % 10, m100 = i % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

/// Цифра текстом. [v] `null` — «поступило —»: значения нет, и это не ноль.
/// Итог-граница — «не менее» ([partial]) или «не более» ([upper]); граница
/// в ячейке ([ReportBound]) печатается своей оговоркой.
String _figureText(
  ReportCardFigure f,
  ReportColumn c,
  Object? v, {
  bool partial = false,
  bool upper = false,
}) {
  final pre = v == null
      ? ''
      : (upper ? '$kReportAtMost ' : (partial ? '$kReportAtLeast ' : ''));
  final plural = f.plural;
  if (plural != null) {
    if (v is! num) return '${plural.$3} —';
    return '$pre${reportNumber(v)} ${_pluralWord(v, plural)}';
  }
  final String text;
  if (v == null) {
    text = '—';
  } else if (v is num && c.type == ReportValueType.money) {
    text = f.negative && v > 0
        ? '−${reportMoney(v)}'
        : reportMoney(v, signed: c.signed);
  } else {
    text = formatReportValue(v, c);
  }
  return f.label.isEmpty ? '$pre$text' : '${f.label} $pre$text';
}

/// Вторая строка карточки строки [r]: не больше двух цифр сводки, которые
/// есть в таблице и применимы к строке. Известный ноль с [hideZero]
/// уступает место следующей; неизвестное — «—» всегда.
List<String> reportCardFigureTexts(
  ReportRow r,
  List<ReportColumn> cols,
  ReportCardSummary s,
) {
  final main = reportCardMainColumn(r, cols, s);
  final title = cols.isEmpty ? '' : reportCellText(r, _primary(cols));
  final out = <String>[];
  for (final f in s.figures) {
    if (out.length == 2) break;
    final c = _columnOf(cols, f.key);
    if (c == null || c.primary || c == main || !r.applies(f.key)) continue;
    final v = r[f.key];
    if (f.hideZero && v is num && v == 0) continue;
    if (v is String && v.trim().isEmpty) continue;
    final text = _figureText(f, c, v);
    // Повтор заголовка («Возвраты без разбивки» и в паре) — не цифра.
    if (text == title) continue;
    out.add(text);
  }
  return out;
}

/// Цифры под «Итого» закреплённой полосы: суммируемые колонки сводки, не
/// больше двух — или все [ReportCardSummary.totalFigures], если сводка
/// назвала их явно; частичный итог — «не менее», неизвестный — «—».
///
/// Раньше предел два стоял и у явного списка: у «Прибыльности услуг» из
/// трёх слагаемых вклада полоса показывала два — «выручка · расходники →
/// вклад», и «процент врачам» молча пропадал из суммы, которая не
/// сходилась.
List<String> reportCardTotalFigureTexts(
  ReportTotals t,
  List<ReportColumn> cols,
  ReportCardSummary s,
) {
  final main = reportCardTotalColumn(cols, s, totals: t);
  final explicit = s.totalFigures;
  final limit = explicit?.length ?? 2;
  final out = <String>[];
  for (final f in explicit ?? s.figures) {
    if (out.length == limit) break;
    final c = _columnOf(cols, f.key);
    if (c == null || !c.summable || c == main) continue;
    // Не применима ни к одной строке — не «0» ([ReportColumn
    // .blankTotalIfNoneApply]).
    if (t.isInapplicable(f.key)) continue;
    final v = t[f.key];
    if (f.hideZero && v == 0 && !t.isPartial(f.key)) continue;
    out.add(
      _figureText(
        f,
        c,
        v,
        partial: t.isPartial(f.key),
        upper: t.isUpper(f.key),
      ),
    );
  }
  return out;
}

/// Главная сумма карточки — первая суммируемая денежная колонка.
ReportColumn? reportLeadColumn(List<ReportColumn> cols) {
  for (final c in cols) {
    if (c.type == ReportValueType.money && c.summable) return c;
  }
  for (final c in cols) {
    if (c.type == ReportValueType.money) return c;
  }
  return null;
}

ReportColumn _primary(List<ReportColumn> cols) {
  for (final c in cols) {
    if (c.primary) return c;
  }
  return cols.first;
}

/// Карточка строки отчёта (телефон).
///
/// Без [summary] — прежняя: заголовок — главная колонка, справа — первая
/// денежная сумма, ниже — все остальные колонки «подпись: значение»;
/// нажатие — расшифровка.
///
/// С [summary] — компактная (макет Phone.dc.html): строка 1 — подпись строки
/// и главная сумма отчёта (Manrope), строка 2 — не больше двух приглушённых
/// цифр. Нажатие раскрывает карточку на месте до всех колонок (прежнее
/// содержимое), и уже из раскрытой — «Операции строки» (расшифровка).
/// Раньше нажатие сразу открывало расшифровку; теперь до неё на один шаг
/// больше, зато список дней на телефоне снова читается.
class ReportRowCard extends StatelessWidget {
  const ReportRowCard({
    super.key,
    required this.row,
    required this.columns,
    required this.onTap,
    this.summary,
    this.expanded = false,
    this.onToggle,
    this.todayIso,
  });

  final ReportRow row;
  final List<ReportColumn> columns;

  /// Сегодня (ISO): карточка этого дня подписана «03.12.2026 · сегодня».
  final String? todayIso;

  /// Подпись карточки: у дня-сегодня — «· сегодня», как в макете телефона.
  String _title(ReportColumn primary) {
    final t = reportCellText(row, primary);
    final today = todayIso;
    if (today != null &&
        primary.type == ReportValueType.date &&
        row[primary.key] == today) {
      return '$t · сегодня';
    }
    return t;
  }

  /// Расшифровка строки (операции или подробности).
  final void Function(ReportRow) onTap;

  /// Сводка компактной карточки; `null` — прежняя карточка.
  final ReportCardSummary? summary;

  /// Компактная карточка раскрыта до всех колонок.
  final bool expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    if (s != null) return _compact(context, s);
    final r = row;
    final primary = _primary(columns);
    final lead = reportLeadColumn(columns);
    final strike = r.voided ? TextDecoration.lineThrough : null;
    final leadApplies = lead != null && r.applies(lead.key);
    // Неприменимые колонки (у возврата нет «Прихода») не показываются вовсе;
    // неизвестные — показываются «—»: это не ноль.
    final rest = <ReportColumn>[
      for (final c in columns)
        if (c != primary && (c != lead || !leadApplies) && r.applies(c.key)) c,
    ];
    final tappable = r.drill != null || r.details != null;
    final card = Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: context.fc.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: context.fc.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  reportCellText(r, primary),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontVariations: AppTypography.weight(FontWeight.w800),
                    fontSize: 14.5,
                    color: r.voided ? context.fc.muted : context.fc.ink,
                    decoration: strike,
                  ),
                ),
              ),
              if (leadApplies) ...[
                const SizedBox(width: 10),
                Text(
                  reportCellText(r, lead, currency: true),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontVariations: AppTypography.weight(FontWeight.w800),
                    fontSize: 14.5,
                    color: r.voided ? context.fc.muted : context.fc.ink,
                    decoration: strike,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (tappable)
                Padding(
                  padding: EdgeInsets.only(left: 4, top: 1),
                  child: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: context.fc.muted,
                  ),
                ),
            ],
          ),
          if (leadApplies)
            Text(
              lead.label,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 11, color: context.fc.muted),
            ),
          if (rest.isNotEmpty) const SizedBox(height: 6),
          ..._columnLines(context, rest),
          ..._marks(context),
        ],
      ),
    );
    if (!tappable) return card;
    return Semantics(
      button: true,
      label: r.voided ? 'Погашенная строка' : null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppColors.rField),
          onTap: () => onTap(r),
          child: card,
        ),
      ),
    );
  }

  /// Колонки строкой «подпись — значение» (прежнее содержимое карточки).
  List<Widget> _columnLines(BuildContext context, List<ReportColumn> cols) {
    final r = row;
    final strike = r.voided ? TextDecoration.lineThrough : null;
    return <Widget>[
      for (final c in cols)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 5,
                child: Text(
                  // Число уже несёт «сом» — в подписи он лишний: раньше
                  // «Начислено, сом … 59 500 сом», и подпись переносилась.
                  c.type == ReportValueType.money && c.label.endsWith(', сом')
                      ? c.label.substring(0, c.label.length - ', сом'.length)
                      : c.label,
                  style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 6,
                child: Text(
                  reportCellText(r, c, currency: true),
                  textAlign: c.isNumeric ? TextAlign.end : TextAlign.start,
                  style: _signedColor(
                    context,
                    r,
                    c,
                    _cellStyleOf(context).copyWith(
                      fontSize: 12.5,
                      color: r.voided ? context.fc.muted : context.fc.ink,
                      decoration: strike,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  /// Пометки строки (погашено, данные неполные) — и в свёрнутой карточке:
  /// погашенное должно быть видно сразу, а не после раскрытия.
  List<Widget> _marks(BuildContext context) {
    final r = row;
    final marks = <String>[
      if (r.voided)
        'погашено — не в итогах'
            '${(r.voidReason ?? '').isEmpty ? '' : ': ${r.voidReason}'}',
      for (final m in r.marks)
        if (!m.startsWith('погашено')) m,
    ];
    if (marks.isEmpty) return const <Widget>[];
    return <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final m in marks)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: r.voided ? context.fc.redBg : context.fc.amberBg,
                  borderRadius: BorderRadius.circular(AppColors.rPill),
                ),
                child: Text(
                  m,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontVariations: AppTypography.weight(FontWeight.w700),
                    // См. строку таблицы: текстовые ступени палитры, не
                    // цвет значка (#E0962A на #FFF4E2 — 2,3:1).
                    color: r.voided
                        ? ChartPalette.of(context).badText
                        : ChartPalette.of(context).warnText,
                  ),
                ),
              ),
          ],
        ),
      ),
    ];
  }

  /// Главная сумма карточки справа. Граница — словом НАД числом: «не более
  /// 152 494 сом» одной строкой занимало около 170 px из 360, и названию
  /// услуги оставалось ~110 px — «Фиброэластом|етрия печени (» ломалось
  /// посреди слова, а две консультации («первичная» / «повторная»)
  /// обрезались до одинакового «Консультация гепатолога п…». Столбиком
  /// столбец не шире точного числа.
  Widget _mainValue(
    BuildContext context,
    ReportCardSummary s,
    ReportColumn main,
    Color ink,
    TextDecoration? strike,
  ) {
    final r = row;
    final style = _signedColor(
      context,
      r,
      main,
      ChartText.number(15, color: ink),
    ).copyWith(decoration: strike);
    final v = r[main.key];
    if (v is ReportBound && v.reason == null) {
      final word = s.mainWords[main.key];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            word == null ? v.word : '$word ${v.word}',
            style: ChartText.body(
              11,
              color: style.color ?? context.fc.sub,
            ).copyWith(decoration: strike),
          ),
          // Тем же форматом, что [reportCardMainText]: «152 494 сом».
          Text(formatReportValue(v.value, main, currency: true), style: style),
        ],
      );
    }
    return Text(reportCardMainText(r, main, s), style: style);
  }

  Widget _compact(BuildContext context, ReportCardSummary s) {
    final r = row;
    final primary = _primary(columns);
    final main = reportCardMainColumn(r, columns, s);
    final figures = reportCardFigureTexts(r, columns, s);
    final strike = r.voided ? TextDecoration.lineThrough : null;
    final ink = r.voided ? context.fc.muted : context.fc.ink;
    final tappable = r.drill != null || r.details != null;
    final subStyle = ChartText.body(12, color: context.fc.sub, tabular: true);
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  _title(primary),
                  maxLines: expanded ? null : 2,
                  overflow: expanded ? null : TextOverflow.ellipsis,
                  style: ChartText.body(
                    14,
                    color: ink,
                    weight: FontWeight.w700,
                    tabular: true,
                  ).copyWith(decoration: strike),
                ),
              ),
              if (main != null) ...[
                const SizedBox(width: 10),
                _mainValue(context, s, main, ink, strike),
              ],
              const SizedBox(width: 2),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
                color: context.fc.muted,
              ),
            ],
          ),
          if (figures.isNotEmpty) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(right: 22),
              // Как в макете: первая цифра слева, вторая — у правого края,
              // под главной суммой. Не помещаются рядом — вторая уходит
              // строкой ниже.
              //
              // Без многоточия: число, обрезанное «…», читается меньшим.
              // Раньше каждой цифре доставалась половина строки (два
              // Flexible) с обрезкой, и на телефоне 360 px «к прошлому
              // −1 368 000» печаталось «к прошлому −1 368 …» — падение на
              // 1 368 сом вместо 1 368 000, а «безналичными 160 000» —
              // «безналичными 160 0…». Тот же дефект закреплённого «Итого»
              // уже был исправлен (`_PinnedTotals`, report_view.dart); разряды
              // и так неразрывны (NumberFormat('ru')).
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                runSpacing: 2,
                children: [
                  Text(figures.first, style: subStyle),
                  if (figures.length > 1)
                    Text(figures[1], textAlign: TextAlign.end, style: subStyle),
                ],
              ),
            ),
          ],
          ..._marks(context),
        ],
      ),
    );
    final toggle = Semantics(
      button: true,
      label: r.voided ? 'Погашенная строка' : null,
      hint: expanded ? 'Свернуть' : 'Показать все колонки',
      child: InkWell(
        borderRadius: BorderRadius.circular(AppColors.rField),
        onTap: onToggle,
        child: head,
      ),
    );
    final rest = <ReportColumn>[
      for (final c in columns)
        if (c != primary && r.applies(c.key)) c,
    ];
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: context.fc.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(
          color: expanded ? context.fc.accent : context.fc.line,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            toggle,
            if (expanded) ...[
              Divider(height: 1, color: context.fc.line2),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _columnLines(context, rest),
                ),
              ),
              if (tappable)
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                    child: TextButton.icon(
                      onPressed: () => onTap(r),
                      icon: const Icon(Icons.chevron_right, size: 18),
                      iconAlignment: IconAlignment.end,
                      label: Text(
                        r.drill != null ? 'Операции строки' : 'Подробнее',
                      ),
                    ),
                  ),
                )
              else
                const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

/// Итоги карточкой: группы (подытог) и весь отчёт.
class ReportTotalsCard extends StatelessWidget {
  const ReportTotalsCard({
    super.key,
    required this.label,
    required this.totals,
    required this.columns,
    this.grand = false,
  });

  final String label;
  final ReportTotals totals;
  final List<ReportColumn> columns;
  final bool grand;

  @override
  Widget build(BuildContext context) {
    // Графа, не применимая ни к одной строке итога, — без строки, а не
    // подписью с пустым числом ([ReportColumn.blankTotalIfNoneApply]).
    final sums = columns
        .where((c) => c.summable && !totals.isInapplicable(c.key))
        .toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: grand ? context.fc.accentBg : context.fc.line2,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(
          color: grand
              ? context.fc.accentFg.withValues(alpha: 0.4)
              : context.fc.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontVariations: AppTypography.weight(FontWeight.w800),
              color: context.fc.ink,
            ),
          ),
          for (final c in sums)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      c.label,
                      style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                    ),
                  ),
                  Text(
                    formatReportTotal(totals, c, currency: true),
                    style: _cellStyleOf(context).copyWith(
                      fontWeight: FontWeight.w800,
                      fontVariations: AppTypography.weight(FontWeight.w800),
                      fontSize: 13,
                      color: totals.isPartial(c.key) || totals.isUpper(c.key)
                          ? ChartPalette.of(context).warnText
                          : context.fc.ink,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Телефон: строки карточками, группы — заголовками с подытогом.
class ReportCardsView extends StatefulWidget {
  const ReportCardsView({
    super.key,
    required this.table,
    required this.onRowTap,
    this.header,
    this.empty,
    this.summary,
    this.todayIso,
  });

  final ReportTable table;
  final void Function(ReportRow) onRowTap;

  /// Сегодня (ISO) — карточка этого дня подписана «· сегодня».
  final String? todayIso;

  /// Шапка отчёта (фильтры, поиск, итоги) — прокручивается вместе со
  /// строками: на телефоне закреплённая шапка съела бы весь экран.
  final Widget? header;

  /// Что показать вместо строк, когда их нет (с честной причиной).
  final Widget? empty;

  /// Сводка компактных карточек ([reportCardSummaryFor]); `null` — прежние
  /// карточки со всеми колонками.
  final ReportCardSummary? summary;

  @override
  State<ReportCardsView> createState() => _ReportCardsViewState();
}

class _ReportCardsViewState extends State<ReportCardsView> {
  // Раскрытые карточки — здесь, а не в самой карточке: список ленивый, и
  // карточка, ушедшая за край экрана, иначе сворачивалась бы сама.
  final Set<String> _open = <String>{};

  /// Подсказка над карточками: что за сумма справа и что даёт нажатие.
  String? _hint(ReportTable t, ReportCardSummary s) {
    String? what = s.mainLabel;
    if (what == null) {
      for (final k in s.main) {
        final c = _columnOf(t.columns, k);
        if (c == null) continue;
        what = reportCardMainLabel(c);
        if (c.type == ReportValueType.money) what = '$what, сом';
        break;
      }
    }
    return what == null
        ? 'нажмите строку — все колонки'
        : 'справа — $what · нажмите строку — все колонки';
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.table;
    final s = widget.summary;
    final header = widget.header;
    final empty = widget.empty;
    // Отчёт по дням без выбранной сортировки и группировки — от свежих
    // дней к старым, как в макете телефона: раньше сверху стоял первый день
    // периода, а сегодняшний — в самом низу ленты.
    final primary = t.columns.where((c) => c.primary).firstOrNull;
    final newestFirst =
        t.view.sortKey == null &&
        t.groupColumn == null &&
        primary?.type == ReportValueType.date;
    final lines = empty != null
        ? const <ReportLine>[]
        : (newestFirst ? t.lines.reversed.toList() : t.lines);
    final hint = s == null || lines.isEmpty ? null : _hint(t, s);
    // Шапка и сообщение «ничего не найдено» — ОДНИМ элементом списка, шапка
    // всегда первым ребёнком колонки (поле поиска не теряет фокус). Раньше
    // сообщение было отдельным элементом: под высокой шапкой с плитками и
    // графиком список его не строил, и под полем поиска было пусто.
    final lead = header == null ? (empty == null ? 0 : 1) : 1;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      itemCount: lines.length + lead,
      itemBuilder: (context, index) {
        if (header != null && index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              ?empty,
              if (hint != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
                  child: Text(
                    hint,
                    style: ChartText.body(12, color: context.fc.sub),
                  ),
                ),
            ],
          );
        }
        if (empty != null && index == lead - 1) return empty;
        final line = lines[index - lead];
        switch (line.kind) {
          case ReportLineKind.group:
            final g = line.totals!;
            return Padding(
              padding: const EdgeInsets.fromLTRB(2, 14, 2, 6),
              child: Text(
                '${line.label}  ·  ${g.count + g.voidedCount}',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontVariations: AppTypography.weight(FontWeight.w800),
                  fontSize: 13.5,
                  color: context.fc.accentFg,
                ),
              ),
            );
          case ReportLineKind.subtotal:
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: t.hasSummable
                  ? ReportTotalsCard(
                      label: 'Итого: ${line.label}',
                      totals: line.totals!,
                      columns: t.columns,
                    )
                  : const SizedBox.shrink(),
            );
          case ReportLineKind.row:
            final row = line.row!;
            final open = _open.contains(row.id);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ReportRowCard(
                row: row,
                columns: t.columns,
                onTap: widget.onRowTap,
                summary: s,
                todayIso: widget.todayIso,
                expanded: open,
                onToggle: () => setState(() {
                  if (!_open.remove(row.id)) _open.add(row.id);
                }),
              ),
            );
        }
      },
    );
  }
}
