import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/supplier.dart';

final suppliersRepositoryProvider = Provider<SuppliersRepository>(
  (ref) => SuppliersRepository(FirebaseFirestore.instance),
);

/// Справочник поставщиков. Десяток записей — читается один раз за сессию.
final suppliersProvider = FutureProvider<List<Supplier>>(
  (ref) => ref.watch(suppliersRepositoryProvider).list(),
);

class SuppliersRepository {
  SuppliersRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('suppliers');

  Future<List<Supplier>> list() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    // Архивные режем на КЛИЕНТЕ: фильтр по отсутствующему полю выкинул бы
    // легаси-документы.
    return snap.docs
        .map((d) => Supplier.fromMap({...d.data(), 'id': d.id}))
        .where((s) => !s.archived)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  /// Заводит поставщика либо возвращает уже существующего.
  ///
  /// Дубликат по названию не создаётся: при совпадении без учёта регистра
  /// возвращается ЗАВЕДЁННАЯ запись. Без этого «ОсОО медтех» лёг бы рядом с
  /// «ОсОО МедТех», и обе строки жили бы вечно — править партии нечем.
  Future<Supplier> add({
    required String name,
    String? phone,
    String? contact,
  }) async {
    final error = validateSupplier(name);
    if (error != null) throw SupplierException(error);

    final existing = await list();
    final canonical = canonicalName(existing.map((s) => s.name), name);
    if (canonical != null) {
      return existing.firstWhere((s) => s.name == canonical);
    }

    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'name': name.trim(),
      'phone': ?_blank(phone),
      'contact': ?_blank(contact),
      'archived': false,
      'created_by': FirebaseAuth.instance.currentUser?.uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'inventory',
      entity: 'supplier',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен поставщик: ${name.trim()}',
    );
    final doc = await ref.get();
    return Supplier.fromMap({...?doc.data(), 'id': doc.id});
  }

  Future<void> update(Supplier s, {String? phone, String? contact}) async {
    await _col.doc(s.id).update(<String, dynamic>{
      'phone': _blank(phone) ?? FieldValue.delete(),
      'contact': _blank(contact) ?? FieldValue.delete(),
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'inventory',
      entity: 'supplier',
      entityId: s.id,
      action: 'update',
      summary: 'Изменён поставщик: ${s.name}',
    );
  }

  /// Убирает поставщика из выбора. Название в уже пробитых партиях остаётся —
  /// это снимок исторического факта, а не ссылка.
  Future<void> archive(Supplier s) async {
    await _col.doc(s.id).update(<String, dynamic>{
      'archived': true,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'inventory',
      entity: 'supplier',
      entityId: s.id,
      action: 'archive',
      summary: 'Убран поставщик: ${s.name}',
    );
  }

  static String? _blank(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка справочника поставщиков с готовым русским текстом.
class SupplierException implements Exception {
  const SupplierException(this.message);

  final String message;

  @override
  String toString() => message;
}
