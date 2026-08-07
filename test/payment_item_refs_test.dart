import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PaymentItem — ссылки на услугу и исполнителя', () {
    test('toMap пишет ссылки только когда они заданы', () {
      const bare = PaymentItem(service: 'ОАК', price: 350);
      final m = bare.toMap();
      expect(m.containsKey('service_id'), isFalse);
      expect(m.containsKey('performer_id'), isFalse);
      expect(m.containsKey('performer_name'), isFalse);
      expect(m['service'], 'ОАК');

      const full = PaymentItem(
        service: 'Фиброскан',
        price: 2500,
        serviceId: 'svc-1',
        performerId: 'uid-doc',
        performerName: 'Сидорова А. А.',
      );
      final fm = full.toMap();
      expect(fm['service_id'], 'svc-1');
      expect(fm['performer_id'], 'uid-doc');
      expect(fm['performer_name'], 'Сидорова А. А.');
    });

    test('round-trip через fromMap сохраняет ссылки', () {
      const item = PaymentItem(
        service: 'АЛТ',
        price: 200,
        qty: 2,
        serviceId: 'svc-alt',
        performerId: 'uid-lab',
      );
      final back = PaymentItem.fromMap(item.toMap());
      expect(back.serviceId, 'svc-alt');
      expect(back.performerId, 'uid-lab');
      expect(back.subtotal, 400);
    });

    test('строки до миграции читаются без ссылок и не падают', () {
      final legacy = PaymentItem.fromMap(<String, dynamic>{
        'service': 'Приём',
        'price': 800,
        'qty': 1,
      });
      expect(legacy.serviceId, isNull);
      expect(legacy.performerId, isNull);
      expect(legacy.service, 'Приём');
    });

    test('copyWith не теряет ссылки', () {
      const item = PaymentItem(
        service: 'ОАК',
        price: 350,
        serviceId: 'svc-oak',
      );
      expect(item.copyWith(qty: 3).serviceId, 'svc-oak');
      expect(item.copyWith(qty: 3).qty, 3);
    });
  });

  group('Patient.sex', () {
    test('известные коды читаются, мусор трактуется как «не указан»', () {
      Patient parse(dynamic v) => Patient.fromMap(<String, dynamic>{
        'id': 'p1',
        'mrn': '00001',
        'last_name': 'Иванов',
        'first_name': 'Иван',
        'birth_year': 1980,
        'sex': v,
      });
      expect(parse(kSexMale).sex, kSexMale);
      expect(parse('F').sex, kSexFemale, reason: 'регистр не важен');
      expect(parse('другое').sex, isNull);
      expect(parse('').sex, isNull);
      expect(parse(null).sex, isNull);
    });

    test('подпись пола', () {
      final m = Patient.fromMap(<String, dynamic>{
        'id': 'p1',
        'mrn': '1',
        'last_name': 'И',
        'first_name': 'И',
        'birth_year': 1980,
        'sex': kSexFemale,
      });
      expect(m.sexLabel, 'Женский');
      final none = Patient.fromMap(<String, dynamic>{
        'id': 'p2',
        'mrn': '2',
        'last_name': 'И',
        'first_name': 'И',
        'birth_year': 1980,
      });
      expect(none.sexLabel, 'Не указан');
      expect(none.toMap().containsKey('sex'), isFalse);
    });
  });

  group('Patient — расширенная карта', () {
    Patient parse(Map<String, dynamic> extra) =>
        Patient.fromMap(<String, dynamic>{
          'id': 'p1',
          'mrn': '00001',
          'last_name': 'Иванов',
          'first_name': 'Иван',
          'birth_year': 1980,
          ...extra,
        });

    test('группа крови собирается в читаемую строку', () {
      expect(
        parse({'blood_group': kBloodA, 'rh_factor': kRhPositive}).bloodDisplay,
        'A (II) Rh+',
      );
      expect(
        parse({'blood_group': kBloodAB, 'rh_factor': kRhNegative}).bloodDisplay,
        'AB (IV) Rh−',
      );
      // Резус не указан — показываем только группу, а не выдумываем «Rh+».
      expect(parse({'blood_group': kBloodO}).bloodDisplay, 'O (I)');
      expect(parse({}).bloodDisplay, isNull);
    });

    test('значения вне справочника не принимаются', () {
      expect(
        parse({'blood_group': 'Z', 'rh_factor': '?'}).bloodDisplay,
        isNull,
      );
      expect(parse({'blood_group': ''}).bloodGroup, isNull);
    });

    test('аллергия распознаётся только как непустой текст', () {
      expect(parse({'allergies': 'Пенициллин'}).hasAllergies, isTrue);
      expect(parse({'allergies': '   '}).hasAllergies, isFalse);
      expect(parse({}).hasAllergies, isFalse);
    });

    test('round-trip сохраняет реквизиты карты', () {
      final p = parse({
        'address': 'г. Бишкек, ул. Киевская 1',
        'pin': '12345678901234',
        'email': 'patient@example.kg',
        'blood_group': kBloodB,
        'rh_factor': kRhNegative,
        'allergies': 'Пенициллин',
      });
      final back = Patient.fromMap({...p.toMap(), 'id': p.id});
      expect(back.address, 'г. Бишкек, ул. Киевская 1');
      expect(back.pin, '12345678901234');
      expect(back.email, 'patient@example.kg');
      expect(back.bloodGroup, kBloodB);
      expect(back.rhFactor, kRhNegative);
      expect(back.allergies, 'Пенициллин');
    });

    test('незаполненные поля не пишутся в документ', () {
      final m = parse({}).toMap();
      for (final k in <String>[
        'address',
        'pin',
        'email',
        'blood_group',
        'rh_factor',
        'allergies',
      ]) {
        expect(m.containsKey(k), isFalse, reason: k);
      }
    });

    test('ПИН КР — 14 знаков', () {
      expect(kPinLength, 14);
    });
  });
}
