import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/auth/module_access.dart' show kkmEnabledProvider;
import 'package:cadmir/core/charts/chart_card.dart';
import 'package:cadmir/core/charts/ranked_bars.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/finance_repository.dart'
    show FinanceSources;
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/presentation/reports/report_view.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_service_change.dart';
import 'package:cadmir/features/finance/reports/report_service_kpi.dart'
    show kReportServiceKpi;
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_slices.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;

import 'report_visuals_helpers.dart';

/// ТЗ «KPI по услугам», этап 1: отчёт 10 «По услугам» показывает, как
/// изменилась каждая услуга к прошлому периоду.
///
/// Что держат эти тесты:
///  * строки сопоставляются по `service_id`, а не по названию:
///    переименованная услуга — одна строка;
///  * услуга, которой в прошлом периоде не было, — «новая», а не «+∞ %»;
///  * услуга, по которой в этом периоде начислений нет, а в прошлом были, —
///    строкой с нулём: иначе «Падают сильнее всего» молчал бы о самом
///    сильном падении;
///  * неполные данные ЛЮБОЙ стороны — «—» и слова, никогда не изменение,
///    посчитанное от нижней границы;
///  * остатки («не разложено», «без разбивки») — без изменения, с причиной;
///  * выгрузка несёт те же колонки, прочерки и пометки;
///  * график — отметка прошлого периода у каждой полосы, доли и ABC прежние.

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 10),
);
final DateRange _prevRange = DateRange(
  DateTime(2026, 11, 21),
  DateTime(2026, 11, 30),
);
final DateTime _today = DateTime(2026, 12, 7, 15);

String _iso(int month, int day) =>
    '2026-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

PaymentItem _item(String? svc, num price, {String? name, String? doc}) =>
    PaymentItem(
      service: name ?? 'Услуга $svc',
      price: price,
      serviceId: svc,
      performerId: doc,
      performerName: doc == null ? null : 'Врач $doc',
    );

Payment _pay(
  String id,
  int month,
  int day,
  num total, {
  required List<PaymentItem> items,
  num? refundedAmount,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: items,
  total: total,
  method: kPayCash,
  status: kPayPaid,
  day: _iso(month, day),
  refundedAmount: refundedAmount,
  createdBy: 'k1',
  createdAt: DateTime(2026, month, day, 12),
);

/// Этот период, 01–10.12.
final List<Payment> _current = <Payment>[
  _pay(
    'P1',
    12,
    1,
    1500,
    items: <PaymentItem>[
      _item('fib', 1000, name: 'Фиброскан', doc: 'd1'),
      _item('cons', 500, name: 'Консультация', doc: 'd2'),
    ],
  ),
  // Сумма чека больше суммы строк: 100 — «Не разложено по прайсу».
  _pay(
    'P2',
    12,
    2,
    900,
    items: <PaymentItem>[_item('cons', 800, name: 'Консультация', doc: 'd2')],
  ),
  // Новой услуги в прошлом периоде не было.
  _pay(
    'P3',
    12,
    3,
    3200,
    items: <PaymentItem>[_item('hcv', 3200, name: 'ПЦР ВГС', doc: 'd3')],
  ),
  // Та же услуга прайса, что «УЗИ печени» в ноябре, — переименована.
  _pay(
    'P4',
    12,
    4,
    600,
    items: <PaymentItem>[
      _item('uzi', 600, name: 'УЗИ печени (расширенное)', doc: 'd3'),
    ],
  ),
  // Частичный возврат 300 (R1) — «Возвраты без разбивки».
  _pay(
    'P5',
    12,
    5,
    1000,
    refundedAmount: 300,
    items: <PaymentItem>[_item('fib', 1000, name: 'Фиброскан', doc: 'd1')],
  ),
];

final List<PaymentRefund> _currentRefunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 300,
    amounts: const MethodAmounts(cash: 300),
    reason: 'Часть не оказана',
    refundDay: _iso(12, 6),
    createdBy: 'k1',
    createdAt: DateTime(2026, 12, 6, 14),
  ),
];

/// Прошлый период, 21–30.11.
final List<Payment> _previous = <Payment>[
  _pay(
    'Q1',
    11,
    21,
    1500,
    items: <PaymentItem>[_item('fib', 1500, name: 'Фиброскан', doc: 'd1')],
  ),
  _pay(
    'Q2',
    11,
    22,
    500,
    items: <PaymentItem>[_item('cons', 500, name: 'Консультация', doc: 'd2')],
  ),
  _pay(
    'Q3',
    11,
    23,
    400,
    items: <PaymentItem>[_item('uzi', 400, name: 'УЗИ печени', doc: 'd3')],
  ),
  // В декабре биохимию не продавали ни разу.
  _pay(
    'Q4',
    11,
    24,
    700,
    items: <PaymentItem>[_item('bio', 700, name: 'Биохимия', doc: 'd3')],
  ),
  // «Своя услуга» без прайса — остаток прошлого периода.
  _pay(
    'Q5',
    11,
    25,
    200,
    items: <PaymentItem>[_item(null, 200, name: 'Своя услуга')],
  ),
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
  staffNames: const <String, String>{'k1': 'Кассир Первая'},
  clinicNames: const <String, String>{'c1': 'Цадмир'},
  completeness: completeness,
);

ReportContext _ctxOf(
  LedgerInput input, {
  ReportPrevious previous = ReportPrevious.off,
}) => ReportContext(
  ledger: FinanceLedger.compute(input),
  input: input,
  periodLabel: periodLabel(input.range, bare: true),
  today: _today,
  clinicLabel: 'Цадмир',
  previous: previous,
);

const String _prevLabel = 'прошлые 10 дней (21.11.2026 – 30.11.2026)';

/// Отчёт за декабрь со сравнением с 21–30.11 в состоянии [state].
ReportContext _ctx({
  ReportPreviousState state = ReportPreviousState.ready,
  LedgerCompleteness current = const LedgerCompleteness(),
  LedgerCompleteness previous = const LedgerCompleteness(),
}) {
  final prev = _ctxOf(_input(_prevRange, _previous, completeness: previous));
  return _ctxOf(
    _input(_range, _current, refunds: _currentRefunds, completeness: current),
    previous: ReportPrevious(
      state: state,
      ctx: state == ReportPreviousState.ready ? prev : null,
      label: _prevLabel,
    ),
  );
}

ReportData _services(
  ReportContext ctx, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReport(kReportServices, ctx, f);

ReportRow _row(ReportData d, String id) => d.rows.firstWhere((r) => r.id == id);

const List<String> _changeKeys = <String>[
  kChangeAccruedDiff,
  kChangeAccruedPct,
  kChangeQtyDiff,
  kChangeQtyPct,
];

void main() {
  group('изменение к прошлому периоду — по service_id', () {
    final data = _services(_ctx());

    test('колонки изменения есть, подписи — словами и с единицей', () {
      final cols = <String, ReportColumn>{
        for (final c in data.columns) c.key: c,
      };
      for (final k in _changeKeys) {
        expect(cols.containsKey(k), isTrue, reason: k);
        expect(cols[k]!.signed, isTrue, reason: '$k — со знаком');
        // Изменение не суммируется: «Итого» изменений по услугам без
        // остатков не равнялось бы изменению «Итого» начисленного.
        expect(cols[k]!.summable, isFalse, reason: k);
      }
      expect(cols[kChangeAccruedDiff]!.label, 'Изм. начисленного, сом');
      expect(cols[kChangeAccruedPct]!.label, 'Изм. начисленного, %');
      expect(cols[kChangeQtyDiff]!.label, 'Изм. числа услуг');
      expect(cols[kChangeQtyPct]!.label, 'Изм. числа услуг, %');
      // Колонки изменения — после «Начислено», ABC — последней.
      final keys = data.columns.map((c) => c.key).toList();
      expect(
        keys.indexOf(kChangeAccruedDiff),
        greaterThan(keys.indexOf('accrued')),
      );
      expect(keys.last, 'abc');
    });

    test('рост услуги — в сом и в %, количество — в штуках и в %', () {
      final fib = _row(data, 'fib');
      expect(fib['accrued'], 2000);
      expect(fib[kChangeAccruedDiff], 500);
      expect(fib[kChangeAccruedPct], closeTo(33.3, 0.05));
      expect(fib[kChangeQtyDiff], 1);
      expect(fib[kChangeQtyPct], 100);
      final cons = _row(data, 'cons');
      expect(cons[kChangeAccruedDiff], 800);
      expect(cons[kChangeAccruedPct], 160);
    });

    test('переименованная услуга — одна строка, сравнение по service_id', () {
      final uzi = data.rows.where((r) => r.id == 'uzi').toList();
      expect(uzi, hasLength(1));
      // Название — как в этом периоде; прошлое «УЗИ печени» строкой не
      // становится.
      expect(uzi.single['name'], 'УЗИ печени (расширенное)');
      expect(
        data.rows.where((r) => '${r['name']}'.startsWith('УЗИ')),
        hasLength(1),
      );
      expect(uzi.single[kChangeAccruedDiff], 200);
      expect(uzi.single[kChangeAccruedPct], 50);
      expect(uzi.single[kChangeQtyDiff], 0);
      expect(uzi.single[kChangeQtyPct], 0);
    });

    test('новая услуга — «новая», а не бесконечность процентов', () {
      final hcv = _row(data, 'hcv');
      expect(hcv[kChangeAccruedDiff], 3200);
      expect(hcv[kChangeAccruedPct], kChangeNew);
      expect(hcv[kChangeQtyPct], kChangeNew);
      expect(hcv.marks, contains(kMarkNewService));
      final col = data.column(kChangeAccruedPct)!;
      expect(reportCellText(hcv, col), 'новая');
    });

    test('выбывшая услуга — строкой с нулём и падением на 100 %', () {
      final bio = _row(data, 'bio');
      expect(bio['name'], 'Биохимия');
      expect(bio['qty'], 0);
      expect(bio['accrued'], 0);
      expect(bio[kChangeAccruedDiff], -700);
      expect(bio[kChangeAccruedPct], -100);
      expect(bio[kChangeQtyDiff], -1);
      expect(bio[kChangeQtyPct], -100);
      expect(bio.marks, contains(kMarkGoneService));
      expect(isGoneServiceRow(bio), isTrue);
      // Группа ABC у услуги без начислений не применима — пусто, а не «C».
      expect(bio.applies('abc'), isFalse);
      // Операций этого периода у строки нет — расшифровки до операций нет,
      // но есть подробности словами.
      expect(bio.drill, isNull);
      expect(bio.details, isNotNull);
      // Итоги колонок от выбывшей строки не меняются.
      final withGone = buildReportTable(data, const ReportViewState());
      final off = buildReportTable(
        _services(_ctx(state: ReportPreviousState.off)),
        const ReportViewState(),
      );
      for (final k in <String>['qty', 'accrued', 'refunds', 'net']) {
        expect(withGone.totals[k], off.totals[k], reason: k);
      }
    });

    test('сумма изменений по услугам = разность начисленного по услугам', () {
      num sum(ReportData d, String key) => d.rows
          .where((r) => !r.id.startsWith('~'))
          .fold<num>(0, (s, r) => s + ((r[key] as num?) ?? 0));
      final prev = _services(_ctxOf(_input(_prevRange, _previous)));
      expect(
        sum(data, kChangeAccruedDiff),
        sum(data, 'accrued') - sum(prev, 'accrued'),
      );
      expect(sum(data, kChangeAccruedDiff), 4000);
      expect(sum(data, kChangeQtyDiff), sum(data, 'qty') - sum(prev, 'qty'));
    });

    test('остатки — без изменения и с причиной', () {
      for (final id in <String>['~unlinked', kUnallocatedRefundKey]) {
        final r = _row(data, id);
        for (final k in _changeKeys) {
          expect(r.applies(k), isFalse, reason: '$id/$k');
        }
        expect(r.marks, contains(kMarkResidualNoChange), reason: id);
      }
    });

    test('пояснение называет прошлый период и правило сопоставления', () {
      final notes = data.notes.join('\n');
      expect(notes, contains(_prevLabel));
      // Правило сопоставления — словами, без кода «service_id».
      expect(notes, contains('по услуге прайса, а не по названию в чеке'));
      expect(notes, isNot(contains('service_id')));
      expect(notes, contains('новая'));
      // Полные данные — предупреждений об изменении нет.
      expect(data.warnings.where((w) => w.contains('Изменение')), isEmpty);
    });
  });

  group('неполные данные — «—», а не изменение от нижней границы', () {
    void expectAllUnknown(ReportData d, String why) {
      final services = d.rows.where((r) => !r.id.startsWith('~')).toList();
      expect(services, isNotEmpty);
      for (final r in services) {
        for (final k in _changeKeys) {
          expect(
            r.applies(k),
            isTrue,
            reason: '$why: ${r.id}/$k — колонка есть',
          );
          expect(r[k], isNull, reason: '$why: ${r.id}/$k — «—»');
        }
      }
      // Выбывшую услугу при неполных данных не угадать: её строки нет.
      expect(d.rows.where((r) => r.id == 'bio'), isEmpty, reason: why);
    }

    test('этот период прочитан не весь', () {
      final d = _services(
        _ctx(
          current: const LedgerCompleteness(truncated: <String>{kSecPayments}),
        ),
      );
      expectAllUnknown(d, 'текущий усечён');
      expect(
        d.warnings.any(
          (w) => w.contains('Изменение') && w.contains('этого периода'),
        ),
        isTrue,
      );
    });

    test('этот период: «Платежи» не загрузились', () {
      final d = _services(
        _ctx(current: const LedgerCompleteness(failed: <String>{kSecPayments})),
      );
      for (final r in d.rows.where((r) => !r.id.startsWith('~'))) {
        expect(r[kChangeAccruedDiff], isNull, reason: r.id);
      }
    });

    test('прошлый период прочитан не весь', () {
      final d = _services(
        _ctx(
          previous: const LedgerCompleteness(truncated: <String>{kSecInvoices}),
        ),
      );
      expectAllUnknown(d, 'прошлый усечён');
      expect(
        d.warnings.any(
          (w) => w.contains('Изменение') && w.contains('прошлый период'),
        ),
        isTrue,
      );
    });

    test('отбор «Прямые продажи»: усечённые счета прошлого не мешают', () {
      final d = _services(
        _ctx(
          previous: const LedgerCompleteness(truncated: <String>{kSecInvoices}),
        ),
        const <String, String?>{'accrual': 'sale'},
      );
      expect(_row(d, 'fib')[kChangeAccruedDiff], 500);
    });

    // Разрез гасит «Начислено» ВСЕХ строк, если упали платежи ИЛИ счета, —
    // при любом отборе «Начисление» (accF в _buildSlice). Раньше готовность
    // сравнения смотрела только разделы отбора: при «Прямых продажах» и
    // упавших счетах услуги этого периода показывали «—», а выбывшая
    // биохимия — уверенный 0 и «−100 %», новая ПЦР — «новая» при «—» у
    // соседей.
    test('отбор «Прямые продажи»: счета этого периода упали — «—»', () {
      final d = _services(
        _ctx(current: const LedgerCompleteness(failed: <String>{kSecInvoices})),
        const <String, String?>{'accrual': 'sale'},
      );
      expectAllUnknown(d, 'счета этого периода упали');
      expect(
        d.warnings.any(
          (w) => w.contains('Изменение') && w.contains('этого периода'),
        ),
        isTrue,
      );
    });

    test('отбор «Прямые продажи»: счета прошлого периода упали — «—»', () {
      final d = _services(
        _ctx(
          previous: const LedgerCompleteness(failed: <String>{kSecInvoices}),
        ),
        const <String, String?>{'accrual': 'sale'},
      );
      expectAllUnknown(d, 'счета прошлого упали');
      // Не «новая»: в прошлой таблице «Начислено» — «—» у всех строк.
      expect(_row(d, 'hcv')[kChangeAccruedPct], isNull);
      expect(
        d.warnings.any(
          (w) => w.contains('Изменение') && w.contains('прошлый период'),
        ),
        isTrue,
      );
    });

    test('прошлый период не загрузился', () {
      final d = _services(_ctx(state: ReportPreviousState.failed));
      expectAllUnknown(d, 'прошлый упал');
      expect(
        d.warnings.any(
          (w) => w.contains('не загрузился') && w.contains('НЕ ноль'),
        ),
        isTrue,
      );
    });

    test('прошлый период ещё загружается', () {
      final d = _services(_ctx(state: ReportPreviousState.loading));
      expectAllUnknown(d, 'загружается');
      expect(d.warnings.any((w) => w.contains('загружается')), isTrue);
    });
  });

  group('когда колонок изменения нет', () {
    test('сравнение выключено — колонок нет, сказано как включить', () {
      final d = _services(_ctx(state: ReportPreviousState.off));
      for (final k in _changeKeys) {
        expect(d.column(k), isNull, reason: k);
      }
      expect(d.sortPresets, isEmpty);
      expect(
        d.notes.any((n) => n.contains('Сравнивать с прошлым периодом')),
        isTrue,
      );
    });

    test('разрез «Услуга × врач» — без колонок изменения, с пояснением', () {
      final d = _services(_ctx(), const <String, String?>{'view': 'cross'});
      for (final k in _changeKeys) {
        expect(d.column(k), isNull, reason: k);
      }
      expect(d.notes.any((n) => n.contains('Итого по услуге')), isTrue);
    });

    test('«Услуга × врач» при выключенном сравнении — то же пояснение, а не '
        '«включите сравнение»', () {
      // Включённое сравнение в этом разрезе колонок не добавляет: совет
      // «включите» обещал бы то, чего не будет.
      final d = _services(
        _ctx(state: ReportPreviousState.off),
        const <String, String?>{'view': 'cross'},
      );
      expect(d.notes.any((n) => n.contains('Итого по услуге')), isTrue);
      expect(
        d.notes.any((n) => n.contains('Сравнивать с прошлым периодом')),
        isFalse,
      );
    });

    test('отчёт 9 «По врачам» не меняется', () {
      final d = buildReport(kReportPerformers, _ctx());
      for (final k in _changeKeys) {
        expect(d.column(k), isNull, reason: k);
      }
    });
  });

  group('порядок «Растут» / «Падают сильнее всего»', () {
    final data = _services(_ctx());

    test('варианты порядка — словами', () {
      expect(data.sortPresets.map((p) => p.label), <String>[
        'Растут сильнее всего',
        'Падают сильнее всего',
      ]);
    });

    List<String> order(ReportSortPreset p) => buildReportTable(
      data,
      ReportViewState(sortKey: p.key, ascending: p.ascending),
    ).rows.map((r) => r.id).toList();

    test('растут — по изменению начисленного, остатки в конце', () {
      final ids = order(data.sortPresets.first);
      expect(ids.take(5), <String>['hcv', 'cons', 'fib', 'uzi', 'bio']);
      expect(ids.skip(5).every((id) => id.startsWith('~')), isTrue);
    });

    test('падают — самое сильное падение первым', () {
      final ids = order(data.sortPresets.last);
      expect(ids.take(5), <String>['bio', 'uzi', 'fib', 'cons', 'hcv']);
      expect(ids.skip(5).every((id) => id.startsWith('~')), isTrue);
    });

    test('«новая» не ломает сортировку: процент не сортируется', () {
      expect(data.column(kChangeAccruedPct)!.sortable, isFalse);
      expect(data.column(kChangeAccruedDiff)!.sortable, isTrue);
    });
  });

  group('знак у изменения', () {
    test('деньги, штуки и проценты — с плюсом и минусом', () {
      final data = _services(_ctx());
      String cell(String id, String key) =>
          reportCellText(_row(data, id), data.column(key)!);
      expect(cell('fib', kChangeAccruedDiff), '+500');
      expect(cell('bio', kChangeAccruedDiff), '−700');
      expect(cell('fib', kChangeAccruedPct), '+33,3 %');
      expect(cell('bio', kChangeAccruedPct), '−100 %');
      expect(cell('fib', kChangeQtyDiff), '+1');
      expect(cell('bio', kChangeQtyDiff), '−1');
      expect(cell('uzi', kChangeQtyPct), '0 %');
    });

    test('без знака колонки формат прежний', () {
      const plain = ReportColumn('x', 'x', type: ReportValueType.percent);
      expect(formatReportValue(12.5, plain), '12,5 %');
      const n = ReportColumn('n', 'n', type: ReportValueType.number);
      expect(formatReportValue(3, n), '3');
    });
  });

  group('выгрузка', () {
    ReportExportMeta meta(ReportData d) => ReportExportMeta(
      title: kReportServices.fullTitle,
      clinic: 'Цадмир',
      period: '01.12.2026 – 10.12.2026',
      generatedAt: _today,
      generatedBy: 'Главбух',
      warnings: d.warnings,
      notes: d.notes,
    );

    List<String> cells(ReportData d) {
      final table = buildReportTable(d, const ReportViewState());
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, meta(d)));
      final sheet = book.tables[safeSheetName(kReportServices.fullTitle)]!;
      return <String>[
        for (final row in sheet.rows)
          for (final c in row)
            if (c?.value != null) c!.value.toString(),
      ];
    }

    test('Excel: колонки, «новая», пометки выбывшей и остатков', () {
      final c = cells(_services(_ctx()));
      for (final h in <String>[
        'Изм. начисленного, сом',
        'Изм. начисленного, %',
        'Изм. числа услуг',
        'Изм. числа услуг, %',
      ]) {
        expect(c, contains(h));
      }
      expect(c, contains('новая'));
      expect(c.any((x) => x.contains(kMarkGoneService)), isTrue);
      expect(c.any((x) => x.contains(kMarkResidualNoChange)), isTrue);
    });

    test('Excel: прошлый период не загрузился — «—» и предупреждение', () {
      final d = _services(_ctx(state: ReportPreviousState.failed));
      final c = cells(d);
      expect(c, contains('Изм. начисленного, сом'));
      // Четыре услуги × четыре колонки изменения — прочерками.
      expect(c.where((x) => x == '—').length, greaterThanOrEqualTo(4 * 4));
      expect(c.any((x) => x.startsWith('ВНИМАНИЕ: данные неполные')), isTrue);
    });

    test('PDF собирается с колонками изменения', () async {
      final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
      final font = pw.Font.ttf(ByteData.view(bytes.buffer));
      final d = _services(_ctx());
      final pdf = await buildReportPdf(
        table: buildReportTable(d, const ReportViewState()),
        meta: meta(d),
        brand: PdfBrand.fallback,
        font: font,
      );
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  });

  // ── PDF-R1: перенос заголовков таблицы PDF ───────────────────────────
  //
  // Пакет `pdf` пробует перенос по слогам только там, где слово началось:
  // остаток «численного» после «Доля на-» шире всей графы, и пакет рвал
  // его посреди без дефиса — «Доля на- / численно / го». Тест читает
  // слова, которые пакет НА САМОМ ДЕЛЕ положил в файл, и собирает из них
  // подпись обратно: строка, кончающаяся посреди слова, обязана кончаться
  // дефисом.
  group('PDF-R1: заголовки PDF — перенос посреди слова только с дефисом', () {
    final fontBytes = File('fonts/GolosText.ttf').readAsBytesSync();

    ReportExportMeta meta(ReportDefinition def, ReportData d) =>
        ReportExportMeta(
          title: def.fullTitle,
          clinic: 'Цадмир',
          period: '01.12.2026 – 10.12.2026',
          generatedAt: _today,
          generatedBy: 'Главбух',
          warnings: d.warnings,
          notes: d.notes,
          summary: d.summary,
        );

    for (final def in <ReportDefinition>[
      kReportServices,
      kReportServiceKpi,
      ...kFinanceReports.where(
        (d) => d != kReportServices && d != kReportServiceKpi,
      ),
    ]) {
      test('${def.number}. ${def.title}', () async {
        final ctx = _ctx();
        final d = buildReport(def, ctx);
        final table = buildReportTable(d, const ReportViewState());
        if (table.isEmpty) return;
        final pdf = await buildReportPdf(
          table: table,
          meta: meta(def, d),
          brand: PdfBrand.fallback,
          font: pw.Font.ttf(ByteData.view(fontBytes.buffer)),
        );
        final labels = <String>[
          for (final c in table.columns) c.label,
          if (_pdfHasMarks(table)) 'Пометки',
        ];
        final heads = _pdfHeaderLines(pdf, table, labels.length);
        for (var i = 0; i < labels.length; i++) {
          final lines = heads[i];
          expect(
            _joinPdfLines(lines),
            labels[i],
            reason: '${labels[i]}: ${lines.join(' / ')}',
          );
        }
      });
    }

    test('отчёт 10 со сравнением и пометками — 13 граф, «Доля '
        'начисленного» без обрыва', () async {
      final d = _services(_ctx());
      final table = buildReportTable(d, const ReportViewState());
      expect(_pdfHasMarks(table), isTrue);
      expect(table.columns.length + 1, 13);
      final pdf = await buildReportPdf(
        table: table,
        meta: meta(kReportServices, d),
        brand: PdfBrand.fallback,
        font: pw.Font.ttf(ByteData.view(fontBytes.buffer)),
      );
      final heads = _pdfHeaderLines(pdf, table, 13);
      final i = table.columns.indexWhere((c) => c.label == 'Доля начисленного');
      expect(i, greaterThan(0));
      final lines = heads[i];
      expect(_joinPdfLines(lines), 'Доля начисленного', reason: '$lines');
      for (final l in lines.take(lines.length - 1)) {
        expect(
          l.endsWith('-') ||
              'Доля начисленного'.split(' ').contains(l.split(' ').last),
          isTrue,
          reason: '$lines',
        );
      }
    });
  });

  group('график: отметка прошлого периода у каждой полосы', () {
    RankedSpec rank(ReportVisual v, String label) =>
        variantOf(v, 'services-rank', label).spec as RankedSpec;

    test('отметки — из ячеек таблицы, подпись с датами прошлого периода', () {
      final input = visualInputFor(kReportServices, _ctx());
      final v = servicesVisual(input)!;
      final sum = rank(v, 'Сумма');
      expect(sum.previousLabel, 'Прошлый период (21.11–30.11)');
      final byRow = <String, RankedEntry>{
        for (final e in sum.items) e.rowId!: e,
      };
      expect(byRow['fib']!.previous, 1500);
      expect(byRow['cons']!.previous, 500);
      expect(byRow['uzi']!.previous, 400);
      expect(byRow['hcv']!.previous, 0);
      expect(byRow['bio']!.value, 0);
      expect(byRow['bio']!.previous, 700);
      // Изменение — словами под полосой.
      expect(byRow['fib']!.note, contains('+33,3 % к прошлому'));
      expect(byRow['hcv']!.note, contains('новая'));
      final qty = rank(v, 'Кол-во');
      expect(
        <String, num?>{for (final e in qty.items) e.rowId!: e.previous}['fib'],
        1,
      );
      // Сумма графика — прежний «Итого», доли от той же базы.
      expectChartMatchesTotals(
        sum,
        input.table.totals,
        const <String, List<String>>{
          'accrued': <String>['accrued'],
        },
      );
    });

    test('выбывшая услуга — не «вид услуг» этого периода', () {
      final v = servicesVisual(visualInputFor(kReportServices, _ctx()))!;
      final tile = v.stats.firstWhere((s) => s.label == 'Услуг оказано');
      // Пять строк услуг, но биохимии в декабре не было: видов — четыре.
      expect(tile.sub, contains('вида услуг: 4'));
    });

    test('группы ABC и доли — как без сравнения', () {
      final on = servicesVisual(visualInputFor(kReportServices, _ctx()))!;
      final off = servicesVisual(
        visualInputFor(kReportServices, _ctx(state: ReportPreviousState.off)),
      )!;
      // Группы ABC те же; услуга прошлого периода — своим разделом в конце,
      // а не под «C» (её в группах нет).
      final onDividers = rank(on, 'Сумма').dividers;
      expect(onDividers.last.$2, kGoneServicesDivider);
      expect(rank(on, 'Сумма').items[onDividers.last.$1].label, 'Биохимия');
      expect(
        onDividers.take(onDividers.length - 1).toList(),
        rank(off, 'Сумма').dividers,
      );
      expect(rank(on, 'Сумма').sharesPartial, rank(off, 'Сумма').sharesPartial);
      expect(rank(off, 'Сумма').previousLabel, isNull);
      expect(rank(off, 'Сумма').items.every((e) => e.previous == null), isTrue);
    });

    test('неполные данные — отметок нет, сказано почему', () {
      final v = servicesVisual(
        visualInputFor(
          kReportServices,
          _ctx(
            previous: const LedgerCompleteness(
              truncated: <String>{kSecPayments},
            ),
          ),
        ),
      )!;
      final variant = variantOf(v, 'services-rank', 'Сумма');
      final spec = variant.spec as RankedSpec;
      expect(spec.previousLabel, isNull);
      expect(spec.items.every((e) => e.previous == null), isTrue);
      expect(
        variant.notes.any(
          (n) => n.text.contains('отметок прошлого периода нет'),
        ),
        isTrue,
      );
    });

    test('прошлый период не загрузился — пометка на графике', () {
      final v = servicesVisual(
        visualInputFor(
          kReportServices,
          _ctx(state: ReportPreviousState.failed),
        ),
      )!;
      final variant = variantOf(v, 'services-rank', 'Сумма');
      expect(
        variant.notes.any((n) => n.text.contains('не загрузился')),
        isTrue,
      );
    });
  });

  group('набор графиков', () {
    testWidgets('RankedBars рисует отметку и называет её', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: const Scaffold(
            body: SizedBox(
              width: 500,
              child: RankedBars(
                color: Colors.blue,
                items: <RankedItem>[
                  RankedItem(label: 'Фиброскан', value: 2000, previous: 1500),
                  // Падение до нуля: отметка дальше полосы — шкала по ней.
                  RankedItem(label: 'Биохимия', value: 0, previous: 2700),
                ],
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('ranked-previous-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('ranked-previous-1')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('отметка — прошлый период')),
        findsOneWidget,
      );
    });

    testWidgets('легенда: вертикальная черта прошлого периода', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: const Scaffold(
            body: ChartLegend(
              items: <ChartLegendItem>[
                ChartLegendItem(
                  'Прошлый период (21.11–30.11)',
                  Colors.grey,
                  kind: ChartLegendKind.tick,
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Прошлый период (21.11–30.11)'), findsOneWidget);
    });
  });

  group('экран отчёта', () {
    FinanceView view({required bool compare}) {
      final cur = _input(_range, _current, refunds: _currentRefunds);
      final prev = _input(_prevRange, _previous);
      final load = FinanceLoad(
        range: _range,
        today: _today,
        input: cur,
        clinics: <ClinicLoad>[
          ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: cur),
        ],
      );
      return FinanceView(
        // «Сейчас» — после конца периода: его прошлый — ровно 21–30.11,
        // как у загруженного [prev]. Иначе (07.12) прошлым были бы «те же
        // дни» 21–27.11, и расчёт 21–30.11 — чужой период: экран его
        // справедливо не принимает (см. «прошлый период ещё грузится»).
        period: PeriodSelection.custom(_range, now: DateTime(2026, 12, 25)),
        current: FinanceLedger.compute(cur),
        load: load,
        previous: AsyncValue<FinanceLedger?>.data(
          compare ? FinanceLedger.compute(prev) : null,
        ),
      );
    }

    Widget app(FinanceView v) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
      ],
      child: MaterialApp(
        theme: KozTheme.light(),
        home: Scaffold(
          body: ReportView(def: kReportServices, view: v, onBack: () {}),
        ),
      ),
    );

    testWidgets('широкий экран: колонки, порядок «Растут», легенда', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(view(compare: true)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Изм. начисленного, сом'), findsOneWidget);
      expect(find.textContaining('Прошлый период ('), findsWidgets);

      await tester.tap(find.text('Порядок: как в отчёте'));
      await tester.pumpAndSettle();
      expect(find.text('Растут сильнее всего'), findsOneWidget);
      expect(find.text('Падают сильнее всего'), findsOneWidget);
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<String>,
          'Падают сильнее всего',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Порядок: Падают сильнее всего'), findsOneWidget);
    });

    testWidgets('прошлый период пришёл позже — отчёт перестраивается: '
        'появляются изменения и услуга прошлого периода', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ready = view(compare: true);
      final loading = FinanceView(
        period: ready.period,
        current: ready.current,
        load: ready.load,
        previous: const AsyncValue<FinanceLedger?>.loading(),
      );
      await tester.pumpWidget(app(loading));
      await tester.pumpAndSettle();
      expect(find.text('Изм. начисленного, сом'), findsOneWidget);
      // Биохимию продавали только в ноябре: её строка строится, лишь когда
      // прошлый период готов.
      expect(find.text('Биохимия'), findsNothing);
      await tester.pumpWidget(app(ready));
      await tester.pumpAndSettle();
      // Без ключа «прошлый период» в памяти отчёта здесь осталась бы
      // таблица, построенная при загрузке: «—» и без строки биохимии.
      expect(find.text('Биохимия'), findsWidgets);
    });

    testWidgets('сравнение выключено — колонок изменения нет', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(view(compare: false)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Изм. начисленного, сом'), findsNothing);
    });

    testWidgets('телефон 360 px: карточка услуги несёт изменение', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(view(compare: true)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Карточки — под графиком, список ленивый: листаем, пока не дойдём
      // до карточки новой услуги.
      final card = find.textContaining('к прошлому +3 200');
      for (var i = 0; i < 20 && card.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(ReportCardsView), const Offset(0, -300));
        await tester.pump();
      }
      expect(find.textContaining('к прошлому +3 200'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  // ── Смена периода: провайдер держит расчёт СТАРОГО прошлого ────────────
  group('прошлый период ещё грузится, а в провайдере — старый', () {
    // Riverpod при пересчёте зависимого провайдера (ref.watch) отдаёт
    // AsyncLoading, в котором ЕЩЁ лежит прежнее значение — расчёт прошлого
    // периода ДРУГОГО выбора. Раньше reportContextOf брал его как готовый:
    // после смены декабря на ноябрь «По услугам» сравнивало ноябрь с
    // декабрём под подписью октября — в таблице, порядке «Падают», на
    // графике и в выгрузке, без единого предупреждения.
    final period = PeriodSelection.custom(_range, now: DateTime(2026, 12, 25));
    final cur = _input(_range, _current, refunds: _currentRefunds);
    final load = FinanceLoad(
      range: _range,
      today: _today,
      input: cur,
      clinics: <ClinicLoad>[
        ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: cur),
      ],
    );
    FinanceView viewWith(AsyncValue<FinanceLedger?> previous) => FinanceView(
      period: period,
      current: FinanceLedger.compute(cur),
      load: load,
      previous: previous,
    );
    // Расчёт другого периода — тот, что остался от прежнего выбора.
    final stale = FinanceLedger.compute(
      _input(
        DateRange(DateTime(2026, 11, 11), DateTime(2026, 11, 20)),
        _current,
      ),
    );

    test('старый расчёт — «загружается», а не «готов»', () {
      expect(period.previous, _prevRange);
      final v = viewWith(
        const AsyncLoading<FinanceLedger?>().copyWithPrevious(
          AsyncData<FinanceLedger?>(stale),
          isRefresh: false,
        ),
      );
      expect(v.previous.isLoading, isTrue);
      expect(v.previous.valueOrNull, same(stale));
      final ctx = reportContextOf(v);
      expect(ctx.previous.state, ReportPreviousState.loading);
      expect(ctx.previous.ctx, isNull);

      final d = _services(ctx);
      for (final r in d.rows.where((r) => !r.id.startsWith('~'))) {
        for (final k in _changeKeys) {
          expect(r[k], isNull, reason: '${r.id} $k');
        }
      }
      expect(
        d.warnings,
        contains(
          'Изменение к прошлому периоду — «—»: прошлый период ещё '
          'загружается.',
        ),
      );
      final kpi = buildReport(kReportServiceKpi, ctx);
      expect(
        kpi.warnings,
        contains('Изменение вклада — «—»: прошлый период ещё загружается.'),
      );
    });

    test('расчёт ТОГО прошлого периода — готов, и при обновлении тоже', () {
      final right = FinanceLedger.compute(_input(_prevRange, _previous));
      expect(
        reportContextOf(
          viewWith(AsyncData<FinanceLedger?>(right)),
        ).previous.state,
        ReportPreviousState.ready,
      );
      // «Обновить» того же периода: прежний расчёт — тот же период, его
      // можно показывать, пока идёт перечитывание.
      final refreshing = const AsyncLoading<FinanceLedger?>().copyWithPrevious(
        AsyncData<FinanceLedger?>(right),
      );
      final ctx = reportContextOf(viewWith(refreshing));
      expect(ctx.previous.state, ReportPreviousState.ready);
      expect(ctx.previous.ctx!.ledger, same(right));
    });

    test('цепочка провайдеров: после смены периода — «—», пока не '
        'загрузится новый прошлый', () async {
      final now = DateTime(2026, 12, 25, 15);
      DateRange r(int m1, int d1, int m2, int d2) =>
          DateRange(DateTime(2026, m1, d1), DateTime(2026, m2, d2));
      final pA = PeriodSelection.custom(r(12, 11, 12, 20), now: now);
      final pB = PeriodSelection.custom(r(11, 21, 11, 30), now: now);
      expect(pA.previous, r(12, 1, 12, 10));
      expect(pB.previous, r(11, 11, 11, 20));
      Payment pay(String id, int m, int d) => _pay(
        id,
        m,
        d,
        1000,
        items: <PaymentItem>[_item('uzi', 1000, name: 'УЗИ печени', doc: 'd1')],
      );
      // Декабрь 1–10 — пять УЗИ (старый «прошлый»), ноябрь 11–20 — четыре.
      final byFrom = <String, List<Payment>>{
        '2026-12-11': <Payment>[
          for (var i = 1; i <= 3; i++) pay('E$i', 12, 10 + i),
        ],
        '2026-12-01': <Payment>[for (var i = 1; i <= 5; i++) pay('D$i', 12, i)],
        '2026-11-21': <Payment>[
          for (var i = 1; i <= 4; i++) pay('N$i', 11, 20 + i),
        ],
        '2026-11-11': <Payment>[
          for (var i = 1; i <= 4; i++) pay('M$i', 11, 10 + i),
        ],
      };
      final loads = <String, Completer<FinanceLoad>>{};
      Completer<FinanceLoad> of(DateRange x) =>
          loads.putIfAbsent(x.fromIso, Completer<FinanceLoad>.new);
      void complete(DateRange x) {
        final input = LedgerInput(
          range: x,
          today: now,
          payments: byFrom[x.fromIso]!,
          staffNames: const <String, String>{'k1': 'Кассир'},
          clinicNames: const <String, String>{'c1': 'Цадмир'},
        );
        of(x).complete(
          FinanceLoad(
            range: x,
            today: now,
            input: input,
            clinics: <ClinicLoad>[
              ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: input),
            ],
          ),
        );
      }

      Future<void> drain() async {
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      final c = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
          financeClinicsProvider.overrideWith(
            (ref) async => const <FinanceSources>[
              FinanceSources(clinicId: 'c1', clinicName: 'Цадмир'),
            ],
          ),
          financeLoadProvider.overrideWith((ref, q) => of(q.range).future),
          kkmEnabledProvider.overrideWithValue(false),
        ],
      );
      addTearDown(c.dispose);
      c.read(financePeriodProvider.notifier).state = pA;
      final subs = <ProviderSubscription<Object?>>[
        c.listen(currentLedgerProvider, (_, _) {}),
        c.listen(previousLedgerProvider, (_, _) {}),
        c.listen(currentFinanceLoadProvider, (_, _) {}),
      ];
      addTearDown(() {
        for (final s in subs) {
          s.close();
        }
      });
      await drain();
      complete(pA.range);
      complete(pA.previous);
      await c.read(previousLedgerProvider.future);

      // Смена периода: этот загрузился, прошлый (11–20.11) — ещё нет.
      c.read(financePeriodProvider.notifier).state = pB;
      await drain();
      complete(pB.range);
      await c.read(currentLedgerProvider.future);
      await c.read(currentFinanceLoadProvider.future);
      await drain();
      FinanceView v() => FinanceView(
        period: c.read(financePeriodProvider),
        current: c.read(currentLedgerProvider).requireValue,
        load: c.read(currentFinanceLoadProvider).requireValue,
        previous: c.read(previousLedgerProvider),
        kkm: false,
      );
      // Провайдер держит старый расчёт (01–10.12) — экран его не берёт.
      expect(v().previous.valueOrNull?.range, pA.previous);
      final stale = reportContextOf(v());
      expect(stale.previous.state, ReportPreviousState.loading);
      expect(_row(_services(stale), 'uzi')[kChangeAccruedDiff], isNull);

      complete(pB.previous);
      await c.read(previousLedgerProvider.future);
      await drain();
      final fresh = reportContextOf(v());
      expect(fresh.previous.state, ReportPreviousState.ready);
      expect(fresh.previous.ctx!.ledger.range, pB.previous);
      // Ноябрь 21–30 — четыре УЗИ, 11–20 — тоже четыре: изменения нет.
      expect(_row(_services(fresh), 'uzi')[kChangeAccruedDiff], 0);
    });
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const AuthUser _accountant = AuthUser(
  id: 'u1',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>['finance.view', 'finance.export', 'payments.read'],
);

// ─────────────────────────────────────────────────────────────────────────────
// Чтение PDF: слова заголовка таблицы так, как их разложил пакет `pdf`
// ─────────────────────────────────────────────────────────────────────────────

/// Есть ли в выгрузке графа «Пометки» — тем же правилом, что
/// `report_export.dart` (`_hasMarks`).
bool _pdfHasMarks(ReportTable t) =>
    t.rows.any((r) => r.voided || r.marks.isNotEmpty) ||
    t.totals.partial.isNotEmpty ||
    t.totals.upper.isNotEmpty;

/// Строки подписи, собранные обратно: «на-» + «численного» → «начисленного»,
/// иначе — через пробел. Обрыв без дефиса даёт лишний пробел посреди слова.
String _joinPdfLines(List<String> lines) {
  final b = StringBuffer();
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    final last = i == lines.length - 1;
    if (!last && l.endsWith('-')) {
      b.write(l.substring(0, l.length - 1));
    } else {
      b.write(l);
      if (!last) b.write(' ');
    }
  }
  return b.toString();
}

/// Потоки PDF — распакованные (FlateDecode) или как есть.
List<String> _pdfStreams(Uint8List pdf) {
  final out = <String>[];
  final text = latin1.decode(pdf);
  final start = RegExp('stream\r?\n');
  var pos = 0;
  while (true) {
    final m = start.firstMatch(text.substring(pos));
    if (m == null) break;
    final from = pos + m.end;
    if (pos + m.start >= 3 &&
        text.substring(pos + m.start - 3, pos + m.start) == 'end') {
      pos = from;
      continue;
    }
    final to = text.indexOf('endstream', from);
    if (to < 0) break;
    final raw = pdf.sublist(from, to);
    try {
      out.add(latin1.decode(zlib.decode(raw), allowInvalid: true));
    } on Object {
      out.add(latin1.decode(raw, allowInvalid: true));
    }
    pos = to + 'endstream'.length;
  }
  return out;
}

/// Заголовок таблицы на первой странице: по графам [n] — строки сверху
/// вниз. Слова заголовка — бирюзовые (0x0B7468) и кеглем таблицы.
List<List<String>> _pdfHeaderLines(Uint8List pdf, ReportTable table, int n) {
  final streams = _pdfStreams(pdf);
  final cmap = <int, String>{};
  for (final s in streams.where((s) => s.contains('beginbfchar'))) {
    for (final m in RegExp(
      r'<([0-9A-Fa-f]{4})>\s*<([0-9A-Fa-f]{4,8})>',
    ).allMatches(s)) {
      cmap[int.parse(m.group(1)!, radix: 16)] = String.fromCharCode(
        int.parse(m.group(2)!, radix: 16),
      );
    }
  }
  final token = RegExp(
    r'\[<([0-9A-Fa-f]*)>\]\s*TJ|(-?\d*\.?\d+)|(/[^\s/\[\]<>()]+)|([A-Za-z*]+)',
  );
  List<double> mul(List<double> m, List<double> c) => <double>[
    m[0] * c[0] + m[1] * c[2],
    m[0] * c[1] + m[1] * c[3],
    m[2] * c[0] + m[3] * c[2],
    m[2] * c[1] + m[3] * c[3],
    m[4] * c[0] + m[5] * c[2] + c[4],
    m[4] * c[1] + m[5] * c[3] + c[5],
  ];
  bool teal(List<double> c) =>
      (c[0] - 0x0B / 255).abs() < 0.003 &&
      (c[1] - 0x74 / 255).abs() < 0.003 &&
      (c[2] - 0x68 / 255).abs() < 0.003;
  final sizes = <double>{6.5, 7.0, 7.8, 8.6};

  // Потоки содержимого страниц: в них текст «BT … Tf … Td [<…>]TJ ET».
  // Двоичный поток шрифта тоже может случайно содержать «TJ» — по нему
  // не идём.
  final content = RegExp(r'BT /\S+ [\d.]+ Tf ');
  for (final s in streams.where(content.hasMatch)) {
    final words = <(double, double, String)>[];
    var ctm = <double>[1, 0, 0, 1, 0, 0];
    final stack = <List<double>>[];
    var fill = <double>[0, 0, 0];
    var size = 0.0;
    var tx = 0.0, ty = 0.0;
    final nums = <double>[];
    for (final m in token.allMatches(s)) {
      if (m.group(1) != null) {
        final hex = m.group(1)!;
        final b = StringBuffer();
        for (var i = 0; i + 4 <= hex.length; i += 4) {
          b.write(cmap[int.parse(hex.substring(i, i + 4), radix: 16)] ?? '?');
        }
        if (teal(fill) && sizes.contains(size)) {
          words.add((
            ctm[0] * tx + ctm[2] * ty + ctm[4],
            ctm[1] * tx + ctm[3] * ty + ctm[5],
            b.toString(),
          ));
        }
        nums.clear();
      } else if (m.group(2) != null) {
        nums.add(double.parse(m.group(2)!));
      } else if (m.group(3) != null) {
        // Имя ресурса (шрифт) — операнд Tf.
      } else {
        switch (m.group(4)) {
          case 'q':
            stack.add(ctm);
          case 'Q' when stack.isNotEmpty:
            ctm = stack.removeLast();
          case 'cm' when nums.length >= 6:
            ctm = mul(nums.sublist(nums.length - 6), ctm);
          case 'rg' when nums.length >= 3:
            fill = nums.sublist(nums.length - 3);
          case 'BT':
            tx = 0;
            ty = 0;
          case 'Tf' when nums.isNotEmpty:
            size = nums.last;
          case 'Td' when nums.length >= 2:
            tx += nums[nums.length - 2];
            ty += nums[nums.length - 1];
        }
        nums.clear();
      }
    }
    if (words.isEmpty) continue;

    // Границы граф — как у `pw.Table` с FlexColumnWidth: доля ширины
    // страницы без полей 28 + 28.
    final flex = <double>[
      for (final c in table.columns) c.effectiveWidth,
      if (n > table.columns.length) 20,
    ];
    final landscape = n > 6;
    final page = landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;
    final total = flex.fold<double>(0, (a, b) => a + b);
    final edges = <double>[28];
    for (final f in flex) {
      edges.add(edges.last + f / total * (page.width - 56));
    }
    // Бирюзовым кеглем таблицы на странице написан только заголовок.
    final out = <List<String>>[for (var i = 0; i < n; i++) <String>[]];
    for (var i = 0; i < n; i++) {
      final mine = <(double, double, String)>[
        for (final w in words)
          if (w.$1 >= edges[i] - 0.01 && w.$1 < edges[i + 1]) w,
      ];
      final ys = <double>{
        for (final w in mine) (w.$2 * 10).round() / 10,
      }.toList()..sort((a, b) => b.compareTo(a));
      for (final y in ys) {
        final line = <(double, double, String)>[
          for (final w in mine)
            if (((w.$2 * 10).round() / 10) == y) w,
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        out[i].add(line.map((w) => w.$3).join(' '));
      }
    }
    return out;
  }
  fail('В PDF не нашлось заголовка таблицы');
}
