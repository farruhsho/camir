import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/clinic_settings.dart';

final clinicSettingsRepositoryProvider = Provider<ClinicSettingsRepository>(
  (ref) => ClinicSettingsRepository(
    FirebaseFirestore.instance,
    FirebaseAuth.instance,
  ),
);

/// Настройки АКТИВНОЙ клиники сессии (`clinic_settings/{ClinicScope.current}`)
/// — живая подписка. `null` — настроек нет (документ не заведён) или клиника
/// сессии не назначена.
///
/// ЖИВАЯ, а не разовое чтение: супер-админ меняет реквизиты, и следующий
/// чек кассира должен выйти уже с ними, без перезахода.
///
/// keep-alive и в `kClinicScopedProviders`: держит реквизиты ЭТОЙ клиники.
/// Без сброса владелец платформы, переключившись из «Цадмир» в «Ибн Сина»,
/// печатал бы чек «Ибн Сина» с логотипом и ИНН «Цадмир» (подписка жила бы
/// на прежний документ).
final clinicSettingsProvider = StreamProvider<ClinicSettings?>((ref) {
  final id = ClinicScope.current;
  if (id == null || id.isEmpty) return Stream<ClinicSettings?>.value(null);
  return ref.watch(clinicSettingsRepositoryProvider).watch(id);
});

/// Настройки клиники в Firestore (`clinic_settings`).
///
/// Пишут супер-админ этой клиники и владелец платформы (правила
/// `clinicSettingsWriter`); читают все активные сотрудники этой клиники —
/// чек печатает кассир.
class ClinicSettingsRepository {
  ClinicSettingsRepository(this._db, this._auth);

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('clinic_settings');

  /// Живые настройки клиники [clinicId]; `null` — документа нет.
  ///
  /// Документ — путём (id = клиника), а не запросом: правило чтения
  /// сверяет путь, и у клиники без настроек ответ — «документа нет», а не
  /// отказ.
  Stream<ClinicSettings?> watch(String clinicId) =>
      _col.doc(clinicId).snapshots().map((doc) {
        final data = doc.data();
        if (!doc.exists || data == null) return null;
        return ClinicSettings.fromMap(doc.id, data);
      });

  /// Сохраняет черновик [draft] клиники [draft.clinicId].
  ///
  /// Транзакцией: документа нет — создаётся целиком с `created_*`, есть —
  /// пишутся только изменённые поля (стёртое — удаляется из документа, а не
  /// пишется пустой строкой: печать читает «нет поля» как «не задано»).
  /// Без транзакции два супер-админа, сохраняющих первую версию
  /// одновременно, оба писали бы «создание» — второе переписало бы
  /// `created_at`, и правила отклонили бы его как правку закреплённого
  /// поля, а человек увидел бы «Недостаточно прав».
  ///
  /// [base] — настройки, с которых форма начала правку (`null` — открыта
  /// на пустых). Если на сервере сейчас ДРУГОЕ содержимое, запись
  /// отклоняется ([ClinicSettingsStaleException]): разница черновика с
  /// сервером включила бы чужие правки как «стёртые» поля — форма,
  /// открытая на пустых, пока настройки ещё грузились, удалила бы все
  /// реквизиты клиники.
  ///
  /// Возвращает изменения (ключ → новое значение); пусто — ничего не
  /// записано.
  Future<Map<String, Object?>> save(
    ClinicSettings draft, {
    required ClinicSettings? base,
  }) async {
    final errors = validateClinicSettings(draft);
    if (errors.isNotEmpty) {
      throw ClinicSettingsException(errors.values.first);
    }
    final uid = _auth.currentUser?.uid;
    final ref = _col.doc(draft.clinicId);
    // «Устарело» возвращается ЗНАЧЕНИЕМ (null) и бросается после
    // транзакции: на Flutter web исключение, брошенное внутри обработчика
    // runTransaction, приходит из JS-обёртки нетипизированной ошибкой, и
    // вместо «настройки изменились, откройте заново» человек видел «Проверьте
    // доступ и соединение» (тот же дефект нашёлся у утверждения норм, фаза 2).
    // «Было» для журнала (фаза 5б, [auditDiff]) — из того же чтения, что и
    // разница: транзакция могла повториться, берётся последнее.
    var wasFields = const <String, Object?>{};
    final changes = await _db.runTransaction<Map<String, Object?>?>((tx) async {
      final snap = await tx.get(ref);
      final data = snap.data();
      final before = (snap.exists && data != null)
          ? ClinicSettings.fromMap(snap.id, data)
          : null;
      wasFields = before?.fields ?? const <String, Object?>{};
      if (clinicSettingsStale(base, before)) return null;
      final changes = clinicSettingsChanges(before, draft);
      if (changes.isEmpty) return changes;
      if (before == null) {
        tx.set(ref, clinicSettingsCreateData(draft, uid: uid));
      } else {
        tx.update(ref, clinicSettingsUpdateData(changes, uid: uid));
      }
      return changes;
    });
    if (changes == null) throw const ClinicSettingsStaleException();
    if (changes.isEmpty) return changes;
    await logAudit(
      module: 'clinics',
      entity: 'clinic_settings',
      entityId: draft.clinicId,
      action: 'update',
      summary: clinicSettingsAuditSummary(changes),
      changes: clinicSettingsAuditChanges(changes, before: wasFields),
      // Журнал той клиники, чьи настройки, — владелец платформы правит их и
      // из своей домашней (см. ClinicsRepository).
      clinicId: draft.clinicId,
    );
    return changes;
  }
}

/// Документ при первом сохранении: заданные поля и служебные метки.
Map<String, dynamic> clinicSettingsCreateData(
  ClinicSettings draft, {
  required String? uid,
}) => <String, dynamic>{
  'clinic_id': draft.clinicId,
  for (final e in draft.fields.entries)
    if (e.value != null) e.key: e.value,
  'created_by': uid,
  'created_at': FieldValue.serverTimestamp(),
  'updated_by': uid,
  'updated_at': FieldValue.serverTimestamp(),
};

/// Правка существующего документа: изменённые поля, стёртые — удаляются.
Map<String, dynamic> clinicSettingsUpdateData(
  Map<String, Object?> changes, {
  required String? uid,
}) => <String, dynamic>{
  for (final e in changes.entries) e.key: e.value ?? FieldValue.delete(),
  'updated_by': uid,
  'updated_at': FieldValue.serverTimestamp(),
};

/// Настройки на сервере изменились с тех пор, как форма их показала.
class ClinicSettingsStaleException extends ClinicSettingsException {
  const ClinicSettingsStaleException()
    : super(
        'Пока форма была открыта, настройки этой клиники изменились '
        '(другой сотрудник, другая вкладка или они ещё загружались). '
        'Ничего не записано — откройте «Настройки клиники» заново и '
        'внесите правку ещё раз.',
      );
}

/// Ошибка настроек клиники, понятная человеку.
class ClinicSettingsException implements Exception {
  const ClinicSettingsException(this.message);
  final String message;
  @override
  String toString() => message;
}
