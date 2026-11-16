import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../../payments/data/payments_repository.dart';
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/period_report.dart';
import '../../../core/utils/error_reporter.dart';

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

  Future<PeriodReport> build(DateRange range) async {
    final payments = await _ref
        .read(paymentsRepositoryProvider)
        .listForPeriod(range);
    final refunds = await _ref
        .read(paymentsRepositoryProvider)
        .refundsForPeriod(range);
    final expenses = await _ref
        .read(expensesRepositoryProvider)
        .listForPeriod(range);
    final visits = await _safe<Visit>(
      () => _ref.read(visitRepositoryProvider).listForPeriod(range),
      'приёмы',
    );
    // Назначения и врачебные приёмы — необязательные разрезы: у роли может не
    // быть прав на них, и отчёт по деньгам не должен из-за этого падать.
    final orders = await _safe<LabOrder>(
      () => _ref.read(ordersRepositoryProvider).listForPeriod(range),
      'назначения',
    );
    final encounters = await _safe<Encounter>(
      () => _ref.read(encountersRepositoryProvider).listForPeriod(range),
      'приёмы врача',
    );

    final stock = await _safe<WarehouseMovement>(
      () => _ref.read(warehouseRepositoryProvider).listForPeriod(range),
      'склад',
    );

    // Нормы расхода и цены товаров — для маржи по услуге. Разрез
    // необязательный: без склада и норм отчёт по деньгам остаётся полным.
    final materials = await _safe<ServiceMaterial>(
      () => _ref.read(serviceMaterialsRepositoryProvider).list(),
      'нормы расхода',
    );
    Map<String, num> unitCosts = const <String, num>{};
    try {
      unitCosts = await _ref
          .read(serviceMaterialsRepositoryProvider)
          .unitCosts();
    } catch (e) {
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
    );
  }

  /// Секция, которой нет прав или которая упала, деградирует до пустого списка
  /// — но факт пропуска попадает в лог, а не прячется.
  Future<List<T>> _safe<T>(Future<List<T>> Function() load, String what) async {
    try {
      return await load();
    } catch (e) {
      await reportError(e, module: 'reports', operation: 'section_$what');
      return <T>[];
    }
  }
}
