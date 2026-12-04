/// Пакет выдачи номерного бланка лаборатории в фазе 4 «Ибн Сина»: маркер
/// «один бланк на результат» и выдача ВЗАМЕН (контракты Q3, Q4).
///
/// ЗАЧЕМ МАРКЕР. До фазы 4 «один номер бланка на результат» держал только
/// клиент: перед выдачей он искал запись реестра по результату, а правила
/// второй номер тому же результату не запрещали. Два рабочих места,
/// напечатавшие один результат в одну секунду, получали два номера —
/// пациент уносил два «разных» бланка одного анализа (PHASE3.md §6).
/// Теперь тем же пакетом, что шаг счётчика и запись о выдаче, создаётся
/// `lab_issue_markers/<id результата>`: документ с детерминированным id
/// создаётся ровно один раз, второй пакет правила отклоняют (`!exists` до,
/// `existsAfter` после, `issue_id` — эта выдача). Маркер не правится и не
/// удаляется.
///
/// ЗАЧЕМ ВЫДАЧА ВЗАМЕН. Исправленный утверждённый результат — новая
/// редакция (`supersedes_id`); ошибочный — гасят и вносят заново. Если по
/// прежнему результату того же исследования бланк уже выдан, у пациента на
/// руках бумага с неверным значением; новый бланк обязан сказать, КАКОЙ
/// бланк он заменяет («Выдан взамен № …»), а реестр — показать старый как
/// заменённый. Какой — говорит выданный предшественник результата
/// (`issued_ancestor_id`, ставится при создании и сверяется правилами), а
/// номер берётся из его маркера (правила сверяют ровно его), а не из памяти
/// клиента. Раньше «взамен» решала одна ссылка редакции на ближайший
/// заменённый, и погашенный выданный, внесённый заново, или редакция 3
/// поверх невыданной 2 получали обычный второй номер (ревью фазы 4а).
///
/// Чистые функции: транзакцию без эмулятора не запустить, а что именно
/// уходит в реестр — проверяется тестом (`lab4_issue_writes_test.dart`).
library;

import '../../../core/pdf/document_number.dart';

/// Вид записи о выдаче: новый номер исправленной редакции, ЗАМЕНЯЮЩИЙ
/// бланк прежней редакции (`replaces_issue_id`, `replaces_number`).
const String kLabReplacementKind = 'replacement';

/// Коллекция маркеров «по этому результату бланк выдан».
const String kLabIssueMarkersCollection = 'lab_issue_markers';

/// Ключи маркера — ровно их пишет [buildLabIssueMarker]; правила
/// закрывают прочие.
const List<String> kLabIssueMarkerKeys = <String>[
  'clinic_id',
  'analysis_id',
  'issue_id',
  'number',
  'created_at',
  'created_by',
];

/// Ключи выдачи взамен: ключи выдачи ([kLabIssueDocKeys]) плюс ссылка на
/// заменённый бланк.
const List<String> kLabReplacementDocKeys = <String>[
  ...kLabIssueDocKeys,
  'replaces_issue_id',
  'replaces_number',
];

/// Id маркера — id результата: один результат — один маркер — один бланк.
String labIssueMarkerId(String analysisId) => analysisId;

/// Маркер выдачи результата, прочитанный из базы.
class LabIssueMarker {
  const LabIssueMarker({
    required this.analysisId,
    required this.issueId,
    required this.number,
  });

  /// Результат, по которому выдан бланк (id маркера).
  final String analysisId;

  /// Запись о выдаче (`document_issues/<issueId>`) — первичная выдача или
  /// выдача взамен, не дубликат.
  final String issueId;

  /// Номер выданного бланка.
  final String number;

  /// Разбор документа маркера; `null` — документ повреждён (нет id выдачи
  /// или номера): такой маркер ни на какой бланк не указывает, и выдавать
  /// «взамен» по нему нельзя.
  static LabIssueMarker? fromMap(String id, Map<String, dynamic>? m) {
    if (m == null) return null;
    String? s(Object? v) {
      if (v is! String) return null;
      final t = v.trim();
      return t.isEmpty ? null : t;
    }

    final issueId = s(m['issue_id']);
    final number = s(m['number']);
    if (issueId == null || number == null) return null;
    return LabIssueMarker(
      analysisId: s(m['analysis_id']) ?? id,
      issueId: issueId,
      number: number,
    );
  }
}

/// Документ маркера: выдан ТЕМ ЖЕ пакетом, что запись [issueId] с номером
/// [number]; создал вошедший [uid], время — сервера.
Map<String, dynamic> buildLabIssueMarker({
  required String clinicId,
  required String analysisId,
  required String issueId,
  required String number,
  required String uid,
  required Object serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  'analysis_id': analysisId,
  'issue_id': issueId,
  'number': number,
  'created_at': serverTime,
  'created_by': uid,
};

/// Что пишет пакет выдачи фазы 4: счётчик, запись о выдаче (первичная или
/// взамен) и маркер результата.
class LabBlankIssueWrites {
  const LabBlankIssueWrites({
    required this.base,
    required this.issueDoc,
    required this.markerId,
    required this.markerDoc,
    this.replaces,
  });

  /// Счётчик, id и номер — как у выдачи фазы 3 ([buildLabIssueWrites]).
  final LabIssueWrites base;

  /// `document_issues/<issueId>` ← это (у выдачи взамен — с
  /// `replaces_issue_id` и `replaces_number`).
  final Map<String, dynamic> issueDoc;

  /// `lab_issue_markers/<markerId>` ← [markerDoc].
  final String markerId;
  final Map<String, dynamic> markerDoc;

  /// Какой бланк заменяет эта выдача; `null` — первичная выдача.
  final LabIssueMarker? replaces;

  String get counterId => base.counterId;
  Map<String, dynamic> get counterDoc => base.counterDoc;
  String get issueId => base.issueId;
  String get number => base.number;
  bool get isReplacement => replaces != null;
}

/// Записи пакета выдачи результата [analysisId] редакции [revision].
///
/// [replaces] — маркер прежней редакции (её бланк уже выдан): тогда запись
/// — выдача взамен ([kLabReplacementKind]) с её id выдачи и номером.
/// Счётчик, id и номер — те же, что у выдачи фазы 3: нумерация бланков у
/// клиники одна.
LabBlankIssueWrites buildLabBlankIssueWrites({
  required String clinicId,
  required int year,
  required int? counterSeq,
  required String analysisId,
  required String patientId,
  required int revision,
  required Map<String, dynamic> snapshot,
  required int layoutVersion,
  required String issuedBy,
  required String issuedByName,
  required Object serverTime,
  LabIssueMarker? replaces,
}) {
  final base = buildLabIssueWrites(
    clinicId: clinicId,
    year: year,
    counterSeq: counterSeq,
    analysisId: analysisId,
    patientId: patientId,
    snapshot: snapshot,
    layoutVersion: layoutVersion,
    issuedBy: issuedBy,
    issuedByName: issuedByName,
    serverTime: serverTime,
  );
  final issueDoc = <String, dynamic>{
    ...base.issueDoc,
    // Редакция результата, по которой выдан бланк (фаза 3 писала 1: редакций
    // не было). Исправленный результат печатается с номером своей редакции.
    'revision': revision,
    if (replaces != null) ...<String, dynamic>{
      'kind': kLabReplacementKind,
      'replaces_issue_id': replaces.issueId,
      'replaces_number': replaces.number,
    },
  };
  return LabBlankIssueWrites(
    base: base,
    issueDoc: issueDoc,
    markerId: labIssueMarkerId(analysisId),
    markerDoc: buildLabIssueMarker(
      clinicId: clinicId,
      analysisId: analysisId,
      issueId: base.issueId,
      number: base.number,
      uid: issuedBy,
      serverTime: serverTime,
    ),
    replaces: replaces,
  );
}

/// Выданный предшественник по документу результата [analysis]
/// (`issued_ancestor_id`, ревью фазы 4а); `null` — его нет (бланк выходит
/// обычной выдачей) или документа нет.
String? labIssuedAncestorIdOf(Map<String, dynamic>? analysis) {
  final v = analysis?['issued_ancestor_id'];
  if (v is! String) return null;
  final t = v.trim();
  return t.isEmpty ? null : t;
}

/// Решение «первичная выдача или взамен» — по результату, прочитанному В
/// транзакции выдачи.
class LabIssueKindPlan {
  const LabIssueKindPlan.issue() : refusal = null, replaces = null;
  const LabIssueKindPlan.replacement(LabIssueMarker this.replaces)
    : refusal = null;
  const LabIssueKindPlan.refused(String this.refusal) : replaces = null;

  final String? refusal;
  final LabIssueMarker? replaces;
}

/// Первичная выдача или выдача взамен.
///
/// * [ancestorId] — выданный предшественник результата, прочитанного в
///   транзакции (`issued_ancestor_id`; `null` — его нет);
/// * [lookedUpFor] — для какого результата в транзакции читали маркер;
///   [previous] — что прочитали (`null` — маркера нет).
///
/// Предшественника нет — первичная выдача: заменять нечего. Он есть —
/// только взамен его бланка: указатель ставится только по маркеру, а маркер
/// не удаляется, поэтому «маркера нет» — повреждение базы, и новый номер
/// без «взамен» не выдаётся (правила такую выдачу и не примут). Искали
/// маркер не того результата (или не искали вовсе) — отказ: иначе бланк
/// вышел бы без «взамен № …», а бумага с неверным значением осталась бы у
/// пациента как действующая.
LabIssueKindPlan planLabIssueKind({
  required String? ancestorId,
  required String? lookedUpFor,
  required LabIssueMarker? previous,
}) {
  final prev = ancestorId?.trim() ?? '';
  if (prev.isEmpty) {
    return previous == null
        ? const LabIssueKindPlan.issue()
        : const LabIssueKindPlan.refused(
            'У результата нет выданного предшественника, а бланк выдаётся '
            'взамен — бланк не выдан. Повторите печать.',
          );
  }
  if (lookedUpFor != prev) {
    return const LabIssueKindPlan.refused(
      'Не проверено, какой бланк заменяет этот результат, — бланк не выдан. '
      'Повторите печать.',
    );
  }
  if (previous == null) {
    return const LabIssueKindPlan.refused(
      'Результат заменяет выданный бланк прежнего результата этого '
      'исследования, но запись о той выдаче не найдена — бланк не выдан. '
      'Сообщите администратору.',
    );
  }
  if (previous.analysisId != prev) {
    return const LabIssueKindPlan.refused(
      'Найденный бланк относится не к прежнему результату этого '
      'исследования — бланк не выдан. Повторите печать.',
    );
  }
  return LabIssueKindPlan.replacement(previous);
}
