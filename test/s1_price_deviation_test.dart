import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_price_deviation.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Отчёт 16 «Отклонение цены от прайса» (docs/ibn_sina/PLAN.md §2.4).
///
/// Цену строки пишет клиент, правила её с прайсом сверить не могут —
/// единственная защита цены строки этот отчёт. Поэтому он обязан назвать
/// словами КАЖДУЮ строку, которую не смог сверить, и не выдавать «не нашли
/// в прайсе» там, где прайс просто не дочитан.

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);
final DateTime _today = DateTime(2026, 12, 20, 12);

PaymentItem _item(String? svc, num price, {int qty = 1, String? name}) =>
    PaymentItem(
      service: name ?? 'Услуга $svc',
      price: price,
      qty: qty,
      serviceId: svc,
    );

Payment _pay(String id, List<PaymentItem> items, {int day = 3}) => Payment(
  id: id,
  clinicId: 'c1',
  patientName: 'Пациент $id',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: kPayPaid,
  day: '2026-12-${day.toString().padLeft(2, '0')}',
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, day, 12),
);

Visit _visit(
  String id, {
  String status = 'awaiting_payment',
  String? serviceId,
  String? serviceName,
  num? servicePrice,
  String? paymentId,
  List<VisitItem>? items,
  int itemsUnreadable = 0,
}) => Visit(
  id: id,
  mrn: '0001',
  patientName: 'Пациент $id',
  birthYear: 1980,
  status: status,
  queueNumber: 7,
  day: '2026-12-04',
  serviceId: serviceId,
  serviceName: serviceName,
  servicePrice: servicePrice,
  paymentId: paymentId,
  items: items,
  itemsUnreadable: itemsUnreadable,
);

/// Прайс: ok 300 (совпадёт), up 500, old (скрыта), nop (без цены).
const ServiceKpiSources _catalog = ServiceKpiSources(
  catalog: KpiSourceState.loaded,
  servicePrices: <String, num?>{'ok': 300, 'up': 500, 'old': 200, 'nop': null},
  serviceActive: <String, bool>{
    'ok': true,
    'up': true,
    'old': false,
    'nop': true,
  },
);

ReportContext _ctx({
  List<Payment> payments = const <Payment>[],
  List<Visit> visits = const <Visit>[],
  ServiceKpiSources? sources = _catalog,
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) {
  final input = LedgerInput(
    range: _range,
    today: _today,
    payments: payments,
    visits: visits,
    staffNames: const <String, String>{'k1': 'Кассир'},
    clinicNames: const <String, String>{'c1': 'Ибн Сина'},
    completeness: completeness,
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: periodLabel(_range, bare: true),
    today: _today,
    clinicLabel: 'Ибн Сина',
    serviceKpi: sources,
  );
}

final List<Payment> _payments = <Payment>[
  _pay('P1', <PaymentItem>[
    _item('ok', 300),
    _item('up', 450, qty: 2), // на 50 дешевле прайса, ×2
  ]),
  _pay('P2', <PaymentItem>[
    _item(null, 999, name: 'Своя услуга'),
    _item('old', 200),
    _item('gone', 100),
    _item('nop', 700),
  ]),
];

ReportData _build(ReportContext ctx, [Map<String, String?> f = const {}]) =>
    buildReport(kReportPriceDeviation, ctx, f);

Map<String, Object?> _row(ReportData d, String id) =>
    d.rows.firstWhere((r) => r.id == id).values;

void main() {
  group('состояние строки', () {
    const loaded = PriceCatalog(
      state: KpiSourceState.loaded,
      prices: <String, num?>{'a': 100, 'n': null},
      active: <String, bool>{'a': true, 'h': false, 'n': true},
    );
    PriceLine line(String? id, num? price) => PriceLine(
      id: 'x',
      source: kPriceSourcePayment,
      day: '2026-12-01',
      document: 'Чек',
      patient: 'П',
      service: 'У',
      qty: 1,
      price: price,
      serviceId: id,
    );

    test('совпадает / отличается / своя / нет в прайсе / без цены', () {
      expect(priceLineState(line('a', 100), loaded), PriceLineState.same);
      expect(priceLineState(line('a', 100.001), loaded), PriceLineState.same);
      expect(priceLineState(line('a', 90), loaded), PriceLineState.differs);
      expect(priceLineState(line(null, 90), loaded), PriceLineState.custom);
      expect(priceLineState(line('zz', 90), loaded), PriceLineState.missing);
      expect(priceLineState(line('n', 90), loaded), PriceLineState.noListPrice);
    });

    test('скрытая услуга — «скрыта», а не «совпадает»', () {
      const c = PriceCatalog(
        state: KpiSourceState.loaded,
        prices: <String, num?>{'h': 100},
        active: <String, bool>{'h': false},
      );
      expect(priceLineState(line('h', 100), c), PriceLineState.archived);
    });

    test('прайс неизвестен — «сверить нельзя», а не «нет в прайсе»', () {
      for (final s in <KpiSourceState>[
        KpiSourceState.notLoaded,
        KpiSourceState.failed,
        KpiSourceState.denied,
        KpiSourceState.allClinics,
      ]) {
        expect(
          priceLineState(line('a', 100), PriceCatalog(state: s)),
          PriceLineState.unknown,
          reason: '$s',
        );
        expect(priceCatalogWarning(s), isNotNull, reason: '$s');
      }
      // Своя услуга от прайса не зависит.
      expect(
        priceLineState(
          line(null, 1),
          const PriceCatalog(state: KpiSourceState.failed),
        ),
        PriceLineState.custom,
      );
    });

    test('прайс прочитан не весь: ненайденная услуга — «сверить нельзя»', () {
      const truncated = PriceCatalog(
        state: KpiSourceState.truncated,
        prices: <String, num?>{'a': 100},
        active: <String, bool>{'a': true},
      );
      expect(priceLineState(line('zz', 1), truncated), PriceLineState.unknown);
      expect(priceLineState(line('a', 90), truncated), PriceLineState.differs);
      expect(
        priceCatalogWarning(KpiSourceState.truncated),
        contains('не весь'),
      );
      expect(priceCatalogWarning(KpiSourceState.loaded), isNull);
    });
  });

  group('строки приёмов', () {
    test('несколько услуг — строка на услугу; нечитаемые — отдельной строкой; '
        'оплаченный с чеком, отменённый и бесплатный — пропущены и '
        'посчитаны', () {
      final v = visitPriceLines(<Visit>[
        _visit(
          'v1',
          items: const <VisitItem>[
            VisitItem(serviceId: 'ok', name: 'ОАК', price: 300),
            VisitItem(serviceId: 'up', name: 'Глюкоза', price: 400, qty: 2),
          ],
          itemsUnreadable: 1,
        ),
        _visit('v2', serviceId: 'ok', serviceName: 'ОАК', servicePrice: 300),
        _visit(
          'v3',
          status: 'paid',
          paymentId: 'P1',
          serviceId: 'ok',
          servicePrice: 300,
        ),
        _visit('v4', status: 'cancelled', serviceId: 'ok', servicePrice: 300),
        _visit('v5'),
        // Оплачен без ссылки на платёж (клиника без «Кассы») — чека нет,
        // сверяется сам приём.
        _visit('v6', status: 'paid', serviceId: 'up', servicePrice: 500),
      ]);
      expect(v.lines.map((l) => l.id), <String>[
        'visits/v1#0',
        'visits/v1#1',
        'visits/v1#unreadable',
        'visits/v2#0',
        'visits/v6#0',
      ]);
      expect(v.lines[1].qty, 2);
      expect(v.lines[2].unreadable, isTrue);
      expect(v.paid, 1);
      expect(v.noMoney, 1);
      expect(v.noService, 1);
    });
  });

  group('отчёт', () {
    test('отклонения и несверенное — каждое словом; совпадающее — только в '
        '«Все строки»', () {
      final d = _build(_ctx(payments: _payments));
      final states = <String, Object?>{
        for (final r in d.rows) r.id: r.values['state'],
      };
      expect(states, <String, Object?>{
        'payments/P1#1': 'Цена отличается',
        'payments/P2#0': 'Своя услуга — нет ссылки на прайс',
        'payments/P2#1': 'Услуга скрыта из прайса',
        'payments/P2#2': 'Услуги нет в прайсе',
        'payments/P2#3': 'В прайсе у услуги нет цены',
      });
      final up = _row(d, 'payments/P1#1');
      expect(up['linePrice'], 450);
      expect(up['listPrice'], 500);
      expect(up['diff'], -50);
      expect(up['diffTotal'], -100);
      expect(up['amount'], 900);
      // «Своя услуга»: сравнивать не с чем — графы не применимы, а не «—».
      final own = d.rows.firstWhere((r) => r.id == 'payments/P2#0');
      expect(own.applies('listPrice'), isFalse);
      expect(own.applies('diffTotal'), isFalse);
      expect(own.marks, contains('цена вписана от руки'));
      // Удалённая услуга: прайса нет — разница неизвестна, а не ноль.
      expect(_row(d, 'payments/P2#2')['diffTotal'], isNull);

      final all = _build(_ctx(payments: _payments), <String, String?>{
        'show': 'all',
      });
      expect(all.rows.map((r) => r.id), contains('payments/P1#0'));
      expect(all.rows, hasLength(6));
      expect(
        all.notes.any((n) => n.contains('совпадают — 1')),
        isTrue,
        reason: all.notes.join('\n'),
      );
    });

    test('прайс не загрузился — ни одна строка не пропала и не «совпала»', () {
      final d = _build(
        _ctx(
          payments: _payments,
          sources: const ServiceKpiSources(catalog: KpiSourceState.failed),
        ),
      );
      expect(d.rows, hasLength(6));
      expect(
        d.rows
            .where((r) => r.id != 'payments/P2#0')
            .every(
              (r) => r.values['state'] == 'Сверить нельзя: прайс неизвестен',
            ),
        isTrue,
      );
      expect(d.warnings.any((w) => w.contains('не загрузился')), isTrue);
      // Ленивая загрузка не выполнялась вовсе — тоже словами.
      final none = _build(_ctx(payments: _payments, sources: null));
      expect(none.rows, hasLength(6));
      expect(none.warnings.any((w) => w.contains('не загружался')), isTrue);
    });

    test('чеки и приёмы без чека — одна таблица без двойного счёта', () {
      final ctx = _ctx(
        payments: _payments,
        visits: <Visit>[
          _visit(
            'v1',
            status: 'paid',
            paymentId: 'P1',
            serviceId: 'up',
            servicePrice: 450,
          ),
          _visit('v2', serviceId: 'up', servicePrice: 520),
        ],
      );
      final d = _build(ctx);
      // Оплаченный приём v1 — только строками чека P1.
      expect(d.rows.any((r) => r.id.startsWith('visits/v1')), isFalse);
      expect(_row(d, 'visits/v2#0')['diffTotal'], 20);
      expect(_row(d, 'visits/v2#0')['source'], 'Приём без чека');
      final onlyVisits = _build(ctx, <String, String?>{'source': 'visit'});
      expect(onlyVisits.rows.map((r) => r.id), <String>['visits/v2#0']);
      final onlyPayments = _build(ctx, <String, String?>{'source': 'payment'});
      expect(
        onlyPayments.rows.every((r) => r.id.startsWith('payments/')),
        isTrue,
      );
    });

    test('итог отклонения: неизвестная строка делает его неизвестным, а не '
        '«не менее»', () {
      final d = _build(
        _ctx(
          payments: <Payment>[
            _pay('A', <PaymentItem>[_item('up', 450), _item('gone', 1)]),
          ],
        ),
      );
      final t = buildReportTable(d, const ReportViewState());
      expect(t.totals['diffTotal'], isNull);
      final known = _build(
        _ctx(
          payments: <Payment>[
            _pay('A', <PaymentItem>[_item('up', 450), _item('up', 520)]),
          ],
        ),
      );
      final tk = buildReportTable(known, const ReportViewState());
      expect(tk.totals['diffTotal'], -30);
    });

    test('пусто без строк — «строк нет», а не «всё совпадает»', () {
      expect(_build(_ctx()).emptyText, 'За период строк нет');
      final same = _build(
        _ctx(
          payments: <Payment>[
            _pay('S', <PaymentItem>[_item('ok', 300)]),
          ],
        ),
      );
      expect(same.rows, isEmpty);
      expect(same.emptyText, 'За период все строки совпадают с прайсом');
    });

    test('экран читает только прайс — нормы, склад и ставки не трогает', () {
      final plan = ServiceKpiQuery(clinicId: 'c1', catalogOnly: true);
      expect(plan == const ServiceKpiQuery(clinicId: 'c1'), isFalse);
    });

    test(
      'загрузчик отдаёт цены и признак продажи из того же чтения прайса',
      () async {
        final s = await loadServiceKpiSources(
          const ServiceKpiPlan(
            norms: KpiSourceState.notLoaded,
            prices: KpiSourceState.notLoaded,
            rates: KpiSourceState.notLoaded,
            catalog: KpiSourceState.loaded,
          ),
          clinicId: 'c1',
          reader: _Reader(),
        );
        expect(s.catalog, KpiSourceState.loaded);
        expect(s.servicePrices, <String, num?>{'a': 300, 'b': null});
        expect(s.serviceActive, <String, bool>{'a': true, 'b': false});
        expect(s.norms, KpiSourceState.notLoaded);
      },
    );
  });
}

class _Reader implements ServiceKpiReader {
  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async {
    if (collection != 'services') {
      throw StateError('читать $collection не просили');
    }
    return <KpiDoc>[
      (id: 'a', data: <String, dynamic>{'name': 'ОАК', 'price': 300}),
      (
        id: 'b',
        data: <String, dynamic>{'name': 'Старое', 'price': 0, 'active': false},
      ),
    ];
  }
}
