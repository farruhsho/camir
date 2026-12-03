import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart'
    show
        kReportCardSummaries,
        reportCardTotalColumn,
        reportCardTotalFigureTexts;
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_service_kpi.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_kpi.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'report_visuals_helpers.dart';

/// ТЗ «KPI по услугам», этап 2: отчёт 15 «Прибыльность услуг».
///
/// Что держат эти тесты:
///  * пример ТЗ §1 (УЗИ печени) даёт ровно 58 500 / 1 360 / 10 950 /
///    46 190 / 1 155 / 79 %;
///  * каждая строка таблицы ТЗ §2 — своим тестом: значение, слово на
///    экране, пометка в Excel;
///  * чистая выручка отчёта 15 — та же, что «За вычетом возвратов» отчёта
///    10 (одна база);
///  * неточное — границей («не менее» / «не более»), неизвестное — «—» или
///    словом, никогда не нулём;
///  * сравнение с прошлым периодом — по service_id.

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);
final DateRange _prevRange = DateRange(
  DateTime(2026, 11, 1),
  DateTime(2026, 11, 30),
);
final DateTime _today = DateTime(2027, 1, 5, 12);

String _iso(int month, int day) =>
    '2026-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

PaymentItem _item(String? svc, num price, {String? doc, String? name}) =>
    PaymentItem(
      service: name ?? 'Услуга $svc',
      price: price,
      serviceId: svc,
      performerId: doc,
      performerName: doc == null ? null : _docNames[doc],
    );

const Map<String, String> _docNames = <String, String>{
  'dA': 'Врач А',
  'dB': 'Врач Б',
  'dC': 'Врач В',
  'dS': 'Врач Оклад',
};

Payment _pay(
  String id,
  int day,
  List<PaymentItem> items, {
  int month = 12,
  num? refunded,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: kPayPaid,
  day: _iso(month, day),
  refundedAmount: refunded,
  createdBy: 'k1',
  createdAt: DateTime(2026, month, day, 12),
);

PaymentRefund _refund(
  String id,
  String paymentId,
  num amount,
  int day, {
  int month = 12,
}) => PaymentRefund(
  id: id,
  clinicId: 'c1',
  paymentId: paymentId,
  amount: amount,
  amounts: MethodAmounts(cash: amount),
  reason: 'Возврат',
  refundDay: _iso(month, day),
  createdBy: 'k1',
  createdAt: DateTime(2026, month, day, 15),
);

ServiceMaterial _norm(String svc, String product, num qty) => ServiceMaterial(
  id: '$svc-$product',
  serviceId: svc,
  productId: product,
  productName: product,
  qtyPerService: qty,
);

// ── Пример ТЗ §1: УЗИ печени за месяц ────────────────────────────────────
//
// 40 услуг по 1 500 = 60 000; один полный возврат 1 500 → чистая 58 500.
// Нормы: гель 20 мл × 0,80 + перчатки 1 пара × 12 + салфетки 2 × 3 = 34 сом
// на услугу → × 40 = 1 360. Врач А (20 %) — 30 услуг, одна возвращена:
// (45 000 − 1 500) × 20 % = 8 700; врач Б (15 %) — 10 услуг: 2 250.

final List<Payment> _uziPayments = <Payment>[
  for (var i = 1; i <= 30; i++)
    _pay('A$i', 1 + i % 28, <PaymentItem>[
      _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
    ], refunded: i == 1 ? 1500 : null),
  for (var i = 1; i <= 10; i++)
    _pay('B$i', 1 + i % 28, <PaymentItem>[
      _item('uzi', 1500, doc: 'dB', name: 'УЗИ печени'),
    ]),
];

final List<PaymentRefund> _uziRefunds = <PaymentRefund>[
  _refund('R1', 'A1', 1500, 20),
];

const Map<String, num> _uziCosts = <String, num>{
  'gel': 0.80,
  'glv': 12,
  'nap': 3,
};

final List<ServiceMaterial> _uziNorms = <ServiceMaterial>[
  _norm('uzi', 'gel', 20),
  _norm('uzi', 'glv', 1),
  _norm('uzi', 'nap', 2),
];

ServiceKpiSources _sources({
  KpiSourceState norms = KpiSourceState.loaded,
  KpiSourceState prices = KpiSourceState.loaded,
  KpiSourceState rates = KpiSourceState.loaded,
  KpiSourceState catalog = KpiSourceState.loaded,
  List<ServiceMaterial>? materials,
  Map<String, num>? unitCosts,
  Map<String, num?>? staffRates,
  Map<String, String>? serviceNames,
}) => ServiceKpiSources(
  norms: norms,
  materials: materials ?? _allNorms,
  prices: prices,
  unitCosts: unitCosts ?? _allCosts,
  rates: rates,
  staffRates:
      staffRates ??
      const <String, num?>{'dA': 20, 'dB': 15, 'dC': null, 'dS': 0},
  staffNames: _docNames,
  catalog: catalog,
  serviceNames:
      serviceNames ??
      const <String, String>{
        'uzi': 'УЗИ печени',
        'fib': 'Фиброскан',
        'cons': 'Консультация гепатолога',
        'pcr': 'ПЦР ВГС',
        'bio': 'Биохимия',
        'nodoc': 'Эластометрия',
        'vac': 'Вакцинация',
        'sal': 'Осмотр',
      },
);

// ── Набор для §2: по услуге на каждую ситуацию ──────────────────────────

/// Нормы: fib — полные; pcr — одна позиция без цены (p2); bio — ни у
/// одной позиции цены нет; cons — норм нет вовсе.
final List<ServiceMaterial> _allNorms = <ServiceMaterial>[
  ..._uziNorms,
  _norm('fib', 'p1', 1),
  _norm('pcr', 'p1', 1),
  _norm('pcr', 'p2', 3),
  _norm('bio', 'p2', 1),
  _norm('bio', 'p3', 2),
  _norm('nodoc', 'p1', 1),
  _norm('vac', 'p1', 1),
  _norm('sal', 'p1', 1),
];

const Map<String, num> _allCosts = <String, num>{..._uziCosts, 'p1': 100};

final List<Payment> _mixedPayments = <Payment>[
  _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
  _pay('F2', 3, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
  _pay('C1', 4, <PaymentItem>[_item('cons', 800, doc: 'dB')]),
  _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
  _pay('BI1', 6, <PaymentItem>[_item('bio', 700, doc: 'dB')]),
  // Строка без врача.
  _pay('N1', 7, <PaymentItem>[_item('nodoc', 1200)]),
  // Врач без ставки.
  _pay('V1', 8, <PaymentItem>[_item('vac', 900, doc: 'dC')]),
  // Врач на окладе (ставка 0).
  _pay('S1', 9, <PaymentItem>[_item('sal', 500, doc: 'dS')]),
  // «Своя услуга» без прайса — «Не разложено по прайсу».
  _pay('U1', 10, <PaymentItem>[_item(null, 300, name: 'Своя услуга')]),
];

LedgerInput _input(
  DateRange range,
  List<Payment> payments, {
  List<PaymentRefund> refunds = const <PaymentRefund>[],
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => LedgerInput(
  range: range,
  today: _today,
  payments: payments,
  refunds: refunds,
  staffNames: const <String, String>{'k1': 'Кассир'},
  clinicNames: const <String, String>{'c1': 'Цадмир'},
  completeness: completeness,
);

ReportContext _ctxOf(
  LedgerInput input, {
  ServiceKpiSources? sources,
  ReportPrevious previous = ReportPrevious.off,
}) => ReportContext(
  ledger: FinanceLedger.compute(input),
  input: input,
  periodLabel: periodLabel(input.range, bare: true),
  today: _today,
  clinicLabel: 'Цадмир',
  previous: previous,
  serviceKpi: sources,
);

ReportContext _uziCtx({ServiceKpiSources? sources}) => _ctxOf(
  _input(_range, _uziPayments, refunds: _uziRefunds),
  sources: sources ?? _sources(),
);

ReportContext _mixedCtx({
  ServiceKpiSources? sources,
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => _ctxOf(
  _input(_range, _mixedPayments, completeness: completeness),
  sources: sources ?? _sources(),
);

ReportData _kpi(
  ReportContext ctx, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReport(kReportServiceKpi, ctx, f);

ReportRow _row(ReportData d, String id) => d.rows.firstWhere((r) => r.id == id);

/// Пробелы разрядов — обычными: NumberFormat('ru') ставит неразрывный.
String _n(String s) => s.replaceAll(' ', ' ').replaceAll(' ', ' ');

String _cell(ReportData d, String id, String key) =>
    _n(reportCellText(_row(d, id), d.column(key)!));

ReportExportMeta _meta(ReportData d) => ReportExportMeta(
  title: kReportServiceKpi.fullTitle,
  clinic: 'Цадмир',
  period: 'декабрь 2026',
  generatedAt: _today,
  generatedBy: 'Главбух',
  warnings: d.warnings,
  notes: d.notes,
  summary: d.summary,
);

/// Строки листа отчёта Excel — текстами ячеек.
List<List<String>> _sheet(ReportData d) {
  final table = buildReportTable(d, const ReportViewState());
  final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, _meta(d)));
  final sheet = book.tables[safeSheetName(kReportServiceKpi.fullTitle)]!;
  return <List<String>>[
    for (final row in sheet.rows)
      <String>[for (final c in row) _n(c?.value?.toString() ?? '')],
  ];
}

/// Строка листа Excel, начинающаяся с [name].
List<String> _xlsRow(ReportData d, String name) =>
    _sheet(d).firstWhere((r) => r.isNotEmpty && r.first == name);

/// Лист «Параметры» — тексты.
List<String> _params(ReportData d) {
  final table = buildReportTable(d, const ReportViewState());
  final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, _meta(d)));
  return <String>[
    for (final row in book.tables[kReportParamsSheet]!.rows)
      for (final c in row)
        if (c?.value != null) _n(c!.value.toString()),
  ];
}

void main() {
  // ── Пример ТЗ ─────────────────────────────────────────────────────────
  group('пример ТЗ §1: УЗИ печени', () {
    test('домен: 58 500 / 1 360 / 10 950 / 46 190 / 1 155 / 79 %', () {
      final ledger = FinanceLedger.compute(
        _input(_range, _uziPayments, refunds: _uziRefunds),
      );
      final lines = serviceLinesOf(ledger.operations)['uzi']!;
      expect(lines.qty, 40);
      final c = serviceContributionOf(
        serviceId: 'uzi',
        qty: 40,
        net: 58500,
        lines: lines,
        linesComplete: true,
        sources: _sources(),
      );
      expect(c.materials.value, const KpiValue.exact(1360));
      expect(c.percent.value, const KpiValue.exact(10950));
      expect(c.contribution, const KpiValue.exact(46190));
      expect(c.perUnit, const KpiValue.exact(1155));
      expect(c.marginPercent, 79);
      expect(c.isLoss, isFalse);
    });

    test('отчёт: те же цифры в ячейках и словами на экране', () {
      final d = _kpi(_uziCtx());
      final r = _row(d, 'uzi');
      expect(r[kKpiColQty], 40);
      expect(r[kKpiColNet], 58500);
      expect(r[kKpiColMaterials], 1360);
      expect(r[kKpiColPercent], 10950);
      expect(r[kKpiColContribution], 46190);
      expect(r[kKpiColPerUnit], 1155);
      expect(r[kKpiColMargin], 79);
      expect(_cell(d, 'uzi', kKpiColContribution), '46 190');
      expect(_cell(d, 'uzi', kKpiColPerUnit), '1 155');
      expect(_cell(d, 'uzi', kKpiColMargin), '79 %');
      expect(r.marks, isEmpty);
      final t = buildReportTable(d, const ReportViewState()).totals;
      expect(t[kKpiColContribution], 46190);
      expect(t.isUpper(kKpiColContribution), isFalse);
      expect(t.isPartial(kKpiColContribution), isFalse);
      final total = d.summary.firstWhere((f) => f.label == kKpiFigureTotal);
      expect(total.value, 46190);
      expect(total.atMost, isFalse);
      final margin = d.summary.firstWhere((f) => f.label == kKpiFigureMargin);
      expect(margin.value, 79);
    });

    test('колонки — в порядке ТЗ, сортировка по умолчанию — по вкладу', () {
      final d = _kpi(_mixedCtx());
      expect(d.columns.map((c) => c.label).toList(), <String>[
        'Услуга',
        'Оказано',
        'Чистая выручка, сом',
        'Средняя цена, сом',
        'Расходники, сом',
        'Процент врачам, сом',
        'Вклад, сом',
        'Вклад на услугу, сом',
        'Маржинальность',
        'Группа ABC по вкладу',
      ]);
      expect(d.sortPresets.first, kKpiSortTop);
      // Порядок строк — по убыванию вклада, неизвестный вклад — после,
      // остатки — в самом конце.
      final values = <Object?>[for (final r in d.rows) r[kKpiColContribution]];
      final known = values.map(reportNumericOf).whereType<num>().toList();
      expect(known, List<num>.of(known)..sort((a, b) => b.compareTo(a)));
      expect(d.rows.last.id.startsWith('~'), isTrue);
    });
  });

  // ── ТЗ §2: каждая строка — своим тестом ───────────────────────────────
  group('ТЗ §2: честность, когда чего-то нет', () {
    final d = _kpi(_mixedCtx());

    test('полная себестоимость и ставка — вклад точен', () {
      final r = _row(d, 'fib');
      expect(r[kKpiColNet], 2000);
      expect(r[kKpiColMaterials], 200);
      expect(r[kKpiColPercent], 400);
      expect(r[kKpiColContribution], 1400);
      expect(r[kKpiColMargin], 70);
      expect(r.marks, isEmpty);
    });

    test('нет норм расхода — «нет норм», вклад «—», пометка', () {
      final r = _row(d, 'cons');
      expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordNoNorms));
      expect(r[kKpiColContribution], isNull);
      expect(r[kKpiColPerUnit], isNull);
      expect(r[kKpiColMargin], isNull);
      expect(r[kKpiColAbc], isNull);
      expect(_cell(d, 'cons', kKpiColMaterials), 'нет норм');
      expect(_cell(d, 'cons', kKpiColContribution), '—');
      expect(r.marks, contains(kKpiMarkNoNorms));
      expect(kKpiMarkNoNorms, contains('не посчитан: нет норм расхода'));
      final x = _xlsRow(d, 'Консультация гепатолога');
      expect(x, contains('нет норм'));
      expect(x.last, contains(kKpiMarkNoNorms));
    });

    test('у части позиций нормы нет цены — расходники «не менее», вклад '
        '«не более»', () {
      final r = _row(d, 'pcr');
      expect(r[kKpiColMaterials], const ReportBound.atLeast(100));
      expect(r[kKpiColContribution], const ReportBound.atMost(1600));
      expect(r[kKpiColPerUnit], const ReportBound.atMost(1600));
      // Маржинальность и группа — только у точного вклада.
      expect(r[kKpiColMargin], isNull);
      expect(r[kKpiColAbc], isNull);
      expect(_cell(d, 'pcr', kKpiColMaterials), 'не менее 100');
      expect(_cell(d, 'pcr', kKpiColContribution), 'не более 1 600');
      expect(
        r.marks.any((m) => m.contains('у 1 из 2 позиций нормы нет цены')),
        isTrue,
      );
      final x = _xlsRow(d, 'ПЦР ВГС');
      expect(x, contains('не менее 100'));
      expect(x, contains('не более 1 600'));
      expect(x.last, contains('нет цены'));
    });

    test('цены нет ни у одной позиции — «нет цен», а не 0; вклад «—»', () {
      final r = _row(d, 'bio');
      expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordNoPrices));
      expect(r[kKpiColMaterials], isNot(0));
      expect(r[kKpiColContribution], isNull);
      expect(_cell(d, 'bio', kKpiColMaterials), 'нет цен');
      expect(r.marks, contains(kKpiMarkNoPrices));
      final x = _xlsRow(d, 'Биохимия');
      expect(x, contains('нет цен'));
      expect(x.last, contains('ни у одной позиции нормы нет цены'));
    });

    test('в строке чека не указан врач — процент «не менее», вклад «не '
        'более», «у 1 строки не указан врач»', () {
      final r = _row(d, 'nodoc');
      // Ни у одной строки ставка не известна — в ячейке причина словом, а
      // не «не менее 0»: ноль из ноля известных строк — не граница, а
      // подставленная цифра. Внутри — та же нижняя граница 0, поэтому
      // вклад остаётся «не более».
      expect(
        r[kKpiColPercent],
        const ReportBound.atLeast(0, reason: kKpiWordNoDoctor),
      );
      expect(_cell(d, 'nodoc', kKpiColPercent), 'врач не указан');
      expect(r[kKpiColContribution], const ReportBound.atMost(1100));
      expect(_cell(d, 'nodoc', kKpiColContribution), 'не более 1 100');
      expect(
        r.marks.any((m) => m.contains('у 1 строки не указан врач')),
        isTrue,
      );
      expect(d.warnings.any((w) => w.contains('не указан врач')), isTrue);
      final x = _xlsRow(d, 'Эластометрия');
      expect(x, contains('не более 1 100'));
      expect(x.last, contains('не указан врач'));
    });

    test('у врача не задана ставка — «ставка не задана», вклад «не более»', () {
      final r = _row(d, 'vac');
      // ТЗ §2: в колонке «Процент» — слова «ставка не задана», а не «не
      // менее 0» (так было: ноль из ни одной известной строки).
      expect(
        r[kKpiColPercent],
        const ReportBound.atLeast(0, reason: kKpiWordNoRate),
      );
      expect(_cell(d, 'vac', kKpiColPercent), 'ставка не задана');
      expect(r[kKpiColContribution], const ReportBound.atMost(800));
      expect(_cell(d, 'vac', kKpiColContribution), 'не более 800');
      expect(
        r.marks.any((m) => m.contains('ставка не задана (Врач В)')),
        isTrue,
      );
      expect(
        d.warnings.any((w) => w.contains('Ставка не задана: Врач В')),
        isTrue,
      );
      final x = _xlsRow(d, 'Вакцинация');
      expect(x, contains('не более 800'));
      expect(x, contains('ставка не задана'));
      expect(x.last, contains('ставка не задана'));
      // Итог процента — по-прежнему «не менее» суммы известных строк: слово
      // в ячейке меняет только то, что напечатано.
      final t = buildReportTable(d, const ReportViewState()).totals;
      expect(
        formatReportTotal(t, d.column(kKpiColPercent)!),
        startsWith('не менее'),
      );
    });

    test('ставка 0 % (оклад) — процент 0 известен, вклад точен, пометка', () {
      final r = _row(d, 'sal');
      expect(r[kKpiColPercent], 0);
      expect(r[kKpiColContribution], 400);
      expect(
        r.marks.any((m) => m.contains('врач на окладе — оклад не вычтен')),
        isTrue,
      );
      final x = _xlsRow(d, 'Осмотр');
      expect(x.last, contains('врач на окладе — оклад не вычтен'));
    });

    for (final (what, c) in <(String, LedgerCompleteness)>[
      ('обрезаны', const LedgerCompleteness(truncated: <String>{kSecPayments})),
      (
        'не загрузились',
        const LedgerCompleteness(failed: <String>{kSecPayments}),
      ),
    ]) {
      test('платежи $what — вклад «—» у всех и предупреждение', () {
        final p = _kpi(_mixedCtx(completeness: c));
        for (final r in p.rows) {
          if (!r.applies(kKpiColContribution)) continue;
          expect(r[kKpiColContribution], isNull, reason: r.id);
          expect(r[kKpiColPercent], isNull, reason: r.id);
        }
        expect(
          p.warnings.any(
            (w) => w.contains(
              'Начисления периода прочитаны не '
              'все',
            ),
          ),
          isTrue,
        );
        final t = buildReportTable(p, const ReportViewState()).totals;
        expect(t[kKpiColContribution], isNull);
        expect(
          _sheet(p).any(
            (r) =>
                r.isNotEmpty && r.first.startsWith('ВНИМАНИЕ: данные неполные'),
          ),
          isTrue,
        );
      });
    }

    test('нет права «Склад: просмотр» — «нет доступа», вклад «—», в шапке '
        'почему', () {
      final p = _kpi(
        _mixedCtx(
          sources: _sources(
            norms: KpiSourceState.denied,
            prices: KpiSourceState.denied,
          ),
        ),
      );
      final r = _row(p, 'fib');
      expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordNoAccess));
      expect(_cell(p, 'fib', kKpiColMaterials), 'нет доступа');
      expect(r[kKpiColContribution], isNull);
      // Процент и выручка видны.
      expect(r[kKpiColPercent], 400);
      expect(r[kKpiColNet], 2000);
      expect(
        p.warnings.any((w) => w.contains('Расходники скрыты правами')),
        isTrue,
      );
      expect(_xlsRow(p, 'Фиброскан'), contains('нет доступа'));
      expect(
        _params(p).any((s) => s.contains('Расходники скрыты правами')),
        isTrue,
      );
    });

    test('выключен модуль «Нормы расхода» — «модуль выключен», вклад «—»', () {
      final p = _kpi(
        _mixedCtx(
          sources: _sources(
            norms: KpiSourceState.moduleOff,
            prices: KpiSourceState.moduleOff,
          ),
        ),
      );
      for (final r in p.rows.where((r) => r.applies(kKpiColMaterials))) {
        expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordModuleOff));
        expect(r[kKpiColContribution], isNull);
      }
      expect(p.warnings.any((w) => w.contains('выключен модуль')), isTrue);
      expect(_xlsRow(p, 'Фиброскан'), contains('модуль выключен'));
    });

    test('нет права на ставки — процент «скрыто правами», остальное видно, '
        'отчёт не падает', () {
      final p = _kpi(
        _mixedCtx(sources: _sources(rates: KpiSourceState.denied)),
      );
      final r = _row(p, 'fib');
      expect(r[kKpiColPercent], const ReportUnknown(kKpiWordHidden));
      expect(_cell(p, 'fib', kKpiColPercent), 'скрыто правами');
      expect(r[kKpiColContribution], isNull);
      expect(r[kKpiColMaterials], 200);
      expect(r[kKpiColNet], 2000);
      expect(
        p.warnings.any((w) => w.contains('Процент врачам скрыт правами')),
        isTrue,
      );
      expect(_xlsRow(p, 'Фиброскан'), contains('скрыто правами'));
    });

    test('режим «Все клиники» — «по одной клинике», вклад «—»', () {
      const all = ServiceKpiSources(
        norms: KpiSourceState.allClinics,
        prices: KpiSourceState.allClinics,
        rates: KpiSourceState.allClinics,
        catalog: KpiSourceState.allClinics,
      );
      final p = _kpi(_mixedCtx(sources: all));
      final r = _row(p, 'fib');
      expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordAllClinics));
      expect(r[kKpiColPercent], const ReportUnknown(kKpiWordAllClinics));
      expect(r[kKpiColContribution], isNull);
      expect(
        p.warnings.any((w) => w.contains('вклад считается по одной клинике')),
        isTrue,
      );
      // Название — из чека: прайс в этом режиме не читается.
      expect(r[kKpiColName], 'Услуга fib');
    });

    test('нормы и ставки не загрузились — «не загрузилось», это НЕ ноль', () {
      final p = _kpi(
        _mixedCtx(
          sources: _sources(
            norms: KpiSourceState.failed,
            rates: KpiSourceState.failed,
          ),
        ),
      );
      final r = _row(p, 'fib');
      expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordFailed));
      expect(r[kKpiColPercent], const ReportUnknown(kKpiWordFailed));
      expect(r[kKpiColContribution], isNull);
      expect(
        p.warnings.where((w) => w.contains('Это НЕ ноль')).length,
        greaterThanOrEqualTo(2),
      );
    });
  });

  // ── Итоги и границы ──────────────────────────────────────────────────
  group('итог: точный, «не более» или «—»', () {
    test('есть вклад «—» — итог вклада «—», а не «не менее»', () {
      final d = _kpi(_mixedCtx());
      final t = buildReportTable(d, const ReportViewState()).totals;
      expect(t[kKpiColContribution], isNull);
      final col = d.column(kKpiColContribution)!;
      expect(formatReportTotal(t, col), '—');
      final f = d.summary.firstWhere((f) => f.label == kKpiFigureTotal);
      expect(f.value, isNull);
      expect(reportFigureText(f), 'не посчитано');
      // Расходники неотрицательны: неизвестная строка — итог «не менее».
      expect(t.isPartial(kKpiColMaterials), isTrue);
      expect(
        formatReportTotal(t, d.column(kKpiColMaterials)!),
        startsWith('не менее'),
      );
    });

    test('точные и «не более» — итог «не более», в таблице, в цифре над '
        'ней, на телефоне и в выгрузке', () {
      // Только услуги с известным вкладом: fib (точно) и pcr (не более).
      final ctx = _ctxOf(
        _input(_range, <Payment>[
          _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
        ]),
        sources: _sources(),
      );
      final d = _kpi(ctx);
      final table = buildReportTable(d, const ReportViewState());
      final t = table.totals;
      expect(t[kKpiColContribution], 700 + 1600);
      expect(t.isUpper(kKpiColContribution), isTrue);
      expect(
        _n(formatReportTotal(t, d.column(kKpiColContribution)!)),
        'не более 2 300',
      );
      final f = d.summary.firstWhere((f) => f.label == kKpiFigureTotal);
      expect(f.atMost, isTrue);
      expect(_n(reportFigureText(f)), 'не более 2 300 сом');
      // Маржинальность по границе не считается.
      expect(
        d.summary.firstWhere((f) => f.label == kKpiFigureMargin).value,
        isNull,
      );
      // Excel: итог числом, оговорка — в «Пометках» строки итога.
      final total = _sheet(
        d,
      ).firstWhere((r) => r.isNotEmpty && r.first.startsWith('ИТОГО'));
      expect(total.last, contains('не более'));
      expect(total.last, contains('Вклад, сом'));
      // Шапка (лист «Параметры») — с «не более» у самого числа.
      expect(_params(d).any((s) => s.startsWith('не более 2 300 сом')), isTrue);
    });
  });

  // ── Одна база с отчётом 10 ──────────────────────────────────────────
  group('чистая выручка = «За вычетом возвратов» отчёта 10', () {
    for (final accrual in <String?>[null, 'sale', 'invoice']) {
      test('отбор «Начисление»: ${accrual ?? 'все'}', () {
        final ctx = _ctxOf(
          _input(_range, <Payment>[
            ..._uziPayments,
            ..._mixedPayments,
          ], refunds: _uziRefunds),
          sources: _sources(),
        );
        final f = <String, String?>{'accrual': accrual};
        final kpi = buildReportTable(_kpi(ctx, f), const ReportViewState());
        final services = buildReportTable(
          buildReport(kReportServices, ctx, f),
          const ReportViewState(),
        );
        expect(kpi.totals[kKpiColNet], services.totals['net']);
        expect(kpi.totals[kKpiColQty], services.totals['qty']);
        // И построчно — по id услуги.
        final byId = <String, ReportRow>{
          for (final r in services.rows) r.id: r,
        };
        for (final r in kpi.rows) {
          expect(r[kKpiColNet], byId[r.id]!['net'], reason: r.id);
          expect(r[kKpiColQty], byId[r.id]!['qty'], reason: r.id);
        }
      });
    }

    test('количество из строк чеков — то же, что «Услуг» отчёта 10', () {
      final ctx = _mixedCtx();
      final lines = serviceLinesOf(ctx.ledger.operations);
      final services = buildReport(kReportServices, ctx);
      for (final r in services.rows) {
        if (r.id.startsWith('~')) continue;
        expect(lines[r.id]!.qty, r['qty'], reason: r.id);
      }
    });
  });

  // ── Остатки, нормы ни у одной услуги ─────────────────────────────────
  group('остатки и пустые нормы', () {
    test('«Не разложено по прайсу» — выручка видна, вклада нет, пометка', () {
      final d = _kpi(_mixedCtx());
      final r = _row(d, '~unlinked');
      expect(r[kKpiColNet], 300);
      expect(r.applies(kKpiColContribution), isFalse);
      expect(r.applies(kKpiColMaterials), isFalse);
      expect(r.applies(kKpiColAbc), isFalse);
      expect(r.marks, contains(kKpiMarkResidual));
      expect(_cell(d, '~unlinked', kKpiColContribution), '');
    });

    test('норм нет ни у одной услуги — отчёт открывается, вклад «—», '
        'сказано почему', () {
      final d = _kpi(_mixedCtx(sources: _sources(materials: const [])));
      expect(d.isUnavailable, isFalse);
      expect(d.rows, isNotEmpty);
      for (final r in d.rows.where((r) => r.applies(kKpiColContribution))) {
        expect(r[kKpiColContribution], isNull, reason: r.id);
        expect(r[kKpiColMaterials], const ReportUnknown(kKpiWordNoNorms));
      }
      expect(
        d.warnings.any(
          (w) => w.contains(
            'Вклад не посчитан у 7 услуг: нет '
            'норм расхода',
          ),
        ),
        isTrue,
      );
      expect(
        d.summary.firstWhere((f) => f.label == kKpiFigureCoverage).value,
        0,
      );
    });

    test('не загружали (отчёт построен без экрана) — «не загружались»', () {
      final ctx = _ctxOf(_input(_range, _mixedPayments));
      final d = _kpi(ctx);
      expect(
        _row(d, 'fib')[kKpiColMaterials],
        const ReportUnknown(kKpiWordNotLoaded),
      );
      expect(d.warnings.any((w) => w.contains('не загружались')), isTrue);
    });

    test('«Покрыто нормами» — доля начисленного по услугам с нормами', () {
      final d = _kpi(_mixedCtx());
      // Начислено 8 400; без норм — консультация 800 и «своя» 300.
      expect(
        d.summary.firstWhere((f) => f.label == kKpiFigureCoverage).value,
        closeTo((8400 - 800 - 300) / 8400 * 100, 0.05),
      );
    });
  });

  // ── Процент: возвраты ────────────────────────────────────────────────
  group('процент: строки возвратов', () {
    test('строка без врача продана и возвращена в периоде — гасят друг '
        'друга, процент точен', () {
      final ctx = _ctxOf(
        _input(
          _range,
          <Payment>[
            _pay('N1', 3, <PaymentItem>[_item('nodoc', 1200)], refunded: 1200),
          ],
          refunds: <PaymentRefund>[_refund('RN', 'N1', 1200, 4)],
        ),
        sources: _sources(),
      );
      final r = _row(_kpi(ctx), 'nodoc');
      expect(r[kKpiColPercent], 0);
      expect(r[kKpiColNet], 0);
      // Оказано 1 (возврат количество не уменьшает): расходники 100.
      expect(r[kKpiColContribution], -100);
      expect(r.marks, contains(kKpiMarkLoss));
    });

    test('возврат строки без врача, чья продажа в прошлом периоде, — '
        'процент «не посчитан», вклад «—»', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('nodoc', 1200)],
        month: 11,
        refunded: 1200,
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: const <Payment>[],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1200, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final d = _kpi(_ctxOf(input, sources: _sources()));
      final r = _row(d, 'nodoc');
      expect(r[kKpiColPercent], const ReportUnknown(kKpiWordNotCounted));
      expect(r[kKpiColContribution], isNull);
      expect(r.marks, contains(kKpiMarkRefundUnknown));
    });

    test('возврат строки врача со ставкой — процент вычитается', () {
      final ctx = _ctxOf(
        _input(
          _range,
          <Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
            _pay('F2', 3, <PaymentItem>[
              _item('fib', 1000, doc: 'dA'),
            ], refunded: 1000),
          ],
          refunds: <PaymentRefund>[_refund('RF', 'F2', 1000, 5)],
        ),
        sources: _sources(),
      );
      final r = _row(_kpi(ctx), 'fib');
      expect(r[kKpiColNet], 1000);
      expect(r[kKpiColPercent], 200);
      // Оказано 2 — расходники 200 (возврат количество не уменьшает).
      expect(r[kKpiColContribution], 600);
    });
  });

  // ── Убыточность и ABC ────────────────────────────────────────────────
  group('убыточная и группы ABC — только по точному вкладу', () {
    test('«не более» минуса — не «убыточная»', () {
      final ctx = _ctxOf(
        _input(_range, <Payment>[
          _pay('P1', 5, <PaymentItem>[_item('pcr', 50, doc: 'dB')]),
        ]),
        sources: _sources(),
      );
      final r = _row(_kpi(ctx), 'pcr');
      expect(r[kKpiColContribution], isA<ReportBound>());
      expect(reportNumericOf(r[kKpiColContribution])!, lessThan(0));
      expect(r.marks, isNot(contains(kKpiMarkLoss)));
      final losses = _kpi(
        ctx,
      ).summary.firstWhere((f) => f.label == kKpiFigureLosses);
      // Точных строк нет — число убыточных не посчитано.
      expect(losses.value, isNull);
    });

    test('ABC — среди точных, неточным «—»', () {
      final d = _kpi(_mixedCtx());
      expect((_row(d, 'fib')[kKpiColAbc] as ReportText).key, 'A');
      expect(_row(d, 'pcr')[kKpiColAbc], isNull);
      expect(_row(d, 'cons')[kKpiColAbc], isNull);
      final losses = d.summary.firstWhere((f) => f.label == kKpiFigureLosses);
      expect(losses.value, 0);
      // Неточные услуги могли бы оказаться убыточными — «не менее 0».
      expect(losses.partial, isTrue);
    });
  });

  // ── Прошлый период ───────────────────────────────────────────────────
  group('Δ вклада — по service_id', () {
    ReportContext ctx({
      ReportPreviousState state = ReportPreviousState.ready,
      LedgerCompleteness prev = const LedgerCompleteness(),
    }) {
      final p = _ctxOf(
        _input(_prevRange, <Payment>[
          // Та же услуга fib — в ноябре под старым названием.
          _pay('QF', 10, <PaymentItem>[
            _item('fib', 1000, doc: 'dA', name: 'Фиброскан (старое)'),
          ], month: 11),
          // Услугу «gone» в декабре не оказывали ни разу.
          _pay('QS', 11, <PaymentItem>[
            _item('gone', 500, doc: 'dS', name: 'Старая услуга'),
          ], month: 11),
        ], completeness: prev),
        sources: _sources(),
      );
      return _ctxOf(
        _input(_range, <Payment>[
          _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          _pay('F2', 3, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
        ]),
        sources: _sources(),
        previous: ReportPrevious(
          state: state,
          ctx: state == ReportPreviousState.ready ? p : null,
          label: 'прошлый месяц (ноябрь 2026)',
        ),
      );
    }

    test('колонка есть; переименованная услуга — одна строка', () {
      final d = _kpi(ctx());
      expect(d.column(kKpiColDiff)!.label, 'Изм. вклада к прошлому, сом');
      expect(d.column(kKpiColDiff)!.signed, isTrue);
      final fib = d.rows.where((r) => r.id == 'fib').toList();
      expect(fib, hasLength(1));
      // Ноябрь: 1000 − 100 − 200 = 700; декабрь: 2000 − 200 − 400 = 1400.
      expect(fib.single[kKpiColDiff], 700);
      expect(fib.single[kKpiColName], 'Фиброскан');
      expect(_cell(d, 'fib', kKpiColDiff), '+700');
      expect(d.sortPresets, contains(kKpiSortFalling));
    });

    test('неточный вклад с любой стороны — Δ «—»', () {
      final d = _kpi(ctx());
      // ПЦР — «не более»: изменение от границы было бы выдумкой.
      expect(_row(d, 'pcr')[kKpiColDiff], isNull);
      final partial = _kpi(
        ctx(prev: const LedgerCompleteness(truncated: <String>{kSecPayments})),
      );
      expect(_row(partial, 'fib')[kKpiColDiff], isNull);
    });

    test('услуга, которую в этом периоде не оказывали, — строкой с нулём', () {
      final d = _kpi(ctx());
      final g = _row(d, 'gone');
      expect(g[kKpiColQty], 0);
      // Не оказывали — точный ноль: ни выручки, ни расходников (норма × 0),
      // ни процента.
      expect(g[kKpiColContribution], 0);
      expect(g.marks, contains(kKpiMarkGone));
      // В ноябре у неё не было норм — вклад тогда «—», и Δ тоже «—».
      expect(g[kKpiColDiff], isNull);
    });

    test('прошлый период не загрузился — Δ «—» и предупреждение', () {
      final d = _kpi(ctx(state: ReportPreviousState.failed));
      expect(_row(d, 'fib')[kKpiColDiff], isNull);
      expect(
        d.warnings.any((w) => w.contains('Изменение вклада не посчитано')),
        isTrue,
      );
    });

    test('сравнение выключено — колонки нет, сказано как включить', () {
      final d = _kpi(_mixedCtx());
      expect(d.column(kKpiColDiff), isNull);
      expect(
        d.notes.any((n) => n.contains('Сравнивать с прошлым периодом')),
        isTrue,
      );
    });
  });

  // ── Пояснения и выгрузка ─────────────────────────────────────────────
  group('пояснения едут в выгрузку', () {
    test('«не прибыль» и одна ставка врача — на экране и в файле', () {
      final d = _kpi(_mixedCtx());
      expect(d.notes, contains(kKpiNoteNotProfit));
      expect(
        d.notes,
        contains(
          'Процент — по одной ставке врача на все его услуги, как в '
          '«Выработке».',
        ),
      );
      final p = _params(d);
      expect(p, contains(kKpiNoteNotProfit));
      expect(p, contains(kKpiNoteOneRate));
      expect(
        d.notes.any(
          (n) =>
              n.contains('от начисленного') &&
              n.contains('«Выработке» — от полученного'),
        ),
        isTrue,
      );
    });

    test('PDF собирается', () async {
      final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
      final font = pw.Font.ttf(ByteData.view(bytes.buffer));
      final d = _kpi(_mixedCtx());
      final pdf = await buildReportPdf(
        table: buildReportTable(d, const ReportViewState()),
        meta: _meta(d),
        brand: PdfBrand.fallback,
        font: font,
      );
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  });

  // ── Находки ревью: честность там, где данных нет ───────────────────────
  group('ревью: нет данных — не ноль и не чужой вывод', () {
    ReportFigure fig(ReportData d, String label) =>
        d.summary.firstWhere((f) => f.label == label);

    test('цены склада не загрузились — «Покрыто нормами» по нормам, как при '
        'полных данных, а не 0 %', () {
      final full = fig(_kpi(_mixedCtx()), kKpiFigureCoverage);
      // Начислено 8 400; без норм — консультация 800 и «своя» 300.
      expect(full.value, closeTo((8400 - 800 - 300) / 8400 * 100, 0.05));
      for (final st in <KpiSourceState>[
        KpiSourceState.failed,
        KpiSourceState.truncated,
      ]) {
        final d = _kpi(_mixedCtx(sources: _sources(prices: st)));
        final f = fig(d, kKpiFigureCoverage);
        expect(f.value, full.value, reason: '$st');
        expect(f.partial, isFalse, reason: '$st');
        // Расходники при этом — не число: цены нужны им, а не покрытию.
        expect(_row(d, 'fib')[kKpiColMaterials], isNot(isA<num>()));
      }
    });

    test('в периоде только возврат прошлой продажи — не «убыточная», своя '
        'пометка; «Убыточных услуг» 0', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('fib', 1000, doc: 'dA')],
        month: 11,
        refunded: 1000,
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: <Payment>[
          _pay('U1', 3, <PaymentItem>[
            _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
          ]),
        ],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1000, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final d = _kpi(_ctxOf(input, sources: _sources()));
      final r = _row(d, 'fib');
      expect(r[kKpiColQty], 0);
      expect(r[kKpiColNet], -1000);
      // −1 000 − 0 − (−200): возврат вернул и процент врача.
      expect(r[kKpiColContribution], -800);
      expect(r.marks, isNot(contains(kKpiMarkLoss)));
      expect(r.marks, contains(kKpiMarkRefundOnly));
      expect(fig(d, kKpiFigureLosses).value, 0);
      // Оказанная услуга с минусом — по-прежнему убыточная (решение
      // владельца о возвратах прошлых периодов не принято — правило ТЗ §2).
      final c = serviceContributionOf(
        serviceId: 'x',
        qty: 1,
        net: 0,
        lines: ServiceLines(),
        linesComplete: true,
        sources: _sources(materials: <ServiceMaterial>[_norm('x', 'p1', 1)]),
      );
      expect(c.contribution, const KpiValue.exact(-100));
      expect(c.isLoss, isTrue);
    });

    test('норм нет ни у одной услуги, есть услуга прошлого периода — итог '
        'расходников «—», а не «не менее 0»', () {
      final s = _sources(materials: const <ServiceMaterial>[]);
      final p = _ctxOf(
        _input(_prevRange, <Payment>[
          _pay('QS', 11, <PaymentItem>[
            _item('gone', 500, doc: 'dS', name: 'Старая услуга'),
          ], month: 11),
        ]),
        sources: s,
      );
      final ctx = _ctxOf(
        _input(_range, <Payment>[
          _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
        ]),
        sources: s,
        previous: ReportPrevious(
          state: ReportPreviousState.ready,
          ctx: p,
          label: 'прошлый месяц (ноябрь 2026)',
        ),
      );
      final d = _kpi(ctx);
      final g = _row(d, 'gone');
      expect(g.marks, contains(kKpiMarkGone));
      // Ни расходников, ни процента у неоказанной услуги нет — ячейки
      // неприменимы, а не «точный 0»: этот 0 превращал «—» итога в «не
      // менее 0».
      expect(g.applies(kKpiColMaterials), isFalse);
      expect(g.applies(kKpiColPercent), isFalse);
      expect(g[kKpiColContribution], 0);
      final t = buildReportTable(d, const ReportViewState()).totals;
      expect(t[kKpiColMaterials], isNull);
      expect(formatReportTotal(t, d.column(kKpiColMaterials)!), '—');
      expect(
        reportCardTotalFigureTexts(
          t,
          d.columns,
          kReportCardSummaries['service_kpi']!,
        ),
        contains('расходники —'),
      );
      final v = reportVisualFor(
        kReportServiceKpi.id,
      )!.build(visualInputFor(kReportServiceKpi, ctx))!;
      final bridge =
          v.charts
                  .firstWhere((c) => c.id == kKpiBridgeChartId)
                  .variants
                  .single
                  .spec
              as WaterfallSpec;
      final step = bridge.panels.single.$2.firstWhere(
        (x) => x.key == 'materials',
      );
      expect(step.value, isNull);
      expect(step.bound, isNull);
    });

    test('скрыты и расходники, и процент — шапка не говорит, что одно из них '
        'видно', () {
      for (final s in <ServiceKpiSources>[
        _sources(
          norms: KpiSourceState.denied,
          prices: KpiSourceState.denied,
          rates: KpiSourceState.denied,
        ),
        _sources(
          norms: KpiSourceState.moduleOff,
          prices: KpiSourceState.moduleOff,
          rates: KpiSourceState.denied,
        ),
        _sources(
          norms: KpiSourceState.denied,
          prices: KpiSourceState.denied,
          rates: KpiSourceState.failed,
        ),
      ]) {
        final d = _kpi(_mixedCtx(sources: s));
        expect(
          d.warnings.where(
            (w) =>
                w.contains('процент врачам видны') ||
                w.contains('расходники видны'),
          ),
          isEmpty,
          reason: '${s.norms} / ${s.rates}',
        );
      }
      final all = _kpi(
        _mixedCtx(
          sources: _sources(
            norms: KpiSourceState.denied,
            prices: KpiSourceState.denied,
            rates: KpiSourceState.denied,
          ),
        ),
      );
      expect(
        all.warnings.where((w) => w.contains('видна только чистая выручка')),
        isNotEmpty,
      );
      // Скрыто одно — другое по-прежнему названо видимым.
      final one = _kpi(
        _mixedCtx(sources: _sources(rates: KpiSourceState.denied)),
      );
      expect(
        one.warnings.any(
          (w) => w.contains('чистая выручка и расходники видны'),
        ),
        isTrue,
      );
    });

    test('«Счета в долг», возвраты не загрузились, услуга прошлого периода — '
        'чистая выручка «—», как в отчёте 10', () {
      Invoice inv(String id, String day, String svc, num price, String name) =>
          Invoice(
            id: id,
            clinicId: 'c1',
            patientName: 'Пациент $id',
            items: <PaymentItem>[
              PaymentItem(
                service: name,
                price: price,
                serviceId: svc,
                performerId: 'dA',
                performerName: 'Врач А',
              ),
            ],
            total: price,
            status: kInvoiceOpen,
            day: day,
            createdBy: 'k1',
            createdAt: DateTime.parse('${day}T12:00:00'),
          );
      LedgerInput input(
        DateRange range,
        List<Invoice> invoices, {
        LedgerCompleteness completeness = const LedgerCompleteness(),
      }) => LedgerInput(
        range: range,
        today: _today,
        invoices: invoices,
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
        completeness: completeness,
      );
      final p = _ctxOf(
        input(_prevRange, <Invoice>[
          inv('QI', '2026-11-11', 'gone', 500, 'Старая услуга'),
        ]),
        sources: _sources(),
      );
      final ctx = _ctxOf(
        input(
          _range,
          <Invoice>[inv('I1', '2026-12-02', 'fib', 1000, 'Фиброскан')],
          completeness: const LedgerCompleteness(failed: <String>{kSecRefunds}),
        ),
        sources: _sources(),
        previous: ReportPrevious(
          state: ReportPreviousState.ready,
          ctx: p,
          label: 'прошлый месяц (ноябрь 2026)',
        ),
      );
      const f = <String, String?>{'accrual': 'invoice'};
      final kpi = _kpi(ctx, f);
      final services = buildReport(kReportServices, ctx, f);
      ReportRow rowOf(ReportData d, String id) =>
          d.rows.firstWhere((r) => r.id == id);
      expect(rowOf(services, 'gone')['net'], isNull);
      expect(rowOf(kpi, 'gone')[kKpiColNet], isNull);
      expect(rowOf(kpi, 'gone')[kKpiColContribution], isNull);
      final tk = buildReportTable(kpi, const ReportViewState()).totals;
      final ts = buildReportTable(services, const ReportViewState()).totals;
      expect(tk[kKpiColNet], ts['net']);
      expect(formatReportTotal(tk, kpi.column(kKpiColNet)!), '—');
    });

    test('отрицательная маржинальность — со знаком «−», как деньги рядом', () {
      final col = serviceKpiColumns(
        withDiff: false,
      ).firstWhere((c) => c.key == kKpiColMargin);
      expect(_n(formatReportValue(-10.7, col)), '−10,7 %');
      expect(_n(reportNumber(-1234.5)), '−1 234,5');
      expect(reportNumber(0), '0');
    });

    test('группа ABC при неточных услугах — «среди точных», а не доля всего '
        'вклада', () {
      final d = _kpi(_mixedCtx());
      final a = _row(d, 'fib')[kKpiColAbc] as ReportText;
      expect(a.key, 'A');
      expect(a.text, contains('среди точных'));
      // Все точны — прежняя подпись.
      final u = _row(_kpi(_uziCtx()), 'uzi')[kKpiColAbc] as ReportText;
      expect(u.text, 'A — основные 80 %');
      expect(_xlsRow(d, 'Фиброскан'), contains(a.text));
    });
  });

  // ── Ревью слияния 4026bfa (claude/service-kpi → claude/reports-charts) ──
  group('ревью слияния: честность итогов и выгрузки', () {
    ReportFigure fig(ReportData d, String label) =>
        d.summary.firstWhere((f) => f.label == label);

    // УЗИ 1 500 у врача А (20 %), частичный возврат 1 000 в том же периоде:
    // возврат не разложен по услугам («Возвраты без разбивки»).
    ReportContext partialRefundCtx() => _ctxOf(
      _input(
        _range,
        <Payment>[
          _pay('U1', 3, <PaymentItem>[
            _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
          ], refunded: 1000),
        ],
        refunds: <PaymentRefund>[_refund('R1', 'U1', 1000, 5)],
      ),
      sources: _sources(),
    );

    test('HONESTY-1: частичный возврат без разбивки — вклад всех услуг «не '
        'более», маржинальность не посчитана, причина — в выгрузке', () {
      final d = _kpi(partialRefundCtx());
      expect(_row(d, kUnallocatedRefundKey)[kKpiColNet], -1000);
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals[kKpiColNet], 500);
      // 1 500 − 34 − 300: возврат уменьшает вклад какой-то услуги, но
      // какой — в документе не сказано. Точным 1 166 быть не может.
      expect(t.totals[kKpiColContribution], 1166);
      expect(t.totals.isUpper(kKpiColContribution), isTrue);
      final total = fig(d, kKpiFigureTotal);
      expect(total.value, 1166);
      expect(total.atMost, isTrue);
      expect(fig(d, kKpiFigureMargin).value, isNull);
      expect(
        d.warnings.any((w) => w.contains('Возвраты без разбивки')),
        isTrue,
      );
      final note = reportPartialTotalsNote(t.totals, t.columns);
      expect(note, contains('возврат'));
      // У строк услуг границ нет — «у части строк известна только верхняя
      // граница» было бы неправдой.
      expect(note, isNot(contains('известна только верхняя граница')));
      final itog = _sheet(
        d,
      ).firstWhere((r) => r.isNotEmpty && r.first.startsWith('ИТОГО'));
      expect(itog.join(' | '), contains('не более'));
      expect(
        _params(d).any((p) => p.contains('не более 1 166')),
        isTrue,
        reason: '${_params(d)}',
      );
    });

    test('MERGE-2: «не менее» расходников из-за позиции без цены — в '
        'выгрузке так и сказано, а не «раздел прочитан не весь»', () {
      final d = _kpi(
        _ctxOf(
          _input(_range, <Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
            _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
          ]),
          sources: _sources(),
        ),
      );
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals.isPartial(kKpiColMaterials), isTrue);
      final note = reportPartialTotalsNote(t.totals, t.columns);
      expect(note, isNot(contains('раздел прочитан не весь')));
      expect(note, contains('нижняя граница'));
      expect(note, contains('Расходники, сом'));
    });

    test('HONESTY-2: строка «только возврат прошлой продажи» — без группы '
        'ABC: её минус — отмена другого периода', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('fib', 1000, doc: 'dA')],
        month: 11,
        refunded: 1000,
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: <Payment>[
          _pay('U1', 3, <PaymentItem>[
            _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
          ]),
        ],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1000, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final d = _kpi(_ctxOf(input, sources: _sources()));
      expect(_row(d, 'fib').marks, contains(kKpiMarkRefundOnly));
      expect(_row(d, 'fib')[kKpiColAbc], isNull);
      // Оказанная услуга — одна, и её вклад точен: подпись прежняя.
      final u = _row(d, 'uzi')[kKpiColAbc] as ReportText;
      expect(u.text, 'A — основные 80 %');
    });

    test('HONESTY-6: прошлый период прочитан не весь — изменение вклада «—» '
        'и сказано почему', () {
      final p = _ctxOf(
        _input(
          _prevRange,
          <Payment>[
            _pay('QF', 10, <PaymentItem>[
              _item('fib', 1000, doc: 'dA'),
            ], month: 11),
          ],
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecRefunds},
          ),
        ),
        sources: _sources(),
      );
      final ctx = _ctxOf(
        _input(_range, <Payment>[
          _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
        ]),
        sources: _sources(),
        previous: ReportPrevious(
          state: ReportPreviousState.ready,
          ctx: p,
          label: 'прошлый месяц (ноябрь 2026)',
        ),
      );
      final d = _kpi(ctx);
      expect(_row(d, 'fib')[kKpiColContribution], 700);
      expect(_row(d, 'fib')[kKpiColDiff], isNull);
      expect(
        d.warnings.any(
          (w) =>
              w.contains('прошлый период прочитан не весь') &&
              w.contains('«Возвраты»'),
        ),
        isTrue,
        reason: '${d.warnings}',
      );
    });

    Invoice cancelledFib() => Invoice(
      id: 'IX',
      clinicId: 'c1',
      patientName: 'Пациент IX',
      items: const <PaymentItem>[
        PaymentItem(
          service: 'Фиброскан',
          price: 1000,
          serviceId: 'fib',
          performerId: 'dA',
          performerName: 'Врач А',
        ),
      ],
      total: 1000,
      status: kInvoiceCancelled,
      cancelReason: 'ошибка регистратора',
      day: '2026-12-04',
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, 4, 12),
    );

    test('HONESTY-9: услуга, у которой в периоде только отменённый счёт, — '
        'не строка с нулём и группой «C»', () {
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: <Payment>[
          _pay('U1', 3, <PaymentItem>[
            _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
          ]),
        ],
        invoices: <Invoice>[cancelledFib()],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final d = _kpi(_ctxOf(input, sources: _sources()));
      expect(d.rows.where((r) => r.id == 'fib'), isEmpty);
      expect(<String>[for (final r in d.rows) r.id], <String>['uzi']);
    });

    test('HONESTY-9: в прошлом периоде оказывали, в этом — только отменённый '
        'счёт: строка «не оказывалась», а не пропажа', () {
      final p = _ctxOf(
        _input(_prevRange, <Payment>[
          _pay('QF', 10, <PaymentItem>[
            _item('fib', 1000, doc: 'dA'),
          ], month: 11),
        ]),
        sources: _sources(),
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: <Payment>[
          _pay('U1', 3, <PaymentItem>[
            _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
          ]),
        ],
        invoices: <Invoice>[cancelledFib()],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final d = _kpi(
        _ctxOf(
          input,
          sources: _sources(),
          previous: ReportPrevious(
            state: ReportPreviousState.ready,
            ctx: p,
            label: 'прошлый месяц (ноябрь 2026)',
          ),
        ),
      );
      final fib = _row(d, 'fib');
      expect(fib.marks, contains(kKpiMarkGone));
      // 0 − 700 ноября: самое сильное падение не потерялось.
      expect(fib[kKpiColDiff], -700);
    });

    test('VISUAL-9: пояснение об изменении — без скобок в скобках', () {
      final p = _ctxOf(
        _input(_prevRange, <Payment>[
          _pay('QF', 10, <PaymentItem>[
            _item('fib', 1000, doc: 'dA'),
          ], month: 11),
        ]),
        sources: _sources(),
      );
      final d = _kpi(
        _ctxOf(
          _input(_range, <Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          ]),
          sources: _sources(),
          previous: ReportPrevious(
            state: ReportPreviousState.ready,
            ctx: p,
            label: 'прошлый месяц (ноябрь 2026)',
          ),
        ),
      );
      final note = d.notes.firstWhere((n) => n.startsWith('Изменение вклада'));
      expect(note, contains('к прошлому периоду: прошлый месяц (ноябрь 2026)'));
      expect(note, isNot(contains('))')));
    });

    test('VISUAL-8: PDF — длинные слова заголовков переносятся по слогам, с '
        'дефисом', () {
      expect(reportPdfSyllables('Маржинальность'), <String>[
        'Мар',
        'жи',
        'наль',
        'ность',
      ]);
      expect(reportPdfSyllables('начисленного'), <String>[
        'на',
        'чис',
        'лен',
        'но',
        'го',
      ]);
      // Числа, сокращения и знаки не делятся.
      expect(reportPdfSyllables('сом'), <String>['сом']);
      expect(reportPdfSyllables('Изм.'), <String>['Изм.']);
      expect(reportPdfSyllables('%'), <String>['%']);
      // Слог — только из целого слова: склейка даёт то же слово.
      final services = buildReport(kReportServices, _uziCtx());
      for (final c in <ReportColumn>[
        ...serviceKpiColumns(withDiff: true),
        ...services.columns,
      ]) {
        for (final w in c.label.split(' ')) {
          final s = reportPdfSyllables(w);
          expect(s.join(), w, reason: c.label);
          for (final x in s) {
            expect(x, isNotEmpty, reason: c.label);
          }
        }
      }
      // Заголовок таблицы PDF переносится этим правилом.
      final cell = reportPdfHeaderText(
        'Маржинальность',
        const pw.TextStyle(),
        pw.TextAlign.right,
      );
      expect(cell.hyphenation, isNotNull);
      expect(cell.hyphenation!('Маржинальность'), hasLength(4));
    });
  });

  // ── Ревью регресса 249cb25: границы, которые остались точными ──────────
  group('ревью 249cb25: возвраты без разбивки и остатки', () {
    ReportFigure fig(ReportData d, String label) =>
        d.summary.firstWhere((f) => f.label == label);
    ReportFigureSpec tile(ReportVisual v, String label) =>
        v.stats.firstWhere((f) => f.label == label);

    // Фиброскан 1 000 у врача А (20 %), расходники 100; частичный возврат
    // 900 не разложен по услугам. Вклад строки 700 — без этого возврата;
    // настоящий — 700 − 900 + не более 180 возвращённого процента < 0:
    // услуга убыточна наверняка.
    ReportContext bigRefundCtx() => _ctxOf(
      _input(
        _range,
        <Payment>[
          _pay('F1', 3, <PaymentItem>[
            _item('fib', 1000, doc: 'dA'),
          ], refunded: 900),
        ],
        refunds: <PaymentRefund>[_refund('R1', 'F1', 900, 5)],
      ),
      sources: _sources(),
    );

    test('CODE-R1: «Убыточных услуг» при возвратах без разбивки — «не '
        'менее», лучшая услуга — «не более», ABC — не «основные 80 %»', () {
      final d = _kpi(bigRefundCtx());
      expect(_row(d, 'fib')[kKpiColContribution], 700);
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals.isUpper(kKpiColContribution), isTrue);
      // Возврат может только уменьшить вклад: убыточных — нижняя граница.
      final losses = fig(d, kKpiFigureLosses);
      expect(losses.value, 0);
      expect(losses.partial, isTrue);
      expect(
        _params(d).any((p) => p.contains('не менее 0')),
        isTrue,
        reason: '${_params(d)}',
      );
      final v = serviceKpiVisual(
        visualInputFor(kReportServiceKpi, bigRefundCtx()),
      )!;
      expect(tile(v, kKpiFigureLosses).partial, isTrue);
      // Лучшая услуга — та же «не более», что главная цифра с одной
      // услугой: 700 точным рядом с «не более 700» спорило бы само с собой.
      final best = tile(v, kKpiTileBest);
      expect(best.value, 700);
      expect(best.atMost, isTrue);
      final abc = _row(d, 'fib')[kKpiColAbc] as ReportText;
      expect(abc.key, 'A');
      expect(abc.text, isNot('A — основные 80 %'));
      expect(abc.text, contains('среди точных'));
      expect(
        d.warnings.any(
          (w) =>
              w.contains('Возвраты без разбивки') &&
              w.contains('убыточных услуг — «не менее»'),
        ),
        isTrue,
        reason: '${d.warnings}',
      );
    });

    test('CODE-R1: без возвратов без разбивки — «Убыточных услуг» и лучшая '
        'услуга точные, как раньше', () {
      final ctx = _ctxOf(
        _input(_range, <Payment>[
          _pay('F1', 3, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
        ]),
        sources: _sources(),
      );
      final d = _kpi(ctx);
      expect(fig(d, kKpiFigureLosses).partial, isFalse);
      final v = serviceKpiVisual(visualInputFor(kReportServiceKpi, ctx))!;
      expect(tile(v, kKpiTileBest).atMost, isFalse);
      expect(
        (_row(d, 'fib')[kKpiColAbc] as ReportText).text,
        'A — основные 80 %',
      );
    });

    test('CODE-R2: вклад всех услуг «—» — предупреждение о возвратах не '
        'называет его «не более»', () {
      final ctx = _ctxOf(
        _input(
          _range,
          <Payment>[
            _pay('U1', 3, <PaymentItem>[
              _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
            ], refunded: 1000),
            // Норм у консультации нет — вклад «нет норм», итог «—».
            _pay('C1', 4, <PaymentItem>[_item('cons', 800, doc: 'dB')]),
          ],
          refunds: <PaymentRefund>[_refund('R1', 'U1', 1000, 5)],
        ),
        sources: _sources(),
      );
      final d = _kpi(ctx);
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals[kKpiColContribution], isNull);
      expect(fig(d, kKpiFigureTotal).value, isNull);
      final w = d.warnings.firstWhere(
        (w) => w.contains('Возвраты без разбивки'),
      );
      expect(w, isNot(contains('Вклад всех услуг — «не более»')));
      expect(w, contains('не посчитан'));
    });

    test('CODE-R3: остаток «Не разложено по прайсу» только из отменённого '
        'счёта — не строка с нулями', () {
      final input = LedgerInput(
        range: _range,
        today: _today,
        invoices: <Invoice>[
          Invoice(
            id: 'IX',
            clinicId: 'c1',
            patientName: 'Пациент IX',
            items: const <PaymentItem>[
              PaymentItem(service: 'Своя услуга', price: 300),
            ],
            total: 300,
            status: kInvoiceCancelled,
            cancelReason: 'ошибка регистратора',
            day: '2026-12-04',
            createdBy: 'k1',
            createdAt: DateTime(2026, 12, 4, 12),
          ),
        ],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final ctx = _ctxOf(input, sources: _sources());
      // Отчёт 10 держит остаток (с нулями) — значит, причина не в данных.
      final base = buildReport(kReportServices, ctx);
      expect(base.rows.where((r) => r.id == '~unlinked'), isNotEmpty);
      final d = _kpi(ctx);
      expect(d.rows, isEmpty, reason: '${d.rows.map((r) => r.id)}');
    });

    test('CODE-R4: подытог и итог поиска по одним остаткам — графы вклада '
        'пустые, а не «0»', () {
      final ctx = _ctxOf(
        _input(
          _range,
          <Payment>[
            _pay('U1', 3, <PaymentItem>[
              _item('uzi', 1500, doc: 'dA', name: 'УЗИ печени'),
            ], refunded: 1000),
          ],
          refunds: <PaymentRefund>[_refund('R1', 'U1', 1000, 5)],
        ),
        sources: _sources(),
      );
      final d = _kpi(ctx);
      const empty = <String>[
        kKpiColMaterials,
        kKpiColPercent,
        kKpiColContribution,
      ];
      // Группа ABC «—» — только «Возвраты без разбивки».
      final grouped = buildReportTable(
        d,
        const ReportViewState(groupKey: kKpiColAbc),
      );
      final sub = grouped.lines.firstWhere(
        (l) =>
            l.kind == ReportLineKind.subtotal &&
            l.totals!.count == 1 &&
            reportNumericOf(l.totals![kKpiColNet]) == -1000,
      );
      for (final k in empty) {
        expect(formatReportTotal(sub.totals!, d.column(k)!), '', reason: k);
      }
      // Поиск «без разбивки» — итог по одной строке остатка.
      final found = buildReportTable(
        d,
        const ReportViewState(query: 'без разбивки'),
      );
      expect(found.rowCount, 1);
      for (final k in empty) {
        expect(formatReportTotal(found.totals, d.column(k)!), '', reason: k);
      }
      // Телефон: закреплённый итог — выручка, а не «вклад» с пустым числом;
      // «расходники 0» и «процент врачам 0» не печатаются.
      final card = kReportCardSummaries['service_kpi']!;
      expect(
        reportCardTotalColumn(found.columns, card, totals: found.totals)?.key,
        kKpiColNet,
      );
      final texts = reportCardTotalFigureTexts(
        found.totals,
        found.columns,
        card,
      );
      expect(
        texts.where((t) => t.contains('расходники') || t.contains('процент')),
        isEmpty,
        reason: '$texts',
      );
      // Без поиска итог вклада прежний — «не более 1 166».
      final all = buildReportTable(d, const ReportViewState());
      expect(
        _n(formatReportTotal(all.totals, d.column(kKpiColContribution)!)),
        'не более 1 166',
      );
      // Excel: в «ИТОГО» поиска графы вклада — пустые, а не 0.
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(found, _meta(d)));
      final sheet = book.tables[safeSheetName(kReportServiceKpi.fullTitle)]!;
      final head = sheet.rows.firstWhere(
        (r) => r.isNotEmpty && r.first?.value?.toString() == 'Услуга',
      );
      final itog = sheet.rows.firstWhere(
        (r) =>
            r.isNotEmpty &&
            (r.first?.value?.toString() ?? '').startsWith('ИТОГО'),
      );
      for (final k in empty) {
        final i = head.indexWhere(
          (c) => c?.value?.toString() == d.column(k)!.label,
        );
        expect(i, greaterThan(0), reason: k);
        expect(itog[i]?.value?.toString() ?? '', '', reason: k);
      }
    });
  });
}
