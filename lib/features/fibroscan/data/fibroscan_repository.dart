import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/search/patient_search_index.dart';
import '../../../core/utils/error_reporter.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/fibroscan_record.dart';
import '../../../core/auth/platform_med_access.dart';

final fibroscanRepositoryProvider = Provider<FibroscanRepository>(
  (ref) => FibroscanRepository(FirebaseFirestore.instance),
);

/// Сколько последних исследований показывает «Журнал исследований».
const int kFibroscanJournalLimit = 200;

/// Исследования из одной выборки — вместе с тем, чего в ней НЕ видно.
///
/// ЗАЧЕМ. Раньше выборки отдавали голый список, а документ, который не
/// удалось разобрать (у старой записи нет `birth_year` или `full_name`),
/// молча пропускался: исследование исчезало из журнала, карты пациента,
/// recall-листа и выгрузки, и «Всего записей: N» считалось без него. Журнал к
/// тому же показывал 200 последних и не говорил, что есть более ранние.
///
/// Это по-прежнему `List<FibroscanRecord>`: карта пациента и recall-лист
/// получают его, как раньше, но теперь могут — и должны — сказать о
/// [unreadable] и [truncated].
class FibroscanRecordList extends ListBase<FibroscanRecord> {
  FibroscanRecordList(
    this._items, {
    this.unreadable = 0,
    this.truncated = false,
  });

  final List<FibroscanRecord> _items;

  /// Сколько документов выборки пришло с сервера, но не разобралось. В списке
  /// их нет — и это НЕ значит, что таких исследований нет в базе.
  final int unreadable;

  /// Выборка упёрлась в лимит: в базе есть записи сверх прочитанных.
  final bool truncated;

  @override
  int get length => _items.length;

  @override
  set length(int value) => _items.length = value;

  @override
  FibroscanRecord operator [](int index) => _items[index];

  @override
  void operator []=(int index, FibroscanRecord value) => _items[index] = value;

  // `ListBase.add` растит список через `length++`, а список с ненулевыми
  // элементами так расти не умеет — делегируем напрямую.
  @override
  void add(FibroscanRecord element) => _items.add(element);

  @override
  void addAll(Iterable<FibroscanRecord> iterable) => _items.addAll(iterable);
}

/// Журнал исследований фиброскана в **Firestore** (коллекция `fibroscan`) —
/// без бэкенда, клиент пишет/читает напрямую (по образцу `analyses_repository`).
/// Записи отдаются свежими сверху (по `created_at`). Ключи документов —
/// snake_case, как ждёт [FibroscanRecord]. Дата исследования хранится ISO
/// `YYYY-MM-DD`; на экран выводится как `ДД.ММ.ГГГГ`.
class FibroscanRepository {
  FibroscanRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('fibroscan');

  /// Последние [limit] исследований для журнала экрана, свежие сверху.
  ///
  /// Читается на одну запись больше: так видно, есть ли в базе более ранние,
  /// и журнал обязан об этом сказать ([FibroscanRecordList.truncated]).
  /// Раньше он молча показывал двести последних, и исследование старше них в
  /// журнале было не найти — и ничто не говорило, что оно существует.
  ///
  /// Поиска здесь больше нет. Прежняя ветка `q` фильтровала подстрокой 2000
  /// последних записей и молча резала совпадения; её никто не вызывал, а
  /// оставленная — была бы переиспользована. Исследования пациента ищутся
  /// через его карту ([listForPatient]).
  Future<FibroscanRecordList> list({int limit = kFibroscanJournalLimit}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    return _mapDocs(
      snap.docs.take(limit),
      operation: 'parse_journal',
      truncated: snap.docs.length > limit,
    );
  }

  /// Исследования за период [fromIso, toIso] включительно (ISO `YYYY-MM-DD`)
  /// для журнального отчёта (задача экспорта журнала). Диапазон строится по
  /// строковому полю `date` — ISO сортируется лексикографически. С фильтром
  /// мульти-клиничности (`clinic_id ==`) запрос комбинирует равенство с
  /// range/`orderBy` по `date`, поэтому требует СОСТАВНОЙ индекс
  /// (`clinic_id` ASC + `date` ASC). Порядок — хронологический (старые сверху),
  /// как в бумажном журнале. Битый документ пропускается, а не роняет весь
  /// список.
  Future<FibroscanRecordList> listForPeriod(
    String fromIso,
    String toIso,
  ) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('date', isGreaterThanOrEqualTo: fromIso)
        .where('date', isLessThanOrEqualTo: toIso)
        .orderBy('date')
        .get();
    return _mapDocs(snap.docs, operation: 'parse_period');
  }

  /// Непогашенные исследования БЕЗ КАРТЫ с датой в [fromIso, toIso].
  ///
  /// ЗАЧЕМ. Разовая запись, внесённая до последних [kFibroscanJournalLimit],
  /// была недостижима: в журнале её нет (окно), отчёт — только за 30 дней и
  /// без «Привязать», а в карту она попадает лишь при совпадении ФИО (у
  /// старых документов нет `full_name_norm`). «Наблюдение» при этом просило
  /// привязать такие записи к картам — привязать было неоткуда.
  ///
  /// Firestore не умеет выбрать документы БЕЗ поля, поэтому фильтр — на
  /// клиенте поверх [listForPeriod] (тот же индекс `clinic_id + date`).
  /// Признаки неполноты выборки переносятся как есть. Свежие сверху — как в
  /// журнале, на месте которого этот список показывается.
  Future<FibroscanRecordList> listUnlinked(String fromIso, String toIso) async {
    final all = await listForPeriod(fromIso, toIso);
    return FibroscanRecordList(
      [
        for (final r in all)
          if (!r.voided && (r.patientId ?? '').isEmpty) r,
      ]..sort((a, b) => b.date.compareTo(a.date)),
      unreadable: all.unreadable,
      truncated: all.truncated,
    );
  }

  /// Записи фиброскана конкретного пациента (для карточки пациента, агент B).
  /// Основной матч — по `patient_id`. Если передан [fullName], дополнительно
  /// подхватываются записи-«сироты» БЕЗ `patient_id` с тем же ФИО (разовые
  /// записи, внесённые без карты). Записи с ЧУЖИМ `patient_id`, но совпавшим
  /// ФИО, не подмешиваются — это разные люди с одинаковыми ФИО. Сортировка по
  /// `created_at` — на клиенте, чтобы не требовать составной индекс Firestore.
  ///
  /// ФИО сравнивается и как есть (старые записи), и в нормализованном виде
  /// (`full_name_norm`, см. [normalizeForSearch]). Раньше — только точно:
  /// исследование, вписанное вручную как «Алешин Петр», «иванов иван» или с
  /// двумя пробелами, в карту «Алёшин Пётр» не попадало никогда.
  Future<FibroscanRecordList> listForPatient(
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
      final norm = normalizeForSearch(name);
      final byName = await Future.wait([
        _col
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('full_name', isEqualTo: name)
            .get(),
        if (norm.isNotEmpty)
          _col
              .where('clinic_id', isEqualTo: ClinicScope.current)
              .where('full_name_norm', isEqualTo: norm)
              .get(),
      ]);
      for (final snap in byName) {
        for (final d in snap.docs) {
          if (_isUnlinked(d.data())) docs.add(d);
        }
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
    return _mapDocs(unique, operation: 'parse_patient');
  }

  /// Одна запись по id — СВЕЖАЯ, из базы, а не снимок из памяти экрана.
  ///
  /// ЗАЧЕМ. Кнопка «Печать заключения» в снэке «Запись добавлена» держала
  /// объект, прочитанный сразу после создания. Запись успевали исправить
  /// (LSM 82 вместо 8.2) или погасить, а бланк с номером уходил по старому
  /// снимку — с F4 или по погашенному исследованию. Перед печатью запись
  /// перечитывается здесь.
  ///
  /// `null` — документа нет или он чужой клиники (как `OrdersRepository.byId`):
  /// снэк переживает смену сессии, и чужая запись печататься не должна.
  /// Битый документ не маскируется под «не найдено» — исключение уходит
  /// наверх и показывается словами.
  Future<FibroscanRecord?> byId(String id) async {
    final doc = await _col.doc(id).get();
    final data = doc.data();
    if (data == null || data['clinic_id'] != ClinicScope.current) return null;
    return FibroscanRecord.fromJson({...data, 'id': doc.id});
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
      // По нему запись без карты находит карту пациента при любом написании
      // (ё/е, регистр, лишние пробелы) — см. [listForPatient].
      'full_name_norm': normalizeForSearch(fullName),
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
      if (fullName != null) 'full_name_norm': normalizeForSearch(fullName),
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

  /// Привязывает исследование, заведённое без карты, к карте [patientId].
  ///
  /// ЗАЧЕМ. Запись без `patient_id` попадает в карту только по совпадению ФИО
  /// и не видна контролю наблюдения (recall). Поиск пациента на экране
  /// «Фиброскан» долго не находил часть картотеки, и такие записи заводили
  /// вручную — вернуть их в историю пациента можно только привязкой.
  ///
  /// Привязывается ТОЛЬКО запись без карты: перепривязка выглядела бы как
  /// исправление, а на деле молча переносила бы исследование между
  /// пациентами. Погашенную запись правила заморозили целиком.
  Future<void> linkToPatient(
    String id, {
    required String patientId,
    required String patientLabel,
  }) async {
    final snap = await _col.doc(id).get();
    final data = snap.data();
    if (data == null || data['clinic_id'] != ClinicScope.current) {
      throw StateError('Запись не найдена.');
    }
    if (data['voided'] == true) {
      throw StateError('Запись погашена — привязать её нельзя.');
    }
    if (!_isUnlinked(data)) {
      throw StateError('Запись уже привязана к карте.');
    }
    await _col.doc(id).update(<String, dynamic>{
      'patient_id': patientId,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    await logAudit(
      module: 'fibroscan',
      entity: 'fibroscan_record',
      entityId: id,
      action: 'update',
      summary:
          '${data['full_name'] ?? 'Запись фиброскана'} · '
          '${_displayDate(data['date']?.toString() ?? '')} — привязана к карте '
          '$patientLabel',
      changes: <String, dynamic>{'patient_id': patientId},
    );
  }

  /// Запись не привязана ни к одной карте.
  static bool _isUnlinked(Map<String, dynamic>? data) {
    final pid = data?['patient_id'];
    return pid == null || (pid is String && pid.isEmpty);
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

  /// Разбирает набор документов. Битый документ (старая/несовместимая схема)
  /// не роняет весь список, но и не пропадает молча, как раньше: он
  /// считается в [FibroscanRecordList.unreadable], и экран говорит о нём
  /// словами.
  FibroscanRecordList _mapDocs(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs, {
    required String operation,
    bool truncated = false,
  }) {
    final out = <FibroscanRecord>[];
    final bad = <String>[];
    Object? firstError;
    for (final d in docs) {
      try {
        out.add(FibroscanRecord.fromJson({...d.data(), 'id': d.id}));
      } catch (e) {
        bad.add(d.id);
        firstError ??= e;
      }
    }
    if (bad.isNotEmpty) _reportUnreadable(bad, firstError!, operation);
    return FibroscanRecordList(
      out,
      unreadable: bad.length,
      truncated: truncated,
    );
  }

  /// Документы, о которых уже сообщено в этой сессии: журнал перечитывается
  /// после каждого сохранения, и без этого одна битая запись писала бы
  /// отчёт об ошибке на каждое обновление экрана.
  static final Set<String> _reportedUnreadable = <String>{};

  /// Нечитаемые документы — в журнал ошибок. Только id документов и ТИП
  /// исключения: текст исключения может нести значения полей (ФИО, LSM), а
  /// отчёт об ошибке не должен становиться обходным путём к медицинским
  /// данным.
  static void _reportUnreadable(
    List<String> ids,
    Object firstError,
    String operation,
  ) {
    final fresh = ids.where(_reportedUnreadable.add).toList();
    if (fresh.isEmpty) return;
    unawaited(
      reportError(
        StateError(
          'нечитаемых документов: ${fresh.length} '
          '(${fresh.take(5).join(', ')}${fresh.length > 5 ? ', …' : ''}); '
          'первая ошибка: ${firstError.runtimeType}',
        ),
        module: 'fibroscan',
        operation: operation,
      ),
    );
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
final fibroscanListProvider = FutureProvider<FibroscanRecordList>(
  (ref) => ref.watch(fibroscanRepositoryProvider).list(),
);
