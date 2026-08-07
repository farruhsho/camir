import 'package:cadmir/core/utils/date_range.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DateRange — форматы', () {
    test(
      'ISO дополняется нулями (важно для лексикографического сравнения)',
      () {
        expect(DateRange.iso(DateTime(2026, 1, 5)), '2026-01-05');
        expect(DateRange.dmy(DateTime(2026, 1, 5)), '05.01.2026');
      },
    );

    test('подпись периода', () {
      expect(DateRange.day(DateTime(2026, 8, 2)).label, 'за 02.08.2026');
      expect(
        DateRange(DateTime(2026, 7, 1), DateTime(2026, 7, 31)).label,
        'за период 01.07.2026 – 31.07.2026',
      );
    });
  });

  group('DateRange — конструкторы', () {
    test('lastDays(7) включает сегодня и шесть предыдущих дней', () {
      final r = DateRange.lastDays(7, now: DateTime(2026, 8, 2, 15, 30));
      expect(r.fromIso, '2026-07-27');
      expect(r.toIso, '2026-08-02');
      expect(r.days, 7);
    });

    test('lastDays(1) — только сегодня', () {
      final r = DateRange.lastDays(1, now: DateTime(2026, 8, 2));
      expect(r.isSingleDay, isTrue);
      expect(r.days, 1);
    });

    test(
      'месяц: первое число → последнее, включая февраль високосного года',
      () {
        expect(DateRange.month(DateTime(2026, 8, 17)).fromIso, '2026-08-01');
        expect(DateRange.month(DateTime(2026, 8, 17)).toIso, '2026-08-31');
        // 2024 — високосный.
        expect(DateRange.month(DateTime(2024, 2, 10)).toIso, '2024-02-29');
        expect(DateRange.month(DateTime(2026, 2, 10)).toIso, '2026-02-28');
      },
    );

    test('декабрь не уезжает в 13-й месяц', () {
      final r = DateRange.month(DateTime(2026, 12, 5));
      expect(r.fromIso, '2026-12-01');
      expect(r.toIso, '2026-12-31');
    });
  });

  group('DateRange — операции', () {
    test('normalized переставляет перепутанные границы', () {
      final r = DateRange(DateTime(2026, 8, 10), DateTime(2026, 8, 1));
      expect(r.normalized().fromIso, '2026-08-01');
      expect(r.normalized().toIso, '2026-08-10');
    });

    test('containsIso — обе границы включительно', () {
      final r = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));
      expect(r.containsIso('2026-08-01'), isTrue);
      expect(r.containsIso('2026-08-31'), isTrue);
      expect(r.containsIso('2026-07-31'), isFalse);
      expect(r.containsIso('2026-09-01'), isFalse);
    });

    test('previous даёт период той же длины, встык и без пересечения', () {
      final r = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));
      final p = r.previous();
      expect(p.toIso, '2026-07-31', reason: 'встык, без нахлёста');
      expect(p.days, r.days, reason: 'август 31 день → июль 31 день');
      expect(p.fromIso, '2026-07-01');
    });

    test('previous для одного дня — предыдущий день', () {
      final p = DateRange.day(DateTime(2026, 8, 2)).previous();
      expect(p.fromIso, '2026-08-01');
      expect(p.toIso, '2026-08-01');
    });

    test('равенство считается по датам, а не по времени', () {
      expect(
        DateRange(DateTime(2026, 8, 1, 9), DateTime(2026, 8, 2, 18)),
        DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 2)),
      );
    });
  });
}
