import '../../../core/charts/chart_tone.dart';
import '../domain/finance_ledger.dart'
    show
        kSecInvoices,
        kSecPayments,
        kSecRefunds,
        kUnallocatedRefundKey,
        kUnlinkedKey;
import 'report_engine.dart';
import 'report_visuals.dart';

/// Наглядная часть денежных отчётов (PLAN.md §5, отчёты 1–8).
///
/// Каждый построитель берёт числа ТОЛЬКО из ячеек показанной таблицы и её
/// итогов (см. `report_visuals.dart`). Новый отчёт добавляется строкой в
/// [kMoneyVisuals] и тестом, что суммы рядов равны «Итого»
/// (`test/report_visuals_helpers.dart`).
final Map<String, ReportVisualEntry> kMoneyVisuals =
    <String, ReportVisualEntry>{
      'income': const ReportVisualEntry(incomeVisual, usesPrevious: true),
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
/// («Поступило | Начислено»), по услугам — рейтинг с группами ABC.
ReportVisual? incomeVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final view = input.filters['view'] ?? 'day';
  if (view == 'service') return _incomeServices(input);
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
  return ReportFigureSpec(
    label: 'Средний чек',
    value: f.value,
    partial: f.value != null && sectionsPartial(input.completeness, _pay),
    sub: 'прямые продажи без оплат долга',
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
  final prevLabel = input.previous == null || !prevWanted || input.searching
      ? null
      : 'Прошлый период';

  List<ReportTipLine> receivedTip(ReportRow? row, CalendarSlot s, num? p) {
    if (row == null) {
      return <ReportTipLine>[
        ReportTipLine(
          sectionsComplete(c, _payRef)
              ? (s.running ? 'Операций пока нет' : 'Операций не было')
              : 'Не загрузилось — это не ноль',
          strong: true,
        ),
        if (p != null) ReportTipLine('прошлый период: ${tipMoney(p)}'),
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
      if (p != null) ReportTipLine('прошлый период: ${tipMoney(p)}$pct'),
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
        if (p != null) ReportTipLine('прошлый период: ${tipMoney(p)}'),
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
      if (p != null) ReportTipLine('прошлый период: ${tipMoney(p)}'),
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
          above: <ReportSeries>[direct.series, debt.series],
          below: <ReportSeries>[refunds.series],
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
          above: <ReportSeries>[sales.series, invoiced.series],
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

ReportVisual _incomeServices(ReportVisualInput input) {
  final t = input.table;
  final c = input.completeness;
  final found = input.searching ? 'по найденным строкам' : null;
  bool residual(ReportRow r) =>
      r.id == kUnlinkedKey || r.id == kUnallocatedRefundKey;
  final services = input.liveRows.where((r) => !residual(r)).toList();
  final rest = input.liveRows.where(residual).toList();

  List<RankedEntry> entries(String col) {
    final list = <RankedEntry>[
      for (final r in services)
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

  // Группы ABC — из колонки отчёта, а не пересчётом: разделитель перед
  // первой строкой каждой группы.
  final abcOf = <String, ReportText>{
    for (final r in services)
      if (r['abc'] is ReportText) r.id: r['abc']! as ReportText,
  };
  final knownSum = byAccrued.fold<num>(0, (s, e) => s + (e.value ?? 0));
  final dividers = <(int, String)>[];
  String? prevCls;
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
    final share = knownSum > 0
        ? ' · ${reportNumber(double.parse((sum / knownSum * 100).toStringAsFixed(0)))} % начисленного'
        : '';
    dividers.add((i, '${cls.key} — услуг: $n$share'));
  }

  RankedResidualSpec residualOf(ReportRow r, String col) =>
      r.id == kUnallocatedRefundKey
      ? RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, 'refunds'),
          note: 'не разложены по услугам, в начисленное не входят',
          inTotal: false,
          negative: true,
          rowId: r.id,
        )
      : RankedResidualSpec(
          label: cellText(r, 'name'),
          value: cellNum(r, col),
          note: 'строки без услуги из прайса',
          rowId: r.id,
        );

  ReportChartProblem? problemOf(List<RankedEntry> items) {
    if (items.isEmpty && rest.isEmpty) {
      return ReportChartProblem(
        kind: ReportProblemKind.empty,
        title: input.searching
            ? 'По запросу услуг нет'
            : 'За период начислений по услугам нет',
      );
    }
    if (items.isNotEmpty && items.every((e) => e.value == null)) {
      final failed = _payInv.where(c.isFailed).toList();
      return ReportChartProblem(
        kind: ReportProblemKind.failed,
        title: 'Начислено по услугам не посчитано',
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
        'Поиск «${t.view.query.trim()}»: в рейтинге только найденные услуги '
        '(${t.rowCount} из ${t.sourceCount}).',
        kind: ReportNoteKind.info,
      ),
  ];

  final chart = ReportChart(
    id: 'income-services',
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'По сумме',
        title: 'Начислено по услугам',
        subtitle: 'сом · доля от начисленного · нажмите строку — операции',
        spec: RankedSpec(
          seriesKey: 'accrued',
          seriesLabel: 'Начислено',
          tone: ChartTone.accrued,
          items: byAccrued,
          dividers: dividers,
          residual: <RankedResidualSpec>[
            for (final r in rest) residualOf(r, 'accrued'),
          ],
          topN: 10,
        ),
        problem: problemOf(byAccrued),
        notes: notes,
        footer:
            'Группа ABC — вклад услуги нарастающим итогом: A — первые 80 % '
            'начисленного, B — следующие 15 %, C — остальное.',
      ),
      ReportChartVariant(
        label: 'По количеству',
        title: 'Оказано услуг',
        subtitle: 'штук · доля от всех услуг',
        spec: RankedSpec(
          seriesKey: 'qty',
          seriesLabel: 'Количество',
          tone: ChartTone.accrued,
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
      label: 'Начислено по услугам',
      value: totalValue(t, 'accrued', c, _payInv),
      partial: totalPartial(t, 'accrued', c, _payInv),
      sub:
          found ??
          (abcA > 0 && !input.searching
              ? 'услуг группы A: $abcA — дают 80 % начисленного'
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
