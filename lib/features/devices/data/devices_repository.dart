import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/device.dart';

final devicesRepositoryProvider = Provider<DevicesRepository>(
  (ref) => DevicesRepository(FirebaseFirestore.instance),
);

final devicesProvider = FutureProvider<List<Device>>(
  (ref) => ref.watch(devicesRepositoryProvider).list(),
);

class DevicesRepository {
  DevicesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('devices');

  Future<List<Device>> list() async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .get();
    return snap.docs
        .map((d) => Device.fromMap({...d.data(), 'id': d.id}))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<Device> add({
    required String name,
    String? model,
    String? serialNo,
    String? inventoryNo,
    String? cabinetName,
    String? verifiedIso,
    int? verificationMonths,
  }) async {
    final error = validateDevice(
      name: name,
      verificationMonths: verificationMonths,
      verifiedIso: verifiedIso,
    );
    if (error != null) throw DeviceException(error);

    final uid = FirebaseAuth.instance.currentUser?.uid;
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'name': name.trim(),
      'model': ?_blank(model),
      'serial_no': ?_blank(serialNo),
      'inventory_no': ?_blank(inventoryNo),
      'cabinet_name': ?_blank(cabinetName),
      'status': kDeviceWorking,
      'verified_iso': ?_blank(verifiedIso),
      'verification_months': ?verificationMonths,
      'created_by': uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'devices',
      entity: 'device',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен прибор: ${name.trim()}',
    );
    final doc = await ref.get();
    return Device.fromMap({...?doc.data(), 'id': doc.id});
  }

  /// Отмечает пройденную поверку.
  ///
  /// Отдельная операция, а не общая правка карточки: поверка — это событие с
  /// датой, и от неё считается срок годности всех результатов прибора. Дату
  /// вперёд не принимаем: «поверим в следующем месяце» не то же самое, что
  /// «поверено», а срок от будущей даты дал бы ложное спокойствие.
  Future<void> markVerified(
    Device device, {
    required String verifiedIso,
    int? verificationMonths,
    DateTime? now,
  }) async {
    final d = DateTime.tryParse(verifiedIso);
    if (d == null) throw const DeviceException('Неверная дата поверки.');
    final today = now ?? DateTime.now();
    if (d.isAfter(DateTime(today.year, today.month, today.day))) {
      throw const DeviceException(
        'Дата поверки в будущем. Отметьте поверку, когда она пройдена.',
      );
    }
    await _col.doc(device.id).update(<String, dynamic>{
      'verified_iso': verifiedIso,
      'verification_months': ?verificationMonths,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'devices',
      entity: 'device',
      entityId: device.id,
      action: 'update',
      summary: 'Поверка ${device.name}: $verifiedIso',
      changes: <String, dynamic>{
        'verified_iso': verifiedIso,
        'verification_months': ?verificationMonths,
      },
    );
  }

  Future<void> setStatus(Device device, String status) async {
    await _col.doc(device.id).update(<String, dynamic>{
      'status': status,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'devices',
      entity: 'device',
      entityId: device.id,
      action: 'status_change',
      summary:
          '${device.name}: ${device.statusLabel} → '
          '${kDeviceStatusLabels[status] ?? status}',
    );
  }

  static String? _blank(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Ошибка реестра оборудования с готовым русским текстом.
class DeviceException implements Exception {
  const DeviceException(this.message);

  final String message;

  @override
  String toString() => message;
}
