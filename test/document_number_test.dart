import 'dart:convert';

import 'package:cadmir/core/pdf/document_number.dart';
import 'package:cadmir/core/pdf/pdf_signature.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Номер бланка', () {
    test('формат ГГГГ-NNNNNN с ведущими нулями', () {
      expect(formatDocumentNumber(2026, 1), '2026-000001');
      expect(formatDocumentNumber(2026, 42), '2026-000042');
      expect(formatDocumentNumber(2026, 999999), '2026-999999');
    });

    test('номер за миллион не обрезается', () {
      // Лучше более длинный номер, чем повторяющийся.
      expect(formatDocumentNumber(2026, 1000000), '2026-1000000');
    });

    test('год входит в номер — счётчик обнуляется ежегодно', () {
      // Без года номера повторялись бы каждый январь.
      expect(
        formatDocumentNumber(2026, 7),
        isNot(formatDocumentNumber(2027, 7)),
      );
    });
  });

  group('Факсимиле', () {
    test('корректный base64 декодируется', () {
      final bytes = <int>[1, 2, 3, 4, 5];
      final decoded = decodeFacsimile(base64Encode(bytes));
      expect(decoded, isNotNull);
      expect(decoded!.toList(), bytes);
    });

    test('пусто и мусор дают null — бланк печатается без картинки', () {
      // Печать важнее украшений: битое факсимиле не должно ронять документ.
      expect(decodeFacsimile(null), isNull);
      expect(decodeFacsimile(''), isNull);
      expect(decodeFacsimile('   '), isNull);
      expect(decodeFacsimile('не base64!!!'), isNull);
    });

    test('лимит размера задан и разумен для документа Firestore', () {
      // Документ ограничен 1 MiB, и в нём же лежит весь профиль.
      expect(kFacsimileMaxBase64, lessThan(1024 * 1024));
      expect(kFacsimileMaxBase64, greaterThan(50 * 1024));
    });
  });
}
