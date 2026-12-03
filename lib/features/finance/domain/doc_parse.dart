/// Разбор документов Firestore без потери сведений о битых.
///
/// Раньше один документ с суммой-строкой (`(map['amount'] as num?)` бросает
/// исключение) ронял весь раздел: экран кассы показывал «не загрузилось», и
/// закрыть смену было нельзя. Обратная крайность — молча выбросить битый
/// документ — хуже: итог выглядит полным, а он неполон. Здесь битые
/// документы не роняют раздел, но СЧИТАЮТСЯ, и счёт доходит до итогов
/// (`LedgerCompleteness.unreadable`) и до экрана словами.
library;

/// Результат разбора раздела.
class ParsedDocs<T> {
  const ParsedDocs(this.items, this.unreadableIds);

  /// Разобранные документы.
  final List<T> items;

  /// id документов, которые разобрать не удалось.
  final List<String> unreadableIds;

  int get unreadable => unreadableIds.length;
  bool get isClean => unreadableIds.isEmpty;
}

/// Разбирает документы [docs] функцией [parse]; каждому в карту
/// подставляется `id`. Любое исключение разбора — документ нечитаем.
ParsedDocs<T> parseDocs<T>(
  Iterable<({String id, Map<String, dynamic> data})> docs,
  T Function(Map<String, dynamic> map) parse,
) {
  final items = <T>[];
  final bad = <String>[];
  for (final d in docs) {
    try {
      items.add(parse(<String, dynamic>{...d.data, 'id': d.id}));
    } catch (_) {
      // Намеренно широкий перехват: `as num?` на строке бросает TypeError
      // (это Error, не Exception), и он тоже означает «битый документ».
      bad.add(d.id);
    }
  }
  return ParsedDocs<T>(items, bad);
}
