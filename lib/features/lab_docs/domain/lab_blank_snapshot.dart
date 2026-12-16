/// Снимок лабораторного бланка — источник ОДИН для печати, дубликата и
/// (в фазе 4) Word-копии (docs/ibn_sina/PLAN.md §2.6, контракт P4).
///
/// ЗАЧЕМ СНИМОК, А НЕ ЖИВЫЕ ДАННЫЕ. Бланк, выданный пациенту, обязан
/// воспроизводиться таким, каким его выдали: с теми ФИО, нормами, датами и
/// подписантами, что были в момент выдачи. Живая запись меняется (карта
/// пациента исправлена, реквизиты клиники обновлены), а файл PDF хранить
/// негде (Storage требует Blaze). Поэтому в `document_issues.snapshot`
/// лежит всё, что печатается, — уже словами, как на бумаге, — и дубликат
/// рисуется из него, а не из записи.
///
/// Нормы и флаги — ТОЛЬКО из снимка в самом результате (`results[].ref`,
/// `flag`, `flag_note`): его при вводе построили по утверждённой версии норм
/// (`lab_values.dart`). Шаблон версии даёт лишь название бланка, порядок
/// строк и разделы. Норма, напечатанная на бумажном бланке (`paper_label`),
/// сюда не попадает ни при каких условиях: её не читает ни одна строка
/// этого файла (сторож `lab2_paper_label_guard_test.dart`).
///
/// Картинок (логотип, штамп, факсимиле) в снимке НЕТ: каждая — до 250 КБ, и
/// реестр, открывающий сотню выдач, качал бы десятки мегабайт из общей
/// квоты Spark. Картинки берутся при печати; на бланке они — оформление, а
/// содержание (кто, что, когда, какая норма) — в снимке.
library;

import '../../../core/auth/clinic_types.dart' show kClinicUtcOffset;
import '../../../core/pdf/pdf_brand.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analyses/domain/analysis_value.dart';
import '../../analyses/domain/lab_values.dart';
import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../analyses/domain/result_status.dart' show labMomentLabel;
import '../../patients/domain/patient.dart';

/// Версия вёрстки бланка (`document_issues.layout_version`). Повышать при
/// любой правке вёрстки, меняющей вид напечатанного: перегенерация из
/// снимка воспроизводит содержание, но не файл байт в байт.
///
/// Строка «Редакция N, причина: …» (решения владельца после 4а, D2) версию
/// НЕ повышает: она печатается только из нового ключа снимка `correction`,
/// которого нет ни у одного снимка, выданного до неё, — любой прежний
/// снимок рисуется ровно как раньше, а снимок не-редакции этого ключа не
/// получает никогда.
const int kLabBlankLayoutVersion = 1;

/// Подпись группы строк, которых нет в шаблоне версии (строку убрали из
/// бланка или сменили ей код после ввода). Значение не теряется: на бланке
/// оно отдельной группой, а не молча выброшено.
const String kLabBlankOtherSection = 'Прочие показатели';

/// Строка шаблона без значения в результате — так и написано на бланке.
const String kLabBlankNotMeasured = 'не определялось';

/// Пациент на бланке — то, что известно на момент выдачи.
class LabBlankPatient {
  const LabBlankPatient({
    required this.fullName,
    this.birthDate,
    this.birthYear,
    this.sex,
    this.mrn,
    this.address,
  });

  /// Из карты пациента (на момент выдачи — после всех исправлений карты).
  factory LabBlankPatient.fromPatient(Patient p) => LabBlankPatient(
    fullName: p.fullName,
    birthDate: p.birthDate,
    birthYear: p.birthYear > 0 ? p.birthYear : null,
    sex: kSexValues.contains(p.sex) ? p.sex : null,
    mrn: p.mrn.trim().isEmpty ? null : p.mrn.trim(),
    address: (p.address ?? '').trim().isEmpty ? null : p.address!.trim(),
  );

  /// Карты нет (или её не прочитали) — только то, что записано в самом
  /// результате: ФИО и год рождения. Пола и номера карты там нет — на
  /// бланке они «не указаны», а не выдуманы.
  factory LabBlankPatient.fromRecord(AnalysisRecord r) => LabBlankPatient(
    fullName: r.fullName,
    birthYear: r.birthYear > 0 ? r.birthYear : null,
  );

  final String fullName;
  final DateTime? birthDate;
  final int? birthYear;

  /// `m` / `f` / `null` — не указан.
  final String? sex;
  final String? mrn;

  /// Адрес из карты — на бланк попадает, только если шаблон просит поле
  /// шапки «Адрес» ([labBlankHeader]).
  final String? address;
}

/// Клиника на бланке: строки шапки на момент выдачи.
Map<String, dynamic> labBlankClinicMap(PdfBrand brand, {String? shortCode}) =>
    _compact(<String, dynamic>{
      'title': brand.title,
      'subtitle': brand.subtitle,
      'legal_name': brand.legalName,
      'inn': brand.inn,
      'address': brand.address,
      'phone': brand.phone,
      'email': brand.email,
      'license_no': brand.licenseNo,
      'lab_name': brand.labName,
      'short_code': shortCode,
    });

/// Снимок бланка результата [record] — со статусом, исполнителем,
/// утвердившим, датами, комментарием и заключением из него же (поля P3).
///
/// * [template] — шаблон из УТВЕРЖДЁННОЙ версии норм, по которой внесён
///   результат (`AnalysisTypeVersion.type`), или `null` — версии нет
///   (черновик: строки в порядке записи, без разделов);
/// * [studyNumber] — номер исследования, уже в печатном виде
///   (`formatStudyNo`), или `null` — материал не брали через назначение.
///
/// Подписанты — люди, записанные в результате (`performed_by`,
/// `approved_by`), а не тот, кто нажал «Печать»: печатать может лаборант
/// регистратуры, а подписывает бланк тот, кто выполнил и утвердил.
Map<String, dynamic> labBlankSnapshot({
  required AnalysisRecord record,
  required AnalysisType? template,
  required LabBlankPatient patient,
  required PdfBrand brand,
  String? shortCode,
  String? studyNumber,
}) {
  final studyAt = record.collectedAt ?? record.performedAt;
  final age = _ageAt(patient.birthDate, studyAt ?? _dayOf(record.date));
  return _compact(<String, dynamic>{
    'clinic': labBlankClinicMap(brand, shortCode: shortCode),
    'patient': _compact(<String, dynamic>{
      'patient_id': record.patientId,
      'full_name': patient.fullName.trim(),
      'birth_date': patient.birthDate == null
          ? null
          : _isoDay(patient.birthDate!),
      'birth_year': patient.birthYear,
      'age': age,
      'sex': patient.sex,
      'mrn': patient.mrn,
    }),
    'study': _compact(<String, dynamic>{
      'number': studyNumber,
      'seq': record.studyNo,
      'year': record.studyYear,
    }),
    'analysis': _compact(<String, dynamic>{
      'id': record.id,
      'type_id': record.analysisTypeId,
      'title': _title(template, record),
      'code': _blankOrNull(template?.code),
      'material': _blankOrNull(template?.material),
      'template_version': record.templateVersion,
      'date': record.date,
    }),
    'status': record.status,
    // Только у редакции; у первой записи null — ключа нет (_compact).
    'correction': labBlankCorrection(record),
    'dates': _compact(<String, dynamic>{
      'collected': labDateTimeLabel(record.collectedAt),
      'performed': labDateTimeLabel(record.performedAt),
      'approved': labDateTimeLabel(record.approvedAt),
    }),
    'sections': labBlankSections(record, template),
    'lab_comment': record.labComment,
    'conclusion': record.conclusion,
    'signers': labBlankSigners(record),
    // Поля шапки и дополнительные подписи шаблона (сверка 09.12.2026). Как
    // `correction`: пусто — ключа нет, и снимок бланка без шапки и без
    // лишних подписей байт в байт прежний.
    'header': _nonEmpty(labBlankHeader(record, template, patient)),
    'sign_lines': _nonEmpty(labBlankSignLines(template, brand)),
  });
}

List<Map<String, dynamic>>? _nonEmpty(List<Map<String, dynamic>> l) =>
    l.isEmpty ? null : l;

/// Поля шапки бланка в порядке шаблона (`header_fields` утверждённой
/// версии) — подпись и значение словами.
///
/// ЗАЧЕМ (сверка 09.12.2026). Поля шапки настраивались в шаблоне, но их
/// нельзя было ни ввести, ни увидеть на бланке. Теперь:
///  * «Адрес» — из карты пациента на момент выдачи (вводить его заново в
///    лаборатории незачем);
///  * «Биоматериал» — не здесь: он уже печатается из шаблона
///    (`analysis.material`), второй строкой он был бы дублем;
///  * остальные — то, что внесла лаборатория ([AnalysisRecord.header]).
/// Нет значения — ключа `value` нет, и бланк пишет «не указано» словами:
/// что поле положено, но не заполнено, должно быть видно.
List<Map<String, dynamic>> labBlankHeader(
  AnalysisRecord record,
  AnalysisType? template,
  LabBlankPatient patient,
) {
  if (template == null) return const <Map<String, dynamic>>[];
  final seen = <String>{};
  return <Map<String, dynamic>>[
    for (final key in template.headerFields)
      if (key != 'material' && seen.add(key))
        _compact(<String, dynamic>{
          'key': key,
          'label': kLabHeaderFieldLabels[key] ?? key,
          'value': key == kLabHeaderAddress
              ? patient.address
              : _blankOrNull(record.header[key]),
        }),
  ];
}

/// Подпись шаблона ставит ИСПОЛНИТЕЛЬ: «Исполнитель лаборант», «Анализ
/// проводил(а)», «Исследование провела», «Подпись» (единственная строка
/// подписи на бумажном бланке — подпись выполнившего).
bool labSignLabelIsPerformer(String label) {
  final l = label.trim().toLowerCase();
  return l.startsWith('исполнитель') ||
      l.contains('выполнил') ||
      l.contains('провод') ||
      l.contains('провел') ||
      l.contains('провёл') ||
      l.startsWith('лаборант') ||
      l == 'подпись';
}

/// Подпись шаблона ставит УТВЕРДИВШИЙ («Утвердил», «Утвердила»).
bool labSignLabelIsApprover(String label) =>
    label.trim().toLowerCase().startsWith('утверд');

/// Дополнительные подписи шаблона — те, что НЕ исполнитель и НЕ
/// утвердивший (их печатает [labBlankSigners] из записи): «Директор» с
/// бланков мочи и почечных тестов. РАНЬШЕ подписи шаблона на бланк не
/// попадали вовсе. Для «Директор…» — ФИО директора из реквизитов клиники
/// (если заведено), иначе пустая строка под подпись от руки.
List<Map<String, dynamic>> labBlankSignLines(
  AnalysisType? template,
  PdfBrand brand,
) {
  if (template == null) return const <Map<String, dynamic>>[];
  final seen = <String>{};
  return <Map<String, dynamic>>[
    for (final raw in template.signers)
      if (raw.trim().isNotEmpty &&
          !labSignLabelIsPerformer(raw) &&
          !labSignLabelIsApprover(raw) &&
          seen.add(raw.trim().toLowerCase()))
        _compact(<String, dynamic>{
          'label': raw.trim(),
          'name': raw.toLowerCase().contains('директор')
              ? _blankOrNull(brand.directorName)
              : null,
        }),
  ];
}

/// Редакция на бланке (решения владельца после 4а, D2): номер редакции и
/// причина исправления — у результата-редакции (`supersedes_id`); у первой
/// записи — `null`, и ключа `correction` в снимке нет вовсе: снимок и бланк
/// не-редакции байт в байт прежние.
///
/// ЗАЧЕМ НА БЛАНКЕ И В СНИМКЕ. Раньше бланк исправленного результата
/// говорил только «Выдан взамен № …», и то лишь если прежний бланк был
/// выдан: врач, державший в руках бланк редакции, не видел, что значения
/// исправлены и почему. В снимке — чтобы дубликат и Word-копия печатали
/// ровно то, что ушло пациенту, а сверка [labSnapshotMismatches] сличала
/// строку с записью.
///
/// Номер — `revision` КАК ЗАПИСАН, без умолчания: `revisionNo` подставил
/// бы «1» — правдоподобную неправду. Нет номера или причины — ключа нет, и
/// бланк говорит это словами ([labBlankRevisionLine]).
Map<String, dynamic>? labBlankCorrection(AnalysisRecord r) => r.isRevision
    ? _compact(<String, dynamic>{
        'revision': r.revision,
        'reason': r.correctionReason,
      })
    : null;

/// Подписанты бланка — из записи результата ([labBlankSnapshot]).
List<Map<String, dynamic>> labBlankSigners(AnalysisRecord record) =>
    <Map<String, dynamic>>[
      _compact(<String, dynamic>{
        'role': 'performer',
        'label': 'Исполнитель',
        'uid': record.performedBy,
        'name': record.performedByName,
      }),
      _compact(<String, dynamic>{
        'role': 'approver',
        'label': 'Утвердил',
        'uid': record.approvedBy,
        'name': record.approvedByName,
        'position': record.approvedByPosition,
      }),
    ];

/// Чем СНИМОК выдачи [snapshot] расходится с утверждённым результатом [r]
/// — словами, по частям бланка; пусто — совпадает.
///
/// ЗАЧЕМ (ревью фазы 3). Правила проверяют, что выдача — по утверждённому
/// результату, но содержание снимка сверить не могут (предел выражений):
/// изменённый клиент записывал выдачу с подменёнными значениями, флагами,
/// заключением и подписантами («Главный врач Подставной»), и каждый
/// следующий «Дубликат» печатал подделку под настоящим номером реестра.
/// Утверждённый результат правила держат неизменным — поэтому дубликат и
/// реестр сверяют с ним всё, что НЕ зависит от шаблона версии: результат,
/// версию норм, пациента, номер исследования, статус, даты процесса,
/// комментарий, строку редакции (если она в снимке есть — D2), заключение,
/// подписантов и каждое значение (результат,
/// единица, норма, флаг, пометка; название — если оно записано в
/// значении). Шапка клиники и данные карты на момент выдачи законно
/// отличаются от живых — их снимок хранит как было.
///
/// Сверка написана для вёрстки [kLabBlankLayoutVersion] = 1; меняя
/// [labBlankSnapshot], меняйте и её (тест `lab3_docs_snapshot_test.dart`
/// сверяет снимок с ним же).
List<String> labSnapshotMismatches(
  Map<String, dynamic> snapshot,
  AnalysisRecord r,
) {
  Map<String, dynamic> sub(Object? v) => v is Map
      ? <String, dynamic>{for (final e in v.entries) '${e.key}': e.value}
      : const <String, dynamic>{};
  final out = <String>[];
  final analysis = sub(snapshot['analysis']);
  if (analysis['id'] != r.id) out.add('другой результат');
  if (!_same(analysis['template_version'], r.templateVersion)) {
    out.add('версия норм');
  }
  if (sub(snapshot['patient'])['patient_id'] != r.patientId) {
    out.add('пациент');
  }
  final study = sub(snapshot['study']);
  if (!_same(study['seq'], r.studyNo) || !_same(study['year'], r.studyYear)) {
    out.add('номер исследования');
  }
  if (snapshot['status'] != r.status) out.add('статус');
  final dates = _compact(<String, dynamic>{
    'collected': labDateTimeLabel(r.collectedAt),
    'performed': labDateTimeLabel(r.performedAt),
    'approved': labDateTimeLabel(r.approvedAt),
  });
  if (!_same(sub(snapshot['dates']), dates)) out.add('даты');
  if (snapshot['lab_comment'] != r.labComment) out.add('комментарий');
  // Строка редакции (D2). Ключа нет (или null) — снимок выдан до неё или
  // результат не редакция: сверять не с чем, прежний бланк действителен
  // как был (обратная совместимость — такой снимок и рисуется без строки,
  // как его выдали; labBlankContent решает так же). Строка есть — обязана
  // совпасть с записью; у не-редакции её не бывает вовсе.
  final correction = snapshot['correction'];
  if (correction != null && !_same(correction, labBlankCorrection(r))) {
    out.add('редакция');
  }
  if (snapshot['conclusion'] != r.conclusion) out.add('заключение');
  if (!_same(snapshot['signers'], labBlankSigners(r))) out.add('подписанты');
  // Поля шапки (сверка 09.12.2026) — как строка редакции: нет ключа —
  // снимок выдан до них или шапки нет, сверять не с чем. Есть — каждое
  // внесённое лабораторией значение обязано совпасть с записью (адрес — из
  // карты на момент выдачи, его законно не сверяют, как и карту).
  final header = snapshot['header'];
  if (header != null && !labSnapshotHeaderOk(header, r)) out.add('шапка');
  // Дополнительные подписи шаблона: их состав задаёт шаблон версии, а ФИО
  // директора — реквизиты клиники (их, как и шапку клиники, не с чем
  // сверить). Сверяется форма: только подписи «не исполнителя и не
  // утвердившего» и ФИО — только у «Директора». Иначе изменённый клиент
  // дописал бы в выдачу «Главный врач: Подставной» под настоящим номером.
  final signLines = snapshot['sign_lines'];
  if (signLines != null && !labSnapshotSignLinesOk(signLines)) {
    out.add('подписи шаблона');
  }

  // Значения — по коду, независимо от раздела (разделы и порядок — из
  // шаблона версии, а сверяется содержание).
  final expected = <String, AnalysisValue>{};
  for (final v in _valuesOf(r)) {
    if (v.hasValue) expected.putIfAbsent(v.code, () => v);
  }
  final stored = <String, Map<String, dynamic>>{};
  var duplicateRow = false;
  final sections = snapshot['sections'];
  for (final s in sections is List ? sections : const <Object?>[]) {
    final rows = sub(s)['rows'];
    for (final row in rows is List ? rows : const <Object?>[]) {
      final m = sub(row);
      if (m['not_measured'] == true) continue;
      final code = '${m['code'] ?? ''}';
      if (stored.containsKey(code)) duplicateRow = true;
      stored[code] = m;
    }
  }
  var valuesOk =
      !duplicateRow &&
      stored.length == expected.length &&
      stored.keys.every(expected.containsKey);
  if (valuesOk) {
    for (final e in expected.entries) {
      final want = _rowOf(e.value);
      final got = stored[e.key]!;
      for (final k in const ['result', 'unit', 'norm', 'flag', 'note']) {
        if (!_same(got[k], want[k])) valuesOk = false;
      }
      // Название из значения — сверяется; пустое в значении бланк берёт из
      // шаблона, и сверять его здесь не с чем.
      if (e.value.name.trim().isNotEmpty && got['name'] != want['name']) {
        valuesOk = false;
      }
    }
  }
  if (!valuesOk) out.add('значения');
  return out;
}

/// Поля шапки снимка [header] согласны с записью [r] (ревью сверки
/// 09.12.2026): список карт; ключ — известное поле шапки (не «Биоматериал»,
/// без повторов), подпись — его подпись из справочника; внесённое
/// лабораторией значение — ровно как в записи. «Адрес» — из карты на
/// момент выдачи (как и карту, его законно не сверяют). Поле записи, которого
/// в снимке нет, не отказ: снимок печатает поля, которые просит шаблон
/// версии, а не всё, что лежит в записи (выпавшее поле — недостача, а не
/// подставленное слово).
bool labSnapshotHeaderOk(Object? header, AnalysisRecord r) {
  if (header is! List) return false;
  final seen = <String>{};
  for (final e in header) {
    if (e is! Map) return false;
    final key = e['key'];
    if (key is! String ||
        key == 'material' ||
        !kLabHeaderFieldLabels.containsKey(key) ||
        !seen.add(key)) {
      return false;
    }
    if (e['label'] != kLabHeaderFieldLabels[key]) return false;
    if (e.keys.any((k) => k != 'key' && k != 'label' && k != 'value')) {
      return false;
    }
    final value = e['value'];
    if (value != null && value is! String) return false;
    if (key != kLabHeaderAddress && value != _blankOrNull(r.header[key])) {
      return false;
    }
  }
  return true;
}

/// Дополнительные подписи снимка [lines] — правильной формы (см.
/// [labSnapshotMismatches]).
bool labSnapshotSignLinesOk(Object? lines) {
  if (lines is! List) return false;
  for (final e in lines) {
    if (e is! Map) return false;
    final label = e['label'];
    if (label is! String ||
        label.trim().isEmpty ||
        labSignLabelIsPerformer(label) ||
        labSignLabelIsApprover(label)) {
      return false;
    }
    if (e.keys.any((k) => k != 'label' && k != 'name')) return false;
    final name = e['name'];
    if (name != null &&
        (name is! String || !label.toLowerCase().contains('директор'))) {
      return false;
    }
  }
  return true;
}

/// Глубокое равенство значений снимка (карты, списки, числа: 1 и 1.0 —
/// одно, как их отдаёт Firestore после записи).
bool _same(Object? a, Object? b) {
  if (a is num && b is num) return a == b;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !_same(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Название бланка: имя вида из шаблона версии (не `paper_title` — там
/// опечатки бумажного бланка), без шаблона — название из записи.
String _title(AnalysisType? template, AnalysisRecord record) {
  final t = template?.name.trim() ?? '';
  return t.isNotEmpty ? t : record.analysisType.trim();
}

/// Значения результата — плоским списком: у панели — показатели, у
/// одиночного — снимок значения (или строка результата, если снимка нет).
List<AnalysisValue> _valuesOf(AnalysisRecord r) {
  if (r.isPanel) return r.results;
  final single = r.resultValue;
  if (single != null) return <AnalysisValue>[single];
  final text = r.result?.trim() ?? '';
  if (text.isEmpty) return const <AnalysisValue>[];
  return <AnalysisValue>[
    AnalysisValue(
      code: r.analysisTypeId ?? '',
      name: r.analysisType,
      text: text,
    ),
  ];
}

/// Строки бланка по разделам в порядке шаблона.
///
/// Порядок: строки без раздела, затем разделы в порядке `sections` шаблона,
/// затем разделы, которых в списке нет (строка ссылается на удалённый
/// раздел), и последней — группа [kLabBlankOtherSection]. Без шаблона —
/// одна группа без названия в порядке записи.
List<Map<String, dynamic>> labBlankSections(
  AnalysisRecord record,
  AnalysisType? template,
) {
  final values = _valuesOf(record);
  if (template == null) {
    final rows = [
      for (final v in values)
        if (v.hasValue) _rowOf(v),
    ];
    return rows.isEmpty
        ? const <Map<String, dynamic>>[]
        : <Map<String, dynamic>>[
            <String, dynamic>{'rows': rows},
          ];
  }
  final components = template.isPanel
      ? template.components
      : <AnalysisComponent>[singleLabComponent(template)];
  final byCode = <String, AnalysisValue>{};
  for (final v in values) {
    byCode.putIfAbsent(v.code, () => v);
  }
  final used = <String>{};
  // Ключ группы — название раздела; '' — без раздела.
  final groups = <String, List<Map<String, dynamic>>>{'': []};
  for (final s in template.sections) {
    final name = s.trim();
    if (name.isNotEmpty) groups.putIfAbsent(name, () => []);
  }
  for (final c in components) {
    final key = c.section?.trim() ?? '';
    final v = byCode[c.code];
    if (v != null) used.add(c.code);
    groups
        .putIfAbsent(key, () => [])
        .add(
          v != null && v.hasValue
              ? _rowOf(v, fallbackName: c.name)
              : _notMeasuredRow(c),
        );
  }
  final others = [
    for (final v in values)
      if (!used.contains(v.code) && v.hasValue) _rowOf(v),
  ];
  if (others.isNotEmpty) groups[kLabBlankOtherSection] = others;
  return <Map<String, dynamic>>[
    for (final e in groups.entries)
      if (e.value.isNotEmpty)
        <String, dynamic>{if (e.key.isNotEmpty) 'name': e.key, 'rows': e.value},
  ];
}

/// Строка бланка по значению [v] — всё уже словами, как печатается.
Map<String, dynamic> _rowOf(AnalysisValue v, {String? fallbackName}) {
  final name = v.name.trim().isNotEmpty ? v.name.trim() : (fallbackName ?? '');
  return _compact(<String, dynamic>{
    'code': v.code,
    'name': name,
    'result': labPrintedResult(v),
    'unit': _blankOrNull(v.unit),
    // Норма — из снимка значения (утверждённая версия на момент ввода).
    'norm': _blankOrNull(v.refLabel),
    'flag': v.flag,
    // Почему значение не оценено («оценка невозможна: пол не указан»).
    'note': v.unevaluatedNote,
  });
}

Map<String, dynamic> _notMeasuredRow(AnalysisComponent c) =>
    _compact(<String, dynamic>{
      'code': c.code,
      'name': c.name.trim(),
      'unit': _blankOrNull(c.unit),
      'not_measured': true,
    });

/// Значение для печати: квалификатор сохраняется («<0,10»), десятичная
/// запятая (PLAN §2.5 — бланк на русском), слово вместо числа — как есть.
String? labPrintedResult(AnalysisValue v) {
  final s = labResultString(v);
  if (s == null) return null;
  return v.value != null ? s.replaceAll('.', ',') : s;
}

/// Момент → «ДД.ММ.ГГГГ ЧЧ:ММ» по Бишкеку ([labMomentLabel] — то же время,
/// что в рабочих списках лаборатории); `null` — момента нет, и в снимке нет
/// ключа (на бланке — «не отмечено» словами).
String? labDateTimeLabel(DateTime? t) => t == null ? null : labMomentLabel(t);

/// Дата «ДД.ММ.ГГГГ» по Бишкеку.
String labDateLabel(DateTime t) {
  final b = t.toUtc().add(kClinicUtcOffset);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(b.day)}.${two(b.month)}.${b.year}';
}

/// Полных лет на дату [at]; `null` — неизвестна дата рождения или дата
/// исследования.
int? _ageAt(DateTime? birth, DateTime? at) {
  if (birth == null || at == null) return null;
  final d = at.toUtc().add(kClinicUtcOffset);
  var years = d.year - birth.year;
  if (d.month < birth.month || (d.month == birth.month && d.day < birth.day)) {
    years--;
  }
  return years < 0 ? null : years;
}

DateTime? _dayOf(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  if (m == null) return null;
  // Полдень по Бишкеку — чтобы перевод в UTC не сдвинул день.
  return DateTime.utc(
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.parse(m.group(3)!),
    6,
  );
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String? _blankOrNull(String? s) {
  final t = s?.trim() ?? '';
  return t.isEmpty ? null : t;
}

/// Ключи со значением `null` (и пустые строки) не пишутся: «нет ключа» на
/// бланке читается как «не указано» — словами, а не пустой строкой.
Map<String, dynamic> _compact(Map<String, dynamic> m) => <String, dynamic>{
  for (final e in m.entries)
    if (e.value != null && !(e.value is String && (e.value as String).isEmpty))
      e.key: e.value,
};

// ─────────────────────────────────────────────────────────────────────────────
// Простой режим бланка (модуль `lab_blank`, решение владельца 16.12.2026)
// ─────────────────────────────────────────────────────────────────────────────

/// Ключ снимка: бланк простого режима — без процесса (взятие, проверка,
/// утверждение) и с нормами справочника. Его читает [labBlankContent]:
/// нормы и отклонения печатаются, строки дат процесса — нет.
const String kLabBlankSimpleKey = 'simple';

/// Снимок бланка простого режима: тот же [labBlankSnapshot] по шаблону
/// СПРАВОЧНИКА [template] (не версии норм — её в простом режиме нет), но
///  * подписант один — исполнитель, тот, кто печатает (в простом режиме
///    вносит и выдаёт один человек; «Утвердил» на бумаге было бы неправдой);
///  * из дат — только дата исследования из записи;
///  * статуса нет (у записи прежней формы его нет).
/// Нормы и флаги — из значений самой записи: их при вводе поставила панель по
/// нормам справочника.
Map<String, dynamic> labBlankSimpleSnapshot({
  required AnalysisRecord record,
  required AnalysisType template,
  required LabBlankPatient patient,
  required PdfBrand brand,
  String? shortCode,
  String? performerUid,
  String? performerName,
  String? performerPosition,
}) {
  final s = labBlankSnapshot(
    record: record,
    template: template,
    patient: patient,
    brand: brand,
    shortCode: shortCode,
  );
  s[kLabBlankSimpleKey] = true;
  s.remove('status');
  s['dates'] = _compact(<String, dynamic>{
    'performed': labIsoDayLabel(record.date),
  });
  s['signers'] = <Map<String, dynamic>>[
    _compact(<String, dynamic>{
      'role': 'performer',
      'label': 'Исполнитель',
      'uid': _blankOrNull(performerUid),
      'name': _blankOrNull(performerName),
      'position': _blankOrNull(performerPosition),
    }),
  ];
  return s;
}

/// `2026-12-16` → `16.12.2026`; не дата — как есть.
String labIsoDayLabel(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso.trim());
  return m == null ? iso.trim() : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
