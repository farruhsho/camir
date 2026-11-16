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

    // Деньги — обязательные разделы: без них отчёта нет вообще, и сбой здесь
    // должен дойти до экрана исключением, а не нулями.
    final payments = await _ref
        .read(paymentsRepositoryProvider)
        .listForPeriod(range);
    if (payments.length >= kPeriodScanCeiling) truncated.add(sPayments);
    final refunds = await _ref
        .read(paymentsRepositoryProvider)
        .refundsForPeriod(range);
    if (refunds.length >= kPeriodScanCeiling) truncated.add(sRefunds);
    final expenses = await _ref
        .read(expensesRepositoryProvider)
        .listForPeriod(range);
    if (expenses.length >= kPeriodScanCeiling) truncated.add(sExpenses);

    final visits = await _safe<Visit>(
      () => _ref.read(visitRepositoryProvider).listForPeriod(range),
      sVisits,
      failed,
      truncated,
    );
    // Назначения и врачебные приёмы — необязательные разрезы: у роли может не
    // быть прав на них, и отчёт по деньгам не должен из-за этого падать. Но
    // пропуск называется вслух, а не подменяется нулём.
    final orders = await _safe<LabOrder>(
      () => _ref.read(ordersRepositoryProvider).listForPeriod(range),
      sOrders,
      failed,
      truncated,
    );
    final encounters = await _safe<Encounter>(
      () => _ref.read(encountersRepositoryProvider).listForPeriod(range),
      sEncounters,
      failed,
      truncated,
    );

    // Счета нужны ради скидок, данных при выставлении: без них строка
    // «Скидки за период» молчала о самом частом случае — рассрочке со скидкой.
    final invoices = await _safe<Invoice>(
      () => _ref.read(invoicesRepositoryProvider).listForPeriod(range),
      sInvoices,
      failed,
      truncated,
    );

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
