// ОсОО «Зеленый Мир»: правильное название вместо «Ибн Сина» и общая шапка на
// каждом анализе.
//
// ЗАЧЕМ. Клинику завели в базе под неверным названием, и оно печаталось на
// анализах. Тест собирает КАЖДЫЙ вид анализа из каталога клиники (и все
// прочие печатные формы анализов) на вымышленном пациенте теми же функциями,
// что и приложение, и требует шапку на каждой странице — и чтобы у другой
// клиники она не появилась.
//
// Посмотреть образцы глазами: ZM_SAMPLES=<папка> flutter test <этот файл>.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:cadmir/core/pdf/clinic_letterhead.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/pdf/pdf_fonts.dart';
import 'package:cadmir/core/pdf/pdf_header.dart';
import 'package:cadmir/core/pdf/zeleny_mir_logo.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analyses/presentation/analysis_pdf.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_simple_catalog.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:cadmir/features/fibroscan/presentation/fibroscan_journal_pdf.dart';
import 'package:cadmir/features/fibroscan/presentation/fibroscan_pdf.dart';
import 'package:cadmir/features/fibroscan_refs/domain/fibro_ref.dart';
import 'package:cadmir/features/lab_docs/docx/lab_blank_docx.dart';
import 'package:cadmir/features/lab_docs/domain/lab_blank_snapshot.dart';
import 'package:cadmir/features/lab_docs/presentation/lab_blank_pdf.dart';
import 'package:cadmir/features/lab_work/domain/lab_queue.dart';
import 'package:cadmir/features/lab_work/presentation/lab_direction_pdf.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/orders/presentation/specimen_label_pdf.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter/widgets.dart' show Rect;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:printing/src/interface.dart';

import 'lab3_docs_fixtures.dart' show testFont;

const _patientName = 'Образцов Тест Примерович';

/// Клиника так, как она лежит в базе: с неверным названием.
Clinic _stored({String name = 'Ибн Сина'}) => Clinic.fromMap(<String, dynamic>{
  'id': 'zm',
  'name': name,
  'type': 'hepatology',
  'subtitle': 'Лаборатория',
  'address': 'Старый адрес',
  'phone': '+996 000 000 000',
});

PdfBrand _brand({ClinicSettings? settings}) =>
    pdfBrandFor(clinic: _stored(), settings: settings, sessionClinicId: 'zm');

const _other = PdfBrand(title: 'Цадмир', subtitle: 'Гематологический центр');

Patient _patient() => Patient.fromMap(const <String, dynamic>{
  'id': 'p-test',
  'mrn': '00000',
  'last_name': 'Образцов',
  'first_name': 'Тест',
  'middle_name': 'Примерович',
  'sex': 'm',
  'birth_date': '1985-05-20',
  'birth_year': 1985,
  'address': 'с. Примерное, ул. Образцовая, 1',
});

/// Вымышленные значения: каждая пятая строка с нормой — вне нормы.
Map<String, LabInput> _inputs(AnalysisType t) => <String, LabInput>{
  for (final (i, c) in t.components.indexed)
    if (c.formula == null)
      c.code: switch (c.valueType) {
        kValueNumber => LabInput(number: _number(c, i)),
        kValuePosNeg => const LabInput(text: 'отрицательно'),
        _ => LabInput(
          text: [...c.normalOptions, ...c.options, 'не обнаружено'].first,
        ),
      },
};

num _number(AnalysisComponent c, int i) {
  final r = c.refs.isEmpty ? null : c.refs.first;
  final low = r?.low, high = r?.high;
  if (high != null && i % 5 == 0) return high * 1.5;
  if (low != null && high != null) return (low + high) / 2;
  if (high != null) return high / 2;
  if (low != null) return low * 1.1;
  return i + 1.5;
}

AnalysisRecord _record(AnalysisType t, {String? single}) {
  final values = single != null
      ? const <Never>[]
      : measureLabValues(
          t.components,
          _inputs(t),
          norms: const LabNorms.legacy(),
          patientSex: 'm',
          age: 41,
        );
  return AnalysisRecord.fromJson(<String, dynamic>{
    'id': 'an-test',
    'clinic_id': 'zm',
    'patient_id': 'p-test',
    'full_name': _patientName,
    'birth_year': 1985,
    'analysis_type': t.name,
    'analysis_type_id': t.id,
    'result': ?single,
    if (single == null) 'results': [for (final v in values) v.toMap()],
    'date': '2026-12-23',
    'header': const <String, String>{'referred_by': 'терапевт'},
  });
}

LabBlankContent _blank(AnalysisType t, {PdfBrand? brand}) => labBlankContent(
  labBlankSimpleSnapshot(
    record: _record(t),
    template: t,
    patient: LabBlankPatient.fromPatient(_patient()),
    brand: brand ?? _brand(),
    performerUid: 'u-test',
    performerName: 'Лаборантова Проба Тестовна',
    performerPosition: 'лаборант',
  ),
  mode: LabBlankMode.issue,
  number: '0000-000000',
  issuedDateLabel: '23.12.2026',
  printedDateLabel: '23.12.2026',
);

/// Забирает PDF из настоящих функций печати вместо окна печати.
class _FakePrinting extends PrintingPlatform {
  Uint8List? bytes;

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
  ) async {
    bytes = await onLayout(format);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  Future<bool> sharePdf(
    Uint8List bytes,
    String filename,
    Rect bounds,
    String? subject,
    String? body,
    List<String>? emails,
  ) => throw UnimplementedError();
}

void _save(String name, List<int> bytes) {
  final dir = Platform.environment['ZM_SAMPLES'];
  if (dir == null) return;
  File('$dir/${name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')}')
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes);
}

/// Текст страниц — по таблице букв КАЖДОГО шрифта отдельно.
///
/// `pdfPagesText` из общих фикстур складывает таблицы всех шрифтов в одну: на
/// бланке с настоящим жирным начертанием (его грузят функции печати) буквы
/// обычного и жирного перепутались бы. Имя шрифта в пакете `pdf` — `/F<номер
/// объекта>`, по нему и находится его `ToUnicode`.
List<String> _pagesText(Uint8List bytes) {
  final raw = latin1.decode(bytes);
  final head = <int, String>{};
  final data = <int, String>{};
  for (final m in RegExp(r'(\d+) 0 obj').allMatches(raw)) {
    final id = int.parse(m.group(1)!);
    final end = raw.indexOf('endobj', m.end);
    if (end < 0) continue;
    final body = raw.substring(m.end, end);
    final at = RegExp(r'stream\r?\n').firstMatch(body);
    head[id] = at == null ? body : body.substring(0, at.start);
    if (at == null) continue;
    final stop = raw.indexOf('endstream', m.end + at.end);
    try {
      data[id] = latin1.decode(
        ZLibDecoder().convert(bytes.sublist(m.end + at.end, stop)),
      );
    } catch (_) {
      // Картинка или файл шрифта — не текст.
    }
  }
  final maps = <int, Map<String, String>>{};
  Map<String, String> cmap(int font) => maps[font] ??= () {
    final ref = RegExp(
      r'/ToUnicode\s+(\d+) 0 R',
    ).firstMatch(head[font] ?? '')?.group(1);
    return <String, String>{
      for (final m in RegExp(
        r'<([0-9A-Fa-f]{4})>\s*<([0-9A-Fa-f]{4})>',
      ).allMatches(ref == null ? '' : data[int.parse(ref)] ?? ''))
        m.group(1)!.toUpperCase(): String.fromCharCode(
          int.parse(m.group(2)!, radix: 16),
        ),
    };
  }();
  final pages = <String>[];
  for (final s in data.values.where((s) => s.contains(' Tf'))) {
    final out = StringBuffer();
    var font = 0;
    for (final m in RegExp(
      r'/F(\d+)\s+[\d.]+\s+Tf|<([0-9A-Fa-f]+)>',
    ).allMatches(s)) {
      if (m.group(1) != null) {
        font = int.parse(m.group(1)!);
        continue;
      }
      final hex = m.group(2)!.toUpperCase();
      for (var i = 0; i + 4 <= hex.length; i += 4) {
        out.write(cmap(font)[hex.substring(i, i + 4)] ?? '?');
      }
      out.write(' ');
    }
    pages.add(out.toString());
  }
  return pages;
}

String _flat(String s) => s.replaceAll(RegExp(r'\s+'), '');

/// Шапка — на КАЖДОЙ странице, прежнего названия и старых реквизитов нет.
int _expectLetterhead(String what, Uint8List bytes) {
  final pages = _pagesText(bytes);
  expect(pages, isNotEmpty, reason: what);
  for (final (i, p) in pages.indexed) {
    final t = _flat(p);
    for (final line in <String>[
      'Общество с ограниченной ответственностью',
      'Зеленый Мир',
      'Кыргызская Республика, Баткенская область, Кадамжайский район, '
          'село Уч-Коргон, ул. Мамазияева, 1',
      'Эл. почта: greenworld2021@mail.ru',
    ]) {
      expect(t, contains(_flat(line)), reason: '$what, стр. ${i + 1}');
    }
    for (final bad in <String>['Ибн', 'Старый адрес', '+996 000', 'Тел.:']) {
      expect(t, isNot(contains(_flat(bad))), reason: '$what, стр. ${i + 1}');
    }
  }
  return pages.length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final printing = _FakePrinting();
  // Как в приложении: жирное начертание загружено до вёрстки.
  setUpAll(loadPdfBoldFont);
  setUp(() {
    PrintingPlatform.instance = printing;
    printing.bytes = null;
  });

  group('название', () {
    test('«Ибн Сина» в любом написании → ОсОО «Зеленый Мир»', () {
      for (final s in <String>[
        'Ибн Сина',
        '«Ибн Сина»',
        'ОсОО «Ибн Сина»',
        'ИБН-СИНА',
        'ибн сина',
        'Ibn Sina',
        kZelenyMirFullName,
      ]) {
        expect(correctClinicName(s), 'ОсОО «Зеленый Мир»', reason: s);
        expect(clinicLetterheadFor(s), same(kZelenyMirLetterhead), reason: s);
      }
    });

    test('замена не склеивается с соседними словами', () {
      expect(
        correctClinicName('Лаборатория Ибн Сина'),
        'Лаборатория ОсОО «Зеленый Мир»',
      );
      expect(
        correctClinicName('Спасибо, что выбрали Ибн Сину — ждём снова'),
        'Спасибо, что выбрали ОсОО «Зеленый Мир» — ждём снова',
      );
      expect(correctClinicName('Клиника Ибн Синай'), 'Клиника Ибн Синай');
    });

    test('другие клиники не затронуты', () {
      for (final s in <String>['Цадмир (основная)', 'Медицинский центр', '']) {
        expect(correctClinicName(s), s);
        expect(clinicLetterheadFor(s), isNull);
      }
      expect(clinicLetterheadFor(null), isNull);
    });

    test('клиника из базы и её бренд: название, юрлицо, адрес, почта', () {
      expect(_stored().name, 'ОсОО «Зеленый Мир»');
      final b = _brand(
        settings: const ClinicSettings(
          clinicId: 'zm',
          legalName: 'ОсОО «Ибн Сина»',
          labName: 'Лаборатория «Ибн Сина»',
        ),
      );
      expect(b.title, 'ОсОО «Зеленый Мир»');
      expect(b.legalName, 'ОсОО «Зеленый Мир»');
      expect(b.labName, 'Лаборатория ОсОО «Зеленый Мир»');
      expect(b.address, kZelenyMirLetterhead.address);
      expect(b.email, kZelenyMirLetterhead.email);
      // Номера пока нет — старый из карточки клиники не печатается.
      expect(b.phone, isNull);
    });

    test('телефон из «Настроек клиники» встаёт на своё место', () {
      final b = _brand(
        settings: const ClinicSettings(
          clinicId: 'zm',
          phones: <String>['+996 111 222 333'],
        ),
      );
      expect(pdfLabHeaderLines(b).last, 'Тел.: +996 111 222 333');
    });

    test('в коде приложения нет строк с прежним названием', () {
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (f.path.endsWith('clinic_letterhead.dart')) continue;
        for (final line in f.readAsLinesSync()) {
          final code = line.split('//').first;
          if (RegExp('ибн[ -]*сина', caseSensitive: false).hasMatch(code)) {
            bad.add('${f.path}: $line');
          }
        }
      }
      expect(bad, isEmpty);
    });
  });

  test('логотип в коде совпадает с файлами', () {
    const dir = 'assets/clinics/zeleny_mir';
    String lf(String s) => s.replaceAll('\r\n', '\n').trim();
    expect(lf(kZelenyMirLogoSvg), lf(File('$dir/logo.svg').readAsStringSync()));
    expect(
      base64Decode(kZelenyMirLogoPng),
      File('$dir/logo.png').readAsBytesSync(),
    );
  });

  group('шапка на каждом анализе', () {
    for (final (i, e) in labSimpleCatalog().indexed) {
      test('бланк: ${e.type.name}', () async {
        final bytes = await buildLabBlankPdf(_blank(e.type), font: testFont());
        _expectLetterhead(e.type.name, bytes);
        _save('${'${i + 1}'.padLeft(2, '0')}_${e.type.name}.pdf', bytes);
      });
    }

    test('старый бланк (в снимке «Ибн Сина») печатается с новой шапкой', () {
      final c = labBlankContent(
        <String, dynamic>{
          'clinic': <String, dynamic>{
            'title': 'Ибн Сина',
            'legal_name': 'ОсОО «Ибн Сина»',
            'phone': '+996 000 000 000',
          },
        },
        mode: LabBlankMode.duplicate,
        number: '0000-000001',
        issuedDateLabel: '01.12.2026',
        printedDateLabel: '23.12.2026',
      );
      expect(c.brand.letterhead, same(kZelenyMirLetterhead));
      expect(c.allText.join(' '), isNot(contains('Ибн')));
      // Телефон из карточки клиники в новую шапку не попадает.
      expect(c.brand.phone, isNull);
    });

    test('Word-копия: шапка с логотипом — в колонтитуле', () {
      final t = labSimpleCatalog().first.type;
      final bytes = buildLabBlankDocxFromContent(
        _blank(t),
        madeDateLabel: '23.12.2026',
      );
      _save('Word-копия.docx', bytes);
      final a = ZipDecoder().decodeBytes(bytes);
      String part(String n) => utf8.decode(a.findFile(n)!.content as List<int>);
      final header = part('word/header1.xml');
      for (final line in pdfLabHeaderLines(_brand())) {
        expect(header.replaceAll('\u00A0', ' '), contains(line));
      }
      // Номер дома не отрывается от улицы при переносе.
      expect(header, contains('Мамазияева,\u00A01'));
      expect(header, contains('w:color="466221"'));
      expect(header, contains('w:val="3A521B"'));
      // 24 мм в EMU.
      expect(header, contains('cx="864000"'));
      expect(
        a.findFile('word/media/logo.png')!.content,
        base64Decode(kZelenyMirLogoPng),
      );
      expect(header + part('word/document.xml'), isNot(contains('Ибн')));
    });

    final single = AnalysisType(
      id: 'single',
      name: 'Гемоглобин',
      resultType: 'number',
      unit: 'г/л',
    );

    test('одиночный анализ', () async {
      await printAnalysisRecord(
        _record(single, single: '141'),
        single,
        brand: _brand(),
        labWorkflow: false,
        documentNumber: '0000-000000',
        specialistName: 'Лаборантова Проба Тестовна',
      );
      expect(_expectLetterhead('одиночный', printing.bytes!), 1);
      _save('50_Одиночный_анализ.pdf', printing.bytes!);
    });

    test('длинная панель прежней формы: вторая страница — с шапкой, ничего '
        'не обрезано', () async {
      final big = AnalysisType(
        id: 'big',
        name: 'Длинная панель',
        resultType: 'panel',
        components: <AnalysisComponent>[
          for (var i = 1; i <= 45; i++)
            AnalysisComponent(code: 'X$i', name: 'Показатель-$i', unit: 'ед.'),
        ],
      );
      await printAnalysisRecord(
        _record(big),
        big,
        brand: _brand(),
        labWorkflow: false,
        documentNumber: '0000-000000',
      );
      expect(_expectLetterhead('длинная', printing.bytes!), greaterThan(1));
      final all = _flat(_pagesText(printing.bytes!).join());
      expect(all, contains('Показатель-45'));
      expect(all, contains('Бланк№0000-000000'));
      _save('51_Длинная_панель.pdf', printing.bytes!);
    });

    test('черновик', () async {
      await printAnalysisRecord(
        _record(labSimpleCatalog().first.type),
        null,
        brand: _brand(),
        labWorkflow: true,
      );
      _expectLetterhead('черновик', printing.bytes!);
      _save('52_Черновик.pdf', printing.bytes!);
    });

    test('журнал анализов — на каждой странице', () async {
      await printAnalysesJournal(
        records: <AnalysisRecord>[
          for (var i = 0; i < 60; i++) _record(single, single: '${120 + i}'),
        ],
        types: <AnalysisType>[single],
        periodLabel: 'за 23.12.2026',
        brand: _brand(),
        labWorkflow: false,
      );
      expect(_expectLetterhead('журнал', printing.bytes!), greaterThan(1));
      _save('53_Журнал_анализов.pdf', printing.bytes!);
    });

    test('направление в лабораторию', () async {
      final bytes = await buildLabDirectionPdf(
        brand: _brand(),
        group: const LabVisitGroup(
          key: 'v:1',
          visitId: '1',
          patientId: 'p-test',
          patientName: _patientName,
          mrn: '00000',
          day: '2026-12-23',
          orders: <LabOrder>[
            LabOrder(
              id: 'o1',
              patientId: 'p-test',
              patientName: _patientName,
              kind: kOrderKindAnalysis,
              analysisTypeName: 'Анализ мочи',
              status: 'ordered',
              day: '2026-12-23',
            ),
          ],
        ),
        style: const SpecimenLabelStyle(),
      );
      _expectLetterhead('направление', bytes);
      _save('54_Направление.pdf', bytes);
    });

    const fibro = FibroscanRecord(
      id: 'f1',
      fullName: _patientName,
      birthYear: 1985,
      date: '2026-12-23',
      diagnosis: 'Пример диагноза',
      lsm: 6.1,
      cap: 240,
      iqrMed: 12,
      validMeasurements: 10,
    );

    test('фиброскан: заключение и журнал', () async {
      await printFibroscanReport(fibro, kDefaultFibroRefs, brand: _brand());
      _expectLetterhead('фиброскан', printing.bytes!);
      _save('55_Фиброскан.pdf', printing.bytes!);

      await printFibroscanJournal(
        records: List<FibroscanRecord>.filled(40, fibro),
        refs: kDefaultFibroRefs,
        periodLabel: 'день',
        from: DateTime(2026, 12, 23),
        to: DateTime(2026, 12, 23),
        brand: _brand(),
      );
      expect(
        _expectLetterhead('журнал фиброскана', printing.bytes!),
        greaterThan(1),
      );
      _save('56_Журнал_фиброскана.pdf', printing.bytes!);
    });

    test('чужая клиника этой шапки не получает', () async {
      final t = labSimpleCatalog().first.type;
      final blank = await buildLabBlankPdf(
        _blank(t, brand: _other),
        font: testFont(),
      );
      await printAnalysisRecord(
        _record(single, single: '141'),
        single,
        brand: _other,
        labWorkflow: false,
      );
      for (final b in <Uint8List>[blank, printing.bytes!]) {
        final text = _flat(_pagesText(b).join());
        expect(text, contains('Цадмир'));
        expect(text, isNot(contains('ЗеленыйМир')));
        expect(text, isNot(contains('greenworld')));
      }
    });
  });
}
