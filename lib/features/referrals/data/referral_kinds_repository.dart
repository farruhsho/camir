import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/referral_kind.dart';

final referralKindsRepositoryProvider = Provider<ReferralKindsRepository>(
  (ref) => ReferralKindsRepository(FirebaseFirestore.instance),
);

/// Весь справочник направлений клиники, включая скрытые, — для экрана
/// управления и для подписей истории. Keep-alive: стоит в
/// `kClinicScopedProviders`, после правки экран его инвалидирует.
final allReferralKindsProvider = FutureProvider<ReferralKindsLoad>(
  (ref) => ref.watch(referralKindsRepositoryProvider).load(),
);

/// Активные направления в порядке выбора — для Регистратуры и карты.
final activeReferralKindsProvider = FutureProvider<List<ReferralKind>>(
  (ref) async => (await ref.watch(allReferralKindsProvider.future)).active,
);

/// Ошибка справочника направлений, понятная человеку (показывается как есть).
class ReferralKindException implements Exception {
  const ReferralKindException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Справочник направлений клиники в Firestore (коллекция `referral_kinds`).
///
/// Id документа — `{clinic_id}__{key}`: повторное «Заполнить стандартными»
/// идемпотентно (тот же документ, а не дубль), а правила сверяют, что id
/// принадлежит клинике сотрудника. Сортировка — на клиенте: без `orderBy`
/// запросу не нужен составной индекс (эмулятор индексы не требует, и
/// забытый индекс уронил бы экран только у клиники).
///
/// Пока у клиники нет ни одного сохранённого направления, [load] отдаёт
/// стандартный набор [kStandardReferralKinds] с пометкой
/// `standardFallback`. Любая правка сначала сохраняет стандартный набор:
/// иначе добавление одного своего направления к «пустой» клинике оставило
/// бы в списке ТОЛЬКО его, и стандартные направления молча пропали бы.
class ReferralKindsRepository {
  ReferralKindsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('referral_kinds');

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  static String get _clinic {
    final c = ClinicScope.current;
    if (c == null || c.isEmpty) {
      throw const ReferralKindException('Клиника сессии не определена');
    }
    return c;
  }

  /// Id документа направления [key] клиники сессии.
  static String docIdFor(String key) => referralDocId(_clinic, key);

  /// Стандартный пункт из кода имеет id = key; сохранённый — составной.
  static String _resolveId(String id) => id.contains('__') ? id : docIdFor(id);

  Future<QuerySnapshot<Map<String, dynamic>>> _query() =>
      _col.where('clinic_id', isEqualTo: _clinic).get();

  Future<ReferralKindsLoad> load() async {
    final snap = await _query();
    if (snap.docs.isEmpty) {
      return ReferralKindsLoad(
        kinds: sortReferralKinds(kStandardReferralKinds),
        standardFallback: true,
        fromCache: snap.metadata.isFromCache,
      );
    }
    final kinds = <ReferralKind>[];
    for (final d in snap.docs) {
      try {
        kinds.add(ReferralKind.fromMap(d.id, d.data()));
      } catch (_) {
        // Несовместимый документ не роняет весь список.
      }
    }
    return ReferralKindsLoad(
      kinds: sortReferralKinds(kinds),
      standardFallback: false,
      fromCache: snap.metadata.isFromCache,
    );
  }

  /// Сохраняет стандартный набор для клиники сессии. Уже сохранённые
  /// направления (по id `{clinic}__{key}`) пропускаются — повторный вызов
  /// ничего не дублирует и не перетирает переименованные.
  Future<void> seedStandard() async {
    await _seedMissing(await _query());
  }

  Future<int> _seedMissing(QuerySnapshot<Map<String, dynamic>> snap) async {
    final clinic = _clinic;
    var fresh = missingStandardKinds(clinic, {for (final d in snap.docs) d.id});
    if (fresh.isEmpty) return 0;
    try {
      await _commitSeed(clinic, fresh);
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      // ГОНКА ДВУХ РАБОЧИХ МЕСТ. Между запросом и записью другое место
      // могло сохранить те же стандартные направления. Тогда `set` по уже
      // существующему id — это правка, меняющая `created_at`, и правила
      // отклоняют ВЕСЬ пакет. Раньше сотрудник видел голое «недостаточно
      // прав», хотя список у клиники уже есть. Переспрашиваем сервер (не
      // кэш) и дописываем только то, чего там действительно нет; настоящий
      // отказ в праве повторится и уйдёт наверх как был.
      final again = await _col
          .where('clinic_id', isEqualTo: clinic)
          .get(const GetOptions(source: Source.server));
      fresh = missingStandardKinds(clinic, {for (final d in again.docs) d.id});
      if (fresh.isEmpty) return 0;
      await _commitSeed(clinic, fresh);
    }
    await logAudit(
      module: 'referrals',
      entity: 'referral_kind',
      action: 'create',
      summary:
          'Направления: сохранён стандартный набор '
          '(${fresh.map((k) => k.name).join(', ')})',
    );
    return fresh.length;
  }

  Future<void> _commitSeed(String clinic, List<ReferralKind> kinds) async {
    final batch = _db.batch();
    for (final k in kinds) {
      batch.set(_col.doc(referralDocId(clinic, k.key)), <String, dynamic>{
        ...k.toMap(),
        'clinic_id': clinic,
        'created_by': _uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  /// Перед любой правкой: у клиники без сохранённого списка сначала
  /// сохраняется стандартный (см. комментарий класса).
  Future<List<ReferralKind>> _ensureSaved() async {
    var snap = await _query();
    if (snap.docs.isEmpty) {
      await _seedMissing(snap);
      snap = await _query();
    }
    return [for (final d in snap.docs) ReferralKind.fromMap(d.id, d.data())];
  }

  /// Новое направление клиники — в конец списка.
  Future<ReferralKind> create({
    required String name,
    String? targetModule,
  }) async {
    final error = validateReferralName(name);
    if (error != null) throw ReferralKindException(error);
    _checkTarget(targetModule);
    final existing = await _ensureSaved();
    final clean = name.trim();
    if (existing.any((k) => k.name.toLowerCase() == clean.toLowerCase())) {
      throw ReferralKindException('Направление «$clean» уже есть');
    }
    final keys = {for (final k in existing) k.key};
    final key = _newKey(keys);
    final maxOrder = existing
        .where((k) => k.order != ReferralKind.kOrderUnknown)
        .fold<int>(-1, (m, k) => k.order > m ? k.order : m);
    final kind = ReferralKind(
      id: docIdFor(key),
      key: key,
      name: clean,
      order: maxOrder + 1,
      targetModule: targetModule,
    );
    await _col.doc(kind.id).set(<String, dynamic>{
      ...kind.toMap(),
      'clinic_id': _clinic,
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'referrals',
      entity: 'referral_kind',
      entityId: kind.id,
      action: 'create',
      summary: 'Добавлено направление «$clean»',
    );
    return kind;
  }

  /// Правит название, порядок и раздел. Ключ не меняется никогда: по нему
  /// старые карты и приёмы находят подпись.
  Future<void> update(ReferralKind k) async {
    final error = validateReferralName(k.name);
    if (error != null) throw ReferralKindException(error);
    _checkTarget(k.targetModule);
    await _ensureSaved();
    final id = _resolveId(k.id);
    await _col.doc(id).update(<String, dynamic>{
      'name': k.name.trim(),
      'order': k.order < 0 ? 0 : k.order,
      'target_module': (k.targetModule == null || k.targetModule!.isEmpty)
          ? FieldValue.delete()
          : k.targetModule,
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'referrals',
      entity: 'referral_kind',
      entityId: id,
      action: 'update',
      summary: 'Изменено направление «${k.name.trim()}»',
      changes: <String, dynamic>{
        'name': k.name.trim(),
        'order': k.order,
        'target_module': k.targetModule,
      },
    );
  }

  /// Скрыть (active=false) или вернуть направление. Удаления нет: ключ лежит
  /// в картах и приёмах, а правила запрещают delete.
  Future<void> setActive(String id, bool active) async {
    await _ensureSaved();
    final docId = _resolveId(id);
    await _col.doc(docId).update(<String, dynamic>{
      'active': active,
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'referrals',
      entity: 'referral_kind',
      entityId: docId,
      action: active ? 'status_change' : 'archive',
      summary: active ? 'Направление возвращено в выбор' : 'Направление скрыто',
      changes: <String, dynamic>{'active': active},
    );
  }

  /// Сохраняет порядок: [idsInOrder] получают order 0, 1, 2… Остальные
  /// направления клиники (не названные) встают следом в прежнем порядке.
  Future<void> saveOrder(List<String> idsInOrder) async {
    final existing = await _ensureSaved();
    final changes = referralReorder(existing, [
      for (final id in idsInOrder) _resolveId(id),
    ]);
    if (changes.isEmpty) return;
    final batch = _db.batch();
    for (final MapEntry(key: id, value: order) in changes.entries) {
      batch.update(_col.doc(id), <String, dynamic>{
        'order': order,
        'updated_by': _uid,
        'updated_at': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
    final names = {for (final k in existing) k.id: k.name};
    final after = sortReferralKinds([
      for (final k in existing) k.copyWith(order: changes[k.id] ?? k.order),
    ]);
    await logAudit(
      module: 'referrals',
      entity: 'referral_kind',
      action: 'update',
      summary:
          'Изменён порядок направлений: '
          '${after.map((k) => names[k.id]).join(' → ')}',
    );
  }

  static void _checkTarget(String? targetModule) {
    if (targetModule == null || targetModule.isEmpty) return;
    if (!kReferralTargetRoutes.containsKey(targetModule)) {
      throw ReferralKindException(
        'Раздел «$targetModule» не принимает направления',
      );
    }
  }

  /// Ключ нового направления. Название — кириллица, а ключ обязан быть
  /// латиницей (`^[a-z0-9_-]+$`, его проверяют правила), поэтому ключ не
  /// выводится из названия: `k` + время в base36 — уникален в клинике и не
  /// меняется при переименовании.
  static String _newKey(Set<String> taken) {
    var n = DateTime.now().microsecondsSinceEpoch;
    while (true) {
      final key = 'k${n.toRadixString(36)}';
      if (!taken.contains(key)) return key;
      n++;
    }
  }
}
