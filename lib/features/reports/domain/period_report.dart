import '../../../core/utils/date_range.dart';
import '../../encounters/domain/encounter.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/payment_refund.dart';
import '../../orders/domain/lab_order.dart';
import '../../payments/domain/cash_expense.dart';
import '../../inventory/domain/warehouse_movement.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../service_costing/domain/service_material.dart';
import '../../visits/domain/visit.dart';

/// Строка разреза «сколько и на какую сумму».
class ReportLine {
  const ReportLine({
    required this.key,
    required this.label,
    required this.count,
    this.amount,
    this.refunds,
  });

  /// Машинный ключ (id услуги, uid специалиста, статус) — для сопоставления.
  final String key;

  /// Подпись для отчёта.
  final String label;

  final int count;

  /// Сумма строки; `null` — НЕ ПОСЧИТАНА (раздел денег не загрузился) или
  /// у строки денег нет вовсе (счётчики приёмов и назначений).
  ///
  /// ЗАЧЕМ nullable. Раньше здесь стояло `b.accrued ?? 0`: упали счета или
  /// платежи — карточка итогов честно писала «Начислено —», а строки ниже
  /// показывали «Фиброскан · 12 шт · 0 сом», и Excel уносил 0 в каждую
  /// строку услуги и специалиста. Отсутствие данных выглядело нулём.
  final num? amount;

  /// Возвраты, отнесённые к строке (только там, где отнесение точно
  /// известно — см. `FinanceLedger`); `null` — к этому разрезу не
  /// применимо.
  final num? refunds;
}

/// Сводный отчёт за период — модуль «Отчёты».
///
/// ДЕНЬГИ — ИЗ ЕДИНОГО РАСЧЁТА. Раньше отчёт складывал платежи, возвраты и
/// расходы своей формулой («приход валовый, итог = приход − возвраты −
/// расходы»), и каждая её правка была отдельным дефектом: возврат
/// вычитался дважды, частичные возвраты не учитывались вовсе, средний чек
/// считался не так, как в кассе. Теперь все денежные показатели — это
/// [FinanceLedger] над теми же документами, что у «Финансов» (загрузчик
/// `FinanceRepository`), и через ту же формулу смены, что у кассы. Отчёт
/// только выбирает, какие показатели ledger показать, — своих сумм у него
/// нет (сторож — test/dashboard_money_test.dart, «отчёт = ledger»).
///
/// Остальные разделы (приёмы, назначения, врачебные приёмы, склад, маржа)
/// собираются здесь же чистой функцией из загруженных списков.
class PeriodReport {
  const PeriodReport({
    required this.range,
    this.ledger,
    this.moneyUnavailable,
    this.moneyNotes = const <String>[],
    this.byService = const <ReportLine>[],
    this.byPerformer = const <ReportLine>[],
    this.expensesByCategory = const <ReportLine>[],
    required this.visitsByStatus,
    required this.ordersByStatus,
    required this.encountersByDoctor,
    required this.newPatients,
    this.unlinkedAccrued,
    this.costOfGoods = 0,
    this.uncostedWriteOffQty = 0,
    this.margins = const <ServiceMargin>[],
    this.discounts,
    this.discountedChecks,
    this.discountsOnInvoices,
    this.failedSections = const <String>{},
    this.truncatedSections = const <String>{},
    this.deniedSections = const <String>{},
  });

  final DateRange range;

  /// Единый расчёт по деньгам периода; `null` — денег в отчёте нет (касса
  /// не ведётся, нет доступа, не загрузилось — причина в
  /// [moneyUnavailable] или в [deniedSections]).
  final FinanceLedger? ledger;

  /// Почему денег нет — словами (не «0»). `null` — либо деньги есть, либо
  /// касса у клиники не ведётся (тогда денежных разделов нет вовсе).
  final String? moneyUnavailable;

  /// Пояснения загрузчика денег (неполнота, «нет связи»).
  final List<String> moneyNotes;

  LedgerTotals? get _t => ledger?.totals;

  /// Поступило денег (все платежи периода, включая оплату долгов и позже
  /// возвращённые) — как «Поступило» в «Финансах» и «Приход» в кассе.
  num? get received => _t?.receivedTotal;

  /// Из поступившего — оплата долгов.
  num? get debtCollected => _t?.debtCollected;

  /// Начислено (выручка по оказанию): прямые продажи + счета в долг.
  num? get accrued => _t?.accrued;

  /// Возвраты по дню возврата — полные и частичные.
  num? get refunds => _t?.refundsTotal;

  /// Расходы (без погашенных).
  num? get expenses => _t?.expensesTotal;

  /// Финансовый результат (кассовый): поступило − возвраты − расходы.
  /// Изъятия — перемещение денег, не затрата; себестоимость — отдельный
  /// показатель ([costOfGoods]), иначе одни деньги посчитались бы дважды.
  num? get result => _t?.result;

  /// Платежей в периоде.
  int? get paymentsCount => _t?.paymentsCount;

  /// Средний чек (прямые продажи); `null` — продаж не было или платежи не
  /// загрузились: «0» был бы неправдой.
  num? get averageCheck => _t?.averageCheck;

  /// Начислено по строкам чека БЕЗ `service_id` («своя услуга» и платежи до
  /// появления ссылки на прайс) — отдельной строкой, а не размазано.
  final num? unlinkedAccrued;

  /// Доля начисленного, разложенная по прайсу; `null` — не посчитано.
  double? get servicedShare {
    final a = accrued;
    final u = unlinkedAccrued;
    if (a == null || u == null) return null;
    return a == 0 ? 1 : (a - u) / a;
  }

  final List<ReportLine> byService;
  final List<ReportLine> byPerformer;
  final List<ReportLine> expensesByCategory;
  final List<ReportLine> visitsByStatus;
  final List<ReportLine> ordersByStatus;
  final List<ReportLine> encountersByDoctor;

  final int newPatients;

  /// Себестоимость израсходованного со склада — по партиям, из которых
  /// реально списывали (FEFO).
  ///
  /// В [result] НЕ входит намеренно: закупку обычно проводят и кассовым
  /// расходом тоже; вычесть здесь ещё и себестоимость значило бы посчитать
  /// одни и те же деньги дважды.
  final num costOfGoods;

  /// Количество, списанное без известной цены. Показывается рядом с
  /// [costOfGoods], чтобы неполная себестоимость не выдавалась за полную.
  final num uncostedWriteOffQty;

  /// Себестоимость посчитана для всего, что списали за период.
  bool get cogsComplete => uncostedWriteOffQty <= 0;

  /// Маржа по услугам — по НОРМАМ расхода. База — оказанные услуги (чеки
  /// периода, кроме полностью возвращённых: возвращённую услугу обычно и не
  /// оказали, а расходник на неё не тратили) — то же определение, что у
  /// «Оплачено услуг» единого расчёта.
  final List<ServiceMargin> margins;

  MarginSummary get marginSummary => summarizeMargins(margins);

  /// Сумма скидок за период (прямые чеки + выставленные счета); `null` —
  /// денег в отчёте нет.
  final num? discounts;
  final int? discountedChecks;

  /// Сколько из [discounts] дано при выставлении счетов.
  final num? discountsOnInvoices;

  /// Начислено по прайсу, если бы скидок не давали: начислено + скидки.
  ///
  /// Раньше база была «приход + скидки», и оплата долга в ней шла второй
  /// раз (счёт уже учтён со своей скидкой, а его оплата — снова в приходе).
  num? get accruedBeforeDiscounts =>
      (accrued == null || discounts == null) ? null : accrued! + discounts!;

  /// Доля скидок от прайсовой стоимости начисленного; `null` — не посчитано.
  double? get discountShare {
    final base = accruedBeforeDiscounts;
    if (base == null || discounts == null) return null;
    return base == 0 ? 0 : discounts! / base;
  }

  /// Разделы, которые загрузить НЕ УДАЛОСЬ (сбой запроса).
  ///
  /// Раньше такой раздел деградировал в пустой список, и отчёт показывал по
  /// нему нули. Директор читал «Назначений за период: 0» и делал вывод, что
  /// исследований не назначали — вместо того, чтобы узнать, что их не удалось
  /// прочитать.
  final Set<String> failedSections;

  /// Разделы, УСЕЧЁННЫЕ потолком выборки: данных больше, чем загружено.
  final Set<String> truncatedSections;

  /// Разделы, на которые у сотрудника НЕТ ПРАВА. Это не сбой — повтор не
  /// поможет, — и раньше такие разделы показывались как «не загрузилось»:
  /// бухгалтер искал неполадку там, где её нет. Они не запрашиваются вовсе.
  final Set<String> deniedSections;

  /// Деньги посчитаны по неполным данным (раздел не загрузился или усечён).
  bool get moneyPartial => ledger != null && !ledger!.completeness.isComplete;

  /// Можно ли доверять числам отчёта как полным (в пределах доступного).
  bool get isComplete =>
      failedSections.isEmpty &&
      truncatedSections.isEmpty &&
      moneyUnavailable == null &&
      !moneyPartial;

  bool failed(String section) => failedSections.contains(section);
  bool truncated(String section) => truncatedSections.contains(section);
  bool denied(String section) => deniedSections.contains(section);

  /// Денежные разрезы, суммы которых НЕ посчитаны, — фразами для экрана и
  /// выгрузки: «Начислено по услугам не посчитано — не загрузились: Счета».
  /// Пусто — все суммы разрезов посчитаны.
  List<String> get sliceGaps {
    final l = ledger;
    if (l == null) return const <String>[];
    String why(Set<String> sections) {
      final names = <String>[
        for (final s in sections)
          if (l.completeness.isFailed(s)) kLedgerSectionLabels[s] ?? s,
      ];
      return names.isEmpty ? '' : ' — не загрузились: ${names.join(', ')}';
    }

    const accrual = <String>{kSecPayments, kSecInvoices};
    return <String>[
      if (byService.any((x) => x.amount == null))
        'Начислено по услугам не посчитано${why(accrual)}. Суммы строк — '
            '«—», это НЕ ноль.',
      if (byPerformer.any((x) => x.amount == null))
        'Выработка специалистов не посчитана${why(accrual)}. Суммы строк — '
            '«—», это НЕ ноль.',
      if (expensesByCategory.any((x) => x.amount == null))
        'Расходы по статьям не посчитаны${why(<String>{kSecExpenses})}. '
            'Суммы строк — «—», это НЕ ноль.',
    ];
  }
}

/// Подписи статусов приёма для отчёта.
///
/// Без «Кассы» приём создаётся в `awaiting_payment` и закрывается «Завершить»
/// прямо оттуда: оплаты в этой системе никто не ждёт. Регистратура
/// (`VisitTile`) и дашборд поэтому пишут «Зарегистрирован». Отчёт этого не
/// делал: в таблице «Приёмы по статусам» и в выгрузке xlsx стояла строка
/// «Ожидает оплаты: N». Файл уходит из системы, и директор или бухгалтер
/// читал её как неоплаченные приёмы, то есть как долг, хотя кассы в системе
/// нет. Подпись «Оплачено» не меняется: такие приёмы действительно оплатили,
/// пока касса ещё работала.
Map<String, String> visitStatusLabelsFor({required bool paymentsOn}) =>
    paymentsOn
    ? kVisitStatusLabels
    : <String, String>{
        ...kVisitStatusLabels,
        kVisitAwaitingPayment: 'Зарегистрирован',
      };

/// Оказанные услуги по `service_id` — база маржи.
///
/// Определение — как у «Оплачено услуг» единого расчёта
/// (`LedgerTotals.paidServicesAmount`): строки прямых продаж периода, кроме
/// полностью возвращённых чеков. Сумма по всем ключам (с непривязанными)
/// равна `paidServicesAmount` — это сверяет тест, чтобы определения не
/// разошлись.
List<({String serviceId, String serviceName, int count, num revenue})>
renderedServicesOf(LedgerInput input) {
  final range = input.range.normalized();
  final seen = <String>{};
  final acc = <String, ({String name, int count, num revenue})>{};
  for (final p in input.payments) {
    if (!seen.add(p.id)) continue;
    if (p.day.isEmpty || !range.containsIso(p.day)) continue;
    if (p.isDebtPayment || p.isFullyRefunded) continue;
    for (final it in p.items) {
      final id = it.serviceId ?? '';
      final cur = acc[id];
      acc[id] = (
        name: cur?.name ?? it.service,
        // units, а не qty (перепроверка фазы 4б): часть строки «2 × 900»,
        // разделённой частичной оплатой (K2), — строка с qty 1, и
        // расходники по нормам выходили вдвое меньше, маржа — завышенной.
        // У целых строк units == qty (см. PaymentItem.partUnits).
        count: (cur?.count ?? 0) + it.units,
        revenue: (cur?.revenue ?? 0) + it.subtotal,
      );
    }
  }
  return <({String serviceId, String serviceName, int count, num revenue})>[
    for (final e in acc.entries)
      (
        serviceId: e.key,
        serviceName: e.value.name,
        count: e.value.count,
        revenue: e.value.revenue,
      ),
  ];
}

/// Собирает отчёт за период.
///
/// Деньги: [money] — вход единого расчёта (то, что вернул загрузчик
/// «Финансов»). Без него, при включённой кассе, вход собирается из
/// [payments] (созданные в периоде), [refunds] (возвращённые целиком, по
/// `refund_day`), [refundDocs] (документы `payment_refunds`), [expenses] и
/// [invoices] — и считается ТЕМ ЖЕ [FinanceLedger.compute]. Второй формулы
/// нет ни в одной ветке.
///
/// [moneyUnavailable] — деньги показать нельзя (нет доступа, сбой): ledger
/// не строится, и экран говорит причину словами.
PeriodReport buildPeriodReport({
  required DateRange range,
  LedgerInput? money,
  List<Payment> payments = const <Payment>[],
  List<Payment> refunds = const <Payment>[],
  List<PaymentRefund> refundDocs = const <PaymentRefund>[],
  List<CashExpense> expenses = const <CashExpense>[],
  required List<Visit> visits,
  List<LabOrder> orders = const <LabOrder>[],
  List<Encounter> encounters = const <Encounter>[],
  List<WarehouseMovement> stockMovements = const <WarehouseMovement>[],
  List<ServiceMaterial> materials = const <ServiceMaterial>[],
  num? Function(String productId)? unitCostOf,
  int newPatients = 0,
  Set<String> failedSections = const <String>{},
  Set<String> truncatedSections = const <String>{},
  Set<String> deniedSections = const <String>{},

  /// Счета периода — начисление в долг и СКИДКИ, выданные при выставлении
  /// счёта (рассрочка курса ПВТ). Используются, только если [money] не
  /// передан: у загрузчика счета уже внутри входа расчёта.
  List<Invoice> invoices = const <Invoice>[],

  /// Работает ли у клиники «Касса». Без неё денежных разделов нет вовсе, а
  /// подпись статуса приёма другая ([visitStatusLabelsFor]).
  bool paymentsOn = true,
  String? moneyUnavailable,
  List<String> moneyNotes = const <String>[],
}) {
  // ── Деньги: единый расчёт ────────────────────────────────────────────────
  LedgerInput? input;
  FinanceLedger? ledger;
  if (paymentsOn && moneyUnavailable == null) {
    input = money == null
        ? null
        : (money.range.normalized() == range.normalized()
              ? money
              : _withRange(money, range));
    input ??= LedgerInput(
      range: range,
      payments: payments,
      refundedPayments: refunds,
      refunds: refundDocs,
      expenses: expenses,
      invoices: invoices,
    );
    ledger = FinanceLedger.compute(input);
  }

  // Разрезы — строки ledger как есть: сумма строк равна итогу, а
  // «не разложено по прайсу» и «возвраты без разбивки» — своими строками.
  List<ReportLine> linesOf(LedgerGroup group) {
    if (ledger == null) return const <ReportLine>[];
    return <ReportLine>[
      for (final b in ledger.buckets(group))
        ReportLine(
          key: b.key,
          label: b.label,
          count: b.qty,
          amount: b.accrued,
          refunds: b.refunds,
        ),
    ];
  }

  // Расходы по статьям: число — непогашенных расходов (погашенный расход в
  // расчёт не входит, и считать его «штукой» статьи значило бы завысить).
  List<ReportLine> expenseLines() {
    if (ledger == null) return const <ReportLine>[];
    return <ReportLine>[
      for (final b in ledger.buckets(LedgerGroup.expenseCategory))
        ReportLine(
          key: b.key,
          label: b.label,
          count: ledger
              .drill(LedgerGroup.expenseCategory, b.key)
              .operations
              .where((o) => o.counts)
              .length,
          amount: b.expenses,
        ),
    ];
  }

  num? unlinked;
  if (ledger != null && ledger.totals.accrued != null) {
    unlinked = 0;
    for (final b in ledger.buckets(LedgerGroup.service)) {
      if (b.key == kUnlinkedKey) unlinked = b.accrued ?? 0;
    }
  }

  // ── Скидки: из тех же документов, что и деньги ───────────────────────────
  // Двойного счёта нет: платёж в погашение счёта несёт строку «Оплата по
  // счёту» без скидки — скидка уже учтена в самом счёте. Аннулированные счета
  // исключены: услуга не выставлена вовсе. Возвращённые чеки — внутри: скидку
  // дали и тогда, когда чек потом вернули.
  num? discounts;
  int? discountedChecks;
  num? discountsOnInvoices;
  if (input != null) {
    final r = input.range.normalized();
    bool inRange(String day) => day.isNotEmpty && r.containsIso(day);
    final seenP = <String>{};
    final seenI = <String>{};
    final pays = <Payment>[
      for (final p in input.payments)
        if (inRange(p.day) && seenP.add(p.id)) p,
    ];
    final invs = <Invoice>[
      for (final i in input.invoices)
        if (inRange(i.day) && !i.isCancelled && seenI.add(i.id)) i,
    ];
    final onInvoices = invs.fold<num>(0, (s, i) => s + i.discountTotal);
    discountsOnInvoices = onInvoices;
    discounts = pays.fold<num>(0, (s, p) => s + p.discountTotal) + onInvoices;
    discountedChecks =
        pays.where((p) => p.hasDiscount).length +
        invs.where((i) => i.discountTotal > 0).length;
  }

  // ── Счётчики по статусам ──────────────────────────────────────────────────
  Map<String, int> countBy<T>(List<T> items, String Function(T) key) {
    final m = <String, int>{};
    for (final i in items) {
      final k = key(i);
      m[k] = (m[k] ?? 0) + 1;
    }
    return m;
  }

  // ── Себестоимость израсходованного ────────────────────────────────────────
  // Считаем только расход: приход — это не затрата, а перекладывание денег
  // в товар. Сторно расхода приходит отдельным движением `in`, поэтому
  // отменённое списание само собой перестаёт числиться в расходе.
  num cogs = 0;
  num uncostedQty = 0;
  for (final m in stockMovements) {
    if (m.isIn) continue;
    cogs += m.cost ?? 0;
    uncostedQty += m.uncostedQty;
  }

  final visitStatuses = countBy<Visit>(visits, (v) => v.status);
  final orderStatuses = countBy<LabOrder>(orders, (o) => o.status);

  final doctors = <String, int>{};
  for (final e in encounters) {
    // Считаем только ПОДПИСАННЫЕ приёмы: черновик — это ещё не работа, и
    // включать его в выработку значит завышать показатели врача.
    if (!e.isSigned) continue;
    final key = e.doctorName ?? e.doctorUid ?? '—';
    doctors[key] = (doctors[key] ?? 0) + 1;
  }

  List<ReportLine> countLines(
    Map<String, int> src,
    Map<String, String> labels,
  ) {
    final out = [
      for (final e in src.entries)
        ReportLine(key: e.key, label: labels[e.key] ?? e.key, count: e.value),
    ];
    out.sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  // ── Маржа по услугам ──────────────────────────────────────────────────────
  final margins = (input == null || materials.isEmpty || unitCostOf == null)
      ? const <ServiceMargin>[]
      : buildServiceMargins(
          revenueByService: [
            for (final s in renderedServicesOf(input))
              if (s.serviceId.isNotEmpty) s,
          ],
          materials: materials,
          unitCostOf: unitCostOf,
        );

  return PeriodReport(
    range: range,
    ledger: ledger,
    moneyUnavailable: paymentsOn ? moneyUnavailable : null,
    moneyNotes: moneyNotes,
    byService: linesOf(LedgerGroup.service),
    byPerformer: linesOf(LedgerGroup.performer),
    expensesByCategory: expenseLines(),
    visitsByStatus: countLines(
      visitStatuses,
      visitStatusLabelsFor(paymentsOn: paymentsOn),
    ),
    ordersByStatus: countLines(orderStatuses, kOrderStatusLabels),
    encountersByDoctor: [
      for (final e in doctors.entries)
        ReportLine(key: e.key, label: e.key, count: e.value),
    ]..sort((a, b) => b.count.compareTo(a.count)),
    newPatients: newPatients,
    unlinkedAccrued: unlinked,
    costOfGoods: cogs,
    uncostedWriteOffQty: uncostedQty,
    margins: margins,
    discounts: discounts,
    discountedChecks: discountedChecks,
    discountsOnInvoices: discountsOnInvoices,
    failedSections: failedSections,
    truncatedSections: truncatedSections,
    deniedSections: deniedSections,
  );
}

/// Вход расчёта [src] с другим периодом [range].
///
/// Ledger сам отбрасывает документы вне периода, поэтому достаточно сменить
/// период: отчёт за день по выборке недели даёт ровно то, что даёт выборка
/// дня. Без этого отчёт молча посчитал бы период ВХОДА, а не тот, что
/// подписан в шапке (так поймал тест «отчёт за сегодня = дашборд»).
LedgerInput _withRange(LedgerInput src, DateRange range) => LedgerInput(
  range: range,
  payments: src.payments,
  refundedPayments: src.refundedPayments,
  refunds: src.refunds,
  invoices: src.invoices,
  expenses: src.expenses,
  withdrawals: src.withdrawals,
  adjustments: src.adjustments,
  shifts: src.shifts,
  visits: src.visits,
  receivables: src.receivables,
  openShift: src.openShift,
  openShiftDocs: src.openShiftDocs,
  paymentLookup: src.paymentLookup,
  staffNames: src.staffNames,
  clinicNames: src.clinicNames,
  completeness: src.completeness,
  paymentsModuleOn: src.paymentsModuleOn,
  today: src.today,
  postCloseAdjustments: src.postCloseAdjustments,
  cashStateUnknown: src.cashStateUnknown,
  openShiftDocsMissing: src.openShiftDocsMissing,
  closedCash: src.closedCash,
);
