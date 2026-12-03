// Честность отчётов: замечания финальной сверки после переделки графиков.
// Каждая проверка воспроизводит найденное сверщиком и падала на прежнем
// коде по своей причине: доли полосы «целое из частей» от неполной базы,
// доли по дням от неполной суммы дня, «Итого» без «не менее» в отчётах 5,
// 6 и 11, счёт платежей без «не менее», PDF без оговорок, обрезанная
// оговорка среднего чека, «0» в ИТОГО Excel при упавшем разделе.
import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/presentation/overview/breakdown_charts.dart';
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

final DateRange _range = DateRange(
  DateTime(2026, 11, 10),
  DateTime(2026, 11, 14),
);
final DateTime _now = DateTime(2026, 11, 14, 19);
String _day(int d) => '2026-11-$d';

Payment _p(
  String id,
  int d,
  num total, {
  String method = kPayCash,
  String? shift,
}) => Payment(
  id: id,
  clinicId: 'cl',
  patientId: 'pt$id',
  patientName: 'Больной $id',
  items: <PaymentItem>[
    PaymentItem(service: 'Фибросканирование', price: total, serviceId: 'fs'),
  ],
  total: total,
  method: method,
  status: kPayPaid,
  day: _day(d),
  createdBy: 'u1',
  shiftId: shift,
  createdAt: DateTime(2026, 11, d, 11),
);

// Наличные и карта — в каждый из двух дней, перевод — в третий.
final List<Payment> _pays = <Payment>[
  _p('X1', 10, 2000),
  _p('X2', 10, 6000, method: kPayCard),
  _p('X3', 11, 1500),
  _p('X4', 11, 1500, method: kPayCard),
  _p('X5', 12, 3000, method: kPayTransfer),
];

// Один полный возврат (вся сумма платежа), один частичный.
final List<PaymentRefund> _refs = <PaymentRefund>[
  PaymentRefund(
    id: 'Z1',
    clinicId: 'cl',
    paymentId: 'X3',
    amount: 1500,
    amounts: const MethodAmounts(cash: 1500),
    reason: 'Отказ',
    refundDay: _day(12),
    createdBy: 'u1',
    createdAt: DateTime(2026, 11, 12, 15),
  ),
  PaymentRefund(
    id: 'Z2',
    clinicId: 'cl',
    paymentId: 'X2',
    amount: 1000,
    amounts: const MethodAmounts(card: 1000),
    reason: 'Ошибка',
    refundDay: _day(13),
    createdBy: 'u1',
    createdAt: DateTime(2026, 11, 13, 15),
  ),
];

ReportContext _ctx(LedgerCompleteness c, {List<Payment>? pays}) {
  final ps = pays ?? _pays;
  final input = LedgerInput(
    range: _range,
    today: _now,
    payments: c.isFailed(kSecPayments) ? const <Payment>[] : ps,
    refunds: c.isFailed(kSecRefunds) ? const <PaymentRefund>[] : _refs,
    paymentLookup: <String, Payment>{for (final p in ps) p.id: p},
    completeness: c,
    staffNames: const <String, String>{'u1': 'Кассир'},
    clinicNames: const <String, String>{'cl': 'Цадмир'},
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '10.11.2026 – 14.11.2026',
    today: _now,
    clinicLabel: 'Цадмир',
  );
}

const LedgerCompleteness _payT = LedgerCompleteness(
  truncated: <String>{kSecPayments},
);
const LedgerCompleteness _refT = LedgerCompleteness(
  truncated: <String>{kSecRefunds},
);

ReportColumn _col(ReportTable t, String k) =>
    t.columns.firstWhere((c) => c.key == k);

Future<void> _pump(WidgetTester tester, Widget child, {double w = 1000}) async {
  tester.view.physicalSize = Size(w, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: KozTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: w, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Доля на экране: «27 %» (пробел обычный, неразрывный или узкий).
final RegExp _pct = RegExp(r'\d[\s  ]*%');

List<String> _pctTexts(Finder root) => <String>[
  for (final e
      in find.descendant(of: root, matching: find.byType(RichText)).evaluate())
    (e.widget as RichText).text.toPlainText(),
].where(_pct.hasMatch).toList();

Widget _chartView(ReportChart ch) => ReportChartView(
  chart: ch,
  prefs: const ReportVisualPrefs(),
  onPrefs: (_) {},
  onDrill: (_) {},
);

ReportVisual _visual(String id, ReportVisualInput input) =>
    reportVisualFor(id)!.build(input)!;

Future<void> _realFonts(WidgetTester tester) => tester.runAsync(() async {
  Future<ByteData> read(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  await (FontLoader(
    AppTypography.golos,
  )..addFont(read('fonts/GolosText.ttf'))).load();
  await (FontLoader(
    AppTypography.manrope,
  )..addFont(read('fonts/Manrope.ttf'))).load();
});

void main() {
  // ── H-1. Полоса «целое из частей»: доли от неполной базы ────────────────
  // Сверщик: платежи усечены — таблица отчёта 6 пишет в «Доле поступлений»
  // «—» и предупреждает, а полоса над ней печатала «27 % · 2 700». То же в
  // отчёте 7 «По видам», в отчёте 11 «Клиника × способ» и на «Обзоре».
  group('полоса частей: доли от неполной базы не печатаются', () {
    testWidgets('6. «Итогом», платежи усечены', (tester) async {
      final input = visualInputFor(kReportMethods, _ctx(_payT));
      // Таблица долей не даёт — и график не должен.
      expect([
        for (final r in input.table.rows) r['share'],
      ], everyElement(isNull));
      final ch = _visual(
        'methods',
        input,
      ).charts.firstWhere((c) => c.id == 'methods-bar');
      expect((ch.variants.first.spec as SegmentsSpec).sharesPartial, isTrue);
      await _pump(tester, _chartView(ch));
      expect(_pctTexts(find.byType(ReportChartView)), isEmpty);
      expect(find.text(RankedBars.partialSharesNote), findsOneWidget);
    });

    testWidgets('7. «По видам», возвраты усечены', (tester) async {
      final input = visualInputFor(kReportRefunds, _ctx(_refT));
      expect(
        formatReportTotal(input.table.totals, _col(input.table, 'amount')),
        startsWith('не менее'),
      );
      final ch = _visual('refunds', input).charts.first;
      final kinds = ch.variants.firstWhere((x) => x.label == 'По видам');
      await _pump(
        tester,
        _chartView(
          ReportChart(id: ch.id, variants: <ReportChartVariant>[kinds]),
        ),
      );
      expect(_pctTexts(find.byType(ReportChartView)), isEmpty);
      expect(find.text(RankedBars.partialSharesNote), findsOneWidget);
    });

    testWidgets('11. одна клиника × способ, платежи усечены', (tester) async {
      final input = visualInputFor(
        kReportClinics,
        _ctx(_payT),
        filters: const <String, String?>{'view': 'method'},
      );
      final ch = _visual(
        'clinics',
        input,
      ).charts.firstWhere((c) => c.id == 'clinics-methods');
      final received = ch.variants.firstWhere(
        (v) => (v.spec as SegmentsSpec).segments.isNotEmpty,
      );
      expect(received.subtitle ?? '', isNot(contains('доля')));
      await _pump(
        tester,
        _chartView(
          ReportChart(id: ch.id, variants: <ReportChartVariant>[received]),
        ),
      );
      expect(_pctTexts(find.byType(ReportChartView)), isEmpty);
      expect(find.text(RankedBars.partialSharesNote), findsOneWidget);
    });

    testWidgets('«Обзор» «Способы оплаты», платежи усечены', (tester) async {
      await _pump(
        tester,
        MethodsCard(current: _ctx(_payT).ledger, periodLabel: 'период'),
      );
      expect(_pctTexts(find.byType(MethodsCard)), isEmpty);
    });

    testWidgets('полные данные — доли на месте', (tester) async {
      final input = visualInputFor(
        kReportMethods,
        _ctx(const LedgerCompleteness()),
      );
      final ch = _visual(
        'methods',
        input,
      ).charts.firstWhere((c) => c.id == 'methods-bar');
      await _pump(tester, _chartView(ch));
      expect(_pctTexts(find.byType(ReportChartView)), isNotEmpty);
      expect(find.text(RankedBars.partialSharesNote), findsNothing);
      await _pump(
        tester,
        MethodsCard(
          current: _ctx(const LedgerCompleteness()).ledger,
          periodLabel: 'период',
        ),
      );
      expect(_pctTexts(find.byType(MethodsCard)), isNotEmpty);
    });

    testWidgets('набор: SegmentedBar и SegmentRows с sharesHidden', (
      tester,
    ) async {
      const segs = <BarSegment>[
        BarSegment('Наличные', 3500, Color(0xFF0F9D8F)),
        BarSegment('Карта', 7500, Color(0xFF3E7CC4)),
        BarSegment('Перевод', 3000, Color(0xFFB07A2A)),
      ];
      await _pump(
        tester,
        const Column(
          children: [
            SegmentedBar(segments: segs, sharesHidden: true),
            SegmentRows(segments: segs, sharesHidden: true),
          ],
        ),
      );
      expect(_pctTexts(find.byType(Column).first), isEmpty);
      final sem = tester.getSemantics(find.byType(SegmentedBar));
      expect(sem.label, isNot(matches(_pct)));
    });
  });

  // ── H-2. «Способ × день»: доли дня от неполных платежей ─────────────────
  test('6 × день, платежи усечены: доли по дням не посчитаны', () {
    // В периоде только наличные и карта — оба в каждый день с деньгами:
    // слоты «Доли 100 %» были полностью известны, хотя таблица — «—».
    final input = visualInputFor(
      kReportMethods,
      _ctx(
        _payT,
        pays: <Payment>[
          _p('Y1', 10, 2000),
          _p('Y2', 10, 6000, method: kPayCard),
          _p('Y3', 11, 1500),
          _p('Y4', 11, 1500, method: kPayCard),
        ],
      ),
      filters: const <String, String?>{'view': 'day'},
    );
    final v = _visual('methods', input);
    final shares = variantOf(v, 'methods-day', 'Доли 100 %');
    final spec = shares.spec as TimeColumnsSpec;
    final known = <ColumnSlotSpec>[
      for (final s in spec.slots)
        if (!s.above.contains(null) && s.above.any((x) => (x ?? 0) > 0)) s,
    ];
    expect(
      shares.problem?.kind == ReportProblemKind.partial || known.isEmpty,
      isTrue,
      reason: 'доли дня от неполной суммы — известные слоты: ${known.length}',
    );
    final sums = variantOf(v, 'methods-day', 'Суммы').spec as TimeColumnsSpec;
    final tips = <String>[
      for (final s in sums.slots)
        for (final l in s.tip)
          if (l.text.contains('%')) l.text,
    ];
    expect(tips, isEmpty);
  });

  test('6 × день, «Возвраты», платежи усечены: возвраты — не «не менее»', () {
    // Сверщик (H-11): ряды «Суммы» брали неполноту из платежей, а не из
    // раздела ряда — полные возвраты подписывались «не менее».
    final input = visualInputFor(
      kReportMethods,
      _ctx(_payT),
      filters: const <String, String?>{'view': 'day', 'type': 'refund'},
    );
    expect(input.table.totals.isPartial('refunds'), isFalse);
    final v = _visual('methods', input);
    final sums = variantOf(v, 'methods-day', 'Суммы').spec as TimeColumnsSpec;
    expect([for (final s in sums.above) s.partial], everyElement(isFalse));
  });

  // ── H-3. Отчёт 5: «Итого» «Поступило» при усечённых платежах ────────────
  test('5. По сменам, платежи усечены, у каждой смены есть платёж', () {
    final s1 = CashShift(
      id: 'sA',
      day: _day(10),
      openedAt: DateTime(2026, 11, 10, 8),
      openedBy: 'u1',
      closedAt: DateTime(2026, 11, 10, 20),
      closedBy: 'u1',
      openingAmount: 100,
      countedAmount: 2100,
      expectedAmount: 2100,
      difference: 0,
      status: kShiftClosed,
      report: const ShiftReport(
        opening: 100,
        expectedCash: 2100,
        counted: 2100,
        difference: 0,
      ),
    );
    final s2 = CashShift(
      id: 'sB',
      day: _day(11),
      openedAt: DateTime(2026, 11, 11, 8),
      openedBy: 'u1',
      openingAmount: 0,
      status: kShiftOpen,
    );
    final input = LedgerInput(
      range: _range,
      today: _now,
      payments: <Payment>[
        _p('Q1', 10, 2000, shift: 'sA'),
        _p('Q2', 11, 700, shift: 'sB'),
      ],
      shifts: <CashShift>[s1, s2],
      openShift: s2,
      completeness: _payT,
      postCloseAdjustments: const [],
      staffNames: const <String, String>{'u1': 'Кассир'},
      clinicNames: const <String, String>{'cl': 'Цадмир'},
    );
    final ctx = ReportContext(
      ledger: FinanceLedger.compute(input),
      input: input,
      periodLabel: 'п',
      today: _now,
      clinicLabel: 'Цадмир',
    );
    final t5 = buildReportTable(
      buildReport(kReportShifts, ctx),
      const ReportViewState(),
    );
    expect(t5.totals['received'], 2700);
    expect(t5.totals.isPartial('received'), isTrue);
    expect(
      formatReportTotal(t5.totals, _col(t5, 'received')),
      startsWith('не менее'),
    );
  });

  // ── H-4. Отчёт 6, отбор «Оплаты»: «Чистыми» = «Поступило» ──────────────
  test('6. отбор «Оплаты»/«Оплаты долгов», платежи усечены — «Чистыми»', () {
    for (final type in <String>['sale', 'debt']) {
      for (final view in <String>['method', 'type', 'day']) {
        final f = <String, String?>{'view': view, 'type': type};
        final data = buildReport(kReportMethods, _ctx(_payT), f);
        final t = buildReportTable(data, ReportViewState(filters: f));
        if (t.totals['net'] != null && t.rowCount > 0) {
          expect(t.totals.isPartial('net'), isTrue, reason: '$type $view');
        }
        if (view == 'method') continue;
        final grouped = buildReportTable(
          data,
          ReportViewState(filters: f, groupKey: 'name'),
        );
        for (final l in grouped.lines) {
          if (l.kind != ReportLineKind.subtotal) continue;
          if (l.totals!['net'] == null) continue;
          expect(
            l.totals!.isPartial('net'),
            isTrue,
            reason: '$type $view: подытог «${l.label}»',
          );
        }
      }
    }
  });

  // ── H-5. Отчёт 11: «Платежей» при усечённых платежах ───────────────────
  test('11. по клиникам, платежи усечены — «Платежей» «не менее»', () {
    final t = visualInputFor(
      kReportClinics,
      _ctx(_payT),
      filters: const <String, String?>{'view': 'clinic'},
    ).table;
    expect(_col(t, 'checks').summable, isTrue);
    expect(t.totals.isPartial('checks'), isTrue);
    expect(formatReportTotal(t.totals, _col(t, 'checks')), 'не менее 5');
  });

  // ── H-6. Отчёт 6: счёт платежей под главной цифрой ─────────────────────
  test('6. платежи усечены — «не менее 5 платежей» под главной цифрой', () {
    final input = visualInputFor(kReportMethods, _ctx(_payT));
    final fig = input.data.summary.firstWhere(
      (f) => f.label == 'Платежей за период',
    );
    expect(fig.partial, isTrue);
    final v = _visual('methods', input);
    expect(v.usedSummary, contains('Платежей за период'));
    expect(v.hero!.sub, contains('не менее 5 платежей'));
  });

  // ── H-7. PDF и Excel: «не менее» и оговорка у цифр сводки ─────────────
  group('выгрузка: цифры сводки с «не менее» и оговоркой', () {
    ReportExportMeta meta(ReportData data) => ReportExportMeta(
      title: '1. Доходы',
      clinic: 'Цадмир',
      period: 'ноябрь',
      generatedAt: DateTime(2026, 11, 14, 19),
      generatedBy: 'Проверка',
      warnings: data.warnings,
      summary: data.summary,
    );

    test('Excel «Параметры»: «Уникальных пациентов» — «не менее 5»', () {
      final data = buildReport(kReportIncome, _ctx(_payT));
      final t = buildReportTable(data, const ReportViewState());
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(t, meta(data)));
      final params = book.tables[kReportParamsSheet]!;
      final row = params.rows.firstWhere(
        (r) => '${r.first?.value}' == 'Уникальных пациентов',
      );
      expect('${row[1]?.value}', startsWith('не менее 5'));
    });

    test('PDF: строка сводки — «не менее» и оговорка среднего чека', () {
      final data = buildReport(kReportIncome, _ctx(_payT));
      final patients = data.summary.firstWhere(
        (f) => f.label == 'Уникальных пациентов',
      );
      expect(patients.partial, isTrue);
      expect(reportPdfSummaryLine(patients), contains('не менее 5'));
      final avg = data.summary.firstWhere((f) => f.label == 'Средний чек');
      final line = reportPdfSummaryLine(avg);
      expect(line, isNot(contains('не менее')));
      expect(line, contains('может измениться в любую сторону'));
    });
  });

  // ── H-8. Оговорка «Среднего чека» не обрезана многоточием ──────────────
  for (final screen in <double>[360, 1440]) {
    testWidgets('1. Доходы, платежи усечены: оговорка видна целиком, $screen', (
      tester,
    ) async {
      await _realFonts(tester);
      final input = visualInputFor(kReportIncome, _ctx(_payT));
      final v = _visual('income', input);
      final w = screen >= 760 ? 1280.0 : screen - 32;
      await _pump(
        tester,
        ReportFiguresView(
          visual: v,
          summary: input.data.summary,
          compact: screen < 760,
        ),
        w: w,
      );
      final cut = <String>[];
      var seen = false;
      for (final e in find.byType(RichText).evaluate()) {
        final ro = e.renderObject;
        if (ro is! RenderParagraph) continue;
        final s = ro.text.toPlainText();
        if (!s.contains('неполн')) continue;
        seen = true;
        if (ro.didExceedMaxLines) cut.add(s);
      }
      expect(seen, isTrue, reason: 'оговорки о неполноте на плитках нет');
      expect(cut, isEmpty);
    });
  }

  // ── H-9. Excel: пустая таблица при упавшем разделе — не «ИТОГО 0» ──────
  test('6 × день, «Оплаты», платежи не загрузились — в Excel нет ИТОГО 0', () {
    final ctx = _ctx(const LedgerCompleteness(failed: <String>{kSecPayments}));
    final input = visualInputFor(
      kReportMethods,
      ctx,
      filters: const <String, String?>{'view': 'day', 'type': 'sale'},
    );
    final t = input.table;
    expect(t.isEmpty, isTrue);
    final m = ReportExportMeta(
      title: '6. По способам оплаты',
      clinic: 'Цадмир',
      period: 'ноябрь',
      generatedAt: DateTime(2026, 11, 14, 19),
      generatedBy: 'Проверка',
      warnings: input.data.warnings,
    );
    final sheet = xls.Excel.decodeBytes(
      encodeReportWorkbook(t, m),
    ).tables[safeSheetName(m.title)]!;
    final totals = sheet.rows.where(
      (r) => '${r.first?.value}'.startsWith('ИТОГО'),
    );
    expect(totals, isEmpty);
    for (final r in sheet.rows) {
      for (final cell in r) {
        final v = cell?.value;
        expect(
          v is xls.IntCellValue || v is xls.DoubleCellValue,
          isFalse,
          reason: 'число в пустой выгрузке: ${r.map((c) => c?.value)}',
        );
      }
    }
  });

  // ── R-5 / H-13. Отчёт 8: пациенты по ключу карты, а долги без карты —
  // словами ──────────────────────────────────────────────────────────────
  // R-5: сторож H6 собирал строки руками с 'patientKey' — потеря ключа в
  // самом определении отчёта ничем не ловилась (два счёта одного пациента
  // считались бы двумя должниками). H-13: долг без карты считается
  // отдельным пациентом, но нигде не было сказано, что это допущение, а в
  // «Крупнейших должниках» стояли две одинаковые строки «Иванов Иван».
  group('8. Дебиторка: ключ пациента из определения', () {
    Invoice inv(
      String id,
      num total, {
      String? patient,
      String? name,
      String? day,
    }) => Invoice(
      id: id,
      clinicId: 'cl',
      patientId: patient,
      patientName: name ?? 'Асанов Бакыт',
      items: <PaymentItem>[
        PaymentItem(service: 'УЗИ печени', price: total, serviceId: 'us'),
      ],
      total: total,
      status: kInvoiceOpen,
      day: day ?? _day(11),
      createdBy: 'u1',
      createdAt: DateTime(2026, 11, 11, 10),
    );

    ReportContext ctx() {
      final invoices = <Invoice>[
        inv('I1', 500, patient: 'pA'),
        inv('I2', 700, patient: 'pA'),
        inv('I3', 900, name: 'Иванов Иван'),
        // Старше месяца — вторая корзина возраста.
        inv('I4', 300, name: 'Иванов Иван', day: '2026-10-01'),
      ];
      final input = LedgerInput(
        range: _range,
        today: _now,
        invoices: invoices,
        receivables: ReceivablesSnapshot(invoices: invoices),
        staffNames: const <String, String>{'u1': 'Кассир'},
        clinicNames: const <String, String>{'cl': 'Цадмир'},
      );
      return ReportContext(
        ledger: FinanceLedger.compute(input),
        input: input,
        periodLabel: 'п',
        today: _now,
        clinicLabel: 'Цадмир',
      );
    }

    test('строки несут ключ карты; аноним — свой документ', () {
      final data = buildReport(kReportReceivables, ctx());
      final keys = <String, Object?>{
        for (final r in data.rows) r.id: r[kReceivablePatientKey],
      };
      expect(keys['invoices/I1'], 'pA');
      expect(keys['invoices/I2'], 'pA');
      expect(keys['invoices/I3'], 'invoices/I3');
      expect(keys['invoices/I4'], 'invoices/I4');
    });

    test(
      'плитка и корзины: пациенты по карте, и сказано про долги без карты',
      () {
        final input = visualInputFor(kReportReceivables, ctx());
        final v = _visual('receivables', input);
        final tile = v.stats.firstWhere(
          (s) => s.label == 'Пациентов-должников',
        );
        expect(tile.value, 3);
        expect(tile.sub, contains('без карты'));
        expect(v.hero!.sub, contains('без карты'));
        final ages = v.charts
            .firstWhere((c) => c.id == 'receivables-age')
            .variants
            .first
            .spec;
        final slots = (ages as BucketColumnsSpec).slots;
        // 0–30 дней: два счёта Асанова и один без карты — два пациента.
        expect(
          slots.map((s) => s.sublabel).whereType<String>(),
          containsAll(<String>['2 пациента', '1 пациент']),
        );
      },
    );

    test('«Крупнейшие должники»: однофамильцы без карты различимы', () {
      final input = visualInputFor(kReportReceivables, ctx());
      final debtors = _visual(
        'receivables',
        input,
      ).charts.firstWhere((c) => c.id == 'receivables-debtors');
      final items = (debtors.variants.first.spec as RankedSpec).items;
      expect(items, hasLength(3));
      final labels = items.map((e) => e.label).toList();
      expect(labels.toSet(), hasLength(3), reason: '$labels');
    });
  });

  // ── H-10. Причина «не менее» в выгрузке ───────────────────────────────
  test('выгрузка: «не менее» объяснено разделом, а «—» не перечислено', () {
    final data = buildReport(kReportIncome, _ctx(_payT));
    final t = buildReportTable(data, const ReportViewState());
    final note = reportPartialTotalsNote(t.totals, t.columns);
    expect(note, contains('прочитан не весь'));
    for (final c in t.columns) {
      if (!c.summable || !t.totals.isPartial(c.key)) continue;
      if (t.totals[c.key] == null) {
        expect(note, isNot(contains(c.label)), reason: '«—» — не «не менее»');
      }
    }
  });
}
