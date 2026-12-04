/// Запись реестра выданных бланков (`document_issues`) — для экрана
/// «Выданные бланки» и печати дубликата.
library;

import '../../../core/pdf/document_number.dart'
    show kLabIssueKind, kLabReprintKind;
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../analyses/domain/analysis_record.dart';
import 'lab_blank_snapshot.dart' show labSnapshotMismatches;
import 'lab_issue_writes.dart' show kLabReplacementKind;

/// Запись о выдаче бланка.
///
/// В реестре клиники лежат и записи ПРЕЖНЕГО пути (`issueDocumentNumber`:
/// бланки, выданные до «Лабораторного процесса», фиброскан, приёмы) — без
/// снимка. Они видны как есть, но дубликат по ним не печатается: печатать
/// было бы не из чего, кроме живой записи, а это уже не тот бланк.
class LabIssueRecord {
  const LabIssueRecord({
    required this.id,
    required this.number,
    required this.kind,
    this.refIssueId,
    this.analysisId,
    this.patientId,
    this.issuedBy,
    this.issuedByName,
    this.issuedAt,
    this.snapshot,
    this.legacyPatientName,
    this.legacyKind,
    this.revision,
    this.replacesIssueId,
    this.replacesNumber,
  });

  final String id;
  final String number;

  /// [kLabIssueKind], [kLabReplacementKind], [kLabReprintKind] или вид
  /// прежнего пути (`analysis_result` и т. п.).
  final String kind;
  final String? refIssueId;
  final String? analysisId;
  final String? patientId;
  final String? issuedBy;
  final String? issuedByName;

  /// Серверное время выдачи; `null` — запись ещё не подтверждена сервером.
  final DateTime? issuedAt;

  /// Снимок бланка (только у выдачи — [kLabIssueKind] и
  /// [kLabReplacementKind]).
  final Map<String, dynamic>? snapshot;

  /// ФИО из записи прежнего пути (`patient_name`).
  final String? legacyPatientName;
  final String? legacyKind;

  /// Редакция результата, по которой выдан бланк (`revision`); `null` — не
  /// записана (дубликат, прежний путь).
  final int? revision;

  /// Выдача взамен (фаза 4): какой бланк она заменяет — id записи о выдаче
  /// и номер. У прочих записей `null`.
  final String? replacesIssueId;
  final String? replacesNumber;

  /// Первичная выдача (новый номер по первой выданной редакции).
  bool get isIssue => kind == kLabIssueKind;

  /// Выдача взамен: новый номер исправленной редакции, заменяющий бланк
  /// прежней ([replacesNumber]).
  bool get isReplacement => kind == kLabReplacementKind;

  /// Запись о выдаче с новым номером и снимком — первичная или взамен
  /// (не дубликат и не прежний путь).
  bool get isNumberedIssue => isIssue || isReplacement;

  bool get isReprint => kind == kLabReprintKind;

  /// Запись прежнего пути — без снимка.
  bool get isLegacy => !isNumberedIssue && !isReprint;

  /// По какой выдаче печатается дубликат: сама выдача или та, на которую
  /// ссылается дубликат; `null` — дубликат не печатается (прежний путь,
  /// выдача без снимка).
  String? get duplicateSourceId {
    if (isNumberedIssue) return snapshot == null ? null : id;
    if (isReprint) return refIssueId;
    return null;
  }

  Map<String, dynamic> _sub(String key) {
    final v = snapshot?[key];
    return v is Map
        ? <String, dynamic>{for (final e in v.entries) '${e.key}': e.value}
        : const <String, dynamic>{};
  }

  /// ФИО пациента на бланке; `null` — неизвестно.
  String? get patientName {
    final n = _sub('patient')['full_name'];
    if (n is String && n.trim().isNotEmpty) return n.trim();
    final l = legacyPatientName?.trim() ?? '';
    return l.isEmpty ? null : l;
  }

  /// Название исследования на бланке; `null` — неизвестно (дубликат и
  /// прежний путь его не хранят).
  String? get analysisTitle {
    final t = _sub('analysis')['title'];
    return t is String && t.trim().isNotEmpty ? t.trim() : null;
  }

  /// Номер исследования на бланке.
  String? get studyNumber {
    final n = _sub('study')['number'];
    return n is String && n.trim().isNotEmpty ? n.trim() : null;
  }

  factory LabIssueRecord.fromMap(String id, Map<String, dynamic> m) {
    String? str(dynamic v) {
      if (v is! String) return null;
      final s = v.trim();
      return s.isEmpty ? null : s;
    }

    final kind = str(m['kind']) ?? '';
    final snap = m['snapshot'];
    final rev = m['revision'];
    return LabIssueRecord(
      id: id,
      number: str(m['number']) ?? '',
      kind: kind,
      refIssueId: str(m['ref_issue_id']),
      analysisId: str(m['analysis_id']) ?? str(m['entity_id']),
      patientId: str(m['patient_id']),
      issuedBy: str(m['issued_by']),
      issuedByName: str(m['issued_by_name']),
      issuedAt: _moment(m['issued_at']),
      snapshot: snap is Map
          ? <String, dynamic>{for (final e in snap.entries) '${e.key}': e.value}
          : null,
      legacyPatientName: str(m['patient_name']),
      legacyKind:
          kind == kLabIssueKind ||
              kind == kLabReplacementKind ||
              kind == kLabReprintKind
          ? null
          : kind,
      revision: rev is num && rev >= 1 && rev == rev.truncate()
          ? rev.toInt()
          : null,
      replacesIssueId: kind == kLabReplacementKind
          ? str(m['replaces_issue_id'])
          : null,
      replacesNumber: kind == kLabReplacementKind
          ? str(m['replaces_number'])
          : null,
    );
  }
}

/// Серверное время из документа; иное — `null` (время неизвестно, а не
/// «сейчас»).
DateTime? _moment(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  return null;
}

/// Подходит ли запись под строку поиска: номер бланка, номер исследования,
/// ФИО пациента (без учёта регистра, ё/е и кыргызских букв — как поиск
/// картотеки). Пустой запрос — подходит всё.
///
/// [original] — исходная выдача дубликата [r]: у записи о дубликате снимка
/// нет, и без исходной она не находилась по ФИО и номеру исследования
/// (интеграция фазы 3).
bool labIssueMatches(
  LabIssueRecord r,
  String query, {
  LabIssueRecord? original,
}) {
  final words = normalizeForSearch(
    query,
  ).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return true;
  final haystack = normalizeForSearch(
    <String?>[
      r.number,
      r.studyNumber ?? original?.studyNumber,
      r.patientName ?? original?.patientName,
      r.analysisTitle ?? original?.analysisTitle,
    ].whereType<String>().join(' '),
  );
  return words.every(haystack.contains);
}

/// Исходные выдачи среди [items] по id — чтобы дубликат показывал ФИО и
/// исследование своей выдачи (у записи о дубликате снимка нет).
Map<String, LabIssueRecord> labIssueOriginals(Iterable<LabIssueRecord> items) =>
    <String, LabIssueRecord>{
      for (final r in items)
        if (r.isNumberedIssue) r.id: r,
    };

/// Выдачи взамен среди [items] по id ЗАМЕНЁННОЙ выдачи — чтобы плитка
/// заменённого бланка назвала номер нового, не спрашивая сервер, когда
/// новый бланк выдан в том же периоде.
Map<String, LabIssueRecord> labIssueReplacements(
  Iterable<LabIssueRecord> items,
) => <String, LabIssueRecord>{
  for (final r in items)
    if (r.isReplacement && r.replacesIssueId != null) r.replacesIssueId!: r,
};

/// Действителен ли выданный бланк — по его результату, перечитанному с
/// сервера.
enum LabIssueValidityKind {
  /// Результат действует, снимок с ним сходится.
  valid,

  /// Результат погашен после выдачи — бланк недействителен.
  voided,

  /// Снимок бланка не сходится с утверждённым результатом — бланк
  /// недействителен (запись реестра изменённого клиента).
  mismatch,

  /// Результата нет (или он другой клиники) — действительность не
  /// подтверждена.
  missing,

  /// Результат исправлен новой редакцией (фаза 4): бланк ЗАМЕНЁН. Он не
  /// подделка и не ошибка реестра — его дубликат печатается (бумага бывает
  /// нужна архиву), но с пометкой «Заменён» и номером нового бланка.
  replaced,

  /// Результат не этого пациента (решение владельца 04.12.2026, D3):
  /// погашен с категорией сам результат бланка или последняя редакция его
  /// цепочки. Редакция не меняет ни пациента, ни назначение, поэтому весь
  /// ряд редакций — не этого пациента, и бланк недействителен (а не
  /// «Заменён»): ни дубликата, ни Word-копии.
  wrongPatient,

  /// Результат бланка исправлен редакцией, но что с исследованием сейчас,
  /// не прочитано (D3): «Заменён» сказать нельзя — ряд редакций мог быть
  /// погашен как «результат не этого пациента». Дубликат и Word-копию
  /// решают перечитанные данные, а не догадка.
  unconfirmed,
}

class LabIssueValidity {
  const LabIssueValidity(this.kind, [this.text]);

  final LabIssueValidityKind kind;

  /// Что сказать на плитке реестра; `null` — у действующего.
  final String? text;

  bool get valid => kind == LabIssueValidityKind.valid;

  /// Бланк недействителен: результат погашен (в том числе как «результат
  /// не этого пациента», и тогда — весь ряд редакций), или снимок не
  /// сходится — ни дубликата, ни Word-копии. Заменённый редакцией бланк сюда
  /// НЕ входит.
  bool get invalid =>
      kind == LabIssueValidityKind.voided ||
      kind == LabIssueValidityKind.mismatch ||
      kind == LabIssueValidityKind.wrongPatient;
}

/// Плитка реестра, дубликат и Word-копия бланка, чей результат погашен как
/// «результат не этого пациента» (D3), — одна строка на всех.
String wrongPatientBlankText({String? reason, int? voidedRevision}) {
  final why = (reason ?? '').trim().isEmpty
      ? ''
      : ' (причина: ${reason!.trim()})';
  final what = voidedRevision == null
      ? 'результат погашен'
      : 'редакция $voidedRevision этого исследования погашена';
  return 'Результат не этого пациента: $what как «результат не этого '
      'пациента / ошибка назначения»$why — бланк недействителен, дубликат и '
      'Word-копия не выдаются.';
}

/// Чем заменён выданный бланк: его результат исправлен новой редакцией
/// (фаза 4). Едет пометкой «Заменён» на плитке реестра, на дубликате и в
/// Word-копии — бумага с прежним значением не должна выглядеть действующей.
///
/// Две части: [byNumber] — бланк, выданный «взамен» ЭТОГО (прямая замена,
/// Q4), и что с исследованием СЕЙЧАС ([resolveBlankReplacement] — по всем
/// результатам назначения, ревью фазы 4а):
/// * действующий результат есть и выдан — [currentNumber] (его редакция
///   [currentRevision]; [currentReentered] — он внесён заново после
///   погашенного, а не редакцией);
/// * действующий есть, бланк по нему ещё не выдан — [currentRevision] без
///   [currentNumber];
/// * действующего нет — [voidedRevision]: последняя редакция цепочки
///   погашена ([voidReason]).
///
/// Раньше путь по цепочке редакций останавливался на первом выданном
/// бланке и на погашенной редакции: бланк редакции, заменённой следующей,
/// назывался «действующим», а после погашенной редакции и результата,
/// внесённого заново и выданного, старый бланк говорил «действующего
/// результата нет, бланк не выдан» — неправду тому, кто проверяет бланк
/// по номеру. Ничего не известно, кроме [byNumber] (плитка нашла новый
/// бланк в том же периоде), — как раньше.
class LabBlankReplacement {
  const LabBlankReplacement({
    this.byNumber,
    this.revision,
    this.lookupFailed = false,
    this.currentNumber,
    this.currentRevision,
    this.currentReentered = false,
    this.voidedRevision,
    this.voidReason,
    this.wrongPatient = false,
    this.chainHops,
  });

  /// Номер бланка «взамен» этого; `null` — такого нет или не прочитан
  /// ([lookupFailed]).
  final String? byNumber;

  /// Номер редакции, которой исправлен результат; `null` — неизвестен.
  final int? revision;

  /// Реестр или результаты исследования не прочитаны (нет связи): «не
  /// выдан» и «действующего нет» сказать нельзя — говорится «не прочитан».
  final bool lookupFailed;

  /// Номер бланка действующего результата исследования; `null` — бланк по
  /// нему не выдан (при [currentRevision]) или действующего нет.
  final String? currentNumber;

  /// Редакция действующего результата исследования; `null` — действующего
  /// нет ([voidedRevision]) или о нём ничего не известно.
  final int? currentRevision;

  /// Действующий результат внесён заново по назначению (после погашенного),
  /// а не редакцией этого.
  final bool currentReentered;

  /// Редакция цепочки, которая погашена, — действующего результата нет.
  final int? voidedRevision;
  final String? voidReason;

  /// Погашенная редакция конца цепочки погашена как «результат не этого
  /// пациента» (D3, [voidedRevision], [voidReason]): бланк этого результата
  /// недействителен, а не «Заменён» — ряд редакций одного назначения
  /// относится к другому пациенту. Действующий результат, внесённый заново
  /// по назначению, если он есть, — [currentRevision]/[currentNumber].
  final bool wrongPatient;

  /// Сколько редакций прочитано в ряду ПОСЛЕ результата бланка (1 — его
  /// заменила одна редакция, она же конец ряда); `null` — ряд не прочитан
  /// ([lookupFailed]) или замена известна не по ряду (плитка нашла бланк
  /// «взамен» среди прочитанных за период). Дубликат по ряду длиннее
  /// [kReprintChainHops] не записывается (правила его не подтверждают).
  final int? chainHops;

  /// Строка недействительного бланка ([wrongPatient]) — плитка, отказ
  /// дубликата и Word-копии; что с исследованием сейчас — если известно.
  String get wrongPatientLine {
    final cur = currentNumber;
    final now = cur != null
        ? ' Действующий бланк исследования — № $cur (результат этого '
              'пациента внесён заново).'
        : currentRevision != null
        ? ' Результат этого пациента внесён заново, бланк по нему ещё не '
              'выдан.'
        : ' Действующего результата по исследованию нет.';
    return '${wrongPatientBlankText(reason: voidReason, voidedRevision: voidedRevision)}$now';
  }

  String get _rev => revision == null ? '' : ' (редакция $revision)';

  String get _current => currentReentered
      ? 'результат внесён заново'
      : 'редакция ${currentRevision ?? '?'}';

  String get _why => (voidReason ?? '').trim().isEmpty
      ? ''
      : ' (причина: ${voidReason!.trim()})';

  /// Строка плитки реестра.
  String get registerLine => _describe(register: true);

  /// Строка на бланке (дубликат, Word-копия).
  String get blankLine => _describe(register: false);

  String _describe({required bool register}) {
    final lead = register ? 'Заменён' : 'Бланк заменён';
    final by = byNumber;
    final cur = currentNumber;
    if (lookupFailed) {
      final where = register
          ? 'проверьте связь и обновите список'
          : 'смотрите реестр выданных бланков';
      return by != null
          ? '$lead: выдан № $by взамен — результат исправлен$_rev; '
                'действующий бланк исследования не прочитан — $where.'
          : '$lead: результат исправлен$_rev; номер нового бланка не '
                'прочитан — $where.';
    }
    // Бланк «взамен» этого и есть действующий (или о текущем ничего не
    // известно — плитка нашла его среди прочитанных за период).
    if (by != null &&
        (cur == by ||
            (cur == null &&
                currentRevision == null &&
                voidedRevision == null))) {
      final again = cur == by && currentReentered
          ? ', затем внесён заново по назначению'
          : '';
      return register
          ? 'Заменён: выдан № $by — результат исправлен$_rev$again.'
          : 'Бланк заменён: результат исправлен$_rev$again, выдан бланк '
                '№ $by.';
    }
    final head = by != null
        ? '$lead: выдан № $by взамен — результат исправлен$_rev'
        : '$lead: результат исправлен$_rev';
    if (cur != null) {
      return '$head; действующий бланк — № $cur ($_current)'
          '${by == null ? ', выдан без пометки «взамен» этого' : ''}.';
    }
    if (currentRevision != null) {
      return '$head; бланк по действующему результату ($_current) ещё не '
          'выдан.';
    }
    if (voidedRevision != null) {
      return '$head, но редакция $voidedRevision погашена$_why — '
          'действующего результата по исследованию нет.';
    }
    return '$head; бланк по исправленной редакции ещё не выдан.';
  }
}

/// Что с исследованием после того, как результат бланка заменён редакцией
/// [supersededById] (редакция [revision]), — по ВСЕМ результатам его
/// назначения [orderId] (ревью фазы 4а).
///
/// * [direct] — выдача «взамен» этого бланка ([LabBlankReplacement.byNumber]);
/// * [resultsOfOrder] — все результаты назначения С СЕРВЕРА (бросает, если
///   какие-то не прочитаны: «действующего нет» по части было бы неправдой);
/// * [issuedNumberOf] — номер бланка результата по его маркеру.
///
/// Действующий результат исследования — единственный не погашенный и не
/// заменённый (один на назначение держат правила, замок Q2): его бланк —
/// действующий, даже если он внесён заново после погашенной редакции.
/// Действующего нет — названа погашенная редакция конца цепочки. Два
/// действующих, оборванная цепочка, петля, нет назначения — «не прочитан»,
/// а не догадка. Чистая функция над чтениями (в тестах — подмена).
Future<LabBlankReplacement> resolveBlankReplacement({
  required int revision,
  required String? supersededById,
  required String? orderId,
  required Future<LabIssueRecord?> Function() direct,
  required Future<List<AnalysisRecord>> Function(String orderId) resultsOfOrder,
  required Future<String?> Function(String analysisId) issuedNumberOf,
  int limit = 20,
}) async {
  final by = (await direct())?.number;
  LabBlankReplacement failed() =>
      LabBlankReplacement(byNumber: by, revision: revision, lookupFailed: true);
  if (orderId == null || supersededById == null) return failed();
  final results = await resultsOfOrder(orderId);
  final byId = <String, AnalysisRecord>{for (final r in results) r.id: r};
  // Цепочка редакций за результатом бланка: от исправившей до последней.
  final chain = <String>{};
  AnalysisRecord? end;
  for (String? id = supersededById; id != null;) {
    final next = byId[id];
    if (next == null || chain.length >= limit || !chain.add(id)) {
      return failed();
    }
    end = next;
    id = next.supersededById;
  }
  // Конец цепочки погашен как «результат не этого пациента» (решение
  // владельца D3): весь ряд редакций — не этого пациента, бланк
  // недействителен. Решается ДО действующего результата: результат,
  // внесённый заново, «Заменён» старому бланку не возвращает.
  if (end != null && end.wrongPatientVoid) {
    return _wrongPatientChain(
      results,
      end,
      by,
      revision,
      issuedNumberOf,
      chain.length,
    );
  }
  final live = results.where((r) => !r.outOfUse).toList();
  if (live.length > 1) return failed();
  if (live.length == 1) {
    final cur = live.single;
    return LabBlankReplacement(
      byNumber: by,
      revision: revision,
      currentNumber: await issuedNumberOf(cur.id),
      currentRevision: cur.revisionNo,
      currentReentered: !chain.contains(cur.id),
      chainHops: chain.length,
    );
  }
  if (end == null || !end.voided) return failed();
  return LabBlankReplacement(
    byNumber: by,
    revision: revision,
    voidedRevision: end.revisionNo,
    voidReason: end.voidReason,
    chainHops: chain.length,
  );
}

/// Бланк, у которого конец цепочки редакций [end] погашен как «результат
/// не этого пациента» (D3): недействителен, а что с исследованием сейчас
/// — по всем результатам назначения [results] (редакция не меняет ни
/// пациента, ни назначение, поэтому действующий, если он есть, — результат
/// этого пациента, внесённый заново). Два действующих — «не прочитан».
Future<LabBlankReplacement> _wrongPatientChain(
  List<AnalysisRecord> results,
  AnalysisRecord end,
  String? by,
  int revision,
  Future<String?> Function(String analysisId) issuedNumberOf,
  int hops,
) async {
  final live = results.where((r) => !r.outOfUse).toList();
  if (live.length > 1) {
    return LabBlankReplacement(
      byNumber: by,
      revision: revision,
      lookupFailed: true,
    );
  }
  final cur = live.isEmpty ? null : live.single;
  return LabBlankReplacement(
    byNumber: by,
    revision: revision,
    wrongPatient: true,
    voidedRevision: end.revisionNo,
    voidReason: end.voidReason,
    currentNumber: cur == null ? null : await issuedNumberOf(cur.id),
    currentRevision: cur?.revisionNo,
    currentReentered: cur != null,
    chainHops: hops,
  );
}

/// Сколько редакций ПОСЛЕ результата бланка проходят правила, решая, можно
/// ли записать дубликат заменённого бланка (firestore.rules,
/// `reprintChain1`…`reprintChain3`; согласие держит
/// test/lab4_wrong_patient_test.dart).
///
/// ЗАЧЕМ (ревью D3). Решение владельца D3: ряд редакций, погашенный как
/// «результат не этого пациента», делает недействительными бланки всех его
/// редакций — дубликатов нет. Первая версия держала это только клиентом, и
/// дубликат бланка прежней редакции записывался прямым запросом или
/// сборкой до D3. Теперь правило проходит ряд, но циклов в правилах нет —
/// не дальше этих шагов, а ряд длиннее не подтверждён, и дубликата нет.
/// Клиент говорит это словами ДО записи, а не «Недостаточно прав» после.
const int kReprintChainHops = 3;

/// Отказ в дубликате заменённого бланка, ряд редакций за которым длиннее
/// [kReprintChainHops] ([hops] — сколько прочитано).
String reprintChainTooLongText(int hops) =>
    'Ряд редакций за результатом бланка длиннее $kReprintChainHops '
    '(прочитано: $hops) — база подтверждает действительность заменённого '
    'бланка (что ряд его редакций не погашен как «результат не этого '
    'пациента») не дальше $kReprintChainHops редакций, поэтому дубликат '
    'такого бланка не записывается. Действующий бланк исследования — в '
    'реестре «Выданные бланки».';

/// Действительность выдачи (или дубликата) [r] по результату [a].
///
/// [replacement] — что известно о новом бланке, если результат заменён
/// редакцией (фаза 4); не передан — «новый бланк не выдан» с номером
/// редакции из результата.
///
/// ЗАЧЕМ (ревью фазы 3). Реестр показывал «Выдан» зелёным и тогда, когда
/// результат после выдачи погасили как ошибочный: предъявленный бланк,
/// проверенный по номеру, «сходился» с реестром, а пометка о гашении,
/// которая обязана ехать с документом, всплывала только отказом при
/// попытке печатать дубликат. Здесь же — сверка снимка выдачи с
/// утверждённым результатом ([labSnapshotMismatches]): выдача с
/// подменённым снимком тоже недействительна. У дубликата своего снимка
/// нет — сверяется гашение.
LabIssueValidity labIssueValidity(
  LabIssueRecord r,
  AnalysisRecord? a, {
  LabBlankReplacement? replacement,
}) {
  if (a == null) {
    return const LabIssueValidity(
      LabIssueValidityKind.missing,
      'Результат бланка не найден — действительность не подтверждена.',
    );
  }
  // Заменён ли редакцией — решается ПОСЛЕ гашения и сверки снимка (ниже):
  // погашенный и подменённый бланки недействительны, даже если результат
  // ещё и исправляли.
  final superseded = a.isSuperseded;
  // Погашен как «результат не этого пациента» (D3) — категория словами:
  // бланк чужого результата, а не просто ошибочного.
  if (a.wrongPatientVoid) {
    return LabIssueValidity(
      LabIssueValidityKind.wrongPatient,
      wrongPatientBlankText(reason: a.voidReason),
    );
  }
  if (a.voided) {
    final why = a.voidReason == null ? '' : ' (причина: ${a.voidReason})';
    return LabIssueValidity(
      LabIssueValidityKind.voided,
      'Результат погашен$why — бланк недействителен, дубликат не '
      'печатается.',
    );
  }
  final snap = r.snapshot;
  if (r.isNumberedIssue && snap != null) {
    final m = labSnapshotMismatches(snap, a);
    if (m.isNotEmpty) {
      return LabIssueValidity(
        LabIssueValidityKind.mismatch,
        'Снимок бланка не совпадает с утверждённым результатом '
        '(${m.join(', ')}) — бланк недействителен. Сообщите администратору.',
      );
    }
  }
  // Заменён редакцией — ПОСЛЕ сверки снимка: заменённый результат правила
  // держат неизменным (меняются только пометки замены), и подменённый
  // снимок старого бланка обязан остаться «Недействителен», а не стать
  // законным «Заменён».
  //
  // С решения владельца D3 «Заменён» — только по ПРОЧИТАННОЙ цепочке
  // редакций: её конец мог быть погашен как «результат не этого пациента»,
  // и тогда бланк недействителен. Цепочка не прочитана ([replacement] нет
  // или lookupFailed) — «действительность не подтверждена», а не
  // «Заменён» по умолчанию (раньше так и было: незнание выдавалось за
  // заменённый бланк с дубликатом).
  if (superseded) {
    final rep = replacement;
    if (rep != null && rep.wrongPatient) {
      return LabIssueValidity(
        LabIssueValidityKind.wrongPatient,
        rep.wrongPatientLine,
      );
    }
    if (rep == null || rep.lookupFailed) {
      return LabIssueValidity(
        LabIssueValidityKind.unconfirmed,
        unconfirmedReplacementText(rep?.revision ?? a.replacedByRevisionNo),
      );
    }
    return LabIssueValidity(LabIssueValidityKind.replaced, rep.registerLine);
  }
  return const LabIssueValidity(LabIssueValidityKind.valid);
}

/// Результат бланка исправлен редакцией [revision], а что с исследованием
/// сейчас, не прочитано (D3): ни «Заменён», ни «Недействителен» — словами.
String unconfirmedReplacementText(int revision) =>
    'Результат бланка исправлен (редакция $revision), но что с исследованием '
    'сейчас, не прочитано — действителен ли бланк как заменённый, не '
    'подтверждено (ряд редакций мог быть погашен как «результат не этого '
    'пациента»). Проверьте связь и обновите список.';

/// Похоже ли на номер бланка «ГГГГ-NNNNNN» — тогда реестр ищет его
/// запросом во ВСЁМ реестре, а не только среди загруженных за период.
bool looksLikeDocumentNumber(String raw) =>
    RegExp(r'^\d{4}-\d{6,}$').hasMatch(raw.trim());
