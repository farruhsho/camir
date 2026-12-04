import 'dart:convert';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'pdf_brand.dart';
import 'pdf_header.dart';

/// Максимальный размер факсимиле/штампа в base64.
///
/// Документ Firestore ограничен 1 MiB, и в нём же лежат все остальные поля
/// профиля. 250 КБ base64 (~180 КБ PNG) — с запасом достаточно для подписи в
/// 600×200 и одновременно не превращает документ сотрудника в файловое
/// хранилище: для настоящих вложений нужен Firebase Storage, а не поле.
const int kFacsimileMaxBase64 = 250 * 1024;

/// Декодирует base64-PNG из документа. `null` — пусто или битые данные:
/// бланк должен печататься даже с испорченным факсимиле, просто без него.
Uint8List? decodeFacsimile(String? base64Png) {
  final s = base64Png?.trim();
  if (s == null || s.isEmpty) return null;
  try {
    return base64Decode(s);
  } catch (_) {
    return null;
  }
}

/// Картинка, которую бланк ТОЧНО сможет нарисовать: байты [base64] после
/// полной расшифровки — или `null`.
///
/// ЗАЧЕМ ПОЛНАЯ. Подписи формата в первых байтах мало: обрезанный PNG или
/// «FF D8 + мусор» проходят её, а потом `pw.MemoryImage` или сборка PDF
/// бросают исключение — и не печатается ВЕСЬ бланк или чек из-за одной
/// картинки. Здесь картинка расшифровывается тем же кодом, которым её
/// потом рисует PDF (`PdfImage.file`); не вышло — бланк идёт без неё.
///
/// Расшифровка не бесплатна, поэтому результат запоминается по самой
/// строке (последние несколько: логотип клиники, штамп, подписи).
Uint8List? printableImage(String? base64) {
  final key = base64?.trim();
  if (key == null || key.isEmpty) return null;
  if (_printable.containsKey(key)) return _printable[key];
  final bytes = decodeFacsimile(key);
  final ok = bytes != null && bytes.length >= 4 && _imageDecodes(bytes);
  if (_printable.length >= 8) _printable.clear();
  return _printable[key] = ok ? bytes : null;
}

final Map<String, Uint8List?> _printable = <String, Uint8List?>{};

bool _imageDecodes(Uint8List bytes) {
  try {
    pw.MemoryImage(bytes);
    PdfImage.file(PdfDocument(), bytes: bytes);
    return true;
  } catch (_) {
    // Любой отказ расшифровки (Exception, RangeError, строка из pdf) —
    // «картинки нет», а не упавший бланк.
    return false;
  }
}

/// Префикс QR бланков «Цадмир (основная)» — и всех клиник, печатающих
/// прежним путём.
///
/// Не меняется НИКОГДА: им помечены все уже выданные бланки, и сверка
/// предъявленного документа читает QR именно с ним (PLAN §2.6: «у «Цадмир»
/// значения остаются прежними, напечатанное раньше не меняется»).
const String kCadmirQrPrefix = 'CADMIR';

/// Префикс QR бланка клиники с «Лабораторным процессом», у которой в
/// настройках не задан короткий код.
///
/// Не id клиники (это внутренний ключ базы, на бумаге ему не место) и не
/// [kCadmirQrPrefix] (бланк «Ибн Сина» с префиксом «Цадмир» выглядел бы
/// документом другой клиники). Латиницей, как и короткий код
/// (`^[A-Z0-9]{2,6}$`): часть сканеров читает кириллицу в QR кракозябрами.
const String kLabQrFallbackPrefix = 'LAB';

/// Префикс QR бланка лаборатории: короткий код клиники из настроек
/// (`clinic_settings.short_code`), а без него — [kLabQrFallbackPrefix].
///
/// Код, не прошедший шаблон настроек (вписан руками в консоли), не
/// печатается: QR должен однозначно делиться по «|».
///
/// Префикс «Цадмир» ([kCadmirQrPrefix]) другой клинике не отдаётся: QR
/// лаборатории с кодом CADMIR читался бы как бланк «Цадмир» (интеграция
/// фазы 3).
String labQrPrefix(String? shortCode) {
  final c = shortCode?.trim() ?? '';
  if (c == kCadmirQrPrefix) return kLabQrFallbackPrefix;
  return RegExp(r'^[A-Z0-9]{2,6}$').hasMatch(c) ? c : kLabQrFallbackPrefix;
}

/// Содержимое QR бланка: `ПРЕФИКС|номер|дата`.
///
/// Бланк лаборатории берёт префикс из [labQrPrefix]. [pdfSignatureBlock]
/// («Цадмир», фиброскан, приёмы) НЕ переведён на эту функцию намеренно:
/// им каждый день печатает живая клиника, и его код остаётся прежним
/// (`test/lab3_docs_old_path_test.dart` держит это). Та же форма строки с
/// [kCadmirQrPrefix] — `CADMIR|2026-000042|04.12.2026` — сверена тестом.
String pdfQrPayload({
  String prefix = kCadmirQrPrefix,
  required String documentNumber,
  required String dateLabel,
}) => '$prefix|$documentNumber|$dateLabel';

/// Подвал бланка: подпись специалиста, штамп клиники, номер документа и QR.
///
/// Заменяет прежнюю «линию для подписи» — `Подпись врача: ____________`.
/// Такой бланк не имел ни автора, ни номера, ни способа проверки: по закону
/// КР «Об электронной подписи» юридической силы у него нет, и подделать его
/// может кто угодно. Здесь бланк получает
///  * факсимиле подписи и ФИО/должность специалиста — видно, КТО выдал;
///  * штамп клиники — видно, ГДЕ выдали;
///  * сквозной номер — на него можно сослаться;
///  * QR с номером и датой — быстрая сверка с оригиналом в системе.
///
/// Ни QR, ни факсимиле НЕ являются квалифицированной ЭЦП и не заменяют её.
/// Это реквизиты бумажного документа, а не электронная подпись.
pw.Widget pdfSignatureBlock({
  required PdfBrand brand,
  String? specialistName,
  String? specialistPosition,
  String? signaturePng,
  String? documentNumber,
  required String printedDateLabel,
}) {
  final signature = printableImage(signaturePng);
  final stamp = printableImage(brand.stampPng);
  final qrPayload = documentNumber == null
      ? null
      : 'CADMIR|$documentNumber|$printedDateLabel';

  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Divider(color: PdfColor.fromInt(0xFFE4EAE7)),
      pw.SizedBox(height: 8),
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          // Левая колонка — кто подписал.
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (signature != null)
                  pw.Image(pw.MemoryImage(signature), height: 34)
                else
                  // Факсимиле не загружено — печатаем линию, как раньше:
                  // подписать от руки всегда можно.
                  pw.Container(
                    width: 170,
                    padding: const pw.EdgeInsets.only(top: 18),
                    decoration: const pw.BoxDecoration(
                      border: pw.Border(
                        bottom: pw.BorderSide(
                          color: PdfColor.fromInt(kPdfSub),
                          width: 0.7,
                        ),
                      ),
                    ),
                  ),
                pw.SizedBox(height: 4),
                pw.Text(
                  specialistName?.trim().isNotEmpty == true
                      ? specialistName!.trim()
                      : 'Подпись специалиста',
                  style: pw.TextStyle(fontSize: 10),
                ),
                if (specialistPosition?.trim().isNotEmpty == true)
                  pw.Text(
                    specialistPosition!.trim(),
                    style: pw.TextStyle(
                      fontSize: 9,
                      color: PdfColor.fromInt(kPdfSub),
                    ),
                  ),
              ],
            ),
          ),
          // Центр — штамп клиники.
          if (stamp != null)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(horizontal: 12),
              child: pw.Image(pw.MemoryImage(stamp), height: 62),
            ),
          // Правая колонка — номер, дата и QR для сверки.
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              // Номер печатается ВСЕГДА — либо сам номер, либо признание, что
              // его присвоить не удалось. Просто убрать строку значило бы
              // выдать бланк, по которому не видно, что нумерация вообще
              // должна быть: держащий лист в руках решил бы, что эта форма не
              // нумеруется, и сослаться на документ стало бы нечем.
              pw.Text(
                documentNumber != null
                    ? 'Бланк № $documentNumber'
                    : 'Бланк № не присвоен',
                style: pw.TextStyle(
                  fontSize: 10,
                  fontWeight: documentNumber != null
                      ? pw.FontWeight.bold
                      : pw.FontWeight.normal,
                  color: documentNumber != null
                      ? PdfColors.black
                      : PdfColors.red900,
                ),
              ),
              pw.Text(
                'Дата печати: $printedDateLabel',
                style: pw.TextStyle(
                  fontSize: 9,
                  color: PdfColor.fromInt(kPdfSub),
                ),
              ),
              if (qrPayload != null) ...[
                pw.SizedBox(height: 4),
                // barcode лежит транзитивно под пакетом pdf — отдельная
                // зависимость не нужна.
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: qrPayload,
                  width: 52,
                  height: 52,
                  drawText: false,
                ),
              ],
            ],
          ),
        ],
      ),
      if (brand.licenseNo != null && brand.licenseNo!.isNotEmpty) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          'Лицензия на медицинскую деятельность № ${brand.licenseNo}',
          style: pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(kPdfSub)),
        ),
      ],
    ],
  );
}
