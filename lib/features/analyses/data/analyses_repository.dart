import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/constants/search.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_value.dart';
import '../../../core/constants/period_scan.dart';

final analysesRepositoryProvider = Provider<AnalysesRepository>(
  (ref) => AnalysesRepository(FirebaseFirestore.instance),
);

/// Лабораторные анализы в **Firestore** (коллекция `analyses`) — без бэкенда,
/// клиент пишет/читает напрямую. Записи отдаются свежими сверху (по
/// `created_at`). Ключи документов — snake_case, как ждёт [AnalysisRecord].
///
/// Результат можно дозаполнить позже ([update]) или исправить ошибку — запись
/// больше не «write-once». Каждое изменение штампуется `updated_by` +
/// `updated_at`, создание — `created_by`.
class AnalysesRepository {
  AnalysesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('analyses');

  /// uid текущего сотрудника для штампов `created_by` / `updated_by`.
  static String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// Список записей. [q] — опциональный поиск по ФИО/телефону/виду анализа
  /// (фильтруется на клиенте, т.к. Firestore не умеет подстроку).
  ///
  /// Важно: при активном поиске нельзя ограничивать выборку только свежими
  /// [limit] записями — иначе `.contains(...)` «видит» лишь последние N анализов
  /// и запись, сделанная раньше, не находится ВООБЩЕ и без всякого сообщения.
  /// Поэтому под поиск берём широкий рабочий набор ([kSearchScanCeiling]),
  /// фильтруем его и лишь потом отдаём первые [limit] совпадений — так же, как
  /// это сделано в `PatientsRepository.list`. Практический потолок — 2000
  /// записей; при большем объёме нужен серверный префиксный поиск
  /// (документированный follow-up).
  Future<List<AnalysisRecord>> list({String? q, int limit = 200}) async {
    final needle = q?.trim().toLowerCase() ?? '';
    final fetchLimit = needle.isEmpty ? limit : kSearchScanCeiling;
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(fetchLimit)
        .get();
    var records = _parseDocs(snap.docs);
    if (needle.isNotEmpty) {
      records = records
          .where(
            (r) =>
                r.fullName.toLowerCase().contains(needle) ||
                (r.phone ?? '').toLowerCase().contains(needle) ||
                r.analysisType.toLowerCase().contains(needle),
          )
          .take(limit)
          .toList();
    }
    return records;
  }

  /// Анализы одного пациента (для карточки пациента, агент B).
  ///
  /// Берёт записи, привязанные к карте (`patient_id == id`, свежие сверху по
  /// `created_at` — нужен композитный индекс `patient_id + created_at`). Если
  /// задано [fullName] — дополнительно подтягивает записи с точным совпадением
  /// ФИО, НО только те, что ещё НЕ привязаны к какой-либо карте
  /// (`patient_id` пустой): это анализы, заведённые вручную до того, как
  /// пациента добавили в картотеку. Результаты объединяются и дедуплицируются
  /// по `id`.
  Future<List<AnalysisRecord>> listForPatient(
    String patientId, {
    String? fullName,
  }) async {
    final byIdSnap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .orderBy('created_at', descending: true)
        .get();
    final records = _parseDocs(byIdSnap.docs);
    final seen = <String>{for (final r in records) r.id};

    final name = fullName?.trim();
    var mergedUnlinked = false;
    if (name != null && name.isNotEmpty) {
      final byNameSnap = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('full_name', isEqualTo: name)
          .get();
      for (final d in byNameSnap.docs) {
        if (seen.contains(d.id)) continue;
        final r = _tryParse(d);
        // Только «висячие» записи без привязки к карте — чтобы не притянуть
        // однофамильцев, уже закреплённых за другими пациентами.
        if (r == null || (r.patientId != null && r.patientId!.isNotEmpty)) {
          continue;
        }
        records.add(r);
        seen.add(r.id);
        mergedUnlinked = true;
      }
    }

    // При подмешивании «висячих» записей выстраиваем единую хронологию по дате
    // анализа (ISO `YYYY-MM-DD` сортируется лексикографически = хронологически).
    if (mergedUnlinked) {
      records.sort((a, b) => b.date.compareTo(a.date));
    }
    return records;
  }

  /// Записи за период по ДАТЕ АНАЛИЗА (обе границы включительно).
  ///
  /// Диапазон строится по строковому полю `date` — ISO сортируется
  /// лексикографически. Нужен составной индекс `(clinic_id, date)`, он добавлен
  /// в firestore.indexes.json. Источник для recall-листа и журнальных отчётов
  /// за произвольный период (прежний журнал считался по 200 свежим записям).
  Future<List<AnalysisRecord>> listForPeriod(
    DateRange range, {
    int limit = kPeriodScanCeiling,
  }) async {
    final r = range.normalized();
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('date', isGreaterThanOrEqualTo: r.fromIso)
        .where('date', isLessThanOrEqualTo: r.toIso)
        .orderBy('date', descending: true)
        .limit(limit)
        .get();
    return _parseDocs(snap.docs);
  }

  /// Создаёт запись анализа. Пустые необязательные поля не пишутся. Штампует
  /// `created_by`.
  Future<AnalysisRecord> create({
    String? patientId,
    required String fullName,
    required int birthYear,
    String? phone,
    required String analysisType,
    String? result,
    List<AnalysisValue> results = const <AnalysisValue>[],
    String? orderId,
    required String date,
  }) async {
    // Пустые показатели панели не пишем: «результат ожидается» — это ОТСУТСТВИЕ
    // значения, а не строка с пустыми полями.
    final filled = results.where((v) => v.hasValue).toList();
    final ref = await _col.add(<String, dynamic>{
      // Мульти-клиничность: запись принадлежит клинике текущей сессии
      // (штампуется только при создании; на update не перезаписывается).
      'clinic_id': ClinicScope.current,
      if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
      'full_name': fullName,
      'birth_year': birthYear,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      'analysis_type': analysisType,
      if (result != null && result.isNotEmpty) 'result': result,
      if (filled.isNotEmpty) 'results': filled.map((v) => v.toMap()).toList(),
      if (orderId != null && orderId.isNotEmpty) 'order_id': orderId,
      'date': date,
      'created_by': _uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: ref.id,
      action: 'create',
      summary: 'Добавлен анализ «$analysisType» — $fullName',
    );
    final doc = await ref.get();
    return AnalysisRecord.fromJson({...?doc.data(), 'id': doc.id});
  }

  /// Дозаполняет/исправляет запись — обновляются ТОЛЬКО переданные поля
  /// (не переданные (`null`) остаются как есть). Позволяет внести результат
  /// позже или поправить опечатку. Штампует `updated_by` + `updated_at`.
  Future<AnalysisRecord> update(
    String id, {
    String? result,
    List<AnalysisValue>? results,
    String? analysisType,
    String? date,
    String? phone,
    String? fullName,
    int? birthYear,
  }) async {
    final data = <String, dynamic>{
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    };
    // Необязательные текстовые поля: пустая строка очищает поле (пишет null).
    if (result != null) data['result'] = _clean(result);
    if (results != null) {
      final filled = results.where((v) => v.hasValue).toList();
      // Пустой список стирает панель целиком (исправление ошибочного ввода).
      data['results'] = filled.isEmpty
          ? null
          : filled.map((v) => v.toMap()).toList();
    }
    if (phone != null) data['phone'] = _clean(phone);
    if (analysisType != null) data['analysis_type'] = analysisType;
    if (date != null) data['date'] = date;
    if (fullName != null) data['full_name'] = fullName.trim();
    if (birthYear != null) data['birth_year'] = birthYear;

    // Прежнее значение читаем ДО перезаписи: правка идёт на месте, и после
    // update() старого результата не существует больше нигде. Раньше аудит
    // писался без карты `changes`, то есть фиксировал ФАКТ правки, но не её
    // содержание — и ответить, что стояло в бланке до исправления, было
    // нечем. Результат анализа оспаривают, и «было 900, стало 40» — это и
    // есть предмет спора.
    final before = await _col.doc(id).get();
    final prev = before.data() ?? const <String, dynamic>{};

    await _col.doc(id).update(data);
    final doc = await _col.doc(id).get();
    final record = AnalysisRecord.fromJson({...?doc.data(), 'id': doc.id});

    // В журнал идут только реально изменённые поля, и каждое — парой
    // «было → стало». Поля-штампы не пишем: они меняются при каждой правке и
    // засоряли бы запись, не объясняя ничего.
    final changes = <String, dynamic>{};
    for (final key in data.keys) {
      if (key == 'updated_by' || key == 'updated_at') continue;
      final was = prev[key];
      final now = data[key];
      if (was?.toString() != now?.toString()) {
        changes[key] = <String, dynamic>{'было': was, 'стало': now};
      }
    }

    await logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: id,
      action: 'update',
      summary: 'Изменён анализ «${record.analysisType}» — ${record.fullName}',
      changes: changes.isEmpty ? null : changes,
    );
    return record;
  }

  /// Гасит ошибочно заведённую запись анализа.
  ///
  /// НЕ УДАЛЯЕТ. Раньше здесь стоял `delete()`, и результат, по которому уже
  /// могли посчитать FIB-4 и назначить противовирусный курс, исчезал
  /// бесследно: в аудите оставалась строка «удалён анализ», но само значение
  /// было не восстановить и не перепроверить. Запись остаётся в карте —
  /// перечёркнутой, с причиной и автором, — но выбывает из расчётов и графиков
  /// (см. `AnalysisRecord.isUsable`).
  ///
  /// Удаление закрыто и правилами Firestore (`allow delete: if false`), так
  /// что обойти это мимо репозитория нельзя.
  Future<void> voidRecord(String id, {required String reason}) async {
    final text = reason.trim();
    if (text.isEmpty) {
      throw ArgumentError('Причина гашения обязательна.');
    }
    final snap = await _col.doc(id).get();
    final data = snap.data();
    if (data?['voided'] == true) {
      throw StateError('Запись уже погашена.');
    }
    await _col.doc(id).update(<String, dynamic>{
      'voided': true,
      'void_reason': text,
      'voided_by': FirebaseAuth.instance.currentUser?.uid,
      'voided_at': FieldValue.serverTimestamp(),
    });
    final type = data?['analysis_type']?.toString() ?? '';
    final name = data?['full_name']?.toString() ?? '';
    final label = [type, name].where((s) => s.isNotEmpty).join(' — ');
    await logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: id,
      action: 'void',
      summary: label.isEmpty
          ? 'Погашена запись анализа: $text'
          : 'Погашен анализ «$label»: $text',
      changes: <String, dynamic>{'void_reason': text},
    );
  }

  // ── Разбор документов ──────────────────────────────────────────────────────

  /// Безопасно разбирает набор документов: повреждённый документ пропускается
  /// (с `debugPrint`), чтобы одна битая запись не роняла весь журнал — жёсткие
  /// касты в `analysis_record.g.dart` иначе бросают исключение на весь список.
  List<AnalysisRecord> _parseDocs(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final out = <AnalysisRecord>[];
    for (final d in docs) {
      final r = _tryParse(d);
      if (r != null) out.add(r);
    }
    return out;
  }

  AnalysisRecord? _tryParse(DocumentSnapshot<Map<String, dynamic>> d) {
    try {
      return AnalysisRecord.fromJson({...?d.data(), 'id': d.id});
    } catch (e) {
      debugPrint('analyses: пропущен повреждённый документ ${d.id}: $e');
      return null;
    }
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Список анализов для экрана (autoDispose — обновляется через invalidate после
/// создания записи).
final analysesListProvider = FutureProvider<List<AnalysisRecord>>(
  (ref) => ref.watch(analysesRepositoryProvider).list(),
);
