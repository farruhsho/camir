/// Услуга прайс-листа клиники «Цадмир» (коллекция Firestore `services`).
///
/// Простой immutable-класс. Цена — в KGS «сом». По умолчанию ФИКСИРОВАННАЯ:
/// Регистратура берёт её из прайса, вписать свою цену при регистрации
/// нельзя. Услуга с выключателем «Фиксированная цена» = нет ([priceFixed])
/// — исключение: сумму вводит регистратор (см. [priceFixed]). Неактивные
/// услуги ([active] = false) не предлагаются в форме оплаты, но остаются в
/// справочнике (историю прошлых платежей не ломаем).
class ServiceItem {
  const ServiceItem({
    required this.id,
    required this.name,
    required this.price,
    this.category,
    this.active = true,
    this.referral,
    this.kind,
    this.analysisTypeIds = const <String>[],
    this.priceFixed = true,
  });

  final String id;
  final String name;

  /// Цена в сомах; `null` — цена в документе не задана или не читается
  /// (нет поля, строка, ноль, минус).
  ///
  /// Раньше здесь подставлялся 0: услуга с битой ценой приходила в
  /// Регистратуру как «0 сом», приём записывался бесплатным и проходил мимо
  /// кассы. «Цены нет» — не «бесплатно»: такую услугу нельзя выбрать для
  /// приёма или добавить в платёж, экран говорит «цена не задана».
  final num? price;
  final String? category;
  final bool active;

  /// Ключ направления (`ReferralKind.key`), которому принадлежит услуга:
  /// Регистратура сначала выбирает направление, потом услугу ЭТОГО
  /// направления. `null` — услуга заведена до направлений («без
  /// направления»).
  final String? referral;

  /// Вид услуги (`services.kind`): один из [kServiceKinds] — анализ,
  /// консультация, процедура, другое. `null` — вид не указан: так заведены
  /// все услуги до «Ибн Сина», и это не «другое» — экран говорит «вид не
  /// указан». Значение не из списка хранится как есть (его записала более
  /// новая сборка) и показывается словами, а не подменяется.
  final String? kind;

  /// Виды анализов, которые порождает услуга (`services.analysis_type_ids`):
  /// обычно один, у комплекса («Ревмотесты») несколько. Пусто — поля нет.
  /// Привязку ведёт фаза 2 «Ибн Сина»; здесь — только чтение и запись
  /// списка как он есть, чтобы правка цены его не стирала.
  final List<String> analysisTypeIds;

  /// Цена фиксированная (`services.price_fixed`; нет поля — да).
  ///
  /// ЗАЧЕМ. Цена приёма у стойки берётся только из прайса — так решил
  /// владелец, когда убрал «+ Своя услуга»: одно и то же продавали по разным
  /// ценам. Но у части услуг цена правда меняется от случая к случаю
  /// (фиброскан: другой объём исследования — другая сумма), и прайс с одной
  /// ценой заставлял регистратора либо брать не ту сумму, либо уходить в
  /// «Свою» строку Кассы без ссылки на услугу — тогда выручка по
  /// направлениям теряла фиброскан. `false` — сумму вводит регистратор при
  /// записи, [price] подставляется в поле подсказкой; ссылка на услугу
  /// (`service_id`) и направление остаются.
  ///
  /// Нет поля — `true`: так заведены все услуги до выключателя, и
  /// Регистратура для них прежняя. Что-либо кроме ровно `false` (строка из
  /// ручной правки в консоли) — тоже `true`: свободная цена — исключение,
  /// которое включают явно, а не догадкой.
  final bool priceFixed;

  /// Есть ли у услуги цена, по которой её можно продать.
  bool get hasPrice => price != null;

  /// Услуга — лабораторный анализ ([kServiceKindAnalysis]).
  bool get isAnalysis => kind == kServiceKindAnalysis;

  factory ServiceItem.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return ServiceItem(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString() ?? '',
      price: readServicePrice(m['price']),
      category: str(m['category']),
      // Старые документы без поля active считаем активными.
      active: m['active'] != false,
      referral: str(m['referral']),
      kind: str(m['kind']),
      analysisTypeIds: readServiceAnalysisTypeIds(m['analysis_type_ids']),
      priceFixed: readServicePriceFixed(m['price_fixed']),
    );
  }
}

/// Фиксированная ли цена услуги по полю документа `price_fixed` (см.
/// [ServiceItem.priceFixed]): нет — только ровно `false`. Одна функция на
/// модель и отчёты, читающие прайс сырыми документами.
bool readServicePriceFixed(Object? raw) => raw != false;

/// Виды услуг — те же значения, что принимают правила (`services.kind`).
const String kServiceKindAnalysis = 'analysis';
const String kServiceKindConsultation = 'consultation';
const String kServiceKindProcedure = 'procedure';
const String kServiceKindOther = 'other';

/// Вид услуги → подпись. Порядок — порядок в выпадашке «Вид услуги».
const Map<String, String> kServiceKinds = <String, String>{
  kServiceKindAnalysis: 'Анализ',
  kServiceKindConsultation: 'Консультация',
  kServiceKindProcedure: 'Процедура',
  kServiceKindOther: 'Другое',
};

/// Подпись вида «не указан» — одна на диалог, экран и тесты.
const String kServiceKindUnsetLabel = 'вид не указан';

/// Подпись вида услуги для экрана: известный — словом, `null` — «вид не
/// указан», незнакомый — как записан, с пометкой, а не «другое».
String serviceKindLabel(String? kind) {
  if (kind == null || kind.trim().isEmpty) return kServiceKindUnsetLabel;
  return kServiceKinds[kind] ?? 'вид «$kind» (неизвестен этой версии)';
}

/// Ошибка вида услуги или `null`. `null` (вид не выбран) допустим: поле
/// необязательное, и услуги «Цадмир» без него работают как раньше.
String? validateServiceKind(String? kind) {
  if (kind == null) return null;
  return kServiceKinds.containsKey(kind)
      ? null
      : 'Вид услуги — один из: ${kServiceKinds.values.join(', ')}';
}

/// Не больше стольких видов анализов на одну услугу — как в правилах.
const int kServiceAnalysisTypesMax = 20;

/// Виды анализов услуги из документа: непустые строки; не список — пусто.
///
/// Нестроковые элементы отбрасываются: id вида анализа — строка, а `5` или
/// `null` в списке — мусор ручной правки в консоли, по которому назначение
/// не создать.
List<String> readServiceAnalysisTypeIds(dynamic raw) {
  if (raw is! List) return const <String>[];
  return List<String>.unmodifiable(<String>[
    for (final e in raw)
      if (e is String && e.trim().isNotEmpty) e.trim(),
  ]);
}

/// Ошибка списка видов анализов или `null` (до [kServiceAnalysisTypesMax],
/// без пустых строк).
String? validateServiceAnalysisTypeIds(List<String> ids) {
  if (ids.length > kServiceAnalysisTypesMax) {
    return 'Не больше $kServiceAnalysisTypesMax видов анализов на услугу';
  }
  if (ids.any((s) => s.trim().isEmpty)) return 'Пустой вид анализа в списке';
  return null;
}

/// Подпись услуги без цены — одна на «Направления и услуги», Регистратуру и
/// «Кассу»: раньше это были три одинаковые строки в трёх файлах, и правка
/// одной развела бы экраны.
const String kServiceNoPriceLabel = 'цена не задана';

/// Пометка услуги с нефиксированной ценой ([ServiceItem.priceFixed]) — в
/// «Направления и услуги» и в подписи услуги в Регистратуре.
const String kServicePriceAtRegistration = 'цена при регистрации';

/// Пределы полей услуги — те же, что проверяют правила (`serviceFieldsOk` в
/// firestore.rules; сверяет test/r8_integration_test.dart). Диалог услуги
/// проверяет их сам: иначе цена 1 000 000 000 или название в 201 символ
/// проходили форму, а сервер отвечал «Недостаточно прав для этого
/// действия» — будто дело в правах.
const int kServiceNameMax = 200;
const num kServicePriceLimit = 1000000000;

/// Число в поле цены без хвоста «.0» (2500, а не 2500.0) — для поля
/// ввода, куда цена подставляется подсказкой.
String servicePriceInput(num v) {
  final s = v.toString();
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// Сумма, введённая регистратором для услуги с нефиксированной ценой, или
/// `null`, если такую записать нельзя (см. [validateRegistrationPrice]).
///
/// ТОЛЬКО ЦЕЛЫЕ СОМЫ, пробелы между разрядами допустимы («1 500»). Раньше
/// запятая читалась как десятичная точка, и «1,500» (тысяча пятьсот с
/// разделителем разрядов) записывало приём и платёж на 1,5 сома. Отличить
/// «1,500» от «1,5» нельзя, поэтому знаков нет вовсе — сумма у стойки
/// целая.
num? parseRegistrationPrice(String? text) {
  final t = _registrationPriceDigits(text);
  if (!RegExp(r'^[0-9]+$').hasMatch(t)) return null;
  final n = int.tryParse(t);
  if (n == null || n <= 0 || n >= kServicePriceLimit) return null;
  return n;
}

String _registrationPriceDigits(String? text) =>
    (text ?? '').replaceAll(RegExp(r'[\s ]'), '');

/// Ошибка суммы, введённой при регистрации, или `null`.
///
/// Пределы — те же, что у цены прайса ([kServicePriceLimit]; правила
/// `money()` у приёма шире, до 10^12): сумма больше любой цены, которую
/// можно записать в прайс, у стойки — опечатка лишним нулём, а не цена.
/// Ноль не принимается: «бесплатно» — не сумма услуги, а приём ушёл бы
/// мимо кассы.
String? validateRegistrationPrice(String? text) {
  final t = _registrationPriceDigits(text);
  if (t.isEmpty) return 'Введите стоимость услуги';
  if (!RegExp(r'^-?[0-9]+$').hasMatch(t)) {
    return 'Стоимость — целое число сом, без запятых и точек (например, 1500)';
  }
  final n = int.tryParse(t);
  if (n == null || n <= 0) {
    return 'Стоимость — число больше нуля';
  }
  if (n >= kServicePriceLimit) {
    return 'Стоимость должна быть меньше 1 000 000 000 сом';
  }
  return null;
}

/// Цена услуги [s] для записи приёма: фиксированная — из прайса; иначе —
/// введённая регистратором [entered] (`null` — введена неверно, записывать
/// нельзя). У услуги без цены в прайсе — `null` и при свободной цене: такую
/// услугу Регистратура не предлагает вовсе.
num? registrationPriceOf(ServiceItem s, String? entered) {
  if (!s.hasPrice) return null;
  if (s.priceFixed) return s.price;
  return parseRegistrationPrice(entered);
}

/// Цена услуги из документа или `null`, если её нельзя продавать.
///
/// Число > 0 и конечное. Строку-число принимаем (документы, вписанные руками
/// в консоли), всё остальное — `null`, а не 0 (см. [ServiceItem.price]).
num? readServicePrice(dynamic raw) {
  final num? v = raw is num ? raw : num.tryParse('${raw ?? ''}'.trim());
  if (v == null || !v.isFinite || v <= 0) return null;
  return v;
}
