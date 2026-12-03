import '../../../core/charts/chart_tone.dart';
import '../domain/finance_ledger.dart' show kSecRefunds, kUnallocatedRefundKey;
import '../domain/service_contribution.dart';
import 'report_engine.dart';
import 'report_service_change.dart' show accrualExact, isResidualServiceRow;
import 'report_service_kpi.dart';
import 'report_visuals.dart';

/// Наглядная часть отчёта 15 «Прибыльность услуг» (ТЗ «KPI по услугам»,
/// этап 2): плитки, «мост» вклада и рейтинг услуг по вкладу.
///
/// Те же правила, что у отчётов 1–14 (`report_visuals_money.dart`,
/// `report_visuals_slices.dart`): числа — ТОЛЬКО из ячеек показанной таблицы
/// и её «Итого», своих формул вклада здесь нет. Сумма «моста» и рейтинга
/// равна «Итого» таблицы — это проверяет `test/kpi_visual_test.dart`.
///
/// Чего здесь сознательно НЕТ:
///  * вклада рядом с «Финансовым результатом» и «Итогом» кассы: закупка
///    расходников и выплаченный процент там уже есть — сложение дало бы
///    двойной счёт. Подпись «не прибыль» стоит у главной цифры видимой
///    строкой, а не в подсказке (её нет на телефоне);
///  * «Прочих» у «Вклада на услугу» и «Маржинальности»: сумма средних и
///    процентов ничего не значит — хвост назван словами «ещё N — в
///    таблице», а не выдуманной цифрой;
///  * нулевой полосы у услуги без норм: «нет норм» — не ноль, такая услуга
///    стоит строкой под рейтингом со словом причины.
final Map<String, ReportVisualEntry> kKpiVisuals = <String, ReportVisualEntry>{
  'service_kpi': const ReportVisualEntry(serviceKpiVisual),
};

/// Карточка «мост вклада».
const String kKpiBridgeChartId = 'kpi-bridge';

/// Карточка «рейтинг по вкладу».
const String kKpiRankChartId = 'kpi-rank';

/// Заголовок «моста».
const String kKpiBridgeTitle = 'Как складывается вклад';

/// Заголовок рейтинга (вариант «Вклад»).
const String kKpiRankTitle = 'Вклад по услугам';

/// Плитка «Лучшая услуга по вкладу».
const String kKpiTileBest = 'Лучшая услуга по вкладу';

/// Подпись главной цифры — видимой строкой (ТЗ §1: «не прибыль»).
const String kKpiNotProfitSub = 'не прибыль: аренда и оклады не входят';

/// Сколько услуг рейтинга — до «Прочих» (ТЗ: «первые 10 + Прочие»).
const int _kTopN = 10;

// ─────────────────────────────────────────────────────────────────────────────
// Строки таблицы
// ─────────────────────────────────────────────────────────────────────────────

bool _isGone(ReportRow r) => r.marks.contains(kKpiMarkGone);

bool _isLoss(ReportRow r) => r.marks.contains(kKpiMarkLoss);

/// Не оказывалась, в периоде — только возврат прошлой продажи.
bool _isRefundOnly(ReportRow r) => r.marks.contains(kKpiMarkRefundOnly);

bool _isSalaried(ReportRow r) =>
    r.marks.any((m) => m.startsWith(kKpiMarkSalaried));

/// Услуга прайса, оказанная в этом периоде (не остаток и не «была раньше»).
bool _isCurrentService(ReportRow r) =>
    !isResidualServiceRow(r.id) && !_isGone(r);

ReportBoundKind? _boundOf(Object? v) => v is ReportBound ? v.kind : null;

/// «2 услуги», «5 услуг» — родительный падеж после «у»: «у 1 услуги».
String _ofServices(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11 ? 'услуги' : 'услуг';
}

/// «4 услуги», «1 услуга», «5 услуг».
String _services(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'услуга';
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return 'услуги';
  return 'услуг';
}

/// Ячейка строки текстом — той же функцией, что таблица и выгрузка:
/// граница — «не менее 100», неизвестное — словом («нет норм»).
String _text(ReportVisualInput input, ReportRow r, String key) {
  final c = input.data.column(key);
  return c == null ? '' : reportCellText(r, c);
}

/// Почему ячейка вклада неизвестна — слово из соседних ячеек строки:
/// расходники («нет норм», «нет цен», «модуль выключен»), процент
/// («скрыто правами»); иначе «не посчитан».
String _unknownWord(ReportRow r) {
  for (final key in const <String>[kKpiColMaterials, kKpiColPercent]) {
    final v = r[key];
    if (v is ReportUnknown) return v.word;
  }
  if (r[kKpiColNet] == null) return 'выручка не посчитана';
  return kKpiWordNotCounted;
}

// ─────────────────────────────────────────────────────────────────────────────
// Почему не посчитано — словами
// ─────────────────────────────────────────────────────────────────────────────

/// Почему расходники не считаются ни у одной услуги (источник норм или цен
/// недоступен); `null` — источники в порядке.
String? _materialsBlocked(ServiceKpiSources s) {
  KpiSourceState? worst;
  for (final st in <KpiSourceState>[s.norms, s.prices]) {
    if (!kpiSourceUsable(st)) {
      worst = st;
      break;
    }
  }
  if (worst == null) {
    return s.prices == KpiSourceState.truncated
        ? 'партий склада больше потолка чтения — средние цены не посчитать'
        : null;
  }
  return switch (worst) {
    KpiSourceState.notLoaded => 'нормы расхода и цены склада не загружались',
    KpiSourceState.allClinics =>
      'режим «Все клиники»: нормы и цены у каждой клиники свои — выберите '
          'клинику',
    KpiSourceState.denied =>
      'расходники скрыты правами: нужно право «Склад: просмотр»',
    KpiSourceState.moduleOff =>
      'у клиники выключен модуль «Нормы расхода и себестоимость»',
    KpiSourceState.failed =>
      'нормы расхода или цены склада не загрузились — это не ноль',
    KpiSourceState.loaded || KpiSourceState.truncated => null,
  };
}

/// Почему процент врачам не считается ни у одной услуги; `null` — ставки
/// прочитаны.
String? _percentBlocked(ServiceKpiSources s) => switch (s.rates) {
  KpiSourceState.notLoaded => 'ставки врачей не загружались',
  KpiSourceState.allClinics =>
    'режим «Все клиники»: ставки у каждой клиники свои — выберите клинику',
  KpiSourceState.denied =>
    'процент врачам скрыт правами: нужно право «Выработка: начисление и '
        'выплата процента» или «Дашборд: просмотр»',
  KpiSourceState.moduleOff => 'у клиники выключен модуль ставок',
  KpiSourceState.failed => 'ставки врачей не загрузились — это не ноль',
  KpiSourceState.loaded || KpiSourceState.truncated => null,
};

/// Короткая причина для плитки «Покрыто нормами».
String _coverageWhy(ServiceKpiSources s, bool accrualOk) {
  final st = s.norms;
  if (!kpiSourceUsable(st)) {
    return switch (st) {
      KpiSourceState.notLoaded => 'нормы не загружались',
      KpiSourceState.allClinics => 'считается по одной клинике',
      KpiSourceState.denied => 'нет права «Склад: просмотр»',
      KpiSourceState.moduleOff => 'модуль норм расхода выключен',
      KpiSourceState.failed => 'нормы не загрузились',
      KpiSourceState.loaded || KpiSourceState.truncated => 'не посчитано',
    };
  }
  if (!accrualOk) return 'начисления прочитаны не все';
  return 'начислений по услугам нет';
}

/// Сбой или неполнота разделов, от которых зависит весь отчёт: начисления
/// (по отбору) и возвраты.
///
/// Тем же правилом, что строки таблицы ([kpiSectionGaps]). Раньше здесь
/// любой из трёх разделов делал отчёт «неполным» при любом отборе: при
/// «Счетах в долг» и усечённых возвратах таблица, главная цифра и Excel
/// давали точный вклад, а мост и рейтинг — «Вклад не посчитан … поэтому в
/// таблице «—»».
({bool failed, bool partial, String names}) _sectionsState(
  ReportVisualInput input,
) {
  final g = kpiSectionGaps(input.completeness, input.filters['accrual']);
  return (
    failed: g.failed.isNotEmpty,
    partial: g.partial.isNotEmpty,
    names: kpiSectionNames(g.failed.isNotEmpty ? g.failed : g.partial),
  );
}

ReportChartProblem? _sectionProblem(ReportVisualInput input, String what) {
  final st = _sectionsState(input);
  if (st.failed) {
    return ReportChartProblem(
      kind: ReportProblemKind.failed,
      title: '$what не посчитан',
      message:
          '${st.names} не загрузились — это НЕ ноль. Цифры появятся, когда '
          'раздел загрузится.',
    );
  }
  if (st.partial) {
    return ReportChartProblem(
      kind: ReportProblemKind.partial,
      title: '$what не посчитан: ${st.names} прочитаны не все',
      message:
          'По части операций расходники, процент и вклад могли бы оказаться '
          'и больше, и меньше — поэтому в таблице «—», а не числа. Сузьте '
          'период, чтобы прочитать все документы.',
    );
  }
  return null;
}

ReportChartProblem? _emptyProblem(ReportVisualInput input) {
  if (input.liveRows.isNotEmpty) return null;
  if (input.searching) {
    return const ReportChartProblem(
      kind: ReportProblemKind.empty,
      title: 'По запросу строк нет — графику нечего показать',
    );
  }
  final filtered = input.filters.entries.any(
    (e) => e.key != 'view' && e.value != null,
  );
  if (_sectionsState(input).failed) return null;
  return ReportChartProblem(
    kind: ReportProblemKind.empty,
    title: filtered
        ? 'С выбранным отбором строк нет — графику нечего показать'
        : 'За период начислений по услугам нет',
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Построитель
// ─────────────────────────────────────────────────────────────────────────────

/// Отчёт 15 «Прибыльность услуг».
ReportVisual? serviceKpiVisual(ReportVisualInput input) {
  if (input.data.isUnavailable) return null;
  final sources = input.ctx.serviceKpi ?? ServiceKpiSources.notLoaded;
  final rows = input.liveRows.toList();
  final current = <ReportRow>[
    for (final r in rows)
      if (_isCurrentService(r)) r,
  ];
  final unknown = <ReportRow>[
    for (final r in current)
      if (reportNumericOf(r[kKpiColContribution]) == null) r,
  ];
  final t = input.table.totals;
  final total = t[kKpiColContribution];
  final upper = t.isUpper(kKpiColContribution);
  final sections = _sectionsState(input);
  final found = input.searching ? 'по найденным строкам' : null;

  // ── Главная цифра — «Итого» колонки вклада показанной таблицы (без поиска
  // — та же цифра, что в сводке и в шапке выгрузки).
  String? why;
  if (total == null) {
    final blocked = _materialsBlocked(sources) ?? _percentBlocked(sources);
    if (sections.failed) {
      why = 'не загрузились: ${sections.names}';
    } else if (sections.partial) {
      why = '${sections.names} прочитаны не все';
    } else if (blocked != null) {
      // Коротко — до двоеточия: какое право нужно, сказано в шапке отчёта
      // и у моста.
      final i = blocked.indexOf(':');
      why = i > 0 ? blocked.substring(0, i) : blocked;
    } else if (unknown.isNotEmpty) {
      why =
          'вклад не посчитан у ${unknown.length} ${_ofServices(unknown.length)}'
          ' — список под рейтингом';
    }
  } else if (current.isEmpty && rows.isNotEmpty && !sections.failed) {
    // Ноль без единой услуги прайса — сумма по пустому списку, а не
    // измеренный вклад: без слов он читался бы как «услуги ничего не
    // приносят».
    why = 'услуг прайса в периоде не оказано';
  }
  final hero = ReportFigureSpec(
    label: kKpiFigureTotal,
    value: total,
    atMost: total != null && upper,
    sub: <String>[?found, kKpiNotProfitSub, ?why].join(' · '),
    period: reportPeriodShort(input.ctx.range),
  );

  // ── Плитки из сводки отчёта (их же печатает шапка выгрузки). Сводка — по
  // всем строкам, без поиска: при поиске это сказано у плитки.
  ReportFigure? fig(String label) {
    for (final f in input.data.summary) {
      if (f.label == label) return f;
    }
    return null;
  }

  final scope = input.searching ? 'весь отчёт, без учёта поиска' : null;
  // Частичные возвраты без разбивки: вклад строк — без них.
  final refundsCut = input.data.upperColumns.containsKey(kKpiColContribution);
  final margin = fig(kKpiFigureMargin);
  final losses = fig(kKpiFigureLosses);
  final coverage = fig(kKpiFigureCoverage);
  final allTotal = fig(kKpiFigureTotal);

  String marginSub() {
    if (margin?.value != null) return 'вклад к чистой выручке услуг';
    if (allTotal?.value != null && allTotal!.atMost) {
      return 'вклад неточный — только «не более»';
    }
    if (allTotal?.value == null) return 'вклад не посчитан';
    return 'чистой выручки по услугам нет';
  }

  // Убыточные — по пометке строки (её ставит только ТОЧНЫЙ вклад ниже
  // нуля), по всем строкам — как число сводки.
  final lossNames = <String>[
    for (final r in input.data.rows)
      if (_isLoss(r)) cellText(r, kKpiColName),
  ];
  String lossesSub() {
    final v = losses?.value;
    if (v == null) return 'точного вклада нет ни у одной услуги';
    // Неточные — среди услуг этого периода, как «не менее» числа сводки:
    // услуга, которой в периоде не было, убыточной быть не может.
    final inexact = <ReportRow>[
      for (final r in input.data.rows)
        if (_isCurrentService(r) && r[kKpiColContribution] is! num) r,
    ].length;
    final named = lossNames.isEmpty
        ? null
        : (lossNames.length <= 2
              ? lossNames.join(', ')
              : '${lossNames.take(2).join(', ')} и ещё ${lossNames.length - 2}');
    // Коротко: на телефоне плитка в три строки, «не менее» у числа уже
    // говорит, что убыточных может быть больше.
    final rest = inexact > 0
        ? 'у $inexact ${_ofServices(inexact)} вклад неточный'
        : null;
    // «Не менее» у числа — и почему: возврат без разбивки мог сделать
    // убыточной услугу, чей вклад в строке выше нуля.
    final refunds = refundsCut ? 'есть возвраты без разбивки' : null;
    if (named == null && rest == null && refunds == null) {
      return 'только с точным вкладом';
    }
    return <String>[?named, ?rest, ?refunds].join(' · ');
  }

  final stats = <ReportFigureSpec>[
    ReportFigureSpec(
      label: kKpiFigureMargin,
      value: margin?.value,
      type: ReportValueType.percent,
      sub: marginSub(),
      scope: scope,
      hint: margin?.hint,
    ),
    _bestTile(input, current, found, refundsCut: refundsCut),
    ReportFigureSpec(
      label: kKpiFigureLosses,
      value: losses?.value,
      type: ReportValueType.number,
      partial: losses?.partial ?? false,
      sub: lossesSub(),
      scope: scope,
      hint: losses?.hint,
    ),
    ReportFigureSpec(
      label: kKpiFigureCoverage,
      value: coverage?.value,
      type: ReportValueType.percent,
      partial: coverage?.partial ?? false,
      sub: coverage?.value != null
          ? 'выручки — у услуг с нормами расхода'
          : _coverageWhy(
              sources,
              accrualExact(input.completeness, input.filters['accrual']),
            ),
      scope: scope,
      hint: coverage?.hint,
    ),
  ];

  return ReportVisual(
    hero: hero,
    stats: stats,
    charts: <ReportChart>[
      _bridge(input, sources, rows),
      _rank(input, sources, rows),
    ],
    usedSummary: <String>{
      kKpiFigureTotal,
      kKpiFigureMargin,
      kKpiFigureLosses,
      kKpiFigureCoverage,
    },
  );
}

/// «Лучшая услуга по вкладу» — среди строк с ТОЧНЫМ вкладом в показанной
/// таблице. Граница «не более» выше неё или неизвестный вклад могли бы
/// оказаться больше — тогда это сказано.
///
/// Только среди ОКАЗАННЫХ в периоде, как рейтинг: у строки «только возврат
/// прошлой продажи» вклад точен, и раньше при клинике без норм плитка
/// называла лучшей услугой «УЗИ печени −1 200» — услугу, которую в периоде
/// не оказывали, с минусом, который сама строка называет возвратом.
///
/// [refundsCut] — в периоде есть частичные возвраты без разбивки: они
/// уменьшают вклад какой-то услуги, может быть и лучшей. Число — «не
/// более», как главная цифра. Раньше плитка печатала «700 · Фиброскан»
/// точным рядом с главной «не более 700» той же единственной услуги.
ReportFigureSpec _bestTile(
  ReportVisualInput input,
  List<ReportRow> all,
  String? found, {
  required bool refundsCut,
}) {
  final current = <ReportRow>[
    for (final r in all)
      if (!_isRefundOnly(r)) r,
  ];
  ReportRow? best;
  num? bestV;
  for (final r in current) {
    final v = r[kKpiColContribution];
    if (v is num && (bestV == null || v > bestV)) {
      best = r;
      bestV = v;
    }
  }
  final uncertain = current.any((r) {
    final v = r[kKpiColContribution];
    if (v is num) return false;
    final n = reportNumericOf(v);
    return n == null || bestV == null || n > bestV;
  });
  // Оговорка — отдельной строкой охвата, а не хвостом названия: на
  // телефоне пояснение — три строки, и длинное название съедало «среди
  // точных» многоточием.
  final scope = <String>[
    if (best != null && uncertain) 'среди точно посчитанных',
    ?found,
  ];
  return ReportFigureSpec(
    label: kKpiTileBest,
    value: bestV,
    atMost: refundsCut && bestV != null,
    sub: best != null
        ? cellText(best, kKpiColName)
        : (current.isEmpty
              ? 'услуг прайса в периоде не оказано'
              : 'точного вклада нет ни у одной услуги'),
    scope: scope.isEmpty ? null : scope.join(' · '),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// «Мост» вклада
// ─────────────────────────────────────────────────────────────────────────────

ReportChart _bridge(
  ReportVisualInput input,
  ServiceKpiSources sources,
  List<ReportRow> rows,
) {
  final t = input.table.totals;
  // Чистая выручка — только у строк, у которых есть вклад (услуги прайса):
  // остатки «Не разложено по прайсу» и «Возвраты без разбивки» в «Итого»
  // таблицы входят, а в мост — нет, и это сказано пометкой.
  final services = <ReportRow>[
    for (final r in rows)
      if (r.applies(kKpiColContribution)) r,
  ];
  final residual = <ReportRow>[
    for (final r in rows)
      if (!r.applies(kKpiColContribution)) r,
  ];
  final net = chartSumOf(<num?>[
    for (final r in services) reportNumericOf(r[kKpiColNet]),
  ]);
  ReportBoundKind? totalBound(String key) => t.isUpper(key)
      ? ReportBoundKind.atMost
      : (t.isPartial(key) && t[key] != null ? ReportBoundKind.atLeast : null);

  final steps = <WaterfallStepSpec>[
    WaterfallStepSpec(
      'net',
      'Чистая выручка',
      net.orNull,
      ReportWaterfallKind.inflow,
      tone: ChartTone.accrued,
      bound: net.unknown > 0 && net.known > 0 ? ReportBoundKind.atLeast : null,
    ),
    WaterfallStepSpec(
      'materials',
      'Расходники',
      t[kKpiColMaterials],
      ReportWaterfallKind.outflow,
      tone: ChartTone.expense,
      bound: totalBound(kKpiColMaterials),
    ),
    WaterfallStepSpec(
      'percent',
      'Процент врачам',
      t[kKpiColPercent],
      ReportWaterfallKind.outflow,
      tone: ChartTone.expense,
      bound: totalBound(kKpiColPercent),
    ),
    WaterfallStepSpec(
      'contribution',
      'Вклад',
      t[kKpiColContribution],
      ReportWaterfallKind.saldo,
      tone: ChartTone.saldo,
      bound: totalBound(kKpiColContribution),
    ),
  ];

  final notes = <ReportChartNote>[
    // Решение владельца (этап 3 ТЗ не согласован): процент — по одной
    // ставке врача. Пояснения отчёта свёрнуты, поэтому — здесь, у шага.
    if (!_sectionsState(input).failed && !_sectionsState(input).partial)
      const ReportChartNote(kKpiNoteOneRate, kind: ReportNoteKind.info),
    if (_materialsBlocked(sources) case final m?)
      ReportChartNote(
        '${_cap(m)}. Расходники и вклад — «—», а не ноль.',
        kind:
            sources.norms == KpiSourceState.failed ||
                sources.prices == KpiSourceState.failed
            ? ReportNoteKind.failed
            : ReportNoteKind.partial,
      ),
    if (_percentBlocked(sources) case final m?)
      ReportChartNote(
        '${_cap(m)}. Процент врачам и вклад — «—», а не ноль.',
        kind: sources.rates == KpiSourceState.failed
            ? ReportNoteKind.failed
            : ReportNoteKind.partial,
      ),
    // Процент за период ниже нуля — шаг «Процент врачам» не уход, а приход
    // («+200»): без слов это выглядело бы ошибкой знака.
    //
    // Итог «не менее» (у части строк врач или ставка неизвестны) — не факт:
    // невычтенный процент может перевесить. Раньше и тогда говорилось
    // «— «+300» сом: возвраты … вернули больше процента», хотя у шага стоит
    // «не менее −300».
    if (t[kKpiColPercent] case final num pc when pc < 0)
      ReportChartNote(
        t.isPartial(kKpiColPercent)
            ? 'Процент врачам за период — «$kReportAtLeast '
                  '−${reportMoney(-pc)}» сом: по строкам с известной ставкой '
                  'возвраты чеков прошлых периодов вернули больше процента, '
                  'чем начислено в этом, но у части строк врач или ставка '
                  'неизвестны — процент по ним не вычтен, и итог может '
                  'оказаться и выше нуля.'
            : 'Процент врачам за период — «+${reportMoney(-pc)}» сом: '
                  'возвраты чеков прошлых периодов вернули больше процента, '
                  'чем начислено в этом.',
        kind: ReportNoteKind.info,
      ),
    if (input.searching)
      ReportChartNote(
        'Поиск «${input.table.view.query.trim()}»: мост — по найденным '
        'строкам (${input.table.rowCount} из ${input.table.sourceCount}).',
        kind: ReportNoteKind.info,
      ),
  ];

  ReportChartProblem? problem =
      _emptyProblem(input) ?? _sectionProblem(input, 'Вклад');
  if (problem == null && services.isNotEmpty && net.orNull == null) {
    final refundsFailed = input.completeness.isFailed(kSecRefunds);
    problem = ReportChartProblem(
      kind: refundsFailed
          ? ReportProblemKind.failed
          : ReportProblemKind.partial,
      title: 'Чистая выручка не посчитана',
      message:
          '«Возвраты» ${refundsFailed ? 'не загрузились' : 'прочитаны не все'}'
          ' — без них чистой выручки нет, и мост не построить. Это НЕ ноль.',
    );
  }
  // Ни одной услуги прайса в периоде: мост из четырёх нулей выдавал
  // отсутствие услуг за нулевой вклад.
  if (problem == null && !rows.any(_isCurrentService)) {
    problem = ReportChartProblem(
      kind: ReportProblemKind.empty,
      title: 'Услуг прайса в периоде не оказано — вклад не из чего считать',
      message: residual.isNotEmpty
          ? 'Начисления периода — только без услуги прайса («Своя услуга» '
                'или старые чеки): у них нет норм, и вклад у них не '
                'считается. Чистая выручка — в таблице.'
          : 'Чистая выручка — в таблице.',
    );
  }
  // Остатки — словами под мостом, только когда мост нарисован: под
  // сообщением вместо него пояснение к шагам ни к чему. Неизвестная сумма —
  // «не посчитано», а не голое «—» («… прайсу» —, …» читалось обрывом).
  //
  // «Возвраты без разбивки» — отдельной фразой: «вклада у них нет» было
  // неправдой для возврата — он уменьшает вклад какой-то услуги, только
  // какой — неизвестно, поэтому итог вклада «не более».
  if (problem == null && residual.isNotEmpty) {
    String sumOf(ReportRow r) => r[kKpiColNet] is num
        ? '${_text(input, r, kKpiColNet)} сом'
        : 'не посчитано';
    String partOf(ReportRow r) => '«${cellText(r, kKpiColName)}» (${sumOf(r)})';
    final unlinked = <String>[
      for (final r in residual)
        if (r.id != kUnallocatedRefundKey) partOf(r),
    ];
    final refunds = <String>[
      for (final r in residual)
        if (r.id == kUnallocatedRefundKey) partOf(r),
    ];
    final upper = t.isUpper(kKpiColContribution);
    notes.add(
      ReportChartNote(
        <String>[
          if (unlinked.isNotEmpty)
            'В мост не входят начисления без услуги прайса — '
                '${unlinked.join(', ')}: в «Итого» таблицы они есть, а норм '
                'и вклада у них нет.',
          if (refunds.isNotEmpty)
            'В мост не входят частичные возвраты, не отнесённые к услуге, — '
                '${refunds.join(', ')}: они уменьшают выручку и вклад '
                'какой-то услуги, но какой — неизвестно'
                '${upper ? ', поэтому вклад — «$kReportAtMost»' : ''}.',
        ].join(' '),
        kind: ReportNoteKind.info,
      ),
    );
  }

  return ReportChart(
    id: kKpiBridgeChartId,
    variants: <ReportChartVariant>[
      ReportChartVariant(
        label: 'Мост',
        title: kKpiBridgeTitle,
        subtitle: 'сом · чистая выручка услуг минус прямые затраты на них',
        spec: WaterfallSpec(
          showAfterUnknown: true,
          panels: <(String, List<WaterfallStepSpec>)>[
            (input.searching ? 'Найденные услуги' : 'Услуги прайса', steps),
          ],
        ),
        problem: problem,
        notes: notes,
        // Под сообщением вместо графика пояснение к шагам ни к чему.
        footer: problem != null
            ? null
            : 'Вклад — не прибыль: аренда и оклады не вычтены. Шаги — '
                  '«Итого» колонок таблицы по услугам прайса. Штриховка — '
                  'граница («не менее» у затрат, «не более» у вклада), «—» — '
                  'не посчитано, это не ноль.',
      ),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Рейтинг по вкладу
// ─────────────────────────────────────────────────────────────────────────────

/// Вариант рейтинга: колонка таблицы и подписи.
class _RankVariant {
  const _RankVariant({
    required this.key,
    required this.label,
    required this.title,
    required this.subtitle,
    required this.valueType,
    required this.summable,
    required this.tailNote,
  });

  final String key;
  final String label;
  final String title;
  final String subtitle;
  final ReportValueType valueType;

  /// Значения складываются («Прочие» — суммой).
  final bool summable;

  /// Почему хвост не сложен (у несуммируемых).
  final String tailNote;
}

const List<_RankVariant> _kRankVariants = <_RankVariant>[
  _RankVariant(
    key: kKpiColContribution,
    label: 'Вклад',
    title: kKpiRankTitle,
    subtitle: 'сом · убыточные — влево от нуля · нажмите строку — операции',
    valueType: ReportValueType.money,
    summable: true,
    tailNote: '',
  ),
  _RankVariant(
    key: kKpiColPerUnit,
    label: 'На услугу',
    title: 'Вклад на одну услугу',
    subtitle: 'сом на одну оказанную услугу · нажмите строку — операции',
    valueType: ReportValueType.money,
    summable: false,
    tailNote: 'вклад на услугу не складывается',
  ),
  _RankVariant(
    key: kKpiColMargin,
    label: 'Маржинальность',
    title: 'Маржинальность услуг',
    subtitle:
        '% вклада от чистой выручки · только точный вклад · нажмите строку '
        '— операции',
    valueType: ReportValueType.percent,
    summable: false,
    tailNote: 'маржинальность не складывается',
  ),
];

ReportChart _rank(
  ReportVisualInput input,
  ServiceKpiSources sources,
  List<ReportRow> rows,
) => ReportChart(
  id: kKpiRankChartId,
  variants: <ReportChartVariant>[
    for (final v in _kRankVariants) _rankVariant(input, sources, rows, v),
  ],
);

/// Почему граница — словами пометок строки (они же едут в выгрузку): «у 14
/// строк не указан врач», «ставка не задана (Иванов С. П.)», «у 1 из 2
/// позиций нормы нет цены» — первая часть пометки, до тире.
List<String> _markReasons(ReportRow r) => <String>[
  for (final m in r.marks)
    if (m.contains('вклад не более')) m.split(' — ').first,
];

/// Почему граница: какая из затрат известна только снизу — из ячеек строки.
///
/// Граница со словом вместо числа («ставка не задана») не повторяется:
/// причину уже назвала пометка строки ([_markReasons]), а «процент врачам
/// не менее 0» выдавал бы ноль ни одной известной строки за цифру.
List<String> _boundReasons(ReportVisualInput input, ReportRow r) => <String>[
  if (_numericLowerBound(r[kKpiColMaterials]))
    'расходники ${_text(input, r, kKpiColMaterials)}',
  if (_numericLowerBound(r[kKpiColPercent]))
    'процент врачам ${_text(input, r, kKpiColPercent)}',
];

bool _numericLowerBound(Object? v) =>
    v is ReportBound && v.kind == ReportBoundKind.atLeast && v.reason == null;

List<ReportTipLine> _tipOf(ReportVisualInput input, ReportRow r) {
  final out = <ReportTipLine>[];
  for (final (key, label) in const <(String, String)>[
    (kKpiColQty, 'Оказано'),
    (kKpiColNet, 'Чистая выручка, сом'),
    (kKpiColMaterials, 'Расходники, сом'),
    (kKpiColPercent, 'Процент врачам, сом'),
    (kKpiColContribution, 'Вклад, сом'),
    (kKpiColPerUnit, 'Вклад на услугу, сом'),
    (kKpiColMargin, 'Маржинальность'),
    (kKpiColDiff, 'Изм. вклада к прошлому, сом'),
    (kKpiColAbc, 'Группа ABC'),
  ]) {
    if (input.data.column(key) == null || !r.applies(key)) continue;
    out.add(
      ReportTipLine(
        '$label: ${_text(input, r, key)}',
        strong: key == kKpiColContribution,
      ),
    );
  }
  return out;
}

ReportChartVariant _rankVariant(
  ReportVisualInput input,
  ServiceKpiSources sources,
  List<ReportRow> rows,
  _RankVariant def,
) {
  final key = def.key;
  // Услуга, у которой в периоде только возврат прошлой продажи, — не в
  // рейтинге: её минус — отмена другого периода, а полоса влево от нуля
  // цветом и подписью «Убыток» говорила бы, что услуга убыточна. Она — под
  // рейтингом, с суммой и словами почему (и в сумме графика, как в
  // «Итого»).
  final current = <ReportRow>[
    for (final r in rows)
      if (_isCurrentService(r) && !_isRefundOnly(r)) r,
  ];

  String? noteOf(ReportRow r) {
    final parts = <String>[];
    switch (key) {
      case kKpiColContribution:
        if (_isLoss(r)) parts.add('убыточная');
        parts.addAll(_markReasons(r));
        parts.addAll(_boundReasons(input, r));
        if (_isSalaried(r)) parts.add('врач на окладе — оклад не вычтен');
        final d = r[kKpiColDiff];
        if (d is num) {
          parts.add(
            d == 0
                ? 'к прошлому без изменений'
                : 'к прошлому ${reportMoney(d, signed: true)}',
          );
        }
      // Оговорки вклада — и у «На услугу», и у «Маржинальности»: раньше
      // они были только у «Вклада», и при переключении на маржинальность
      // услуга врача на окладе вставала первой (97,6 %) без слов, что оклад
      // не вычтен.
      case kKpiColPerUnit:
        if (_isLoss(r)) parts.add('убыточная');
        final q = r[kKpiColQty];
        if (q is num) parts.add('оказано ${reportNumber(q)}');
        parts.addAll(_markReasons(r));
        parts.addAll(_boundReasons(input, r));
        if (_isSalaried(r)) parts.add('врач на окладе — оклад не вычтен');
      default:
        if (_isLoss(r)) parts.add('убыточная');
        parts.add(
          'вклад ${_text(input, r, kKpiColContribution)} из '
          '${_text(input, r, kKpiColNet)}',
        );
        if (_isSalaried(r)) parts.add('врач на окладе — оклад не вычтен');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  // ── Строки с числом — по убыванию, граница — рядом со своим числом.
  final ranked = <(int, ReportRow, num, ReportBoundKind?)>[];
  final unranked = <ReportRow>[];
  for (var i = 0; i < current.length; i++) {
    final r = current[i];
    final cell = r[key];
    final v = key == kKpiColMargin
        ? (cell is num ? cell : null)
        : reportNumericOf(cell);
    if (v == null) {
      unranked.add(r);
    } else {
      ranked.add((i, r, v, _boundOf(cell)));
    }
  }
  ranked.sort((a, b) {
    final x = b.$3.compareTo(a.$3);
    return x != 0 ? x : a.$1.compareTo(b.$1);
  });

  SignedRankEntry entry((int, ReportRow, num, ReportBoundKind?) e) =>
      SignedRankEntry(
        label: cellText(e.$2, kKpiColName),
        value: e.$3,
        bound: e.$4,
        rowId: e.$2.id,
        note: noteOf(e.$2),
        tip: _tipOf(input, e.$2),
      );

  final positive = <(int, ReportRow, num, ReportBoundKind?)>[
    for (final e in ranked)
      if (e.$3 >= 0) e,
  ];
  final negative = <(int, ReportRow, num, ReportBoundKind?)>[
    for (final e in ranked)
      if (e.$3 < 0) e,
  ];
  final aside = <SignedRankAside>[];
  final items = <SignedRankEntry>[];

  /// Свёртка хвоста. Хвост из одной строки не сворачивается: «Прочие (1)»
  /// прятало бы одну строку за безликой подписью (как у рейтинга).
  void fold(
    List<(int, ReportRow, num, ReportBoundKind?)> tail, {
    required bool loss,
  }) {
    if (tail.isEmpty) return;
    final n = tail.length;
    if (!def.summable) {
      aside.add(
        SignedRankAside(
          label: loss ? 'Ещё убыточных: $n' : 'Ещё $n ${_services(n)}',
          valueText: 'в таблице',
          note: def.tailNote,
        ),
      );
      return;
    }
    final bounds = <ReportBoundKind>{
      for (final e in tail)
        if (e.$4 != null) e.$4!,
    };
    final label = loss ? 'Прочие убыточные ($n)' : 'Прочие ($n)';
    if (bounds.length > 1) {
      // Границы с двух сторон не складываются ни в одну: сумма неизвестна.
      aside.add(
        SignedRankAside(
          label: label,
          valueText: '—',
          note:
              'сумма не посчитана: у части услуг «не менее», у части «не '
              'более»',
          inSum: true,
        ),
      );
      return;
    }
    items.add(
      SignedRankEntry(
        label: label,
        value: chartSumOf(<num?>[for (final e in tail) e.$3]).value,
        bound: bounds.isEmpty ? null : bounds.single,
        others: n,
        note: bounds.isEmpty
            ? null
            : 'у части услуг вклад «${bounds.single == ReportBoundKind.atMost ? kReportAtMost : kReportAtLeast}»',
      ),
    );
  }

  final topPos = positive.length > _kTopN + 1
      ? positive.take(_kTopN).toList()
      : positive;
  items.addAll(topPos.map(entry));
  fold(positive.skip(topPos.length).toList(), loss: false);
  // Убыточные — все, самые глубокие внизу; свёртка — только у близких к
  // нулю, если их больше десятка: главное в отчёте — увидеть убыток.
  final foldNeg = negative.length > _kTopN + 1
      ? negative.take(negative.length - _kTopN).toList()
      : const <(int, ReportRow, num, ReportBoundKind?)>[];
  fold(foldNeg, loss: true);
  items.addAll(negative.skip(foldNeg.length).map(entry));

  // ── Под рейтингом: неизвестные — словом причины, не нулём.
  for (final r in unranked) {
    String word;
    if (key == kKpiColMargin) {
      final c = r[kKpiColContribution];
      word = c is ReportBound
          ? 'вклад неточен'
          : (c is num ? 'нет выручки' : _unknownWord(r));
    } else {
      word = _unknownWord(r);
    }
    final net = r[kKpiColNet];
    aside.add(
      SignedRankAside(
        label: cellText(r, kKpiColName),
        valueText: word,
        note: net is num ? 'чистая выручка ${reportMoney(net)} сом' : null,
        rowId: r.id,
        inSum: def.summable,
      ),
    );
  }
  if (key == kKpiColContribution) {
    for (final r in rows) {
      if (_isRefundOnly(r)) {
        aside.add(
          SignedRankAside(
            label: cellText(r, kKpiColName),
            valueText: _text(input, r, kKpiColContribution),
            note:
                'в периоде не оказывалась — только возврат прошлой продажи: '
                'минус из-за возврата, а не убыток',
            rowId: r.id,
            value: reportNumericOf(r[kKpiColContribution]),
            inSum: true,
          ),
        );
      }
    }
    for (final r in rows) {
      if (_isGone(r)) {
        aside.add(
          SignedRankAside(
            label: cellText(r, kKpiColName),
            valueText: _text(input, r, kKpiColContribution),
            note: 'в этом периоде не оказывалась — в прошлом была',
            rowId: r.id,
            value: reportNumericOf(r[kKpiColContribution]),
            inSum: true,
          ),
        );
      }
    }
    for (final r in rows) {
      if (isResidualServiceRow(r.id)) {
        aside.add(
          SignedRankAside(
            label: cellText(r, kKpiColName),
            // «выручка 700»: справа под рейтингом стоят вклады, и голое
            // «700» у остатка читалось как его вклад.
            valueText: 'выручка ${_text(input, r, kKpiColNet)}',
            note: 'остаток, а не услуга прайса — вклада нет',
            rowId: r.id,
          ),
        );
      }
    }
  }

  // ── Слова вместо графика.
  ReportChartProblem? problem =
      _emptyProblem(input) ?? _sectionProblem(input, 'Вклад');
  if (problem == null && items.isEmpty && current.isNotEmpty) {
    final blocked = <String>[
      ?_materialsBlocked(sources),
      ?_percentBlocked(sources),
    ];
    final words = <String, int>{};
    for (final a in aside) {
      if (a.rowId == null || isResidualServiceRow(a.rowId!)) continue;
      if (a.note?.startsWith('в этом периоде') ?? false) continue;
      words[a.valueText] = (words[a.valueText] ?? 0) + 1;
    }
    problem = ReportChartProblem(
      kind: ReportProblemKind.partial,
      title: key == kKpiColMargin
          ? 'Маржинальность не посчитана ни у одной услуги'
          : 'Вклад не посчитан ни у одной услуги',
      message: blocked.isNotEmpty
          ? '${_cap(blocked.join('; '))}. Чистая выручка — в таблице.'
          : 'Причины: ${<String>[for (final e in words.entries) '${e.key} — у ${e.value} ${_ofServices(e.value)}'].join('; ')}.'
                '${key == kKpiColMargin ? ' Маржинальность считается только по точному вкладу.' : ''}'
                '${words.containsKey(kKpiWordNoNorms) ? ' Нормы заводятся в «Направления и услуги».' : ''}'
                ' Чистая выручка — в таблице.',
    );
  }

  final unknownCount = unranked.length;
  final notes = <ReportChartNote>[
    if (unknownCount > 0 && items.isNotEmpty)
      ReportChartNote(
        key == kKpiColMargin
            ? 'Маржинальность — только по точному вкладу: ещё у '
                  '$unknownCount ${_ofServices(unknownCount)} она не '
                  'посчитана — список под рейтингом, со словом причины.'
            : 'Вклад не посчитан у $unknownCount '
                  '${_ofServices(unknownCount)} — список под рейтингом, со '
                  'словом причины: это не ноль.',
        kind: ReportNoteKind.info,
      ),
    if (input.searching)
      ReportChartNote(
        'Поиск «${input.table.view.query.trim()}»: на графике только '
        'найденные услуги (${input.table.rowCount} из '
        '${input.table.sourceCount}).',
        kind: ReportNoteKind.info,
      ),
  ];

  return ReportChartVariant(
    label: def.label,
    title: def.title,
    subtitle: def.subtitle,
    spec: SignedRankSpec(
      seriesKey: key,
      seriesLabel: def.label == 'Вклад' ? 'Вклад' : def.title,
      tone: ChartTone.saldo,
      lossLabel: 'Убыток — вклад меньше нуля',
      lossTone: ChartTone.expense,
      items: items,
      aside: aside,
      valueType: def.valueType,
      summable: def.summable,
    ),
    problem: problem,
    notes: notes,
    footer: problem != null
        ? null
        : <String>[
            'Одна ось у всех услуг: длины можно сравнивать.',
            if (items.any((e) => e.bound != null))
              'Штриховка и «не более» — часть затрат не учтена (у позиции '
                  'нормы нет цены, не указан врач или ставка): настоящее '
                  'значение такое или меньше.',
            if (key != kKpiColMargin)
              'Убыточной услуга называется только при точном вкладе.',
          ].join(' '),
  );
}

String _cap(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
