import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../encounters/data/encounters_repository.dart';
import '../../inventory/data/warehouse_repository.dart';
import '../../service_costing/data/service_materials_repository.dart';
import '../../service_costing/domain/service_material.dart';
import '../../inventory/domain/warehouse_movement.dart';
import '../../encounters/domain/encounter.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../payments/data/expenses_repository.dart';
import '../../payments/data/invoices_repository.dart';
import '../../payments/data/payments_repository.dart';
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/period_report.dart';
import '../../../core/utils/error_reporter.dart';
import '../../payments/domain/invoice.dart';
import '../../payments/domain/payment.dart';
import '../../payments/domain/cash_expense.dart';

final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) => ReportsRepository(ref),
);

/// Отчёт за выбранный период. Семейство по [DateRange] — смена периода
/// перечитывает данные, повторный выбор того же берётся из кэша.
///
/// Сначала ЖДЁМ документ клиники: разделы выключенных модулей не
/// запрашиваются вовсе (см. [ReportsRepository.build]), а до загрузки
/// клиники неизвестно, какие из них выключены.
final periodReportProvider = FutureProvider.autoDispose
    .family<PeriodReport, DateRange>((ref, range) async {
      final repo = ref.watch(reportsRepositoryProvider);
      final clinic = ref.watch(currentClinicProvider.future);
      Set<String>? modules;
      try {
        modules = (await clinic)?.modules;
      } catch (_) {
        // Документ клиники не прочитался — спрашиваем всё: выключенный
        // раздел тогда честно попадёт в «не загрузилось», а не исчезнет.
        modules = null;
      }
      return repo.build(range, modules: modules);
    });

/// Сборка отчёта за период из существующих коллекций.
///
/// Своих данных не хранит и агрегатов не пишет: всё считается на лету из
/// платежей, расходов, приёмов, назначений и врачебных приёмов. Для объёмов
/// одного центра этого достаточно; предрасчёт понадобится, только когда
/// периодные выборки перестанут укладываться в один запрос.
class ReportsRepository {
  ReportsRepository(this._ref);

  final Ref _ref;

  /// Названия разделов — ключи для [PeriodReport.failedSections] и
  /// [PeriodReport.truncatedSections].
  static const String sPayments = 'платежи';
  static const String sRefunds = 'возвраты';
  static const String sExpenses = 'расходы';
  static const String sVisits = 'приёмы';
  static const String sOrders = 'назначения';
  static const String sEncounters = 'приёмы врача';
  static const String sStock = 'склад';
  static const String sMaterials = 'нормы расхода';
  static const String sInvoices = 'счета (скидки)';

  /// [modules] — работающие модули клиники; `null` — документ клиники не
  /// прочитан, и тогда спрашиваем все разделы, как до появления модулей.
  ///
  /// Раздел выключенного модуля НЕ запрашивается: правила Firestore закрывают
  /// его коллекцию, и отчёт кричал бы «не загрузилось» о том, чего клиника не
  /// покупала. Он возвращается пустым и не попадает ни в `failed`, ни в
  /// `truncated`; экран его не показывает (см. `ReportsScreen`).
  Future<PeriodReport> build(DateRange range, {Set<String>? modules}) async {
    bool on(String m) => modules == null || modules.contains(m);
    final paymentsOn = on(kModPayments);

    // Что не прочиталось и что прочиталось не целиком. Пустой раздел и
    // непрочитанный раздел выглядят на экране одинаково, если об этом молчать.
    final failed = <String>{};
    final truncated = <String>{};

    Future<List<T>> none<T>() async => <T>[];

    // ВСЕ РАЗДЕЛЫ ЧИТАЮТСЯ ОДНОВРЕМЕННО.
    //
    // Раньше восемь выборок шли друг за другом, и отчёт за месяц ждал сумму
    // их задержек: на мобильной связи это десятки секунд при том, что ни один
    // раздел не нужен другому. Теперь ждём самый медленный.
    //
    // Обязательные разделы (деньги) по-прежнему роняют отчёт исключением:
    // отчёт без выручки — не отчёт. Необязательные идут через `_safe` и
    // называют себя в `failed`, а не подменяются нулями. Без модуля «Касса»
    // денежных разделов нет вовсе — отчёт состоит из остальных.
    final results = await Future.wait<Object?>(<Future<Object?>>[
      paymentsOn
          ? _ref.read(paymentsRepositoryProvider).listForPeriod(range)
          : none<Payment>(),
      paymentsOn
          ? _ref.read(paymentsRepositoryProvider).refundsForPeriod(range)
          : none<Payment>(),
      paymentsOn
          ? _ref.read(expensesRepositoryProvider).listForPeriod(range)
          : none<CashExpense>(),
      on(kModReception)
          ? _safe<Visit>(
              () => _ref.read(visitRepositoryProvider).listForPeriod(range),
              sVisits,
              failed,
              truncated,
            )
          : none<Visit>(),
      on(kModOrders)
          ? _safe<LabOrder>(
              () => _ref.read(ordersRepositoryProvider).listForPeriod(range),
              sOrders,
              failed,
              truncated,
            )
          : none<LabOrder>(),
      on(kModEncounters)
          ? _safe<Encounter>(
              () =>
                  _ref.read(encountersRepositoryProvider).listForPeriod(range),
              sEncounters,
              failed,
              truncated,
            )
          : none<Encounter>(),
      // Счета — модуль «Долги»: из них берутся скидки, выданные при
      // выставлении счёта.
      on(kModDebts)
          ? _safe<Invoice>(
              () => _ref.read(invoicesRepositoryProvider).listForPeriod(range),
              sInvoices,
              failed,
              truncated,
            )
          : none<Invoice>(),
    ]);

    final payments = results[0] as List<Payment>;
    final refunds = results[1] as List<Payment>;
    final expenses = results[2] as List<CashExpense>;
    final visits = results[3] as List<Visit>;
    final orders = results[4] as List<LabOrder>;
    final encounters = results[5] as List<Encounter>;
    final invoices = results[6] as List<Invoice>;

    if (payments.length >= kPeriodScanCeiling) truncated.add(sPayments);
    if (refunds.length >= kPeriodScanCeiling) truncated.add(sRefunds);
    if (expenses.length >= kPeriodScanCeiling) truncated.add(sExpenses);

    // Себестоимость израсходованного — модуль «Склад».
    final stock = on(kModInventory)
        ? await _safe<WarehouseMovement>(
            () => _ref.read(warehouseRepositoryProvider).listForPeriod(range),
            sStock,
            failed,
            truncated,
          )
        : const <WarehouseMovement>[];

    // Нормы расхода и цены товаров — для маржи по услуге. Разрез
    // необязательный: без склада и норм отчёт по деньгам остаётся полным.
    //
    // Маржа — модуль «Нормы расхода» (он сам требует «Склад»), и считается она
    // от выручки по услугам: без «Кассы» её не из чего строить, и нормы
    // читать незачем.
    var materials = const <ServiceMaterial>[];
    Map<String, num> unitCosts = const <String, num>{};
    if (paymentsOn && on(kModCosting)) {
      materials = await _safe<ServiceMaterial>(
        () => _ref.read(serviceMaterialsRepositoryProvider).list(),
        sMaterials,
        failed,
        truncated,
      );
      try {
        unitCosts = await _ref
            .read(serviceMaterialsRepositoryProvider)
            .unitCosts();
      } catch (e) {
        failed.add(sMaterials);
        await reportError(e, module: 'reports', operation: 'unit_costs');
      }
    }

    return buildPeriodReport(
      range: range,
      payments: payments,
      refunds: refunds,
      expenses: expenses,
      visits: visits,
      orders: orders,
      encounters: encounters,
      stockMovements: stock,
      materials: materials,
      unitCostOf: (productId) => unitCosts[productId],
      invoices: invoices,
      failedSections: failed,
      truncatedSections: truncated,
      // Без «Кассы» приёмы в `awaiting_payment` подписываются
      // «Зарегистрирован», как в регистратуре и на дашборде: строка «Ожидает
      // оплаты» уходила в xlsx и читалась как долг.
      paymentsOn: paymentsOn,
    );
  }

  /// Необязательный раздел: сбой не роняет отчёт, но и не прячется.
  ///
  /// Пустой список как результат ошибки неотличим на экране от «данных в
  /// периоде не было». Поэтому имя раздела попадает в [failed] и доходит до
  /// экрана словами; журнал ошибок — не замена этому, в отчёт никто не
  /// заглядывает через журнал.
  Future<List<T>> _safe<T>(
    Future<List<T>> Function() load,
    String what,
    Set<String> failed,
    Set<String> truncated,
  ) async {
    try {
      final out = await load();
      if (out.length >= kPeriodScanCeiling) truncated.add(what);
      return out;
    } catch (e) {
      failed.add(what);
      await reportError(e, module: 'reports', operation: 'section_$what');
      return <T>[];
    }
  }
}
