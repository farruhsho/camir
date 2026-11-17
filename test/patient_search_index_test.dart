import 'package:cadmir/core/search/patient_search_index.dart';
import 'package:cadmir/core/constants/search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Нормализация', () {
    test('ё и е — одна буква', () {
      // Фамилию Алёшин пишут и так, и так; требовать угадать написание значит
      // заставить регистратора завести дубль.
      expect(normalizeForSearch('Алёшин'), 'алешин');
      expect(normalizeForSearch('АЛЕШИН'), 'алешин');
    });

    test('дефис и лишние пробелы схлопываются', () {
      expect(normalizeForSearch('Иванова-Петрова'), 'иванова петрова');
      expect(normalizeForSearch('  Иван   Иванов '), 'иван иванов');
    });

    test('пустая строка остаётся пустой', () {
      expect(normalizeForSearch('   '), '');
      expect(searchTokens('  '), isEmpty);
    });
  });

  group('Префиксы карты', () {
    test('фамилия даёт префиксы от двух символов', () {
      final p = buildPatientSearchPrefixes(fullName: 'Иванов');
      expect(p, containsAll(<String>['ив', 'ива', 'иван', 'иванов']));
      expect(p.contains('и'), isFalse, reason: 'один символ бесполезен');
    });

    test('каждое слово индексируется отдельно', () {
      // Ищут и по фамилии, и по имени.
      final p = buildPatientSearchPrefixes(fullName: 'Иванов Пётр');
      expect(p, contains('иванов'));
      expect(p, contains('петр'));
    });

    test('телефон индексируется по локальной части', () {
      final p = buildPatientSearchPrefixes(
        fullName: 'Иванов',
        phone: '+996700123456',
      );
      expect(p, contains('700123456'));
      expect(p, contains('70'));
    });

    test('по последним цифрам телефона тоже находится', () {
      // Пациент помнит наизусть именно хвост номера.
      final p = buildPatientSearchPrefixes(
        fullName: 'Иванов',
        phone: '+996700123456',
      );
      expect(p, contains('3456'));
      expect(p, contains('123456'));
    });

    test('номер карты в префиксы НЕ кладётся', () {
      // При правке карты mrn в аргументы не передаётся, и пересчёт молча
      // выкинул бы его из индекса. Номер ищется точным запросом.
      final p = buildPatientSearchPrefixes(fullName: 'Иванов');
      expect(p.any((x) => RegExp(r'^\d+$').hasMatch(x)), isFalse);
    });

    test('размер массива ограничен потолком', () {
      // Каждый элемент — отдельная запись индекса, то есть цена сохранения.
      final p = buildPatientSearchPrefixes(
        fullName: 'Иванов Петров Сидоров Кузнецов Смирнов Васильев Попов',
        phone: '+996700123456',
      );
      expect(p.length, lessThanOrEqualTo(kMaxSearchPrefixes));
    });

    test('пустая карта даёт пустой индекс', () {
      expect(buildPatientSearchPrefixes(fullName: ''), isEmpty);
    });
  });

  group('Разбор запроса', () {
    test('короткий запрос отвергается отдельно от «не найдено»', () {
      // Это разные ответы, и путать их нельзя.
      expect(searchNeedle('и'), isNull);
      expect(searchNeedle(' '), isNull);
      expect(searchNeedle('ив'), 'ив');
    });

    test('телефон в любом формате приводится к локальной части', () {
      // Иначе «0700 12 34 56» не найдёт карту с «+996700123456».
      expect(searchNeedle('+996700123456'), '700123456');
      expect(searchNeedle('0700 12 34 56'), '700123456');
      expect(searchNeedle('700123456'), '700123456');
    });

    test('хвост номера ищется как есть', () {
      expect(searchNeedle('3456'), '3456');
    });

    test('запрос из нескольких слов сужается по первому', () {
      // Firestore разрешает один array-contains на запрос: остальное досеет
      // клиент внутри полной выборки по первому слову.
      expect(searchNeedle('Иванов Иван'), 'иванов');
      expect(needsClientRefine('Иванов Иван'), isTrue);
      expect(needsClientRefine('Иванов'), isFalse);
    });
  });

  group('Досеивание по всем словам', () {
    test('карта подходит, когда совпали все слова запроса', () {
      expect(
        matchesAllTokens(
          fullName: 'Иванов Иван Петрович',
          query: 'иванов иван',
        ),
        isTrue,
      );
    });

    test('карта не подходит, если одно слово не совпало', () {
      expect(
        matchesAllTokens(fullName: 'Иванов Пётр', query: 'иванов иван'),
        isFalse,
      );
    });

    test('ё в карте и е в запросе совпадают', () {
      expect(
        matchesAllTokens(fullName: 'Алёшин Пётр', query: 'алешин'),
        isTrue,
      );
    });

    test('хвост телефона совпадает', () {
      expect(
        matchesAllTokens(
          fullName: 'Иванов',
          phone: '+996700123456',
          query: '3456',
        ),
        isTrue,
      );
    });
  });

  group('Разбор выгруженной пачки', () {
    // Модель карты для чистого теста: поиску нужны только ФИО и телефон.
    ({String name, String? phone}) c(String name, [String? phone]) =>
        (name: name, phone: phone);

    SearchBatch<({String name, String? phone})> run(
      List<({String name, String? phone})> fetched,
      String query, {
      int limit = 8,
    }) => refineSearchBatch<({String name, String? phone})>(
      fetched: fetched,
      query: query,
      limit: limit,
      fullNameOf: (e) => e.name,
      phoneOf: (e) => e.phone,
    );

    test('однословный запрос: девятый документ означает «есть ещё»', () {
      final batch = run([for (var i = 0; i < 9; i++) c('Иванов $i')], 'иванов');
      expect(batch.items.length, 8);
      expect(batch.truncated, isTrue);
      expect(batch.scanIncomplete, isFalse);
    });

    test('однословный запрос без перебора лимита ничего не скрывает', () {
      final batch = run([c('Иванов'), c('Иванова')], 'иванов');
      expect(batch.items.length, 2);
      expect(batch.truncated, isFalse);
      expect(batch.scanIncomplete, isFalse);
    });

    test('многословный запрос отбирает по всем словам', () {
      final batch = run([
        c('Иванов Пётр'),
        c('Иванов Иван'),
        c('Иванова Ирина'),
      ], 'иванов иван');
      expect(batch.items.map((e) => e.name), ['Иванов Иван']);
      expect(batch.truncated, isFalse);
      expect(batch.scanIncomplete, isFalse);
    });

    test('многословный запрос ищет за пределами восьми однофамильцев', () {
      // ЭТО И БЫЛ БАГ. Репозиторий запрашивал `limit + 1` = 9 документов и
      // только потом досеивал по второму слову. Нужный Иванов Иван стоял
      // пятнадцатым — и поиск отвечал «не найдено».
      final fetched = [
        for (var i = 0; i < 14; i++) c('Иванов Пётр'),
        c('Иванов Иван'),
        for (var i = 0; i < 5; i++) c('Иванов Сергей'),
      ];
      final batch = run(fetched, 'иванов иван');
      expect(batch.items.map((e) => e.name), ['Иванов Иван']);
      expect(batch.scanIncomplete, isFalse);
    });

    test('упёрлись в потолок — говорим об этом, а не молчим', () {
      // Однофамильцев больше, чем выгружаем. Пустой список тут НЕ значит
      // «такого пациента нет»: именно на этом заводят дубль карты.
      final fetched = [
        for (var i = 0; i < kSearchScanCeiling + 1; i++) c('Иванов Пётр'),
      ];
      final batch = run(fetched, 'иванов иван');
      expect(batch.items, isEmpty);
      expect(batch.scanIncomplete, isTrue);
      expect(
        batch.truncated,
        isFalse,
        reason: '«показали не всё» и «искали не везде» — разные сообщения',
      );
    });

    test('сколько документов запрашивать — зависит от числа слов', () {
      expect(searchFetchLimit('иванов', 8), 9);
      expect(searchFetchLimit('иванов иван', 8), kSearchScanCeiling + 1);
      // Платим за широкую выгрузку только там, где сервер сузить не может.
      expect(searchFetchLimit('  иванов  ', 8), 9);
    });

    // S1. Сервер карту по «0700 12 34 56» находил, а досев на клиенте её
    // выбрасывал: запрос считался четырьмя словами, и слово «0700» не было ни
    // началом, ни концом «996700123456». Окно писало «Ничего не найдено» и
    // предлагало завести новую карту.
    test('телефон, набранный группами цифр, не отсеивается досевом', () {
      final card = c('Иванов Иван', '+996700123456');
      for (final q in [
        '0700 12 34 56',
        '+996 700 12 34 56',
        '+996 (700) 12-34-56',
        '0700-123-456',
      ]) {
        final batch = run([card], q);
        expect(batch.items, [card], reason: q);
        expect(batch.scanIncomplete, isFalse, reason: q);
        // Индекс карты содержит иглу — значит, и сервер её вернёт.
        expect(
          buildPatientSearchPrefixes(fullName: card.name, phone: card.phone),
          contains(searchNeedle(q)),
          reason: q,
        );
      }
    });

    test('номер из одних цифр — одно слово, досев не нужен', () {
      // Иначе под каждый продиктованный номер выгружалось бы 2001 карта.
      expect(needsClientRefine('0700 12 34 56'), isFalse);
      expect(needsClientRefine('+996 700 12 34 56'), isFalse);
      expect(searchFetchLimit('0700 12 34 56', 8), 9);
    });

    test('ФИО вместе с номером группами — находится', () {
      final card = c('Иванов Иван', '+996700123456');
      final other = c('Иванов Иван', '+996555000111');
      for (final q in [
        'Иванов 0700 12 34 56',
        'Иванов +996 700 12 34 56',
        '0700 12 34 56 Иванов',
        'Иванов 34 56',
      ]) {
        final batch = run([card, other], q);
        expect(batch.items, [card], reason: q);
        expect(
          buildPatientSearchPrefixes(fullName: card.name, phone: card.phone),
          contains(searchNeedle(q)),
          reason: q,
        );
      }
    });

    // S13: «И. Иванов». Жадный досев отдавал «и» первому подходящему слову
    // карты — «иванов», и «иванов» из запроса оставалось без пары.
    test('инициал перед фамилией находит карту и не путает однофамильцев', () {
      final ivan = c('Иванов Иван');
      final petr = c('Иванов Пётр');
      final batch = run([petr, ivan], 'И. Иванов');
      expect(batch.items, [ivan]);
    });
  });

  group('Часть номера с 0 или 996 впереди (S6)', () {
    // Номер в Кыргызстане диктуют с ведущим 0 или с +996. В индексе лежит
    // локальная часть «555123456», и «055512» не совпадало ни с чем: экран
    // писал «Ничего не найдено», хотя полный номер ту же карту находил.
    test('ведущий 0 снимается', () {
      expect(searchNeedle('0555 12'), '55512');
      expect(searchNeedle('0700'), '700');
    });

    test('код страны после «+» снимается', () {
      expect(searchNeedle('+996 555'), '555');
      expect(searchNeedle('+996555 12'), '55512');
    });

    test('неполный номер находит карту', () {
      final index = buildPatientSearchPrefixes(
        fullName: 'Асанова Айгуль',
        phone: '+996555123456',
      );
      for (final q in ['0555 12', '+996 555', '0555', '+996 555 12 3']) {
        expect(index, contains(searchNeedle(q)), reason: q);
      }
    });

    test('полный номер по-прежнему приводится к последним девяти цифрам', () {
      expect(searchNeedle('996700123456'), '700123456');
      expect(searchNeedle('0700123456'), '700123456');
    });

    test('хвост номера с нулём не теряет совпадение', () {
      // «0456» — либо хвост, либо начало «0456…». Снятый ноль даёт «456»: в
      // индексе это и хвост, и начало, так что нужная карта не выпадает.
      final index = buildPatientSearchPrefixes(
        fullName: 'Иванов',
        phone: '+996700120456',
      );
      expect(index, contains(searchNeedle('0456')));
    });
  });

  group('Апострофы и короткие слова (S13)', () {
    test('апостроф любого вида не рвёт слово', () {
      // «G'aniyev» индексировался как «g» + «aniyev», а «g» в индекс не
      // попадает: карту не находил ни «G'aniyev», ни «Ganiyev».
      for (final raw in ["G'aniyev", 'Gʼaniyev', 'G’aniyev', 'Gʻaniyev']) {
        expect(normalizeForSearch(raw), 'ganiyev', reason: raw);
      }
    });

    test('карта с апострофом находится с апострофом и без', () {
      final index = buildPatientSearchPrefixes(fullName: "G'aniyev Bobur");
      for (final q in ["G'aniyev", 'Ganiyev', 'Gʼaniyev', 'gani']) {
        expect(index, contains(searchNeedle(q)), reason: q);
      }
      expect(
        matchesAllTokens(fullName: "G'aniyev Bobur", query: 'ganiyev bob'),
        isTrue,
      );
    });

    test('игла — первое слово не короче двух символов', () {
      // «И» в индекс не попадает: игла «и» не находила никого, и экран
      // говорил «Ничего не найдено».
      expect(searchNeedle('И. Иванов'), 'иванов');
      expect(searchNeedle('И Иванов Иван'), 'иванов');
      expect(needsClientRefine('И. Иванов'), isTrue);
    });

    test('из одних инициалов искать нечего — это «коротко», а не «нет»', () {
      expect(searchNeedle('И. И.'), isNull);
    });

    test(
      'слово запроса занимает свой токен, даже если раньше идёт инициал',
      () {
        expect(
          matchesAllTokens(fullName: 'Иванов Иван', query: 'и иванов'),
          isTrue,
        );
        expect(
          matchesAllTokens(fullName: 'Иванов Пётр', query: 'и иванов'),
          isFalse,
        );
      },
    );

    test('смена правил индекса подняла его версию', () {
      // Карты, проиндексированные по старым правилам, перестроит
      // самовосстановление — но только если версия другая.
      expect(kSearchIndexVersion, greaterThanOrEqualTo(3));
    });
  });
}
