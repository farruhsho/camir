/// Word-копия лабораторного бланка (фаза 4 «Ибн Сина», PLAN §2.6, контракт
/// Q5): файл OOXML (.docx), собранный на клиенте из ТОГО ЖЕ снимка выдачи,
/// что PDF.
///
/// ЗАЧЕМ ИЗ СНИМКА И ЧЕРЕЗ [labBlankContent]. Бланк, выданный пациенту, —
/// это PDF с номером из реестра. Word-копию просят, чтобы вставить
/// результат в выписку или письмо; если бы она собиралась из живой записи
/// или своим разбором снимка, в ней могли бы оказаться другие значения,
/// нормы или подписанты, чем на выданном бланке с тем же номером. Поэтому
/// содержание берётся из [labBlankContent] — той же функции, что рисует
/// PDF: строки, нормы, пометки отклонений, подписанты, «Выдан взамен № …»
/// и «Редакция N, причина: …» совпадают по построению.
///
/// ЗАЧЕМ ПОМЕТКА В ПЕРВОЙ СТРОКЕ И В КОЛОНТИТУЛЕ. Word-файл правится: после
/// правки он остаётся «бланком» с нашим номером и чужим содержанием. Пометка
/// «Редактируемая копия. Выданным документом является PDF № …» стоит первой
/// строкой и в колонтитуле КАЖДОЙ страницы — отделившийся лист тоже не
/// должен выдавать себя за документ. QR в копии нет: по QR сверяют
/// подлинность, а копия подлинником не является.
///
/// Отклонения в копии — СЛОВАМИ («8 ↑ (выше нормы)»), а не только жирным и
/// цветом: при вставке в другой документ оформление теряется, а слово —
/// нет. Картинок (логотип, штамп, факсимиле) нет: копия — текст.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../../core/pdf/pdf_header.dart' show pdfBrandHeaderLines;
import '../domain/lab_blank_snapshot.dart' show labDateLabel;
import '../domain/lab_issue_record.dart' show LabBlankReplacement;
import '../presentation/lab_blank_pdf.dart';

/// Пометка Word-копии — первой строкой и в колонтитуле каждой страницы.
///
/// У заменённого бланка ([replaced]) — с «ЗАМЕНЁН» (ревью фазы 4а): иначе
/// колонтитул второго листа утверждал, что PDF № <номер> — выданный
/// документ, и ничего не говорил о том, что он заменён.
String labBlankDocxNote(String number, {bool replaced = false}) =>
    'Редактируемая копия. Выданным документом является PDF № $number'
    '${replaced ? ' — бланк ЗАМЕНЁН' : ''}';

/// Имя файла Word-копии: «Бланк_2026-000042.docx»; у заменённого и
/// дубликата — с пометкой впереди, как у PDF («ЗАМЕНЁН_ДУБЛИКАТ_Бланк_…»):
/// файл живёт отдельно от реестра, и по имени заменённая копия не должна
/// выглядеть действующей (ревью фазы 4а).
String labBlankDocxFileName(
  String number, {
  bool replaced = false,
  bool duplicate = false,
}) => <String>[
  if (replaced) 'ЗАМЕНЁН',
  if (duplicate) 'ДУБЛИКАТ',
  'Бланк_$number.docx',
].join('_');

/// Части пакета OOXML, которые пишет [buildLabBlankDocx], — в порядке
/// записи в архив.
const List<String> kLabBlankDocxParts = <String>[
  '[Content_Types].xml',
  '_rels/.rels',
  'docProps/core.xml',
  'word/document.xml',
  'word/_rels/document.xml.rels',
  'word/styles.xml',
  'word/header1.xml',
];

/// Word-копия выданного бланка по снимку [snapshot] записи о выдаче.
///
/// * [number] — номер выданного бланка (обязателен: копия бывает только у
///   бланка с номером — у предварительного её нет);
/// * [duplicate] — копия по записи о дубликате: пометка «Дубликат»;
/// * [replacesNumber] — выдача взамен: «Выдан взамен № …» (из записи
///   реестра, его сверяют правила);
/// * [replaced] — бланк заменён бланком исправленной редакции: «ЗАМЕНЁН»;
/// * [issuedDateLabel] — дата выдачи из реестра (серверное время);
/// * [madeDateLabel] — когда сформирована копия (по умолчанию — сегодня
///   по Бишкеку).
Uint8List buildLabBlankDocx(
  Map<String, dynamic> snapshot, {
  required String number,
  bool duplicate = false,
  String? replacesNumber,
  LabBlankReplacement? replaced,
  String? issuedDateLabel,
  String? madeDateLabel,
}) {
  final n = number.trim();
  if (n.isEmpty) {
    throw ArgumentError.value(
      number,
      'number',
      'Word-копия — только у бланка с номером',
    );
  }
  final made = madeDateLabel ?? labDateLabel(DateTime.now());
  final content = labBlankContent(
    snapshot,
    mode: duplicate ? LabBlankMode.duplicate : LabBlankMode.issue,
    number: n,
    issuedDateLabel: issuedDateLabel,
    printedDateLabel: duplicate ? made : (issuedDateLabel ?? made),
    replacesNumber: replacesNumber,
    replaced: replaced,
  );
  return buildLabBlankDocxFromContent(content, madeDateLabel: made);
}

/// Word-копия по готовому содержанию бланка [c] (номерного).
Uint8List buildLabBlankDocxFromContent(
  LabBlankContent c, {
  required String madeDateLabel,
}) {
  final number = c.number;
  if (number == null) {
    throw ArgumentError('Word-копия — только у бланка с номером');
  }
  final note = labBlankDocxNote(number, replaced: c.replaced);
  final parts = <String, String>{
    '[Content_Types].xml': _contentTypes(),
    '_rels/.rels': _packageRels(),
    'docProps/core.xml': _core(
      title: 'Бланк № $number — редактируемая копия',
      creator: c.brand.title,
    ),
    'word/document.xml': _document(c, note: note, made: madeDateLabel),
    'word/_rels/document.xml.rels': _documentRels(),
    'word/styles.xml': _styles(),
    'word/header1.xml': _header(note, c),
  };
  final archive = Archive();
  for (final name in kLabBlankDocxParts) {
    final bytes = Uint8List.fromList(utf8.encode(parts[name]!));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }
  final zipped = ZipEncoder().encode(archive);
  if (zipped == null || zipped.isEmpty) {
    throw StateError('Не удалось собрать файл Word');
  }
  return Uint8List.fromList(zipped);
}

// ─────────────────────────── пакет OOXML ───────────────────────────────────

const String _nsW =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const String _nsR =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const String _nsPkgRels =
    'http://schemas.openxmlformats.org/package/2006/relationships';
const String _relOfficeDocument =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument';
const String _relCore =
    'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties';
const String _relStyles =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles';
const String _relHeader =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/header';

/// Id связи колонтитула в `word/_rels/document.xml.rels`.
const String _headerRelId = 'rIdHeader1';

/// Цвета — те же, что у PDF (красный — критическое, серый — подписи).
const String _red = 'C0392B';
const String _sub = '5B6B68';
const String _headBg = 'EAF4F2';
const String _line = 'B8C6C3';

/// Ширины колонок таблицы (twip): «Показатель | Результат | Ед. изм. |
/// Норма», вместе — ширина набора A4 с полями документа.
const List<int> _cols = <int>[3700, 2500, 1400, 2300];

String _xml(XmlElement root) => XmlDocument(<XmlNode>[
  XmlDeclaration(<XmlAttribute>[
    XmlAttribute(XmlName('version'), '1.0'),
    XmlAttribute(XmlName('encoding'), 'UTF-8'),
    XmlAttribute(XmlName('standalone'), 'yes'),
  ]),
  root,
]).toXmlString();

XmlElement _el(
  String name, [
  Map<String, String> attrs = const <String, String>{},
  List<XmlNode> children = const <XmlNode>[],
]) => XmlElement(XmlName.fromString(name), <XmlAttribute>[
  for (final e in attrs.entries)
    XmlAttribute(XmlName.fromString(e.key), e.value),
], children);

String _contentTypes() => _xml(
  _el(
    'Types',
    const <String, String>{
      'xmlns': 'http://schemas.openxmlformats.org/package/2006/content-types',
    },
    <XmlNode>[
      _el('Default', const <String, String>{
        'Extension': 'rels',
        'ContentType':
            'application/vnd.openxmlformats-package.relationships+xml',
      }),
      _el('Default', const <String, String>{
        'Extension': 'xml',
        'ContentType': 'application/xml',
      }),
      _el('Override', const <String, String>{
        'PartName': '/word/document.xml',
        'ContentType':
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml',
      }),
      _el('Override', const <String, String>{
        'PartName': '/word/styles.xml',
        'ContentType':
            'application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml',
      }),
      _el('Override', const <String, String>{
        'PartName': '/word/header1.xml',
        'ContentType':
            'application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml',
      }),
      _el('Override', const <String, String>{
        'PartName': '/docProps/core.xml',
        'ContentType':
            'application/vnd.openxmlformats-package.core-properties+xml',
      }),
    ],
  ),
);

String _packageRels() => _xml(
  _el(
    'Relationships',
    const <String, String>{'xmlns': _nsPkgRels},
    <XmlNode>[
      _el('Relationship', const <String, String>{
        'Id': 'rId1',
        'Type': _relOfficeDocument,
        'Target': 'word/document.xml',
      }),
      _el('Relationship', const <String, String>{
        'Id': 'rId2',
        'Type': _relCore,
        'Target': 'docProps/core.xml',
      }),
    ],
  ),
);

String _documentRels() => _xml(
  _el(
    'Relationships',
    const <String, String>{'xmlns': _nsPkgRels},
    <XmlNode>[
      _el('Relationship', const <String, String>{
        'Id': 'rIdStyles',
        'Type': _relStyles,
        'Target': 'styles.xml',
      }),
      _el('Relationship', const <String, String>{
        'Id': _headerRelId,
        'Type': _relHeader,
        'Target': 'header1.xml',
      }),
    ],
  ),
);

String _core({required String title, required String creator}) => _xml(
  _el(
    'cp:coreProperties',
    const <String, String>{
      'xmlns:cp':
          'http://schemas.openxmlformats.org/package/2006/metadata/core-properties',
      'xmlns:dc': 'http://purl.org/dc/elements/1.1/',
    },
    <XmlNode>[
      _el('dc:title', const <String, String>{}, <XmlNode>[
        XmlText(_clean(title)),
      ]),
      _el('dc:creator', const <String, String>{}, <XmlNode>[
        XmlText(_clean(creator)),
      ]),
      _el('dc:language', const <String, String>{}, <XmlNode>[XmlText('ru-RU')]),
    ],
  ),
);

/// Стили: шрифт с кириллицей (Arial есть у Word и у LibreOffice),
/// язык — русский (проверка орфографии и переносы по-русски).
String _styles() => _xml(
  _el(
    'w:styles',
    const <String, String>{'xmlns:w': _nsW},
    <XmlNode>[
      _el('w:docDefaults', const <String, String>{}, <XmlNode>[
        _el('w:rPrDefault', const <String, String>{}, <XmlNode>[
          _el('w:rPr', const <String, String>{}, <XmlNode>[
            _el('w:rFonts', const <String, String>{
              'w:ascii': 'Arial',
              'w:hAnsi': 'Arial',
              'w:eastAsia': 'Arial',
              'w:cs': 'Arial',
            }),
            _el('w:sz', const <String, String>{'w:val': '20'}),
            _el('w:szCs', const <String, String>{'w:val': '20'}),
            _el('w:lang', const <String, String>{
              'w:val': 'ru-RU',
              'w:eastAsia': 'ru-RU',
            }),
          ]),
        ]),
        _el('w:pPrDefault', const <String, String>{}, <XmlNode>[
          _el('w:pPr', const <String, String>{}, <XmlNode>[
            _el('w:spacing', const <String, String>{
              'w:after': '60',
              'w:line': '240',
              'w:lineRule': 'auto',
            }),
          ]),
        ]),
      ]),
      _el(
        'w:style',
        const <String, String>{
          'w:type': 'paragraph',
          'w:default': '1',
          'w:styleId': 'Normal',
        },
        <XmlNode>[
          _el('w:name', const <String, String>{'w:val': 'Normal'}),
          _el('w:qFormat'),
        ],
      ),
      _el(
        'w:style',
        const <String, String>{
          'w:type': 'table',
          'w:default': '1',
          'w:styleId': 'TableNormal',
        },
        <XmlNode>[
          _el('w:name', const <String, String>{'w:val': 'Normal Table'}),
          _el('w:tblPr', const <String, String>{}, <XmlNode>[
            _el('w:tblCellMar', const <String, String>{}, <XmlNode>[
              _el('w:left', const <String, String>{
                'w:w': '80',
                'w:type': 'dxa',
              }),
              _el('w:right', const <String, String>{
                'w:w': '80',
                'w:type': 'dxa',
              }),
            ]),
          ]),
        ],
      ),
    ],
  ),
);

/// Колонтитул каждой страницы: пометка «редактируемая копия» и чей это
/// бланк (ФИО, исследование, вид, номер — та же строка, что у PDF на
/// второй и следующих страницах). Без второй строки лист, отделившийся от
/// первого, оставался с результатами без пациента и номера (найдено
/// проверкой интеграции фазы 4а: копия в два листа уже на образце).
///
/// И пометки, которые PDF печатает в подвале КАЖДОЙ страницы ([labBlankStatusLine]:
/// «Выдан взамен № …», «Дубликат», «ЗАМЕНЁН»), а у заменённого — ещё и
/// чем он заменён, красным (ревью фазы 4а). Раньше «ЗАМЕНЁН» было в копии
/// один раз, на первом листе: второй лист — таблица прежних значений под
/// колонтитулом «Выданным документом является PDF № …», а Word-копию для
/// того и делают, чтобы вставлять в другие документы.
String _header(String note, LabBlankContent c) {
  final status = labBlankStatusLine(c);
  return _xml(
    _el(
      'w:hdr',
      const <String, String>{'xmlns:w': _nsW},
      <XmlNode>[
        _p(<XmlElement>[
          _run(note, bold: true, color: _red, size: 16),
        ], align: 'center'),
        if (c.runningHeader.trim().isNotEmpty)
          _p(<XmlElement>[
            _run(c.runningHeader, color: _sub, size: 16),
          ], align: 'center'),
        if (status != null)
          _p(<XmlElement>[
            _run(
              status,
              bold: c.replaced,
              color: c.replaced ? _red : _sub,
              size: 16,
            ),
          ], align: 'center'),
        if (c.replacement != null)
          _p(<XmlElement>[
            _run(c.replacement!.blankLine, color: _red, size: 16),
          ], align: 'center'),
      ],
    ),
  );
}

/// Пометки бланка для каждой страницы — те же, что в подвале PDF, кроме
/// номера (он уже в строке пациента колонтитула): «Выдан взамен № …»,
/// «Дубликат», «ЗАМЕНЁН». `null` — пометок нет (обычная выдача).
String? labBlankStatusLine(LabBlankContent c) {
  final marks = <String>[
    ?c.replacesLine,
    if (c.duplicate) 'Дубликат',
    if (c.replaced) kLabBlankReplacedMark,
  ];
  return marks.isEmpty ? null : marks.join(' · ');
}

// ─────────────────────────── содержание ────────────────────────────────────

String _document(
  LabBlankContent c, {
  required String note,
  required String made,
}) {
  final body = <XmlNode>[
    // Пометка — ПЕРВОЙ строкой: копия, вставленная куда угодно, несёт её с
    // собой, даже если колонтитул потерялся.
    _p(<XmlElement>[_run(note, bold: true, color: _red)], align: 'center'),
    // Шапка клиники — строки из снимка на момент выдачи.
    for (final (i, line) in pdfBrandHeaderLines(c.brand).indexed)
      _p(<XmlElement>[
        _run(
          line,
          bold: i == 0,
          size: i == 0 ? 28 : 18,
          color: i == 0 ? null : _sub,
        ),
      ]),
    if (c.labNameLine != null)
      _p(<XmlElement>[_run(c.labNameLine!, size: 18, color: _sub)]),
    _p(
      <XmlElement>[_run(kLabBlankTitle, size: 20, color: _sub)],
      align: 'center',
      before: 160,
    ),
    _p(<XmlElement>[
      _run(c.analysisTitle, bold: true, size: 30),
    ], align: 'center'),
    _p(<XmlElement>[_run(c.studyLine, size: 22)], align: 'center'),
    if (c.replacesLine != null)
      _p(<XmlElement>[
        _run(c.replacesLine!, bold: true, size: 22),
      ], align: 'center'),
    // «Редакция N, причина: …» — там же, где на PDF (D2): из того же
    // снимка через labBlankContent, поэтому копия не может разойтись с
    // выданным бланком.
    if (c.revisionLine != null)
      _p(<XmlElement>[_run(c.revisionLine!, size: 20)], align: 'center'),
    if (c.replacement != null) ...<XmlNode>[
      _p(<XmlElement>[
        _run(kLabBlankReplacedMark, bold: true, color: _red, size: 24),
      ], align: 'center'),
      _p(<XmlElement>[
        _run(c.replacement!.blankLine, color: _red, size: 18),
      ], align: 'center'),
    ],
    if (c.duplicate) ...<XmlNode>[
      _p(<XmlElement>[
        _run(kLabBlankDuplicateMark, bold: true, color: _red, size: 24),
      ], align: 'center'),
      if (c.duplicateLine != null)
        _p(<XmlElement>[
          _run(c.duplicateLine!, color: _sub, size: 18),
        ], align: 'center'),
    ],
    // Пациент и исследование — «подпись: значение», как на бланке.
    for (final (i, r) in [...c.patientRows, ...c.studyRows].indexed)
      _p(<XmlElement>[
        _run('${r.$1} ', color: _sub, size: 18),
        _run(r.$2),
      ], before: i == 0 ? 160 : null),
    // Таблицы по разделам — в порядке бланка.
    for (final s in c.sections) ...<XmlNode>[
      if (s.name != null)
        _p(<XmlElement>[_run(s.name!, bold: true)], before: 160, keepNext: true)
      else
        _p(const <XmlElement>[], before: 80),
      _table(s),
    ],
    if (c.legend != null)
      _p(<XmlElement>[_run(c.legend!, size: 16, color: _sub)], before: 80),
    if (c.criticalNote != null)
      _p(<XmlElement>[
        _run(c.criticalNote!, bold: true, color: _red),
      ], before: 80),
    for (final n in c.notes)
      _p(<XmlElement>[_run(n, size: 18, color: _sub)], before: 60),
    if (c.labComment != null)
      _p(<XmlElement>[
        _run('Комментарий лаборатории: ', bold: true),
        _run(c.labComment!),
      ], before: 120),
    if (c.conclusion != null)
      _p(<XmlElement>[
        _run('Заключение: ', bold: true),
        _run(c.conclusion!),
      ], before: 80),
    // Подписанты — из РЕЗУЛЬТАТА (снимка), с линией для подписи.
    for (final (i, s) in c.signers.indexed)
      _p(<XmlElement>[
        _run('${s.label}: ', bold: true),
        _run(s.text, color: s.known ? null : _red),
        _run('    ____________________'),
      ], before: i == 0 ? 240 : 120),
    _p(<XmlElement>[_run('М.П.', color: _sub)], before: 120),
    _p(<XmlElement>[_run('Бланк № ${c.number}', bold: true)], before: 120),
    if (c.issuedLine != null)
      _p(<XmlElement>[_run(c.issuedLine!, size: 18, color: _sub)]),
    _p(<XmlElement>[
      _run('Word-копия сформирована: $made', size: 18, color: _sub),
    ]),
    if (c.licenseLine != null)
      _p(<XmlElement>[_run(c.licenseLine!, size: 16, color: _sub)]),
    // Пометка ещё раз — последней строкой: копию часто обрезают сверху.
    _p(<XmlElement>[
      _run(note, bold: true, color: _red, size: 16),
    ], before: 120),
    _sectPr(),
  ];
  return _xml(
    _el(
      'w:document',
      const <String, String>{'xmlns:w': _nsW, 'xmlns:r': _nsR},
      <XmlNode>[_el('w:body', const <String, String>{}, body)],
    ),
  );
}

XmlElement _sectPr() => _el('w:sectPr', const <String, String>{}, <XmlNode>[
  _el('w:headerReference', const <String, String>{
    'w:type': 'default',
    'r:id': _headerRelId,
  }),
  // A4.
  _el('w:pgSz', const <String, String>{'w:w': '11906', 'w:h': '16838'}),
  _el('w:pgMar', const <String, String>{
    'w:top': '1134',
    'w:right': '850',
    'w:bottom': '1134',
    'w:left': '1134',
    'w:header': '567',
    'w:footer': '567',
    'w:gutter': '0',
  }),
]);

/// Таблица раздела: шапка «Показатель | Результат | Ед. изм. | Норма»
/// повторяется на каждой странице (`w:tblHeader`), отклонение — жирным И
/// словами, критическое — ещё и красным.
XmlElement _table(LabBlankSection s) {
  final border = <String, String>{
    'w:val': 'single',
    'w:sz': '4',
    'w:space': '0',
    'w:color': _line,
  };
  XmlElement cell(int col, List<XmlNode> paragraphs, {bool head = false}) =>
      _el('w:tc', const <String, String>{}, <XmlNode>[
        _el('w:tcPr', const <String, String>{}, <XmlNode>[
          _el('w:tcW', <String, String>{
            'w:w': '${_cols[col]}',
            'w:type': 'dxa',
          }),
          if (head)
            _el('w:shd', const <String, String>{
              'w:val': 'clear',
              'w:color': 'auto',
              'w:fill': _headBg,
            }),
        ]),
        ...paragraphs,
      ]);
  return _el('w:tbl', const <String, String>{}, <XmlNode>[
    _el('w:tblPr', const <String, String>{}, <XmlNode>[
      _el('w:tblW', const <String, String>{'w:w': '5000', 'w:type': 'pct'}),
      _el('w:tblBorders', const <String, String>{}, <XmlNode>[
        for (final side in const [
          'w:top',
          'w:left',
          'w:bottom',
          'w:right',
          'w:insideH',
          'w:insideV',
        ])
          _el(side, border),
      ]),
      _el('w:tblLook', const <String, String>{'w:val': '04A0'}),
    ]),
    _el('w:tblGrid', const <String, String>{}, <XmlNode>[
      for (final w in _cols) _el('w:gridCol', <String, String>{'w:w': '$w'}),
    ]),
    _el('w:tr', const <String, String>{}, <XmlNode>[
      _el('w:trPr', const <String, String>{}, <XmlNode>[_el('w:tblHeader')]),
      for (final (i, h) in kLabBlankTableHeader.indexed)
        cell(i, <XmlNode>[
          _p(<XmlElement>[_run(h, bold: true, size: 18)]),
        ], head: true),
    ]),
    for (final r in s.rows)
      _el('w:tr', const <String, String>{}, <XmlNode>[
        _el('w:trPr', const <String, String>{}, <XmlNode>[_el('w:cantSplit')]),
        cell(0, <XmlNode>[
          _p(<XmlElement>[_run(r.name)]),
        ]),
        cell(1, <XmlNode>[
          _p(<XmlElement>[
            _run(
              r.flagWords == null ? r.result : '${r.result} (${r.flagWords})',
              bold: r.abnormal,
              color: r.critical ? _red : (r.notMeasured ? _sub : null),
            ),
          ]),
          if (r.note != null)
            _p(<XmlElement>[_run(r.note!, size: 14, color: _sub)]),
        ]),
        cell(2, <XmlNode>[
          _p(<XmlElement>[_run(r.unit, color: _sub)]),
        ]),
        cell(3, <XmlNode>[
          _p(<XmlElement>[_run(r.norm, color: _sub)]),
        ]),
      ]),
  ]);
}

/// Абзац из [runs]. [align] — `center` и т. п.; [before] — отступ сверху
/// (twip/20); [keepNext] — не отрывать от следующего (заголовок раздела от
/// своей таблицы).
XmlElement _p(
  List<XmlElement> runs, {
  String? align,
  int? before,
  bool keepNext = false,
}) {
  final pPr = <XmlNode>[
    if (keepNext) _el('w:keepNext'),
    if (before != null)
      _el('w:spacing', <String, String>{'w:before': '$before'}),
    if (align != null) _el('w:jc', <String, String>{'w:val': align}),
  ];
  return _el('w:p', const <String, String>{}, <XmlNode>[
    if (pPr.isNotEmpty) _el('w:pPr', const <String, String>{}, pPr),
    ...runs,
  ]);
}

/// Фрагмент текста. Переводы строки — `w:br` (комментарий лаборанта бывает
/// в несколько строк), пробелы по краям сохраняются (`xml:space`).
/// [size] — в половинах пункта (20 = 10 pt).
XmlElement _run(String text, {bool bold = false, String? color, int? size}) {
  final rPr = <XmlNode>[
    if (bold) _el('w:b'),
    if (color != null) _el('w:color', <String, String>{'w:val': color}),
    if (size != null) ...<XmlNode>[
      _el('w:sz', <String, String>{'w:val': '$size'}),
      _el('w:szCs', <String, String>{'w:val': '$size'}),
    ],
  ];
  final lines = _clean(text).split('\n');
  return _el('w:r', const <String, String>{}, <XmlNode>[
    if (rPr.isNotEmpty) _el('w:rPr', const <String, String>{}, rPr),
    for (final (i, line) in lines.indexed) ...<XmlNode>[
      if (i > 0) _el('w:br'),
      _el(
        'w:t',
        const <String, String>{'xml:space': 'preserve'},
        <XmlNode>[XmlText(line)],
      ),
    ],
  ]);
}

/// Текст без символов, запрещённых в XML 1.0 (управляющие, кроме перевода
/// строки): один такой знак в комментарии делал бы весь файл «повреждённым»
/// для Word. Табуляция — пробел, `\r\n` — перевод строки.
String _clean(String s) => s
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\t', ' ')
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]'), '');
