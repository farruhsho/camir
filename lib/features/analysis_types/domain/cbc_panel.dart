import '../../patients/domain/patient.dart' show kSexFemale, kSexMale;
import 'analysis_component.dart';
import 'ref_rule.dart';

/// Общий анализ крови (ОАК) как ПАНЕЛЬ показателей.
///
/// Раньше ОАК был одной строкой свободного текста — в справочнике `kAnalysisTypes`
/// он так и записан: `'ОАК'`. Это блокировало сразу пять вещей:
///  * FIB-4 и APRI — оба индекса требуют тромбоциты ЧИСЛОМ;
///  * график динамики показателя по пациенту;
///  * приём выгрузки с гематологического анализатора (прибор отдаёт ~22
///    значения, а приземлять их было некуда);
///  * критические значения;
///  * референсы по полу и возрасту.
///
/// Коды показателей — общепринятые латинские аббревиатуры, совпадающие с тем,
/// что отдают анализаторы (Mindray, Sysmex, Dymind) в ASTM/HL7. Это сделано
/// заранее и намеренно: когда появится мост к прибору, сопоставление кодов
/// сведётся к таблице соответствий, а не к переписыванию модели.
///
/// ВАЖНО про референсы. Значения ниже — типовые взрослые нормы, они ДОЛЖНЫ быть
/// сверены с методиками конкретной лаборатории и при необходимости изменены в
/// справочнике: нормы зависят от прибора и реагентов. Здесь они играют роль
/// разумного стартового набора, а не медицинского авторитета.
const String kCbcCode = 'CBC';

/// Показатели гемограммы и лейкоформулы.
const List<AnalysisComponent> kCbcComponents = <AnalysisComponent>[
  AnalysisComponent(
    code: 'WBC',
    name: 'Лейкоциты',
    unit: '10⁹/л',
    decimals: 2,
    refs: <RefRule>[
      RefRule(low: 4.0, high: 9.0, criticalLow: 1.5, criticalHigh: 30.0),
    ],
  ),
  AnalysisComponent(
    code: 'RBC',
    name: 'Эритроциты',
    unit: '10¹²/л',
    decimals: 2,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 4.0, high: 5.5),
      RefRule(sex: kSexFemale, low: 3.7, high: 4.7),
    ],
  ),
  // Гемоглобин — классический пример показателя, который БЕЗ пола пациента
  // нельзя оценить: мужская и женская нормы не пересекаются на нижней границе.
  AnalysisComponent(
    code: 'HGB',
    name: 'Гемоглобин',
    unit: 'г/л',
    decimals: 0,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 130, high: 170, criticalLow: 70),
      RefRule(sex: kSexFemale, low: 120, high: 150, criticalLow: 70),
    ],
  ),
  AnalysisComponent(
    code: 'HCT',
    name: 'Гематокрит',
    unit: '%',
    decimals: 1,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 39, high: 49),
      RefRule(sex: kSexFemale, low: 35, high: 45),
    ],
  ),
  AnalysisComponent(
    code: 'MCV',
    name: 'Средний объём эритроцита',
    unit: 'фл',
    refs: <RefRule>[RefRule(low: 80, high: 100)],
  ),
  AnalysisComponent(
    code: 'MCH',
    name: 'Среднее содержание Hb в эритроците',
    unit: 'пг',
    refs: <RefRule>[RefRule(low: 27, high: 34)],
  ),
  AnalysisComponent(
    code: 'MCHC',
    name: 'Средняя концентрация Hb',
    unit: 'г/л',
    decimals: 0,
    refs: <RefRule>[RefRule(low: 320, high: 360)],
  ),
  AnalysisComponent(
    code: 'RDW',
    name: 'Ширина распределения эритроцитов',
    unit: '%',
    refs: <RefRule>[RefRule(low: 11.5, high: 14.5)],
  ),
  // Тромбоциты — вход в FIB-4 и APRI. Ради них панель и заводится в первую
  // очередь: без числа тромбоцитов ни один индекс фиброза не считается.
  AnalysisComponent(
    code: 'PLT',
    name: 'Тромбоциты',
    unit: '10⁹/л',
    decimals: 0,
    refs: <RefRule>[
      RefRule(low: 150, high: 400, criticalLow: 50, criticalHigh: 1000),
    ],
  ),
  AnalysisComponent(
    code: 'MPV',
    name: 'Средний объём тромбоцита',
    unit: 'фл',
    refs: <RefRule>[RefRule(low: 7.4, high: 10.4)],
  ),
  AnalysisComponent(
    code: 'NEUT_PCT',
    name: 'Нейтрофилы',
    unit: '%',
    refs: <RefRule>[RefRule(low: 47, high: 72)],
  ),
  AnalysisComponent(
    code: 'LYMPH_PCT',
    name: 'Лимфоциты',
    unit: '%',
    refs: <RefRule>[RefRule(low: 19, high: 37)],
  ),
  AnalysisComponent(
    code: 'MONO_PCT',
    name: 'Моноциты',
    unit: '%',
    refs: <RefRule>[RefRule(low: 3, high: 11)],
  ),
  AnalysisComponent(
    code: 'EO_PCT',
    name: 'Эозинофилы',
    unit: '%',
    refs: <RefRule>[RefRule(low: 0.5, high: 5)],
  ),
  AnalysisComponent(
    code: 'BASO_PCT',
    name: 'Базофилы',
    unit: '%',
    refs: <RefRule>[RefRule(low: 0, high: 1)],
  ),
  AnalysisComponent(
    code: 'NEUT_ABS',
    name: 'Нейтрофилы абс.',
    unit: '10⁹/л',
    decimals: 2,
    refs: <RefRule>[RefRule(low: 2.0, high: 7.0, criticalLow: 0.5)],
  ),
  AnalysisComponent(
    code: 'LYMPH_ABS',
    name: 'Лимфоциты абс.',
    unit: '10⁹/л',
    decimals: 2,
    refs: <RefRule>[RefRule(low: 1.2, high: 3.0)],
  ),
  AnalysisComponent(
    code: 'ESR',
    name: 'СОЭ',
    unit: 'мм/ч',
    decimals: 0,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 0, high: 15),
      RefRule(sex: kSexFemale, low: 0, high: 20),
    ],
  ),
];

/// Биохимия печени — вторая профильная панель центра.
///
/// АЛТ и АСТ уже есть в справочнике отдельными видами; панель нужна, чтобы они
/// сдавались и читались вместе, а FIB-4/APRI брали АСТ из той же записи, что и
/// тромбоциты. Нормы АЛТ/АСТ различаются по полу.
const String kLiverPanelCode = 'LIVER';

const List<AnalysisComponent> kLiverComponents = <AnalysisComponent>[
  AnalysisComponent(
    code: 'ALT',
    name: 'АЛТ',
    unit: 'Ед/л',
    decimals: 0,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 0, high: 41),
      RefRule(sex: kSexFemale, low: 0, high: 33),
    ],
  ),
  AnalysisComponent(
    code: 'AST',
    name: 'АСТ',
    unit: 'Ед/л',
    decimals: 0,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 0, high: 40),
      RefRule(sex: kSexFemale, low: 0, high: 32),
    ],
  ),
  AnalysisComponent(
    code: 'GGT',
    name: 'ГГТП',
    unit: 'Ед/л',
    decimals: 0,
    refs: <RefRule>[
      RefRule(sex: kSexMale, low: 0, high: 60),
      RefRule(sex: kSexFemale, low: 0, high: 40),
    ],
  ),
  AnalysisComponent(
    code: 'ALP',
    name: 'Щелочная фосфатаза',
    unit: 'Ед/л',
    decimals: 0,
    refs: <RefRule>[RefRule(low: 40, high: 150)],
  ),
  AnalysisComponent(
    code: 'TBIL',
    name: 'Билирубин общий',
    unit: 'мкмоль/л',
    refs: <RefRule>[RefRule(low: 3.4, high: 20.5, criticalHigh: 100)],
  ),
  AnalysisComponent(
    code: 'DBIL',
    name: 'Билирубин прямой',
    unit: 'мкмоль/л',
    refs: <RefRule>[RefRule(low: 0, high: 5.1)],
  ),
  AnalysisComponent(
    code: 'ALB',
    name: 'Альбумин',
    unit: 'г/л',
    decimals: 0,
    refs: <RefRule>[RefRule(low: 35, high: 52, criticalLow: 20)],
  ),
  AnalysisComponent(
    code: 'TP',
    name: 'Общий белок',
    unit: 'г/л',
    decimals: 0,
    refs: <RefRule>[RefRule(low: 64, high: 83)],
  ),
];
