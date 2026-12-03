import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart'
    show
        ReportRowCard,
        kReportCardSummaries,
        reportCardMainColumn,
        reportCardMainText,
        reportCardTotalFigureTexts;
import 'package:cadmir/features/finance/presentation/reports/report_visual_view.dart'
    show waterfallLegend;
import 'package:cadmir/features/finance/presentation/reports/report_view.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart'
    show buildReport;
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_service_kpi.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_kpi.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

/// ТЗ «KPI по услугам», этап 2 — наглядная часть отчёта 15 «Прибыльность
/// услуг» в наборе графиков «Цадмир».
///
/// Что держат эти тесты:
///  * плитки: «Вклад всех услуг» с видимой подписью «не прибыль»,
///    «Маржинальность», «Лучшая услуга по вкладу», «Убыточных услуг»
///    (только точные), «Покрыто нормами»; граница и «не посчитано» — у
///    самого числа;
///  * «мост» периода: чистая выручка → − расходники → − процент врачам →
///    вклад; неизвестный шаг — «—», граница — «не менее» / «не более»;
///  * рейтинг по вкладу: убыточные — влево от нуля и не сворачиваются в
///    «Прочие», неточный вклад — штриховкой и «не более», «нет норм» —
///    под рейтингом, а не в нём; переключатель «Вклад / На услугу /
///    Маржинальность»;
///  * суммы графиков = «Итого» таблицы (`expectChartMatchesTotals`).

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

const Map<String, String> _docNames = <String, String>{
  'dA': 'Врач А',
  'dB': 'Врач Б',
  'dC': 'Врач В',
  'dS': 'Врач Оклад',
};

PaymentItem _item(String? svc, num price, {String? doc, String? name}) =>
    PaymentItem(
      service: name ?? 'Услуга $svc',
      price: price,
      serviceId: svc,
      performerId: doc,
      performerName: doc == null ? null : _docNames[doc],
    );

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

PaymentRefund _refund(String id, String paymentId, num amount, int day) =>
    PaymentRefund(
      id: id,
      clinicId: 'c1',
      paymentId: paymentId,
      amount: amount,
      amounts: MethodAmounts(cash: amount),
      reason: 'Возврат',
      refundDay: _iso(12, day),
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, day, 15),
    );

ServiceMaterial _norm(String svc, String product, num qty) => ServiceMaterial(
  id: '$svc-$product',
  serviceId: svc,
  productId: product,
  productName: product,
  qtyPerService: qty,
);

// ── Пример ТЗ §1: УЗИ печени (58 500 / 1 360 / 10 950 / 46 190) ─────────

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

String _sid(int i) => 's${i.toString().padLeft(2, '0')}';

/// Нормы: fib — полные; pcr — одна позиция без цены (p2); bio — ни у одной
/// позиции цены нет; cons — норм нет вовсе; s01…s14 и lossy — по p1.
final List<ServiceMaterial> _allNorms = <ServiceMaterial>[
  _norm('uzi', 'gel', 20),
  _norm('uzi', 'glv', 1),
  _norm('uzi', 'nap', 2),
  _norm('fib', 'p1', 1),
  _norm('pcr', 'p1', 1),
  _norm('pcr', 'p2', 3),
  _norm('bio', 'p2', 1),
  _norm('bio', 'p3', 2),
  _norm('nodoc', 'p1', 1),
  _norm('vac', 'p1', 1),
  _norm('sal', 'p1', 1),
  _norm('lossy', 'p1', 1),
  for (var i = 1; i <= 14; i++) _norm(_sid(i), 'p1', 1),
];

const Map<String, num> _allCosts = <String, num>{
  'gel': 0.80,
  'glv': 12,
  'nap': 3,
  'p1': 100,
};

ServiceKpiSources _sources({
  KpiSourceState norms = KpiSourceState.loaded,
  KpiSourceState prices = KpiSourceState.loaded,
  KpiSourceState rates = KpiSourceState.loaded,
}) => ServiceKpiSources(
  norms: norms,
  materials: _allNorms,
  prices: prices,
  unitCosts: _allCosts,
  rates: rates,
  staffRates: const <String, num?>{'dA': 20, 'dB': 15, 'dC': null, 'dS': 0},
  staffNames: _docNames,
  catalog: KpiSourceState.loaded,
  serviceNames: const <String, String>{
    'uzi': 'УЗИ печени',
    'fib': 'Фиброскан',
    'cons': 'Консультация гепатолога',
    'pcr': 'ПЦР ВГС',
    'bio': 'Биохимия',
    'nodoc': 'Эластометрия',
    'vac': 'Вакцинация',
    'sal': 'Осмотр',
    'lossy': 'Экспресс-тест',
  },
);

/// По услуге на каждую ситуацию ТЗ §2.
final List<Payment> _mixedPayments = <Payment>[
  _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
  _pay('F2', 3, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
  _pay('C1', 4, <PaymentItem>[_item('cons', 800, doc: 'dB')]),
  _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
  _pay('BI1', 6, <PaymentItem>[_item('bio', 700, doc: 'dB')]),
  _pay('N1', 7, <PaymentItem>[_item('nodoc', 1200)]),
  _pay('V1', 8, <PaymentItem>[_item('vac', 900, doc: 'dC')]),
  _pay('S1', 9, <PaymentItem>[_item('sal', 500, doc: 'dS')]),
  _pay('U1', 10, <PaymentItem>[_item(null, 300, name: 'Своя услуга')]),
];

/// Четырнадцать прибыльных услуг и одна убыточная: «Прочие» и убыточная
/// внизу рейтинга.
final List<Payment> _manyPayments = <Payment>[
  for (var i = 1; i <= 14; i++)
    _pay('M$i', 1 + i, <PaymentItem>[
      _item(_sid(i), 1000 + 100 * i, doc: 'dA', name: 'Услуга ${_sid(i)}'),
    ]),
  // 50 − 100 (расходники) − 10 (процент) = −60: точный убыток.
  _pay('L1', 20, <PaymentItem>[_item('lossy', 50, doc: 'dA')]),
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

ReportContext _ctxPayments(List<Payment> payments, {ServiceKpiSources? s}) =>
    _ctxOf(_input(_range, payments), sources: s ?? _sources());

/// Сравнение с ноябрём: fib был и тогда (под старым названием), «gone» —
/// только тогда.
ReportContext _diffCtx() {
  final p = _ctxOf(
    _input(_prevRange, <Payment>[
      _pay('QF', 10, <PaymentItem>[
        _item('fib', 1000, doc: 'dA', name: 'Фиброскан (старое)'),
      ], month: 11),
      _pay('QS', 11, <PaymentItem>[
        _item('gone', 500, doc: 'dS', name: 'Старая услуга'),
      ], month: 11),
    ]),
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
      state: ReportPreviousState.ready,
      ctx: p,
      label: 'прошлый месяц (ноябрь 2026)',
    ),
  );
}

ReportVisualInput _in(
  ReportContext ctx, {
  Map<String, String?> filters = const <String, String?>{},
  String query = '',
}) => visualInputFor(kReportServiceKpi, ctx, filters: filters, query: query);

ReportVisual _visual(ReportVisualInput input) =>
    reportVisualFor(kReportServiceKpi.id)!.build(input)!;

ReportFigureSpec _stat(ReportVisual v, String label) =>
    v.stats.firstWhere((f) => f.label == label);

ReportChartVariant _bridgeVariant(ReportVisual v) =>
    v.charts.firstWhere((c) => c.id == kKpiBridgeChartId).variants.single;

WaterfallSpec _bridgeOf(ReportVisual v) =>
    _bridgeVariant(v).spec as WaterfallSpec;

WaterfallStepSpec _step(WaterfallSpec s, String key) =>
    s.panels.single.$2.firstWhere((x) => x.key == key);

ReportChartVariant _rankVariant(ReportVisual v, String label) =>
    variantOf(v, kKpiRankChartId, label);

SignedRankSpec _rank(ReportVisual v, [String label = 'Вклад']) =>
    _rankVariant(v, label).spec as SignedRankSpec;

SignedRankEntry _entry(SignedRankSpec s, String label) =>
    s.items.firstWhere((e) => e.label == label);

/// Пробелы разрядов — обычными: NumberFormat('ru') ставит неразрывный.
String _n(String s) => s.replaceAll(' ', ' ').replaceAll(' ', ' ');

void main() {
  // ── Реестр и плитки ─────────────────────────────────────────────────────
  group('реестр и плитки', () {
    test('отчёт 15 — в реестре графиков; прошлый отчёт не строится', () {
      final e = reportVisualFor(kReportServiceKpi.id);
      expect(e, isNotNull);
      // Изменение вклада уже в колонке таблицы (контекст прошлого
      // периода) — второй прогон отчёта был бы лишней работой.
      expect(e!.usesPrevious, isFalse);
      expect(kKpiVisuals.keys, contains(kReportServiceKpi.id));
    });

    test(
      'пример ТЗ: главная цифра 46 190, «не прибыль» — видимой подписью',
      () {
        final input = _in(_uziCtx());
        final v = _visual(input);
        final hero = v.hero!;
        expect(hero.label, kKpiFigureTotal);
        expect(hero.value, 46190);
        expect(hero.atMost, isFalse);
        expect(hero.partial, isFalse);
        // Подпись — на плитке, а не в подсказке: подсказки на телефоне нет.
        expect(hero.sub, contains(kKpiNotProfitSub));
        expect(kKpiNotProfitSub, 'не прибыль: аренда и оклады не входят');
        expect(
          <String>[for (final f in v.stats) f.label],
          <String>[
            kKpiFigureMargin,
            kKpiTileBest,
            kKpiFigureLosses,
            kKpiFigureCoverage,
          ],
        );
        expect(_stat(v, kKpiFigureMargin).value, 79);
        expect(_stat(v, kKpiFigureMargin).type, ReportValueType.percent);
        final best = _stat(v, kKpiTileBest);
        expect(best.value, 46190);
        expect(best.sub, 'УЗИ печени');
        expect(_stat(v, kKpiFigureLosses).value, 0);
        expect(_stat(v, kKpiFigureLosses).type, ReportValueType.number);
        expect(_stat(v, kKpiFigureCoverage).value, 100);
        expect(_stat(v, kKpiFigureCoverage).sub, contains('выручки'));
        // Цифры сводки отчёта уже стоят плитками — чипами «вся клиника» их
        // не повторять.
        expect(
          v.usedSummary,
          containsAll(<String>[for (final f in input.data.summary) f.label]),
        );
      },
    );

    test('главная цифра = «Итого» таблицы = цифра сводки и выгрузки', () {
      final input = _in(_mixedCtx());
      final v = _visual(input);
      final summary = input.data.summary.firstWhere(
        (f) => f.label == kKpiFigureTotal,
      );
      expect(v.hero!.value, input.table.totals[kKpiColContribution]);
      expect(v.hero!.value, summary.value);
      final upperInput = _in(
        _ctxPayments(<Payment>[
          _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
          _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
        ]),
      );
      final upper = _visual(upperInput).hero!;
      expect(upper.value, 2300);
      expect(upper.value, upperInput.table.totals[kKpiColContribution]);
    });

    test('точные и «не более» — главная цифра «не более» у самого числа', () {
      final v = _visual(
        _in(
          _ctxPayments(<Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
            _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
          ]),
        ),
      );
      expect(v.hero!.value, 2300);
      expect(v.hero!.atMost, isTrue);
      expect(v.hero!.partial, isFalse);
      // Маржинальность от границы не считается — «не посчитано», и почему.
      final m = _stat(v, kKpiFigureMargin);
      expect(m.value, isNull);
      expect(m.sub, contains('неточн'));
    });

    test('вклад «—» — главная «не посчитано», почему — подписью', () {
      final v = _visual(_in(_mixedCtx()));
      expect(v.hero!.value, isNull);
      expect(v.hero!.sub, contains(kKpiNotProfitSub));
      // У двух услуг вклад не посчитан (нет норм, нет цен).
      expect(v.hero!.sub, contains('не посчитан у 2'));
    });

    test('лучшая услуга — среди точных; неточная могла бы обогнать', () {
      final v = _visual(_in(_mixedCtx()));
      final best = _stat(v, kKpiTileBest);
      // Фиброскан: 2 000 − 200 − 400 = 1 400. ПЦР «не более 1 600» мог бы
      // оказаться больше — это сказано.
      expect(best.value, 1400);
      expect(best.sub, 'Фиброскан');
      // Оговорка — своей строкой, а не хвостом названия.
      expect(best.scope, contains('среди точно посчитанных'));
    });

    test('лучшей нет, если точного вклада нет ни у одной услуги', () {
      final v = _visual(
        _in(
          _ctxPayments(<Payment>[
            _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
          ]),
        ),
      );
      final best = _stat(v, kKpiTileBest);
      expect(best.value, isNull);
      expect(best.sub, contains('точно'));
    });

    test('убыточных — только точные, с названием услуги', () {
      final v = _visual(
        _in(
          _ctxPayments(<Payment>[
            ..._uziPayments,
            _pay('L1', 20, <PaymentItem>[_item('fib', 50, doc: 'dA')]),
          ]),
        ),
      );
      final losses = _stat(v, kKpiFigureLosses);
      expect(losses.value, 1);
      expect(losses.partial, isFalse);
      expect(losses.sub, contains('Фиброскан'));
    });

    test('неточные могли бы оказаться убыточными — «не менее» и почему', () {
      final losses = _stat(_visual(_in(_mixedCtx())), kKpiFigureLosses);
      expect(losses.value, 0);
      expect(losses.partial, isTrue);
      expect(losses.sub, contains('неточн'));
    });

    test('модуль норм выключен — «Покрыто нормами» не посчитано и почему', () {
      final v = _visual(
        _in(
          _uziCtx(
            sources: _sources(
              norms: KpiSourceState.moduleOff,
              prices: KpiSourceState.moduleOff,
            ),
          ),
        ),
      );
      final c = _stat(v, kKpiFigureCoverage);
      expect(c.value, isNull);
      expect(c.sub, contains('модуль'));
    });

    test('поиск — главная по найденным; сводные плитки — без поиска', () {
      final v = _visual(_in(_mixedCtx(), query: 'Фиброскан'));
      expect(v.hero!.value, 1400);
      expect(v.hero!.sub, contains('по найденным строкам'));
      expect(v.hero!.sub, contains(kKpiNotProfitSub));
      expect(_stat(v, kKpiFigureCoverage).scope, contains('без учёта поиска'));
    });
  });

  // ── «Мост» вклада ──────────────────────────────────────────────────────
  group('мост: чистая выручка → расходники → процент → вклад', () {
    test('пример ТЗ: 58 500 − 1 360 − 10 950 = 46 190; суммы = «Итого»', () {
      final input = _in(_uziCtx());
      final v = _visual(input);
      final spec = _bridgeOf(v);
      expect(
        <String>[for (final s in spec.panels.single.$2) s.key],
        <String>['net', 'materials', 'percent', 'contribution'],
      );
      expect(_step(spec, 'net').value, 58500);
      expect(_step(spec, 'net').kind, ReportWaterfallKind.inflow);
      expect(_step(spec, 'materials').value, 1360);
      expect(_step(spec, 'materials').kind, ReportWaterfallKind.outflow);
      expect(_step(spec, 'percent').value, 10950);
      expect(_step(spec, 'contribution').value, 46190);
      expect(_step(spec, 'contribution').kind, ReportWaterfallKind.saldo);
      for (final s in spec.panels.single.$2) {
        expect(s.bound, isNull, reason: s.key);
      }
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColMaterials: <String>['materials'],
        kKpiColPercent: <String>['percent'],
        kKpiColContribution: <String>['contribution'],
      });
      expect(spec.sumOf('net').value, input.table.totals[kKpiColNet]);
    });

    test('остаток «Не разложено» — в «Итого» таблицы, не в мосте; сказано', () {
      final input = _in(_mixedCtx());
      final v = _visual(input);
      final spec = _bridgeOf(v);
      // 8 400 в «Итого» таблицы, из них 300 — «Своя услуга» без прайса.
      expect(input.table.totals[kKpiColNet], 8400);
      expect(_step(spec, 'net').value, 8100);
      expect(
        _bridgeVariant(v).notes.map((n) => n.text).join(' '),
        contains('Не разложено по прайсу'),
      );
    });

    test('расходники «не менее», вклад «—»; суммы = «Итого»', () {
      final input = _in(_mixedCtx());
      final spec = _bridgeOf(_visual(input));
      expect(_step(spec, 'materials').value, 600);
      expect(_step(spec, 'materials').bound, ReportBoundKind.atLeast);
      expect(_step(spec, 'contribution').value, isNull);
      expect(spec.sumOf('materials').partial, isTrue);
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColMaterials: <String>['materials'],
        kKpiColPercent: <String>['percent'],
        kKpiColContribution: <String>['contribution'],
      });
    });

    test(
      'итог «не более» — шаг вклада «не более», сумма — верхняя граница',
      () {
        final input = _in(
          _ctxPayments(<Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
            _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
          ]),
        );
        final spec = _bridgeOf(_visual(input));
        expect(_step(spec, 'contribution').value, 2300);
        expect(_step(spec, 'contribution').bound, ReportBoundKind.atMost);
        expect(spec.sumOf('contribution').upperBound, isTrue);
        expectChartMatchesTotals(
          spec,
          input.table.totals,
          <String, List<String>>{
            kKpiColContribution: <String>['contribution'],
            kKpiColMaterials: <String>['materials'],
          },
        );
      },
    );

    test('одна ставка врача — словами на карточке моста', () {
      final v = _visual(_in(_uziCtx()));
      expect(
        _bridgeVariant(v).notes.map((n) => n.text),
        contains(kKpiNoteOneRate),
      );
    });

    test('ставки скрыты правами — процент и вклад «—», почему — сказано', () {
      final v = _visual(
        _in(_uziCtx(sources: _sources(rates: KpiSourceState.denied))),
      );
      final spec = _bridgeOf(v);
      expect(_step(spec, 'net').value, 58500);
      expect(_step(spec, 'materials').value, 1360);
      expect(_step(spec, 'percent').value, isNull);
      expect(_step(spec, 'contribution').value, isNull);
      expect(
        _bridgeVariant(v).notes.map((n) => n.text).join(' '),
        contains('скрыт правами'),
      );
    });

    test('модуль норм выключен — расходники «—», процент виден', () {
      final v = _visual(
        _in(
          _uziCtx(
            sources: _sources(
              norms: KpiSourceState.moduleOff,
              prices: KpiSourceState.moduleOff,
            ),
          ),
        ),
      );
      final spec = _bridgeOf(v);
      expect(_step(spec, 'materials').value, isNull);
      expect(_step(spec, 'percent').value, 10950);
      expect(_step(spec, 'contribution').value, isNull);
      expect(
        _bridgeVariant(v).notes.map((n) => n.text).join(' '),
        contains('модуль'),
      );
    });

    test('платежи усечены — вместо моста слова, а не нули', () {
      final v = _visual(
        _in(
          _mixedCtx(
            completeness: const LedgerCompleteness(
              truncated: <String>{kSecPayments},
            ),
          ),
        ),
      );
      final p = _bridgeVariant(v).problem;
      expect(p, isNotNull);
      expect(p!.kind, ReportProblemKind.partial);
      expect('${p.title} ${p.message}', contains('прочитаны не все'));
    });

    test('платежи не загрузились — сбой с «Повторить»', () {
      final v = _visual(
        _in(
          _mixedCtx(
            completeness: const LedgerCompleteness(
              failed: <String>{kSecPayments},
            ),
          ),
        ),
      );
      expect(_bridgeVariant(v).problem!.kind, ReportProblemKind.failed);
      expect(_rankVariant(v, 'Вклад').problem!.kind, ReportProblemKind.failed);
    });
  });

  // ── Рейтинг по вкладу ──────────────────────────────────────────────────
  group('рейтинг по вкладу', () {
    test('варианты «Вклад / На услугу / Маржинальность»', () {
      final v = _visual(_in(_uziCtx()));
      final chart = v.charts.firstWhere((c) => c.id == kKpiRankChartId);
      expect(
        <String>[for (final x in chart.variants) x.label],
        <String>['Вклад', 'На услугу', 'Маржинальность'],
      );
      expect(_rank(v, 'На услугу').items.single.value, 1155);
      expect(_rank(v, 'Маржинальность').items.single.value, 79);
      expect(_rank(v, 'Маржинальность').valueType, ReportValueType.percent);
    });

    test('пример ТЗ: одна полоса; сумма = «Итого»', () {
      final input = _in(_uziCtx());
      final spec = _rank(_visual(input));
      expect(spec.items, hasLength(1));
      expect(spec.items.single.label, 'УЗИ печени');
      expect(spec.items.single.value, 46190);
      expect(spec.items.single.bound, isNull);
      expect(spec.items.single.rowId, 'uzi');
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColContribution: <String>[kKpiColContribution],
      });
    });

    test('первые 10, «Прочие (4)»; убыточная — влево и не свёрнута', () {
      final input = _in(_ctxPayments(_manyPayments));
      final spec = _rank(_visual(input));
      expect(spec.items, hasLength(12));
      // s14 … s05 — по убыванию: вклад 0,8 × цена − 100.
      expect(spec.items.first.label, 'Услуга s14');
      expect(spec.items.first.value, 0.8 * 2400 - 100);
      final others = spec.items[10];
      expect(others.others, 4);
      expect(others.label, 'Прочие (4)');
      // s01 … s04: 780 + 860 + 940 + 1 020.
      expect(others.value, 3600);
      final loss = spec.items.last;
      expect(loss.label, 'Экспресс-тест');
      expect(loss.value, -60);
      expect(loss.note, contains('убыточная'));
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColContribution: <String>[kKpiColContribution],
      });
    });

    test('на услугу и маржинальность не складываются — «Прочих» нет', () {
      final input = _in(_ctxPayments(_manyPayments));
      final v = _visual(input);
      for (final label in <String>['На услугу', 'Маржинальность']) {
        final spec = _rank(v, label);
        expect(spec.summable, isFalse, reason: label);
        expect(spec.items.where((e) => e.others != null), isEmpty);
        // Хвост — словами, а не выдуманной суммой.
        expect(
          spec.aside.any((a) => a.label.contains('Ещё 4')),
          isTrue,
          reason: label,
        );
      }
      // Убыточная — и здесь внизу, влево от нуля.
      expect(_rank(v, 'На услугу').items.last.value, -60);
    });

    test('неточный вклад — граница «не более» и почему', () {
      final v = _visual(_in(_mixedCtx()));
      final spec = _rank(v);
      final pcr = _entry(spec, 'ПЦР ВГС');
      expect(pcr.value, 1600);
      expect(pcr.bound, ReportBoundKind.atMost);
      expect(_n(pcr.note!), contains('расходники не менее 100'));
      final nodoc = _entry(spec, 'Эластометрия');
      expect(nodoc.bound, ReportBoundKind.atMost);
      // Почему — словами пометки; «процент врачам не менее 0» (ноль ни
      // одной известной строки) больше не печатается.
      expect(_n(nodoc.note!), contains('у 1 строки не указан врач'));
      expect(_n(nodoc.note!), isNot(contains('не менее 0')));
      final sal = _entry(spec, 'Осмотр');
      expect(sal.bound, isNull);
      expect(sal.note, contains('оклад'));
      // Порядок — по числу, граница стоит рядом со своим числом.
      expect(
        <String>[for (final e in spec.items) e.label],
        <String>[
          'ПЦР ВГС',
          'Фиброскан',
          'Эластометрия',
          'Вакцинация',
          'Осмотр',
        ],
      );
    });

    test('«нет норм» и «нет цен» — под рейтингом, а не в нём; суммы', () {
      final input = _in(_mixedCtx());
      final v = _visual(input);
      final spec = _rank(v);
      expect(
        spec.items.any((e) => e.label == 'Консультация гепатолога'),
        isFalse,
      );
      final cons = spec.aside.firstWhere(
        (a) => a.label == 'Консультация гепатолога',
      );
      expect(cons.valueText, kKpiWordNoNorms);
      expect(cons.inSum, isTrue);
      expect(cons.value, isNull);
      expect(_n(cons.note!), contains('800'));
      final bio = spec.aside.firstWhere((a) => a.label == 'Биохимия');
      expect(bio.valueText, kKpiWordNoPrices);
      // Остаток — без вклада, в сумму вклада не входит.
      // «Своя услуга» без прайса — строкой «Не разложено по прайсу».
      final own = spec.aside.firstWhere(
        (a) => a.label == 'Не разложено по прайсу',
      );
      expect(own.inSum, isFalse);
      // Сумма остатка — выручка, а не вклад: так и подписано.
      expect(_n(own.valueText), 'выручка 300');
      // «Итого» вклада — «—»: у графика нет известной суммы.
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColContribution: <String>[kKpiColContribution],
      });
      expect(
        _rankVariant(v, 'Вклад').notes.map((n) => n.text).join(),
        contains('под рейтингом'),
      );
    });

    test('маржинальность — только точный вклад; неточные — под рейтингом', () {
      final spec = _rank(_visual(_in(_mixedCtx())), 'Маржинальность');
      expect(
        <String>[for (final e in spec.items) e.label],
        <String>['Осмотр', 'Фиброскан'],
      );
      expect(_entry(spec, 'Осмотр').value, 80);
      final pcr = spec.aside.firstWhere((a) => a.label == 'ПЦР ВГС');
      expect(pcr.valueText, contains('неточ'));
    });

    test('ставки скрыты правами — вместо рейтинга слова, почему', () {
      final v = _visual(
        _in(_uziCtx(sources: _sources(rates: KpiSourceState.denied))),
      );
      final p = _rankVariant(v, 'Вклад').problem;
      expect(p, isNotNull);
      expect(p!.kind, ReportProblemKind.partial);
      expect(p.message, contains('скрыт правами'));
    });

    test('норм нет ни у одной услуги — слова, а не пустой график', () {
      final v = _visual(
        _in(
          _ctxPayments(<Payment>[
            _pay('C1', 4, <PaymentItem>[_item('cons', 800, doc: 'dB')]),
          ]),
        ),
      );
      final p = _rankVariant(v, 'Вклад').problem;
      expect(p, isNotNull);
      expect('${p!.title} ${p.message}', contains('нет норм'));
    });

    test('сравнение включено — изменение к прошлому в заметке строки', () {
      final spec = _rank(_visual(_in(_diffCtx())));
      expect(_n(_entry(spec, 'Фиброскан').note!), contains('к прошлому +700'));
      // Услуга, которой в этом периоде не было, — под рейтингом.
      final gone = spec.aside.firstWhere((a) => a.label == 'Старая услуга');
      expect(gone.note, contains('не оказывалась'));
      expect(gone.inSum, isTrue);
      expect(gone.value, 0);
    });

    test('строки рейтинга — строки таблицы: id для расшифровки', () {
      final input = _in(_mixedCtx());
      final spec = _rank(_visual(input));
      final ids = <String>{for (final r in input.table.rows) r.id};
      for (final e in spec.items) {
        if (e.others == null) expect(ids, contains(e.rowId), reason: e.label);
      }
    });
  });

  // ── Набор графиков: граница у числа ────────────────────────────────────
  group('набор графиков: «не более» у числа', () {
    test('текст цифры: «не более …», «не менее …», «не посчитано»', () {
      expect(_n(figureText(46190, atMost: true)), 'не более 46 190');
      expect(_n(figureText(1360, partial: true)), 'не менее 1 360');
      expect(figureText(null, atMost: true), 'не посчитано');
    });

    test('шаг моста: граница — словом, расход без минуса', () {
      String t(WaterfallStep s) => _n(waterfallValueText(s, chartMoney));
      expect(
        t(
          const WaterfallStep(
            'Расходники',
            1360,
            WaterfallKind.outflow,
            bound: ChartBound.atLeast,
          ),
        ),
        'не менее 1 360',
      );
      expect(
        t(const WaterfallStep('Вклад', 46190, WaterfallKind.saldo)),
        '+46 190',
      );
      expect(
        t(
          const WaterfallStep(
            'Вклад',
            46190,
            WaterfallKind.saldo,
            bound: ChartBound.atMost,
          ),
        ),
        'не более 46 190',
      );
      expect(
        t(
          const WaterfallStep(
            'Вклад',
            -500,
            WaterfallKind.saldo,
            bound: ChartBound.atMost,
          ),
        ),
        'не более −500',
      );
      expect(
        t(const WaterfallStep('Расходники', null, WaterfallKind.outflow)),
        '—',
      );
    });

    Widget host(Widget child, {bool dark = false, double width = 600}) =>
        MaterialApp(
          theme: dark ? KozTheme.dark() : KozTheme.light(),
          home: Scaffold(
            body: Center(
              child: SizedBox(width: width, child: child),
            ),
          ),
        );

    testWidgets('плитка и главная цифра печатают «не более»', (tester) async {
      await tester.pumpWidget(
        host(
          const Column(
            children: [
              HeroFigureTile(label: 'Вклад', value: 46190, atMost: true),
              StatTile(label: 'Вклад', value: 2300, atMost: true),
              FigureChip(label: 'Вклад', value: 2300, atMost: true),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('не более'), findsNWidgets(3));
    });

    testWidgets('мост: граница словом, после «—» известное число видно', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          const WaterfallRows(
            showAfterUnknown: true,
            steps: <WaterfallStep>[
              WaterfallStep('Чистая выручка', 58500, WaterfallKind.inflow),
              WaterfallStep('Расходники', null, WaterfallKind.outflow),
              WaterfallStep('Процент врачам', 10950, WaterfallKind.outflow),
              WaterfallStep('Вклад', null, WaterfallKind.saldo),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // Процент известен — его число видно и после неизвестного шага.
      expect(find.textContaining(RegExp(r'−10\s950')), findsOneWidget);
      expect(find.text('—'), findsNWidgets(2));

      await tester.pumpWidget(
        host(
          // Телефон: слово границы — над числом.
          const WaterfallRows(
            stackBound: true,
            steps: <WaterfallStep>[
              WaterfallStep('Чистая выручка', 2000, WaterfallKind.inflow),
              WaterfallStep(
                'Расходники',
                100,
                WaterfallKind.outflow,
                bound: ChartBound.atLeast,
              ),
              WaterfallStep(
                'Вклад',
                1600,
                WaterfallKind.saldo,
                bound: ChartBound.atMost,
              ),
            ],
          ),
          width: 300,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('не менее'), findsOneWidget);
      expect(find.text('не более'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^1\s600$')), findsOneWidget);
      // Мост внутри IntrinsicHeight (старые «Отчёты»): без LayoutBuilder —
      // высота считается заранее, экран не падает.
      await tester.pumpWidget(
        host(
          const IntrinsicHeight(
            child: WaterfallRows(
              steps: <WaterfallStep>[
                WaterfallStep('Чистая выручка', 2000, WaterfallKind.inflow),
                WaterfallStep(
                  'Вклад',
                  1600,
                  WaterfallKind.saldo,
                  bound: ChartBound.atMost,
                ),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining(RegExp(r'не более\s1\s600')), findsOneWidget);
    });

    testWidgets('расходящиеся полосы: граница, ноль словом, строки под ними', (
      tester,
    ) async {
      for (final width in <double>[320, 900]) {
        await tester.pumpWidget(
          host(
            const DivergingBars(
              rows: <DivergingRow>[
                DivergingRow(
                  label: 'ПЦР ВГС',
                  right: <num?>[16000],
                  bound: ChartBound.atMost,
                  note: 'расходники не менее 100',
                ),
                DivergingRow(label: 'Ноль', right: <num?>[0], rightLabel: '0'),
                DivergingRow(label: 'Экспресс-тест', left: <num?>[60]),
              ],
              right: <DivergingSeries>[DivergingSeries('Вклад', Colors.teal)],
              left: <DivergingSeries>[DivergingSeries('Убыток', Colors.brown)],
              residual: <RankedResidual>[
                RankedResidual(
                  'Консультация гепатолога',
                  'нет норм',
                  note: 'чистая выручка 800 сом',
                ),
              ],
            ),
            width: width,
          ),
        );
        expect(tester.takeException(), isNull, reason: '$width');
        // Граница печатается полным числом и на телефоне: «не более 16
        // тыс» округлило бы границу вниз — это была бы неправда.
        expect(
          find.textContaining(RegExp(r'не более\s16\s000')),
          findsOneWidget,
          reason: '$width',
        );
        expect(find.text('0'), findsWidgets);
        expect(find.textContaining('расходники не менее 100'), findsOneWidget);
        expect(find.textContaining('нет норм'), findsOneWidget);
      }
      final legend = DivergingBars.legendItems(
        rows: const <DivergingRow>[
          DivergingRow(
            label: 'ПЦР',
            right: <num?>[1600],
            bound: ChartBound.atMost,
          ),
        ],
        right: const <DivergingSeries>[DivergingSeries('Вклад', Colors.teal)],
        boundLabel: 'Не более — затраты учтены не все',
      );
      final bound = legend.firstWhere((i) => i.kind == ChartLegendKind.bound);
      expect(bound.label, 'Не более — затраты учтены не все');
      expect(bound.color, Colors.teal);
    });
  });

  // ── Экран ──────────────────────────────────────────────────────────────
  group('экран отчёта 15', () {
    FinanceView view(List<Payment> payments) {
      final input = _input(_range, payments);
      final load = FinanceLoad(
        range: _range,
        today: _today,
        input: input,
        clinics: <ClinicLoad>[
          ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: input),
        ],
      );
      return FinanceView(
        period: PeriodSelection.custom(_range, now: _today),
        current: FinanceLedger.compute(input),
        load: load,
        previous: const AsyncValue<FinanceLedger?>.data(null),
      );
    }

    Widget app(FinanceView v, ServiceKpiSources s, {bool dark = false}) =>
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_user)),
            serviceKpiSourcesProvider.overrideWith((ref, q) async => s),
          ],
          child: MaterialApp(
            theme: dark ? KozTheme.dark() : KozTheme.light(),
            home: Scaffold(
              body: ReportView(def: kReportServiceKpi, view: v, onBack: () {}),
            ),
          ),
        );

    for (final size in const <Size>[
      Size(1440, 1100),
      Size(1280, 1000),
      Size(390, 844),
      Size(360, 780),
    ]) {
      for (final dark in <bool>[false, true]) {
        testWidgets('${size.width.toInt()} px, ${dark ? 'тёмная' : 'светлая'}'
            ': плитки, мост, рейтинг — без наездов', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            app(
              view(<Payment>[..._mixedPayments, ..._manyPayments]),
              _sources(),
              dark: dark,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.textContaining(kKpiFigureTotal), findsWidgets);
          expect(find.textContaining(kKpiNotProfitSub), findsWidgets);
          expect(find.text(kKpiBridgeTitle), findsOneWidget);
          expect(find.text(kKpiRankTitle), findsOneWidget);
          expect(find.text(kKpiNoteOneRate), findsWidgets);
          // Убыточная — числом со знаком минус у полосы слева.
          expect(find.textContaining('−60'), findsWidgets);
          expect(find.textContaining('нет норм'), findsWidgets);
        });
      }
    }
  });

  // ── Находки ревью: мост, карточки и закреплённый итог телефона ─────────
  group('ревью: мост и телефон', () {
    FinanceView viewOf(LedgerInput input) {
      final load = FinanceLoad(
        range: input.range,
        today: _today,
        input: input,
        clinics: <ClinicLoad>[
          ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: input),
        ],
      );
      return FinanceView(
        period: PeriodSelection.custom(input.range, now: _today),
        current: FinanceLedger.compute(input),
        load: load,
        previous: const AsyncValue<FinanceLedger?>.data(null),
      );
    }

    Widget app(FinanceView v) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_user)),
        serviceKpiSourcesProvider.overrideWith((ref, q) async => _sources()),
      ],
      child: MaterialApp(
        theme: KozTheme.light(),
        home: Scaffold(
          body: ReportView(def: kReportServiceKpi, view: v, onBack: () {}),
        ),
      ),
    );

    test(
      'ни одной услуги прайса — ноль вклада объяснён, моста из нулей нет',
      () {
        final input = _in(
          _ctxPayments(<Payment>[
            _pay('U1', 10, <PaymentItem>[
              _item(null, 1200, name: 'Своя услуга'),
            ]),
          ]),
        );
        final v = _visual(input);
        expect(v.hero!.sub, contains('услуг прайса в периоде не оказано'));
        final bridge = _bridgeVariant(v);
        expect(bridge.problem, isNotNull);
        expect(bridge.problem!.title, contains('Услуг прайса в периоде не'));
        // Пояснение об остатках — только под нарисованным мостом.
        expect(
          bridge.notes.where((n) => n.text.contains('В мост не входят')),
          isEmpty,
        );
      },
    );

    test('остатки под мостом — суммой в скобках, неизвестная — словами', () {
      final v = _visual(_in(_mixedCtx()));
      final note = _bridgeVariant(
        v,
      ).notes.firstWhere((n) => n.text.contains('В мост не входят'));
      expect(_n(note.text), contains('«Не разложено по прайсу» (300 сом)'));
    });

    test('шаг-расход с минусом — «+200», а не «−−200»', () {
      // Процент врачам за период уходит в минус, когда возвраты прошлых
      // чеков вернули больше процента, чем начислено: шаг «ушло» с
      // отрицательной величиной — это приход.
      expect(
        _n(
          waterfallValueText(
            const WaterfallStep('Процент врачам', -200, WaterfallKind.outflow),
            chartMoney,
          ),
        ),
        '+200',
      );
      expect(
        _n(
          waterfallValueText(
            const WaterfallStep('Расходники', 1360, WaterfallKind.outflow),
            chartMoney,
          ),
        ),
        '−1 360',
      );
    });

    test('только возврат прошлой продажи — не полосой «Убыток», а под '
        'рейтингом; сумма = «Итого»', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('fib', 1000, doc: 'dA')],
        month: 11,
        refunded: 1000,
      );
      final input = _in(
        _ctxOf(
          LedgerInput(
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
          ),
          sources: _sources(),
        ),
      );
      final spec = _rank(_visual(input));
      expect(spec.items.any((e) => e.label == 'Фиброскан'), isFalse);
      final fib = spec.aside.firstWhere((a) => a.label == 'Фиброскан');
      expect(fib.note, contains('только возврат прошлой продажи'));
      expect(fib.value, -800);
      expect(fib.inSum, isTrue);
      expectChartMatchesTotals(spec, input.table.totals, <String, List<String>>{
        kKpiColContribution: <String>[kKpiColContribution],
      });
    });

    testWidgets('в периоде только возврат прошлого чека — в мосте нет '
        '«−−»', (tester) async {
      tester.view.physicalSize = const Size(1440, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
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
        payments: const <Payment>[],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1000, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      await tester.pumpWidget(app(viewOf(input)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(kKpiBridgeTitle), findsOneWidget);
      expect(find.textContaining('−−'), findsNothing);
      expect(find.text('+200'), findsWidgets);
    });

    testWidgets('карточка 360 px: «не более» у вклада не съедает название '
        'услуги', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const name = 'Фиброэластометрия печени (FibroScan)';
      final cols = serviceKpiColumns(withDiff: false);
      final s = kReportCardSummaries['service_kpi']!;
      Future<double> titleWidth(Object contribution) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: KozTheme.light(),
            home: Scaffold(
              body: ListView(
                children: <Widget>[
                  ReportRowCard(
                    row: ReportRow(
                      id: 'fib',
                      values: <String, Object?>{
                        kKpiColName: name,
                        kKpiColNet: 200000,
                        kKpiColContribution: contribution,
                      },
                    ),
                    columns: cols,
                    onTap: (_) {},
                    summary: s,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        return tester.getSize(find.text(name)).width;
      }

      final exact = await titleWidth(152494);
      final bound = await titleWidth(const ReportBound.atMost(152494));
      // Слово границы — своей строкой над числом: столбец суммы не шире,
      // чем у точного значения, и название не ломается посреди слова.
      expect(bound, closeTo(exact, 1));
      expect(find.text(kReportAtMost), findsOneWidget);
      expect(find.textContaining(RegExp(r'^152\s494 сом$')), findsOneWidget);
    });

    test('закреплённый итог отчёта 15 — все три слагаемых вклада', () {
      final d = buildReport(
        kReportServiceKpi,
        _ctxPayments(<Payment>[..._mixedPayments, ..._manyPayments]),
      );
      final t = buildReportTable(d, const ReportViewState()).totals;
      final f = reportCardTotalFigureTexts(
        t,
        d.columns,
        kReportCardSummaries['service_kpi']!,
      );
      expect(f, hasLength(3));
      expect(f[0], startsWith('выручка'));
      expect(f[1], startsWith('расходники'));
      expect(f[2], startsWith('процент врачам'));
    });

    testWidgets('закреплённый итог 360 px: числа с «не менее» не обрезаны', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final payments = <Payment>[..._mixedPayments, ..._manyPayments];
      await tester.pumpWidget(app(viewOf(_input(_range, payments))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final d = buildReport(kReportServiceKpi, _ctxPayments(payments));
      final chunks = reportCardTotalFigureTexts(
        buildReportTable(d, const ReportViewState()).totals,
        d.columns,
        kReportCardSummaries['service_kpi']!,
      );
      expect(chunks.any((c) => c.contains(kReportAtLeast)), isTrue);
      final bar = find.byKey(const ValueKey<String>('report-pinned-totals'));
      expect(bar, findsOneWidget);
      for (final c in chunks) {
        expect(
          find.descendant(of: bar, matching: find.textContaining(c)),
          findsOneWidget,
          reason: c,
        );
      }
      for (final e
          in find
              .descendant(of: bar, matching: find.byType(RichText))
              .evaluate()) {
        final p = e.renderObject! as RenderParagraph;
        expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
      }
    });

    testWidgets('закреплённый итог «не более» — цветом границы, как «не '
        'менее»', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // Фиброскан точен, ПЦР — «не более»: итог вклада «не более 2 300».
      await tester.pumpWidget(
        app(
          viewOf(
            _input(_range, <Payment>[
              _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
              _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
            ]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byKey(const ValueKey<String>('report-pinned-totals'));
      final total = find.descendant(
        of: bar,
        matching: find.textContaining(kReportAtMost),
      );
      expect(total, findsOneWidget);
      // Тем же тёмным янтарём палитры (warnText), что «не менее» (0370dce):
      // значковый янтарь #E0962A давал 2,2:1 на бирюзовой полосе.
      expect(
        tester.widget<Text>(total).style!.color,
        ChartPalette.of(tester.element(bar)).warnText,
      );
    });
  });

  // ── Ревью слияния 4026bfa (claude/service-kpi → claude/reports-charts) ──
  group('ревью слияния: графики и карточки', () {
    testWidgets('MERGE-1: шаг моста 0 не нарисован — у легенды нет ни его '
        'квадрата, ни его штриховки «не менее»', (tester) async {
      late ChartPalette p;
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Builder(
            builder: (c) {
              p = ChartPalette.of(c);
              return const SizedBox();
            },
          ),
        ),
      );
      // Два фиброскана без врача: процент «не менее 0», расходники точны.
      final v = _visual(
        _in(
          _ctxPayments(<Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000)]),
            _pay('F2', 3, <PaymentItem>[_item('fib', 1000)]),
          ]),
        ),
      );
      final spec = _bridgeOf(v);
      expect(_step(spec, 'materials').value, 200);
      expect(_step(spec, 'materials').bound, isNull);
      expect(_step(spec, 'percent').value, 0);
      expect(_step(spec, 'percent').bound, ReportBoundKind.atLeast);
      final legend = waterfallLegend(spec, p);
      expect(
        legend.where(
          (i) =>
              i.kind == ChartLegendKind.bound && i.label.contains('Не менее'),
        ),
        isEmpty,
        reason: '${legend.map((i) => i.label)}',
      );
      expect(
        legend.any((i) => i.label.toLowerCase().contains('процент врачам')),
        isFalse,
        reason: '${legend.map((i) => i.label)}',
      );
      // «Не более» у вклада нарисовано — пункт остаётся.
      expect(
        legend.any(
          (i) =>
              i.kind == ChartLegendKind.bound && i.label.contains('Не более'),
        ),
        isTrue,
      );
    });

    // УЗИ 1 500 у врача А (20 %), частичный возврат 1 000 в том же периоде.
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

    test('HONESTY-1: частичный возврат без разбивки — главная цифра «не '
        'более», маржинальность не посчитана, мост говорит почему', () {
      final v = _visual(_in(partialRefundCtx()));
      expect(v.hero!.value, 1166);
      expect(v.hero!.atMost, isTrue);
      expect(_stat(v, kKpiFigureMargin).value, isNull);
      expect(_step(_bridgeOf(v), 'contribution').bound, ReportBoundKind.atMost);
      final note = _bridgeVariant(
        v,
      ).notes.firstWhere((n) => n.text.contains('Возвраты без разбивки'));
      // «вклада у них нет» — неправда для возврата: он уменьшает вклад
      // какой-то услуги.
      expect(note.text, isNot(contains('вклада у них нет')));
      expect(note.text, contains(kReportAtMost));
    });

    test('HONESTY-2: «Лучшая услуга» — не та, у которой в периоде только '
        'возврат прошлой продажи', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('uzi', 1500, doc: 'dA', name: 'УЗИ печени')],
        month: 11,
        refunded: 1500,
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        payments: <Payment>[
          // Консультация: норм нет — вклад «—».
          for (var i = 1; i <= 5; i++)
            _pay('C$i', 2 + i, <PaymentItem>[_item('cons', 800, doc: 'dB')]),
        ],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1500, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final v = _visual(_in(_ctxOf(input, sources: _sources())));
      final best = _stat(v, kKpiTileBest);
      expect(best.value, isNull);
      expect(best.sub, isNot(contains('УЗИ')));
      expect(best.sub, contains('точного вклада нет'));
    });

    test('HONESTY-4: процент «не менее −300» — пояснение не выдаёт «+300» за '
        'факт', () {
      final old = _pay(
        'OLD',
        20,
        <PaymentItem>[_item('uzi', 1500, doc: 'dA', name: 'УЗИ печени')],
        month: 11,
        refunded: 1500,
      );
      final input = LedgerInput(
        range: _range,
        today: _today,
        // Строка без врача: процент по ней «не менее 0».
        payments: <Payment>[
          _pay('N1', 3, <PaymentItem>[_item('nodoc', 1200)]),
        ],
        refundedPayments: <Payment>[old],
        refunds: <PaymentRefund>[_refund('RO', 'OLD', 1500, 4)],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final v = _visual(_in(_ctxOf(input, sources: _sources())));
      final step = _step(_bridgeOf(v), 'percent');
      expect(step.value, -300);
      expect(step.bound, ReportBoundKind.atLeast);
      final notes = _bridgeVariant(
        v,
      ).notes.where((n) => n.text.startsWith('Процент врачам за период'));
      expect(notes, isNotEmpty);
      for (final n in notes) {
        expect(_n(n.text), isNot(contains('«+300» сом: возвраты')));
        expect(n.text, contains(kReportAtLeast));
      }
    });

    test('HONESTY-5: «Счета в долг» и усечённые возвраты — графики не '
        'говорят «не посчитан», когда таблица точна', () {
      final input = LedgerInput(
        range: _range,
        today: _today,
        invoices: <Invoice>[
          Invoice(
            id: 'I1',
            clinicId: 'c1',
            patientName: 'Пациент I1',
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
            status: kInvoiceOpen,
            day: '2026-12-02',
            createdBy: 'k1',
            createdAt: DateTime(2026, 12, 2, 12),
          ),
        ],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecRefunds},
        ),
      );
      final vin = _in(
        _ctxOf(input, sources: _sources()),
        filters: const <String, String?>{'accrual': 'invoice'},
      );
      // 1 000 − 100 − 200 — точно: при «Счетах в долг» возвратов в строках
      // нет.
      expect(vin.table.totals[kKpiColContribution], 700);
      expect(vin.table.totals.isUpper(kKpiColContribution), isFalse);
      final v = _visual(vin);
      expect(v.hero!.value, 700);
      expect(_bridgeVariant(v).problem, isNull);
      for (final label in const <String>['Вклад', 'На услугу']) {
        expect(_rankVariant(v, label).problem, isNull, reason: label);
      }
    });

    test('VISUAL-5: «Маржинальность» и «На услугу» — у врача на окладе та '
        'же оговорка, что у «Вклада»', () {
      final v = _visual(_in(_mixedCtx()));
      for (final label in const <String>['Маржинальность', 'На услугу']) {
        final e = _entry(_rank(v, label), 'Осмотр');
        expect(e.note, contains('оклад не вычтен'), reason: label);
      }
      // Причина границы — и у «На услугу» (ПЦР: позиция нормы без цены).
      expect(
        _entry(_rank(v, 'На услугу'), 'ПЦР ВГС').note,
        contains('нет цены'),
      );
    });

    test('VISUAL-9: «неточный» / «неточен» — слитно', () {
      final v = _visual(_in(_mixedCtx()));
      expect(_stat(v, kKpiFigureLosses).sub, contains('неточный'));
      final upper = _visual(
        _in(
          _ctxPayments(<Payment>[
            _pay('F1', 2, <PaymentItem>[_item('fib', 1000, doc: 'dA')]),
            _pay('P1', 5, <PaymentItem>[_item('pcr', 2000, doc: 'dB')]),
          ]),
        ),
      );
      expect(_stat(upper, kKpiFigureMargin).sub, contains('неточный'));
      final margin = _rank(v, 'Маржинальность');
      expect(margin.aside.any((a) => a.valueText == 'вклад неточен'), isTrue);
      expect(margin.aside.any((a) => a.valueText.contains('не точ')), isFalse);
    });

    test('VISUAL-3: карточка остатка — справа выручка с подписью, а не голое '
        'число под «справа — вклад»', () {
      final cols = serviceKpiColumns(withDiff: false);
      final s = kReportCardSummaries['service_kpi']!;
      const residual = ReportRow(
        id: '~unlinked',
        values: <String, Object?>{
          kKpiColName: 'Не разложено по прайсу',
          kKpiColQty: 2,
          kKpiColNet: 1400,
        },
      );
      final main = reportCardMainColumn(residual, cols, s)!;
      expect(main.key, kKpiColNet);
      expect(_n(reportCardMainText(residual, main, s)), 'выручка 1 400 сом');
      // У услуги прайса справа — её вклад, без подписи (подпись над
      // карточками: «справа — вклад»).
      const service = ReportRow(
        id: 'fib',
        values: <String, Object?>{
          kKpiColName: 'Фиброскан',
          kKpiColNet: 2000,
          kKpiColContribution: 1400,
        },
      );
      final m2 = reportCardMainColumn(service, cols, s)!;
      expect(m2.key, kKpiColContribution);
      expect(_n(reportCardMainText(service, m2, s)), '1 400 сом');
    });

    Future<void> pumpCard(
      WidgetTester tester,
      ReportRow row,
      List<ReportColumn> cols,
      String report,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                ReportRowCard(
                  row: row,
                  columns: cols,
                  onTap: (_) {},
                  summary: kReportCardSummaries[report]!,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    List<String> cut(WidgetTester tester) => <String>[
      for (final e
          in find
              .descendant(
                of: find.byType(ReportRowCard),
                matching: find.byType(RichText),
              )
              .evaluate())
        if ((e.renderObject! as RenderParagraph).didExceedMaxLines)
          (e.renderObject! as RenderParagraph).text.toPlainText(),
    ];

    testWidgets('VISUAL-1: карточка 360 px — изменение к прошлому в '
        'миллионах не обрезано многоточием', (tester) async {
      await pumpCard(
        tester,
        const ReportRow(
          id: 'fib',
          values: <String, Object?>{
            kKpiColName: 'Фиброскан',
            kKpiColNet: 2000000,
            kKpiColContribution: 1500000,
            kKpiColDiff: -1368000,
          },
        ),
        serviceKpiColumns(withDiff: true),
        'service_kpi',
      );
      expect(find.textContaining('к прошлому'), findsOneWidget);
      expect(cut(tester), isEmpty);
    });

    testWidgets('VISUAL-2: карточка «Расходов» 360 px — «безналичными» не '
        'обрезано', (tester) async {
      await pumpCard(
        tester,
        const ReportRow(
          id: 'rent',
          values: <String, Object?>{
            'name': 'Аренда',
            'amount': 260000,
            'cash': 100000,
            'noncash': 160000,
          },
        ),
        const <ReportColumn>[
          ReportColumn('name', 'Статья', primary: true),
          ReportColumn(
            'amount',
            'Сумма, сом',
            type: ReportValueType.money,
            summable: true,
          ),
          ReportColumn(
            'cash',
            'Наличными, сом',
            type: ReportValueType.money,
            summable: true,
          ),
          ReportColumn(
            'noncash',
            'Безналичными, сом',
            type: ReportValueType.money,
            summable: true,
          ),
        ],
        'expenses',
      );
      expect(find.textContaining('безналичными'), findsOneWidget);
      expect(cut(tester), isEmpty);
    });
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const AuthUser _user = AuthUser(
  id: 'u1',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: <String>[
    'finance.view',
    'finance.export',
    'payments.read',
    'dashboard.view',
    'payroll.manage',
    'inventory.read',
    'services.read',
  ],
);
