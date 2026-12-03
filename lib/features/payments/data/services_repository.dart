import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/service_item.dart';

final servicesRepositoryProvider = Provider<ServicesRepository>(
  (ref) => ServicesRepository(FirebaseFirestore.instance),
);

/// Активные услуги (для выбора в форме оплаты).
final activeServicesProvider = FutureProvider<List<ServiceItem>>(
  (ref) => ref.watch(servicesRepositoryProvider).list(activeOnly: true),
);

/// Все услуги (для экрана управления прайс-листом).
final allServicesProvider = FutureProvider<List<ServiceItem>>(
  (ref) => ref.watch(servicesRepositoryProvider).list(),
);

/// Прайс-лист услуг «Цадмир» в **Firestore** (коллекция `services`). Сортировка
/// по названию (single-field индекс создаётся автоматически). Цена — KGS «сом».
class ServicesRepository {
  ServicesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('services');

  Future<List<ServiceItem>> list({bool activeOnly = false}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('name')
        .get();
    var items = snap.docs
        .map((d) => ServiceItem.fromMap({...d.data(), 'id': d.id}))
        .toList();
    if (activeOnly) items = items.where((s) => s.active).toList();
    return items;
  }

  /// Новая услуга. [referral] — ключ направления (`ReferralKind.key`);
  /// `null` — «без направления», поле не пишется. [kind] — вид услуги
  /// ([kServiceKinds]); `null` — не указан, поле не пишется (как у всех
  /// услуг до «Ибн Сина»).
  Future<void> add({
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
  }) async {
    final ref = await _col.add(
      newServiceData(
        clinicId: ClinicScope.current,
        uid: FirebaseAuth.instance.currentUser?.uid,
        name: name,
        price: price,
        category: category,
        referral: referral,
        kind: kind,
      ),
    );
    await logAudit(
      module: 'services',
      entity: 'service',
      entityId: ref.id,
      action: 'create',
      summary:
          'Добавлена услуга «${name.trim()}» · ${formatMoney(price.toString())}',
    );
  }

  /// Правка услуги. [referral] — новое направление; `null` — направление НЕ
  /// трогается (поле не пишется). Так экран, который о направлениях не
  /// знает, не снимет привязку молча при правке цены. Перевести услугу можно
  /// в другое направление; «без направления» остаются только старые услуги.
  ///
  /// [kind] — так же: `null` — вид НЕ трогается. Экран, который о виде
  /// услуги не знает (наполнение стандартными), не снимет его молча.
  Future<void> update(
    String id, {
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
  }) async {
    await _col.doc(id).update(<String, dynamic>{
      'name': name.trim(),
      'price': price,
      'category': (category == null || category.trim().isEmpty)
          ? FieldValue.delete()
          : category.trim(),
      if (_blank(referral) != null) 'referral': _blank(referral),
      if (_blank(kind) != null) 'kind': _blank(kind),
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'services',
      entity: 'service',
      entityId: id,
      action: 'update',
      summary:
          'Изменена услуга «${name.trim()}» · ${formatMoney(price.toString())}',
      changes: <String, dynamic>{
        'name': name.trim(),
        'price': price,
        if (_blank(referral) != null) 'referral': _blank(referral),
        if (_blank(kind) != null) 'kind': _blank(kind),
      },
    );
  }

  /// Несколько новых услуг ОДНИМ пакетом («Заполнить из прайса
  /// лаборатории»). Пакет — всё или ничего: сбой на середине не оставляет
  /// прайс наполовину заполненным, и повтор не задваивает уже записанное.
  /// Одна запись журнала на пакет: тридцать семь строк «Добавлена услуга»
  /// подряд в журнале не читаются. [summary] — что именно сделано, словами.
  ///
  /// Возвращает число записанных услуг.
  Future<int> addAll(
    List<NewService> services, {
    required String summary,
  }) async {
    if (services.isEmpty) return 0;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final batch = _db.batch();
    for (final s in services) {
      batch.set(
        _col.doc(),
        newServiceData(
          clinicId: ClinicScope.current,
          uid: uid,
          name: s.name,
          price: s.price,
          category: s.category,
          referral: s.referral,
          kind: s.kind,
        ),
      );
    }
    await batch.commit();
    await logAudit(
      module: 'services',
      entity: 'service',
      action: 'create',
      summary: summary,
    );
    return services.length;
  }

  Future<void> setActive(String id, bool active) async {
    await _col.doc(id).update(<String, dynamic>{
      'active': active,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'services',
      entity: 'service',
      entityId: id,
      action: 'status_change',
      summary: active ? 'Услуга включена' : 'Услуга отключена',
      changes: <String, dynamic>{'active': active},
    );
  }

  static String? _blank(String? v) {
    final s = v?.trim();
    return (s == null || s.isEmpty) ? null : s;
  }
}

/// Новая услуга для [ServicesRepository.addAll].
class NewService {
  const NewService({
    required this.name,
    required this.price,
    this.category,
    this.referral,
    this.kind,
  });

  final String name;
  final num price;
  final String? category;
  final String? referral;
  final String? kind;
}

/// Документ новой услуги — один для [ServicesRepository.add] и
/// [ServicesRepository.addAll]: две копии разошлись бы при первой правке
/// (у одной появилось бы поле, которого нет у другой).
Map<String, dynamic> newServiceData({
  required String? clinicId,
  required String? uid,
  required String name,
  required num price,
  String? category,
  String? referral,
  String? kind,
}) {
  String? blank(String? v) {
    final s = v?.trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  return <String, dynamic>{
    'clinic_id': clinicId,
    'name': name.trim(),
    'price': price,
    if (blank(category) != null) 'category': blank(category),
    if (blank(referral) != null) 'referral': blank(referral),
    if (blank(kind) != null) 'kind': blank(kind),
    'active': true,
    'created_by': uid,
    'created_at': FieldValue.serverTimestamp(),
  };
}
