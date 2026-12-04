/// Что именно пишется в Firestore на каждом шаге результата лаборатории —
/// чистые функции (фаза 3 «Ибн Сина», контракт P3).
///
/// ЗАЧЕМ ОТДЕЛЬНО. Правила Firestore сверяют ключи переходов поимённо
/// (`touched().hasOnly(...)`, `hasAll`): лишний ключ — отказ, недостающий —
/// отказ, и на экране это одно непрозрачное «Недостаточно прав». Проверить
/// глазами, что пакет утверждения пишет ровно `status`, `approved_*` и (при
/// заключении) `conclusion_*`, нельзя, а эмулятор клиента не запускает.
/// Поэтому записи собираются здесь и сверяются тестом поле за полем, а
/// репозиторий только отправляет то, что собрано.
library;

import '../../../core/auth/role_catalog.dart';
import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../auth/domain/auth_user.dart';
import 'analysis_record.dart';
import 'analysis_value.dart';
import 'result_status.dart';

/// Кто подписывает шаг: uid вошедшего и ФИО/должность ИЗ ЕГО ПРОФИЛЯ
/// (`staff/{uid}`), прочитанного в момент записи.
///
/// Не из сессии: администратор мог переименовать сотрудника после входа, а
/// имя в строке «Утвердил» бланка должно быть тем, что сейчас в профиле (так
/// же устроено утверждение норм в фазе 2: правила сверяют
/// `approved_by_name` с профилем).
class ResultSigner {
  const ResultSigner({required this.uid, required this.name, this.position});

  final String uid;

  /// ФИО — `full_name` профиля без крайних пробелов.
  final String name;

  /// Должность — `position` профиля; `null`, если не указана (на бланке —
  /// «должность не указана», а не пустая строка).
  final String? position;

  /// Подписант из профиля [data] сотрудника [uid]; `null` — ФИО в профиле
  /// нет: подпись без имени на бланке пациента невозможна.
  static ResultSigner? fromStaff(String uid, Map<String, dynamic>? data) {
    final name = (data?['full_name'] as Object?)?.toString().trim() ?? '';
    if (uid.isEmpty || name.isEmpty) return null;
    final pos = (data?['position'] as Object?)?.toString().trim() ?? '';
    return ResultSigner(
      uid: uid,
      name: name,
      position: pos.isEmpty ? null : pos,
    );
  }
}

/// Отказ подписать: в профиле нет ФИО.
const String kSignerNoNameText =
    'В вашем профиле сотрудника нет ФИО — подпись без имени на бланке '
    'пациента невозможна. Попросите администратора заполнить ФИО.';

/// Назначение, по которому вносится результат, — то, что из него
/// копируется в результат, и его статус (для шага назначения).
///
/// Читается из СЫРОГО документа `orders/{id}` перед записью, а не из
/// показанного списка: статус мог смениться, а номер исследования и время
/// взятия материала копируются в результат ровно такими, какие лежат в
/// назначении (правила вправе сверить их с назначением).
class ResultOrderLink {
  const ResultOrderLink({
    required this.orderId,
    required this.status,
    required this.patientId,
    this.patientName,
    this.visitId,
    this.studyNo,
    this.studyYear,
    this.collectedAtRaw,
    this.collectedAt,
    this.analysisTypeId,
    this.analysisTypeName,
    this.serviceId,
    this.resultId,
  });

  final String orderId;
  final String status;
  final String patientId;
  final String? patientName;
  final String? visitId;
  final int? studyNo;
  final int? studyYear;

  /// `collected_at` как лежит в документе (Timestamp) — копируется в
  /// результат без преобразований.
  final Object? collectedAtRaw;
  final DateTime? collectedAt;
  final String? analysisTypeId;
  final String? analysisTypeName;
  final String? serviceId;
  final String? resultId;

  /// Из данных документа назначения [data] с id [id].
  ///
  /// [toDate] переводит значение времени документа в [DateTime] (Timestamp
  /// в приложении; в тестах — само [DateTime]).
  factory ResultOrderLink.fromOrderData(
    String id,
    Map<String, dynamic> data, {
    required DateTime? Function(Object? raw) toDate,
  }) {
    String? str(Object? v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    int? posInt(Object? v) =>
        v is num && v >= 1 && v == v.truncate() ? v.toInt() : null;

    final raw = data['collected_at'];
    return ResultOrderLink(
      orderId: id,
      status: str(data['status']) ?? 'ordered',
      patientId: str(data['patient_id']) ?? '',
      patientName: str(data['patient_name']),
      visitId: str(data['visit_id']),
      studyNo: posInt(data['study_no']),
      studyYear: posInt(data['study_year']),
      collectedAtRaw: raw,
      collectedAt: toDate(raw),
      analysisTypeId: str(data['analysis_type_id']),
      analysisTypeName: str(data['analysis_type_name']),
      serviceId: str(data['service_id']),
      resultId: str(data['result_id']),
    );
  }

  /// Поля, которые результат копирует из назначения (P3): `order_id`,
  /// `visit_id`, `study_no`, `study_year`, `collected_at`. Отсутствующее в
  /// назначении не пишется вовсе: «номер не присвоен» — это отсутствие
  /// ключа, а не ноль.
  Map<String, dynamic> resultFields() => <String, dynamic>{
    'order_id': orderId,
    if (visitId != null) 'visit_id': visitId,
    if (studyNo != null) 'study_no': studyNo,
    if (studyYear != null) 'study_year': studyYear,
    if (collectedAtRaw != null) 'collected_at': collectedAtRaw,
  };
}

/// Полный документ НОВОЙ записи анализа — то же, что всегда писал
/// `AnalysesRepository.create`, плюс [extra] (поля фазы 3).
///
/// Пустые необязательные поля не пишутся (как раньше): запись «Цадмир»
/// создаётся байт в байт прежней. [serverTime] — `FieldValue.
/// serverTimestamp()` в приложении, метка в тестах.
Map<String, dynamic> buildAnalysisCreateDoc({
  required String? clinicId,
  required String? uid,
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
  Map<String, dynamic> extra = const <String, dynamic>{},
  required Object serverTime,
}) {
  // Пустые показатели панели не пишем: «результат ожидается» — это
  // ОТСУТСТВИЕ значения, а не строка с пустыми полями.
  final filled = results.where((v) => v.hasValue).toList();
  return <String, dynamic>{
    // Мульти-клиничность: запись принадлежит клинике текущей сессии
    // (штампуется только при создании; на update не перезаписывается).
    'clinic_id': clinicId,
    if (patientId != null && patientId.isNotEmpty) 'patient_id': patientId,
    'full_name': fullName,
    // По нему запись без карты находит карту пациента при любом написании
    // (ё/е, регистр, лишние пробелы) — см. listForPatient.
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
    ...extra,
    'created_by': uid,
    'created_at': serverTime,
  };
}

/// Поля фазы 3 у СОЗДАВАЕМОГО результата лаборатории (P3).
///
/// * `status` — [kResultDraft] или [kResultDone]: созданием сразу
///   «проверено» или «утверждено» не получить.
/// * [order] — поля, скопированные из назначения ([ResultOrderLink.
///   resultFields]).
/// * при `done` — `performed_by` (вошедший), `performed_by_name` (ФИО из
///   профиля), `performed_at` (время сервера).
/// * непустой [labComment] — `lab_comment` с автором и временем.
/// * `voided: false` — рабочие списки лаборатории ищут `voided == false`
///   (`AnalysesRepository.listByStatus`). Без поля погашенные черновики и
///   «готово» (гашение статус не меняет) навсегда оставались самыми
///   давними в окне выборки: накопись их три сотни, «Результаты» и «На
///   утверждение» показывали бы «показаны не все» и ни одной живой записи.
///   У «Цадмир» ключа по-прежнему нет: её записи в эти списки не входят.
/// * `value_editors: [автор]` — кто вносил значения (ревью фазы 3, см.
///   [labResultEditFields]); правила принимают при создании только себя.
Map<String, dynamic> labResultCreateFields({
  required String status,
  required ResultSigner signer,
  ResultOrderLink? order,
  String? labComment,
  required Object serverTime,
}) {
  if (status != kResultDraft && status != kResultDone) {
    throw ArgumentError.value(status, 'status', 'создать можно draft/done');
  }
  final comment = labComment?.trim() ?? '';
  return <String, dynamic>{
    'status': status,
    'voided': false,
    'value_editors': <String>[signer.uid],
    ...?order?.resultFields(),
    if (status == kResultDone) ..._performed(signer, serverTime),
    if (comment.isNotEmpty) ..._comment(comment, signer, serverTime),
  };
}

/// Поля фазы 3 у ПРАВКИ результата `draft`/`done` (сверх значений).
///
/// * [markDone] у черновика — переход `draft → done`: `status` и
///   `performed_*`.
/// * правка ЗНАЧЕНИЙ у `done` — `performed_*` заново, на того, кто правит
///   (так и требуют правила: такая запись проходит, только если
///   исполнитель — вошедший и время — сервер). Правка одного комментария
///   исполнителя НЕ меняет (интеграция фазы 3): лаборант, дописавший
///   комментарий к цифрам заведующего, становился «Исполнителем», и
///   заведующий утверждал свои значения. Иначе «четыре глаза»
///   обходились бы так: лаборант А внёс, заведующий Б поправил цифры и сам
///   же утвердил — а в записи исполнителем остался бы А, и правило
///   `approved_by != performed_by` пропустило бы утверждение собственных
///   цифр. Правки без изменений экран не отправляет вовсе
///   ([labResultEditIsEmpty]) — иначе нажатие «Сохранить» переписало бы
///   исполнителя ни за что.
/// * [labComment] не равен сохранённому — `lab_comment` с автором и
///   временем. Стёртый комментарий — пустая строка, а не `null`: правила
///   принимают у подписанного текста только строку, а модель читает пустую
///   строку как «комментария нет».
/// * правка ЗНАЧЕНИЙ — и в черновике, и в «готово» — дописывает правящего в
///   `value_editors` ([editorAdded]: в приложении `FieldValue.arrayUnion
///   ([uid])` — ДОПИСАТЬ, а не переписать список: два рабочих места,
///   правящие один черновик, не вычёркивают друг друга). Ревью фазы 3:
///   черновик правился без подписи — заведующий вписывал цифры в черновик
///   лаборанта, лаборант без правки нажимал «Готово», и заведующий
///   утверждал свои же цифры. Правила (`labWorkOk`) правку значений без
///   себя в списке не принимают, а `fourEyesOk` отказывает каждому из
///   списка.
///
/// Проверенное и утверждённое не правится: [StateError].
Map<String, dynamic> labResultEditFields({
  required AnalysisRecord current,
  required bool markDone,
  required bool valuesChanged,
  required ResultSigner signer,
  String? labComment,
  required Object serverTime,
  required Object Function(String uid) editorAdded,
}) {
  final status = current.status;
  if (status != kResultDraft && status != kResultDone) {
    throw StateError(
      'Правка результата возможна только в статусе «Черновик» или «Готово» '
      '(сейчас: ${resultStatusLabel(current)}).',
    );
  }
  final becomesDone = status == kResultDraft && markDone;
  final comment = labComment?.trim();
  final commentChanged =
      comment != null && comment != (current.labComment ?? '');
  // Только значения: комментарий подписан своим автором (lab_comment_by),
  // и правка одного комментария исполнителя не меняет — так требуют и
  // правила (labWorkOk).
  final restamp = status == kResultDone && valuesChanged;
  return <String, dynamic>{
    if (becomesDone) 'status': kResultDone,
    if (becomesDone || restamp) ..._performed(signer, serverTime),
    if (valuesChanged) 'value_editors': editorAdded(signer.uid),
    if (commentChanged) ..._comment(comment, signer, serverTime),
  };
}

/// Правка ничего не меняет: значения не трогали, комментарий прежний и
/// черновик не становится «готово». Такую правку не отправляют — см.
/// [labResultEditFields].
bool labResultEditIsEmpty({
  required AnalysisRecord current,
  required bool markDone,
  required bool valuesChanged,
  String? labComment,
}) =>
    !valuesChanged &&
    !(current.status == kResultDraft && markDone) &&
    (labComment == null || labComment.trim() == (current.labComment ?? ''));

/// Поля шага проверки/утверждения [step] (P3).
///
/// * [ResultStep.verify]: `status: verified`, `verified_by/_name/_at`.
/// * [ResultStep.approve]: `status: approved`, `approved_by`,
///   `approved_by_name`, `approved_position`, `approved_at`.
/// * [ResultStep.verifyAndApprove]: обе подписи, `status: approved`.
///
/// Должность утверждающего — ключ `approved_position` (так его сверяют
/// правила с профилем: `sameText(approved_position, staff.position)`).
/// Пишется ВСЕГДА — строкой из профиля или `null`, если должность не
/// указана: бланк печатает «должность не указана», а не пустое место.
/// Заключение ([conclusion], только при утверждении) — с автором и
/// временем; пустое не пишется.
Map<String, dynamic> resultStepFields(
  ResultStep step, {
  required ResultSigner signer,
  String? conclusion,
  required Object serverTime,
}) {
  final verify = step != ResultStep.approve;
  final approve = step != ResultStep.verify;
  final text = conclusion?.trim() ?? '';
  return <String, dynamic>{
    'status': approve ? kResultApproved : kResultVerified,
    if (verify) ...<String, dynamic>{
      'verified_by': signer.uid,
      'verified_by_name': signer.name,
      'verified_at': serverTime,
    },
    if (approve) ...<String, dynamic>{
      'approved_by': signer.uid,
      'approved_by_name': signer.name,
      'approved_position': signer.position,
      'approved_at': serverTime,
      if (text.isNotEmpty) ...<String, dynamic>{
        'conclusion': text,
        'conclusion_by': signer.uid,
        'conclusion_at': serverTime,
      },
    },
  };
}

Map<String, dynamic> _performed(ResultSigner s, Object serverTime) =>
    <String, dynamic>{
      'performed_by': s.uid,
      'performed_by_name': s.name,
      'performed_at': serverTime,
    };

Map<String, dynamic> _comment(String text, ResultSigner s, Object t) =>
    <String, dynamic>{
      'lab_comment': text,
      'lab_comment_by': s.uid,
      'lab_comment_at': t,
    };

/// Отказ сохранить, проверить или утвердить результат — с готовым русским
/// текстом: `toString()` — сообщение как есть (как `OrderException`), без
/// «Bad state:», которое `friendlyError` показал бы у `StateError`.
class LabResultRefused implements Exception {
  const LabResultRefused(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Итог планирования шага утверждения: запись [update] или отказ
/// [refusal] словами. Отказ — ЗНАЧЕНИЕМ: обработчик транзакции на Flutter
/// web теряет текст брошенного исключения (фаза 2, `ApprovalTxOutcome`).
class ResultStepPlan {
  const ResultStepPlan.write(Map<String, dynamic> this.update) : refusal = null;
  const ResultStepPlan.refuse(String this.refusal) : update = null;

  final Map<String, dynamic>? update;
  final String? refusal;
}

/// Решает шаг [step] по СВЕЖЕМУ документу результата [data] (прочитан в
/// транзакции), профилю подписанта [staffData] и сохранённым «четырём
/// глазам» [storedFourEyes] (`clinic_settings.four_eyes`; нет документа или
/// поля — `null`, то есть включено).
///
/// [seenStatus] — статус, который человек видел, нажимая кнопку: если за
/// это время результат проверили или утвердили другие, повторная подпись
/// поверх чужой не ставится — отказ словами.
ResultStepPlan planResultStep({
  required ResultStep step,
  required String seenStatus,
  required String recordId,
  required Map<String, dynamic>? data,
  required String clinicId,
  required AuthUser? user,
  required Map<String, dynamic>? staffData,
  required bool? storedFourEyes,
  String? conclusion,
  required Object serverTime,
}) {
  if (data == null || data['clinic_id'] != clinicId) {
    return const ResultStepPlan.refuse(
      'Результат не найден — список устарел. Обновите его.',
    );
  }
  final AnalysisRecord r;
  try {
    r = AnalysisRecord.fromJson(<String, dynamic>{...data, 'id': recordId});
  } catch (_) {
    return const ResultStepPlan.refuse(
      'Запись результата повреждена и не читается — утверждать её нельзя. '
      'Сообщите администратору.',
    );
  }
  if (r.voided) {
    return const ResultStepPlan.refuse(
      'Результат погашен — проверять и утверждать нечего.',
    );
  }
  if (r.status != seenStatus) {
    return ResultStepPlan.refuse(
      'Пока вы смотрели, статус результата изменился: сейчас '
      '«${resultStatusLabel(r)}». Ничего не записано — обновите список.',
    );
  }
  final fourEyes = effectiveFourEyes(storedFourEyes);
  switch (step) {
    case ResultStep.verify:
      if (!canVerify(r, user)) {
        return ResultStepPlan.refuse(
          hasExplicitPermission(user, kAnalysesVerifyPermission)
              ? 'Проверяется только результат со статусом «Готово».'
              : 'Проверять результаты может только сотрудник с правом '
                    '«Проверка результатов анализов». Супер-админу оно не '
                    'даётся автоматически.',
        );
      }
    case ResultStep.approve:
    case ResultStep.verifyAndApprove:
      final expected = step == ResultStep.approve
          ? kResultVerified
          : kResultDone;
      if (r.status != expected) {
        return ResultStepPlan.refuse(
          step == ResultStep.approve
              ? 'Утверждается этим шагом только проверенный результат.'
              : '«Проверить и утвердить» — только для результата со '
                    'статусом «Готово».',
        );
      }
      final block = approvalBlock(r, user, fourEyes: fourEyes);
      if (block != null) return ResultStepPlan.refuse(block);
  }
  final signer = ResultSigner.fromStaff(user?.id ?? '', staffData);
  if (signer == null) return const ResultStepPlan.refuse(kSignerNoNameText);
  // Заключение после утверждения подписано утверждающим (правила:
  // conclusion_by — утверждающий). Заключение, внесённое до утверждения
  // другим держателем права, утверждающий подписывает этим же шагом, если
  // не написал своё: иначе правила отказали бы, а на бланке «Утвердил» был
  // бы один человек, а заключение — другого.
  String? text = step == ResultStep.verify ? null : conclusion?.trim();
  final kept = (r.conclusion ?? '').trim();
  if (step != ResultStep.verify &&
      (text == null || text.isEmpty) &&
      kept.isNotEmpty &&
      r.conclusionBy != signer.uid) {
    text = kept;
  }
  return ResultStepPlan.write(
    resultStepFields(
      step,
      signer: signer,
      conclusion: text,
      serverTime: serverTime,
    ),
  );
}

/// Шаг назначения вместе с результатом (P3): назначение уходит «в работу»,
/// когда по нему сохранён черновик, и «результат внесён», когда результат
/// стал «готово».
///
/// Маршрут назначения лаборатории (`labOrderStepOk` в правилах): «материал
/// взят» → «в работе» (черновик) и «материал взят»/«в работе» →
/// «результат внесён» — только вместе с результатом этого назначения
/// (`result_id`), который ПОСЛЕ пакета «готово». Поэтому «Готово» — один
/// пакет: результат и закрытие назначения.
///
/// Устаревший хранимый «оплачено» (`paid`, фаза 0) закрыть результатом
/// нельзя — только уйти «в работу». Пакет, в котором документ правится
/// дважды, правила видят как ОДИН переход из исходного состояния в
/// итоговое, поэтому для него — две записи: сначала [before] (в работу),
/// затем пакет результата с [withResult].
class OrderStepPlan {
  const OrderStepPlan({this.before, this.withResult}) : refusal = null;
  const OrderStepPlan.refuse(String this.refusal)
    : before = null,
      withResult = null;

  /// Правка назначения, которую надо записать ОТДЕЛЬНО и ДО пакета.
  final Map<String, dynamic>? before;

  /// Правка назначения в ТОМ ЖЕ пакете, что и результат.
  final Map<String, dynamic>? withResult;
  final String? refusal;
}

/// План шага назначения в статусе [orderStatus] для результата [resultId],
/// который сохраняется как готовый ([done]) или черновик.
///
/// Поля правки — те же, что пишет `OrdersRepository` (`status`,
/// `clinic_id`, `updated_by`, `updated_at`, у «результат внесён» —
/// `result_id`).
OrderStepPlan planOrderStep({
  required String orderStatus,
  required bool done,
  required String resultId,
  required String clinicId,
  required String? uid,
  required Object serverTime,
}) {
  Map<String, dynamic> move(String next, {bool withId = false}) =>
      <String, dynamic>{
        'status': next,
        if (withId) 'result_id': resultId,
        'clinic_id': clinicId,
        'updated_by': uid,
        'updated_at': serverTime,
      };
  switch (orderStatus) {
    case 'ordered':
      return const OrderStepPlan.refuse(kOrderNotCollectedText);
    case 'cancelled':
      return const OrderStepPlan.refuse(
        'Назначение отменено — результат по нему не вносится.',
      );
    case 'collected':
      return OrderStepPlan(
        withResult: done
            ? move('resulted', withId: true)
            : move('in_progress', withId: true),
      );
    // `paid` — устаревший хранимый статус (фаза 0): из него можно только
    // уйти «в работу».
    case 'paid':
      return done
          ? OrderStepPlan(
              before: move('in_progress'),
              withResult: move('resulted', withId: true),
            )
          : OrderStepPlan(withResult: move('in_progress', withId: true));
    case 'in_progress':
      return done
          ? OrderStepPlan(withResult: move('resulted', withId: true))
          : const OrderStepPlan();
    // Назначение уже закрыто прежним результатом, который погасили
    // (исправление в фазе 3): маршрут назначения выхода из «результат
    // внесён» не знает, оно остаётся как есть, а новый результат несёт
    // `order_id` сам.
    case 'resulted':
      return const OrderStepPlan();
    default:
      return OrderStepPlan.refuse(
        'Неизвестный статус назначения «$orderStatus» — результат не '
        'сохранён. Сообщите администратору.',
      );
  }
}

/// Материал по назначению не взят — номера исследования ещё нет.
const String kOrderNotCollectedText =
    'Материал по назначению ещё не взят: номер исследования присваивается '
    'при взятии. Сначала «Взятие материала».';

/// Что делать при открытии ввода по назначению: внести новый результат,
/// править существующий черновик/«готово» или отказать словами.
class LabEntryPlan {
  const LabEntryPlan.create({this.note}) : edit = null, refusal = null;
  const LabEntryPlan.edit(AnalysisRecord this.edit)
    : refusal = null,
      note = null;
  const LabEntryPlan.refuse(String this.refusal) : edit = null, note = null;

  final AnalysisRecord? edit;
  final String? refusal;

  /// Пояснение над бланком (например, «прежний результат погашен»).
  final String? note;

  bool get isCreate => edit == null && refusal == null;
}

/// План ввода по назначению в статусе [orderStatus], у которого уже есть
/// результаты [forOrder] (все, включая погашенные).
///
/// Действующий результат один на назначение: второй «готовый» по тому же
/// назначению значил бы два разных ответа одному пациенту. Поэтому при
/// действующем черновике/«готово» ввод ПРАВИТ его, при проверенном или
/// утверждённом — отказ: исправление утверждённого в фазе 3 — погасить с
/// причиной и внести заново (редакции — фаза 4).
LabEntryPlan planLabEntry({
  required String orderStatus,
  required List<AnalysisRecord> forOrder,
}) {
  if (orderStatus == 'ordered') {
    return const LabEntryPlan.refuse(kOrderNotCollectedText);
  }
  if (orderStatus == 'cancelled') {
    return const LabEntryPlan.refuse(
      'Назначение отменено — результат по нему не вносится.',
    );
  }
  final live = forOrder.where((r) => !r.voided).toList();
  if (live.length > 1) {
    return LabEntryPlan.refuse(
      'По назначению уже ${live.length} действующих результата — какой из '
      'них править, не угадать. Откройте их в «Анализах» и погасите '
      'ошибочный с причиной.',
    );
  }
  if (live.length == 1) {
    final r = live.single;
    if (r.status == kResultDraft || r.status == kResultDone) {
      return LabEntryPlan.edit(r);
    }
    if (r.status == null) {
      return const LabEntryPlan.refuse(
        'По назначению уже внесён результат без статуса (до «Лабораторного '
        'процесса») — он правится в «Анализах».',
      );
    }
    return LabEntryPlan.refuse(
      'Результат по назначению уже «${resultStatusLabel(r)}» — правка '
      'невозможна. Исправить его можно так: погасить с причиной в '
      '«Анализах» и внести заново.',
    );
  }
  final voidedBefore = forOrder.any((r) => r.voided);
  return LabEntryPlan.create(
    note: voidedBefore
        ? 'Прежний результат по назначению погашен — вносится новый. '
              'Погашенный остаётся в карте перечёркнутым.'
        : null,
  );
}
