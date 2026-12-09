import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/platform_med_access.dart';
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

  /// Срок разрешения владельцу платформы на медданные клиники [clinicId]
  /// (фаза 5ж) — разовым чтением документа настроек; `null` — закрыто
  /// (документа или ключа нет). Для «всех клиник» у владельца: финансы и
  /// журнал решают по нему, запрашивать ли приёмы, счета и весь журнал.
  /// Ошибка чтения пробрасывается — вызывающий считает её «закрыто».
  Future<DateTime?> readPlatformMedUntil(String clinicId) async {
    final doc = await _col.doc(clinicId).get();
    final data = doc.data();
    if (!doc.exists || data == null) return null;
    return ClinicSettings.fromMap(doc.id, data).platformMedicalReadUntil;
  }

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

  /// Открыть владельцу платформы доступ к медданным клиники [clinicId] до
  /// [until] или закрыть его (`until == null`) — фаза 5ж, ТЗ 4.7, 5.11.
  ///
  /// Только супер-админ САМОЙ клиники (правило `medGrantOk`; владелец
  /// платформы, супер чужой клиники и держатель `settings.manage` получают
  /// отказ) — экран показывает кнопки только ему ([platformMedGrantAllowed]).
  /// Срок — не дольше 31 дня. Одной транзакцией с записью журнала
  /// (`settingsAudited`), и правкой, и созданием документа настроек: у
  /// клиники без настроек документ заводится с одним этим ключом.
  ///
  /// Возвращает, было ли что писать (закрыть уже закрытое — нечего).
  Future<bool> setPlatformMedGrant({
    required String clinicId,
    required DateTime? until,
  }) {
    final uid = _auth.currentUser?.uid;
    if (until != null &&
        until.isAfter(DateTime.now().add(kPlatformMedGrantMax))) {
      throw const ClinicSettingsException(
        'Доступ открывается не дольше чем на 31 день.',
      );
    }
    return commitAuditedTransaction(
      _db,
      collection: 'clinic_settings',
      id: clinicId,
      plan: (current) => platformMedGrantChange(
        clinicId: clinicId,
        current: current,
        until: until,
        uid: uid,
      ),
    );
  }
}

/// Кто выдаёт и закрывает разрешение на медданные: супер-админ клиники
/// сессии, которая ему своя, и не владелец платформы (он выдал бы его сам
/// себе) — то же, что правило `medGrantOk`.
bool platformMedGrantAllowed({
  required bool isSuperuser,
  required bool isPlatformAdmin,
  required String? clinicId,
  required String? homeClinic,
}) =>
    isSuperuser &&
    !isPlatformAdmin &&
    clinicId != null &&
    clinicId.isNotEmpty &&
    clinicId == homeClinic;

/// Запись разрешения на медданные и запись журнала о ней — ОДНОЙ парой
/// (фаза 5ж). Чистая функция — её проверяет тест вместе с формой правил.
///
/// [current] — документ настроек в транзакции (`null` — его нет: создание
/// с ключами `clinic_id`, `platform_medical_read_until`, `created_*`,
/// `updated_*`). Правка пишет только ключ разрешения и `updated_*`;
/// «закрыть» — `null` (не удаление ключа: правило читает `null` как
/// «закрыто» и не спотыкается об отсутствующее поле). `change_id` ставит
/// писатель журнала.
///
/// Журнал — клиники [clinicId], `module`/`entity` `clinic_settings`
/// (`settingsAudited`), действие `med_access_open` или `med_access_close`,
/// «было/стало» срока строкой «ДД.ММ.ГГГГ ЧЧ:ММ».
///
/// `null` — писать нечего: закрыть, когда документа нет или ключ уже
/// `null`/отсутствует.
AuditedChange? platformMedGrantChange({
  required String clinicId,
  required Map<String, dynamic>? current,
  required DateTime? until,
  required String? uid,
}) {
  final hadKey = current != null && current.containsKey(kPlatformMedUntilKey);
  final before = current == null
      ? null
      : ClinicSettings.fromMap(clinicId, current).platformMedicalReadUntil;
  // Закрыть закрытое (документа нет, ключа нет или он уже null) — писать
  // нечего. Мусор вместо срока (не Timestamp) — пишем null: закрытие
  // записано явно.
  if (until == null && (!hadKey || current[kPlatformMedUntilKey] == null)) {
    return null;
  }
  final ts = until == null ? null : Timestamp.fromDate(until);
  final create = current == null;
  final data = create
      ? <String, dynamic>{
          'clinic_id': clinicId,
          kPlatformMedUntilKey: ts,
          'created_by': uid,
          'created_at': FieldValue.serverTimestamp(),
          'updated_by': uid,
          'updated_at': FieldValue.serverTimestamp(),
        }
      : <String, dynamic>{
          kPlatformMedUntilKey: ts,
          'updated_by': uid,
          'updated_at': FieldValue.serverTimestamp(),
        };
  final changes = <String, dynamic>{
    kPlatformMedUntilKey: <String, Object?>{
      'from': before == null ? null : platformMedFmt(before),
      'to': until == null ? null : platformMedFmt(until),
    },
  };
  final was = before == null ? '' : ' (было: до ${platformMedFmt(before)})';
  final target = PlannedWrite(
    collection: 'clinic_settings',
    id: clinicId,
    create: create,
    data: data,
  );
  if (until == null) {
    return AuditedChange(
      target: target,
      audit: AuditDraft(
        clinicId: clinicId,
        module: 'clinic_settings',
        entity: 'clinic_settings',
        entityId: clinicId,
        action: 'med_access_close',
        summary: 'Доступ владельца платформы к медданным клиники закрыт$was',
        changes: changes,
      ),
    );
  }
  return AuditedChange(
    target: target,
    audit: AuditDraft(
      clinicId: clinicId,
      module: 'clinic_settings',
      entity: 'clinic_settings',
      entityId: clinicId,
      action: 'med_access_open',
      summary:
          'Доступ владельца платформы к медданным клиники открыт до '
          '${platformMedFmt(until)}$was',
      changes: changes,
    ),
  );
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
