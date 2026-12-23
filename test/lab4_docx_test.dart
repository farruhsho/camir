// Фаза 4 «Ибн Сина», группа D: Word-копия лабораторного бланка (контракт
// Q5). Сценарий владельца 11 (Word): «из выданного бланка — Word-копия,
// открывается в Word с кириллицей, содержание то же, что у PDF с этим
// номером, и видно, что это копия, а не документ».
//
// Как проверено: байты .docx распаковываются здесь же (пакет archive),
// части разбираются как XML (пакет xml) — то есть проверяется настоящий
// файл, а не промежуточная модель: состав пакета OOXML и связи частей,
// UTF-8 и кириллица, пометка «Редактируемая копия…» с номером первой
// строкой и в колонтитуле, порядок разделов и КАЖДОЕ значение, единица и
// норма снимка-фикстуры в своей таблице, отклонения словами, «Выдан взамен
// № …», «ЗАМЕНЁН», «ДУБЛИКАТ»; нормы с бумаги нет нигде. Решение «давать
// ли копию» — с обеих сторон.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx_save.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/domain/lab_issue_record.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'lab3_docs_fixtures.dart';

const String _w =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

Map<String, dynamic> _snapshot() => labBlankSnapshot(
  record: approvedRecord(),
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

Uint8List _docx({
  Map<String, dynamic>? snapshot,
  bool duplicate = false,
  String? replacesNumber,
  LabBlankReplacement? replaced,
}) => buildLabBlankDocx(
  snapshot ?? _snapshot(),
  number: '2026-000042',
  duplicate: duplicate,
  replacesNumber: replacesNumber,
  replaced: replaced,
  issuedDateLabel: '04.12.2026',
  madeDateLabel: '10.12.2026',
);

Archive _unzip(Uint8List bytes) => ZipDecoder().decodeBytes(bytes);

/// Часть пакета текстом. Без `expect`: зовётся и в теле `group`, где
/// `expect` запрещён; нет части — исключение, и тест падает.
String _part(Archive a, String name) {
  final f = a.findFile(name);
  if (f == null) throw StateError('в пакете нет $name');
  return utf8.decode(f.content as List<int>);
}

XmlDocument _xml(Archive a, String name) => XmlDocument.parse(_part(a, name));

/// Текст элемента: все `w:t` по порядку, абзацы — через перевод строки.
String _text(XmlElement e) => e
    .findAllElements('p', namespace: _w)
    .map(
      (p) =>
          p.findAllElements('t', namespace: _w).map((t) => t.innerText).join(),
    )
    .join('\n');

/// Абзацы тела документа ВНЕ таблиц — по порядку.
List<String> _bodyParagraphs(XmlDocument d) {
  final body = d.findAllElements('body', namespace: _w).single;
  return <String>[
    for (final p in body.childElements)
      if (p.name.local == 'p')
        p.findAllElements('t', namespace: _w).map((t) => t.innerText).join(),
  ];
}

/// Таблицы: строки → ячейки → текст.
List<List<List<String>>> _tables(XmlDocument d) => <List<List<String>>>[
  for (final t in d.findAllElements('tbl', namespace: _w))
    <List<String>>[
      for (final tr in t.findElements('tr', namespace: _w))
        <String>[
          for (final tc in tr.findElements('tc', namespace: _w)) _text(tc),
        ],
    ],
];

void main() {
  group('Пакет OOXML', () {
    final a = _unzip(_docx());

    test('все части на месте и каждая — правильно сформированный XML', () {
      expect(<String>[
        for (final f in a.files) f.name,
      ], containsAll(kLabBlankDocxParts));
      for (final name in kLabBlankDocxParts) {
        expect(() => _xml(a, name), returnsNormally, reason: name);
        expect(
          _part(a, name),
          startsWith('<?xml version="1.0" encoding="UTF-8"'),
          reason: name,
        );
      }
    });

    test('[Content_Types].xml: rels, xml и тип КАЖДОЙ части', () {
      final ct = _xml(a, '[Content_Types].xml');
      final defaults = <String, String>{
        for (final e in ct.findAllElements('Default'))
          e.getAttribute('Extension')!: e.getAttribute('ContentType')!,
      };
      expect(
        defaults['rels'],
        'application/vnd.openxmlformats-package.relationships+xml',
      );
      expect(defaults['xml'], 'application/xml');
      final overrides = <String, String>{
        for (final e in ct.findAllElements('Override'))
          e.getAttribute('PartName')!: e.getAttribute('ContentType')!,
      };
      expect(
        overrides['/word/document.xml'],
        'application/vnd.openxmlformats-officedocument.wordprocessingml.'
        'document.main+xml',
      );
      expect(overrides['/word/styles.xml'], endsWith('styles+xml'));
      expect(overrides['/word/header1.xml'], endsWith('header+xml'));
      // Каждая объявленная часть — в архиве: Word не открывает пакет со
      // ссылкой на несуществующую часть.
      for (final p in overrides.keys) {
        expect(a.findFile(p.substring(1)), isNotNull, reason: p);
      }
    });

    test('связи: пакет → документ, документ → стили и колонтитул, ссылка '
        'колонтитула в разделе — на существующую связь', () {
      final rels = _xml(a, '_rels/.rels');
      final main = rels
          .findAllElements('Relationship')
          .where((r) => r.getAttribute('Type')!.endsWith('/officeDocument'))
          .single;
      expect(main.getAttribute('Target'), 'word/document.xml');

      final docRels = <String, (String, String)>{
        for (final r in _xml(
          a,
          'word/_rels/document.xml.rels',
        ).findAllElements('Relationship'))
          r.getAttribute('Id')!: (
            r.getAttribute('Type')!,
            r.getAttribute('Target')!,
          ),
      };
      for (final rel in docRels.values) {
        expect(a.findFile('word/${rel.$2}'), isNotNull, reason: rel.$2);
      }
      expect(docRels.values.map((r) => r.$1), contains(endsWith('/styles')));
      final doc = _xml(a, 'word/document.xml');
      final ref = doc.findAllElements('headerReference', namespace: _w).single;
      final id = ref.getAttribute(
        'id',
        namespace:
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
      );
      expect(docRels[id]?.$1, endsWith('/header'));
      expect(docRels[id]?.$2, 'header1.xml');
    });

    test('кириллица — UTF-8, язык — русский', () {
      final raw = a.findFile('word/document.xml')!.content as List<int>;
      // Байты UTF-8 «И» (D0 98) — в самом файле, не сущности XML.
      expect(utf8.decode(raw), contains('Иванов Иван Петрович'));
      expect(String.fromCharCodes(raw), isNot(contains('&#')));
      expect(_part(a, 'word/styles.xml'), contains('w:val="ru-RU"'));
    });

    test('имя файла — «Бланк_<номер>.docx»; без номера копии нет', () {
      expect(labBlankDocxFileName('2026-000042'), 'Бланк_2026-000042.docx');
      // Заменённый и дубликат — с пометкой впереди, как у PDF (ревью фазы
      // 4а): файл живёт отдельно от реестра.
      expect(
        labBlankDocxFileName('2026-000042', replaced: true, duplicate: true),
        'ЗАМЕНЁН_ДУБЛИКАТ_Бланк_2026-000042.docx',
      );
      expect(
        labBlankDocxFileName('2026-000042', duplicate: true),
        'ДУБЛИКАТ_Бланк_2026-000042.docx',
      );
      expect(
        () => buildLabBlankDocx(_snapshot(), number: '  '),
        throwsArgumentError,
      );
    });
  });

  group('Содержание — из снимка, как на PDF', () {
    final a = _unzip(_docx());
    final doc = _xml(a, 'word/document.xml');
    final paragraphs = _bodyParagraphs(doc);
    final all = _text(doc.rootElement);
    final content = labBlankContent(
      _snapshot(),
      mode: LabBlankMode.issue,
      number: '2026-000042',
      issuedDateLabel: '04.12.2026',
      printedDateLabel: '04.12.2026',
    );

    test('пометка «Редактируемая копия…» с номером — ПЕРВОЙ строкой и в '
        'колонтитуле', () {
      const note =
          'Редактируемая копия. Выданным документом является PDF № '
          '2026-000042';
      expect(labBlankDocxNote('2026-000042'), note);
      expect(paragraphs.first, note);
      // Колонтитул: пометка и чей бланк — как у PDF на второй и следующих
      // страницах (интеграция фазы 4а: отделившийся второй лист Word-копии
      // был без пациента и номера).
      final header = _xml(a, 'word/header1.xml').rootElement
          .findAllElements('p', namespace: _w)
          .map(
            (p) => p
                .findAllElements('t', namespace: _w)
                .map((t) => t.innerText)
                .join(),
          )
          .toList();
      expect(header, [note, content.runningHeader]);
      expect(content.runningHeader, contains('IBS-26-000123'));
      expect(content.runningHeader, contains('2026-000042'));
    });

    test('шапка клиники, лаборатория, название бланка, номер исследования', () {
      for (final s in [
        'Клиника Тест',
        'Лабораторная клиника',
        'ОсОО «Клиника Тест»',
        'ИНН 01234567890123',
        'Лаборатория: Клинико-диагностическая лаборатория',
        kLabBlankTitle,
        'Анализ мочи',
        'Исследование № IBS-26-000123',
      ]) {
        expect(all, contains(s), reason: s);
      }
    });

    test('пациент и даты — каждая строка бланка', () {
      for (final r in [...content.patientRows, ...content.studyRows]) {
        expect(paragraphs, contains('${r.$1} ${r.$2}'), reason: r.$1);
      }
      expect(paragraphs, contains('Пациент: Иванов Иван Петрович'));
      expect(paragraphs, contains('№ карты: 00042'));
    });

    test('разделы — в порядке бланка, по таблице на раздел, шапка '
        '«Показатель | Результат | Ед. изм. | Норма» повторяется', () {
      final sections = (_snapshot()['sections'] as List).cast<Map>();
      final tables = _tables(doc);
      expect(tables, hasLength(sections.length));
      for (final t in tables) {
        expect(t.first, kLabBlankTableHeader);
      }
      expect(
        doc.findAllElements('tblHeader', namespace: _w),
        hasLength(tables.length),
      );
      // Заголовки разделов — в том же порядке, что в снимке.
      final names = [
        for (final s in sections)
          if (s['name'] != null) s['name'] as String,
      ];
      expect(names, ['Физические свойства', 'Микроскопия']);
      final at = [for (final n in names) paragraphs.indexOf(n)];
      expect(at, everyElement(greaterThanOrEqualTo(0)));
      expect(at, orderedEquals([...at]..sort()));
    });

    test('КАЖДОЕ значение, единица и норма снимка — в своей строке своей '
        'таблицы', () {
      final sections = (_snapshot()['sections'] as List).cast<Map>();
      final tables = _tables(doc);
      var checked = 0;
      for (var i = 0; i < sections.length; i++) {
        final rows = (sections[i]['rows'] as List).cast<Map>();
        final body = tables[i].sublist(1);
        expect(body, hasLength(rows.length), reason: 'раздел $i');
        for (var j = 0; j < rows.length; j++) {
          final r = rows[j];
          final cells = body[j];
          expect(cells[0], r['name'], reason: '${r['code']}');
          if (r['not_measured'] == true) {
            expect(cells[1], kLabBlankNotMeasured);
            expect(cells[3], '');
          } else {
            expect(cells[1], startsWith(r['result'] as String));
            expect(cells[3], r['norm'] ?? kLabBlankNoNorm);
          }
          expect(cells[2], r['unit'] ?? '—', reason: '${r['code']}');
          checked++;
        }
      }
      // Фикстура: 9 строк шаблона (одна не определялась).
      expect(checked, 9);
    });

    test('отклонения — словами, а не только жирным и цветом', () {
      final rows = {
        for (final t in _tables(doc))
          for (final r in t.sublist(1)) r[0]: r[1],
      };
      expect(rows['pH'], '8 ↑ (выше нормы)');
      expect(rows['Лейкоциты'], '7 ↑ (выше нормы)');
      expect(rows['Глюкоза'], '12 ↑↑ (критически высокий)');
      expect(rows['Бактерии'], 'положительно * (вне нормы)');
      expect(rows['Удельный вес'], '1,015');
      expect(rows['Белок'], '<0,1');
      expect(rows['Цилиндры'], kLabBlankNotMeasured);
      expect(all, contains(kLabBlankMarksLegend));
      expect(all, contains('критические значения'));
    });

    test('комментарий, заключение, подписанты из результата, номер и дата '
        'выдачи, дата копии', () {
      expect(paragraphs, contains('Комментарий лаборатории: Моча мутная'));
      expect(
        paragraphs,
        contains('Заключение: Признаки инфекции мочевых путей'),
      );
      expect(all, contains('Исполнитель: Лаборантова Л. Л.'));
      expect(
        all,
        contains('Утвердил: Заведующая З. З., заведующая лабораторией'),
      );
      expect(paragraphs, contains('Бланк № 2026-000042'));
      expect(paragraphs, contains('Дата выдачи: 04.12.2026'));
      expect(paragraphs, contains('Word-копия сформирована: 10.12.2026'));
      expect(all, contains('Лицензия на медицинскую деятельность № ЛЦ-000123'));
      // Копия — не документ: ни QR, ни «Дата печати».
      expect(all, isNot(contains('IBS|')));
      expect(all, isNot(contains('Дата печати')));
    });

    test('норма с бумаги — нигде в пакете', () {
      for (final name in kLabBlankDocxParts) {
        final s = _part(a, name);
        expect(s, isNot(contains(kPaperSentinel)), reason: name);
        expect(s, isNot(contains('paper_label')), reason: name);
        expect(s, isNot(contains('как на бумаге')), reason: name);
      }
    });

    test(
      'без «Выдан взамен», без «ЗАМЕНЁН», без «ДУБЛИКАТ» у обычной выдачи',
      () {
        expect(all, isNot(contains('взамен')));
        expect(all, isNot(contains(kLabBlankReplacedMark)));
        expect(all, isNot(contains(kLabBlankDuplicateMark)));
      },
    );
  });

  group('Выдача взамен, заменённый бланк, дубликат', () {
    test('выдача взамен — «Выдан взамен № …» под номером исследования', () {
      final d = _xml(
        _unzip(_docx(replacesNumber: '2026-000041')),
        'word/document.xml',
      );
      final p = _bodyParagraphs(d);
      expect(p, contains('Выдан взамен № 2026-000041'));
      expect(
        p.indexOf('Выдан взамен № 2026-000041'),
        greaterThan(p.indexOf('Исследование № IBS-26-000123')),
      );
    });

    test('заменённый бланк — «ЗАМЕНЁН» и номер нового бланка', () {
      final d = _xml(
        _unzip(
          _docx(
            replaced: const LabBlankReplacement(
              byNumber: '2026-000050',
              revision: 2,
            ),
          ),
        ),
        'word/document.xml',
      );
      final p = _bodyParagraphs(d);
      expect(p, contains(kLabBlankReplacedMark));
      expect(
        p,
        contains(
          'Бланк заменён: результат исправлен (редакция 2), выдан бланк '
          '№ 2026-000050.',
        ),
      );
    });

    // Ревью фазы 4а: «ЗАМЕНЁН», «Дубликат» и «Выдан взамен» были в копии
    // один раз, на первом листе; второй лист — таблица прежних значений под
    // колонтитулом «Выданным документом является PDF № …». PDF печатает их
    // в подвале КАЖДОЙ страницы — колонтитул Word-копии теперь тоже.
    test('пометки — в колонтитуле каждой страницы, как в подвале PDF', () {
      List<String> header(Uint8List bytes) =>
          _xml(_unzip(bytes), 'word/header1.xml').rootElement
              .findAllElements('p', namespace: _w)
              .map(
                (p) => p
                    .findAllElements('t', namespace: _w)
                    .map((t) => t.innerText)
                    .join(),
              )
              .toList();
      const rep = LabBlankReplacement(byNumber: '2026-000050', revision: 2);
      final replaced = header(
        _docx(replaced: rep, duplicate: true, replacesNumber: '2026-000041'),
      );
      expect(
        replaced.first,
        '${labBlankDocxNote('2026-000042')} — бланк ЗАМЕНЁН',
      );
      expect(
        replaced,
        contains(
          'Выдан взамен № 2026-000041 · Дубликат · $kLabBlankReplacedMark',
        ),
      );
      expect(replaced, contains(rep.blankLine));
      // Обычная выдача — как раньше: пометка и чей бланк, без пометок.
      final plain = header(_docx());
      expect(plain.length, 2);
      expect(plain.first, labBlankDocxNote('2026-000042'));
      expect(plain.join(), isNot(contains(kLabBlankReplacedMark)));
      expect(header(_docx(duplicate: true)), contains('Дубликат'));
    });

    test('дубликат — пометка и строка исходной выдачи', () {
      final d = _xml(_unzip(_docx(duplicate: true)), 'word/document.xml');
      final p = _bodyParagraphs(d);
      expect(p, contains(kLabBlankDuplicateMark));
      expect(
        p,
        contains('Дубликат бланка № 2026-000042, выданного 04.12.2026'),
      );
      expect(p.first, labBlankDocxNote('2026-000042'));
    });

    test('управляющий знак и перевод строки в комментарии — файл цел, '
        'строки — через разрыв', () {
      final s = _snapshot()..['lab_comment'] = 'Мутная\u0001\nосадок\tесть';
      final a = _unzip(_docx(snapshot: s));
      final d = _xml(a, 'word/document.xml');
      expect(d.findAllElements('br', namespace: _w), isNotEmpty);
      expect(_text(d.rootElement), contains('Мутнаяосадок есть'));
    });
  });

  group('Давать ли Word-копию — с обеих сторон', () {
    LabIssueRecord issue({
      String id = 'ibn__docs-2026__42',
      String kind = 'issue',
      bool withTime = true,
      bool withSnapshot = true,
      Map<String, dynamic> extra = const <String, dynamic>{},
    }) => LabIssueRecord.fromMap(id, <String, dynamic>{
      'number': '2026-000042',
      'kind': kind,
      'analysis_id': 'an1',
      'patient_id': 'p1',
      if (withTime) 'issued_at': DateTime.utc(2026, 12, 4, 6),
      if (withSnapshot) 'snapshot': _snapshot(),
      ...extra,
    });
    final dup = LabIssueRecord.fromMap('ibn__docs-2026__42__dup1', {
      'number': '2026-000042',
      'kind': 'reprint',
      'ref_issue_id': 'ibn__docs-2026__42',
    });
    final legacy = LabIssueRecord.fromMap('old', {
      'number': '2026-000007',
      'kind': 'analysis_result',
    });

    test('действующая выдача — копия; по дубликату — копия исходной с '
        'пометкой', () {
      final p = planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: approvedRecord(),
      );
      expect(p.refusal, isNull);
      expect(p.issue!.id, 'ibn__docs-2026__42');
      expect(p.duplicate, isFalse);
      expect(p.replaced, isNull);
      final d = planLabBlankDocx(
        requested: dup,
        original: issue(),
        analysis: approvedRecord(),
      );
      expect(d.refusal, isNull);
      expect(d.duplicate, isTrue);
      expect(d.issue!.snapshot, isNotNull);
    });

    test('выдача взамен — копия', () {
      final p = planLabBlankDocx(
        requested: issue(kind: 'replacement'),
        original: issue(
          kind: 'replacement',
          extra: {'replaces_number': '2026-000041'},
        ),
        analysis: approvedRecord(),
      );
      expect(p.refusal, isNull);
      expect(p.issue!.replacesNumber, '2026-000041');
    });

    test('заменён редакцией — копия с пометкой (номер нового или «не '
        'выдан»)', () {
      final superseded = approvedRecord(
        doc: <String, dynamic>{
          ...approvedAnalysisDoc(),
          'superseded_by_id': 'an2',
        },
      );
      final p = planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: superseded,
        replacement: const LabBlankReplacement(
          byNumber: '2026-000050',
          revision: 2,
        ),
      );
      expect(p.refusal, isNull);
      expect(p.replaced!.byNumber, '2026-000050');
      final q = planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: superseded,
        replacement: const LabBlankReplacement(revision: 2),
      );
      expect(q.replaced!.byNumber, isNull);
      expect(q.replaced!.revision, 2);
      // Решение владельца D3: что с исследованием, не прочитано — копии с
      // «ЗАМЕНЁН» нет (ряд редакций мог быть погашен как «результат не
      // этого пациента»).
      final u = planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: superseded,
      );
      expect(u.issue, isNull);
      expect(u.refusal, contains('не подтверждено'));
    });

    final refusals = <String, LabBlankDocxPlan Function()>{
      'записи нет': () => planLabBlankDocx(
        requested: null,
        original: null,
        analysis: approvedRecord(),
      ),
      'прежний путь': () => planLabBlankDocx(
        requested: legacy,
        original: legacy,
        analysis: approvedRecord(),
      ),
      'выдача без снимка': () => planLabBlankDocx(
        requested: issue(withSnapshot: false),
        original: issue(withSnapshot: false),
        analysis: approvedRecord(),
      ),
      'время выдачи не подтверждено': () => planLabBlankDocx(
        requested: issue(withTime: false),
        original: issue(withTime: false),
        analysis: approvedRecord(),
      ),
      'исходная выдача дубликата не прочитана': () => planLabBlankDocx(
        requested: dup,
        original: null,
        analysis: approvedRecord(),
      ),
      'результат не найден': () => planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: null,
      ),
      'результат погашен': () => planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: approvedRecord(doc: approvedAnalysisDoc(voided: true)),
      ),
      'снимок не сходится с результатом': () => planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: approvedRecord(
          doc: approvedAnalysisDoc()..['conclusion'] = 'Норма',
        ),
      ),
    };
    for (final e in refusals.entries) {
      test('отказ словами: ${e.key}', () {
        final p = e.value();
        expect(p.refusal, isNotNull);
        expect(p.refusal, isNotEmpty);
        expect(p.issue, isNull);
      });
    }

    test('заменён, но снимок подменён — недействителен, а не «заменён»', () {
      final p = planLabBlankDocx(
        requested: issue(),
        original: issue(),
        analysis: approvedRecord(
          doc: <String, dynamic>{
            ...approvedAnalysisDoc(),
            'superseded_by_id': 'an2',
            'conclusion': 'Норма',
          },
        ),
      );
      expect(p.refusal, contains('не совпадает'));
    });
  });

  group('Сохранение копии (сторож по тексту)', () {
    // Окончания строк — как в рабочей копии (CRLF на Windows) или LF:
    // сверяется код, а не перевод строки.
    final src = File(
      'lib/features/lab_docs/docx/lab_blank_docx_save.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final builder = File(
      'lib/features/lab_docs/docx/lab_blank_docx.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('файл .docx через FileSaver, журнал доступа «export» — ПОСЛЕ '
        'сохранения', () {
      expect(src, contains('MimeType.microsoftWord'));
      expect(src, contains("ext: 'docx'"));
      expect(src, contains('action: kAccessExport'));
      expect(src, contains('await _saveFile(bytes, name);'));
      expect(
        src.indexOf('action: kAccessExport'),
        greaterThan(src.indexOf('await _saveFile(bytes, name);')),
      );
      // Из СОХРАНЁННОГО снимка выдачи, а не из живой записи.
      expect(src, contains('buildLabBlankDocx(\n      issue.snapshot!'));
      expect(src, isNot(contains('labBlankSnapshot(')));
      // Имя файла несёт «ЗАМЕНЁН»/«ДУБЛИКАТ» (ревью фазы 4а).
      expect(
        RegExp(
          r'labBlankDocxFileName\(\s*issue\.number,\s*'
          r'replaced:\s*plan\.replaced != null,\s*'
          r'duplicate:\s*plan\.duplicate,',
        ).hasMatch(src),
        isTrue,
        reason: 'имя Word-копии без пометки заменённого/дубликата',
      );
    });

    test('картинки — как у PDF: бренд при выгрузке, факсимиле по снимку '
        '(сверка 09.12.2026)', () {
      expect(src, contains('brand: ref.read(pdfBrandProvider)'));
      expect(src, contains('user: ref.read(authControllerProvider).user'));
      expect(src, contains('logoPng: _brand.logoPng'));
      expect(src, contains('stampPng: _brand.stampPng'));
      expect(src, contains('performerFacsimile: facsimiles.performer'));
      expect(src, contains('approverFacsimile: facsimiles.approver'));
      expect(src, contains('await _docs.facsimileOf('));
      // Факсимиле ищется ДО сборки файла и не после сохранения.
      expect(
        src.indexOf('await _facsimiles('),
        lessThan(src.indexOf('buildLabBlankDocx(\n      issue.snapshot!')),
      );
    });

    test('содержание копии — та же функция, что у PDF', () {
      expect(builder, contains('labBlankContent('));
      expect(builder, isNot(contains('paperLabel')));
    });
  });
}
