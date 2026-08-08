import 'stock_math.dart';

/// Партия товара (Firestore-коллекция `stock_batches`) — один приход с своей
/// ценой и своим сроком годности.
///
/// Зачем партии, если остаток уже есть в `products/{id}.stock`: остаток отвечает
/// на вопрос «сколько», партия — на вопросы «почём» и «до какого числа». Один и
/// тот же реактив, купленный в марте по 1200 и в июле по 1500, физически лежит
/// на одной полке, но в отчёте о себестоимости это разные деньги. Без партий
/// себестоимость расхода посчитать нечем — только придумать.
class StockBatch {
  const StockBatch({
    required this.id,
    required this.productId,
    required this.qty,
    required this.remaining,
    this.unitCost,
    this.expiry,
    this.supplier,
    this.supplierId,
    this.invoice,
    required this.date,
    this.createdAt,
  });

  final String id;
  final String productId;

  /// Сколько пришло в этой партии (не меняется — это факт прихода).
  final num qty;

  /// Сколько от партии осталось. Уменьшается при расходе (FEFO, см.
  /// [allocateBatches]) и возвращается обратно при сторно.
  final num remaining;

  /// Цена закупки за единицу. `null` — цена не введена: такую партию тоже
  /// принимаем (склад важнее бухгалтерии), но расход из неё попадёт в
  /// «себестоимость неизвестна», а не будет оценён по соседней партии.
  final num? unitCost;

  /// Срок годности именно этой партии (ISO `YYYY-MM-DD`). У товара есть своё
  /// поле `expiry`, но оно описывает карточку целиком; реальный срок всегда
  /// у партии.
  final String? expiry;

  /// Название поставщика — СНИМОК на момент прихода, а не ссылка.
  ///
  /// Переименование поставщика в справочнике не должно задним числом
  /// переписывать, у кого куплена мартовская партия: приход это исторический
  /// документ. Поэтому имя дублируется рядом с [supplierId], а не берётся
  /// join-ом.
  final String? supplier;

  /// Ссылка на `suppliers/{id}`. `null` у партий, оприходованных до появления
  /// справочника, — они продолжают читаться по одному только имени.
  final String? supplierId;

  /// Номер накладной/счёта поставщика — чтобы приход можно было сверить.
  final String? invoice;

  /// Дата прихода, ISO `YYYY-MM-DD`.
  final String date;

  final DateTime? createdAt;

  /// Партия исчерпана — списывать из неё больше нечего.
  bool get isEmpty => remaining <= 0;

  /// Стоимость остатка партии. `null`, если цена не введена: ноль здесь был бы
  /// ложью («товар достался бесплатно»), а не отсутствием данных.
  num? get remainingCost => unitCost == null ? null : remaining * unitCost!;

  StockBatch copyWith({num? remaining}) => StockBatch(
    id: id,
    productId: productId,
    qty: qty,
    remaining: remaining ?? this.remaining,
    unitCost: unitCost,
    expiry: expiry,
    supplier: supplier,
    supplierId: supplierId,
    invoice: invoice,
    date: date,
    createdAt: createdAt,
  );
}

/// Списание из одной партии — результат распределения расхода.
class BatchDraw {
  const BatchDraw({
    required this.batchId,
    required this.qty,
    required this.unitCost,
  });

  final String batchId;
  final num qty;

  /// Цена единицы в этой партии; `null` — партия принята без цены.
  final num? unitCost;

  /// Стоимость этого куска списания; `null` — цена партии неизвестна.
  num? get cost => unitCost == null ? null : qty * unitCost!;
}

/// Как расход разложился по партиям.
class BatchAllocation {
  const BatchAllocation({required this.draws, required this.uncoveredQty});

  final List<BatchDraw> draws;

  /// Количество, которому не нашлось партии.
  ///
  /// Это НЕ ошибка: партии появились позже склада, и остаток, накопленный до
  /// них, партиями не покрыт. Такое количество списывается по количеству, но
  /// без стоимости — и отчёт это показывает отдельной строкой, а не подмешивает
  /// в себестоимость цену случайной партии.
  final num uncoveredQty;

  /// Себестоимость расхода по партиям, у которых есть цена.
  num get knownCost => draws.fold<num>(0, (s, d) => s + (d.cost ?? 0));

  /// Количество, для которого себестоимость известна.
  num get knownQty =>
      draws.where((d) => d.unitCost != null).fold<num>(0, (s, d) => s + d.qty);

  /// Количество, списанное без известной цены: и непокрытое партиями, и
  /// покрытое партиями без цены.
  num get unknownCostQty =>
      uncoveredQty +
      draws.where((d) => d.unitCost == null).fold<num>(0, (s, d) => s + d.qty);

  /// Себестоимость известна для всего расхода.
  bool get fullyCosted => unknownCostQty <= 0;
}

/// Раскладывает расход [qty] по партиям.
///
/// Порядок — **FEFO**: сначала то, что раньше портится, при равных сроках —
/// то, что раньше пришло. Для клиники это не бухгалтерская условность, а
/// физический порядок: медсестра берёт с полки ближайший по сроку реактив.
/// Классический FIFO дал бы «красивую» себестоимость, не совпадающую с тем,
/// что реально израсходовали.
///
/// Партии без срока годности идут последними: у них нет причины торопиться.
BatchAllocation allocateBatches(List<StockBatch> batches, num qty) {
  if (qty <= 0) {
    throw const WarehouseException('Количество должно быть больше нуля.');
  }

  final pool = batches.where((b) => !b.isEmpty).toList()
    ..sort((a, b) {
      final ea = a.expiry;
      final eb = b.expiry;
      if (ea != eb) {
        if (ea == null) return 1; // бессрочные — в хвост
        if (eb == null) return -1;
        return ea.compareTo(eb); // ISO сравнивается лексикографически
      }
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.id.compareTo(b.id);
    });

  final draws = <BatchDraw>[];
  num left = qty;
  for (final b in pool) {
    if (left <= 0) break;
    final take = b.remaining < left ? b.remaining : left;
    draws.add(BatchDraw(batchId: b.id, qty: take, unitCost: b.unitCost));
    left -= take;
  }

  return BatchAllocation(draws: draws, uncoveredQty: left > 0 ? left : 0);
}

/// Средневзвешенная цена единицы по остаткам партий — для карточки товара.
///
/// Партии без цены в расчёт не берутся ВООБЩЕ (ни в числитель, ни в
/// знаменатель): иначе бесплатный на вид товар занижал бы среднюю цену всего
/// остатка. Возвращает `null`, если цены нет ни у одной партии.
num? averageUnitCost(List<StockBatch> batches) {
  num qty = 0;
  num sum = 0;
  for (final b in batches) {
    if (b.isEmpty || b.unitCost == null) continue;
    qty += b.remaining;
    sum += b.remaining * b.unitCost!;
  }
  return qty == 0 ? null : sum / qty;
}

/// Стоимость складского остатка по партиям, и какая доля остатка оценена.
class StockValuation {
  const StockValuation({
    required this.cost,
    required this.costedQty,
    required this.uncostedQty,
  });

  /// Деньги, лежащие на складе (по партиям с известной ценой).
  final num cost;

  final num costedQty;

  /// Остаток в партиях без цены — деньгами не оценивается.
  final num uncostedQty;

  bool get complete => uncostedQty <= 0;
}

/// Оценка склада по партиям. Товар, у которого партий нет вовсе, сюда не
/// попадает — его остаток виден в количественном отчёте, но денег за ним
/// система не знает.
StockValuation valuateBatches(List<StockBatch> batches) {
  num cost = 0;
  num costed = 0;
  num uncosted = 0;
  for (final b in batches) {
    if (b.isEmpty) continue;
    if (b.unitCost == null) {
      uncosted += b.remaining;
    } else {
      costed += b.remaining;
      cost += b.remaining * b.unitCost!;
    }
  }
  return StockValuation(cost: cost, costedQty: costed, uncostedQty: uncosted);
}
