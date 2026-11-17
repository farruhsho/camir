import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/stock_batch.dart';
import '../domain/stock_math.dart';
import '../domain/warehouse_movement.dart';
import '../domain/warehouse_product.dart';
import '../../../core/constants/period_scan.dart';

final warehouseRepositoryProvider = Provider<WarehouseRepository>(
  (ref) => WarehouseRepository(FirebaseFirestore.instance),
);

/// Склад на **Firestore** — без бэкенда, клиент пишет/читает напрямую (образец:
/// analyses_repository). Две коллекции:
///  * `products` — карточки товаров (поле `stock` — авторитетный остаток);
///  * `stock_movements` — журнал приходов/расходов (ведётся для аудита).
///
/// Остаток хранится в `products/{id}.stock` и меняется **транзакционно** на
/// каждом движении (+qty на приход, −qty на расход) — поэтому [listWithStock]
/// НЕ сканирует весь журнал, а расход не может увести остаток в минус
/// (см. [addMovement]). Для старых товаров без поля `stock` остаток один раз
/// до-считывается точечным запросом `where('product_id'==id)` (без общего
/// скана). Ключи документов — snake_case (`product_id`, `min_stock`, `stock`).
class WarehouseRepository {
  WarehouseRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _products =>
      _db.collection('products');
  CollectionReference<Map<String, dynamic>> get _movements =>
      _db.collection('stock_movements');
  CollectionReference<Map<String, dynamic>> get _batches =>
      _db.collection('stock_batches');

  // ── Товары ────────────────────────────────────────────────────────────────

  /// Каталог товаров (по названию, по возрастанию — так удобнее искать глазами).
  /// Архивные (мягко удалённые) товары отфильтрованы на КЛИЕНТЕ, чтобы не
  /// потерять легаси-карточки без поля `archived` (у Firestore-фильтра по
  /// отсутствующему полю такие документы выпали бы).
  Future<List<WarehouseProduct>> products() async {
    final snap = await _products
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('name')
        .get();
    return snap.docs.map(_product).where((p) => !p.archived).toList();
  }

  /// Создаёт карточку товара. Пустые необязательные поля не пишутся. Срок
  /// годности [expiry] хранится как ISO `YYYY-MM-DD` (только дата, без времени).
  Future<WarehouseProduct> addProduct({
    required String name,
    String? category,
    required String unit,
    num? minStock,
    DateTime? expiry,
  }) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final expiryIso = _isoDateOrNull(expiry);
    final ref = await _products.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'name': name,
      if (category != null && category.isNotEmpty) 'category': category,
      'unit': unit,
      'min_stock': ?minStock,
      'expiry': ?expiryIso,
      'stock': 0, // авторитетный остаток; далее меняется только транзакционно
      'archived': false,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    final doc = await ref.get();
    final product = _product(doc);
    await logAudit(
      module: 'inventory',
      entity: 'product',
      entityId: product.id,
      action: 'create',
      summary: 'Добавлен товар: ${product.name}',
      changes: <String, dynamic>{
        'name': name,
        if (category != null && category.isNotEmpty) 'category': category,
        'unit': unit,
        'min_stock': ?minStock,
        'expiry': ?expiryIso,
      },
    );
    return product;
  }

  /// Редактирует карточку товара (только реквизиты — остаток меняется
  /// исключительно движениями). Штампует `updated_by`/`updated_at` и пишет аудит
  /// (`action: update`). Очищенные поля (пустая категория, снятый минимум)
  /// удаляются из документа через [FieldValue.delete].
  Future<void> updateProduct(
    String id, {
    required String name,
    String? category,
    required String unit,
    num? minStock,
    DateTime? expiry,
  }) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final expiryIso = _isoDateOrNull(expiry);
    await _products.doc(id).update(<String, dynamic>{
      'name': name,
      'category': (category != null && category.isNotEmpty)
          ? category
          : FieldValue.delete(),
      'unit': unit,
      'min_stock': minStock ?? FieldValue.delete(),
      'expiry': expiryIso ?? FieldValue.delete(),
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'inventory',
      entity: 'product',
      entityId: id,
      action: 'update',
      summary: 'Изменён товар: $name',
      changes: <String, dynamic>{
        'name': name,
        if (category != null && category.isNotEmpty) 'category': category,
        'unit': unit,
        'min_stock': ?minStock,
        'expiry': ?expiryIso,
      },
    );
  }

  /// Мягко удаляет товар: ставит `archived: true` (жёсткого удаления нет — так
  /// сохраняется история движений и остаётся возможность аудита). Штампует
  /// `updated_by`/`updated_at` и пишет аудит (`action: archive`).
  Future<void> archiveProduct(String id, {String? name}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _products.doc(id).update(<String, dynamic>{
      'archived': true,
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'inventory',
      entity: 'product',
      entityId: id,
      action: 'archive',
      summary: name != null && name.isNotEmpty
          ? 'Удалён товар: $name'
          : 'Удалён товар',
    );
  }

  // ── Движения ──────────────────────────────────────────────────────────────

  /// Журнал движений (свежие сверху, по `created_at`).
  ///
  /// [productId] фильтрует НА СЕРВЕРЕ. Раньше фильтр применялся на клиенте к
  /// последним [limit] движениям ПО ВСЕЙ КЛИНИКЕ — «так не нужен составной
  /// индекс», как объяснял прежний комментарий. Цена этой экономии: у товара,
  /// по которому не было операций в последних трёхстах записях склада,
  /// карточка писала «Движения — нет». Для расходника, которым пользуются
  /// редко, это обычное дело, и кладовщик видел пустую историю там, где
  /// операции были. Составной индекс добавлен в firestore.indexes.json.
  ///
  /// Берём на одну запись больше [limit], чтобы знать, есть ли ещё: общий
  /// журнал «Движения» рисовал последние триста без единого слова об этом, и
  /// более раннее движение выглядело несуществующим.
  Future<MovementsPage> movements({String? productId, int limit = 300}) async {
    Query<Map<String, dynamic>> q = _movements.where(
      'clinic_id',
      isEqualTo: ClinicScope.current,
    );
    if (productId != null && productId.isNotEmpty) {
      q = q.where('product_id', isEqualTo: productId);
    }
    final snap = await q
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    final truncated = snap.docs.length > limit;
    final docs = truncated ? snap.docs.sublist(0, limit) : snap.docs;
    return MovementsPage(
      items: docs.map(_movement).toList(),
      limit: limit,
      truncated: truncated,
    );
  }

  /// Движения за период — для отчёта о себестоимости.
  ///
  /// Фильтр по `date` (ISO `YYYY-MM-DD` сравнивается лексикографически), то есть
  /// по дате ОПЕРАЦИИ, а не по времени записи: расход, оформленный задним
  /// числом, попадёт в свой день, как и положено в учёте.
  Future<List<WarehouseMovement>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final snap = await _movements
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('date', isGreaterThanOrEqualTo: range.fromIso)
        .where('date', isLessThanOrEqualTo: range.toIso)
        .limit(limit)
        .get();
    return snap.docs.map(_movement).toList();
  }

  /// Записывает движение (приход/расход) и **транзакционно** пересчитывает
  /// `products/{id}.stock`. [kind] — `in` или `out`, [qty] > 0.
  ///
  /// Приход дополнительно заводит ПАРТИЮ (`stock_batches`) со своей ценой
  /// [unitCost] и своим сроком годности [expiry]. Расход разбирает партии в
  /// порядке FEFO (см. [allocateBatches]) и запоминает в движении, из каких
  /// партий и почём он собран — так себестоимость считается по факту, а не по
  /// средней «на глазок».
  ///
  /// Расход, который увёл бы остаток в минус, отклоняется с ошибкой
  /// «Недостаточно на складе (доступно N)» ([WarehouseException]) — журнал,
  /// остаток и партии при этом не меняются. Для старого товара без поля `stock`
  /// остаток один раз до-считывается точечным запросом по товару (транзакция
  /// клиента не умеет запросы, поэтому seed берём до неё).
  ///
  /// Остаток, накопленный ДО появления партий, партиями не покрыт: он спишется
  /// по количеству, но попадёт в `uncosted_qty` — себестоимость ему не
  /// придумывается.
  Future<WarehouseMovement> addMovement({
    required String productId,
    required String kind,
    required num qty,
    String? reason,
    required String date,
    num? unitCost,
    String? expiry,
    String? supplier,
    String? supplierId,
    String? invoice,
  }) async {
    final isIn = kind == WarehouseMovement.kIn;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final productRef = _products.doc(productId);
    final movementRef = _movements
        .doc(); // id заранее — пишем внутри транзакции

    // Предчтение товара: существует ли и есть ли уже сохранённый остаток. Если
    // остатка нет (легаси), считаем seed точечным запросом ДО транзакции.
    final preSnap = await productRef.get();
    if (!preSnap.exists) {
      throw const WarehouseException('Товар не найден (возможно, удалён).');
    }
    final hasStock = preSnap.data()?['stock'] is num;
    final num? seed = hasStock ? null : await _scopedBalance(productId);

    // Расход разбирает партии. Список партий читаем ДО транзакции (запросы в
    // транзакции клиента недоступны), но КОЛИЧЕСТВА внутри перечитываем по
    // ссылкам — иначе параллельное списание могло бы увести партию в минус.
    final poolRefs = isIn
        ? const <DocumentReference<Map<String, dynamic>>>[]
        : (await _openBatchRefs(productId));

    final batchRef = isIn ? _batches.doc() : null;
    BatchAllocation? allocation;

    await _db.runTransaction((txn) async {
      // ── Сначала ВСЕ чтения: Firestore не разрешает читать после записи ──
      final snap = await txn.get(productRef);
      final fresh = <StockBatch>[];
      for (final ref in poolRefs) {
        final b = await txn.get(ref);
        if (b.exists) fresh.add(_batch(b));
      }

      final data = snap.data() ?? const <String, dynamic>{};
      final current = data['stock'] is num ? data['stock'] as num : (seed ?? 0);

      // Чистая проверка/расчёт: бросит WarehouseException при over-withdrawal.
      final next = nextStock(current: current, isIn: isIn, qty: qty);
      final alloc = isIn ? null : allocateBatches(fresh, qty);
      allocation = alloc;

      // ── Записи ──
      if (isIn) {
        txn.set(batchRef!, <String, dynamic>{
          'clinic_id': ClinicScope.current,
          'product_id': productId,
          'qty': qty,
          'remaining': qty,
          'unit_cost': ?unitCost,
          'expiry': ?_blankToNull(expiry),
          'supplier': ?_blankToNull(supplier),
          'supplier_id': ?_blankToNull(supplierId),
          'invoice': ?_blankToNull(invoice),
          'date': date,
          'created_by': uid,
          'created_at': FieldValue.serverTimestamp(),
        });
      } else {
        for (final d in alloc!.draws) {
          final b = fresh.firstWhere((x) => x.id == d.batchId);
          txn.update(_batches.doc(d.batchId), <String, dynamic>{
            'remaining': b.remaining - d.qty,
            'updated_at': FieldValue.serverTimestamp(),
          });
        }
      }

      txn.set(movementRef, <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'product_id': productId,
        'kind': kind,
        'qty': qty,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
        'date': date,
        if (isIn) 'batch_id': batchRef!.id,
        if (isIn && unitCost != null) 'unit_cost': unitCost,
        if (!isIn) 'cost': alloc!.knownCost,
        if (!isIn) 'uncosted_qty': alloc!.unknownCostQty,
        if (!isIn)
          'draws': <Map<String, dynamic>>[
            for (final d in alloc!.draws)
              <String, dynamic>{
                'batch_id': d.batchId,
                'qty': d.qty,
                'unit_cost': ?d.unitCost,
              },
          ],
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
      txn.update(productRef, <String, dynamic>{
        'stock': next,
        'updated_by': uid,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });

    final doc = await movementRef.get();
    final movement = _movement(doc);
    final alloc = allocation;
    await logAudit(
      module: 'inventory',
      entity: 'stock_movement',
      entityId: movement.id,
      action: 'create',
      summary: '${movement.kindLabel}: ${formatStock(qty)}',
      changes: <String, dynamic>{
        'product_id': productId,
        'kind': kind,
        'qty': qty,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
        'date': date,
        if (isIn) 'batch_id': batchRef!.id,
        'unit_cost': ?unitCost,
        if (alloc != null) 'cost': alloc.knownCost,
        if (alloc != null && !alloc.fullyCosted)
          'uncosted_qty': alloc.unknownCostQty,
      },
    );
    return movement;
  }

  /// Ссылки на непустые партии товара.
  ///
  /// Нулевые остатки режем уже на клиенте: фильтр `remaining > 0` в Firestore
  /// выкинул бы легаси-партии, у которых этого поля вовсе нет.
  Future<List<DocumentReference<Map<String, dynamic>>>> _openBatchRefs(
    String productId,
  ) async {
    final snap = await _batches
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('product_id', isEqualTo: productId)
        .get();
    return snap.docs
        .where((d) => ((d.data()['remaining'] as num?) ?? 0) > 0)
        .map((d) => d.reference)
        .toList();
  }

  /// Партии товара (включая исчерпанные — история прихода видна в карточке).
  Future<List<StockBatch>> batches(String productId) async {
    final snap = await _batches
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('product_id', isEqualTo: productId)
        .get();
    return snap.docs.map(_batch).toList()
      // Свежие приходы сверху — карточку открывают ради последней цены.
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  /// Сторнирует движение: **транзакционно** добавляет ОБРАТНОЕ движение
  /// (противоположный [WarehouseMovement.kind], та же [WarehouseMovement.qty],
  /// причина «Сторно») и правит `products/{id}.stock`, чтобы остаток остался
  /// консистентным. Исходную запись не трогаем (журнал append-only), а связь
  /// храним в поле `reverses`.
  ///
  /// Партии откатываются точно: сторно расхода возвращает количество ровно в те
  /// партии, из которых оно было взято (по `draws`) — иначе себестоимость
  /// «поехала» бы. Сторно прихода забирает остаток из созданной им партии и
  /// отклоняется, если из партии уже успели списать: откатывать в этом случае
  /// нечего, не подменять же чужую партию.
  ///
  /// Если сторно ушло бы в минус, бросает [WarehouseException] «Недостаточно на
  /// складе» — как и обычный расход. Пишет аудит (`action: void`). Возвращает
  /// созданное обратное движение.
  Future<WarehouseMovement> voidMovement(String id) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final origRef = _movements.doc(id);
    final origSnap = await origRef.get();
    if (!origSnap.exists) {
      throw const WarehouseException(
        'Движение не найдено (возможно, удалено).',
      );
    }
    final orig = _movement(origSnap);
    final reverseKind = orig.isIn
        ? WarehouseMovement.kOut
        : WarehouseMovement.kIn;
    final reverseIsIn = reverseKind == WarehouseMovement.kIn;
    final productRef = _products.doc(orig.productId);
    final reverseRef = _movements.doc(); // id заранее — пишем внутри транзакции

    // Предчтение товара: как в [addMovement], для легаси-товара без поля `stock`
    // считаем seed точечным запросом ДО транзакции.
    final preSnap = await productRef.get();
    if (!preSnap.exists) {
      throw const WarehouseException('Товар не найден (возможно, удалён).');
    }
    final hasStock = preSnap.data()?['stock'] is num;
    final num? seed = hasStock ? null : await _scopedBalance(orig.productId);
    final today = _isoToday();

    // Партии, которых касается откат: у прихода — созданная им, у расхода — те,
    // из которых он списывал.
    final touched = <String>[
      if (orig.batchId != null) orig.batchId!,
      for (final d in orig.draws) d.batchId,
    ];

    await _db.runTransaction((txn) async {
      // ── Сначала ВСЕ чтения ──
      final snap = await txn.get(productRef);
      final batchDocs = <String, StockBatch>{};
      for (final bid in touched) {
        final b = await txn.get(_batches.doc(bid));
        if (b.exists) batchDocs[bid] = _batch(b);
      }

      final data = snap.data() ?? const <String, dynamic>{};
      final current = data['stock'] is num ? data['stock'] as num : (seed ?? 0);

      // Бросит WarehouseException, если сторно увело бы остаток в минус.
      final next = nextStock(
        current: current,
        isIn: reverseIsIn,
        qty: orig.qty,
      );

      // ── Проверка по партии ДО записей ──
      final origBatch = orig.batchId == null ? null : batchDocs[orig.batchId];
      if (orig.isIn && origBatch != null && origBatch.remaining < orig.qty) {
        throw WarehouseException(
          'Из этой партии уже списано '
          '${formatStock(origBatch.qty - origBatch.remaining)} — сторно '
          'прихода невозможно. Оформите расход или новый приход.',
        );
      }

      // ── Записи ──
      if (orig.isIn) {
        if (origBatch != null) {
          txn.update(_batches.doc(orig.batchId!), <String, dynamic>{
            'remaining': origBatch.remaining - orig.qty,
            'updated_at': FieldValue.serverTimestamp(),
          });
        }
      } else {
        for (final d in orig.draws) {
          final b = batchDocs[d.batchId];
          if (b == null) continue; // партию удалили — возвращать некуда
          txn.update(_batches.doc(d.batchId), <String, dynamic>{
            'remaining': b.remaining + d.qty,
            'updated_at': FieldValue.serverTimestamp(),
          });
        }
      }

      txn.set(reverseRef, <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'product_id': orig.productId,
        'kind': reverseKind,
        'qty': orig.qty,
        'reason': 'Сторно',
        'reverses': id,
        'date': today,
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
      txn.update(productRef, <String, dynamic>{
        'stock': next,
        'updated_by': uid,
        'updated_at': FieldValue.serverTimestamp(),
      });
    });

    await logAudit(
      module: 'inventory',
      entity: 'stock_movement',
      entityId: id,
      action: 'void',
      summary: 'Сторно движения: ${orig.kindLabel} ${formatStock(orig.qty)}',
      changes: <String, dynamic>{
        'reverses': id,
        'reversal_movement_id': reverseRef.id,
        'kind': reverseKind,
        'qty': orig.qty,
      },
    );

    final doc = await reverseRef.get();
    return _movement(doc);
  }

  /// Пустая строка — это «не заполнено», а не значение: такие поля в Firestore
  /// не пишем, иначе фильтры и отчёты начнут различать `null` и `''`.
  String? _blankToNull(String? v) =>
      (v == null || v.trim().isEmpty) ? null : v.trim();

  /// Сегодняшняя дата в ISO `YYYY-MM-DD` (формат хранения `date` у движений).
  String _isoToday() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  // ── Товары + остаток ────────────────────────────────────────────────────────

  /// Товары с текущим остатком. Остаток берём из авторитетного поля
  /// `products/{id}.stock` (его транзакционно ведёт [addMovement]) — БЕЗ скана
  /// всего журнала движений. Для старого товара без этого поля остаток один раз
  /// до-считывается точечным запросом `where('product_id'==id)` (сам себя
  /// «вылечит» на первом же движении). Порядок — как у [products] (по названию).
  Future<List<ProductStock>> listWithStock() async {
    final productsSnap = await _products
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('name')
        .get();

    final result = <ProductStock>[];
    for (final doc in productsSnap.docs) {
      final product = _product(doc);
      if (product.archived) continue; // мягко удалённые не показываем
      final raw = doc.data()['stock'];
      final num stock = raw is num ? raw : await _scopedBalance(product.id);
      result.add(ProductStock(product: product, stock: stock));
    }
    return result;
  }

  /// Точечная сумма движений одного товара (Σ in − Σ out). Запрос ограничен
  /// `where('product_id'==id)` — без общего скана коллекции. Используется как
  /// «seed» остатка для старых товаров без поля `stock`.
  Future<num> _scopedBalance(String productId) async {
    final snap = await _movements
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('product_id', isEqualTo: productId)
        .get();
    num balance = 0;
    for (final doc in snap.docs) {
      final m = _movement(doc);
      balance += m.isIn ? m.qty : -m.qty;
    }
    return balance;
  }

  // ── Firestore → домен ───────────────────────────────────────────────────────

  WarehouseProduct _product(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const <String, dynamic>{};
    return WarehouseProduct(
      id: doc.id,
      name: (data['name'] as String?) ?? '',
      category: data['category'] as String?,
      unit: (data['unit'] as String?) ?? 'шт',
      minStock: data['min_stock'] as num?,
      expiry: _dateFromIso(data['expiry'] as String?),
      archived: data['archived'] == true,
      createdAt: (data['created_at'] as Timestamp?)?.toDate(),
      updatedAt: (data['updated_at'] as Timestamp?)?.toDate(),
    );
  }

  /// Дата → ISO `YYYY-MM-DD` (без времени) для хранения; null — если даты нет.
  String? _isoDateOrNull(DateTime? d) {
    if (d == null) return null;
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// ISO `YYYY-MM-DD` (или полный timestamp) → локальная [DateTime]; иначе null.
  DateTime? _dateFromIso(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim());
  }

  StockBatch _batch(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const <String, dynamic>{};
    final qty = (data['qty'] as num?) ?? 0;
    return StockBatch(
      id: doc.id,
      productId: (data['product_id'] as String?) ?? '',
      qty: qty,
      // Партия без `remaining` считается нетронутой: занулить её значило бы
      // бесследно списать товар, который физически лежит на полке.
      remaining: (data['remaining'] as num?) ?? qty,
      unitCost: data['unit_cost'] as num?,
      expiry: data['expiry'] as String?,
      supplier: data['supplier'] as String?,
      supplierId: data['supplier_id'] as String?,
      invoice: data['invoice'] as String?,
      date: (data['date'] as String?) ?? '',
      createdAt: (data['created_at'] as Timestamp?)?.toDate(),
    );
  }

  WarehouseMovement _movement(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const <String, dynamic>{};
    return WarehouseMovement(
      id: doc.id,
      productId: (data['product_id'] as String?) ?? '',
      kind: (data['kind'] as String?) ?? WarehouseMovement.kIn,
      qty: (data['qty'] as num?) ?? 0,
      reason: data['reason'] as String?,
      date: (data['date'] as String?) ?? '',
      createdAt: (data['created_at'] as Timestamp?)?.toDate(),
      batchId: data['batch_id'] as String?,
      cost: data['cost'] as num?,
      uncostedQty: (data['uncosted_qty'] as num?) ?? 0,
      draws: <MovementDraw>[
        for (final raw in (data['draws'] as List<dynamic>? ?? const []))
          if (raw is Map)
            MovementDraw(
              batchId: (raw['batch_id'] as String?) ?? '',
              qty: (raw['qty'] as num?) ?? 0,
              unitCost: raw['unit_cost'] as num?,
            ),
      ],
    );
  }
}

/// Товары с остатком для экрана (autoDispose — обновляется через invalidate
/// после добавления товара или движения).
final warehouseStockProvider = FutureProvider<List<ProductStock>>(
  (ref) => ref.watch(warehouseRepositoryProvider).listWithStock(),
);

/// Журнал всех движений склада (свежие сверху, не больше 300).
final warehouseMovementsProvider = FutureProvider<MovementsPage>(
  (ref) => ref.watch(warehouseRepositoryProvider).movements(),
);

/// Движения склада вместе с признаком «показаны не все».
///
/// Молчание об усечении — это утверждение «раньше движений не было».
class MovementsPage {
  const MovementsPage({
    required this.items,
    required this.limit,
    required this.truncated,
  });

  /// Последние движения, свежие сверху.
  final List<WarehouseMovement> items;

  /// Сколько запрашивалось.
  final int limit;

  /// Движений больше, чем [limit]: более ранние не загружены.
  final bool truncated;
}
