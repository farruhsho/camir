import 'package:cadmir/features/icd/domain/icd_code.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IcdCode', () {
    test('подпись собирается из кода и названия', () {
      const c = IcdCode(
        id: '1',
        code: 'B18.2',
        title: 'Хронический вирусный гепатит C',
      );
      expect(c.display, 'B18.2 — Хронический вирусный гепатит C');
    });

    test('round-trip через карту Firestore', () {
      const c = IcdCode(
        id: '1',
        code: 'K74.6',
        title: 'Цирроз печени',
        chapter: 'Болезни печени',
        active: false,
      );
      final back = IcdCode.fromMap({...c.toMap(), 'id': c.id});
      expect(back.code, 'K74.6');
      expect(back.chapter, 'Болезни печени');
      expect(back.active, isFalse);
    });

    test('документ без поля active считается активным', () {
      // Иначе коды, заведённые до появления флага, молча исчезли бы из выбора.
      final c = IcdCode.fromMap(<String, dynamic>{
        'id': '1',
        'code': 'B18.1',
        'title': 'ХГВ',
      });
      expect(c.active, isTrue);
    });

    test('код обрезается от пробелов при записи', () {
      const c = IcdCode(id: '1', code: '  B18.2 ', title: ' ХГС ');
      expect(c.toMap()['code'], 'B18.2');
      expect(c.toMap()['title'], 'ХГС');
    });

    test('пустая глава не пишется в документ', () {
      const c = IcdCode(id: '1', code: 'B18.2', title: 'ХГС', chapter: '');
      expect(c.toMap().containsKey('chapter'), isFalse);
    });
  });

  group('Профильный сид МКБ-10', () {
    test('коды уникальны — иначе когорты считались бы дважды', () {
      final codes = kIcdProfileSeed.map((e) => e.code).toList();
      expect(codes.toSet().length, codes.length);
    });

    test('покрыт профиль центра: гепатиты, печень, ГЦК', () {
      final codes = kIcdProfileSeed.map((e) => e.code).toSet();
      // Хронические ВГB, ВГD, ВГC — основные когорты центра.
      expect(codes, containsAll(<String>['B18.0', 'B18.1', 'B18.2']));
      // Фиброз и цирроз — исходы, ради которых ведётся эластометрия.
      expect(codes, containsAll(<String>['K74.0', 'K74.6']));
      // ГЦК — то, ради чего при F3–F4 делается АФП-скрининг.
      expect(codes, contains('C22.0'));
    });

    test('у каждого кода есть название и глава', () {
      for (final e in kIcdProfileSeed) {
        expect(e.code.trim(), isNotEmpty);
        expect(e.title.trim(), isNotEmpty);
        expect(e.chapter.trim(), isNotEmpty, reason: e.code);
      }
    });

    test('коды выглядят как МКБ-10', () {
      final re = RegExp(r'^[A-Z]\d{2}(\.\d)?$');
      for (final e in kIcdProfileSeed) {
        expect(re.hasMatch(e.code), isTrue, reason: e.code);
      }
    });
  });

  group('Patient.icdCode', () {
    Patient parse(Map<String, dynamic> extra) =>
        Patient.fromMap(<String, dynamic>{
          'id': 'p1',
          'mrn': '00001',
          'last_name': 'Иванов',
          'first_name': 'Иван',
          'birth_year': 1980,
          ...extra,
        });

    test('код читается и пишется', () {
      final p = parse({'icd_code': 'B18.2'});
      expect(p.icdCode, 'B18.2');
      expect(p.toMap()['icd_code'], 'B18.2');
    });

    test('код и свободный текст сосуществуют', () {
      // Старые карты заполнены только текстом — обнулять их нельзя.
      final p = parse({'icd_code': 'B18.2', 'disease': 'ХГС, генотип 1b'});
      expect(p.icdCode, 'B18.2');
      expect(p.disease, 'ХГС, генотип 1b');
    });

    test('карта без кода читается и не пишет пустое поле', () {
      final p = parse({'disease': 'гепатит'});
      expect(p.icdCode, isNull);
      expect(p.toMap().containsKey('icd_code'), isFalse);
    });
  });
}
