import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Среда, 02.12.2026.
final DateTime _now = DateTime(2026, 12, 2, 15, 40);

String _r(DateRange r) => '${r.fromIso}..${r.toIso}';

void main() {
  group('Пресеты периода', () {
    String at(PeriodPreset p) => _r(resolvePeriod(p, now: _now));

    test('сегодня и вчера', () {
      expect(at(PeriodPreset.today), '2026-12-02..2026-12-02');
      expect(at(PeriodPreset.yesterday), '2026-12-01..2026-12-01');
    });

    test('7 и 30 дней включают сегодня', () {
      expect(at(PeriodPreset.last7), '2026-11-26..2026-12-02');
      expect(at(PeriodPreset.last30), '2026-11-03..2026-12-02');
    });

    test('неделя — с понедельника по воскресенье', () {
      expect(at(PeriodPreset.thisWeek), '2026-11-30..2026-12-06');
      expect(at(PeriodPreset.lastWeek), '2026-11-23..2026-11-29');
    });

    test('в воскресенье «эта неделя» — та, что началась в понедельник', () {
      // Неделя пн–вс: воскресенье — последний день недели, а не первый.
      final r = resolvePeriod(
        PeriodPreset.thisWeek,
        now: DateTime(2026, 12, 6, 23),
      );
      expect(_r(r), '2026-11-30..2026-12-06');
    });

    test('неделя на стыке лет', () {
      final r = resolvePeriod(PeriodPreset.thisWeek, now: DateTime(2027, 1, 1));
      expect(_r(r), '2026-12-28..2027-01-03');
    });

    test('месяцы и год — целые календарные', () {
      expect(at(PeriodPreset.thisMonth), '2026-12-01..2026-12-31');
      expect(at(PeriodPreset.lastMonth), '2026-11-01..2026-11-30');
      expect(at(PeriodPreset.thisYear), '2026-01-01..2026-12-31');
    });

    test('прошлый месяц в январе — декабрь прошлого года', () {
      final r = resolvePeriod(
        PeriodPreset.lastMonth,
        now: DateTime(2026, 1, 10),
      );
      expect(_r(r), '2025-12-01..2025-12-31');
    });

    test('произвольный нормализует перепутанные границы', () {
      final r = resolvePeriod(
        PeriodPreset.custom,
        custom: DateRange(DateTime(2026, 12, 14), DateTime(2026, 12, 10)),
      );
      expect(_r(r), '2026-12-10..2026-12-14');
    });

    test('произвольный без дат — ошибка, а не «сегодня» молча', () {
      expect(
        () => resolvePeriod(PeriodPreset.custom, now: _now),
        throwsArgumentError,
      );
    });

    test('у каждого пресета есть подпись и подпись прошлого периода', () {
      for (final p in PeriodPreset.values) {
        expect(kPeriodPresetLabels[p], isNotNull, reason: '$p');
        expect(kPreviousPeriodLabels[p], isNotNull, reason: '$p');
      }
      expect(kPeriodPresets.length, 10);
    });
  });

  group('Предыдущий аналогичный период — календарно точный', () {
    String prev(PeriodPreset p, {DateTime? now, DateRange? custom}) => _r(
      previousPeriod(p, resolvePeriod(p, now: now ?? _now, custom: custom)),
    );

    test('день → предыдущий день', () {
      expect(prev(PeriodPreset.today), '2026-12-01..2026-12-01');
      expect(prev(PeriodPreset.yesterday), '2026-11-30..2026-11-30');
    });

    test('7/30 дней → столько же дней сразу перед', () {
      expect(prev(PeriodPreset.last7), '2026-11-19..2026-11-25');
      expect(prev(PeriodPreset.last30), '2026-10-04..2026-11-02');
    });

    test('неделя → прошлая неделя, прошлая → позапрошлая', () {
      expect(prev(PeriodPreset.thisWeek), '2026-11-23..2026-11-29');
      expect(prev(PeriodPreset.lastWeek), '2026-11-16..2026-11-22');
    });

    test('месяц → прошлый месяц ЦЕЛИКОМ, а не столько же дней', () {
      expect(prev(PeriodPreset.thisMonth), '2026-11-01..2026-11-30');
      expect(prev(PeriodPreset.lastMonth), '2026-10-01..2026-10-31');
    });

    test('март сравнивается со всем февралём (DateRange.previous — нет)', () {
      // Именно этот дефект закрывают пресеты: «тот же размер перед» для
      // марта (31 день) захватывал конец января.
      final march = resolvePeriod(
        PeriodPreset.thisMonth,
        now: DateTime(2026, 3, 15),
      );
      expect(
        _r(previousPeriod(PeriodPreset.thisMonth, march)),
        '2026-02-01..2026-02-28',
      );
      expect(_r(march.previous()), '2026-01-29..2026-02-28');
    });

    test('месяц на стыке лет и високосный февраль', () {
      expect(
        prev(PeriodPreset.thisMonth, now: DateTime(2027, 1, 20)),
        '2026-12-01..2026-12-31',
      );
      expect(
        prev(PeriodPreset.thisMonth, now: DateTime(2028, 3, 1)),
        '2028-02-01..2028-02-29',
      );
    });

    test('год → прошлый год', () {
      expect(prev(PeriodPreset.thisYear), '2025-01-01..2025-12-31');
    });

    test('произвольный → тот же размер сразу перед ним', () {
      final custom = DateRange(DateTime(2026, 12, 10), DateTime(2026, 12, 14));
      expect(
        prev(PeriodPreset.custom, custom: custom),
        '2026-12-05..2026-12-09',
      );
    });

    test('периоды встык: предыдущий кончается накануне начала текущего', () {
      for (final p in PeriodPreset.values) {
        final cur = resolvePeriod(
          p,
          now: _now,
          custom: DateRange(DateTime(2026, 11, 3), DateTime(2026, 11, 20)),
        );
        final before = previousPeriod(p, cur);
        final dayBefore = DateTime(
          cur.from.year,
          cur.from.month,
          cur.from.day - 1,
        );
        expect(before.toIso, DateRange.iso(dayBefore), reason: '$p');
      }
    });
  });

  group('PeriodSelection — подписи', () {
    test('месяц и год — словами', () {
      final s = PeriodSelection.of(PeriodPreset.thisMonth, now: _now);
      expect(s.presetLabel, 'Этот месяц');
      expect(s.label, 'декабрь 2026');
      // Декабрь идёт (2-е число): сравнение — с теми же днями ноября (D-4).
      expect(
        s.previousLabel,
        'те же дни прошлого месяца (01.11.2026 – 02.11.2026)',
      );
      // Прошлый месяц целиком в прошлом — с позапрошлым целиком, как раньше.
      expect(
        PeriodSelection.of(PeriodPreset.lastMonth, now: _now).previousLabel,
        'позапрошлый месяц (октябрь 2026)',
      );
      expect(
        PeriodSelection.of(PeriodPreset.thisYear, now: _now).label,
        '2026 год',
      );
    });

    test('день и произвольный — датами', () {
      expect(
        PeriodSelection.of(PeriodPreset.today, now: _now).label,
        'за 02.12.2026',
      );
      final s = PeriodSelection.custom(
        DateRange(DateTime(2026, 12, 10), DateTime(2026, 12, 14)),
        now: _now,
      );
      expect(s.label, 'за период 10.12.2026 – 14.12.2026');
      expect(
        s.previousLabel,
        'предыдущий период той же длины (05.12.2026 – 09.12.2026)',
      );
    });

    test('незаконченный период помечается: будущие дни — не нули', () {
      final month = PeriodSelection.of(PeriodPreset.thisMonth, now: _now);
      expect(month.endsAfter(_now), isTrue);
      final last = PeriodSelection.of(PeriodPreset.lastMonth, now: _now);
      expect(last.endsAfter(_now), isFalse);
    });

    test('равенство по пресету и датам', () {
      expect(
        PeriodSelection.of(PeriodPreset.today, now: _now),
        PeriodSelection.of(PeriodPreset.today, now: DateTime(2026, 12, 2, 9)),
      );
      // «Этот месяц» 2 и 3 декабря — тот же период, но прошлый у них разный:
      // без этого обновление после полуночи оставило бы устаревший отрезок.
      expect(
        PeriodSelection.of(PeriodPreset.thisMonth, now: _now),
        isNot(
          PeriodSelection.of(
            PeriodPreset.thisMonth,
            now: DateTime(2026, 12, 3, 9),
          ),
        ),
      );
    });
  });

  group('D-4: идущий период — с теми же прошедшими днями прошлого', () {
    String prev(PeriodPreset p, DateTime now, {DateRange? custom}) =>
        _r(PeriodSelection.of(p, now: now, custom: custom).previous);

    test('этот месяц 3 декабря — 1–3 ноября, словами', () {
      final now = DateTime(2026, 12, 3, 10);
      final s = PeriodSelection.of(PeriodPreset.thisMonth, now: now);
      expect(s.sameDays, isTrue);
      expect(_r(s.previous), '2026-11-01..2026-11-03');
      expect(s.versusLabel, 'к тем же дням прошлого месяца');
      expect(s.previousLabel, contains('те же дни прошлого месяца'));
    });

    test('эта неделя в четверг — прошлая пн–чт', () {
      // 03.12.2026 — четверг; неделя 30.11–06.12.
      final now = DateTime(2026, 12, 3, 10);
      expect(prev(PeriodPreset.thisWeek, now), '2026-11-23..2026-11-26');
      expect(
        PeriodSelection.of(PeriodPreset.thisWeek, now: now).versusLabel,
        'к тем же дням прошлой недели',
      );
    });

    test('31 марта — весь февраль, не «3 марта»', () {
      expect(
        prev(PeriodPreset.thisMonth, DateTime(2026, 3, 31)),
        '2026-02-01..2026-02-28',
      );
      expect(
        prev(PeriodPreset.thisMonth, DateTime(2026, 3, 15)),
        '2026-02-01..2026-02-15',
      );
    });

    test('год — по числу и месяцу, високосный год не сдвигает день', () {
      expect(
        prev(PeriodPreset.thisYear, DateTime(2026, 12, 3)),
        '2025-01-01..2025-12-03',
      );
      // 2028 — високосный: сдвиг на число дней дал бы 4 декабря 2027.
      expect(
        prev(PeriodPreset.thisYear, DateTime(2028, 12, 3)),
        '2027-01-01..2027-12-03',
      );
      expect(
        prev(PeriodPreset.thisYear, DateTime(2028, 2, 29)),
        '2027-01-01..2027-02-28',
      );
    });

    test('произвольный идущий — те же дни предыдущего отрезка', () {
      final s = PeriodSelection.custom(
        DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 20)),
        now: DateTime(2026, 12, 2),
      );
      expect(s.sameDays, isTrue);
      // Предыдущий той же длины — 11.11–30.11; прошло 2 дня → 11–12.11.
      expect(_r(s.previous), '2026-11-11..2026-11-12');
    });

    test('период целиком в прошлом или «до сегодня» — прошлый целиком', () {
      final now = DateTime(2026, 12, 3, 10);
      expect(prev(PeriodPreset.lastMonth, now), '2026-10-01..2026-10-31');
      expect(prev(PeriodPreset.today, now), '2026-12-02..2026-12-02');
      expect(prev(PeriodPreset.last7, now), '2026-11-20..2026-11-26');
      for (final p in <PeriodPreset>[
        PeriodPreset.lastMonth,
        PeriodPreset.today,
        PeriodPreset.last7,
        PeriodPreset.lastWeek,
      ]) {
        final s = PeriodSelection.of(p, now: now);
        expect(s.sameDays, isFalse, reason: '$p');
        expect(s.versusLabel, 'к прошлому', reason: '$p');
      }
      // Период целиком в будущем — прошедших дней в нём нет.
      final future = PeriodSelection.custom(
        DateRange(DateTime(2026, 12, 10), DateTime(2026, 12, 14)),
        now: now,
      );
      expect(future.sameDays, isFalse);
      expect(_r(future.previous), '2026-12-05..2026-12-09');
    });
  });
}
