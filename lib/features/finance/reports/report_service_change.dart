import '../../../core/utils/date_range.dart';
import '../domain/finance_ledger.dart'
    show
        LedgerCompleteness,
        kLedgerSectionLabels,
        kSecInvoices,
        kSecPayments,
        kSecRefunds,
        kUnallocatedRefundKey;
import 'report_context.dart';
import 'report_delta.dart';
import 'report_engine.dart';

/// Отчёт 10 «По услугам», ТЗ «KPI по услугам» этап 1: изменение каждой
/// услуги к прошлому периоду — колонками таблицы.
///
/// ЗАЧЕМ. Владелица спросила, «какие услуги сколько приносят». Отчёт 10
/// отвечал «сколько» за период, но не «больше или меньше, чем было»: чтобы
/// увидеть падающую услугу, нужно было открыть два периода и сверять строки
/// глазами — по названию, которое после переименования в прайсе у одной и
/// той же услуги в двух периодах разное.
///
/// Как устроено:
///  * прошлый период строится ТЕМ ЖЕ определением с теми же отборами
///    (`_buildSlice` над `ReportContext.previous`), а здесь только
///    сопоставляются строки — по id строки, то есть по `service_id`, НИКОГДА
///    по названию;
///  * изменение — правилом [reportDelta]: неизвестное или неполное с любой
///    стороны — «—», а не число от нижней границы;
///  * чтений Firestore не прибавляется: прошлый период уже загружен для
///    сравнения на «Обзоре» и в «Доходах».
///
/// Чистый Dart — проверяется `test/kpi_stage1_test.dart`.

// ─────────────────────────────────────────────────────────────────────────────
// Колонки и пометки
// ─────────────────────────────────────────────────────────────────────────────

/// Изменение «Начислено» к прошлому периоду, сом (со знаком).
const String kChangeAccruedDiff = 'accruedDiff';

/// Изменение «Начислено» к прошлому периоду, % — или [kChangeNew].
const String kChangeAccruedPct = 'accruedPct';

/// Изменение числа оказанных услуг, штук (со знаком).
const String kChangeQtyDiff = 'qtyDiff';

/// Изменение числа оказанных услуг, % — или [kChangeNew].
const String kChangeQtyPct = 'qtyPct';

/// Ключи всех колонок изменения.
const List<String> kServiceChangeKeys = <String>[
  kChangeAccruedDiff,
  kChangeAccruedPct,
  kChangeQtyDiff,
  kChangeQtyPct,
];

/// Значение колонки процента, когда в прошлом периоде был ноль: рост «с
/// нуля» в процентах — бесконечность, а «+∞ %» или «—» (неизвестно) были бы
/// неправдой о том, что известно точно.
const String kChangeNew = 'новая';

/// Пометка строки услуги, которой в прошлом периоде не было.
const String kMarkNewService =
    'новая — в прошлом периоде начислений по услуге не было';

/// Пометка строки услуги, по которой в этом периоде начислений нет, а в
/// прошлом были.
const String kMarkGoneService =
    'в этом периоде начислений нет — в прошлом были';

/// Пометка остатков («Не разложено по прайсу», «Возвраты без разбивки»).
const String kMarkResidualNoChange =
    'остаток, а не услуга прайса — изменение к прошлому периоду не считается';

/// Колонки изменения. Не суммируются: «Итого» изменений по услугам без
/// остатков не равнялось бы изменению «Итого» начисленного, и рядом с
/// плиткой «Начислено» такая цифра читалась бы как ошибка. Проценты не
/// сортируются: в колонке рядом с числами стоит «новая», а сравнение
/// числа со словом дало бы случайный порядок, — для порядка есть
/// [kSortGrowing] и [kSortFalling] по сомам.
const List<ReportColumn> kServiceChangeColumns = <ReportColumn>[
  ReportColumn(
    kChangeAccruedDiff,
    'Изм. начисленного, сом',
    type: ReportValueType.money,
    signed: true,
  ),
  ReportColumn(
    kChangeAccruedPct,
    'Изм. начисленного, %',
    type: ReportValueType.percent,
    signed: true,
    sortable: false,
    width: 11,
  ),
  ReportColumn(
    kChangeQtyDiff,
    'Изм. числа услуг',
    type: ReportValueType.number,
    signed: true,
    width: 10,
  ),
  ReportColumn(
    kChangeQtyPct,
    'Изм. числа услуг, %',
    type: ReportValueType.percent,
    signed: true,
    sortable: false,
    width: 11,
  ),
];

/// «Растут сильнее всего» — по изменению начисленного в сомах, от большего
/// роста. Строки без изменения («—», остатки) — в конце.
const ReportSortPreset kSortGrowing = ReportSortPreset(
  'Растут сильнее всего',
  kChangeAccruedDiff,
);

/// «Падают сильнее всего» — самое сильное падение первым.
const ReportSortPreset kSortFalling = ReportSortPreset(
  'Падают сильнее всего',
  kChangeAccruedDiff,
  ascending: true,
);

// ─────────────────────────────────────────────────────────────────────────────
// Можно ли сравнивать
// ─────────────────────────────────────────────────────────────────────────────

/// Почему изменение посчитано или нет.
enum ServiceChangeStatus {
  /// Сравнение выключено — колонок изменения нет.
  off,

  /// Этот период прочитан не весь или не загрузился.
  currentInexact,

  /// Прошлый период ещё загружается.
  loading,

  /// Прошлый период не загрузился.
  failed,

  /// Прошлый период прочитан не весь или не загрузился раздел.
  previousInexact,

  /// Оба периода полные — изменение посчитано.
  ready,
}

/// Разделы, из которых складываются «Начислено» и «Услуг» при отборе
/// «Начисление» [accrual] (то же правило, что у неполноты строк отчёта).
Set<String> accrualSectionsOf(String? accrual) => switch (accrual) {
  'sale' => const <String>{kSecPayments},
  'invoice' => const <String>{kSecInvoices},
  _ => const <String>{kSecPayments, kSecInvoices},
};

/// Начисленное при отборе [accrual] прочитано полностью: ни сбоя, ни
/// усечения, ни нечитаемых документов.
///
/// Сбой — ЛЮБОГО из разделов начислений, при любом отборе: разрез
/// (`_buildSlice`, accF) гасит «Начислено» всех строк, если упали платежи
/// или счета, даже при «Прямых продажах». Раньше здесь смотрели только
/// разделы отбора, и при «Прямых продажах» с упавшими счетами услуги
/// показывали «—», а выбывшая услуга — уверенный 0 и «−100 %», новая —
/// «новая» рядом с «—» у соседей. Усечение же — только разделов отбора:
/// усечённые счета продажам не мешают, и разрез их так же не гасит.
bool accrualExact(LedgerCompleteness c, String? accrual) =>
    !c.isFailed(kSecPayments) &&
    !c.isFailed(kSecInvoices) &&
    accrualSectionsOf(accrual).every((s) => !c.isPartial(s));

/// Можно ли посчитать изменение к прошлому периоду при отборе [accrual].
ServiceChangeStatus serviceChangeStatus(ReportContext ctx, String? accrual) {
  final p = ctx.previous;
  if (p.isOff) return ServiceChangeStatus.off;
  if (!accrualExact(ctx.completeness, accrual)) {
    return ServiceChangeStatus.currentInexact;
  }
  switch (p.state) {
    case ReportPreviousState.off:
      return ServiceChangeStatus.off;
    case ReportPreviousState.loading:
      return ServiceChangeStatus.loading;
    case ReportPreviousState.failed:
      return ServiceChangeStatus.failed;
    case ReportPreviousState.ready:
      final pc = p.ctx;
      if (pc == null) return ServiceChangeStatus.loading;
      return accrualExact(pc.completeness, accrual)
          ? ServiceChangeStatus.ready
          : ServiceChangeStatus.previousInexact;
  }
}

/// Остаток разреза, а не услуга прайса: «Не разложено по прайсу»
/// (`~unlinked`) и «Возвраты без разбивки» (`~refunds`).
bool isResidualServiceRow(String id) =>
    id == '~unlinked' || id == kUnallocatedRefundKey;

/// Строка услуги, по которой в этом периоде начислений нет, а в прошлом
/// были (её добавляет [withServiceChange]).
bool isGoneServiceRow(ReportRow r) => r.marks.contains(kMarkGoneService);

// ─────────────────────────────────────────────────────────────────────────────
// Подписи
// ─────────────────────────────────────────────────────────────────────────────

String _dm(DateTime d, {bool year = false}) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}'
    '${year ? '.${d.year}' : ''}';

/// Подпись отметки прошлого периода в легенде: «Прошлый период
/// (21.11–30.11)». Год — только если без него даты двусмысленны (прошлый
/// период в другом году, чем текущий, или через Новый год): «01.01–31.12»
/// при сравнении 2026 года с 2025-м читалось бы как этот же год.
String previousMarkerLabel(DateRange previous, DateRange current) {
  final p = previous.normalized();
  final year =
      p.from.year != p.to.year || p.from.year != current.normalized().from.year;
  final a = _dm(p.from, year: year);
  final b = _dm(p.to, year: year);
  return 'Прошлый период (${a == b ? a : '$a–$b'})';
}

/// Значение прошлого периода из ячеек СТРОКИ ЭТОЙ таблицы: [valueKey]
/// минус изменение [diffKey]. `null` — изменение не посчитано («—») или
/// колонки нет: отметки на графике нет.
///
/// ЗАЧЕМ ИЗ ЯЧЕЕК. График строится только из того, что видно в таблице и
/// уходит в выгрузку; отметка, взятая из прошлого отчёта напрямую, могла бы
/// разойтись с колонкой изменения.
num? previousValueOf(ReportRow r, String valueKey, String diffKey) {
  final v = r[valueKey];
  final d = r[diffKey];
  if (v is! num || d is! num) return null;
  return _round2(v - d);
}

/// Изменение строки словами — под полосой графика: «+33,3 % к прошлому»,
/// «новая», «без изменений»; без процента (прошлое было нулём) —
/// «+3 200 к прошлому». `null` — изменение не посчитано.
String? changeNoteOf(ReportRow r, String pctKey, String diffKey) {
  final pct = r[pctKey];
  final diff = r[diffKey];
  if (pct == kChangeNew) return kChangeNew;
  if (diff is! num) return null;
  if (diff == 0) return 'без изменений к прошлому';
  if (pct is num) {
    final sign = pct > 0 ? '+' : (pct < 0 ? '−' : '');
    return '$sign${reportNumber(pct.abs())} % к прошлому';
  }
  return '${diff > 0 ? '+' : '−'}${reportNumber(diff.abs())} к прошлому';
}

/// Почему на графике нет отметок прошлого периода — словами; `null` —
/// сказать нечего (сравнение выключено или отметки есть).
String? serviceChangeChartNote(ServiceChangeStatus s) => switch (s) {
  ServiceChangeStatus.off || ServiceChangeStatus.ready => null,
  ServiceChangeStatus.loading =>
    'Прошлый период ещё загружается — отметки сравнения появятся.',
  ServiceChangeStatus.failed =>
    'Прошлый период не загрузился — отметок прошлого периода нет. Это не '
        '«без изменений».',
  ServiceChangeStatus.currentInexact || ServiceChangeStatus.previousInexact =>
    'Данные одного из периодов неполные — отметок прошлого периода нет: '
        'сравнение по части операций показало бы рост или падение, которых '
        'может не быть.',
};

// ─────────────────────────────────────────────────────────────────────────────
// Колонки изменения в отчёте
// ─────────────────────────────────────────────────────────────────────────────

const String _offNote =
    'Изменение к прошлому периоду по каждой услуге — при включённом '
    '«Сравнивать с прошлым периодом» над отчётами.';

const String _crossNote =
    'Изменение к прошлому периоду по услугам — в разрезе «Итого по услуге».';

/// Отчёт [current] (разрез «по услугам») с колонками изменения к прошлому
/// периоду.
///
/// [previous] — тот же отчёт за прошлый период с теми же отборами; нужен
/// только при [ServiceChangeStatus.ready] (иначе изменение «—», и строить
/// прошлый отчёт незачем).
///
/// Решения:
///  * сравнение выключено — колонок нет вовсе (как у «Доходов»: нет линии и
///    изменений в плитках), а в пояснении сказано, как включить. Колонка из
///    прочерков при выключенном сравнении читалась бы как «не посчиталось»;
///  * разрез «Услуга × врач» — без колонок: ТЗ просит изменение по услуге;
///  * сравнение включено, но посчитать нельзя (загружается, не загрузилось,
///    неполные данные любой стороны) — колонки есть, у услуг «—», в
///    предупреждении — почему. Колонки не прыгают, пока прошлый период
///    грузится;
///  * услуга, по которой начисления были в прошлом периоде, а в этом нет, —
///    СТРОКОЙ с нулём и пометкой. Остальные строки отчёта — только то, что
///    было в периоде, но без этой строки порядок «Падают сильнее всего»
///    молчал бы о самом сильном падении (до нуля), а сумма изменений по
///    услугам не сходилась бы с разностью начисленного. Добавляется только
///    при полных данных обеих сторон: при неполных отсутствие операций в
///    выборке — не «не было»;
///  * остатки — без изменения (ячейки неприменимы) и с пометкой почему.
ReportData withServiceChange(
  ReportData current, {
  required ReportContext ctx,
  required Map<String, String?> filters,
  ReportData? previous,
}) {
  if (current.isUnavailable) return current;
  final accrual = filters['accrual'];
  final status = serviceChangeStatus(ctx, accrual);
  if (status == ServiceChangeStatus.off) {
    return _copy(current, notes: <String>[...current.notes, _offNote]);
  }
  if (filters['view'] == 'cross') {
    return _copy(current, notes: <String>[...current.notes, _crossNote]);
  }

  final prev = status == ServiceChangeStatus.ready ? previous : null;
  final ready = prev != null;
  final curExact = accrualExact(ctx.completeness, accrual);
  final prevCtx = ctx.previous.ctx;
  final prevExact =
      ready && prevCtx != null && accrualExact(prevCtx.completeness, accrual);
  final prevById = <String, ReportRow>{
    if (prev != null)
      for (final r in prev.rows)
        if (!isResidualServiceRow(r.id)) r.id: r,
  };

  /// Изменение [cur] к [prev] правилом [reportDelta]: неполное с любой
  /// стороны — (`null`, `null`). Прошлое ноль — процента нет: «новая» при
  /// росте с нуля, 0 при нуле и сейчас.
  (num?, Object?) change(Object? cur, Object? prev) {
    final d = reportDelta(
      cur is num ? cur : null,
      prev is num ? prev : null,
      versus: '',
      currentPartial: !curExact,
      previousPartial: !prevExact,
    );
    if (d == null) return (null, null);
    final diff = _round2(d.diff);
    final p = d.percent;
    return (diff, p == null ? (diff == 0 ? 0 : kChangeNew) : _round1(p));
  }

  Map<String, Object?> changeValues(
    Object? accrued,
    Object? qty,
    ReportRow? before,
  ) {
    if (!ready) {
      return <String, Object?>{for (final k in kServiceChangeKeys) k: null};
    }
    // Строки в прошлом периоде нет, а данные его полные — начислений не
    // было: ноль известен точно.
    final (aDiff, aPct) = change(
      accrued,
      before == null ? 0 : before['accrued'],
    );
    final (qDiff, qPct) = change(qty, before == null ? 0 : before['qty']);
    return <String, Object?>{
      kChangeAccruedDiff: aDiff,
      kChangeAccruedPct: aPct,
      kChangeQtyDiff: qDiff,
      kChangeQtyPct: qPct,
    };
  }

  final rows = <ReportRow>[];
  final seen = <String>{};
  num totalAccrued = 0;
  for (final r in current.rows) {
    seen.add(r.id);
    final a = r['accrued'];
    if (a is num) totalAccrued += a;
    if (isResidualServiceRow(r.id)) {
      rows.add(_rebuild(r, marks: <String>[...r.marks, kMarkResidualNoChange]));
      continue;
    }
    final values = <String, Object?>{
      ...r.values,
      ...changeValues(r['accrued'], r['qty'], prevById[r.id]),
    };
    rows.add(
      _rebuild(
        r,
        values: values,
        marks: <String>[
          ...r.marks,
          if (values[kChangeAccruedPct] == kChangeNew) kMarkNewService,
        ],
      ),
    );
  }

  if (prev != null) {
    final c = ctx.completeness;
    final refF = c.isFailed(kSecRefunds);
    final refP = accrual != 'invoice' && !refF && c.isPartial(kSecRefunds);
    final refundsUnknown = refF || refP;
    for (final p in prev.rows) {
      // Услуга есть в этом периоде — она уже сравнена выше; без этой
      // проверки услуга, оказанная в обоих периодах, вышла бы второй
      // строкой. Остатки прошлого периода — не услуги прайса.
      if (seen.contains(p.id) || isResidualServiceRow(p.id)) continue;
      final pa = p['accrued'];
      final pq = p['qty'];
      // В прошлом периоде у строки были только возвраты — начислений не
      // было ни тогда, ни сейчас: падать нечему.
      if ((pa is! num || pa == 0) && (pq is! num || pq == 0)) continue;
      final name = '${p['name'] ?? p.id}';
      rows.add(
        ReportRow(
          id: p.id,
          values: <String, Object?>{
            'name': name,
            'qty': 0,
            'accrued': 0,
            // Средняя цена и группа ABC у услуги без начислений не
            // применимы — пустая ячейка, а не «—» (неизвестно) и не «C».
            'refunds': refundsUnknown ? null : 0,
            'net': refundsUnknown ? null : 0,
            'share': totalAccrued == 0 ? null : 0,
            ...changeValues(0, 0, p),
          },
          marks: const <String>[kMarkGoneService],
          search: name,
          details: () => <(String, String)>[
            ('Услуга', name),
            ('В этом периоде', 'начислений не было'),
            (
              'Прошлый период',
              ctx.previous.label.isEmpty
                  ? previousMarkerLabel(prevCtx!.range, ctx.range)
                  : ctx.previous.label,
            ),
            if (pa is num) ('Начислено тогда', '${reportMoney(pa)} сом'),
            if (pq is num) ('Услуг тогда', reportNumber(pq)),
          ],
        ),
      );
    }
  }

  final label = ctx.previous.label.isNotEmpty
      ? ctx.previous.label
      : (prevCtx == null ? 'прошлый период' : prevCtx.periodLabel);
  final warning = switch (status) {
    ServiceChangeStatus.currentInexact =>
      'Изменение к прошлому периоду — «—»: начисления этого периода '
          'прочитаны не все или не загрузились. По части операций рост или '
          'падение могли бы оказаться другими.',
    ServiceChangeStatus.loading =>
      'Изменение к прошлому периоду — «—»: прошлый период ещё загружается.',
    ServiceChangeStatus.failed =>
      'Изменение к прошлому периоду не посчитано («—»): прошлый период не '
          'загрузился. Это НЕ ноль и не «без изменений».',
    ServiceChangeStatus.previousInexact =>
      'Изменение к прошлому периоду — «—»: прошлый период прочитан не весь '
          '(${_partialNames(prevCtx?.completeness, accrual)}). Сравнение с '
          'неполной суммой показало бы рост, которого может не быть.',
    ServiceChangeStatus.off || ServiceChangeStatus.ready => null,
  };

  final cols = <ReportColumn>[];
  for (final col in current.columns) {
    // Изменение — четырьмя колонками перед группой ABC (она последняя).
    if (col.key == 'abc') cols.addAll(kServiceChangeColumns);
    cols.add(col);
  }
  if (!cols.any((c) => c.key == kChangeAccruedDiff)) {
    cols.addAll(kServiceChangeColumns);
  }

  return _copy(
    current,
    columns: cols,
    rows: rows,
    warnings: <String>[...current.warnings, ?warning],
    notes: <String>[
      ...current.notes,
      'Изменение — к прошлому периоду: $label. По каждой услуге — '
          'начислено (сом и %) и число услуг (штук и %).',
      'Строки сопоставляются по услуге прайса (service_id), а не по '
          'названию: переименованная услуга остаётся одной строкой с '
          'названием этого периода.',
      '«$kChangeNew» — в прошлом периоде начислений по услуге не было: '
          'процент от нуля не считается.',
      'Услуга, по которой начисления были в прошлом периоде, а в этом нет, '
          '— строкой с нулём и пометкой «$kMarkGoneService»: иначе порядок '
          '«${kSortFalling.label}» не показал бы самое сильное падение.',
      'Остатки («Не разложено по прайсу», «Возвраты без разбивки») — без '
          'изменения: это не услуга прайса.',
      'Изменение считается, только когда оба периода прочитаны полностью; '
          'иначе — «—».',
    ],
    sortPresets: const <ReportSortPreset>[kSortGrowing, kSortFalling],
  );
}

/// Разделы, из-за которых начисленное неполное, — по тому же правилу, что
/// [accrualExact]: упавший — любой из двух, усечённый — только из отбора.
String _partialNames(LedgerCompleteness? c, String? accrual) {
  final own = accrualSectionsOf(accrual);
  final names = <String>[
    for (final s in const <String>[kSecPayments, kSecInvoices])
      if (c == null || c.isFailed(s) || (own.contains(s) && c.isPartial(s)))
        '«${kLedgerSectionLabels[s] ?? s}»',
  ];
  return names.isEmpty ? 'начисления' : names.join(', ');
}

ReportRow _rebuild(
  ReportRow r, {
  Map<String, Object?>? values,
  List<String>? marks,
}) => ReportRow(
  id: r.id,
  values: values ?? r.values,
  drill: r.drill,
  details: r.details,
  voided: r.voided,
  voidReason: r.voidReason,
  marks: marks ?? r.marks,
  search: r.search,
);

ReportData _copy(
  ReportData d, {
  List<ReportColumn>? columns,
  List<ReportRow>? rows,
  List<String>? warnings,
  List<String>? notes,
  List<ReportSortPreset>? sortPresets,
}) => ReportData(
  columns: columns ?? d.columns,
  rows: rows ?? d.rows,
  warnings: warnings ?? d.warnings,
  notes: notes ?? d.notes,
  summary: d.summary,
  failedSections: d.failedSections,
  emptyText: d.emptyText,
  partialColumns: d.partialColumns,
  sortPresets: sortPresets ?? d.sortPresets,
);

/// Копейки без хвостов двоичной арифметики.
num _round2(num v) {
  if (v is int) return v;
  final r = (v * 100).roundToDouble() / 100;
  return r == r.roundToDouble() ? r.toInt() : r;
}

/// Процент — до десятой: «+33,3 %», как изменение в плитках.
num _round1(num v) {
  final r = (v * 10).roundToDouble() / 10;
  return r == r.roundToDouble() ? r.toInt() : r;
}
