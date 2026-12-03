import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';

/// Движок отчётов, ТЗ «KPI по услугам» этап 2: граница в САМОЙ ячейке.
///
/// До отчёта 15 «не менее» жило только в итоге колонки, а «не более» не
/// было вовсе. Вклад услуги с неоценённой частью нормы — верхняя граница; её
/// обязаны напечатать все, кто печатает ячейку (таблица, карточка, Excel,
/// PDF), и итог — не растворить её в «точной» сумме.

String _n(String s) => s.replaceAll(' ', ' ').replaceAll(' ', ' ');

const ReportColumn _name = ReportColumn('name', 'Услуга', primary: true);
const ReportColumn _money = ReportColumn(
  'v',
  'Вклад, сом',
  type: ReportValueType.money,
  summable: true,
);
const ReportColumn _blank = ReportColumn(
  'b',
  'Процент, сом',
  type: ReportValueType.money,
  summable: true,
  unknownBlanksTotal: true,
);

ReportRow _r(String id, Object? v, {Object? b}) => ReportRow(
  id: id,
  values: <String, Object?>{'name': 'Услуга $id', 'v': v, 'b': b},
);

ReportTotals _totals(List<ReportRow> rows, {Set<String> partial = const {}}) =>
    totalsOf(rows, const <ReportColumn>[
      _name,
      _money,
      _blank,
    ], partialColumns: partial);

void main() {
  group('ячейка-граница', () {
    test('печатается с оговоркой у самого числа', () {
      expect(
        _n(formatReportValue(const ReportBound.atMost(46190), _money)),
        'не более 46 190',
      );
      expect(
        _n(
          formatReportValue(
            const ReportBound.atLeast(1360),
            _money,
            currency: true,
          ),
        ),
        'не менее 1 360 сом',
      );
      expect(
        formatReportValue(const ReportUnknown('нет норм'), _money),
        'нет норм',
      );
      expect(reportNumericOf(const ReportBound.atMost(5)), 5);
      expect(reportNumericOf(const ReportUnknown('x')), isNull);
    });

    test('сортировка: граница — своим числом, слово — в конце в обе '
        'стороны', () {
      final values = <Object?>[
        const ReportUnknown('нет норм'),
        300,
        const ReportBound.atMost(500),
        null,
        100,
      ];
      final desc = List<Object?>.of(values)
        ..sort((a, b) => compareReportValues(a, b, ascending: false));
      expect(desc.take(3), <Object?>[const ReportBound.atMost(500), 300, 100]);
      final asc = List<Object?>.of(values)
        ..sort((a, b) => compareReportValues(a, b));
      expect(asc.take(3), <Object?>[100, 300, const ReportBound.atMost(500)]);
      expect(asc.skip(3).every((v) => v == null || v is ReportUnknown), isTrue);
    });

    test('поиск находит слово и число границы', () {
      final r = _r(
        'a',
        const ReportBound.atMost(46190),
        b: const ReportUnknown('скрыто правами'),
      );
      const cols = <ReportColumn>[_name, _money, _blank];
      expect(reportRowMatches(r, cols, 'скрыто'), isTrue);
      expect(reportRowMatches(r, cols, '46190'), isTrue);
    });
  });

  group('итог колонки', () {
    test('точные + «не более» — «не более» суммы', () {
      final t = _totals(<ReportRow>[
        _r('a', 100, b: 1),
        _r('b', const ReportBound.atMost(50), b: 1),
      ]);
      expect(t['v'], 150);
      expect(t.isUpper('v'), isTrue);
      expect(t.isPartial('v'), isFalse);
      expect(formatReportTotal(t, _money), 'не более 150');
    });

    test('точные + «не менее» — «не менее» (как прежде)', () {
      final t = _totals(<ReportRow>[
        _r('a', 100),
        _r('b', const ReportBound.atLeast(50)),
      ]);
      expect(t['v'], 150);
      expect(t.isPartial('v'), isTrue);
      expect(t.isUpper('v'), isFalse);
      expect(formatReportTotal(t, _money), 'не менее 150');
    });

    test('«не менее» и «не более» в одной колонке — «—»: не ограничено', () {
      final t = _totals(<ReportRow>[
        _r('a', const ReportBound.atLeast(10)),
        _r('b', const ReportBound.atMost(20)),
      ]);
      expect(t['v'], isNull);
      expect(formatReportTotal(t, _money), '—');
    });

    test('«не более» в колонке неполного раздела — «—»', () {
      final t = _totals(
        <ReportRow>[_r('a', 100), _r('b', const ReportBound.atMost(20))],
        partial: <String>{'v'},
      );
      expect(t['v'], isNull);
    });

    test('неизвестная строка: обычная колонка — «не менее», колонка '
        'unknownBlanksTotal — «—»', () {
      final t = _totals(<ReportRow>[
        _r('a', 100, b: 10),
        _r('b', null, b: null),
        _r('c', const ReportUnknown('нет норм'), b: const ReportUnknown('x')),
      ]);
      expect(t['v'], 100);
      expect(t.isPartial('v'), isTrue);
      expect(t['b'], isNull);
      expect(formatReportTotal(t, _blank), '—');
    });

    test('прежние колонки без границ считаются как раньше', () {
      final t = _totals(<ReportRow>[_r('a', 100), _r('b', 50)]);
      expect(t['v'], 150);
      expect(t.partial, isEmpty);
      expect(t.upper, isEmpty);
    });
  });

  group('выгрузка', () {
    ReportExportMeta meta({List<ReportFigure> summary = const []}) =>
        ReportExportMeta(
          title: '15. Прибыльность услуг',
          clinic: 'Цадмир',
          period: 'декабрь 2026',
          generatedAt: DateTime(2026, 12, 31),
          generatedBy: 'Главбух',
          summary: summary,
        );

    List<List<String>> sheet(ReportTable t, ReportExportMeta m, String name) {
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(t, m));
      return <List<String>>[
        for (final row in book.tables[name]!.rows)
          <String>[for (final c in row) _n(c?.value?.toString() ?? '')],
      ];
    }

    test('Excel: граница — текстом с оговоркой, итог — с пометкой «не '
        'более»', () {
      final data = ReportData(
        columns: const <ReportColumn>[_name, _money],
        rows: <ReportRow>[
          _r('a', 100),
          _r('b', const ReportBound.atMost(46190)),
        ],
      );
      final t = buildReportTable(data, const ReportViewState());
      final rows = sheet(t, meta(), safeSheetName('15. Прибыльность услуг'));
      expect(rows.any((r) => r.contains('не более 46 190')), isTrue);
      final total = rows.firstWhere(
        (r) => r.isNotEmpty && r.first.startsWith('ИТОГО'),
      );
      // Колонка «Пометки» появилась ради итога-границы.
      expect(rows.any((r) => r.contains('Пометки')), isTrue);
      expect(total.last, contains('не более'));
      expect(total.last, contains('Вклад, сом'));
    });

    test('шапка: цифра-граница и цифра по неполным данным — с оговоркой', () {
      final data = ReportData(
        columns: const <ReportColumn>[_name, _money],
        rows: <ReportRow>[_r('a', 1)],
      );
      final t = buildReportTable(data, const ReportViewState());
      final params = sheet(
        t,
        meta(
          summary: const <ReportFigure>[
            ReportFigure('Вклад всех услуг', 46190, atMost: true),
            ReportFigure(
              'Уникальных пациентов',
              6,
              type: ReportValueType.number,
              partial: true,
            ),
            ReportFigure('Маржинальность', null, type: ReportValueType.percent),
          ],
        ),
        kReportParamsSheet,
      );
      String valueOf(String label) =>
          params.firstWhere((r) => r.first == label)[1];
      expect(valueOf('Вклад всех услуг'), 'не более 46 190 сом');
      // Раньше выгрузка печатала «6» — точнее, чем экран («не менее 6»).
      expect(valueOf('Уникальных пациентов'), 'не менее 6');
      expect(valueOf('Маржинальность'), '—');
    });

    test('текст цифры: «не посчитано», «не менее», «не более»', () {
      expect(reportFigureText(const ReportFigure('x', null)), 'не посчитано');
      expect(
        _n(reportFigureText(const ReportFigure('x', 1500, atMost: true))),
        'не более 1 500 сом',
      );
      expect(
        reportFigureText(
          const ReportFigure('x', 79, type: ReportValueType.percent),
        ),
        '79 %',
      );
    });
  });

  group('карточки телефона', () {
    const contribution = ReportColumn(
      'contribution',
      'Вклад, сом',
      type: ReportValueType.money,
      summable: true,
      unknownBlanksTotal: true,
    );
    const net = ReportColumn(
      'net',
      'Чистая выручка, сом',
      type: ReportValueType.money,
      summable: true,
    );
    const cols = <ReportColumn>[_name, net, contribution];
    final s = reportCardSummaryFor('service_kpi')!;

    test('главная сумма — граница с оговоркой; у остатка — выручка', () {
      const r = ReportRow(
        id: 'pcr',
        values: <String, Object?>{
          'name': 'ПЦР',
          'net': 2000,
          'contribution': ReportBound.atMost(1600),
        },
      );
      final main = reportCardMainColumn(r, cols, s)!;
      expect(main.key, 'contribution');
      expect(_n(reportCardMainText(r, main, s)), 'не более 1 600 сом');
      const rest = ReportRow(
        id: '~unlinked',
        values: <String, Object?>{'name': 'Не разложено по прайсу', 'net': 300},
      );
      expect(reportCardMainColumn(rest, cols, s)!.key, 'net');
    });

    test('итог карточкой — «не более»', () {
      final t = totalsOf(<ReportRow>[
        const ReportRow(
          id: 'a',
          values: <String, Object?>{
            'name': 'a',
            'net': 2000,
            'contribution': ReportBound.atMost(1600),
          },
        ),
      ], cols);
      expect(
        _n(formatReportTotal(t, contribution, currency: true)),
        'не более 1 600 сом',
      );
      expect(t.isUpper('contribution'), isTrue);
    });
  });
}
