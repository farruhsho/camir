import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart' show clinicTodayIso;
import '../../audit/data/audit_repository.dart';
import '../../visits/domain/visit.dart';
import '../domain/cabinet.dart';

final cabinetsRepositoryProvider = Provider<CabinetsRepository>(
  (ref) => CabinetsRepository(FirebaseFirestore.instance),
);

/// Активные кабинеты — для пикера при вызове.
final cabinetsProvider = FutureProvider<List<Cabinet>>(
  (ref) => ref.watch(cabinetsRepositoryProvider).list(),
);

/// Живая лента вызовов для табло.
///
/// Подписка, а не опрос: табло висит на экране весь день, и пациент должен
/// увидеть свой номер в момент вызова, а не через минуту.
final boardCallsProvider = StreamProvider<List<BoardCall>>(
  (ref) => ref.watch(cabinetsRepositoryProvider).watchBoard(),
);

class CabinetsRepository {
  CabinetsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('cabinets');
  CollectionReference<Map<String, dynamic>> get _visits =>
      _db.collection('visits');

  Future<List<Cabinet>> list() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    // Архивные фильтруем на КЛИЕНТЕ: у Firestore-фильтра по отсутствующему
    // полю легаси-документы выпали бы.
    return snap.docs
        .map((d) => Cabinet.fromMap({...d.data(), 'id': d.id}))
        .where((c) => c.active)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<Cabinet> add({
    required String name,
    String? floor,
    String? specialistName,
  }) async {
    final error = validateCabinet(name);
    if (error != null) throw CabinetException(error);
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'name': name.trim(),
      'floor': ?_blank(floor),
      'specialist_name': ?_blank(specialistName),
      'active': true,
      'created_by': FirebaseAuth.instance.currentUser?.uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'cabinets',
      entity: 'cabinet',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен кабинет: ${name.trim()}',
    );
    final doc = await ref.get();
    return Cabinet.fromMap({...?doc.data(), 'id': doc.id});
  }

  Future<void> archive(Cabinet c) async {
    await _col.doc(c.id).update(<String, dynamic>{
      'active': false,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'cabinets',
      entity: 'cabinet',
      entityId: c.id,
      action: 'archive',
      summary: 'Убран кабинет: ${c.name}',
    );
  }

  /// Вызывает пациента в кабинет.
  ///
  /// Статус приёма НЕ меняется: пациент может отойти, и звать придётся снова, а
  /// повторный вызов не должен «откатывать» оплату или завершение. Вызов — это
  /// событие, а не состояние приёма.
  Future<void> call(Visit visit, Cabinet cabinet) async {
    await _visits.doc(visit.id).update(<String, dynamic>{
      'cabinet_id': cabinet.id,
      'cabinet_name': cabinet.name,
      'called_at': FieldValue.serverTimestamp(),
      'called_by': FirebaseAuth.instance.currentUser?.uid,
    });
    await logAudit(
      module: 'reception',
      entity: 'visit',
      entityId: visit.id,
      action: 'call',
      summary: 'Вызван талон № ${visit.queueNumber} → ${cabinet.name}',
      changes: <String, dynamic>{'cabinet_id': cabinet.id},
    );
  }

  /// Лента вызовов за сегодня.
  ///
  /// Из документа приёма на табло берутся ТОЛЬКО номер талона и кабинет: имя
  /// пациента остаётся здесь, в приложении, и на экран в зале ожидания не
  /// попадает никогда.
  ///
  /// День — бишкекский ([clinicTodayIso]), тот же, которым регистратура
  /// датирует приём (`VisitRepository.todayIso`). Раньше табло брало день
  /// по поясу СВОЕГО устройства: телевизор в зале с другим поясом, чем у
  /// регистратуры, около полуночи по Бишкеку искал вызовы не того дня и
  /// показывал пустую ленту.
  Stream<List<BoardCall>> watchBoard() {
    final today = clinicTodayIso();
    return _visits
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('day', isEqualTo: today)
        .snapshots()
        .map((snap) {
          final calls = <BoardCall>[];
          for (final d in snap.docs) {
            final data = d.data();
            final calledAt = data['called_at'];
            if (calledAt is! Timestamp) continue;
            calls.add(
              BoardCall(
                queueNumber: (data['queue_number'] as num?)?.toInt() ?? 0,
                cabinetName: (data['cabinet_name'] as String?) ?? '',
                specialistName: data['called_specialist'] as String?,
                calledAt: calledAt.toDate(),
              ),
            );
          }
          return boardOrder(calls);
        });
  }

  static String? _blank(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка справочника кабинетов с готовым русским текстом.
class CabinetException implements Exception {
  const CabinetException(this.message);

  final String message;

  @override
  String toString() => message;
}
