/// Лабораторный бланк PDF — вёрстка ИЗ СНИМКА (фаза 3 «Ибн Сина», PLAN
/// §2.6, контракт P4).
///
/// Содержание собирает чистая функция [labBlankContent] — по снимку
/// `document_issues.snapshot` (или по снимку в памяти для предварительного
/// бланка), вёрстку — [buildLabBlankPdf]. Ни строчки из живой записи:
/// дубликат обязан совпасть с выданным бланком по содержанию.
///
/// Чем отличается от прежнего бланка (`analysis_pdf.dart`, «Цадмир»):
/// несколько страниц с повтором шапки таблицы и номерами страниц, разделы
/// шаблона, колонка «Ед. изм.», две подписи из РЕЗУЛЬТАТА («Исполнитель»,
/// «Утвердил»), номер исследования, даты взятия / выполнения /
/// утверждения. Прежний бланк не тронут: им печатает «Цадмир».
library;

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/pdf/clinic_letterhead.dart' show correctClinicName;
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/pdf/pdf_header.dart';
import '../../../core/pdf/pdf_signature.dart';
import '../../analysis_types/domain/analysis_type.dart' show kLabHeaderAddress;
import '../../analysis_types/domain/ref_rule.dart';
import '../../analyses/domain/analysis_value.dart' show kFlagAbnormalOption;
import '../../patients/domain/patient.dart' show kSexLabels;
import '../domain/lab_blank_snapshot.dart';
import '../domain/lab_issue_record.dart';
import '../../../core/pdf/pdf_fonts.dart';

/// Водяной знак и строка предварительного бланка (PLAN §2.6).
const String kLabBlankDraftWatermark = 'ПРЕДВАРИТЕЛЬНЫЙ, НЕ УТВЕРЖДЁН';

/// Подпись внизу предварительного бланка вместо номера, QR и подписей.
const String kLabBlankDraftFooter =
    'Предварительный бланк: внутренний, не для выдачи пациенту. Номер '
    'бланка, QR и подписи появляются только после утверждения результата.';

/// Пометка дубликата — крупно под заголовком и в колонтитуле.
const String kLabBlankDuplicateMark = 'ДУБЛИКАТ';

/// Пометка бланка, заменённого бланком исправленной редакции (фаза 4), —
/// крупно под заголовком и в колонтитуле: бумага с прежним значением не
/// должна выглядеть действующей.
const String kLabBlankReplacedMark = 'ЗАМЕНЁН';

/// Строка выдачи взамен (фаза 4): «Выдан взамен № 2026-000042».
String labBlankReplacesLine(String number) => 'Выдан взамен № $number';

/// Номер редакции на бланке, когда в снимке его нет (решения владельца
/// после 4а, D2) — словами, а не «1» или пусто.
const String kLabBlankRevisionNoMissing = '(номер не записан)';

/// Причина исправления на бланке, когда в снимке её нет.
const String kLabBlankRevisionReasonMissing = 'не записана';

/// «Редакция N, причина: …» — строка бланка исправленной редакции по ключу
/// снимка `correction` (`labBlankCorrection`; решения владельца после 4а,
/// D2). Чего нет в снимке — сказано словами: номер редакции и причина,
/// которых не знаешь, не придумываются.
String labBlankRevisionLine(Map<String, dynamic> correction) {
  final n = correction['revision'];
  final no = n is num && n >= 1 && n == n.truncate()
      ? '${n.toInt()}'
      : kLabBlankRevisionNoMissing;
  final why = _s(correction['reason']) ?? kLabBlankRevisionReasonMissing;
  return 'Редакция $no, причина: $why';
}

/// Отклонение словами — для копии, где цвет и жирный шрифт теряются
/// (Word-копия, фаза 4); `null` — отклонения нет.
String? labFlagWords(String? flag) => switch (flag) {
  null || kFlagNormal => null,
  kFlagAbnormalOption => 'вне нормы',
  // Флаг вне списка: на PDF он жирный (isAbnormalFlag), значит, и словами
  // — отклонение, а не молчание.
  _ => kFlagLabels[flag] ?? 'вне нормы',
};

/// Заголовок бланка над названием исследования.
const String kLabBlankTitle = 'Результат лабораторного исследования';

/// Шапка таблицы показателей — повторяется на каждой странице.
const List<String> kLabBlankTableHeader = <String>[
  'Показатель',
  'Результат',
  'Ед. изм.',
  'Норма',
];

/// Норма строки, когда версии норм нет вовсе (предварительный бланк).
const String kLabBlankNormsNotApproved = 'не утверждена';

/// Норма строки, когда в утверждённой версии её нет для этой строки.
const String kLabBlankNoNorm = 'нормы нет';

/// Расшифровка пометок отклонения — печатается под таблицей, если пометки
/// есть: значок без расшифровки на бумаге читают по-разному.
const String kLabBlankMarksLegend =
    'Пометки: ↑ — выше нормы, ↓ — ниже нормы, ↑↑ / ↓↓ — критическое '
    'значение, * — ответ вне нормы. Отклонения выделены жирным.';

/// Как печатается бланк.
enum LabBlankMode {
  /// Первая выдача — с номером из записи о выдаче.
  issue,

  /// Повторная печать той же выдачи — тот же номер, пометка «Дубликат».
  duplicate,

  /// Результат не утверждён (или нет утверждённой версии норм): водяной
  /// знак, без номера, без QR и без подписей.
  draft,
}

/// Пометка отклонения у значения по флагу; пустая — отклонения нет.
String labFlagMark(String? flag) => switch (flag) {
  kFlagHigh => '↑',
  kFlagLow => '↓',
  kFlagCriticalHigh => '↑↑',
  kFlagCriticalLow => '↓↓',
  kFlagAbnormalOption => '*',
  _ => '',
};

/// Строка таблицы — как напечатана.
class LabBlankRow {
  const LabBlankRow({
    required this.name,
    required this.result,
    required this.unit,
    required this.norm,
    this.note,
    this.abnormal = false,
    this.critical = false,
    this.notMeasured = false,
    this.flagWords,
  });

  final String name;

  /// Значение с пометкой отклонения («7,2 ↑») или «не определялось».
  final String result;
  final String unit;
  final String norm;

  /// Почему значение не оценено — мелко под результатом.
  final String? note;
  final bool abnormal;
  final bool critical;
  final bool notMeasured;

  /// Отклонение словами («выше нормы», «вне нормы»); `null` — нет. На PDF
  /// его заменяют пометка и жирный шрифт с расшифровкой под таблицей.
  final String? flagWords;
}

/// Раздел таблицы.
class LabBlankSection {
  const LabBlankSection({this.name, required this.rows});

  /// `null` — строки без раздела (печатаются без подзаголовка).
  final String? name;
  final List<LabBlankRow> rows;
}

/// Роль дополнительной подписи шаблона («Директор») — не исполнитель и не
/// утвердивший; факсимиле у неё нет.
const String kLabBlankExtraSigner = 'extra';

/// Подписант: подпись «Исполнитель» / «Утвердил» и текст за ней.
class LabBlankSignerLine {
  const LabBlankSignerLine({
    required this.role,
    required this.label,
    required this.text,
    this.uid,
    this.known = true,
  });

  /// `performer` / `approver` — по нему подвал ставит факсимиле.
  final String role;
  final String label;

  /// «Иванова А. Б., заведующий лабораторией» или «не указан».
  final String text;

  /// Чьё факсимиле искать при печати (только у известного подписанта).
  final String? uid;
  final bool known;
}

/// Что печатается на бланке — без вёрстки.
class LabBlankContent {
  const LabBlankContent({
    required this.mode,
    required this.brand,
    this.labNameLine,
    required this.analysisTitle,
    required this.studyLine,
    this.duplicateLine,
    this.replacesLine,
    this.revisionLine,
    this.replacement,
    required this.patientRows,
    required this.studyRows,
    required this.sections,
    this.legend,
    this.criticalNote,
    this.notes = const <String>[],
    this.labComment,
    this.conclusion,
    required this.signers,
    this.number,
    this.issuedLine,
    required this.printedLine,
    this.qrPayload,
    this.licenseLine,
    required this.runningHeader,
    required this.fileName,
  });

  final LabBlankMode mode;

  /// Шапка клиники: строки — из СНИМКА (на момент выдачи), логотип и
  /// штамп — картинки, взятые при печати.
  final PdfBrand brand;
  final String? labNameLine;
  final String analysisTitle;

  /// «Исследование № IBS-26-000123» или «Номер исследования не присвоен».
  final String studyLine;

  /// «Дубликат бланка № …, выданного …» — только у дубликата.
  final String? duplicateLine;

  /// «Выдан взамен № …» — у выдачи взамен (фаза 4), и у её дубликата.
  final String? replacesLine;

  /// «Редакция N, причина: …» — у бланка исправленной редакции, из снимка
  /// (D2); у первой записи и у снимков, выданных до D2, — `null`.
  final String? revisionLine;

  /// Бланк заменён бланком исправленной редакции (фаза 4) — только у
  /// дубликата и Word-копии заменённого бланка.
  final LabBlankReplacement? replacement;

  bool get replaced => replacement != null;

  final List<(String, String)> patientRows;
  final List<(String, String)> studyRows;
  final List<LabBlankSection> sections;
  final String? legend;
  final String? criticalNote;

  /// Пояснения под таблицей (почему нормы не печатаются и т. п.).
  final List<String> notes;
  final String? labComment;
  final String? conclusion;
  final List<LabBlankSignerLine> signers;

  /// Номер бланка; у предварительного — `null` ВСЕГДА.
  final String? number;
  final String? issuedLine;
  final String printedLine;

  /// Содержимое QR; у предварительного — `null`.
  final String? qrPayload;
  final String? licenseLine;

  /// Строка над таблицей на второй и следующих страницах: чей бланк.
  final String runningHeader;
  final String fileName;

  bool get draft => mode == LabBlankMode.draft;
  bool get duplicate => mode == LabBlankMode.duplicate;

  /// Весь текст бланка — для проверки, что на бумагу не попало лишнего и
  /// попало нужное.
  List<String> get allText => <String>[
    ...pdfLabHeaderLines(brand),
    ?labNameLine,
    kLabBlankTitle,
    analysisTitle,
    studyLine,
    if (draft) kLabBlankDraftWatermark,
    if (duplicate) kLabBlankDuplicateMark,
    ?duplicateLine,
    ?replacesLine,
    ?revisionLine,
    if (replaced) kLabBlankReplacedMark,
    ?replacement?.blankLine,
    for (final r in [...patientRows, ...studyRows]) ...[r.$1, r.$2],
    ...kLabBlankTableHeader,
    for (final s in sections) ...[
      ?s.name,
      for (final r in s.rows) ...[r.name, r.result, r.unit, r.norm, ?r.note],
    ],
    ?legend,
    ?criticalNote,
    ...notes,
    if (labComment != null) 'Комментарий лаборатории: $labComment',
    if (conclusion != null) 'Заключение: $conclusion',
    for (final s in signers) '${s.label}: ${s.text}',
    'М.П.',
    if (number != null) 'Бланк № $number',
    ?issuedLine,
    printedLine,
    if (draft) kLabBlankDraftFooter,
    ?licenseLine,
  ];
}

/// Содержание номерного бланка по ЗАПИСИ РЕЕСТРА [issue], перечитанной с
/// сервера: снимок, номер и дата выдачи — из неё. `null` — у записи нет
/// снимка или времени выдачи (сервер его не подтвердил): печатать нечего,
/// вызывающий говорит это словами.
///
/// Дата выдачи и дата в QR — СЕРВЕРНОЕ `issued_at` (ревью фазы 3). Раньше
/// первый бланк печатал дату с часов рабочего места, а дубликат — из
/// реестра: при часах, сбитых на день, подлинный бланк «2026-000042 от
/// 05.12» не сходился ни с реестром, ни со своим дубликатом «от 04.12».
/// У первого бланка дата печати — та же дата выдачи (печатается сразу);
/// у дубликата — [printedDateLabel] (сегодня).
///
/// «Выдан взамен № …» — из записи реестра (`replaces_number` сверяют
/// правила), а не из снимка. [replaced] — бланк заменён исправленной
/// редакцией (только у дубликата).
LabBlankContent? labBlankContentFromIssue(
  LabIssueRecord issue, {
  required bool duplicate,
  required String printedDateLabel,
  String? logoPng,
  String? stampPng,
  LabBlankReplacement? replaced,
}) {
  final snapshot = issue.snapshot;
  final issuedAt = issue.issuedAt;
  if (snapshot == null || issuedAt == null || issue.number.isEmpty) {
    return null;
  }
  final issued = labDateLabel(issuedAt);
  return labBlankContent(
    snapshot,
    mode: duplicate ? LabBlankMode.duplicate : LabBlankMode.issue,
    number: issue.number,
    issuedDateLabel: issued,
    printedDateLabel: duplicate ? printedDateLabel : issued,
    logoPng: logoPng,
    stampPng: stampPng,
    replacesNumber: issue.isReplacement ? issue.replacesNumber : null,
    replaced: duplicate ? replaced : null,
  );
}

/// Собирает содержание бланка по снимку [snapshot].
///
/// * [mode] — выдача, дубликат или предварительный;
/// * [number] и [issuedDateLabel] — номер и дата выдачи из записи о
///   выдаче (у предварительного игнорируются: черновик номера не несёт,
///   даже если вызывающий его передал);
/// * [printedDateLabel] — сегодня по Бишкеку;
/// * [logoPng], [stampPng] — картинки клиники, взятые при печати;
/// * [replacesNumber] — номер бланка, который заменяет эта выдача (фаза 4);
/// * [replaced] — этот бланк заменён бланком исправленной редакции.
///
/// У предварительного бланка нет ни «взамен», ни «заменён»: он не выдаётся.
LabBlankContent labBlankContent(
  Map<String, dynamic> snapshot, {
  required LabBlankMode mode,
  String? number,
  String? issuedDateLabel,
  required String printedDateLabel,
  String? logoPng,
  String? stampPng,
  String? replacesNumber,
  LabBlankReplacement? replaced,
}) {
  final draft = mode == LabBlankMode.draft;
  final clinic = _map(snapshot['clinic']);
  final patient = _map(snapshot['patient']);
  final study = _map(snapshot['study']);
  final analysis = _map(snapshot['analysis']);
  final dates = _map(snapshot['dates']);
  // Простой режим (модуль `lab_blank`): нормы — справочника, процесса
  // (взятие, проверка, утверждение) нет, дата одна — дата исследования.
  final simple = snapshot[kLabBlankSimpleKey] == true;
  final normsApproved = analysis['template_version'] is num || simple;
  // Строка редакции — только если она в снимке ЕСТЬ (D2): нет ключа (или
  // null) — первая запись или снимок, выданный до D2, и бланк печатается
  // ровно как раньше. Есть, но не карта (повреждён) — строка всё равно
  // есть, с «не записан(а)»: что это редакция, снимок сказал. Так же
  // решает сверка labSnapshotMismatches — бланк и сверка видят одно.
  final correction = snapshot['correction'];
  final revisionLine = correction == null
      ? null
      : labBlankRevisionLine(_map(correction));

  String? fixed(String? v) => v == null ? null : correctClinicName(v);
  final storedTitle = _s(clinic['title']) ?? PdfBrand.fallback.title;
  // Снимок старого бланка хранит «Ибн Сина»; сам снимок не меняется, а
  // печатается правильное название.
  final clinicTitle = correctClinicName(storedTitle);
  final brand = PdfBrand(
    title: clinicTitle,
    subtitle: _s(clinic['subtitle']) ?? '',
    legalName: fixed(_s(clinic['legal_name'])),
    inn: _s(clinic['inn']),
    address: _s(clinic['address']),
    // В снимок под прежним названием попадал телефон из карточки клиники —
    // в новой шапке его нет (как в pdfBrandFor), место остаётся пустым.
    phone: clinicTitle == storedTitle ? _s(clinic['phone']) : null,
    email: _s(clinic['email']),
    licenseNo: _s(clinic['license_no']),
    labName: fixed(_s(clinic['lab_name'])),
    logoPng: logoPng,
    stampPng: stampPng,
  );

  final fullName = _s(patient['full_name']) ?? 'не указано';
  final studyNo = _s(study['number']);
  final title = _s(analysis['title']) ?? 'Исследование';
  final material = _s(analysis['material']);

  final sections = <LabBlankSection>[];
  var anyMark = false;
  var anyCritical = false;
  for (final raw in _list(snapshot['sections'])) {
    final s = _map(raw);
    final rows = <LabBlankRow>[];
    for (final rr in _list(s['rows'])) {
      final r = _map(rr);
      final notMeasured = r['not_measured'] == true || _s(r['result']) == null;
      // Без утверждённой версии норм флага нет ВОВСЕ — даже если он лежит в
      // значении (запись, внесённая прежним путём до «Лабораторного
      // процесса», оценена по черновым нормам справочника). Стрелка
      // «выше нормы» без нормы — та же выдуманная норма (PLAN §2.5).
      final flag = normsApproved && !notMeasured ? _s(r['flag']) : null;
      final mark = labFlagMark(flag);
      if (mark.isNotEmpty) anyMark = true;
      if (isCriticalFlag(flag)) anyCritical = true;
      rows.add(
        LabBlankRow(
          name: _s(r['name']) ?? _s(r['code']) ?? '—',
          result: notMeasured
              ? kLabBlankNotMeasured
              : (mark.isEmpty ? _s(r['result'])! : '${_s(r['result'])} $mark'),
          unit: _s(r['unit']) ?? '—',
          norm: notMeasured
              ? ''
              : (!normsApproved
                    ? kLabBlankNormsNotApproved
                    : (_s(r['norm']) ?? kLabBlankNoNorm)),
          note: notMeasured ? null : _s(r['note']),
          abnormal: isAbnormalFlag(flag),
          critical: isCriticalFlag(flag),
          notMeasured: notMeasured,
          flagWords: labFlagWords(flag),
        ),
      );
    }
    if (rows.isNotEmpty) {
      sections.add(LabBlankSection(name: _s(s['name']), rows: rows));
    }
  }

  final signers = <LabBlankSignerLine>[];
  for (final raw in _list(snapshot['signers'])) {
    final s = _map(raw);
    final role = _s(s['role']);
    final name = _s(s['name']);
    final position = _s(s['position']);
    final label =
        _s(s['label']) ?? (role == 'approver' ? 'Утвердил' : 'Исполнитель');
    signers.add(
      LabBlankSignerLine(
        role: role ?? '',
        label: label,
        text: name == null
            ? (role == 'approver' ? 'не утверждено' : 'не указан')
            : (position == null ? name : '$name, $position'),
        uid: name == null ? null : _s(s['uid']),
        known: name != null,
      ),
    );
  }

  // Дополнительные подписи шаблона («Директор») — сверка 09.12.2026. Нет
  // ключа — снимок до них или шаблон без них: бланк как раньше. Без ФИО —
  // пустая строка под подпись от руки; факсимиле у них нет (как и раньше у
  // «прочих» ролей в подвале).
  for (final raw in _list(snapshot['sign_lines'])) {
    final s = _map(raw);
    final label = _s(s['label']);
    if (label == null) continue;
    signers.add(
      LabBlankSignerLine(
        role: kLabBlankExtraSigner,
        label: label,
        text: _s(s['name']) ?? '',
      ),
    );
  }

  // Поля шапки шаблона (сверка 09.12.2026): «Адрес» — к данным пациента,
  // остальные — к данным исследования. Нет значения — «не указано».
  final headerPatient = <(String, String)>[];
  final headerStudy = <(String, String)>[];
  for (final raw in _list(snapshot['header'])) {
    final h = _map(raw);
    final label = _s(h['label']) ?? _s(h['key']);
    if (label == null) continue;
    final row = ('$label:', _s(h['value']) ?? 'не указано');
    (_s(h['key']) == kLabHeaderAddress ? headerPatient : headerStudy).add(row);
  }

  final effectiveNumber = draft ? null : _s(number);
  final replaces = draft ? null : _s(replacesNumber);
  final replacement = draft ? null : replaced;
  final shortCode = _s(clinic['short_code']);
  final qrDate = issuedDateLabel ?? printedDateLabel;
  final safeName = fullName.replaceAll(RegExp(r'\s+'), '_');

  return LabBlankContent(
    mode: mode,
    brand: brand,
    labNameLine: brand.labName == null ? null : 'Лаборатория: ${brand.labName}',
    analysisTitle: title,
    studyLine: simple
        ? 'Дата исследования: ${_s(dates['performed']) ?? 'не указана'}'
        : studyNo == null
        ? 'Номер исследования не присвоен'
        : 'Исследование № $studyNo',
    duplicateLine: mode == LabBlankMode.duplicate && effectiveNumber != null
        ? 'Дубликат бланка № $effectiveNumber'
              '${issuedDateLabel == null ? '' : ', выданного $issuedDateLabel'}'
        : null,
    replacesLine: replaces == null ? null : labBlankReplacesLine(replaces),
    revisionLine: revisionLine,
    replacement: replacement,
    patientRows: <(String, String)>[
      ('Пациент:', fullName),
      ..._birthRows(patient),
      ('Пол:', kSexLabels[_s(patient['sex'])] ?? 'не указан'),
      ('№ карты:', _s(patient['mrn']) ?? 'не указан'),
      ...headerPatient,
    ],
    studyRows: <(String, String)>[
      if (material != null) ('Биоматериал:', material),
      ...headerStudy,
      if (!simple) ...[
        ('Взятие материала:', _s(dates['collected']) ?? 'не отмечено'),
        ('Выполнено:', _s(dates['performed']) ?? 'не отмечено'),
        (
          'Утверждено:',
          _s(dates['approved']) ?? (draft ? 'не утверждено' : 'не отмечено'),
        ),
      ],
    ],
    sections: sections,
    legend: anyMark ? kLabBlankMarksLegend : null,
    criticalNote: anyCritical
        ? 'Обнаружены критические значения — требуется срочная консультация '
              'врача.'
        : null,
    notes: <String>[
      if (!normsApproved)
        'Референсные значения этого вида не утверждены: нормы и отклонения '
            'не печатаются, единицы — черновые.',
      if (sections.isEmpty) 'Значения не внесены.',
    ],
    labComment: _s(snapshot['lab_comment']),
    conclusion: _s(snapshot['conclusion']),
    signers: signers,
    number: effectiveNumber,
    issuedLine: effectiveNumber != null && issuedDateLabel != null
        ? 'Дата выдачи: $issuedDateLabel'
        : null,
    printedLine: mode == LabBlankMode.duplicate
        ? 'Дубликат напечатан: $printedDateLabel'
        : 'Дата печати: $printedDateLabel',
    qrPayload: effectiveNumber == null
        ? null
        : pdfQrPayload(
            prefix: labQrPrefix(shortCode),
            documentNumber: effectiveNumber,
            dateLabel: qrDate,
          ),
    licenseLine: brand.licenseNo == null
        ? null
        : 'Лицензия на медицинскую деятельность № ${brand.licenseNo}',
    runningHeader: <String>[
      fullName,
      if (studyNo != null) 'исследование № $studyNo',
      title,
      if (effectiveNumber != null) 'бланк № $effectiveNumber',
    ].join(' · '),
    fileName: <String>[
      if (draft) 'ПРЕДВАРИТЕЛЬНЫЙ',
      if (replacement != null) 'ЗАМЕНЁН',
      if (mode == LabBlankMode.duplicate) 'ДУБЛИКАТ',
      'Бланк',
      ?effectiveNumber,
      title.replaceAll(RegExp(r'\s+'), '_'),
      safeName,
    ].join('_'),
  );
}

/// Дата рождения или хотя бы год; возраст — на дату исследования.
List<(String, String)> _birthRows(Map<String, dynamic> p) {
  final iso = _s(p['birth_date']);
  final age = p['age'] is num ? (p['age'] as num).toInt() : null;
  final m = iso == null
      ? null
      : RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(iso);
  final ageText = age == null ? '' : ' (${_years(age)})';
  if (m != null) {
    return <(String, String)>[
      ('Дата рождения:', '${m.group(3)}.${m.group(2)}.${m.group(1)}$ageText'),
    ];
  }
  final year = p['birth_year'] is num ? (p['birth_year'] as num).toInt() : 0;
  if (year > 0) return <(String, String)>[('Год рождения:', '$year')];
  return const <(String, String)>[('Дата рождения:', 'не указана')];
}

/// «46 лет», «21 год», «3 года».
String _years(int n) {
  final mod10 = n % 10;
  final mod100 = n % 100;
  final word = (mod10 == 1 && mod100 != 11)
      ? 'год'
      : (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14))
      ? 'года'
      : 'лет';
  return '$n $word';
}

Map<String, dynamic> _map(dynamic v) => v is Map
    ? <String, dynamic>{for (final e in v.entries) e.key.toString(): e.value}
    : const <String, dynamic>{};

List<dynamic> _list(dynamic v) => v is List ? v : const <dynamic>[];

String? _s(dynamic v) {
  if (v is! String) return null;
  final t = v.trim();
  return t.isEmpty ? null : t;
}

// ─────────────────────────────── вёрстка ──────────────────────────────────

const PdfColor _sub = PdfColor.fromInt(kPdfSub);
const PdfColor _line = PdfColor.fromInt(0xFFD8E2DF);
const PdfColor _red = PdfColor.fromInt(0xFFC0392B);
const PdfColor _headBg = PdfColor.fromInt(0xFFEAF4F2);

/// Вёрстка бланка по готовому содержанию [c].
///
/// [performerFacsimile], [approverFacsimile] — факсимиле подписантов
/// (base64), найденные при печати по их uid; у предварительного бланка не
/// печатаются вовсе: подписанный «черновик» выглядел бы выданным.
Future<Uint8List> buildLabBlankPdf(
  LabBlankContent c, {
  required pw.Font font,
  String? performerFacsimile,
  String? approverFacsimile,
}) async {
  final doc = pw.Document();
  final theme = pdfThemeWith(font);

  doc.addPage(
    pw.MultiPage(
      pageTheme: pw.PageTheme(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(36, 32, 36, 32),
        theme: theme,
        // ПОД текстом: знак поверх таблицы закрыл бы значения. На каждой
        // странице: отделившийся второй лист тоже не должен выглядеть
        // выданным документом.
        buildBackground: c.draft
            ? (context) => pw.Watermark.text(
                kLabBlankDraftWatermark,
                style: pw.TextStyle(
                  color: const PdfColor.fromInt(0xFFF6D5D1),
                  fontWeight: pw.FontWeight.bold,
                ),
              )
            : null,
      ),
      // Вторая и следующие страницы: чей это бланк — лист, отделившийся от
      // первого, не должен становиться анонимным.
      header: (context) => pdfLabPageHeader(
        c.brand,
        context,
        continuation: pw.Container(
          margin: const pw.EdgeInsets.only(bottom: 8),
          child: pw.Text(
            c.runningHeader,
            style: const pw.TextStyle(fontSize: 8, color: _sub),
          ),
        ),
      ),
      footer: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 6),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(
                c.draft
                    ? kLabBlankDraftWatermark
                    : <String>[
                        if (c.number != null) 'Бланк № ${c.number}',
                        ?c.replacesLine,
                        if (c.duplicate) 'Дубликат',
                        if (c.replaced) 'Заменён',
                      ].join(' · '),
                style: pw.TextStyle(
                  fontSize: 8,
                  color: c.draft || c.replaced ? _red : _sub,
                  fontWeight: c.draft || c.replaced ? pw.FontWeight.bold : null,
                ),
              ),
            ),
            pw.Text(
              'Стр. ${context.pageNumber} из ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 8, color: _sub),
            ),
          ],
        ),
      ),
      build: (context) => <pw.Widget>[
        ...pdfLabBodyHeader(c.brand),
        if (c.labNameLine != null)
          pw.Text(
            c.labNameLine!,
            style: const pw.TextStyle(fontSize: 9, color: _sub),
          ),
        pw.SizedBox(height: 10),
        pw.Center(
          child: pw.Text(
            kLabBlankTitle,
            style: const pw.TextStyle(fontSize: 10, color: _sub),
          ),
        ),
        pw.Center(
          child: pw.Text(
            c.analysisTitle,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
        ),
        pw.Center(
          child: pw.Text(c.studyLine, style: const pw.TextStyle(fontSize: 11)),
        ),
        if (c.draft) _banner(kLabBlankDraftWatermark),
        if (c.replacesLine != null)
          pw.Center(
            child: pw.Text(
              c.replacesLine!,
              style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
            ),
          ),
        // Редакция и причина исправления (D2) — под номером исследования и
        // «взамен №»: исправленный результат виден до таблицы значений.
        // Причина — до 500 знаков, поэтому с переносом по ширине страницы.
        if (c.revisionLine != null)
          pw.Center(
            child: pw.Text(
              c.revisionLine!,
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 10),
            ),
          ),
        if (c.replacement != null) ...[
          _banner(kLabBlankReplacedMark),
          pw.Center(
            child: pw.Text(
              c.replacement!.blankLine,
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9, color: _red),
            ),
          ),
        ],
        if (c.duplicate) ...[
          _banner(kLabBlankDuplicateMark),
          if (c.duplicateLine != null)
            pw.Center(
              child: pw.Text(
                c.duplicateLine!,
                style: const pw.TextStyle(fontSize: 9, color: _sub),
              ),
            ),
        ],
        pw.SizedBox(height: 10),
        _twoColumns(c.patientRows, c.studyRows),
        pw.SizedBox(height: 10),
        _table(c.sections),
        if (c.legend != null) ...[
          pw.SizedBox(height: 4),
          pw.Text(
            c.legend!,
            style: const pw.TextStyle(fontSize: 8, color: _sub),
          ),
        ],
        if (c.criticalNote != null) ...[
          pw.SizedBox(height: 6),
          pw.Text(
            c.criticalNote!,
            style: pw.TextStyle(
              fontSize: 10,
              fontWeight: pw.FontWeight.bold,
              color: _red,
            ),
          ),
        ],
        for (final n in c.notes) ...[
          pw.SizedBox(height: 4),
          pw.Text(n, style: const pw.TextStyle(fontSize: 9, color: _sub)),
        ],
        if (c.labComment != null) ...[
          pw.SizedBox(height: 8),
          _labelled('Комментарий лаборатории:', c.labComment!),
        ],
        if (c.conclusion != null) ...[
          pw.SizedBox(height: 6),
          _labelled('Заключение:', c.conclusion!),
        ],
        pw.SizedBox(height: 14),
        _signatures(
          c,
          performerFacsimile: c.draft ? null : performerFacsimile,
          approverFacsimile: c.draft ? null : approverFacsimile,
        ),
      ],
    ),
  );
  return doc.save();
}

pw.Widget _banner(String text) => pw.Padding(
  padding: const pw.EdgeInsets.only(top: 4),
  child: pw.Center(
    child: pw.Text(
      text,
      style: pw.TextStyle(
        fontSize: 12,
        fontWeight: pw.FontWeight.bold,
        color: _red,
      ),
    ),
  ),
);

pw.Widget _twoColumns(
  List<(String, String)> left,
  List<(String, String)> right,
) {
  pw.Widget column(List<(String, String)> rows) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      for (final r in rows)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 2),
          child: pw.RichText(
            text: pw.TextSpan(
              children: [
                pw.TextSpan(
                  text: '${r.$1} ',
                  style: const pw.TextStyle(fontSize: 9, color: _sub),
                ),
                pw.TextSpan(
                  text: r.$2,
                  style: const pw.TextStyle(fontSize: 10),
                ),
              ],
            ),
          ),
        ),
    ],
  );
  return pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Expanded(child: column(left)),
      pw.SizedBox(width: 12),
      pw.Expanded(child: column(right)),
    ],
  );
}

pw.Widget _labelled(String label, String text) => pw.RichText(
  text: pw.TextSpan(
    children: [
      pw.TextSpan(
        text: '$label ',
        style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
      ),
      pw.TextSpan(text: text, style: const pw.TextStyle(fontSize: 10)),
    ],
  ),
);

/// Таблица показателей: шапка повторяется на каждой странице
/// (`TableRow.repeat`), разделы — строкой-подзаголовком, отклонения —
/// жирным и пометкой, критические — красным.
pw.Widget _table(List<LabBlankSection> sections) {
  pw.Widget cell(
    String text, {
    bool bold = false,
    PdfColor? color,
    double size = 9.5,
    String? note,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3, horizontal: 5),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          text,
          style: pw.TextStyle(
            fontSize: size,
            color: color,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
        if (note != null)
          pw.Text(note, style: const pw.TextStyle(fontSize: 7, color: _sub)),
      ],
    ),
  );

  return pw.Table(
    border: pw.TableBorder.all(color: _line, width: 0.5),
    columnWidths: const <int, pw.TableColumnWidth>{
      0: pw.FlexColumnWidth(4),
      1: pw.FlexColumnWidth(2.4),
      2: pw.FlexColumnWidth(1.6),
      3: pw.FlexColumnWidth(2.6),
    },
    children: [
      pw.TableRow(
        repeat: true,
        decoration: const pw.BoxDecoration(color: _headBg),
        children: [for (final h in kLabBlankTableHeader) cell(h, bold: true)],
      ),
      for (final s in sections) ...[
        if (s.name != null)
          pw.TableRow(
            children: [
              cell(s.name!, bold: true, size: 9),
              pw.SizedBox(),
              pw.SizedBox(),
              pw.SizedBox(),
            ],
          ),
        for (final r in s.rows)
          pw.TableRow(
            children: [
              cell(r.name),
              cell(
                r.result,
                bold: r.abnormal,
                color: r.critical ? _red : (r.notMeasured ? _sub : null),
                note: r.note,
              ),
              cell(r.unit, color: _sub),
              cell(r.norm, color: _sub),
            ],
          ),
      ],
    ],
  );
}

/// Подвал: подписанты из РЕЗУЛЬТАТА с факсимиле, место печати, номер, QR,
/// лицензия. Предварительный бланк — без номера, QR и факсимиле.
pw.Widget _signatures(
  LabBlankContent c, {
  String? performerFacsimile,
  String? approverFacsimile,
}) {
  final stamp = c.draft ? null : printableImage(c.brand.stampPng);
  pw.Widget signer(LabBlankSignerLine s, String? facsimile) {
    final img = facsimile == null ? null : printableImage(facsimile);
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        if (img != null)
          pw.Image(pw.MemoryImage(img), height: 30)
        else
          // Факсимиле нет — линия: подписать от руки можно всегда.
          pw.Container(
            width: 150,
            height: 24,
            decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(color: _sub, width: 0.6)),
            ),
          ),
        pw.SizedBox(height: 2),
        pw.Text(
          '${s.label}: ${s.text}',
          style: pw.TextStyle(fontSize: 9, color: s.known ? null : _red),
        ),
      ],
    );
  }

  final performer = c.signers.where((s) => s.role == 'performer');
  final approver = c.signers.where((s) => s.role == 'approver');
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Divider(color: _line),
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                for (final s in performer) signer(s, performerFacsimile),
                pw.SizedBox(height: 8),
                for (final s in approver) signer(s, approverFacsimile),
                for (final s in c.signers)
                  if (s.role != 'performer' && s.role != 'approver')
                    signer(s, null),
              ],
            ),
          ),
          // Место печати — всегда: штамп клиники, если он заведён, и
          // подпись «М.П.» для печати от руки.
          pw.Container(
            width: 80,
            height: 70,
            alignment: pw.Alignment.center,
            child: stamp != null
                ? pw.Image(pw.MemoryImage(stamp), height: 62)
                : pw.Text(
                    'М.П.',
                    style: const pw.TextStyle(fontSize: 10, color: _sub),
                  ),
          ),
          pw.SizedBox(width: 8),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              if (c.number != null)
                pw.Text(
                  'Бланк № ${c.number}',
                  style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              if (c.issuedLine != null)
                pw.Text(
                  c.issuedLine!,
                  style: const pw.TextStyle(fontSize: 8, color: _sub),
                ),
              pw.Text(
                c.printedLine,
                style: const pw.TextStyle(fontSize: 8, color: _sub),
              ),
              if (c.qrPayload != null) ...[
                pw.SizedBox(height: 4),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: c.qrPayload!,
                  width: 56,
                  height: 56,
                  drawText: false,
                ),
              ],
            ],
          ),
        ],
      ),
      if (stamp != null)
        pw.Text('М.П.', style: const pw.TextStyle(fontSize: 8, color: _sub)),
      if (c.draft) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          kLabBlankDraftFooter,
          style: const pw.TextStyle(fontSize: 8, color: _red),
        ),
      ],
      if (c.licenseLine != null) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          c.licenseLine!,
          style: const pw.TextStyle(fontSize: 8, color: _sub),
        ),
      ],
    ],
  );
}
