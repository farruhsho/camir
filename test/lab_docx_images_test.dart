// Word-копия лабораторного бланка с картинками (решение владельца по
// аудиту, сверка 09.12.2026): логотип клиники в колонтитуле, печать на
// месте «М.П.», факсимиле исполнителя и утвердившего у их строк — как на
// PDF. Картинки берутся при выгрузке (в снимок не попадают); нет картинки
// или она не читается — копия прежняя, текстом.
//
// Как проверено: байты .docx распаковываются (archive), части разбираются
// как XML (xml); проверяются файлы word/media/…, их типы в
// [Content_Types].xml, связи документа и колонтитула (цель есть в пакете),
// r:embed каждого рисунка — на существующую связь, уникальные wp:docPr.
// Картинки — настоящие PNG/JPEG, собранные здесь же байтами (их принимает
// printableImage — та же проверка, что у PDF).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'lab3_docs_fixtures.dart';

const String _w =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const String _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const String _wp =
    'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing';
const String _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';

/// Блок PNG: длина, тип, данные, CRC (по типу и данным).
List<int> _chunk(String type, List<int> data) {
  final body = <int>[...ascii.encode(type), ...data];
  List<int> u32(int v) => <int>[
    (v >> 24) & 0xFF,
    (v >> 16) & 0xFF,
    (v >> 8) & 0xFF,
    v & 0xFF,
  ];
  return <int>[...u32(data.length), ...body, ...u32(getCrc32(body))];
}

/// Настоящий PNG [w]×[h] RGBA (сплошной цвет).
Uint8List _png(int w, int h) {
  final raw = <int>[
    for (var y = 0; y < h; y++) ...<int>[
      0, // фильтр строки «нет»
      for (var x = 0; x < w; x++) ...<int>[0x1F, 0x4E, 0x79, 0xFF],
    ],
  ];
  final ihdr = <int>[
    (w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF, //
    (h >> 24) & 0xFF, (h >> 16) & 0xFF, (h >> 8) & 0xFF, h & 0xFF, //
    8, 6, 0, 0, 0, // 8 бит, RGBA, сжатие/фильтр/чересстрочность
  ];
  return Uint8List.fromList(<int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ..._chunk('IHDR', ihdr),
    ..._chunk('IDAT', const ZLibEncoder().encode(raw)),
    ..._chunk('IEND', const <int>[]),
  ]);
}

/// Минимальный JPEG [w]×[h]: SOI, APP0 (JFIF), SOF0, SOS, EOI — PDF берёт
/// из JPEG только заголовок, этого достаточно и для printableImage.
Uint8List _jpeg(int w, int h) => Uint8List.fromList(<int>[
  0xFF, 0xD8, // SOI
  0xFF, 0xE0, 0x00, 0x10, ...ascii.encode('JFIF'), 0x00, //
  0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // APP0
  0xFF, 0xC0, 0x00, 0x11, 0x08, // SOF0, длина 17, 8 бит
  (h >> 8) & 0xFF, h & 0xFF, (w >> 8) & 0xFF, w & 0xFF, //
  0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01, //
  // SOS и байт данных: разбор EXIF у pdf идёт по маркерам до данных.
  0xFF, 0xDA, 0x00, 0x0C, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, //
  0x00, 0x3F, 0x00, //
  0x00, //
  0xFF, 0xD9, // EOI
]);

String _b64(Uint8List b) => base64Encode(b);

Map<String, dynamic> _snapshot() => labBlankSnapshot(
  record: approvedRecord(),
  template: urineVersion().type,
  patient: LabBlankPatient.fromPatient(cardIvanov()),
  brand: kIbnBrand,
  shortCode: 'IBS',
  studyNumber: 'IBS-26-000123',
);

Uint8List _docx({
  String? logo,
  String? stamp,
  String? performer,
  String? approver,
}) => buildLabBlankDocx(
  _snapshot(),
  number: '2026-000042',
  issuedDateLabel: '04.12.2026',
  madeDateLabel: '10.12.2026',
  logoPng: logo,
  stampPng: stamp,
  performerFacsimile: performer,
  approverFacsimile: approver,
);

Archive _unzip(Uint8List bytes) => ZipDecoder().decodeBytes(bytes);

String _part(Archive a, String name) {
  final f = a.findFile(name);
  if (f == null) throw StateError('в пакете нет $name');
  return utf8.decode(f.content as List<int>);
}

XmlDocument _xml(Archive a, String name) => XmlDocument.parse(_part(a, name));

/// Связи части: Id → (тип, цель).
Map<String, (String, String)> _rels(Archive a, String name) => {
  for (final r in _xml(a, name).findAllElements('Relationship'))
    r.getAttribute('Id')!: (r.getAttribute('Type')!, r.getAttribute('Target')!),
};

/// r:embed всех рисунков части.
List<String> _embeds(XmlDocument d) => <String>[
  for (final b in d.findAllElements('blip', namespace: _a))
    b.getAttribute('embed', namespace: _r)!,
];

/// Абзацы тела вне таблиц — текстом.
List<String> _bodyParagraphs(XmlDocument d) => <String>[
  for (final p in d.findAllElements('body', namespace: _w).single.childElements)
    if (p.name.local == 'p')
      p.findAllElements('t', namespace: _w).map((t) => t.innerText).join(),
];

/// Абзац тела, чей текст начинается с [prefix].
XmlElement _paragraphStarting(XmlDocument d, String prefix) => d
    .findAllElements('body', namespace: _w)
    .single
    .childElements
    .firstWhere(
      (p) =>
          p.name.local == 'p' &&
          p
              .findAllElements('t', namespace: _w)
              .map((t) => t.innerText)
              .join()
              .startsWith(prefix),
    );

void main() {
  final png = _png(4, 2); // 2:1
  final jpeg = _jpeg(300, 100); // 3:1

  group('Размер картинки и вписывание', () {
    test('PNG — ширина и высота из IHDR', () {
      expect(labDocxImageKind(png), LabDocxImageKind.png);
      expect(labDocxImagePixelSize(png), (4, 2));
      expect(labDocxImagePixelSize(_png(1, 300)), (1, 300));
    });

    test('JPEG — ширина и высота из SOF0 (после APP0)', () {
      expect(labDocxImageKind(jpeg), LabDocxImageKind.jpeg);
      expect(labDocxImagePixelSize(jpeg), (300, 100));
    });

    test('JPEG без SOF и не картинка — размера нет', () {
      expect(
        labDocxImagePixelSize(
          Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]),
        ),
        isNull,
      );
      expect(
        labDocxImageKind(Uint8List.fromList(utf8.encode('GIF89a..'))),
        isNull,
      );
      expect(labDocxImagePixelSize(Uint8List.fromList(<int>[1, 2, 3])), isNull);
    });

    test('вписывание сохраняет пропорции и не выходит за рамку', () {
      // 2:1 в 56×56 pt — по ширине: 56×28 pt.
      expect(labDocxFitEmu(4, 2, maxWidthPt: 56, maxHeightPt: 56), (
        56 * kDocxEmuPerPt,
        28 * kDocxEmuPerPt,
      ));
      // Подпись 3:1 высотой 30 pt — 90×30 pt (рамка по ширине шире).
      expect(labDocxFitEmu(300, 100, maxWidthPt: 220, maxHeightPt: 30), (
        90 * kDocxEmuPerPt,
        30 * kDocxEmuPerPt,
      ));
      // Очень широкая подпись упирается в ширину рамки.
      final (cx, cy) = labDocxFitEmu(
        1100,
        50,
        maxWidthPt: 220,
        maxHeightPt: 30,
      );
      expect(cx, 220 * kDocxEmuPerPt);
      expect(cy, 10 * kDocxEmuPerPt);
    });
  });

  group('С логотипом, печатью и факсимиле', () {
    final a = _unzip(
      _docx(
        logo: _b64(png),
        stamp: _b64(jpeg),
        performer: _b64(png),
        approver: _b64(jpeg),
      ),
    );

    test('картинки — файлами word/media, байт в байт', () {
      expect(a.findFile('word/media/logo.png')!.content, png);
      expect(a.findFile('word/media/stamp.jpeg')!.content, jpeg);
      expect(a.findFile('word/media/facsimile_performer.png')!.content, png);
      expect(a.findFile('word/media/facsimile_approver.jpeg')!.content, jpeg);
    });

    test('все XML-части разбираются, в том числе связи колонтитула', () {
      for (final name in <String>[
        ...kLabBlankDocxParts,
        kLabBlankDocxHeaderRels,
      ]) {
        expect(() => _xml(a, name), returnsNormally, reason: name);
      }
    });

    test('[Content_Types].xml: png и jpeg', () {
      final defaults = <String, String>{
        for (final e in _xml(
          a,
          '[Content_Types].xml',
        ).findAllElements('Default'))
          e.getAttribute('Extension')!: e.getAttribute('ContentType')!,
      };
      expect(defaults['png'], 'image/png');
      expect(defaults['jpeg'], 'image/jpeg');
    });

    test('связи документа и колонтитула: цели есть, r:embed — на связь', () {
      final docRels = _rels(a, 'word/_rels/document.xml.rels');
      final hdrRels = _rels(a, kLabBlankDocxHeaderRels);
      for (final rel in <(String, String)>[
        ...docRels.values,
        ...hdrRels.values,
      ]) {
        expect(a.findFile('word/${rel.$2}'), isNotNull, reason: rel.$2);
      }
      final doc = _xml(a, 'word/document.xml');
      final hdr = _xml(a, 'word/header1.xml');
      final docEmbeds = _embeds(doc);
      final hdrEmbeds = _embeds(hdr);
      expect(docEmbeds, isNotEmpty);
      expect(hdrEmbeds, hasLength(1));
      for (final id in docEmbeds) {
        expect(docRels[id]?.$1, endsWith('/image'), reason: id);
      }
      expect(hdrRels[hdrEmbeds.single]?.$2, 'media/logo.png');
      // Логотип — только в колонтитуле, печать и подписи — в теле.
      expect(docEmbeds.map((id) => docRels[id]!.$2).toSet(), <String>{
        'media/stamp.jpeg',
        'media/facsimile_performer.png',
        'media/facsimile_approver.jpeg',
      });
    });

    test('wp:docPr уникальны в документе; размеры — по пропорциям', () {
      final doc = _xml(a, 'word/document.xml');
      final hdr = _xml(a, 'word/header1.xml');
      // Уникальность — во ВСЁМ документе, колонтитулы включая (ECMA-376).
      final ids = <String>[
        for (final x in [doc, hdr])
          for (final e in x.findAllElements('docPr', namespace: _wp))
            e.getAttribute('id')!,
      ];
      expect(ids.toSet(), hasLength(ids.length));
      final logoExtent = hdr.findAllElements('extent', namespace: _wp).single;
      expect(logoExtent.getAttribute('cx'), '${56 * kDocxEmuPerPt}');
      expect(logoExtent.getAttribute('cy'), '${28 * kDocxEmuPerPt}');
    });

    test('печать — вместо «М.П.» для руки, факсимиле — вместо линии', () {
      final doc = _xml(a, 'word/document.xml');
      final paragraphs = _bodyParagraphs(doc);
      // Подпись «М.П.» под печатью остаётся (как на PDF), но не «место
      // для печати»: в абзаце перед ней — рисунок печати.
      final mp = paragraphs.indexOf('М.П.');
      expect(mp, greaterThan(0));
      final body = doc
          .findAllElements('body', namespace: _w)
          .single
          .childElements
          .where((e) => e.name.local == 'p')
          .toList();
      expect(
        body[mp - 1].findAllElements('drawing', namespace: _w),
        hasLength(1),
      );
      final performer = _paragraphStarting(doc, 'Исполнитель');
      expect(performer.findAllElements('drawing', namespace: _w), hasLength(1));
      expect(performer.innerText, isNot(contains('_____')));
      final approver = _paragraphStarting(doc, 'Утвердил');
      expect(approver.findAllElements('drawing', namespace: _w), hasLength(1));
    });

    test('пометка «Редактируемая копия» остаётся', () {
      expect(
        _bodyParagraphs(_xml(a, 'word/document.xml')).first,
        labBlankDocxNote('2026-000042'),
      );
    });
  });

  group('Без картинок — копия прежняя', () {
    final plain = _docx();
    final a = _unzip(plain);

    test('ни media, ни связей колонтитула; «М.П.» и линии на месте', () {
      expect(<String>[
        for (final f in a.files) f.name,
      ], unorderedEquals(kLabBlankDocxParts));
      final doc = _xml(a, 'word/document.xml');
      expect(doc.findAllElements('drawing', namespace: _w), isEmpty);
      expect(_bodyParagraphs(doc), contains('М.П.'));
      expect(
        _paragraphStarting(doc, 'Исполнитель').innerText,
        contains('____________________'),
      );
      // Пространства имён рисунка не объявлены — XML как раньше.
      expect(_part(a, 'word/document.xml'), isNot(contains('xmlns:wp')));
      expect(_part(a, 'word/header1.xml'), isNot(contains('xmlns:wp')));
      expect(_part(a, '[Content_Types].xml'), isNot(contains('image/')));
    });

    test('логотип и печать из бренда снимка не берутся (их там нет)', () {
      // kIbnBrand несёт logoPng/stampPng, но снимок картинок не хранит:
      // без параметров копия без картинок.
      expect(a.files.where((f) => f.name.startsWith('word/media/')), isEmpty);
    });
  });

  group('Нечитаемые картинки пропускаются', () {
    test('не base64, не картинка, GIF и обрезанный PNG — как без картинок', () {
      final gif = Uint8List.fromList(<int>[
        ...ascii.encode('GIF89a'),
        1, 0, 1, 0, 0, 0, 0, //
      ]);
      final cut = Uint8List.fromList(png.sublist(0, 30));
      final a = _unzip(
        _docx(
          logo: 'not-a-real-logo',
          stamp: _b64(gif),
          performer: _b64(cut),
          approver: base64Encode(utf8.encode('просто текст')),
        ),
      );
      expect(<String>[
        for (final f in a.files) f.name,
      ], unorderedEquals(kLabBlankDocxParts));
      final doc = _xml(a, 'word/document.xml');
      expect(doc.findAllElements('drawing', namespace: _w), isEmpty);
      expect(_bodyParagraphs(doc), contains('М.П.'));
    });

    test('только факсимиле исполнителя — без печати и логотипа', () {
      final a = _unzip(_docx(performer: _b64(png)));
      expect(a.findFile(kLabBlankDocxHeaderRels), isNull);
      expect(a.findFile('word/media/facsimile_performer.png'), isNotNull);
      expect(a.findFile('word/media/stamp.png'), isNull);
      final doc = _xml(a, 'word/document.xml');
      expect(doc.findAllElements('drawing', namespace: _w), hasLength(1));
      expect(_bodyParagraphs(doc), contains('М.П.'));
      expect(
        _paragraphStarting(doc, 'Утвердил').innerText,
        contains('____________________'),
      );
    });
  });

  group('поворот JPEG по EXIF', () {
    // APP1 Exif с одним тегом Orientation, порядок байт [little].
    Uint8List exifJpeg(int w, int h, int orientation, {bool little = false}) {
      List<int> u16(int v) =>
          little ? <int>[v & 0xFF, v >> 8] : <int>[v >> 8, v & 0xFF];
      List<int> u32(int v) => little
          ? <int>[v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, v >> 24]
          : <int>[v >> 24, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];
      final tiff = <int>[
        ...(little ? ascii.encode('II') : ascii.encode('MM')),
        ...u16(42),
        ...u32(8),
        ...u16(1),
        ...u16(0x0112), ...u16(3), ...u32(1), ...u16(orientation), 0, 0, //
        ...u32(0),
      ];
      final app1 = <int>[...ascii.encode('Exif'), 0, 0, ...tiff];
      final base = _jpeg(w, h);
      return Uint8List.fromList(<int>[
        0xFF, 0xD8, //
        0xFF, 0xE1, (app1.length + 2) >> 8, (app1.length + 2) & 0xFF,
        ...app1,
        ...base.sublist(2),
      ]);
    }

    test('ориентация читается в обоих порядках байт; нет тега — 1', () {
      expect(labDocxJpegOrientation(exifJpeg(30, 10, 6)), 6);
      expect(labDocxJpegOrientation(exifJpeg(30, 10, 8, little: true)), 8);
      expect(labDocxJpegOrientation(_jpeg(30, 10)), 1);
      expect(labDocxJpegOrientation(_png(3, 1)), 1);
      expect(labDocxImagePixelSize(exifJpeg(30, 10, 6)), (30, 10));
    });

    test(
      'повёрнутое факсимиле: xfrm rot и рамка по сторонам после поворота',
      () {
        final bytes = buildLabBlankDocx(
          _snapshot(),
          number: 'IBS-2026-000001',
          issuedDateLabel: '05.12.2026',
          approverFacsimile: _b64(exifJpeg(300, 100, 6)),
        );
        final doc = _xml(ZipDecoder().decodeBytes(bytes), 'word/document.xml');
        final xfrm = doc.findAllElements('xfrm', namespace: _a).single;
        expect(xfrm.getAttribute('rot'), '5400000');
        final extent = doc.findAllElements('extent', namespace: _wp).single;
        final ext = xfrm.findElements('ext', namespace: _a).single;
        // В строке картинка после поворота — 1:3 (высота 30 pt, ширина
        // 10 pt). Как пишет сам Word: wp:extent и a:ext — неповёрнутая
        // фигура (30 × 10 pt), а недостающее по высоте добавляет
        // effectExtent сверху и снизу.
        expect(extent.getAttribute('cx'), '${30 * kDocxEmuPerPt}');
        expect(extent.getAttribute('cy'), '${10 * kDocxEmuPerPt}');
        expect(ext.getAttribute('cx'), extent.getAttribute('cx'));
        final eff = doc.findAllElements('effectExtent', namespace: _wp).single;
        expect(eff.getAttribute('t'), '${10 * kDocxEmuPerPt}');
        expect(eff.getAttribute('b'), '${10 * kDocxEmuPerPt}');
        expect(eff.getAttribute('l'), '0');
        expect(labDocxOrientationXfrm(1), isEmpty);
        expect(labDocxOrientationXfrm(3), <String, String>{'rot': '10800000'});
      },
    );
  });
}
