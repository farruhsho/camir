/// Проверка дублей карты при регистрации: ФИО + дата рождения и телефон.
///
/// ЗАЧЕМ. До фазы 1 «Ибн Сина» (docs/ibn_sina/PLAN.md, фаза 1) регистратура
/// искала совпадения ТОЛЬКО по телефону. Пациент без телефона, с новым
/// номером или записанный родственником с его телефоном проходил мимо
/// проверки, и на одного человека заводилась вторая карта. Анализы и платежи
/// расходились по двум картам, а слить их задним числом нельзя: `patient_id`
/// закреплён правилами в визитах и платежах (PLAN, раздел 7, п. 4).
///
/// Вся логика сравнения — здесь, чистыми функциями: запросы к Firestore
/// проверяются только эмулятором, а ошибка в нормализации («Иванов» против
/// «ИВАНОВ ») — именно то, что надо ловить тестом.
library;

import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import 'patient.dart';

/// Что регистратор ввёл для НОВОЙ карты.
class PatientDraft {
  const PatientDraft({
    required this.lastName,
    required this.firstName,
    this.middleName,
    required this.birthDate,
    this.phone,
  });

  final String lastName;
  final String firstName;
  final String? middleName;

  /// Полная дата рождения: форма регистрации без неё карту не заводит.
  final DateTime birthDate;

  /// Телефон в любом виде — нормализует репозиторий.
  final String? phone;

  /// `ГГГГ-ММ-ДД` — как `birth_date` в документе пациента.
  String get birthIso =>
      '${birthDate.year.toString().padLeft(4, '0')}-'
      '${birthDate.month.toString().padLeft(2, '0')}-'
      '${birthDate.day.toString().padLeft(2, '0')}';
}

/// Почему карта попала в список возможных дублей.
enum DuplicateReason {
  /// Совпали фамилия, имя (и отчество, если оно есть в обеих) и полная дата
  /// рождения.
  nameAndBirthDate,

  /// Совпали ФИО и ГОД рождения, а полной даты в старой карте нет.
  ///
  /// Отдельная причина, а не «совпала дата»: у карт, заведённых до полной
  /// даты рождения, известен только год. Выдать совпадение года за
  /// совпадение даты значило бы утверждать то, чего мы не знаем.
  nameAndBirthYear,

  /// Тот же телефон. Один номер на семью — обычное дело, поэтому это повод
  /// спросить, а не вывод «это он».
  phone,
}

/// Подпись причины для окна дублей.
const Map<DuplicateReason, String> kDuplicateReasonLabels =
    <DuplicateReason, String>{
      DuplicateReason.nameAndBirthDate: 'то же ФИО и дата рождения',
      DuplicateReason.nameAndBirthYear:
          'то же ФИО и год рождения (полной даты в карте нет)',
      DuplicateReason.phone: 'тот же телефон',
    };

/// Одна найденная карта и причины, по которым она похожа на новую.
class DuplicateMatch {
  const DuplicateMatch(this.patient, this.reasons);

  final Patient patient;
  final Set<DuplicateReason> reasons;

  /// Совпало ФИО с датой или годом рождения — сильнее, чем один телефон.
  bool get byName =>
      reasons.contains(DuplicateReason.nameAndBirthDate) ||
      reasons.contains(DuplicateReason.nameAndBirthYear);
}

/// Чего проверка НЕ смогла сделать. Пока хоть один пробел есть, сказать
/// «дублей нет» нельзя — только «среди проверенных нет».
enum DuplicateGap {
  /// Ответ пришёл из офлайн-кэша устройства: в нём только карты, которые
  /// здесь уже открывались.
  offline,

  /// Поиск по ФИО не выполнился (сбой запроса).
  nameFailed,

  /// Похожих по ФИО карт больше потолка выборки — проверены не все.
  nameCapped,

  /// В фамилии и имени нет ни одного слова от двух букв: по индексу не
  /// найти.
  nameUnsearchable,

  /// Поиск по дате рождения не выполнился.
  birthFailed,

  /// Карт с этой датой рождения больше потолка выборки.
  birthCapped,

  /// Поиск по телефону не выполнился.
  phoneFailed,

  /// Карт с этим телефоном больше потолка выборки.
  phoneCapped,

  /// Не удалось узнать, все ли карты есть в поисковом индексе.
  indexUnknown,

  /// Часть карт ещё не в поисковом индексе: по ФИО их не найти. Карты с
  /// полной датой рождения среди них находит поиск по дате, остальные — нет.
  unindexed,
}

/// Пробел коротко — для журнала действий (полный текст — [duplicateGapText]).
const Map<DuplicateGap, String> kDuplicateGapShort = <DuplicateGap, String>{
  DuplicateGap.offline: 'нет связи',
  DuplicateGap.nameFailed: 'не выполнился поиск по ФИО',
  DuplicateGap.nameCapped: 'по ФИО проверены не все',
  DuplicateGap.nameUnsearchable: 'ФИО нельзя искать по индексу',
  DuplicateGap.birthFailed: 'не выполнился поиск по дате рождения',
  DuplicateGap.birthCapped: 'по дате рождения проверены не все',
  DuplicateGap.phoneFailed: 'не выполнился поиск по телефону',
  DuplicateGap.phoneCapped: 'по телефону показаны не все',
  DuplicateGap.indexUnknown: 'полнота индекса неизвестна',
  DuplicateGap.unindexed: 'часть карт вне индекса',
};

/// Итог проверки дублей.
class DuplicateCheck {
  const DuplicateCheck({
    required this.matches,
    required this.gaps,
    this.unindexed,
  });

  /// Похожие карты: сначала совпавшие по ФИО, затем по телефону.
  final List<DuplicateMatch> matches;

  /// Что проверить не удалось. Пусто — искали везде.
  final Set<DuplicateGap> gaps;

  /// Сколько карт вне поискового индекса (`null` — неизвестно).
  final int? unindexed;

  /// Проверка прошла целиком: только тогда отсутствие совпадений значит
  /// «такой карты нет».
  bool get complete => gaps.isEmpty;

  /// Совпадений нет И искали везде — можно заводить карту без вопросов.
  bool get clear => matches.isEmpty && complete;

  /// Пробелы словами — по строке на каждый, в порядке [DuplicateGap].
  List<String> get gapTexts => <String>[
    for (final g in DuplicateGap.values)
      if (gaps.contains(g)) duplicateGapText(g, unindexed: unindexed),
  ];
}

/// Что сказать человеку о пробеле [gap].
String duplicateGapText(DuplicateGap gap, {int? unindexed}) => switch (gap) {
  DuplicateGap.offline =>
    'Нет связи с сервером — проверены только карты, сохранённые на этом '
        'устройстве.',
  DuplicateGap.nameFailed =>
    'Поиск по ФИО не выполнился — совпадения по ФИО могли не найтись.',
  DuplicateGap.nameCapped =>
    'Карт с похожим ФИО слишком много — по ФИО проверены не все.',
  DuplicateGap.nameUnsearchable =>
    'По такому ФИО поиск не работает (нет слова от двух букв) — '
        'совпадения по ФИО искались только среди карт с той же датой '
        'рождения.',
  DuplicateGap.birthFailed =>
    'Поиск по дате рождения не выполнился — часть совпадений могла не '
        'найтись.',
  DuplicateGap.birthCapped =>
    'Карт с этой датой рождения слишком много — проверены не все.',
  DuplicateGap.phoneFailed =>
    'Поиск по телефону не выполнился — карты с этим номером могли не '
        'найтись.',
  DuplicateGap.phoneCapped =>
    'Карт с этим телефоном слишком много — показаны не все.',
  DuplicateGap.indexUnknown =>
    'Не удалось проверить, все ли карты видны поиску, — по ФИО могли '
        'найтись не все.',
  DuplicateGap.unindexed =>
    '${unindexed ?? 'Часть'} карт ещё не в поисковом индексе — среди них '
        'проверены только карты с полной датой рождения.',
};

/// Часть ФИО в том виде, в каком сравниваются карты: регистр, пробелы,
/// дефисы, ё/е и кыргызские буквы — как в поиске ([normalizeForSearch]).
///
/// Одна нормализация с поиском намеренно: если бы проверка дублей считала
/// «Өмүрбеков» и «Омурбеков» разными людьми, а поиск — одним, регистратор
/// получал бы от двух частей программы два разных ответа.
String normalizeNamePart(String? raw) => normalizeForSearch(raw ?? '');

/// Игла для поиска кандидатов по индексу префиксов: САМОЕ ДЛИННОЕ слово
/// фамилии и имени (не короче двух букв), обрезанное до [maxLength].
///
/// Самое длинное, а не просто фамилия: дубль обязан совпасть И фамилией, И
/// именем ([nameBirthMatch]), значит искать можно по любому из этих слов, и
/// выгоднее — по самому редкому. По короткой фамилии («Ли», «Ан») индекс
/// отдал бы всех «Лилий» и «Лидий» картотеки, а каждая выгруженная карта —
/// чтение из общей суточной квоты Spark обеих клиник (PLAN 2.13).
///
/// Длинное слово режется: индекс карты ограничен 120 префиксами, и у карты
/// с очень длинным ФИО самые длинные префиксы в индекс не попадают
/// (`buildPatientSearchPrefixes`). Короткий префикс в индексе есть всегда,
/// лишних кандидатов отсеет [nameBirthMatch]. `null` — искать нечем.
String? duplicateNameNeedle(
  String lastName,
  String firstName, {
  int maxLength = 8,
}) {
  String? best;
  for (final t in <String>[
    ...normalizeNamePart(lastName).split(' '),
    ...normalizeNamePart(firstName).split(' '),
  ]) {
    if (t.length < 2) continue;
    if (best == null || t.length > best.length) best = t;
  }
  if (best == null) return null;
  return best.length > maxLength ? best.substring(0, maxLength) : best;
}

/// Похожа ли карта [p] на новую [d] по ФИО и рождению.
///
/// Фамилия и имя обязаны совпасть после нормализации. Отчество сравнивается,
/// только если оно есть в ОБЕИХ записях: «Иванов Иван» без отчества и
/// «Иванов Иван Иванович» с той же датой рождения — скорее всего один
/// человек, и промолчать о такой карте значит завести дубль.
///
/// Дата: полная против полной — только точное совпадение. У старой карты без
/// полной даты — год ([DuplicateReason.nameAndBirthYear]). Ни даты, ни года —
/// совпадения по рождению нет (подставлять нельзя).
DuplicateReason? nameBirthMatch(Patient p, PatientDraft d) {
  final last = normalizeNamePart(d.lastName);
  final first = normalizeNamePart(d.firstName);
  if (last.isEmpty || first.isEmpty) return null;
  if (normalizeNamePart(p.lastName) != last) return null;
  if (normalizeNamePart(p.firstName) != first) return null;
  final pm = normalizeNamePart(p.middleName);
  final dm = normalizeNamePart(d.middleName);
  if (pm.isNotEmpty && dm.isNotEmpty && pm != dm) return null;

  final bd = p.birthDate;
  if (bd != null) {
    final same =
        bd.year == d.birthDate.year &&
        bd.month == d.birthDate.month &&
        bd.day == d.birthDate.day;
    return same ? DuplicateReason.nameAndBirthDate : null;
  }
  if (p.birthYear > 0 && p.birthYear == d.birthDate.year) {
    return DuplicateReason.nameAndBirthYear;
  }
  return null;
}

/// Отчество указано только в одной из двух записей — подсказка в окне.
bool middleNameOnlyInOne(Patient p, PatientDraft d) {
  final pm = normalizeNamePart(p.middleName);
  final dm = normalizeNamePart(d.middleName);
  return pm.isEmpty != dm.isEmpty;
}

/// Сводит выборки проверки в один ответ.
///
/// Каждая выборка — `null`, если её запрос НЕ выполнился (это пробел, а не
/// пустой список), и признак «упёрлась в потолок». [byPhone] — `null` и
/// [phoneSkipped] — телефон не введён: это не пробел, искать было нечего.
/// [byName] — `null` и [nameSkipped]: фамилию нельзя искать по индексу.
///
/// [unindexed] — сколько карт вне индекса (`null` — посчитать не удалось).
DuplicateCheck buildDuplicateCheck({
  required PatientDraft draft,
  required List<Patient>? byName,
  bool nameCapped = false,
  bool nameSkipped = false,
  required List<Patient>? byBirth,
  bool birthCapped = false,
  required List<Patient>? byPhone,
  bool phoneCapped = false,
  bool phoneSkipped = false,
  bool offline = false,
  required int? unindexed,
}) {
  final gaps = <DuplicateGap>{
    if (offline) DuplicateGap.offline,
    if (nameSkipped) DuplicateGap.nameUnsearchable,
    if (byName == null && !nameSkipped) DuplicateGap.nameFailed,
    if (byName != null && nameCapped) DuplicateGap.nameCapped,
    if (byBirth == null) DuplicateGap.birthFailed,
    if (byBirth != null && birthCapped) DuplicateGap.birthCapped,
    if (byPhone == null && !phoneSkipped) DuplicateGap.phoneFailed,
    if (byPhone != null && phoneCapped) DuplicateGap.phoneCapped,
    if (unindexed == null) DuplicateGap.indexUnknown,
    if (unindexed != null && unindexed > 0) DuplicateGap.unindexed,
  };

  final byId = <String, Patient>{};
  final reasons = <String, Set<DuplicateReason>>{};
  void add(Patient p, DuplicateReason r) {
    if (p.id.isEmpty) return;
    byId[p.id] = p;
    (reasons[p.id] ??= <DuplicateReason>{}).add(r);
  }

  for (final p in <Patient>[...?byName, ...?byBirth]) {
    final r = nameBirthMatch(p, draft);
    if (r != null) add(p, r);
  }
  for (final p in byPhone ?? const <Patient>[]) {
    add(p, DuplicateReason.phone);
  }

  final matches = <DuplicateMatch>[
    for (final id in byId.keys) DuplicateMatch(byId[id]!, reasons[id]!),
  ];
  // Порядок устойчивый: сначала совпавшие по ФИО (сильнее), внутри —
  // старые карты первыми (по дате регистрации, без даты — в конце).
  matches.sort((a, b) {
    if (a.byName != b.byName) return a.byName ? -1 : 1;
    final x = a.patient.registeredAt, y = b.patient.registeredAt;
    if (x == null && y == null) return a.patient.id.compareTo(b.patient.id);
    if (x == null) return 1;
    if (y == null) return -1;
    return x.compareTo(y);
  });
  return DuplicateCheck(matches: matches, gaps: gaps, unindexed: unindexed);
}

/// Что решил регистратор в окне дублей.
class DuplicateDecision {
  /// Это тот же человек — записать на существующую карту.
  const DuplicateDecision.useExisting(Patient this.existing)
    : createReason = null,
      auditNote = null;

  /// Завести новую карту. [auditNote] — что записать в журнал действий
  /// рядом с созданием: причина «всё равно создать» или «проверка дублей
  /// неполная» (`null` — проверка чистая, объяснять нечего).
  const DuplicateDecision.createNew({this.createReason, this.auditNote})
    : existing = null;

  /// Выбранная существующая карта или `null` — новая.
  final Patient? existing;

  /// Причина, с которой создают карту при найденных совпадениях.
  final String? createReason;

  /// Строка для журнала действий при создании карты.
  final String? auditNote;

  bool get createsNew => existing == null;
}

/// Строка журнала для «всё равно создать новую».
///
/// Причина обязательна, когда совпадения были: иначе «создал вторую карту»
/// ничем не отличается от «не заметил первую», и разбирать дубль потом
/// не по чему. Неполная проверка тоже попадает в журнал — со словами, чего
/// именно не проверили.
String? duplicateAuditNote(DuplicateCheck check, {String? reason}) {
  final parts = <String>[];
  if (check.matches.isNotEmpty) {
    final cards = check.matches.map((m) => '№${m.patient.mrn}').join(', ');
    parts.add(
      'создана при похожих картах ($cards)'
      '${reason == null || reason.trim().isEmpty ? '' : ': ${reason.trim()}'}',
    );
  }
  if (!check.complete) {
    final what = <String>[
      for (final g in DuplicateGap.values)
        if (check.gaps.contains(g)) kDuplicateGapShort[g]!,
    ].join(', ');
    parts.add('проверка дублей неполная: $what');
  }
  return parts.isEmpty ? null : parts.join('; ');
}
