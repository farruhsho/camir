import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../../inventory/data/warehouse_repository.dart';
import '../../inventory/domain/stock_batch.dart';
import '../../../core/utils/error_messages.dart';
import '../../inventory/domain/warehouse_movement.dart';
import '../domain/auto_writeoff.dart';
import '../domain/service_material.dart';

final serviceMaterialsRepositoryProvider = Provider<ServiceMaterialsRepository>(
  (ref) => ServiceMaterialsRepository(FirebaseFirestore.instance, ref),
);

/// Справочник норм расхода целиком.
///
/// Норм в клинике десятки, не тысячи: держать их одним списком дешевле, чем
/// дёргать запрос на каждую услугу при построении отчёта по марже.
final serviceMaterialsProvider = FutureProvider<List<ServiceMaterial>>(
  (ref) => ref.watch(serviceMaterialsRepositoryProvider).list(),
);

/// Цены единицы товаров — средневзвешенные по непустым партиям.
///
/// Используется для НОРМАТИВНОЙ себестоимости: фактическую по конкретным
/// израсходованным партиям к услуге не привязать, потому что списание со
/// склада не знает, на какую услугу пошло.
final unitCostsProvider = FutureProvider<Map<String, num>>(
  (ref) => ref.watch(serviceMaterialsRepositoryProvider).unitCosts(),
);

class ServiceMaterialsRepository {
  ServiceMaterialsRepository(this._db, this._ref);

  final FirebaseFirestore _db;
  final Ref _ref;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('service_materials');

  /// Действующие нормы клиники — БЕЗ архивных: по этому списку считаются
  /// себестоимость, маржа и автосписание. Архив отсеивается на клиенте, а не
  /// фильтром запроса: `where('archived', isEqualTo: false)` молча потерял
  /// бы все нормы, заведённые до появления поля.
  Future<List<ServiceMaterial>> list() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    return liveMaterials(snap.docs.map(_map))
      ..sort((a, b) => a.productName.compareTo(b.productName));
  }

  /// Действующие нормы одной услуги (без архивных) — см. [list].
  Future<List<ServiceMaterial>> forService(String serviceId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('service_id', isEqualTo: serviceId)
        .get();
    return liveMaterials(snap.docs.map(_map))
      ..sort((a, b) => a.productName.compareTo(b.productName));
  }

  /// Цена единицы по каждому товару, у которого она известна.
  ///
  /// Товары БЕЗ цены в карту не попадают вовсе — и это осмысленно: потребитель
  /// (`costOfService`) отличает «нет ключа» от «цена ноль», и во втором случае
  /// считает позицию бесплатной, а в первом — неизвестной.
  Future<Map<String, num>> unitCosts() async {
    final snap = await _db
        .collection('stock_batches')
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();

    final byProduct = <String, List<StockBatch>>{};
    for (final d in snap.docs) {
      final data = d.data();
      final productId = (data['product_id'] as String?) ?? '';
      if (productId.isEmpty) continue;
      final qty = (data['qty'] as num?) ?? 0;
      byProduct
          .putIfAbsent(productId, () => <StockBatch>[])
          .add(
            StockBatch(
              id: d.id,
              productId: productId,
              qty: qty,
              remaining: (data['remaining'] as num?) ?? qty,
              unitCost: data['unit_cost'] as num?,
              expiry: data['expiry'] as String?,
              date: (data['date'] as String?) ?? '',
            ),
          );
    }

    final out = <String, num>{};
    for (final e in byProduct.entries) {
      final avg = averageUnitCost(e.value);
      if (avg != null) out[e.key] = avg;
    }
    return out;
  }

  Future<ServiceMaterial> add({
    required String serviceId,
    required String serviceName,
    required String productId,
    required String productName,
    required num qtyPerService,
    String? unit,
    String? note,
  }) async {
    if (qtyPerService <= 0) {
      throw const ServiceMaterialException(
        'Норма расхода должна быть больше нуля.',
      );
    }
    // Дубль нормы на тот же товар удвоил бы себестоимость услуги молча.
    final existing = await forService(serviceId);
    if (existing.any((m) => m.productId == productId)) {
      throw ServiceMaterialException(
        'Норма на «$productName» для этой услуги уже задана. '
        'Измените её, а не добавляйте вторую.',
      );
    }

    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'service_id': serviceId,
      'service_name': serviceName,
      'product_id': productId,
      'product_name': productName,
      'qty_per_service': qtyPerService,
      'unit': ?unit,
      'note': ?note,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'service_costing',
      entity: 'service_material',
      entityId: ref.id,
      action: 'create',
      summary: 'Норма расхода: $serviceName ← $productName × $qtyPerService',
      changes: <String, dynamic>{
        'service_id': serviceId,
        'product_id': productId,
        'qty_per_service': qtyPerService,
      },
    );
    _invalidate();
    final doc = await ref.get();
    return _map(doc);
  }

  Future<void> updateQty(ServiceMaterial m, num qtyPerService) async {
    if (qtyPerService <= 0) {
      throw const ServiceMaterialException(
        'Норма расхода должна быть больше нуля.',
      );
    }
    await _col.doc(m.id).update(<String, dynamic>{
      'qty_per_service': qtyPerService,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'service_costing',
      entity: 'service_material',
      entityId: m.id,
      action: 'update',
      summary:
          'Изменена норма: ${m.productName} '
          '${m.qtyPerService} → $qtyPerService',
      changes: <String, dynamic>{'qty_per_service': qtyPerService},
    );
    _invalidate();
  }

  /// Убирает норму из состава услуги — в АРХИВ, с причиной.
  ///
  /// РАНЬШЕ здесь было `delete()`: норма исчезала без следа, и маржа услуги за
  /// прошлые периоды молча пересчитывалась по другому составу. Правила теперь
  /// удаление запрещают (фаза 0 «Ибн Сина»). Архивная норма остаётся в базе,
  /// но из себестоимости и автосписания выбывает ([liveMaterials]).
  Future<void> archive(ServiceMaterial m, {required String reason}) async {
    final why = reason.trim();
    if (why.isEmpty) {
      throw const ServiceMaterialException('Укажите, почему норма убрана.');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    await _col.doc(m.id).update(<String, dynamic>{
      'archived': true,
      'archive_reason': why,
      'archived_by': uid,
      'archived_at': FieldValue.serverTimestamp(),
      'updated_by': uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'service_costing',
      entity: 'service_material',
      entityId: m.id,
      action: 'archive',
      summary: 'Норма убрана в архив: ${m.productName} — $why',
      changes: <String, dynamic>{'archived': true, 'archive_reason': why},
    );
    _invalidate();
  }

  /// Списывает расходники по нормам услуги.
  ///
  /// НЕ БЛОКИРУЕТ медицинскую работу: каждая позиция списывается отдельно, и
  /// нехватка одной не отменяет остальные и не отменяет уже внесённый
  /// результат. Анализ выполнен — это факт, и учёт не имеет права его
  /// зачеркнуть.
  ///
  /// Нехватка возвращается списком, а не прячется: расхождение между остатком
  /// в системе и остатком на полке должно быть видно тому, кто его создал, в
  /// момент создания. Молчаливый пропуск сделал бы автосписание хуже ручного —
  /// оно бы ещё и убеждало, что всё учтено.
  Future<WriteOffOutcome> writeOffFor({
    required String serviceId,
    required String reason,
    int times = 1,
  }) async {
    final materials = await list();
    final plan = planWriteOff(
      serviceId: serviceId,
      materials: materials,
      times: times,
    );
    if (plan.isEmpty) {
      return const WriteOffOutcome(written: [], failed: []);
    }

    final written = <WriteOffLine>[];
    final failed = <({WriteOffLine line, String reason})>[];
    final day = _todayIso();
    for (final l in plan.lines) {
      try {
        await _ref
            .read(warehouseRepositoryProvider)
            .addMovement(
              productId: l.productId,
              kind: WarehouseMovement.kOut,
              qty: l.qty,
              reason: reason,
              date: day,
            );
        written.add(l);
      } catch (e) {
        failed.add((line: l, reason: friendlyError(e)));
      }
    }
    if (written.isNotEmpty) {
      _ref.invalidate(warehouseStockProvider);
      _ref.invalidate(warehouseMovementsProvider);
    }
    return WriteOffOutcome(written: written, failed: failed);
  }

  String _todayIso() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// Справочник норм читают и отчёт, и экран прайса — после правки обновляем
  /// оба, иначе маржа считалась бы по старой норме до перезахода в приложение.
  void _invalidate() {
    _ref.invalidate(serviceMaterialsProvider);
    _ref.invalidate(warehouseStockProvider);
  }

  ServiceMaterial _map(DocumentSnapshot<Map<String, dynamic>> doc) =>
      ServiceMaterial.fromMap(doc.id, doc.data() ?? const <String, dynamic>{});
}

/// Ошибка справочника норм с готовым русским текстом (`friendlyError` отдаёт
/// её как есть).
class ServiceMaterialException implements Exception {
  const ServiceMaterialException(this.message);

  final String message;

  @override
  String toString() => message;
}
