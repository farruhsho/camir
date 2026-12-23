// Фаза 3 «Ибн Сина», группа D: лабораторный бланк PDF — из СНИМКА.
//
// Что проверено: шапка клиники и реквизиты, пациент (дата рождения и
// возраст, пол, № карты), номер исследования, название бланка, даты, таблица
// «Показатель | Результат | Ед. изм. | Норма» по разделам в порядке шаблона,
// единицы, печатные нормы (никогда — норма с бумаги), пометки отклонений,
// «нормы нет» словами, комментарий и заключение, подписанты из результата
// (не тот, кто печатает), номер и QR с префиксом клиники, лицензия;
// предварительный бланк — водяной знак, без номера и QR; дубликат — тот же
// номер и пометка; вёрстка многостраничная и без «квадратов» вместо
// кириллицы.

import 'dart:async';
import 'dart:convert';

import 'package:cadmir/core/pdf/pdf_header.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lab3_docs_fixtures.dart';

Map<String, dynamic> _snapshot({String? shortCode = 'IBS'}) => labBlankSnapshot(
  record: approvedRecord(),
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: shortCode,
  studyNumber: 'IBS-26-000123',
);

LabBlankContent _issued({Map<String, dynamic>? snapshot}) => labBlankContent(
  snapshot ?? _snapshot(),
  mode: LabBlankMode.issue,
  number: '2026-000042',
  issuedDateLabel: '04.12.2026',
  printedDateLabel: '04.12.2026',
  logoPng: kIbnBrand.logoPng,
  stampPng: kIbnBrand.stampPng,
);

LabBlankRow _row(LabBlankContent c, String name) =>
    c.sections.expand((s) => s.rows).firstWhere((r) => r.name == name);

/// Собирает PDF, перехватывая предупреждения пакета pdf (о глифах без
/// кириллицы он пишет в print).
Future<({List<int> bytes, List<String> warnings})> _build(
  LabBlankContent c,
) async {
  final warnings = <String>[];
  late List<int> bytes;
  await runZoned(
    () async => bytes = await buildLabBlankPdf(c, font: testFont()),
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => warnings.add(line),
    ),
  );
  return (bytes: bytes, warnings: warnings);
}

/// Предупреждение пакета pdf о кириллице: шрифт без Юникода вовсе
/// («…has no Unicode support») или глиф, которого в шрифте нет («Unable to
/// find a font to draw…» — на бумаге вместо знака пустой прямоугольник).
/// Первая версия проверки ловила только первое и молчала на втором:
/// пометка «▲» печаталась квадратом, а тест был зелёным.
bool _glyphProblem(String w) =>
    w.contains('Unicode') || w.contains('Unable to find a font');

int _pages(List<int> bytes) =>
    RegExp(r'/Type\s*/Page[^s]').allMatches(latin1.decode(bytes)).length;

void main() {
  group('Выданный бланк', () {
    final c = _issued();

    test('шапка — строки клиники из снимка, лаборатория', () {
      expect(pdfBrandHeaderLines(c.brand), <String>[
        'Клиника Тест',
        'Лабораторная клиника',
        'ОсОО «Клиника Тест» · ИНН 01234567890123',
        'Бишкек, ул. Тестовая, 1 · +996 555 000 000 · lab@ibn.kg',
      ]);
      expect(c.labNameLine, 'Лаборатория: Клинико-диагностическая лаборатория');
      // Логотип и штамп — картинки, взятые при печати.
      expect(c.brand.logoPng, kIbnBrand.logoPng);
      expect(c.brand.stampPng, kIbnBrand.stampPng);
    });

    test('название бланка и номер исследования', () {
      expect(c.analysisTitle, 'Анализ мочи');
      expect(c.studyLine, 'Исследование № IBS-26-000123');
    });

    test('пациент: ФИО, дата рождения с возрастом, пол, № карты', () {
      expect(c.patientRows, <(String, String)>[
        ('Пациент:', 'Иванов Иван Петрович'),
        ('Дата рождения:', '15.03.1980 (46 лет)'),
        ('Пол:', 'Мужской'),
        ('№ карты:', '00042'),
      ]);
    });

    test('биоматериал и даты взятия, выполнения, утверждения', () {
      expect(c.studyRows, <(String, String)>[
        ('Биоматериал:', 'моча'),
        ('Взятие материала:', '04.12.2026 09:15'),
        ('Выполнено:', '04.12.2026 11:00'),
        ('Утверждено:', '04.12.2026 14:30'),
      ]);
    });

    test('таблица: разделы по порядку шаблона, единицы, печатные нормы', () {
      expect(kLabBlankTableHeader, [
        'Показатель',
        'Результат',
        'Ед. изм.',
        'Норма',
      ]);
      expect(c.sections.map((s) => s.name), [
        null,
        'Физические свойства',
        'Микроскопия',
      ]);
      expect(
        [
          for (final s in c.sections)
            for (final r in s.rows) [r.name, r.result, r.unit, r.norm],
        ],
        [
          ['Глюкоза', '12 ↑↑', 'ммоль/л', 'до 0,8'],
          ['Цвет', 'соломенно-жёлтый', '—', kLabBlankNoNorm],
          ['pH', '8 ↑', '—', '5,0–7,0'],
          ['Удельный вес', '1,015', 'г/мл', '1,010–1,025'],
          ['Белок', '<0,1', 'г/л', 'до 0,14'],
          ['Лейкоциты', '7 ↑', 'в п/з', 'М до 3 / Ж до 5'],
          ['Эритроциты', '2', 'в п/з', kLabBlankNoNorm],
          ['Бактерии', 'положительно *', '—', 'отрицательно'],
          ['Цилиндры', kLabBlankNotMeasured, 'в п/з', ''],
        ],
      );
    });

    test(
      'отклонения выделены, критическое — отдельно, расшифровка пометок',
      () {
        expect(_row(c, 'pH').abnormal, isTrue);
        expect(_row(c, 'Удельный вес').abnormal, isFalse);
        expect(_row(c, 'Бактерии').abnormal, isTrue);
        expect(_row(c, 'Глюкоза').critical, isTrue);
        expect(_row(c, 'Лейкоциты').critical, isFalse);
        expect(c.legend, kLabBlankMarksLegend);
        expect(c.criticalNote, contains('критические значения'));
      },
    );

    test('значение без оценки несёт причину словами', () {
      expect(
        _row(c, 'Эритроциты').note,
        'не оценивается: в утверждённой версии нет числовой нормы',
      );
      expect(_row(c, 'pH').note, isNull);
    });

    test('комментарий и заключение', () {
      expect(c.labComment, 'Моча мутная');
      expect(c.conclusion, 'Признаки инфекции мочевых путей');
      expect(
        c.allText,
        contains('Заключение: Признаки инфекции мочевых путей'),
      );
    });

    test('подписанты — из результата, с должностью утвердившего', () {
      expect(
        [for (final s in c.signers) '${s.label}: ${s.text}'],
        [
          'Исполнитель: Лаборантова Л. Л.',
          'Утвердил: Заведующая З. З., заведующая лабораторией',
        ],
      );
      expect([for (final s in c.signers) s.uid], ['u_tech', 'u_head']);
      expect(c.allText, contains('М.П.'));
    });

    test(
      'номер бланка, дата выдачи, QR с коротким кодом клиники, лицензия',
      () {
        expect(c.number, '2026-000042');
        expect(c.allText, contains('Бланк № 2026-000042'));
        expect(c.issuedLine, 'Дата выдачи: 04.12.2026');
        expect(c.qrPayload, 'IBS|2026-000042|04.12.2026');
        expect(
          c.licenseLine,
          'Лицензия на медицинскую деятельность № ЛЦ-000123',
        );
        expect(c.allText.join('\n'), isNot(contains(kLabBlankDraftWatermark)));
        expect(c.allText, isNot(contains(kLabBlankDuplicateMark)));
      },
    );

    test(
      'без короткого кода — префикс QR «LAB», не id клиники и не CADMIR',
      () {
        final noCode = _issued(snapshot: _snapshot(shortCode: null));
        expect(noCode.qrPayload, 'LAB|2026-000042|04.12.2026');
      },
    );

    test('норма с бумаги не печатается нигде', () {
      expect(c.allText.join('\n'), isNot(contains(kPaperSentinel)));
    });

    test(
      'вёрстка: кириллица без «квадратов», колонтитул и снимок целиком',
      () async {
        final out = await _build(c);
        expect(out.warnings.where(_glyphProblem), isEmpty);
        expect(_pages(out.bytes), 1);
      },
    );
  });

  test('подписанты — из записи, а не тот, кто нажал «Печать»', () {
    // Снимок не получает печатающего вовсе: у labBlankSnapshot нет такого
    // входа. Здесь — что смена людей в РЕЗУЛЬТАТЕ меняет подписи, а
    // никакие другие имена на бланк не попадают.
    final doc = approvedAnalysisDoc()
      ..['performed_by_name'] = 'Другая Д. Д.'
      ..['approved_by_name'] = 'Третий Т. Т.'
      ..['approved_position'] = 'врач КЛД';
    final c = _issued(
      snapshot: labBlankSnapshot(
        record: approvedRecord(doc: doc),
        template: urineVersion().type,
        patient: LabBlankPatient.fromPatient(cardIvanov()),
        brand: kIbnBrand,
      ),
    );
    expect(
      [for (final s in c.signers) s.text],
      ['Другая Д. Д.', 'Третий Т. Т., врач КЛД'],
    );
    expect(c.allText.join('\n'), isNot(contains('Лаборантова')));
  });

  group('Предварительный бланк', () {
    test('водяной знак, БЕЗ номера и QR, даже если номер передали', () {
      final c = labBlankContent(
        _snapshot(),
        mode: LabBlankMode.draft,
        number: '2026-000099',
        issuedDateLabel: '04.12.2026',
        printedDateLabel: '04.12.2026',
      );
      expect(c.draft, isTrue);
      expect(c.number, isNull);
      expect(c.qrPayload, isNull);
      expect(c.issuedLine, isNull);
      final all = c.allText.join('\n');
      expect(all, contains(kLabBlankDraftWatermark));
      expect(all, contains(kLabBlankDraftFooter));
      expect(all, isNot(contains('2026-000099')));
      expect(all, isNot(contains('Бланк №')));
    });

    test('не утверждён — «Утвердил: не утверждено», дата утверждения нет', () {
      final doc = approvedAnalysisDoc(status: 'done', approvedBy: null);
      final c = labBlankContent(
        labBlankSnapshot(
          record: approvedRecord(doc: doc),
          template: urineVersion().type,
          patient: LabBlankPatient.fromPatient(cardIvanov()),
          brand: kIbnBrand,
        ),
        mode: LabBlankMode.draft,
        printedDateLabel: '04.12.2026',
      );
      expect(
        [for (final s in c.signers) '${s.label}: ${s.text}'],
        ['Исполнитель: Лаборантова Л. Л.', 'Утвердил: не утверждено'],
      );
      expect(c.signers.last.uid, isNull, reason: 'факсимиле искать не у кого');
      expect(c.studyRows.last, ('Утверждено:', 'не утверждено'));
    });

    test('нет утверждённой версии норм — норм и отклонений не печатает', () {
      final doc = approvedAnalysisDoc(status: 'done', templateVersion: null);
      final c = labBlankContent(
        labBlankSnapshot(
          record: approvedRecord(doc: doc),
          template: null,
          patient: LabBlankPatient.fromPatient(cardIvanov()),
          brand: kIbnBrand,
        ),
        mode: LabBlankMode.draft,
        printedDateLabel: '04.12.2026',
      );
      for (final r in c.sections.expand((s) => s.rows)) {
        expect(r.norm, kLabBlankNormsNotApproved, reason: r.name);
      }
      expect(c.notes.join(), contains('не утверждены'));
    });

    test('запись без утверждённой версии с флагами прежнего пути — ни '
        'стрелок, ни «критических», ни расшифровки пометок', () {
      // Запись лаборатории, внесённая до «Лабораторного процесса» прежним
      // путём: флаги в значениях есть — по ЧЕРНОВЫМ нормам справочника.
      final doc = approvedAnalysisDoc(status: 'done', withTemplateKey: false);
      final c = labBlankContent(
        labBlankSnapshot(
          record: approvedRecord(doc: doc),
          template: null,
          patient: LabBlankPatient.fromPatient(cardIvanov()),
          brand: kIbnBrand,
        ),
        mode: LabBlankMode.draft,
        printedDateLabel: '04.12.2026',
      );
      final rows = c.sections.expand((s) => s.rows).toList();
      expect(rows, isNotEmpty);
      for (final r in rows) {
        expect(r.result, isNot(contains('↑')), reason: r.name);
        expect(r.result, isNot(contains('*')), reason: r.name);
        expect(r.abnormal, isFalse, reason: r.name);
        expect(r.critical, isFalse, reason: r.name);
        expect(r.norm, kLabBlankNormsNotApproved, reason: r.name);
      }
      expect(c.legend, isNull);
      expect(c.criticalNote, isNull);
    });

    test('вёрстка с водяным знаком собирается без «квадратов»', () async {
      final c = labBlankContent(
        _snapshot(),
        mode: LabBlankMode.draft,
        printedDateLabel: '04.12.2026',
      );
      final out = await _build(c);
      expect(out.warnings.where(_glyphProblem), isEmpty);
    });
  });

  group('Дубликат', () {
    final c = labBlankContent(
      _snapshot(),
      mode: LabBlankMode.duplicate,
      number: '2026-000042',
      issuedDateLabel: '04.12.2026',
      printedDateLabel: '10.12.2026',
    );

    test('тот же номер, пометка «Дубликат», дата выдачи исходного', () {
      expect(c.number, '2026-000042');
      expect(c.allText, contains(kLabBlankDuplicateMark));
      expect(
        c.duplicateLine,
        'Дубликат бланка № 2026-000042, выданного 04.12.2026',
      );
      expect(c.printedLine, 'Дубликат напечатан: 10.12.2026');
      // QR дубликата совпадает с QR выданного бланка: сверка одна.
      expect(c.qrPayload, 'IBS|2026-000042|04.12.2026');
      expect(c.qrPayload, _issued().qrPayload);
    });

    test('содержание — из снимка, то же, что у выданного', () {
      final issued = _issued();
      String rows(LabBlankContent x) => [
        for (final r in x.sections.expand((s) => s.rows))
          '${r.name}|${r.result}|${r.unit}|${r.norm}',
      ].join('\n');
      expect(rows(c), rows(issued));
      expect(c.patientRows, issued.patientRows);
      expect(c.signers.map((s) => s.text), issued.signers.map((s) => s.text));
    });
  });

  group('Напечатанный текст (вёрстка, а не только содержание)', () {
    String norm(String t) => t.replaceAll(RegExp(r'\s+'), ' ');

    test(
      'выданный: шапка, пациент, таблица, подписи, номер, страницы',
      () async {
        final pages = pdfPagesText((await _build(_issued())).bytes);
        expect(pages, hasLength(1));
        final p = norm(pages.single);
        for (final want in <String>[
          'Клиника Тест',
          'ОсОО «Клиника Тест» · ИНН 01234567890123',
          'Лаборатория: Клинико-диагностическая лаборатория',
          'Анализ мочи',
          'Исследование № IBS-26-000123',
          'Иванов Иван Петрович',
          '15.03.1980 (46 лет)',
          'Показатель Результат Ед. изм. Норма',
          'Физические свойства',
          'Микроскопия',
          '12 ↑↑',
          '<0,1',
          'М до 3 / Ж до 5',
          'не оценивается: в утверждённой версии нет числовой нормы',
          'Исполнитель: Лаборантова Л. Л.',
          'Утвердил: Заведующая З. З., заведующая лабораторией',
          'М.П.',
          'Бланк № 2026-000042',
          'Лицензия на медицинскую деятельность № ЛЦ-000123',
          'Стр. 1 из 1',
        ]) {
          expect(p, contains(want), reason: want);
        }
        expect(p, isNot(contains(kLabBlankDraftWatermark)));
        expect(p, isNot(contains(kPaperSentinel)));
      },
    );

    test(
      'предварительный: знак на странице, ни номера, ни «Бланк №»',
      () async {
        final c = labBlankContent(
          _snapshot(),
          mode: LabBlankMode.draft,
          number: '2026-000099',
          printedDateLabel: '04.12.2026',
        );
        final p = norm(pdfPagesText((await _build(c)).bytes).single);
        expect(p, contains(kLabBlankDraftWatermark));
        expect(p, isNot(contains('Бланк №')));
        expect(p, isNot(contains('2026-000099')));
      },
    );

    test('дубликат: пометка и тот же номер', () async {
      final c = labBlankContent(
        _snapshot(),
        mode: LabBlankMode.duplicate,
        number: '2026-000042',
        issuedDateLabel: '04.12.2026',
        printedDateLabel: '10.12.2026',
      );
      final p = norm(pdfPagesText((await _build(c)).bytes).single);
      expect(p, contains(kLabBlankDuplicateMark));
      expect(p, contains('Бланк № 2026-000042'));
      expect(p, contains('Дубликат напечатан: 10.12.2026'));
    });

    test('длинный бланк: шапка таблицы, колонтитул с номером и «чей лист» '
        'на КАЖДОЙ странице', () async {
      final s = _snapshot();
      s['sections'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Длинный раздел',
          'rows': <Map<String, dynamic>>[
            for (var i = 1; i <= 120; i++)
              <String, dynamic>{
                'code': 'R$i',
                'name': 'Строка $i',
                'result': '$i',
                'unit': 'ед.',
                'norm': '1–200',
                'flag': 'normal',
              },
          ],
        },
      ];
      final out = await _build(_issued(snapshot: s));
      expect(out.warnings.where(_glyphProblem), isEmpty);
      expect(_pages(out.bytes), greaterThan(1));
      final pages = pdfPagesText(out.bytes).map(norm).toList();
      expect(pages.length, _pages(out.bytes));
      for (var i = 0; i < pages.length; i++) {
        final p = pages[i];
        expect(
          p,
          contains('Показатель Результат Ед. изм. Норма'),
          reason: 'страница ${i + 1}',
        );
        expect(p, contains('Стр. ${i + 1} из ${pages.length}'));
        expect(p, contains('Бланк № 2026-000042'));
        if (i > 0) {
          // Лист, отделившийся от первого, говорит, чей он.
          expect(p, contains('Иванов Иван Петрович'), reason: 'стр. ${i + 1}');
        }
      }
      // Ни одна строка не потерялась при разбиении на страницы.
      final all = '${pages.join(' ')} ';
      for (var i = 1; i <= 120; i++) {
        expect(all, contains('Строка $i '), reason: 'строка $i');
      }
    });
  });

  test(
    'снимок прежней вёрстки без части полей — бланк говорит «не указано»',
    () {
      final c = labBlankContent(
        <String, dynamic>{
          'patient': <String, dynamic>{'full_name': 'Петров П.'},
          'analysis': <String, dynamic>{'title': 'ОАК', 'template_version': 1},
        },
        mode: LabBlankMode.issue,
        number: '2026-000001',
        printedDateLabel: '04.12.2026',
      );
      expect(c.patientRows, <(String, String)>[
        ('Пациент:', 'Петров П.'),
        ('Дата рождения:', 'не указана'),
        ('Пол:', 'не указан'),
        ('№ карты:', 'не указан'),
      ]);
      expect(c.studyLine, 'Номер исследования не присвоен');
      expect(c.studyRows.map((r) => r.$2), [
        'не отмечено',
        'не отмечено',
        'не отмечено',
      ]);
      expect(c.notes, contains('Значения не внесены.'));
    },
  );
}
