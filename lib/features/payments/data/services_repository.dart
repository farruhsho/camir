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
  ///
  /// [analysisTypeIds] — виды анализов, которые порождает услуга (фаза 3
  /// «Ибн Сина»: по ним регистрация создаёт назначения в лабораторию).
  /// `null` или пусто — поле не пишется.
  ///
  /// [priceFixed] — `false`: цену вводит регистратор при записи
  /// ([ServiceItem.priceFixed]); `true` — поле не пишется (нет поля — цена
  /// фиксированная, как у всех услуг до выключателя).
  Future<void> add({
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
    List<String>? analysisTypeIds,
    bool priceFixed = true,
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
        analysisTypeIds: analysisTypeIds,
        priceFixed: priceFixed,
      ),
    );
    await logAudit(
      module: 'services',
      entity: 'service',
      entityId: ref.id,
      action: 'create',
      summary:
          'Добавлена услуга «${name.trim()}» · ${formatMoney(price.toString())}'
          '${priceFixedAuditNote(priceFixed)}',
    );
  }

  /// Правка услуги. [referral] — новое направление; `null` — направление НЕ
  /// трогается (поле не пишется). Так экран, который о направлениях не
  /// знает, не снимет привязку молча при правке цены. Перевести услугу можно
  /// в другое направление; «без направления» остаются только старые услуги.
  ///
  /// [kind] — так же: `null` — вид НЕ трогается. Экран, который о виде
  /// услуги не знает (наполнение стандартными), не снимет его молча.
  ///
  /// [analysisTypeIds] — так же: `null` — связь с видами анализов НЕ
  /// трогается (экран без «Лабораторного процесса» о ней не знает и не
  /// должен стирать); список, в том числе пустой, — записывается как есть
  /// (пустой — «связь снята»).
  ///
  /// [priceFixed] — так же: `null` — выключатель «Фиксированная цена» НЕ
  /// трогается (наполнение стандартными услугами о нём не знает и не должно
  /// молча возвращать фиброскану фиксированную цену); `true`/`false` —
  /// записывается.
  Future<void> update(
    String id, {
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
    List<String>? analysisTypeIds,
    bool? priceFixed,
  }) async {
    await _col
        .doc(id)
        .update(
          serviceUpdateData(
            uid: FirebaseAuth.instance.currentUser?.uid,
            name: name,
            price: price,
            category: category,
            referral: referral,
            kind: kind,
            analysisTypeIds: analysisTypeIds,
            priceFixed: priceFixed,
          ),
        );
    await logAudit(
      module: 'services',
      entity: 'service',
      entityId: id,
      action: 'update',
      summary:
          'Изменена услуга «${name.trim()}» · ${formatMoney(price.toString())}'
          '${priceFixed == null ? '' : priceFixedAuditNote(priceFixed, changed: true)}',
      changes: <String, dynamic>{
        'name': name.trim(),
        'price': price,
        if (_blank(referral) != null) 'referral': _blank(referral),
        if (_blank(kind) != null) 'kind': _blank(kind),
        if (analysisTypeIds != null)
          'analysis_type_ids': cleanServiceAnalysisTypeIds(analysisTypeIds),
        'price_fixed': ?priceFixed,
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
  List<String>? analysisTypeIds,
  bool priceFixed = true,
}) {
  String? blank(String? v) {
    final s = v?.trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  final types = cleanServiceAnalysisTypeIds(analysisTypeIds ?? const []);
  return <String, dynamic>{
    'clinic_id': clinicId,
    'name': name.trim(),
    'price': price,
    if (blank(category) != null) 'category': blank(category),
    if (blank(referral) != null) 'referral': blank(referral),
    if (blank(kind) != null) 'kind': blank(kind),
    if (types.isNotEmpty) 'analysis_type_ids': types,
    // Только «не фиксированная»: у фиксированной документ прежний (нет поля
    // — фиксированная), и старые сборки читают его так же.
    if (!priceFixed) 'price_fixed': false,
    'active': true,
    'created_by': uid,
    'created_at': FieldValue.serverTimestamp(),
  };
}

/// Поля правки услуги для [ServicesRepository.update] — отдельной функцией,
/// чтобы тест видел, что именно уходит в документ (`null` у [referral],
/// [kind], [analysisTypeIds] и [priceFixed] — поле НЕ трогается).
Map<String, dynamic> serviceUpdateData({
  required String? uid,
  required String name,
  required num price,
  String? category,
  String? referral,
  String? kind,
  List<String>? analysisTypeIds,
  bool? priceFixed,
}) {
  String? blank(String? v) {
    final s = v?.trim();
    return (s == null || s.isEmpty) ? null : s;
  }

  return <String, dynamic>{
    'name': name.trim(),
    'price': price,
    'category': blank(category) ?? FieldValue.delete(),
    'referral': ?blank(referral),
    'kind': ?blank(kind),
    if (analysisTypeIds != null)
      'analysis_type_ids': cleanServiceAnalysisTypeIds(analysisTypeIds),
    'price_fixed': ?priceFixed,
    'updated_by': uid,
    'updated_at': FieldValue.serverTimestamp(),
  };
}

/// Пометка о цене в журнале действий: свободную цену видно и в строке
/// журнала, а не только в «изменениях». [changed] — правка: тогда сказано и
/// возвращение к фиксированной.
String priceFixedAuditNote(bool priceFixed, {bool changed = false}) {
  if (!priceFixed) return ' · цена вводится при регистрации';
  return changed ? ' · цена фиксированная' : '';
}

/// Список видов анализов услуги для записи: без пустых строк и повторов, в
/// порядке выбора. Повтор дал бы два назначения на один анализ.
List<String> cleanServiceAnalysisTypeIds(List<String> ids) {
  final out = <String>[];
  for (final id in ids) {
    final t = id.trim();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }
  return out;
}
