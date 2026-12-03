// Фаза 1 «Ибн Сина»: проверка дублей карты по ФИО + дате рождения и
// телефону, поиск по ПИН (docs/ibn_sina/PLAN.md, фаза 1; этап 3 требований).
//
// Запросы к Firestore здесь не проверить — вся логика сравнения и всё, что
// экран говорит словами, вынесены в чистые функции
// (lib/features/patients/domain/patient_duplicates.dart, patient_pin.dart).

import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/patients/domain/patient_duplicates.dart';
import 'package:cadmir/features/patients/domain/patient_pin.dart';
import 'package:cadmir/features/patients/presentation/patient_duplicates_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Patient card({
  String id = 'p1',
  String mrn = '00012',
  String last = 'Иванов',
  String first = 'Иван',
  String? middle = 'Петрович',
  DateTime? birth,
  int birthYear = 0,
  String? phone,
  DateTime? registeredAt,
}) => Patient(
  id: id,
  mrn: mrn,
  lastName: last,
  firstName: first,
  middleName: middle,
  birthDate: birth,
  birthYear: birthYear,
  phone: phone,
  registeredAt: registeredAt,
);

final draft = PatientDraft(
  lastName: 'Иванов',
  firstName: 'Иван',
  middleName: 'Петрович',
  birthDate: DateTime(1980, 5, 17),
  phone: '+996555123456',
);

void main() {
  group('совпадение по ФИО и дате рождения', () {
    test('точное совпадение — дубль по ФИО и дате', () {
      final p = card(birth: DateTime(1980, 5, 17));
      expect(nameBirthMatch(p, draft), DuplicateReason.nameAndBirthDate);
    });

    test('регистр, пробелы, ё/е и кыргызские буквы — тот же человек', () {
      final p = card(
        last: '  ИВАНОВ ',
        first: 'иван',
        middle: 'ПЕТРОВИЧ  ',
        birth: DateTime(1980, 5, 17),
      );
      expect(nameBirthMatch(p, draft), DuplicateReason.nameAndBirthDate);

      final kg = PatientDraft(
        lastName: 'Өмүрбеков',
        firstName: 'Алёша',
        birthDate: DateTime(1990, 1, 2),
      );
      final p2 = card(
        last: 'Омурбеков',
        first: 'Алеша',
        middle: null,
        birth: DateTime(1990, 1, 2),
      );
      expect(nameBirthMatch(p2, kg), DuplicateReason.nameAndBirthDate);
    });

    test('то же ФИО, другая дата рождения — НЕ дубль', () {
      final p = card(birth: DateTime(1980, 5, 18));
      expect(nameBirthMatch(p, draft), isNull);
      final other = card(birth: DateTime(1981, 5, 17));
      expect(nameBirthMatch(other, draft), isNull);
    });

    test('другое имя или фамилия — НЕ дубль', () {
      expect(
        nameBirthMatch(
          card(first: 'Пётр', birth: DateTime(1980, 5, 17)),
          draft,
        ),
        isNull,
      );
      expect(
        nameBirthMatch(
          card(last: 'Иванова', birth: DateTime(1980, 5, 17)),
          draft,
        ),
        isNull,
      );
    });

    test('разное отчество — НЕ дубль; отчество только в одной — дубль с '
        'подсказкой', () {
      expect(
        nameBirthMatch(
          card(middle: 'Сергеевич', birth: DateTime(1980, 5, 17)),
          draft,
        ),
        isNull,
      );
      final noMiddle = card(middle: null, birth: DateTime(1980, 5, 17));
      expect(nameBirthMatch(noMiddle, draft), DuplicateReason.nameAndBirthDate);
      expect(middleNameOnlyInOne(noMiddle, draft), isTrue);
      expect(
        middleNameOnlyInOne(card(birth: DateTime(1980, 5, 17)), draft),
        isFalse,
      );
    });

    test('старая карта с одним годом — совпадение ГОДА, а не даты', () {
      final legacy = card(birthYear: 1980);
      expect(nameBirthMatch(legacy, draft), DuplicateReason.nameAndBirthYear);
      expect(nameBirthMatch(card(birthYear: 1979), draft), isNull);
      // Ни даты, ни года — совпадения по рождению нет (подставлять нельзя).
      expect(nameBirthMatch(card(), draft), isNull);
    });
  });

  group('итог проверки', () {
    test('все выборки прошли, совпадений нет — «чисто»', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[card(birth: DateTime(1970, 1, 1))],
        byBirth: const <Patient>[],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      expect(c.matches, isEmpty);
      expect(c.complete, isTrue);
      expect(c.clear, isTrue);
      expect(c.gapTexts, isEmpty);
    });

    test('проверка не выполнилась — пробел словами, «дублей нет» НЕ '
        'говорится', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: null,
        byBirth: null,
        byPhone: null,
        unindexed: null,
      );
      expect(c.matches, isEmpty);
      expect(c.complete, isFalse);
      expect(c.clear, isFalse);
      expect(
        c.gaps,
        containsAll(<DuplicateGap>[
          DuplicateGap.nameFailed,
          DuplicateGap.birthFailed,
          DuplicateGap.phoneFailed,
          DuplicateGap.indexUnknown,
        ]),
      );
      expect(c.gapTexts.join(' '), contains('не выполнился'));
    });

    test('офлайн, потолок выборок и карты вне индекса — каждый назван', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: const <Patient>[],
        nameCapped: true,
        byBirth: const <Patient>[],
        birthCapped: true,
        byPhone: const <Patient>[],
        phoneCapped: true,
        offline: true,
        unindexed: 7,
      );
      expect(c.clear, isFalse);
      expect(c.gaps, <DuplicateGap>{
        DuplicateGap.offline,
        DuplicateGap.nameCapped,
        DuplicateGap.birthCapped,
        DuplicateGap.phoneCapped,
        DuplicateGap.unindexed,
      });
      final text = c.gapTexts.join('\n');
      expect(text, contains('Нет связи'));
      expect(text, contains('Карт с похожим ФИО слишком много'));
      expect(text, contains('7 карт ещё не в поисковом индексе'));
    });

    test('телефон не введён — не пробел; фамилия без букв — пробел', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: null,
        nameSkipped: true,
        byBirth: const <Patient>[],
        byPhone: null,
        phoneSkipped: true,
        unindexed: 0,
      );
      expect(c.gaps, <DuplicateGap>{DuplicateGap.nameUnsearchable});
    });

    test('одна карта по ФИО и по телефону — одна строка с двумя причинами; '
        'совпавшие по ФИО — первыми', () {
      final same = card(
        id: 'a',
        mrn: '00001',
        birth: DateTime(1980, 5, 17),
        phone: '+996555123456',
      );
      final relative = card(
        id: 'b',
        mrn: '00002',
        first: 'Мария',
        birth: DateTime(1955, 1, 1),
        phone: '+996555123456',
        registeredAt: DateTime(2020),
      );
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[same],
        byBirth: <Patient>[same],
        byPhone: <Patient>[relative, same],
        unindexed: 0,
      );
      expect(c.matches.map((m) => m.patient.id), <String>['a', 'b']);
      expect(c.matches.first.reasons, <DuplicateReason>{
        DuplicateReason.nameAndBirthDate,
        DuplicateReason.phone,
      });
      expect(c.matches.last.reasons, <DuplicateReason>{DuplicateReason.phone});
      expect(c.clear, isFalse);
    });

    test('однофамилец с другой датой из выборки по фамилии — не в списке', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[card(id: 'x', birth: DateTime(2001, 2, 3))],
        byBirth: const <Patient>[],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      expect(c.matches, isEmpty);
    });

    test('запись в журнал: номера похожих карт, причина и пробелы — '
        'по-русски', () {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[card(mrn: '00042', birth: DateTime(1980, 5, 17))],
        byBirth: null,
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      final note = duplicateAuditNote(c, reason: ' однофамилец ')!;
      expect(note, contains('№00042'));
      expect(note, contains('однофамилец'));
      expect(note, contains('не выполнился поиск по дате рождения'));
      // Чистая проверка — объяснять в журнале нечего.
      final clean = buildDuplicateCheck(
        draft: draft,
        byName: const <Patient>[],
        byBirth: const <Patient>[],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      expect(duplicateAuditNote(clean), isNull);
    });

    test('у каждого пробела есть короткая подпись для журнала', () {
      // Сторож «забыли дописать в карту»: новый пробел без подписи уронил бы
      // `kDuplicateGapShort[g]!` прямо при создании карты.
      for (final g in DuplicateGap.values) {
        expect(kDuplicateGapShort[g], isNotNull, reason: g.name);
        expect(duplicateGapText(g, unindexed: 3), isNotEmpty);
      }
      for (final r in DuplicateReason.values) {
        expect(kDuplicateReasonLabels[r], isNotNull, reason: r.name);
      }
    });

    test('игла поиска — самое длинное слово фамилии и имени, не длиннее 8', () {
      expect(duplicateNameNeedle('Абдырахманова', 'Айжан'), 'абдырахм');
      // Короткая фамилия — ищем по имени: «ли» отдало бы пол-картотеки.
      expect(duplicateNameNeedle('  Ли ', 'Александр'), 'александ');
      expect(duplicateNameNeedle('Ким-Ли', 'Ян'), 'ким');
      expect(duplicateNameNeedle('Ли', 'Ян'), 'ли');
      expect(duplicateNameNeedle('И.', 'А'), isNull);
      expect(duplicateNameNeedle('', ''), isNull);
    });
  });

  group('поиск по ПИН', () {
    test('ровно 14 цифр — ПИН, с пробелами, дефисами и подписью тоже', () {
      expect(pinFromQuery('21234198700123'), '21234198700123');
      expect(pinFromQuery(' 2123 4198 7001 23 '), '21234198700123');
      expect(pinFromQuery('2-1234-19870-0123'), '21234198700123');
      expect(pinFromQuery('ПИН: 21234198700123'), '21234198700123');
      expect(pinFromQuery('pin 21234198700123'), '21234198700123');
    });

    test('не ПИН: короче, длиннее, с буквами, телефон, номер карты', () {
      expect(pinFromQuery('2123419870012'), isNull);
      expect(pinFromQuery('212341987001234'), isNull);
      expect(pinFromQuery('2123419870012a'), isNull);
      expect(pinFromQuery('+996 555 123 456'), isNull);
      expect(pinFromQuery('00012'), isNull);
      expect(pinFromQuery('Иванов'), isNull);
      // 14 цифр с нуля — телефон с выходом «00 996 …», а не ПИН: до поиска
      // по ПИН такой запрос находил карту по номеру (у «Цадмир» тоже).
      expect(pinFromQuery('00996555123456'), isNull);
      expect(pinFromQuery('00 996 555 123 456'), isNull);
    });

    test('ПИН с ошибкой в длине распознаётся для подсказки, телефон — нет', () {
      expect(pinLooksPartial('2123419870012'), isTrue); // 13
      expect(pinLooksPartial('212341987001234'), isTrue); // 15
      expect(pinLooksPartial('21234198700123'), isFalse); // полный
      expect(pinLooksPartial('996555123456'), isFalse); // телефон, 12
      expect(pinLooksPartial('0555123456'), isFalse);
      expect(pinLooksPartial('0099655512345'), isFalse); // 13, с нуля
      expect(pinLooksPartial('Иванов'), isFalse);
    });
  });

  group('окно дублей', () {
    Future<DuplicateDecision?> open(
      WidgetTester tester, {
      DuplicateCheck? check,
      Object? error,
      Future<DuplicateCheck> Function()? recheck,
    }) async {
      DuplicateDecision? result;
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await showDialog<DuplicateDecision>(
                      context: context,
                      builder: (_) => PatientDuplicatesDialog(
                        draft: draft,
                        initial: check,
                        initialError: error,
                        recheck:
                            recheck ??
                            () async => throw StateError('нет связи'),
                        openCard: (_, _) {},
                      ),
                    );
                    closed = true;
                  },
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(closed, isFalse);
      return result;
    }

    testWidgets('проверка упала целиком — «не значит, что карты нет», без '
        '«похожих нет»', (tester) async {
      await open(tester, error: StateError('сбой'));
      expect(find.text('Проверка дублей не выполнилась'), findsOneWidget);
      expect(find.textContaining('НЕ значит, что карты нет'), findsOneWidget);
      expect(find.textContaining('Похожих карт нет'), findsNothing);
      expect(find.text('Повторить проверку'), findsOneWidget);
      expect(find.text('Всё равно создать новую'), findsOneWidget);
    });

    testWidgets('неполная проверка без совпадений — пробелы словами', (
      tester,
    ) async {
      final c = buildDuplicateCheck(
        draft: draft,
        byName: const <Patient>[],
        nameCapped: true,
        byBirth: const <Patient>[],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      await open(tester, check: c);
      expect(find.text('Проверка дублей неполная'), findsOneWidget);
      expect(find.textContaining('проверены не все'), findsWidgets);
      expect(
        find.textContaining('Карт с похожим ФИО слишком много'),
        findsOneWidget,
      );
    });

    testWidgets('совпадение — «Открыть карту», «Это он», «Всё равно создать '
        'новую»; «Это он» возвращает эту карту', (tester) async {
      final same = card(mrn: '00777', birth: DateTime(1980, 5, 17));
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[same],
        byBirth: <Patient>[same],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      DuplicateDecision? decision;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  decision = await showDialog<DuplicateDecision>(
                    context: context,
                    builder: (_) => PatientDuplicatesDialog(
                      draft: draft,
                      initial: c,
                      recheck: () async => c,
                      openCard: (_, _) {},
                    ),
                  );
                },
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Похожая карта уже есть'), findsOneWidget);
      expect(find.textContaining('№ 00777'), findsOneWidget);
      expect(find.textContaining('то же ФИО и дата рождения'), findsOneWidget);
      expect(find.text('Открыть карту'), findsOneWidget);
      expect(find.text('Всё равно создать новую'), findsOneWidget);
      await tester.tap(find.text('Это он — записать на эту карту'));
      await tester.pumpAndSettle();
      expect(decision?.existing?.id, same.id);
      expect(decision?.createsNew, isFalse);
    });

    testWidgets('«Всё равно создать новую» при совпадении требует причину, '
        'и она уходит в журнал', (tester) async {
      final same = card(mrn: '00777', birth: DateTime(1980, 5, 17));
      final c = buildDuplicateCheck(
        draft: draft,
        byName: <Patient>[same],
        byBirth: const <Patient>[],
        byPhone: const <Patient>[],
        unindexed: 0,
      );
      DuplicateDecision? decision;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  decision = await showDialog<DuplicateDecision>(
                    context: context,
                    builder: (_) => PatientDuplicatesDialog(
                      draft: draft,
                      initial: c,
                      recheck: () async => c,
                      openCard: (_, _) {},
                    ),
                  );
                },
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Всё равно создать новую'));
      await tester.pumpAndSettle();
      expect(find.text('Почему новая карта?'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'однофамилец');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Создать новую карту'));
      await tester.pumpAndSettle();
      expect(decision?.createsNew, isTrue);
      expect(decision?.createReason, 'однофамилец');
      expect(decision?.auditNote, contains('№00777'));
      expect(decision?.auditNote, contains('однофамилец'));
    });
  });
}
