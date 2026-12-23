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
/// нет.
///
/// КАРТИНКИ — КАК НА PDF (решение владельца по аудиту, сверка 09.12.2026).
/// Раньше копия была только текстом: считалось, что без печати и подписи
/// её не примут за документ. Но копию вставляют в выписку и письмо от
/// имени клиники, и без логотипа, печати и факсимиле её приходилось
/// оформлять заново руками — переносить картинки из чего попало. Теперь
/// логотип стоит в колонтитуле, печать — на месте «М.П.», факсимиле — у
/// строки исполнителя и утвердившего, по тем же правилам, что на PDF:
/// картинки берутся при выгрузке (текущий бренд, факсимиле по uid
/// подписанта из снимка) и в снимок не попадают. Нет картинки или она не
/// читается — копия такая же, как раньше: «М.П.» и линия для подписи.
/// От выданного документа копию отличает не отсутствие печати, а пометка
/// «Редактируемая копия…» — она остаётся на каждой странице.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../../core/pdf/clinic_letterhead.dart';
import '../../../core/pdf/pdf_header.dart'
    show
        kLetterheadLogoSize,
        kLetterheadName,
        kLetterheadRule,
        kLetterheadRuleWidth,
        letterheadEmailLine,
        letterheadPhoneLine,
        pdfBrandHeaderLines,
        pdfLogoBytes;
import '../../../core/pdf/pdf_signature.dart' show printableImage;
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

/// Текстовые (XML) части пакета OOXML, которые пишет [buildLabBlankDocx], —
/// в порядке записи в архив. Картинки (`word/media/…`) и связи колонтитула
/// с логотипом ([kLabBlankDocxHeaderRels]) пишутся следом и только когда
/// картинки есть: здесь — то, что есть в КАЖДОЙ копии.
const List<String> kLabBlankDocxParts = <String>[
  '[Content_Types].xml',
  '_rels/.rels',
  'docProps/core.xml',
  'word/document.xml',
  'word/_rels/document.xml.rels',
  'word/styles.xml',
  'word/header1.xml',
];

/// Связи колонтитула — только у копии с логотипом (логотип — в колонтитуле,
/// а связи документа колонтитулу не видны: у него свои).
const String kLabBlankDocxHeaderRels = 'word/_rels/header1.xml.rels';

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
///   по Бишкеку);
/// * [logoPng], [stampPng] — логотип и печать клиники (base64, как в
///   `PdfBrand`), взятые при выгрузке — как у PDF, не из снимка;
/// * [performerFacsimile], [approverFacsimile] — факсимиле подписантов
///   (base64), найденные при выгрузке по uid из снимка.
Uint8List buildLabBlankDocx(
  Map<String, dynamic> snapshot, {
  required String number,
  bool duplicate = false,
  String? replacesNumber,
  LabBlankReplacement? replaced,
  String? issuedDateLabel,
  String? madeDateLabel,
  String? logoPng,
  String? stampPng,
  String? performerFacsimile,
  String? approverFacsimile,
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
    logoPng: logoPng,
    stampPng: stampPng,
  );
  return buildLabBlankDocxFromContent(
    content,
    madeDateLabel: made,
    performerFacsimile: performerFacsimile,
    approverFacsimile: approverFacsimile,
  );
}

/// Word-копия по готовому содержанию бланка [c] (номерного). Логотип и
/// печать — из `c.brand`, факсимиле — [performerFacsimile] и
/// [approverFacsimile] (base64); что не читается как PNG/JPEG — пропускается.
Uint8List buildLabBlankDocxFromContent(
  LabBlankContent c, {
  required String madeDateLabel,
  String? performerFacsimile,
  String? approverFacsimile,
}) {
  final number = c.number;
  if (number == null) {
    throw ArgumentError('Word-копия — только у бланка с номером');
  }
  final note = labBlankDocxNote(number, replaced: c.replaced);
  // Те же проверки, что у PDF: логотип — pdfLogoBytes, остальное —
  // printableImage (картинка, которую PDF смог бы нарисовать).
  // У клиники с фирменной шапкой логотип — её, а не из настроек.
  final logo = _DocxImage.of(
    'logo',
    pdfLogoBytes(c.brand.letterhead?.logoPng ?? c.brand.logoPng),
  );
  final stamp = _DocxImage.of('stamp', printableImage(c.brand.stampPng));
  final performer = _DocxImage.of(
    'facsimile_performer',
    printableImage(performerFacsimile),
  );
  final approver = _DocxImage.of(
    'facsimile_approver',
    printableImage(approverFacsimile),
  );
  final bodyImages = <_DocxImage>[?stamp, ?performer, ?approver];
  final images = <_DocxImage>[?logo, ...bodyImages];
  final parts = <String, String>{
    '[Content_Types].xml': _contentTypes(images),
    '_rels/.rels': _packageRels(),
    'docProps/core.xml': _core(
      title: 'Бланк № $number — редактируемая копия',
      creator: c.brand.title,
    ),
    'word/document.xml': _document(
      c,
      note: note,
      made: madeDateLabel,
      stamp: stamp,
      performer: performer,
      approver: approver,
    ),
    'word/_rels/document.xml.rels': _documentRels(bodyImages),
    'word/styles.xml': _styles(),
    'word/header1.xml': _header(note, c, logo: logo),
  };
  final archive = Archive();
  void addText(String name, String xml) {
    final bytes = Uint8List.fromList(utf8.encode(xml));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  for (final name in kLabBlankDocxParts) {
    addText(name, parts[name]!);
  }
  if (logo != null) addText(kLabBlankDocxHeaderRels, _imageRels([logo]));
  for (final img in images) {
    archive.addFile(ArchiveFile(img.part, img.bytes.length, img.bytes));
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

const String _relImage =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';
const String _nsWp =
    'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing';
const String _nsA = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const String _nsPic =
    'http://schemas.openxmlformats.org/drawingml/2006/picture';

/// Пространства имён рисунка — объявляются на корне части, только если в
/// ней есть картинка: копия без картинок остаётся байт в байт прежней.
const Map<String, String> _drawingNs = <String, String>{
  'xmlns:wp': _nsWp,
  'xmlns:a': _nsA,
  'xmlns:pic': _nsPic,
  'xmlns:r': _nsR,
};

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

String _contentTypes(List<_DocxImage> images) => _xml(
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
      // Типы картинок — только те, что в пакете есть.
      for (final k in LabDocxImageKind.values)
        if (images.any((i) => i.kind == k))
          _el('Default', <String, String>{
            'Extension': k.ext,
            'ContentType': k.contentType,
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

String _documentRels(List<_DocxImage> images) => _xml(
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
      for (final img in images) _imageRel(img),
    ],
  ),
);

/// Связи части с картинками [images] (колонтитул — логотип).
String _imageRels(List<_DocxImage> images) => _xml(
  _el(
    'Relationships',
    const <String, String>{'xmlns': _nsPkgRels},
    <XmlNode>[for (final img in images) _imageRel(img)],
  ),
);

XmlElement _imageRel(_DocxImage img) => _el('Relationship', <String, String>{
  'Id': img.relId,
  'Type': _relImage,
  // Цель — относительно папки части (word/), как у styles.xml.
  'Target': img.target,
});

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
///
/// Логотип клиники — первой строкой колонтитула, в рамке 56×56 pt, как в
/// шапке PDF (`pdfBrandHeader`). У клиники с фирменной шапкой вместо него
/// вся шапка ([_letterhead]): в колонтитуле она повторяется на каждой
/// странице, как на PDF.
String _header(String note, LabBlankContent c, {_DocxImage? logo}) {
  final status = labBlankStatusLine(c);
  final letterhead = c.brand.letterhead;
  return _xml(
    _el(
      'w:hdr',
      <String, String>{'xmlns:w': _nsW, if (logo != null) ..._drawingNs},
      <XmlNode>[
        if (letterhead != null)
          _letterhead(letterhead, letterheadPhoneLine(c.brand), logo)
        else if (logo != null)
          _p(<XmlElement>[
            _drawing(
              logo,
              // wp:docPr уникален во ВСЁМ документе, колонтитулы включая
              // (ECMA-376): тело нумерует рисунки с 1, логотипу — свой номер.
              id: kLabDocxLogoDocPrId,
              label: 'Логотип',
              maxWidthPt: 56,
              maxHeightPt: 56,
            ),
          ]),
        _p(
          <XmlElement>[_run(note, bold: true, color: _red, size: 16)],
          align: 'center',
          before: letterhead == null ? null : 80,
        ),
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

/// Фирменная шапка — та же, что на PDF (`pdfLabHeader`): слева логотип
/// 24 мм, справа название и реквизиты, под ними линия 0,6 мм. [phone] нет —
/// строка под него остаётся пустой.
XmlElement _letterhead(ClinicLetterhead l, String? phone, _DocxImage? logo) {
  String hex(int argb) =>
      (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  const small = '3F4A38';
  XmlElement line(
    String text, {
    int size = 17,
    bool bold = false,
    int? color,
  }) => _p(<XmlElement>[
    _run(
      text,
      size: size,
      bold: bold,
      color: color == null ? small : hex(color),
    ),
  ], after: 0);
  XmlElement cell(int width, List<XmlNode> children) =>
      _el('w:tc', const <String, String>{}, <XmlNode>[
        _el('w:tcPr', const <String, String>{}, <XmlNode>[
          _el('w:tcW', <String, String>{'w:w': '$width', 'w:type': 'dxa'}),
          _el('w:vAlign', const <String, String>{'w:val': 'center'}),
        ]),
        ...children,
      ]);
  const widths = <int>[1600, 8300];
  return _el('w:tbl', const <String, String>{}, <XmlNode>[
    _el('w:tblPr', const <String, String>{}, <XmlNode>[
      _el('w:tblW', <String, String>{
        'w:w': '${widths[0] + widths[1]}',
        'w:type': 'dxa',
      }),
      _el('w:tblBorders', const <String, String>{}, <XmlNode>[
        _el('w:bottom', <String, String>{
          'w:val': 'single',
          // Толщина — в восьмых долях пункта.
          'w:sz': '${(kLetterheadRuleWidth * 8).round()}',
          'w:space': '0',
          'w:color': hex(kLetterheadRule),
        }),
      ]),
      _el('w:tblLayout', const <String, String>{'w:type': 'fixed'}),
    ]),
    _el('w:tblGrid', const <String, String>{}, <XmlNode>[
      for (final w in widths) _el('w:gridCol', <String, String>{'w:w': '$w'}),
    ]),
    _el('w:tr', const <String, String>{}, <XmlNode>[
      cell(widths[0], <XmlNode>[
        _p(<XmlElement>[
          if (logo != null)
            _drawing(
              logo,
              id: kLabDocxLogoDocPrId,
              label: 'Логотип',
              maxWidthPt: kLetterheadLogoSize,
              maxHeightPt: kLetterheadLogoSize,
            ),
        ], after: 60),
      ]),
      cell(widths[1], <XmlNode>[
        line(l.legalForm),
        line(l.name, size: 44, bold: true, color: kLetterheadName),
        // Неразрывный пробел: иначе номер дома переносится один на строку.
        line(l.address.replaceFirst(', 1', ',\u00A01', l.address.length - 3)),
        line(letterheadEmailLine(l)),
        line(phone ?? ''),
      ]),
    ]),
  ]);
}

/// Номер `wp:docPr` логотипа в колонтитуле — вне ряда номеров тела (1…).
const int kLabDocxLogoDocPrId = 1000;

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
  _DocxImage? stamp,
  _DocxImage? performer,
  _DocxImage? approver,
}) {
  // wp:docPr id — уникален в части: при повторе Word считает файл
  // повреждённым. Одно факсимиле может стоять у нескольких строк.
  var drawingId = 0;
  XmlElement draw(
    _DocxImage img,
    String label, {
    required double maxWidthPt,
    required double maxHeightPt,
  }) => _drawing(
    img,
    id: ++drawingId,
    label: label,
    maxWidthPt: maxWidthPt,
    maxHeightPt: maxHeightPt,
  );
  final drawings = stamp != null || performer != null || approver != null;
  final body = <XmlNode>[
    // Пометка — ПЕРВОЙ строкой: копия, вставленная куда угодно, несёт её с
    // собой, даже если колонтитул потерялся.
    _p(<XmlElement>[_run(note, bold: true, color: _red)], align: 'center'),
    // Шапка клиники — строки из снимка на момент выдачи. Фирменная шапка
    // стоит в колонтитуле ([_header]) — второй раз её не печатаем.
    if (c.brand.letterhead == null)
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
    // Подписанты — из РЕЗУЛЬТАТА (снимка), с линией для подписи; у
    // исполнителя и утвердившего с найденным факсимиле — факсимиле вместо
    // линии, высотой 30 pt, как на PDF.
    for (final (i, s) in c.signers.indexed)
      _p(<XmlElement>[
        _run('${s.label}: ', bold: true),
        _run(s.text, color: s.known ? null : _red),
        if (_facsimileFor(s, performer, approver) case final img?) ...[
          _run('    '),
          draw(img, 'Факсимиле', maxWidthPt: 220, maxHeightPt: 30),
        ] else
          _run('    ____________________'),
      ], before: i == 0 ? 240 : 120),
    // Печать клиники — на месте «М.П.» (рамка 80×62 pt, как на PDF), под
    // ней мелкая «М.П.», как у PDF; печати нет — «М.П.» для печати от руки.
    if (stamp != null) ...<XmlNode>[
      _p(<XmlElement>[
        draw(stamp, 'Печать', maxWidthPt: 80, maxHeightPt: 62),
      ], before: 120),
      _p(<XmlElement>[_run('М.П.', color: _sub, size: 16)]),
    ] else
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
      <String, String>{
        'xmlns:w': _nsW,
        'xmlns:r': _nsR,
        if (drawings) ..._drawingNs,
      },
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

/// Абзац из [runs]. [align] — `center` и т. п.; [before], [after] — отступы
/// сверху и снизу (twip/20); [keepNext] — не отрывать от следующего (заголовок раздела от
/// своей таблицы).
XmlElement _p(
  List<XmlElement> runs, {
  String? align,
  int? before,
  int? after,
  bool keepNext = false,
}) {
  final pPr = <XmlNode>[
    if (keepNext) _el('w:keepNext'),
    if (before != null || after != null)
      _el('w:spacing', <String, String>{
        if (before != null) 'w:before': '$before',
        if (after != null) 'w:after': '$after',
      }),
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

// ─────────────────────────── картинки ──────────────────────────────────────

/// Формат картинки Word-копии: только PNG и JPEG — их открывают и Word, и
/// LibreOffice, и только их принимает шапка PDF (`pdfLogoBytes`).
enum LabDocxImageKind {
  png('png', 'image/png'),
  jpeg('jpeg', 'image/jpeg');

  const LabDocxImageKind(this.ext, this.contentType);

  /// Расширение файла в `word/media/` и `Default` в `[Content_Types].xml`.
  final String ext;
  final String contentType;
}

/// Формат по подписи в первых байтах; не PNG и не JPEG — `null`.
LabDocxImageKind? labDocxImageKind(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return LabDocxImageKind.png;
  }
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    return LabDocxImageKind.jpeg;
  }
  return null;
}

/// Размер картинки в пикселях (ширина, высота) — из заголовка, без
/// расшифровки: PNG — блок IHDR (байты 16–23), JPEG — маркер SOFn. Не
/// нашёлся — `null`: такая картинка в копию не ставится (без размера не
/// сохранить пропорции, а растянутая печать хуже, чем «М.П.»).
(int, int)? labDocxImagePixelSize(Uint8List bytes) {
  switch (labDocxImageKind(bytes)) {
    case LabDocxImageKind.png:
      if (bytes.length < 24) return null;
      // IHDR — первый блок: длина (4), тип (4), ширина (4), высота (4).
      if (String.fromCharCodes(bytes.sublist(12, 16)) != 'IHDR') return null;
      final w = _be32(bytes, 16);
      final h = _be32(bytes, 20);
      return w > 0 && h > 0 ? (w, h) : null;
    case LabDocxImageKind.jpeg:
      var i = 2;
      while (i + 4 <= bytes.length) {
        if (bytes[i] != 0xFF) return null;
        final marker = bytes[i + 1];
        // Заполнитель 0xFF и маркеры без длины (TEM, RSTn).
        if (marker == 0xFF) {
          i++;
          continue;
        }
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          i += 2;
          continue;
        }
        // Конец файла или начало данных — а размера так и не было.
        if (marker == 0xD9 || marker == 0xDA) return null;
        final len = (bytes[i + 2] << 8) | bytes[i + 3];
        if (len < 2) return null;
        // SOF0–SOF15, кроме DHT (C4), JPG (C8) и DAC (CC).
        final sof =
            marker >= 0xC0 &&
            marker <= 0xCF &&
            marker != 0xC4 &&
            marker != 0xC8 &&
            marker != 0xCC;
        if (sof) {
          if (i + 9 > bytes.length) return null;
          final h = (bytes[i + 5] << 8) | bytes[i + 6];
          final w = (bytes[i + 7] << 8) | bytes[i + 8];
          return w > 0 && h > 0 ? (w, h) : null;
        }
        i += 2 + len;
      }
      return null;
    case null:
      return null;
  }
}

/// Поворот JPEG по EXIF (тег Orientation, 1–8); нет тега, не JPEG или
/// не читается — 1 («как есть»).
///
/// ЗАЧЕМ (ревью сверки 09.12.2026). PDF (пакет `pdf`) поворачивает JPEG
/// по EXIF сам, а Word по связи с картинкой — нет: факсимиле, снятое
/// телефоном боком (Orientation 6/8), в копии легло бы на бок и с
/// перепутанными сторонами. Поворот задаётся в `a:xfrm` ([_drawing]).
int labDocxJpegOrientation(Uint8List b) {
  if (labDocxImageKind(b) != LabDocxImageKind.jpeg) return 1;
  var i = 2;
  while (i + 4 <= b.length) {
    if (b[i] != 0xFF) return 1;
    final marker = b[i + 1];
    if (marker == 0xD9 || marker == 0xDA) return 1;
    final len = (b[i + 2] << 8) | b[i + 3];
    if (len < 2 || i + 2 + len > b.length) return 1;
    // APP1 «Exif\0\0» + TIFF.
    if (marker == 0xE1 &&
        len >= 16 &&
        String.fromCharCodes(b.sublist(i + 4, i + 8)) == 'Exif') {
      final t = i + 10; // начало TIFF
      final little = b[t] == 0x49 && b[t + 1] == 0x49;
      int u16(int o) =>
          little ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
      int u32(int o) => little
          ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
          : _be32(b, o);
      final end = i + 2 + len;
      final ifd = t + u32(t + 4);
      if (ifd + 2 > end) return 1;
      final n = u16(ifd);
      for (var k = 0; k < n; k++) {
        final e = ifd + 2 + k * 12;
        if (e + 12 > end) return 1;
        if (u16(e) == 0x0112) {
          final v = u16(e + 8);
          return v >= 1 && v <= 8 ? v : 1;
        }
      }
      return 1;
    }
    i += 2 + len;
  }
  return 1;
}

int _be32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

/// EMU в одном пункте (единица размеров DrawingML).
const int kDocxEmuPerPt = 12700;

/// Размер рисунка в EMU: картинка [wPx]×[hPx] вписана в рамку
/// [maxWidthPt]×[maxHeightPt] с сохранением пропорций — как `BoxFit.contain`
/// и `pw.Image(height: …)` у PDF (и уменьшает, и увеличивает).
(int, int) labDocxFitEmu(
  int wPx,
  int hPx, {
  required double maxWidthPt,
  required double maxHeightPt,
}) {
  final sw = maxWidthPt / wPx;
  final sh = maxHeightPt / hPx;
  final k = sw < sh ? sw : sh;
  int emu(double pt) {
    final v = (pt * kDocxEmuPerPt).round();
    return v < 1 ? 1 : v;
  }

  return (emu(wPx * k), emu(hPx * k));
}

/// Картинка пакета: `word/media/<name>.<ext>` и связь `rId_<name>`.
class _DocxImage {
  const _DocxImage._(
    this.name,
    this.bytes,
    this.kind,
    this.wPx,
    this.hPx,
    this.orientation,
  );

  /// `null` — картинки нет, она не PNG/JPEG или размер не прочитан: копия
  /// идёт без неё (как PDF без нечитаемой картинки).
  static _DocxImage? of(String name, Uint8List? bytes) {
    if (bytes == null) return null;
    final kind = labDocxImageKind(bytes);
    final size = labDocxImagePixelSize(bytes);
    if (kind == null || size == null) return null;
    return _DocxImage._(
      name,
      bytes,
      kind,
      size.$1,
      size.$2,
      labDocxJpegOrientation(bytes),
    );
  }

  final String name;
  final Uint8List bytes;
  final LabDocxImageKind kind;
  final int wPx;
  final int hPx;

  /// EXIF Orientation (1 — как есть).
  final int orientation;

  /// Стороны меняются местами (поворот на 90°/270°: Orientation 5–8).
  bool get quarterTurn => orientation >= 5;

  String get target => 'media/$name.${kind.ext}';
  String get part => 'word/$target';
  String get relId => 'rId_$name';
}

/// Атрибуты `a:xfrm` для EXIF Orientation [o]: поворот (`rot`, в 1/60000
/// градуса по часовой) и отражение (`flipH`/`flipV`).
Map<String, String> labDocxOrientationXfrm(int o) => switch (o) {
  2 => const <String, String>{'flipH': '1'},
  3 => const <String, String>{'rot': '10800000'},
  4 => const <String, String>{'flipV': '1'},
  5 => const <String, String>{'rot': '5400000', 'flipH': '1'},
  6 => const <String, String>{'rot': '5400000'},
  7 => const <String, String>{'rot': '16200000', 'flipH': '1'},
  8 => const <String, String>{'rot': '16200000'},
  _ => const <String, String>{},
};

/// Факсимиле строки подписанта [s] — только исполнителю и утвердившему,
/// как на PDF (у прочих подписантов — линия).
_DocxImage? _facsimileFor(
  LabBlankSignerLine s,
  _DocxImage? performer,
  _DocxImage? approver,
) => switch (s.role) {
  'performer' => performer,
  'approver' => approver,
  _ => null,
};

/// Фрагмент с картинкой [img] в строке (`wp:inline`), вписанной в рамку
/// [maxWidthPt]×[maxHeightPt]. [id] — `wp:docPr`, уникальный в части.
XmlElement _drawing(
  _DocxImage img, {
  required int id,
  required String label,
  required double maxWidthPt,
  required double maxHeightPt,
}) {
  // Рамку занимает картинка ПОСЛЕ поворота: при повороте на четверть
  // оборота стороны меняются местами.
  final (dw, dh) = labDocxFitEmu(
    img.quarterTurn ? img.hPx : img.wPx,
    img.quarterTurn ? img.wPx : img.hPx,
    maxWidthPt: maxWidthPt,
    maxHeightPt: maxHeightPt,
  );
  // Сама фигура — неповёрнутая (cx × cy); поворот — атрибутом xfrm.
  final (cx, cy) = img.quarterTurn ? (dh, dw) : (dw, dh);
  final ext = <String, String>{'cx': '$cx', 'cy': '$cy'};
  final xfrm = labDocxOrientationXfrm(img.orientation);
  // Строка резервирует место по рамке ПОСЛЕ поворота: effectExtent
  // добавляет к неповёрнутой фигуре недостающее с каждой стороны.
  final padX = img.quarterTurn && dw > cx ? (dw - cx) ~/ 2 : 0;
  final padY = img.quarterTurn && dh > cy ? (dh - cy) ~/ 2 : 0;
  return _el('w:r', const <String, String>{}, <XmlNode>[
    _el('w:drawing', const <String, String>{}, <XmlNode>[
      _el(
        'wp:inline',
        const <String, String>{
          'distT': '0',
          'distB': '0',
          'distL': '0',
          'distR': '0',
        },
        <XmlNode>[
          _el('wp:extent', ext),
          _el('wp:effectExtent', <String, String>{
            'l': '$padX',
            't': '$padY',
            'r': '$padX',
            'b': '$padY',
          }),
          _el('wp:docPr', <String, String>{'id': '$id', 'name': label}),
          _el('wp:cNvGraphicFramePr', const <String, String>{}, <XmlNode>[
            _el('a:graphicFrameLocks', const <String, String>{
              'noChangeAspect': '1',
            }),
          ]),
          _el('a:graphic', const <String, String>{}, <XmlNode>[
            _el(
              'a:graphicData',
              const <String, String>{'uri': _nsPic},
              <XmlNode>[
                _el('pic:pic', const <String, String>{}, <XmlNode>[
                  _el('pic:nvPicPr', const <String, String>{}, <XmlNode>[
                    _el('pic:cNvPr', <String, String>{
                      'id': '0',
                      'name': '${img.name}.${img.kind.ext}',
                    }),
                    _el('pic:cNvPicPr'),
                  ]),
                  _el('pic:blipFill', const <String, String>{}, <XmlNode>[
                    _el('a:blip', <String, String>{'r:embed': img.relId}),
                    _el('a:stretch', const <String, String>{}, <XmlNode>[
                      _el('a:fillRect'),
                    ]),
                  ]),
                  _el('pic:spPr', const <String, String>{}, <XmlNode>[
                    _el('a:xfrm', xfrm, <XmlNode>[
                      _el('a:off', const <String, String>{'x': '0', 'y': '0'}),
                      _el('a:ext', ext),
                    ]),
                    _el(
                      'a:prstGeom',
                      const <String, String>{'prst': 'rect'},
                      <XmlNode>[_el('a:avLst')],
                    ),
                  ]),
                ]),
              ],
            ),
          ]),
        ],
      ),
    ]),
  ]);
}
