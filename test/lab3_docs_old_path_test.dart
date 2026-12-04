// Фаза 3 «Ибн Сина», группа D: прежний путь печати «Цадмир (основная)» —
// БАЙТ В БАЙТ прежний.
//
// «Цадмир» каждый день печатает номерные бланки анализов, фиброскана и
// приёмов через `nextDocumentNumber` / `issueDocumentNumber` и
// `pdfSignatureBlock` (QR «CADMIR|…»). Фаза 3 добавила рядом путь
// лаборатории (номер и запись о выдаче одним пакетом, QR с коротким кодом
// клиники) — и прежний путь обязан остаться тем же кодом, а не «почти тем
// же». Здесь:
//  * поведение: формат номера и строки QR «Цадмир»;
//  * текст прежних функций — отпечатком: любая их правка краснит тест.
//    Если правка намеренная — сначала проверить печать «Цадмир» (бланк
//    анализа, фиброскана, приёма), потом обновить отпечаток здесь.

import 'dart:convert';
import 'dart:io';

import 'package:cadmir/core/pdf/document_number.dart';
import 'package:cadmir/core/pdf/pdf_signature.dart';
import 'package:cadmir/features/orders/domain/specimen_code.dart';
import 'package:flutter_test/flutter_test.dart';

/// FNV-1a 64 по UTF-8 — устойчив между версиями Dart (в отличие от
/// `String.hashCode`).
String _fnv(String s) {
  var h = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = (BigInt.one << 64) - BigInt.one;
  for (final b in utf8.encode(s)) {
    h = ((h ^ BigInt.from(b)) * prime) & mask;
  }
  return h.toRadixString(16);
}

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Прежние функции нумерации: от `nextDocumentNumber` до конца `_blank`.
String _oldNumbering(String src) {
  final a = src.indexOf('Future<String?> nextDocumentNumber(');
  final b = src.indexOf('String? _blank(String? v) {');
  expect(a, greaterThanOrEqualTo(0), reason: 'nextDocumentNumber не найден');
  expect(b, greaterThan(a), reason: '_blank не найден');
  return src.substring(a, src.indexOf('}\n', b) + 2);
}

/// Прежний подвал бланка: `pdfSignatureBlock` до конца файла.
String _oldSignature(String src) {
  final a = src.indexOf('pw.Widget pdfSignatureBlock({');
  expect(a, greaterThanOrEqualTo(0), reason: 'pdfSignatureBlock не найден');
  return '${src.substring(a).trimRight()}\n';
}

void main() {
  group('Поведение прежнего пути', () {
    test('номер бланка — ГГГГ-NNNNNN, как раньше', () {
      expect(formatDocumentNumber(2026, 42), '2026-000042');
      expect(formatDocumentNumber(2026, 1000000), '2026-1000000');
    });

    test('QR «Цадмир» — CADMIR|номер|дата, прежней строкой', () {
      expect(kCadmirQrPrefix, 'CADMIR');
      expect(
        pdfQrPayload(documentNumber: '2026-000042', dateLabel: '04.12.2026'),
        'CADMIR|2026-000042|04.12.2026',
      );
      // Сам подвал «Цадмир» строку собирает прежним литералом — не через
      // новую функцию (его код не трогали вовсе).
      expect(
        _read('lib/core/pdf/pdf_signature.dart'),
        contains(r"'CADMIR|$documentNumber|$printedDateLabel'"),
      );
    });

    test('префикс QR лаборатории — короткий код клиники или LAB', () {
      expect(labQrPrefix('IBS'), 'IBS');
      expect(labQrPrefix(' IBS '), 'IBS');
      expect(labQrPrefix(null), kLabQrFallbackPrefix);
      expect(labQrPrefix(''), 'LAB');
      // Не по шаблону настроек (вписано руками) — не печатается: QR
      // делится по «|», а id клиники на бумаге не место.
      expect(labQrPrefix('ibs'), 'LAB');
      expect(labQrPrefix('A|B'), 'LAB');
      expect(labQrPrefix('Buz3jDs7G3rgQCFfwTbA'), 'LAB');
      // Префикс «Цадмир» лаборатории не отдаётся (интеграция фазы 3): QR
      // с кодом CADMIR читался бы как бланк «Цадмир». Прежде тест закреплял
      // обратное.
      expect(labQrPrefix('CADMIR'), kLabQrFallbackPrefix);
      expect(specimenPrefixFor(labWorkflow: true, shortCode: 'CDM'), 'LAB-');
    });

    test('счётчик бланков лаборатории — тот же документ, что у прежнего '
        'пути: нумерация клиники одна', () {
      final src = _read('lib/core/pdf/document_number.dart');
      expect(
        src,
        contains(r"db.collection('counters').doc('${clinic}__docs-$year')"),
      );
      expect(labDocsCounterId('ibn', 2026), 'ibn__docs-2026');
    });
  });

  group('Текст прежних функций — не тронут', () {
    // Отпечатки сняты с коммита d8b3b2f (до фазы 3).
    test('nextDocumentNumber / formatDocumentNumber / issueDocumentNumber', () {
      expect(
        _fnv(_oldNumbering(_read('lib/core/pdf/document_number.dart'))),
        'cf10683efd9d1a3d',
        reason:
            'Прежняя нумерация бланков изменилась — ею печатает «Цадмир». '
            'Если это намеренно: проверьте печать бланков «Цадмир» и '
            'обновите отпечаток.',
      );
    });

    test('pdfSignatureBlock (подвал и QR «Цадмир»)', () {
      expect(
        _fnv(_oldSignature(_read('lib/core/pdf/pdf_signature.dart'))),
        'a762b526254fe4fd',
        reason:
            'Подвал бланка «Цадмир» изменился. Если это намеренно: проверьте '
            'печать бланков «Цадмир» и обновите отпечаток.',
      );
    });
  });
}
