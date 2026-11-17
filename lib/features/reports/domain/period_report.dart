import '../../../core/utils/date_range.dart';
import '../../encounters/domain/encounter.dart';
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
    required this.amount,
  });

  /// Машинный ключ (id услуги, uid специалиста, статус) — для сопоставления.
  final String key;

  /// Подпись для отчёта.
  final String label;

  final int count;
  final num amount;
}

/// Сводный отчёт за период.
///
/// Собирается ЧИСТОЙ функцией из уже загруженных списков: никакого Firestore,
/// поэтому расчёт полностью тестируем. До появления периодного слоя вся
/// система жила одним днём — единственным срезом был зашитый график выручки за
/// 7 дней, и вопрос «сколько заработали за месяц» был неотвечаем.
class PeriodReport {
  const PeriodReport({
    required this.range,
    required this.revenue,
    required this.paidRevenue,
    required this.refunds,
    required this.expenses,
    required this.paymentsCount,
    required this.byService,
    required this.byPerformer,
    required this.expensesByCategory,
    required this.visitsByStatus,
    required this.ordersByStatus,
    required this.encountersByDoctor,
    required this.newPatients,
    required this.unlinkedRevenue,
    this.costOfGoods = 0,
    this.uncostedWriteOffQty = 0,
    this.margins = const <ServiceMargin>[],
    this.discounts = 0,
    this.discountedChecks = 0,
    this.discountsOnInvoices = 0,
    this.failedSections = const <String>{},
    this.truncatedSections = const <String>{},
  });

  /// Сколько из [discounts] дано при выставлении СЧЕТОВ, а не прямой оплатой.
  ///
  /// Разрез нужен в разговоре о скидках: рассрочка со скидкой и скидка в кассе
  /// — разные решения, и смешивать их в одной цифре значит не дать директору
  /// увидеть, где именно уходит маржа.
  final num discountsOnInvoices;

  /// Разделы, которые загрузить НЕ УДАЛОСЬ (нет прав, сбой запроса).
  ///
  /// Раньше такой раздел деградировал в пустой список, и отчёт показывал по
  /// нему нули. Директор читал «Назначений за период: 0» и делал вывод, что
  /// исследований не назначали — вместо того, чтобы узнать, что их не удалось
  /// прочитать. Факт попадал в журнал ошибок, но журнал — не отчёт.
  final Set<String> failedSections;

  /// Разделы, УСЕЧЁННЫЕ потолком выборки: данных в периоде больше, чем
  /// загружено, и суммы по ним неполные.
  ///
  /// Отдельно от [failedSections]: «не прочитали вовсе» и «прочитали часть» —
  /// разные сообщения. Второе требует сузить период, а не повторить попытку.
  final Set<String> truncatedSections;

  /// Можно ли доверять числам отчёта как полным.
  bool get isComplete => failedSections.isEmpty && truncatedSections.isEmpty;

  bool failed(String section) => failedSections.contains(section);
  bool truncated(String section) => truncatedSections.contains(section);

  final DateRange range;

  /// Приход — сумма ВСЕХ платежей, проведённых в периоде, включая те, что
  /// позже вернули.
  ///
  /// Именно валовый приход, а не «оплаченные за вычетом возвращённых». Иначе
  /// возврат вычитался бы ДВАЖДЫ: первый раз тем, что платёж выпал из выручки,
  /// второй — строкой «Возвраты». Ровно так и было: платёж 1000, возвращённый
  /// в тот же день, давал итог −1000 вместо 0. Дефект прожил четыре волны,
  /// потому что все тесты писались на возврат платежа ПРОШЛОГО периода — там
  /// формула верна.
  ///
  /// Та же семантика, что у `CashSummary.grossIncome`: касса, дашборд и отчёты
  /// обязаны считать деньги одной формулой, иначе их нельзя сверить.
  final num revenue;

  /// Приход за вычетом платежей, возвращённых в этом же периоде.
  ///
  /// Нужен разрезам по услугам и специалистам: возвращённая услуга не должна
  /// числиться оказанной. Из-за этого Σ по разрезам НЕ равна [revenue] — и это
  /// правильно, а не расхождение.
  final num paidRevenue;

  /// Возвраты, оформленные в периоде (могут относиться к платежам прошлых
  /// периодов — деньги ушли из кассы именно сейчас).
  final num refunds;

  final num expenses;
  final int paymentsCount;

  final List<ReportLine> byService;
  final List<ReportLine> byPerformer;
  final List<ReportLine> expensesByCategory;
  final List<ReportLine> visitsByStatus;
  final List<ReportLine> ordersByStatus;
  final List<ReportLine> encountersByDoctor;

  final int newPatients;

  /// Выручка по строкам чека БЕЗ `service_id`.
  ///
  /// Показывается отдельной строкой, а не размазывается по услугам: это честно
  /// говорит директору, какая часть отчёта не разложена. Такие строки — это
  /// «своя услуга» и записи, созданные до появления ссылки на прайс.
  final num unlinkedRevenue;

  /// Себестоимость израсходованного со склада — по партиям, из которых реально
  /// списывали (FEFO).
  ///
  /// В [net] НЕ входит намеренно. Закупку обычно проводят и кассовым расходом
  /// тоже; вычесть здесь ещё и себестоимость значило бы посчитать одни и те же
  /// деньги дважды. Это отдельный показатель «во что обошёлся расходник»,
  /// а не вторая статья затрат.
  final num costOfGoods;

  /// Количество, списанное без известной цены (партии без цены либо остаток,
  /// накопленный до появления партий). Показывается рядом с [costOfGoods],
  /// чтобы неполная себестоимость не выдавалась за полную.
  final num uncostedWriteOffQty;

  /// Себестоимость посчитана для всего, что списали за период.
  bool get cogsComplete => uncostedWriteOffQty <= 0;

  /// Маржа по услугам — считается по НОРМАМ расхода, а не по фактически
  /// израсходованным партиям: списание со склада не знает, на какую услугу
  /// пошло. Пустой список — норм не заведено ни для одной услуги периода.
  final List<ServiceMargin> margins;

  /// Сводка по марже.
  MarginSummary get marginSummary => summarizeMargins(margins);

  /// Сумма скидок за период.
  ///
  /// Ради этой строки скидки и сделаны полем, а не «своей услугой» с
  /// уменьшенной ценой: так они были невидимы для отчётности и аудита, и
  /// вопрос «сколько мы раздали скидками за месяц» был неотвечаем.
  final num discounts;

  /// Сколько чеков прошло со скидкой.
  final int discountedChecks;

  /// Приход, если бы скидок не давали. [revenue] уже за их вычетом.
  num get revenueBeforeDiscounts => revenue + discounts;

  /// Доля скидок от прайсовой стоимости оказанного.
  double get discountShare =>
      revenueBeforeDiscounts == 0 ? 0 : discounts / revenueBeforeDiscounts;

  /// Итог: приход − возвраты − расходы. Изъятия сюда не входят — это
  /// перемещение денег, а не затрата. Себестоимость тоже не входит,
  /// см. [costOfGoods].
  ///
  /// Арифметика намеренно СХОДИТСЯ с тем, что видит директор на экране: он
  /// складывает карточки глазами, и если итог с ними не бьётся, он перестаёт
  /// верить отчёту целиком.
  num get net => revenue - refunds - expenses;

  /// Средний чек по проведённым платежам.
  num get averageCheck => paymentsCount == 0 ? 0 : revenue / paymentsCount;

  /// Доля денег, которую удалось разложить по прайсу.
  ///
  /// Считается от [paidRevenue], а не от [revenue]: разрезы строятся по
  /// НЕвозвращённым платежам, и сравнивать их с валовым приходом значило бы
  /// показывать разрыв там, где его нет.
  double get servicedShare =>
      paidRevenue == 0 ? 1 : (paidRevenue - unlinkedRevenue) / paidRevenue;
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

/// Собирает отчёт за период.
///
/// [payments] — платежи, СОЗДАННЫЕ в периоде; [refunds] — платежи, ВОЗВРАЩЁННЫЕ
/// в периоде (разные выборки, см. `PaymentsRepository`).
PeriodReport buildPeriodReport({
  required DateRange range,
  required List<Payment> payments,
  required List<Payment> refunds,
  required List<CashExpense> expenses,
  required List<Visit> visits,
  List<LabOrder> orders = const <LabOrder>[],
  List<Encounter> encounters = const <Encounter>[],
  List<WarehouseMovement> stockMovements = const <WarehouseMovement>[],
  List<ServiceMaterial> materials = const <ServiceMaterial>[],
  num? Function(String productId)? unitCostOf,
  int newPatients = 0,
  Set<String> failedSections = const <String>{},
  Set<String> truncatedSections = const <String>{},

  /// Счета периода. Нужны ради СКИДОК: скидку чаще всего дают как раз при
  /// выставлении счёта с рассрочкой (курс ПВТ на несколько месяцев), и в
  /// отчёте её не было вовсе — строка «Скидки за период» показывала только то,
  /// что раздали прямой оплатой.
  List<Invoice> invoices = const <Invoice>[],

  /// Работает ли у клиники «Касса». Нужен ради подписи статуса приёма, см.
  /// [visitStatusLabelsFor].
  bool paymentsOn = true,
}) {
  final paid = payments.where((p) => !p.isRefunded).toList();
  final liveInvoices = invoices.where((i) => !i.isCancelled).toList();

  // ── Выручка по услугам ────────────────────────────────────────────────────
  // Ключ — service_id. Строки без него сводятся в одну «не разложено»: если
  // сгруппировать их по НАЗВАНИЮ, отчёт выглядел бы полным, хотя связь с
  // прайсом потеряна и цифры не сойдутся с прайс-листом.
  final services = <String, ({String label, int count, num amount})>{};
  num unlinked = 0;
  for (final p in paid) {
    for (final item in p.items) {
      final id = item.serviceId;
      if (id == null || id.isEmpty) {
        unlinked += item.subtotal;
        continue;
      }
      final cur = services[id];
      services[id] = (
        label: item.service,
        count: (cur?.count ?? 0) + item.qty,
        amount: (cur?.amount ?? 0) + item.subtotal,
      );
    }
  }

  // ── Выработка по специалистам ─────────────────────────────────────────────
  final performers = <String, ({String label, int count, num amount})>{};
  for (final p in paid) {
    for (final item in p.items) {
      final id = item.performerId;
      if (id == null || id.isEmpty) continue;
      final cur = performers[id];
      performers[id] = (
        label: item.performerName ?? id,
        count: (cur?.count ?? 0) + item.qty,
        amount: (cur?.amount ?? 0) + item.subtotal,
      );
    }
  }

  // ── Расходы по статьям ────────────────────────────────────────────────────
  final byCategory = <String, ({int count, num amount})>{};
  for (final e in expenses) {
    final cur = byCategory[e.category];
    byCategory[e.category] = (
      count: (cur?.count ?? 0) + 1,
      amount: (cur?.amount ?? 0) + e.amount,
    );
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

  List<ReportLine> lines(
    Map<String, ({String label, int count, num amount})> src,
  ) {
    final out = [
      for (final e in src.entries)
        ReportLine(
          key: e.key,
          label: e.value.label,
          count: e.value.count,
          amount: e.value.amount,
        ),
    ];
    // Самое денежное — сверху: отчёт читают с первой строки.
    out.sort((a, b) => b.amount.compareTo(a.amount));
    return out;
  }

  List<ReportLine> countLines(
    Map<String, int> src,
    Map<String, String> labels,
  ) {
    final out = [
      for (final e in src.entries)
        ReportLine(
          key: e.key,
          label: labels[e.key] ?? e.key,
          count: e.value,
          amount: 0,
        ),
    ];
    out.sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  // ── Маржа по услугам ──────────────────────────────────────────────────────
  // Строится из УЖЕ посчитанного разреза по услугам, поэтому количество и
  // выручка гарантированно те же, что видит директор строкой выше.
  final serviceLines = lines(services);
  final margins = (materials.isEmpty || unitCostOf == null)
      ? const <ServiceMargin>[]
      : buildServiceMargins(
          revenueByService: [
            for (final l in serviceLines)
              (
                serviceId: l.key,
                serviceName: l.label,
                count: l.count,
                revenue: l.amount,
              ),
          ],
          materials: materials,
          unitCostOf: unitCostOf,
        );

  return PeriodReport(
    range: range,
    // ВАЛОВЫЙ приход: без фильтра по статусу. Возвращённые платежи вычитает
    // строка `refunds` — ровно один раз (см. док-комментарий поля).
    revenue: payments.fold<num>(0, (s, p) => s + p.total),
    paidRevenue: paid.fold<num>(0, (s, p) => s + p.total),
    refunds: refunds.fold<num>(0, (s, p) => s + p.total),
    expenses: expenses.fold<num>(0, (s, e) => s + e.amount),
    paymentsCount: payments.length,
    byService: serviceLines,
    byPerformer: lines(performers),
    expensesByCategory: [
      for (final e in byCategory.entries)
        ReportLine(
          key: e.key,
          label: e.key,
          count: e.value.count,
          amount: e.value.amount,
        ),
    ]..sort((a, b) => b.amount.compareTo(a.amount)),
    visitsByStatus: countLines(
      visitStatuses,
      visitStatusLabelsFor(paymentsOn: paymentsOn),
    ),
    ordersByStatus: countLines(orderStatuses, kOrderStatusLabels),
    encountersByDoctor: [
      for (final e in doctors.entries)
        ReportLine(key: e.key, label: e.key, count: e.value, amount: 0),
    ]..sort((a, b) => b.count.compareTo(a.count)),
    newPatients: newPatients,
    unlinkedRevenue: unlinked,
    costOfGoods: cogs,
    uncostedWriteOffQty: uncostedQty,
    margins: margins,
    // По ВСЕМ платежам периода, а не только по неотменённым: скидку дали и
    // тогда, когда чек потом вернули, — и в разговоре «сколько раздали» это
    // считается.
    // Скидки — из ДВУХ источников: прямые чеки и выставленные счета.
    // Двойного счёта нет: платёж, созданный в погашение счёта, несёт одну
    // строку «Оплата по счёту» без скидки — скидка уже учтена в самом счёте.
    //
    // Аннулированные счета исключены: услуга не выставлена вовсе, и скидка по
    // ней не состоялась.
    discounts:
        payments.fold<num>(0, (s, p) => s + p.discountTotal) +
        liveInvoices.fold<num>(0, (s, i) => s + i.discountTotal),
    discountedChecks:
        payments.where((p) => p.hasDiscount).length +
        liveInvoices.where((i) => i.discountTotal > 0).length,
    discountsOnInvoices: liveInvoices.fold<num>(
      0,
      (s, i) => s + i.discountTotal,
    ),
    failedSections: failedSections,
    truncatedSections: truncatedSections,
  );
}
