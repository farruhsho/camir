import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/pdf/pdf_header.dart';
import 'package:cadmir/core/pdf/pdf_signature.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/presentation/receipt_pdf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

/// Бренд бланков из настроек клиники (C5, решение владельца 1):
///  * клиника без настроек печатает РОВНО то, что печатала до них;
///  * реквизиты одной клиники никогда не печатаются у другой;
///  * поле настроек побеждает, нет его — то же поле документа ЭТОЙ
///    клиники, нет нигде — строки нет;
///  * логотип и реквизиты доходят до шапки бланков и до чека.

/// PNG 1×1 — настоящая картинка для вёрстки.
const String _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

const Clinic _main = Clinic(
  id: 'default',
  name: 'Цадмир (основная)',
  type: 'hepatology',
  subtitle: 'Гепатология',
  modules: <String>{},
  address: 'Бишкек, ул. Токтогула, 1',
  phone: '+996 555 000 000',
  licenseNo: 'ЛО-123',
  stampPng: 'c3RhbXA=',
);

const Clinic _ibs = Clinic(
  id: 'ibs',
  name: 'Клиника Тест',
  type: 'laboratory',
  subtitle: 'Лаборатория',
  modules: <String>{},
);

const ClinicSettings _ibsSettings = ClinicSettings(
  clinicId: 'ibs',
  legalName: 'ОсОО «Клиника Тест»',
  inn: '01234567890123',
  licenseNo: 'ИС-7',
  address: 'Ош, ул. Ленина, 5',
  phones: <String>['+996 700 111 222', '+996 555 333 444'],
  email: 'lab@ibnsina.kg',
  logoPng: _png,
  receiptFooter: 'Спасибо!',
);

/// Бренд так, как его собирал `pdfBrandProvider` до настроек клиники.
PdfBrand _legacy(Clinic c) => PdfBrand(
  title: c.name.trim().isEmpty ? PdfBrand.fallback.title : c.name,
  subtitle: c.subtitle,
  address: c.address,
  phone: c.phone,
  licenseNo: c.licenseNo,
  stampPng: c.stampPng,
);

String _fields(PdfBrand b) => <Object?>[
  b.title,
  b.subtitle,
  b.address,
  b.phone,
  b.licenseNo,
  b.stampPng,
  b.logoPng,
  b.legalName,
  b.inn,
  b.email,
  b.headName,
  b.directorName,
  b.labName,
  b.receiptFooter,
].join('|');

ReceiptDoc _doc() => sampleReceipt(kkmOn: false, now: DateTime(2026, 12, 3));

pw.Font _font() {
  final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
  return pw.Font.ttf(ByteData.view(bytes.buffer));
}

void main() {
  group('клиника без настроек печатает то же, что раньше', () {
    test('бренд — поле в поле как прежний', () {
      expect(
        _fields(pdfBrandFor(clinic: _main, sessionClinicId: 'default')),
        _fields(_legacy(_main)),
      );
      // Ни реквизитов, ни e-mail, ни логотипа не появилось.
      final b = pdfBrandFor(clinic: _main);
      expect(b.requisitesLine, isEmpty);
      expect(b.logoPng, isNull);
      expect(b.contactLine, 'Бишкек, ул. Токтогула, 1 · +996 555 000 000');
    });

    test('шапка бланка — прежние три строки', () {
      expect(pdfBrandHeaderLines(pdfBrandFor(clinic: _main)), <String>[
        'Цадмир (основная)',
        'Гепатология',
        'Бишкек, ул. Токтогула, 1 · +996 555 000 000',
      ]);
    });

    test('чек — прежняя шапка и прежние пояснения', () {
      final now = receiptText(_doc(), pdfBrandFor(clinic: _main));
      final was = receiptText(_doc(), _legacy(_main));
      expect(now.allText, was.allText);
      expect(now.header, <String>[
        'Цадмир (основная)',
        'Гепатология',
        'Бишкек, ул. Токтогула, 1',
        'Тел.: +996 555 000 000',
      ]);
    });

    test('клиника не загружена — нейтральная шапка, не чужое название', () {
      expect(_fields(pdfBrandFor(clinic: null)), _fields(PdfBrand.fallback));
    });
  });

  group('чужое не печатается никогда', () {
    test('настройки другой клиники отбрасываются', () {
      final b = pdfBrandFor(
        clinic: _main,
        settings: _ibsSettings,
        sessionClinicId: 'default',
      );
      expect(_fields(b), _fields(_legacy(_main)));
      final all = <String>[
        ...pdfBrandHeaderLines(b),
        ...receiptText(_doc(), b).allText,
      ].join('\n');
      for (final s in <String>[
        'Клиника Тест',
        '01234567890123',
        'lab@ibnsina.kg',
        'Ош',
        'Спасибо',
      ]) {
        expect(all.contains(s), isFalse, reason: s);
      }
    });

    test('документ прежней клиники при перечитывании — нейтральная шапка', () {
      // Владелец платформы переключился в «Ибн Сина»; подписка ещё отдаёт
      // документ «Цадмир» (valueOrNull при перезагрузке).
      expect(
        _fields(pdfBrandFor(clinic: _main, sessionClinicId: 'ibs')),
        _fields(PdfBrand.fallback),
      );
    });
  });

  group('настройки клиники', () {
    test('поле настроек побеждает; нет — из документа этой клиники; нет '
        'нигде — строки нет', () {
      const partial = ClinicSettings(
        clinicId: 'default',
        inn: '777',
        phones: <String>['+996 700 000 001'],
      );
      final b = pdfBrandFor(clinic: _main, settings: partial);
      expect(b.inn, '777');
      expect(b.phone, '+996 700 000 001');
      // Адреса и лицензии в настройках нет — из clinics/default.
      expect(b.address, 'Бишкек, ул. Токтогула, 1');
      expect(b.licenseNo, 'ЛО-123');
      // Юрлица нет нигде — в реквизитах только ИНН.
      expect(b.requisitesLine, 'ИНН 777');
      expect(b.stampPng, 'c3RhbXA=');
    });

    test('«Ибн Сина»: реквизиты и логотип — в шапке бланка и в чеке', () {
      final b = pdfBrandFor(
        clinic: _ibs,
        settings: _ibsSettings,
        sessionClinicId: 'ibs',
      );
      expect(pdfBrandHeaderLines(b), <String>[
        'Клиника Тест',
        'Лаборатория',
        'ОсОО «Клиника Тест» · ИНН 01234567890123',
        'Ош, ул. Ленина, 5 · +996 700 111 222, +996 555 333 444 · '
            'lab@ibnsina.kg',
      ]);
      final t = receiptText(_doc(), b);
      expect(t.header, contains('ОсОО «Клиника Тест» · ИНН 01234567890123'));
      expect(t.header, contains('E-mail: lab@ibnsina.kg'));
      expect(t.notes.last, 'Спасибо!');
      expect(t.license, 'Лицензия № ИС-7');
      expect(pdfLogoBytes(b.logoPng), isNotNull);
    });

    test('логотип: не картинка или битый base64 — бланк без логотипа', () {
      expect(pdfLogoBytes(null), isNull);
      expect(pdfLogoBytes('не base64 !!!'), isNull);
      // «hello» в base64 — декодируется, но это не PNG и не JPEG.
      expect(pdfLogoBytes('aGVsbG8='), isNull);
      expect(pdfLogoBytes(_png), isNotNull);
    });

    test('бланк и чек с логотипом собираются (A4, лента 80 и 58 мм)', () async {
      final b = pdfBrandFor(clinic: _ibs, settings: _ibsSettings);
      final doc = pw.Document()
        ..addPage(pw.Page(build: (_) => pdfBrandHeader(b)));
      final bytes = await doc.save();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      final font = _font();
      for (final paper in ReceiptPaper.values) {
        final pdf = await buildReceiptPdf(
          _doc(),
          brand: b,
          font: font,
          paper: paper,
        );
        expect(
          String.fromCharCodes(pdf.bytes.take(5)),
          '%PDF-',
          reason: '$paper',
        );
      }
      // Испорченный логотип не роняет чек.
      final broken = pdfBrandFor(
        clinic: _ibs,
        settings: const ClinicSettings(clinicId: 'ibs', logoPng: 'aGVsbG8='),
      );
      final pdf = await buildReceiptPdf(_doc(), brand: broken, font: font);
      expect(String.fromCharCodes(pdf.bytes.take(5)), '%PDF-');
    });

    // Подпись формата в первых байтах есть, а картинки нет: прежде такие
    // проходили проверку и роняли сборку ВСЕГО чека или бланка
    // (RangeError / «Unable to guess the image type»).
    final pngBytes = base64Decode(_png);
    final corrupt = <String, String>{
      'обрезанный PNG': base64Encode(pngBytes.sublist(0, 30)),
      'одна подпись PNG': base64Encode(pngBytes.sublist(0, 8)),
      'FF D8 и мусор': base64Encode(<int>[0xFF, 0xD8, ...List.filled(64, 7)]),
    };
    for (final e in corrupt.entries) {
      test(
        'логотип «${e.key}» — без логотипа, чек и бланк собираются',
        () async {
          expect(pdfLogoBytes(e.value), isNull);
          final b = pdfBrandFor(
            clinic: _ibs,
            settings: ClinicSettings(clinicId: 'ibs', logoPng: e.value),
            sessionClinicId: 'ibs',
          );
          final font = _font();
          for (final paper in ReceiptPaper.values) {
            final pdf = await buildReceiptPdf(
              _doc(),
              brand: b,
              font: font,
              paper: paper,
            );
            expect(
              String.fromCharCodes(pdf.bytes.take(5)),
              '%PDF-',
              reason: '$paper',
            );
          }
          final doc = pw.Document()
            ..addPage(pw.Page(build: (_) => pdfBrandHeader(b)));
          expect(String.fromCharCodes((await doc.save()).take(5)), '%PDF-');
          // Штамп и подпись идут тем же путём.
          expect(printableImage(e.value), isNull);
        },
      );
    }
    test('целая картинка проходит и запоминается', () {
      expect(printableImage(_png), isNotNull);
      expect(identical(printableImage(_png), printableImage(_png)), isTrue);
    });
  });
}
