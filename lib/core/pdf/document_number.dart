import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../auth/clinic_scope.dart';
import '../utils/error_reporter.dart';

/// Сквозной номер печатного бланка.
///
/// Формат `ГГГГ-NNNNNN` («2026-000042»). Год в номере не украшение: счётчик
/// обнуляется каждый год, как в бумажных журналах, поэтому без года номера
/// повторялись бы.
///
/// Зачем номер вообще. Раньше бланк результата не имел ни номера, ни автора:
/// сослаться на конкретный выданный документ было нельзя, а проверить
/// подлинность — тем более. Номер даёт и то, и другое: он же уходит в QR.
///
/// Нумерация идёт тем же приёмом, что MRN и талоны, — транзакцией по документу
/// `counters/{clinic_id}__docs-{год}`. Правило доступа к счётчикам уже сверяет
/// префикс имени с клиникой сотрудника, поэтому чужую нумерацию не сломать.
Future<String?> nextDocumentNumber(
  FirebaseFirestore db, {
  DateTime? now,
}) async {
  final clinic = ClinicScope.current;
  if (clinic == null || clinic.isEmpty) return null;
  final year = (now ?? DateTime.now()).year;
  final ref = db.collection('counters').doc('${clinic}__docs-$year');

  try {
    final seq = await db.runTransaction<int>((tx) async {
      final snap = await tx.get(ref);
      final current = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      tx.set(ref, <String, dynamic>{'seq': next}, SetOptions(merge: true));
      return next;
    });
    return formatDocumentNumber(year, seq);
  } catch (e) {
    // Печать важнее нумерации: если счётчик недоступен (нет прав, нет сети),
    // бланк всё равно должен выйти — просто без номера и QR.
    await reportError(e, module: 'print', operation: 'document_number');
    return null;
  }
}

/// `2026-000042`.
String formatDocumentNumber(int year, int seq) =>
    '$year-${seq.toString().padLeft(6, '0')}';

/// Присваивает номер бланку И ЗАПИСЫВАЕТ ФАКТ ВЫДАЧИ.
///
/// ЗАЧЕМ ЗАПИСЬ. [nextDocumentNumber] только крутил счётчик и возвращал
/// строку: номер печатался на бланке и уходил в QR, но нигде не сохранялся.
/// То есть пациент предъявлял документ с «Бланк № 2026-000042», а сверить
/// его было НЕ С ЧЕМ — ровно то, ради чего нумерация и заводилась (сослаться
/// на конкретный выданный документ и проверить подлинность).
///
/// Что пишется: номер, вид документа, на какую запись выдан, ФИО и номер
/// карты, кто выдал и когда (серверным временем). Клинического содержания
/// здесь НЕТ — ни диагноза, ни результата: журнал выдачи нужен, чтобы
/// подтвердить «такой бланк мы выдавали», а не чтобы пересказать его.
///
/// Возвращает номер или `null`, если присвоить не удалось. Печать важнее
/// нумерации: бланк выйдет и без номера, но с явной отметкой «не присвоен»
/// (см. `pdf_signature.dart`).
Future<String?> issueDocumentNumber(
  FirebaseFirestore db, {
  required String kind,
  required String entity,
  required String entityId,
  String? patientName,
  String? mrn,
  DateTime? now,
}) async {
  final number = await nextDocumentNumber(db, now: now);
  if (number == null) return null;
  try {
    await db.collection('document_issues').add(<String, dynamic>{
      'clinic_id': ClinicScope.current,
      'number': number,
      'kind': kind,
      'entity': entity,
      'entity_id': entityId,
      'patient_name': ?_blank(patientName),
      'mrn': ?_blank(mrn),
      'issued_by': FirebaseAuth.instance.currentUser?.uid,
      'issued_at': FieldValue.serverTimestamp(),
    });
  } catch (e) {
    // Номер уже присвоен и напечатан — откатить его нельзя. Сообщаем о
    // пропущенной записи, но печать не срываем: бланк на руках пациента
    // важнее полноты журнала выдачи.
    await reportError(e, module: 'print', operation: 'document_issue');
  }
  return number;
}

String? _blank(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}

// ─────────────────────────────────────────────────────────────────────────────
// Бланки лаборатории: номер и запись о выдаче ОДНИМ пакетом
// (фаза 3 «Ибн Сина», docs/ibn_sina/PLAN.md §2.6, контракт P4)
// ─────────────────────────────────────────────────────────────────────────────
//
// ЗАЧЕМ ОТДЕЛЬНЫЙ ПУТЬ. [issueDocumentNumber] берёт номер отдельной
// транзакцией счётчика, а запись о выдаче пишет отдельным `add()` — и
// глотает её сбой: бланк с номером уходит пациенту, а в журнале выдачи его
// может не быть. Правило `document_issues` до фазы 3 принимало ЛЮБОЙ
// непустой номер, так что реестру нельзя было верить ни в одну сторону.
//
// В клинике с «Лабораторным процессом» номер и запись о выдаче рождаются в
// ОДНОЙ транзакции: шаг счётчика `counters/<клиника>__docs-<ГГГГ>` и
// документ `document_issues/<клиника>__docs-<ГГГГ>__<seq>` со снимком бланка
// (seq == счётчик после пакета — это сверяют правила). Не записалось —
// номерной бланк не печатается вовсе. Прежние функции выше не тронуты:
// ими каждый день печатает «Цадмир (основная)».

/// Вид записи о выдаче: первая выдача бланка с новым номером.
const String kLabIssueKind = 'issue';

/// Вид записи о выдаче: дубликат уже выданного бланка — ТОТ ЖЕ номер,
/// счётчик не шагает.
const String kLabReprintKind = 'reprint';

/// Id счётчика бланков клиники за год — тот же документ, что у
/// [nextDocumentNumber]: нумерация бланков у клиники одна.
String labDocsCounterId(String clinicId, int year) => '${clinicId}__docs-$year';

/// Id записи о выдаче лабораторного бланка: `<клиника>__docs-<ГГГГ>__<seq>`.
///
/// Детерминированный, а не `add()`: второй документ с тем же номером —
/// уже ПРАВКА, а правка `document_issues` закрыта правилами. Повтор номера
/// невозможен по устройству, а не по внимательности.
String labIssueDocId(String clinicId, int year, int seq) =>
    '${labDocsCounterId(clinicId, year)}__$seq';

/// Id записи о дубликате: `<id выдачи>__dup<k>`, k = 1, 2, …
String labReprintDocId(String issueId, int k) => '${issueId}__dup$k';

/// Ключи записи о выдаче — ровно их пишет [buildLabIssueWrites]; правила
/// ветки `lab_workflow` у `document_issues` закрывают прочие.
const List<String> kLabIssueDocKeys = <String>[
  'clinic_id',
  'number',
  'seq',
  'year',
  'kind',
  'analysis_id',
  'patient_id',
  'revision',
  'format',
  'layout_version',
  'snapshot',
  'issued_by',
  'issued_by_name',
  'issued_at',
];

/// Ключи записи о дубликате — ровно их пишет [buildLabReprintDoc].
///
/// Снимка в дубликате НЕТ: печатается снимок исходной выдачи
/// ([kLabIssueKind]), на которую ссылается `ref_issue_id`. Копия снимка
/// удвоила бы размер реестра и дала бы второй «источник правды» того же
/// бланка.
const List<String> kLabReprintDocKeys = <String>[
  'clinic_id',
  'number',
  'kind',
  'ref_issue_id',
  'analysis_id',
  'patient_id',
  'format',
  'layout_version',
  'issued_by',
  'issued_by_name',
  'issued_at',
];

/// Что пишет пакет выдачи лабораторного бланка.
class LabIssueWrites {
  const LabIssueWrites({
    required this.counterId,
    required this.counterDoc,
    required this.issueId,
    required this.issueDoc,
    required this.year,
    required this.seq,
    required this.number,
  });

  /// `counters/<counterId>` ← [counterDoc] (`{seq}`).
  final String counterId;
  final Map<String, dynamic> counterDoc;

  /// `document_issues/<issueId>` ← [issueDoc].
  final String issueId;
  final Map<String, dynamic> issueDoc;

  final int year;
  final int seq;

  /// [formatDocumentNumber] — тот же формат, что у прежних бланков.
  final String number;
}

/// Записи пакета выдачи: счётчик [counterSeq] (`null` — счётчика за год ещё
/// нет) шагает на единицу, и тем же пакетом создаётся запись о выдаче с
/// этим номером.
///
/// [issuedByName] — ФИО из ПРОФИЛЯ, прочитанного в той же транзакции (как
/// `approved_by_name` версии норм): имя из входа устаревает, если
/// администратор переименовал сотрудника.
LabIssueWrites buildLabIssueWrites({
  required String clinicId,
  required int year,
  required int? counterSeq,
  required String analysisId,
  required String patientId,
  required Map<String, dynamic> snapshot,
  required int layoutVersion,
  required String issuedBy,
  required String issuedByName,
  required Object serverTime,
}) {
  final seq = (counterSeq ?? 0) + 1;
  final number = formatDocumentNumber(year, seq);
  return LabIssueWrites(
    counterId: labDocsCounterId(clinicId, year),
    counterDoc: <String, dynamic>{'seq': seq},
    issueId: labIssueDocId(clinicId, year, seq),
    issueDoc: <String, dynamic>{
      'clinic_id': clinicId,
      'number': number,
      'seq': seq,
      'year': year,
      'kind': kLabIssueKind,
      'analysis_id': analysisId,
      'patient_id': patientId,
      // Редакции результата — фаза 4; до неё у выдачи одна редакция.
      'revision': 1,
      'format': 'pdf',
      'layout_version': layoutVersion,
      'snapshot': snapshot,
      'issued_by': issuedBy,
      'issued_by_name': issuedByName.trim(),
      'issued_at': serverTime,
    },
    year: year,
    seq: seq,
    number: number,
  );
}

/// Номер следующего дубликата выдачи [issueId] по id уже записанных
/// дубликатов [existingIds] (чужие id пропускаются): наибольший k + 1.
///
/// Наибольший, а не «сколько их»: если дубликат 2 когда-то не записался,
/// а 3 записался, «количество + 1» дало бы 3 — и запись отклонилась бы как
/// правка существующего документа.
int nextLabReprintIndex(String issueId, Iterable<String> existingIds) {
  final re = RegExp('^${RegExp.escape(issueId)}__dup([0-9]+)\$');
  var maxK = 0;
  for (final id in existingIds) {
    final m = re.firstMatch(id);
    final k = m == null ? null : int.tryParse(m.group(1)!);
    if (k != null && k > maxK) maxK = k;
  }
  return maxK + 1;
}

/// Запись о дубликате выдачи [issueId] ([issue] — её документ): тот же
/// номер, вид [kLabReprintKind], ссылка на исходную выдачу; счётчик не
/// шагает. [layoutVersion] — вёрстка, которой напечатан ЭТОТ дубликат: из
/// снимка воспроизводится содержание, а вид листа мог с выдачи измениться.
Map<String, dynamic> buildLabReprintDoc({
  required String issueId,
  required Map<String, dynamic> issue,
  required int layoutVersion,
  required String issuedBy,
  required String issuedByName,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': issue['clinic_id'],
  'number': issue['number'],
  'kind': kLabReprintKind,
  'ref_issue_id': issueId,
  'analysis_id': issue['analysis_id'],
  'patient_id': issue['patient_id'],
  'format': 'pdf',
  'layout_version': layoutVersion,
  'issued_by': issuedBy,
  'issued_by_name': issuedByName.trim(),
  'issued_at': serverTime,
};

/// Решение шага транзакции выдачи по прочитанному В НЕЙ результату
/// анализа и профилю выдающего: отказ словами или данные записи.
class LabIssuePlan {
  const LabIssuePlan.refused(String this.refusal)
    : patientId = null,
      snapshot = null,
      issuedByName = null;

  const LabIssuePlan.ready({
    required String this.patientId,
    required Map<String, dynamic> this.snapshot,
    required String this.issuedByName,
  }) : refusal = null;

  final String? refusal;
  final String? patientId;
  final Map<String, dynamic>? snapshot;
  final String? issuedByName;
}

/// Итог транзакции выдачи: либо записи, либо отказ словами.
///
/// ЗНАЧЕНИЕМ, а не исключением из обработчика: на Flutter web исключение
/// изнутри `runTransaction` приходит из JS-обёртки нетипизированным, и
/// человек видел бы «проверьте соединение» вместо причины (тот же довод,
/// что у `ApprovalTxOutcome`).
class LabIssueOutcome {
  const LabIssueOutcome.refused(String this.refusal) : writes = null;
  const LabIssueOutcome.issued(LabIssueWrites this.writes) : refusal = null;

  final String? refusal;
  final LabIssueWrites? writes;
}

/// Выдаёт номер лабораторному бланку: ОДНОЙ транзакцией шаг счётчика
/// `counters/<клиника>__docs-<год>` и запись о выдаче со снимком.
///
/// В транзакции читаются счётчик, результат анализа `analyses/<analysisId>`
/// и свой профиль `staff/<uid>`; [plan] по ним решает, выдавать ли (статус
/// «утверждено», не погашен, есть версия норм) и строит снимок. Транзакции
/// нужен сервер: офлайн она отказывает сразу, и «выдано» значит «записано на
/// сервере», а не «лежит в очереди кэша».
///
/// Ошибки связи и отказ правил — исключением (их показывают
/// `friendlyError`); отказ по существу — [LabIssueOutcome.refused].
Future<LabIssueOutcome> issueLabDocumentNumber(
  FirebaseFirestore db, {
  required String clinicId,
  required int year,
  required String uid,
  required String analysisId,
  required int layoutVersion,
  required LabIssuePlan Function(
    Map<String, dynamic>? analysis,
    Map<String, dynamic>? staff,
  )
  plan,
}) {
  final counterRef = db
      .collection('counters')
      .doc(labDocsCounterId(clinicId, year));
  final analysisRef = db.collection('analyses').doc(analysisId);
  final staffRef = db.collection('staff').doc(uid);
  return db.runTransaction<LabIssueOutcome>((tx) async {
    final counter = await tx.get(counterRef);
    final analysis = await tx.get(analysisRef);
    final staff = await tx.get(staffRef);
    final step = plan(
      analysis.exists ? analysis.data() : null,
      staff.exists ? staff.data() : null,
    );
    if (step.refusal != null) return LabIssueOutcome.refused(step.refusal!);
    final w = buildLabIssueWrites(
      clinicId: clinicId,
      year: year,
      counterSeq: (counter.data()?['seq'] as num?)?.toInt(),
      analysisId: analysisId,
      patientId: step.patientId!,
      snapshot: step.snapshot!,
      layoutVersion: layoutVersion,
      issuedBy: uid,
      issuedByName: step.issuedByName!,
      serverTime: FieldValue.serverTimestamp(),
    );
    tx.set(counterRef, w.counterDoc, SetOptions(merge: true));
    tx.set(db.collection('document_issues').doc(w.issueId), w.issueDoc);
    return LabIssueOutcome.issued(w);
  });
}
