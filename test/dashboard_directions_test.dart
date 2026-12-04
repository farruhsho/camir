import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/dashboard/data/dashboard_repository.dart';
import 'package:cadmir/features/dashboard/domain/dashboard_directions.dart';
import 'package:cadmir/features/dashboard/presentation/dashboard_directions_card.dart';
import 'package:cadmir/features/dashboard/presentation/dashboard_screen.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/finance_screen.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart'
    show financeMoney;
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/finance/reports/report_income_direction.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Выручка по направлениям» на дашборде (просьба владельца: «фиброскан
/// 1 200, приём 3 000 и т. д.» — на главном экране и в Excel).
///
/// Что держит тест:
///  * строки — те же, что у «Доходы → По направлениям» (своей группировки
///    у дашборда нет), в том же порядке, с теми же остатками;
///  * итог равен «Начислено» расчёта, а разница с «Поступило сегодня»
///    объяснена словами (счета в долг, оплата долгов);
///  * пустой день, неполные данные и отсутствие права на прайс — словами,
///    а не нулями;
///  * Excel уносит те же строки и сверку;
///  * карточка рисует строки по убыванию, «Подробнее» открывает отчёт в
///    нужном разрезе.

// «Сегодня» — 04.12.2026 15:00; окно дашборда — 28.11–04.12.
final DateTime _now = DateTime(2026, 12, 4, 15);
const String _today = '2026-12-04';
const String _yesterday = '2026-12-03';

PaymentItem _it(String name, num price, {String? svc, int qty = 1}) =>
    PaymentItem(service: name, price: price, serviceId: svc, qty: qty);

Payment _pay(
  String id,
  String day,
  num total,
  List<PaymentItem> items, {
  String? invoiceId,
  num? refundedAmount,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  invoiceId: invoiceId,
  items: items,
  total: total,
  method: kPayCash,
  status: kPayPaid,
  day: day,
  refundedAmount: refundedAmount,
  createdBy: 'k1',
  createdAt: DateTime.parse('${day}T10:00:00'),
);

PaymentRefund _refund(String id, String paymentId, num amount) => PaymentRefund(
  id: id,
  clinicId: 'c1',
  paymentId: paymentId,
  amount: amount,
  amounts: MethodAmounts(cash: amount),
  reason: 'Часть не оказана',
  refundDay: _today,
  createdBy: 'k1',
  createdAt: DateTime(2026, 12, 4, 13),
);

// Прайс СЕЙЧАС: fib — «Фиброскан», cons — «Приём», oak — «Анализы»,
// cert — услуга без направления.
const Map<String, String?> _catalog = <String, String?>{
  'fib': 'fibroscan',
  'cons': 'consultation',
  'oak': 'analyses',
  'cert': null,
};

const List<ReferralKind> _kinds = <ReferralKind>[
  ReferralKind(id: 'c1__fibroscan', key: 'fibroscan', name: 'Фиброскан'),
  ReferralKind(id: 'c1__consultation', key: 'consultation', name: 'Приём'),
  ReferralKind(id: 'c1__analyses', key: 'analyses', name: 'Анализы'),
];

DirectionSources _sources({
  KpiSourceState catalog = KpiSourceState.loaded,
  bool loading = false,
}) => DirectionSources(
  loading: loading,
  catalog: catalog,
  serviceReferrals: _catalog,
  kinds: _kinds,
  kindsState: KpiSourceState.loaded,
);

/// Сегодня: фиброскан 1 200, приём 3 000 и счёт в долг за приём 1 500,
/// чек «ОАК 500 + Справка 300 (своя)», услуга без направления 700, оплата
/// прежнего долга 1 000. Вчера: фиброскан 1 200 (сегодня частично
/// возвращён — 400, к «Фиброскану») и чек двух направлений 1 500 (сегодня
/// возврат 200 — без разбивки).
List<Payment> _payments({bool withDebt = true}) => <Payment>[
  _pay('P1', _today, 1200, <PaymentItem>[_it('Фиброскан', 1200, svc: 'fib')]),
  _pay('P2', _today, 3000, <PaymentItem>[
    _it('Консультация', 3000, svc: 'cons'),
  ]),
  _pay('P3', _today, 800, <PaymentItem>[
    _it('ОАК', 500, svc: 'oak'),
    _it('Справка', 300),
  ]),
  if (withDebt)
    _pay('P4', _today, 1000, <PaymentItem>[
      _it('Оплата по счёту', 1000),
    ], invoiceId: 'I0'),
  _pay('P5', _today, 700, <PaymentItem>[
    _it('Справка о здоровье', 700, svc: 'cert'),
  ]),
  _pay('P6', _yesterday, 1200, <PaymentItem>[
    _it('Фиброскан', 1200, svc: 'fib'),
  ], refundedAmount: 400),
  _pay('P7', _yesterday, 1500, <PaymentItem>[
    _it('ОАК', 500, svc: 'oak'),
    _it('Фиброскан', 1000, svc: 'fib'),
  ], refundedAmount: 200),
];

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'pt-I1',
    patientName: 'Пациент I1',
    items: <PaymentItem>[_it('Консультация', 1500, svc: 'cons')],
    total: 1500,
    status: kInvoiceOpen,
    day: _today,
    createdBy: 'k1',
    createdAt: DateTime(2026, 12, 4, 11),
  ),
];

DashboardMoney _money({
  LedgerCompleteness completeness = const LedgerCompleteness(),
  bool empty = false,
  bool withDebt = true,
}) => dashboardMoneyOf(
  LedgerInput(
    range: dashboardWindow(_now),
    today: _now,
    payments: empty ? const <Payment>[] : _payments(withDebt: withDebt),
    refunds: empty
        ? const <PaymentRefund>[]
        : <PaymentRefund>[_refund('R1', 'P6', 400), _refund('R2', 'P7', 200)],
    invoices: empty || !withDebt ? const <Invoice>[] : _invoices,
    clinicNames: const <String, String>{'c1': 'Цадмир (основная)'},
    completeness: completeness,
  ),
  now: _now,
);

String _som(num v) => financeMoney(v);

void main() {
  group('строки — те же, что у «Доходы → По направлениям»', () {
    final d = dashboardDirectionsOf(_money(), _sources());

    test('сегодня: направления по убыванию, остатки ниже', () {
      expect(d.unavailable, isNull);
      expect(d.rows.map((r) => r.id), <String>[
        'consultation', // 3 000 + счёт 1 500
        'fibroscan', // 1 200
        'analyses', // 500
        kDirNoneKey, // 700 — услуга без направления
        kDirCustomKey, // 300 — своя услуга
        kDirRefundsKey, // возврат 200 по чеку двух направлений
      ]);
      ReportRow row(String id) => d.rows.firstWhere((r) => r.id == id);
      expect(row('consultation')['name'], 'Приём');
      expect(row('consultation')['accrued'], 4500);
      expect(row('fibroscan')['name'], 'Фиброскан');
      expect(row('fibroscan')['accrued'], 1200);
      // Частичный возврат вчерашнего чека из одного направления — к нему.
      expect(row('fibroscan')['refunds'], 400);
      expect(row('fibroscan')['net'], 800);
      expect(row(kDirNoneKey)['name'], 'Без направления');
      expect(row(kDirCustomKey)['name'], 'Своя услуга (без направления)');
      expect(row(kDirRefundsKey)['refunds'], 200);
      expect(
        row('consultation')['share'] as num,
        closeTo(4500 / 7200 * 100, 1e-9),
      );
    });

    test('итог = отчёт «Доходы» за тот же день = «Начислено» расчёта', () {
      final money = _money();
      final ledger = money.today;
      final report = buildReportTable(
        buildReport(
          kReportIncome,
          ReportContext(
            ledger: ledger,
            input: ledger.input,
            periodLabel: '04.12.2026',
            today: _now,
            directions: _sources(),
          ),
          const <String, String?>{'view': kIncomeViewDirection},
        ),
        const ReportViewState(),
      );
      expect(d.accrued, 7200);
      expect(d.accrued, report.totals['accrued']);
      expect(d.accrued, ledger.totals.accrued);
      expect(d.refunds, 600);
      expect(d.refunds, ledger.totals.refundsTotal);
      expect(d.net, 6600);
      // Те же строки и суммы, что у отчёта.
      expect(
        <String, Object?>{for (final r in d.rows) r.id: r['accrued']},
        <String, Object?>{for (final r in report.rows) r.id: r['accrued']},
      );
    });

    test('разница с «Поступило сегодня» объяснена словами', () {
      final t = _money().today.totals;
      // 6 700 = 7 200 − 1 500 (счёт в долг) + 1 000 (оплата долга).
      expect(t.receivedTotal, 6700);
      expect(
        t.receivedTotal,
        t.accrued! - t.accruedInvoices! + t.debtCollected!,
      );
      final text = d.reconciliation(_som);
      expect(text, contains('«Поступило сегодня» ${_som(6700)}'));
      expect(text, contains('итог по направлениям ${_som(7200)}'));
      expect(text, contains('счета в долг ${_som(1500)}'));
      expect(text, contains('оплата прежних долгов ${_som(1000)}'));
      expect(text, isNot(contains('не объясняется')));
    });

    test('без долгов итог равен главной цифре — так и сказано', () {
      final d = dashboardDirectionsOf(_money(withDebt: false), _sources());
      expect(d.accrued, _money(withDebt: false).receivedToday);
      expect(
        d.reconciliation(_som),
        'Итог по направлениям равен «Поступило сегодня» — ${_som(5700)}.',
      );
    });

    test('7 дней — недельный расчёт и «Поступило за 7 дней»', () {
      final money = _money();
      final w = dashboardDirectionsOf(
        money,
        _sources(),
        period: DashboardDirPeriod.week,
      );
      // + вчерашние 1 200 (фиброскан) и 1 500 (500 анализы + 1 000 фиброскан).
      expect(w.accrued, 9900);
      expect(w.accrued, money.week.totals.accrued);
      expect(w.rows.first.id, 'consultation');
      expect(
        w.rows.firstWhere((r) => r.id == 'fibroscan')['accrued'],
        1200 + 1200 + 1000,
      );
      expect(w.periodText, '28.11.2026 – 04.12.2026');
      expect(w.reconciliation(_som), contains('«Поступило за 7 дней»'));
      expect(w.fileName, 'Выручка_по_направлениям_2026-11-28_2026-12-04');
      expect(d.fileName, 'Выручка_по_направлениям_2026-12-04');
    });
  });

  group('нет строк — словами, а не нулями', () {
    test('пустой день при полных данных — «нет»', () {
      final d = dashboardDirectionsOf(_money(empty: true), _sources());
      expect(d.rows, isEmpty);
      expect(d.emptyText, 'Сегодня начислений и возвратов нет.');
    });

    test('прочитано не всё — «среди прочитанных», а не «нет»', () {
      final d = dashboardDirectionsOf(
        _money(
          empty: true,
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
        _sources(),
      );
      expect(d.emptyText, contains('но прочитаны не все'));
      expect(d.emptyText, isNot(contains('начислений и возвратов нет')));
    });

    test('платежи не загрузились — «это НЕ ноль», итог «—»', () {
      final d = dashboardDirectionsOf(
        _money(
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
        _sources(),
      );
      // Счёт в долг остался строкой, но «Начислено» неизвестно.
      expect(d.rows.every((r) => r['accrued'] == null), isTrue);
      expect(d.accrued, isNull);
      expect(d.reconciliation(_som), contains('Сверить'));
      final empty = dashboardDirectionsOf(
        _money(
          empty: true,
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPayments},
          ),
        ),
        _sources(),
      );
      expect(empty.emptyText, contains('Это НЕ ноль'));
    });

    test('нет права на прайс — словами, строк нет', () {
      final d = dashboardDirectionsOf(
        _money(),
        const DirectionSources(catalog: KpiSourceState.denied),
      );
      expect(d.rows, isEmpty);
      expect(d.emptyText, contains('прайс скрыт правами'));
      expect(d.emptyText, contains('«Услуги: просмотр»'));
    });

    test('прайс грузится — «загружаются», а не пусто', () {
      final d = dashboardDirectionsOf(_money(), _sources(loading: true));
      expect(d.rows, isEmpty);
      expect(d.emptyText, contains('загружаются'));
    });
  });

  group('Excel', () {
    final d = dashboardDirectionsOf(_money(), _sources());
    final book = xls.Excel.decodeBytes(
      d.workbook(generatedAt: _now, generatedBy: 'Директор', som: _som),
    );

    List<Object?> cells(List<xls.Data?> r) => <Object?>[
      for (final c in r)
        switch (c?.value) {
          xls.TextCellValue(:final value) => value.toString(),
          xls.IntCellValue(:final value) => value,
          xls.DoubleCellValue(:final value) => value,
          _ => null,
        },
    ];

    test('те же строки в том же порядке, деньги — числами', () {
      final rows = book.tables[safeSheetName(kDashboardDirTitle)]!.rows
          .map(cells)
          .toList();
      List<Object?> line(String name) => rows.firstWhere(
        (r) => r.contains(name),
        orElse: () => fail('в книге нет строки «$name»'),
      );
      // Направление, количество, начислено, …, возвраты, за вычетом.
      expect(line('Приём'), containsAll(<Object>[4500]));
      expect(line('Фиброскан'), containsAll(<Object>[1200, 400, 800]));
      expect(line('Анализы'), contains(500));
      expect(line('Без направления'), contains(700));
      expect(line('Своя услуга (без направления)'), contains(300));
      expect(line('Возвраты без разбивки по направлениям'), contains(200));
      // Порядок — как на карточке.
      int at(String name) => rows.indexWhere((r) => r.contains(name));
      expect(at('Приём'), lessThan(at('Фиброскан')));
      expect(at('Фиброскан'), lessThan(at('Анализы')));
      expect(at('Анализы'), lessThan(at('Без направления')));
      // Доля — колонка книги.
      final head = rows.firstWhere((r) => r.contains('Направление'));
      expect(head, contains('Доля начисленного'));
      expect(head, contains('Начислено за вычетом возвратов, сом'));
    });

    test('лист «Параметры»: откуда, период и сверка', () {
      final params = <String>[
        for (final r in book.tables[kReportParamsSheet]!.rows)
          for (final c in r)
            if (c?.value != null) c!.value.toString(),
      ];
      expect(params, contains('Дашборд'));
      expect(params, contains('Сегодня'));
      expect(params, contains('04.12.2026'));
      expect(
        params.any((p) => p.contains('оплата прежних долгов')),
        isTrue,
        reason: 'сверка с «Поступило сегодня» едет в файл',
      );
    });
  });

  group('экран', () {
    setUp(() => ClinicScope.current = 'c1');
    tearDown(() => ClinicScope.current = null);

    testWidgets('карточка: строки по убыванию, итог, Excel по праву', (
      tester,
    ) async {
      _wide(tester);
      final reader = _Reader();
      await tester.pumpWidget(_card(_director, reader));
      await tester.pumpAndSettle();
      expect(
        reader.asked,
        unorderedEquals(<String>['services@c1', 'referral_kinds@c1']),
      );
      expect(find.text(kDashboardDirTitle), findsOneWidget);
      double y(String id) => tester
          .getTopLeft(find.byKey(ValueKey<String>('dash-dir-row-$id')))
          .dy;
      expect(y('consultation'), lessThan(y('fibroscan')));
      expect(y('fibroscan'), lessThan(y('analyses')));
      expect(y('analyses'), lessThan(y(kDirNoneKey)));
      expect(y(kDirNoneKey), lessThan(y(kDirCustomKey)));
      expect(y(kDirCustomKey), lessThan(y(kDirRefundsKey)));
      expect(find.text('Приём'), findsOneWidget);
      expect(find.text(_som(4500)), findsOneWidget);
      expect(find.text('возвраты −${_som(400)}'), findsOneWidget);
      // Строка «без разбивки» — возврат, а не «0 сом» выручки.
      expect(find.text('−${_som(200)}'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('dash-dir-total'))).data,
        _som(7200),
      );
      expect(find.textContaining('«Поступило сегодня»'), findsOneWidget);
      expect(find.byKey(const ValueKey('dash-dir-excel')), findsOneWidget);

      // «7 дней» — тем же расчётом, без новых чтений.
      await tester.tap(find.text('$kDashboardWindowDays дней'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('dash-dir-total'))).data,
        _som(9900),
      );
      expect(reader.asked, hasLength(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('без права на прайс — словами, без строк и без запросов', (
      tester,
    ) async {
      _wide(tester);
      final reader = _Reader();
      await tester.pumpWidget(_card(_noPrice, reader));
      await tester.pumpAndSettle();
      expect(reader.asked, isEmpty);
      expect(find.textContaining('прайс скрыт правами'), findsOneWidget);
      expect(find.byKey(const ValueKey('dash-dir-total')), findsNothing);
      // Без строк выгружать нечего — и без права на выгрузку тоже.
      expect(find.byKey(const ValueKey('dash-dir-excel')), findsNothing);
      expect(find.text(_som(0)), findsNothing);
    });

    testWidgets('«Обновить» на дашборде перечитывает и прайс', (tester) async {
      // Иначе «прайс не загрузился» оставалось бы до перезахода на экран.
      _wide(tester);
      final reader = _Reader();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            ..._overrides(_director, reader),
            dashboardProvider.overrideWith(
              (ref) async => DashboardData(
                money: DashboardMoneyResult(money: _money()),
                newPatientsToday: 0,
                totalPatients: 0,
                analysesToday: 0,
                fibroscanToday: 0,
                visitsCountToday: 0,
                visitsByStatus: const <String, int>{},
                inventoryLowCount: 0,
                inventoryExpiryCount: 0,
              ),
            ),
          ],
          child: const MaterialApp(home: DashboardScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(reader.asked.where((a) => a.startsWith('services')), hasLength(1));
      await tester.tap(find.byTooltip('Обновить'));
      await tester.pumpAndSettle();
      expect(reader.asked.where((a) => a.startsWith('services')), hasLength(2));
      expect(
        reader.asked.where((a) => a.startsWith('referral_kinds')),
        hasLength(2),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('телефон: карточка без переполнения', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_card(_director, _Reader()));
      await tester.pumpAndSettle();
      expect(find.text('Фиброскан'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('адрес «Подробнее в «Доходах»»', () {
      expect(
        financeReportLocation(kReportIncome.id, view: kIncomeViewDirection),
        '/finance?report=income&view=direction',
      );
    });

    testWidgets('«Отчёты» из адреса открывают «Доходы» по направлениям', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(_reports(_director));
      await tester.pumpAndSettle();
      expect(find.text('Разрез: По направлениям'), findsOneWidget);
      expect(find.text('Фиброскан'), findsWidgets);
      expect(find.text('Все отчёты'), findsOneWidget);
    });
  });
}

// ── Экранная обвязка ──────────────────────────────────────────────────────

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _Reader implements ServiceKpiReader {
  final List<String> asked = <String>[];

  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async {
    asked.add('$collection@$clinicId');
    if (collection != 'services') return const <KpiDoc>[];
    return <KpiDoc>[
      for (final e in _catalog.entries)
        (
          id: e.key,
          data: <String, dynamic>{'name': e.key, 'referral': ?e.value},
        ),
    ];
  }
}

const AuthUser _director = AuthUser(
  id: 'u1',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: <String>[
    'dashboard.view',
    'payments.read',
    'services.read',
    'finance.view',
    'finance.export',
  ],
);

/// Видит деньги дашборда, но не прайс и не выгрузку.
const AuthUser _noPrice = AuthUser(
  id: 'u2',
  email: 'a@c.kg',
  fullName: 'Без прайса',
  permissions: <String>['dashboard.view', 'payments.read'],
);

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

List<Override> _overrides(AuthUser user, _Reader reader) => <Override>[
  authControllerProvider.overrideWith(() => _FakeAuth(user)),
  currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
  serviceKpiReaderProvider.overrideWithValue(reader),
  // Справочник тоже считается чтением: без права на прайс его не читают.
  allReferralKindsProvider.overrideWith((ref) async {
    reader.asked.add('referral_kinds@c1');
    return const ReferralKindsLoad(kinds: _kinds, standardFallback: false);
  }),
];

Widget _card(AuthUser user, _Reader reader) => ProviderScope(
  overrides: _overrides(user, reader),
  child: MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: DashboardDirectionsCard(money: _money()),
      ),
    ),
  ),
);

/// «Финансы → Отчёты» так, как их открывает адрес
/// `/finance?report=income&view=direction`.
Widget _reports(AuthUser user) {
  final now = DateTime.now();
  final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(<RawDoc>[
      (
        id: 'p1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'patient_id': 'pt1',
          'patient_name': 'Иванова Анна',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'service': 'Фиброскан',
              'service_id': 'fib',
              'price': 1200,
              'qty': 1,
            },
          ],
          'total': 1200,
          'method': 'cash',
          'status': 'paid',
          'day': DateRange.iso(now),
          'created_by': 'u1',
          'created_at': now,
        },
      ),
    ]),
    receivables: const ReceivablesRaw(invoices: RawSection.empty),
  );
  final load = mergeClinicLoads(
    <ClinicLoad>[buildClinicLoad(raw, range: range, today: now)],
    range: range,
    today: now,
  );
  final ledger = load.compute();
  return ProviderScope(
    overrides: <Override>[
      ..._overrides(user, _Reader()),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: FinanceReportsTab(
          initialReport: 'income',
          initialFilters: <String, String?>{'view': kIncomeViewDirection},
        ),
      ),
    ),
  );
}
