/// Стартовый прайс «Лаборатория Зелёный Мир» (docs/ibn_sina/PLAN.md §4.7,
/// решение владельца по умолчанию 3) и план его внесения в прайс клиники.
///
/// ЗАЧЕМ В КОДЕ, А НЕ РУКАМИ. Тридцать семь позиций регистратор «Ибн Сина»
/// вбивал бы по одной, с опечатками самого прайса («Д-димир»,
/// «Прокольцитонин», «Ж.пегменты») — и одно исследование жило бы в прайсе
/// под тремя именами. Здесь список читаемыми названиями, а напечатанное
/// название каждой позиции сохранено рядом ([LabPriceItem.printed]) — чтобы
/// сверить с бумагой построчно.
///
/// ЧЕГО ЗДЕСЬ НЕТ НАМЕРЕННО.
///  * Медицинских норм. Прайс — это цены, а нормы действуют только после
///    утверждения специалистом с источником (§7, п. 2).
///  * Утверждения цен системой. Валюта, дата и срок действия в прайсе не
///    напечатаны, и прайс принадлежит «Зелёному Миру», а не клинике. Цены
///    проверяет и сохраняет сама клиника: диалог отмечает строки, даёт
///    поправить цену и ничего не пишет без нажатия «Добавить».
///  * Привязки услуг к видам анализов — это фаза 2.
library;

import '../../../core/search/patient_search_index.dart';
import '../../../core/utils/formatters.dart';
import '../../payments/domain/service_item.dart';
import 'referral_kind.dart';

/// Разделы каталога. Порядок — порядок групп в диалоге. Напечатанный прайс
/// раскладывал мочу и спермограмму в «Клинические исследования крови», а
/// коагуляцию, серологию и гормоны — в «Биохимические»; для каталога нужна
/// своя группировка (§4.7).
const String kLabGroupHematology = 'Гематология';
const String kLabGroupClinical = 'Общеклинические';
const String kLabGroupBiochemistry = 'Биохимия';
const String kLabGroupCoagulation = 'Коагуляция';
const String kLabGroupImmunochemistry = 'Иммунохимия';
const String kLabGroupHormones = 'Гормоны';
const String kLabGroupSerology = 'Серология';

const List<String> kLabPriceGroups = <String>[
  kLabGroupHematology,
  kLabGroupClinical,
  kLabGroupBiochemistry,
  kLabGroupCoagulation,
  kLabGroupImmunochemistry,
  kLabGroupHormones,
  kLabGroupSerology,
];

/// Название источника — в предупреждении и в журнале.
const String kLabPriceSource = 'Лаборатория Зелёный Мир';

/// Предупреждение над списком: цены чужого прайса без даты и валюты.
const String kLabPriceWarning =
    'Цены из прайса «$kLabPriceSource», дата и валюта в нём не напечатаны — '
    'проверьте перед сохранением.';

/// Направление, в которое ложатся услуги прайса.
const String kLabDirectionName = 'Лабораторные анализы';

/// Позиция прайса.
class LabPriceItem {
  const LabPriceItem(
    this.code,
    this.printed,
    this.name,
    this.price,
    this.group,
  );

  /// Номер строки на фото прайса: «К» — «Клинические исследования крови»,
  /// «Б» — «Биохимические исследования» (как в §4.7).
  final String code;

  /// Название так, как оно НАПЕЧАТАНО (с опечатками) — для сверки с бумагой.
  final String printed;

  /// Читаемое исправленное название — оно и уходит в прайс.
  final String name;

  /// Цена из прайса (валюта не напечатана; предположительно сом).
  final num price;

  /// Раздел каталога ([kLabPriceGroups]); пишется в категорию услуги.
  final String group;
}

/// Все 37 позиций прайса, построчно по фото 4 (§4.7).
///
/// | №   | Напечатано                                               | В прайс клиники                          |
/// |-----|----------------------------------------------------------|------------------------------------------|
/// | К1  | ОАК в развёрнутом виде                                    | Общий анализ крови (развёрнутый)          |
/// | К2  | Определения гемоглобина                                   | Гемоглобин                               |
/// | К3  | ОАМ                                                      | Общий анализ мочи (ОАМ)                   |
/// | К4  | Анализ мочи на белок                                      | Белок в моче                             |
/// | К5  | Анализ мочи по Ничипоренко                                | Анализ мочи по Нечипоренко               |
/// | К6  | Анализ мочи по Зимницкому                                 | Анализ мочи по Зимницкому                |
/// | К7  | Ж.пегменты                                               | Желчные пигменты                         |
/// | К8  | Железа                                                   | Железо                                   |
/// | К9  | Кальций                                                  | Кальций                                  |
/// | К10 | Спермограмма                                             | Спермограмма                             |
/// | Б1  | Глюкоза крови                                            | Глюкоза крови                            |
/// | Б2  | Общ.холестерин                                           | Холестерин общий                         |
/// | Б3  | Альфа-амилаза крови                                      | Альфа-амилаза                            |
/// | Б4  | Общий белок                                              | Общий белок                              |
/// | Б5  | Печеночные тесты                                         | Печёночные тесты (комплекс)              |
/// | Б6  | АЛТ                                                      | АЛТ                                      |
/// | Б7  | АСТ                                                      | АСТ                                      |
/// | Б8  | Почечные тесты                                           | Почечные тесты (комплекс)                |
/// | Б9  | Креатинин                                                | Креатинин                                |
/// | Б10 | Мочевина                                                 | Мочевина                                 |
/// | Б11 | Ост.азот                                                 | Остаточный азот                          |
/// | Б12 | Ревмотесты                                               | Ревмотесты (комплекс)                    |
/// | Б13 | СРБ                                                      | С-реактивный белок (СРБ)                 |
/// | Б14 | РФ                                                       | Ревматоидный фактор (РФ)                 |
/// | Б15 | АСЛО                                                     | Антистрептолизин-О (АСЛО)                |
/// | Б16 | ПТИ, МНО                                                 | ПТИ, МНО                                 |
/// | Б17 | ПТВ (протромбированый время)                             | Протромбиновое время (ПТВ)               |
/// | Б18 | АЧТВ (активированый частичное тромбопластиновое время)   | АЧТВ                                     |
/// | Б19 | Бруцеллез                                                | Бруцеллёз                                |
/// | Б20 | Альбумин                                                 | Альбумин                                 |
/// | Б21 | Д-димир                                                  | Д-димер                                  |
/// | Б22 | Прокольцитонин                                           | Прокальцитонин                           |
/// | Б23 | АЦЦП                                                     | АЦЦП                                     |
/// | Б24 | Тропонин                                                 | Тропонин                                 |
/// | Б25 | Гликогемоглобин                                          | Гликированный гемоглобин (HbA1c)          |
/// | Б26 | ТТГ                                                      | ТТГ                                      |
/// | Б27 | Т4 свободный                                             | Т4 свободный                             |
///
/// Группа СРБ — «Иммунохимия»: он стоит в бланке HUMA FIA (§4.5); какой
/// метод у позиции прайса, план просит уточнить — переложить услугу в другую
/// категорию клиника может обычной правкой.
const List<LabPriceItem> kLabPriceList = <LabPriceItem>[
  LabPriceItem(
    'К1',
    'ОАК в развёрнутом виде',
    'Общий анализ крови (развёрнутый)',
    300,
    kLabGroupHematology,
  ),
  LabPriceItem(
    'К2',
    'Определения гемоглобина',
    'Гемоглобин',
    150,
    kLabGroupHematology,
  ),
  LabPriceItem('К3', 'ОАМ', 'Общий анализ мочи (ОАМ)', 150, kLabGroupClinical),
  LabPriceItem(
    'К4',
    'Анализ мочи на белок',
    'Белок в моче',
    70,
    kLabGroupClinical,
  ),
  LabPriceItem(
    'К5',
    'Анализ мочи по Ничипоренко',
    'Анализ мочи по Нечипоренко',
    150,
    kLabGroupClinical,
  ),
  LabPriceItem(
    'К6',
    'Анализ мочи по Зимницкому',
    'Анализ мочи по Зимницкому',
    150,
    kLabGroupClinical,
  ),
  LabPriceItem('К7', 'Ж.пегменты', 'Желчные пигменты', 100, kLabGroupClinical),
  LabPriceItem('К8', 'Железа', 'Железо', 300, kLabGroupBiochemistry),
  LabPriceItem('К9', 'Кальций', 'Кальций', 300, kLabGroupBiochemistry),
  LabPriceItem('К10', 'Спермограмма', 'Спермограмма', 300, kLabGroupClinical),
  LabPriceItem(
    'Б1',
    'Глюкоза крови',
    'Глюкоза крови',
    200,
    kLabGroupBiochemistry,
  ),
  LabPriceItem(
    'Б2',
    'Общ.холестерин',
    'Холестерин общий',
    200,
    kLabGroupBiochemistry,
  ),
  LabPriceItem(
    'Б3',
    'Альфа-амилаза крови',
    'Альфа-амилаза',
    300,
    kLabGroupBiochemistry,
  ),
  LabPriceItem('Б4', 'Общий белок', 'Общий белок', 200, kLabGroupBiochemistry),
  LabPriceItem(
    'Б5',
    'Печеночные тесты',
    'Печёночные тесты (комплекс)',
    550,
    kLabGroupBiochemistry,
  ),
  LabPriceItem('Б6', 'АЛТ', 'АЛТ', 200, kLabGroupBiochemistry),
  LabPriceItem('Б7', 'АСТ', 'АСТ', 200, kLabGroupBiochemistry),
  LabPriceItem(
    'Б8',
    'Почечные тесты',
    'Почечные тесты (комплекс)',
    550,
    kLabGroupBiochemistry,
  ),
  LabPriceItem('Б9', 'Креатинин', 'Креатинин', 200, kLabGroupBiochemistry),
  LabPriceItem('Б10', 'Мочевина', 'Мочевина', 200, kLabGroupBiochemistry),
  LabPriceItem(
    'Б11',
    'Ост.азот',
    'Остаточный азот',
    200,
    kLabGroupBiochemistry,
  ),
  LabPriceItem(
    'Б12',
    'Ревмотесты',
    'Ревмотесты (комплекс)',
    500,
    kLabGroupSerology,
  ),
  LabPriceItem(
    'Б13',
    'СРБ',
    'С-реактивный белок (СРБ)',
    200,
    kLabGroupImmunochemistry,
  ),
  LabPriceItem('Б14', 'РФ', 'Ревматоидный фактор (РФ)', 200, kLabGroupSerology),
  LabPriceItem(
    'Б15',
    'АСЛО',
    'Антистрептолизин-О (АСЛО)',
    200,
    kLabGroupSerology,
  ),
  LabPriceItem('Б16', 'ПТИ, МНО', 'ПТИ, МНО', 400, kLabGroupCoagulation),
  LabPriceItem(
    'Б17',
    'ПТВ (протромбированый время)',
    'Протромбиновое время (ПТВ)',
    250,
    kLabGroupCoagulation,
  ),
  LabPriceItem(
    'Б18',
    'АЧТВ (активированый частичное тромбопластиновое время)',
    'АЧТВ',
    300,
    kLabGroupCoagulation,
  ),
  LabPriceItem('Б19', 'Бруцеллез', 'Бруцеллёз', 200, kLabGroupSerology),
  LabPriceItem('Б20', 'Альбумин', 'Альбумин', 200, kLabGroupBiochemistry),
  LabPriceItem('Б21', 'Д-димир', 'Д-димер', 1300, kLabGroupImmunochemistry),
  LabPriceItem(
    'Б22',
    'Прокольцитонин',
    'Прокальцитонин',
    600,
    kLabGroupImmunochemistry,
  ),
  LabPriceItem('Б23', 'АЦЦП', 'АЦЦП', 1000, kLabGroupImmunochemistry),
  LabPriceItem('Б24', 'Тропонин', 'Тропонин', 700, kLabGroupImmunochemistry),
  LabPriceItem(
    'Б25',
    'Гликогемоглобин',
    'Гликированный гемоглобин (HbA1c)',
    750,
    kLabGroupBiochemistry,
  ),
  LabPriceItem('Б26', 'ТТГ', 'ТТГ', 500, kLabGroupHormones),
  LabPriceItem('Б27', 'Т4 свободный', 'Т4 свободный', 500, kLabGroupHormones),
];

/// Позиция прайса в диалоге: уже есть в прайсе клиники или её можно
/// добавить.
class LabPriceRow {
  const LabPriceRow(this.item, {this.existing});

  final LabPriceItem item;

  /// Услуга клиники с тем же названием (исправленным или напечатанным) —
  /// позиция уже в прайсе и повторно не добавляется. `null` — нет.
  final ServiceItem? existing;

  bool get alreadyThere => existing != null;
}

/// Ключ сравнения названий: регистр, «ё», пробелы и знаки — как у поиска
/// пациентов, чтобы «Желчные  пигменты» и «желчные пигменты» были одним.
String labServiceKey(String name) => normalizeForSearch(name);

/// Строки диалога: каждая позиция прайса и найденная у клиники услуга с тем
/// же названием. Ищется и по исправленному, и по напечатанному названию:
/// клиника, внёсшая «ОАМ» руками, не получит рядом «Общий анализ мочи
/// (ОАМ)». Скрытые услуги тоже считаются: вернуть скрытую — «Показать», а
/// не дубль.
List<LabPriceRow> labPriceRows(List<ServiceItem> clinicServices) {
  final byKey = <String, ServiceItem>{};
  for (final s in clinicServices) {
    byKey.putIfAbsent(labServiceKey(s.name), () => s);
  }
  return <LabPriceRow>[
    for (final item in kLabPriceList)
      LabPriceRow(
        item,
        existing:
            byKey[labServiceKey(item.name)] ??
            byKey[labServiceKey(item.printed)],
      ),
  ];
}

/// Ошибка цены строки или `null` — те же пределы, что у услуги
/// ([kServicePriceLimit], больше нуля): иначе сервер ответил бы
/// «Недостаточно прав».
String? labPriceError(String raw) {
  final n = num.tryParse(raw.trim().replaceAll(',', '.'));
  if (n == null || !n.isFinite || n <= 0) return 'цена больше нуля';
  if (n >= kServicePriceLimit) return 'слишком большая цена';
  return null;
}

/// Выбранная позиция с ценой, которую оставил администратор.
class LabPriceChoice {
  const LabPriceChoice(this.item, this.price);

  final LabPriceItem item;
  final num price;
}

/// Что запишет «Добавить»: только выбранные позиции, которых в прайсе ещё
/// нет. Повторы по названию отбрасываются и здесь — диалог мог быть открыт
/// до того, как другое рабочее место добавило ту же услугу.
List<LabPriceChoice> labPriceToAdd(
  List<LabPriceChoice> chosen,
  List<ServiceItem> clinicServices,
) {
  final taken = <String>{for (final s in clinicServices) labServiceKey(s.name)};
  final out = <LabPriceChoice>[];
  for (final c in chosen) {
    final key = labServiceKey(c.item.name);
    if (taken.contains(key) || taken.contains(labServiceKey(c.item.printed))) {
      continue;
    }
    taken.add(key);
    out.add(c);
  }
  return out;
}

/// Сохранённое направление «Лабораторные анализы» клиники (по названию, в
/// том числе скрытое) или `null`. Стандартный список из кода, ещё не
/// сохранённый клиникой, не считается: такого направления в нём нет, а
/// «найти» несохранённое значило бы привязать услуги к ключу, которого в
/// базе клиники нет.
ReferralKind? findLabDirection(ReferralKindsLoad load) {
  final want = labServiceKey(kLabDirectionName);
  for (final k in load.kinds) {
    if (!k.isUnsaved && labServiceKey(k.name) == want) return k;
  }
  return null;
}

/// Строка журнала о наполнении: сколько и каких услуг добавлено и где цена
/// отличается от напечатанной — по журналу потом сверяют, кто какую цену
/// утвердил.
String labSeedAuditSummary(List<LabPriceChoice> added) {
  String one(LabPriceChoice c) {
    final money = formatMoney(c.price.toString());
    return c.price == c.item.price
        ? '«${c.item.name}» $money'
        : '«${c.item.name}» $money (в прайсе '
              '${formatMoney(c.item.price.toString())})';
  }

  return 'Из прайса «$kLabPriceSource» добавлено услуг: ${added.length} — '
      '${added.map(one).join(', ')}';
}
