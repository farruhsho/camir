import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/icd_code.dart';

final icdRepositoryProvider = Provider<IcdRepository>(
  (ref) => IcdRepository(FirebaseFirestore.instance),
);

/// Справочник МКБ-10 клиники (все коды, включая отключённые).
final icdCodesProvider = FutureProvider<List<IcdCode>>(
  (ref) => ref.watch(icdRepositoryProvider).list(),
);

/// Только активные коды — для выбора диагноза в карте пациента.
final activeIcdCodesProvider = FutureProvider<List<IcdCode>>(
  (ref) => ref.watch(icdRepositoryProvider).list(activeOnly: true),
);

/// Справочник МКБ-10 в **Firestore** (коллекция `icd_codes`).
///
/// Свой на каждую клинику: профиль центра определяет, какие нозологии вообще
/// имеют смысл в выпадашке. Сортировка по коду — так близкие диагнозы (B18.0,
/// B18.1, B18.2) стоят рядом.
class IcdRepository {
  IcdRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('icd_codes');

  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  Future<List<IcdCode>> list({bool activeOnly = false}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('code')
        .get();
    var items = <IcdCode>[];
    for (final d in snap.docs) {
      try {
        items.add(IcdCode.fromMap({...d.data(), 'id': d.id}));
      } catch (e) {
        debugPrint('icd: пропущен документ ${d.id}: $e');
      }
    }
    if (activeOnly) items = items.where((c) => c.active).toList();
    return items;
  }

  Future<String> add({
    required String code,
    required String title,
    String? chapter,
  }) async {
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      ...IcdCode(id: '', code: code, title: title, chapter: chapter).toMap(),
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'catalog',
      entity: 'icd_code',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен код МКБ-10 · ${code.trim()} — ${title.trim()}',
    );
    return ref.id;
  }

  Future<void> update(
    String id, {
    String? code,
    String? title,
    String? chapter,
    bool? active,
  }) async {
    final data = <String, dynamic>{
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    };
    if (code != null) data['code'] = code.trim();
    if (title != null) data['title'] = title.trim();
    if (chapter != null) {
      data['chapter'] = chapter.trim().isEmpty ? null : chapter.trim();
    }
    if (active != null) data['active'] = active;

    await _col.doc(id).update(data);
    await logAudit(
      module: 'catalog',
      entity: 'icd_code',
      entityId: id,
      action: 'update',
      summary: 'Изменён код МКБ-10',
      changes: data..remove('updated_at'),
    );
  }

  /// Заполняет справочник профильным подмножеством.
  ///
  /// Повторный вызов НЕ дублирует записи: уже существующие коды пропускаются.
  /// Это важно, потому что кнопка «Заполнить стандартными» доступна всегда, а
  /// дубли в справочнике диагнозов ломают и выбор, и когортный подсчёт.
  /// Возвращает число реально добавленных кодов.
  Future<int> seedProfile() async {
    final existing = {for (final c in await list()) c.code};
    final fresh = kIcdProfileSeed
        .where((e) => !existing.contains(e.code))
        .toList();
    if (fresh.isEmpty) return 0;

    final batch = _db.batch();
    for (final e in fresh) {
      batch.set(_col.doc(), <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'code': e.code,
        'title': e.title,
        'chapter': e.chapter,
        'active': true,
        'created_by': _uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
    await logAudit(
      module: 'catalog',
      entity: 'icd_code',
      action: 'create',
      summary:
          'Справочник МКБ-10 дополнен профильным подмножеством '
          '(${fresh.length})',
    );
    return fresh.length;
  }
}
