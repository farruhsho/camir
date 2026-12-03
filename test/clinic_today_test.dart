import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/day_rollover.dart';
import 'package:cadmir/features/encounters/data/encounters_repository.dart';
import 'package:cadmir/features/orders/data/orders_repository.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Сегодня» приёма, врачебного приёма и назначения — по Бишкеку (UTC+6).
///
/// ЗАЧЕМ. У этих трёх документов было по своей копии «сегодня» по поясу
/// УСТРОЙСТВА (docs/ibn_sina/PLAN.md, фаза 0; audit/architecture.md §9.3).
/// Компьютер с чужим поясом около полуночи по Бишкеку датировал приём
/// соседним днём: пациент выпадал из списка «Сегодня» и с табло, талон
/// брался из очереди чужого дня. Тесты подают МОМЕНТ (UTC), поэтому их
/// результат не зависит от пояса машины, на которой их гоняют, — ровно то
/// свойство, которого не было у прежнего кода.
///
/// День ДЕНЕЖНОГО документа остаётся местным днём устройства намеренно
/// (`localTodayIso`, согласован с окнами правил) — последний тест держит и
/// это, чтобы «наведение порядка» не перевело кассу на Бишкек молча.
void main() {
  group('clinicTodayIso — сутки по Бишкеку', () {
    test('полночь по Бишкеку — 18:00 UTC', () {
      expect(
        clinicTodayIso(DateTime.utc(2026, 12, 3, 17, 59, 59)),
        '2026-12-03',
      );
      expect(clinicTodayIso(DateTime.utc(2026, 12, 3, 18)), '2026-12-04');
    });

    test('утро по Бишкеку — ещё вчера по UTC', () {
      // 05:30 по Бишкеку 4-го = 23:30 UTC 3-го: компьютер с поясом UTC
      // датировал бы приём третьим числом.
      expect(clinicTodayIso(DateTime.utc(2026, 12, 3, 23, 30)), '2026-12-04');
    });

    test('граница месяца и года', () {
      expect(clinicTodayIso(DateTime.utc(2026, 11, 30, 18)), '2026-12-01');
      expect(clinicTodayIso(DateTime.utc(2026, 12, 31, 17, 59)), '2026-12-31');
      expect(clinicTodayIso(DateTime.utc(2026, 12, 31, 18)), '2027-01-01');
    });

    test('момент в местном времени машины даёт тот же день', () {
      // Пояс машины, на которой идёт тест, неизвестен — и не должен влиять.
      final at = DateTime.utc(2026, 12, 3, 18, 30).toLocal();
      expect(clinicTodayIso(at), '2026-12-04');
    });

    test('совпадает с clinicToday', () {
      final at = DateTime.utc(2026, 2, 28, 19);
      final d = clinicToday(at);
      expect(clinicTodayIso(at), '2026-03-01');
      expect(DateTime.utc(d.year, d.month, d.day), DateTime.utc(2026, 3, 1));
    });
  });

  group('приём, врачебный приём и назначение датируются по Бишкеку', () {
    final instants = <DateTime>[
      DateTime.utc(2026, 12, 3, 17, 59, 59), // 23:59:59 по Бишкеку
      DateTime.utc(2026, 12, 3, 18), // 00:00 по Бишкеку, 4-е
      DateTime.utc(2026, 12, 3, 23, 30), // 05:30 по Бишкеку, 4-е
      DateTime.utc(2026, 12, 4, 3), // 09:00 по Бишкеку, 4-е
    ];
    for (final at in instants) {
      test('в момент $at', () {
        final want = clinicTodayIso(at);
        expect(VisitRepository.todayIso(at), want, reason: 'visits.day');
        expect(EncountersRepository.todayIso(at), want, reason: 'encounters');
        expect(OrdersRepository.todayIso(at), want, reason: 'orders.day');
        // День смены кассы — тоже бишкекский: приём, записанный в 00:10, и
        // смена, открытая в 00:10, принадлежат одним суткам.
        expect(shiftOpenDayIso(at), want, reason: 'день смены');
      });
    }
  });

  test('смена суток по Бишкеку сбрасывает дневные срезы', () {
    // DayRolloverGuard пересоздаёт подписки «за сегодня», когда меняется
    // ключ. Ключ только по дню устройства у машины с поясом UTC держал бы
    // список приёмов на вчерашнем бишкекском дне ещё шесть часов.
    final before = dayRolloverKey(DateTime.utc(2026, 12, 3, 17, 59));
    final after = dayRolloverKey(DateTime.utc(2026, 12, 3, 18, 1));
    expect(before.split('|').last, '2026-12-03');
    expect(after.split('|').last, '2026-12-04');
    expect(after, isNot(before));
  });

  test('смена суток устройства тоже сбрасывает (деньги — местным днём)', () {
    final before = dayRolloverKey(DateTime(2026, 12, 3, 23, 59));
    final after = dayRolloverKey(DateTime(2026, 12, 4, 0, 1));
    expect(before.split('|').first, '2026-12-03');
    expect(after.split('|').first, '2026-12-04');
    expect(after, isNot(before));
  });

  test('денежный документ по-прежнему датируется местным днём устройства', () {
    // localTodayIso берёт поля МЕСТНОГО времени: 23:30 по часам машины — это
    // её сегодняшний день, как бы ни шли сутки в Бишкеке. Окна правил
    // (isCurrentDay, dayFromShift) рассчитаны именно на это.
    expect(localTodayIso(DateTime(2026, 12, 3, 23, 30)), '2026-12-03');
    expect(localTodayIso(DateTime(2026, 12, 4, 0, 30)), '2026-12-04');
  });

  test(
    'в репозиториях приёма, врачебного приёма и назначения нет дня по часам устройства',
    () {
      // Сторож «за сегодня» (clinic_query_guard_test) смотрит только ЗАПРОСЫ
      // по дню. День при ЗАПИСИ (visits.day, номер талона __queue-<день>,
      // encounters.day, orders.day) берётся в этих трёх файлах из todayIso(),
      // а тот — из clinicTodayIso. Новая строка с днём по часам устройства в
      // том же файле (isoToday, localTodayIso, DateTime.now()) снова датировала
      // бы приём соседним днём на машине с чужим поясом — найдено проверкой
      // фазы 0 как непокрытое.
      const files = <String>[
        'lib/features/visits/data/visit_repository.dart',
        'lib/features/encounters/data/encounters_repository.dart',
        'lib/features/orders/data/orders_repository.dart',
      ];
      final device = RegExp(
        r'\b(isoToday|localTodayIso)\s*\(|\bDateTime\.now\s*\(',
      );
      for (final f in files) {
        final code = File(f).readAsStringSync();
        final bad = device
            .allMatches(code)
            .map(
              (m) =>
                  '${'\n'.allMatches(code.substring(0, m.start)).length + 1}',
            )
            .toList();
        expect(
          bad,
          isEmpty,
          reason:
              '$f, строки $bad: день по часам устройства. Берите todayIso() '
              'этого репозитория (= clinicTodayIso).',
        );
        expect(
          code,
          contains(
            'static String todayIso([DateTime? now]) => clinicTodayIso(now);',
          ),
          reason: '$f: todayIso больше не делегирует clinicTodayIso',
        );
      }
    },
  );
}
