/// Исправление утверждённого результата лаборатории НОВОЙ РЕДАКЦИЕЙ (фаза 4
/// «Ибн Сина», контракт Q1/Q2; docs/ibn_sina/PLAN.md §2.5) — чистые
/// функции: что пишется одним пакетом и когда исправлять нельзя.
///
/// ЗАЧЕМ. До фазы 4 утверждённый результат исправляли гашением и новой
/// записью: в карте было две несвязанные записи, по старой уже мог быть
/// выдан номерной бланк, и ни карта, ни реестр не говорили, что одна
/// исправляет другую и почему. Теперь исправление — новый документ
/// (`supersedes_id`, `revision = N + 1`, обязательная `correction_reason`),
/// который снова проходит «готово → проверено → утверждено» («четыре
/// глаза» и `value_editors` — как у любого результата). Старый тем же
/// пакетом получает `superseded_by_id` и остаётся видимым как «заменён
/// редакцией N», но выбывает из расчётов, графиков, выгрузки и печати
/// (`AnalysisRecord.outOfUse`). Ничего не утверждается само.
///
/// Пакет правила сверяют поимённо (`getAfter` нового документа из правки
/// старого, замок назначения `result_id`), поэтому ключи собираются здесь
/// и проверяются тестом (`test/lab4_revision_test.dart`), а репозиторий
/// только отправляет собранное.
library;

import '../../auth/domain/auth_user.dart';
import 'analysis_record.dart';
import 'analysis_value.dart';
import 'result_status.dart';
import 'result_writes.dart';

/// Причина исправления — не короче и не длиннее этого (после `trim()`), как
/// в правилах (контракт Q1: строка 5..500). Диалог причины (`askReason`)
/// не даёт подтвердить короче, а длиннее не даёт ввести: иначе требование
/// узнавали бы из отказа сервера «Недостаточно прав».
const int kCorrectionReasonMin = 5;
const int kCorrectionReasonMax = 500;

/// Почему причина не годится — словами; `null` — годится.
String? correctionReasonProblem(String reason) {
  final n = reason.trim().length;
  if (n < kCorrectionReasonMin) {
    return 'Причина исправления обязательна — не короче '
        '$kCorrectionReasonMin символов (сейчас $n).';
  }
  if (n > kCorrectionReasonMax) {
    return 'Причина исправления — не длиннее $kCorrectionReasonMax символов '
        '(сейчас $n).';
  }
  return null;
}

/// Значения новой редакции: строка одиночного, показатели панели, снимок
/// одиночного (как у создания результата лаборатории).
class RevisionValues {
  const RevisionValues({
    this.result,
    this.results = const <AnalysisValue>[],
    this.resultValue,
  });

  /// Значения исправляемого результата как есть — редакция, в которой
  /// бланк не трогали (исправляется, например, комментарий или
  /// заключение утверждающего).
  factory RevisionValues.copyOf(AnalysisRecord old) => RevisionValues(
    result: old.result,
    results: old.results,
    resultValue: old.resultValue,
  );

  final String? result;
  final List<AnalysisValue> results;
  final AnalysisValue? resultValue;

  bool get hasValue =>
      (result ?? '').trim().isNotEmpty ||
      results.any((v) => v.hasValue) ||
      (resultValue?.hasValue ?? false);
}

/// Редакция, которая НИЧЕГО не меняет — значения [values] и комментарий
/// [labComment] те же, что у исправляемого [old], — не заводится.
///
/// ЗАЧЕМ (интеграция фазы 4а). Редакция сразу заменяет утверждённый
/// результат: он выбывает из FIB-4, графиков и печати, а выданный по нему
/// бланк в реестре становится «заменённым» — до тех пор, пока копия не
/// пройдёт проверку и утверждение заново. Нажатое по ошибке «Готово» без
/// правки выводило бы годный результат из учёта ради его же копии.
bool revisionChangesNothing(
  AnalysisRecord old,
  RevisionValues values, {
  String? labComment,
}) =>
    (values.result ?? '').trim() == (old.result ?? '').trim() &&
    _sameValue(
      values.results.map((v) => v.toMap()).toList(),
      old.results.map((v) => v.toMap()).toList(),
    ) &&
    _sameValue(values.resultValue?.toMap(), old.resultValue?.toMap()) &&
    (labComment ?? '').trim() == (old.labComment ?? '').trim();

/// Глубокое равенство карт и списков значений (как их пишет `toMap`).
bool _sameValue(Object? a, Object? b) {
  if (a is Map && b is Map) {
    final keys = {...a.keys, ...b.keys};
    return keys.every((k) => _sameValue(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameValue(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Отказ, когда редакция ничего не меняет ([revisionChangesNothing]).
const String kRevisionUnchangedText =
    'Редакция не отличается от утверждённого результата: значения и '
    'комментарий те же. Исправьте значение (или комментарий) — или закройте '
    'окно: утверждённый результат останется действующим.';

/// Итог: три записи одного пакета или отказ словами. Отказ — ЗНАЧЕНИЕМ (как
/// `ResultStepPlan`): экран показывает его до записи.
class RevisionPlan {
  const RevisionPlan.write({
    required Map<String, dynamic> this.newResult,
    required Map<String, dynamic> this.oldUpdate,
    required Map<String, dynamic> this.orderUpdate,
  }) : refusal = null;
  const RevisionPlan.refuse(String this.refusal)
    : newResult = null,
      oldUpdate = null,
      orderUpdate = null;

  /// Документ новой редакции (`analyses/<newId>`, `set`).
  final Map<String, dynamic>? newResult;

  /// Правка исправляемого результата: ТОЛЬКО `superseded_by_id`,
  /// `superseded_at`, `superseded_by` (контракт Q1) — ни `updated_*`, ни
  /// чего-либо ещё: утверждённый неизменен, кроме пометки о замене.
  final Map<String, dynamic>? oldUpdate;

  /// Правка назначения: замок `result_id` переставляется на редакцию
  /// (контракт Q2), статус — прежний или по маршруту ([planOrderStep]).
  final Map<String, dynamic>? orderUpdate;

  final String? refusal;
}

/// Может ли [old] вообще исправляться новой редакцией — словами, почему
/// нет; `null` — может. Права и модуль здесь не спрашиваются (это
/// [canStartRevision]); только сама запись.
String? revisionBlock(AnalysisRecord old) {
  if (old.voided) {
    return 'Результат погашен — исправлять новой редакцией нечего. Внесите '
        'результат заново по назначению.';
  }
  if (old.isSuperseded) {
    return 'Результат уже заменён редакцией ${old.replacedByRevisionNo} — '
        'исправляется действующая редакция.';
  }
  if (!old.isApproved) {
    return old.statusTracked
        ? 'Новой редакцией исправляется только утверждённый результат. '
              'Черновик и «Готово» правятся на месте (сейчас: '
              '${resultStatusLabel(old)}).'
        : 'У записи статус не вёлся — она правится в «Анализах» прежним '
              'путём, редакций у неё нет.';
  }
  if (old.orderId == null) {
    return 'Результат внесён без назначения — новую редакцию не к чему '
        'привязать (номер исследования берётся из назначения). Сообщите '
        'заведующему лабораторией.';
  }
  return null;
}

/// Кто вносил значения редакции (`value_editors`, ревью фазы 4а): все, кто
/// вносил значения исправляемого [old] — его `value_editors`, исполнитель и
/// автор записи, — и начавший редакцию [uid].
///
/// ЗАЧЕМ. Редакция копирует значения исправляемого, а «четыре глаза»
/// смотрят только на свои подписи. С одним начавшим в списке заведующий,
/// внёсший цифры, утверждал их сам, если лаборант поправил в редакции один
/// комментарий. Правила сверяют ровно этот набор (`revisionOf`); нет
/// исполнителя или автора у записи — без добавки (как умолчание правил).
List<String> revisionValueEditors(AnalysisRecord old, String uid) => <String>{
  ...old.valueEditors,
  ?old.performedBy,
  ?old.createdBy,
  uid,
}.toList();

/// Собирает пакет «новая редакция + пометка старого + замок назначения»
/// (контракт Q1/Q2) или отказ словами.
///
/// * [old] — исправляемый результат, ПЕРЕЧИТАННЫЙ с сервера (утверждён, не
///   погашен, не заменён).
/// * [draftValues] — значения редакции (бланк ввода, заполненный значениями
///   старого и исправленный).
/// * [reason] — причина исправления ([correctionReasonProblem]).
/// * [user] — подписант: вошедший с ФИО из профиля. Он автор редакции и,
///   при [done], исполнитель; в `value_editors` — он и все, кто вносил
///   значения исправляемого ([revisionValueEditors]): утвердить редакцию
///   при «четырёх глазах» не сможет никто из них.
/// * [oldIssued] — по исправляемому выдан номерной бланк (маркер прочитан с
///   сервера): тогда он — выданный предшественник редакции
///   (`issued_ancestor_id`, [issuedAncestorAfter]), и её бланк выйдет
///   только «взамен» его.
/// * [order] — назначение, ПЕРЕЧИТАННОЕ сейчас; [forOrder] — все его
///   результаты (замок `result_id` и «один действующий»).
/// * [newId] — id документа редакции (`analyses.doc().id`): правка старого и
///   назначения ссылаются на него.
///
/// Документ редакции — тот же, что у создания результата лаборатории
/// (`buildAnalysisCreateDoc` + `labResultCreateFields`: статус
/// `draft`/`done`, `voided: false`, `value_editors`, поля назначения,
/// исполнитель), плюс `supersedes_id`, `revision`, `correction_reason`.
/// Личность записи — от старого: пациент, ФИО, год рождения, вид,
/// версия норм (бланк редакции оценивается теми же утверждёнными нормами,
/// что и исправляемый), дата исследования.
///
/// [requireChange] — отказать, если редакция ничего не меняет
/// ([revisionChangesNothing]). `false` — только у проверки при ОТКРЫТИИ
/// бланка редакции: значений ещё нет, и «ничего не меняет» там — не отказ.
RevisionPlan buildRevisionWrites(
  AnalysisRecord old,
  RevisionValues draftValues,
  String reason,
  ResultSigner user, {
  required String newId,
  required ResultOrderLink order,
  required List<AnalysisRecord> forOrder,
  required String clinicId,
  required bool done,
  required Object serverTime,
  required bool oldIssued,
  String? labComment,
  bool requireChange = true,
}) {
  final block = revisionBlock(old);
  if (block != null) return RevisionPlan.refuse(block);
  final reasonProblem = correctionReasonProblem(reason);
  if (reasonProblem != null) return RevisionPlan.refuse(reasonProblem);
  if (newId.isEmpty || newId == old.id) {
    return const RevisionPlan.refuse(
      'Не удалось завести документ редакции — ничего не записано.',
    );
  }
  if (done && !draftValues.hasValue) {
    return const RevisionPlan.refuse(
      'Нет ни одного значения — отметить «Готово» нечего.',
    );
  }
  if (requireChange &&
      revisionChangesNothing(old, draftValues, labComment: labComment)) {
    return const RevisionPlan.refuse(kRevisionUnchangedText);
  }
  // Личность редакции — личность исправляемого: правила сверяют назначение,
  // пациента, номер исследования и вид, и редакция «чужого» исследования
  // была бы уже не исправлением, а подменой.
  if (order.orderId != old.orderId) {
    return const RevisionPlan.refuse(
      'Назначение не совпадает с назначением исправляемого результата — '
      'ничего не записано. Обновите список.',
    );
  }
  if (order.patientId != (old.patientId ?? '')) {
    return const RevisionPlan.refuse(
      'Пациент назначения не совпадает с пациентом результата — редакция '
      'не заводится. Сообщите администратору.',
    );
  }
  if (order.studyNo != old.studyNo || order.studyYear != old.studyYear) {
    return const RevisionPlan.refuse(
      'Номер исследования назначения не совпадает с номером в результате — '
      'редакция не заводится. Сообщите администратору.',
    );
  }
  final orderType = order.analysisTypeId;
  if (orderType != null && orderType != old.analysisTypeId) {
    return const RevisionPlan.refuse(
      'Вид анализа назначения не совпадает с видом результата — редакция '
      'не заводится. Сообщите администратору.',
    );
  }
  if (order.status == 'ordered' || order.status == 'cancelled') {
    return RevisionPlan.refuse(
      order.status == 'cancelled'
          ? 'Назначение отменено — редакция по нему не заводится.'
          : kOrderNotCollectedText,
    );
  }
  // Один действующий результат на назначение: кроме исправляемого, других
  // быть не должно (иначе какой из них исправлять — не угадать).
  final others = forOrder.where((r) => r.id != old.id && !r.outOfUse).toList();
  if (others.isNotEmpty) {
    return RevisionPlan.refuse(
      'По назначению кроме исправляемого есть ещё действующий результат '
      '(«${resultStatusLabel(others.first)}») — редакция не заводится, '
      'пока он не погашен или не утверждён.',
    );
  }
  final lock = orderResultLockRefusal(
    orderResultId: order.resultId,
    forOrder: forOrder,
    supersedesId: old.id,
  );
  if (lock != null) return RevisionPlan.refuse(lock);

  final step = planOrderStep(
    orderStatus: order.status,
    done: done,
    resultId: newId,
    clinicId: clinicId,
    uid: user.uid,
    serverTime: serverTime,
    create: true,
  );
  if (step.refusal != null) return RevisionPlan.refuse(step.refusal!);
  // Устаревший «оплачено» требует отдельной записи до пакета; у
  // утверждённого результата его не бывает — не угадываем.
  final orderUpdate = step.withResult;
  if (step.before != null || orderUpdate == null) {
    return RevisionPlan.refuse(
      'Назначение в статусе «${order.status}» — редакция по нему не '
      'заводится. Обновите список; если повторится — сообщите '
      'администратору.',
    );
  }

  final newResult = buildAnalysisCreateDoc(
    clinicId: clinicId,
    uid: user.uid,
    patientId: old.patientId,
    fullName: old.fullName,
    birthYear: old.birthYear,
    phone: old.phone,
    analysisType: old.analysisType,
    result: draftValues.result,
    results: draftValues.results,
    orderId: order.orderId,
    date: old.date,
    analysisTypeId: old.analysisTypeId,
    trackTemplate: true,
    templateVersion: old.templateVersion,
    resultValue: draftValues.resultValue,
    extra: <String, dynamic>{
      ...labResultCreateFields(
        status: done ? kResultDone : kResultDraft,
        signer: user,
        order: order,
        labComment: labComment,
        serverTime: serverTime,
      ),
      'value_editors': revisionValueEditors(old, user.uid),
      'supersedes_id': old.id,
      'revision': old.revisionNo + 1,
      'correction_reason': reason.trim(),
      'issued_ancestor_id': ?issuedAncestorAfter(old, prevIssued: oldIssued),
    },
    serverTime: serverTime,
  );
  return RevisionPlan.write(
    newResult: newResult,
    oldUpdate: <String, dynamic>{
      'superseded_by_id': newId,
      'superseded_at': serverTime,
      'superseded_by': user.uid,
    },
    orderUpdate: orderUpdate,
  );
}

/// Можно ли [user]-у НАЧАТЬ редакцию [r] в клинике с «Лабораторным
/// процессом» ([labWorkflow]).
///
/// Исправление вносит лаборант заново — держатель `analyses.write`
/// (контракт Q1), и ему нужно `orders.write`: пакет переставляет замок
/// назначения. У «Цадмир» (модуль выключен) кнопки нет никогда: её записи
/// без статуса и правятся прежним путём. [foreign] — чужая клиника
/// владельца платформы: там только просмотр.
bool canStartRevision(
  AnalysisRecord r,
  AuthUser? user, {
  required bool labWorkflow,
  bool foreign = false,
}) =>
    labWorkflow &&
    !foreign &&
    user != null &&
    revisionBlock(r) == null &&
    user.can('analyses.write') &&
    user.can('orders.write');

/// «Редакция N — исправление: <причина>» — строка у редакции в списках,
/// карте и детальном листе. `null` — запись не редакция.
String? revisionLine(AnalysisRecord r) {
  if (!r.isRevision) return null;
  final why = r.correctionReason ?? 'причина не указана';
  return 'Редакция ${r.revisionNo} — исправление: $why';
}

/// Кто начал редакцию — для строки «Заменён редакцией N (дата, кто)».
///
/// ФИО в пометке замены не хранится (контракт Q1: только uid), а профиль
/// коллеги лаборант читать не может. Поэтому имя — из того, что известно
/// наверняка: сам вошедший ([meId]/[meName]) или исполнитель редакции,
/// если это тот же человек ([revision]). Иначе — словами, где искать, а не
/// чужое имя наугад.
String revisionWhoLabel(
  AnalysisRecord old, {
  AnalysisRecord? revision,
  String? meId,
  String? meName,
}) {
  final uid = old.supersededBy;
  if (uid == null) return 'кто — не записано';
  if (meId != null && uid == meId && (meName ?? '').trim().isNotEmpty) {
    return meName!.trim();
  }
  if (revision != null &&
      revision.performedBy == uid &&
      revision.performedByName != null) {
    return revision.performedByName!;
  }
  return 'сотрудник (имя — в журнале действий)';
}

/// «Заменён редакцией N · ДД.ММ.ГГГГ ЧЧ:ММ · кто» — строка у заменённого
/// результата. `null` — запись не заменена.
String? supersededLine(
  AnalysisRecord r, {
  AnalysisRecord? revision,
  String? meId,
  String? meName,
}) {
  if (!r.isSuperseded) return null;
  return [
    'Заменён редакцией ${r.replacedByRevisionNo}',
    labMomentLabel(r.supersededAt),
    revisionWhoLabel(r, revision: revision, meId: meId, meName: meName),
  ].join(' · ');
}

/// Цепочка редакций одного исследования из результатов назначения
/// [forOrder]: от первой к последней, по ссылкам `supersedes_id` /
/// `superseded_by_id`, начиная с [anchor].
///
/// Ссылка на документ, которого среди прочитанных нет, обрывает цепочку —
/// и это сказано ([RevisionChain.broken]), а не выдано за полную историю.
/// Защита от петли — по посещённым id.
class RevisionChain {
  const RevisionChain(this.items, {this.broken = false});

  final List<AnalysisRecord> items;

  /// Какая-то ссылка цепочки указывает на документ, которого нет среди
  /// прочитанных.
  final bool broken;
}

RevisionChain revisionChain(
  AnalysisRecord anchor,
  List<AnalysisRecord> forOrder,
) {
  final byId = <String, AnalysisRecord>{for (final r in forOrder) r.id: r};
  byId[anchor.id] = anchor;
  var broken = false;
  final seen = <String>{anchor.id};
  final back = <AnalysisRecord>[];
  var cur = anchor;
  while (cur.supersedesId != null) {
    final prev = byId[cur.supersedesId!];
    if (prev == null) {
      broken = true;
      break;
    }
    if (!seen.add(prev.id)) break;
    back.insert(0, prev);
    cur = prev;
  }
  final forward = <AnalysisRecord>[];
  cur = anchor;
  while (cur.supersededById != null) {
    final next = byId[cur.supersededById!];
    if (next == null) {
      broken = true;
      break;
    }
    if (!seen.add(next.id)) break;
    forward.add(next);
    cur = next;
  }
  return RevisionChain(<AnalysisRecord>[
    ...back,
    anchor,
    ...forward,
  ], broken: broken);
}

/// Строка цепочки редакций для детального листа: «Редакция 2 · Черновик ·
/// исправление: …» / «Редакция 1 · Утверждено · заменена 04.12.2026 10:15».
String revisionChainRow(AnalysisRecord r) => [
  'Редакция ${r.revisionNo}',
  if (r.voided) 'погашена' else resultStatusLabel(r),
  if (r.isRevision)
    'исправление: ${r.correctionReason ?? 'причина не указана'}',
  if (r.isSuperseded) 'заменена ${labMomentLabel(r.supersededAt)}',
].join(' · ');
