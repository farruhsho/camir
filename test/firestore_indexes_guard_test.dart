import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож составных индексов Firestore.
///
/// ЗАЧЕМ ТЕСТ. Запрос, которому нужен составной индекс, а индекса нет, падает с
/// `failed-precondition` — но ТОЛЬКО на реальном Firestore. Локальный эмулятор
/// индексы не требует и обслуживает что угодно, поэтому дефект проходит все
/// проверки и обнаруживается у клиники: экран просто не открывается.
///
/// Так и случилось с журналом экстренных извещений ф.058/у. Его запрос —
/// `where('clinic_id') + orderBy('detected_at')` — требует составного индекса,
/// а в `firestore.indexes.json` его не было. Журнал открывают, чтобы уложиться
/// в 12-часовой срок подачи, и в проде он бы не открылся вовсе.
///
/// Правило Firestore, которое здесь закодировано: несколько фильтров
/// РАВЕНСТВА обслуживаются слиянием одиночных индексов и составного не требуют,
/// а вот равенство (или диапазон) ВМЕСТЕ с сортировкой по ДРУГОМУ полю —
/// требует. Поэтому тест смотрит только на запросы, где есть `orderBy`.
void main() {
  test('каждый запрос с сортировкой имеет составной индекс', () {
    final declared = _declaredIndexes();
    final problems = <String>[];

    for (final q in _queriesWithOrderBy()) {
      final fields = <String>{...q.equalities, ...q.ranges, ...q.orders};
      if (fields.length < 2) continue;
      final covered = (declared[q.collection] ?? const <Set<String>>[]).any(
        (idx) => idx.containsAll(fields),
      );
      if (!covered) {
        problems.add(
          '${q.where}\n'
          '    коллекция: ${q.collection}\n'
          '    поля запроса: ${fields.join(' + ')}\n'
          '    объявлено для коллекции: '
          '${(declared[q.collection] ?? const <Set<String>>[]).map((s) => s.join('+')).join(' | ')}',
        );
      }
    }

    expect(
      problems,
      isEmpty,
      reason:
          'Эти запросы упадут на реальном Firestore с failed-precondition, '
          'хотя локально на эмуляторе проходят. Добавьте составные индексы в '
          'firestore.indexes.json:\n\n${problems.join('\n\n')}',
    );
  });

  test('в объявленных индексах нет мёртвых коллекций', () {
    // Индекс стоит денег и места. Коллекция, которой больше нет в коде, — след
    // удалённой функции; её индекс лучше убрать, чем держать «на всякий».
    final used = _collectionsInCode();
    final dead =
        _declaredIndexes().keys
            .where((c) => !used.contains(c) && !_knownAbsent.contains(c))
            .toList()
          ..sort();
    expect(
      dead,
      isEmpty,
      reason:
          'Индексы объявлены для коллекций, которых нет в lib: $dead. '
          'Либо коллекцию переименовали, либо индекс остался от удалённой '
          'функции. Во втором случае добавьте имя в _knownAbsent с '
          'объяснением.',
    );
  });
}

/// Коллекции, индексы которых объявлены намеренно, хотя в `lib` их нет.
///
/// Пустой список — осознанное состояние. Любое добавление сюда несёт
/// объяснение, иначе исключение станет способом заглушить тест.
const Set<String> _knownAbsent = <String>{};

/// Один разобранный запрос.
class _Query {
  _Query({
    required this.collection,
    required this.equalities,
    required this.ranges,
    required this.orders,
    required this.where,
  });

  final String collection;
  final List<String> equalities;
  final List<String> ranges;
  final List<String> orders;

  /// `файл:строка` — чтобы из сообщения теста можно было сразу перейти к месту.
  final String where;
}

Map<String, List<Set<String>>> _declaredIndexes() {
  final raw = File('firestore.indexes.json').readAsStringSync();
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final out = <String, List<Set<String>>>{};
  for (final i in (json['indexes'] as List).cast<Map<String, dynamic>>()) {
    final group = i['collectionGroup'] as String;
    final fields = (i['fields'] as List)
        .cast<Map<String, dynamic>>()
        .map((f) => f['fieldPath'] as String)
        .toSet();
    (out[group] ??= <Set<String>>[]).add(fields);
  }
  return out;
}

final _collection = RegExp(r"collection\('([a-z_]+)'\)");

/// Все цепочки запросов, содержащие `orderBy`.
///
/// Разбор текстовый, а не через анализатор: цель — поймать забытый индекс, а не
/// построить точную модель кода. Ложное срабатывание здесь дешевле пропуска,
/// потому что лечится добавлением индекса, который всё равно не помешает.
List<_Query> _queriesWithOrderBy() {
  final chain = RegExp(
    r"(?:_col|_ref|_db\.collection\('([a-z_]+)'\)|collection\('([a-z_]+)'\))"
    r"((?:\s*\.\s*(?:where|orderBy|limit|startAt|endAt|count|get)\s*\([^;]*?)+);",
    dotAll: true,
  );
  final eq = RegExp(r"\.where\(\s*'([a-z_]+)'\s*,\s*isEqualTo");
  final range = RegExp(r"\.where\(\s*'([a-z_]+)'\s*,\s*is(?:Greater|Less)");
  final order = RegExp(r"\.orderBy\(\s*'([a-z_]+)'[^)]*\)");

  final out = <_Query>[];
  for (final f in _dartFiles(Directory('lib'))) {
    final src = f.readAsStringSync();
    final cols = _collection.allMatches(src).map((m) => m.group(1)!).toSet();
    // Репозиторий почти всегда работает с одной коллекцией через геттер `_col`.
    final fallback = cols.length == 1 ? cols.single : null;

    for (final m in chain.allMatches(src)) {
      final body = m.group(3)!;
      if (!body.contains('.orderBy(')) continue;
      final col = m.group(1) ?? m.group(2) ?? fallback;
      if (col == null) continue;
      final line = src.substring(0, m.start).split('\n').length;
      out.add(
        _Query(
          collection: col,
          equalities: eq.allMatches(body).map((x) => x.group(1)!).toList(),
          ranges: range.allMatches(body).map((x) => x.group(1)!).toList(),
          orders: order.allMatches(body).map((x) => x.group(1)!).toList(),
          where: '${f.path.replaceAll(r'\', '/')}:$line',
        ),
      );
    }
  }
  return out;
}

Set<String> _collectionsInCode() {
  final out = <String>{};
  for (final f in _dartFiles(Directory('lib'))) {
    out.addAll(
      _collection.allMatches(f.readAsStringSync()).map((m) => m.group(1)!),
    );
  }
  return out;
}

Iterable<File> _dartFiles(Directory dir) sync* {
  for (final e in dir.listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart')) yield e;
  }
}
