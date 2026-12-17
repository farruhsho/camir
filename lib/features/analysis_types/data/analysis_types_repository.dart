import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../analyses/domain/analysis_record.dart' show kAnalysisTypes;
import '../../audit/data/audit_repository.dart';
import '../domain/analysis_component.dart';
import '../domain/analysis_type.dart';
import '../domain/cbc_panel.dart';
import '../domain/lab_blank_templates.dart';
import '../domain/lab_blank_simple_catalog.dart';

final analysisTypesRepositoryProvider = Provider<AnalysisTypesRepository>(
  (ref) => AnalysisTypesRepository(FirebaseFirestore.instance),
);

/// Все виды анализов (для экрана управления справочником).
final analysisTypesProvider = FutureProvider<List<AnalysisType>>(
  (ref) => ref.watch(analysisTypesRepositoryProvider).list(),
);

/// Только виды для выбора (включённые и не в архиве) — для выпадашки при вводе
/// результата в модуле «Анализы». Архивные остаются в [analysisTypesProvider]:
/// по нему старые записи находят свой вид.
final activeAnalysisTypesProvider = FutureProvider<List<AnalysisType>>(
  (ref) => ref.watch(analysisTypesRepositoryProvider).list(activeOnly: true),
);

/// Справочник видов анализов «Цадмир» в **Firestore** (коллекция
/// `analysis_types`) — без бэкенда, клиент пишет/читает напрямую. Сортировка по
/// названию (single-field индекс создаётся автоматически). Ключи документов —
/// snake_case, как ждёт [AnalysisType].
///
/// Каждая мутация штампует `created_by`/`created_at` (при создании) либо
/// `updated_by`/`updated_at` (при изменении) и пишет запись в журнал аудита
/// через [logAudit] (best-effort — сбой аудита не ломает основную операцию).
class AnalysisTypesRepository {
  AnalysisTypesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('analysis_types');

  /// uid текущего сотрудника для штампов `created_by` / `updated_by`.
  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// Список видов анализов (по названию). [activeOnly] оставляет только виды
  /// для выбора — включённые и не в архиве (фильтр на клиенте — не требует
  /// композитного индекса). Без него в списке и архивные: по ним старые
  /// результаты находят единицу, норму и флаг.
  Future<List<AnalysisType>> list({bool activeOnly = false}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('name')
        .get();
    final items = _parseDocs(snap.docs);
    return activeOnly ? pickableAnalysisTypes(items) : items;
  }

  /// Добавляет вид анализа. Возвращает id созданного документа.
  Future<String> add({
    required String name,
    required String resultType,
    List<String> options = const <String>[],
    String? unit,
    num? refLow,
    num? refHigh,
  }) async {
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      ..._fields(
        name: name,
        resultType: resultType,
        options: options,
        unit: unit,
        refLow: refLow,
        refHigh: refHigh,
      ),
      'active': true,
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен вид анализа «${name.trim()}»',
    );
    return ref.id;
  }

  /// Обновляет вид анализа целиком (диалог отдаёт полное намеренное состояние).
  /// Необязательные поля (`unit`/`ref_low`/`ref_high`), переданные как `null`,
  /// **очищаются** в документе — это позволяет переключить тип с количественного
  /// на качественный, не оставив «висячих» единицы/референса.
  Future<void> update(
    String id, {
    required String name,
    required String resultType,
    List<String> options = const <String>[],
    String? unit,
    num? refLow,
    num? refHigh,
  }) async {
    await _col.doc(id).update(<String, dynamic>{
      ..._fields(
        name: name,
        resultType: resultType,
        options: options,
        unit: unit,
        refLow: refLow,
        refHigh: refHigh,
        clearMissing: true,
      ),
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: id,
      action: 'update',
      summary: 'Изменён вид анализа «${name.trim()}»',
    );
  }

  /// Включает/отключает вид анализа (отключённые не предлагаются при вводе).
  Future<void> setActive(String id, bool active) async {
    await _col.doc(id).update(<String, dynamic>{
      'active': active,
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: id,
      action: 'status_change',
      summary: active ? 'Вид анализа включён' : 'Вид анализа отключён',
      changes: <String, dynamic>{'active': active},
    );
  }

  /// Отправляет вид анализа в АРХИВ — вместо удаления.
  ///
  /// РАНЬШЕ здесь было `delete()`: вид исчезал, а результаты связаны с ним по
  /// названию — у всех старых записей этого вида пропадали единица, норма и
  /// флаг «выше/ниже нормы». Теперь правила удаление запрещают (фаза 0
  /// «Ибн Сина»), а вид уходит в архив с причиной: из выбора при вводе он
  /// пропадает, для старых записей остаётся. `active: false` пишется тоже —
  /// вкладка прежней сборки, не знающая про archived, всё равно не предложит
  /// архивный вид при вводе.
  Future<void> archive(
    String id, {
    required String name,
    required String reason,
  }) async {
    final why = reason.trim();
    if (why.isEmpty) {
      throw ArgumentError.value(reason, 'reason', 'Укажите причину архивации');
    }
    await _col.doc(id).update(<String, dynamic>{
      'archived': true,
      'active': false,
      'archive_reason': why,
      'archived_by': _uid,
      'archived_at': FieldValue.serverTimestamp(),
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: id,
      action: 'archive',
      summary: 'Вид анализа «${name.trim()}» отправлен в архив: $why',
      changes: <String, dynamic>{'archived': true, 'archive_reason': why},
    );
  }

  /// Возвращает вид анализа из архива (снова предлагается при вводе).
  Future<void> restore(String id, {required String name}) async {
    await _col.doc(id).update(<String, dynamic>{
      'archived': false,
      'active': true,
      'archive_reason': FieldValue.delete(),
      'archived_by': FieldValue.delete(),
      'archived_at': FieldValue.delete(),
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: id,
      action: 'status_change',
      summary: 'Вид анализа «${name.trim()}» возвращён из архива',
      changes: <String, dynamic>{'archived': false},
    );
  }

  /// Первичное наполнение справочника из стандартного списка [kAnalysisTypes]
  /// (модуль «Анализы») — как количественные типы с пустыми референсами, чтобы
  /// при переходе на справочник ничего из привычных видов не потерялось. Ссылки
  /// потом дозаполняются вручную. Один batch = одна запись аудита.
  Future<int> seedDefaults() async {
    final batch = _db.batch();
    final uid = _uid;
    for (final name in kAnalysisTypes) {
      batch.set(_col.doc(), <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'name': name,
        'result_type': kResultQuantitative,
        'options': const <String>[],
        'active': true,
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
    // Панели: ОАК и биохимия печени заводятся не строкой, а набором
    // показателей с референсами по полу. Именно они дают FIB-4/APRI, графики
    // динамики и приземление выгрузки с анализатора.
    for (final panel in <({String name, List<AnalysisComponent> parts})>[
      (name: 'ОАК (панель)', parts: kCbcComponents),
      (name: 'Биохимия печени (панель)', parts: kLiverComponents),
    ]) {
      batch.set(_col.doc(), <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'name': panel.name,
        'result_type': kResultPanel,
        'options': const <String>[],
        'components': panel.parts.map((c) => c.toMap()).toList(),
        'active': true,
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    }

    await batch.commit();
    final total = kAnalysisTypes.length + 2;
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      action: 'create',
      summary:
          'Справочник видов анализов заполнен из стандартного списка '
          '($total, включая 2 панели)',
    );
    return total;
  }

  /// Создаёт вид-панель из редактора шаблона бланка. Возвращает id.
  ///
  /// Пишутся только поля шаблона ([templateCreateFields]); номер
  /// утверждённой версии — никогда (его ставит только пакет утверждения).
  Future<String> createTemplate(AnalysisType draft) async {
    final ref = await _col.add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      ...templateCreateFields(draft),
      'active': true,
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: ref.id,
      action: 'create',
      summary:
          'Добавлен шаблон бланка «${draft.name.trim()}» '
          '(${draft.components.length} показ.)',
    );
    return ref.id;
  }

  /// Сохраняет правку шаблона [after] поверх прежнего состояния [before].
  ///
  /// Меняются только поля шаблона ([templateUpdateFields]): ни включённость,
  /// ни архив, ни `current_version`/`current_version_id` этой записью не
  /// трогаются — правила отклонили бы правку версии редактором справочника,
  /// и сохранение черновика падало бы целиком.
  Future<void> saveTemplate(AnalysisType before, AnalysisType after) async {
    final w = templateUpdateFields(before, after);
    await _col.doc(before.id).update(<String, dynamic>{
      ...w.set,
      for (final k in w.clear) k: FieldValue.delete(),
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      entityId: before.id,
      action: 'update',
      summary:
          'Изменён шаблон бланка «${after.name.trim()}» '
          '(${after.components.length} показ.)',
    );
  }

  /// Заводит выбранные черновики бумажных бланков лаборатории
  /// (docs/ibn_sina/PLAN.md §4, контракт L7). Возвращает, что заведено и
  /// что пропущено как уже существующее.
  ///
  /// Без дублей дважды:
  ///  * перед записью справочник перечитывается с сервера, и бланк, чей код
  ///    или название уже есть (в том числе в архиве), пропускается — пока
  ///    диалог был открыт, его мог завести коллега;
  ///  * id документа — `<клиника>__<код бланка>`: повторное нажатие или
  ///    вторая вкладка пишут в тот же документ, а не заводят второй
  ///    одноимённый вид. (Проверить «есть ли документ» транзакцией нельзя:
  ///    правило чтения сверяет `clinic_id` документа, и чтение
  ///    несуществующего отклоняется.)
  ///
  /// Одна запись журнала на весь пакет. Норм в черновиках нет (см.
  /// `lab_blank_templates.dart`).
  Future<LabBlankSeedResult> seedLabBlankDrafts(
    List<LabBlankTemplate> chosen,
  ) async {
    final clinic = ClinicScope.current;
    if (clinic == null || clinic.isEmpty) {
      throw StateError('Клиника сессии не определена');
    }
    final fresh = await list();
    // clinicId — чтобы черновик, чей документ уже есть под своим id (вид
    // переименовали и сменили ему код), считался существующим: batch.set
    // на тот же id иначе ПЕРЕЗАПИСАЛ бы его голым черновиком — правки
    // специалиста пропали бы, архивный вид молча вернулся бы из архива.
    final plan = planLabBlankSeed(fresh, templates: chosen, clinicId: clinic);
    final toWrite = [
      for (final r in plan)
        if (!r.alreadyThere) r.template,
    ];
    final skipped = [
      for (final r in plan)
        if (r.alreadyThere) r.template.name,
    ];
    if (toWrite.isEmpty) {
      return LabBlankSeedResult(added: const <String>[], skipped: skipped);
    }
    final batch = _db.batch();
    final uid = _uid;
    for (final t in toWrite) {
      batch.set(_col.doc(labBlankDocId(clinic, t.code)), <String, dynamic>{
        'clinic_id': clinic,
        ...templateCreateFields(t.toType()),
        'active': true,
        'created_by': uid,
        'created_at': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
    final added = [for (final t in toWrite) t.name];
    await logAudit(
      module: 'analysis_types',
      entity: 'analysis_type',
      action: 'create',
      summary:
          'Заведены черновики бланков лаборатории (${added.length}): '
          '${added.join(', ')}. Нормы не заведены: флаг «вне нормы» — только '
          'после утверждения версии специалистом.',
    );
    return LabBlankSeedResult(added: added, skipped: skipped);
  }

  /// Справочник ПРОСТОГО режима («Бланк без утверждения»): заводит бланки
  /// клиники и анализы прайса, которых ещё нет, — сразу с нормами бумажных
  /// бланков ([labSimpleCatalog]), и дописывает нормы бумаги видам, где их
  /// нет совсем ([fillPaperNorms]). Норму, которую лаборатория уже вписала,
  /// не трогает; вид, найденный по коду или названию, не дублирует
  /// ([planLabBlankSeed]).
  Future<LabSimpleSeedResult> seedLabSimpleCatalog() async {
    final clinic = ClinicScope.current;
    if (clinic == null || clinic.isEmpty) {
      throw StateError('Клиника сессии не определена');
    }
    final fresh = await list();
    final byCode = <String, AnalysisType>{
      for (final e in labSimpleCatalog()) e.code: e.type,
    };
    final plan = planLabBlankSeed(
      fresh,
      templates: <LabBlankTemplate>[
        ...kLabBlankTemplates,
        ...kLabPriceTemplates,
      ],
      clinicId: clinic,
    );
    final uid = _uid;
    final added = <String>[];
    final skipped = <String>[];
    final batch = _db.batch();
    for (final r in plan) {
      if (r.alreadyThere) {
        // Свой бланк клиники, уже заведённый, — не новость; о позиции прайса,
        // совпавшей с другим видом по названию, говорим.
        if (r.existing!.id != labBlankDocId(clinic, r.template.code)) {
          skipped.add(r.template.name);
        }
        continue;
      }
      final t = byCode[r.template.code]!;
      batch.set(
        _col.doc(labBlankDocId(clinic, r.template.code)),
        <String, dynamic>{
          'clinic_id': clinic,
          ...templateCreateFields(t),
          'active': true,
          'created_by': uid,
          'created_at': FieldValue.serverTimestamp(),
        },
      );
      added.add(t.name);
    }
    if (added.isNotEmpty) await batch.commit();
    final filled = <String>[];
    for (final e in fresh) {
      if (!e.isPanel || !paperNormsMissing(e)) continue;
      await saveTemplate(e, fillPaperNorms(e));
      filled.add(e.name);
    }
    if (added.isNotEmpty) {
      await logAudit(
        module: 'analysis_types',
        entity: 'analysis_type',
        action: 'create',
        summary:
            'Справочник простого режима: заведено видов ${added.length} '
            '(${added.join(', ')}); нормы — с бумажных бланков клиники.',
      );
    }
    return LabSimpleSeedResult(
      added: added,
      normsFilled: filled,
      skipped: skipped,
    );
  }

  // ── Внутреннее ──────────────────────────────────────────────────────────────

  /// Собирает общие поля документа из параметров. При [clearMissing] пустые
  /// необязательные поля пишутся как [FieldValue.delete] (очистка при правке);
  /// иначе просто опускаются (создание). `name` нормализуется trim'ом.
  Map<String, dynamic> _fields({
    required String name,
    required String resultType,
    required List<String> options,
    required String? unit,
    required num? refLow,
    required num? refHigh,
    bool clearMissing = false,
  }) {
    final isQuant = resultType == kResultQuantitative;
    final cleanUnit = unit?.trim();
    // Для качественного типа единица/референс неприменимы — очищаем их.
    final keepUnit = isQuant && cleanUnit != null && cleanUnit.isNotEmpty;
    final keepLow = isQuant && refLow != null;
    final keepHigh = isQuant && refHigh != null;

    Object? optional(bool keep, Object? value) =>
        keep ? value : (clearMissing ? FieldValue.delete() : null);

    final map = <String, dynamic>{
      'name': name.trim(),
      'result_type': resultType,
      // Варианты — только для качественного типа (иначе пустой список).
      'options': isQuant ? const <String>[] : options,
    };
    final unitVal = optional(keepUnit, cleanUnit);
    final lowVal = optional(keepLow, refLow);
    final highVal = optional(keepHigh, refHigh);
    if (unitVal != null) map['unit'] = unitVal;
    if (lowVal != null) map['ref_low'] = lowVal;
    if (highVal != null) map['ref_high'] = highVal;
    return map;
  }

  /// Безопасно разбирает документы: повреждённый пропускается (с `debugPrint`),
  /// чтобы одна битая запись не роняла весь справочник.
  List<AnalysisType> _parseDocs(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final out = <AnalysisType>[];
    for (final d in docs) {
      try {
        out.add(AnalysisType.fromMap({...d.data(), 'id': d.id}));
      } catch (e) {
        debugPrint(
          'analysis_types: пропущен повреждённый документ ${d.id}: $e',
        );
      }
    }
    return out;
  }
}

/// Итог заведения черновиков бланков: названия заведённых и пропущенных
/// (уже были в справочнике).
class LabBlankSeedResult {
  const LabBlankSeedResult({required this.added, required this.skipped});

  final List<String> added;
  final List<String> skipped;
}

/// Ключи документа вида, которые пишет редактор шаблона бланка.
///
/// Чего здесь НЕТ и почему:
///  * `current_version`, `current_version_id` — пишет только пакет
///    утверждения версии (контракт L3); правила не дают их коснуться правкой
///    справочника;
///  * `active`, `archived`, `archive_reason` — у них свои действия
///    (тумблер, «В архив» с причиной); сохранение шаблона не должно молча
///    вернуть вид из архива;
///  * `clinic_id`, `created_*` — неизменны после создания.
const Set<String> kTemplateEditorKeys = <String>{
  'name',
  'result_type',
  'options',
  'unit',
  'ref_low',
  'ref_high',
  'components',
  'code',
  'paper_title',
  'material',
  'sections',
  'header_fields',
  'signers',
};

/// Поля нового документа шаблона (без штампов и `clinic_id`).
Map<String, dynamic> templateCreateFields(AnalysisType t) =>
    t.toMap()..removeWhere((k, _) => !kTemplateEditorKeys.contains(k));

/// Правка шаблона: что записать ([TemplateUpdate.set]) и что стереть
/// ([TemplateUpdate.clear]) — необязательные поля, которые были у [before] и
/// которых нет у [after] (например, убрали код бланка). Стираются ТОЛЬКО
/// такие: ключи, которых в документе не было, запись не задевает вовсе.
TemplateUpdate templateUpdateFields(AnalysisType before, AnalysisType after) {
  final set = templateCreateFields(after);
  final had = templateCreateFields(before).keys.toSet();
  return TemplateUpdate(set: set, clear: had.difference(set.keys.toSet()));
}

/// Запись правки шаблона: поля и стираемые ключи.
class TemplateUpdate {
  const TemplateUpdate({required this.set, required this.clear});

  final Map<String, dynamic> set;
  final Set<String> clear;
}

/// Итог [AnalysisTypesRepository.seedLabSimpleCatalog].
class LabSimpleSeedResult {
  const LabSimpleSeedResult({
    required this.added,
    required this.normsFilled,
    this.skipped = const <String>[],
  });

  /// Позиции, не заведённые: вид с тем же кодом или названием уже есть.
  final List<String> skipped;

  /// Заведённые виды.
  final List<String> added;

  /// Виды, которым дописаны нормы бумажных бланков.
  final List<String> normsFilled;
}
