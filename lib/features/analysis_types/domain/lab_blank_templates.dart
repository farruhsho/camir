/// Шесть бумажных бланков лаборатории «Ибн Сина» как ЧЕРНОВИКИ шаблонов
/// справочника анализов (docs/ibn_sina/PLAN.md §4.1–4.6, контракт L7 фазы 2).
///
/// ЗАЧЕМ В КОДЕ, А НЕ РУКАМИ. Пятьдесят строк шести бланков лаборант вбивал
/// бы по одной — с опечатками бумаги, в другом порядке и с единицами, которые
/// на бумаге заведомо неверны. Здесь каждый бланк переписан ПОСТРОЧНО, в
/// напечатанном порядке, а напечатанное название строки сохранено рядом
/// ([LabBlankRow.printedName]) — тест сверяет его с таблицами PLAN §4.
///
/// ЧЕГО ЗДЕСЬ НЕТ НАМЕРЕННО (правило владельца «не придумывать медицинские
/// нормы», PLAN §4 п. 1, §7 п. 2):
///  * норм — ни `refs`, ни `print_label`, ни «нормальных ответов». Нормы с
///    бумаги лежат ТОЛЬКО в `paper_label` — подсказке утверждающему, которая
///    не печатается и не попадает в утверждённую версию. Флаг «вне нормы»
///    появится только после версии, утверждённой специалистом с источником
///    (реагент, инструкция прибора), а бумажный бланк источником не является;
///  * единиц там, где бумага заведомо ошибается: все пять строк HUMA FIA
///    (колонка скопирована с коагулограммы — Д-димер «в минутах»), мочевина и
///    холестерин («мкмоль/л» при числах порядка ммоль/л), плотность мочи
///    («г/л» у безразмерной величины). Там единица ПУСТАЯ — «единица не
///    утверждена», а напечатанная лежит в `paper_label`;
///  * вариантов выбора, которых нет на бумаге (цвет, прозрачность, запах
///    мочи): их утверждает специалист (PLAN §4.3), и выдумывать их нельзя;
///  * персональных данных с фото и ФИО сотрудников — подписи в подвале
///    названы должностью, как напечатано, без имён;
///  * `current_version` — черновик не утверждён, и утверждает его не
///    программа.
library;

import '../../../core/search/patient_search_index.dart';
import 'analysis_component.dart';
import 'analysis_type.dart';

/// Строка бумажного бланка.
class LabBlankRow {
  const LabBlankRow({
    required this.printedName,
    required this.code,
    required this.name,
    required this.printedUnit,
    required this.printedNorm,
    this.note,
    this.unit,
    this.valueType = kValueNumber,
    this.options = const <String>[],
    this.decimals = 1,
  });

  /// Название строки ровно как в таблице PLAN §4 (с опечатками бумаги:
  /// «Протомбиновый индекс», «Д-диметр»).
  final String printedName;

  /// Код показателя в шаблоне.
  final String code;

  /// Читаемое название — оно уходит в шаблон. Исправлены только очевидные
  /// опечатки (PLAN §4 п. 2), напечатанное — в [printedName].
  final String name;

  /// Колонка «Ед.» PLAN §4 как есть («—», если единицы на бланке нет).
  final String printedUnit;

  /// Норма — ТОЧНО напечатанная часть колонки «Норма как напечатано».
  final String printedNorm;

  /// Пояснение PLAN к напечатанной норме («цифра не пропечаталась»,
  /// «строгая граница») — для утверждающего; это прочтение, а не текст бланка.
  final String? note;

  /// Единица черновика: напечатанная, кроме строк, где PLAN называет её
  /// заведомо неверной, и строк без единицы — там `null`.
  final String? unit;

  final String valueType;

  /// Варианты ответа — только те, что названы в PLAN §4 (кетоны «−/+/++/+++»,
  /// белок и глюкоза мочи «число или «отсутствует»»).
  final List<String> options;

  /// Знаков после запятой — по напечатанной точности нормы или по колонке
  /// «Тип» («число, 3 знака»).
  final int decimals;

  /// Норма и единица с бумаги одной строкой — подсказка утверждающему.
  String get paperLabel {
    final b = StringBuffer('На бланке: норма «$printedNorm»');
    final u = printedUnit.trim();
    if (u.isEmpty || u.startsWith('—')) {
      b.write(', единица не напечатана');
    } else {
      b.write(', ед. «$u»');
    }
    if (note != null && note!.isNotEmpty) b.write(' ($note)');
    return b.toString();
  }

  /// Показатель черновика; [order] — номер строки на бланке (с 1).
  AnalysisComponent toComponent(int order) => AnalysisComponent(
    code: code,
    name: name,
    unit: unit,
    decimals: decimals,
    order: order,
    valueType: valueType,
    options: valueType == kValuePosNeg && options.isEmpty
        ? kPosNegOptions
        : options,
    paperLabel: paperLabel,
  );
}

/// Бумажный бланк целиком.
class LabBlankTemplate {
  const LabBlankTemplate({
    required this.planSection,
    required this.code,
    required this.name,
    required this.paperTitle,
    required this.rows,
    this.headerFields = const <String>[],
    this.signers = const <String>[],
  });

  /// Раздел PLAN, из которого переписан бланк («4.3»).
  final String planSection;

  final String code;

  /// Название вида в справочнике (исправленное).
  final String name;

  /// Заголовок как напечатан (с опечатками бумаги).
  final String paperTitle;

  final List<LabBlankRow> rows;

  /// Поля шапки, которые НАПЕЧАТАНЫ на бланке (ключи [kLabHeaderFields]).
  final List<String> headerFields;

  /// Подписи подвала как напечатаны — должностью, без ФИО.
  final List<String> signers;

  /// Черновик вида-панели. Без норм, без `print_label`, без версии.
  AnalysisType toType() => AnalysisType(
    id: '',
    name: name,
    resultType: kResultPanel,
    code: code,
    paperTitle: paperTitle,
    headerFields: headerFields,
    signers: signers,
    components: <AnalysisComponent>[
      for (var i = 0; i < rows.length; i++) rows[i].toComponent(i + 1),
    ],
  );
}

/// Шесть бланков в порядке PLAN §4.
const List<LabBlankTemplate> kLabBlankTemplates = <LabBlankTemplate>[
  // §4.1 Фото 1 — «Коагулограмма № ___» (поколение A). Шапка: «Кем направ.
  // врач»; подвал: «Дата», «Подпись».
  LabBlankTemplate(
    planSection: '4.1',
    code: 'COAG',
    name: 'Коагулограмма',
    paperTitle: 'Коагулограмма №',
    headerFields: <String>['referred_by'],
    signers: <String>['Подпись'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'Вр.сверт-я (время свёртывания)',
        code: 'CLOT_TIME',
        name: 'Время свёртывания',
        unit: 'минут',
        printedUnit: 'минут',
        printedNorm: '5-10',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Протомбиновый индекс',
        code: 'PTI',
        name: 'Протромбиновый индекс',
        unit: '%',
        printedUnit: '%',
        printedNorm: '60-120',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Конц.фибриногена',
        code: 'FIB',
        name: 'Концентрация фибриногена',
        unit: 'г/л',
        printedUnit: 'г/л',
        printedNorm: '2-4',
      ),
      // На бумаге «Тромбиновая время»; в прайсе есть только «ПТВ», и какой
      // тест на бланке — решает специалист (PLAN §4.1).
      LabBlankRow(
        printedName: 'Тромбиновая время',
        code: 'TT',
        name: 'Тромбиновое время',
        unit: 'секунд',
        printedUnit: 'секунд',
        printedNorm: '11-17,8',
      ),
      // На бумаге «Д-диметр».
      LabBlankRow(
        printedName: 'Д-диметр',
        code: 'DDIMER',
        name: 'Д-димер',
        unit: 'Нг/мл',
        printedUnit: 'Нг/мл',
        printedNorm: '<285',
        note: 'строгая граница',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'АЧТВ',
        code: 'APTT',
        name: 'АЧТВ',
        unit: 'секунд',
        printedUnit: 'секунд',
        printedNorm: '25-36',
        decimals: 0,
      ),
      // В печатном бланке строки нет — дописана от руки; оставить ли её
      // постоянной строкой, решает специалист.
      LabBlankRow(
        printedName: 'МНО',
        code: 'INR',
        name: 'МНО',
        printedUnit: '—',
        printedNorm: '0,85-1,15',
        note: 'дописано от руки, в печатном бланке строки нет',
        decimals: 2,
      ),
    ],
  ),

  // §4.2 Фото 2 (и 7) — «Анализ крови на печёночный тест» (поколение B).
  // Кем направлен и дата регистрации на бланке НЕ напечатаны. Подвал:
  // «Анализ проводил(а)». Соответствие строк и норм — прочтение по порядку,
  // его подтверждает специалист построчно (PLAN §4.2, «Проверка плана» п. 36).
  LabBlankTemplate(
    planSection: '4.2',
    code: 'LIVER_TEST',
    name: 'Печёночный тест',
    paperTitle: 'Анализ крови на печёночный тест',
    signers: <String>['Анализ проводил(а)'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'Общий белок',
        code: 'TP',
        name: 'Общий белок',
        unit: 'г/л',
        printedUnit: 'г/л',
        printedNorm: '(63-84 г/л)',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Альбумин',
        code: 'ALB',
        name: 'Альбумин',
        unit: 'г/л',
        printedUnit: 'г/л',
        printedNorm: '(35-55 г/л)',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Билирубин общий',
        code: 'TBIL',
        name: 'Билирубин общий',
        unit: 'мкмоль/л',
        printedUnit: 'мкмоль/л',
        printedNorm: '(3,3-17,0 мкмоль/л)',
      ),
      LabBlankRow(
        printedName: 'Билирубин прямой',
        code: 'DBIL',
        name: 'Билирубин прямой',
        unit: 'мкмоль/л',
        printedUnit: 'мкмоль/л',
        printedNorm: '(0-?,1 мкмоль/л)',
        note: 'цифра не пропечаталась',
      ),
      // Число, а не формула: считать ли непрямой билирубин как «общий −
      // прямой», решает специалист (PLAN §4.2, «Утвердить»). Норма на бумаге
      // та же, что у общего, — вероятно, строка скопирована.
      LabBlankRow(
        printedName: 'Билирубин непрямой',
        code: 'IBIL',
        name: 'Билирубин непрямой',
        unit: 'мкмоль/л',
        printedUnit: 'мкмоль/л',
        printedNorm: '(3,3-17,0 мкмоль/л)',
      ),
      LabBlankRow(
        printedName: 'АЛТ',
        code: 'ALT',
        name: 'АЛТ',
        unit: 'МЕ/л',
        printedUnit: 'МЕ/л',
        printedNorm: '(До 31 МЕ/л)',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'АСТ',
        code: 'AST',
        name: 'АСТ',
        unit: 'МЕ/л',
        printedUnit: 'МЕ/л',
        printedNorm: '(До 31 МЕ/л)',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Тимоловая проба',
        code: 'THYMOL',
        name: 'Тимоловая проба',
        unit: 'ед',
        printedUnit: 'ед',
        printedNorm: '(0-4 ед)',
      ),
      LabBlankRow(
        printedName: 'Сулемовая проба',
        code: 'SUBLIMATE',
        name: 'Сулемовая проба',
        printedUnit: '— (не напечатана)',
        printedNorm: '(1,6-2,2)',
      ),
      LabBlankRow(
        printedName: 'Формоловая проба',
        code: 'FORMOL',
        name: 'Формоловая проба',
        valueType: kValuePosNeg,
        printedUnit: '—',
        printedNorm: '(отр)',
      ),
      // Единица на бумаге «мкмоль/л» при числах порядка ммоль/л — заведомо
      // неверна (PLAN §4 п. 1): в черновике пусто.
      LabBlankRow(
        printedName: 'Холестерин',
        code: 'CHOL',
        name: 'Холестерин',
        printedUnit: 'мкмоль/л',
        printedNorm: '(3,87-6,71 мкмоль/л)',
        decimals: 2,
      ),
      LabBlankRow(
        printedName: 'Амилаза крови',
        code: 'AMY',
        name: 'Амилаза крови',
        unit: 'е/д',
        printedUnit: 'е/д',
        printedNorm: '(до ?80 е/д)',
        note: 'первая цифра не читается',
        decimals: 0,
      ),
    ],
  ),

  // §4.3 Фото 3 — «Анализ мочи» (поколение C). Шапка: «Дата регистрации»,
  // «Учриждения» (sic). Подвал: «Исполнитель Лаборант [ФИО]», «Директор
  // [ФИО]» — без имён.
  LabBlankTemplate(
    planSection: '4.3',
    code: 'URINE',
    name: 'Анализ мочи',
    paperTitle: 'Анализ мочи',
    headerFields: <String>['registered_at', 'institution'],
    signers: <String>['Исполнитель Лаборант', 'Директор'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'Цвет',
        code: 'U_COLOR',
        name: 'Цвет',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'П/Ц/Е/Ж',
      ),
      LabBlankRow(
        printedName: 'Прозрачность',
        code: 'U_CLARITY',
        name: 'Прозрачность',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Прозрачный',
      ),
      // «40-50мл» — требование к пробе, а не норма; что с ним делать, решает
      // специалист.
      LabBlankRow(
        printedName: 'Количество',
        code: 'U_VOLUME',
        name: 'Количество',
        unit: 'мл',
        printedUnit: 'мл',
        printedNorm: '40-50мл',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Запах мочи',
        code: 'U_ODOR',
        name: 'Запах мочи',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Нерезкий',
      ),
      LabBlankRow(
        printedName: 'Реакция мочи или PH',
        code: 'U_PH',
        name: 'Реакция мочи (pH)',
        printedUnit: '—',
        printedNorm: 'РН больше 4 и меньше 7',
        note: 'строгие границы',
      ),
      // «г/л» у относительной плотности, которая безразмерна, — единица
      // заведомо неверна: в черновике пусто.
      LabBlankRow(
        printedName: 'Плотность',
        code: 'U_SG',
        name: 'Плотность',
        printedUnit: 'г/л',
        printedNorm: '1,012г/л-1,022г/л',
        decimals: 3,
      ),
      LabBlankRow(
        printedName: 'Белок',
        code: 'U_PRO',
        name: 'Белок',
        unit: 'г/л',
        printedUnit: 'г/л',
        printedNorm: 'Отсутствует. До 0,033г/л',
        options: <String>['отсутствует'],
        decimals: 3,
      ),
      LabBlankRow(
        printedName: 'Глюкоза',
        code: 'U_GLU',
        name: 'Глюкоза',
        unit: 'ммоль/л',
        printedUnit: 'ммоль/л',
        printedNorm: 'Отсутствует. До 0,8 ммоль/л',
        options: <String>['отсутствует'],
      ),
      LabBlankRow(
        printedName: 'Кетоновые тела',
        code: 'U_KET',
        name: 'Кетоновые тела',
        valueType: kValueSemiQuant,
        options: <String>['−', '+', '++', '+++'],
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Билирубин',
        code: 'U_BIL',
        name: 'Билирубин',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Уробилиноген',
        code: 'U_UBG',
        name: 'Уробилиноген',
        unit: 'мг/л',
        printedUnit: 'мг/л',
        printedNorm: '5-10мг/л',
        decimals: 0,
      ),
      LabBlankRow(
        printedName: 'Гемоглобин',
        code: 'U_HB',
        name: 'Гемоглобин',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Эритроциты',
        code: 'U_RBC',
        name: 'Эритроциты',
        valueType: kValueText,
        unit: 'в поле зрения',
        printedUnit: 'в поле зрения',
        printedNorm:
            'До 3-х в поле зрения для женщин. Единичные в поле зрения для '
            'мужчин',
      ),
      LabBlankRow(
        printedName: 'Лейкоциты',
        code: 'U_WBC',
        name: 'Лейкоциты',
        valueType: kValueText,
        unit: 'в поле зрения',
        printedUnit: 'в поле зрения',
        printedNorm:
            'До 6-и в поле зрения для женщин. До 3-х в поле зрения для мужчин',
      ),
      LabBlankRow(
        printedName: 'Эпителиальные клетки',
        code: 'U_EPI',
        name: 'Эпителиальные клетки',
        valueType: kValueText,
        unit: 'в поле зрения',
        printedUnit: 'в поле зрения',
        printedNorm: 'До 10-и в поле зрения',
      ),
      LabBlankRow(
        printedName: 'Цилиндры',
        code: 'U_CAST',
        name: 'Цилиндры',
        valueType: kValueText,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      // «Текст или выбор — решает специалист»: текст, потому что вариантов
      // выбора на бумаге нет.
      LabBlankRow(
        printedName: 'Соли',
        code: 'U_SALT',
        name: 'Соли',
        valueType: kValueText,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Бактерии',
        code: 'U_BACT',
        name: 'Бактерии',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Грибы',
        code: 'U_FUNGI',
        name: 'Грибы',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
      LabBlankRow(
        printedName: 'Паразиты',
        code: 'U_PARASITES',
        name: 'Паразиты',
        valueType: kValueChoice,
        printedUnit: '—',
        printedNorm: 'Отсутствует',
      ),
    ],
  ),

  // §4.4 Фото 5 — «Почечный тесты» (sic; поколение C). Шапка и подвал — как
  // у мочи. Колонка «Норма» на бумаге сдвинута на строку вниз: напротив
  // «Мочевины» глазами читается «Ж 44-80» — нормы ниже записаны по порядку,
  // как в PLAN, и порядок утверждает специалист.
  LabBlankTemplate(
    planSection: '4.4',
    code: 'RENAL',
    name: 'Почечные тесты',
    paperTitle: 'Почечный тесты',
    headerFields: <String>['registered_at', 'institution'],
    signers: <String>['Исполнитель лаборант', 'Директор'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'Креатинин',
        code: 'CREA',
        name: 'Креатинин',
        unit: 'мкмоль/л',
        printedUnit: 'мкмоль/л',
        printedNorm: 'М 53-97 мкмоль/л; Ж 44-80 мкмоль/л',
        decimals: 0,
      ),
      // «мкмоль/л» при числах порядка ммоль/л — единица заведомо неверна.
      LabBlankRow(
        printedName: 'Мочевина',
        code: 'UREA',
        name: 'Мочевина',
        printedUnit: 'мкмоль/л',
        printedNorm: '1,7-8,3 мкмоль/л',
      ),
      LabBlankRow(
        printedName: 'Остаточный азот',
        code: 'NPN',
        name: 'Остаточный азот',
        unit: 'ммоль/л',
        printedUnit: 'ммоль/л',
        printedNorm: '14,3-28,6 ммоль/л',
      ),
      LabBlankRow(
        printedName: 'Мочевая кислота',
        code: 'UA',
        name: 'Мочевая кислота',
        unit: 'мкмоль/л',
        printedUnit: 'мкмоль/л',
        printedNorm: '143-416 мкмоль/л',
        decimals: 0,
      ),
    ],
  ),

  // §4.5 Фото 6 — «HUMA FIA» (поколение A). Шапка: «Кем направ. врач».
  // Подвал: «Дата», «подпись». КОЛОНКА ЕДИНИЦ СКОПИРОВАНА С КОАГУЛОГРАММЫ
  // (минут, %, г/л, секунд, Нг/мл) — все пять единиц пустые до утверждения
  // по инструкции набора HUMA FIA. Результаты вида «<0,10» вносятся
  // квалификатором значения, а не текстом.
  LabBlankTemplate(
    planSection: '4.5',
    code: 'HUMA_FIA',
    name: 'HUMA FIA',
    paperTitle: 'HUMA FIA',
    headerFields: <String>['referred_by'],
    signers: <String>['Подпись'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'd-dimer / Д-димер',
        code: 'DDIMER_FIA',
        name: 'Д-димер (HUMA FIA)',
        printedUnit: 'минут',
        printedNorm: '<550,00',
        decimals: 2,
      ),
      LabBlankRow(
        printedName: 'Анти-ccp (АЦЦП)',
        code: 'ACCP',
        name: 'АЦЦП (анти-CCP)',
        printedUnit: '%',
        printedNorm: '<45,00',
        decimals: 2,
      ),
      // На бумаге «прокальцитанин».
      LabBlankRow(
        printedName: 'PCT прокальцитанин',
        code: 'PCT',
        name: 'Прокальцитонин (PCT)',
        printedUnit: 'г/л',
        printedNorm: '<0,50',
        decimals: 2,
      ),
      // На бумаге «Tropinin / Тропинин».
      LabBlankRow(
        printedName: 'Tropinin / Тропинин',
        code: 'TROP',
        name: 'Тропонин',
        printedUnit: 'секунд',
        printedNorm: '<0,1000',
        decimals: 4,
      ),
      LabBlankRow(
        printedName: 'CRP / С реак. белок',
        code: 'CRP',
        name: 'С-реактивный белок (CRP)',
        printedUnit: 'Нг/мл',
        printedNorm: '<3,00',
        decimals: 2,
      ),
    ],
  ),

  // §4.6 Фото 7 — «Анализ кровь на сахар» (sic; поколение B). Подвал:
  // «Исследование провела» (женский род зашит в бланк). Материал (капилляр
  // или вена, натощак) на бланке не указан — поле пустое. В шапке —
  // «Адрес» пациента (сверка 09.12.2026: раньше это поле выпало).
  LabBlankTemplate(
    planSection: '4.6',
    code: 'GLU',
    name: 'Сахар крови',
    paperTitle: 'Анализ кровь на сахар',
    headerFields: <String>[kLabHeaderAddress],
    signers: <String>['Исследование провела'],
    rows: <LabBlankRow>[
      LabBlankRow(
        printedName: 'САХАР',
        code: 'GLU',
        name: 'Сахар',
        unit: 'ммоль/л',
        printedUnit: 'ммоль/л',
        printedNorm: '5,55ммоль/л',
        note: 'одна граница без «до» и без нижней',
        decimals: 2,
      ),
    ],
  ),
];

/// Id документа черновика бланка: `<клиника>__<код бланка>` — повторное
/// заведение того же бланка попадает в тот же документ, а не во второй.
/// Префикс клиники сверяют правила `analysis_types` (create): чужая клиника
/// не «займёт» этот id раньше хозяина.
String labBlankDocId(String clinicId, String code) => '${clinicId}__$code';

/// Ключ сравнения названий: регистр, «ё/е», пробелы и знаки не различаются.
String labTemplateNameKey(String name) => normalizeForSearch(name);

/// Строка диалога «Заполнить черновики бланков лаборатории».
class LabBlankSeedRow {
  const LabBlankSeedRow(this.template, {this.existing});

  final LabBlankTemplate template;

  /// Вид справочника с тем же кодом или названием — черновик НЕ заводится
  /// (дубль бланка — два одинаковых вида в выпадашке ввода результата).
  final AnalysisType? existing;

  bool get alreadyThere => existing != null;
}

/// Какие бланки можно завести, а какие уже есть в справочнике клиники.
///
/// Совпадение — по коду бланка (без учёта регистра) или по названию
/// ([labTemplateNameKey]) среди ВСЕХ видов, включая архивные: архивный вид
/// с тем же названием тоже «есть», и второй черновик рядом с ним сбил бы
/// поиск вида по названию у старых результатов.
///
/// С [clinicId] «есть» и документ с id [labBlankDocId] этого бланка, даже
/// если у него уже другие код и название: черновик пишется на этот id
/// (`batch.set`), и без этой проверки повторное заведение перезаписало бы
/// переименованный и дополненный специалистом вид.
List<LabBlankSeedRow> planLabBlankSeed(
  List<AnalysisType> existing, {
  List<LabBlankTemplate> templates = kLabBlankTemplates,
  String? clinicId,
}) {
  AnalysisType? match(LabBlankTemplate t) {
    final code = t.code.toLowerCase();
    final name = labTemplateNameKey(t.name);
    if (clinicId != null) {
      final id = labBlankDocId(clinicId, t.code);
      for (final e in existing) {
        if (e.id == id) return e;
      }
    }
    for (final e in existing) {
      if ((e.code ?? '').toLowerCase() == code) return e;
    }
    for (final e in existing) {
      if (labTemplateNameKey(e.name) == name) return e;
    }
    return null;
  }

  return <LabBlankSeedRow>[
    for (final t in templates) LabBlankSeedRow(t, existing: match(t)),
  ];
}
