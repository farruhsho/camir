/// Услуга прайс-листа клиники «Цадмир» (коллекция Firestore `services`).
///
/// Простой immutable-класс. Цена — в KGS «сом», ФИКСИРОВАННАЯ: Регистратура
/// берёт её из прайса, вписать свою цену при регистрации нельзя. Неактивные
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

  /// Есть ли у услуги цена, по которой её можно продать.
  bool get hasPrice => price != null;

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
    );
  }
}

/// Подпись услуги без цены — одна на «Направления и услуги», Регистратуру и
/// «Кассу»: раньше это были три одинаковые строки в трёх файлах, и правка
/// одной развела бы экраны.
const String kServiceNoPriceLabel = 'цена не задана';

/// Пределы полей услуги — те же, что проверяют правила (`serviceFieldsOk` в
/// firestore.rules; сверяет test/r8_integration_test.dart). Диалог услуги
/// проверяет их сам: иначе цена 1 000 000 000 или название в 201 символ
/// проходили форму, а сервер отвечал «Недостаточно прав для этого
/// действия» — будто дело в правах.
const int kServiceNameMax = 200;
const num kServicePriceLimit = 1000000000;

/// Цена услуги из документа или `null`, если её нельзя продавать.
///
/// Число > 0 и конечное. Строку-число принимаем (документы, вписанные руками
/// в консоли), всё остальное — `null`, а не 0 (см. [ServiceItem.price]).
num? readServicePrice(dynamic raw) {
  final num? v = raw is num ? raw : num.tryParse('${raw ?? ''}'.trim());
  if (v == null || !v.isFinite || v <= 0) return null;
  return v;
}
