/// Код пробы — то, что печатается штрихкодом на пробирке и читается сканером.
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ МОДУЛЬ. Пробирка и заказ живут отдельно: пробирка едет по
/// лаборатории, заказ меняет статусы. Связывает их только напечатанный код,
/// поэтому правила его разбора — вещь, которую нужно уметь проверить тестом,
/// а не «строка, которую мы где-то склеиваем».
///
/// ЧТО ИМЕННО КОДИРУЕМ. Идентификатор ЗАКАЗА, а не номер по порядку и не
/// статус: id не меняется никогда, а номер по порядку требует счётчика и
/// ломается при отмене. Статус в коде был бы прямой ошибкой — наклейка на
/// пробирке пережила бы своё содержимое.
library;

/// Префикс кода пробы.
///
/// Нужен, чтобы отличить нашу наклейку от чужого штрихкода: в лаборатории
/// хватает кодов на коробках реагентов и на самих пробирках от производителя.
/// Без префикса случайный скан коробки искал бы «заказ» и выдавал «не найдено»
/// вместо честного «это не код пробы».
const String kSpecimenPrefix = 'CDM-';

/// Собирает код пробы для печати.
String specimenCode(String orderId) => '$kSpecimenPrefix$orderId';

/// Короткий «человеческий» хвост кода — печатается на этикетке рядом со
/// штрихкодом.
///
/// Нужен для случая, когда сканер сломался или пробирку сверяют глазами с
/// бумажным списком. Это НЕ идентификатор: искать по нему нельзя, шести
/// символов на уникальность не хватает — поэтому функция и называется так,
/// чтобы её не приняли за ключ.
String specimenEyeTag(String orderId) {
  final id = orderId.trim();
  if (id.length <= 6) return id.toUpperCase();
  return id.substring(id.length - 6).toUpperCase();
}

/// Разбирает отсканированное значение.
///
/// Сканер работает как HID-клавиатура: он «печатает» код в активное поле и
/// жмёт Enter. Поэтому на входе бывает мусор — пробелы, перевод строки,
/// раскладка. Возвращает id заказа либо `null`, если это не наш код.
///
/// Регистр префикса игнорируем: часть сканеров переводит символы в верхний
/// регистр. Сам id при этом НЕ трогаем — идентификаторы Firestore
/// регистрозависимы, и «нормализация» превратила бы верный код в неверный.
String? parseSpecimenCode(String raw) {
  final v = raw.trim();
  if (v.isEmpty) return null;
  if (v.length <= kSpecimenPrefix.length) return null;
  final head = v.substring(0, kSpecimenPrefix.length);
  if (head.toUpperCase() != kSpecimenPrefix) return null;
  final id = v.substring(kSpecimenPrefix.length).trim();
  return id.isEmpty ? null : id;
}

/// Похоже ли введённое на код пробы (для подсказки в поле поиска).
bool looksLikeSpecimenCode(String raw) => parseSpecimenCode(raw) != null;

// ── Префикс клиники (фаза 3 «Ибн Сина», PLAN §2.6) ─────────────────────────
//
// `CDM-` — это «Цадмир». Клиника-лаборатория печатает на пробирках СВОЙ
// префикс — короткий код из настроек клиники: пробирка «Ибн Сина» с «CDM-»
// выдавала бы её за пробу другой клиники. У «Цадмир (основная)» модуля
// «Лабораторный процесс» нет, и её префикс остаётся `CDM-` навсегда —
// напечатанные раньше этикетки читаются как прежде.

/// Префикс лаборатории, у которой нет короткого кода в настройках.
///
/// Латиница, а не «ЛАБ»: штрихкод Code128 кириллицу не кодирует, а префикс
/// уходит в штрихкод. Id клиники в префикс не берём — это служебный ключ
/// базы, а не то, что печатают на пробирке.
const String kLabSpecimenFallbackPrefix = 'LAB-';

final RegExp _shortCode = RegExp(r'^[A-Z0-9]{2,6}$');

/// Префикс кода пробы клиники: без «Лабораторного процесса» — [kSpecimenPrefix]
/// (`CDM-`, как всегда); с ним — `<короткий код>-` из настроек клиники, а
/// без кода — [kLabSpecimenFallbackPrefix].
String specimenPrefixFor({required bool labWorkflow, String? shortCode}) {
  if (!labWorkflow) return kSpecimenPrefix;
  final c = shortCode?.trim();
  if (c == null || !_shortCode.hasMatch(c)) return kLabSpecimenFallbackPrefix;
  // Префикс «Цадмир» другой клинике не отдаётся: пробирка лаборатории с
  // кодом CDM сканировалась бы в «Цадмир» как её собственная (интеграция
  // фазы 3).
  if ('$c-' == kSpecimenPrefix) return kLabSpecimenFallbackPrefix;
  return '$c-';
}

/// Код пробы с префиксом клиники [prefix] (см. [specimenPrefixFor]).
String specimenCodeWith(String prefix, String orderId) => '$prefix$orderId';

/// Разбор отсканированного по префиксу клиники [prefix] — те же правила, что
/// у [parseSpecimenCode]: регистр префикса не важен, id не трогаем.
///
/// `null` — это не код пробы ЭТОЙ клиники. Пробирка с прежним префиксом
/// (короткий код сменили после печати) сюда тоже не пройдёт — экран говорит
/// об этом словами, а не «не найдено».
String? parseSpecimenCodeWith(String raw, String prefix) {
  final v = raw.trim();
  if (v.isEmpty || prefix.isEmpty) return null;
  if (v.length <= prefix.length) return null;
  final head = v.substring(0, prefix.length);
  if (head.toUpperCase() != prefix.toUpperCase()) return null;
  final id = v.substring(prefix.length).trim();
  return id.isEmpty ? null : id;
}
