/// Справочник ПРОСТОГО режима лаборатории (модуль «Бланк без утверждения»,
/// решение владельца 16.12.2026): нормы с бумажных бланков самой клиники и
/// анализы её прайса, у которых бумажного бланка нет.
///
/// ЗАЧЕМ ОТДЕЛЬНО ОТ [kLabBlankTemplates]. Черновики для «Лабораторного
/// процесса» заводятся БЕЗ норм (их утверждает заведующий, правило «не
/// придумывать нормы»), и этот контракт держит свой тест. В простом режиме
/// утверждения нет, а клиника ждёт на бланке ТУ ЖЕ норму, что печатала на
/// бумаге (жалоба 17.12.2026: «не выходит в печати норма»). Норма здесь — не
/// выдумка, а напечатанный текст бланка клиники ([LabBlankRow.printedNorm]),
/// без скобок; числовая граница — только там, где бумага её называет
/// однозначно. Где цифра на бумаге не пропечаталась (прямой билирубин,
/// амилаза) — нормы НЕТ: её впишет лаборатория в редакторе.
///
/// Анализы прайса без бланка ([kLabPriceTemplates]) — без норм: прайс норм не
/// печатает. Строки, которые уже есть на бланке клиники (АЛТ, креатинин…),
/// взяты с бланка вместе с его нормой.
library;

import 'analysis_component.dart';
import 'analysis_type.dart';
import 'lab_blank_templates.dart';
import '../../patients/domain/patient.dart' show kSexFemale, kSexMale;
import 'ref_rule.dart';

/// Норма строки бланка для простого режима: текст для печати и, если
/// бумага называет её числом, правило для пометки «вне нормы».
class LabPaperNorm {
  const LabPaperNorm(
    this.label, {
    this.refs = const <RefRule>[],
    this.normalOptions = const <String>[],
  });

  /// Колонка «Норма» на бланке — как напечатано на бумаге клиники.
  final String label;

  /// Числовые границы (пусто — только текст, без пометки).
  final List<RefRule> refs;

  /// Нормальные ответы для показателя-выбора (формоловая проба — «отр»).
  final List<String> normalOptions;
}

/// Нормы по коду показателя — с бумажных бланков (PLAN §4, фото 1–7).
const Map<String, LabPaperNorm> kLabPaperNorms = <String, LabPaperNorm>{
  // §4.1 Коагулограмма.
  'CLOT_TIME': LabPaperNorm('5-10', refs: [RefRule(low: 5, high: 10)]),
  'PTI': LabPaperNorm('60-120', refs: [RefRule(low: 60, high: 120)]),
  'FIB': LabPaperNorm('2-4', refs: [RefRule(low: 2, high: 4)]),
  'TT': LabPaperNorm('11-17,8', refs: [RefRule(low: 11, high: 17.8)]),
  'DDIMER': LabPaperNorm('<285', refs: [RefRule(high: 285, highStrict: true)]),
  'APTT': LabPaperNorm('25-36', refs: [RefRule(low: 25, high: 36)]),
  'INR': LabPaperNorm('0,85-1,15', refs: [RefRule(low: 0.85, high: 1.15)]),
  // §4.2 Печёночный тест. DBIL и AMY — цифра не пропечаталась: нормы нет.
  'TP': LabPaperNorm('63-84 г/л', refs: [RefRule(low: 63, high: 84)]),
  'ALB': LabPaperNorm('35-55 г/л', refs: [RefRule(low: 35, high: 55)]),
  'TBIL': LabPaperNorm(
    '3,3-17,0 мкмоль/л',
    refs: [RefRule(low: 3.3, high: 17)],
  ),
  'IBIL': LabPaperNorm(
    '3,3-17,0 мкмоль/л',
    refs: [RefRule(low: 3.3, high: 17)],
  ),
  'ALT': LabPaperNorm('до 31 МЕ/л', refs: [RefRule(high: 31)]),
  'AST': LabPaperNorm('до 31 МЕ/л', refs: [RefRule(high: 31)]),
  'THYMOL': LabPaperNorm('0-4 ед', refs: [RefRule(low: 0, high: 4)]),
  'SUBLIMATE': LabPaperNorm('1,6-2,2', refs: [RefRule(low: 1.6, high: 2.2)]),
  'FORMOL': LabPaperNorm('отр', normalOptions: ['отрицательно']),
  // Единица на бумаге («мкмоль/л») заведомо неверна — печатаем только числа.
  'CHOL': LabPaperNorm('3,87-6,71', refs: [RefRule(low: 3.87, high: 6.71)]),
  // §4.3 Анализ мочи.
  'U_COLOR': LabPaperNorm('П/Ц/Е/Ж'),
  'U_CLARITY': LabPaperNorm('Прозрачный'),
  'U_VOLUME': LabPaperNorm('40-50 мл', refs: [RefRule(low: 40, high: 50)]),
  'U_ODOR': LabPaperNorm('Нерезкий'),
  'U_PH': LabPaperNorm(
    'больше 4 и меньше 7',
    refs: [RefRule(low: 4, high: 7, lowStrict: true, highStrict: true)],
  ),
  'U_SG': LabPaperNorm('1,012-1,022', refs: [RefRule(low: 1.012, high: 1.022)]),
  'U_PRO': LabPaperNorm(
    'Отсутствует. До 0,033 г/л',
    refs: [RefRule(high: 0.033)],
    normalOptions: ['отсутствует'],
  ),
  'U_GLU': LabPaperNorm(
    'Отсутствует. До 0,8 ммоль/л',
    refs: [RefRule(high: 0.8)],
    normalOptions: ['отсутствует'],
  ),
  'U_KET': LabPaperNorm('Отсутствует', normalOptions: ['−']),
  'U_BIL': LabPaperNorm('Отсутствует'),
  'U_UBG': LabPaperNorm('5-10 мг/л', refs: [RefRule(low: 5, high: 10)]),
  'U_HB': LabPaperNorm('Отсутствует'),
  'U_RBC': LabPaperNorm('До 3-х в п/з для женщин. Единичные в п/з для мужчин'),
  'U_WBC': LabPaperNorm('До 6-и в п/з для женщин. До 3-х в п/з для мужчин'),
  'U_EPI': LabPaperNorm('До 10-и в поле зрения'),
  'U_CAST': LabPaperNorm('Отсутствует'),
  'U_SALT': LabPaperNorm('Отсутствует'),
  'U_BACT': LabPaperNorm('Отсутствует'),
  'U_FUNGI': LabPaperNorm('Отсутствует'),
  'U_PARASITES': LabPaperNorm('Отсутствует'),
  // §4.4 Почечные тесты. Мочевина: единица на бумаге неверна — только числа.
  'CREA': LabPaperNorm(
    'М 53-97, Ж 44-80 мкмоль/л',
    refs: [
      RefRule(sex: kSexMale, low: 53, high: 97),
      RefRule(sex: kSexFemale, low: 44, high: 80),
    ],
  ),
  'UREA': LabPaperNorm('1,7-8,3', refs: [RefRule(low: 1.7, high: 8.3)]),
  'NPN': LabPaperNorm(
    '14,3-28,6 ммоль/л',
    refs: [RefRule(low: 14.3, high: 28.6)],
  ),
  'UA': LabPaperNorm('143-416 мкмоль/л', refs: [RefRule(low: 143, high: 416)]),
  // §4.5 HUMA FIA — граница строгая («<»), единицы на бумаге неверны.
  'DDIMER_FIA': LabPaperNorm(
    '<550,00',
    refs: [RefRule(high: 550, highStrict: true)],
  ),
  'ACCP': LabPaperNorm('<45,00', refs: [RefRule(high: 45, highStrict: true)]),
  'PCT': LabPaperNorm('<0,50', refs: [RefRule(high: 0.5, highStrict: true)]),
  'TROP': LabPaperNorm('<0,1000', refs: [RefRule(high: 0.1, highStrict: true)]),
  'CRP': LabPaperNorm('<3,00', refs: [RefRule(high: 3, highStrict: true)]),
  // §4.6 Сахар: одна граница «5,55 ммоль/л».
  'GLU': LabPaperNorm('до 5,55 ммоль/л', refs: [RefRule(high: 5.55)]),
};

/// Показатель с нормой бумажного бланка (если она есть в [kLabPaperNorms]).
AnalysisComponent withPaperNorm(AnalysisComponent c) {
  final n = kLabPaperNorms[c.code];
  if (n == null) return c;
  return c.copyWith(
    printLabel: n.label,
    refs: n.refs,
    normalOptions: n.normalOptions.isEmpty ? null : n.normalOptions,
  );
}

/// Вид с нормами бумажных бланков для простого режима.
AnalysisType withPaperNorms(AnalysisType t) => t.copyWith(
  components: <AnalysisComponent>[
    for (final c in t.components) withPaperNorm(c),
  ],
);

/// Есть ли у вида что дописать нормами бумаги: показатель с кодом из
/// [kLabPaperNorms] без нормы для печати. Норму, которую лаборатория уже
/// вписала сама, не трогаем.
bool paperNormsMissing(AnalysisType t) => t.components.any(
  (c) =>
      kLabPaperNorms.containsKey(c.code) &&
      (c.printLabel == null || c.printLabel!.trim().isEmpty) &&
      c.refs.isEmpty,
);

/// Дописывает нормы бумаги только тем показателям, у которых нормы нет.
AnalysisType fillPaperNorms(AnalysisType t) => t.copyWith(
  components: <AnalysisComponent>[
    for (final c in t.components)
      (c.printLabel == null || c.printLabel!.trim().isEmpty) && c.refs.isEmpty
          ? withPaperNorm(c)
          : c,
  ],
);

LabBlankRow _row(String templateCode, String code) => kLabBlankTemplates
    .firstWhere((t) => t.code == templateCode)
    .rows
    .firstWhere((r) => r.code == code);

LabBlankRow _new(
  String code,
  String name, {
  String? unit,
  String valueType = kValueNumber,
  int decimals = 1,
}) => LabBlankRow(
  printedName: name,
  code: code,
  name: name,
  unit: unit,
  printedUnit: unit ?? '—',
  printedNorm: '—',
  valueType: valueType,
  decimals: decimals,
);

LabBlankTemplate _price(
  String code,
  String name,
  List<LabBlankRow> rows, {
  List<String> headerFields = const <String>['referred_by'],
}) => LabBlankTemplate(
  planSection: '4.7',
  code: code,
  name: name,
  paperTitle: name,
  rows: rows,
  headerFields: headerFields,
  signers: const <String>['Исполнитель лаборант', 'Директор'],
);

/// Анализы прайса клиники (фото 4, PLAN §4.7), у которых своего бумажного
/// бланка нет или которые продаются отдельно от бланка. Коды начинаются с
/// `P_` — документ вида `<клиника>__P_…` не пересекается с бланками.
final List<LabBlankTemplate> kLabPriceTemplates = <LabBlankTemplate>[
  _price('P_CBC', 'ОАК в развёрнутом виде', <LabBlankRow>[
    _new('WBC', 'Лейкоциты (WBC)', unit: '×10⁹/л'),
    _new('LYM_ABS', 'Лимфоциты (LYM#)', unit: '×10⁹/л'),
    _new('MID_ABS', 'Средние клетки (MID#)', unit: '×10⁹/л'),
    _new('GRA_ABS', 'Гранулоциты (GRA#)', unit: '×10⁹/л'),
    _new('LYM_PCT', 'Лимфоциты (LYM%)', unit: '%'),
    _new('MID_PCT', 'Средние клетки (MID%)', unit: '%'),
    _new('GRA_PCT', 'Гранулоциты (GRA%)', unit: '%'),
    _new('RBC', 'Эритроциты (RBC)', unit: '×10¹²/л', decimals: 2),
    _new('HGB', 'Гемоглобин (HGB)', unit: 'г/л', decimals: 0),
    _new('HCT', 'Гематокрит (HCT)', unit: '%'),
    _new('MCV', 'Средний объём эритроцита (MCV)', unit: 'фл'),
    _new('MCH', 'Среднее содержание Hb (MCH)', unit: 'пг'),
    _new('MCHC', 'Средняя концентрация Hb (MCHC)', unit: 'г/л', decimals: 0),
    _new('RDW_CV', 'Ширина распределения эритроцитов (RDW-CV)', unit: '%'),
    _new('PLT', 'Тромбоциты (PLT)', unit: '×10⁹/л', decimals: 0),
    _new('MPV', 'Средний объём тромбоцита (MPV)', unit: 'фл'),
    _new('PCT_PLT', 'Тромбокрит (PCT)', unit: '%', decimals: 2),
    _new('PDW', 'Ширина распределения тромбоцитов (PDW)', unit: '%'),
    _new('ESR', 'СОЭ', unit: 'мм/ч', decimals: 0),
  ]),
  _price('P_HGB', 'Определение гемоглобина', <LabBlankRow>[
    _new('HGB', 'Гемоглобин', unit: 'г/л', decimals: 0),
  ]),
  _price('P_U_PRO', 'Анализ мочи на белок', <LabBlankRow>[
    _row('URINE', 'U_PRO'),
  ]),
  _price('P_NECHIP', 'Анализ мочи по Ничипоренко', <LabBlankRow>[
    _new('N_WBC', 'Лейкоциты', unit: 'в 1 мл', decimals: 0),
    _new('N_RBC', 'Эритроциты', unit: 'в 1 мл', decimals: 0),
    _new('N_CAST', 'Цилиндры', unit: 'в 1 мл', decimals: 0),
  ]),
  _price('P_ZIMN', 'Анализ мочи по Зимницкому', <LabBlankRow>[
    _new('ZIMN', 'Результат', valueType: kValueText),
  ]),
  _price('P_BILE_PIG', 'Желчные пигменты', <LabBlankRow>[
    _new('BILE_PIG', 'Желчные пигменты', valueType: kValuePosNeg),
  ]),
  _price('P_FE', 'Железо', <LabBlankRow>[_new('FE', 'Железо')]),
  _price('P_CA', 'Кальций', <LabBlankRow>[_new('CA', 'Кальций', decimals: 2)]),
  _price('P_SPERM', 'Спермограмма', <LabBlankRow>[
    _new('SPERM', 'Результат', valueType: kValueText),
  ]),
  _price('P_CHOL', 'Общий холестерин', <LabBlankRow>[
    _row('LIVER_TEST', 'CHOL'),
  ]),
  _price('P_AMY', 'Альфа-амилаза крови', <LabBlankRow>[
    _row('LIVER_TEST', 'AMY'),
  ]),
  _price('P_TP', 'Общий белок', <LabBlankRow>[_row('LIVER_TEST', 'TP')]),
  _price('P_ALT', 'АЛТ', <LabBlankRow>[_row('LIVER_TEST', 'ALT')]),
  _price('P_AST', 'АСТ', <LabBlankRow>[_row('LIVER_TEST', 'AST')]),
  _price('P_ALB', 'Альбумин', <LabBlankRow>[_row('LIVER_TEST', 'ALB')]),
  _price('P_CREA', 'Креатинин', <LabBlankRow>[_row('RENAL', 'CREA')]),
  _price('P_UREA', 'Мочевина', <LabBlankRow>[_row('RENAL', 'UREA')]),
  _price('P_NPN', 'Остаточный азот', <LabBlankRow>[_row('RENAL', 'NPN')]),
  _price('P_RHEUM', 'Ревмотесты', <LabBlankRow>[
    _row('HUMA_FIA', 'CRP'),
    _new('RF', 'Ревматоидный фактор (РФ)'),
    _new('ASLO', 'Антистрептолизин-О (АСЛО)'),
  ]),
  _price('P_CRP', 'СРБ', <LabBlankRow>[_row('HUMA_FIA', 'CRP')]),
  _price('P_RF', 'РФ', <LabBlankRow>[_new('RF', 'Ревматоидный фактор (РФ)')]),
  _price('P_ASLO', 'АСЛО', <LabBlankRow>[
    _new('ASLO', 'Антистрептолизин-О (АСЛО)'),
  ]),
  _price('P_PTI_INR', 'ПТИ, МНО', <LabBlankRow>[
    _row('COAG', 'PTI'),
    _row('COAG', 'INR'),
  ]),
  _price('P_PTV', 'ПТВ (протромбиновое время)', <LabBlankRow>[
    _new('PTV', 'Протромбиновое время', unit: 'секунд'),
  ]),
  _price('P_APTT', 'АЧТВ', <LabBlankRow>[_row('COAG', 'APTT')]),
  _price('P_BRUC', 'Бруцеллёз', <LabBlankRow>[
    _new('BRUC', 'Бруцеллёз', valueType: kValuePosNeg),
  ]),
  _price('P_DDIMER', 'Д-димер', <LabBlankRow>[_row('HUMA_FIA', 'DDIMER_FIA')]),
  _price('P_PCT', 'Прокальцитонин', <LabBlankRow>[_row('HUMA_FIA', 'PCT')]),
  _price('P_ACCP', 'АЦЦП', <LabBlankRow>[_row('HUMA_FIA', 'ACCP')]),
  _price('P_TROP', 'Тропонин', <LabBlankRow>[_row('HUMA_FIA', 'TROP')]),
  _price('P_HBA1C', 'Гликогемоглобин', <LabBlankRow>[
    _new('HBA1C', 'Гликированный гемоглобин (HbA1c)', unit: '%'),
  ]),
  _price('P_TSH', 'ТТГ', <LabBlankRow>[_new('TSH', 'ТТГ', decimals: 2)]),
  _price('P_FT4', 'Т4 свободный', <LabBlankRow>[
    _new('FT4', 'Т4 свободный', decimals: 2),
  ]),
];

/// Вид прайса: подсказка «На бланке: норма «—»» у строки без бланка была
/// бы неправдой — её нет.
AnalysisType _priceType(LabBlankTemplate t) {
  final type = withPaperNorms(t.toType());
  return type.copyWith(
    components: <AnalysisComponent>[
      for (final c in type.components)
        (c.paperLabel ?? '').startsWith('На бланке: норма «—»')
            ? c.copyWith(clearPaperLabel: true)
            : c,
    ],
  );
}

/// Все виды простого режима — бланки клиники и прайс — с нормами бумаги.
List<LabSimpleCatalogEntry> labSimpleCatalog() => <LabSimpleCatalogEntry>[
  for (final t in kLabBlankTemplates)
    LabSimpleCatalogEntry(t.code, withPaperNorms(t.toType())),
  for (final t in kLabPriceTemplates)
    LabSimpleCatalogEntry(t.code, _priceType(t)),
];

/// Вид справочника простого режима и код его документа.
class LabSimpleCatalogEntry {
  const LabSimpleCatalogEntry(this.code, this.type);
  final String code;
  final AnalysisType type;
}
