/// Поисковый индекс картотеки: префиксы, которые пишутся в документ пациента.
///
/// ЗАЧЕМ. В Firestore нет полнотекстового поиска. До сих пор картотека искалась
/// так: вытянуть ПОСЛЕДНИЕ 2000 карт и отфильтровать на клиенте. У этого два
/// изъяна, и оба — молчаливые:
///   * карта старше двух тысяч последних не находится НИКОГДА, и система об
///     этом не сообщает — она не знает, что не дошла;
///   * найденное дополнительно резалось `.take(8)`, поэтому при двенадцати
///     однофамильцах регистратор видел восемь и заводил дубль.
///
/// Подключить Algolia или Typesense нельзя — нет бэкенда. Единственный честный
/// путь без сервера: положить в сам документ массив префиксов и искать по нему
/// запросом `array-contains`. Тогда поиск идёт по ВСЕЙ картотеке независимо от
/// возраста карты, а стоит он числа совпадений вместо двух тысяч чтений.
///
/// Цена решения названа прямо: индекс поддерживает КЛИЕНТ в момент записи.
/// Значит любое поле индекса обязано писаться во всех путях записи, а карты,
/// заведённые до его появления, невидимы, пока их не переиндексируют. Второе
/// лечится действием «Переиндексировать картотеку» и сторожем, который
/// сравнивает число карт с числом проиндексированных.
library;

import '../constants/search.dart';

/// Минимальная длина запроса.
///
/// Один символ дал бы префикс, под который попадает половина картотеки: и
/// бесполезно, и дорого. Интерфейс обязан сказать «введите не менее двух
/// символов», а не «ничего не найдено» — это разные ответы.
const int kMinSearchPrefix = 2;

/// Потолок размера массива префиксов у одной карты.
///
/// Каждый элемент — отдельная запись в индексе Firestore, то есть цена записи
/// документа. Длинное составное ФИО не должно превращать сохранение карты в
/// сотни индексных записей.
const int kMaxSearchPrefixes = 120;

/// Версия схемы индекса. Пишется в документ рядом с префиксами.
///
/// По ней сторож отличает проиндексированную карту от старой, а будущее
/// изменение правил нормализации можно будет выкатить, подняв версию и
/// переиндексировав.
const int kSearchIndexVersion = 1;

/// Приводит строку к виду, в котором сравниваются запрос и данные.
///
/// «ё» → «е» намеренно: в картотеке Кыргызстана фамилию Алёшин пишут и через
/// «е», и через «ё», и требовать от регистратора угадать написание — значит
/// заставить его заводить дубль.
String normalizeForSearch(String raw) => raw
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp(r'[^0-9a-zа-я]+'), ' ')
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ');

/// Разбивает нормализованную строку на слова.
List<String> searchTokens(String raw) {
  final n = normalizeForSearch(raw);
  return n.isEmpty ? const <String>[] : n.split(' ');
}

/// Строит префиксы для одного слова: «иванов» → ив, ива, иван, ивано, иванов.
Set<String> _prefixesOf(String token) {
  final out = <String>{};
  for (var i = kMinSearchPrefix; i <= token.length; i++) {
    out.add(token.substring(0, i));
  }
  return out;
}

/// Строит поисковый индекс карты.
///
/// [phone] нормализуется до девяти цифр локальной части, и для него берутся не
/// только префиксы, но и СУФФИКСЫ: регистратура почти всегда ищет по последним
/// четырём цифрам, которые пациент помнит наизусть.
///
/// [mrn] в индекс не кладётся: номер карты ищется точным запросом по своему
/// полю. Класть его сюда опасно — при правке карты номер в аргументы не
/// передаётся, и пересчёт префиксов молча выкинул бы его из индекса.
Set<String> buildPatientSearchPrefixes({
  required String fullName,
  String? phone,
}) {
  final out = <String>{};
  for (final t in searchTokens(fullName)) {
    out.addAll(_prefixesOf(t));
  }

  final digits = (phone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isNotEmpty) {
    final local = digits.length > 9
        ? digits.substring(digits.length - 9)
        : digits;
    out.addAll(_prefixesOf(local));
    // Суффиксы: «…34 56» — то, как номер помнят и диктуют.
    for (var i = 0; i + kMinSearchPrefix <= local.length; i++) {
      out.add(local.substring(i));
    }
  }

  if (out.length <= kMaxSearchPrefixes) return out;
  // Режем длинные префиксы: короткие ценнее, по ним и ищут.
  final sorted = out.toList()..sort((a, b) => a.length.compareTo(b.length));
  return sorted.take(kMaxSearchPrefixes).toSet();
}

/// Готовит поисковый запрос к сравнению с индексом.
///
/// Возвращает `null`, когда запрос короче [kMinSearchPrefix] — вызывающий код
/// обязан отличать «слишком коротко» от «не найдено».
String? searchNeedle(String raw) {
  final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  // Запрос из одних цифр — это телефон или номер карты. Приводим к той же
  // локальной части, что и в индексе, иначе «0700 12 34 56» не найдёт
  // карту с «+996700123456».
  if (digits.isNotEmpty &&
      digits.length == normalizeForSearch(raw).replaceAll(' ', '').length) {
    final local = digits.length > 9
        ? digits.substring(digits.length - 9)
        : digits;
    return local.length < kMinSearchPrefix ? null : local;
  }
  final n = normalizeForSearch(raw);
  if (n.length < kMinSearchPrefix) return null;
  // Ищем по ПЕРВОМУ слову запроса: Firestore разрешает один array-contains на
  // запрос. «Иванов Иван» отфильтруется по «иванов», остальное отсеет клиент.
  return n.split(' ').first;
}

/// Нужно ли досеивать результат на клиенте.
///
/// Запрос из нескольких слов сервер сузить не может (один `array-contains`),
/// поэтому «Иванов Иван» вернёт всех Ивановых, а второе слово применяется уже
/// к ним.
///
/// ЗДЕСЬ РАНЬШЕ СТОЯЛО «выборка по первому слову ПОЛНАЯ». Это было неправдой.
/// Репозиторий запрашивал `limit + 1` документов и только потом досеивал:
/// среди двадцати Ивановых запрос «Иванов Иван» разбирал девять и, не найдя
/// нужного, отвечал «не найдено» — с `truncated: false`, то есть утверждая,
/// что показал всё. Регистратор заводил дубль карты.
///
/// Теперь под многословный запрос выгружается рабочий набор
/// ([searchFetchLimit]), а если и он упёрся в потолок — это видно в
/// [SearchBatch.scanIncomplete], и экран обязан сказать об этом вслух.
bool needsClientRefine(String raw) => searchTokens(raw).length > 1;

/// Сколько документов запрашивать под этот запрос.
///
/// Одно слово — префиксный индекс отбирает точно, хватает `limit + 1`
/// (лишний документ показывает, что совпадений больше). Несколько слов —
/// сервер сузить не может, поэтому берём рабочий набор: платить за него
/// приходится только на многословных запросах.
int searchFetchLimit(String raw, int limit) =>
    needsClientRefine(raw) ? kSearchScanCeiling + 1 : limit + 1;

/// Итог разбора выгруженной пачки.
class SearchBatch<T> {
  const SearchBatch({
    required this.items,
    required this.truncated,
    required this.scanIncomplete,
  });

  final List<T> items;

  /// Совпадений больше, чем показано.
  final bool truncated;

  /// Проверить удалось НЕ ВСЕХ кандидатов: по первому слову их больше, чем
  /// потолок выгрузки. Совпадения могли остаться за границей набора.
  ///
  /// Отдельный признак, а не `truncated`: «показали не всё найденное» и
  /// «искали не везде» — разные сообщения, и второе требует от человека
  /// уточнить запрос, а не листать дальше.
  final bool scanIncomplete;
}

/// Досеивает выгруженную пачку под полный запрос и честно сообщает, чего
/// не увидел.
///
/// Вынесено из репозитория, чтобы поведение проверялось тестом без Firestore:
/// именно здесь жил баг «не найдено» на многословном запросе.
SearchBatch<T> refineSearchBatch<T>({
  required List<T> fetched,
  required String query,
  required int limit,
  required String Function(T) fullNameOf,
  required String? Function(T) phoneOf,
}) {
  final fetchLimit = searchFetchLimit(query, limit);
  // Упёрлись в потолок выгрузки — значит кандидатов по первому слову больше,
  // чем мы разобрали. Для однословного запроса это просто «совпадений больше»
  // (индекс отбирает точно), для многословного — непросмотренный хвост.
  final hitCeiling = fetched.length >= fetchLimit;
  final refine = needsClientRefine(query);

  final matched = refine
      ? fetched
            .where(
              (e) => matchesAllTokens(
                fullName: fullNameOf(e),
                phone: phoneOf(e),
                query: query,
              ),
            )
            .toList()
      : fetched;

  final truncated = matched.length > limit;
  return SearchBatch<T>(
    items: truncated ? matched.sublist(0, limit) : matched,
    truncated: truncated,
    scanIncomplete: refine && hitCeiling,
  );
}

/// Подходит ли карта под полный запрос (для досеивания нескольких слов).
///
/// Каждое слово запроса обязано занять СВОЙ токен карты, и занятый повторно не
/// используется. Без этого «Иванов Пётр» проходил бы по запросу «иванов иван»:
/// оба слова цеплялись за одно и то же «иванов», и регистратор получал не того
/// пациента в списке однофамильцев — ровно там, где он и так рискует ошибиться.
bool matchesAllTokens({
  required String fullName,
  String? phone,
  required String query,
}) {
  final haystack = <String>[
    ...searchTokens(fullName),
    if (phone != null) phone.replaceAll(RegExp(r'[^0-9]'), ''),
  ];
  final used = <int>{};
  for (final t in searchTokens(query)) {
    var hit = -1;
    for (var i = 0; i < haystack.length; i++) {
      if (used.contains(i)) continue;
      final h = haystack[i];
      if (h.startsWith(t) || h.endsWith(t)) {
        hit = i;
        break;
      }
    }
    if (hit < 0) return false;
    used.add(hit);
  }
  return true;
}
