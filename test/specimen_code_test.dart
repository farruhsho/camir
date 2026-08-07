import 'package:cadmir/features/orders/domain/specimen_code.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Сборка кода пробы', () {
    test('код несёт префикс и id заказа', () {
      expect(specimenCode('abc123'), 'CDM-abc123');
    });

    test('короткий хвост — шесть последних символов в верхнем регистре', () {
      // Хвост нужен, чтобы сверить пробирку глазами; искать по нему нельзя —
      // шести символов на уникальность не хватает.
      expect(specimenEyeTag('Xk29fLm4Qa'), 'FLM4QA');
    });

    test('короткий id берётся целиком', () {
      expect(specimenEyeTag('ab12'), 'AB12');
    });
  });

  group('Разбор отсканированного', () {
    test('чистый код разбирается', () {
      expect(parseSpecimenCode('CDM-abc123'), 'abc123');
    });

    test('мусор от сканера отбрасывается', () {
      // Сканер «печатает» код и жмёт Enter — на входе бывают пробелы и \r\n.
      expect(parseSpecimenCode('  CDM-abc123 \r\n'), 'abc123');
    });

    test('регистр префикса не важен, регистр id — важен', () {
      // Часть сканеров переводит символы в верхний регистр, но id Firestore
      // регистрозависим: «нормализация» превратила бы верный код в неверный.
      expect(parseSpecimenCode('cdm-AbC'), 'AbC');
      expect(parseSpecimenCode('CDM-AbC'), 'AbC');
    });

    test('чужой штрихкод кодом пробы не считается', () {
      // В лаборатории полно кодов на коробках реагентов и заводских пробирках.
      expect(parseSpecimenCode('4601234567890'), isNull);
      expect(parseSpecimenCode('ORDER-abc'), isNull);
      expect(parseSpecimenCode(''), isNull);
      expect(parseSpecimenCode('   '), isNull);
    });

    test('префикс без содержимого — не код', () {
      expect(parseSpecimenCode('CDM-'), isNull);
      expect(parseSpecimenCode('CDM'), isNull);
      expect(parseSpecimenCode('CDM-   '), isNull);
    });

    test('подсказка «похоже на код» согласована с разбором', () {
      expect(looksLikeSpecimenCode('CDM-abc'), isTrue);
      expect(looksLikeSpecimenCode('Иванов'), isFalse);
    });
  });
}
