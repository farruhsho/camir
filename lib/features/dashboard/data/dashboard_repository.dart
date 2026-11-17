import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/utils/error_reporter.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../inventory/data/warehouse_repository.dart';
import '../../payments/domain/cash_expense.dart';
import '../../payments/domain/cash_shift.dart';
import '../../payments/domain/cash_summary.dart';
import '../../payments/domain/cash_withdrawal.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';

/// Директорский дашборд «Цадмир» — **только чтение**, свой тонкий репозиторий.
///
/// Собирает агрегаты по кассе, картотеке, лаборатории и складу за сегодня в один
/// [DashboardData]. Не пишет ничего и НЕ трогает репозитории других модулей,
/// кроме переиспользования [WarehouseRepository.listWithStock] (тоже чтение) для
/// подсчёта складских алертов.
///
/// Мульти-клиничность: КАЖДЫЙ запрос фильтруется по клинике сессии
/// (`clinic_id == ClinicScope.current`), поэтому дашборд видит только данные
/// своей клиники (изоляцию дублируют правила Firestore). Фильтр по клинике
/// комбинируется со строкой `day` (ISO `YYYY-MM-DD`, лексикографический порядок)
/// или с `created_at` (Timestamp) — под эти пары заданы составные индексы
/// `(clinic_id, day)` / `(clinic_id, created_at)` в firestore.indexes.json
/// (агрегаты `count()` используют те же индексы). Разбор каждого документа
/// обёрнут защитно: одна битая запись не роняет весь дашборд, а сбой
/// раздела попадает в [DashboardData.failedSections] и показывается прочерком.
///
/// Модули клиники: раздел выключенного модуля (касса, регистратура,
/// лаборатория, фиброскан, склад) НЕ запрашивается вовсе — правила Firestore
/// такой запрос отклонят, и директор увидел бы «не загрузилось» по функции,
/// которую клиника просто не покупала. Такой раздел попадает в
/// [DashboardData.offModules], а не в сбои.
class DashboardRepository {
  DashboardRepository(this._db, this._warehouse);

  final FirebaseFirestore _db;
  final WarehouseRepository _warehouse;

  /// Сколько дней показывает график выручки (включая сегодня).
  static const int kRevenueWindowDays = 7;

  /// Названия разделов дашборда — ключи для [DashboardData.failedSections].
  static const String sRevenue = 'revenue';
  static const String sCash = 'cash';
  static const String sVisits = 'visits';
  static const String sInventory = 'inventory';
  static const String sCounts = 'counts';

  /// Модули, от которых зависят разделы дашборда (картотека — ядро, она
  /// включена всегда).
  static const List<String> kSourceModules = <String>[
    kModPayments,
    kModReception,
    kModAnalyses,
    kModFibroscan,
    kModInventory,
  ];

  /// [modules] — работающие модули клиники; `null` — документ клиники не
  /// прочитан, и тогда спрашиваем всё, как до появления модулей: включённый
  /// модуль, который не загрузился, обязан показаться сбоем, а не исчезнуть.
  Future<DashboardData> load({Set<String>? modules}) async {
    bool on(String m) => modules == null || modules.contains(m);
    final paymentsOn = on(kModPayments);
    final receptionOn = on(kModReception);
    final analysesOn = on(kModAnalyses);
    final fibroscanOn = on(kModFibroscan);
    final inventoryOn = on(kModInventory);

    // Сюда падают разделы, которые не прочитались. Ноль вместо неизвестности
    // — это цифра, по которой директор делает вывод «день пустой».
    final failed = <String>{};
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayIso = _iso(todayStart);
    final startTs = Timestamp.fromDate(todayStart);

    // Скелет графика: 7 дней от «сегодня − 6» до сегодня (слева направо).
    final days = <DateTime>[
      for (var i = kRevenueWindowDays - 1; i >= 0; i--)
        todayStart.subtract(Duration(days: i)),
    ];
    final startDayIso = _iso(days.first);
    final revByIso = <String, num>{for (final d in days) _iso(d): 0};

    // ── Платежи за последние 7 дней (один запрос по диапазону строки `day`) ────
    // Отсюда берём: график выручки за 7 дней, выручку/платежи/средний чек за
    // сегодня, валовый приход сегодня (для «в кассе») и разбивку по способам.
    num revenueToday = 0; // Σ оплаченных, созданных сегодня
    // Валовый приход дня — Σ ВСЕХ платежей, включая позже возвращённые.
    // Именно из него считается чистая выручка: см. комментарий у `net` ниже.
    num grossToday = 0;
    var paidCountToday = 0;
    final methodTotals = <String, num>{for (final m in kPayMethods) m: 0};
    // Платежи, созданные сегодня (любой статус) — уходят в CashSummary, чтобы
    // остаток в кассе считался ровно той же формулой, что на экране кассы.
    final todayPayments = <Payment>[];

    // Запрос защищён try/catch: сбой (напр. индекс `(clinic_id, day)` ещё
    // строится, или транзиентная ошибка) НЕ должен ронять весь дашборд —
    // секция выручки помечается непрочитанной, остальные показатели остаются.
    //
    // Вся касса (платежи, возвраты, смена, изъятия, расходы) — модуль «Касса».
    // Без него эти коллекции закрыты правилами, и запрос лишь наплодил бы
    // «не загрузилось» по тому, чего клиника не покупала.
    if (paymentsOn) {
      try {
        final rangeSnap = await _db
            .collection('payments')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isGreaterThanOrEqualTo: startDayIso)
            .get();
        for (final doc in rangeSnap.docs) {
          final Payment p;
          try {
            p = Payment.fromMap({...doc.data(), 'id': doc.id});
          } catch (e) {
            debugPrint('dashboard: пропущен платёж ${doc.id}: $e');
            continue;
          }
          final isPaid = p.status == kPayPaid;
          if (p.day == todayIso) {
            todayPayments.add(p);
            grossToday += p.total;
            if (isPaid) {
              revenueToday += p.total;
              paidCountToday++;
              // Разбивка по способам: смешанный платёж засчитывается в каждый
              // способ своей частью (наличные — в «Наличные», карта — в «Карту»).
              for (final e in p.methodBreakdown().entries) {
                methodTotals[e.key] = (methodTotals[e.key] ?? 0) + e.value;
              }
            }
          }
          if (isPaid && revByIso.containsKey(p.day)) {
            revByIso[p.day] = (revByIso[p.day] ?? 0) + p.total;
          }
        }
      } catch (e) {
        failed.add(sRevenue);
        await reportError(e, module: 'dashboard', operation: 'payments_range');
      }
    }

    // ── Возвраты, оформленные сегодня (по `refund_day`) ───────────────────────
    final todayRefunds = <Payment>[];
    if (paymentsOn) {
      try {
        final refSnap = await _db
            .collection('payments')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('refund_day', isEqualTo: todayIso)
            .get();
        for (final doc in refSnap.docs) {
          try {
            todayRefunds.add(Payment.fromMap({...doc.data(), 'id': doc.id}));
          } catch (e) {
            debugPrint('dashboard: пропущен возврат ${doc.id}: $e');
          }
        }
      } catch (e) {
        failed.add(sRevenue);
        await reportError(e, module: 'dashboard', operation: 'refunds');
      }
    }

    // ── Касса: открытая смена, изъятия и расходы за сегодня ───────────────────
    CashShift? openShift;
    if (paymentsOn) {
      try {
        final shiftSnap = await _db
            .collection('cash_shifts')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isEqualTo: todayIso)
            .get();
        for (final d in shiftSnap.docs) {
          final s = CashShift.fromMap({...d.data(), 'id': d.id});
          if (s.isOpen) {
            openShift = s;
            break;
          }
        }
      } catch (e) {
        failed.add(sCash);
        await reportError(e, module: 'dashboard', operation: 'shift');
      }
    }

    final todayWithdrawals = <CashWithdrawal>[];
    if (paymentsOn) {
      try {
        final wSnap = await _db
            .collection('cash_withdrawals')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isEqualTo: todayIso)
            .get();
        for (final d in wSnap.docs) {
          todayWithdrawals.add(
            CashWithdrawal.fromMap({...d.data(), 'id': d.id}),
          );
        }
      } catch (e) {
        failed.add(sCash);
        await reportError(e, module: 'dashboard', operation: 'withdrawals');
      }
    }

    // Расходы кассы. Раньше дашборд их НЕ читал вовсе, из-за чего KPI «В кассе»
    // был завышен ровно на сумму расходов дня и не сходился с экраном кассы.
    final todayExpenses = <CashExpense>[];
    if (paymentsOn) {
      try {
        final eSnap = await _db
            .collection('cash_expenses')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isEqualTo: todayIso)
            .get();
        for (final d in eSnap.docs) {
          todayExpenses.add(CashExpense.fromMap({...d.data(), 'id': d.id}));
        }
      } catch (e) {
        failed.add(sCash);
        await reportError(e, module: 'dashboard', operation: 'expenses');
      }
    }

    // Единая формула кассы — та же, что на экране кассы и в дневном отчёте.
    final cash = CashSummary.of(
      shift: openShift,
      payments: todayPayments,
      refunds: todayRefunds,
      withdrawals: todayWithdrawals,
      expenses: todayExpenses,
    );

    // ── Приёмы за сегодня, по статусам ────────────────────────────────────────
    final visitsByStatus = <String, int>{};
    var visitsCount = 0;
    // Приёмы — модуль «Регистратура».
    if (receptionOn) {
      try {
        final vSnap = await _db
            .collection('visits')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('day', isEqualTo: todayIso)
            .get();
        for (final d in vSnap.docs) {
          final st = d.data()['status']?.toString() ?? kVisitAwaitingPayment;
          visitsByStatus[st] = (visitsByStatus[st] ?? 0) + 1;
          visitsCount++;
        }
      } catch (e) {
        failed.add(sVisits);
        await reportError(e, module: 'dashboard', operation: 'visits');
      }
    }

    // ── Счётчики и склад: ОДНОВРЕМЕННО ───────────────────────────────────────
    //
    // Пять независимых запросов шли друг за другом, и дашборд ждал сумму их
    // задержек. На мобильной связи это 1.5–3 секунды только на ожидании, при
    // том что ни один из них не нужен остальным. Теперь ждём самый медленный,
    // а не все по очереди: это главный экран директора, он открывается десятки
    // раз в день.
    //
    // `Future.wait` без `eagerError` — чтобы падение одного запроса не
    // отменяло остальные: каждый уже защищён своим try/catch внутри.
    //
    // Выключенный модуль даёт `null` без запроса; ниже он НЕ считается сбоем.
    final counts = await Future.wait<Object?>(<Future<Object?>>[
      _safeCount(
        _db
            .collection('patients')
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('created_at', isGreaterThanOrEqualTo: startTs),
      ),
      _safeCount(
        _db
            .collection('patients')
            .where('clinic_id', isEqualTo: ClinicScope.current),
      ),
      if (analysesOn)
        _safeCount(
          _db
              .collection('analyses')
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('created_at', isGreaterThanOrEqualTo: startTs),
        )
      else
        Future<Object?>.value(),
      if (fibroscanOn)
        _safeCount(
          _db
              .collection('fibroscan')
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('created_at', isGreaterThanOrEqualTo: startTs),
        )
      else
        Future<Object?>.value(),
      if (inventoryOn) _inventoryFlags() else Future<Object?>.value(),
    ]);

    final newPatientsToday = counts[0] as int?;
    final totalPatients = counts[1] as int?;
    final analysesToday = counts[2] as int?;
    final fibroscanToday = counts[3] as int?;
    final inv = counts[4] as ({int low, int expiry})?;
    final inventoryLow = inv?.low ?? 0;
    final inventoryExpiry = inv?.expiry ?? 0;
    if (inventoryOn && inv == null) failed.add(sInventory);

    // Чистая выручка = ВАЛОВЫЙ приход дня − возвраты дня.
    //
    // Раньше здесь стояло `revenueToday - cash.refunds`, и возврат вычитался
    // дважды: revenueToday накапливается только под `isPaid`, то есть
    // возвращённый платёж уже из неё выпал. Платёж 1000, возвращённый в тот же
    // день, показывал директору «Чистая выручка −1 000» при нуле по факту — и
    // расходился с экраном кассы, где всё сходилось.
    //
    // Возвраты берём по ДНЮ, а не из `cash`: при открытой смене CashSummary
    // сужает их до этой смены, а приход здесь считается за весь день — сводить
    // в одной формуле два разных охвата нельзя.
    final refundsToday = todayRefunds.fold<num>(0, (s, p) => s + p.total);
    final net = grossToday - refundsToday;
    final avgCheck = paidCountToday == 0 ? 0 : revenueToday / paidCountToday;

    if (newPatientsToday == null ||
        totalPatients == null ||
        (analysesOn && analysesToday == null) ||
        (fibroscanOn && fibroscanToday == null)) {
      failed.add(sCounts);
    }

    return DashboardData(
      revenueToday: revenueToday,
      grossToday: grossToday,
      refundsToday: refundsToday,
      netToday: net,
      // Ровно тот же CashSummary.inDrawer, что видит кассир: остаток на начало
      // + наличный приход − наличные возвраты − изъятия − наличные расходы.
      inDrawer: cash.inDrawer,
      hasOpenShift: cash.hasOpenShift,
      paymentsCountToday: paidCountToday,
      averageCheck: avgCheck,
      methodTotals: methodTotals,
      last7: [
        for (final d in days)
          DayRevenue(date: d, revenue: revByIso[_iso(d)] ?? 0),
      ],
      newPatientsToday: newPatientsToday,
      totalPatients: totalPatients,
      analysesToday: analysesToday,
      fibroscanToday: fibroscanToday,
      visitsCountToday: visitsCount,
      visitsByStatus: visitsByStatus,
      inventoryLowCount: inventoryLow,
      inventoryExpiryCount: inventoryExpiry,
      failedSections: failed,
      offModules: <String>{
        for (final m in kSourceModules)
          if (!on(m)) m,
      },
    );
  }

  /// Склад одним запросом: сколько позиций «мало» и сколько истекает.
  ///
  /// Возвращает `null` при сбое — вызывающий отметит раздел непрочитанным, а
  /// не покажет ноль. Ноль здесь означал бы «на складе всё в порядке».
  Future<({int low, int expiry})?> _inventoryFlags() async {
    try {
      final stock = await _warehouse.listWithStock();
      var low = 0;
      var expiry = 0;
      for (final s in stock) {
        if (s.low) low++;
        if (s.product.expired || s.product.expiringSoon) expiry++;
      }
      return (low: low, expiry: expiry);
    } catch (e) {
      await reportError(e, module: 'dashboard', operation: 'inventory');
      return null;
    }
  }

  /// Дешёвый `count()`; при недоступности агрегации — ограниченное чтение
  /// (потолок 1000). [q] — коллекция или запрос.
  ///
  /// Возвращает `null`, когда честного числа НЕТ: агрегация недоступна и
  /// чтение тоже, либо чтение упёрлось в потолок и «1000» на деле означает
  /// «тысяча и сколько-то ещё». Раньше в обоих случаях возвращался 0 и
  /// 1000 соответственно, и карточка «Всего пациентов» показывала цифру,
  /// на которую ссылались в разговоре с минздравом.
  Future<int?> _safeCount(Query<Map<String, dynamic>> q) async {
    try {
      final agg = await q.count().get();
      return agg.count ?? 0;
    } catch (e) {
      debugPrint('dashboard: count() фолбэк на чтение: $e');
      try {
        final snap = await q.limit(kCountFallbackCeiling).get();
        if (snap.docs.length >= kCountFallbackCeiling) {
          await reportError(
            e,
            module: 'dashboard',
            operation: 'count_fallback_ceiling',
          );
          return null;
        }
        return snap.docs.length;
      } catch (e2) {
        await reportError(e2, module: 'dashboard', operation: 'count_fallback');
        return null;
      }
    }
  }

  /// Потолок запасного подсчёта чтением.
  static const int kCountFallbackCeiling = 1000;

  /// Дата → ISO `YYYY-MM-DD` (формат хранения `day` по всей кассе/складу).
  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// Провайдер тонкого дашборд-репозитория. Переиспользует складской репозиторий
/// (только чтение) для алертов, свою БД — для остальных агрегатов.
final dashboardRepositoryProvider = Provider<DashboardRepository>(
  (ref) => DashboardRepository(
    FirebaseFirestore.instance,
    ref.watch(warehouseRepositoryProvider),
  ),
);

/// Агрегаты дашборда (keep-alive: считаются один раз и переиспользуются между
/// заходами на экран; обновляются через `ref.invalidate(dashboardProvider)`).
///
/// Сначала ЖДЁМ документ клиники, потом спрашиваем данные. Если начать
/// раньше (как `moduleOnProvider`, который до загрузки считает всё
/// включённым), запросы выключенных модулей ушли бы к правилам, получили
/// отказ и легли в журнал ошибок. Смена модулей у клиники (перечитанный
/// `currentClinicProvider`) пересобирает дашборд сама.
final dashboardProvider = FutureProvider<DashboardData>((ref) async {
  final repo = ref.watch(dashboardRepositoryProvider);
  final clinic = ref.watch(currentClinicProvider.future);
  Set<String>? modules;
  try {
    modules = (await clinic)?.modules;
  } catch (_) {
    // Документ клиники не прочитался — спрашиваем всё. Выключенный модуль
    // тогда честно покажется «не загрузилось», а не исчезнет молча. Сам
    // сбой чтения клиники сообщает оболочка приложения.
    modules = null;
  }
  return repo.load(modules: modules);
});

/// Выручка за один день графика (оплаченные платежи, созданные в этот день).
class DayRevenue {
  const DayRevenue({required this.date, required this.revenue});

  final DateTime date;
  final num revenue;
}

/// Снимок бизнес-показателей клиники за сегодня для директорского дашборда.
/// Все суммы — в KGS «сом».
class DashboardData {
  const DashboardData({
    required this.revenueToday,
    required this.grossToday,
    required this.refundsToday,
    required this.netToday,
    required this.inDrawer,
    required this.hasOpenShift,
    required this.paymentsCountToday,
    required this.averageCheck,
    required this.methodTotals,
    required this.last7,
    required this.newPatientsToday,
    required this.totalPatients,
    required this.analysesToday,
    required this.fibroscanToday,
    required this.visitsCountToday,
    required this.visitsByStatus,
    required this.inventoryLowCount,
    required this.inventoryExpiryCount,
    this.failedSections = const <String>{},
    this.offModules = const <String>{},
  });

  /// Модули клиники (ключи `kMod*`), разделы которых дашборд НЕ запрашивал:
  /// функция не подключена. Экран их не показывает вовсе — ни нулём (его
  /// прочли бы как «сегодня пусто»), ни «не загрузилось» (это не сбой).
  final Set<String> offModules;

  bool off(String module) => offModules.contains(module);

  /// Разделы, которые загрузить НЕ УДАЛОСЬ.
  ///
  /// Раньше сбой запроса деградировал в нули, и директор видел «Выручка
  /// сегодня: 0 сом» там, где на самом деле было «неизвестно». По такой цифре
  /// принимают решения — и делают вывод, что день пустой, когда он просто не
  /// прочитался. Экран обязан показать по этим разделам «нет данных», а не
  /// число.
  final Set<String> failedSections;

  bool failed(String section) => failedSections.contains(section);

  /// Σ ОПЛАЧЕННЫХ платежей, созданных сегодня (возвращённые исключены).
  ///
  /// Оставлено для среднего чека: он считается по тем чекам, что остались
  /// действующими. На KPI «Приход сегодня» идёт [grossToday] — та же величина,
  /// что у кассира и в отчёте за период.
  final num revenueToday;

  /// Валовый приход дня — Σ ВСЕХ платежей, включая позже возвращённые.
  ///
  /// Та же семантика, что у `CashSummary.grossIncome` и `PeriodReport.revenue`.
  /// Касса, дашборд и отчёты обязаны считать деньги одной формулой, иначе их
  /// нельзя сверить — а сверяют их каждый день.
  final num grossToday;

  /// Возвраты, оформленные сегодня (по `refund_day`).
  final num refundsToday;

  /// Чистая выручка = выручка − возвраты.
  final num netToday;

  /// Наличные в денежном ящике сейчас — `CashSummary.inDrawer`: остаток на
  /// начало смены + наличный приход − наличные возвраты − изъятия − наличные
  /// расходы. Считается ровно той же формулой, что на экране кассы.
  final num inDrawer;

  /// Открыта ли сейчас кассовая смена. Без неё [inDrawer] — не остаток в ящике,
  /// а движение наличных за день (остаток на начало неизвестен), и подпись KPI
  /// на дашборде меняется так же, как на экране кассы.
  final bool hasOpenShift;

  /// Число оплаченных платежей сегодня.
  final int paymentsCountToday;

  /// Средний чек = выручка / число оплаченных платежей (0, если платежей нет).
  final num averageCheck;

  /// Выручка сегодня по способам оплаты (`cash`/`card`/`transfer`).
  final Map<String, num> methodTotals;

  /// Выручка по дням за последние 7 дней (для графика, слева направо).
  final List<DayRevenue> last7;

  final int? newPatientsToday;
  final int? totalPatients;
  final int? analysesToday;
  final int? fibroscanToday;

  /// Всего приёмов сегодня.
  final int visitsCountToday;

  /// Приёмы сегодня по статусам (`awaiting_payment`/`paid`/`done`).
  final Map<String, int> visitsByStatus;

  /// Товаров «мало на складе» (остаток ≤ минимума).
  final int inventoryLowCount;

  /// Товаров с истекающим/истёкшим сроком годности.
  final int inventoryExpiryCount;

  /// Есть ли складские алерты (для карточки «Склад»).
  bool get hasInventoryAlerts =>
      inventoryLowCount > 0 || inventoryExpiryCount > 0;
}
