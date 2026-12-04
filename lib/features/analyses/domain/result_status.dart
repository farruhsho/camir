/// Статус результата анализа, права на переходы и «четыре глаза» — чистая
/// логика (фаза 3 «Ибн Сина», контракт P3, docs/ibn_sina/PLAN.md §2.5).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ ЭКРАНА. Кто может проверить и утвердить медицинский
/// результат — это граница, которую держат правила Firestore; клиент лишь
/// не показывает кнопку, которую правила отклонят, и говорит словами,
/// почему её нет. Ошибка здесь — кнопка «Утвердить» у супер-админа без
/// явного права (правила откажут — человек увидит «Недостаточно прав») или,
/// хуже, отсутствие объяснения, почему заведующий не может утвердить свой же
/// результат. Поэтому решение — чистые функции под тестом, экран только
/// спрашивает их.
///
/// Маршрут (только клиника с «Лабораторным процессом»):
///
/// ```
/// (создание) → draft ─→ done ─→ verified ─→ approved
///            └────────→ done ─────────────→ approved   («Проверить и утвердить»)
/// ```
///
/// Значения и связь с шаблоном правятся только в `draft`/`done`; `approved`
/// неизменен, кроме гашения с причиной и пометки о замене новой редакцией
/// (фаза 4, `lab_revision.dart`). Ничего не утверждается само.
library;

import '../../../core/auth/clinic_types.dart' show kClinicUtcOffset;
import '../../../core/auth/role_catalog.dart';
import '../../auth/domain/auth_user.dart';
import '../../orders/domain/study_number.dart' show formatStudyNo;
import 'analysis_record.dart';

/// Нет номера исследования (материал взят до «Лабораторного процесса» или
/// результат внесён без назначения) — словами, а не «№ 0» и не пусто.
const String kStudyNoMissingText = 'номер исследования не присвоен';

/// Номер исследования для экрана: `IBS-26-000123` ([formatStudyNo]: без
/// короткого кода клиники — «ЛАБ», id клиники не печатается) или
/// [kStudyNoMissingText].
String studyNoLabel(String? shortCode, {int? year, int? seq}) =>
    year != null && seq != null
    ? formatStudyNo(shortCode, year, seq)
    : kStudyNoMissingText;

/// Момент процесса исследования (взят материал, выполнено, утверждено) —
/// `ДД.ММ.ГГГГ ЧЧ:ММ` ПО БИШКЕКУ, а не по поясу устройства: время на
/// бланке и в рабочем списке одно для всех рабочих мест. `null` — «не
/// отмечено» словами, а не пустое место.
String labMomentLabel(DateTime? d) {
  if (d == null) return 'не отмечено';
  final b = d.toUtc().add(kClinicUtcOffset);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(b.day)}.${two(b.month)}.${b.year} ${two(b.hour)}:'
      '${two(b.minute)}';
}

const String kResultDraft = 'draft';
const String kResultDone = 'done';
const String kResultVerified = 'verified';
const String kResultApproved = 'approved';

/// Подписи статусов для экрана: что с результатом и чего он ждёт.
const Map<String, String> kResultStatusLabels = <String, String>{
  kResultDraft: 'Черновик',
  kResultDone: 'Готово — ждёт проверки',
  kResultVerified: 'Проверено — ждёт утверждения',
  kResultApproved: 'Утверждено',
};

/// Запись без статуса (старая запись лаборатории или клиника без
/// «Лабораторного процесса»). Не «утверждено»: подписи «Утвердил» у неё нет.
const String kResultStatusNotTracked = 'статус не вёлся';

/// Подпись статуса записи [r] — для клиники с «Лабораторным процессом».
///
/// У «Цадмир» статусов нет, и подпись там не показывается вовсе: экран
/// живой клиники не меняется (её записи не «статус не вёлся» — у неё
/// статусов просто не бывает).
String resultStatusLabel(AnalysisRecord r) =>
    kResultStatusLabels[r.status] ?? kResultStatusNotTracked;

/// Статус в строке истории карты пациента (сценарий 12 «повторное открытие
/// истории»): врач, открывший карту, видит, утверждён ли результат, а не
/// только цифры. `null` — не показывать: «Цадмир» (статусов нет — экран
/// живой клиники прежний) и погашенная запись (у неё своя строка причины).
/// Заменённая редакцией (фаза 4) — «Заменён редакцией N»: утверждённой она
/// была, но читать её как действующую нельзя.
///
/// Раньше карта показывала черновик лаборатории так же, как утверждённый
/// результат (интеграция фазы 3).
String? patientCardStatusLine(AnalysisRecord r, {required bool labWorkflow}) {
  if (r.voided) return null;
  if (r.isSuperseded) return 'Заменён редакцией ${r.replacedByRevisionNo}';
  if (!r.statusTracked) return labWorkflow ? kResultStatusNotTracked : null;
  if (r.isApproved) return kResultStatusLabels[kResultApproved];
  return '${resultStatusLabel(r)}, не утверждено';
}

/// «Четыре глаза» клиники С «Лабораторным процессом»: сохранённое значение
/// `clinic_settings.four_eyes`, а без него — ВКЛЮЧЕНО (решение владельца 2:
/// у лаборатории по умолчанию утверждает не тот, кто вносил). Документа
/// настроек нет или он ещё не загрузился — тоже включено: строже, чем
/// правила, ошибиться можно (кнопки не будет, правила бы пропустили), мягче
/// — нельзя (кнопка есть, а «утвердил сам себя» станет фактом).
///
/// У клиники без модуля статусов нет — и вопроса нет; функцию спрашивают
/// только в клинике с модулем.
bool effectiveFourEyes(bool? stored) => stored ?? true;

/// Что нужно, чтобы правка была возможна: статус, при котором правила
/// пускают обычную правку записи.
///
/// `null` («статус не вёлся») — прежний путь записи без статуса: у «Цадмир»
/// это все записи, правка как раньше.
const Set<String?> kEditableResultStatuses = <String?>{
  null,
  kResultDraft,
  kResultDone,
};

/// Решает ли клиент действия с записью [r] ПРАВАМИ РОЛИ.
///
/// Да — в клинике с «Лабораторным процессом» ([labWorkflow]) и у записи
/// процесса (со статусом) в любой клинике. Нет — у записи без статуса в
/// клинике без модуля («Цадмир»): там кнопки видит каждый, кто открыл
/// экран, как до фазы 3, а решают правила.
///
/// ЗАЧЕМ (ревью фазы 3). Права клиента — из РОЛИ
/// (`AuthUser.permissions` = `permissionsForRole`), а правила читают
/// СОХРАНЁННЫЕ `staff.permissions`. Врач «Цадмир», которому супер-админ
/// галочкой выдал «Анализы: ввод результатов», правилами пропускается, но
/// после выкатки фазы 3 потерял бы форму и «Изменить» / «Погасить» /
/// «Привязать к карте» — живая клиника не должна была измениться. Права из
/// профиля — фаза 5.
bool actionsByRole(AnalysisRecord r, {required bool labWorkflow}) =>
    labWorkflow || r.statusTracked;

/// Можно ли [user] править значения и данные записи [r] (и привязать её к
/// карте).
///
/// Правила: `analyses.write` (супер-админ — флагом), запись не погашена;
/// в клинике с «Лабораторным процессом» — только в `draft`/`done`:
/// проверенное и утверждённое неизменно (исправление — гашение с причиной
/// и новая запись). Право спрашивается только там, где действия решаются
/// ролью ([actionsByRole]); у записи «Цадмир» решают правила, как раньше.
bool canEdit(AnalysisRecord r, AuthUser? user, {required bool labWorkflow}) =>
    user != null &&
    // Погашенная и заменённая редакцией заморожены целиком.
    !r.outOfUse &&
    kEditableResultStatuses.contains(r.status) &&
    (!actionsByRole(r, labWorkflow: labWorkflow) || user.can('analyses.write'));

/// Можно ли привязать запись [r] к карте пациента.
///
/// Только запись БЕЗ статуса (прежняя форма — «Цадмир» и записи до модуля):
/// у результата лаборатории пациент закреплён правилами (закрытый список
/// правки `labWorkKeys`) — он приходит из назначения и на результате не
/// меняется.
bool canLinkToCard(
  AnalysisRecord r,
  AuthUser? user, {
  required bool labWorkflow,
}) => r.status == null && canEdit(r, user, labWorkflow: labWorkflow);

/// Можно ли погасить запись [r] (ещё не погашена) — ПРАВАМИ.
///
/// * Утверждённую — только ЯВНЫМ правом `analyses.approve`: гасить
///   утверждённый результат — решение ответственного, а не любого, кто
///   вносит значения (так и в правилах). И только пока по нему не выдан
///   бланк: выданный не гасит никто (решение владельца 04.12.2026, D1) —
///   это решает не роль, а сервер, поэтому у утверждённого вызывающий
///   обязан спросить ещё и [issuedVoidBlock] (выдача — с сервера).
/// * Остальные — `analyses.write`, как всегда; у записи «Цадмир» решают
///   правила ([actionsByRole]).
bool canVoid(AnalysisRecord r, AuthUser? user, {required bool labWorkflow}) {
  // Заменённую редакцией не гасят: из учёта она уже выбыла, а гашение
  // сделало бы выданный по ней бланк в реестре «недействительным» вместо
  // «заменён» — история исправления потерялась бы (фаза 4).
  if (user == null || r.outOfUse) return false;
  // Редакция (фаза 4) — в любом статусе, как утверждённый: её заменённый
  // результат заморожен навсегда, и гашение редакции выводит его из учёта
  // бесповоротно. Так и в правилах (интеграция фазы 4а): лаборант без
  // analyses.approve гасил черновик редакции и тем самым — утверждённый
  // результат, который гасить ему нельзя.
  if (r.isApproved || r.isRevision) {
    return hasExplicitPermission(user, kAnalysesApprovePermission);
  }
  return !actionsByRole(r, labWorkflow: labWorkflow) ||
      user.can('analyses.write');
}

// ── Гашение выданного (решение владельца 04.12.2026, D1) ───────────────────
//
// ЗАЧЕМ. До решения заведующий гасил утверждённый результат с причиной и
// тогда, когда бланк по нему уже был у пациента: реестр называл этот бланк
// «Недействителен», результат, внесённый заново, выходил вторым номером, и
// исправление выглядело как отмена. Теперь выданный исправляют только
// новой редакцией (бланк «взамен №», старый — «Заменён»); правила
// отказывают в гашении по маркеру выдачи (`lab_issue_markers/<id>`).
// Клиент не предлагает «Погасить», пока не узнал С СЕРВЕРА, что бланк не
// выдавался: по кэшу «не выдан» привело бы к отказу «Недостаточно прав»
// без объяснения. Не прочитал — гашения нет, и это сказано словами
// (отсутствие данных — не «не выдан»).

/// Что известно о выдаче номерного бланка по результату — для решения
/// «гасить или исправлять редакцией» ([issuedVoidBlock]).
class IssuedBlankFact {
  const IssuedBlankFact.notIssued()
    : issued = false,
      number = null,
      markerless = false;
  const IssuedBlankFact.issued({this.number, this.markerless = false})
    : issued = true;

  /// Номерной бланк по результату выдан пациенту.
  final bool issued;

  /// Номер выданного бланка; `null` — бланк выдан, но номер не прочитан
  /// (документ маркера повреждён) — словами, а не пусто.
  final String? number;

  /// Выдан до маркеров выдачи (фаза 3): правила такое гашение не
  /// останавливают (маркера нет), отказывает клиент; бланк редакции выйдет
  /// новым номером без пометки «взамен» (PHASE4A.md §7, §11).
  final bool markerless;
}

/// Нужно ли перед гашением [r] узнать с сервера, выдан ли по нему бланк.
/// Только у утверждённого: номерной бланк выдаётся только по утверждённому
/// (`labBlankDraftReason`), и маркер выдачи бывает только у него. Черновик
/// редакции и записи «Цадмир» (статуса нет) — гасятся как раньше.
bool voidNeedsIssueCheck(AnalysisRecord r) => r.isApproved && !r.outOfUse;

/// Почему [r] нельзя погасить из-за выдачи бланка — словами; `null` —
/// выдача гашению не мешает (бланк не выдавался или проверка не нужна).
///
/// [fact] — прочитанное с сервера; `null` — не прочитано ([readError] —
/// почему): тогда гашения нет, потому что «не выдан» не доказано.
String? issuedVoidBlock(
  AnalysisRecord r,
  IssuedBlankFact? fact, {
  String? readError,
}) {
  if (!voidNeedsIssueCheck(r)) return null;
  if (fact == null) return issueUnknownVoidText(readError);
  if (!fact.issued) return null;
  return issuedVoidText(fact);
}

/// Отказ в гашении выданного результата — что делать вместо него.
String issuedVoidText(IssuedBlankFact f) {
  final n = f.number;
  final blank = n == null ? 'номерной бланк (номер не прочитан)' : 'бланк № $n';
  final after = f.markerless
      // Выдача фазы 3 без маркера: «взамен» правила требуют только по
      // маркеру — бланк редакции выйдет новым номером без этой пометки.
      ? ' Этот бланк выдан до того, как выдачи стали отмечаться в базе, '
            'поэтому бланк исправленной редакции выйдет новым номером без '
            'пометки «взамен»; в реестре $blank станет «Заменён».'
      : ' Пациент получит бланк «взамен ${n == null ? 'прежнего' : '№ $n'}», '
            'а выданный останется в реестре как заменённый.';
  return 'Погасить нельзя: по этому результату пациенту выдан $blank. '
      'Ошибку в выданном результате исправляют новой редакцией — '
      '«Исправить (новая редакция)»: исправленный результат снова проходит '
      'проверку и утверждение.$after';
}

/// Выдачу проверить не удалось — гашения нет, и почему.
String issueUnknownVoidText(String? readError) =>
    'Не удалось проверить, выдан ли по результату бланк пациенту'
    '${readError == null || readError.trim().isEmpty ? '' : ' ($readError)'}'
    ' — погасить сейчас нельзя: выданный результат не гасят, его исправляют '
    'новой редакцией. Проверьте связь и откройте запись снова.';

/// Можно ли [user] ПРОВЕРИТЬ результат [r] (`done → verified`).
///
/// Только ЯВНЫМ правом `analyses.verify` ([hasExplicitPermission]): ни
/// флаг супер-админа, ни владелец платформы его не дают. «Четыре глаза»
/// по контракту P3 ограничивают УТВЕРЖДЕНИЕ, не проверку; [fourEyes] здесь
/// не участвует.
bool canVerify(AnalysisRecord r, AuthUser? user, {bool fourEyes = true}) =>
    hasExplicitPermission(user, kAnalysesVerifyPermission) &&
    !r.outOfUse &&
    r.status == kResultDone;

/// Можно ли [user] УТВЕРДИТЬ результат [r]: из `verified` — правом
/// `analyses.approve`; из `done` одним шагом «Проверить и утвердить» — ещё
/// и `analyses.verify`. Оба — только явные.
///
/// [fourEyes] (см. [effectiveFourEyes]) — утверждает не тот, кто внёс:
/// `approved_by` не исполнитель и не автор записи ([isOwnResult]). Кто внёс,
/// не записано (старый документ) — решают правила; клиент кнопку не прячет.
bool canApprove(AnalysisRecord r, AuthUser? user, {required bool fourEyes}) =>
    approvalBlock(r, user, fourEyes: fourEyes) == null;

/// Почему [user] НЕ может утвердить [r] — словами; `null` — может.
///
/// Экран показывает причину, когда кнопки нет у того, кто ждал её увидеть
/// (держатель права утверждения): иначе заведующий, открывший свой же
/// результат, не понял бы, куда делась кнопка.
String? approvalBlock(
  AnalysisRecord r,
  AuthUser? user, {
  required bool fourEyes,
}) {
  if (!hasExplicitPermission(user, kAnalysesApprovePermission)) {
    return kNoApproveRightText;
  }
  if (r.voided) return 'Запись погашена — утверждать нечего.';
  if (r.isSuperseded) {
    return 'Результат заменён редакцией ${r.replacedByRevisionNo} — '
        'утверждается действующая редакция.';
  }
  final needsVerify = r.status == kResultDone;
  if (r.status != kResultVerified && !needsVerify) {
    return r.isApproved
        ? 'Результат уже утверждён.'
        : 'Утверждается только результат со статусом «Готово» или '
              '«Проверено» (сейчас: ${resultStatusLabel(r)}).';
  }
  if (needsVerify && !hasExplicitPermission(user, kAnalysesVerifyPermission)) {
    return 'Результат ещё не проверен, а права «Проверка результатов '
        'анализов» у вас нет — сначала его проверяет держатель этого права.';
  }
  if (fourEyes && isOwnResult(r, user)) return kFourEyesOwnResultText;
  return null;
}

/// [user] вносил результат [r]: его исполнитель (`performed_by`), тот, кто
/// завёл запись (`created_by`), или любой, кто вносил значения
/// (`value_editors`) — как сверяют правила (`fourEyesOk`).
///
/// Автор записи — с интеграции фазы 3: правка одного комментария за
/// «готово» переподписывала исполнителя, и заведующий, внёсший цифры сам,
/// после такой правки лаборанта утверждал бы свои значения. Редакторы
/// значений — с ревью фазы 3: черновик правился без подписи, и цифры,
/// вписанные заведующим в черновик лаборанта, он же и утверждал.
bool isOwnResult(AnalysisRecord r, AuthUser? user) =>
    user != null &&
    ((r.performedBy != null && r.performedBy == user.id) ||
        (r.createdBy != null && r.createdBy == user.id) ||
        r.valueEditors.contains(user.id));

/// Нет явного права утверждения.
const String kNoApproveRightText =
    'Утверждать результаты может только сотрудник с правом «Утверждение '
    'результатов анализов». Супер-админу оно не даётся автоматически.';

/// «Четыре глаза»: утверждающий — исполнитель.
const String kFourEyesOwnResultText =
    'Утверждает не тот, кто вносил — включено в настройках клиники '
    '(«Двойная проверка результатов»). Этот результат внесли вы: утвердить '
    'его должен другой сотрудник с правом утверждения.';

/// Шаг проверки/утверждения.
enum ResultStep {
  /// `done → verified`.
  verify,

  /// `verified → approved`.
  approve,

  /// `done → approved` одним шагом: пишутся обе подписи.
  verifyAndApprove,
}

/// Какой шаг утверждения доступен [user] для [r] (`null` — никакой):
/// `verified` → [ResultStep.approve], `done` → [ResultStep.verifyAndApprove].
ResultStep? approvalStepFor(
  AnalysisRecord r,
  AuthUser? user, {
  required bool fourEyes,
}) {
  if (!canApprove(r, user, fourEyes: fourEyes)) return null;
  return r.status == kResultDone
      ? ResultStep.verifyAndApprove
      : ResultStep.approve;
}

/// Порядок рабочего списка «На утверждение»: САМЫЕ ДАВНИЕ сверху.
///
/// Результат, ждущий подписи с позавчера, не должен уезжать вниз под
/// сегодняшними. Внутри дня — по времени выполнения (кто раньше сдал, тот
/// раньше получит бланк), затем по номеру исследования; запись без времени
/// выполнения — после записей с ним (о ней известно меньше).
int compareForApproval(AnalysisRecord a, AnalysisRecord b) {
  final byDate = a.date.compareTo(b.date);
  if (byDate != 0) return byDate;
  final pa = a.performedAt;
  final pb = b.performedAt;
  if (pa != null && pb != null) {
    final byTime = pa.compareTo(pb);
    if (byTime != 0) return byTime;
  } else if (pa != null) {
    return -1;
  } else if (pb != null) {
    return 1;
  }
  final byNo = (a.studyNo ?? 1 << 30).compareTo(b.studyNo ?? 1 << 30);
  if (byNo != 0) return byNo;
  return a.id.compareTo(b.id);
}
