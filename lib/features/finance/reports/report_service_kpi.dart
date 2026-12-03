import '../../../core/constants/period_scan.dart';
import '../domain/finance_ledger.dart'
    show
        LedgerCompleteness,
        kLedgerSectionLabels,
        kSecInvoices,
        kSecPayments,
        kSecRefunds,
        kUnallocatedRefundKey;
import '../domain/service_contribution.dart';
import 'report_context.dart';
import 'report_definitions.dart';
import 'report_engine.dart';
import 'report_service_change.dart'
    show
        accrualExact,
        accrualSectionsOf,
        isResidualServiceRow,
        previousMarkerLabel;

/// Отчёт 15 «Прибыльность услуг» — ТЗ «KPI по услугам», этап 2
/// (`docs/finance/TZ_SERVICE_KPI.md`).
///
/// Главная цифра — ВКЛАД услуги: сколько остаётся клинике с услуги после
/// прямых затрат на неё (расходники по нормам и процент врача). Это НЕ
/// прибыль: аренда и оклады по услугам не делятся, и вклад не складывается
/// с «Итогом» кассы — закупка расходников и выплаченный процент там уже
/// есть, сложение дало бы двойной счёт.
///
/// Как устроено:
///  * основа — разрез отчёта 10 ([buildServicesSlice]) с тем же отбором
///    «Начисление»: «Оказано», «Чистая выручка» и «Средняя цена» — его
///    ячейки, своей формулы выручки нет;
///  * расходники, процент и вклад — чистые функции
///    `domain/service_contribution.dart` по строкам тех же чеков;
///  * нормы, цены склада и ставки — из [ReportContext.serviceKpi], который
///    экран загружает лениво, только для этого отчёта;
///  * неточное — границей в самой ячейке ([ReportBound]): «не менее» у
///    расходников и процента, «не более» у вклада; неизвестное — «—» или
///    словом почему ([ReportUnknown]); пометки строк едут в выгрузку.

// ─────────────────────────────────────────────────────────────────────────────
// Колонки, пометки, порядки
// ─────────────────────────────────────────────────────────────────────────────

/// Ключи колонок отчёта 15. «name», «qty», «net», «avg» — те же, что у
/// отчёта 10: значения берутся из его ячеек.
const String kKpiColName = 'name';
const String kKpiColQty = 'qty';
const String kKpiColNet = 'net';
const String kKpiColAvg = 'avg';
const String kKpiColMaterials = 'materials';
const String kKpiColPercent = 'percent';
const String kKpiColContribution = 'contribution';
const String kKpiColPerUnit = 'perUnit';
const String kKpiColMargin = 'margin';
const String kKpiColDiff = 'contributionDiff';
const String kKpiColAbc = 'abc';

/// Пометка остатков («Не разложено по прайсу», «Возвраты без разбивки»).
const String kKpiMarkResidual =
    'остаток, а не услуга прайса — вклад не считается: нет ни услуги, ни '
    'норм';

/// Пометка услуги, которую в прошлом периоде оказывали, а в этом нет.
const String kKpiMarkGone = 'в этом периоде не оказывалась — в прошлом была';

/// Почему итог вклада «не более», хотя у строк услуг границ нет: частичные
/// возвраты не разложены по услугам. Едет в пометку «Итого» выгрузки.
const String kKpiUpperRefunds =
    'частичные возвраты без разбивки по услугам уменьшают вклад, но чей — '
    'неизвестно';

/// Подпись на экране и в выгрузке: вклад — не прибыль (ТЗ §1).
const String kKpiNoteNotProfit =
    'Вклад — что остаётся с услуги после расходников и процента врача. '
    'Аренда и оклады сюда не входят: это не прибыль.';

/// Ставка «врач × услуга» не согласована (этап 3 ТЗ): процент — по одной
/// ставке врача. Решение владельца — сказать это на экране и в выгрузке.
const String kKpiNoteOneRate =
    'Процент — по одной ставке врача на все его услуги, как в «Выработке».';

/// «Больше всего вклада» — порядок по умолчанию.
const ReportSortPreset kKpiSortTop = ReportSortPreset(
  'Больше всего вклада',
  kKpiColContribution,
);

/// «Убыточные и слабые первыми».
const ReportSortPreset kKpiSortBottom = ReportSortPreset(
  'Убыточные и слабые первыми',
  kKpiColContribution,
  ascending: true,
);

/// «Вклад растёт сильнее всего» — по изменению вклада к прошлому периоду.
const ReportSortPreset kKpiSortGrowing = ReportSortPreset(
  'Вклад растёт сильнее всего',
  kKpiColDiff,
);

/// «Вклад падает сильнее всего».
const ReportSortPreset kKpiSortFalling = ReportSortPreset(
  'Вклад падает сильнее всего',
  kKpiColDiff,
  ascending: true,
);

/// Группы ABC, когда у части услуг вклад не точен: класс — среди точных.
const Map<String, ReportText> _abcAmongExact = <String, ReportText>{
  'A': ReportText('A — 80 % среди точных', sortKey: 'A'),
  'B': ReportText('B — 15 % среди точных', sortKey: 'B'),
  'C': ReportText('C — 5 % среди точных', sortKey: 'C'),
};

const ReportColumn _abcColumn = ReportColumn(
  kKpiColAbc,
  'Группа ABC по вкладу',
  groupable: true,
  width: 17,
);

/// Колонки отчёта 15 в порядке ТЗ; [withDiff] — сравнение с прошлым
/// периодом включено.
List<ReportColumn> serviceKpiColumns({required bool withDiff}) =>
    <ReportColumn>[
      const ReportColumn(kKpiColName, 'Услуга', primary: true),
      const ReportColumn(
        kKpiColQty,
        'Оказано',
        type: ReportValueType.number,
        summable: true,
      ),
      // Та же колонка, что «За вычетом возвратов» отчёта 10, — и правило
      // итога то же: сумма отчёта 15 обязана совпасть с отчётом 10.
      const ReportColumn(
        kKpiColNet,
        'Чистая выручка, сом',
        type: ReportValueType.money,
        summable: true,
      ),
      const ReportColumn(
        kKpiColAvg,
        'Средняя цена, сом',
        type: ReportValueType.money,
      ),
      // Расходники не бывают отрицательными: неизвестная строка может
      // только прибавить — итог «не менее» (обычное правило).
      // У остатков («Возвраты без разбивки», «Не разложено по прайсу»)
      // расходников, процента и вклада нет — не посчитаны, а не 0: подытог
      // или итог поиска по одним остаткам — пустой, а не «0»
      // ([ReportColumn.blankTotalIfNoneApply]).
      const ReportColumn(
        kKpiColMaterials,
        'Расходники, сом',
        type: ReportValueType.money,
        summable: true,
        blankTotalIfNoneApply: true,
      ),
      // Процент бывает минусом (возврат прошлого чека) — неизвестная
      // строка делает итог «—».
      const ReportColumn(
        kKpiColPercent,
        'Процент врачам, сом',
        type: ReportValueType.money,
        summable: true,
        unknownBlanksTotal: true,
        blankTotalIfNoneApply: true,
      ),
      const ReportColumn(
        kKpiColContribution,
        'Вклад, сом',
        type: ReportValueType.money,
        summable: true,
        unknownBlanksTotal: true,
        blankTotalIfNoneApply: true,
      ),
      const ReportColumn(
        kKpiColPerUnit,
        'Вклад на услугу, сом',
        type: ReportValueType.money,
      ),
      const ReportColumn(
        kKpiColMargin,
        'Маржинальность',
        type: ReportValueType.percent,
      ),
      if (withDiff)
        const ReportColumn(
          kKpiColDiff,
          // Не «Δ»: во встроенном шрифте PDF (Golos Text) этого знака нет,
          // и в файле заголовок вышел бы с пустым квадратом.
          'Изм. вклада к прошлому, сом',
          type: ReportValueType.money,
          signed: true,
        ),
      _abcColumn,
    ];

// ─────────────────────────────────────────────────────────────────────────────
// Определение
// ─────────────────────────────────────────────────────────────────────────────

/// Отчёт 15. Права и модуля у определения нет: отчёт виден каждому с
/// `finance.view`, а чего не хватает (склад, ставки) — говорят ячейки и
/// шапка. Скрыть отчёт целиком из-за ставок значило бы спрятать и выручку,
/// и расходники, которые человеку видеть можно.
final ReportDefinition kReportServiceKpi = ReportDefinition(
  id: 'service_kpi',
  number: 15,
  title: 'Прибыльность услуг',
  description:
      'Вклад каждой услуги: чистая выручка минус расходники по нормам и '
      'процент врачам. Не прибыль — аренда и оклады не вычтены.',
  group: kReportGroupSlices,
  sections: kReportServices.sections,
  filtersOf: (ctx) => const <ReportFilter>[
    ReportFilter(
      key: 'view',
      label: 'Разрез',
      defaultValue: 'total',
      options: <ReportFilterOption>[
        ReportFilterOption('total', 'Итого по услуге'),
      ],
    ),
    ReportFilter(
      key: 'accrual',
      label: 'Начисление',
      options: <ReportFilterOption>[
        ReportFilterOption('sale', 'Прямые продажи'),
        ReportFilterOption('invoice', 'Счета в долг'),
      ],
    ),
  ],
  build: buildServiceKpi,
);

/// Разделы, из-за которых вклад периода не посчитать, при отборе
/// [accrual] — по тому же правилу, что строки отчёта ([_periodOf]):
///  * сбой платежей или счетов — при любом отборе ([accrualExact]), сбой
///    возвратов — тоже при любом (чистая выручка «—», как в отчёте 10);
///  * усечение — только разделов отбора, а возвратов — кроме «Счетов в
///    долг» (при нём возвратов в строках нет).
///
/// ЗАЧЕМ ОДНО ПРАВИЛО. Графики считали неполными все три раздела при любом
/// отборе: при «Счетах в долг» и усечённых возвратах таблица, главная
/// цифра и Excel показывали точный вклад, а мост и рейтинг заменялись
/// сообщением «Вклад не посчитан … поэтому в таблице «—»» — экран спорил
/// сам с собой.
({List<String> failed, List<String> partial}) kpiSectionGaps(
  LedgerCompleteness c,
  String? accrual,
) => (
  failed: <String>[
    for (final s in const <String>[kSecPayments, kSecInvoices, kSecRefunds])
      if (c.isFailed(s)) s,
  ],
  partial: <String>[
    for (final s in const <String>[kSecPayments, kSecInvoices])
      if (accrualSectionsOf(accrual).contains(s) && c.isPartial(s)) s,
    if (accrual != 'invoice' && c.isPartial(kSecRefunds)) kSecRefunds,
  ],
);

/// Подписи разделов для слов: «Платежи», «Возвраты».
String kpiSectionNames(Iterable<String> sections) =>
    sections.map((s) => '«${kLedgerSectionLabels[s] ?? s}»').join(', ');

/// Значение ячейки из величины вклада: точное — числом, граница —
/// [ReportBound], неизвестное — словом ([ReportUnknown]) или `null` («—»).
Object? kpiCellOf(KpiValue v) {
  final x = v.value;
  if (x == null) return v.word == null ? null : ReportUnknown(v.word!);
  return switch (v.precision) {
    KpiPrecision.exact => x,
    KpiPrecision.atLeast => ReportBound.atLeast(x, reason: v.word),
    KpiPrecision.atMost => ReportBound.atMost(x, reason: v.word),
  };
}

/// Расчёт одного периода: строки отчёта 10 и вклад каждой услуги.
class _Period {
  _Period(
    this.base,
    this.byId, {
    required this.qtyExact,
    required this.linesExact,
    required this.netExact,
  });

  final ReportData base;
  final Map<String, ServiceContribution> byId;

  /// Начисления (а с ними «Оказано») прочитаны полностью.
  final bool qtyExact;

  /// И возвраты тоже — строки для процента полны.
  final bool linesExact;

  /// Чистая выручка строки без операций известна — правилом отчёта 10.
  ///
  /// Не то же, что [linesExact]: при «Счетах в долг» возвратов в строках
  /// нет, и процент от них не зависит, но отчёт 10 при упавших «Возвратах»
  /// ставит «—» в «За вычетом возвратов» у ВСЕХ строк. Раньше услуга
  /// прошлого периода получала здесь 0 по [linesExact]: отчёт 10 печатал
  /// итог «—», а отчёт 15 — «не менее 0», хотя база у них одна.
  final bool netExact;

  /// Вклад услуги, которой в периоде нет ни одной строки: при полных
  /// данных — точный ноль (нечего ни продавать, ни возвращать), иначе —
  /// неизвестно.
  ServiceContribution absent(String id, ServiceKpiSources s) =>
      serviceContributionOf(
        serviceId: id,
        qty: qtyExact ? 0 : null,
        net: netExact ? 0 : null,
        lines: ServiceLines(),
        linesComplete: linesExact,
        sources: s,
      );
}

_Period _periodOf(
  ReportContext ctx,
  String? accrual,
  ServiceKpiSources sources,
) {
  final base = buildServicesSlice(ctx, <String, String?>{
    'view': 'total',
    'accrual': accrual,
  });
  final c = ctx.completeness;
  final qtyExact = accrualExact(c, accrual);
  // Возвраты — в строках, кроме отбора «Счета в долг» (как у отчёта 10).
  final linesExact =
      qtyExact &&
      (accrual == 'invoice' ||
          (!c.isFailed(kSecRefunds) && !c.isPartial(kSecRefunds)));
  // Как у отчёта 10 (`_buildSlice`): упавшие возвраты — «—» при любом
  // отборе, усечённые — кроме «Счетов в долг».
  final netExact =
      qtyExact &&
      !c.isFailed(kSecRefunds) &&
      (accrual == 'invoice' || !c.isPartial(kSecRefunds));
  final lines = serviceLinesOf(ctx.ledger.operations, accrual: accrual);
  final byId = <String, ServiceContribution>{};
  for (final r in base.rows) {
    if (isResidualServiceRow(r.id)) continue;
    // Строка, у которой в периоде только погашенное (отменённый счёт), —
    // не оказанная услуга. Разрез отчёта 10 её держит (с нулями), и раньше
    // отчёт 15 считал её услугой этого периода: точный вклад 0, группа
    // «C», полоса 0 в рейтинге и строка в Excel — из одной отменённой
    // записи. Погашенное выбывает из расчётов, графиков и выгрузки.
    if (_onlyVoided(r)) continue;
    final q = r[kKpiColQty];
    final n = r[kKpiColNet];
    byId[r.id] = serviceContributionOf(
      serviceId: r.id,
      qty: qtyExact && q is num ? q.toInt() : null,
      net: n is num ? n : null,
      lines: lines[r.id] ?? ServiceLines(),
      linesComplete: linesExact,
      sources: sources,
    );
  }
  return _Period(
    base,
    byId,
    qtyExact: qtyExact,
    linesExact: linesExact,
    netExact: netExact,
  );
}

/// Все операции строки разреза погашены.
bool _onlyVoided(ReportRow r) {
  final ops = r.drill?.call().operations;
  return ops != null && ops.isNotEmpty && ops.every((o) => o.voided);
}

/// Строит отчёт 15.
ReportData buildServiceKpi(ReportContext ctx, Map<String, String?> f) {
  final accrual = f['accrual'];
  final sources = ctx.serviceKpi ?? ServiceKpiSources.notLoaded;
  final cur = _periodOf(ctx, accrual, sources);
  final base = cur.base;
  if (base.isUnavailable) return base;

  // ── Прошлый период — тем же расчётом, с ТЕКУЩИМИ нормами, ценами и
  // ставками (других в системе нет). Строки — по service_id.
  final p = ctx.previous;
  final withDiff = !p.isOff;
  final prevCtx = p.ctx;
  final prev =
      withDiff && p.state == ReportPreviousState.ready && prevCtx != null
      ? _periodOf(prevCtx, accrual, sources)
      : null;
  num? diffOf(String id, ServiceContribution c) {
    if (prev == null || !c.contribution.isExact) return null;
    final pc = prev.byId[id] ?? prev.absent(id, sources);
    if (!pc.contribution.isExact) return null;
    return kpiRound2(c.contribution.value! - pc.contribution.value!);
  }

  // ── Частичные возвраты без разбивки. Возврат уменьшает выручку (а с ней
  // и вклад) какой-то услуги, но какой — в документе не сказано, и делить
  // его пропорционально — догадка. Строка остатка вклада не несёт, поэтому
  // раньше итог вклада печатался точным: «Итого» вклада больше «Итого»
  // чистой выручки, главная цифра, маржинальность и Excel («данные
  // полные») — завышенные, как точные. Возврат может только уменьшить вклад
  // (процент возвращается не больше суммы) — итог «не более».
  num refundsCut = 0;
  for (final r in base.rows) {
    if (r.id != kUnallocatedRefundKey || _onlyVoided(r)) continue;
    final n = reportNumericOf(r[kKpiColNet]);
    if (n != null && n < 0) refundsCut -= n;
  }

  // ── Группа ABC — только среди услуг с ТОЧНЫМ вкладом (ТЗ). Когда у
  // части услуг вклад не точен, подпись говорит, среди кого считали:
  // «A — основные 80 %» обещало долю ВСЕГО вклада, и услуга на 0,2 % от
  // крупной «не более» получала «A» — в таблице и в Excel, где пояснения
  // рядом нет.
  //
  // И только среди ОКАЗАННЫХ в периоде: у строки «только возврат прошлой
  // продажи» вклад точен, но это отмена другого периода — рейтинг и
  // «Убыточных услуг» её не считают, а группа ABC давала ей «C».
  final provided = <String, ServiceContribution>{
    for (final e in cur.byId.entries)
      if (!e.value.isRefundOnly) e.key: e.value,
  };
  final exact = <String, num>{
    for (final e in provided.entries)
      if (e.value.contribution.isExact) e.key: e.value.contribution.value!,
  };
  // Возвраты без разбивки уменьшают вклад какой-то услуги: доли от вклада
  // строк — не доли настоящего вклада. Раньше «A — основные 80 %» стояло
  // точным при «не более» у итога — в таблице и в Excel.
  final amongExact = exact.length < provided.length || refundsCut > 0;
  final abc = exact.isEmpty
      ? const <String, ReportText>{}
      : <String, ReportText>{
          for (final e in abcClasses(exact).entries)
            e.key: amongExact ? _abcAmongExact[e.value.key]! : e.value,
        };

  String nameOf(String id, Object? receipt) =>
      sources.serviceNames[id] ?? (receipt?.toString() ?? id);

  final services = <ReportRow>[];
  final residual = <ReportRow>[];
  for (final r in base.rows) {
    if (isResidualServiceRow(r.id)) {
      // Остаток, у которого в периоде только погашенное (отменённый счёт со
      // строкой без прайса), — не начисление. Раньше он шёл строкой
      // «Не разложено по прайсу · выручка 0»: таблица не пустела, и вместо
      // «За период начислений по услугам нет» сводка и выгрузка печатали
      // «Вклад всех услуг 0 сом» — из одной отменённой записи.
      if (_onlyVoided(r)) continue;
      residual.add(
        ReportRow(
          id: r.id,
          values: <String, Object?>{
            kKpiColName: r[kKpiColName],
            kKpiColQty: r[kKpiColQty],
            kKpiColNet: r[kKpiColNet],
            if (r.applies(kKpiColAvg)) kKpiColAvg: r[kKpiColAvg],
          },
          drill: r.drill,
          details: r.details,
          marks: <String>[...r.marks, kKpiMarkResidual],
          search: r.search,
        ),
      );
      continue;
    }
    // Нет в расчёте — в периоде только погашенное ([_onlyVoided]).
    final c = cur.byId[r.id];
    if (c == null) continue;
    final receipt = r[kKpiColName];
    final name = nameOf(r.id, receipt);
    services.add(
      ReportRow(
        id: r.id,
        values: <String, Object?>{
          kKpiColName: name,
          kKpiColQty: r[kKpiColQty],
          kKpiColNet: r[kKpiColNet],
          kKpiColAvg: r[kKpiColAvg],
          ..._kpiValues(c),
          if (withDiff) kKpiColDiff: diffOf(r.id, c),
          kKpiColAbc: abc[r.id],
        },
        drill: r.drill,
        details: r.details,
        marks: <String>[...r.marks, ...serviceContributionMarks(c)],
        // Поиск находит услугу и по названию из чека: после переименования
        // в прайсе бухгалтер мог запомнить старое.
        search: <String>[
          if (receipt != null && '$receipt' != name) '$receipt',
          r.search,
        ].where((s) => s.isNotEmpty).join(' '),
      ),
    );
  }

  // ── Услуги, которые в прошлом периоде оказывали, а в этом нет: строкой
  // с нулём, иначе «Вклад падает сильнее всего» молчал бы о самом сильном
  // падении. Только при полных начислениях этого периода: при неполных
  // отсутствие строк — не «не оказывали».
  if (prev != null && cur.qtyExact) {
    // По показанным строкам: услуга, у которой в этом периоде только
    // отменённый счёт, — «не оказывалась», а не пропажа из таблицы.
    final seen = <String>{
      for (final r in services) r.id,
      for (final r in residual) r.id,
    };
    for (final r in prev.base.rows) {
      if (seen.contains(r.id) || isResidualServiceRow(r.id)) continue;
      final pq = r[kKpiColQty];
      final pa = r['accrued'];
      if ((pq is! num || pq == 0) && (pa is! num || pa == 0)) continue;
      final c = cur.absent(r.id, sources);
      final name = nameOf(r.id, r[kKpiColName]);
      final pc = prev.byId[r.id];
      final label = p.label.isNotEmpty
          ? p.label
          : previousMarkerLabel(prevCtx!.range, ctx.range);
      services.add(
        ReportRow(
          id: r.id,
          // Расходников и процента у неоказанной услуги нет — ячейки
          // неприменимы (как «на услугу», маржинальность и группа), а не
          // «точный 0». Раньше этот 0 входил в итог колонки: у клиники без
          // норм все расходники «нет норм», и итог был бы «—», но ноль
          // ушедшей услуги превращал его в «не менее 0» — в таблице, в
          // мосте и в закреплённом итоге телефона. Вклад (0 или «—») и его
          // изменение остаются: по ним работает «Вклад падает сильнее
          // всего».
          values: <String, Object?>{
            kKpiColName: name,
            kKpiColQty: 0,
            kKpiColNet: c.net,
            kKpiColContribution: kpiCellOf(c.contribution),
            kKpiColDiff: diffOf(r.id, c),
          },
          marks: const <String>[kKpiMarkGone],
          search: name,
          details: () => <(String, String)>[
            ('Услуга', name),
            ('В этом периоде', 'не оказывалась'),
            ('Прошлый период', label),
            if (pq is num) ('Оказано тогда', reportNumber(pq)),
            if (pc != null && pc.contribution.isKnown)
              (
                'Вклад тогда',
                '${pc.contribution.isAtMost ? '$kReportAtMost ' : ''}'
                    '${reportMoney(pc.contribution.value!)} сом',
              ),
          ],
        ),
      );
    }
  }

  // Порядок по умолчанию — «Больше всего вклада»: тот же ключ, что у
  // названного порядка; неизвестный вклад — в конце, остатки — после услуг.
  final ordered =
      <(int, ReportRow)>[
        for (var i = 0; i < services.length; i++) (i, services[i]),
      ]..sort((a, b) {
        final x = compareReportValues(
          a.$2[kKpiColContribution],
          b.$2[kKpiColContribution],
          ascending: false,
        );
        return x != 0 ? x : a.$1.compareTo(b.$1);
      });
  final rows = <ReportRow>[for (final e in ordered) e.$2, ...residual];
  final columns = serviceKpiColumns(withDiff: withDiff);

  final upperColumns = refundsCut > 0
      ? const <String, String>{kKpiColContribution: kKpiUpperRefunds}
      : const <String, String>{};
  // Итог — тем же движком, что «Итого» таблицы: сводка и предупреждение не
  // могут разойтись с ним.
  final totals = totalsOf(rows, columns, upperColumns: upperColumns);
  final summary = _summary(
    cur,
    rows,
    totals,
    sources,
    refundsCut: refundsCut > 0,
  );

  return ReportData(
    columns: columns,
    rows: rows,
    warnings: <String>[
      ...sectionWarnings(ctx.completeness, kReportServiceKpi.sections),
      ...ledgerNotes(ctx.ledger),
      ..._baseWarnings(cur),
      ..._sourceWarnings(sources),
      ..._rowWarnings(cur.byId.values),
      if (refundsCut > 0) _refundsWarning(refundsCut, totals, summary),
      ...?_previousWarning(
        p.state,
        withDiff,
        previous: prevCtx?.completeness,
        accrual: accrual,
      ),
    ],
    failedSections: base.failedSections,
    partialColumns: <String>{
      if (base.partialColumns.contains(kKpiColQty)) kKpiColQty,
    },
    upperColumns: upperColumns,
    summary: summary,
    notes: <String>[
      kKpiNoteNotProfit,
      'Вклад не складывается с «Итогом» кассы и «Финансовым результатом»: '
          'закупка расходников и выплаченный процент там уже есть в кассовых '
          'расходах — сложение дало бы двойной счёт.',
      'Чистая выручка — та же, что «За вычетом возвратов» в отчёте 10: '
          'начислено по строкам чеков (по дню оплаты) и счетов (по дню '
          'счёта) после скидок минус возвраты по дню возврата. Возврат '
          'относится к услуге, только когда вернули весь чек; частичные — '
          'строкой «Возвраты без разбивки».',
      'Расходники — нормативная себестоимость: норма расхода × ТЕКУЩАЯ '
          'средняя цена склада (по остаткам партий с ценой) × оказано. Это '
          'не цена на день продажи: товар, которого не осталось на складе, — '
          '«цены нет»; правка нормы меняет и прошлые периоды.',
      kKpiNoteOneRate,
      'Ставка — ТЕКУЩАЯ из профиля сотрудника. Процент здесь считается от '
          'начисленного (включая счета в долг), а в «Выработке» — от '
          'полученного, поэтому суммы расходятся; выплаченное смотрите там.',
      '«Не более» у вклада — у части позиций нормы нет цены или у части '
          'строк не указан врач или ставка: настоящий вклад такой или '
          'меньше. Убыточной услуга называется только при точном вкладе.',
      'Группа ABC по вкладу — только среди оказанных в периоде услуг с '
          'точным вкладом: A — первые 80 % их суммарного вклада, B — '
          'следующие 15 %, C — остальное.',
      'Остатки («Не разложено по прайсу», «Возвраты без разбивки») — без '
          'вклада: у них нет ни услуги, ни норм. Их чистая выручка входит в '
          '«Итого», вклад — нет. Частичный возврат при этом уменьшает вклад '
          'какой-то услуги, поэтому при «Возвратах без разбивки» итог вклада '
          '— «не более», «Убыточных услуг» — «не менее», а группы ABC и '
          'лучшая услуга — по вкладу строк, без этих возвратов.',
      // Без скобок вокруг подписи: в ней свои («прошлый месяц (ноябрь
      // 2026)»), и выходило «к прошлому периоду (прошлый месяц (ноябрь
      // 2026))» — на экране и в PDF.
      if (withDiff)
        'Изменение вклада — к прошлому периоду: '
            '${p.label.isEmpty ? 'прошлый период' : p.label}. Считается, только '
            'когда вклад точен в обоих периодах; нормы, цены и ставки для '
            'обоих — текущие. Строки сопоставляются по услуге прайса, а не по '
            'названию в чеке.'
      else
        'Изменение вклада к прошлому периоду — при включённом «Сравнивать с '
            'прошлым периодом» над отчётами.',
      ..._catalogNotes(sources.catalog),
    ],
    sortPresets: <ReportSortPreset>[
      kKpiSortTop,
      kKpiSortBottom,
      if (withDiff) ...<ReportSortPreset>[kKpiSortGrowing, kKpiSortFalling],
    ],
    emptyText: 'За период начислений по услугам нет',
  );
}

Map<String, Object?> _kpiValues(ServiceContribution c) => <String, Object?>{
  kKpiColMaterials: kpiCellOf(c.materials.value),
  kKpiColPercent: kpiCellOf(c.percent.value),
  kKpiColContribution: kpiCellOf(c.contribution),
  kKpiColPerUnit: kpiCellOf(c.perUnit),
  kKpiColMargin: c.marginPercent,
};

// ─────────────────────────────────────────────────────────────────────────────
// Цифры над таблицей
// ─────────────────────────────────────────────────────────────────────────────

/// Подпись цифры «Вклад всех услуг».
const String kKpiFigureTotal = 'Вклад всех услуг';
const String kKpiFigureMargin = 'Маржинальность';
const String kKpiFigureLosses = 'Убыточных услуг';
const String kKpiFigureCoverage = 'Покрыто нормами';

/// [t] — итог строк [rows] ([totalsOf]); [refundsCut] — в периоде есть
/// частичные возвраты без разбивки по услугам.
List<ReportFigure> _summary(
  _Period cur,
  List<ReportRow> rows,
  ReportTotals t,
  ServiceKpiSources sources, {
  required bool refundsCut,
}) {
  // Итог вклада — тем же движком, что «Итого» таблицы: цифра над таблицей
  // и строка итога не могут разойтись (и граница от частичных возвратов —
  // та же).
  final total = t[kKpiColContribution];
  final upper = t.isUpper(kKpiColContribution);
  final services = <ReportRow>[
    for (final r in rows)
      if (!isResidualServiceRow(r.id)) r,
  ];
  num? netServices = 0;
  for (final r in services) {
    final n = r[kKpiColNet];
    if (n is! num) {
      netServices = null;
      break;
    }
    netServices = netServices! + n;
  }
  final exactAll = total != null && !upper;
  // Убыточность — среди оказанных: строка «только возврат прошлой
  // продажи» убыточной не бывает ([ServiceContribution.isLoss]) и о
  // точности вклада оказанных услуг не говорит.
  final contributions = <ServiceContribution>[
    for (final c in cur.byId.values)
      if (!c.isRefundOnly) c,
  ];
  final anyExact = contributions.any((c) => c.contribution.isExact);
  final allExact = contributions.every((c) => c.contribution.isExact);
  final losses = contributions.where((c) => c.isLoss).length;

  // Покрытие нормами — доля НАЧИСЛЕННОГО (оно не бывает отрицательным) у
  // услуг, у которых нормы заведены, среди всего начисленного периода,
  // включая «Не разложено по прайсу» (у него норм не бывает).
  //
  // Есть ли у услуги нормы — по самим нормам, а не по расчёту расходников:
  // тот при неудачной загрузке ЦЕН возвращается раньше, чем прочтёт нормы,
  // и покрытие при загруженных нормах печаталось точным 0 % — на плитке, в
  // сводке и в листе «Параметры» Excel. Цены нужны расходникам, покрытию —
  // нет.
  num? coverage;
  if (kpiSourceUsable(sources.norms) && cur.qtyExact) {
    final normed = <String>{for (final m in sources.materials) m.serviceId};
    num all = 0, covered = 0;
    var known = true;
    for (final r in cur.base.rows) {
      final a = r['accrued'];
      if (a is! num) {
        known = false;
        break;
      }
      all += a;
      if (normed.contains(r.id)) covered += a;
    }
    if (known && all > 0) coverage = kpiRound1(covered / all * 100);
  }

  return <ReportFigure>[
    ReportFigure(
      kKpiFigureTotal,
      total,
      hint: 'не прибыль: аренда и оклады не вычтены',
      atMost: upper && total != null,
    ),
    ReportFigure(
      kKpiFigureMargin,
      exactAll && netServices != null && netServices > 0
          ? kpiRound1(total / netServices * 100)
          : null,
      type: ReportValueType.percent,
      hint: 'вклад всех услуг к их чистой выручке',
    ),
    ReportFigure(
      kKpiFigureLosses,
      anyExact ? losses : null,
      type: ReportValueType.number,
      hint: 'только с полной себестоимостью и точным процентом',
      // Возврат без разбивки может только уменьшить вклад — и сделать
      // убыточной услугу, у которой вклад строки выше нуля. Раньше число
      // оставалось точным: «Убыточных услуг: 0» на плитке, в Excel и PDF
      // при Фиброскане 1 000 и возврате 900 — убыточном наверняка.
      partial: anyExact && (!allExact || refundsCut),
    ),
    ReportFigure(
      kKpiFigureCoverage,
      coverage,
      type: ReportValueType.percent,
      hint: 'доля начисленного по услугам с нормами расхода',
      // Нормы прочитаны не все — у части услуг они могли быть среди
      // непрочитанных: покрыто «не менее».
      partial: coverage != null && sources.norms == KpiSourceState.truncated,
    ),
  ];
}

// ─────────────────────────────────────────────────────────────────────────────
// Неполнота словами
// ─────────────────────────────────────────────────────────────────────────────

/// Предупреждение о частичных возвратах без разбивки на [cut] сом.
///
/// «Не более» — только когда итог вклада и правда граница
/// ([ReportTotals.isUpper]). Раньше фраза стояла при любом итоге: у клиники,
/// где у части услуг нет норм, итог вклада «—», сводка «не посчитано», а
/// строкой выше — «Вклад всех услуг — «не более»»: шапка спорила с цифрой,
/// и читатель искал число, которого нет.
///
/// То же — о «Убыточных услуг»: «не менее» только при посчитанном числе.
String _refundsWarning(
  num cut,
  ReportTotals totals,
  List<ReportFigure> summary,
) {
  final losses = summary.firstWhere((f) => f.label == kKpiFigureLosses);
  final bounds = <String>[
    totals.isUpper(kKpiColContribution)
        ? 'Вклад всех услуг — «не более», маржинальность не считается'
        : 'Вклад всех услуг не посчитан, а посчитанный был бы «не более»',
    if (losses.value != null) 'убыточных услуг — «не менее»',
    'вклад в строках услуг, группы ABC и «Лучшая услуга» — без этих '
        'возвратов.',
  ];
  return 'Частичные возвраты на ${reportMoney(cut)} сом не разложены по '
      'услугам («Возвраты без разбивки»): они уменьшают выручку и вклад '
      'какой-то услуги, но какой — в документе не сказано. '
      '${bounds.join('; ')}';
}

List<String> _baseWarnings(_Period cur) => <String>[
  if (!cur.qtyExact)
    'Начисления периода прочитаны не все или не загрузились — расходники, '
        'процент врачам и вклад — «—», а не число: по части операций они '
        'могли бы оказаться и больше, и меньше.'
  else if (!cur.linesExact)
    'Возвраты периода прочитаны не все или не загрузились — процент врачам '
        'и вклад — «—», а не число.',
];

List<String> _sourceWarnings(ServiceKpiSources s) {
  if (s.norms == KpiSourceState.notLoaded &&
      s.rates == KpiSourceState.notLoaded) {
    return const <String>[
      'Нормы расхода, цены склада и ставки врачей не загружались — '
          'расходники, процент врачам и вклад не посчитаны («—»). Это НЕ ноль.',
    ];
  }
  if (s.norms == KpiSourceState.allClinics) {
    return const <String>[
      'Режим «Все клиники»: вклад считается по одной клинике — нормы '
          'расхода, цены склада и ставки у каждой клиники свои. Выберите '
          'клинику, чтобы увидеть расходники, процент и вклад.',
    ];
  }
  // Что из затрат видно — по состояниям источников, а не готовой фразой.
  // Раньше хвосты были постоянными: без права на склад И на ставки шапка
  // говорила разом «процент врачам виден» и «расходники видны», а в таблице
  // стояли «нет доступа» и «скрыто правами».
  final materialsHidden =
      !kpiSourceUsable(s.norms) ||
      !kpiSourceUsable(s.prices) ||
      s.prices == KpiSourceState.truncated;
  final percentHidden = !kpiSourceUsable(s.rates);
  const onlyNet = 'видна только чистая выручка';
  final visibleButMaterials = percentHidden
      ? onlyNet
      : 'чистая выручка и процент врачам видны';
  final visibleButPercent = materialsHidden
      ? onlyNet
      : 'чистая выручка и расходники видны';
  final out = <String>[];
  if (s.norms == KpiSourceState.denied || s.prices == KpiSourceState.denied) {
    out.add(
      'Расходники скрыты правами: нужно право «Склад: просмотр». Вклад — «—» '
      'по всем услугам; $visibleButMaterials.',
    );
  } else if (s.norms == KpiSourceState.moduleOff ||
      s.prices == KpiSourceState.moduleOff) {
    out.add(
      'У клиники выключен модуль «Нормы расхода и себестоимость» (или «Склад», '
      'на котором он работает): расходники не считаются, вклад — «—» по всем '
      'услугам.',
    );
  } else {
    if (s.norms == KpiSourceState.failed) {
      out.add(
        'Нормы расхода не загрузились — расходники и вклад не посчитаны. Это '
        'НЕ ноль.',
      );
    }
    if (s.prices == KpiSourceState.failed) {
      out.add(
        'Цены склада не загрузились — расходники и вклад не посчитаны. Это НЕ '
        'ноль.',
      );
    }
    if (s.norms == KpiSourceState.truncated) {
      out.add(
        'Норм расхода больше $kPeriodScanCeiling — прочитаны не все: '
        'расходники — «не менее», вклад — «не более».',
      );
    }
    if (s.prices == KpiSourceState.truncated) {
      out.add(
        'Партий склада больше $kPeriodScanCeiling — средние цены по части '
        'партий не посчитать: расходники и вклад — «—».',
      );
    }
  }
  switch (s.rates) {
    case KpiSourceState.denied:
      out.add(
        'Процент врачам скрыт правами: ставки видны с правом «Выработка: '
        'начисление и выплата процента» или «Дашборд: просмотр». Вклад — «—» '
        'по всем услугам; $visibleButPercent.',
      );
    case KpiSourceState.failed:
      out.add(
        'Ставки врачей не загрузились — процент врачам и вклад не посчитаны. '
        'Это НЕ ноль.',
      );
    case KpiSourceState.truncated:
      out.add(
        'Сотрудников больше $kPeriodScanCeiling — прочитаны не все: у кого '
        'профиль не прочитан, ставка неизвестна, и вклад его услуг — «не '
        'более».',
      );
    case KpiSourceState.notLoaded:
      out.add(
        'Ставки врачей не загружались — процент врачам и вклад не посчитаны.',
      );
    case KpiSourceState.moduleOff ||
        KpiSourceState.allClinics ||
        KpiSourceState.loaded:
      break;
  }
  return out;
}

String _servicesWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'услуги';
  return 'услуг';
}

String _rowsWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11 ? 'строки' : 'строк';
}

/// Неполнота по услугам — сводкой в шапку: сколько услуг без норм, без цен,
/// сколько строк без врача, у кого ставка не задана.
List<String> _rowWarnings(Iterable<ServiceContribution> all) {
  var noNorms = 0, noPrices = 0, unpriced = 0, noDoctor = 0, refunds = 0;
  final noRate = <String>{};
  final noProfile = <String>{};
  for (final c in all) {
    final m = c.materials;
    if (m.value.word == kKpiWordNoNorms) noNorms++;
    if (m.value.word == kKpiWordNoPrices) noPrices++;
    if (m.value.isAtLeast && m.unpricedLines > 0) unpriced++;
    noDoctor += c.percent.linesWithoutDoctor;
    noRate.addAll(c.percent.withoutRate);
    noProfile.addAll(c.percent.withoutProfile);
    if (c.percent.refundLinesUnknown > 0) refunds++;
  }
  return <String>[
    if (noNorms > 0)
      'Вклад не посчитан у $noNorms ${_servicesWord(noNorms)}: нет норм '
          'расхода. Нормы заводятся в «Направления и услуги».',
    if (noPrices > 0)
      'У $noPrices ${_servicesWord(noPrices)} ни у одной позиции нормы нет '
          'цены на складе — расходники «нет цен» (не 0), вклад не посчитан. '
          'Оприходуйте партии с ценой.',
    if (unpriced > 0)
      'У $unpriced ${_servicesWord(unpriced)} у части позиций нормы нет цены '
          'на складе — расходники «не менее», вклад «не более».',
    if (noDoctor > 0)
      'У $noDoctor ${_rowsWord(noDoctor)} чеков не указан врач — процент по '
          'ним не вычтен, вклад этих услуг «не более».',
    if (noRate.isNotEmpty)
      'Ставка не задана: ${(noRate.toList()..sort()).join(', ')} — процент '
          'по их строкам не вычтен, вклад «не более». Ставка 0 означает '
          'оклад, пустая — «не решили».',
    if (noProfile.isNotEmpty)
      'Нет профиля сотрудника: ${(noProfile.toList()..sort()).join(', ')} — '
          'ставка неизвестна, вклад их услуг «не более».',
    if (refunds > 0)
      'У $refunds ${_servicesWord(refunds)} возвращена строка без врача или '
          'ставки, а её продажи в периоде нет — процент и вклад не '
          'посчитаны.',
  ];
}

List<String>? _previousWarning(
  ReportPreviousState s,
  bool withDiff, {
  LedgerCompleteness? previous,
  String? accrual,
}) {
  if (!withDiff) return null;
  // Прошлый период загружен, но прочитан не весь: изменение вклада у всех
  // строк «—» (и в Excel), а оба порядка «Вклад растёт / падает» — без
  // чисел. Раньше об этом молчали; отчёт 10 в том же случае говорит
  // «прошлый период прочитан не весь (…)».
  if (s == ReportPreviousState.ready && previous != null) {
    final g = kpiSectionGaps(previous, accrual);
    final names = kpiSectionNames(<String>[...g.failed, ...g.partial]);
    if (names.isNotEmpty) {
      return <String>[
        'Изменение вклада — «—»: прошлый период прочитан не весь ($names). '
            'Сравнение с неполным вкладом показало бы рост или падение, '
            'которых может не быть.',
      ];
    }
  }
  return switch (s) {
    ReportPreviousState.loading => const <String>[
      'Изменение вклада — «—»: прошлый период ещё загружается.',
    ],
    ReportPreviousState.failed => const <String>[
      'Изменение вклада не посчитано («—»): прошлый период не загрузился. Это НЕ ноль '
          'и не «без изменений».',
    ],
    ReportPreviousState.off || ReportPreviousState.ready => null,
  };
}

List<String> _catalogNotes(KpiSourceState s) => switch (s) {
  KpiSourceState.denied => const <String>[
    'Названия услуг — из чеков: прайс этому пользователю не открыт.',
  ],
  KpiSourceState.failed => const <String>[
    'Прайс не загрузился — названия услуг из чеков.',
  ],
  KpiSourceState.truncated => const <String>[
    'Прайс прочитан не весь — часть названий услуг из чеков.',
  ],
  KpiSourceState.notLoaded => const <String>[
    'Названия услуг — из чеков: прайс не загружался.',
  ],
  KpiSourceState.allClinics => const <String>[
    'Названия услуг — из чеков: в режиме «Все клиники» прайс не читается.',
  ],
  KpiSourceState.loaded || KpiSourceState.moduleOff => const <String>[
    'Название услуги — текущее из прайса; услуги нет в прайсе — название из '
        'чека.',
  ],
};
