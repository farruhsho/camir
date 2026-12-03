/// Утверждение версии норм — чистая логика (без Firestore).
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ РЕПОЗИТОРИЯ. Пакет утверждения — две записи, которые
/// правила проверяют поле за полем (контракт L3), и ошибка в имени поля
/// означает отказ заведующему, у которого есть все права. Без эмулятора это
/// не проверить — поэтому записи собирает функция [buildApprovalWrites], а
/// тест сверяет её вывод с контрактом ключ за ключом. Так же здесь —
/// предупреждения утверждающему ([approvalWarnings]), запреты
/// ([approvalBlockers]), статус вида ([typeApprovalStatus]) и список
/// изменений черновика после версии ([describeDraftChanges]).
library;

import '../../analysis_types/domain/analysis_component.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../analysis_types/domain/template_validation.dart';
import 'analysis_type_version.dart';

/// Отказ утвердить — текст для человека, уже по-русски.
class ApprovalException implements Exception {
  const ApprovalException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Две записи пакета утверждения (L3): создание версии и перевод
/// `current_version` у вида. Записываются ОДНИМ пакетом — правила создания
/// версии смотрят на вид через `getAfter`, а правка вида — на версию.
class ApprovalWrites {
  const ApprovalWrites({
    required this.typeId,
    required this.version,
    required this.versionId,
    required this.versionDoc,
    required this.typeUpdate,
  });

  final String typeId;

  /// Номер новой версии N = (текущая или 0) + 1.
  final int version;

  /// `<typeId>__v<N>`.
  final String versionId;

  /// Документ `analysis_type_versions/<versionId>` — ровно
  /// [kVersionDocKeys].
  final Map<String, dynamic> versionDoc;

  /// Правка `analysis_types/<typeId>` — ровно `current_version`,
  /// `current_version_id`, `updated_by`, `updated_at`: правила ветки
  /// утверждающего не пускают ничего сверх этого (и редактор справочника не
  /// может тронуть эти два поля сам).
  final Map<String, dynamic> typeUpdate;
}

/// Собирает пакет утверждения.
///
/// [currentVersion] — `current_version` вида ДО утверждения (`null` — версий
/// не было). [snapshot] — `draftSnapshotMap` черновика, который утверждающий
/// видел. [serverTime] — `FieldValue.serverTimestamp()` в приложении (правила
/// требуют `approved_at == request.time`), в тесте — любая метка.
///
/// Всё, что правила проверят, проверяется и здесь, словами: иначе человек
/// получил бы «Недостаточно прав» и не узнал, что поправить.
ApprovalWrites buildApprovalWrites({
  required String typeId,
  required String clinicId,
  required int? currentVersion,
  required Map<String, dynamic> snapshot,
  required String refSource,
  required String refSourceKind,
  required String changeNote,
  required String approverUid,
  required String approverName,
  required Object serverTime,
}) {
  if (typeId.isEmpty || typeId.contains('/')) {
    throw const ApprovalException('Вид анализа не определён.');
  }
  if (clinicId.isEmpty) {
    throw const ApprovalException('Клиника сессии не определена.');
  }
  if (approverUid.isEmpty) {
    throw const ApprovalException('Вход не выполнен — утверждать некому.');
  }
  if (currentVersion != null && currentVersion < 1) {
    throw ApprovalException(
      'У вида записан неверный номер версии ($currentVersion) — утверждение '
      'остановлено, сообщите администратору.',
    );
  }
  final source = refSource.trim();
  if (source.length < kRefSourceMin) {
    throw const ApprovalException(
      'Укажите источник норм: название документа, номер лота или версию '
      '(не короче $kRefSourceMin знаков).',
    );
  }
  if (source.length > kRefSourceMax) {
    throw const ApprovalException(
      'Источник норм длиннее $kRefSourceMax знаков — сократите.',
    );
  }
  if (!kRefSourceKinds.containsKey(refSourceKind)) {
    throw const ApprovalException('Выберите вид источника норм.');
  }
  final note = changeNote.trim();
  if (note.length > kChangeNoteMax) {
    throw const ApprovalException(
      'Примечание к версии длиннее $kChangeNoteMax знаков — сократите.',
    );
  }
  final name = approverName.trim();
  if (name.isEmpty) {
    throw const ApprovalException(
      'В вашем профиле не указано ФИО. Имя утвердившего стоит в версии и на '
      'бланках — без него утверждать нельзя. Попросите администратора '
      'вписать ФИО в «Сотрудниках».',
    );
  }
  if (name.length > kApproverNameMax) {
    throw const ApprovalException(
      'ФИО в профиле длиннее $kApproverNameMax знаков — версия его не примет.',
    );
  }

  final n = (currentVersion ?? 0) + 1;
  final id = versionDocId(typeId, n);
  return ApprovalWrites(
    typeId: typeId,
    version: n,
    versionId: id,
    versionDoc: <String, dynamic>{
      'clinic_id': clinicId,
      'analysis_type_id': typeId,
      'version': n,
      'snapshot': snapshot,
      'ref_source': source,
      'ref_source_kind': refSourceKind,
      'change_note': note,
      'approved_by': approverUid,
      'approved_by_name': name,
      'approved_at': serverTime,
    },
    typeUpdate: <String, dynamic>{
      'current_version': n,
      'current_version_id': id,
      'updated_by': approverUid,
      'updated_at': serverTime,
    },
  );
}

/// Почему утверждение надо остановить, если вид в базе уже не тот, что видел
/// утверждающий (`null` — тот же).
///
/// Читается в транзакции прямо перед записью. Две гонки:
///  * версию N+1 утвердил другой сотрудник, пока этот смотрел черновик, —
///    тогда «его» N+1 стала бы N+2 без его ведома;
///  * черновик правили, пока он смотрел, — тогда в версию со ЕГО именем
///    легли бы нормы, которых он не видел.
String? approvalConflict({
  required AnalysisType viewed,
  required AnalysisType fresh,
}) {
  if (fresh.currentVersion != viewed.currentVersion) {
    final was = viewed.currentVersion;
    final now = fresh.currentVersion;
    return 'Пока вы смотрели черновик, '
        '${now == null ? 'утверждённая версия пропала' : 'утверждена версия $now'}'
        '${was == null ? '' : ' (вы видели версию $was)'}. Откройте вид '
        'заново и проверьте нормы — ничего не записано.';
  }
  if (draftDiffersFromVersion(fresh, draftSnapshotMap(viewed))) {
    return 'Пока вы смотрели, черновик этого вида изменили в справочнике. '
        'Откройте вид заново и проверьте нормы — ничего не записано.';
  }
  if (fresh.archived) {
    return 'Вид отправили в архив — утверждать его нормы нельзя. Ничего не '
        'записано.';
  }
  return null;
}

/// Итог шага транзакции утверждения: либо записи, либо отказ словами.
///
/// ЗАЧЕМ ЗНАЧЕНИЕ, А НЕ ИСКЛЮЧЕНИЕ. На Flutter web (единственная сборка)
/// исключение, брошенное ВНУТРИ обработчика `runTransaction`, возвращается
/// из JS-обёртки нетипизированной ошибкой: `on ApprovalException` его не
/// ловил, и вместо «Пока вы смотрели черновик, утверждена версия 1…»
/// заведующий видел «Проверьте доступ и соединение» — на каждом повторе.
/// Значение, возвращённое обработчиком, cloud_firestore отдаёт в Dart как
/// есть; исключение бросается уже ПОСЛЕ транзакции.
class ApprovalTxOutcome {
  const ApprovalTxOutcome.refused(String this.refusal) : writes = null;
  const ApprovalTxOutcome.ready(ApprovalWrites this.writes) : refusal = null;

  final String? refusal;
  final ApprovalWrites? writes;
}

/// Шаг транзакции утверждения по прочитанным в ней документам: вид
/// [typeData] (`null` — нет) и профиль утверждающего [staffData].
///
/// Имя утвердившего берётся из ПРОФИЛЯ, прочитанного в той же транзакции
/// (`full_name.trim()`), а не из входа: правила сверяют `approved_by_name`
/// с живым профилем, и ФИО, переименованное администратором после входа,
/// иначе давало бы отказ «Недостаточно прав».
ApprovalTxOutcome planApprovalTransaction({
  required AnalysisType viewed,
  required String typeId,
  required Map<String, dynamic>? typeData,
  required Map<String, dynamic>? staffData,
  required String clinicId,
  required String approverUid,
  required String refSource,
  required String refSourceKind,
  required String changeNote,
  required Object serverTime,
}) {
  if (typeData == null) {
    return const ApprovalTxOutcome.refused(
      'Вид анализа не найден в справочнике.',
    );
  }
  if ((typeData['clinic_id'] ?? '') != clinicId) {
    return const ApprovalTxOutcome.refused(
      'Вид анализа принадлежит другой клинике — утверждать его нельзя.',
    );
  }
  final fresh = AnalysisType.fromMap(<String, dynamic>{
    ...typeData,
    'id': typeId,
  });
  final conflict = approvalConflict(viewed: viewed, fresh: fresh);
  if (conflict != null) return ApprovalTxOutcome.refused(conflict);
  final name = staffData?['full_name'];
  try {
    return ApprovalTxOutcome.ready(
      buildApprovalWrites(
        typeId: typeId,
        clinicId: clinicId,
        currentVersion: fresh.currentVersion,
        snapshot: draftSnapshotMap(fresh),
        refSource: refSource,
        refSourceKind: refSourceKind,
        changeNote: changeNote,
        approverUid: approverUid,
        approverName: name is String ? name : '',
        serverTime: serverTime,
      ),
    );
  } on ApprovalException catch (e) {
    return ApprovalTxOutcome.refused(e.message);
  }
}

// ── Что утверждающий должен увидеть словами ────────────────────────────────

/// Строка бланка, у которой утверждаются единица и норма. У панели — каждый
/// показатель; у одиночного вида — сам вид.
class ApprovalRow {
  const ApprovalRow({
    required this.code,
    required this.name,
    required this.valueType,
    this.unit,
    this.decimals,
    this.refs = const <RefRule>[],
    this.options = const <String>[],
    this.normalOptions = const <String>[],
    this.formula,
    this.paperLabel,
    this.printLabel,
    this.section,
  });

  final String code;
  final String name;
  final String valueType;
  final String? unit;

  /// Знаков после запятой (`null` — у одиночного вида не задаётся).
  final int? decimals;
  final List<RefRule> refs;
  final List<String> options;
  final List<String> normalOptions;
  final String? formula;
  final String? paperLabel;
  final String? printLabel;
  final String? section;

  bool get _numeric =>
      valueType == kValueNumber || valueType == kValueCalculated;

  /// Есть ли у строки норма, по которой ставится флаг: граница НОРМЫ у
  /// числа ([RefRule.hasRange] — тот же признак, по которому оценка
  /// результата ставит «норма»), нормальные ответы у выбора. Текст флага не
  /// получает никогда.
  bool get hasFlaggableNorm {
    if (_numeric) return refs.any((r) => r.hasRange);
    if (kOptionValueTypes.contains(valueType)) return normalOptions.isNotEmpty;
    return false;
  }

  /// Есть правило только с критической границей, без нормы: по нему будет
  /// «критически высокий/низкий» за границей и НИКОГДА «норма».
  ///
  /// Раньше такая строка попадала в «нет нормы — флаг ставиться не будет»,
  /// а оценка ставила по ней «норма» любому числу ниже границы. Теперь
  /// оценка «норма» не ставит, а экран говорит, что критический флаг будет.
  bool get hasCriticalOnlyRule =>
      _numeric && refs.any((r) => !r.hasRange && r.hasCritical);

  /// Есть ли у строки хоть какая-то норма — для флага или только для печати.
  bool get hasAnyNorm =>
      hasFlaggableNorm ||
      refs.any((r) => (r.refText ?? '').trim().isNotEmpty) ||
      (printLabel ?? '').trim().isNotEmpty;

  bool get unitMissing => _numeric && (unit ?? '').trim().isEmpty;

  /// Числовые нормы заданы, но каждая — только для одного пола: пациенту
  /// без пола в карте оценка невозможна (`pickRefRule` не подставит чужую).
  bool get sexOnlyNorms {
    if (!_numeric) return false;
    final numeric = refs.where((r) => r.hasRange);
    return numeric.isNotEmpty && numeric.every((r) => r.sex != null);
  }
}

/// Строки вида в порядке бланка.
List<ApprovalRow> approvalRows(AnalysisType t) {
  if (t.isPanel) {
    return <ApprovalRow>[
      for (final c in t.components)
        ApprovalRow(
          code: c.code,
          name: c.name,
          valueType: c.valueType,
          unit: c.unit,
          decimals: c.decimals,
          refs: c.refs,
          options: c.answerOptions,
          normalOptions: c.normalOptions,
          formula: c.formula,
          paperLabel: c.paperLabel,
          printLabel: c.printLabel,
          section: c.section,
        ),
    ];
  }
  if (t.isQualitative) {
    // Качественный вид: ответ из вариантов, нормальных ответов у вида нет —
    // флаг по нему не ставится.
    return <ApprovalRow>[
      ApprovalRow(
        code: '',
        name: t.name,
        valueType: kValueChoice,
        options: t.options,
      ),
    ];
  }
  final rule = t.legacyRule;
  return <ApprovalRow>[
    ApprovalRow(
      code: '',
      name: t.name,
      valueType: kValueNumber,
      unit: t.unit,
      refs: rule == null ? const <RefRule>[] : <RefRule>[rule],
    ),
  ];
}

/// «у 1 показателя», «у 3 показателей», «у 21 показателя».
String rowsCountPhrase(int n) {
  final mod10 = n % 10;
  final mod100 = n % 100;
  final word = (mod10 == 1 && mod100 != 11) ? 'показателя' : 'показателей';
  return 'у $n $word';
}

/// Предупреждения утверждающему — НЕ запрет: утверждается ровно то, что в
/// черновике, но человек должен видеть, что из этого следует.
///
/// Требование PLAN — не придумывать нормы, а не «запретить версию без
/// нормы»: у мочи «Количество 40–50 мл» — требование к пробе, а не норма, и
/// специалист вправе оставить строку без нормы. Тогда флаг по ней не
/// ставится — и это говорится заранее, а не обнаруживается на бланке.
List<String> approvalWarnings(AnalysisType draft) {
  final rows = approvalRows(draft);
  // Строка только с критической границей — не «без нормы»: критический
  // флаг по ней ставится, и сказать «флага не будет» было бы неправдой.
  final noNorm = rows
      .where((r) => !r.hasAnyNorm && !r.hasCriticalOnlyRule)
      .length;
  final criticalOnly = rows.where((r) => r.hasCriticalOnlyRule).length;
  final textOnly = rows
      .where((r) => r.hasAnyNorm && !r.hasFlaggableNorm)
      .length;
  final noUnit = rows.where((r) => r.unitMissing).length;
  final sexOnly = rows.where((r) => r.sexOnlyNorms).length;
  final noOptions = rows
      .where(
        (r) => kOptionValueTypes.contains(r.valueType) && r.options.isEmpty,
      )
      .length;
  return <String>[
    if (draft.isQualitative)
      'Качественный вид: нормальные ответы у него не задаются — флаг '
          '«выше/ниже нормы» по нему ставиться не будет.',
    if (noNorm > 0 && !draft.isQualitative)
      '${_cap(rowsCountPhrase(noNorm))} нет нормы — флаг для '
          '${noNorm == 1 ? 'него' : 'них'} ставиться не будет.',
    if (criticalOnly > 0) criticalOnlyWarning(criticalOnly),
    if (textOnly > 0)
      '${_cap(rowsCountPhrase(textOnly))} норма только словами — на бланке '
          'она будет, а флаг «выше/ниже нормы» ставиться не будет.',
    if (noUnit > 0)
      '${_cap(rowsCountPhrase(noUnit))} не указана единица — в колонке '
          '«Ед.» бланка будет пусто.',
    if (sexOnly > 0)
      '${_cap(rowsCountPhrase(sexOnly))} числовые нормы заданы только по '
          'полу — пациенту без пола в карте оценка будет невозможна.',
    if (noOptions > 0)
      '${_cap(rowsCountPhrase(noOptions))} с выбором ответа нет вариантов — '
          'внести такой результат будет не из чего.',
  ];
}

/// Предупреждение о строках, у которых заданы только критические границы
/// ([ApprovalRow.hasCriticalOnlyRule]) — ровно то, что сделает оценка
/// результата (`lab_values.dart`).
String criticalOnlyWarning(int n) =>
    '${_cap(rowsCountPhrase(n))} нормы нет, заданы только критические '
    'границы — «норма» и «выше/ниже нормы» ставиться не будут, только '
    '«критически высокий/низкий» за границей.';

/// Почему черновик утверждать НЕЛЬЗЯ (пусто — можно).
///
/// Только то, что делает версию негодной как шаблон: ошибки шаблона
/// (`validateTemplate` — та же проверка, что у редактора справочника) и
/// архивный вид. Отсутствие нормы или единицы запретом НЕ является — см.
/// [approvalWarnings].
List<String> approvalBlockers(AnalysisType draft) => <String>[
  if (draft.archived)
    'Вид в архиве: сначала верните его из архива в «Справочнике анализов».',
  ...validateTemplate(draft),
];

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

// ── Статус вида ────────────────────────────────────────────────────────────

/// Состояние норм вида для списка на экране.
enum TypeApprovalKind {
  /// Утверждённой версии нет — флаг и норма не ставятся.
  draftOnly,

  /// Черновик совпадает с действующей версией.
  approved,

  /// После действующей версии черновик меняли — действует версия, а не
  /// черновик.
  changedAfterApproval,

  /// Версия у вида записана, но её документ не прочитан (загрузка или сбой):
  /// сравнить черновик не с чем — это НЕ «утверждено» и не «черновик».
  versionUnknown,
}

/// Статус [draft] при действующей версии [current] (`null` — не загружена
/// или её нет).
TypeApprovalKind typeApprovalStatus(
  AnalysisType draft,
  AnalysisTypeVersion? current,
) {
  if (draft.currentVersion == null) return TypeApprovalKind.draftOnly;
  if (current == null || current.version != draft.currentVersion) {
    return TypeApprovalKind.versionUnknown;
  }
  return draftDiffersFromVersion(draft, current.snapshot)
      ? TypeApprovalKind.changedAfterApproval
      : TypeApprovalKind.approved;
}

// ── Что изменилось после версии ────────────────────────────────────────────

/// Изменения черновика [draft] относительно снимка версии [version] —
/// строками для утверждающего. Пусто — черновик совпадает с версией.
///
/// Сравнивается то же, что входит в снимок (`draftSnapshotMap`): правка
/// «как на бумаге» и тумблер «включён» изменением шаблона не считаются.
List<String> describeDraftChanges(
  AnalysisType draft,
  AnalysisTypeVersion version,
) {
  if (!draftDiffersFromVersion(draft, version.snapshot)) return const [];
  final before = version.type;
  final out = <String>[];
  if (before.name.trim() != draft.name.trim()) {
    out.add('Название: «${before.name}» → «${draft.name}»');
  }
  if (before.resultType != draft.resultType) {
    out.add(
      'Вид результата: ${before.resultTypeLabel} → ${draft.resultTypeLabel}',
    );
  }
  final a = {for (final r in approvalRows(before)) _rowKey(r): r};
  final b = {for (final r in approvalRows(draft)) _rowKey(r): r};
  for (final e in b.entries) {
    final old = a[e.key];
    if (old == null) {
      out.add('Добавлен показатель «${e.value.name}»');
      continue;
    }
    final diff = _rowDiff(old, e.value);
    if (diff.isNotEmpty) out.add('«${e.value.name}»: ${diff.join('; ')}');
  }
  for (final e in a.entries) {
    if (!b.containsKey(e.key)) out.add('Убран показатель «${e.value.name}»');
  }
  final orderA = [
    for (final r in approvalRows(before))
      if (b.containsKey(_rowKey(r))) _rowKey(r),
  ];
  final orderB = [
    for (final r in approvalRows(draft))
      if (a.containsKey(_rowKey(r))) _rowKey(r),
  ];
  if (orderA.join('|') != orderB.join('|')) {
    out.add('Изменён порядок строк бланка');
  }
  if (out.isEmpty) {
    // Отличие есть (draftDiffersFromVersion), но не в единицах, нормах и
    // строках: шапка, разделы, подписи, варианты качественного вида.
    out.add(
      'Изменено оформление бланка (шапка, разделы, подписи, заголовок или '
      'материал); единицы и нормы показателей прежние',
    );
  }
  return out;
}

/// Ключ строки для сравнения: код показателя; у одиночного вида строка
/// одна и без кода — её ключ постоянный, иначе смена названия выглядела бы
/// как «убран и добавлен».
String _rowKey(ApprovalRow r) => r.code.isEmpty ? '#' : r.code;

List<String> _rowDiff(ApprovalRow a, ApprovalRow b) {
  String unit(String? u) => (u ?? '').trim().isEmpty ? 'не указана' : u!.trim();
  String norms(ApprovalRow r) {
    final parts = [for (final x in r.refs) refRuleSummary(x)];
    if (r.normalOptions.isNotEmpty) {
      parts.add('норма: ${r.normalOptions.join(', ')}');
    }
    return parts.isEmpty ? 'нет' : parts.join(' · ');
  }

  return <String>[
    if (a.name.trim() != b.name.trim()) 'название «${a.name}» → «${b.name}»',
    if (a.valueType != b.valueType)
      'вид значения ${kValueTypeLabels[a.valueType] ?? a.valueType} → '
          '${kValueTypeLabels[b.valueType] ?? b.valueType}',
    if (unit(a.unit) != unit(b.unit))
      'единица ${unit(a.unit)} → ${unit(b.unit)}',
    if (a.decimals != b.decimals)
      'знаков после запятой ${a.decimals ?? '—'} → ${b.decimals ?? '—'}',
    if (norms(a) != norms(b)) 'норма ${norms(a)} → ${norms(b)}',
    if ((a.printLabel ?? '') != (b.printLabel ?? ''))
      'текст нормы для бланка «${a.printLabel ?? ''}» → '
          '«${b.printLabel ?? ''}»',
    if (a.options.join('|') != b.options.join('|'))
      'варианты ответа ${a.options.isEmpty ? 'нет' : a.options.join(', ')} → '
          '${b.options.isEmpty ? 'нет' : b.options.join(', ')}',
    if ((a.formula ?? '') != (b.formula ?? ''))
      'формула «${a.formula ?? ''}» → «${b.formula ?? ''}»',
    if ((a.section ?? '') != (b.section ?? ''))
      'раздел «${a.section ?? ''}» → «${b.section ?? ''}»',
  ];
}

/// Правило нормы одной строкой — для списка изменений и истории: кому,
/// границы (со строгостью), словами и критические границы. Пусто у правила
/// не бывает: правило без всего отклоняет `validateRefRule`.
String refRuleSummary(RefRule r) {
  final parts = <String>[
    if (r.rangeLabel.isNotEmpty) r.rangeLabel,
    if ((r.refText ?? '').trim().isNotEmpty) '«${r.refText!.trim()}»',
    if (r.criticalLow != null) 'критически ≤ ${_n(r.criticalLow!)}',
    if (r.criticalHigh != null) 'критически ≥ ${_n(r.criticalHigh!)}',
  ];
  final body = parts.isEmpty ? 'без границ' : parts.join(', ');
  return r.audienceLabel == 'для всех' ? body : '${r.audienceLabel}: $body';
}

String _n(num v) {
  final s = v.toString();
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

// ── Тексты истории и статуса ───────────────────────────────────────────────

/// «04.12.2026 10:15» по времени устройства; `null` — словами, а не «сейчас».
String approvalMomentLabel(DateTime? at) {
  if (at == null) return 'время ещё не подтверждено сервером';
  final l = at.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(l.day)}.${two(l.month)}.${l.year} '
      '${two(l.hour)}:${two(l.minute)}';
}

/// Кто и когда утвердил: «Иванова А. Б. · 04.12.2026 10:15». Имени нет в
/// документе (старый или повреждённый) — так и сказано.
String versionApproverLine(AnalysisTypeVersion v) {
  final who = v.approvedByName.trim().isEmpty
      ? 'имя утвердившего не записано'
      : v.approvedByName.trim();
  return '$who · ${approvalMomentLabel(v.approvedAt)}';
}

/// Источник норм версии: «Инструкция к набору реагентов (вкладыш) — HUMA FIA,
/// лот 2311».
String versionSourceLine(AnalysisTypeVersion v) {
  final src = v.refSource.trim().isEmpty
      ? 'документ не записан'
      : v.refSource.trim();
  return '${v.refSourceKindLabel} — $src';
}

/// Статус вида одной строкой для списка.
String typeStatusLabel(
  TypeApprovalKind kind,
  AnalysisType draft, {
  bool versionFailed = false,
}) {
  final n = draft.currentVersion;
  return switch (kind) {
    TypeApprovalKind.draftOnly => 'Черновик — нормы не утверждены',
    TypeApprovalKind.approved => 'Утверждена версия $n',
    TypeApprovalKind.changedAfterApproval =>
      'Черновик изменён после версии $n — действует версия $n',
    TypeApprovalKind.versionUnknown =>
      versionFailed
          ? 'Версия $n не прочитана — состояние норм неизвестно'
          : 'Версия $n · загружается…',
  };
}
