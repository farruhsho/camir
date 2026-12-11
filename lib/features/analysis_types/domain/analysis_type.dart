import 'analysis_component.dart';
import 'ref_rule.dart';

/// Вид результата анализа.
///
/// `qualitative` — качественный (выбор из [AnalysisType.options], например
/// «положительно / отрицательно / сомнительно»); `quantitative` —
/// количественный (числовое значение с единицей [AnalysisType.unit] и
/// референсными границами [AnalysisType.refLow]/[AnalysisType.refHigh]).
const String kResultQualitative = 'qualitative';
const String kResultQuantitative = 'quantitative';

/// Панель — набор показателей в одном бланке (ОАК, биохимия печени,
/// коагулограмма). Значения хранятся списком, каждый со своим кодом, единицей и
/// референсом по полу и возрасту (см. [AnalysisComponent]).
const String kResultPanel = 'panel';

/// Значение вида результата → русская подпись (для выпадашек и карточек).
const Map<String, String> kResultTypeLabels = <String, String>{
  kResultQualitative: 'Качественный',
  kResultQuantitative: 'Количественный',
  kResultPanel: 'Панель показателей',
};

/// Варианты качественного результата по умолчанию (подставляются при создании
/// нового качественного типа — сотрудник может их отредактировать).
const List<String> kDefaultQualitativeOptions = <String>[
  'положительно',
  'отрицательно',
  'сомнительно',
];

/// Поля шапки бланка (`header_fields`), которые лаборатория заполняет при
/// внесении результата. Ключи — тот же список, что проверяют правила
/// Firestore; порядок — порядок в шапке. ФИО, дата рождения и пол пациента
/// сюда не входят: они берутся из карты, а не из шаблона.
const List<String> kLabHeaderFields = <String>[
  'referred_by',
  'institution',
  'registered_at',
  'material',
  'method',
  'analyzer',
  // «Адрес» пациента — с бланка сахара (фото 7). Берётся из карты при
  // выдаче, лаборатория его не вводит (сверка 09.12.2026). Строкой, а не
  // константой: сторож rules_modules_guard_test сверяет список с правилами
  // по тексту.
  'address',
];

/// Ключ поля шапки «Адрес» (из карты пациента).
const String kLabHeaderAddress = 'address';

/// Поля шапки, которые ВНОСИТ лаборатория при вводе результата
/// ([AnalysisRecord.header]): «Биоматериал» печатается из шаблона, «Адрес» —
/// из карты пациента.
const List<String> kLabHeaderEntered = <String>[
  'referred_by',
  'institution',
  'registered_at',
  'method',
  'analyzer',
];

/// Ключ поля шапки → подпись в редакторе и на бланке.
const Map<String, String> kLabHeaderFieldLabels = <String, String>{
  'referred_by': 'Кем направлен',
  'institution': 'Учреждение',
  'registered_at': 'Дата регистрации',
  'material': 'Биоматериал',
  'method': 'Метод',
  'analyzer': 'Анализатор',
  kLabHeaderAddress: 'Адрес',
};

/// Пределы полей шаблона бланка — те же, что проверяют правила Firestore у
/// `analysis_types` (контракт L2 фазы 2). Редактор проверяет их до записи,
/// чтобы сотрудник видел, ЧТО исправить, а не «Недостаточно прав».
const int kTypeCodeMax = 20;
const int kPaperTitleMax = 200;
const int kMaterialMax = 100;
const int kSectionsMax = 20;
const int kSectionNameMax = 100;
const int kHeaderFieldsMax = 12;
const int kSignersMax = 4;
const int kSignerMax = 60;

/// Сколько показателей принимает редактор в одной панели. Самый длинный
/// бумажный бланк — моча, 20 строк; ОАК «Цадмир» — 18.
const int kComponentsMax = 60;

/// Справочная запись «вид анализа» гематологического центра «Цадмир».
///
/// Простой immutable-класс с [fromMap]/[toMap] под коллекцию Firestore
/// `analysis_types` — без Dio/бэкенда. Ключи документа хранятся в snake_case
/// (`result_type`, `ref_low`, `ref_high`). Задаёт, как модуль «Анализы» вводит и
/// интерпретирует результат: качественный (выбор из [options]) или
/// количественный (число + [unit] и референс [refLow]…[refHigh]).
class AnalysisType {
  const AnalysisType({
    required this.id,
    required this.name,
    required this.resultType,
    this.options = const <String>[],
    this.unit,
    this.refLow,
    this.refHigh,
    this.components = const <AnalysisComponent>[],
    this.active = true,
    this.archived = false,
    this.archiveReason,
    this.code,
    this.paperTitle,
    this.material,
    this.sections = const <String>[],
    this.headerFields = const <String>[],
    this.signers = const <String>[],
    this.currentVersion,
    this.currentVersionId,
  });

  final String id;

  /// Название вида анализа (ОАК, АЛТ, HBSAg маркер …).
  final String name;

  /// [kResultQualitative] или [kResultQuantitative].
  final String resultType;

  /// Варианты ответа для качественного типа (для количественного — пустой).
  final List<String> options;

  /// Единица измерения количественного результата (Ед/л, ммоль/л …). `null`,
  /// если не задана или тип качественный.
  final String? unit;

  /// Нижняя/верхняя граница нормы (референс) для количественного результата.
  /// `null`, если не заданы — тогда [classify] вернёт пустую строку.
  final num? refLow;
  final num? refHigh;

  /// Показатели панели (для [kResultPanel]); для одиночных типов — пустой.
  final List<AnalysisComponent> components;

  /// Активен ли вид в справочнике (неактивные не предлагаются при вводе).
  final bool active;

  /// Вид в АРХИВЕ — вместо удаления (фаза 0 «Ибн Сина»).
  ///
  /// Раньше вид удаляли, а результат анализа связан с видом ПО НАЗВАНИЮ
  /// ([findAnalysisType]): у всех старых результатов удалённого вида молча
  /// пропадали единица, норма и флаг «выше/ниже нормы». Теперь правила
  /// удаление запрещают, а вид уходит в архив с причиной: в выпадашках его
  /// нет ([pickable]), а старые записи по-прежнему его находят.
  final bool archived;

  /// Почему вид отправили в архив (`null` — не в архиве или причина не
  /// записана). Показывается на карточке архивного вида.
  final String? archiveReason;

  // ── Шаблон бланка (фаза 2 «Ибн Сина», docs/ibn_sina/PLAN.md §2.5) ────────
  // Все поля необязательны: у видов «Цадмир» их нет, и такие виды читаются
  // и сохраняются ровно как раньше.

  /// Короткий код бланка («URINE»): по нему черновики бланков заводятся без
  /// дублей. `null` — код не задан.
  final String? code;

  /// Заголовок так, как он напечатан на бумаге (с опечатками бланка:
  /// «Почечный тесты»), — для сверки с бумагой. `null` — не задан.
  final String? paperTitle;

  /// Биоматериал («венозная кровь»). `null` — не указан.
  final String? material;

  /// Разделы бланка в порядке показа. Пусто — бланк без разделов.
  final List<String> sections;

  /// Поля шапки — ключи из [kLabHeaderFields] в порядке показа.
  final List<String> headerFields;

  /// Подписи в подвале («Исполнитель», «Утвердил»).
  final List<String> signers;

  /// Номер действующей УТВЕРЖДЁННОЙ версии норм и её id
  /// (`analysis_type_versions/<id>__v<N>`). Пишет их ТОЛЬКО пакет
  /// утверждения вместе с документом версии — правила не дают редактору
  /// справочника их коснуться, а [toMap] их не содержит вовсе. `null` — у
  /// вида нет утверждённой версии: флаг и норма не ставятся.
  final int? currentVersion;
  final String? currentVersionId;

  /// Предлагать ли вид при вводе нового результата: включён и не в архиве.
  bool get pickable => active && !archived;

  /// Тип количественный (число + единица + референс).
  bool get isQuantitative => resultType == kResultQuantitative;

  /// Тип качественный (выбор из [options]).
  bool get isQualitative => resultType == kResultQualitative;

  /// Панель из нескольких показателей.
  bool get isPanel => resultType == kResultPanel;

  /// Показатель панели по коду (или `null`).
  AnalysisComponent? component(String code) {
    for (final c in components) {
      if (c.code == code) return c;
    }
    return null;
  }

  /// Единственное референсное правило одиночного количественного типа —
  /// мост между старой схемой (`ref_low`/`ref_high`) и новой ([RefRule]).
  /// Позволяет считать флаг одинаково и для панелей, и для одиночных типов.
  RefRule? get legacyRule => (refLow == null && refHigh == null)
      ? null
      : RefRule(low: refLow, high: refHigh);

  /// Русская подпись вида результата.
  String get resultTypeLabel => kResultTypeLabels[resultType] ?? resultType;

  /// Есть ли у вида утверждённая версия норм.
  bool get hasApprovedVersion => currentVersion != null;

  /// Копия с заменой полей. Необязательные строки сбрасываются флагами
  /// `clear…`: `copyWith(code: null)` значил бы «не менять».
  ///
  /// [currentVersion]/[currentVersionId] копируются как есть и не меняются
  /// здесь намеренно: их ставит только пакет утверждения версии.
  AnalysisType copyWith({
    String? id,
    String? name,
    String? resultType,
    List<String>? options,
    String? unit,
    bool clearUnit = false,
    num? refLow,
    bool clearRefLow = false,
    num? refHigh,
    bool clearRefHigh = false,
    List<AnalysisComponent>? components,
    String? code,
    bool clearCode = false,
    String? paperTitle,
    bool clearPaperTitle = false,
    String? material,
    bool clearMaterial = false,
    List<String>? sections,
    List<String>? headerFields,
    List<String>? signers,
  }) => AnalysisType(
    id: id ?? this.id,
    name: name ?? this.name,
    resultType: resultType ?? this.resultType,
    options: options ?? this.options,
    unit: clearUnit ? null : (unit ?? this.unit),
    refLow: clearRefLow ? null : (refLow ?? this.refLow),
    refHigh: clearRefHigh ? null : (refHigh ?? this.refHigh),
    components: components ?? this.components,
    active: active,
    archived: archived,
    archiveReason: archiveReason,
    code: clearCode ? null : (code ?? this.code),
    paperTitle: clearPaperTitle ? null : (paperTitle ?? this.paperTitle),
    material: clearMaterial ? null : (material ?? this.material),
    sections: sections ?? this.sections,
    headerFields: headerFields ?? this.headerFields,
    signers: signers ?? this.signers,
    currentVersion: currentVersion,
    currentVersionId: currentVersionId,
  );

  factory AnalysisType.fromMap(Map<String, dynamic> map) {
    num? readNum(dynamic v) {
      if (v is num) return v;
      if (v is String) return num.tryParse(v.trim().replaceAll(',', '.'));
      return null;
    }

    List<String> readOptions(dynamic v) {
      if (v is List) {
        return v
            .map((e) => e?.toString() ?? '')
            .where((s) => s.trim().isNotEmpty)
            .toList();
      }
      return const <String>[];
    }

    bool readBool(dynamic v) {
      if (v is bool) return v;
      if (v is num) return v != 0;
      if (v is String) return v.toLowerCase() == 'true';
      return true; // по умолчанию активен (в т.ч. для старых документов)
    }

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    // Номер версии — только целое ≥ 1: правила другого не запишут, а «0»
    // или мусор означали бы утверждённую версию, которой нет.
    int? readVersion(dynamic v) {
      final n = v is num ? v : null;
      if (n == null || n != n.roundToDouble() || n < 1) return null;
      return n.toInt();
    }

    // Нормализуем вид результата: неизвестное значение трактуем как
    // количественный (безопасный дефолт — просто число без вариантов).
    final rawType = map['result_type']?.toString();
    final resultType =
        (rawType == kResultQualitative || rawType == kResultPanel)
        ? rawType!
        : kResultQuantitative;

    final rawComponents = map['components'];
    return AnalysisType(
      id: map['id']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      resultType: resultType,
      options: readOptions(map['options']),
      unit: str(map['unit']),
      refLow: readNum(map['ref_low']),
      refHigh: readNum(map['ref_high']),
      components: rawComponents is List
          ? rawComponents
                .whereType<Map>()
                .map(
                  (e) => AnalysisComponent.fromMap(e.cast<String, dynamic>()),
                )
                .toList()
          : const <AnalysisComponent>[],
      active: readBool(map['active']),
      // Только явное `true`: у старых документов поля нет — они не в архиве.
      archived: map['archived'] == true,
      archiveReason: str(map['archive_reason']),
      code: str(map['code']),
      paperTitle: str(map['paper_title']),
      material: str(map['material']),
      sections: readOptions(map['sections']),
      // Неизвестный ключ шапки отбрасывается: правила его не примут, и
      // сохранение шаблона из-за него падало бы целиком.
      headerFields: readOptions(
        map['header_fields'],
      ).where(kLabHeaderFields.contains).toList(),
      signers: readOptions(map['signers']),
      currentVersion: readVersion(map['current_version']),
      currentVersionId: str(map['current_version_id']),
    );
  }

  /// Поля для записи в Firestore (без `id` и служебных штампов — их ставит
  /// репозиторий). Пустые/`null` необязательные поля опускаются.
  ///
  /// `current_version`/`current_version_id` здесь НЕТ НИКОГДА: это поля
  /// утверждения, и черновик, сохранённый редактором, не должен ни выдать
  /// себя за утверждённую версию, ни сбросить её. Правила отклонили бы такую
  /// запись целиком.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'name': name.trim(),
    'result_type': resultType,
    'options': options,
    if (unit != null && unit!.trim().isNotEmpty) 'unit': unit!.trim(),
    if (refLow != null) 'ref_low': refLow,
    if (refHigh != null) 'ref_high': refHigh,
    if (components.isNotEmpty)
      'components': components.map((c) => c.toMap()).toList(),
    'active': active,
    if (archived) 'archived': true,
    if (archived && archiveReason != null) 'archive_reason': archiveReason,
    if (code != null && code!.trim().isNotEmpty) 'code': code!.trim(),
    if (paperTitle != null && paperTitle!.trim().isNotEmpty)
      'paper_title': paperTitle!.trim(),
    if (material != null && material!.trim().isNotEmpty)
      'material': material!.trim(),
    if (sections.isNotEmpty) 'sections': List<String>.of(sections),
    if (headerFields.isNotEmpty) 'header_fields': List<String>.of(headerFields),
    if (signers.isNotEmpty) 'signers': List<String>.of(signers),
  };
}

/// Ключи документа вида, которые НЕ входят в снимок утверждённой версии:
/// состояние справочника (включён, в архиве), а не содержание бланка.
/// Иначе выключение вида тумблером превращало бы утверждённую версию в
/// «черновик изменён после версии N».
const Set<String> kSnapshotExcludedKeys = <String>{
  'active',
  'archived',
  'archive_reason',
};

/// Снимок шаблона для документа утверждённой версии
/// (`analysis_type_versions.snapshot`, контракт L3).
///
/// Это [AnalysisType.toMap] без:
///  * `paper_label` у показателей — напечатанная на бумаге норма лишь
///    подсказка утверждающему; попади она в снимок, её подхватили бы флаг,
///    печать и APRI (норма с бумаги, где ошибки в единицах, стала бы
///    «утверждённой» без единого решения специалиста);
///  * `current_version`/`current_version_id` (их нет в `toMap` вовсе);
///  * [kSnapshotExcludedKeys] — включён ли вид и в архиве ли он.
Map<String, dynamic> draftSnapshotMap(AnalysisType t) {
  final m = t.toMap()..removeWhere((k, _) => kSnapshotExcludedKeys.contains(k));
  final comps = m['components'];
  if (comps is List) {
    m['components'] = <Map<String, dynamic>>[
      for (final c in comps.cast<Map<String, dynamic>>())
        Map<String, dynamic>.of(c)..remove('paper_label'),
    ];
  }
  return m;
}

/// Отличается ли черновик [draft] от снимка утверждённой версии [snapshot].
///
/// Обе стороны приводятся к одной форме через [AnalysisType.fromMap] и
/// [draftSnapshotMap]: снимок из Firestore приходит с другим порядком ключей,
/// `2.0` вместо `2` и без ключей со значением по умолчанию — это не правка.
/// Правка [AnalysisComponent.paperLabel] и тумблер «включён» — тоже не
/// правка шаблона: в снимок они не входят.
bool draftDiffersFromVersion(AnalysisType draft, Map snapshot) {
  final a = draftSnapshotMap(draft);
  final b = draftSnapshotMap(
    AnalysisType.fromMap(<String, dynamic>{
      for (final e in snapshot.entries) e.key.toString(): e.value,
    }),
  );
  return !_deepEquals(a, b);
}

bool _deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !_deepEquals(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Виды, которые предлагаются при вводе результата: включённые и не в архиве.
///
/// Архивные НЕ выбрасываются из справочника вообще — их по-прежнему находит
/// [findAnalysisType] для старых записей; убираются они только из выбора.
List<AnalysisType> pickableAnalysisTypes(Iterable<AnalysisType> all) =>
    all.where((t) => t.pickable).toList();

/// Классифицирует количественный результат относительно референсных границ.
///
/// Возвращает «ниже нормы», если [value] < [refLow]; «выше нормы», если
/// [value] > [refHigh]; «норма», если значение в пределах (или задана лишь одна
/// граница и она не нарушена); пустую строку `""`, если границы не заданы вовсе
/// (обе `null`) — тогда классифицировать не по чему.
String classify(num value, num? refLow, num? refHigh) {
  if (refLow == null && refHigh == null) return '';
  if (refLow != null && value < refLow) return 'ниже нормы';
  if (refHigh != null && value > refHigh) return 'выше нормы';
  return 'норма';
}
