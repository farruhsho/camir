import '../../../core/charts/chart_tone.dart';
import '../../payments/domain/payment.dart'
    show kPayMethodLabels, kPayMethods, kPayUnknownLabel, kPayUnknownMethod;
import '../domain/finance_ledger.dart'
    show
        LedgerCompleteness,
        kLedgerSectionLabels,
        kSecAdjustments,
        kSecExpenses,
        kSecInvoices,
        kSecPayments,
        kSecReceivables,
        kSecRefunds,
        kSecShifts,
        kSecWithdrawals,
        kUnallocatedRefundKey,
        kUnlinkedKey;
import 'report_definitions.dart'
    show kFlowPartialMark, kReceivablePatientKey, kShiftRecomputeUnknownMark;
import 'report_engine.dart';
import 'report_income_direction.dart';
import 'report_visuals.dart';

/// Наглядная часть денежных отчётов (PLAN.md §5, отчёты 1–8).
///
/// Каждый построитель берёт числа ТОЛЬКО из ячеек показанной таблицы и её
/// итогов (см. `report_visuals.dart`). Новый отчёт добавляется строкой в
/// [kMoneyVisuals] и тестом, что суммы рядов равны «Итого»
/// (`test/report_visuals_helpers.dart`, `test/rv_money_visuals_test.dart`).
final Map<String, ReportVisualEntry> kMoneyVisuals =
    <String, ReportVisualEntry>{
      'income': const ReportVisualEntry(incomeVisual, usesPrevious: true),
      'expenses': const ReportVisualEntry(expensesVisual, usesPrevious: true),
      'cashflow': const ReportVisualEntry(cashflowVisual),
      'cashbook': const ReportVisualEntry(cashbookVisual),
      'shifts': const ReportVisualEntry(shiftsVisual),
      'methods': const ReportVisualEntry(methodsVisual),
      'refunds': const ReportVisualEntry(refundsVisual),
      'receivables': const ReportVisualEntry(receivablesVisual),
    };

// ─────────────────────────────────────────────────────────────────────────────
// 1. Доходы
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _pay = <String>{kSecPayments};
const Set<String> _inv = <String>{kSecInvoices};
const Set<String> _ref = <String>{kSecRefunds};
const Set<String> _payInv = <String>{kSecPayments, kSecInvoices};
const Set<String> _payRef = <String>{kSecPayments, kSecRefunds};

/// Отчёт «Доходы»: по дням/неделям/месяцам — столбцы по календарю
/// («Поступило | Начислено»), по услугам и по направлениям — рейтинг с
/// группами ABC.
ReportVisual? incomeVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'day';
  if (view == 'service') return _incomeRanked(input, _kServiceRanking);
  if (view == kIncomeViewDirection) {
    // Без прайса разбивки нет (строк нет вовсе): причина — словами в
    // таблице и предупреждениях, а пустой график с плитками «—» сказал бы
    // меньше.
    if (directionsUnavailableReason(input.ctx.directions) != null) {
      return null;
    }
    return _incomeRanked(input, _kDirectionRanking);
  }
  final unit = switch (view) {
    'week' => ReportTimeUnit.week,
    'month' => ReportTimeUnit.month,
    _ => ReportTimeUnit.day,
  };
  return _incomeTime(input, unit);
}

/// Средний чек — показатель всей клиники из [ReportData.summary]: отбор по
/// кассиру его не меняет, и плитка это говорит.
ReportFigureSpec? _averageCheck(ReportVisualInput input) {
  ReportFigure? find(List<ReportFigure> s) {
    for (final f in s) {
      if (f.label == 'Средний чек') return f;
    }
    return null;
  }

  final f = find(input.data.summary);
  if (f == null) return null;
  final prev = input.previous == null
      ? null
      : find(input.previous!.data.summary);
  final payPartial = sectionsPartial(input.completeness, _pay);
  return ReportFigureSpec(
    label: 'Средний чек',
    value: f.value,
    // Среднее «не менее» не бывает: по части платежей оно может сдвинуться
    // в любую сторону. Раньше здесь стояло partial — и плитка писала «не
    // менее 2 896», неправду о нижней границе. Теперь — само число и
    // словами, что оно по неполным данным.
    //
    // Коротко и первой строкой: подпись плитки — две строки с многоточием,
    // и полная подсказка определения («прямые продажи без оплат долга · по
    // неполным данным — может измениться в любую сторону») обрезалась на
    // «… по не…» и на телефоне, и на широком экране — среднее читалось
    // точным. Полный текст — в подсказке (hint) и в выгрузке.
    sub: payPartial ? 'по неполным данным' : 'прямые продажи без оплат долга',
    // Целым сомом, как на «Обзоре»: «2 896,2» у среднего — ложная точность.
    whole: true,
    scope: 'вся клиника, без отбора',
    hint: f.hint,
    delta: reportDelta(
      f.value,
      prev?.value,
      versus: input.previous?.versus ?? '',
      currentPartial: sectionsPartial(input.completeness, _pay),
      previousPartial:
          input.previous != null &&
          sectionsPartial(input.previous!.completeness, _pay),
      upIsGood: null,
    ),
  );
}

ReportDelta? _deltaOf(
  ReportVisualInput input,
  String col,
  Set<String> sections, {
  bool? upIsGood = true,
}) {
  final prev = input.previous;
  if (prev == null || input.searching) return null;
  final c = input.completeness;
  return reportDelta(
    totalValue(input.table, col, c, sections),
    sectionsFailed(prev.completeness, sections) ? null : prev.table.totals[col],
    versus: prev.versus,
    currentPartial: totalPartial(input.table, col, c, sections),
    previousPartial:
        prev.table.totals.isPartial(col) ||
        sectionsPartial(prev.completeness, sections),
    upIsGood: upIsGood,
  );
}

ReportVisual _incomeTime(ReportVisualInput input, ReportTimeUnit unit) {
  final t = input.table;
  final c = input.completeness;
  num? total(String col, Set<String> s) => totalValue(t, col, c, s);
  bool partial(String col, Set<String> s) => totalPartial(t, col, c, s);
  final unitWord = switch (unit) {
    ReportTimeUnit.day => 'дням',
    ReportTimeUnit.week => 'неделям',
    ReportTimeUnit.month => 'месяцам',
  };
  final unitOne = switch (unit) {
    ReportTimeUnit.day => 'этого дня',
    ReportTimeUnit.week => 'этой недели',
    ReportTimeUnit.month => 'этого месяца',
  };

  // ── Ряды: только ячейки строки ────────────────────────────────────────
  num? minus(num? a, num? b) => (a == null || b == null) ? null : a - b;
  final direct = TimeSeriesDef(
    series: const ReportSeries('direct', 'Прямые продажи', ChartTone.income),
    valueOf: (r) => minus(cellNum(r, 'received'), cellNum(r, 'debt')),
    sections: _pay,
  );
  final debt = TimeSeriesDef(
    series: const ReportSeries('debt', 'Оплата долгов', ChartTone.debtPayments),
    valueOf: (r) => cellNum(r, 'debt'),
    sections: _pay,
  );
  final refunds = TimeSeriesDef(
    series: const ReportSeries(
      'refunds',
      'Возвраты (вниз от нуля)',
      ChartTone.refunds,
    ),
    valueOf: (r) => cellNum(r, 'refunds'),
    sections: _ref,
  );
  final sales = TimeSeriesDef(
    series: const ReportSeries('sales', 'Продажи', ChartTone.accrued),
    valueOf: (r) => minus(cellNum(r, 'accrued'), cellNum(r, 'invoiced')),
    sections: _payInv,
  );
  final invoiced = TimeSeriesDef(
    series: const ReportSeries(
      'invoiced',
      'Счета в долг',
      ChartTone.accruedInvoices,
    ),
    valueOf: (r) => cellNum(r, 'invoiced'),
    sections: _inv,
  );

  final prevWanted = unit == ReportTimeUnit.day;
  // Подпись линии — название прошлого периода («Предыдущие 30 дней»), как
  // в макете; раньше здесь стояло постоянное «Прошлый период».
  final prevLabel = input.previous == null || !prevWanted || input.searching
      ? null
      : previousLegendLabel(input.previous!);
  final prevName = input.previous == null
      ? 'прошлый период'
      : previousPeriodName(input.previous!);

  List<ReportTipLine> receivedTip(ReportRow? row, CalendarSlot s, num? p) {
    if (row == null) {
      return <ReportTipLine>[
        ReportTipLine(
          sectionsComplete(c, _payRef)
              ? (s.running ? 'Операций пока нет' : 'Операций не было')
              : 'Не загрузилось — это не ноль',
          strong: true,
        ),
        if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}'),
      ];
    }
    final rec = cellNum(row, 'received');
    final d = cellNum(row, 'debt');
    final ref = cellNum(row, 'refunds');
    final pct = (rec != null && p != null && p != 0)
        ? ' (${(rec - p) >= 0 ? '+' : '−'}'
              '${reportNumber(double.parse(((rec - p).abs() / p * 100).toStringAsFixed(0)))} %)'
        : '';
    return <ReportTipLine>[
      ReportTipLine('Поступило ${tipMoney(rec)}', strong: true),
      ReportTipLine('прямые ${tipMoney(minus(rec, d))} · долги ${tipMoney(d)}'),
      ReportTipLine(
        'возвраты ${ref == null ? '—' : (ref == 0 ? '0' : tipMoney(-ref))}'
        ' · чистые ${tipMoney(cellNum(row, 'net'))}',
      ),
      ReportTipLine('платежей: ${cellText(row, 'checks')}'),
      if (s.running) const ReportTipLine('ещё идёт — цифра вырастет'),
      if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}$pct'),
    ];
  }

  List<ReportTipLine> accruedTip(ReportRow? row, CalendarSlot s, num? p) {
    if (row == null) {
      return <ReportTipLine>[
        ReportTipLine(
          sectionsComplete(c, _payInv)
              ? (s.running ? 'Начислений пока нет' : 'Начислений не было')
              : 'Не загрузилось — это не ноль',
          strong: true,
        ),
        if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}'),
      ];
    }
    final acc = cellNum(row, 'accrued');
    final inv = cellNum(row, 'invoiced');
    return <ReportTipLine>[
      ReportTipLine('Начислено ${tipMoney(acc)}', strong: true),
      ReportTipLine(
        'продажи ${tipMoney(minus(acc, inv))} · в долг ${tipMoney(inv)}',
      ),
      if (s.running) const ReportTipLine('ещё идёт — цифра вырастет'),
      if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}'),
    ];
  }

  final receivedSlots = timeSlotsFromRows(
    input: input,
    unit: unit,
    above: <TimeSeriesDef>[direct, debt],
    below: <TimeSeriesDef>[refunds],
    previousOf: prevWanted ? (r) => cellNum(r, 'received') : null,
    previousSections: _pay,
    tipOf: receivedTip,
  );
  final accruedSlots = timeSlotsFromRows(
    input: input,
    unit: unit,
    above: <TimeSeriesDef>[sales, invoiced],
    previousOf: prevWanted ? (r) => cellNum(r, 'accrued') : null,
    previousSections: _payInv,
    tipOf: accruedTip,
  );

  ReportChartProblem? problemOf(
    List<ColumnSlotSpec> slots,
    Set<String> sections,
    String what,
  ) {
    if (slots.isEmpty) {
      return ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: input.searching
            ? 'По запросу строк нет — графику нечего показать'
            : 'За период нет ни одного прошедшего дня',
      );
    }
    final failed = sections.where(c.isFailed).toList();
    if (slots.every((s) => s.above.every((v) => v == null))) {
      return ReportChartProblem(
        kind: ReportProblemKind.failed,
        title: '$what не посчитаны',
        message:
            '${failed.isEmpty ? 'Данные' : sectionNames(failed)} не '
            'загрузились — это НЕ ноль. Цифры появятся, когда раздел '
            'загрузится.',
      );
    }
    return null;
  }

  final subtitle = 'сом · нажмите столбец — операции $unitOne';
  final common = timeChartNotes(
    input,
    previousWanted:
        prevWanted && input.previousState != ReportPreviousState.off,
    previousSections: _pay,
  );
  final chart = ReportChart(
    id: 'income-time',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Поступило',
        title: 'Поступления по $unitWord',
        subtitle: subtitle,
        spec: TimeColumnsSpec(
          unit: unit,
          above: <ReportSeries>[
            direct.seriesFor(input.completeness),
            debt.seriesFor(input.completeness),
          ],
          below: <ReportSeries>[refunds.seriesFor(input.completeness)],
          slots: receivedSlots,
          previousLabel: prevLabel,
        ),
        problem: problemOf(receivedSlots, _pay, 'Поступления'),
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, const <String, String>{
            kSecPayments: 'поступления',
            kSecRefunds: 'возвраты (вниз от нуля)',
          }),
          ...common,
        ],
        footer:
            'Возвраты — по дню возврата, а не платежа. День без операций — '
            'ноль; день, который не загрузился, — штриховка и «—».',
      ),
      ReportChartVariant(
        label: 'Начислено',
        title: 'Начисления по $unitWord',
        subtitle: subtitle,
        spec: TimeColumnsSpec(
          unit: unit,
          above: <ReportSeries>[
            sales.seriesFor(input.completeness),
            invoiced.seriesFor(input.completeness),
          ],
          slots: accruedSlots,
          previousLabel: prevLabel,
        ),
        problem: problemOf(accruedSlots, _payInv, 'Начисления'),
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, const <String, String>{
            kSecPayments: 'продажи',
            kSecInvoices: 'счета в долг',
          }),
          ...common,
        ],
        footer:
            'Счета в долг — по дню счёта. Оплата долга — это поступление '
            'денег, а не второе начисление.',
      ),
    ],
  );

  // ── Плитки: из итогов ПОКАЗАННОЙ таблицы — следуют за отбором ─────────
  final found = input.searching ? 'по найденным строкам' : null;
  final debtTotal = total('debt', _pay);
  final invTotal = total('invoiced', _inv);
  final hero = ReportFigureSpec(
    label: 'Чистые поступления',
    period: reportPeriodShort(input.ctx.range),
    value: total('net', _payRef),
    partial: partial('net', _payRef),
    sub: found ?? 'поступило минус возвраты',
    delta: _deltaOf(input, 'net', _payRef),
    sparkline: input.searching
        ? null
        : <num?>[
            for (final s in receivedSlots)
              s.rowId == null
                  ? (sectionsComplete(c, _payRef) ? 0 : null)
                  : cellNum(_rowById(input, s.rowId!)!, 'net'),
          ],
  );
  final avg = _averageCheck(input);
  return ReportVisual(
    hero: hero,
    stats: <ReportFigureSpec>[
      ReportFigureSpec(
        label: 'Поступило',
        value: total('received', _pay),
        partial: partial('received', _pay),
        sub: debtTotal == null || debtTotal == 0
            ? found
            : 'в т. ч. оплата долгов ${reportMoney(debtTotal)}',
        delta: _deltaOf(input, 'received', _pay),
      ),
      ReportFigureSpec(
        label: 'Начислено',
        value: total('accrued', _payInv),
        partial: partial('accrued', _payInv),
        sub: invTotal == null || invTotal == 0
            ? found
            : 'из них счетами в долг ${reportMoney(invTotal)}',
        delta: _deltaOf(input, 'accrued', _payInv),
      ),
      ReportFigureSpec(
        label: 'Возвраты',
        value: total('refunds', _ref),
        partial: partial('refunds', _ref),
        sub: found ?? 'по дню возврата',
        delta: _deltaOf(input, 'refunds', _ref, upIsGood: false),
      ),
      ?avg,
    ],
    charts: <ReportChart>[chart],
    usedSummary: <String>{if (avg != null) avg.label},
  );
}

ReportRow? _rowById(ReportVisualInput input, String id) {
  for (final r in input.table.rows) {
    if (r.id == id) return r;
  }
  return null;
}

/// Слова и признаки рейтинга «Доходов» — общего у разрезов «По услугам» и
/// «По направлениям»: числа, доли, группы ABC и остатки считаются одним
/// кодом, различаются только подписи и то, какие строки — остатки.
class _RankedCopy {
  const _RankedCopy({
    required this.chartId,
    required this.isResidual,
    required this.residualNote,
    required this.refundsNote,
    required this.hero,
    required this.amountTitle,
    required this.qtyTitle,
    required this.unit,
    required this.searchEmpty,
    required this.periodEmpty,
    required this.failedTitle,
    required this.searchNote,
    required this.footer,
  });

  final String chartId;

  /// Строка — остаток под рейтингом (без полосы и без класса ABC).
  final bool Function(String rowId) isResidual;

  /// Пояснение остатка, входящего в начисленное, по id строки.
  final String Function(String rowId) residualNote;

  /// Пояснение строки «Возвраты без разбивки».
  final String refundsNote;

  /// Главная цифра и заголовки вариантов карточки.
  final String hero;
  final String amountTitle;
  final String qtyTitle;

  /// «услуг» / «направлений» — в разделителях ABC и подписи главной цифры.
  final String unit;
  final String searchEmpty;
  final String periodEmpty;
  final String failedTitle;

  /// «услуги» / «направления» — в пометке поиска.
  final String searchNote;
  final String footer;
}

const _RankedCopy _kServiceRanking = _RankedCopy(
  chartId: 'income-services',
  isResidual: _serviceResidual,
  residualNote: _serviceResidualNote,
  refundsNote: 'не разложены по услугам, в начисленное не входят',
  hero: 'Начислено по услугам',
  amountTitle: 'Начислено по услугам',
  qtyTitle: 'Оказано услуг',
  unit: 'услуг',
  searchEmpty: 'По запросу услуг нет',
  periodEmpty: 'За период начислений по услугам нет',
  failedTitle: 'Начислено по услугам не посчитано',
  searchNote: 'услуги',
  footer:
      'Группа ABC — вклад услуги нарастающим итогом среди услуг '
      'прайса: A — первые 80 %, B — следующие 15 %, C — '
      'остальное; «не разложено» в группы не входит. Доли — от '
      'всего начисленного.',
);

bool _serviceResidual(String id) =>
    id == kUnlinkedKey || id == kUnallocatedRefundKey;

String _serviceResidualNote(String id) => 'строки без услуги из прайса';

const _RankedCopy _kDirectionRanking = _RankedCopy(
  chartId: 'income-directions',
  isResidual: _directionResidual,
  residualNote: _directionResidualNote,
  refundsNote: 'не отнесены к направлению, в начисленное не входят',
  hero: 'Начислено по направлениям',
  amountTitle: 'Начислено по направлениям',
  qtyTitle: 'Оказано услуг по направлениям',
  unit: 'направлений',
  searchEmpty: 'По запросу направлений нет',
  periodEmpty: 'За период начислений по направлениям нет',
  failedTitle: 'Начислено по направлениям не посчитано',
  searchNote: 'направления',
  footer:
      'Группа ABC — вклад направления нарастающим итогом среди '
      'направлений: A — первые 80 %, B — следующие 15 %, C — остальное; '
      'строки без направления в группы не входят. Доли — от всего '
      'начисленного.',
);

bool _directionResidual(String id) => !isDirectionKey(id);

/// Что за остаток — словами под рейтингом: «Без направления» не прячется в
/// «прочих», а говорит, где это исправить.
String _directionResidualNote(String id) => switch (id) {
  kDirNoneKey => 'услугам прайса не назначено направление',
  kDirCustomKey => 'строки со своей ценой, не из прайса',
  kDirMissingKey => 'услуги нет в прайсе — направление неизвестно',
  _ => 'сумма чека не равна сумме строк',
};

ReportVisual _incomeRanked(ReportVisualInput input, _RankedCopy copy) {
  final t = input.table;
  final c = input.completeness;
  final found = input.searching ? 'по найденным строкам' : null;
  bool residual(ReportRow r) => copy.isResidual(r.id);
  final ranked = input.liveRows.where((r) => !residual(r)).toList();
  final rest = input.liveRows.where(residual).toList();

  List<RankedEntry> entries(String col) {
    final list = <RankedEntry>[
      for (final r in ranked)
        RankedEntry(
          label: cellText(r, 'name'),
          value: cellNum(r, col),
          rowId: r.id,
          note: () {
            final ref = cellNum(r, 'refunds');
            return ref != null && ref > 0
                ? 'возвраты −${reportMoney(ref)}'
                : null;
          }(),
        ),
    ];
    // Устойчиво по убыванию, неизвестные — в конце.
    final idx = <RankedEntry, int>{
      for (var i = 0; i < list.length; i++) list[i]: i,
    };
    list.sort((a, b) {
      final x = compareReportValues(a.value, b.value, ascending: false);
      return x != 0 ? x : idx[a]!.compareTo(idx[b]!);
    });
    return list;
  }

  final byAccrued = entries('accrued');
  final byQty = entries('qty');

  RankedResidualSpec residualOf(ReportRow r, String col) =>
      r.id == kUnallocatedRefundKey
      ? RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, 'refunds'),
          note: copy.refundsNote,
          inTotal: false,
          negative: true,
          rowId: r.id,
        )
      : RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, col),
          note: copy.residualNote(r.id),
          rowId: r.id,
        );
  final rawResidual = <RankedResidualSpec>[
    for (final r in rest) residualOf(r, 'accrued'),
  ];

  // Доли — от той же базы, что у полос графика: строки рейтинга ВМЕСТЕ с
  // остатками, входящими в итог («не разложено по прайсу»), т. е. «Итого»
  // таблицы. Раньше база была без «не разложено»: группа A «давала 80 %
  // начисленного», когда при крупном остатке давала меньше трети.
  final base = chartSumOf(<num?>[
    for (final e in byAccrued) e.value,
    for (final r in rawResidual)
      if (r.inTotal) r.value,
  ]).value;
  // Продажи или счета прочитаны не все — база долей нижняя граница: доли
  // не печатаются ни у полос, ни у остатка «· N % начисленного». Раньше
  // полосы печатали «5 000 · 54 %», а колонка «Доля» таблицы — «—».
  final sharesPartial = sectionsPartial(c, _payInv);
  String? pctOf(num part) => !sharesPartial && base > 0
      ? '${reportNumber(double.parse((part / base * 100).toStringAsFixed(0)))} %'
      : null;
  final accruedResidual = withResidualShares(rawResidual, pctOf);

  // Группы ABC — из колонки отчёта, а не пересчётом: разделитель перед
  // первой строкой каждой группы.
  final abcOf = <String, ReportText>{
    for (final r in ranked)
      if (r['abc'] is ReportText) r.id: r['abc']! as ReportText,
  };
  final dividers = <(int, String)>[];
  String? prevCls;
  String? aShare;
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
    final pct = pctOf(sum);
    if (cls.key == 'A') aShare = pct;
    dividers.add((
      i,
      '${cls.key} — ${copy.unit}: $n'
          '${pct == null ? '' : ' · $pct начисленного'}',
    ));
  }

  ReportChartProblem? problemOf(List<RankedEntry> items) {
    if (items.isEmpty && rest.isEmpty) {
      return ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: input.searching ? copy.searchEmpty : copy.periodEmpty,
      );
    }
    if (items.isNotEmpty && items.every((e) => e.value == null)) {
      final failed = _payInv.where(c.isFailed).toList();
      return ReportChartProblem(
        kind: ReportProblemKind.failed,
        title: copy.failedTitle,
        message:
            '${failed.isEmpty ? 'Данные' : sectionNames(failed)} не '
            'загрузились — это НЕ ноль.',
      );
    }
    return null;
  }

  final notes = <ReportChartNote>[
    ...sectionChartNotes(c, const <String, String>{
      kSecPayments: 'продажи',
      kSecInvoices: 'счета в долг',
    }).map(
      (n) => n.kind == ReportNoteKind.failed
          ? ReportChartNote(
              n.text.replaceFirst(
                'отмечены штриховкой «—»',
                'показаны «—», полос нет',
              ),
              kind: n.kind,
            )
          : ReportChartNote(
              n.text.replaceFirst(
                'столбцы не меньше показанных, дни без строк отмечены '
                    'штриховкой',
                'суммы не меньше показанных',
              ),
              kind: n.kind,
            ),
    ),
    if (input.searching)
      ReportChartNote(
        'Поиск «${t.view.query.trim()}»: в рейтинге только найденные '
        '${copy.searchNote} (${t.rowCount} из ${t.sourceCount}).',
        kind: ReportNoteKind.info,
      ),
  ];

  final chart = ReportChart(
    id: copy.chartId,
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По сумме',
        title: copy.amountTitle,
        subtitle: sharesPartial
            ? 'сом · нажмите строку — операции'
            : 'сом · доля от начисленного · нажмите строку — операции',
        spec: RankedSpec(
          seriesKey: 'accrued',
          seriesLabel: 'Начислено',
          tone: ChartTone.accrued,
          items: byAccrued,
          dividers: dividers,
          residual: accruedResidual,
          topN: 10,
          sharesPartial: sharesPartial,
        ),
        problem: problemOf(byAccrued),
        notes: notes,
        // Неполные данные — групп ABC и долей нет: пояснение не нужно.
        footer: sharesPartial ? null : copy.footer,
      ),
      ReportChartVariant(
        label: 'По количеству',
        title: copy.qtyTitle,
        subtitle: sharesPartial ? 'штук' : 'штук · доля от всех услуг',
        spec: RankedSpec(
          seriesKey: 'qty',
          seriesLabel: 'Количество',
          tone: ChartTone.accrued,
          sharesPartial: sharesPartial,
          items: byQty,
          residual: <RankedResidualSpec>[
            for (final r in rest)
              if (r.id != kUnallocatedRefundKey) residualOf(r, 'qty'),
          ],
          valueType: ReportValueType.number,
          topN: 10,
        ),
        problem: problemOf(byQty),
        notes: notes,
      ),
    ],
  );

  final abcA = abcOf.values.where((v) => v.key == 'A').length;
  final avg = _averageCheck(input);
  return ReportVisual(
    hero: ReportFigureSpec(
      label: copy.hero,
      period: reportPeriodShort(input.ctx.range),
      value: totalValue(t, 'accrued', c, _payInv),
      partial: totalPartial(t, 'accrued', c, _payInv),
      sub:
          found ??
          (abcA > 0 && !input.searching
              ? '${copy.unit} группы A: $abcA'
                    '${aShare == null ? '' : ' — дают $aShare начисленного'}'
              : null),
      delta: _deltaOf(input, 'accrued', _payInv),
    ),
    stats: <ReportFigureSpec>[
      ReportFigureSpec(
        label: 'Услуг оказано',
        value: totalValue(t, 'qty', c, _payInv),
        partial: totalPartial(t, 'qty', c, _payInv),
        type: ReportValueType.number,
        sub: found,
        delta: _deltaOf(input, 'qty', _payInv),
      ),
      ReportFigureSpec(
        label: 'Возвраты',
        value: totalValue(t, 'refunds', c, _ref),
        partial: totalPartial(t, 'refunds', c, _ref),
        sub: found ?? 'по дню возврата',
        delta: _deltaOf(input, 'refunds', _ref, upIsGood: false),
      ),
      ReportFigureSpec(
        label: 'За вычетом возвратов',
        value: totalValue(t, 'net', c, <String>{..._payInv, ..._ref}),
        partial: totalPartial(t, 'net', c, <String>{..._payInv, ..._ref}),
        sub: found ?? 'начислено минус возвраты',
      ),
      ?avg,
    ],
    charts: <ReportChart>[chart],
    usedSummary: <String>{if (avg != null) avg.label},
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Общее для отчётов 2–8
// ─────────────────────────────────────────────────────────────────────────────

/// Пометка плитки при поиске: она следует за найденными строками.
String? _found(ReportVisualInput input) =>
    input.searching ? 'по найденным строкам' : null;

/// ISO-день (или подпись, начинающаяся с него) → «28.11».
String _dm(Object? v) {
  final s = v is ReportText ? v.text : (v?.toString() ?? '');
  final m = RegExp(r'^\d{4}-(\d{2})-(\d{2})').firstMatch(s);
  return m == null ? s : '${m[2]}.${m[1]}';
}

/// Текст ячейки без «—»: для группировки и подписей.
String _textOf(ReportRow r, String key) {
  final v = r[key];
  if (v == null) return '';
  return v is ReportText ? v.text : v.toString();
}

/// Ключ порядка ячейки (время смены, возрастная корзина).
String _keyOf(ReportRow r, String key) {
  final v = r[key];
  return v is ReportText ? v.key : (v?.toString() ?? '');
}

/// «1 операция», «3 операции», «5 операций».
String _plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return '$n $one';
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return '$n $few';
  return '$n $many';
}

String _methodName(String key) => key == kPayUnknownMethod
    ? kPayUnknownLabel
    : (kPayMethodLabels[key] ?? key);

/// Порядок способов — как в кассе: наличные, карта, перевод, нераспознанный.
int _methodIndex(String key) {
  final i = kPayMethods.indexOf(key);
  return i < 0 ? kPayMethods.length : i;
}

/// Цифра [ReportData.summary] по подписи; `null` — её в отчёте нет.
ReportFigure? _summary(ReportVisualInput input, String label) {
  for (final f in input.data.summary) {
    if (f.label == label) return f;
  }
  return null;
}

/// Сумма ячеек [key] строк [rows] (как подытог группы таблицы).
ChartSum _cellSum(Iterable<ReportRow> rows, String key) => chartSumOf(<num?>[
  for (final r in rows)
    if (r.applies(key)) cellNum(r, key),
]);

/// Сумма ячеек дня/группы: часть неизвестна — неизвестна вся (часть суммы
/// выдала бы себя за целое).
num? _wholeOrNull(ChartSum s) => s.partial ? null : s.value;

/// Итог величины СО ЗНАКОМ для плитки. «Не менее» у неё не бывает: по части
/// строк сальдо не ограничено ни снизу, ни сверху, — поэтому неполный итог
/// показывается как «не посчитано», а не как «не менее +X».
num? _signedTotal(
  ReportTable t,
  String col,
  LedgerCompleteness c,
  Set<String> sections,
) => totalPartial(t, col, c, sections) ? null : totalValue(t, col, c, sections);

/// Рейтинг по убыванию, устойчиво; неизвестные — в конце.
List<RankedEntry> _desc(List<RankedEntry> list) {
  final idx = <RankedEntry, int>{
    for (var i = 0; i < list.length; i++) list[i]: i,
  };
  return List<RankedEntry>.of(list)..sort((a, b) {
    final x = compareReportValues(a.value, b.value, ascending: false);
    return x != 0 ? x : idx[a]!.compareTo(idx[b]!);
  });
}

/// Включён ли отбор отчёта по одному из [keys] (разрез — не отбор).
///
/// ЗАЧЕМ. Таблица под графиком при пустом отборе пишет «С выбранным отбором
/// строк нет», а график рядом с ней писал «За период возвратов нет» (отбор
/// «Полный» + «Карта») и «За период смен нет» (отбор «Вне смены») — то есть
/// утверждал отсутствие того, что просто отсечено фильтром.
bool _filteredBy(ReportVisualInput input, Iterable<String> keys) =>
    keys.any((k) => input.filters[k] != null);

/// Пусто: при поиске — «по запросу», при отборе [filtered] — «с отбором»;
/// «за период … нет» ([title]) — только когда смотрели всё.
ReportChartProblem _emptyProblem(
  ReportVisualInput input,
  String title, {
  bool filtered = false,
}) => ReportChartProblem(
  kind: ReportProblemKind.empty,
  title: input.searching
      ? 'По запросу строк нет — графику нечего показать'
      : (filtered
            ? 'С выбранным отбором строк нет — графику нечего показать'
            : title),
);

ReportChartProblem _failedProblem(
  LedgerCompleteness c,
  Set<String> sections,
  String title,
) {
  final failed = sections.where(c.isFailed).toList();
  return ReportChartProblem(
    kind: ReportProblemKind.failed,
    title: title,
    message:
        '${failed.isEmpty ? 'Данные' : sectionNames(failed)} не загрузились '
        '— это НЕ ноль. Цифры появятся, когда раздел загрузится.',
  );
}

/// Пометки о неполноте для графиков без календаря (рейтинг, полоса, мост):
/// упавший раздел — «—» и без полосы; прочитанный не весь — «не меньше».
List<ReportChartNote> _plainNotes(
  LedgerCompleteness c,
  Map<String, String> sectionEffect, {
  String failedEffect = 'показаны «—», полос нет',
}) => <ReportChartNote>[
  for (final e in sectionEffect.entries)
    if (c.isFailed(e.key))
      ReportChartNote(
        '«${kLedgerSectionLabels[e.key] ?? e.key}» не загрузились — '
        '${e.value} $failedEffect. Это не ноль.',
        kind: ReportNoteKind.failed,
      )
    else if (c.isPartial(e.key))
      ReportChartNote(
        '«${kLedgerSectionLabels[e.key] ?? e.key}»: прочитаны не все '
        'документы — ${e.value} не меньше показанных.',
      ),
];

ReportChartNote? _searchNote(ReportVisualInput input, String what) =>
    input.searching
    ? ReportChartNote(
        'Поиск «${input.table.view.query.trim()}»: на графике только '
        'найденные $what (${input.table.rowCount} из '
        '${input.table.sourceCount}).',
        kind: ReportNoteKind.info,
      )
    : null;

/// Ряд графика по дням, когда на день приходится НЕСКОЛЬКО строк (способ ×
/// день, отдельные возвраты): значение — сумма ячеек строк этого дня, ровно
/// как подытог группы таблицы.
class _DaySeries {
  const _DaySeries(this.series, this.match, this.valueOf, this.sections);

  final ReportSeries series;
  final bool Function(ReportRow r) match;
  final num? Function(ReportRow r) valueOf;
  final Set<String> sections;
}

/// Столбцы по НЕПРЕРЫВНОМУ календарю из строк, сгруппированных по дню.
///
/// * Дня нет среди строк — ноль, если разделы ряда загружены полностью,
///   иначе `null` (штриховка «не прочитано»).
/// * Хоть одна ячейка дня неизвестна — весь столбец дня неизвестен: часть
///   суммы выдала бы себя за целое.
/// * Включён поиск — календарь не достраивается (не найденный день — не
///   ноль, он вне поиска).
List<ColumnSlotSpec> _groupedDaySlots({
  required ReportVisualInput input,
  required String? Function(ReportRow r) dayOf,
  required List<_DaySeries> above,
  List<ReportTipLine> Function(List<ReportRow> rows, CalendarSlot s)? tipOf,
}) {
  final c = input.completeness;
  final byDay = <String, List<ReportRow>>{};
  for (final r in input.liveRows) {
    final d = dayOf(r);
    if (d == null || d.isEmpty) continue;
    (byDay[d] ??= <ReportRow>[]).add(r);
  }
  final calendar = input.searching
      ? <CalendarSlot>[]
      : reportCalendar(input.ctx.range, input.ctx.today, ReportTimeUnit.day);
  final inCal = <String>{for (final s in calendar) s.key};
  final all = <CalendarSlot>[
    ...calendar,
    for (final k in byDay.keys)
      if (!inCal.contains(k))
        CalendarSlot(
          key: k,
          axisLabel: _dm(k),
          title: reportDate(k),
          running: false,
        ),
  ]..sort((a, b) => a.key.compareTo(b.key));
  num? value(_DaySeries d, List<ReportRow>? rows) {
    final m = <ReportRow>[...?rows?.where(d.match)];
    if (m.isEmpty) return sectionsComplete(c, d.sections) ? 0 : null;
    return _wholeOrNull(chartSumOf(<num?>[for (final r in m) d.valueOf(r)]));
  }

  return <ColumnSlotSpec>[
    for (final s in all)
      ColumnSlotSpec(
        key: s.key,
        axisLabel: s.axisLabel,
        title: s.title,
        // Строк у дня несколько — расшифровка открывается по первой; все
        // операции дня — в таблице с группировкой по дню.
        rowId: byDay[s.key]?.first.id,
        above: <num?>[for (final d in above) value(d, byDay[s.key])],
        running: s.running,
        tip:
            tipOf?.call(byDay[s.key] ?? const <ReportRow>[], s) ??
            const <ReportTipLine>[],
      ),
  ];
}

/// Подсказка дня без строк: «не было» только при полных данных.
ReportTipLine _noRowsTip(
  LedgerCompleteness c,
  Set<String> sections,
  CalendarSlot s, {
  String what = 'Операций',
}) => ReportTipLine(
  sectionsComplete(c, sections)
      ? (s.running ? '$what пока нет' : '$what не было')
      : 'Не загрузилось — это не ноль',
  strong: true,
);

String _signedMoney(num? v) =>
    v == null ? '—' : reportMoney(v, currency: true, signed: true);

// ─────────────────────────────────────────────────────────────────────────────
// 2. Расходы
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _exp = <String>{kSecExpenses};

/// Отчёт «Расходы»: по статьям — рейтинг с частями «наличными |
/// безналичными», по дням — столбцы по календарю, списком — рейтинг статей
/// из показанных строк. Сторнированное — словами на карточке, не полосой:
/// деньги по нему не тратились.
ReportVisual? expensesVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'category';
  final list = view == 'list';
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final method = input.filters['method'];

  ReportChartNote? voidedNote;
  // Сторнированное — плиткой рядом с итогом, из которого оно исключено
  // (бриф: «Сторнировано: X сом — не в итогах»). Раньше оно было только
  // пометкой на карточке графика: в списке, при свёрнутом графике и на
  // телефоне его рядом с итогом не было.
  ReportFigureSpec? voidedTile;
  if (list) {
    final voided = t.rows.where((r) => r.voided).toList();
    if (voided.isNotEmpty) {
      final sum = _cellSum(voided, 'amount');
      final vPartial = sum.partial || sectionsPartial(c, _exp);
      voidedTile = ReportFigureSpec(
        label: 'Сторнировано',
        value: sum.orNull,
        partial: vPartial,
        muted: true,
        sub:
            '${_plural(voided.length, 'операция', 'операции', 'операций')} '
            '— не в итогах',
      );
      voidedNote = ReportChartNote(
        'Сторнировано: '
        '${_plural(voided.length, 'операция', 'операции', 'операций')} на '
        '${vPartial ? 'не менее ' : ''}${reportMoney(sum.value)} сом — не в '
        'итогах и не на графике: деньги по ним не тратились.',
        kind: ReportNoteKind.info,
      );
    }
  } else {
    final v = t.totals['voided'];
    // Расходы прочитаны не все — сторнированное тоже «не менее»: у статей,
    // где сторно не нашлось среди прочитанного, ячейка «—». Раньше плитка и
    // пометка показывали сумму прочитанного как точную.
    final vPartial = t.totals.isPartial('voided') || sectionsPartial(c, _exp);
    if (v != null && v > 0) {
      voidedTile = ReportFigureSpec(
        label: 'Сторнировано',
        value: v,
        partial: vPartial,
        muted: true,
        sub: 'не в итогах — деньги не тратились',
      );
      voidedNote = ReportChartNote(
        'Сторнировано ${vPartial ? 'не менее ' : ''}${reportMoney(v)} сом — '
        'не в итогах и не на графике: деньги по этим расходам не тратились.',
        kind: ReportNoteKind.info,
      );
    }
  }
  final methodNote = method == null
      ? null
      : ReportChartNote(
          'Отбор «Способ: ${_methodName(method)}»: операция, где есть этот '
          'способ, входит в суммы целиком — у смешанной её часть другим '
          'способом тоже здесь.',
          kind: ReportNoteKind.info,
        );
  final extra = <ReportChartNote>[?voidedNote, ?methodNote];

  final charts = <ReportChart>[
    if (view == 'day')
      _expenseDays(input, extra)
    else
      ?_expenseRanked(input, list: list, extra: extra),
  ];

  final count = ReportFigureSpec(
    label: 'Операций',
    value: list
        ? (sectionsFailed(c, _exp) ? null : t.totals.count)
        : totalValue(t, 'count', c, _exp),
    partial: list
        ? sectionsPartial(c, _exp)
        : totalPartial(t, 'count', c, _exp),
    type: ReportValueType.number,
    sub: found ?? 'без сторнированных',
  );
  return ReportVisual(
    hero: ReportFigureSpec(
      label: 'Расходы за период',
      value: totalValue(t, 'amount', c, _exp),
      partial: totalPartial(t, 'amount', c, _exp),
      sub: found ?? 'сторнированные не входят',
      delta: _deltaOf(input, 'amount', _exp, upIsGood: false),
    ),
    stats: list
        ? <ReportFigureSpec>[count, ?voidedTile]
        : <ReportFigureSpec>[
            ReportFigureSpec(
              label: 'Наличными',
              value: totalValue(t, 'cash', c, _exp),
              partial: totalPartial(t, 'cash', c, _exp),
              sub: found ?? 'из ящика кассы',
            ),
            ReportFigureSpec(
              label: 'Безналичными',
              value: totalValue(t, 'noncash', c, _exp),
              partial: totalPartial(t, 'noncash', c, _exp),
              sub: found ?? 'картой и переводом',
            ),
            count,
            ?voidedTile,
          ],
    charts: charts,
  );
}

ReportChart? _expenseRanked(
  ReportVisualInput input, {
  required bool list,
  required List<ReportChartNote> extra,
}) {
  final c = input.completeness;
  final rows = input.liveRows.toList();
  final List<RankedEntry> items;
  if (list) {
    // Список — статьи из ПОКАЗАННЫХ строк: сумма ячеек «Сумма» по статье,
    // как подытог группировки таблицы по статье.
    final groups = <String, List<ReportRow>>{};
    for (final r in rows) {
      (groups[_textOf(r, 'category')] ??= <ReportRow>[]).add(r);
    }
    items = _desc(<RankedEntry>[
      for (final e in groups.entries)
        RankedEntry(
          label: e.key,
          value: _wholeOrNull(_cellSum(e.value, 'amount')),
          note: _plural(e.value.length, 'операция', 'операции', 'операций'),
        ),
    ]);
  } else {
    items = _desc(<RankedEntry>[
      for (final r in rows)
        RankedEntry(
          label: cellText(r, 'name'),
          value: cellNum(r, 'amount'),
          rowId: r.id,
          parts: <num?>[cellNum(r, 'cash'), cellNum(r, 'noncash')],
          note: () {
            final n = cellNum(r, 'count');
            return n == null
                ? null
                : _plural(n.toInt(), 'операция', 'операции', 'операций');
          }(),
        ),
    ]);
  }
  ReportChartProblem? problem;
  // Раздел не загрузился — сообщение, даже если какие-то строки есть:
  // плитка над графиком уже «не посчитано», и полосы рядом с ней
  // выдавали бы часть за целое.
  if (sectionsFailed(c, _exp)) {
    problem = _failedProblem(c, _exp, 'Расходы не посчитаны');
  } else if (items.isEmpty) {
    problem = _emptyProblem(
      input,
      'За период расходов нет',
      filtered: _filteredBy(input, const <String>['method', 'staff']),
    );
  } else if (items.length == 1) {
    // Одна статья — одна полоса во всю ширину ничего не сравнивает: хватает
    // плиток.
    return null;
  }
  return ReportChart(
    id: list ? 'expenses-list' : 'expenses-category',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По статьям',
        title: 'Расходы по статьям',
        subtitle: list
            ? 'сом · статьи показанных операций'
            : (sectionsPartial(c, const <String>{kSecExpenses})
                  ? 'сом · нажмите строку — операции'
                  : 'сом · доля от всех расходов · нажмите строку — операции'),
        spec: RankedSpec(
          seriesKey: 'amount',
          seriesLabel: 'Расходы',
          tone: ChartTone.expense,
          // Расходы прочитаны не все — доли от неполной суммы не печатать.
          sharesPartial: sectionsPartial(c, const <String>{kSecExpenses}),
          items: items,
          parts: list
              ? const <ReportSeries>[]
              : const <ReportSeries>[
                  ReportSeries('cash', 'Наличными', ChartTone.expense),
                  ReportSeries('noncash', 'Безналичными', ChartTone.expense),
                ],
        ),
        problem: problem,
        notes: <ReportChartNote>[
          ..._plainNotes(c, const <String, String>{kSecExpenses: 'расходы'}),
          ?_searchNote(input, list ? 'операции' : 'статьи'),
          ...extra,
        ],
        footer: list
            ? 'Сторнированные операции в полосы не входят.'
            : 'Наличными — из ящика кассы, безналичными — картой и '
                  'переводом. Сторнированные расходы в полосы не входят.',
      ),
    ],
  );
}

ReportChart _expenseDays(ReportVisualInput input, List<ReportChartNote> extra) {
  final c = input.completeness;
  final amount = TimeSeriesDef(
    series: const ReportSeries('amount', 'Расходы', ChartTone.expense),
    valueOf: (r) => cellNum(r, 'amount'),
    sections: _exp,
  );
  // Подпись линии — название прошлого периода, как у «Доходов».
  final prevLabel = input.previous == null || input.searching
      ? null
      : previousLegendLabel(input.previous!);
  final prevName = input.previous == null
      ? 'прошлый период'
      : previousPeriodName(input.previous!);
  final slots = timeSlotsFromRows(
    input: input,
    unit: ReportTimeUnit.day,
    above: <TimeSeriesDef>[amount],
    previousOf: (r) => cellNum(r, 'amount'),
    previousSections: _exp,
    tipOf: (row, s, p) {
      if (row == null) {
        return <ReportTipLine>[
          _noRowsTip(c, _exp, s, what: 'Расходов'),
          if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}'),
        ];
      }
      return <ReportTipLine>[
        ReportTipLine(
          'Расходы ${tipMoney(cellNum(row, 'amount'))}',
          strong: true,
        ),
        ReportTipLine(
          'наличными ${tipMoney(cellNum(row, 'cash'))} · безналичными '
          '${tipMoney(cellNum(row, 'noncash'))}',
        ),
        ReportTipLine('операций: ${cellText(row, 'count')}'),
        if (s.running) const ReportTipLine('день ещё идёт'),
        if (p != null) ReportTipLine('$prevName: ${tipMoney(p)}'),
      ];
    },
  );
  ReportChartProblem? problem;
  if (slots.isEmpty) {
    problem = _emptyProblem(input, 'За период нет ни одного прошедшего дня');
  } else if (slots.every((s) => s.above.every((v) => v == null))) {
    problem = _failedProblem(c, _exp, 'Расходы не посчитаны');
  }
  return ReportChart(
    id: 'expenses-day',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По дням',
        title: 'Расходы по дням',
        subtitle: 'сом · нажмите столбец — операции этого дня',
        spec: TimeColumnsSpec(
          unit: ReportTimeUnit.day,
          above: <ReportSeries>[amount.seriesFor(input.completeness)],
          slots: slots,
          previousLabel: prevLabel,
        ),
        problem: problem,
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, const <String, String>{
            kSecExpenses: 'расходы',
          }),
          ...timeChartNotes(
            input,
            previousWanted: input.previousState != ReportPreviousState.off,
            previousSections: _exp,
          ),
          ...extra,
        ],
        footer:
            'День без расходов — ноль; день, который не загрузился, — '
            'штриховка и «—». Сторнированные расходы в столбцы не входят.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Движение денежных средств и 4. Кассовый отчёт — общее
// ─────────────────────────────────────────────────────────────────────────────

/// Цвет корректировок остатка — один в «мосте» и на графике «По дням»: это
/// не перемещение (серая штриховка), а настоящее изменение денег в кассе.
const ChartTone _corrTone = ChartTone.cat4;

/// Пояснение под графиком движения: что из шагов — перемещение, а что нет.
/// Раньше подпись звала перемещением и корректировки («найдена купюра +50»),
/// хотя деньги в кассе от неё действительно меняются.
const String _corrFooter =
    'корректировки — не перемещение: остаток в кассе действительно '
    'изменился («найдена купюра +50»), «+» вверх, «−» вниз';

const Set<String> _wd = <String>{kSecWithdrawals};
const Set<String> _adj = <String>{kSecAdjustments};
const Set<String> _flow = <String>{
  kSecPayments,
  kSecRefunds,
  kSecExpenses,
  kSecWithdrawals,
  kSecAdjustments,
};

/// Неполные данные строки движения (отчёты 3 и 4) — словами на карточке.
ReportChartNote? _flowPartialNote(ReportVisualInput input) =>
    input.liveRows.any((r) => r.marks.contains(kFlowPartialMark))
    ? const ReportChartNote(
        'Данные неполные: сальдо по строкам не посчитано — точек и итога '
        'нет; суммы видов не меньше показанных. Это не ноль.',
      )
    : null;

/// Приход вверх и расход вниз от нуля по дням, точка — сальдо (движение)
/// дня из СВОЕЙ колонки на той же шкале. Внесения и изъятия — серой
/// штриховкой «моста» ([ReportSeries.move]: «перемещение, не доход и не
/// расход»), корректировки — по знаку своим цветом [_corrTone], тем же, что
/// в «мосте».
ReportChart _flowDays(ReportVisualInput input, {required bool cashOnly}) {
  final c = input.completeness;
  final rows = input.liveRows.toList();
  bool has(String key) => rows.any((r) {
    if (!r.applies(key)) return false;
    final v = cellNum(r, key);
    return v == null || v != 0;
  });
  num? up(num? v) => v == null ? null : (v > 0 ? v : 0);
  num? down(num? v) => v == null ? null : (v < 0 ? -v : 0);
  final withW = has('withdrawals');
  final withD = has('deposits');
  final withC = has('corrections');
  // Подпись — как пункт легенды «моста» того же отчёта и только о том, что
  // есть в показанных строках. Раньше здесь стояло постоянное «Изъятия и
  // внесения» сплошным серым «Прочие»: при одних изъятиях легенда обещала
  // внесения, а «мост» рядом называл то же самое «Перемещения».
  final move =
      'Перемещения (${<String>[if (withW) 'изъятия', if (withD) 'внесения'].join(', ')})';
  final above = <TimeSeriesDef>[
    TimeSeriesDef(
      series: ReportSeries(
        'received',
        cashOnly ? 'Приход' : 'Поступило',
        ChartTone.income,
      ),
      valueOf: (r) => cellNum(r, 'received'),
      sections: _pay,
    ),
    if (withD)
      TimeSeriesDef(
        series: ReportSeries('deposits', move, ChartTone.other, move: true),
        valueOf: (r) => cellNum(r, 'deposits'),
        sections: _adj,
      ),
    if (withC)
      TimeSeriesDef(
        series: const ReportSeries('corrUp', 'Корректировки', _corrTone),
        valueOf: (r) => up(cellNum(r, 'corrections')),
        sections: _adj,
      ),
  ];
  final below = <TimeSeriesDef>[
    TimeSeriesDef(
      series: const ReportSeries('refunds', 'Возвраты', ChartTone.refunds),
      valueOf: (r) => cellNum(r, 'refunds'),
      sections: _ref,
    ),
    TimeSeriesDef(
      series: const ReportSeries('expenses', 'Расходы', ChartTone.expense),
      valueOf: (r) => cellNum(r, 'expenses'),
      sections: _exp,
    ),
    if (withW)
      TimeSeriesDef(
        series: ReportSeries('withdrawals', move, ChartTone.other, move: true),
        valueOf: (r) => cellNum(r, 'withdrawals'),
        sections: _wd,
      ),
    if (withC)
      TimeSeriesDef(
        series: const ReportSeries('corrDown', 'Корректировки', _corrTone),
        valueOf: (r) => down(cellNum(r, 'corrections')),
        sections: _adj,
      ),
  ];
  final saldoWord = cashOnly ? 'Движение' : 'Сальдо';
  String out(num? v) => v == null ? '—' : (v == 0 ? '0' : tipMoney(-v));
  final slots = timeSlotsFromRows(
    input: input,
    unit: ReportTimeUnit.day,
    above: above,
    below: below,
    markerOf: (r) => cellNum(r, 'saldo'),
    markerSections: _flow,
    tipOf: (row, s, _) {
      if (row == null) return <ReportTipLine>[_noRowsTip(c, _flow, s)];
      final corr = cellNum(row, 'corrections');
      return <ReportTipLine>[
        ReportTipLine(
          '$saldoWord ${_signedMoney(cellNum(row, 'saldo'))}',
          strong: true,
        ),
        ReportTipLine(
          '${cashOnly ? 'приход' : 'поступило'} '
          '${tipMoney(cellNum(row, 'received'))}',
        ),
        ReportTipLine(
          'возвраты ${out(cellNum(row, 'refunds'))} · расходы '
          '${out(cellNum(row, 'expenses'))}',
        ),
        if (withW || withD)
          ReportTipLine(
            'изъятия ${out(cellNum(row, 'withdrawals'))} · внесения '
            '${tipMoney(cellNum(row, 'deposits'))}',
          ),
        if (corr == null || corr != 0)
          ReportTipLine('корректировки ${_signedMoney(corr)}'),
        if (!cashOnly && row.applies('saldoCash'))
          ReportTipLine(
            'из сальдо наличными ${_signedMoney(cellNum(row, 'saldoCash'))}',
          ),
        if (row.marks.contains(kFlowPartialMark))
          const ReportTipLine('данные неполные: «—» — не посчитано, не 0'),
        if (s.running) const ReportTipLine('день ещё идёт'),
      ];
    },
  );
  ReportChartProblem? problem;
  if (slots.isEmpty) {
    problem = _emptyProblem(input, 'За период нет ни одного прошедшего дня');
  } else if (slots.every((s) => s.above.isEmpty || s.above.first == null)) {
    problem = _failedProblem(
      c,
      _flow,
      cashOnly
          ? 'Движение наличных не посчитано'
          : 'Движение денег не посчитано',
    );
  }
  final method = cashOnly ? null : input.filters['method'];
  return ReportChart(
    id: cashOnly ? 'cashbook-day' : 'cashflow-day',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По дням',
        title: cashOnly ? 'Наличные по дням' : 'Приход и расход по дням',
        subtitle:
            'сом · приход вверх, расход вниз, точка — '
            '${saldoWord.toLowerCase()} дня · нажмите столбец — операции',
        spec: TimeColumnsSpec(
          unit: ReportTimeUnit.day,
          above: <ReportSeries>[
            for (final d in above) d.seriesFor(input.completeness),
          ],
          below: <ReportSeries>[
            for (final d in below) d.seriesFor(input.completeness),
          ],
          slots: slots,
          marker: ReportSeries('saldo', '$saldoWord дня', ChartTone.saldo),
        ),
        problem: problem,
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, <String, String>{
            kSecPayments: cashOnly ? 'приход' : 'поступления',
            kSecRefunds: 'возвраты',
            kSecExpenses: 'расходы',
            kSecWithdrawals: 'изъятия',
            kSecAdjustments: 'внесения и корректировки',
          }),
          ?_flowPartialNote(input),
          if (method != null)
            ReportChartNote(
              'Способ: ${_methodName(method)} — доли операций в этом способе.',
              kind: ReportNoteKind.info,
            ),
          ...timeChartNotes(input),
        ],
        footer: cashOnly
            ? 'Только наличные. Изъятия и внесения — перемещение между '
                  'ящиком и сейфом, не доход и не расход'
                  '${withC ? '; $_corrFooter' : ''}. Остаток на начало и '
                  'конец дня не хранится — он есть у смен.'
            : 'Изъятия и внесения — перемещение денег, не доход и не расход'
                  '${withC ? '; $_corrFooter' : ''}. Сальдо — из своей '
                  'колонки отчёта; поправки закрытых смен в него не входят.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 3. Движение денежных средств
// ─────────────────────────────────────────────────────────────────────────────

/// Отчёт «Движение денежных средств»: по способам — «мосты» на общей шкале
/// (Пришло → Возвраты → Расходы → Изъятия/Внесения → Корректировки →
/// Сальдо), по дням — приход вверх, расход вниз и точка сальдо, способ ×
/// день — поступления стопкой по способам.
ReportVisual? cashflowVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'method';
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final method = view == 'day' ? input.filters['method'] : null;
  final saldo = _signedTotal(t, 'saldo', c, _flow);
  final movement = _summary(input, 'Движение наличных за период');
  final onHand = _summary(input, 'Остаток наличных сейчас');
  final chart = switch (view) {
    'day' => _flowDays(input, cashOnly: false),
    'methodDay' => _cashflowMethodDays(input),
    _ => _cashflowBridges(input),
  };
  return ReportVisual(
    hero: ReportFigureSpec(
      label: method == null
          ? 'Сальдо всеми способами'
          : 'Сальдо: ${_methodName(method)}',
      value: saldo,
      signed: true,
      sub:
          found ??
          (saldo == null
              ? 'не посчитано: данные неполные — это не ноль'
              : 'пришло минус ушло; изъятия и внесения — перемещение, '
                    'не расход'),
    ),
    stats: <ReportFigureSpec>[
      if (movement != null)
        ReportFigureSpec(
          label: 'Движение наличных',
          value: movement.value,
          signed: true,
          sub: movement.hint ?? 'за период',
        ),
      if (onHand != null)
        ReportFigureSpec(
          label: 'Остаток наличных',
          value: onHand.value,
          sub: onHand.hint,
        ),
      ReportFigureSpec(
        label: 'Изъято в сейф',
        value: totalValue(t, 'withdrawals', c, _wd),
        partial: totalPartial(t, 'withdrawals', c, _wd),
        sub: found ?? 'перемещение, не расход',
      ),
    ],
    charts: <ReportChart>[chart],
    usedSummary: <String>{?movement?.label, ?onHand?.label},
  );
}

ReportChart _cashflowBridges(ReportVisualInput input) {
  final c = input.completeness;
  final rows = input.liveRows.toList()
    ..sort((a, b) => _methodIndex(a.id).compareTo(_methodIndex(b.id)));
  bool has(String key) => rows.any((r) {
    final v = cellNum(r, key);
    return v == null || v != 0;
  });
  num? neg(num? v) => v == null ? null : -v;
  final withW = has('withdrawals');
  final withD = has('deposits');
  final withC = has('corrections');
  final panels = <(String, List<WaterfallStepSpec>)>[
    for (final r in rows)
      (
        cellText(r, 'name'),
        <WaterfallStepSpec>[
          WaterfallStepSpec(
            'received',
            'Пришло',
            cellNum(r, 'received'),
            ReportWaterfallKind.inflow,
            tone: ChartTone.income,
          ),
          WaterfallStepSpec(
            'refunds',
            'Возвраты',
            cellNum(r, 'refunds'),
            ReportWaterfallKind.outflow,
            tone: ChartTone.refunds,
          ),
          WaterfallStepSpec(
            'expenses',
            'Расходы',
            cellNum(r, 'expenses'),
            ReportWaterfallKind.outflow,
            tone: ChartTone.expense,
          ),
          // Изъятие — перемещение со знаком минус (в отчёте — величина).
          if (withW)
            WaterfallStepSpec(
              'withdrawals',
              'Изъятия',
              neg(cellNum(r, 'withdrawals')),
              ReportWaterfallKind.move,
            ),
          if (withD)
            WaterfallStepSpec(
              'deposits',
              'Внесения',
              cellNum(r, 'deposits'),
              ReportWaterfallKind.move,
            ),
          // Корректировка — не перемещение: свой вид со знаком и тот же цвет,
          // что на графике «По дням» (раньше — серая штриховка перемещения).
          if (withC)
            WaterfallStepSpec(
              'corrections',
              'Корректировки',
              cellNum(r, 'corrections'),
              ReportWaterfallKind.correction,
              tone: _corrTone,
            ),
          // Сальдо — из своей колонки, а не накоплением шагов.
          WaterfallStepSpec(
            'saldo',
            'Сальдо',
            cellNum(r, 'saldo'),
            ReportWaterfallKind.saldo,
            tone: ChartTone.saldo,
          ),
        ],
      ),
  ];
  ReportChartProblem? problem;
  if (rows.isEmpty) {
    problem = _emptyProblem(
      input,
      'За период движения денег нет',
      filtered: _filteredBy(input, const <String>['staff']),
    );
  } else if (rows.every((r) => cellNum(r, 'received') == null)) {
    problem = _failedProblem(c, _flow, 'Движение денег не посчитано');
  }
  final post = <String>[
    for (final r in rows)
      if (r.applies('postClose') &&
          cellNum(r, 'postClose') != null &&
          cellNum(r, 'postClose') != 0)
        '${cellText(r, 'name')} ${_signedMoney(cellNum(r, 'postClose'))}',
  ];
  return ReportChart(
    id: 'cashflow-method',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По способам',
        title: 'Как сложилось сальдо',
        subtitle: 'сом · у способов одна шкала — их можно сравнивать',
        spec: WaterfallSpec(panels: panels),
        problem: problem,
        notes: <ReportChartNote>[
          ..._plainNotes(c, const <String, String>{
            kSecPayments: 'поступления',
            kSecRefunds: 'возвраты',
            kSecExpenses: 'расходы',
            kSecWithdrawals: 'изъятия',
            kSecAdjustments: 'внесения и корректировки',
          }, failedEffect: '— шаг и всё после него в «мосте» показаны «—»'),
          ?_flowPartialNote(input),
          if (post.isNotEmpty)
            ReportChartNote(
              'Поправки закрытых смен — справочно, в сальдо не входят: '
              '${post.join(', ')}.',
              kind: ReportNoteKind.info,
            ),
          ?_searchNote(input, 'способы'),
        ],
        footer:
            'Изъятия и внесения — перемещение денег между ящиком и сейфом '
            'или банком, не доход и не расход (серая штриховка).'
            '${withC ? ' Корректировки — не перемещение: остаток в кассе '
                      'действительно изменился («найдена купюра +50»), шаг '
                      'со знаком своим цветом.' : ''}'
            ' Сальдо — из колонки отчёта.',
      ),
    ],
  );
}

ReportChart _cashflowMethodDays(ReportVisualInput input) {
  final c = input.completeness;
  String methodOf(ReportRow r) => r.id.split('|').first;
  final present = <String>{for (final r in input.liveRows) methodOf(r)}.toList()
    ..sort((a, b) => _methodIndex(a).compareTo(_methodIndex(b)));
  final series = <_DaySeries>[
    for (final m in present)
      _DaySeries(
        ReportSeries(m, _methodName(m), methodTone(m)),
        (r) => methodOf(r) == m,
        (r) => cellNum(r, 'received'),
        _pay,
      ),
  ];
  final slots = _groupedDaySlots(
    input: input,
    dayOf: (r) => r['day'] as String?,
    above: series,
    tipOf: (rows, s) {
      if (rows.isEmpty) return <ReportTipLine>[_noRowsTip(c, _flow, s)];
      return <ReportTipLine>[
        ReportTipLine(
          'Поступило ${tipMoney(_wholeOrNull(_cellSum(rows, 'received')))}',
          strong: true,
        ),
        for (final r in rows)
          ReportTipLine(
            '${cellText(r, 'name')}: ${tipMoney(cellNum(r, 'received'))} · '
            'сальдо ${_signedMoney(cellNum(r, 'saldo'))}',
          ),
        if (s.running) const ReportTipLine('день ещё идёт'),
      ];
    },
  );
  ReportChartProblem? problem;
  if (slots.isEmpty) {
    problem = _emptyProblem(input, 'За период нет ни одного прошедшего дня');
  } else if (series.isEmpty ||
      slots.every((s) => s.above.every((v) => v == null))) {
    problem = series.isEmpty && !sectionsFailed(c, _pay)
        ? _emptyProblem(
            input,
            'За период поступлений нет',
            filtered: _filteredBy(input, const <String>['staff']),
          )
        : _failedProblem(c, _pay, 'Поступления не посчитаны');
  }
  return ReportChart(
    id: 'cashflow-methodDay',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Способ × день',
        title: 'Поступления по способам и дням',
        subtitle: 'сом · слои — способы в постоянном порядке',
        spec: TimeColumnsSpec(
          unit: ReportTimeUnit.day,
          // Платежи прочитаны не все — столбцы «не менее».
          above: <ReportSeries>[
            for (final s in series)
              s.series.withPartial(sectionsPartial(c, _pay)),
          ],
          slots: slots,
        ),
        problem: problem,
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, const <String, String>{
            kSecPayments: 'поступления',
          }),
          ...timeChartNotes(input),
        ],
        footer:
            'Смешанная оплата разложена по способам. Сальдо каждого способа '
            'за день — в подсказке и в таблице.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. Кассовый отчёт и 5. По каждой смене — общее
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _shiftSec = <String>{kSecShifts};

/// Строки-смены (без «Вне смены» и незагруженных) по времени открытия.
List<ReportRow> _shiftRows(ReportVisualInput input) {
  final out = <ReportRow>[
    for (final r in input.liveRows)
      if (const <String>{'Открыта', 'Закрыта'}.contains(_textOf(r, 'status')))
        r,
  ];
  out.sort((a, b) => _keyOf(a, 'name').compareTo(_keyOf(b, 'name')));
  return out;
}

bool _isOpen(ReportRow r) => _textOf(r, 'status') == 'Открыта';

/// Подпись смены под осью: «28.11» по дню открытия.
String _shiftAxis(ReportRow r) {
  final day = r['shiftDay'] ?? r['day'];
  return day == null ? _dm(_textOf(r, 'name')) : _dm(day);
}

/// Расхождение при закрытии по сменам — леденцы вокруг нуля. Открытая
/// смена — пусто (ещё не пересчитана), закрытая без расхождения — пустое
/// кольцо (неизвестно, не ноль).
ReportChart? _differenceChart(
  ReportVisualInput input,
  List<ReportRow> shifts, {
  required String id,
}) {
  if (!shifts.any((r) => !_isOpen(r))) return null;
  final points = <LollipopPointSpec>[
    for (final r in shifts)
      () {
        final open = _isOpen(r);
        final d = cellNum(r, 'difference');
        final String tip;
        if (open) {
          tip = 'Смена открыта — пересчёта ещё не было';
        } else if (d == null) {
          tip = 'Не пересчитана — расхождение неизвестно, это не ноль';
        } else if (d == 0) {
          tip = 'Сошлось: расхождения нет';
        } else {
          tip = d < 0 ? 'Недостача ${tipMoney(-d)}' : 'Излишек ${tipMoney(d)}';
        }
        return LollipopPointSpec(
          key: r.id,
          axisLabel: _shiftAxis(r),
          title: _textOf(r, 'name'),
          rowId: r.id,
          value: open ? null : d,
          state: open
              ? ReportPointState.none
              : (d == null ? ReportPointState.unknown : ReportPointState.value),
          alert: !open && d != null && d != 0,
          tip: <ReportTipLine>[
            ReportTipLine(tip, strong: true),
            if (r.applies('counted') && cellNum(r, 'counted') != null)
              ReportTipLine('пересчитано ${tipMoney(cellNum(r, 'counted'))}'),
          ],
        );
      }(),
  ];
  final unknown = points.any((p) => p.state == ReportPointState.unknown);
  return ReportChart(
    id: id,
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Расхождение',
        title: 'Расхождение при закрытии',
        subtitle: 'сом · недостача — вниз, излишек — вверх',
        spec: LollipopSpec(
          seriesKey: 'difference',
          points: points,
          alertLabel: 'Недостача или излишек',
          zeroLabel: 'Сошлось',
          unknownLabel: 'Не пересчитана',
        ),
        notes: <ReportChartNote>[
          if (unknown)
            const ReportChartNote(
              'Пустое кольцо — смену закрыли без пересчёта: расхождение '
              'неизвестно, это не ноль.',
              kind: ReportNoteKind.info,
            ),
          ?_searchNote(input, 'смены'),
        ],
        footer:
            'Расхождение — пересчитано кассиром минус ожидалось по снимку '
            'при закрытии. Открытые смены ещё не пересчитаны.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 4. Кассовый отчёт
// ─────────────────────────────────────────────────────────────────────────────

/// Отчёт «Кассовый отчёт»: по сменам — наличные в ящике (отрезок «на
/// начало → на конец», точка «пересчитано») и расхождение при закрытии; по
/// дням — приход вверх, расход вниз, точка движения дня.
ReportVisual? cashbookVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'shift';
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final onHand = _summary(input, 'Остаток наличных сейчас');
  final movementFig = _summary(input, 'Движение наличных за период');
  final diffs = _summary(input, 'Расхождения закрытых смен');
  final movement = _signedTotal(t, 'saldo', c, _flow);
  final movementSub =
      found ??
      (movement == null
          ? 'не посчитано: данные неполные — это не ноль'
          : 'приход минус расход наличными');

  final shifts = view == 'shift' ? _shiftRows(input) : const <ReportRow>[];
  final closed = shifts.where((r) => !_isOpen(r)).toList();
  final known = closed.where((r) => cellNum(r, 'difference') != null).toList();
  final bad = known.where((r) => cellNum(r, 'difference') != 0).length;
  final unknownDiff = closed.length - known.length;

  final charts = <ReportChart>[];
  if (view == 'day') {
    charts.add(_flowDays(input, cashOnly: true));
  } else {
    final level = _levelChart(input, shifts);
    if (level != null) charts.add(level);
    final diff = _differenceChart(input, shifts, id: 'cashbook-difference');
    if (diff != null) charts.add(diff);
  }
  return ReportVisual(
    hero: onHand != null
        ? ReportFigureSpec(
            label: 'Остаток наличных сейчас',
            value: onHand.value,
            sub: onHand.hint,
          )
        : ReportFigureSpec(
            label: 'Движение наличных за период',
            value: movement,
            signed: true,
            sub: movementSub,
          ),
    stats: <ReportFigureSpec>[
      if (onHand != null)
        ReportFigureSpec(
          label: 'Движение за период',
          value: movement,
          signed: true,
          sub: movementSub,
        ),
      if (diffs != null)
        ReportFigureSpec(
          label: 'Расхождения закрытых смен',
          value: diffs.value,
          signed: true,
          sub: diffs.hint,
        ),
      if (view == 'shift' && closed.isNotEmpty)
        ReportFigureSpec(
          label: 'Смен с расхождением',
          value: sectionsFailed(c, _shiftSec) ? null : bad,
          // Смены прочитаны не все — счёт «не менее», как и в отчёте 5.
          partial: unknownDiff > 0 || sectionsPartial(c, _shiftSec),
          type: ReportValueType.number,
          sub:
              'из ${known.length} пересчитанных'
              '${unknownDiff > 0 ? ' · не пересчитано: $unknownDiff' : ''}',
        ),
      ReportFigureSpec(
        label: 'Изъято в сейф',
        value: totalValue(t, 'withdrawals', c, _wd),
        partial: totalPartial(t, 'withdrawals', c, _wd),
        sub: found ?? 'перемещение, не расход',
      ),
    ],
    charts: charts,
    usedSummary: <String>{?onHand?.label, ?movementFig?.label, ?diffs?.label},
  );
}

ReportChart? _levelChart(ReportVisualInput input, List<ReportRow> shifts) {
  final c = input.completeness;
  if (shifts.isEmpty || sectionsFailed(c, _shiftSec)) {
    if (!sectionsFailed(c, _shiftSec)) return null;
    return ReportChart(
      id: 'cashbook-levels',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'Остаток',
          title: 'Наличные в ящике по сменам',
          spec: const LevelRangeSpec(
            slots: <LevelSlotSpec>[],
            rangeLabel: 'Остаток от начала к концу смены',
            dotLabel: 'Пересчитано',
          ),
          problem: _failedProblem(c, _shiftSec, 'Остатки смен не посчитаны'),
        ),
      ],
    );
  }
  // Одна смена — один отрезок ничего не сравнивает: хватает таблицы.
  if (shifts.length < 2) return null;
  final slots = <LevelSlotSpec>[
    for (final r in shifts)
      () {
        final from = cellNum(r, 'opening');
        final to = cellNum(r, 'closing');
        final counted = cellNum(r, 'counted');
        final open = _isOpen(r);
        return LevelSlotSpec(
          key: r.id,
          axisLabel: _shiftAxis(r),
          title: _textOf(r, 'name'),
          rowId: r.id,
          from: from,
          to: to,
          dot: counted,
          running: open,
          tip: <ReportTipLine>[
            ReportTipLine('на начало ${tipMoney(from)}'),
            ReportTipLine(
              'движение ${_signedMoney(cellNum(r, 'saldo'))}',
              strong: true,
            ),
            ReportTipLine(
              to == null
                  ? 'на конец не посчитано — данные неполные, это не ноль'
                  : 'на конец (расчёт) ${tipMoney(to)}',
            ),
            ReportTipLine(
              counted == null
                  ? (open ? 'смена открыта — не пересчитана' : 'не пересчитана')
                  : 'пересчитано ${tipMoney(counted)}',
            ),
            if (r.marks.contains('открыта дольше суток'))
              const ReportTipLine('открыта дольше суток'),
          ],
        );
      }(),
  ];
  final outside = input.liveRows
      .where((r) => _textOf(r, 'status') == 'вне смены')
      .toList();
  return ReportChart(
    id: 'cashbook-levels',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Остаток',
        title: 'Наличные в ящике по сменам',
        subtitle:
            'сом · отрезок — от остатка на начало (черта) к остатку на '
            'конец, точка — пересчитано',
        spec: LevelRangeSpec(
          slots: slots,
          rangeLabel: 'Остаток от начала к концу смены',
          dotLabel: 'Пересчитано',
        ),
        notes: <ReportChartNote>[
          ...sectionChartNotes(c, const <String, String>{
            kSecShifts: 'остатки смен',
          }),
          ?_flowPartialNote(input),
          if (outside.isNotEmpty)
            ReportChartNote(
              'Операции вне смены (движение '
              '${_signedMoney(_wholeOrNull(_cellSum(outside, 'saldo')))}) — '
              'без остатка в ящике, на отрезки не попадают.',
              kind: ReportNoteKind.info,
            ),
          ?_searchNote(input, 'смены'),
        ],
        footer:
            'Остатки — уровень денег в ящике, а не поток: их не складывают ни '
            'таблица, ни график. Точка не на конце отрезка — недостача или '
            'излишек.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 5. По каждой смене
// ─────────────────────────────────────────────────────────────────────────────

const Map<ReportStatus, String> _shiftStatusLabels = <ReportStatus, String>{
  ReportStatus.ok: 'Сошлось',
  ReportStatus.problem: 'Недостача или излишек',
  ReportStatus.warning: 'Пересчёт не сходится со снимком',
  ReportStatus.attention: 'Открыта дольше суток',
  ReportStatus.running: 'Идёт',
  ReportStatus.unknown: 'Не посчитано',
};

/// Состояние смены для ленты. Порядок важности: расхождение → пересчёт не
/// сходится со снимком → «не посчитано» → «сошлось». Не посчитанная смена
/// НИКОГДА не красится «сошлось»: это не значит, что расхождений нет.
ReportStatus shiftStatusOf(ReportRow r) {
  final status = _textOf(r, 'status');
  if (status == 'Открыта') {
    return r.marks.contains('открыта дольше суток')
        ? ReportStatus.attention
        : ReportStatus.running;
  }
  if (status != 'Закрыта') return ReportStatus.unknown;
  final d = cellNum(r, 'difference');
  if (d != null && d != 0) return ReportStatus.problem;
  final drift = r.applies('drift') ? cellNum(r, 'drift') : null;
  if (drift != null && drift != 0) return ReportStatus.warning;
  if (d == null || r.marks.contains(kShiftRecomputeUnknownMark)) {
    return ReportStatus.unknown;
  }
  return ReportStatus.ok;
}

/// Отчёт «По каждой смене»: лента состояний смен и расхождение при
/// закрытии; плитки — счётчики из строк таблицы.
ReportVisual? shiftsVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final failed = sectionsFailed(c, _shiftSec);
  final shifts = _shiftRows(input);
  final closed = shifts.where((r) => !_isOpen(r)).toList();
  final known = closed.where((r) => cellNum(r, 'difference') != null).toList();
  final bad = known.where((r) => cellNum(r, 'difference') != 0).toList();
  final unknownDiff = closed.length - known.length;
  final diffSum = _cellSum(bad, 'difference').value;
  final drift = shifts.where((r) {
    final v = r.applies('drift') ? cellNum(r, 'drift') : null;
    return v != null && v != 0;
  }).length;
  final unverified = shifts
      .where((r) => r.marks.contains(kShiftRecomputeUnknownMark))
      .length;
  final open = shifts.length - closed.length;
  final kkm = input.data.columns.any((col) => col.key == 'fiscalGaps');
  final filtered = _filteredBy(input, const <String>['status', 'staff']);
  // Смены прочитаны не все — счётчики смен «не менее»: раньше при усечённом
  // разделе «Смен за период: 30» читалось как точное число.
  final shiftsPartial = sectionsPartial(c, _shiftSec);

  final charts = <ReportChart>[];
  if (shifts.isEmpty || failed) {
    final ReportChartProblem problem;
    if (failed) {
      problem = _failedProblem(c, _shiftSec, 'Смены не загрузились');
    } else if (input.liveRows.isNotEmpty) {
      // Строки есть, но ни одна не смена (отбор «Вне смены», незагруженные
      // смены): «за период смен нет» было бы неправдой.
      problem = const ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: 'Среди показанных строк нет открытых или закрытых смен',
        message:
            'Операции вне смены и незагруженные смены пересчёта не имеют — '
            'они в таблице.',
      );
    } else {
      problem = _emptyProblem(input, 'За период смен нет', filtered: filtered);
    }
    charts.add(
      ReportChart(
        id: 'shifts-strip',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'Состояние',
            title: 'Смены по состоянию',
            spec: const StatusStripSpec(
              cells: <StatusCellSpec>[],
              labels: _shiftStatusLabels,
            ),
            problem: problem,
          ),
        ],
      ),
    );
  } else {
    charts.add(
      ReportChart(
        id: 'shifts-strip',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'Состояние',
            title: 'Смены по состоянию',
            subtitle: 'по времени открытия · нажмите смену — её операции',
            spec: StatusStripSpec(
              labels: _shiftStatusLabels,
              cells: <StatusCellSpec>[for (final r in shifts) _shiftCell(r)],
            ),
            notes: <ReportChartNote>[
              ..._plainNotes(c, const <String, String>{
                kSecShifts: 'смены',
                kSecPayments: 'поступления смен',
              }, failedEffect: 'не проверены'),
              if (unverified > 0)
                ReportChartNote(
                  'Не посчитано у '
                  '${_plural(unverified, 'смены', 'смен', 'смен')}: пересчёт '
                  'системы не строился — это не значит, что расхождений нет.',
                ),
              ?_searchNote(input, 'смены'),
            ],
            footer:
                'Состояние — по колонкам таблицы: расхождение при закрытии, '
                'пересчёт системы против снимка, открыта ли смена.',
          ),
        ],
      ),
    );
    final diff = _differenceChart(input, shifts, id: 'shifts-difference');
    if (diff != null) charts.add(diff);
  }

  final String heroSub;
  if (found != null) {
    heroSub = found;
  } else if (closed.isEmpty) {
    heroSub = filtered ? 'в отборе закрытых смен нет' : 'закрытых смен нет';
  } else {
    heroSub =
        'из ${known.length} пересчитанных'
        '${bad.isEmpty ? ' — всё сошлось' : ' · итого ${_signedMoney(diffSum)}'}'
        '${unknownDiff > 0 ? ' · не пересчитано: $unknownDiff' : ''}';
  }
  return ReportVisual(
    hero: ReportFigureSpec(
      label: 'Смен с расхождением',
      value: failed ? null : bad.length,
      partial: unknownDiff > 0 || shiftsPartial,
      type: ReportValueType.number,
      sub: heroSub,
    ),
    stats: <ReportFigureSpec>[
      ReportFigureSpec(
        label: 'Смен за период',
        value: failed ? null : shifts.length,
        partial: shiftsPartial,
        type: ReportValueType.number,
        sub: found ?? 'открыто: $open · закрыто: ${closed.length}',
      ),
      ReportFigureSpec(
        label: 'Пересчёт не сходится',
        value: failed ? null : drift,
        type: ReportValueType.number,
        partial: unverified > 0 || shiftsPartial,
        sub: 'поздняя правка или сторно после закрытия',
      ),
      if (unverified > 0)
        ReportFigureSpec(
          label: 'Не проверено',
          value: unverified,
          type: ReportValueType.number,
          sub: 'пересчёт не посчитан — это не «всё в порядке»',
        ),
      if (kkm)
        ReportFigureSpec(
          label: 'Без чека ККМ',
          value: failed ? null : t.totals['fiscalGaps'],
          partial: t.totals.isPartial('fiscalGaps'),
          type: ReportValueType.number,
          sub: found ?? 'операций без фискального чека',
        ),
    ],
    charts: charts,
  );
}

StatusCellSpec _shiftCell(ReportRow r) {
  final status = shiftStatusOf(r);
  final d = cellNum(r, 'difference');
  final dr = r.applies('drift') ? cellNum(r, 'drift') : null;
  return StatusCellSpec(
    key: r.id,
    axisLabel: _shiftAxis(r),
    title: _textOf(r, 'name'),
    status: status,
    rowId: r.id,
    tip: <ReportTipLine>[
      ReportTipLine(_shiftStatusLabels[status]!, strong: true),
      if (d != null && d != 0)
        ReportTipLine(
          d < 0 ? 'недостача ${tipMoney(-d)}' : 'излишек ${tipMoney(d)}',
        ),
      if (dr != null && dr != 0)
        ReportTipLine('пересчёт − снимок ${_signedMoney(dr)}'),
      for (final m in r.marks) ReportTipLine(m),
      ReportTipLine('поступило ${tipMoney(cellNum(r, 'received'))}'),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 6. По способам оплаты
// ─────────────────────────────────────────────────────────────────────────────

/// Отчёт «По способам оплаты»: итогом — полоса «целое из частей» в
/// постоянном порядке (наличные → карта → перевод → не распознан) и строки
/// способов под ней; по видам — оплаты вверх, возвраты вниз; по дням —
/// стопка способов («Суммы | Доли 100 %»).
ReportVisual? methodsVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'method';
  final type = input.filters['type'];
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final showIn = type != 'refund';
  final showOut = type == null || type == 'refund';
  final payments = _summary(input, 'Платежей за период');
  final both = showIn && showOut;
  final net = both ? totalValue(t, 'net', c, _payRef) : null;
  final netPartial = both && totalPartial(t, 'net', c, _payRef);

  final ReportFigureSpec hero;
  if (showIn) {
    final parts = <String>[
      // Цифра сводки уходит сюда (usedSummary), и её чип не печатается —
      // значит, «не менее» должно ехать вместе с числом. Раньше при
      // усечённых платежах здесь стояло «5 платежей», единственный показ
      // счёта на экране выглядел точным.
      if (payments?.value != null)
        '${payments!.partial ? 'не менее ' : ''}'
            '${_plural(payments.value!.toInt(), 'платёж', 'платежа', 'платежей')}',
      if (net != null && !netPartial)
        'чистыми ${reportMoney(net)} после возвратов',
    ];
    hero = ReportFigureSpec(
      label: type == null ? 'Поступило всеми способами' : 'Поступило',
      value: totalValue(t, 'received', c, _pay),
      partial: totalPartial(t, 'received', c, _pay),
      sub: found ?? (parts.isEmpty ? null : parts.join(' · ')),
    );
  } else {
    hero = ReportFigureSpec(
      label: 'Возвращено',
      value: totalValue(t, 'refunds', c, _ref),
      partial: totalPartial(t, 'refunds', c, _ref),
      sub: found ?? 'по дню возврата',
    );
  }

  final rows = input.liveRows.toList();
  final stats = <ReportFigureSpec>[];
  if (view == 'method' && showIn) {
    ReportRow? cash;
    for (final r in rows) {
      if (r.id == 'cash') cash = r;
    }
    final share = cash == null ? null : cellNum(cash, 'share');
    final nonCash = <ReportRow>[
      for (final r in rows)
        if (r.id == 'card' || r.id == 'transfer') r,
    ];
    final nonCashSum = _cellSum(nonCash, 'received');
    final nonCashShare = _cellSum(nonCash, 'share');
    // Платежи прочитаны не все: суммы способов — «не менее» (как главная
    // цифра над ними), а доля — по прочитанной части и может сдвинуться в
    // любую сторону. Раньше «Безналичными» показывалось точным числом рядом
    // с «не менее» в главной цифре.
    final payPartial = sectionsPartial(c, _pay);
    stats
      ..add(
        ReportFigureSpec(
          label: 'Доля наличных',
          value: share == null
              ? null
              : double.parse(share.toStringAsFixed(share >= 10 ? 0 : 1)),
          type: ReportValueType.percent,
          // Доля по неполным платежам не посчитана (определение даёт
          // «—»): по части платежей она может сдвинуться в любую сторону.
          // Раньше рядом с «—» стояло только «· по неполным данным», и
          // прочерк читался как «наличных не было».
          sub: cash == null
              ? null
              : (share == null && payPartial
                    ? 'не посчитано: платежи прочитаны не все'
                    : '${tipMoney(cellNum(cash, 'received'))}'
                          '${input.searching ? ' · доля от всего периода' : ''}'
                          '${payPartial ? ' · по неполным данным' : ''}'),
        ),
      )
      ..add(
        ReportFigureSpec(
          label: 'Безналичными',
          value: nonCashSum.orNull,
          partial: nonCashSum.partial || payPartial,
          sub:
              'карта и перевод'
              '${nonCashShare.partial || nonCashShare.known == 0 ? '' : ' · ${chartPercentText(nonCashShare.value)}'}',
        ),
      );
  }
  if (both) {
    final byMethod = <String>[
      if (view == 'method')
        for (final r in rows)
          if ((cellNum(r, 'refunds') ?? 0) > 0)
            '${reportMoney(cellNum(r, 'refunds')!)} ${_methodHow(r.id)}',
    ];
    stats.add(
      ReportFigureSpec(
        label: 'Возвраты',
        value: totalValue(t, 'refunds', c, _ref),
        partial: totalPartial(t, 'refunds', c, _ref),
        sub:
            found ??
            (byMethod.isEmpty ? 'по дню возврата' : byMethod.join(' · ')),
      ),
    );
    if (view != 'method') {
      stats.add(
        ReportFigureSpec(
          label: 'Чистыми',
          value: net,
          partial: netPartial,
          signed: view == 'type',
          sub: found ?? 'поступило минус возвраты',
        ),
      );
    }
  }

  final chart = switch (view) {
    'type' => _methodTypes(input),
    'day' => _methodDays(input),
    _ => _methodBar(input),
  };
  return ReportVisual(
    hero: hero,
    stats: stats,
    charts: <ReportChart>[?chart],
    usedSummary: <String>{?payments?.label},
  );
}

/// «53 %» для подписи плитки.
String chartPercentText(num p) =>
    '${reportNumber(double.parse(p.toStringAsFixed(p.abs() >= 10 ? 0 : 1)))} %';

String _methodHow(String key) => switch (key) {
  'cash' => 'наличными',
  'card' => 'картой',
  'transfer' => 'переводом',
  _ => '(способ не распознан)',
};

ReportChart? _methodBar(ReportVisualInput input) {
  final c = input.completeness;
  final refundsOnly = input.filters['type'] == 'refund';
  final col = refundsOnly ? 'refunds' : 'received';
  final sections = refundsOnly ? _ref : _pay;
  final rows = input.liveRows.toList()
    ..sort((a, b) => _methodIndex(a.id).compareTo(_methodIndex(b.id)));
  String? noteOf(ReportRow r) {
    final ref = cellNum(r, 'refunds');
    final net = cellNum(r, 'net');
    final parts = <String>[
      if (r.applies('checks')) 'платежей ${cellText(r, 'checks')}',
      if (!refundsOnly && r.applies('refunds'))
        'возвраты ${ref == null ? '—' : (ref == 0 ? '0' : '−${reportMoney(ref)}')}',
      if (!refundsOnly && r.applies('refunds'))
        'чистыми ${net == null ? '—' : reportMoney(net)}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  final segments = <SegmentSpec>[
    for (final r in rows)
      SegmentSpec(
        r.id,
        cellText(r, 'name'),
        cellNum(r, col),
        methodTone(r.id),
        note: noteOf(r),
      ),
  ];
  ReportChartProblem? problem;
  if (segments.isEmpty) {
    problem = _emptyProblem(
      input,
      refundsOnly ? 'За период возвратов нет' : 'За период поступлений нет',
      filtered: _filteredBy(input, const <String>['type', 'staff']),
    );
  } else if (segments.every((s) => s.value == null)) {
    problem = _failedProblem(
      c,
      sections,
      refundsOnly
          ? 'Возвраты по способам не посчитаны'
          : 'Поступления по способам не посчитаны',
    );
  } else if (segments.where((s) => (s.value ?? 0) > 0).length < 2 &&
      !segments.any((s) => s.value == null)) {
    // Один способ — полоса из одной части ничего не делит: хватает плиток и
    // таблицы.
    return null;
  }
  return ReportChart(
    id: 'methods-bar',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Итогом',
        title: refundsOnly
            ? 'Возвраты по способам'
            : 'Из чего сложились поступления',
        subtitle:
            'весь период · порядок способов всегда один: наличные, карта, '
            'перевод',
        // Платежи (возвраты) прочитаны не все — доли способов от неполной
        // суммы не печатаются: таблица в «Доле поступлений» пишет «—».
        spec: SegmentsSpec(
          segments: segments,
          rows: true,
          sharesPartial: sectionsPartial(c, sections),
        ),
        problem: problem,
        notes: <ReportChartNote>[
          ..._plainNotes(c, const <String, String>{
            kSecPayments: 'поступления',
            kSecRefunds: 'возвраты',
          }, failedEffect: 'показаны «—»'),
          ?_searchNote(input, 'способы'),
        ],
        footer:
            'Смешанная оплата разложена по способам: один чек — в двух '
            'строках, поэтому «платежей» по строкам не складывается.',
      ),
    ],
  );
}

/// Способ × вид операции. Без отбора вида — расходящиеся полосы на одной
/// оси: оплаты и оплаты долгов вправо (тон и его светлая ступень), возвраты
/// влево, «чистыми» — текстом у строки; способы — в постоянном порядке
/// кассы. С отбором вида — рейтинг способов по этому виду.
///
/// Раньше без отбора здесь был рейтинг «оплаты | оплаты долгов» с
/// возвратами числом под полосой, а ещё раньше — столбцы «оплаты вверх,
/// возвраты вниз»: при возвратах в сотую долю поступлений их не было видно
/// ни там, ни там. Бриф отчёта 6: «Оплаты» + «Оплаты долгов» вправо,
/// «Возвраты» влево от нуля, одна ось.
ReportChart? _methodTypes(ReportVisualInput input) {
  final c = input.completeness;
  final type = input.filters['type'];
  final refundsOnly = type == 'refund';
  final both = type == null;
  String methodOf(ReportRow r) => r.id.split('|').first;
  final byMethod = <String, List<ReportRow>>{};
  for (final r in input.liveRows) {
    (byMethod[methodOf(r)] ??= <ReportRow>[]).add(r);
  }
  final methods = byMethod.keys.toList()
    ..sort((a, b) => _methodIndex(a).compareTo(_methodIndex(b)));
  // Пары «способ × вид» без строки — ноль только при полном разделе.
  num? cell(String m, String kind, String col, Set<String> sections) {
    for (final r in byMethod[m]!) {
      if (r.id == '$m|$kind') return cellNum(r, col);
    }
    return sectionsComplete(c, sections) ? 0 : null;
  }

  final notes = <ReportChartNote>[
    ..._plainNotes(c, const <String, String>{
      kSecPayments: 'оплаты',
      kSecRefunds: 'возвраты',
    }, failedEffect: 'показаны «—» штриховкой'),
    ?_searchNote(input, 'строки'),
  ];
  if (both) {
    final rows = <DivergingRowSpec>[
      for (final m in methods)
        DivergingRowSpec(
          label: _methodName(m),
          right: <num?>[
            cell(m, 'sale', 'received', _pay),
            cell(m, 'debtPayment', 'received', _pay),
          ],
          left: <num?>[cell(m, 'refund', 'refunds', _ref)],
          figures: <DivergingFigureSpec>[
            // «Чистыми» — сумма СВОЕЙ колонки строк способа, не разность
            // полос: график своей денежной формулы не добавляет.
            DivergingFigureSpec(
              'чистыми',
              _wholeOrNull(_cellSum(byMethod[m]!, 'net')),
              signed: true,
            ),
          ],
        ),
    ];
    ReportChartProblem? problem;
    if (rows.isEmpty) {
      problem = _emptyProblem(
        input,
        'За период поступлений и возвратов нет',
        filtered: _filteredBy(input, const <String>['staff']),
      );
    } else if (rows.every(
      (r) => r.right.every((v) => v == null) && r.left.every((v) => v == null),
    )) {
      problem = _failedProblem(c, _payRef, 'Поступления не посчитаны');
    } else if (rows.length < 2) {
      return null;
    }
    return ReportChart(
      id: 'methods-type',
      variants: <ReportChartVariant>[
        ReportChartVariant(
          label: 'По видам',
          title: 'Способы по видам операций',
          subtitle:
              'сом · оплаты и оплаты долгов вправо, возвраты влево · порядок '
              'способов всегда один',
          spec: DivergingSpec(
            rows: rows,
            // Раздел прочитан не весь — сумма полос «не менее», как «Итого».
            right: <ReportSeries>[
              ReportSeries(
                'sale',
                'Оплаты',
                ChartTone.income,
                partial: sectionsPartial(c, _pay),
              ),
              ReportSeries(
                'debt',
                'Оплаты долгов',
                ChartTone.debtPayments,
                partial: sectionsPartial(c, _pay),
              ),
            ],
            left: <ReportSeries>[
              ReportSeries(
                'refunds',
                'Возвраты',
                ChartTone.refunds,
                partial: sectionsPartial(c, _ref),
              ),
            ],
          ),
          problem: problem,
          notes: notes,
          footer:
              'Одна ось у всех способов: длины можно сравнивать. «Чистыми» — '
              'из колонки отчёта; смешанная оплата разложена по способам.',
        ),
      ],
    );
  }

  final items = <RankedEntry>[
    for (final m in methods)
      RankedEntry(
        label: _methodName(m),
        value: _wholeOrNull(
          _cellSum(byMethod[m]!, refundsOnly ? 'refunds' : 'received'),
        ),
        tone: methodTone(m) == ChartTone.unknownMethod
            ? ChartTone.unknownMethod
            : null,
      ),
  ];
  ReportChartProblem? problem;
  if (items.isEmpty) {
    problem = _emptyProblem(
      input,
      'За период поступлений и возвратов нет',
      filtered: _filteredBy(input, const <String>['type', 'staff']),
    );
  } else if (items.every((e) => e.value == null)) {
    problem = _failedProblem(c, _payRef, 'Поступления не посчитаны');
  } else if (items.length < 2) {
    return null;
  }
  return ReportChart(
    id: 'methods-type',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По видам',
        title: refundsOnly
            ? 'Возвраты по способам'
            : 'Способы: ${type == 'debt' ? 'оплаты долгов' : 'оплаты'}',
        subtitle: sectionsPartial(c, refundsOnly ? _ref : _pay)
            ? 'сом'
            : (refundsOnly
                  ? 'сом · доля от всех возвратов'
                  : 'сом · доля от всех поступлений'),
        spec: RankedSpec(
          seriesKey: refundsOnly ? 'refunds' : 'received',
          seriesLabel: refundsOnly ? 'Возвраты' : 'Поступило',
          tone: refundsOnly ? ChartTone.refunds : ChartTone.income,
          items: _desc(items),
          // Раздел прочитан не весь — доли от неполной суммы не печатать.
          sharesPartial: sectionsPartial(c, refundsOnly ? _ref : _pay),
        ),
        problem: problem,
        notes: notes,
      ),
    ],
  );
}

ReportChart _methodDays(ReportVisualInput input) {
  final c = input.completeness;
  final refundsOnly = input.filters['type'] == 'refund';
  final col = refundsOnly ? 'refunds' : 'received';
  final sections = refundsOnly ? _ref : _pay;
  // Раздел ряда прочитан не весь: доля способа от неполной суммы дня может
  // оказаться и больше, и меньше (таблица в «Доле поступлений» — «—»).
  // Раньше подсказки «Сумм» печатали «Наличные: 2 000 сом · 25 %», а
  // «Доли 100 %» рисовались как известные, если в каждый день нашлись все
  // способы периода.
  final sharesPartial = sectionsPartial(c, sections);
  String methodOf(ReportRow r) => r.id.split('|').first;
  final present = <String>{for (final r in input.liveRows) methodOf(r)}.toList()
    ..sort((a, b) => _methodIndex(a).compareTo(_methodIndex(b)));
  final series = <_DaySeries>[
    for (final m in present)
      _DaySeries(
        ReportSeries(m, _methodName(m), methodTone(m)),
        (r) => methodOf(r) == m,
        (r) => cellNum(r, col),
        sections,
      ),
  ];
  final slots = _groupedDaySlots(
    input: input,
    dayOf: (r) => r['day'] as String?,
    above: series,
    tipOf: (rows, s) {
      if (rows.isEmpty) return <ReportTipLine>[_noRowsTip(c, sections, s)];
      final sum = _wholeOrNull(_cellSum(rows, col));
      return <ReportTipLine>[
        ReportTipLine(
          '${refundsOnly ? 'Возвращено' : 'Поступило'} ${tipMoney(sum)}',
          strong: true,
        ),
        for (final r in rows)
          ReportTipLine(
            '${cellText(r, 'name')}: ${tipMoney(cellNum(r, col))}'
            '${sharesPartial || sum == null || sum == 0 || cellNum(r, col) == null ? '' : ' · ${chartPercentText(cellNum(r, col)! / sum * 100)}'}',
          ),
        if (s.running) const ReportTipLine('день ещё идёт'),
      ];
    },
  );
  // Доли 100 %: та же стопка, делённая на сумму дня. Часть неизвестна —
  // неизвестны и доли всех (делить не на что); день без денег — пустой
  // столбец, а не «0 %» у каждого способа. Доли — вниз до сотых: сумма
  // слоёв не превышает 100 % даже на волосок (иначе шкала оси прыгала до
  // «150 %» из-за 100,000000001).
  num floor2(num v) => (v * 100).floor() / 100;
  final shareSlots = <ColumnSlotSpec>[
    for (final s in slots)
      () {
        final known = !s.above.contains(null);
        final sum = s.above.fold<num>(0, (a, v) => a + (v ?? 0));
        return ColumnSlotSpec(
          key: s.key,
          axisLabel: s.axisLabel,
          title: s.title,
          rowId: s.rowId,
          running: s.running,
          tip: s.tip,
          above: <num?>[
            for (final v in s.above)
              !known ? null : (sum == 0 ? 0 : floor2(v! / sum * 100)),
          ],
        );
      }(),
  ];
  ReportChartProblem? problem;
  // При отборе «Возвраты» — о возвратах: раньше и здесь писалось
  // «поступлений нет».
  final failedTitle = refundsOnly
      ? 'Возвраты не посчитаны'
      : 'Поступления не посчитаны';
  if (slots.isEmpty) {
    problem = _emptyProblem(input, 'За период нет ни одного прошедшего дня');
  } else if (series.isEmpty) {
    problem = sectionsFailed(c, sections)
        ? _failedProblem(c, sections, failedTitle)
        : _emptyProblem(
            input,
            refundsOnly
                ? 'За период возвратов нет'
                : 'За период поступлений нет',
            filtered: _filteredBy(input, const <String>['type', 'staff']),
          );
  } else if (slots.every((s) => s.above.every((v) => v == null))) {
    problem = _failedProblem(c, sections, failedTitle);
  }
  final notes = <ReportChartNote>[
    ...sectionChartNotes(c, <String, String>{
      if (!refundsOnly) kSecPayments: 'поступления',
      if (refundsOnly) kSecRefunds: 'возвраты',
    }),
    ...timeChartNotes(input),
  ];
  final what = refundsOnly ? 'Возвраты' : 'Поступления';
  return ReportChart(
    id: 'methods-day',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Суммы',
        title: '$what по способам и дням',
        subtitle: 'сом · слои — способы в постоянном порядке',
        spec: TimeColumnsSpec(
          unit: ReportTimeUnit.day,
          // Раздел ряда прочитан не весь — столбцы «не менее». Раздел — свой
          // у ряда: при отборе «Возвраты» раньше бралась неполнота платежей,
          // и полные возвраты подписывались «не менее».
          above: <ReportSeries>[
            for (final s in series) s.series.withPartial(sharesPartial),
          ],
          slots: slots,
        ),
        problem: problem,
        notes: notes,
      ),
      ReportChartVariant(
        label: 'Доли 100 %',
        title: '$what по способам и дням',
        subtitle: '% суммы дня · слои — способы в постоянном порядке',
        spec: TimeColumnsSpec(
          unit: ReportTimeUnit.day,
          above: <ReportSeries>[for (final s in series) s.series],
          slots: shareSlots,
          valueType: ReportValueType.percent,
        ),
        problem:
            problem ??
            (sharesPartial
                ? ReportChartProblem(
                    kind: ReportProblemKind.partial,
                    title: 'Доли по дням не посчитаны',
                    message:
                        '${refundsOnly ? 'Возвраты' : 'Платежи'} прочитаны '
                        'не все — доля способа от неполной суммы дня могла '
                        'бы оказаться и больше, и меньше. Суммы по дням — '
                        'на «Суммах».',
                  )
                : null),
        notes: notes,
        footer:
            'Доля способа — от суммы этого дня. День без денег — пустой '
            'столбец, а не 0 %.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 7. Возвраты
// ─────────────────────────────────────────────────────────────────────────────

/// Виды возврата в постоянном порядке; «не определён» — неизвестное, а не
/// вид: серым, не категориальным цветом.
const List<String> _refundKinds = <String>[
  'Полный',
  'Частичный',
  'Полный (старая схема)',
  'Не определён: платёж не загружен',
];

/// Отчёт «Возвраты»: по видам — полоса «целое из частей» с суммой и числом,
/// по дням — столбцы по календарю, кто оформил — рейтинг (если сотрудников
/// больше одного).
ReportVisual? refundsVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final rows = input.liveRows.toList();
  final total = totalValue(t, 'amount', c, _ref);
  final totalPart = totalPartial(t, 'amount', c, _ref);
  final count = sectionsFailed(c, _ref) ? null : t.totals.count;
  final avg = (total == null || totalPart || count == null || count == 0)
      ? null
      : total / count;

  final variants = <ReportChartVariant>[];
  final notes = <ReportChartNote>[
    ..._plainNotes(c, const <String, String>{kSecRefunds: 'возвраты'}),
    ?_searchNote(input, 'возвраты'),
  ];
  if (rows.isEmpty || sectionsFailed(c, _ref)) {
    variants.add(
      ReportChartVariant(
        label: 'По видам',
        title: 'Возвраты',
        spec: const SegmentsSpec(segments: <SegmentSpec>[]),
        problem: sectionsFailed(c, _ref)
            ? _failedProblem(c, _ref, 'Возвраты не загрузились')
            : _emptyProblem(
                input,
                'За период возвратов нет',
                filtered: _filteredBy(input, const <String>[
                  'kind',
                  'method',
                  'staff',
                ]),
              ),
        notes: notes,
      ),
    );
  } else {
    final kinds = _refundKindVariant(
      rows,
      notes,
      sharesPartial: sectionsPartial(input.completeness, _ref),
    );
    if (kinds != null) variants.add(kinds);
    final days = _refundDayVariant(input);
    if (days != null) variants.add(days);
    final staff = _refundStaffVariant(
      rows,
      notes,
      sharesPartial: sectionsPartial(input.completeness, _ref),
    );
    if (staff != null) variants.add(staff);
  }
  return ReportVisual(
    hero: ReportFigureSpec(
      label: 'Возвращено за период',
      value: total,
      partial: totalPart,
      sub: found ?? 'по дню возврата',
    ),
    stats: <ReportFigureSpec>[
      ReportFigureSpec(
        label: 'Возвратов',
        value: count,
        partial: sectionsPartial(c, _ref),
        type: ReportValueType.number,
        sub: found,
      ),
      ReportFigureSpec(
        label: 'Средний возврат',
        value: avg == null ? null : double.parse(avg.toStringAsFixed(0)),
        sub: avg == null && total != null
            ? 'не посчитан: данные неполные'
            : 'сумма возвратов на их число',
      ),
    ],
    charts: <ReportChart>[
      if (variants.isNotEmpty) ReportChart(id: 'refunds', variants: variants),
    ],
  );
}

ReportChartVariant? _refundKindVariant(
  List<ReportRow> rows,
  List<ReportChartNote> notes, {
  bool sharesPartial = false,
}) {
  // По видам — сумма ячеек «Сумма возврата» строк каждого вида.
  final byKind = <String, List<ReportRow>>{};
  for (final r in rows) {
    (byKind[_textOf(r, 'kind')] ??= <ReportRow>[]).add(r);
  }
  final kinds = <String>[
    for (final k in _refundKinds)
      if (byKind.containsKey(k)) k,
    for (final k in byKind.keys)
      if (!_refundKinds.contains(k)) k,
  ];
  if (kinds.length < 2) return null;
  return ReportChartVariant(
    label: 'По видам',
    title: 'Возвраты по видам',
    subtitle: 'сом · сумма и число возвратов каждого вида',
    spec: SegmentsSpec(
      rows: true,
      // Возвраты прочитаны не все — доли видов от неполной суммы не
      // печатаются («Итого» таблицы — «не менее»).
      sharesPartial: sharesPartial,
      segments: <SegmentSpec>[
        for (final k in kinds)
          SegmentSpec(
            k,
            k == _refundKinds.last ? 'Не определён' : k,
            _wholeOrNull(_cellSum(byKind[k]!, 'amount')),
            // Слоты с третьего: первые два — бирюза и терракота, на
            // странице возвратов они читались бы как «Поступило» и
            // «Расходы».
            k == _refundKinds.last || !_refundKinds.contains(k)
                ? ChartTone.other
                : categoricalTone(_refundKinds.indexOf(k) + 2),
            note: <String>[
              _plural(byKind[k]!.length, 'возврат', 'возврата', 'возвратов'),
              if (k == _refundKinds.last)
                'платёж не загрузился — вид неизвестен, сумма верна',
            ].join(' · '),
          ),
      ],
    ),
    notes: notes,
  );
}

ReportChartVariant? _refundDayVariant(ReportVisualInput input) {
  final c = input.completeness;
  // По дням — сумма возвратов дня; день без возвратов — ноль только при
  // полном разделе.
  final slots = _groupedDaySlots(
    input: input,
    dayOf: (r) => r['day'] as String?,
    above: <_DaySeries>[
      _DaySeries(
        const ReportSeries('amount', 'Возвраты', ChartTone.refunds),
        (r) => true,
        (r) => cellNum(r, 'amount'),
        _ref,
      ),
    ],
    tipOf: (list, s) => list.isEmpty
        ? <ReportTipLine>[_noRowsTip(c, _ref, s, what: 'Возвратов')]
        : <ReportTipLine>[
            ReportTipLine(
              'Возвращено ${tipMoney(_cellSum(list, 'amount').value)}',
              strong: true,
            ),
            ReportTipLine(
              _plural(list.length, 'возврат', 'возврата', 'возвратов'),
            ),
            for (final r in list.take(4))
              ReportTipLine(
                '${cellText(r, 'patient')}: ${tipMoney(cellNum(r, 'amount'))}',
              ),
            if (list.length > 4)
              ReportTipLine('и ещё ${list.length - 4} — в таблице'),
          ],
  );
  if (slots.length < 2) return null;
  return ReportChartVariant(
    label: 'По дням',
    title: 'Возвраты по дням',
    subtitle: 'сом · по дню возврата, а не платежа',
    spec: TimeColumnsSpec(
      unit: ReportTimeUnit.day,
      // Возвраты прочитаны не все — столбцы «не менее».
      above: <ReportSeries>[
        ReportSeries(
          'amount',
          'Возвраты',
          ChartTone.refunds,
          partial: sectionsPartial(input.completeness, _ref),
        ),
      ],
      slots: slots,
    ),
    notes: <ReportChartNote>[
      ...sectionChartNotes(c, const <String, String>{kSecRefunds: 'возвраты'}),
      ...timeChartNotes(input),
    ],
  );
}

ReportChartVariant? _refundStaffVariant(
  List<ReportRow> rows,
  List<ReportChartNote> notes, {
  bool sharesPartial = false,
}) {
  final byStaff = <String, List<ReportRow>>{};
  for (final r in rows) {
    (byStaff[_textOf(r, 'staff')] ??= <ReportRow>[]).add(r);
  }
  // Один сотрудник — рейтинг из одной строки ничего не сравнивает.
  if (byStaff.length < 2) return null;
  return ReportChartVariant(
    label: 'Кто оформил',
    title: 'Возвраты по сотрудникам',
    subtitle: 'сом · кто оформил возврат',
    spec: RankedSpec(
      seriesKey: 'amount',
      seriesLabel: 'Возвращено',
      tone: ChartTone.refunds,
      // Возвраты прочитаны не все — доли от неполной суммы не печатать.
      sharesPartial: sharesPartial,
      items: _desc(<RankedEntry>[
        for (final e in byStaff.entries)
          RankedEntry(
            label: e.key.isEmpty ? 'Не указан' : e.key,
            value: _wholeOrNull(_cellSum(e.value, 'amount')),
            note: _plural(e.value.length, 'возврат', 'возврата', 'возвратов'),
          ),
      ]),
    ),
    notes: notes,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// 8. Дебиторская задолженность
// ─────────────────────────────────────────────────────────────────────────────

const Set<String> _recv = <String>{kSecReceivables};

/// Корзины возраста долга в естественном порядке (ключи колонки «Возраст»):
/// (ключ, подпись оси, название).
const List<(String, String, String)> _ageBuckets = <(String, String, String)>[
  ('a30', '0–30', '0–30 дней'),
  ('a60', '31–60', '31–60 дней'),
  ('a90', '61–90', '61–90 дней'),
  ('a90+', '> 90', 'больше 90 дней'),
];

bool _knownAge(String key) => _ageBuckets.any((b) => b.$1 == key);

/// Отчёт «Дебиторская задолженность»: возраст долга — столбцы в
/// естественном порядке порядковой шкалой (чем темнее, тем дольше ждём
/// оплату), крупнейшие должники — рейтинг по пациенту. Приём без цены —
/// «—» и «не менее», а не ноль; «оплачено, не отмечено» — не долг и в
/// график не входит.
ReportVisual? receivablesVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final t = input.table;
  final c = input.completeness;
  final found = _found(input);
  final kind = input.filters['kind'];
  final failed = sectionsFailed(c, _recv);
  // Строки долга — у которых ЕСТЬ колонка «Остаток долга»; у «Оплачен, не
  // отмечен» её нет (не применимо): это не долг.
  final debt = input.liveRows.where((r) => r.applies('due')).toList();
  final unpriced = debt.where((r) => cellNum(r, 'due') == null).length;
  final invoices = debt.where((r) => _textOf(r, 'kind') == 'Счёт').toList();
  final visits = debt.where((r) => _textOf(r, 'kind') == 'Приём').toList();
  final paidUnmarked = input.liveRows.where((r) => !r.applies('due')).length;
  // Пациенты — по ключу карты строки ([kReceivablePatientKey]), а не по
  // имени: все счета без карты — «Без карты», и три долга трёх людей
  // читались одним пациентом.
  final patients = <String>{for (final r in debt) _patientOf(r)};
  // Долг без карты (нет ни карты, ни № карты) — отдельный «пациент»: свести
  // два анонимных долга в одного было бы догадкой. Но и «3 пациента» без
  // слов об этом читались точным числом людей — допущение говорим вслух.
  final anonymous = debt.where(_anonymousDebt).length;
  final anonymousNote = anonymous == 0
      ? null
      : 'без карты: ${_plural(anonymous, 'долг', 'долга', 'долгов')}, каждый '
            '— отдельный пациент';
  final old = <String>{
    for (final r in debt)
      if (_keyOf(r, 'age') == 'a90+') _patientOf(r),
  };

  final charts = <ReportChart>[];
  if (failed) {
    charts.add(
      ReportChart(
        id: 'receivables-age',
        variants: <ReportChartVariant>[
          ReportChartVariant(
            label: 'Возраст',
            title: 'Возраст долга',
            spec: const BucketColumnsSpec(
              above: <ReportSeries>[],
              slots: <ColumnSlotSpec>[],
            ),
            problem: _failedProblem(c, _recv, 'Задолженность не посчитана'),
          ),
        ],
      ),
    );
  } else {
    final age = _receivableAges(input, debt);
    if (age != null) charts.add(age);
    final top = _receivableDebtors(input, debt);
    if (top != null) charts.add(top);
  }
  // Отбор вида или возраста: «долгов нет» и «никто не должен дольше 90
  // дней» — только про отобранное. Раньше при отборе «Оплачено, не
  // отмечено» главная цифра говорила «долгов на дату нет», хотя долги были —
  // их отсёк фильтр.
  final filtered = _filteredBy(input, const <String>['kind', 'age']);
  final recvPartial = sectionsPartial(c, _recv);
  final String heroSub;
  if (found != null) {
    heroSub = found;
  } else if (unpriced > 0) {
    heroSub =
        'у ${_plural(unpriced, 'приёма', 'приёмов', 'приёмов')} нет цены в '
        'прайсе — их долг не посчитан, это не ноль';
  } else if (debt.isEmpty) {
    heroSub = filtered ? 'в отборе долгов нет' : 'долгов на дату нет';
  } else {
    heroSub = <String>[
      'пациентов: ${patients.length}',
      ?anonymousNote,
    ].join(' · ');
  }
  final invSum = _cellSum(invoices, 'due');
  final visSum = _cellSum(visits, 'due');
  return ReportVisual(
    hero: ReportFigureSpec(
      label: 'Должны пациенты на ${reportDate(input.ctx.asOfIso)}',
      value: totalValue(t, 'due', c, _recv),
      partial: totalPartial(t, 'due', c, _recv),
      sub: heroSub,
    ),
    stats: <ReportFigureSpec>[
      if (kind == null || kind == 'invoice')
        ReportFigureSpec(
          label: 'По счетам',
          value: failed ? null : invSum.orNull,
          partial: invSum.partial || recvPartial,
          sub: _plural(invoices.length, 'счёт', 'счёта', 'счетов'),
        ),
      if (kind == null || kind == 'visit')
        ReportFigureSpec(
          label: 'По приёмам',
          value: failed ? null : visSum.orNull,
          partial: visSum.partial || recvPartial,
          sub:
              '${_plural(visits.length, 'приём', 'приёма', 'приёмов')} «ждёт '
              'оплаты»',
        ),
      ReportFigureSpec(
        label: 'Пациентов-должников',
        value: failed ? null : patients.length,
        partial: recvPartial,
        type: ReportValueType.number,
        // Допущение о долгах без карты — первым: подпись плитки — две
        // строки с многоточием, и обрезаться должно пояснение, а не оно.
        sub: <String>[
          ?anonymousNote,
          old.isNotEmpty
              ? 'дольше 90 дней: ${old.length}'
              : (filtered
                    ? 'в отборе нет долгов дольше 90 дней'
                    : 'никто не должен дольше 90 дней'),
        ].join(' · '),
      ),
      if (paidUnmarked > 0)
        ReportFigureSpec(
          label: 'Оплачено, не отмечено',
          value: paidUnmarked,
          type: ReportValueType.number,
          sub: 'не долг — в сумму не входит',
        ),
    ],
    charts: charts,
    usedSummary: const <String>{
      'По счетам',
      'По приёмам «ждёт оплаты»',
      'Оплачено, приём не отмечен',
    },
  );
}

/// Пациент строки долга: ключ карты из определения отчёта; без него —
/// сама строка (аноним — отдельный человек, не «один на всех»).
String _patientOf(ReportRow r) {
  final k = r[kReceivablePatientKey];
  return k is String && k.isNotEmpty ? k : r.id;
}

/// Долг без карты: ключ пациента — сам документ (ни карты, ни № карты).
bool _anonymousDebt(ReportRow r) => _patientOf(r) == r.id;

ReportChart? _receivableAges(ReportVisualInput input, List<ReportRow> debt) {
  final recvPartial = sectionsPartial(input.completeness, _recv);
  // Число пациентов второй строкой под корзиной (макет: «14 пациентов» под
  // «0–30 дней») — из тех же строк, что сумма столбца, поэтому отбор и
  // поиск сужают его вместе с таблицей. Раньше число было только в
  // подсказке: «много денег у одного» и «понемногу у многих» на графике не
  // различались. Прочитано не всё — «6+ пациентов» (не менее шести; словами
  // — в пометке карточки): «не менее 6 пациентов» под узким столбцом
  // телефона обрезалось многоточием. Пустая корзина тогда — «0+», а не
  // «0 пациентов»: среди непрочитанного должники могут быть.
  String patientsLabel(int n) {
    final word = _plural(n, 'пациент', 'пациента', 'пациентов');
    if (!recvPartial) return word;
    return word.replaceFirst('$n ', '$n+ ');
  }

  final byAge = <String, List<ReportRow>>{};
  for (final r in debt) {
    (byAge[_keyOf(r, 'age')] ??= <ReportRow>[]).add(r);
  }
  // Возраст неизвестен (нет даты) — отдельный серый столбец, а не «0–30».
  final unknownAge = <ReportRow>[
    for (final e in byAge.entries)
      if (!_knownAge(e.key)) ...e.value,
  ];
  final buckets = <(String, String, String, List<ReportRow>)>[
    for (final b in _ageBuckets)
      (b.$1, b.$2, b.$3, byAge[b.$1] ?? const <ReportRow>[]),
    if (unknownAge.isNotEmpty)
      ('unknown', '?', 'возраст неизвестен', unknownAge),
  ];
  final series = <ReportSeries>[
    for (var i = 0; i < _ageBuckets.length; i++)
      ReportSeries(
        'age_${_ageBuckets[i].$1}',
        _ageBuckets[i].$3,
        ordinalTone(i, _ageBuckets.length),
      ),
    if (unknownAge.isNotEmpty)
      const ReportSeries('age_unknown', 'Возраст неизвестен', ChartTone.other),
    // Ряд-заглушка: «—» там, где в корзине есть приём без цены. Сам он не
    // рисуется — в легенде он штриховкой «цена не указана».
    const ReportSeries('unpriced', 'Цена не указана', ChartTone.other),
  ];
  final slots = <ColumnSlotSpec>[
    for (var i = 0; i < buckets.length; i++)
      () {
        final (key, axis, title, rows) = buckets[i];
        final sum = _cellSum(rows, 'due');
        final noPrice = rows.where((r) => cellNum(r, 'due') == null).length;
        final people = <String>{for (final r in rows) _patientOf(r)};
        return ColumnSlotSpec(
          key: key,
          axisLabel: axis,
          sublabel: patientsLabel(people.length),
          title: '${title[0].toUpperCase()}${title.substring(1)}',
          above: <num?>[
            for (var j = 0; j < series.length - 1; j++) j == i ? sum.value : 0,
            if (noPrice > 0) null else 0,
          ],
          tip: <ReportTipLine>[
            ReportTipLine(
              '${noPrice > 0 ? 'не менее ' : ''}${tipMoney(sum.value)}',
              strong: true,
            ),
            ReportTipLine(
              'долгов: ${rows.length} · пациентов: ${people.length}',
            ),
            if (noPrice > 0)
              ReportTipLine(
                'без цены: $noPrice — сумма неизвестна, это не ноль',
              ),
          ],
        );
      }(),
  ];
  final filled = <int>[
    for (var i = 0; i < buckets.length; i++)
      if (buckets[i].$4.isNotEmpty) i,
  ];
  // Одна корзина — один столбец ничего не сравнивает.
  if (filled.length < 2) return null;
  return ReportChart(
    id: 'receivables-age',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Возраст',
        title: 'Возраст долга',
        subtitle: 'сом · дней долгу · чем темнее, тем дольше ждём оплату',
        spec: BucketColumnsSpec(
          // Задолженность прочитана не вся — корзины «не менее 44 тыс», а
          // не «44 тыс» как точные (главная цифра рядом — «не менее»).
          above: <ReportSeries>[
            for (final s in series) s.withPartial(recvPartial),
          ],
          slots: slots,
          unknownLabel: 'Цена не указана — сумма неизвестна',
        ),
        notes: <ReportChartNote>[
          ..._plainNotes(input.completeness, const <String, String>{
            kSecReceivables: 'суммы корзин и число пациентов',
          }),
          ?_searchNote(input, 'долги'),
        ],
        footer:
            'Долгов по корзинам: '
            '${filled.map((i) => '${buckets[i].$2} — ${buckets[i].$4.length}').join(', ')}'
            '. Возраст — на ${reportDate(input.ctx.asOfIso)}.',
      ),
    ],
  );
}

ReportChart? _receivableDebtors(ReportVisualInput input, List<ReportRow> debt) {
  // По пациенту — ключом карты, а не именем: иначе все счета без карты
  // складывались в одного «должника» «Без карты», а однофамильцы — в одного
  // человека. Подпись — имя строки.
  final byPatient = <String, List<ReportRow>>{};
  for (final r in debt) {
    (byPatient[_patientOf(r)] ??= <ReportRow>[]).add(r);
  }
  if (byPatient.length < 2) return null;
  // Приёмы без цены у пациентов, у которых есть и известный долг: их сумма
  // — отдельной строкой «—» под рейтингом, чтобы сумма графика осталась
  // «не менее», как «Итого» таблицы.
  var unpricedWithKnown = 0;
  final items = <RankedEntry>[];
  final anonymous = <bool>[];
  final days = <String>[];
  for (final e in byPatient.entries) {
    final sum = _cellSum(e.value, 'due');
    final noPrice = e.value.where((r) => cellNum(r, 'due') == null).length;
    if (sum.known > 0) unpricedWithKnown += noPrice;
    num? maxAge;
    for (final r in e.value) {
      final a = cellNum(r, 'ageDays');
      if (a != null && (maxAge == null || a > maxAge)) maxAge = a;
    }
    final note = <String>[
      if (maxAge != null)
        maxAge == 0
            ? 'долг с сегодняшнего дня'
            : 'долгу ${_plural(maxAge.toInt(), 'день', 'дня', 'дней')}',
      if (e.value.length > 1)
        _plural(e.value.length, 'долг', 'долга', 'долгов'),
      if (noPrice > 0) 'и приём без цены',
    ];
    items.add(
      RankedEntry(
        label: _textOf(e.value.first, 'patient'),
        value: sum.known == 0 ? null : sum.value,
        rowId: e.value.length == 1 ? e.value.first.id : null,
        note: note.isEmpty ? null : note.join(' · '),
      ),
    );
    anonymous.add(_anonymousDebt(e.value.first));
    days.add(_textOf(e.value.first, 'day'));
  }
  // Одно имя у двух строк, и хоть одна — долг без карты: дописываем «без
  // карты» и дату. Раньше в рейтинге стояли две одинаковые строки «Иванов
  // Иван» — читалось как ошибка или как один человек дважды.
  final byLabel = <String, int>{};
  for (final it in items) {
    byLabel[it.label] = (byLabel[it.label] ?? 0) + 1;
  }
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (!anonymous[i] || (byLabel[it.label] ?? 0) < 2) continue;
    final day = days[i];
    // «Без карты» / «Без имени» — уже подпись определения: второй раз
    // «без карты» не пишем, только дату.
    final named = it.label != 'Без карты' && it.label != 'Без имени';
    final tail = <String>[
      if (named) 'без карты',
      if (day.isNotEmpty) reportDate(day),
    ].join(', ');
    items[i] = RankedEntry(
      label: tail.isEmpty ? it.label : '${it.label} · $tail',
      value: it.value,
      rowId: it.rowId,
      note: it.note,
      tone: it.tone,
      parts: it.parts,
    );
  }
  // Тот же день — дата не различает: дописываем номер («(1)», «(2)»).
  final seen = <String, int>{};
  final total = <String, int>{};
  for (final it in items) {
    total[it.label] = (total[it.label] ?? 0) + 1;
  }
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (!anonymous[i] || (total[it.label] ?? 0) < 2) continue;
    final k = seen[it.label] = (seen[it.label] ?? 0) + 1;
    items[i] = RankedEntry(
      label: '${it.label} ($k)',
      value: it.value,
      rowId: it.rowId,
      note: it.note,
      tone: it.tone,
      parts: it.parts,
    );
  }
  return ReportChart(
    id: 'receivables-debtors',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Должники',
        title: 'Крупнейшие должники',
        subtitle: 'сом · по пациенту · нажмите строку — счёт или приём',
        spec: RankedSpec(
          seriesKey: 'due',
          seriesLabel: 'Остаток долга',
          tone: ChartTone.income,
          items: _desc(items),
          topN: 10,
          // Задолженность прочитана не вся — доли от неполной суммы нет.
          sharesPartial: sectionsPartial(input.completeness, _recv),
          othersComparable: false,
          residual: <RankedResidualSpec>[
            if (unpricedWithKnown > 0)
              RankedResidualSpec(
                label: 'Приёмы без цены',
                value: null,
                note:
                    '${_plural(unpricedWithKnown, 'приём', 'приёма', 'приёмов')}'
                    ' — сумма неизвестна, это не ноль',
              ),
          ],
        ),
        notes: <ReportChartNote>[?_searchNote(input, 'долги')],
        footer: items.length > 11
            ? '«Прочие» — без полосы: сумма многих должников не сравнима с '
                  'одним.'
            : null,
      ),
    ],
  );
}
