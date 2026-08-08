import 'package:cadmir/features/devices/domain/device.dart';
import 'package:flutter_test/flutter_test.dart';

Device _d({
  String name = 'Фиброскан',
  String status = kDeviceWorking,
  String? verified,
  int? months,
}) => Device(
  id: 'd-$name',
  name: name,
  status: status,
  verifiedIso: verified,
  verificationMonths: months,
);

final _today = DateTime(2026, 8, 8);

void main() {
  group('Срок поверки', () {
    test('считается от последней поверки по интервалу', () {
      final d = _d(verified: '2026-01-15', months: 12);
      expect(d.verificationDueIso, '2027-01-15');
    });

    test('просроченная поверка видна', () {
      // Результат с такого прибора формально недействителен.
      final d = _d(verified: '2025-01-01', months: 12);
      expect(d.verificationExpired(_today), isTrue);
      expect(d.daysToVerification(_today), lessThan(0));
    });

    test('истекающая поверка предупреждает заранее', () {
      // Поверку заказывают у сторонней организации, за день не успеть.
      final d = _d(verified: '2025-09-01', months: 12);
      expect(d.verificationSoon(_today), isTrue);
      expect(d.verificationExpired(_today), isFalse);
    });

    test('свежая поверка не тревожит', () {
      final d = _d(verified: '2026-07-01', months: 12);
      expect(d.verificationSoon(_today), isFalse);
      expect(d.verificationExpired(_today), isFalse);
    });

    test('без даты или интервала срок НЕИЗВЕСТЕН, а не «в порядке»', () {
      // Прибор без записанной поверки — это не поверенный прибор, а прибор с
      // неизвестным статусом. Зелёным его показывать нельзя.
      expect(_d().verificationUnknown, isTrue);
      expect(_d().verificationDueIso, isNull);
      expect(_d().verificationExpired(_today), isFalse);
      expect(_d(verified: '2026-01-01').verificationUnknown, isTrue);
      expect(_d(months: 12).verificationUnknown, isTrue);
    });

    test('нулевой интервал не даёт срока', () {
      expect(_d(verified: '2026-01-01', months: 0).verificationDueIso, isNull);
    });
  });

  group('Список «требуют внимания»', () {
    test('просроченные вперёд, затем неизвестные, затем истекающие', () {
      // «Мы не знаем, поверен ли прибор» — почти такая же проблема, как
      // «не поверен», и прятать её в конец нельзя.
      final list = devicesNeedingAttention([
        _d(name: 'истекает', verified: '2025-09-01', months: 12),
        _d(name: 'неизвестно'),
        _d(name: 'просрочен', verified: '2024-01-01', months: 12),
      ], _today);
      expect(list.map((d) => d.name), ['просрочен', 'неизвестно', 'истекает']);
    });

    test('приборы в порядке в список не попадают', () {
      final list = devicesNeedingAttention([
        _d(name: 'свежий', verified: '2026-07-01', months: 12),
      ], _today);
      expect(list, isEmpty);
    });

    test('списанные не тревожат', () {
      // По ним вопрос закрыт.
      final list = devicesNeedingAttention([
        _d(
          name: 'списан',
          status: kDeviceRetired,
          verified: '2020-01-01',
          months: 12,
        ),
      ], _today);
      expect(list, isEmpty);
    });

    test('среди просроченных первым идёт самый давний', () {
      final list = devicesNeedingAttention([
        _d(name: 'вчера', verified: '2025-08-07', months: 12),
        _d(name: 'год назад', verified: '2024-08-07', months: 12),
      ], _today);
      expect(list.first.name, 'год назад');
    });
  });

  group('Проверка прибора', () {
    test('название обязательно', () {
      expect(validateDevice(name: '  '), contains('название'));
    });

    test('интервал без даты поверки отклоняется', () {
      // Срок не от чего считать.
      expect(
        validateDevice(name: 'Фиброскан', verificationMonths: 12),
        contains('дату последней поверки'),
      );
    });

    test('дата без интервала допустима', () {
      // Дату записали, интервал уточнят позже.
      expect(
        validateDevice(name: 'Фиброскан', verifiedIso: '2026-01-01'),
        isNull,
      );
    });

    test('нулевой интервал отклоняется', () {
      expect(
        validateDevice(
          name: 'Фиброскан',
          verificationMonths: 0,
          verifiedIso: '2026-01-01',
        ),
        contains('больше нуля'),
      );
    });

    test('битая дата отклоняется', () {
      expect(
        validateDevice(name: 'Фиброскан', verifiedIso: 'не дата'),
        contains('Неверная дата'),
      );
    });
  });
}
