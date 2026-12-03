import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/trend.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/fibroscan/domain/fibroscan_record.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisRecord _panel(
  String date,
  List<AnalysisValue> values, {
  String type = 'ОАК (панель)',
}) => AnalysisRecord(
  id: 'a-$date',
  fullName: 'Иванов',
  birthYear: 1980,
  analysisType: type,
  date: date,
  results: values,
);

AnalysisRecord _single(String date, String type, String? result) =>
    AnalysisRecord(
      id: 's-$date-$type',
      fullName: 'Иванов',
      birthYear: 1980,
      analysisType: type,
      date: date,
      result: result,
    );

FibroscanRecord _fibro(String date, {num? lsm, num? cap}) => FibroscanRecord(
  id: 'f-$date',
  fullName: 'Иванов',
  birthYear: 1980,
  date: date,
  diagnosis: 'ВГС',
  lsm: lsm,
  cap: cap,
);

void main() {
  group('buildTrendSeries — источники', () {
    test('панельные значения группируются по коду показателя', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _panel('2026-01-10', [
            const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 55),
          ]),
          _panel('2026-06-10', [
            const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 32),
          ]),
        ],
        fibroscans: const [],
      );
      final alt = series.firstWhere((s) => s.code == 'ALT');
      expect(alt.points.length, 2);
      expect(alt.hasDynamics, isTrue);
    });

    test('точки сортируются хронологически независимо от порядка записей', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _panel('2026-06-10', [
            const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 32),
          ]),
          _panel('2026-01-10', [
            const AnalysisValue(code: 'ALT', name: 'АЛТ', value: 55),
          ]),
        ],
        fibroscans: const [],
      );
      final alt = series.firstWhere((s) => s.code == 'ALT');
      expect(alt.points.first.dateIso, '2026-01-10');
      expect(alt.points.last.value, 32);
    });

    test('фиброскан даёт ряды LSM и CAP', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [
          _fibro('2025-01-01', lsm: 7.2, cap: 250),
          _fibro('2026-01-01', lsm: 9.8),
        ],
      );
      final lsm = series.firstWhere((s) => s.code == kTrendLsm);
      expect(lsm.points.length, 2);
      expect(lsm.unit, 'кПа');
      // CAP измерен один раз — ряд есть, но динамики нет.
      final cap = series.firstWhere((s) => s.code == kTrendCap);
      expect(cap.hasDynamics, isFalse);
    });

    test('исторические строковые результаты подхватываются числом', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _single('2025-01-01', 'АЛТ', '55'),
          _single('2025-06-01', 'АЛТ', '32,5 Ед/л'),
        ],
        fibroscans: const [],
      );
      final alt = series.firstWhere((s) => s.code == 'АЛТ');
      expect(alt.points.map((p) => p.value), [55, 32.5]);
    });

    test('нечисловые и пороговые результаты точками не становятся', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _single('2025-01-01', 'HBSAg маркер', 'положительно'),
          // «< 20 МЕ/мл» — это порог обнаружения, а не измерение: точка на
          // графике врала бы о вирусной нагрузке.
          _single('2025-02-01', 'ПЦР ВГС количество', '< 20'),
          _single('2025-03-01', 'АЛТ', null),
        ],
        fibroscans: const [],
      );
      expect(series, isEmpty);
    });
  });

  group('TrendSeries — динамика', () {
    test('delta и подпись изменения', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [
          _fibro('2025-01-01', lsm: 8.0),
          _fibro('2026-01-01', lsm: 10.0),
        ],
      ).first;
      expect(s.delta, 2.0);
      expect(s.deltaPercent, closeTo(25, 0.01));
      expect(s.deltaLabel, contains('+2'));
      expect(s.deltaLabel, contains('кПа'));
      expect(s.deltaLabel, contains('25%'));
    });

    test('без второго измерения динамики нет', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [_fibro('2025-01-01', lsm: 8.0)],
      ).first;
      expect(s.hasDynamics, isFalse);
      expect(s.delta, isNull);
      expect(s.deltaLabel, '');
    });

    test('нулевое предыдущее значение не даёт деления на ноль', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _single('2025-01-01', 'ПЦР', '0'),
          _single('2025-06-01', 'ПЦР', '1500'),
        ],
        fibroscans: const [],
      ).first;
      expect(s.delta, 1500);
      expect(s.deltaPercent, isNull);
      expect(s.deltaLabel, isNot(contains('%')));
    });

    test('равные значения — «без изменений»', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [
          _fibro('2025-01-01', lsm: 8.0),
          _fibro('2026-01-01', lsm: 8.0),
        ],
      ).first;
      expect(s.deltaLabel, 'без изменений');
      expect(s.minValue, s.maxValue);
    });

    test('min/max по ряду', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: const [],
        fibroscans: [
          _fibro('2025-01-01', lsm: 8.0),
          _fibro('2025-06-01', lsm: 14.5),
          _fibro('2026-01-01', lsm: 11.0),
        ],
      ).first;
      expect(s.minValue, 8.0);
      expect(s.maxValue, 14.5);
      expect(s.last!.value, 11.0);
      expect(s.previous!.value, 14.5);
    });
  });

  group('Порядок рядов', () {
    test('профильные показатели центра идут первыми', () {
      final series = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _panel('2026-01-01', const [
            AnalysisValue(code: 'BASO_PCT', name: 'Базофилы', value: 0.5),
            AnalysisValue(code: 'ALT', name: 'АЛТ', value: 40),
          ]),
        ],
        fibroscans: [_fibro('2026-01-01', lsm: 9)],
      );
      expect(series.first.code, kTrendLsm);
      expect(series[1].code, 'ALT');
      expect(series.last.code, 'BASO_PCT');
    });
  });

  group('Флаги на точках', () {
    test('флаг измерения переносится в точку графика', () {
      final s = buildTrendSeries(
        labWorkflow: false,
        analyses: [
          _panel('2026-01-01', const [
            AnalysisValue(
              code: 'PLT',
              name: 'Тромбоциты',
              value: 40,
              flag: kFlagCriticalLow,
            ),
          ]),
          _panel('2026-06-01', const [
            AnalysisValue(
              code: 'PLT',
              name: 'Тромбоциты',
              value: 200,
              flag: kFlagNormal,
            ),
          ]),
        ],
        fibroscans: const [],
      ).first;
      expect(s.points.first.flag, kFlagCriticalLow);
      expect(s.points.last.flag, kFlagNormal);
    });
  });
}
