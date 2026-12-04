import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModCosting, kModInventory;
import '../../../core/auth/module_access.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/utils/error_reporter.dart';
import '../../auth/application/auth_controller.dart';
import '../../inventory/domain/stock_batch.dart';
import '../../payments/domain/service_item.dart'
    show readServicePrice, readServicePriceFixed;
import '../../service_costing/domain/service_material.dart';
import '../domain/service_contribution.dart';

/// Ленивая загрузка того, что отчёт 15 «Прибыльность услуг» читает сверх
/// общего загрузчика финансов: нормы расхода, цены склада, ставки врачей и
/// текущие названия прайса.
///
/// ЗАЧЕМ ЛЕНИВО И ПО ИСТОЧНИКАМ.
///  * Читается, только когда открыт отчёт 15 (как журнал для «Аудита
///    действий»): остальным четырнадцати отчётам это не нужно, а партии
///    склада и профили сотрудников — коллекции без даты.
///  * Каждый источник — со СВОИМ состоянием: без права на склад процент
///    врачам всё равно посчитан, без права на ставки видны расходники.
///    Один общий «не загрузилось» спрятал бы, что именно и почему.
///  * Право проверяется ДО запроса, ровно условием правил: запрос без права
///    правила отклонили бы целиком, а отказ ушёл бы в журнал ошибок как
///    сбой (так уже было со справочником имён — см. `canReadStaffNames`).
///    Граница — правила; здесь только «не спрашивать того, чего не дадут».
///  * Режим «Все клиники» не читается вовсе: нормы, цены и ставки у каждой
///    клиники свои, а приложить нормы текущей клиники к чекам другой значило
///    бы выдумать.
///  * Выборки ограничены потолком [kPeriodScanCeiling]: коллекции без даты
///    растут без предела (старая «Маржа» читала партии целиком). Упор в
///    потолок — «прочитано не всё» ([KpiSourceState.truncated]), и отчёт
///    говорит, что из этого следует.

/// Ключ загрузки: клиника и режим «все клиники».
class ServiceKpiQuery {
  const ServiceKpiQuery({
    required this.clinicId,
    this.allClinics = false,
    this.catalogOnly = false,
  });

  final String clinicId;
  final bool allClinics;

  /// Читать только прайс — отчёту 16 «Отклонение цены от прайса» нормы,
  /// партии склада и ставки не нужны, а это коллекции без даты.
  final bool catalogOnly;

  @override
  bool operator ==(Object other) =>
      other is ServiceKpiQuery &&
      other.clinicId == clinicId &&
      other.allClinics == allClinics &&
      other.catalogOnly == catalogOnly;

  @override
  int get hashCode => Object.hash(clinicId, allClinics, catalogOnly);
}

/// Что читать: у каждого источника — [KpiSourceState.loaded] (читать) или
/// уже известное состояние без запроса (нет права, модуль выключен, «все
/// клиники»).
class ServiceKpiPlan {
  const ServiceKpiPlan({
    required this.norms,
    required this.prices,
    required this.rates,
    required this.catalog,
  });

  final KpiSourceState norms;
  final KpiSourceState prices;
  final KpiSourceState rates;
  final KpiSourceState catalog;
}

/// Решает до запроса, что можно читать пользователю с правами [can].
///
/// Условия — те же, что в `firestore.rules`:
///  * нормы (`service_materials`): модуль «Нормы расхода» (он требует
///    «Склад»); право — `inventory.read` (правила пускают и с
///    `services.read`, но без цен склада нормы ничего не дают, а цены —
///    только с `inventory.read`);
///  * цены (`stock_batches`): `inventory.read` и модуль «Склад»; при
///    выключенных нормах не читаются — считать по ним нечего;
///  * ставки (`staff`): `payroll.manage` или `dashboard.view` (решение D-2:
///    кассе ставки врачей не открываются) или владелец платформы;
///  * прайс (`services`): `services.read` или `payments.create`.
ServiceKpiPlan planServiceKpi({
  required bool Function(String perm) can,
  required bool isPlatformAdmin,
  required bool inventoryOn,
  required bool costingOn,
  required bool allClinics,
}) {
  if (allClinics) {
    return const ServiceKpiPlan(
      norms: KpiSourceState.allClinics,
      prices: KpiSourceState.allClinics,
      rates: KpiSourceState.allClinics,
      catalog: KpiSourceState.allClinics,
    );
  }
  final stock = can('inventory.read');
  final KpiSourceState norms;
  final KpiSourceState prices;
  if (!inventoryOn || !costingOn) {
    norms = KpiSourceState.moduleOff;
    prices = KpiSourceState.moduleOff;
  } else if (!stock) {
    norms = KpiSourceState.denied;
    prices = KpiSourceState.denied;
  } else {
    norms = KpiSourceState.loaded;
    prices = KpiSourceState.loaded;
  }
  return ServiceKpiPlan(
    norms: norms,
    prices: prices,
    rates: can('payroll.manage') || can('dashboard.view') || isPlatformAdmin
        ? KpiSourceState.loaded
        : KpiSourceState.denied,
    catalog: can('services.read') || can('payments.create')
        ? KpiSourceState.loaded
        : KpiSourceState.denied,
  );
}

/// Документ выборки: id и поля.
typedef KpiDoc = ({String id, Map<String, dynamic> data});

/// Чтение коллекции [collection] клиники [clinicId] не больше [limit]
/// документов.
abstract interface class ServiceKpiReader {
  Future<List<KpiDoc>> query(String collection, String clinicId, int limit);
}

/// Чтение из Firestore. Только равенство по `clinic_id` и лимит — такой
/// запрос не требует составного индекса (`firestore.indexes.json` не
/// меняется), а правило каждой коллекции проверяет именно `clinic_id`.
class FirestoreServiceKpiReader implements ServiceKpiReader {
  const FirestoreServiceKpiReader(this._db);

  final FirebaseFirestore _db;

  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async {
    final snap = await _db
        .collection(collection)
        .where('clinic_id', isEqualTo: clinicId)
        .limit(limit)
        .get();
    return <KpiDoc>[for (final d in snap.docs) (id: d.id, data: d.data())];
  }
}

final serviceKpiReaderProvider = Provider<ServiceKpiReader>(
  (ref) => FirestoreServiceKpiReader(FirebaseFirestore.instance),
);

/// Читает источники по плану [plan]. Сбой одного источника — его состояние
/// [KpiSourceState.failed], остальные читаются; [onError] — куда сообщить
/// пережитый сбой (без данных документов).
Future<ServiceKpiSources> loadServiceKpiSources(
  ServiceKpiPlan plan, {
  required String clinicId,
  required ServiceKpiReader reader,
  void Function(Object error, StackTrace stack, String what)? onError,
  int ceiling = kPeriodScanCeiling,
}) async {
  /// Читает [collection], если план велит; иначе — состояние плана.
  Future<(KpiSourceState, List<KpiDoc>)> read(
    KpiSourceState planned,
    String collection,
  ) async {
    if (planned != KpiSourceState.loaded || clinicId.isEmpty) {
      return (
        planned == KpiSourceState.loaded ? KpiSourceState.failed : planned,
        const <KpiDoc>[],
      );
    }
    try {
      final docs = await reader.query(collection, clinicId, ceiling + 1);
      if (docs.length > ceiling) {
        return (KpiSourceState.truncated, docs.sublist(0, ceiling));
      }
      return (KpiSourceState.loaded, docs);
    } catch (e, s) {
      onError?.call(e, s, collection);
      return (KpiSourceState.failed, const <KpiDoc>[]);
    }
  }

  final results = await Future.wait(<Future<(KpiSourceState, List<KpiDoc>)>>[
    read(plan.norms, 'service_materials'),
    read(plan.prices, 'stock_batches'),
    read(plan.rates, 'staff'),
    read(plan.catalog, 'services'),
  ]);
  final (normsState, normsDocs) = results[0];
  final (pricesState, batchDocs) = results[1];
  final (ratesState, staffDocs) = results[2];
  final (catalogState, serviceDocs) = results[3];

  return ServiceKpiSources(
    norms: normsState,
    materials: <ServiceMaterial>[for (final d in normsDocs) _material(d)],
    prices: pricesState,
    unitCosts: unitCostsOf(batchDocs),
    rates: ratesState,
    staffRates: <String, num?>{
      for (final d in staffDocs) d.id: d.data['salary_percent'] as num?,
    },
    staffNames: <String, String>{
      for (final d in staffDocs)
        if ((d.data['full_name'] as String?)?.trim().isNotEmpty ?? false)
          d.id: (d.data['full_name'] as String).trim(),
    },
    catalog: catalogState,
    serviceNames: <String, String>{
      for (final d in serviceDocs)
        if ((d.data['name'] as String?)?.trim().isNotEmpty ?? false)
          d.id: (d.data['name'] as String).trim(),
    },
    servicePrices: <String, num?>{
      for (final d in serviceDocs) d.id: readServicePrice(d.data['price']),
    },
    serviceActive: <String, bool>{
      for (final d in serviceDocs) d.id: d.data['active'] != false,
    },
    serviceReferrals: <String, String?>{
      for (final d in serviceDocs) d.id: _referralOf(d.data['referral']),
    },
    servicePriceFixed: <String, bool>{
      for (final d in serviceDocs)
        d.id: readServicePriceFixed(d.data['price_fixed']),
    },
  );
}

/// Ключ направления услуги: непустая строка или `null` («без
/// направления»). Не строка — тоже `null`: правила пишут сюда только
/// строку, а число из ручной правки в консоли ключом направления не станет.
String? _referralOf(Object? raw) {
  final s = raw is String ? raw.trim() : '';
  return s.isEmpty ? null : s;
}

ServiceMaterial _material(KpiDoc d) => ServiceMaterial(
  id: d.id,
  serviceId: (d.data['service_id'] as String?) ?? '',
  productId: (d.data['product_id'] as String?) ?? '',
  productName: (d.data['product_name'] as String?) ?? 'товар',
  qtyPerService: (d.data['qty_per_service'] as num?) ?? 0,
  unit: d.data['unit'] as String?,
  note: d.data['note'] as String?,
);

/// Цена единицы по товарам — средневзвешенная по остаткам партий с ценой
/// ([averageUnitCost]), как у старой «Маржи» и карточки товара. Товара без
/// цены в карте нет вовсе: «нет ключа» — цена неизвестна, а не ноль.
Map<String, num> unitCostsOf(List<KpiDoc> batches) {
  final byProduct = <String, List<StockBatch>>{};
  for (final d in batches) {
    final productId = (d.data['product_id'] as String?) ?? '';
    if (productId.isEmpty) continue;
    final qty = (d.data['qty'] as num?) ?? 0;
    (byProduct[productId] ??= <StockBatch>[]).add(
      StockBatch(
        id: d.id,
        productId: productId,
        qty: qty,
        remaining: (d.data['remaining'] as num?) ?? qty,
        unitCost: d.data['unit_cost'] as num?,
        expiry: d.data['expiry'] as String?,
        date: (d.data['date'] as String?) ?? '',
      ),
    );
  }
  return <String, num>{
    for (final e in byProduct.entries)
      if (averageUnitCost(e.value) != null) e.key: averageUnitCost(e.value)!,
  };
}

/// Источники вклада для отчёта 15 — только пока он открыт (autoDispose).
///
/// Модули — по документу клиники сессии ([moduleOnProvider]); пока он не
/// загружен, модуль считается включённым, как у меню: граница — правила, и
/// отказ по выключенному модулю отчёт покажет как «не загрузилось».
final serviceKpiSourcesProvider = FutureProvider.autoDispose
    .family<ServiceKpiSources, ServiceKpiQuery>((ref, q) async {
      final user = ref.watch(authControllerProvider).user;
      if (user == null) {
        return const ServiceKpiSources(
          norms: KpiSourceState.denied,
          prices: KpiSourceState.denied,
          rates: KpiSourceState.denied,
          catalog: KpiSourceState.denied,
        );
      }
      final full = planServiceKpi(
        can: user.can,
        isPlatformAdmin: user.isPlatformAdmin,
        inventoryOn: ref.watch(moduleOnProvider(kModInventory)),
        costingOn: ref.watch(moduleOnProvider(kModCosting)),
        allClinics: q.allClinics,
      );
      // Только прайс: остальные источники не читаются вовсе (их состояние —
      // «не загружались», отчёт 16 их и не смотрит).
      final plan = q.catalogOnly
          ? ServiceKpiPlan(
              norms: KpiSourceState.notLoaded,
              prices: KpiSourceState.notLoaded,
              rates: KpiSourceState.notLoaded,
              catalog: full.catalog,
            )
          : full;
      return loadServiceKpiSources(
        plan,
        clinicId: q.clinicId,
        reader: ref.watch(serviceKpiReaderProvider),
        onError: (e, s, what) => reportError(
          e,
          module: 'finance',
          operation: 'service_kpi_$what',
          stack: s,
        ),
      );
    });
