import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/search/patient_search_index.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../audit/data/audit_repository.dart';
import '../../lab_docs/data/lab_documents_repository.dart';
import '../../auth/domain/auth_user.dart';
import '../../orders/domain/lab_order.dart' show isPermissionDenied;
import '../domain/analysis_record.dart';
import '../domain/analysis_value.dart';
import '../domain/lab_revision.dart';
import '../domain/result_status.dart';
import '../domain/result_writes.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/auth/platform_med_access.dart';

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
      platformMedDb(_db).collection('analyses');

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
        // Погашенную и заменённую редакцией привязывать незачем: из учёта
        // они выбыли (у результата лаборатории карта есть всегда).
        for (final r in all)
          if (!r.outOfUse && (r.patientId ?? '').isEmpty) r,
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
    Map<String, dynamic> labFields = const <String, dynamic>{},
    Map<String, String> header = const <String, String>{},
  }) async {
    // Номер версии без модуля не пишется никогда: у клиники без
    // «Лабораторного процесса» нормы берутся из справочника, и ссылка на
    // версию в такой записи была бы неправдой.
    assert(trackTemplate || templateVersion == null);
    // Поля статуса (фаза 3) — только у записи по шаблону лаборатории: у
    // «Цадмир» статусов нет, и запись должна остаться прежней формы.
    assert(trackTemplate || labFields.isEmpty);
    // Документ собирает чистая функция (result_writes.dart): ключи записи
    // сверяются тестом, а не глазами. Ключи и порядок — прежние.
    final ref = await _col.add(
      buildAnalysisCreateDoc(
        clinicId: ClinicScope.current,
        uid: _uid,
        patientId: patientId,
        fullName: fullName,
        birthYear: birthYear,
        phone: phone,
        analysisType: analysisType,
        result: result,
        results: results,
        orderId: orderId,
        date: date,
        analysisTypeId: analysisTypeId,
        trackTemplate: trackTemplate,
        templateVersion: templateVersion,
        resultValue: resultValue,
        extra: analysisCreateExtra(labFields: labFields, header: header),
        serverTime: FieldValue.serverTimestamp(),
      ),
    );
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
    final data = buildUpdateDoc(
      uid: _uid,
      serverTime: FieldValue.serverTimestamp(),
      result: result,
      results: results,
      analysisType: analysisType,
      date: date,
      phone: phone,
      fullName: fullName,
      birthYear: birthYear,
      resultValue: resultValue,
      clearResultValue: clearResultValue,
    );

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

    final changes = auditChanges(prev, data);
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

  /// Документ правки [update] — чистой функцией, чтобы ключи сверял тест.
  ///
  /// ЗАЧЕМ ОТДЕЛЬНО. При выносе значений в [_putEditedValues] (фаза 3) правка
  /// перестала их писать вовсе: «Изменить» → АЛТ 900 → 40 у «Цадмир»
  /// закрывалось снэком «Запись обновлена», а в базе оставалось 900, и в
  /// журнале не было строки «было → стало». Тест на собственный, руками
  /// собранный словарь этого не видел. Теперь правка и тест берут документ
  /// отсюда. Ключи и их порядок — как до фазы 3.
  static Map<String, dynamic> buildUpdateDoc({
    required String? uid,
    required Object serverTime,
    String? result,
    List<AnalysisValue>? results,
    String? analysisType,
    String? date,
    String? phone,
    String? fullName,
    int? birthYear,
    AnalysisValue? resultValue,
    bool clearResultValue = false,
  }) {
    final data = <String, dynamic>{'updated_by': uid, 'updated_at': serverTime};
    _putEditedValues(data, result: result, results: results);
    if (phone != null) data['phone'] = _clean(phone);
    if (analysisType != null) data['analysis_type'] = analysisType;
    if (date != null) data['date'] = date;
    if (fullName != null) {
      data['full_name'] = fullName.trim();
      data['full_name_norm'] = normalizeForSearch(fullName);
    }
    if (birthYear != null) data['birth_year'] = birthYear;
    _putEditedValues(
      data,
      resultValue: resultValue,
      clearResultValue: clearResultValue,
    );
    return data;
  }

  /// Значения результата в правке [data]: строка, панель, снимок
  /// одиночного. Общий для прежней правки и правки результата лаборатории.
  ///
  /// Пустая строка очищает поле (пишет null); пустой список стирает панель
  /// целиком (исправление ошибочного ввода).
  static void _putEditedValues(
    Map<String, dynamic> data, {
    String? result,
    List<AnalysisValue>? results,
    AnalysisValue? resultValue,
    bool clearResultValue = false,
  }) {
    if (result != null) data['result'] = _clean(result);
    if (results != null) {
      final filled = results.where((v) => v.hasValue).toList();
      data['results'] = filled.isEmpty
          ? null
          : filled.map((v) => v.toMap()).toList();
    }
    if (resultValue != null && resultValue.hasValue) {
      data['result_value'] = resultValue.toMap();
    } else if (clearResultValue || resultValue != null) {
      data['result_value'] = null;
    }
  }

  /// В журнал идут только реально изменённые поля, и каждое — парой
  /// «было → стало» в единой форме журнала `{from, to}` ([auditDiff], фаза
  /// 5б; записи до 5б несут `{было, стало}` — экран журнала понимает обе).
  /// Поля-штампы (`*_by`, `*_at`, служебная копия ФИО) не
  /// пишем: они меняются при каждой правке и засоряли бы запись, не
  /// объясняя ничего; кто правил — и так в самой записи журнала.
  static Map<String, dynamic> auditChanges(
    Map<String, dynamic> prev,
    Map<String, dynamic> data,
  ) {
    return auditDiff(
      prev,
      data,
      only: data.keys.where(
        (key) =>
            key != 'full_name_norm' &&
            // Кто вносил значения (результат лаборатории) — служебный
            // список «четырёх глаз», дописывается arrayUnion; «было →
            // стало» он не объясняет, как и подписи *_by.
            key != 'value_editors' &&
            !key.endsWith('_by') &&
            !key.endsWith('_at'),
      ),
    );
  }

  // ── Результат лаборатории: статусы (фаза 3, контракт P3) ────────────────

  /// Подписант — вошедший сотрудник с ФИО и должностью из его ПРОФИЛЯ,
  /// прочитанного сейчас (см. [ResultSigner]). `null` — в профиле нет ФИО.
  Future<ResultSigner?> currentSigner() async {
    final uid = _uid;
    if (uid == null) return null;
    final snap = await _db.collection('staff').doc(uid).get();
    return ResultSigner.fromStaff(uid, snap.data());
  }

  /// Назначение [orderId] — свежим чтением, для результата по нему.
  ///
  /// `null` — документа нет или он чужой клиники (как
  /// `OrdersRepository.byId`). Нужно право `orders.read`.
  Future<ResultOrderLink?> orderLink(String orderId) async {
    final snap = await _db.collection('orders').doc(orderId).get();
    final data = snap.data();
    if (data == null || data['clinic_id'] != ClinicScope.current) return null;
    return ResultOrderLink.fromOrderData(snap.id, data, toDate: _toDate);
  }

  static DateTime? _toDate(Object? v) {
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    return null;
  }

  /// Все результаты назначения [orderId] (и погашенные) — чтобы ввод по
  /// назначению правил действующий черновик, а не заводил второй результат.
  ///
  /// Только фильтры равенства — составной индекс не нужен.
  Future<AnalysisRecordList> listForOrder(String orderId) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('order_id', isEqualTo: orderId)
        .get();
    return _parseDocs(snap.docs, operation: 'parse_order_results');
  }

  /// Потолок рабочих списков лаборатории («Результаты», «На утверждение»).
  static const int kLabWorklistCeiling = 300;

  /// Результаты клиники в статусах [statuses], САМЫЕ ДАВНИЕ сверху (по дате
  /// анализа) — рабочие списки лаборатории.
  ///
  /// Индекс — `analyses (clinic_id, status, voided, date)` по возрастанию. Свежие
  /// сверху здесь были бы неправдой о работе: результат, ждущий подписи с
  /// позавчера, уезжал бы вниз. Читается на одну больше потолка — чтобы
  /// честно сказать «показаны не все» ([AnalysisRecordList.truncated]).
  /// Погашенные в список не входят: проверять и утверждать их нечего.
  Future<AnalysisRecordList> listByStatus(
    List<String> statuses, {
    int limit = kLabWorklistCeiling,
  }) async {
    // `voided == false`: гашение статус не меняет, и без этого фильтра
    // погашенные записи навсегда занимали бы самые давние места в окне
    // выборки (см. labResultCreateFields — результат лаборатории рождается
    // с `voided: false`). Индекс — (clinic_id, status, voided, date).
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('status', whereIn: statuses)
        .where('voided', isEqualTo: false)
        .orderBy('date')
        .limit(limit + 1)
        .get();
    final parsed = _parseDocs(
      snap.docs.take(limit),
      operation: 'parse_lab_worklist',
      truncated: snap.docs.length > limit,
    );
    // Заменённый редакцией утверждён и в эти статусы не попадает; фильтр
    // назван явно, чтобы новый статус в списке не вернул его в работу.
    final live = parsed.where((r) => !r.outOfUse).toList()
      ..sort(compareForApproval);
    return AnalysisRecordList(
      live,
      unreadable: parsed.unreadable,
      truncated: parsed.truncated,
    );
  }

  /// Сохраняет результат лаборатории: новый ([existing] `null`) или правку
  /// черновика/«готово», как черновик или «Готово» ([done]), вместе с шагом
  /// назначения [order] (P3: черновик — назначение «в работе», готово —
  /// «результат внесён»).
  ///
  /// Результат и шаг назначения — ОДНИМ пакетом. «Готово» прямо из
  /// «материал взят» — две записи (см. [OrderStepPlan]): сначала назначение
  /// «в работу» (`OrdersRepository.takeInWork` — его аудит и проверка
  /// маршрута), затем пакет. Этот первый шаг делает [takeInWork], который
  /// передаёт экран.
  ///
  /// Ждёт подтверждения СЕРВЕРА (`awaitWriteConfirmed`): с офлайн-кэшем
  /// пакет «завершился» бы сразу, и лаборант увидел бы «Готово» по записи,
  /// которую правила потом отклонят. Нет ответа за [ackTimeout] —
  /// [WriteNotConfirmed]: запись в очереди, повторять нельзя.
  ///
  /// Возвращает id результата.
  Future<String> saveLabResult({
    AnalysisRecord? existing,
    required ResultSigner signer,
    required bool done,
    ResultOrderLink? order,
    Future<void> Function()? takeInWork,
    // Новый результат:
    String? patientId,
    String? fullName,
    int? birthYear,
    String? phone,
    String? analysisType,
    String? analysisTypeId,
    int? templateVersion,
    String? date,
    // Значения (у правки `null` — не трогали):
    String? result,
    List<AnalysisValue>? results,
    AnalysisValue? resultValue,
    bool clearResultValue = false,
    String? labComment,
    // Поля шапки бланка (сверка 09.12.2026); `null` — не трогали.
    Map<String, String>? header,
    Duration ackTimeout = kServerAckTimeout,
  }) async {
    final clinicId = ClinicScope.current;
    if (clinicId == null || clinicId.isEmpty) {
      throw LabResultRefused('Клиника не выбрана — результат не сохранён.');
    }
    final server = FieldValue.serverTimestamp();
    final ref = existing == null ? _col.doc() : _col.doc(existing.id);

    // Новый результат по назначению — замок `result_id` (контракт Q2):
    // назначение и его результаты перечитываются ПЕРЕД записью. Бланк мог
    // быть открыт минуты, и за это время результат по тому же назначению
    // внесли на другом рабочем месте; правила такой пакет отклонят, но
    // сказать это нужно словами и до записи. Там же — выданный
    // предшественник (ревью фазы 4а): результат, вносимый заново после
    // погашенного, по которому выдан бланк, выйдет только «взамен» его.
    String? issuedAncestorId;
    if (existing == null && order != null) {
      final fresh = await _freshOrderForCreate(order.orderId);
      order = fresh.order;
      issuedAncestorId = fresh.issuedAncestorId;
    }

    // Шаг назначения решается ДО записи: отказ словами лучше, чем
    // «Недостаточно прав» от правил маршрута.
    OrderStepPlan? orderPlan;
    if (order != null) {
      orderPlan = planOrderStep(
        orderStatus: order.status,
        done: done,
        resultId: ref.id,
        clinicId: clinicId,
        uid: _uid,
        serverTime: server,
        // Создание всегда переставляет замок назначения на себя (Q2).
        create: existing == null,
      );
      final refusal = orderPlan.refusal;
      if (refusal != null) throw LabResultRefused(refusal);
    }

    final Map<String, dynamic> doc;
    if (existing == null) {
      doc = buildAnalysisCreateDoc(
        clinicId: clinicId,
        uid: _uid,
        patientId: patientId,
        fullName: fullName ?? '',
        birthYear: birthYear ?? 0,
        phone: phone,
        analysisType: analysisType ?? '',
        result: result,
        results: results ?? const <AnalysisValue>[],
        orderId: order?.orderId,
        date: date ?? '',
        analysisTypeId: analysisTypeId,
        trackTemplate: true,
        templateVersion: templateVersion,
        resultValue: resultValue,
        extra: <String, dynamic>{
          ...labResultCreateFields(
            status: done ? kResultDone : kResultDraft,
            signer: signer,
            order: order,
            labComment: labComment,
            header: header,
            serverTime: server,
          ),
          'issued_ancestor_id': ?issuedAncestorId,
        },
        serverTime: server,
      );
    } else {
      final valuesChanged =
          result != null ||
          results != null ||
          resultValue != null ||
          clearResultValue;
      doc = <String, dynamic>{
        'updated_by': _uid,
        'updated_at': server,
        ...labResultEditFields(
          current: existing,
          markDone: done,
          valuesChanged: valuesChanged,
          signer: signer,
          labComment: labComment,
          header: header,
          headerCleared: FieldValue.delete(),
          serverTime: server,
          editorAdded: (uid) => FieldValue.arrayUnion(<String>[uid]),
        ),
      };
      _putEditedValues(
        doc,
        result: result,
        results: results,
        resultValue: resultValue,
        clearResultValue: clearResultValue,
      );
    }

    if (orderPlan?.before != null) {
      if (takeInWork == null) {
        throw LabResultRefused(
          'Назначение ещё не «в работе» — результат не сохранён. Обновите '
          'список и повторите.',
        );
      }
      await takeInWork();
    }

    final batch = _db.batch();
    if (existing == null) {
      batch.set(ref, doc);
    } else {
      batch.update(ref, doc);
    }
    final orderUpdate = orderPlan?.withResult;
    if (order != null && orderUpdate != null) {
      batch.update(_db.collection('orders').doc(order.orderId), orderUpdate);
    }

    final what = existing == null
        ? (done ? 'Внесён результат (готово)' : 'Сохранён черновик результата')
        : (done && existing.status == kResultDraft
              ? 'Результат отмечен «Готово»'
              : 'Изменён результат (${resultStatusLabel(existing)})');
    Future<void> journal() => logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: ref.id,
      action: existing == null ? 'create' : 'update',
      summary:
          '$what: «${existing?.analysisType ?? analysisType}» — '
          '${existing?.fullName ?? fullName}',
      changes: existing == null
          ? null
          : _nonEmpty(auditChanges(existing.toJson(), doc)),
    );
    final commit = batch.commit();
    try {
      await awaitWriteConfirmed(
        commit,
        done ? 'результат «Готово»' : 'черновик результата',
        ackTimeout,
        (e) => unawaited(
          reportError(e, module: 'analyses', operation: 'lab_result_late'),
        ),
      );
    } on WriteNotConfirmed {
      // Пакет в очереди и может лечь на сервер позже. Строка журнала
      // пишется ТОГДА, когда он лёг: раньше она не писалась вовсе, и
      // результат, принятый сервером после таймаута, был в карте, но не в
      // журнале действий (интеграция фазы 3).
      unawaited(commit.then((_) => journal()).catchError((Object _) {}));
      rethrow;
    } catch (e) {
      // Создание отклонено правилами — чаще всего замок назначения (Q2):
      // результат успели внести на другом рабочем месте между перечитыванием
      // и записью. «Недостаточно прав» не сказало бы, что делать.
      if (existing == null && isPermissionDenied(e)) {
        throw const LabResultRefused(kLabCreateDeniedText);
      }
      rethrow;
    }
    await journal();
    return ref.id;
  }

  /// Назначение [orderId] и его результаты, перечитанные перед СОЗДАНИЕМ
  /// результата: отказ словами, если правила замка (Q2) его не примут.
  ///
  /// И выданный предшественник нового результата (ревью фазы 4а): замок
  /// стоит на погашенном результате — он сам, если по нему выдан бланк
  /// (маркер С СЕРВЕРА), иначе его предшественник ([issuedAncestorAfter]).
  /// Правила сверяют ровно это (`orderLockOk`).
  Future<({ResultOrderLink order, String? issuedAncestorId})>
  _freshOrderForCreate(String orderId) async {
    final fresh = await orderLink(orderId);
    if (fresh == null) {
      throw const LabResultRefused(
        'Назначение не найдено — список устарел. Обновите его; результат не '
        'сохранён.',
      );
    }
    final forOrder = await listForOrder(orderId);
    if (forOrder.unreadable > 0) {
      throw LabResultRefused(
        'По назначению есть результаты, которые не удалось прочитать '
        '(${forOrder.unreadable}) — какой из них действующий, неизвестно. '
        'Результат не сохранён; сообщите администратору.',
      );
    }
    final plan = planLabEntry(
      orderStatus: fresh.status,
      forOrder: forOrder,
      orderResultId: fresh.resultId,
    );
    final refusal = plan.refusal;
    if (refusal != null) throw LabResultRefused(refusal);
    if (!plan.isCreate) {
      throw const LabResultRefused(
        'Пока бланк был открыт, по назначению завели результат на другом '
        'рабочем месте — второй не вносится. Обновите список и откройте '
        'назначение заново: откроется его результат.',
      );
    }
    // Замок свободен (planLabEntry): пуст или на погашенном из прочитанных.
    final lock = fresh.resultId?.trim() ?? '';
    AnalysisRecord? prev;
    for (final r in forOrder) {
      if (r.id == lock) prev = r;
    }
    return (
      order: fresh,
      issuedAncestorId: prev == null
          ? null
          : issuedAncestorAfter(prev, prevIssued: await _issued(prev.id)),
    );
  }

  /// Выдан ли по результату [analysisId] номерной бланк: маркер выдачи С
  /// СЕРВЕРА — тот же запрос, что у реестра (`LabDocumentsRepository.
  /// markerFor`). По кэшу «не выдан» дало бы новому результату «без
  /// предшественника», и правила отклонили бы пакет (или, будь это
  /// единственной проверкой, второй номер вышел бы без «взамен»).
  Future<bool> _issued(String analysisId) async =>
      (await LabDocumentsRepository(_db).markerFor(analysisId)) != null;

  /// Выдан ли пациенту номерной бланк по результату [analysisId] — с
  /// сервера (маркер выдачи, а без него — запись реестра фазы 3). Нужен
  /// перед гашением утверждённого: выданный не гасится (решение владельца
  /// 04.12.2026, D1; [issuedVoidBlock]). Сбой чтения — исключение.
  Future<IssuedBlankFact> issuedBlankFact(String analysisId) =>
      LabDocumentsRepository(_db).issuedBlankFact(analysisId);

  /// Исправление утверждённого результата [old] НОВОЙ РЕДАКЦИЕЙ (фаза 4,
  /// контракт Q1/Q2): одним пакетом — документ редакции (черновик или
  /// «Готово»), пометка старого «заменён» и замок назначения на редакцию.
  ///
  /// Результат, назначение и все результаты назначения перечитываются перед
  /// записью: пока лаборант вносил значения, редакцию могли завести на
  /// другом месте или результат — погасить. Что и почему нельзя — словами
  /// ([buildRevisionWrites]), до записи. Чтение обычное (при связи — с
  /// сервера, без неё — из офлайн-кэша; прежняя версия этого комментария
  /// обещала «с сервера», а код этого не делал — исправлено при интеграции
  /// фазы 4а). Устаревшее прочитанное не пропускает лишнего: «не заменён»,
  /// «не погашен» и замок назначения сверяют правила, а их отказ сказан
  /// словами ([kRevisionDeniedText]).
  ///
  /// Ждёт подтверждения сервера, как и [saveLabResult]: «Редакция
  /// записана» по записи из офлайн-очереди была бы неправдой. Отказ правил —
  /// словами ([kRevisionDeniedText]).
  ///
  /// Возвращает id редакции.
  Future<String> saveLabRevision({
    required AnalysisRecord old,
    required ResultSigner signer,
    required bool done,
    required String reason,
    required RevisionValues values,
    String? labComment,
    Map<String, String>? header,
    Duration ackTimeout = kServerAckTimeout,
  }) async {
    final clinicId = ClinicScope.current;
    if (clinicId == null || clinicId.isEmpty) {
      throw const LabResultRefused(
        'Клиника не выбрана — редакция не сохранена.',
      );
    }
    if (ClinicScope.isForeign) {
      throw const LabResultRefused(
        'Это не ваша домашняя клиника: здесь только просмотр.',
      );
    }
    final fresh = await byId(old.id);
    if (fresh == null) {
      throw const LabResultRefused(
        'Исправляемый результат не найден — список устарел. Обновите его.',
      );
    }
    final block = revisionBlock(fresh);
    if (block != null) throw LabResultRefused(block);
    final orderId = fresh.orderId!;
    final link = await orderLink(orderId);
    if (link == null) {
      throw const LabResultRefused(
        'Назначение исправляемого результата не найдено — редакция не '
        'заводится. Сообщите администратору.',
      );
    }
    final forOrder = await listForOrder(orderId);
    if (forOrder.unreadable > 0) {
      throw LabResultRefused(
        'По назначению есть результаты, которые не удалось прочитать '
        '(${forOrder.unreadable}) — редакция не заводится. Сообщите '
        'администратору.',
      );
    }
    // Выдан ли бланк по исправляемому — его маркер с сервера (ревью фазы
    // 4а): тогда он — выданный предшественник редакции, и её бланк выйдет
    // только «взамен» его (правила сверяют это на пометке «заменён»).
    final oldIssued = await _issued(fresh.id);
    final server = FieldValue.serverTimestamp();
    final newRef = _col.doc();
    final plan = buildRevisionWrites(
      fresh,
      values,
      reason,
      signer,
      newId: newRef.id,
      order: link,
      forOrder: forOrder,
      clinicId: clinicId,
      done: done,
      serverTime: server,
      oldIssued: oldIssued,
      labComment: labComment,
      header: header,
    );
    final refusal = plan.refusal;
    if (refusal != null) throw LabResultRefused(refusal);

    final batch = _db.batch()
      ..set(newRef, plan.newResult!)
      ..update(_col.doc(fresh.id), plan.oldUpdate!)
      ..update(_db.collection('orders').doc(orderId), plan.orderUpdate!);

    final revisionNo = fresh.revisionNo + 1;
    Future<void> journal() async {
      await logAudit(
        module: 'analyses',
        entity: 'analysis',
        entityId: newRef.id,
        action: 'create',
        summary:
            'Исправление результата «${fresh.analysisType}» — '
            '${fresh.fullName}: редакция $revisionNo '
            '(${done ? 'готово' : 'черновик'}). Причина: ${reason.trim()}',
        changes: <String, dynamic>{
          'supersedes_id': fresh.id,
          'revision': revisionNo,
          'correction_reason': reason.trim(),
        },
      );
      await logAudit(
        module: 'analyses',
        entity: 'analysis',
        entityId: fresh.id,
        action: 'update',
        summary:
            'Результат «${fresh.analysisType}» — ${fresh.fullName} заменён '
            'редакцией $revisionNo',
        changes: <String, dynamic>{
          'superseded_by_id': <String, Object?>{'from': null, 'to': newRef.id},
        },
      );
    }

    final commit = batch.commit();
    try {
      await awaitWriteConfirmed(
        commit,
        'редакцию результата',
        ackTimeout,
        (e) => unawaited(
          reportError(e, module: 'analyses', operation: 'lab_revision_late'),
        ),
      );
    } on WriteNotConfirmed {
      unawaited(commit.then((_) => journal()).catchError((Object _) {}));
      rethrow;
    } catch (e) {
      if (isPermissionDenied(e)) {
        throw const LabResultRefused(kRevisionDeniedText);
      }
      rethrow;
    }
    await journal();
    return newRef.id;
  }

  static Map<String, dynamic>? _nonEmpty(Map<String, dynamic> m) =>
      m.isEmpty ? null : m;

  /// Проверка / утверждение результата [r] шагом [step] от имени [user].
  ///
  /// ТРАНЗАКЦИЕЙ, а не пакетом: в ней перечитываются сам результат (его
  /// могли за это время проверить, утвердить или погасить), профиль
  /// подписанта (ФИО и должность для строки «Утвердил» — какие они СЕЙЧАС)
  /// и «четыре глаза» клиники. Транзакции нужен сервер (офлайн она
  /// отказывает сразу), поэтому «утверждено» на экране значит «записано на
  /// сервере», а не «лежит в очереди кэша»: утверждённое для пациента
  /// печатается только после подтверждения сервером (PLAN §2.5).
  ///
  /// Отказ — значением из транзакции ([ResultStepPlan]), исключение —
  /// после неё: на web текст исключения из обработчика теряется.
  /// Нет подтверждения за [ackTimeout] — [WriteNotConfirmed].
  Future<void> applyResultStep(
    AnalysisRecord r,
    ResultStep step, {
    required AuthUser? user,
    String? conclusion,
    Duration ackTimeout = kServerAckTimeout,
  }) async {
    final clinicId = ClinicScope.current ?? '';
    if (user == null) throw LabResultRefused('Вход не выполнен.');
    if (ClinicScope.isForeign) {
      throw LabResultRefused(
        'Это не ваша домашняя клиника: здесь только просмотр.',
      );
    }
    final ref = _col.doc(r.id);
    final staffRef = _db.collection('staff').doc(user.id);
    final settingsRef = _db.collection('clinic_settings').doc(clinicId);
    final seen = r.status ?? '';
    final tx = _db.runTransaction<ResultStepPlan>((tx) async {
      final snap = await tx.get(ref);
      final staff = await tx.get(staffRef);
      final settings = await tx.get(settingsRef);
      final stored = settings.data()?['four_eyes'];
      final plan = planResultStep(
        step: step,
        seenStatus: seen,
        recordId: r.id,
        data: snap.data(),
        clinicId: clinicId,
        user: user,
        staffData: staff.data(),
        storedFourEyes: stored is bool ? stored : null,
        conclusion: conclusion,
        serverTime: FieldValue.serverTimestamp(),
      );
      final update = plan.update;
      if (update != null) tx.update(ref, update);
      return plan;
    });
    final label = switch (step) {
      ResultStep.verify => 'Проверен',
      ResultStep.approve => 'Утверждён',
      ResultStep.verifyAndApprove => 'Проверен и утверждён',
    };
    Future<void> journal(ResultStepPlan plan) async {
      if (plan.refusal != null || plan.update == null) return;
      await logAudit(
        module: 'analyses',
        entity: 'analysis',
        entityId: r.id,
        // Код из словаря журнала (audit_labels_guard_test): «Смена
        // статуса»; что именно — проверка или утверждение — в summary.
        action: 'status_change',
        summary: '$label результат «${r.analysisType}» — ${r.fullName}',
        changes: <String, dynamic>{
          'status': <String, Object?>{
            'from': r.status,
            'to': plan.update?['status'],
          },
        },
      );
    }

    final outcome = Completer<ResultStepPlan>();
    try {
      await awaitWriteConfirmed(
        tx.then(outcome.complete),
        step == ResultStep.verify ? 'проверку результата' : 'утверждение',
        ackTimeout,
        (e) => unawaited(
          reportError(e, module: 'analyses', operation: 'result_step_late'),
        ),
      );
    } on WriteNotConfirmed {
      // Ответ сервера не пришёл за таймаут, но транзакция могла лечь
      // позже. Тогда «Утверждён …» должно встать в журнал — раньше эта
      // строка терялась, хотя подпись утверждающего в записи была.
      unawaited(tx.then(journal).catchError((Object _) {}));
      rethrow;
    } catch (e) {
      // Отказ правил при кнопке, которую клиент показал. «Недостаточно
      // прав» не говорило, что делать. До 5а частой причиной были права
      // клиента из роли против сохранённых staff.permissions; с 5а кнопки
      // читают тот же список, и отказ — чаще всего право, снятое за секунды
      // до нажатия, закрытый доступ или «только просмотр» (текст —
      // resultStepDeniedText; к убранной в 5а кнопке «Привести права к
      // ролям» он больше не отправляет).
      if (isPermissionDenied(e)) {
        throw LabResultRefused(resultStepDeniedText(step));
      }
      rethrow;
    }
    final plan = await outcome.future;
    final refusal = plan.refusal;
    if (refusal != null) throw LabResultRefused(refusal);
    await journal(plan);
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
    // Заменённая редакцией заморожена так же (у результата лаборатории
    // пациент к тому же закреплён правилами).
    if (data['superseded_by_id'] != null) {
      throw StateError('Запись заменена редакцией — привязать её нельзя.');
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
        'patient_id': <String, Object?>{'from': null, 'to': patientId},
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
  ///
  /// [kind] — категория гашения: `null` — обычное,
  /// [kVoidKindWrongPatient] — «результат не этого пациента» (решение
  /// владельца 04.12.2026, D3). Категорию правила принимают только у
  /// утверждённого результата и редакции лаборатории и только этим
  /// переходом; с ней гасится и выданный (единственный способ), без неё
  /// выданный не гасится (D1).
  Future<void> voidRecord(
    String id, {
    required String reason,
    String? kind,
  }) async {
    final text = reason.trim();
    if (text.isEmpty) {
      throw ArgumentError('Причина гашения обязательна.');
    }
    if (kind != null && kind != kVoidKindWrongPatient) {
      throw ArgumentError.value(kind, 'kind', 'Неизвестная категория гашения');
    }
    final snap = await _col.doc(id).get();
    final data = snap.data();
    if (data?['voided'] == true) {
      throw StateError('Запись уже погашена.');
    }
    // Заменённую редакцией не гасят (canVoid): из учёта она уже выбыла, а
    // выданный по ней бланк в реестре должен остаться «заменён», а не
    // «недействителен».
    if (data?['superseded_by_id'] != null) {
      throw StateError(
        'Результат заменён редакцией — гасить его не нужно: в расчётах и '
        'печати он уже не участвует.',
      );
    }
    // Утверждённый, по которому бланк уже выдан, не гасится (решение
    // владельца 04.12.2026, D1): правила откажут по маркеру выдачи, а
    // человек увидел бы «Недостаточно прав» вместо того, что делать.
    // Экран проверяет это до окна причины; здесь — ещё раз прямо перед
    // записью: между открытием карточки и нажатием бланк могли выдать на
    // другом рабочем месте. Не прочиталось — исключение чтения, гашения нет.
    //
    // «Результат не этого пациента» (D3) — единственное гашение выданного:
    // правила пропускают его мимо маркера, и проверка выдачи ему не нужна.
    // Только у утверждённого и редакции лаборатории (как в правилах): у
    // записи «Цадмир» и черновика без редакции категории нет, правила
    // отклонили бы её «Недостаточно прав».
    if (kind != null &&
        data?['status'] != kResultApproved &&
        data?['supersedes_id'] == null) {
      throw const LabResultRefused(
        'Категория «результат не этого пациента» — только у утверждённого '
        'результата лаборатории и у редакции. Эту запись гасят обычным '
        'гашением.',
      );
    }
    // Посторонний void_kind, записанный при создании в обход приложения
    // (ревью D3): обычное гашение снимает его тем же переходом (иначе
    // правила отклонили бы его «Недостаточно прав» — до D3 оно проходило),
    // с категорией — отказ словами. Создавать такие записи правила с
    // 05.12.2026 не дают (labResultBornOk), но созданные до запрета
    // остаются — проверка нужна им.
    final stray = strayVoidKind(data, kind: kind);
    if (stray == StrayVoidKind.refuse) {
      throw const LabResultRefused(kStrayVoidKindText);
    }
    if (data?['status'] == kResultApproved && kind != kVoidKindWrongPatient) {
      final fact = await issuedBlankFact(id);
      if (fact.issued) throw LabResultRefused(issuedVoidText(fact));
    }
    await _col.doc(id).update(<String, dynamic>{
      'voided': true,
      'void_reason': text,
      'voided_by': FirebaseAuth.instance.currentUser?.uid,
      'voided_at': FieldValue.serverTimestamp(),
      // Тем же переходом, что четыре ключа гашения: правила принимают
      // категорию только так (labVoidingOk). Посторонний ключ обычное
      // гашение снимает тем же переходом.
      'void_kind': ?(stray == StrayVoidKind.clear ? FieldValue.delete() : kind),
    });
    final type = data?['analysis_type']?.toString() ?? '';
    final name = data?['full_name']?.toString() ?? '';
    final label = [type, name].where((s) => s.isNotEmpty).join(' — ');
    // Журнал называет категорию: «погашен как результат не этого
    // пациента» — не то же, что «погашен как ошибочный», и разбор
    // перепутанных пробирок начинается с этой строки.
    final how = kind == null ? '' : ' как «$kWrongPatientShort»';
    await logAudit(
      module: 'analyses',
      entity: 'analysis',
      entityId: id,
      action: 'void',
      summary: label.isEmpty
          ? 'Погашена запись анализа$how: $text'
          : 'Погашен анализ «$label»$how: $text',
      changes: <String, dynamic>{'void_reason': text, 'void_kind': ?kind},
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

/// Отказ правил в записи редакции — словами (фаза 4).
const String kRevisionDeniedText =
    'Сервер не принял редакцию. Частые причины: результат уже исправили или '
    'погасили на другом рабочем месте, пока открыт был бланк; у вас нет '
    'права «Назначения: оформление» (редакция переставляет назначение на '
    'себя). Ничего не записано — обновите список.';

/// Отказ правил в проверке/утверждении — словами: какое право нужно и где
/// его выдают.
///
/// До фазы 5а текст называл «частую причину» — права в базе отстали от
/// роли — и отправлял супер-админа к массовому «Привести права к ролям».
/// В 5а кнопку убрали (5.3), а кнопки клиента считаются из того же списка
/// прав в профиле, что проверяют правила, — та причина ушла. На вкладке,
/// которую после выкатки не перезагрузили, старая кнопка ещё есть, и её
/// нажатие стёрло бы у всех сотрудников клиники права сверх роли — в том
/// числе выданные коды утверждения. Отказ теперь — чаще всего право,
/// снятое за секунды до нажатия, закрытый доступ или «только просмотр»:
/// статус результата транзакция перечитывает с сервера, и его смену
/// называет [planResultStep], а не отказ правил.
String resultStepDeniedText(ResultStep step) {
  const verify = '«Проверка результатов анализов»';
  const approve = '«Утверждение результатов анализов»';
  final (what, right) = switch (step) {
    ResultStep.verify => ('проверке', 'права $verify'),
    ResultStep.approve => ('утверждении', 'права $approve'),
    ResultStep.verifyAndApprove => (
      'утверждении',
      'права $verify или $approve (одним шагом нужны оба)',
    ),
  };
  return 'Сервер отказал в $what. Возможные причины: в вашем профиле '
      'сейчас нет $right — права выдаёт супер-админ клиники или владелец '
      'платформы: «Сотрудники» → меню ⋮ у сотрудника → «Права» (себе права '
      'не меняет никто); ваш доступ закрыт или клиника в режиме «только '
      'просмотр». Ничего не записано.';
}

/// Список анализов для экрана (autoDispose — обновляется через invalidate после
/// создания записи).
final analysesListProvider = FutureProvider<AnalysisRecordList>(
  (ref) => ref.watch(analysesRepositoryProvider).list(),
);
