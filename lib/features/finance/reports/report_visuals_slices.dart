import '../../../core/charts/chart_tone.dart';
import '../../../core/utils/date_range.dart';
import '../../audit/domain/audit_entry.dart' show auditModuleLabel;
import '../domain/finance_ledger.dart'
    show
        kSecAdjustments,
        kSecExpenses,
        kSecInvoices,
        kSecPayments,
        kSecRefunds,
        kSecWithdrawals,
        kUnallocatedRefundKey,
        kUnlinkedKey,
        kLedgerSectionLabels;
import '../domain/ledger_operation.dart' show LedgerOpType, kLedgerOpTypeLabels;
import 'report_engine.dart';
import 'report_service_change.dart';
import 'report_visuals.dart';

/// Наглядная часть отчётов-разрезов и журналов (PLAN.md §5, отчёты 9–14):
/// по врачам, по услугам, по клиникам, по кассирам, реестр, аудит.
///
/// Те же правила, что у «Доходов» (`report_visuals_money.dart`): числа —
/// ТОЛЬКО из ячеек показанной таблицы и её итогов, своих денежных формул
/// здесь нет. Сумма полос, клеток и столбцов равна «Итого» таблицы — это
/// проверяет `test/rv_slices_visuals_test.dart`.
///
/// Чего здесь сознательно НЕТ:
///  * графика из одной полосы. Одна клиника или один кассир — это плитки:
///    единственная полоса во всю ширину ничего не сравнивает, а выглядит
///    как «рекорд»;
///  * графы «Операций» отчёта «По кассирам» на графике: в ней погашенные
///    операции и счета в долг, рядом с «Поступило» она читалась бы как
///    «работа кассира»;
///  * «Средней услуги» плиткой (была в макете «По врачам»): «Итого»
///    начисленного включает остаток «сумма чека ≠ сумма строк» БЕЗ
///    количества, и частное двух итогов завышало бы цену. Средняя цена
///    строки — из колонки отчёта, приглушённым текстом в рейтинге услуг.
final Map<String, ReportVisualEntry> kSliceVisuals =
    <String, ReportVisualEntry>{
      'performers': const ReportVisualEntry(performersVisual),
      'services': const ReportVisualEntry(servicesVisual),
      'clinics': const ReportVisualEntry(clinicsVisual),
      'cashiers': const ReportVisualEntry(cashiersVisual),
      'registry': const ReportVisualEntry(registryVisual),
      'audit': const ReportVisualEntry(auditVisual),
    };

// ─────────────────────────────────────────────────────────────────────────────
// Общее
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _pay = <String>{kSecPayments};
const Set<String> _ref = <String>{kSecRefunds};
const Set<String> _exp = <String>{kSecExpenses};
const Set<String> _payInv = <String>{kSecPayments, kSecInvoices};
const Set<String> _slice = <String>{kSecPayments, kSecInvoices, kSecRefunds};

/// «2 исполнителя», «5 услуг».
String _plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

/// «83 %» — доля [part] от [base]; база не положительна — `null`.
String? _pct(num part, num base) => base > 0
    ? '${reportNumber(double.parse((part / base * 100).toStringAsFixed(0)))} %'
    : null;

String _fmt(num v, ReportValueType type) => type == ReportValueType.money
    ? reportMoney(v, currency: true)
    : reportNumber(v);

/// Сумма известных значений; все неизвестны — `null`; значений нет — 0.
///
/// ЗАЧЕМ ТАК, А НЕ «null, если хоть одно неизвестно». Итог таблицы
/// складывает известное и помечает «не менее»; точка графика, обнулённая
/// из-за одной неизвестной строки, выбросила бы известную часть, и сумма
/// графика разошлась бы с «Итого».
///
/// Раньше здесь было сказано, что неизвестность приходит разделом целиком.
/// Это больше не так: при усечённом разделе строка без найденных операций
/// — «—», а её соседи известны (правило `_foundOr` определений). Сумма с
/// такой строкой — нижняя граница: вызывающий обязан это сказать (клетка
/// «Прочие» — [HeatValue.partial], стопка — «Всего не менее …»).
num? _sum(Iterable<num?> values) {
  num s = 0;
  var known = 0, unknown = 0;
  for (final v in values) {
    if (v == null) {
      unknown++;
    } else {
      s += v;
      known++;
    }
  }
  if (known == 0 && unknown > 0) return null;
  return chartSumOf(<num?>[s]).value;
}

/// Часть стопки за точку: сумма ячеек строк этой сущности. Строк у неё в
/// этой точке нет — ноль ТОЛЬКО при полных данных. Раньше при сбое
/// «Платежей» кассир, у которого в тот день был лишь возврат, получал в
/// стопке «Поступило» честный на вид 0, и график вместо «не посчитано»
/// рисовал день как известный.
num? _part(Iterable<num?> values, {required bool zeroWhenEmpty}) =>
    values.isEmpty ? (zeroWhenEmpty ? 0 : null) : _sum(values);

/// Устойчиво по убыванию; неизвестные — в конце.
List<RankedEntry> _ranked(List<RankedEntry> list) {
  final idx = <RankedEntry, int>{
    for (var i = 0; i < list.length; i++) list[i]: i,
  };
  return list..sort((a, b) {
    final x = compareReportValues(a.value, b.value, ascending: false);
    return x != 0 ? x : idx[a]!.compareTo(idx[b]!);
  });
}

/// Пометки о неполноте разделов для графиков БЕЗ календаря (рейтинги,
/// тепловые карты, полосы): штриховки дней там нет — неизвестное стоит
/// «—» без полосы, а неполное — «не меньше показанного».
List<ReportChartNote> _sectionNotes(
  ReportVisualInput input,
  Map<String, String> effect,
) {
  final c = input.completeness;
  final out = <ReportChartNote>[];
  for (final e in effect.entries) {
    final name = kLedgerSectionLabels[e.key] ?? e.key;
    if (c.isFailed(e.key)) {
      out.add(
        ReportChartNote(
          '«$name» не загрузились — ${e.value} показаны «—», полос нет. '
          'Это не ноль.',
          kind: ReportNoteKind.failed,
        ),
      );
    } else if (c.isPartial(e.key)) {
      out.add(
        ReportChartNote(
          '«$name»: прочитаны не все документы — ${e.value} не меньше '
          'показанных.',
        ),
      );
    }
  }
  return out;
}

/// Поиск: на графике только найденные строки, доли — от найденного.
ReportChartNote? _searchNote(ReportVisualInput input, String what) {
  if (!input.searching) return null;
  final t = input.table;
  return ReportChartNote(
    'Поиск «${t.view.query.trim()}»: на графике только найденные $what '
    '(${t.rowCount} из ${t.sourceCount}) — доли от найденного.',
    kind: ReportNoteKind.info,
  );
}

/// Вместо графика — слова: строк нет или весь ряд не посчитан.
ReportChartProblem? _problemOf(
  ReportVisualInput input,
  List<num?> values,
  Set<String> sections, {
  required String what,
  required String empty,
}) {
  if (values.isEmpty) {
    if (input.searching) {
      return const ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: 'По запросу строк нет — графику нечего показать',
      );
    }
    // Строк нет, потому что раздел не загрузился, — это не «операций не
    // было»: пустая таблица при сбое читалась бы как спокойный период.
    if (!sectionsFailed(input.completeness, sections)) {
      // Строки спрятал отбор (кассир, вид, способ, услуга) — это не «за
      // период операций нет». Раньше отбор «Кассир: k3» + «Возвраты» в
      // отчёте «По клиникам» давал «За период операций нет», хотя возврат
      // у другого кассира был. Разрез («view») — не отбор. Так же уже
      // говорит `_emptyProblem` денежных отчётов.
      final filtered = input.filters.entries.any(
        (e) => e.key != 'view' && e.value != null,
      );
      return ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: filtered
            ? 'С выбранным отбором строк нет — графику нечего показать'
            : empty,
      );
    }
  } else if (!values.every((v) => v == null)) {
    return null;
  }
  final failed = sections.where(input.completeness.isFailed).toList();
  return ReportChartProblem(
    kind: ReportProblemKind.failed,
    title: '$what не посчитано',
    message:
        '${failed.isEmpty ? 'Данные' : sectionNames(failed)} не '
        'загрузились — это НЕ ноль. Цифры появятся, когда раздел '
        'загрузится.',
  );
}

/// Плитка из итога колонки [col] показанной таблицы.
ReportFigureSpec _tile(
  ReportVisualInput input,
  String col,
  String label,
  Set<String> sections, {
  ReportValueType type = ReportValueType.money,
  bool signed = false,
  String? sub,
}) => ReportFigureSpec(
  label: label,
  value: totalValue(input.table, col, input.completeness, sections),
  partial: totalPartial(input.table, col, input.completeness, sections),
  type: type,
  signed: signed,
  sub: sub,
);

/// Денежная графа отчёта: подпись, смысловой цвет и разделы, от которых
/// она зависит.
class _Measure {
  const _Measure(
    this.key,
    this.label,
    this.tone,
    this.sections, {
    this.signed = false,
  });

  final String key;
  final String label;
  final ChartTone tone;
  final Set<String> sections;
  final bool signed;
}

/// Ряды стопки «по людям / по клиникам»: первые пять — своим цветом, хвост
/// и «не указано» — серым «Прочие».
///
/// Цвет — у сущности, а не у места в стопке: порядок — по итогу графы за
/// ВЕСЬ отчёт, а он одинаков в разрезах «по сменам» и «по дням» (строки
/// делят те же операции). Переключил разрез — кассир остался своего цвета.
/// «Не указано» («Автор не указан», «Клиника не указана») цвета сущности не
/// получает никогда: это не человек и не филиал.
class _Stack {
  _Stack(this.series, this._groupOf);

  final List<ReportSeries> series;
  final Map<String, String> _groupOf;

  String keyOf(String entity) => _groupOf[entity] ?? 'other';
}

_Stack _stackOf({
  required Map<String, num> totals,
  required Map<String, String> labels,
  required bool Function(String entity) unspecified,
  int top = 5,
}) {
  final named = totals.keys.where((k) => !unspecified(k)).toList()
    ..sort((a, b) {
      final x = totals[b]!.compareTo(totals[a]!);
      return x != 0
          ? x
          : (labels[a] ?? a).toLowerCase().compareTo(
              (labels[b] ?? b).toLowerCase(),
            );
    });
  final none = totals.keys.where(unspecified).toList();
  // Хвост из одного не сворачивается: «Прочие (1)» прятало бы одну
  // сущность за безликой подписью.
  final shown = named.length <= top + 1 ? named : named.take(top).toList();
  final tail = named.length - shown.length;
  final group = <String, String>{};
  final series = <ReportSeries>[];
  for (var i = 0; i < shown.length; i++) {
    group[shown[i]] = 'e$i';
    series.add(
      ReportSeries('e$i', labels[shown[i]] ?? shown[i], categoricalTone(i)),
    );
  }
  if (tail > 0 || none.isNotEmpty) {
    final noneLabel = none.isEmpty ? null : (labels[none.first] ?? '—');
    final label = tail > 0
        ? (noneLabel == null
              ? 'Прочие ($tail)'
              : 'Прочие ($tail) и «$noneLabel»')
        : noneLabel!;
    series.add(ReportSeries('other', label, ChartTone.other));
  }
  return _Stack(series, group);
}

/// Пояснение под стопкой: цвет — у сущности, хвост — «Прочие» (только если
/// он есть).
String _stackFooter(_Stack stack, String who) {
  final named = stack.series.where((s) => s.key != 'other').length;
  final other = stack.series.any((s) => s.key == 'other');
  if (named <= 1 && !other) return '';
  return 'Цвет закреплён за $who, а не за местом в столбце'
      '${other ? '; остальные и неуказанные — серым «Прочие»' : ''}. ';
}

/// Точка календаря для дня вне календаря периода (строка позже сегодня или
/// без даты): на графике она всё равно есть — иначе сумма разошлась бы с
/// «Итого».
CalendarSlot _extraDay(String iso) {
  final d = iso.isEmpty ? null : DateTime.tryParse(iso);
  if (d == null) {
    return CalendarSlot(
      key: iso.isEmpty ? '~nodate' : iso,
      axisLabel: iso.isEmpty ? 'без даты' : iso,
      title: iso.isEmpty ? 'Дата неизвестна' : iso,
      running: false,
    );
  }
  // «Сегодня» — следующий день: день вне календаря периода (позже
  // сегодня) не идёт и не должен подписываться «сегодня».
  final cal = reportCalendar(
    DateRange(d, d),
    DateTime(d.year, d.month, d.day + 1),
    ReportTimeUnit.day,
  );
  return CalendarSlot(
    key: iso,
    axisLabel: cal.isEmpty ? iso : cal.first.axisLabel,
    title: cal.isEmpty ? iso : cal.first.title,
    running: false,
  );
}

/// Стопка по НЕПРЕРЫВНОМУ календарю из нескольких строк на день (кассир ×
/// день, клиника × день, записи журнала): часть ряда — сумма ячеек его
/// строк за день.
///
/// [timeSlotsFromRows] здесь не годится: он ждёт одну строку на точку, и
/// вторая строка того же дня молча заменила бы первую.
///
/// * День без строк — ноль, только если [zeroWhenEmpty] (разделы ряда
///   загружены полностью), иначе `null` — штриховка «не загрузилось».
/// * [unknownDay] — день заведомо не прочитан (журнал усечён раньше него).
/// * Поиск — календарь не достраивается: на графике только найденные дни.
List<ColumnSlotSpec> _stackedCalendar({
  required ReportVisualInput input,
  required List<ReportRow> rows,
  required String Function(ReportRow r) dayOf,
  required _Stack stack,
  required String Function(ReportRow r) entityOf,
  required num? Function(ReportRow r) valueOf,
  required bool zeroWhenEmpty,
  required ReportValueType type,
  bool Function(String day)? unknownDay,
}) {
  final byDay = <String, List<ReportRow>>{};
  for (final r in rows) {
    (byDay[dayOf(r)] ??= <ReportRow>[]).add(r);
  }
  final calendar = input.searching
      ? <CalendarSlot>[]
      : reportCalendar(input.ctx.range, input.ctx.today, ReportTimeUnit.day);
  final inCal = <String>{for (final s in calendar) s.key};
  final extra = <CalendarSlot>[
    for (final d in byDay.keys)
      if (!inCal.contains(d)) _extraDay(d),
  ];
  int order(CalendarSlot s) => s.key == '~nodate' ? 1 : 0;
  final all = <CalendarSlot>[...calendar, ...extra]
    ..sort((a, b) {
      final o = order(a).compareTo(order(b));
      return o != 0 ? o : a.key.compareTo(b.key);
    });
  final keys = <String>[for (final s in stack.series) s.key];
  return <ColumnSlotSpec>[
    for (final s in all)
      () {
        final dayRows = byDay[s.key == '~nodate' ? '' : s.key];
        final List<num?> above;
        if (dayRows == null || dayRows.isEmpty) {
          final unknown = (unknownDay?.call(s.key) ?? false) || !zeroWhenEmpty;
          above = <num?>[for (final _ in keys) unknown ? null : 0];
        } else {
          above = <num?>[
            for (final k in keys)
              _part(<num?>[
                for (final r in dayRows)
                  if (stack.keyOf(entityOf(r)) == k) valueOf(r),
              ], zeroWhenEmpty: zeroWhenEmpty),
          ];
        }
        final total = _sum(above);
        return ColumnSlotSpec(
          key: s.key,
          axisLabel: s.axisLabel,
          title: s.title,
          rowId: dayRows != null && dayRows.length == 1
              ? dayRows.first.id
              : null,
          above: above,
          running: s.running,
          tip: <ReportTipLine>[
            if (above.every((v) => v == null))
              const ReportTipLine('Не прочитано — это не ноль', strong: true)
            else ...[
              // Часть стопки неизвестна (кассир без найденных операций при
              // усечённом разделе) — «Всего» — нижняя граница.
              ReportTipLine(
                'Всего ${total == null ? '—' : '${above.contains(null) ? 'не менее ' : ''}${_fmt(total, type)}'}',
                strong: true,
              ),
              for (var i = 0; i < keys.length; i++)
                if (above[i] == null || above[i] != 0)
                  ReportTipLine(
                    '${stack.series[i].label}: '
                    '${above[i] == null ? '—' : _fmt(above[i]!, type)}',
                  ),
            ],
            if (s.running) const ReportTipLine('ещё идёт — цифра вырастет'),
          ],
        );
      }(),
  ];
}

// ─────────────────────────────────────────────────────────────────────────────
// 9–10. По врачам и по услугам
// ─────────────────────────────────────────────────────────────────────────────

/// Разделы начислений в строках отчётов 9–10 — по отбору «Начисления»:
/// при «Прямых продажах» счетов в строках нет, при «Счетах в долг» — продаж.
Set<String> _accrualSections(ReportVisualInput input) =>
    switch (input.filters['accrual']) {
      'sale' => _pay,
      'invoice' => const <String>{kSecInvoices},
      _ => _payInv,
    };

/// Строка-остаток разреза: «Без исполнителя» / «Не разложено по прайсу».
/// Ключ ledger — пустая строка, а id строки отчёта — `~unlinked`.
bool _unlinked(String key) => key == kUnlinkedKey || key == '~unlinked';

/// «Возвраты без разбивки»: возврат без строк чека.
bool _unallocated(String key) => key == kUnallocatedRefundKey;

bool _residualKey(String key) => _unlinked(key) || _unallocated(key);

/// Ключи пары «врач × услуга» из id строки (`исполнитель|услуга`).
(String, String) _pairOf(String id) {
  final i = id.indexOf('|');
  return i < 0 ? (id, '') : (id.substring(0, i), id.substring(i + 1));
}

/// Отчёт «По врачам (исполнителям)».
ReportVisual? performersVisual(ReportVisualInput input) =>
    _sliceVisual(input, byService: false);

/// Отчёт «По услугам».
ReportVisual? servicesVisual(ReportVisualInput input) =>
    _sliceVisual(input, byService: true);

ReportVisual? _sliceVisual(ReportVisualInput input, {required bool byService}) {
  if (input.data.isUnavailable) return null;
  final cross = input.filters['view'] == 'cross';
  final rows = input.liveRows.toList();
  final found = input.searching ? 'по найденным строкам' : null;
  // Услуга, по которой в этом периоде начислений нет (строка изменения к
  // прошлому периоду), — не «вид услуг» этого периода.
  final entities = <String>{
    for (final r in rows)
      if (!_residualKey(cross ? _pairOf(r.id).$1 : r.id) &&
          !isGoneServiceRow(r))
        cross ? _pairOf(r.id).$1 : r.id,
  }.length;
  final entityWord = byService
      ? '${_plural(entities, 'вид', 'вида', 'видов')} услуг: $entities'
      : 'исполнителей: $entities';

  // Возвраты без разбивки — словами под плиткой «Возвраты»: их нельзя
  // отнести ни к врачу, ни к услуге, и это видно сразу.
  final unallocated = _sum(<num?>[
    for (final r in rows)
      if (_unallocated(cross ? _pairOf(r.id).$1 : r.id)) cellNum(r, 'refunds'),
  ]);
  // У скольких врачей (услуг) были возвраты — как в макете «Возвраты 8 300 ·
  // по 3 врачам»: одна сумма не говорит, разовый это случай или массовый.
  // Остатки («без исполнителя», «без разбивки») — не врачи и не услуги.
  final withRefunds = <String>{
    for (final r in rows)
      if (!_residualKey(cross ? _pairOf(r.id).$1 : r.id) &&
          (cellNum(r, 'refunds') ?? 0) > 0)
        cross ? _pairOf(r.id).$1 : r.id,
  }.length;
  final refundsSub = <String>[
    if (withRefunds > 0)
      byService
          ? 'по $withRefunds ${_plural(withRefunds, 'услуге', 'услугам', 'услугам')}'
          : 'по $withRefunds ${_plural(withRefunds, 'врачу', 'врачам', 'врачам')}',
    if (unallocated != null && unallocated > 0)
      'в т. ч. без разбивки ${reportMoney(unallocated)}',
  ];

  final _SliceChart chart = cross
      ? _sliceCross(input, rows, byService: byService)
      : _sliceRank(input, rows, byService: byService);
  return ReportVisual(
    hero: ReportFigureSpec(
      label: byService ? 'Начислено по услугам' : 'Начислено врачами',
      value: totalValue(input.table, 'accrued', input.completeness, _payInv),
      partial: totalPartial(
        input.table,
        'accrued',
        input.completeness,
        _payInv,
      ),
      sub: found ?? chart.heroSub,
    ),
    stats: <ReportFigureSpec>[
      _tile(
        input,
        'qty',
        'Услуг оказано',
        _payInv,
        type: ReportValueType.number,
        sub: found ?? entityWord,
      ),
      _tile(
        input,
        'refunds',
        'Возвраты',
        _ref,
        sub:
            found ??
            (refundsSub.isEmpty ? 'по дню возврата' : refundsSub.join(' · ')),
      ),
      _tile(
        input,
        'net',
        'За вычетом возвратов',
        _slice,
        sub: found ?? 'начислено минус возвраты',
      ),
    ],
    charts: <ReportChart>[chart.chart],
  );
}

class _SliceChart {
  const _SliceChart(this.chart, {this.heroSub});

  final ReportChart chart;
  final String? heroSub;
}

List<ReportChartNote> _sliceNotes(
  ReportVisualInput input, {
  required bool byService,
}) => <ReportChartNote>[
  ..._sectionNotes(input, const <String, String>{
    kSecPayments: 'продажи',
    kSecInvoices: 'счета в долг',
    kSecRefunds: 'возвраты',
  }),
  ?_searchNote(input, byService ? 'услуги' : 'исполнители'),
  if (input.filters['cross'] != null)
    ReportChartNote(
      'Отбор «${byService ? 'Врач' : 'Услуга'}»: только строки чеков и '
      'счетов с ${byService ? 'этим врачом' : 'этой услугой'} — возвраты '
      'без разбивки и остатки в него не входят.',
      kind: ReportNoteKind.info,
    ),
];

/// Заголовок раздела рейтинга «По услугам» для услуг, которые оказывали
/// только в прошлом периоде.
const String kGoneServicesDivider = 'Не оказывались в этом периоде';

/// Разрез «Итого»: рейтинг полосами одного цвета, группы ABC из колонки
/// отчёта, остатки — строками под рейтингом.
_SliceChart _sliceRank(
  ReportVisualInput input,
  List<ReportRow> rows, {
  required bool byService,
}) {
  final c = input.completeness;
  final main = <ReportRow>[
    for (final r in rows)
      if (!_residualKey(r.id)) r,
  ];
  // Отчёт «По услугам» со сравнением: отметка прошлого периода у каждой
  // полосы — из ячеек строки (значение минус изменение), как линия
  // прошлого периода у «Доходов» — из прошлой таблицы. Нет колонки
  // изменения или в ней «—» — нет и отметки: сравнение по неполным данным
  // показало бы рост или падение, которых может не быть.
  final change = byService
      ? serviceChangeStatus(input.ctx, input.filters['accrual'])
      : ServiceChangeStatus.off;
  final hasChange =
      byService && input.table.columns.any((x) => x.key == kChangeAccruedDiff);
  final prevCtx = input.ctx.previous.ctx;
  final previousLabel =
      hasChange && change == ServiceChangeStatus.ready && prevCtx != null
      ? previousMarkerLabel(prevCtx.range, input.ctx.range)
      : null;
  String diffKeyOf(String col) =>
      col == 'qty' ? kChangeQtyDiff : kChangeAccruedDiff;
  String pctKeyOf(String col) =>
      col == 'qty' ? kChangeQtyPct : kChangeAccruedPct;
  final rest = <ReportRow>[
    for (final r in rows)
      if (_residualKey(r.id)) r,
  ];

  String? noteOf(ReportRow r, String col) {
    final parts = <String>[];
    if (col == 'accrued') {
      if (byService) {
        // Средняя цена — из колонки отчёта (начислено ÷ количество строки),
        // приглушённым текстом, а не второй полосой.
        final avg = r['avg'];
        if (avg is num) parts.add('ср. цена ${reportMoney(avg)}');
      } else {
        final q = cellNum(r, 'qty');
        if (q != null && q > 0) {
          parts.add(
            '${reportNumber(q)} ${_plural(q.toInt(), 'услуга', 'услуги', 'услуг')}',
          );
        }
      }
    }
    final ref = cellNum(r, 'refunds');
    if (ref != null && ref > 0) parts.add('возвраты −${reportMoney(ref)}');
    if (hasChange) {
      if (isGoneServiceRow(r)) parts.add('в этом периоде не было');
      final ch = changeNoteOf(r, pctKeyOf(col), diffKeyOf(col));
      if (ch != null) parts.add(ch);
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  List<RankedEntry> entries(String col) => _ranked(<RankedEntry>[
    for (final r in main)
      RankedEntry(
        label: cellText(r, 'name'),
        value: cellNum(r, col),
        rowId: r.id,
        note: noteOf(r, col),
        previous: previousLabel == null
            ? null
            : previousValueOf(r, col, diffKeyOf(col)),
      ),
  ]);

  final byAccrued = entries('accrued');
  final byQty = entries('qty');
  final restWord = byService
      // Словами, а не знаком «≠»: его нет в шрифте Golos Text, и на экране
      // он рисовался пустым квадратом.
      ? 'строки без услуги из прайса и разница «сумма чека не равна сумме '
            'строк»'
      : 'строки чеков без врача и разница «сумма чека не равна сумме строк»';
  RankedResidualSpec residualOf(ReportRow r, String col) => _unallocated(r.id)
      ? RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, 'refunds'),
          note:
              'не разложены по ${byService ? 'услугам' : 'врачам'}, в '
              'начисленное не входят',
          inTotal: false,
          negative: true,
          rowId: r.id,
        )
      : RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, col),
          note: restWord,
          rowId: r.id,
        );
  final rawResidual = <RankedResidualSpec>[
    for (final r in rest) residualOf(r, 'accrued'),
  ];

  // Доли — от той же базы, что у полос: строки рейтинга вместе с
  // остатком, входящим в итог, то есть «Итого» таблицы.
  final base = chartSumOf(<num?>[
    for (final e in byAccrued) e.value,
    for (final r in rawResidual)
      if (r.inTotal) r.value,
  ]).value;
  // Продажи или счета (в отборе начислений) прочитаны не все — база
  // нижняя граница: долей нет ни у полос, ни у остатка. Раньше полосы
  // печатали «6 500 · 71 %», а колонка «Доля» таблицы — «—».
  final sharesPartial = sectionsPartial(c, _accrualSections(input));
  // Остаток («Не разложено по прайсу», «Без исполнителя») — с долей
  // начисленного, как просит бриф «По услугам».
  final accruedResidual = withResidualShares(
    rawResidual,
    (part) => sharesPartial ? null : _pct(part, base),
  );

  // Группы ABC — из колонки отчёта, а не пересчётом.
  final abcOf = <String, ReportText>{
    for (final r in main)
      if (r['abc'] is ReportText) r.id: r['abc']! as ReportText,
  };
  final noun = byService
      ? (int n) => _plural(n, 'услуга', 'услуги', 'услуг')
      : (int n) => _plural(n, 'исполнитель', 'исполнителя', 'исполнителей');
  final dividers = <(int, String)>[];
  String? prevCls;
  String? heroSub;
  for (var i = 0; i < byAccrued.length; i++) {
    final cls = abcOf[byAccrued[i].rowId];
    if (cls == null || cls.key == prevCls) continue;
    prevCls = cls.key;
    var n = 0;
    num sum = 0;
    for (final e in byAccrued) {
      if (abcOf[e.rowId]?.key == cls.key) {
        n++;
        sum += e.value ?? 0;
      }
    }
    final pct = _pct(sum, base);
    if (cls.key == 'A') {
      final verb = n == 1 ? 'даёт' : 'дают';
      dividers.add((
        i,
        'A — $n ${noun(n)}${pct == null ? '' : ' $verb $pct начисленного'}',
      ));
      if (pct != null) {
        heroSub = 'группа A: $n ${noun(n)} $verb $pct начисленного';
      }
    } else {
      dividers.add((
        i,
        '${cls.key} — $n ${noun(n)}${pct == null ? '' : ' · $pct'}',
      ));
    }
  }
  // Услуги прошлого периода — своим разделом после групп ABC. Группы у них
  // нет (в ABC они не входят), а без раздела при «Показать все» они стояли
  // под «C — 3 услуги», и строк под заголовком было больше, чем он
  // называл. Начислено у них 0 и строки добавлены последними — они в
  // самом конце рейтинга.
  if (dividers.isNotEmpty) {
    final gone = <String>{
      for (final r in main)
        if (isGoneServiceRow(r)) r.id,
    };
    final at = byAccrued.indexWhere((e) => gone.contains(e.rowId));
    if (at >= 0) dividers.add((at, kGoneServicesDivider));
  }

  final changeNote = hasChange ? serviceChangeChartNote(change) : null;
  final notes = <ReportChartNote>[
    ..._sliceNotes(input, byService: byService),
    if (changeNote != null)
      ReportChartNote(
        changeNote,
        kind:
            change == ServiceChangeStatus.currentInexact ||
                change == ServiceChangeStatus.previousInexact
            ? ReportNoteKind.partial
            : ReportNoteKind.info,
      ),
  ];
  // Без «service_id»: сотрудникам клиники этот код ничего не говорит.
  const previousFooter =
      ' Отметка поперёк полосы — прошлый период той же услуги прайса (по '
      'услуге, а не по названию в чеке).';
  const emptyTitle = 'За период начислений нет';
  final accrued = ReportChartVariant(
    label: 'Сумма',
    title: byService ? 'Начислено по услугам' : 'Рейтинг врачей',
    subtitle: sharesPartial
        ? 'начислено, сом · нажмите строку — операции'
        : 'начислено, сом · доля от всего · нажмите строку — операции',
    spec: RankedSpec(
      seriesKey: 'accrued',
      seriesLabel: 'Начислено',
      tone: ChartTone.accrued,
      items: byAccrued,
      dividers: dividers,
      residual: accruedResidual,
      topN: byService ? 10 : 8,
      sharesPartial: sharesPartial,
      previousLabel: previousLabel,
    ),
    problem: main.isEmpty && rest.isEmpty
        ? _problemOf(
            input,
            const <num?>[],
            _payInv,
            what: 'Начислено',
            empty: emptyTitle,
          )
        : (byAccrued.isNotEmpty && byAccrued.every((e) => e.value == null)
              ? _problemOf(
                  input,
                  <num?>[for (final e in byAccrued) e.value],
                  _payInv,
                  what: 'Начислено',
                  empty: emptyTitle,
                )
              : null),
    notes: notes,
    // Неполные данные — групп ABC и долей нет: и пояснение к ним не нужно.
    footer: sharesPartial
        ? null
        : 'Группа ABC — вклад ${byService ? 'услуги' : 'исполнителя'} '
              'нарастающим итогом: A — первые 80 %, B — следующие 15 %, C — '
              'остальное; остатки в группы не входят. Доли — от всего '
              'начисленного.${previousLabel == null ? '' : previousFooter}',
  );

  // Количество при сбое продаж или счетов — неизвестно, как и начисленное:
  // плитка «Услуг оказано» в этом случае «не посчитано», и полосы
  // количества рядом с ней были бы противоречием.
  final accF = sectionsFailed(c, _payInv);
  final qty = ReportChartVariant(
    label: 'Кол-во',
    title: byService ? 'Оказано услуг' : 'Услуг по врачам',
    subtitle: sharesPartial
        ? 'штук · нажмите строку — операции'
        : 'штук · доля от всех услуг · нажмите строку — операции',
    spec: RankedSpec(
      seriesKey: 'qty',
      seriesLabel: 'Услуг',
      tone: ChartTone.accrued,
      sharesPartial: sharesPartial,
      items: byQty,
      residual: <RankedResidualSpec>[
        for (final r in rest)
          if (!_unallocated(r.id)) residualOf(r, 'qty'),
      ],
      valueType: ReportValueType.number,
      topN: byService ? 10 : 8,
      previousLabel: previousLabel,
    ),
    problem: main.isEmpty && rest.isEmpty
        ? _problemOf(
            input,
            const <num?>[],
            _payInv,
            what: 'Количество',
            empty: emptyTitle,
          )
        : (accF
              ? _problemOf(
                  input,
                  const <num?>[null],
                  _payInv,
                  what: 'Количество услуг',
                  empty: emptyTitle,
                )
              : null),
    notes: notes,
  );
  return _SliceChart(
    ReportChart(
      id: byService ? 'services-rank' : 'performers-rank',
      variants: <ReportChartVariant>[accrued, qty],
    ),
    heroSub: input.searching ? null : heroSub,
  );
}

/// Разрез «Врач × услуга»: тепловая карта. Строки — первые восемь по
/// начисленному, «Прочие (N)» и остаток; колонки — первые пять, «Прочие» и
/// остаток. Сумма клеток — «Итого» таблицы: каждая пара — ровно в одной
/// клетке.
_SliceChart _sliceCross(
  ReportVisualInput input,
  List<ReportRow> rows, {
  required bool byService,
}) {
  const rowTop = 8, colTop = 5;
  // Пара «возвраты без разбивки» начисления не несёт (только возврат) —
  // на карте начисленного ей места нет; итог от этого не меняется.
  final pairs = <ReportRow>[
    for (final r in rows)
      if (!_unallocated(_pairOf(r.id).$1) ||
          (cellNum(r, 'accrued') ?? 0) != 0 ||
          (cellNum(r, 'qty') ?? 0) != 0)
        r,
  ];
  final mainLabel = <String, String>{};
  final otherLabel = <String, String>{};
  final mainAcc = <String, num>{}, otherAcc = <String, num>{};
  final mainQty = <String, num>{}, otherQty = <String, num>{};
  for (final r in pairs) {
    final (m, o) = _pairOf(r.id);
    mainLabel[m] = cellText(r, 'name');
    otherLabel[o] = cellText(r, 'cross');
    final a = cellNum(r, 'accrued') ?? 0;
    final q = cellNum(r, 'qty') ?? 0;
    mainAcc[m] = (mainAcc[m] ?? 0) + a;
    otherAcc[o] = (otherAcc[o] ?? 0) + a;
    mainQty[m] = (mainQty[m] ?? 0) + q;
    otherQty[o] = (otherQty[o] ?? 0) + q;
  }
  // Порядок строк и колонок — по начисленному (при сбое — по количеству):
  // переключатель «Сумма | Кол-во» не перетасовывает карту.
  List<String> order(Map<String, num> acc, Map<String, num> qty) {
    final keys = acc.keys.where((k) => !_residualKey(k)).toList();
    final useQty = acc.values.every((v) => v == 0);
    keys.sort((a, b) {
      final x = (useQty ? qty[b]! : acc[b]!).compareTo(
        useQty ? qty[a]! : acc[a]!,
      );
      return x;
    });
    return keys;
  }

  final mainOrder = order(mainAcc, mainQty);
  final otherOrder = order(otherAcc, otherQty);
  // Группы: первые N — своими строками; хвост из одного не сворачивается.
  List<(String, List<String>)> groups(
    List<String> ordered,
    int top,
    Map<String, String> labels,
    Iterable<String> all,
  ) {
    final shown = ordered.length <= top + 1
        ? ordered
        : ordered.take(top).toList();
    final tail = ordered.skip(shown.length).toList();
    return <(String, List<String>)>[
      for (final k in shown) (labels[k] ?? k, <String>[k]),
      if (tail.isNotEmpty) ('Прочие (${tail.length})', tail),
      for (final k in all)
        if (_residualKey(k)) (labels[k] ?? k, <String>[k]),
    ];
  }

  final rowGroups = groups(mainOrder, rowTop, mainLabel, mainLabel.keys);
  final colGroups = groups(otherOrder, colTop, otherLabel, otherLabel.keys);
  final byPair = <(String, String), ReportRow>{
    for (final r in pairs) _pairOf(r.id): r,
  };

  HeatSpec heat(String col, ReportValueType type) => HeatSpec(
    seriesKey: col,
    // Начисления прочитаны не все — сумма карты «не менее», как «Итого».
    sectionPartial: sectionsPartial(
      input.completeness,
      _accrualSections(input),
    ),
    rows: <String>[for (final g in rowGroups) g.$1],
    columns: <String>[for (final g in colGroups) g.$1],
    valueType: type,
    cells: <List<HeatValue?>>[
      for (final rg in rowGroups)
        <HeatValue?>[
          for (final cg in colGroups)
            () {
              final hit = <ReportRow>[
                for (final m in rg.$2)
                  for (final o in cg.$2)
                    if (byPair[(m, o)] != null) byPair[(m, o)]!,
              ];
              if (hit.isEmpty) return null;
              // Подсказка — из ячеек строк клетки: начислено и количество —
              // суммой, как подытог таблицы; средняя цена — только у клетки
              // из одной пары и только из её колонки «Средняя цена» (у
              // группы «Прочие» её пришлось бы считать формулой графика).
              final acc = _sum(<num?>[
                for (final r in hit) cellNum(r, 'accrued'),
              ]);
              final qty = _sum(<num?>[for (final r in hit) cellNum(r, 'qty')]);
              final one = hit.length == 1 ? hit.first : null;
              final value = _sum(<num?>[for (final r in hit) cellNum(r, col)]);
              // Клетка «Прочие» из известной и неизвестной пары — нижняя
              // граница. Раньше она складывала известное и стояла точным
              // числом («Прочие (2)» = 100 при «Итого» «не менее 7 100»).
              bool mixed(String k) =>
                  hit.any((r) => cellNum(r, k) == null) &&
                  hit.any((r) => cellNum(r, k) != null);
              final accLow = mixed('accrued') ? 'не менее ' : '';
              final qtyLow = mixed('qty') ? 'не менее ' : '';
              return HeatValue(
                value,
                rowId: one?.id,
                partial:
                    value != null && hit.any((r) => cellNum(r, col) == null),
                tip: <ReportTipLine>[
                  ReportTipLine(
                    'начислено $accLow${tipMoney(acc)}',
                    strong: col == 'accrued',
                  ),
                  ReportTipLine(
                    'услуг ${qty == null ? '—' : '$qtyLow${reportNumber(qty)}'}',
                    strong: col == 'qty',
                  ),
                  if (one != null && one.applies('avg'))
                    ReportTipLine(
                      'средняя цена ${tipMoney(cellNum(one, 'avg'))}',
                    ),
                  if (one == null)
                    ReportTipLine('строк таблицы: ${hit.length}'),
                ],
              );
            }(),
        ],
    ],
  );

  final notes = _sliceNotes(input, byService: byService);
  final accF = sectionsFailed(input.completeness, _payInv);
  final title = byService ? 'Услуга × врач' : 'Врач × услуга';
  const emptyTitle = 'За период начислений нет';
  ReportChartProblem? problem(String col, String what) {
    if (pairs.isEmpty) {
      return _problemOf(
        input,
        const <num?>[],
        _payInv,
        what: what,
        empty: emptyTitle,
      );
    }
    if (accF) {
      return _problemOf(
        input,
        const <num?>[null],
        _payInv,
        what: what,
        empty: emptyTitle,
      );
    }
    return _problemOf(
      input,
      <num?>[for (final r in pairs) cellNum(r, col)],
      _payInv,
      what: what,
      empty: emptyTitle,
    );
  }

  return _SliceChart(
    ReportChart(
      id: byService ? 'services-cross' : 'performers-cross',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'Сумма',
          title: title,
          subtitle:
              'начислено, сом · темнее — больше · пусто — услуг не было · '
              'нажмите клетку — операции',
          spec: heat('accrued', ReportValueType.money),
          problem: problem('accrued', 'Начислено'),
          notes: notes,
          footer:
              'Строки — первые $rowTop по начисленному, колонки — первые '
              '$colTop; остальное — в «Прочих». Сумма клеток равна «Итого» '
              'таблицы.',
        ),
        ReportChartVariant(
          label: 'Кол-во',
          title: title,
          subtitle: 'услуг, штук · темнее — больше · пусто — услуг не было',
          spec: heat('qty', ReportValueType.number),
          problem: problem('qty', 'Количество услуг'),
          notes: notes,
        ),
      ],
    ),
    heroSub: input.searching
        ? null
        : '${byService ? 'услуг' : 'врачей'}: ${mainOrder.length} · '
              '${byService ? 'врачей' : 'видов услуг'}: ${otherOrder.length}',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 11. По клиникам (филиалам)
// ─────────────────────────────────────────────────────────────────────────────

const List<_Measure> _clinicMeasures = <_Measure>[
  _Measure('received', 'Поступило', ChartTone.income, _pay),
  _Measure('accrued', 'Начислено', ChartTone.accrued, _payInv),
  _Measure('refunds', 'Возвраты', ChartTone.refunds, _ref),
  _Measure('expenses', 'Расходы', ChartTone.expense, _exp),
  _Measure('result', 'Результат', ChartTone.result, <String>{
    kSecPayments,
    kSecRefunds,
    kSecExpenses,
  }, signed: true),
];

/// Клиника строки: в разрезах «× способ» и «× день» id — `клиника|ячейка`.
String _clinicOf(ReportRow r) {
  final i = r.id.indexOf('|');
  return i < 0 ? r.id : r.id.substring(0, i);
}

bool _noClinic(String key) => key == '~none';

/// Отчёт «По клиникам (филиалам)».
///
/// Одна клиника — только плитки (так видит отчёт любая клиника, кроме
/// владельца «все клиники»). Несколько — рейтинг по клиникам, «клиника ×
/// способ» — тепловой картой, «клиника × день» — стопкой по клиникам.
ReportVisual? clinicsVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'clinic';
  final data = input.data;
  final t = input.table;
  final found = input.searching ? 'по найденным строкам' : null;
  final present = <_Measure>[
    for (final m in _clinicMeasures)
      if (data.column(m.key) != null) m,
  ];
  if (present.isEmpty) return null;
  final clinics = <String>{for (final r in data.rows) _clinicOf(r)};
  final single = clinics.length <= 1;

  // ── Плитки ──────────────────────────────────────────────────────────────
  _Measure? find(String key) {
    for (final m in present) {
      if (m.key == key) return m;
    }
    return null;
  }

  final heroM = find('result') ?? present.first;
  final rows = input.liveRows.toList();
  // Остаток наличных — величина «на сейчас», и только одной клиники:
  // остатки разных клиник в одно число не складываются.
  final cashRow = single && data.column('cash') != null && rows.isNotEmpty
      ? rows.first
      : null;
  final showCash = cashRow != null && input.ctx.cashOnHandApplies;
  final accrued = find('accrued');
  final accruedTotal = accrued == null
      ? null
      : totalValue(t, 'accrued', input.completeness, accrued.sections);
  final tiles = <ReportFigureSpec>[
    for (final m in present)
      if (m != heroM && !(showCash && m.key == 'accrued'))
        _tile(
          input,
          m.key,
          m.label,
          m.sections,
          signed: m.signed,
          sub:
              found ??
              (m.key == 'received' && showCash && accrued != null
                  ? (accruedTotal == null
                        ? 'начислено: не посчитано'
                        : 'начислено '
                              '${totalPartial(t, 'accrued', input.completeness, accrued.sections) ? 'не менее ' : ''}'
                              '${reportMoney(accruedTotal)}')
                  : null),
        ),
    if (showCash)
      ReportFigureSpec(
        label: 'Остаток наличных',
        value: cellNum(cashRow, 'cash'),
        sub: 'в кассе сейчас',
      ),
  ];
  final hero = ReportFigureSpec(
    label: heroM.label,
    value: totalValue(t, heroM.key, input.completeness, heroM.sections),
    partial: totalPartial(t, heroM.key, input.completeness, heroM.sections),
    signed: heroM.signed,
    sub:
        found ??
        (heroM.key == 'result'
            ? 'кассовый: поступило − возвраты − расходы'
            : (single ? null : 'клиник: ${clinics.length}')),
  );

  // Рейтинг — только когда в ПОКАЗАННЫХ строках две клиники и больше.
  // Раньше «одна клиника» считалась по всем строкам отчёта: поиск,
  // оставивший одну клинику, рисовал рейтинг из одной полосы. Строк нет
  // вовсе — рейтинг остаётся: вместо него скажут «по запросу строк нет»
  // или «не посчитано».
  final named = <String>{
    for (final r in rows)
      if (!_noClinic(_clinicOf(r))) _clinicOf(r),
  }.length;
  final charts = switch (view) {
    'method' => _clinicMethods(input, rows, present, single: single),
    'day' => _clinicDays(input, rows, present, single: single),
    _ =>
      single || (rows.isNotEmpty && named < 2)
          ? <ReportChart>[]
          : _clinicRank(input, rows, present),
  };
  return ReportVisual(
    hero: hero,
    stats: tiles.take(4).toList(),
    charts: charts,
  );
}

List<ReportChartNote> _clinicNotes(ReportVisualInput input) =>
    <ReportChartNote>[
      ..._sectionNotes(input, const <String, String>{
        kSecPayments: 'поступления',
        kSecInvoices: 'начисления',
        kSecRefunds: 'возвраты',
        kSecExpenses: 'расходы',
      }),
      ?_searchNote(input, 'строки'),
    ];

/// Несколько клиник, разрез «По клиникам»: расходящиеся полосы на одной
/// оси сом — поступило вправо, возвраты и расходы влево стопкой, точка —
/// результат из своей колонки, остаток наличных — текстом у строки (уровень
/// «на сейчас», полосой его не рисуют и не складывают). «Начислено» — своим
/// вариантом-рейтингом: это не деньги кассы.
///
/// Раньше здесь были три рейтинга (по одной графе), а возвраты, расходы и
/// результат — приглушённым текстом: клиника, которая много принесла, но
/// много и потратила, выглядела лидером, пока не переключишь вариант. Бриф
/// отчёта 11: полосы вправо и влево от нуля на одной оси, результат —
/// точкой, остаток — текстом с пометкой, что остатки не складываются.
List<ReportChart> _clinicRank(
  ReportVisualInput input,
  List<ReportRow> rows,
  List<_Measure> present,
) {
  final hasCash = input.data.column('cash') != null;
  _Measure? find(String key) {
    for (final m in present) {
      if (m.key == key) return m;
    }
    return null;
  }

  final received = find('received');
  final out = <_Measure>[?find('refunds'), ?find('expenses')];
  final result = find('result');
  final accrued = find('accrued');
  final notes = <ReportChartNote>[
    ..._clinicNotes(input),
    if (hasCash)
      ReportChartNote(
        input.ctx.cashOnHandApplies
            ? 'Остаток наличных — у каждой клиники свой, «на сейчас»: в одно '
                  'число не складывается и полосой не рисуется.'
            : 'Остаток наличных — только для периода по сегодня: у '
                  'прошедшего периода его нет.',
        kind: ReportNoteKind.info,
      ),
  ];

  // Порядок строк — по убыванию поступлений; «Клиника не указана» — в
  // конце: её деньги входят в «Итого», и без неё сумма полос разошлась бы
  // с таблицей.
  int byReceived(ReportRow a, ReportRow b) {
    if (_noClinic(_clinicOf(a)) != _noClinic(_clinicOf(b))) {
      return _noClinic(_clinicOf(a)) ? 1 : -1;
    }
    return compareReportValues(
      received == null ? null : cellNum(a, 'received'),
      received == null ? null : cellNum(b, 'received'),
      ascending: false,
    );
  }

  final sorted = List<ReportRow>.of(rows)..sort(byReceived);
  final variants = <ReportChartVariant>[];
  if (received != null && out.isNotEmpty) {
    final spec = DivergingSpec(
      rows: <DivergingRowSpec>[
        for (final r in sorted)
          DivergingRowSpec(
            label: cellText(r, 'name'),
            rowId: r.id,
            right: <num?>[cellNum(r, 'received')],
            left: <num?>[for (final m in out) cellNum(r, m.key)],
            marker: result == null ? null : cellNum(r, 'result'),
            figures: <DivergingFigureSpec>[
              if (hasCash && input.ctx.cashOnHandApplies)
                DivergingFigureSpec(
                  'Остаток наличных',
                  r['cash'] is num ? r['cash']! as num : null,
                ),
            ],
          ),
      ],
      // Раздел графы прочитан не весь — сумма полос «не менее», как
      // «Итого» таблицы.
      right: <ReportSeries>[
        ReportSeries(
          'received',
          'Поступило',
          ChartTone.income,
          partial: sectionsPartial(input.completeness, received.sections),
        ),
      ],
      left: <ReportSeries>[
        for (final m in out)
          ReportSeries(
            m.key,
            m.label,
            m.tone,
            partial: sectionsPartial(input.completeness, m.sections),
          ),
      ],
      marker: result == null
          ? null
          : const ReportSeries('result', 'Результат', ChartTone.result),
    );
    variants.add(
      ReportChartVariant(
        label: 'Деньги',
        title: 'Поступило и ушло по клиникам',
        subtitle:
            'сом · поступило вправо, '
            '${out.map((m) => m.label.toLowerCase()).join(' и ')} влево'
            '${result == null ? '' : ', точка — результат'} · нажмите строку '
            '— операции',
        spec: spec,
        problem: _problemOf(
          input,
          <num?>[
            for (final r in rows) ...<num?>[
              cellNum(r, 'received'),
              for (final m in out) cellNum(r, m.key),
            ],
          ],
          <String>{...received.sections, for (final m in out) ...m.sections},
          what: 'Движение денег',
          empty: 'За период операций нет',
        ),
        notes: notes,
        footer:
            'Одна ось у всех клиник: длины можно сравнивать.'
            '${result == null ? '' : ' Результат — точка из своей колонки '
                      'отчёта (поступило − возвраты − расходы), не разность '
                      'полос.'}',
      ),
    );
  }
  // Начислено (и случай, когда отбор вида оставил одну сторону денег) —
  // рейтингом по графе: одна сторона полосами расходиться не может.
  final ranked = <_Measure>[
    if (variants.isEmpty) ...<_Measure>[?received, ...out],
    ?accrued,
  ];
  for (final m in ranked) {
    final items = _ranked(<RankedEntry>[
      for (final r in rows)
        if (!_noClinic(_clinicOf(r)))
          RankedEntry(
            label: cellText(r, 'name'),
            value: cellNum(r, m.key),
            rowId: r.id,
          ),
    ]);
    variants.add(
      ReportChartVariant(
        label: m.label,
        title: '${m.label} по клиникам',
        subtitle: sectionsPartial(input.completeness, m.sections)
            ? 'сом · нажмите строку — операции'
            : 'сом · доля от всех клиник · нажмите строку — операции',
        spec: RankedSpec(
          seriesKey: m.key,
          seriesLabel: m.label,
          tone: m.tone,
          items: items,
          // Раздел графы прочитан не весь — доли от неполной суммы нет.
          sharesPartial: sectionsPartial(input.completeness, m.sections),
          residual: <RankedResidualSpec>[
            for (final r in rows)
              if (_noClinic(_clinicOf(r)))
                RankedResidualSpec(
                  label: cellText(r, 'name'),
                  value: cellNum(r, m.key),
                  note: 'операции без клиники',
                  rowId: r.id,
                ),
          ],
        ),
        problem: _problemOf(
          input,
          <num?>[for (final r in rows) cellNum(r, m.key)],
          m.sections,
          what: m.label,
          empty: 'За период операций нет',
        ),
        notes: _clinicNotes(input),
      ),
    );
  }
  if (variants.isEmpty) return const <ReportChart>[];
  return <ReportChart>[ReportChart(id: 'clinics-rank', variants: variants)];
}

/// Разрез «Клиника × способ»: у одной клиники — полоса «целое из частей»
/// по способам, у нескольких — полоса на клинику из способов (наличные,
/// карта, перевод — в постоянном порядке и своими цветами) на одной оси.
///
/// Раньше у нескольких клиник была тепловая карта клиника × способ: цвет
/// клетки давал порядок величин, но сумму клиники и доли способов в ней
/// приходилось складывать в уме. Бриф отчёта 11: «stacked horizontal bar
/// per clinic, segments = methods in fixed order».
List<ReportChart> _clinicMethods(
  ReportVisualInput input,
  List<ReportRow> rows,
  List<_Measure> present, {
  required bool single,
}) {
  // Начисления в этом разрезе нет: способ есть у денег, а не у счёта.
  final measures = <_Measure>[
    for (final m in present)
      if (m.key == 'received' || m.key == 'refunds' || m.key == 'expenses') m,
  ];
  if (measures.isEmpty) return const <ReportChart>[];
  final notes = _clinicNotes(input);
  // Строк нет — слова вместо графика. Раньше карточка «× способ» в этом
  // случае молча пропадала: при сбое разделов разрез «× день» того же
  // отчёта говорил «не посчитано», а «× способ» не говорил ничего, и поиск
  // без совпадений тоже оставлял пустое место без объяснения.
  if (rows.isEmpty) {
    return <ReportChart>[
      ReportChart(
        id: 'clinics-methods',
        variants: <ReportChartVariant>[
          for (final m in measures)
            ReportChartVariant(
              label: m.label,
              title: '${m.label} по способам оплаты',
              spec: const SegmentsSpec(segments: <SegmentSpec>[]),
              problem: _problemOf(
                input,
                const <num?>[],
                m.sections,
                what: m.label,
                empty: 'За период операций нет',
              ),
              notes: notes,
            ),
        ],
      ),
    ];
  }
  String methodOf(ReportRow r) {
    final i = r.id.indexOf('|');
    return i < 0 ? '' : r.id.substring(i + 1);
  }

  String methodLabel(ReportRow r) {
    final v = r['method'];
    return v is ReportText ? v.text : (v?.toString() ?? '—');
  }

  if (single) {
    // Раздел графы прочитан не весь — доли способов от неполного целого не
    // печатаются, и подзаголовок их не обещает. Раньше здесь стояло «доля
    // от целого», а полоса печатала «27 % · 2 700» при усечённых платежах.
    bool sharesPartial(_Measure m) =>
        sectionsPartial(input.completeness, m.sections);
    return <ReportChart>[
      ReportChart(
        id: 'clinics-methods',
        variants: <ReportChartVariant>[
          for (final m in measures)
            ReportChartVariant(
              label: m.label,
              title: '${m.label} по способам оплаты',
              subtitle: sharesPartial(m) ? 'сом' : 'сом · доля от целого',
              spec: SegmentsSpec(
                sharesPartial: sharesPartial(m),
                segments: <SegmentSpec>[
                  for (final r in rows)
                    SegmentSpec(
                      methodOf(r),
                      methodLabel(r),
                      cellNum(r, m.key),
                      methodTone(methodOf(r)),
                    ),
                ],
              ),
              problem: _problemOf(
                input,
                <num?>[for (final r in rows) cellNum(r, m.key)],
                m.sections,
                what: m.label,
                empty: 'За период операций нет',
              ),
              notes: notes,
              footer: 'Смешанная оплата разложена по способам.',
            ),
        ],
      ),
    ];
  }
  // Несколько клиник: строки — клиники по убыванию графы, части —
  // способы в порядке кассы.
  final clinicLabel = <String, String>{};
  final methodLabels = <String, String>{};
  final methodOrder = <String>[];
  final byCell = <(String, String), ReportRow>{};
  for (final r in rows) {
    final cl = _clinicOf(r), me = methodOf(r);
    clinicLabel[cl] = cellText(r, 'name');
    if (!methodLabels.containsKey(me)) {
      methodLabels[me] = methodLabel(r);
      methodOrder.add(me);
    }
    byCell[(cl, me)] = r;
  }
  const order = <String>['cash', 'card', 'transfer'];
  int rank(String k) {
    final i = order.indexOf(k);
    return i < 0 ? order.length : i;
  }

  methodOrder.sort((a, b) => rank(a).compareTo(rank(b)));
  return <ReportChart>[
    ReportChart(
      id: 'clinics-methods',
      variants: <ReportChartVariant>[
        for (final m in measures)
          () {
            final totals = <String, num>{};
            for (final r in rows) {
              final cl = _clinicOf(r);
              totals[cl] = (totals[cl] ?? 0) + (cellNum(r, m.key) ?? 0);
            }
            final clinics = clinicLabel.keys.toList()
              ..sort((a, b) {
                if (_noClinic(a) != _noClinic(b)) return _noClinic(a) ? 1 : -1;
                return totals[b]!.compareTo(totals[a]!);
              });
            // Пара «клиника × способ» без строки — ноль только при полном
            // разделе графы, иначе неизвестно (штриховка, не ноль).
            final zero = sectionsComplete(input.completeness, m.sections);
            return ReportChartVariant(
              label: m.label,
              title: '${m.label}: клиника × способ',
              subtitle:
                  'сом · части полосы — способы в постоянном порядке, одна '
                  'ось у всех клиник',
              spec: DivergingSpec(
                rows: <DivergingRowSpec>[
                  for (final cl in clinics)
                    DivergingRowSpec(
                      label: clinicLabel[cl]!,
                      right: <num?>[
                        for (final me in methodOrder)
                          byCell[(cl, me)] == null
                              ? (zero ? 0 : null)
                              : cellNum(byCell[(cl, me)]!, m.key),
                      ],
                    ),
                ],
                right: <ReportSeries>[
                  for (final me in methodOrder)
                    ReportSeries(
                      me,
                      methodLabels[me]!,
                      methodTone(me),
                      partial: sectionsPartial(input.completeness, m.sections),
                    ),
                ],
              ),
              problem: _problemOf(
                input,
                <num?>[for (final r in rows) cellNum(r, m.key)],
                m.sections,
                what: m.label,
                empty: 'За период операций нет',
              ),
              notes: notes,
              footer: 'Смешанная оплата разложена по способам.',
            );
          }(),
      ],
    ),
  ];
}

/// Разрез «Клиника × день»: у одной клиники — поступления над нулём,
/// возвраты и расходы под нулём; у нескольких — малые графики, по одному на
/// клинику на общей шкале (пять своими графиками, остальные — «Прочие»).
List<ReportChart> _clinicDays(
  ReportVisualInput input,
  List<ReportRow> rows,
  List<_Measure> present, {
  required bool single,
}) {
  final c = input.completeness;
  _Measure? find(String key) {
    for (final m in present) {
      if (m.key == key) return m;
    }
    return null;
  }

  final measure =
      find('received') ??
      find('accrued') ??
      find('expenses') ??
      find('refunds');
  if (measure == null) return const <ReportChart>[];
  final notes = <ReportChartNote>[
    ...sectionChartNotes(c, <String, String>{
      if (present.any((m) => m.key == 'received')) kSecPayments: 'поступления',
      if (present.any((m) => m.key == 'accrued')) kSecInvoices: 'начисления',
      if (present.any((m) => m.key == 'refunds'))
        kSecRefunds: 'возвраты (вниз от нуля)',
      if (present.any((m) => m.key == 'expenses'))
        kSecExpenses: 'расходы (вниз от нуля)',
    }),
    ...timeChartNotes(input),
  ];
  String dayOf(ReportRow r) {
    final d = r['day'];
    return d is String ? d : '';
  }

  if (single) {
    final below = measure.key == 'received'
        ? <_Measure>[
            for (final m in present)
              if (m.key == 'refunds' || m.key == 'expenses') m,
          ]
        : const <_Measure>[];
    TimeSeriesDef def(_Measure m) => TimeSeriesDef(
      series: ReportSeries(
        m.key,
        below.contains(m) ? '${m.label} (вниз от нуля)' : m.label,
        m.tone,
      ),
      valueOf: (r) => cellNum(r, m.key),
      sections: m.sections,
    );
    final slots = timeSlotsFromRows(
      input: input,
      unit: ReportTimeUnit.day,
      above: <TimeSeriesDef>[def(measure)],
      below: <TimeSeriesDef>[for (final m in below) def(m)],
      keyOf: dayOf,
      tipOf: (row, s, _) => <ReportTipLine>[
        if (row == null)
          ReportTipLine(
            sectionsComplete(c, measure.sections)
                ? (s.running ? 'Операций пока нет' : 'Операций не было')
                : 'Не загрузилось — это не ноль',
            strong: true,
          )
        else ...[
          ReportTipLine(
            '${measure.label} ${tipMoney(cellNum(row, measure.key))}',
            strong: true,
          ),
          for (final m in below)
            ReportTipLine(
              '${m.label.toLowerCase()} ${tipMoney(cellNum(row, m.key))}',
            ),
          if (row.applies('result'))
            ReportTipLine(
              'результат ${tipMoney(cellNum(row, 'result'), signed: true)}',
            ),
        ],
        if (s.running) const ReportTipLine('ещё идёт — цифра вырастет'),
      ],
    );
    return <ReportChart>[
      ReportChart(
        id: 'clinics-days',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: measure.label,
            title: below.isEmpty
                ? '${measure.label} по дням'
                : 'Поступления и расходы по дням',
            subtitle: 'сом · нажмите столбец — операции дня',
            spec: TimeColumnsSpec(
              unit: ReportTimeUnit.day,
              above: <ReportSeries>[def(measure).seriesFor(input.completeness)],
              below: <ReportSeries>[
                for (final m in below) def(m).seriesFor(input.completeness),
              ],
              slots: slots,
            ),
            problem: _timeProblem(input, slots, measure),
            notes: notes,
            footer: below.isEmpty
                ? null
                : 'Возвраты и расходы — вниз от нуля, по дню операции. '
                      'День без операций — ноль; день, который не '
                      'загрузился, — штриховка и «—».',
          ),
        ],
      ),
    ];
  }

  // Несколько клиник: малые графики — по мини-графику на клинику, шкала у
  // всех одна (и сказано словами). Значения — те же, что у прежней стопки:
  // календарь и правила «ноль или неизвестно» из [_stackedCalendar], где у
  // КАЖДОЙ клиники свой ряд (свёртку в «Прочие» делает представление).
  //
  // Раньше здесь была одна стопка по клиникам: динамику второй и третьей
  // клиники приходилось читать по ломаной середине столбца, а маленькая
  // клиника терялась верхним слоем. Бриф отчёта 11: small multiples, общая
  // ось, первые пять и «Прочие».
  final totals = <String, num>{};
  final labels = <String, String>{};
  for (final r in rows) {
    final k = _clinicOf(r);
    totals[k] = (totals[k] ?? 0) + (cellNum(r, measure.key) ?? 0);
    labels[k] = cellText(r, 'name');
  }
  final stack = _stackOf(
    totals: totals,
    labels: labels,
    unspecified: _noClinic,
    top: totals.length,
  );
  final slots = _stackedCalendar(
    input: input,
    rows: rows,
    dayOf: dayOf,
    stack: stack,
    entityOf: _clinicOf,
    valueOf: (r) => cellNum(r, measure.key),
    zeroWhenEmpty: sectionsComplete(c, measure.sections),
    type: ReportValueType.money,
  );
  // Раздел графы прочитан не весь — известные дни панелей — нижние
  // границы («не менее» в итоге панели и в сумме графика, как «Итого»).
  final lowerBound = sectionsPartial(c, measure.sections);
  final panels = <SmallPanelSpec>[
    for (var i = 0; i < stack.series.length; i++)
      SmallPanelSpec(
        key: stack.series[i].key,
        label: stack.series[i].label,
        values: <num?>[for (final s in slots) s.above[i]],
        partial: <int>{
          if (lowerBound)
            for (var j = 0; j < slots.length; j++)
              if (slots[j].above[i] != null && slots[j].above[i]! > 0) j,
        },
      ),
  ];
  // По убыванию итога; «Клиника не указана» — последней (это не филиал).
  num total(SmallPanelSpec p) => p.values.fold<num>(0, (a, v) => a + (v ?? 0));
  final order = <SmallPanelSpec, int>{
    for (var i = 0; i < panels.length; i++) panels[i]: i,
  };
  panels.sort((a, b) {
    final x = (a.key == 'other' ? 1 : 0).compareTo(b.key == 'other' ? 1 : 0);
    if (x != 0) return x;
    final y = total(b).compareTo(total(a));
    return y != 0 ? y : order[a]!.compareTo(order[b]!);
  });
  const topN = 5;
  return <ReportChart>[
    ReportChart(
      id: 'clinics-days',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: measure.label,
          title: '${measure.label} по дням: каждая клиника',
          subtitle: 'сом · график на клинику, шкала у всех одна',
          spec: SmallMultiplesSpec(
            seriesKey: measure.key,
            tone: measure.tone,
            slots: <CalendarSlot>[
              for (final s in slots)
                CalendarSlot(
                  key: s.key,
                  axisLabel: s.axisLabel,
                  title: s.title,
                  running: s.running,
                ),
            ],
            panels: panels,
            topN: topN,
          ),
          problem: _timeProblem(input, slots, measure),
          notes: notes,
          // «Прочие» — только когда свёртка есть (хвост из одной панели не
          // сворачивается): иначе подпись обещала бы то, чего нет на графике.
          footer:
              '${panels.length > topN + 1 ? 'Первые пять клиник по сумме — своими '
                        'графиками, остальные сложены в «Прочие». ' : ''}'
              'День без операций — ноль; день, который не загрузился, — '
              'штриховка, итог панели — «не менее».',
        ),
      ],
    ),
  ];
}

ReportChartProblem? _timeProblem(
  ReportVisualInput input,
  List<ColumnSlotSpec> slots,
  _Measure m, {
  String empty = 'За период операций нет',
}) {
  if (slots.isEmpty) {
    return ReportChartProblem(
      kind: ReportProblemKind.empty,
      title: input.searching
          ? 'По запросу строк нет — графику нечего показать'
          : 'За период нет ни одного прошедшего дня',
    );
  }
  // Рядов нет вовсе (ни одной строки): пустые оси — не ответ.
  if (slots.every((s) => s.above.isEmpty)) {
    return _problemOf(
      input,
      const <num?>[],
      m.sections,
      what: m.label,
      empty: empty,
    );
  }
  if (slots.every((s) => s.above.every((v) => v == null))) {
    return _problemOf(
      input,
      const <num?>[null],
      m.sections,
      what: m.label,
      empty: empty,
    );
  }
  return null;
}

// ─────────────────────────────────────────────────────────────────────────────
// 12. По кассирам
// ─────────────────────────────────────────────────────────────────────────────

/// Изъятия и внесения — перемещение, а не доход и не расход: в рейтинге
/// они серой штриховкой «моста» ([_moveMeasure]), как в отчётах 3–4 и в
/// полосе реестра. Тон у них — серый «Прочие»: заливкой он не рисуется.
///
/// Раньше изъятия были цвета «Сальдо» моста, потом — фиолетовыми (cat6),
/// а cat6 — это «Карта» в отчёте 6 и «Результат» на «Обзоре» и в отчёте
/// 11: одна сущность — два вида в соседних отчётах, один цвет — два смысла.
const List<_Measure> _cashierMeasures = <_Measure>[
  _Measure('received', 'Поступило', ChartTone.income, _pay),
  _Measure('refunds', 'Возвраты', ChartTone.refunds, _ref),
  _Measure('expenses', 'Расходы', ChartTone.expense, _exp),
  _Measure('withdrawals', 'Изъятия', ChartTone.other, <String>{
    kSecWithdrawals,
  }),
  _Measure('deposits', 'Внесения', ChartTone.other, <String>{kSecAdjustments}),
];

/// Графа-перемещение (изъятия, внесения) — штриховкой «моста».
bool _moveMeasure(_Measure m) => m.key == 'withdrawals' || m.key == 'deposits';

/// Сотрудник строки: в разрезах «× смена» и «× день» id —
/// `сотрудник|ячейка` (у владельца — `клиника|сотрудник|ячейка`).
String _personOf(ReportRow r, bool split) {
  if (!split) return r.id;
  final i = r.id.lastIndexOf('|');
  return i < 0 ? r.id : r.id.substring(0, i);
}

bool _noPerson(String key) => key == '~none' || key.endsWith('|~none');

/// Отчёт «По кассирам».
ReportVisual? cashiersVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'cashier';
  final split = view != 'cashier';
  final data = input.data;
  final t = input.table;
  final c = input.completeness;
  final found = input.searching ? 'по найденным строкам' : null;
  final present = <_Measure>[
    for (final m in _cashierMeasures)
      if (data.column(m.key) != null) m,
  ];
  if (present.isEmpty) return null;
  final measure = present.first;
  final rows = input.liveRows.toList();
  final people = <String>{for (final r in data.rows) _personOf(r, split)};

  // ── Плитки ──────────────────────────────────────────────────────────────
  String? heroSub() {
    if (found != null) return found;
    if (measure.key != 'received' || data.column('cash') == null) return null;
    final cash = totalValue(t, 'cash', c, _pay);
    final noncash = totalValue(t, 'noncash', c, _pay);
    if (cash == null || noncash == null) return null;
    return 'наличными ${reportMoney(cash)} · безналичными '
        '${reportMoney(noncash)}';
  }

  final hero = ReportFigureSpec(
    label: measure.label,
    value: totalValue(t, measure.key, c, measure.sections),
    partial: totalPartial(t, measure.key, c, measure.sections),
    sub: heroSub(),
  );
  final tiles = <ReportFigureSpec>[
    for (final m in present.skip(1))
      _tile(input, m.key, m.label, m.sections, sub: found),
  ];

  // Рейтинг — только когда в ПОКАЗАННЫХ строках два названных сотрудника
  // и больше. Раньше «один кассир» считался по всем строкам вместе с
  // «Автор не указан»: кассир и операции без автора давали «двоих», и
  // рисовалась полоса во всю ширину; поиск по имени — тоже. Строк нет
  // вовсе — рейтинг остаётся: вместо него скажут «по запросу строк нет».
  final named = rows.where((r) => !_noPerson(r.id)).length;
  final charts = switch (view) {
    'shift' => _cashierShifts(input, rows, measure),
    'day' => _cashierDays(input, rows, measure),
    _ =>
      people.length <= 1 || (rows.isNotEmpty && named < 2)
          ? const <ReportChart>[]
          : _cashierRank(input, rows, measure),
  };
  return ReportVisual(
    hero: hero,
    stats: tiles.take(4).toList(),
    charts: charts,
  );
}

List<ReportChartNote> _cashierNotes(ReportVisualInput input, _Measure m) =>
    <ReportChartNote>[
      ..._sectionNotes(input, <String, String>{
        for (final s in m.sections) s: m.label.toLowerCase(),
      }),
      ?_searchNote(input, 'строки'),
      if (input.filters['method'] != null)
        const ReportChartNote(
          'Отбор «Способ оплаты»: у смешанной оплаты — только её часть в '
          'этом способе.',
          kind: ReportNoteKind.info,
        ),
    ];

/// Несколько кассиров, разрез «По кассирам»: рейтинг по графе. «Поступило»
/// — полосой из двух частей «наличными | безналичными» (как в макете), в
/// одном тоне; возвраты, расходы, изъятия — приглушённым текстом строки:
/// шесть рядов полосами были бы пёстрой лентой, которую не прочесть.
///
/// Раньше полоса была одноцветной, а наличные и безналичные — только
/// текстом под ней: считалось, что набор не умеет части полосы. Умеет
/// ([RankedSpec.parts]) — так уже нарисованы расходы по статьям.
List<ReportChart> _cashierRank(
  ReportVisualInput input,
  List<ReportRow> rows,
  _Measure m,
) {
  // Части — ячейки «наличными» и «безналичными» той же строки, их сумма —
  // её «Поступило». Колонок нет (отбор «Способ оплаты») — полоса одна.
  final split = m.key == 'received' && input.data.column('cash') != null;
  String? noteOf(ReportRow r) {
    final parts = <String>[];
    if (m.key == 'received' && r.applies('cash')) {
      final cash = cellNum(r, 'cash'), non = cellNum(r, 'noncash');
      parts.add(
        'наличными ${cash == null ? '—' : reportMoney(cash)} · безналичными '
        '${non == null ? '—' : reportMoney(non)}',
      );
    }
    // Уход денег из кассы — со знаком минус, как в «Доходах» и «По
    // клиникам»; внесение — с плюсом.
    for (final (key, word, sign) in const <(String, String, String)>[
      ('refunds', 'возвраты', '−'),
      ('expenses', 'расходы', '−'),
      ('withdrawals', 'изъятия', '−'),
      ('deposits', 'внесения', '+'),
    ]) {
      if (key == m.key || !r.applies(key)) continue;
      final v = cellNum(r, key);
      if (v == 0) continue;
      parts.add('$word ${v == null ? '—' : '$sign${reportMoney(v)}'}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  final items = _ranked(<RankedEntry>[
    for (final r in rows)
      if (!_noPerson(r.id))
        RankedEntry(
          label: r.applies('clinic')
              ? '${cellText(r, 'name')} · ${cellText(r, 'clinic')}'
              : cellText(r, 'name'),
          value: cellNum(r, m.key),
          rowId: r.id,
          note: noteOf(r),
          parts: split
              ? <num?>[cellNum(r, 'cash'), cellNum(r, 'noncash')]
              : const <num?>[],
        ),
  ]);
  return <ReportChart>[
    ReportChart(
      id: 'cashiers-rank',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: m.label,
          title: '${m.label} по кассирам',
          subtitle: sectionsPartial(input.completeness, m.sections)
              ? 'сом · нажмите строку — операции'
              : 'сом · доля от всех · нажмите строку — операции',
          spec: RankedSpec(
            seriesKey: m.key,
            seriesLabel: m.label,
            tone: m.tone,
            items: items,
            // Раздел графы прочитан не весь — доли от неполной суммы нет.
            sharesPartial: sectionsPartial(input.completeness, m.sections),
            move: _moveMeasure(m),
            parts: split
                ? <ReportSeries>[
                    ReportSeries('cash', 'Наличными', m.tone),
                    ReportSeries('noncash', 'Безналичными', m.tone),
                  ]
                : const <ReportSeries>[],
            residual: <RankedResidualSpec>[
              for (final r in rows)
                if (_noPerson(r.id))
                  RankedResidualSpec(
                    label: cellText(r, 'name'),
                    value: cellNum(r, m.key),
                    note: 'операции без автора',
                    rowId: r.id,
                  ),
            ],
          ),
          problem: _problemOf(
            input,
            <num?>[for (final r in rows) cellNum(r, m.key)],
            m.sections,
            what: m.label,
            empty: 'За период операций нет',
          ),
          notes: _cashierNotes(input, m),
          footer:
              'Сотрудник — тот, кто провёл операцию. «Операций» в график не '
              'входят: там и погашенные, и счета в долг.',
        ),
      ],
    ),
  ];
}

/// Стопка «по людям»: цвет — по итогу графы за весь отчёт.
_Stack _peopleStack(List<ReportRow> rows, _Measure m) {
  final totals = <String, num>{};
  final labels = <String, String>{};
  for (final r in rows) {
    final k = _personOf(r, true);
    totals[k] = (totals[k] ?? 0) + (cellNum(r, m.key) ?? 0);
    labels[k] = r.applies('clinic')
        ? '${cellText(r, 'name')} · ${cellText(r, 'clinic')}'
        : cellText(r, 'name');
  }
  return _stackOf(totals: totals, labels: labels, unspecified: _noPerson);
}

/// Разрез «Кассир × смена»: столбец — смена (по времени открытия), части —
/// кассиры. Открытая смена ещё идёт — штриховка «ещё идёт».
List<ReportChart> _cashierShifts(
  ReportVisualInput input,
  List<ReportRow> rows,
  _Measure m,
) {
  if (rows.isEmpty) {
    return <ReportChart>[
      _emptyChart(input, 'cashiers-shifts', '${m.label} по сменам', m),
    ];
  }
  final stack = _peopleStack(rows, m);
  final complete = sectionsComplete(input.completeness, m.sections);
  final lines = <String, ({String axis, String title, bool open})>{};
  for (final l in input.ctx.ledger.shiftLines) {
    final at = l.shift?.openedAt;
    final day = l.shift?.day ?? '';
    lines[l.key] = (
      axis: at != null
          ? '${at.day.toString().padLeft(2, '0')}.${at.month.toString().padLeft(2, '0')}'
          : (day.length >= 10
                ? '${day.substring(8, 10)}.${day.substring(5, 7)}'
                : '—'),
      title: l.label,
      open: l.shift?.isOpen ?? false,
    );
  }
  String cellOf(ReportRow r) {
    final i = r.id.lastIndexOf('|');
    return i < 0 ? '' : r.id.substring(i + 1);
  }

  final byShift = <String, List<ReportRow>>{};
  final sortKey = <String, String>{};
  final label = <String, String>{};
  for (final r in rows) {
    final k = cellOf(r);
    (byShift[k] ??= <ReportRow>[]).add(r);
    final v = r['shift'];
    sortKey[k] = v is ReportText ? v.key : k;
    label[k] = v is ReportText ? v.text : k;
  }
  final order = byShift.keys.toList()
    ..sort((a, b) => sortKey[a]!.compareTo(sortKey[b]!));
  final keys = <String>[for (final s in stack.series) s.key];
  final slots = <ColumnSlotSpec>[
    for (final k in order)
      () {
        final list = byShift[k]!;
        final line = lines[k];
        final above = <num?>[
          for (final sk in keys)
            _part(<num?>[
              for (final r in list)
                if (stack.keyOf(_personOf(r, true)) == sk) cellNum(r, m.key),
            ], zeroWhenEmpty: complete),
        ];
        final total = _sum(above);
        return ColumnSlotSpec(
          key: k,
          axisLabel: k == '~none' ? 'вне смены' : (line?.axis ?? '—'),
          title: line?.title ?? label[k]!,
          above: above,
          rowId: list.length == 1 ? list.first.id : null,
          running: line?.open ?? false,
          tip: <ReportTipLine>[
            ReportTipLine(
              '${m.label} ${total == null ? '—' : reportMoney(total, currency: true)}',
              strong: true,
            ),
            for (var i = 0; i < keys.length; i++)
              if (above[i] == null || above[i] != 0)
                ReportTipLine(
                  '${stack.series[i].label}: '
                  '${above[i] == null ? '—' : reportMoney(above[i]!, currency: true)}',
                ),
            if (line?.open ?? false)
              const ReportTipLine('смена открыта — цифра вырастет'),
          ],
        );
      }(),
  ];
  return <ReportChart>[
    ReportChart(
      id: 'cashiers-shifts',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: m.label,
          title: '${m.label} по сменам',
          // Смен за месяц — 30–60: график листается вбок и открывается на
          // свежих справа. Без подсказки ранние смены за краем выглядели бы
          // как «их не было».
          subtitle:
              'сом · столбец — смена с операциями, части — кассиры'
              '${slots.length > 20 ? ' · ранние смены — левее, листайте' : ''}',
          spec: BucketColumnsSpec(
            // Раздел графы прочитан не весь — столбцы «не менее».
            above: <ReportSeries>[
              for (final x in stack.series)
                x.withPartial(sectionsPartial(input.completeness, m.sections)),
            ],
            slots: slots,
            labelAll: false,
          ),
          problem: slots.every((s) => s.above.every((v) => v == null))
              ? _problemOf(
                  input,
                  const <num?>[null],
                  m.sections,
                  what: m.label,
                  empty: '',
                )
              : null,
          notes: _cashierNotes(input, m),
          footer:
              'Смены — по времени открытия; только смены, где были операции. '
                      '${_stackFooter(stack, 'кассиром')}'
                  .trim(),
        ),
      ],
    ),
  ];
}

/// Разрез «Кассир × день»: столбцы по непрерывному календарю, части —
/// кассиры.
List<ReportChart> _cashierDays(
  ReportVisualInput input,
  List<ReportRow> rows,
  _Measure m,
) {
  final stack = _peopleStack(rows, m);
  final slots = _stackedCalendar(
    input: input,
    rows: rows,
    dayOf: (r) {
      final d = r['day'];
      return d is String ? d : '';
    },
    stack: stack,
    entityOf: (r) => _personOf(r, true),
    valueOf: (r) => cellNum(r, m.key),
    zeroWhenEmpty: sectionsComplete(input.completeness, m.sections),
    type: ReportValueType.money,
  );
  return <ReportChart>[
    ReportChart(
      id: 'cashiers-days',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: m.label,
          title: '${m.label} по дням',
          subtitle: 'сом · части столбца — кассиры',
          spec: TimeColumnsSpec(
            unit: ReportTimeUnit.day,
            // Раздел графы прочитан не весь — столбцы «не менее».
            above: <ReportSeries>[
              for (final x in stack.series)
                x.withPartial(sectionsPartial(input.completeness, m.sections)),
            ],
            slots: slots,
          ),
          problem: _timeProblem(input, slots, m),
          notes: <ReportChartNote>[
            ...sectionChartNotes(input.completeness, <String, String>{
              for (final s in m.sections) s: m.label.toLowerCase(),
            }),
            ...timeChartNotes(input),
          ],
          footer:
              '${_stackFooter(stack, 'кассиром')}День без операций — ноль; '
              'день, который не загрузился, — штриховка и «—».',
        ),
      ],
    ),
  ];
}

ReportChart _emptyChart(
  ReportVisualInput input,
  String id,
  String title,
  _Measure m,
) => ReportChart(
  id: id,
  variants: <ReportChartVariant>[
    ReportChartVariant(
      label: m.label,
      title: title,
      spec: BucketColumnsSpec(above: <ReportSeries>[], slots: const []),
      problem: _problemOf(
        input,
        const <num?>[],
        m.sections,
        what: m.label,
        empty: 'За период операций нет',
      ),
    ),
  ],
);

// ─────────────────────────────────────────────────────────────────────────────
// 13. Финансовые операции (реестр)
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _registrySections = <String>{
  kSecPayments,
  kSecRefunds,
  kSecInvoices,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

/// Разделы, из которых приходят операции вида [t].
Set<String> _sectionsOfType(LedgerOpType t) => switch (t) {
  LedgerOpType.sale || LedgerOpType.debtPayment => _pay,
  LedgerOpType.refund => _ref,
  LedgerOpType.invoice => const <String>{kSecInvoices},
  LedgerOpType.expense => _exp,
  LedgerOpType.withdrawal => const <String>{kSecWithdrawals},
  LedgerOpType.deposit ||
  LedgerOpType.correctionIn ||
  LedgerOpType.correctionOut => const <String>{kSecAdjustments},
};

/// Смысловой цвет вида операции — тот же, что у этого вида в отчётах 3–4:
/// деньги пришли — бирюза, начисление — синий, возврат — нейтральный,
/// расход — терракота, корректировки ОБОИХ знаков — пурпурный (cat4,
/// «Корректировки» «моста» и «По дням»). Изъятия и внесения — перемещение:
/// серой штриховкой ([_typeMove]), их тон заливкой не рисуется.
///
/// Раньше: обе корректировки были серыми «Прочие» (того же цвета, что
/// свёрнутый хвост); потом изъятия стали фиолетовыми (cat6 — «Карта» и
/// «Результат» в соседних отчётах), а «Корректировка −» — коричневой (cat7 —
/// «Перевод»). Один цвет значил два смысла, а изъятие в реестре выглядело
/// не так, как в отчётах 3–4. Две части одного смысла (корректировки «+» и
/// «−», изъятия и внесения) различаются подписью строки под полосой.
ChartTone _typeTone(LedgerOpType? t) => switch (t) {
  LedgerOpType.sale => ChartTone.income,
  LedgerOpType.debtPayment => ChartTone.debtPayments,
  LedgerOpType.invoice => ChartTone.accrued,
  LedgerOpType.refund => ChartTone.refunds,
  LedgerOpType.expense => ChartTone.expense,
  LedgerOpType.withdrawal || LedgerOpType.deposit => ChartTone.other,
  LedgerOpType.correctionIn || LedgerOpType.correctionOut => ChartTone.cat4,
  null => ChartTone.other,
};

/// Вид — перемещение: штриховка «моста», а не заливка.
bool _typeMove(LedgerOpType? t) =>
    t == LedgerOpType.withdrawal || t == LedgerOpType.deposit;

/// Отчёт «Финансовые операции (реестр)»: журнал — большого графика нет.
/// Полоса цифр из итогов таблицы, «погашено» отдельной плиткой (в итоги не
/// входит) и тонкая полоса «из чего состоит журнал» по числу операций.
ReportVisual? registryVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final data = input.data;
  final t = input.table;
  final c = input.completeness;
  final found = input.searching ? 'по найденным строкам' : null;
  final typeName = input.filters['type'];
  LedgerOpType? type;
  for (final x in LedgerOpType.values) {
    if (x.name == typeName) type = x;
  }
  final sections = type == null ? _registrySections : _sectionsOfType(type);
  final rows = input.liveRows.toList();

  // ── Операций по дням — спарклайн плитки ─────────────────────────────────
  String dayOf(ReportRow r) {
    final w = r['when'];
    final k = w is ReportText ? w.key : '';
    return k.length >= 10 ? k.substring(0, 10) : '';
  }

  List<num?>? spark;
  if (!input.searching) {
    final perDay = <String, int>{};
    for (final r in rows) {
      perDay[dayOf(r)] = (perDay[dayOf(r)] ?? 0) + 1;
    }
    final zero = sectionsComplete(c, sections);
    spark = <num?>[
      for (final s in reportCalendar(
        input.ctx.range,
        input.ctx.today,
        ReportTimeUnit.day,
      ))
        perDay[s.key] ?? (zero ? 0 : null),
    ];
  }

  // ── Погашено: число и сумма погашенных строк таблицы ────────────────────
  final voided = <ReportRow>[
    for (final r in t.rows)
      if (r.voided) r,
  ];
  num? voidedSum = 0;
  for (final r in voided) {
    for (final k in const <String>['inflow', 'outflow', 'debt', 'amount']) {
      if (!r.applies(k)) continue;
      final v = r[k];
      if (v is num && voidedSum != null) {
        voidedSum += v;
      } else if (v is! num) {
        voidedSum = null;
      }
    }
  }

  final count = ReportFigureSpec(
    label: 'Операций',
    value: t.totals.count,
    type: ReportValueType.number,
    partial: sectionsFailed(c, sections) || sectionsPartial(c, sections),
    sub: found ?? 'без погашенных',
    sparkline: spark,
  );
  final stats = <ReportFigureSpec>[
    if (data.column('inflow') != null) ...<ReportFigureSpec>[
      _tile(input, 'inflow', 'Приход', const <String>{
        kSecPayments,
        kSecAdjustments,
      }, sub: found ?? 'оплаты, долги, внесения'),
      _tile(input, 'outflow', 'Расход', const <String>{
        kSecRefunds,
        kSecExpenses,
        kSecWithdrawals,
        kSecAdjustments,
      }, sub: found ?? 'возвраты, расходы, изъятия'),
      _tile(input, 'debt', 'Счета в долг', const <String>{
        kSecInvoices,
      }, sub: found ?? 'начисление, не деньги'),
    ] else if (data.column('amount') != null)
      _tile(
        input,
        'amount',
        type == null ? 'Сумма' : kLedgerOpTypeLabels[type]!,
        sections,
        sub: found ?? 'сумма операций вида',
      ),
    count,
    if (voided.isNotEmpty)
      // Вне итогов — приглушённым чипом (бриф реестра), где он есть.
      ReportFigureSpec(
        label: 'Погашено',
        muted: true,
        value: voidedSum == null ? null : chartSumOf(<num?>[voidedSum]).value,
        sub:
            '${voided.length} '
            '${_plural(voided.length, 'операция', 'операции', 'операций')} — '
            'не в итогах',
      ),
  ];

  // ── Из чего состоит журнал: число операций по видам ─────────────────────
  final charts = <ReportChart>[];
  if (type == null) {
    final byLabel = <String, int>{};
    for (final r in rows) {
      final k = cellText(r, 'type');
      byLabel[k] = (byLabel[k] ?? 0) + 1;
    }
    if (byLabel.length >= 2) {
      final typeOf = <String, LedgerOpType>{
        for (final e in kLedgerOpTypeLabels.entries) e.value: e.key,
      };
      final ordered = byLabel.keys.toList()
        ..sort((a, b) => byLabel[b]!.compareTo(byLabel[a]!));
      final shown = ordered.length <= 6 ? ordered : ordered.take(5).toList();
      final tail = ordered.skip(shown.length).toList();
      final segments = <SegmentSpec>[
        for (final k in shown)
          SegmentSpec(
            typeOf[k]?.name ?? k,
            '$k — ${reportNumber(byLabel[k]!)}',
            byLabel[k],
            _typeTone(typeOf[k]),
            move: _typeMove(typeOf[k]),
          ),
        if (tail.isNotEmpty)
          SegmentSpec(
            'other',
            'Прочие (${tail.length}) — '
                '${reportNumber(tail.fold<int>(0, (s, k) => s + byLabel[k]!))}',
            tail.fold<int>(0, (s, k) => s + byLabel[k]!),
            ChartTone.other,
          ),
      ];
      charts.add(
        ReportChart(
          id: 'registry-mix',
          variants: <ReportChartVariant>[
            ReportChartVariant(
              label: 'Виды',
              title: 'Операции по видам',
              subtitle: 'число операций без погашенных · доля от всех',
              spec: SegmentsSpec(
                segments: segments,
                tall: false,
                valueType: ReportValueType.number,
              ),
              notes: <ReportChartNote>[
                for (final s in _registrySections)
                  if (c.isFailed(s))
                    ReportChartNote(
                      '«${kLedgerSectionLabels[s] ?? s}» не загрузились — '
                      'этих операций в журнале нет. Это не «не было».',
                      kind: ReportNoteKind.failed,
                    )
                  else if (c.isPartial(s))
                    ReportChartNote(
                      '«${kLedgerSectionLabels[s] ?? s}»: прочитаны не все '
                      'документы — операций не меньше показанных.',
                    ),
                ?_searchNote(input, 'операции'),
              ],
            ),
          ],
        ),
      );
    }
  }
  return ReportVisual(stats: stats, charts: charts);
}

// ─────────────────────────────────────────────────────────────────────────────
// 14. Аудит действий
// ─────────────────────────────────────────────────────────────────────────────

/// Постоянный цвет модуля журнала: «Касса» всегда бирюзовая, «Финансы» —
/// терракотовые, в любом периоде и при любом отборе.
const List<String> _kAuditModuleOrder = <String>[
  'payments',
  'finance',
  'payroll',
  'services',
  'service_costing',
  'visits',
  'reports',
];

/// Отчёт «Аудит действий»: только количества — оси «сом» здесь нет.
///
/// Журнал читается последними записями: если он усечён, НЕ ПРОЧИТАНА
/// старшая часть периода. Дни до самой ранней прочитанной записи — не
/// нули, а штриховка «не прочитано»; числа — «не менее».
ReportVisual? auditVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final page = input.ctx.audit;
  final rows = input.liveRows.toList();
  final found = input.searching ? 'по найденным строкам' : null;
  final truncated = page?.truncated ?? false;
  DateTime? cut;
  if (truncated) {
    for (final e in page!.entries) {
      final at = e.createdAt;
      if (at != null && (cut == null || at.isBefore(cut))) cut = at;
    }
  }
  final cutDay = cut == null ? null : DateRange.iso(cut);
  final cutText = cut == null
      ? null
      : '${DateRange.dmy(cut)} ${cut.hour.toString().padLeft(2, '0')}:'
            '${cut.minute.toString().padLeft(2, '0')}';

  String dayOf(ReportRow r) {
    final w = r['when'];
    final k = w is ReportText ? w.key : '';
    return k.length >= 10 ? k.substring(0, 10) : '';
  }

  // ── Плитки ──────────────────────────────────────────────────────────────
  final who = <String, int>{};
  final actions = <String, int>{};
  for (final r in rows) {
    final w = cellText(r, 'who');
    who[w] = (who[w] ?? 0) + 1;
    final a = cellText(r, 'action');
    actions[a] = (actions[a] ?? 0) + 1;
  }
  String? topAction;
  for (final e in actions.entries) {
    if (topAction == null || e.value > actions[topAction]!) topAction = e.key;
  }
  final hero = ReportFigureSpec(
    label: 'Записей в журнале',
    value: rows.length,
    type: ReportValueType.number,
    partial: truncated,
    sub:
        found ??
        (truncated
            ? 'журнал прочитан с $cutText — раньше не прочитано'
            : 'финансовые записи за период'),
  );
  final stats = <ReportFigureSpec>[
    ReportFigureSpec(
      label: 'Сотрудников',
      value: who.keys.where((k) => k != '—').length,
      type: ReportValueType.number,
      partial: truncated,
      sub: found ?? 'делали записи',
    ),
    if (topAction != null)
      ReportFigureSpec(
        label: 'Чаще всего',
        value: actions[topAction],
        type: ReportValueType.number,
        partial: truncated,
        sub: '«$topAction»',
      ),
  ];

  // ── По дням, стопкой по модулям ─────────────────────────────────────────
  final byModule = <String, num>{};
  for (final r in rows) {
    final m = cellText(r, 'module');
    byModule[m] = (byModule[m] ?? 0) + 1;
  }
  final fixedSlot = <String, int>{
    for (var i = 0; i < _kAuditModuleOrder.length; i++)
      auditModuleLabel(_kAuditModuleOrder[i]): i,
  };
  final ordered = byModule.keys.toList()
    ..sort((a, b) {
      final x = byModule[b]!.compareTo(byModule[a]!);
      return x != 0 ? x : a.compareTo(b);
    });
  final shownModules = ordered.length <= 6 ? ordered : ordered.take(5).toList();
  final tail = ordered.length - shownModules.length;
  var free = _kAuditModuleOrder.length;
  final series = <ReportSeries>[
    for (final m in shownModules)
      ReportSeries('m:$m', m, categoricalTone(fixedSlot[m] ?? free++)),
    if (tail > 0) ReportSeries('other', 'Прочие ($tail)', ChartTone.other),
  ];
  final stack = _Stack(series, <String, String>{
    for (final m in shownModules) m: 'm:$m',
  });
  final slots = _stackedCalendar(
    input: input,
    rows: rows,
    dayOf: dayOf,
    stack: stack,
    entityOf: (r) => cellText(r, 'module'),
    valueOf: (_) => 1,
    zeroWhenEmpty: true,
    type: ReportValueType.number,
    unknownDay: cutDay == null
        ? null
        // День усечения прочитан с середины: без записей он — не «ноль
        // записей», а «не прочитано до …»; с записями — «не менее» (сказано
        // пометкой).
        : (d) => d != '~nodate' && d.compareTo(cutDay) <= 0,
  );
  final notes = <ReportChartNote>[
    if (truncated)
      ReportChartNote(
        'Журнал за период длиннее, чем прочитано: есть записи только с '
        '$cutText. Дни раньше — штриховка «не прочитано», а не ноль; '
        '${reportDate(cutDay!).substring(0, 5)} — не менее показанного.',
      ),
    if (input.searching)
      ReportChartNote(
        'Поиск «${input.table.view.query.trim()}»: на графике только '
        'найденные записи (${input.table.rowCount} из '
        '${input.table.sourceCount}) — остальные дни не нули, они вне '
        'поиска.',
        kind: ReportNoteKind.info,
      ),
  ];
  final charts = <ReportChart>[
    ReportChart(
      id: 'audit-days',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'По дням',
          title: 'Записи по дням',
          subtitle: 'записей · части столбца — модули',
          spec: TimeColumnsSpec(
            unit: ReportTimeUnit.day,
            above: series,
            slots: slots,
            valueType: ReportValueType.number,
            // Штриховка здесь — дни, до которых журнал не дочитан, а не
            // сбой загрузки. Раньше легенда говорила общее «Не загрузилось
            // — не ноль», и это расходилось с пометкой «не прочитано» под
            // графиком.
            unknownLabel: truncated ? 'Не прочитано — не ноль' : null,
          ),
          problem: slots.isEmpty || rows.isEmpty
              ? ReportChartProblem(
                  kind: truncated && !input.searching
                      ? ReportProblemKind.partial
                      : ReportProblemKind.empty,
                  title: input.searching
                      ? 'По запросу записей нет — графику нечего показать'
                      : (rows.isEmpty
                            ? (truncated
                                  ? 'Среди прочитанных записей финансовых нет'
                                  : 'За период финансовых записей в журнале '
                                        'нет')
                            : 'За период нет ни одного прошедшего дня'),
                  message: truncated && rows.isEmpty && !input.searching
                      ? 'Журнал прочитан не весь (с $cutText) — раньше '
                            'записи могли быть.'
                      : null,
                )
              : null,
          notes: notes,
          footer:
              'Только количества записей: что именно изменилось — в таблице '
              'и в расшифровке записи.',
        ),
      ],
    ),
  ];

  // ── Кто сколько записей сделал ──────────────────────────────────────────
  final named = who.keys.where((k) => k != '—').toList();
  if (named.length >= 2) {
    charts.add(
      ReportChart(
        id: 'audit-staff',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'Сотрудники',
            title: 'Записи по сотрудникам',
            subtitle: truncated ? 'записей' : 'записей · доля от всех',
            spec: RankedSpec(
              seriesKey: 'entries',
              seriesLabel: 'Записей',
              tone: ChartTone.cat1,
              valueType: ReportValueType.number,
              // Журнал прочитан не весь — доли от неполного счёта нет.
              sharesPartial: truncated,
              items: _ranked(<RankedEntry>[
                for (final k in named) RankedEntry(label: k, value: who[k]),
              ]),
              residual: <RankedResidualSpec>[
                if (who.containsKey('—'))
                  RankedResidualSpec(label: 'Автор не указан', value: who['—']),
              ],
            ),
            notes: <ReportChartNote>[
              if (truncated)
                ReportChartNote(
                  'Журнал прочитан с $cutText — записей у каждого не меньше '
                  'показанных.',
                ),
              ?_searchNote(input, 'записи'),
            ],
          ),
        ],
      ),
    );
  }
  return ReportVisual(hero: hero, stats: stats, charts: charts);
}
