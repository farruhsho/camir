import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/date_range.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../../encounters/data/encounters_repository.dart';
import '../../finance/data/finance_load.dart'
    show FinanceLoad, FinanceUnavailable, canReadStaffNames;
import '../../finance/data/finance_repository.dart';
import '../../finance/domain/finance_ledger.dart' show kSecVisits;
import '../../inventory/data/warehouse_repository.dart';
import '../../service_costing/data/service_materials_repository.dart';
import '../../service_costing/domain/service_material.dart';
import '../../inventory/domain/warehouse_movement.dart';
import '../../encounters/domain/encounter.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/period_report.dart';
import '../../../core/utils/error_reporter.dart';

final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) => ReportsRepository(ref),
);

/// Отчёт за выбранный период. Семейство по [DateRange] — смена периода
/// перечитывает данные, повторный выбор того же берётся из кэша.
///
/// Сначала ЖДЁМ документ клиники: разделы выключенных модулей не
/// запрашиваются вовсе (см. [ReportsRepository.build]), а до загрузки
/// клиники неизвестно, какие из них выключены. Права сотрудника решают,
/// какие разделы «нет доступа» — их тоже не запрашиваем.
final periodReportProvider = FutureProvider.autoDispose
    .family<PeriodReport, DateRange>((ref, range) async {
      final repo = ref.watch(reportsRepositoryProvider);
      final user = ref.watch(authControllerProvider.select((s) => s.user));
      final clinicF = ref.watch(currentClinicProvider.future);
      Clinic? clinic;
      Set<String>? modules;
      try {
        clinic = await clinicF;
        modules = clinic?.modules;
      } catch (_) {
        // Документ клиники не прочитался — спрашиваем всё: выключенный
        // раздел тогда честно попадёт в «не загрузилось», а не исчезнет.
        modules = null;
      }
      return repo.build(
        range,
        modules: modules,
        clinic: clinic,
        can: (p) => user?.can(p) ?? false,
      );
    });

/// Сборка отчёта за период из существующих коллекций.
///
/// Своих данных не хранит и агрегатов не пишет. ДЕНЬГИ читает загрузчиком
/// «Финансов» ([FinanceRepository.load]) и считает единым расчётом —
/// поэтому «Поступило», «Возвраты», «Расходы» и «Результат» здесь те же,
/// что в «Финансах» и в кассе. Раньше отчёт читал платежи, возвраты и
/// расходы сам и считал своей формулой: частичных возвратов она не видела,
/// а сверить её с кассой можно было только «на глаз».
class ReportsRepository {
  ReportsRepository(this._ref);

  final Ref _ref;

  /// Названия разделов — ключи для [PeriodReport.failedSections],
  /// [PeriodReport.truncatedSections] и [PeriodReport.deniedSections].
  static const String sMoney = 'деньги (касса)';
  static const String sVisits = 'приёмы';
  static const String sOrders = 'назначения';
  static const String sEncounters = 'приёмы врача';
  static const String sStock = 'склад';
  static const String sMaterials = 'нормы расхода';

  /// Право на каждый раздел — то же, что проверяют правила Firestore для
  /// его коллекции. Раздел без права НЕ запрашивается: правила всё равно
  /// отказали бы, а отказ выглядел бы как «не загрузилось». Себестоимость и
  /// маржа читают цены партий, а их правила отдают по `inventory.read`.
  static const Map<String, String> kSectionPermissions = <String, String>{
    sMoney: 'payments.read',
    sVisits: 'visits.read',
    sOrders: 'orders.read',
    sEncounters: 'encounters.read',
    sStock: 'inventory.read',
    sMaterials: 'inventory.read',
  };

  /// [modules] — работающие модули клиники; `null` — документ клиники не
  /// прочитан, и тогда спрашиваем все разделы, как до появления модулей.
  /// [can] — право вошедшего сотрудника.
  ///
  /// Раздел выключенного модуля НЕ запрашивается и не показывается.
  /// Раздел, на который нет права, — тоже не запрашивается, но называется в
  /// [PeriodReport.deniedSections] («нет доступа»), а не в сбоях.
  Future<PeriodReport> build(
    DateRange range, {
    Set<String>? modules,
    Clinic? clinic,
    required bool Function(String permission) can,
  }) async {
    bool on(String m) => modules == null || modules.contains(m);
    final paymentsOn = on(kModPayments);

    // Что не прочиталось, что прочиталось не целиком и на что нет права.
    // Пустой раздел и непрочитанный раздел выглядят на экране одинаково,
    // если об этом молчать.
    final failed = <String>{};
    final truncated = <String>{};
    final denied = <String>{};

    /// Раздел включён у клиники — запрашивать ли его у этого сотрудника.
    bool allowed(String section, bool moduleOn) {
      if (!moduleOn) return false;
      if (can(kSectionPermissions[section]!)) return true;
      denied.add(section);
      return false;
    }

    Future<List<T>> none<T>() async => <T>[];

    final moneyOn = paymentsOn && allowed(sMoney, true);
    final visitsOn = allowed(sVisits, on(kModReception));
    // Приёмы периода читает и загрузчик денег (пациенты, «ждёт оплаты»):
    // берём их оттуда, а не вторым запросом. Отдельно — только без денег.
    final visitsViaMoney = moneyOn && visitsOn;

    // ВСЕ РАЗДЕЛЫ ЧИТАЮТСЯ ОДНОВРЕМЕННО: отчёт за месяц ждёт самый медленный
    // раздел, а не сумму задержек.
    final moneyF = moneyOn
        ? _loadMoney(range, clinic: clinic, modules: modules, can: can)
        : Future<_Money>.value(const _Money());
    final results = await Future.wait<Object?>(<Future<Object?>>[
      (visitsOn && !visitsViaMoney)
          ? _safe<Visit>(
              () => _ref.read(visitRepositoryProvider).listForPeriod(range),
              sVisits,
              failed,
              truncated,
            )
          : none<Visit>(),
      allowed(sOrders, on(kModOrders))
          ? _safe<LabOrder>(
              () => _ref.read(ordersRepositoryProvider).listForPeriod(range),
              sOrders,
              failed,
              truncated,
            )
          : none<LabOrder>(),
      allowed(sEncounters, on(kModEncounters))
          ? _safe<Encounter>(
              () =>
                  _ref.read(encountersRepositoryProvider).listForPeriod(range),
              sEncounters,
              failed,
              truncated,
            )
          : none<Encounter>(),
      // Себестоимость израсходованного — модуль «Склад».
      allowed(sStock, on(kModInventory))
          ? _safe<WarehouseMovement>(
              () => _ref.read(warehouseRepositoryProvider).listForPeriod(range),
              sStock,
              failed,
              truncated,
            )
          : none<WarehouseMovement>(),
    ]);
    final money = await moneyF;

    var visits = results[0] as List<Visit>;
    final orders = results[1] as List<LabOrder>;
    final encounters = results[2] as List<Encounter>;
    final stock = results[3] as List<WarehouseMovement>;

    if (moneyOn && money.error) failed.add(sMoney);
    if (visitsViaMoney) {
      final load = money.load;
      if (load == null) {
        // Деньги не загрузились — приёмы читаем сами, иначе их сбой денег
        // утянул бы с собой раздел, который от кассы не зависит.
        visits = await _safe<Visit>(
          () => _ref.read(visitRepositoryProvider).listForPeriod(range),
          sVisits,
          failed,
          truncated,
        );
      } else {
        final c = load.input.completeness;
        visits = load.input.visits;
        if (c.isFailed(kSecVisits)) failed.add(sVisits);
        if (c.isTruncated(kSecVisits)) truncated.add(sVisits);
      }
    }

    // Нормы расхода и цены товаров — для маржи по услуге. Разрез
    // необязательный: без склада и норм отчёт по деньгам остаётся полным.
    // Маржа строится от оказанных услуг: без денег её не из чего строить.
    var materials = const <ServiceMaterial>[];
    Map<String, num> unitCosts = const <String, num>{};
    if (money.load != null && allowed(sMaterials, on(kModCosting))) {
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
      money: money.load?.input,
      visits: visits,
      orders: orders,
      encounters: encounters,
      stockMovements: stock,
      materials: materials,
      unitCostOf: (productId) => unitCosts[productId],
      failedSections: failed,
      truncatedSections: truncated,
      deniedSections: denied,
      // Без «Кассы» приёмы в `awaiting_payment` подписываются
      // «Зарегистрирован», как в регистратуре и на дашборде: строка «Ожидает
      // оплаты» уходила в xlsx и читалась как долг.
      paymentsOn: paymentsOn,
      // Денег нет по причине — словами. Нет доступа — отдельно
      // (deniedSections), сбой — «не загрузилось», устройство данных — текст
      // загрузчика.
      moneyUnavailable: !paymentsOn
          ? null
          : !moneyOn
          ? kReportsMoneyDenied
          : money.unavailable ?? (money.error ? kReportsMoneyFailed : null),
      moneyNotes: <String>[...?money.load?.allNotes, ...?money.load?.info],
    );
  }

  /// Деньги периода — загрузчиком «Финансов» по текущей клинике.
  Future<_Money> _loadMoney(
    DateRange range, {
    Clinic? clinic,
    Set<String>? modules,
    required bool Function(String) can,
  }) async {
    bool on(String m) => modules == null || modules.contains(m);
    final clinicId = ClinicScope.current;
    if (clinicId == null || clinicId.isEmpty) {
      return const _Money(
        unavailable: 'Клиника сессии не определена — войдите заново.',
      );
    }
    final query = FinanceQuery(range, <FinanceSources>[
      FinanceSources(
        clinicId: clinicId,
        clinicName: clinic?.name,
        debts: on(kModDebts),
        reception: on(kModReception),
        visitsRead: can('visits.read'),
        // Без права на справочник `specialists` запрос получил бы отказ
        // правил и ушёл бы в журнал ошибок как сбой: имена заменяются
        // подписью «Сотрудник · хвост uid».
        staffNames: canReadStaffNames(can),
      ),
    ]);
    try {
      return _Money(
        load: await _ref.read(financeRepositoryProvider).load(query),
      );
    } on FinanceUnavailable catch (e) {
      return _Money(unavailable: e.message);
    } catch (e, st) {
      unawaited(
        reportError(e, module: 'reports', operation: 'money', stack: st),
      );
      return const _Money(error: true);
    }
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

/// Итог загрузки денег: загружено, «показать нельзя» словами или сбой.
class _Money {
  const _Money({this.load, this.unavailable, this.error = false});

  final FinanceLoad? load;
  final String? unavailable;
  final bool error;
}

/// Денег в отчёте нет: у сотрудника нет права видеть кассу.
const String kReportsMoneyDenied =
    'Нет доступа к денежным показателям — их видят сотрудники с доступом к '
    'кассе. Остальные разделы отчёта — ниже.';

/// Денежные показатели не загрузились.
const String kReportsMoneyFailed =
    'Денежные показатели не загрузились — нажмите «Обновить». Это НЕ ноль.';
