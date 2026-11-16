import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/constants/search.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/fibroscan_record.dart';

final fibroscanRepositoryProvider = Provider<FibroscanRepository>(
  (ref) => FibroscanRepository(FirebaseFirestore.instance),
);

/// Журнал исследований фиброскана в **Firestore** (коллекция `fibroscan`) —
/// без бэкенда, клиент пишет/читает напрямую (по образцу `analyses_repository`).
/// Записи отдаются свежими сверху (по `created_at`). Ключи документов —
/// snake_case, как ждёт [FibroscanRecord]. Дата исследования хранится ISO
/// `YYYY-MM-DD`; на экран выводится как `ДД.ММ.ГГГГ`.
class FibroscanRepository {
  FibroscanRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('fibroscan');

  /// Список исследований, свежие сверху. [q] — необязательный поиск по ФИО /
  /// диагнозу / году рождения (фильтр на клиенте, т.к. Firestore не умеет
  /// подстроку). Парсинг каждого документа обёрнут в try/catch: один битый
  /// документ (например, из старой схемы) не должен ронять весь список.
  ///
  /// При активном поиске выборка расширяется до [kSearchScanCeiling] — иначе
  /// фильтр «видит» лишь последние [limit] исследований и старое исследование
  /// не находится вообще (см. `lib/core/constants/search.dart`).
  Future<List<FibroscanRecord>> list({String? q, int limit = 200}) async {
    final needle = q?.trim().toLowerCase() ?? '';
    final fetchLimit = needle.isEmpty ? limit : kSearchScanCeiling;
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(fetchLimit)
        .get();
    var records = _mapDocs(snap.docs);
    if (needle.isNotEmpty) {
      records = records
          .where(
            (r) =>
                r.fullName.toLowerCase().contains(needle) ||
                r.diagnosis.toLowerCase().contains(needle) ||
                r.birthYear.toString().contains(needle),
          )
          .take(limit)
          .toList();
    }
    return records;
  }

  /// Исследования за период [fromIso, toIso] включительно (ISO `YYYY-MM-DD`)
  /// для журнального отчёта (задача экспорта журнала). Диапазон строится по
  /// строковому полю `date` — ISO сортируется лексикографически. С фильтром
  /// мульти-клиничности (`clinic_id ==`) запрос комбинирует равенство с
  /// range/`orderBy` по `date`, поэтому требует СОСТАВНОЙ индекс
  /// (`clinic_id` ASC + `date` ASC). Порядок — хронологический (старые сверху),
  /// как в бумажном журнале. Битый документ пропускается, а не роняет весь
  /// список.
  Future<List<FibroscanRecord>> listForPeriod(
    String fromIso,
    String toIso,
  ) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('date', isGreaterThanOrEqualTo: fromIso)
        .where('date', isLessThanOrEqualTo: toIso)
        .orderBy('date')
        .get();
    return _mapDocs(snap.docs);
  }

  /// Записи фиброскана конкретного пациента (для карточки пациента, агент B).
  /// Основной матч — по `patient_id`. Если передан [fullName], дополнительно
  /// подхватываются записи-«сироты» БЕЗ `patient_id` с точным совпадением ФИО
  /// (разовые записи, внесённые до привязки к карте). Записи с ЧУЖИМ
  /// `patient_id`, но совпавшим ФИО, не подмешиваются — это разные люди с
  /// одинаковыми ФИО. Сортировка по `created_at` — на клиенте, чтобы не
  /// требовать составной индекс Firestore.
  Future<List<FibroscanRecord>> listForPatient(
    String patientId, {
    String? fullName,
  }) async {
    final byId = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .get();
    final docs = <QueryDocumentSnapshot<Map<String, dynamic>>>[...byId.docs];

    final name = fullName?.trim();
    if (name != null && name.isNotEmpty) {
      final byName = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('full_name', isEqualTo: name)
          .get();
      for (final d in byName.docs) {
        final pid = d.data()['patient_id'];
        final orphan = pid == null || (pid is String && pid.isEmpty);
        if (orphan) docs.add(d);
      }
    }

    // Дедуп по id документа (на случай пересечения выборок).
    final seen = <String>{};
    final unique = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    for (final d in docs) {
      if (seen.add(d.id)) unique.add(d);
    }
    // Свежие сверху (клиентская сортировка — без составного индекса).
    unique.sort((a, b) => _createdAt(b).compareTo(_createdAt(a)));
    return _mapDocs(unique);
  }

  /// Создаёт запись исследования. [patientId] опускается для разовой записи без
  /// карты. [date] уже в ISO `YYYY-MM-DD` (конвертирует экран). [lsm]/[cap] —
  /// измерения прибора (кПа / дБ/м), [iqrMed] — IQR/Med (%, надёжность),
  /// [validMeasurements] — число валидных измерений; все необязательны.
  /// Штампует `created_by` и пишет запись аудита (best-effort — аудит не роняет
  /// операцию).
  Future<FibroscanRecord> create({
    String? patientId,
    required String fullName,
    required int birthYear,
    required String date,
    required String diagnosis,
    num? lsm,
    num? cap,
    num? iqrMed,
    int? validMeasurements,
    // Снимок заключения ДЕЙСТВУЮЩИМ справочником: считает экран, у которого
    // справочник уже загружен. Репозиторий намеренно не читает `fibroscan_refs`
    // сам — иначе снимок зависел бы от того, успел ли догрузиться справочник
    // в момент записи.
    String? stageLabel,
    String? steatosisLabel,
  }) async {
    final ref = await _col.add(<String, dynamic>{
      // Мульти-клиничность: запись принадлежит клинике текущей сессии
      // (штампуется только при создании; на update не перезаписывается).
      'clinic_id': ClinicScope.current,
      if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
      'full_name': fullName,
      'birth_year': birthYear,
      'date': date,
      'diagnosis': diagnosis,
      'lsm': ?lsm,
      'cap': ?cap,
      'iqr_med': ?iqrMed,
      'valid_measurements': ?validMeasurements,
      'stage_label': ?_blankToNull(stageLabel),
      'steatosis_label': ?_blankToNull(steatosisLabel),
      'created_by': FirebaseAuth.instance.currentUser?.uid,
      'created_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'fibroscan',
      entity: 'fibroscan_record',
      entityId: ref.id,
      action: 'create',
      summary: _summary(fullName, date, diagnosis, lsm, cap),
      changes: _changes(
        patientId: patientId,
        fullName: fullName,
        birthYear: birthYear,
        date: date,
        diagnosis: diagnosis,
        lsm: lsm,
        cap: cap,
        iqrMed: iqrMed,
        validMeasurements: validMeasurements,
      ),
    );
    final doc = await ref.get();
    return FibroscanRecord.fromJson({...?doc.data(), 'id': doc.id});
  }

  /// Правит запись (ошибочные ФИО / год / дата / диагноз / LSM / CAP / IQR/Med /
  /// число измерений). Передаются только изменяемые поля; [date] — ISO
  /// `YYYY-MM-DD`. Для [lsm]/[cap]/[iqrMed]/[validMeasurements] `null` означает
  /// «очистить поле» (экран всегда передаёт значения из формы, где они
  /// предзаполнены при входе в правку). Штампует `updated_by` + `updated_at` и
  /// пишет запись аудита.
  Future<FibroscanRecord> update(
    String id, {
    String? fullName,
    int? birthYear,
    String? date,
    String? diagnosis,
    num? lsm,
    num? cap,
    num? iqrMed,
    int? validMeasurements,
    String? stageLabel,
    String? steatosisLabel,
  }) async {
    await _col.doc(id).update(<String, dynamic>{
      'full_name': ?fullName,
      'birth_year': ?birthYear,
      'date': ?date,
      'diagnosis': ?diagnosis,
      'lsm': lsm ?? FieldValue.delete(),
      'cap': cap ?? FieldValue.delete(),
      'iqr_med': iqrMed ?? FieldValue.delete(),
      'valid_measurements': validMeasurements ?? FieldValue.delete(),
      // Снимок пересчитывается вместе с измерением: исправили LSM — заключение
      // должно соответствовать новому числу. Правка справочника при этом
      // по-прежнему ничего не переписывает.
      'stage_label': _blankToNull(stageLabel) ?? FieldValue.delete(),
      'steatosis_label': _blankToNull(steatosisLabel) ?? FieldValue.delete(),
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'fibroscan',
      entity: 'fibroscan_record',
      entityId: id,
      action: 'update',
      summary: _summary(fullName, date, diagnosis, lsm, cap),
      changes: _changes(
        fullName: fullName,
        birthYear: birthYear,
        date: date,
        diagnosis: diagnosis,
        lsm: lsm,
        cap: cap,
        iqrMed: iqrMed,
        validMeasurements: validMeasurements,
      ),
    );
    final doc = await _col.doc(id).get();
    return FibroscanRecord.fromJson({...?doc.data(), 'id': doc.id});
  }

  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  /// Гасит ошибочно созданную запись исследования. [summary] — человеко-
  /// читаемое описание для журнала аудита.
  ///
  /// НЕ УДАЛЯЕТ: измерение, по которому уже выставили стадию фиброза, остаётся
  /// в карте перечёркнутым и с причиной. Удаление закрыто правилами Firestore.
  Future<void> voidRecord(
    String id, {
    required String reason,
    String? summary,
  }) async {
    final text = reason.trim();
    if (text.isEmpty) {
      throw ArgumentError('Причина гашения обязательна.');
    }
    final snap = await _col.doc(id).get();
    if (snap.data()?['voided'] == true) {
      throw StateError('Запись уже погашена.');
    }
    await _col.doc(id).update(<String, dynamic>{
      'voided': true,
      'void_reason': text,
      'voided_by': FirebaseAuth.instance.currentUser?.uid,
      'voided_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'fibroscan',
      entity: 'fibroscan_record',
      entityId: id,
      action: 'void',
      summary: '${summary ?? 'Запись фиброскана'} — погашена: $text',
      changes: <String, dynamic>{'void_reason': text},
    );
  }

  /// Краткое описание записи для журнала аудита: «ФИО · ДД.ММ.ГГГГ · Диагноз
  /// [· LSM кПа][· CAP дБ/м]». Пустые поля опускаются.
  static String _summary(
    String? fullName,
    String? date,
    String? diagnosis,
    num? lsm,
    num? cap,
  ) {
    final parts = <String>[
      if (fullName != null && fullName.isNotEmpty) fullName,
      if (date != null && date.isNotEmpty) _displayDate(date),
      if (diagnosis != null && diagnosis.isNotEmpty) diagnosis,
      if (lsm != null) 'LSM ${_num(lsm)} кПа',
      if (cap != null) 'CAP ${_num(cap)} дБ/м',
    ];
    return parts.join(' · ');
  }

  /// Набор изменённых/записанных полей для журнала аудита (snake_case ключи,
  /// как в документе). Опущенные (`null`) поля не попадают в журнал.
  static Map<String, dynamic> _changes({
    String? patientId,
    String? fullName,
    int? birthYear,
    String? date,
    String? diagnosis,
    num? lsm,
    num? cap,
    num? iqrMed,
    int? validMeasurements,
  }) => <String, dynamic>{
    if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
    'full_name': ?fullName,
    'birth_year': ?birthYear,
    'date': ?date,
    'diagnosis': ?diagnosis,
    'lsm': ?lsm,
    'cap': ?cap,
    'iqr_med': ?iqrMed,
    'valid_measurements': ?validMeasurements,
  };

  /// Число без лишнего `.0` (для аудита/сводок): `8.0`→`8`, `8.2`→`8.2`.
  static String _num(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// ISO-дата (`YYYY-MM-DD…`) → `ДД.ММ.ГГГГ`; иначе строка как есть.
  static String _displayDate(String raw) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
    if (m == null) return raw;
    return '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }

  /// Безопасный маппинг документов: битый документ пропускается, а не роняет
  /// весь список.
  List<FibroscanRecord> _mapDocs(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final out = <FibroscanRecord>[];
    for (final d in docs) {
      try {
        out.add(FibroscanRecord.fromJson({...d.data(), 'id': d.id}));
      } catch (_) {
        // Пропускаем несовместимый документ (старая/битая схема).
      }
    }
    return out;
  }

  /// `created_at` документа как [DateTime] для клиентской сортировки
  /// (отсутствует/pending → «нулевая» дата, чтобы такие записи уходили вниз).
  static DateTime _createdAt(QueryDocumentSnapshot<Map<String, dynamic>> d) {
    final v = d.data()['created_at'];
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    return DateTime.fromMillisecondsSinceEpoch(0);
  }
}

/// Список исследований для экрана (autoDispose — обновляется после создания /
/// правки / удаления через invalidate).
final fibroscanListProvider = FutureProvider<List<FibroscanRecord>>(
  (ref) => ref.watch(fibroscanRepositoryProvider).list(),
);
