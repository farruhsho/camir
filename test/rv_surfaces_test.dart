import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/dashboard/data/dashboard_repository.dart';
import 'package:cadmir/features/dashboard/presentation/dashboard_screen.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/data/reports_repository.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/reports/presentation/reports_screen.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Старые «Отчёты» и дашборд в общем наборе графиков: каждое число на мосту,
/// рейтинге, полосе статусов и столбцах — из того же расчёта, что итоги;
/// части складываются в итог; неизвестное — словами, а не нулём.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _user = AuthUser(
  id: 'dir',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: <String>[
    'reports.view',
    'dashboard.view',
    'payments.read',
    'visits.read',
  ],
);

final DateRange _range = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));

Payment _pay(
  String id,
  List<PaymentItem> items, {
  String day = '2026-08-10',
  num? refundedAmount,
  String method = kPayCash,
}) => Payment(
  id: id,
  patientName: 'Пациент $id',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: method,
  status: kPayPaid,
  day: day,
  refundedAmount: refundedAmount,
);

LedgerInput _money({Set<String> failed = const <String>{}}) => LedgerInput(
  range: _range,
  today: DateTime(2026, 9, 1),
  payments: <Payment>[
    _pay('a', const <PaymentItem>[
      PaymentItem(service: 'Фиброскан', price: 2500, serviceId: 'svc-fib'),
    ]),
    _pay('b', const <PaymentItem>[
      PaymentItem(service: 'Консультация', price: 1500, serviceId: 'svc-c'),
      // Своя услуга — без ссылки на прайс.
      PaymentItem(service: 'Своя услуга', price: 700),
    ], method: kPayCard),
    // Частичный возврат 400 из 3000 — «Возвраты без разбивки».
    _pay(
      'c',
      const <PaymentItem>[
        PaymentItem(service: 'Фиброскан', price: 3000, serviceId: 'svc-fib'),
      ],
      day: '2026-08-12',
      refundedAmount: 400,
    ),
  ],
  refunds: <PaymentRefund>[
    PaymentRefund(
      id: 'r1',
      clinicId: 'c1',
      paymentId: 'c',
      amount: 400,
      amounts: const MethodAmounts(cash: 400),
      reason: 'Отказ',
      refundDay: '2026-08-13',
      createdBy: 'k1',
      createdAt: DateTime(2026, 8, 13, 12),
    ),
  ],
  expenses: <CashExpense>[
    const CashExpense(
      id: 'e1',
      amount: 900,
      category: 'Хозтовары',
      method: kPayCash,
      day: '2026-08-11',
    ),
    // Погашенный — ни в мосте, ни в рейтинге.
    const CashExpense(
      id: 'e2',
      amount: 5000,
      category: 'Аренда',
      method: kPayCash,
      day: '2026-08-11',
      voided: true,
      voidReason: 'Введён дважды',
    ),
  ],
  completeness: LedgerCompleteness(failed: failed),
);

PeriodReport _report({
  Set<String> failed = const <String>{},
  List<Visit> visits = const <Visit>[],
  Set<String> failedSections = const <String>{},
  Set<String> truncatedSections = const <String>{},
}) => buildPeriodReport(
  range: _range,
  money: _money(failed: failed),
  visits: visits,
  failedSections: failedSections,
  truncatedSections: truncatedSections,
);

Visit _visit(String id, String status) => Visit(
  id: id,
  mrn: '1',
  patientName: 'Иванов',
  birthYear: 1980,
  status: status,
  day: '2026-08-10',
);

Widget _reportsApp(PeriodReport r) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_user)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    periodReportProvider.overrideWith((ref, range) async => r),
  ],
  child: const MaterialApp(home: ReportsScreen()),
);

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('Старые «Отчёты»: рейтинги без потерь', () {
    test('рейтинг услуг + «Не разложено» = Начислено; «Возвраты без '
        'разбивки» — отдельно', () {
      final r = _report();
      final split = reportRankSplit(r.byService, money: true);
      final sum = <ReportLine>[
        ...split.ranked,
        ...split.residual,
      ].fold<num>(0, (s, l) => s + (l.amount ?? 0));
      expect(sum, r.accrued);
      expect(split.ranked.map((l) => l.key), isNot(contains(kUnlinkedKey)));
      expect(
        split.ranked.map((l) => l.key),
        isNot(contains(kUnallocatedRefundKey)),
      );
      // Своя услуга — строкой под рейтингом, на свою сумму.
      expect(
        split.residual.firstWhere((l) => l.key == kUnlinkedKey).amount,
        700,
      );
      // По убыванию.
      final values = split.ranked.map((l) => l.amount!).toList();
      expect(values, List<num>.of(values)..sort((a, b) => b.compareTo(a)));
    });

    test('расходы по статьям: погашенный расход не попал в рейтинг', () {
      final r = _report();
      final split = reportRankSplit(r.expensesByCategory, money: true);
      final sum = split.ranked.fold<num>(0, (s, l) => s + (l.amount ?? 0));
      expect(sum, r.expenses);
      expect(sum, 900);
    });

    test('статусы — в порядке работы, а не по числу', () {
      const lines = <ReportLine>[
        ReportLine(key: kVisitDone, label: 'Завершён', count: 30),
        ReportLine(key: kVisitNoShow, label: 'Не явился', count: 2),
        ReportLine(key: kVisitAwaitingPayment, label: 'Ожидает', count: 3),
        ReportLine(key: 'weird', label: 'weird', count: 1),
      ];
      expect(
        orderByWorkflow(lines, kVisitReportWorkflow).map((l) => l.key),
        <String>[kVisitAwaitingPayment, kVisitDone, kVisitNoShow, 'weird'],
      );
      expect(
        orderByWorkflow(const <ReportLine>[
          ReportLine(key: kOrderResulted, label: 'Результат', count: 9),
          ReportLine(key: kOrderOrdered, label: 'Назначено', count: 1),
        ], kOrderReportWorkflow).first.key,
        kOrderOrdered,
      );
    });
  });

  group('Старые «Отчёты»: экран', () {
    for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
      testWidgets('мост — числа расчёта, главная цифра — результат — '
          '${size.width.toInt()} px', (tester) async {
        _size(tester, size);
        final r = _report();
        await tester.pumpWidget(_reportsApp(r));
        await tester.pumpAndSettle();
        final bridge = tester.widget<WaterfallRows>(find.byType(WaterfallRows));
        expect(bridge.steps.map((s) => s.value), <num?>[
          r.received,
          r.refunds,
          r.expenses,
          r.result,
        ]);
        // Мост сходится: поступило − возвраты − расходы = результат.
        expect(r.received! - r.refunds! - r.expenses!, r.result);
        final hero = tester.widget<HeroFigureTile>(find.byType(HeroFigureTile));
        expect(hero.value, r.result);
        expect(hero.label, 'Результат (кассовый)');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('расходы не загрузились — шаг «—», а не 0; результат «не '
        'посчитано»', (tester) async {
      _size(tester, const Size(1400, 900));
      final r = _report(failed: <String>{kSecExpenses});
      await tester.pumpWidget(_reportsApp(r));
      await tester.pumpAndSettle();
      final bridge = tester.widget<WaterfallRows>(find.byType(WaterfallRows));
      expect(bridge.steps[2].value, isNull);
      expect(bridge.steps[3].value, isNull);
      expect(find.textContaining('Не посчитано: Расходы'), findsOneWidget);
      expect(
        tester.widget<HeroFigureTile>(find.byType(HeroFigureTile)).value,
        isNull,
      );
      expect(find.text('не посчитано'), findsWidgets);
    });

    // Проверка сверщика: полоса статусов писала «всего N» и по усечённой
    // выборке (потолок kPeriodScanCeiling) — правдоподобный итог, которого
    // нет; упавший раздел приёмов молча убирал карточку.
    testWidgets('приёмы усечены — «не менее N», а не «всего N»', (
      tester,
    ) async {
      _size(tester, const Size(1400, 900));
      final r = _report(
        visits: <Visit>[
          _visit('v1', kVisitDone),
          _visit('v2', kVisitDone),
          _visit('v3', kVisitAwaitingPayment),
        ],
        truncatedSections: const <String>{ReportsRepository.sVisits},
      );
      await tester.pumpWidget(_reportsApp(r));
      await tester.pumpAndSettle();
      expect(find.textContaining('всего 3'), findsNothing);
      expect(find.textContaining('не менее 3'), findsOneWidget);
      expect(
        find.textContaining('Загружены не все приёмы'),
        findsOneWidget,
        reason: 'усечение — словами на самой карточке',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('приёмы не загрузились — карточка говорит это, а не '
        'пропадает', (tester) async {
      _size(tester, const Size(1400, 900));
      final r = _report(
        failedSections: const <String>{ReportsRepository.sVisits},
      );
      await tester.pumpWidget(_reportsApp(r));
      await tester.pumpAndSettle();
      expect(find.text('Приёмы по статусам'), findsOneWidget);
      expect(find.byType(ChartStateMessage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('расходы усечены — рейтинг статей говорит «не меньше»', (
      tester,
    ) async {
      _size(tester, const Size(1400, 900));
      final r = buildPeriodReport(
        range: _range,
        money: LedgerInput(
          range: _range,
          today: DateTime(2026, 9, 1),
          expenses: _money().expenses,
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecExpenses},
          ),
        ),
        visits: const <Visit>[],
      );
      await tester.pumpWidget(_reportsApp(r));
      await tester.pumpAndSettle();
      final card = find.ancestor(
        of: find.text('Расходы по статьям'),
        matching: find.byType(ChartCard),
      );
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining('суммы не меньше показанных'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Маржа по услугам', () {
    ServiceMargin m(String name, num revenue, num cost, {int unpriced = 0}) =>
        ServiceMargin(
          serviceId: name,
          serviceName: name,
          count: 1,
          revenue: revenue,
          cost: ServiceCost(
            serviceId: name,
            knownCost: cost,
            pricedLines: 1,
            unpricedLines: unpriced,
            totalLines: 1 + unpriced,
          ),
        );

    testWidgets('по убыванию; убыток — словом и влево; неполная с/с — '
        'пометкой; охват — штриховкой «не посчитано»', (tester) async {
      _size(tester, const Size(900, 700));
      final rows = <ServiceMargin>[
        m('ОАК', 400, 100),
        m('Капельница', 500, 900),
        m('Фиброскан', 2000, 300, unpriced: 1),
      ];
      expect(MarginBars.ordered(rows).map((x) => x.serviceName), <String>[
        'Фиброскан',
        'ОАК',
        'Капельница',
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: <Widget>[
                const CoverageMeter(covered: 2900, uncovered: 1100),
                MarginBars(margins: rows),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('убыток'), findsOneWidget);
      expect(find.text('с/с неполная'), findsOneWidget);
      expect(find.textContaining('без норм — не посчитано'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Дашборд', () {
    DashboardMoney money() {
      final now = DateTime.now();
      final today = DateRange.iso(now);
      final yesterday = DateRange.iso(now.subtract(const Duration(days: 1)));
      return dashboardMoneyOf(
        LedgerInput(
          range: dashboardWindow(now),
          today: now,
          payments: <Payment>[
            _pay('t1', const <PaymentItem>[
              PaymentItem(service: 'Фиброскан', price: 2500),
            ], day: today),
            _pay(
              'y1',
              const <PaymentItem>[PaymentItem(service: 'ОАК', price: 800)],
              day: yesterday,
              method: kPayCard,
            ),
          ],
        ),
        now: now,
      );
    }

    Widget app(DashboardData d) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_user)),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(null),
        ),
        dashboardProvider.overrideWith((ref) async => d),
      ],
      child: const MaterialApp(home: DashboardScreen()),
    );

    for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
      testWidgets('столбцы 7 дней = строки расчёта, сегодня «ещё идёт»; '
          'полоса приёмов = «Приёмов» — ${size.width.toInt()} px', (
        tester,
      ) async {
        _size(tester, size);
        final m = money();
        await tester.pumpWidget(
          app(
            DashboardData(
              money: DashboardMoneyResult(money: m),
              newPatientsToday: 1,
              totalPatients: 10,
              analysesToday: 0,
              fibroscanToday: 0,
              visitsCountToday: 9,
              visitsByStatus: const <String, int>{
                kVisitDone: 4,
                kVisitAwaitingPayment: 3,
                kVisitCancelled: 1,
                kVisitNoShow: 1,
              },
              inventoryLowCount: 0,
              inventoryExpiryCount: 0,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final chart = tester.widget<ColumnChart>(find.byType(ColumnChart));
        expect(chart.columns.length, m.days.length);
        for (var i = 0; i < m.days.length; i++) {
          expect(chart.columns[i].above, <num?>[m.days[i].received]);
          expect(chart.columns[i].below, <num?>[m.days[i].refunds]);
        }
        expect(chart.columns.last.running, isTrue);
        expect(chart.columns.where((c) => c.running).length, 1);
        // Полоса приёмов: части — все статусы, их сумма = «Приёмов».
        final visits = tester
            .widgetList<SegmentedBar>(find.byType(SegmentedBar))
            .firstWhere((b) => b.tall);
        expect(visits.segments.fold<num>(0, (s, x) => s + (x.value ?? 0)), 9);
        expect(
          visits.segments.map((s) => s.label),
          containsAllInOrder(<String>[
            'Ожидает оплаты',
            'Завершён',
            'Отменён',
            'Не явился',
          ]),
        );
        expect(tester.takeException(), isNull);
      });
    }

    // Проверка сверщика: «ещё идёт» искался по DateTime.now() экрана, а не
    // по дню, на который посчитаны деньги. Данные, загруженные в 23:59 и
    // перерисованные после полуночи, теряли штриховку у «сегодня» — а
    // тесты выше проходили, только пока их «сегодня» совпадало с часами.
    testWidgets('«ещё идёт» — день расчёта, а не часы экрана', (tester) async {
      _size(tester, const Size(1400, 900));
      final day = DateTime(2026, 8, 20, 15);
      final m = dashboardMoneyOf(
        LedgerInput(
          range: dashboardWindow(day),
          today: day,
          payments: <Payment>[
            _pay('t1', const <PaymentItem>[
              PaymentItem(service: 'Фиброскан', price: 2500),
            ], day: '2026-08-20'),
          ],
        ),
        now: day,
      );
      await tester.pumpWidget(
        app(
          DashboardData(
            money: DashboardMoneyResult(money: m),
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
      );
      await tester.pumpAndSettle();
      final chart = tester.widget<ColumnChart>(find.byType(ColumnChart));
      expect(chart.columns.last.running, isTrue);
      expect(chart.columns.where((c) => c.running).length, 1);
    });

    // Проверка сверщика: подписаны только максимум и сегодня, остальные пять
    // дней читались лишь из подсказки — а подсказку на телефоне не увидишь,
    // не зная, что она есть. Правило набора: у графика есть таблица.
    for (final size in <Size>[const Size(375, 1400), const Size(1400, 1400)]) {
      testWidgets('«Поступления за 7 дней» — переключатель «Таблица» с каждым '
          'днём — ${size.width.toInt()} px', (tester) async {
        _size(tester, size);
        final m = money();
        await tester.pumpWidget(
          app(
            DashboardData(
              money: DashboardMoneyResult(money: m),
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
        );
        await tester.pumpAndSettle();
        // Вчерашние 800 сом — не максимум и не сегодня: на графике не подписаны.
        expect(find.text('800 сом'), findsNothing);
        await tester.tap(find.text('Таблица'));
        await tester.pumpAndSettle();
        expect(find.byType(ColumnChart), findsNothing);
        expect(find.text('800 сом'), findsOneWidget);
        // Строк — столько же, сколько дней расчёта.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('dash-day-row-'),
          ),
          findsNWidgets(m.days.length),
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
