/// Движение по складу (Firestore-коллекция `stock_movements`) — приход или
/// расход товара. Простой immutable-класс без codegen. Firestore-маппинг —
/// в [WarehouseRepository].
class WarehouseMovement {
  const WarehouseMovement({
    required this.id,
    required this.productId,
    required this.kind,
    required this.qty,
    this.reason,
    required this.date,
    this.createdAt,
    this.batchId,
    this.cost,
    this.uncostedQty = 0,
    this.draws = const <MovementDraw>[],
  });

  final String id;
  final String productId;

  /// Тип движения: [kIn] (`in`, приход) либо [kOut] (`out`, расход).
  final String kind;

  /// Количество (в единицах товара). Всегда положительное — знак задаёт [kind].
  final num qty;

  /// Причина/комментарий (для расходников — например «плановый расход»).
  final String? reason;

  /// Дата движения в ISO-формате `YYYY-MM-DD` (экран показывает ДД.ММ.ГГГГ).
  final String date;

  final DateTime? createdAt;

  /// Приход: партия, которую создало это движение. Расход партий не создаёт —
  /// у него заполнен [draws].
  final String? batchId;

  /// Себестоимость расхода — сумма по партиям, у которых была цена.
  ///
  /// `null` означает «стоимость не считалась» (приход, или расход, сделанный до
  /// появления партий). Ноль — это посчитанная и действительно нулевая
  /// стоимость; смешивать эти два случая нельзя.
  final num? cost;

  /// Часть [qty], для которой себестоимость неизвестна: списано из партий без
  /// цены либо вообще не покрыто партиями. Отчёт показывает это отдельно, чтобы
  /// неполная себестоимость не выглядела полной.
  final num uncostedQty;

  /// Из каких партий составлен расход — нужен для сторно: возврат должен лечь
  /// ровно в те партии, откуда взяли, иначе себестоимость «поедет».
  final List<MovementDraw> draws;

  bool get isIn => kind == kIn;

  /// RU-подпись типа движения.
  String get kindLabel => isIn ? 'Приход' : 'Расход';

  /// Себестоимость известна для всего движения.
  bool get fullyCosted => uncostedQty <= 0;

  /// Приход.
  static const String kIn = 'in';

  /// Расход.
  static const String kOut = 'out';
}

/// Сколько и из какой партии ушло в конкретном расходе (хранится в документе
/// движения массивом `draws`).
class MovementDraw {
  const MovementDraw({required this.batchId, required this.qty, this.unitCost});

  final String batchId;
  final num qty;
  final num? unitCost;
}
