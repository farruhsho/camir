import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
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
final periodReportProvider = FutureProvider.autoDispose
    .family<PeriodReport, DateRange>(
      (ref, range) => ref.watch(reportsRepositoryProvider).build(range),
    );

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

  Future<PeriodReport> build(DateRange range) async {
    // Что не прочиталось и что прочиталось не целиком. Пустой раздел и
    // непрочитанный раздел выглядят на экране одинаково, если об этом молчать.
    final failed = <String>{};
    final truncated = <String>{};

    // ВСЕ РАЗДЕЛЫ ЧИТАЮТСЯ ОДНОВРЕМЕННО.
    //
    // Раньше восемь выборок шли друг за другом, и отчёт за месяц ждал сумму
    // их задержек: на мобильной связи это десятки секунд при том, что ни один
    // раздел не нужен другому. Теперь ждём самый медленный.
    //
    // Обязательные разделы (деньги) по-прежнему роняют отчёт исключением:
    // отчёт без выручки — не отчёт. Необязательные идут через `_safe` и
    // называют себя в `failed`, а не подменяются нулями.
    final results = await Future.wait<Object?>(<Future<Object?>>[
      _ref.read(paymentsRepositoryProvider).listForPeriod(range),
      _ref.read(paymentsRepositoryProvider).refundsForPeriod(range),
      _ref.read(expensesRepositoryProvider).listForPeriod(range),
      _safe<Visit>(
        () => _ref.read(visitRepositoryProvider).listForPeriod(range),
        sVisits,
        failed,
        truncated,
      ),
      _safe<LabOrder>(
        () => _ref.read(ordersRepositoryProvider).listForPeriod(range),
        sOrders,
        failed,
        truncated,
      ),
      _safe<Encounter>(
        () => _ref.read(encountersRepositoryProvider).listForPeriod(range),
        sEncounters,
        failed,
        truncated,
      ),
      _safe<Invoice>(
        () => _ref.read(invoicesRepositoryProvider).listForPeriod(range),
        sInvoices,
        failed,
        truncated,
      ),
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

    final stock = await _safe<WarehouseMovement>(
      () => _ref.read(warehouseRepositoryProvider).listForPeriod(range),
      sStock,
      failed,
      truncated,
    );

    // Нормы расхода и цены товаров — для маржи по услуге. Разрез
    // необязательный: без склада и норм отчёт по деньгам остаётся полным.
    final materials = await _safe<ServiceMaterial>(
      () => _ref.read(serviceMaterialsRepositoryProvider).list(),
      sMaterials,
      failed,
      truncated,
    );
    Map<String, num> unitCosts = const <String, num>{};
    try {
      unitCosts = await _ref
          .read(serviceMaterialsRepositoryProvider)
          .unitCosts();
    } catch (e) {
      failed.add(sMaterials);
      await reportError(e, module: 'reports', operation: 'unit_costs');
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
