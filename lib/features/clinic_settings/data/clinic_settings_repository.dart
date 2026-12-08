import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../audit/data/audit_writer.dart';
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
/// Пишут супер-админ этой клиники, владелец платформы и (фаза 5д) держатель
/// `settings.manage` своей клиники — без «четырёх глаз»; читают все
/// активные сотрудники этой клиники — чек печатает кассир.
///
/// С фазы 5д КАЖДАЯ запись — вместе с записью журнала в той же транзакции
/// (правило `settingsAudited`: `change_id` документа — id записи журнала
/// этого пакета, `module == 'clinic_settings'`, `entity_id` и `clinic_id` —
/// клиника). Раньше журнал писался следом, без гарантии.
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
    // «Устарело» возвращается ЗНАЧЕНИЕМ и бросается после транзакции: на
    // Flutter web исключение, брошенное внутри обработчика runTransaction,
    // приходит из JS-обёртки нетипизированной ошибкой, и вместо «настройки
    // изменились, откройте заново» человек видел «Проверьте доступ и
    // соединение» (тот же дефект нашёлся у утверждения норм, фаза 2).
    // Транзакция могла повториться — значения берутся последнего прохода.
    var stale = false;
    var changes = const <String, Object?>{};
    await commitAuditedTransaction(
      _db,
      collection: 'clinic_settings',
      id: draft.clinicId,
      plan: (current) {
        final before = current == null
            ? null
            : ClinicSettings.fromMap(draft.clinicId, current);
        stale = clinicSettingsStale(base, before);
        if (stale) return null;
        changes = clinicSettingsChanges(before, draft);
        if (changes.isEmpty) return null;
        return clinicSettingsChange(
          draft,
          before: before,
          changes: changes,
          uid: uid,
        );
      },
    );
    if (stale) throw const ClinicSettingsStaleException();
    return changes;
  }
}

/// Запись настроек и запись журнала о ней — ОДНОЙ парой (фаза 5д, ТЗ 4.5):
/// документа нет — создание целиком, есть — только изменённые поля.
/// Журнал — той клиники, чьи настройки (владелец платформы правит их и из
/// своей домашней): `module` `clinic_settings`, `entity_id` — клиника.
/// Чистая функция — её проверяет тест вместе с формой правил.
AuditedChange clinicSettingsChange(
  ClinicSettings draft, {
  required ClinicSettings? before,
  required Map<String, Object?> changes,
  required String? uid,
}) => AuditedChange(
  target: PlannedWrite(
    collection: 'clinic_settings',
    id: draft.clinicId,
    create: before == null,
    data: before == null
        ? clinicSettingsCreateData(draft, uid: uid)
        : clinicSettingsUpdateData(changes, uid: uid),
  ),
  audit: AuditDraft(
    clinicId: draft.clinicId,
    module: 'clinic_settings',
    entity: 'clinic_settings',
    entityId: draft.clinicId,
    action: before == null ? 'create' : 'update',
    summary: clinicSettingsAuditSummary(changes),
    changes: clinicSettingsAuditChanges(
      changes,
      before: before?.fields ?? const <String, Object?>{},
    ),
  ),
);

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
