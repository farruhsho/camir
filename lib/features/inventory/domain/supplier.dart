/// Поставщик и канонизация его названия.
///
/// ЗАЧЕМ СПРАВОЧНИК, а не строка в партии — и чего он НЕ решает.
///
/// Отчётов по поставщику в системе нет: поле `supplier` читается ровно в одном
/// месте, суффиксом в строке партии. Значит справочник не улучшит отчётность
/// ни на грамм — она отдельная работа. Обещать обратное было бы неправдой.
///
/// Что он решает на самом деле:
///   * ОПЕЧАТКА СЕЙЧАС НЕИСПРАВИМА. Экрана правки партии не существует, а
///     правила запрещают списывающему трогать поставщика. «ОсОО МедТех»
///     остаётся в базе навсегда рядом с «ОсОО Медтех».
///   * ТЕЛЕФОНУ НЕГДЕ ЖИТЬ. Кончился реактив — кому звонить? Сейчас этот номер
///     в чьём-то личном телефоне. Бейдж «мало на складе» в системе уже есть,
///     а номера рядом с ним нет.
///
/// Почему НЕ автодополнение по уже введённым значениям: оно размножает
/// опечатки, а не лечит. Как только «ОсОО МедТех» попал в базу, он навсегда
/// предлагается наравне с правильным написанием. Канонизация возможна только
/// на записи в справочник, а не на чтении из уже испорченных данных.
library;

/// Поставщик (коллекция Firestore `suppliers`).
class Supplier {
  const Supplier({
    required this.id,
    required this.name,
    this.phone,
    this.contact,
    this.note,
    this.archived = false,
  });

  final String id;
  final String name;

  /// Телефон — то, ради чего справочник и заводят.
  final String? phone;

  /// Контактное лицо.
  final String? contact;

  final String? note;
  final bool archived;

  factory Supplier.fromMap(Map<String, dynamic> m) {
    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Supplier(
      id: m['id']?.toString() ?? '',
      name: m['name']?.toString().trim() ?? '',
      phone: str(m['phone']),
      contact: str(m['contact']),
      note: str(m['note']),
      // Старые документы без поля считаем активными.
      archived: m['archived'] == true,
    );
  }
}

/// Возвращает КАНОНИЧЕСКОЕ написание названия из уже существующих.
///
/// Если среди [existing] есть совпадение без учёта регистра и лишних пробелов —
/// возвращается ОНО, а не то, что набрал пользователь. Так «ОсОО медтех»
/// схлопывается в уже заведённое «ОсОО МедТех» вместо второй записи.
///
/// `null` — совпадения нет, надо заводить новую запись. Пустой ввод тоже даёт
/// `null`: вызывающий обязан отличать «новое» от «нечего сохранять» сам.
///
/// Вынесено чистой функцией и переиспользуется справочником категорий: две
/// расходящиеся реализации дедупа рано или поздно начали бы схлопывать
/// по-разному.
String? canonicalName(Iterable<String> existing, String input) {
  final key = _normalizeName(input);
  if (key.isEmpty) return null;
  for (final e in existing) {
    if (_normalizeName(e) == key) return e.trim();
  }
  return null;
}

/// Есть ли уже такое название (без учёта регистра и пробелов).
bool nameExists(Iterable<String> existing, String input) =>
    canonicalName(existing, input) != null;

String _normalizeName(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Проверяет поставщика перед сохранением.
String? validateSupplier(String name) {
  final t = name.trim();
  if (t.isEmpty) return 'Укажите название поставщика.';
  if (t.length > 80) return 'Название слишком длинное.';
  return null;
}
