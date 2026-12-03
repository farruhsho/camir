import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/search/patient_search_index.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_value.dart';
import '../../../core/constants/period_scan.dart';

final analysesRepositoryProvider = Provider<AnalysesRepository>(
  (ref) => AnalysesRepository(FirebaseFirestore.instance),
);

/// Сколько последних записей показывает журнал экрана «Анализы».
const int kAnalysesJournalLimit = 200;

/// Записи анализов из одной выборки — вместе с тем, чего в ней НЕ видно.
///
/// ЗАЧЕМ. Раньше выборки отдавали голый список. Документ, который не удалось
/// разобрать (у старой записи нет `birth_year` или `full_name`), молча
/// пропускался: запись исчезала из журнала, карты пациента, recall-листа и
/// выгрузки, а «Всего записей: N» считалось без неё. Журнал к тому же
/// показывал 200 последних и не говорил, что есть более ранние.
///
/// Это по-прежнему `List<AnalysisRecord>`: карта пациента и recall-лист
/// получают его, как раньше, но теперь могут — и должны — сказать о
/// [unreadable] и [truncated].
class AnalysisRecordList extends ListBase<AnalysisRecord> {
  AnalysisRecordList(
    this._items, {
    this.unreadable = 0,
    this.truncated = false,
  });

  final List<AnalysisRecord> _items;

  /// Сколько документов выборки пришло с сервера, но не разобралось. В списке
  /// их нет — и это НЕ значит, что таких записей нет в базе.
  final int unreadable;

  /// Выборка упёрлась в лимит: в базе есть записи сверх прочитанных.
  final bool truncated;

  @override
  int get length => _items.length;

  @override
  set length(int value) => _items.length = value;

  @override
  AnalysisRecord operator [](int index) => _items[index];

  @override
  void operator []=(int index, AnalysisRecord value) => _items[index] = value;

  // `ListBase.add` растит список через `length++`, а список с ненулевыми
  // элементами так расти не умеет — делегируем напрямую.
  @override
  void add(AnalysisRecord element) => _items.add(element);

  @override
  void addAll(Iterable<AnalysisRecord> iterable) => _items.addAll(iterable);
}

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

  /// Последние [limit] записей для журнала экрана, свежие сверху.
  ///
  /// Читается на одну запись больше: так видно, есть ли в базе более ранние,
  /// и журнал обязан об этом сказать ([AnalysisRecordList.truncated]).
  /// Раньше он молча показывал двести последних, и запись старше них в
  /// журнале было не найти — и ничто не говорило, что она существует.
  ///
  /// Поиска здесь больше нет. Прежняя ветка `q` фильтровала подстрокой 2000
  /// последних записей и молча резала совпадения; её никто не вызывал, а
  /// оставленная — была бы переиспользована. Записи пациента ищутся через
  /// его карту ([listForPatient]).
  Future<AnalysisRecordList> list({int limit = kAnalysesJournalLimit}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    return _parseDocs(
      snap.docs.take(limit),
      operation: 'parse_journal',
      truncated: snap.docs.length > limit,
    );
  }

  /// Анализы одного пациента (для карточки пациента, агент B).
  ///
  /// Берёт записи, привязанные к карте (`patient_id == id`, свежие сверху по
  /// `created_at` — нужен композитный индекс `patient_id + created_at`). Если
  /// задано [fullName] — дополнительно подтягивает записи с тем же ФИО, НО
  /// только те, что ещё НЕ привязаны к какой-либо карте (`patient_id`
  /// пустой): это анализы, заведённые вручную. Результаты объединяются и
  /// дедуплицируются по `id`.
  ///
  /// ФИО сравнивается и как есть (старые записи), и в нормализованном виде
  /// (`full_name_norm`, см. [normalizeForSearch]). Раньше — только точно:
  /// анализ, вписанный вручную как «Алешин Петр», «иванов иван» или с двумя
  /// пробелами, в карту «Алёшин Пётр» не попадал никогда.
  Future<AnalysisRecordList> listForPatient(
    String patientId, {
    String? fullName,
  }) async {
    final byIdSnap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('patient_id', isEqualTo: patientId)
        .orderBy('created_at', descending: true)
        .get();
    final docs = <DocumentSnapshot<Map<String, dynamic>>>[...byIdSnap.docs];
    final seen = <String>{for (final d in docs) d.id};

    final name = fullName?.trim();
    var mergedUnlinked = false;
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
          // Только «висячие» записи без привязки к карте — чтобы не притянуть
          // однофамильцев, уже закреплённых за другими пациентами.
          if (!_isUnlinked(d.data()) || !seen.add(d.id)) continue;
          docs.add(d);
          mergedUnlinked = true;
        }
      }
    }

    final records = _parseDocs(docs, operation: 'parse_patient');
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
  ///
  /// [AnalysisRecordList.truncated] считается по числу ПРИШЕДШИХ документов,
  /// а не разобранных: иначе нечитаемая запись маскировала бы упор в потолок.
  Future<AnalysisRecordList> listForPeriod(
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
    return _parseDocs(
      snap.docs,
      operation: 'parse_period',
      truncated: snap.docs.length >= limit,
    );
  }

  /// Непогашенные записи БЕЗ КАРТЫ с датой анализа в [range].
  ///
  /// ЗАЧЕМ. Запись без карты, внесённая до последних
  /// [kAnalysesJournalLimit] записей, была недостижима: в журнале её нет
  /// (окно), в «Отчёт / Экспорт» — только за 30 дней и без «Привязать», а в
  /// карту она попадает лишь при совпадении ФИО (у старых документов нет
  /// `full_name_norm`, и «Омурбеков» не находит «Өмүрбеков»). «Наблюдение»
  /// при этом просило «привяжите их к картам» — привязать было неоткуда.
  ///
  /// Firestore не умеет выбрать документы БЕЗ поля, поэтому фильтр — на
  /// клиенте поверх [listForPeriod] (тот же индекс `clinic_id + date`).
  /// Признаки [AnalysisRecordList.truncated] и `unreadable` переносятся: если
  /// выборка упёрлась в потолок, список записей без карты тоже неполный.
  Future<AnalysisRecordList> listUnlinked(DateRange range) async {
    final all = await listForPeriod(range);
    return AnalysisRecordList(
      [
        for (final r in all)
          if (!r.voided && (r.patientId ?? '').isEmpty) r,
      ],
      unreadable: all.unreadable,
      truncated: all.truncated,
    );
  }

  /// Одна запись по id — СВЕЖАЯ, из базы, а не снимок из памяти экрана.
  ///
  /// ЗАЧЕМ. Кнопка «Печать» в снэке «Сохранено» держала объект, прочитанный
  /// сразу после создания. Запись успевали исправить или погасить, а бланк с
  /// номером и подписью уходил по старому снимку. Перед печатью запись
  /// перечитывается здесь.
  ///
  /// `null` — документа нет или он чужой клиники (как `OrdersRepository.byId`):
  /// снэк переживает смену сессии, и чужая запись печататься не должна. Битый
  /// документ, в отличие от списков, не пропускается молча (`_tryParse`
  /// превратил бы его в «не найдено») — исключение уходит наверх.
  Future<AnalysisRecord?> byId(String id) async {
    final doc = await _col.doc(id).get();
    final data = doc.data();
    if (data == null || data['clinic_id'] != ClinicScope.current) return null;
    return AnalysisRecord.fromJson({...data, 'id': doc.id});
  }

  /// Создаёт запись анализа. Пустые необязательные поля не пишутся. Штампует
  /// `created_by`.
  ///
  /// [analysisTypeId] — id вида в справочнике: пишется у новой записи любой
  /// клиники, когда вид известен (по нему запись находит вид и после
  /// переименования). [trackTemplate] — клиника с «Лабораторным процессом»:
  /// тогда пишется и `template_version` — номер утверждённой версии норм,
  /// по которой выставлены флаги, ИЛИ `null`, если версии нет («нормы не
  /// утверждены»). Без модуля ключа нет вовсе, как раньше. [resultValue] —
  /// снимок одиночного результата (только при модуле).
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
    String? analysisTypeId,
    bool trackTemplate = false,
    int? templateVersion,
    AnalysisValue? resultValue,
  }) async {
    // Номер версии без модуля не пишется никогда: у клиники без
    // «Лабораторного процесса» нормы берутся из справочника, и ссылка на
    // версию в такой записи была бы неправдой.
    assert(trackTemplate || templateVersion == null);
    // Пустые показатели панели не пишем: «результат ожидается» — это ОТСУТСТВИЕ
    // значения, а не строка с пустыми полями.
    final filled = results.where((v) => v.hasValue).toList();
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
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      'analysis_type': analysisType,
      if (result != null && result.isNotEmpty) 'result': result,
      if (filled.isNotEmpty) 'results': filled.map((v) => v.toMap()).toList(),
      if (orderId != null && orderId.isNotEmpty) 'order_id': orderId,
      'date': date,
      if (analysisTypeId != null && analysisTypeId.isNotEmpty)
        'analysis_type_id': analysisTypeId,
      if (trackTemplate) 'template_version': templateVersion,
      if (trackTemplate && resultValue != null && resultValue.hasValue)
        'result_value': resultValue.toMap(),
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
  ///
  /// [resultValue] — новый снимок одиночного результата (клиника с
  /// «Лабораторным процессом»); [clearResultValue] стирает его, когда
  /// результат очищен. `analysis_type_id` и `template_version` здесь не
  /// меняются никогда: правила их закрепили, а нормы записи — это нормы той
  /// версии, по которой её внесли.
  Future<AnalysisRecord> update(
    String id, {
    String? result,
    List<AnalysisValue>? results,
    String? analysisType,
    String? date,
    String? phone,
    String? fullName,
    int? birthYear,
    AnalysisValue? resultValue,
    bool clearResultValue = false,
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
    if (fullName != null) {
      data['full_name'] = fullName.trim();
      data['full_name_norm'] = normalizeForSearch(fullName);
    }
    if (birthYear != null) data['birth_year'] = birthYear;
    if (resultValue != null && resultValue.hasValue) {
      data['result_value'] = resultValue.toMap();
    } else if (clearResultValue || resultValue != null) {
      data['result_value'] = null;
    }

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
      // `full_name_norm` — служебная копия ФИО: правка видна по `full_name`.
      if (key == 'updated_by' ||
          key == 'updated_at' ||
          key == 'full_name_norm') {
        continue;
      }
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

  /// Привязывает запись, заведённую без карты, к карте пациента [patientId].
  ///
  /// ЗАЧЕМ. Запись без `patient_id` попадает в карту только по совпадению ФИО,
  /// не закрывает назначение и не видна контролю наблюдения (recall). Поиск
  /// пациента на экране «Анализы» долго не находил часть картотеки, и такие
  /// записи заводили вручную — вернуть их в историю пациента можно только
  /// привязкой.
  ///
  /// Привязывается ТОЛЬКО запись без карты: перепривязка выглядела бы как
  /// исправление, а на деле молча переносила бы анализ между пациентами.
  /// Погашенную запись правила заморозили целиком.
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
      'updated_by': _uid,
      'updated_at': FieldValue.serverTimestamp(),
    });
    final type = data['analysis_type']?.toString() ?? '';
    final name = data['full_name']?.toString() ?? '';
    await logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: id,
      action: 'update',
      summary: 'Анализ «$type» — $name привязан к карте $patientLabel',
      changes: <String, dynamic>{
        'patient_id': <String, dynamic>{'было': null, 'стало': patientId},
      },
    );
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

  /// Запись не привязана ни к одной карте.
  static bool _isUnlinked(Map<String, dynamic>? data) {
    final pid = data?['patient_id'];
    return pid == null || (pid is String && pid.isEmpty);
  }

  /// Разбирает набор документов. Повреждённый документ не роняет весь
  /// журнал — жёсткие касты в `analysis_record.g.dart` бросают исключение на
  /// весь список, — но и не пропадает молча: он считается в
  /// [AnalysisRecordList.unreadable], и экран говорит о нём словами.
  AnalysisRecordList _parseDocs(
    Iterable<DocumentSnapshot<Map<String, dynamic>>> docs, {
    required String operation,
    bool truncated = false,
  }) {
    final out = <AnalysisRecord>[];
    final bad = <String>[];
    Object? firstError;
    for (final d in docs) {
      try {
        out.add(AnalysisRecord.fromJson({...?d.data(), 'id': d.id}));
      } catch (e) {
        bad.add(d.id);
        firstError ??= e;
      }
    }
    if (bad.isNotEmpty) _reportUnreadable(bad, firstError!, operation);
    return AnalysisRecordList(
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
  /// исключения: текст исключения может нести значения полей (ФИО,
  /// результат), а отчёт об ошибке не должен становиться обходным путём к
  /// медицинским данным.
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
        module: 'analyses',
        operation: operation,
      ),
    );
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Список анализов для экрана (autoDispose — обновляется через invalidate после
/// создания записи).
final analysesListProvider = FutureProvider<AnalysisRecordList>(
  (ref) => ref.watch(analysesRepositoryProvider).list(),
);
