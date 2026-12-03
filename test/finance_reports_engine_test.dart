import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

/// Движок отчётов: поиск, сортировка, группировка, итоги — и выгрузка
/// ровно того, что на экране.

const List<ReportColumn> _cols = <ReportColumn>[
  ReportColumn('day', 'День', type: ReportValueType.date),
  ReportColumn('who', 'Кассир', groupable: true, primary: true),
  ReportColumn(
    'sum',
    'Сумма, сом',
    type: ReportValueType.money,
    summable: true,
  ),
  ReportColumn(
    'qty',
    'Количество',
    type: ReportValueType.number,
    summable: true,
  ),
  ReportColumn('avg', 'Средняя, сом', type: ReportValueType.money),
];

ReportRow _row(
  String id,
  String day,
  String who,
  num? sum, {
  int qty = 1,
  bool voided = false,
  List<String> marks = const <String>[],
  bool sumApplies = true,
}) => ReportRow(
  id: id,
  values: <String, Object?>{
    'day': day,
    'who': who,
    if (sumApplies) 'sum': sum,
    'qty': qty,
    'avg': sum,
  },
  voided: voided,
  voidReason: voided ? 'Введён дважды' : null,
  marks: marks,
);

final ReportData _data = ReportData(
  columns: _cols,
  rows: <ReportRow>[
    _row('r1', '2026-12-02', 'Анна', 1500),
    _row('r2', '2026-12-01', 'Борис', 12500, qty: 3),
    _row('r3', '2026-12-03', 'Анна', 300, voided: true),
    _row('r4', '2026-12-03', 'Борис', 700, marks: <String>['старая схема']),
    _row('r5', '2026-12-04', 'Вера', 200.5),
  ],
  warnings: const <String>['«Расходы»: прочитаны не все документы периода.'],
);

List<String> _ids(ReportTable t) => t.rows.map((r) => r.id).toList();

void main() {
  group('итоги', () {
    test('погашенное видно, но в итог не входит', () {
      final t = buildReportTable(_data, const ReportViewState());
      expect(t.rowCount, 5);
      expect(t.totals['sum'], 1500 + 12500 + 700 + 200.5);
      expect(t.totals['qty'], 6);
      expect(t.totals.count, 4);
      expect(t.totals.voidedCount, 1);
      // Средняя не суммируется: сумма средних — не средняя.
      expect(t.totals.values.containsKey('avg'), isFalse);
    });

    test('неизвестное значение — итог «не менее», а не молчаливый ноль', () {
      final d = ReportData(
        columns: _cols,
        rows: <ReportRow>[
          _row('a', '2026-12-01', 'Анна', 100),
          _row('b', '2026-12-01', 'Анна', null),
        ],
      );
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals['sum'], 100);
      expect(t.totals.isPartial('sum'), isTrue);
      expect(formatReportTotal(t.totals, _cols[2]), 'не менее 100');
      final allUnknown = buildReportTable(
        ReportData(
          columns: _cols,
          rows: <ReportRow>[_row('b', '2026-12-01', 'Анна', null)],
        ),
        const ReportViewState(),
      );
      expect(allUnknown.totals['sum'], isNull);
      expect(formatReportTotal(allUnknown.totals, _cols[2]), '—');
    });

    test('неприменимая колонка не делает итог неполным', () {
      final d = ReportData(
        columns: _cols,
        rows: <ReportRow>[
          _row('a', '2026-12-01', 'Анна', 100),
          _row('b', '2026-12-01', 'Анна', null, sumApplies: false),
        ],
      );
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals['sum'], 100);
      expect(t.totals.isPartial('sum'), isFalse);
      expect(reportCellText(d.rows[1], _cols[2]), '');
      expect(reportCellText(_row('c', '', '', null), _cols[2]), '—');
    });

    test('тыйыны без хвостов двоичной арифметики', () {
      final d = ReportData(
        columns: _cols,
        rows: <ReportRow>[
          _row('a', '2026-12-01', 'А', 0.1),
          _row('b', '2026-12-01', 'А', 0.2),
        ],
      );
      expect(buildReportTable(d, const ReportViewState()).totals['sum'], 0.3);
    });
  });

  group('сортировка', () {
    test('по сумме по убыванию, неизвестное — в конце', () {
      final d = ReportData(
        columns: _cols,
        rows: <ReportRow>[..._data.rows, _row('x', '2026-12-05', 'Галя', null)],
      );
      final t = buildReportTable(
        d,
        const ReportViewState(sortKey: 'sum', ascending: false),
      );
      expect(_ids(t), <String>['r2', 'r1', 'r4', 'r3', 'r5', 'x']);
    });

    test('по дате по возрастанию; равные — в исходном порядке', () {
      final t = buildReportTable(_data, const ReportViewState(sortKey: 'day'));
      expect(_ids(t), <String>['r2', 'r1', 'r3', 'r4', 'r5']);
    });

    test('ReportText сортируется по ключу, а не по подписи', () {
      const col = ReportColumn('w', 'Неделя');
      final d = ReportData(
        columns: const <ReportColumn>[col],
        rows: <ReportRow>[
          const ReportRow(
            id: 'b',
            values: <String, Object?>{
              'w': ReportText('30.11 – 06.12', sortKey: '2026-11-30'),
            },
          ),
          const ReportRow(
            id: 'a',
            values: <String, Object?>{
              'w': ReportText('07.12 – 13.12', sortKey: '2026-12-07'),
            },
          ),
        ],
      );
      final t = buildReportTable(d, const ReportViewState(sortKey: 'w'));
      expect(_ids(t), <String>['b', 'a']);
    });

    test('первое нажатие на денежную колонку — крупное сверху', () {
      final s = const ReportViewState().toggleSort(_cols[2]);
      expect(s.sortKey, 'sum');
      expect(s.ascending, isFalse);
      expect(s.toggleSort(_cols[2]).ascending, isTrue);
      expect(const ReportViewState().toggleSort(_cols[1]).ascending, isTrue);
    });
  });

  group('поиск', () {
    ReportTable find(String q) =>
        buildReportTable(_data, ReportViewState(query: q));

    test('по тексту без учёта регистра; итог — по найденным', () {
      final t = find('анна');
      expect(_ids(t), <String>['r1', 'r3']);
      expect(t.totals['sum'], 1500);
      expect(t.sourceCount, 5);
      expect(t.isFiltered, isTrue);
    });

    test('сумму ищут так, как диктуют: «12 500», «12500», «200,5»', () {
      expect(_ids(find('12 500')), <String>['r2']);
      expect(_ids(find('12500')), <String>['r2']);
      expect(_ids(find('200,5')), <String>['r5']);
    });

    test('дату — как на экране, пометки и «погашено» — тоже', () {
      expect(_ids(find('03.12')), <String>['r3', 'r4']);
      expect(_ids(find('старая')), <String>['r4']);
      expect(_ids(find('погашено')), <String>['r3']);
    });
  });

  group('группировка', () {
    test('подытоги по группе, погашенное вне подытога', () {
      final t = buildReportTable(_data, const ReportViewState(groupKey: 'who'));
      final kinds = t.lines.map((l) => l.kind).toList();
      expect(kinds.first, ReportLineKind.group);
      final subs = <String, num?>{
        for (final l in t.lines.where((l) => l.kind == ReportLineKind.subtotal))
          l.label!: l.totals!['sum'],
      };
      expect(subs, <String, num?>{'Анна': 1500, 'Борис': 13200, 'Вера': 200.5});
      expect(subs.values.fold<num>(0, (s, v) => s + v!), t.totals['sum']);
    });

    test('порядок групп — по алфавиту, обратный при сортировке по ней', () {
      List<String> groups(ReportViewState v) => buildReportTable(_data, v).lines
          .where((l) => l.kind == ReportLineKind.group)
          .map((l) => l.label!)
          .toList();
      expect(groups(const ReportViewState(groupKey: 'who')), <String>[
        'Анна',
        'Борис',
        'Вера',
      ]);
      expect(
        groups(
          const ReportViewState(
            groupKey: 'who',
            sortKey: 'who',
            ascending: false,
          ),
        ),
        <String>['Вера', 'Борис', 'Анна'],
      );
    });
  });

  group('фильтры', () {
    const f = ReportFilter(
      key: 'staff',
      label: 'Кассир',
      options: <ReportFilterOption>[ReportFilterOption('k1', 'Анна')],
    );
    test('исчезнувший вариант сбрасывает фильтр, а не отсекает всё', () {
      expect(f.valueOf(const <String, String?>{'staff': 'k1'}), 'k1');
      expect(f.valueOf(const <String, String?>{'staff': 'kX'}), isNull);
      expect(f.labelOf(null), 'Все');
    });
    test('обязательный выбор возвращается к значению по умолчанию', () {
      const view = ReportFilter(
        key: 'view',
        label: 'Разрез',
        defaultValue: 'day',
        options: <ReportFilterOption>[
          ReportFilterOption('day', 'По дням'),
          ReportFilterOption('week', 'По неделям'),
        ],
      );
      expect(view.isChoice, isTrue);
      expect(view.valueOf(const <String, String?>{}), 'day');
      expect(view.valueOf(const <String, String?>{'view': 'year'}), 'day');
    });
  });

  test('формат: «—» вместо пустого, минус — знаком минус', () {
    expect(formatReportValue(null, _cols[2]), '—');
    expect(reportMoney(-1200, signed: true), '−1 200');
    expect(reportMoney(1200, signed: true, currency: true), '+1 200 сом');
    expect(formatReportValue('2026-12-03', _cols[0]), '03.12.2026');
    expect(
      formatReportValue(
        12.5,
        const ReportColumn('p', 'Доля', type: ReportValueType.percent),
      ),
      '12,5 %',
    );
  });

  group('выгрузка — ровно то, что на экране', () {
    final meta = ReportExportMeta(
      title: '2. Расходы',
      clinic: 'Цадмир',
      period: 'декабрь 2026',
      generatedAt: DateTime(2026, 12, 3, 14, 5),
      generatedBy: 'Главный бухгалтер',
      filters: const <(String, String)>[('Поиск', '«анна»')],
      warnings: _data.warnings,
    );

    test('книга Excel: лист отчёта и «Параметры», числа — числами', () {
      final table = buildReportTable(
        _data,
        const ReportViewState(groupKey: 'who'),
      );
      final bytes = encodeReportWorkbook(table, meta);
      final book = xls.Excel.decodeBytes(bytes);
      expect(book.tables.keys.toSet(), <String>{
        safeSheetName(meta.title),
        kReportParamsSheet,
      });
      final sheet = book.tables[safeSheetName(meta.title)]!;
      final cells = <String>[
        for (final row in sheet.rows)
          for (final c in row)
            if (c?.value != null) c!.value.toString(),
      ];
      expect(cells, contains('Цадмир'));
      expect(cells, contains('2. Расходы'));
      expect(
        cells.any((c) => c.startsWith('ВНИМАНИЕ: данные неполные')),
        isTrue,
      );
      expect(cells, contains('Сумма, сом'));
      expect(cells, contains('Итого: Анна'));
      expect(cells.any((c) => c.startsWith('ИТОГО')), isTrue);
      expect(cells.any((c) => c.startsWith('ПОГАШЕНО')), isTrue);
      // Деньги — числом, чтобы Excel мог их сложить.
      final numbers = <num>[
        for (final row in sheet.rows)
          for (final c in row)
            if (c?.value is xls.DoubleCellValue)
              (c!.value as xls.DoubleCellValue).value
            else if (c?.value is xls.IntCellValue)
              (c!.value as xls.IntCellValue).value,
      ];
      expect(numbers, contains(12500));
      expect(numbers, contains(1500 + 12500 + 700 + 200.5));

      final params = book.tables[kReportParamsSheet]!;
      final p = <String>[
        for (final row in params.rows)
          for (final c in row)
            if (c?.value != null) c!.value.toString(),
      ];
      expect(p, contains('декабрь 2026'));
      expect(p, contains('Главный бухгалтер'));
      expect(p, contains('«анна»'));
      expect(p, contains('НЕПОЛНЫЕ — см. ниже'));
      expect(p, contains(_data.warnings.single));
    });

    test('поиск сужает выгрузку: в книге только найденное', () {
      final table = buildReportTable(
        _data,
        const ReportViewState(query: 'борис'),
      );
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, meta));
      final cells = <String>[
        for (final row in book.tables[safeSheetName(meta.title)]!.rows)
          for (final c in row)
            if (c?.value != null) c!.value.toString(),
      ];
      expect(cells, contains('Борис'));
      expect(cells, isNot(contains('Анна')));
      expect(cells, isNot(contains('Вера')));
    });

    test('PDF собирается: много строк — много страниц, без сбоя', () async {
      final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
      final font = pw.Font.ttf(ByteData.view(bytes.buffer));
      final many = ReportData(
        columns: _cols,
        rows: <ReportRow>[
          for (var i = 0; i < 260; i++)
            _row(
              'r$i',
              '2026-12-${(i % 28 + 1).toString().padLeft(2, '0')}',
              i.isEven ? 'Анна' : 'Борис',
              100 + i,
              voided: i % 50 == 0,
            ),
        ],
      );
      final pdf = await buildReportPdf(
        table: buildReportTable(many, const ReportViewState(groupKey: 'who')),
        meta: meta,
        brand: PdfBrand.fallback,
        font: font,
      );
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
      expect(pdf.length, greaterThan(5000));
    });

    test('имя листа и файла без запрещённых символов', () {
      expect(safeSheetName('13. Финансовые операции (реестр)').length, 31);
      expect(safeSheetName('a/b:c?'), 'a b c');
      expect(
        reportFileName('1. Доходы', '2026-12-01', '2026-12-31'),
        'Отчёт_1_Доходы_2026-12-01_2026-12-31',
      );
    });
  });
}
