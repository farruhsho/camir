import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/reports/report_view.dart'
    show directionSourcesOf;
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_income_direction.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/finance/reports/report_visuals_money.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'report_visuals_helpers.dart';

/// Разрез «Доходы → По направлениям» (просьба владельца: «Анализы — 19 000
/// сом, Вакцина — 1 000 сом»).
///
/// Что держит тест:
///  * направление строки — снимок приёма, а без него — текущий прайс;
///  * строки, которые не направление, видны своими словами («Без
///    направления», «Своя услуга», «Услуга не найдена», «Не разложено»);
///  * возврат относится к направлению, только если это точно известно;
///  * итоги равны итогам «По дням» — те же деньги, другой разрез;
///  * без прайса разбивки нет — и это сказано, а не нарисовано нулями;
///  * график и выгрузка берут те же строки.

// Неделя 01.12–07.12.2026, «сегодня» — 07.12 18:00.
final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _it(String name, num price, {String? svc, int qty = 1}) =>
    PaymentItem(service: name, price: price, serviceId: svc, qty: qty);

Payment _pay(
  String id,
  int day,
  num total,
  List<PaymentItem> items, {
  String? visitId,
  String? invoiceId,
  String status = kPayPaid,
  num? refundedAmount,
  int? refundDay,
  String by = 'k1',
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  visitId: visitId,
  invoiceId: invoiceId,
  items: items,
  total: total,
  method: kPayCash,
  status: status,
  day: _d(day),
  refundedAmount: refundedAmount,
  refundDay: refundDay == null ? null : _d(refundDay),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
  refundedBy: refundDay == null ? null : by,
  refundReason: refundDay == null ? null : 'Отказ',
  createdBy: by,
  createdAt: _at(day),
);

PaymentRefund _refund(String id, String paymentId, int day, num amount) =>
    PaymentRefund(
      id: id,
      clinicId: 'c1',
      paymentId: paymentId,
      amount: amount,
      amounts: MethodAmounts(cash: amount),
      reason: 'Часть не оказана',
      refundDay: _d(day),
      createdBy: 'k1',
      createdAt: _at(day, 14),
    );

// ── Прайс СЕЙЧАС ─────────────────────────────────────────────────────────
//  oak, bio — «Анализы»; vac — «Вакцинация»; fib — «Фиброскан» (в
//  справочнике клиники переименован в «Эластография»); cons — без
//  направления; moved — СЕЙЧАС «Вакцинация», а приём V1 записан, когда она
//  была в «Анализах»; gone — в прайсе нет.
const Map<String, String?> _catalog = <String, String?>{
  'oak': 'analyses',
  'bio': 'analyses',
  'vac': 'vaccination',
  'fib': 'fibroscan',
  'cons': null,
  'moved': 'vaccination',
};

const List<ReferralKind> _kinds = <ReferralKind>[
  ReferralKind(id: 'c1__analyses', key: 'analyses', name: 'Анализы'),
  ReferralKind(id: 'c1__vaccination', key: 'vaccination', name: 'Вакцинация'),
  ReferralKind(
    id: 'c1__fibroscan',
    key: 'fibroscan',
    name: 'Эластография',
    active: false,
  ),
];

DirectionSources _sources({
  KpiSourceState catalog = KpiSourceState.loaded,
  KpiSourceState kindsState = KpiSourceState.loaded,
  bool loading = false,
}) => DirectionSources(
  loading: loading,
  catalog: catalog,
  serviceReferrals: _catalog,
  kinds: kindsState == KpiSourceState.loaded ? _kinds : const <ReferralKind>[],
  kindsState: kindsState,
);

// ── Приёмы (снимки направлений) ──────────────────────────────────────────
final Visit _v1 = Visit(
  id: 'V1',
  patientId: 'pt-P1',
  mrn: 'M1',
  patientName: 'Пациент P1',
  birthYear: 1980,
  status: kVisitPaid,
  day: _d(1),
  servicePrice: 1600,
  items: const <VisitItem>[
    VisitItem(
      serviceId: 'oak',
      name: 'ОАК',
      price: 500,
      qty: 2,
      referral: 'analyses',
      referralName: 'Анализы',
    ),
    VisitItem(
      serviceId: 'moved',
      name: 'Ферритин',
      price: 600,
      referral: 'analyses',
      referralName: 'Анализы',
    ),
  ],
);

final Visit _v2 = Visit(
  id: 'V2',
  patientId: 'pt-I1',
  mrn: 'M2',
  patientName: 'Пациент I1',
  birthYear: 1975,
  status: kVisitPaid,
  day: _d(1),
  servicePrice: 2000,
  items: const <VisitItem>[
    VisitItem(
      serviceId: 'vac',
      name: 'Вакцина',
      price: 2000,
      referral: 'vaccination',
      // Снимок прежнего названия: потом направление переименовали.
      referralName: 'Прививки',
    ),
  ],
);

// Прежний приём с одной услугой: «Консультация» в прайсе БЕЗ направления,
// а регистратор записал его направлением «consultation» — этого
// направления в справочнике клиники нет, подпись — из снимка.
final Visit _v3 = Visit(
  id: 'V3',
  patientId: 'pt-P3',
  mrn: 'M3',
  patientName: 'Пациент P3',
  birthYear: 1990,
  status: kVisitPaid,
  day: _d(2),
  referral: 'consultation',
  referralName: 'Приём гепатолога',
  serviceId: 'cons',
  serviceName: 'Консультация',
  servicePrice: 1500,
);

final List<Payment> _payments = <Payment>[
  // Посещение V1: снимок «Анализы» у обеих строк, в т. ч. у «moved».
  _pay('P1', 1, 1600, <PaymentItem>[
    _it('ОАК', 500, svc: 'oak', qty: 2),
    _it('Ферритин', 600, svc: 'moved'),
  ], visitId: 'V1'),
  // Касса без приёма — направление по прайсу.
  _pay('P2', 2, 1000, <PaymentItem>[_it('Вакцина', 1000, svc: 'vac')]),
  // Прежний приём V3 — снимок приёма важнее «без направления» в прайсе.
  _pay('P3', 2, 1500, <PaymentItem>[
    _it('Консультация', 1500, svc: 'cons'),
  ], visitId: 'V3'),
  // Своя услуга (без ссылки на прайс) + анализ.
  _pay('P4', 3, 800, <PaymentItem>[
    _it('Справка', 300),
    _it('ОАК', 500, svc: 'oak'),
  ]),
  // Услуги нет в прайсе.
  _pay('P5', 3, 400, <PaymentItem>[_it('Старая услуга', 400, svc: 'gone')]),
  // Сумма чека меньше суммы строк на 100 — остаток «не разложено».
  _pay('P6', 4, 900, <PaymentItem>[_it('Вакцина', 1000, svc: 'vac')]),
  // Частичный возврат чека из ОДНОГО направления — к нему.
  _pay('P7', 5, 1000, <PaymentItem>[
    _it('Вакцина', 1000, svc: 'vac'),
  ], refundedAmount: 400),
  // Частичный возврат чека из ДВУХ направлений — без разбивки.
  _pay('P8', 5, 1500, <PaymentItem>[
    _it('ОАК', 500, svc: 'oak'),
    _it('Вакцина', 1000, svc: 'vac'),
  ], refundedAmount: 300),
  // Старый полный возврат — по строкам чека.
  _pay(
    'P9',
    4,
    1500,
    <PaymentItem>[_it('Фиброскан', 1500, svc: 'fib')],
    status: kPayRefunded,
    refundDay: 5,
  ),
  // Оплата долга по счёту I1 и её частичный возврат — без разбивки.
  _pay(
    'P10',
    6,
    2000,
    <PaymentItem>[_it('Оплата по счёту', 2000)],
    invoiceId: 'I1',
    refundedAmount: 500,
    by: 'k2',
  ),
  // Услуга прайса без направления, без приёма.
  _pay('P11', 7, 700, <PaymentItem>[
    _it('Консультация', 700, svc: 'cons'),
  ], by: 'k2'),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  _refund('R1', 'P7', 6, 400),
  _refund('R2', 'P8', 6, 300),
  _refund('R3', 'P10', 7, 500),
];

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'pt-I1',
    patientName: 'Пациент I1',
    visitId: 'V2',
    items: <PaymentItem>[_it('Вакцина', 2000, svc: 'vac')],
    total: 2000,
    status: kInvoicePaid,
    day: _d(1),
    createdBy: 'k1',
    createdAt: _at(1, 10),
  ),
  // Аннулированный счёт: в расшифровке виден, в итоги не входит.
  Invoice(
    id: 'I2',
    clinicId: 'c1',
    patientId: 'pt-I2',
    patientName: 'Пациент I2',
    items: <PaymentItem>[_it('Вакцина', 700, svc: 'vac')],
    total: 700,
    status: kInvoiceCancelled,
    day: _d(2),
    createdBy: 'k1',
    createdAt: _at(2, 10),
    cancelReason: 'Ошибка оформления',
  ),
];

LedgerInput _input({
  LedgerCompleteness completeness = const LedgerCompleteness(),
  List<Visit>? visits,
}) => LedgerInput(
  range: _week,
  today: _today,
  payments: _payments,
  refundedPayments: _payments.where((p) => p.isRefunded).toList(),
  refunds: _refunds,
  invoices: _invoices,
  visits: visits ?? <Visit>[_v1, _v2, _v3],
  staffNames: const <String, String>{'k1': 'Кассир 1', 'k2': 'Кассир 2'},
  clinicNames: const <String, String>{'c1': 'Цадмир'},
  completeness: completeness,
);

ReportContext _ctx({
  DirectionSources? directions,
  bool noDirections = false,
  LedgerCompleteness completeness = const LedgerCompleteness(),
  List<Visit>? visits,
}) {
  final input = _input(completeness: completeness, visits: visits);
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 07.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
    directions: noDirections ? null : (directions ?? _sources()),
  );
}

const Map<String, String?> _byDirection = <String, String?>{
  'view': kIncomeViewDirection,
};

ReportData _data(ReportContext ctx, [Map<String, String?>? f]) =>
    buildReport(kReportIncome, ctx, f ?? _byDirection);

ReportTable _table(ReportContext ctx, [Map<String, String?>? f]) =>
    buildReportTable(_data(ctx, f), const ReportViewState());

ReportRow _row(ReportData d, String id) =>
    d.rows.firstWhere((r) => r.id == id, orElse: () => fail('нет строки $id'));

void main() {
  group('отнесение строк к направлениям', () {
    final d = _data(_ctx());

    test('снимок приёма важнее текущего прайса', () {
      // «moved» сейчас в «Вакцинации», но приём V1 записан с «Анализами»:
      // 1000 (ОАК × 2) + 600 + 500 (P4) + 500 (P8) — всё «Анализы».
      final a = _row(d, 'analyses');
      expect(a['name'], 'Анализы');
      expect(a['accrued'], 2600);
      expect(a['qty'], 5);
      // Прежний приём с одной услугой: направление приёма, хотя в прайсе
      // у «Консультации» направления нет. Подпись — из снимка: в
      // справочнике клиники такого направления нет.
      final c = _row(d, 'consultation');
      expect(c['name'], 'Приём гепатолога');
      expect(c['accrued'], 1500);
    });

    test('без снимка — текущее направление услуги в прайсе', () {
      // P2, P6, P7, P8 — касса без приёма; I1 — счёт посещения V2 (снимок
      // «Вакцинация»). Аннулированный I2 в итог не входит.
      final v = _row(d, 'vaccination');
      // Название — нынешнее из справочника, а не снимок «Прививки»:
      // переименование не делит направление на две строки и не оставляет
      // старое имя.
      expect(v['name'], 'Вакцинация');
      expect(v['accrued'], 1000 + 1000 + 1000 + 1000 + 2000);
      // Название — из справочника клиники, даже у скрытого направления.
      expect(_row(d, 'fibroscan')['name'], 'Эластография');
    });

    test('строки, которые не направление, видны своими словами', () {
      expect(_row(d, kDirNoneKey)['name'], 'Без направления');
      expect(_row(d, kDirNoneKey)['accrued'], 700);
      expect(_row(d, kDirCustomKey)['name'], 'Своя услуга (без направления)');
      expect(_row(d, kDirCustomKey)['accrued'], 300);
      expect(_row(d, kDirMissingKey)['name'], 'Услуга не найдена');
      expect(_row(d, kDirMissingKey)['accrued'], 400);
      expect(_row(d, kDirRestKey)['accrued'], -100);
      // Ни одна из них не получает класс ABC — это не направление.
      for (final k in kDirResidualOrder) {
        final r = d.rows.where((x) => x.id == k).firstOrNull;
        if (r != null) expect(r['abc'], isNull, reason: k);
      }
      expect((_row(d, 'vaccination')['abc'] as ReportText).key, 'A');
    });

    test('ключи остатков не совпадут с ключом направления', () {
      for (final k in kDirResidualOrder) {
        expect(kReferralKeyPattern.hasMatch(k), isFalse, reason: k);
        expect(isDirectionKey(k), isFalse, reason: k);
      }
      expect(isDirectionKey('analyses'), isTrue);
    });

    test('прайс прочитан не весь: «не найдена» — с оговоркой', () {
      final t = _data(
        _ctx(directions: _sources(catalog: KpiSourceState.truncated)),
      );
      expect(
        _row(t, kDirMissingKey)['name'],
        'Услуга не найдена (прайс прочитан не весь)',
      );
      expect(t.warnings, contains(contains('Прайс прочитан не весь')));
    });

    test('справочник направлений не загрузился — подписи по снимку и '
        'стандартному списку, с предупреждением', () {
      final t = _data(
        _ctx(directions: _sources(kindsState: KpiSourceState.failed)),
      );
      // Снимки приёмов V1 и V2 — у второго прежнее название.
      expect(_row(t, 'analyses')['name'], 'Анализы');
      expect(_row(t, 'vaccination')['name'], 'Прививки');
      // Без снимка и без справочника — стандартный список.
      expect(_row(t, 'fibroscan')['name'], 'Фиброскан');
      expect(t.warnings, contains(contains('Справочник направлений')));
    });

    test('приёмы не загрузились — по прайсу, и это сказано', () {
      final t = _data(
        _ctx(
          visits: const <Visit>[],
          completeness: const LedgerCompleteness(failed: <String>{kSecVisits}),
        ),
      );
      // «moved» без снимка ушла в текущее «Вакцинация».
      expect(_row(t, 'analyses')['accrued'], 2000);
      expect(t.warnings, contains(contains('по снимку приёма')));
    });
  });

  group('возвраты', () {
    final d = _data(_ctx());

    test('частичный возврат чека одного направления — к нему', () {
      expect(_row(d, 'vaccination')['refunds'], 400);
      expect(_row(d, 'vaccination')['net'], 6000 - 400);
    });

    test('полный возврат — по строкам чека', () {
      expect(_row(d, 'fibroscan')['refunds'], 1500);
      expect(_row(d, 'fibroscan')['net'], 0);
    });

    test('чек двух направлений и оплата долга — «без разбивки»', () {
      final r = _row(d, kDirRefundsKey);
      expect(r['name'], 'Возвраты без разбивки по направлениям');
      expect(r['refunds'], 300 + 500);
      // Начислений в остатке возвратов не бывает — 0, а не «—».
      expect(r['accrued'], 0);
      expect(_row(d, 'analyses')['refunds'], 0);
    });
  });

  group('итоги равны итогам «По дням»', () {
    for (final staff in <String?>[null, 'k1', 'k2']) {
      test('кассир: ${staff ?? 'все'}', () {
        final f = <String, String?>{'staff': staff};
        final byDay = _table(_ctx(), <String, String?>{...f, 'view': 'day'});
        final byDir = _table(_ctx(), <String, String?>{
          ...f,
          'view': kIncomeViewDirection,
        });
        expect(byDir.totals['accrued'], byDay.totals['accrued']);
        expect(byDir.totals['refunds'], byDay.totals['refunds']);
        // И с «По услугам» — количество тоже.
        final bySvc = _table(_ctx(), <String, String?>{
          ...f,
          'view': 'service',
        });
        expect(byDir.totals['qty'], bySvc.totals['qty']);
        expect(byDir.totals['net'], bySvc.totals['net']);
      });
    }

    test('и с ledger: начислено 12 900, возвраты 2 700', () {
      final ctx = _ctx();
      final t = _table(ctx);
      expect(ctx.totals.accrued, 12900);
      expect(t.totals['accrued'], 12900);
      expect(t.totals['refunds'], ctx.totals.refundsTotal);
      expect(t.totals['refunds'], 2700);
    });

    test('расшифровка строки = строке', () {
      final d = _data(_ctx());
      for (final r in d.rows) {
        final drill = r.drill!();
        expect(drill.accrued, r['accrued'], reason: r.id);
        expect(drill.refunds, r['refunds'], reason: r.id);
      }
      // Аннулированный счёт в расшифровке виден, в сумму не входит.
      final vac = _row(d, 'vaccination').drill!();
      expect(vac.operations.where((o) => o.voided).single.docId, 'I2');
    });

    test('доли — от всего начисленного, вместе с остатками', () {
      final d = _data(_ctx());
      final share = _row(d, 'analyses')['share']! as num;
      expect(share, closeTo(2600 / 12900 * 100, 1e-9));
    });
  });

  group('без прайса разбивки нет — словами', () {
    final cases = <String, (ReportContext, String)>{
      'не загружали': (
        _ctx(noDirections: true),
        'Направления не загружались — разбивка недоступна',
      ),
      'не загрузился': (
        _ctx(directions: _sources(catalog: KpiSourceState.failed)),
        'Направления не загрузились — разбивка недоступна',
      ),
      'нет права': (
        _ctx(directions: _sources(catalog: KpiSourceState.denied)),
        'прайс скрыт правами',
      ),
      'все клиники': (
        _ctx(directions: _sources(catalog: KpiSourceState.allClinics)),
        'Все клиники',
      ),
      'загружается': (_ctx(directions: _sources(loading: true)), 'загружаются'),
    };
    for (final e in cases.entries) {
      test(e.key, () {
        final (ctx, words) = e.value;
        final d = _data(ctx);
        // Строки по названиям услуг в направления не превращаются.
        expect(d.rows, isEmpty);
        expect(d.emptyText, contains(words));
        expect(d.warnings, contains(contains(words)));
        // Группировать нечего — колонки группы нет.
        expect(d.columns.where((c) => c.groupable), isEmpty);
        // Графика нет: пустые оси с «—» сказали бы меньше, чем слова.
        expect(
          incomeVisual(
            visualInputFor(kReportIncome, ctx, filters: _byDirection),
          ),
          isNull,
        );
      });
    }
  });

  group('неполные данные — как у «По услугам»', () {
    test('платежи усечены: «не менее», долей и ABC нет', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecPayments},
        ),
      );
      final d = _data(ctx);
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals.isPartial('accrued'), isTrue);
      expect(d.rows.every((r) => r['share'] == null), isTrue);
      expect(d.rows.every((r) => r['abc'] == null), isTrue);
      expect(d.rows.every((r) => r['net'] == null), isTrue);
      expect(d.warnings, contains(contains('доли начисленного')));
    });

    test('платежи не загрузились: начислено «—», это НЕ ноль', () {
      final ctx = _ctx(
        completeness: const LedgerCompleteness(failed: <String>{kSecPayments}),
      );
      final d = _data(ctx);
      expect(d.rows.every((r) => r['accrued'] == null), isTrue);
      expect(d.rows.every((r) => r['qty'] == null), isTrue);
      expect(d.failedSections, isNotEmpty);
      expect(d.warnings, contains(contains('НЕ ноль')));
    });
  });

  group('график: направления по убыванию, остатки под ними', () {
    final input = visualInputFor(kReportIncome, _ctx(), filters: _byDirection);
    final v = incomeVisual(input)!;

    test('рейтинг = «Итого»; порядок полос и остатков', () {
      final ranked =
          variantOf(v, 'income-directions', 'По сумме').spec as RankedSpec;
      expectChartMatchesTotals(ranked, input.table.totals, {
        'accrued': <String>['accrued'],
      });
      expect(ranked.items.map((e) => e.rowId), <String>[
        'vaccination', // 6 000
        'analyses', // 2 600
        'consultation', // 1 500
        'fibroscan', // 1 500 — равные по подписи
      ]);
      expect(ranked.items.map((e) => e.label).last, 'Эластография');
      expect(ranked.residual.map((r) => r.rowId), <String>[
        kDirNoneKey,
        kDirCustomKey,
        kDirMissingKey,
        kDirRestKey,
        kDirRefundsKey,
      ]);
      final refunds = ranked.residual.last;
      expect(refunds.inTotal, isFalse);
      expect(refunds.negative, isTrue);
      expect(ranked.residual.first.note, contains('не назначено направление'));
      final qty =
          variantOf(v, 'income-directions', 'По количеству').spec as RankedSpec;
      expectChartMatchesTotals(qty, input.table.totals, {
        'qty': <String>['qty'],
      });
      expect(v.hero!.label, 'Начислено по направлениям');
      expect(ranked.dividers.first.$2, startsWith('A — направлений:'));
    });

    test('«По услугам» по-прежнему своими словами', () {
      final s = incomeVisual(
        visualInputFor(
          kReportIncome,
          _ctx(),
          filters: const <String, String?>{'view': 'service'},
        ),
      )!;
      expect(s.hero!.label, 'Начислено по услугам');
      expect(s.charts.single.id, 'income-services');
      final ranked =
          variantOf(s, 'income-services', 'По сумме').spec as RankedSpec;
      expect(ranked.residual.map((r) => r.rowId), contains(kUnlinkedKey));
    });
  });

  group('выгрузка', () {
    final ctx = _ctx();
    final d = _data(ctx);
    final table = buildReportTable(d, const ReportViewState());
    final meta = ReportExportMeta(
      title: kReportIncome.fullTitle,
      clinic: 'Цадмир',
      period: '01.12.2026 – 07.12.2026',
      generatedAt: _today,
      generatedBy: 'Владелец',
      filters: const <(String, String)>[('Разрез', 'По направлениям')],
      warnings: d.warnings,
      notes: d.notes,
      summary: d.summary,
    );

    test('Excel: строки направлений и остатков, деньги — числами', () {
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, meta));
      final rows = book.tables[safeSheetName(meta.title)]!.rows;
      List<Object?> line(String name) {
        for (final r in rows) {
          final cells = <Object?>[
            for (final c in r)
              switch (c?.value) {
                xls.TextCellValue(:final value) => value.toString(),
                xls.IntCellValue(:final value) => value,
                xls.DoubleCellValue(:final value) => value,
                _ => null,
              },
          ];
          if (cells.contains(name)) return cells;
        }
        fail('в книге нет строки «$name»');
      }

      expect(line('Анализы'), containsAll(<Object>[2600, 5]));
      expect(line('Вакцинация'), containsAll(<Object>[6000, 400, 5600]));
      expect(line('Без направления'), contains(700));
      expect(line('Возвраты без разбивки по направлениям'), contains(800));
      final params = <String>[
        for (final r in book.tables[kReportParamsSheet]!.rows)
          for (final c in r)
            if (c?.value != null) c!.value.toString(),
      ];
      expect(params, contains('По направлениям'));
    });

    test('PDF собирается', () async {
      final bytes = File('fonts/GolosText.ttf').readAsBytesSync();
      final font = pw.Font.ttf(ByteData.view(bytes.buffer));
      final pdf = await buildReportPdf(
        table: table,
        meta: meta,
        brand: PdfBrand.fallback,
        font: font,
      );
      expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    });
  });

  group('загрузка источников', () {
    test('прайс отдаёт направление каждой услуги', () async {
      final s = await loadServiceKpiSources(
        const ServiceKpiPlan(
          norms: KpiSourceState.notLoaded,
          prices: KpiSourceState.notLoaded,
          rates: KpiSourceState.notLoaded,
          catalog: KpiSourceState.loaded,
        ),
        clinicId: 'c1',
        reader: _FakeReader(<KpiDoc>[
          (
            id: 'oak',
            data: <String, dynamic>{'name': 'ОАК', 'referral': 'analyses'},
          ),
          (id: 'cons', data: <String, dynamic>{'name': 'Консультация'}),
          (id: 'odd', data: <String, dynamic>{'name': 'Битая', 'referral': 5}),
          (
            id: 'blank',
            data: <String, dynamic>{'name': 'Пустая', 'referral': '  '},
          ),
        ]),
      );
      expect(s.catalog, KpiSourceState.loaded);
      expect(s.serviceReferrals, <String, String?>{
        'oak': 'analyses',
        'cons': null,
        'odd': null,
        'blank': null,
      });
    });

    test('состояния загрузки: грузится, упало, пришло', () {
      const ready = ServiceKpiSources(
        catalog: KpiSourceState.loaded,
        serviceReferrals: <String, String?>{'oak': 'analyses'},
      );
      const kinds = ReferralKindsLoad(kinds: _kinds, standardFallback: false);
      final loading = directionSourcesOf(
        const AsyncValue<ServiceKpiSources>.loading(),
        const AsyncValue<ReferralKindsLoad>.data(kinds),
      );
      expect(loading.loading, isTrue);
      expect(directionsUnavailableReason(loading), contains('загружаются'));

      final failed = directionSourcesOf(
        AsyncValue<ServiceKpiSources>.error('сбой', StackTrace.empty),
        const AsyncValue<ReferralKindsLoad>.data(kinds),
      );
      expect(failed.loading, isFalse);
      expect(failed.catalog, KpiSourceState.failed);
      expect(directionsUnavailableReason(failed), contains('не загрузились'));

      final noKinds = directionSourcesOf(
        const AsyncValue<ServiceKpiSources>.data(ready),
        AsyncValue<ReferralKindsLoad>.error('сбой', StackTrace.empty),
      );
      expect(directionsUnavailableReason(noKinds), isNull);
      expect(noKinds.kindsState, KpiSourceState.failed);

      // Стандартный список из пустого кэша без связи — не справочник
      // клиники: подписи по снимкам, с предупреждением.
      final unverified = directionSourcesOf(
        const AsyncValue<ServiceKpiSources>.data(ready),
        const AsyncValue<ReferralKindsLoad>.data(
          ReferralKindsLoad(
            kinds: kStandardReferralKinds,
            standardFallback: true,
            fromCache: true,
          ),
        ),
      );
      expect(unverified.kindsState, KpiSourceState.failed);
      expect(unverified.kinds, isEmpty);
      expect(
        directionSourceWarnings(unverified),
        contains(contains('Справочник направлений')),
      );

      final ok = directionSourcesOf(
        const AsyncValue<ServiceKpiSources>.data(ready),
        const AsyncValue<ReferralKindsLoad>.data(kinds),
      );
      expect(ok.serviceReferrals, same(ready.serviceReferrals));
      expect(ok.kinds, same(kinds.kinds));
      // Те же данные — равные источники: экран не перестраивает отчёт.
      expect(
        ok,
        directionSourcesOf(
          const AsyncValue<ServiceKpiSources>.data(ready),
          const AsyncValue<ReferralKindsLoad>.data(kinds),
        ),
      );
    });
  });
}

class _FakeReader implements ServiceKpiReader {
  _FakeReader(this.docs);

  final List<KpiDoc> docs;

  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async => collection == 'services' ? docs : const <KpiDoc>[];
}
