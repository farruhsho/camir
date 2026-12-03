import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/operations_sheet.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_data.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_tab.dart';
import 'package:cadmir/features/finance/presentation/overview/time_charts.dart';
import 'package:cadmir/features/payments/data/open_shift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Обзор» на документах, прочитанных чистым загрузчиком (без Firebase):
/// карточки показывают ровно то, что посчитал `FinanceLedger`, нажатие на
/// столбец, сектор и строку рейтинга открывает расшифровку с той же суммой,
/// сбой раздела — словами, а не нулём.
///
/// Числа здесь — из тестовых ДОКУМЕНТОВ, а ожидания берутся из расчёта:
/// тест проверяет, что экран показывает расчёт, а не свои цифры.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _accountant = AuthUser(
  id: 'u9',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>['finance.view', 'payments.read', 'visits.read'],
);

/// Один день — один столбец на графике по времени.
final DateRange _day = DateRange(
  DateTime(2026, 11, 20),
  DateTime(2026, 11, 20),
);
final DateTime _today = DateTime(2026, 12, 3, 12);

RawDoc _pay(
  String id, {
  required num total,
  required String method,
  required String service,
  required String serviceId,
  required String performer,
  required String patient,
  String day = '2026-11-20',
  int hour = 10,
}) => (
  id: id,
  data: <String, dynamic>{
    'clinic_id': 'c1',
    'patient_id': 'pt-$id',
    'patient_name': patient,
    'items': <Map<String, dynamic>>[
      <String, dynamic>{
        'service': service,
        'service_id': serviceId,
        'price': total,
        'qty': 1,
        'performer_id': 'd-$serviceId',
        'performer_name': performer,
      },
    ],
    'total': total,
    'method': method,
    'status': 'paid',
    'day': day,
    'created_by': 'u1',
    'created_at': DateTime(2026, 11, 20, hour),
  },
);

FinanceLoad _load({
  DateRange? range,
  bool failExpenses = false,
  List<RawDoc>? payments,
}) {
  final r = range ?? _day;
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(
      payments ??
          <RawDoc>[
            _pay(
              'p1',
              total: 2500,
              method: 'cash',
              service: 'Фиброскан',
              serviceId: 'svc1',
              performer: 'Алиева А.',
              patient: 'Иванова Анна',
            ),
            _pay(
              'p2',
              total: 4000,
              method: 'card',
              service:
                  'Консультация гепатолога с разбором анализов и '
                  'назначением противовирусной терапии',
              serviceId: 'svc2',
              performer: 'Бекова Б.',
              patient: 'Петров Олег',
              hour: 11,
            ),
          ],
    ),
    invoices: RawSection.empty,
    expenses: failExpenses
        ? const RawSection.failed('нет связи')
        : RawSection(<RawDoc>[
            (
              id: 'e1',
              data: <String, dynamic>{
                'clinic_id': 'c1',
                'amount': 700,
                'category': 'Хозтовары',
                'method': 'cash',
                'day': '2026-11-20',
                'created_by': 'u1',
                'created_at': DateTime(2026, 11, 20, 12),
              },
            ),
          ]),
    receivables: ReceivablesRaw(
      invoices: RawSection(<RawDoc>[
        (
          id: 'i1',
          data: <String, dynamic>{
            'clinic_id': 'c1',
            'patient_id': 'pt-i1',
            'patient_name': 'Сидорова Мария',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{'service': 'УЗИ печени', 'price': 3000},
            ],
            'total': 3000,
            'status': 'open',
            'day': '2026-11-15',
          },
        ),
      ]),
      awaitingVisits: RawSection.empty,
    ),
  );
  return mergeClinicLoads(
    <ClinicLoad>[buildClinicLoad(raw, range: r, today: _today)],
    range: r,
    today: _today,
  );
}

Widget _app(
  FinanceLoad load, {
  FinanceLedger? previous,
  bool compare = false,
  DateRange? range,
}) {
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
      financePeriodProvider.overrideWith(
        (ref) => PeriodSelection.custom(range ?? _day),
      ),
      financeCompareProvider.overrideWith((ref) => compare),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => previous),
    ],
    child: const MaterialApp(home: Scaffold(body: FinanceOverviewTab())),
  );
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder _inCard(String metric, Finder f) => find.descendant(
  of: find.byKey(ValueKey<String>('kpi-$metric')),
  matching: f,
);

Finder _inSheet(Finder f) =>
    find.descendant(of: find.byType(OperationsView), matching: f);

Future<void> _scrollTo(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(
    f,
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Закрыть'));
  await tester.pumpAndSettle();
}

void main() {
  group('Карточки показателей', () {
    testWidgets('значения — из расчёта, нажатие — расшифровка той же суммы', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      final load = _load();
      final l = load.compute();
      await tester.pumpWidget(_app(load));
      await tester.pumpAndSettle();

      final t = l.totals;
      // Ожидания — из расчёта (документы: 2500 нал + 4000 карта, расход 700).
      expect(t.receivedTotal, 6500);
      for (final (metric, value) in <(String, num?)>[
        ('received', t.receivedTotal),
        ('expenses', t.expensesTotal),
        ('result', t.result),
        ('accrued', t.accrued),
        ('receivables', t.receivablesTotal),
        ('averageCheck', t.averageCheck),
      ]) {
        expect(
          _inCard(metric, find.text(financeMoney(value))),
          findsOneWidget,
          reason: metric,
        );
      }
      expect(_inCard('patients', find.text('2')), findsOneWidget);
      // Остаток за прошлый период — словами, а не нулём.
      expect(
        _inCard(
          'cashOnHand',
          find.text('считается только для периода, включающего сегодня'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey<String>('kpi-expenses')));
      await tester.pumpAndSettle();
      expect(_inSheet(find.text('Хозтовары')), findsOneWidget);
      expect(_inSheet(find.text('Иванова Анна')), findsNothing);
      expect(_inSheet(find.text(financeMoney(t.expensesTotal))), findsWidgets);
      await _closeSheet(tester);

      // Дебиторка — счёт с остатком и подпись «не выручка».
      await tester.tap(find.byKey(const ValueKey<String>('kpi-receivables')));
      await tester.pumpAndSettle();
      expect(find.text('Сидорова Мария'), findsOneWidget);
      expect(find.textContaining('Это не выручка'), findsOneWidget);
      await _closeSheet(tester);
    });

    testWidgets('главная цифра — «Чистые поступления» расчёта, нажатие — '
        'та же расшифровка', (tester) async {
      _size(tester, const Size(1400, 1000));
      final load = _load();
      final l = load.compute();
      await tester.pumpWidget(_app(load));
      await tester.pumpAndSettle();
      final hero = find.byKey(const ValueKey<String>('kpi-netReceipts'));
      expect(find.byType(KpiHeroCard), findsOneWidget);
      expect(
        find.descendant(
          of: hero,
          matching: find.text(financeMoney(l.totals.netReceipts)),
        ),
        findsOneWidget,
      );
      // Все двенадцать показателей на месте — главная цифра их не заменила.
      for (final s in kOverviewKpis) {
        expect(
          find.byKey(ValueKey<String>('kpi-${s.metric.name}')),
          findsOneWidget,
          reason: s.metric.name,
        );
      }
      await tester.tap(hero);
      await tester.pumpAndSettle();
      expect(_inSheet(find.text('Иванова Анна')), findsOneWidget);
      expect(_inSheet(find.text('Хозтовары')), findsNothing);
    });

    testWidgets('столбцы «Поступило» = строки расчёта; прошедший период не '
        '«ещё идёт»', (tester) async {
      _size(tester, const Size(1400, 1000));
      final load = _load();
      final l = load.compute();
      await tester.pumpWidget(_app(load));
      await tester.pumpAndSettle();
      final chart = tester.widget<ColumnChart>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('chart-revenue')),
          matching: find.byType(ColumnChart),
        ),
      );
      final sum = chart.columns.fold<num>(0, (s, c) => s + c.aboveKnown);
      expect(sum, l.totals.receivedTotal);
      // 20.11 при «сегодня» 03.12 — день закрыт, штриховки нет.
      expect(chart.columns.any((c) => c.running), isFalse);
    });

    testWidgets('касса закрыта — пересчёт при закрытии, а не «—» (C7)', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      final today = DateRange.day(DateTime.now());
      final raw = ClinicRaw(
        clinicId: 'c1',
        clinicName: 'Цадмир',
        openCash: const OpenCash(
          registerId: 'c1__main',
          register: CashRegister(
            id: 'c1__main',
            clinicId: 'c1',
            lastCounted: 12000,
            lastClosedShiftId: 'sLast',
          ),
        ),
        closedShift: RawSection(<RawDoc>[
          (
            id: 'sLast',
            data: <String, dynamic>{
              'clinic_id': 'c1',
              'day': '2026-12-02',
              'opening_amount': 1000,
              'counted_amount': 12000,
              'status': 'closed',
              'opened_at': DateTime(2026, 12, 2, 8),
              'closed_at': DateTime(2026, 12, 2, 18, 40),
            },
          ),
        ]),
        closedShiftAdjustments: RawSection.empty,
      );
      final load = mergeClinicLoads(
        <ClinicLoad>[buildClinicLoad(raw, range: today, today: DateTime.now())],
        range: today,
        today: DateTime.now(),
      );
      await tester.pumpWidget(_app(load, range: today));
      await tester.pumpAndSettle();
      expect(
        _inCard('cashOnHand', find.text(financeMoney(12000))),
        findsOneWidget,
      );
      expect(
        _inCard(
          'cashOnHand',
          find.textContaining('пересчитано при закрытии смены 02.12 18:40'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('сбой раздела — «не посчитано» словами, а не 0', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      await tester.pumpWidget(_app(_load(failExpenses: true)));
      await tester.pumpAndSettle();
      expect(_inCard('expenses', find.text('—')), findsOneWidget);
      expect(
        _inCard('expenses', find.textContaining('не посчитано')),
        findsOneWidget,
      );
      expect(_inCard('expenses', find.text(financeMoney(0))), findsNothing);
      expect(_inCard('result', find.text('—')), findsOneWidget);
      // Поступления не пострадали.
      expect(
        _inCard('received', find.text(financeMoney(6500))),
        findsOneWidget,
      );
      // График доходов и расходов не рисует пустые оси.
      final flow = find.byKey(const ValueKey<String>('chart-flow'));
      await _scrollTo(tester, flow);
      expect(
        find.descendant(of: flow, matching: find.byType(FlowColumnChart)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: flow,
          matching: find.textContaining('Не загрузились: Расходы'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('дельта к прошлому периоду — со знаком и процентом', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      final prevRange = PeriodSelection.custom(_day).previous;
      final previous = _load(
        range: prevRange,
        payments: <RawDoc>[
          _pay(
            'q1',
            total: 5000,
            method: 'cash',
            service: 'Фиброскан',
            serviceId: 'svc1',
            performer: 'Алиева А.',
            patient: 'Иванова Анна',
            day: prevRange.fromIso,
          ),
        ],
      ).compute();
      await tester.pumpWidget(_app(_load(), previous: previous, compare: true));
      await tester.pumpAndSettle();
      // 6500 против 5000: +1 500 (+30,0%), рост поступлений — хорошо.
      expect(
        _inCard(
          'received',
          find.text('${financeMoneySigned(1500)} (+30,0%) к прошлому'),
        ),
        findsOneWidget,
      );
      // Блок сравнения есть и показывает прошлое значение.
      final block = find.byKey(const ValueKey<String>('compare-block'));
      await _scrollTo(tester, block);
      expect(
        find.descendant(of: block, matching: find.text(financeMoney(5000))),
        findsWidgets,
      );
    });
  });

  group('Графики кликабельны', () {
    testWidgets('нажатие на столбец — расшифровка с той же суммой', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      final load = _load();
      final l = load.compute();
      await tester.pumpWidget(_app(load));
      await tester.pumpAndSettle();

      final bucket = l.buckets(LedgerGroup.day).single;
      final chart = find.descendant(
        of: find.byKey(const ValueKey<String>('chart-revenue')),
        matching: find.byType(ColumnChart),
      );
      expect(chart, findsOneWidget);
      final r = tester.getRect(chart);
      // Одна точка — один столбец по центру области построения (слева —
      // подписи оси шириной 48 px у широкого графика).
      const left = 48.0;
      await tester.tapAt(
        Offset(r.left + left + (r.width - left) / 2, r.top + r.height / 2),
      );
      await tester.pumpAndSettle();
      // Касание выбирает столбец и показывает подсказку с действием
      // «Подробнее ›» (ColumnChart): расшифровку открывает оно, а не первое
      // касание — раньше касание открывало её сразу.
      expect(find.text(ColumnChart.moreLabel), findsOneWidget);
      await tester.tap(find.text(ColumnChart.moreLabel));
      await tester.pumpAndSettle();
      expect(find.byType(OperationsView), findsOneWidget);
      expect(
        _inSheet(find.text('Поступило · ${bucket.label}')),
        findsOneWidget,
      );
      expect(_inSheet(find.text(financeMoney(bucket.received))), findsWidgets);
      expect(_inSheet(find.text('Иванова Анна')), findsOneWidget);
      expect(_inSheet(find.text('Петров Олег')), findsOneWidget);
      // Расход в столбец «Поступило» не входит — и в расшифровке его нет.
      expect(_inSheet(find.text('Хозтовары')), findsNothing);
      await _closeSheet(tester);

      // Таблицей — та же точка и та же расшифровка.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('chart-revenue')),
          matching: find.text('Таблица'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('chart-revenue')),
          matching: find.text(bucket.label),
        ),
      );
      await tester.pumpAndSettle();
      expect(_inSheet(find.text(financeMoney(bucket.received))), findsWidgets);
    });

    testWidgets('способ оплаты и строка рейтинга услуг — расшифровка', (
      tester,
    ) async {
      _size(tester, const Size(1400, 1000));
      final load = _load();
      final l = load.compute();
      await tester.pumpWidget(_app(load));
      await tester.pumpAndSettle();

      final card = l
          .buckets(LedgerGroup.method)
          .firstWhere((b) => b.key == 'card');
      final methods = find.byKey(const ValueKey<String>('chart-methods'));
      await tester.tap(
        find.descendant(of: methods, matching: find.text(card.label)),
      );
      await tester.pumpAndSettle();
      expect(_inSheet(find.text(financeMoney(card.received))), findsWidgets);
      expect(_inSheet(find.text('Петров Олег')), findsOneWidget);
      expect(_inSheet(find.text('Иванова Анна')), findsNothing);
      await _closeSheet(tester);

      // Длинное название услуги — с многоточием, нажатие — её операции.
      final services = find.byKey(const ValueKey<String>('chart-services'));
      await _scrollTo(tester, services);
      final svc = l
          .buckets(LedgerGroup.service)
          .firstWhere((b) => b.key == 'svc2');
      final label = find.descendant(
        of: services,
        matching: find.text(svc.label),
      );
      expect(tester.widget<Text>(label).overflow, TextOverflow.ellipsis);
      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(_inSheet(find.text(financeMoney(svc.accrued))), findsWidgets);
      expect(_inSheet(find.text('Петров Олег')), findsOneWidget);
    });
  });

  group('Раскладка', () {
    testWidgets('телефон — одна колонка, без переполнения', (tester) async {
      _size(tester, const Size(375, 812));
      await tester.pumpWidget(_app(_load()));
      await tester.pumpAndSettle();
      final revenue = tester.getRect(
        find.byKey(const ValueKey<String>('chart-revenue')),
      );
      final methods = tester.getRect(
        find.byKey(const ValueKey<String>('chart-methods')),
      );
      // Под графиком, а не рядом; и ничего не вылезает за экран.
      expect(methods.top, greaterThan(revenue.bottom));
      expect(revenue.right, lessThanOrEqualTo(375));
      // Карточки показателей — по две в ряд.
      final a = tester.getRect(
        find.byKey(const ValueKey<String>('kpi-accrued')),
      );
      final b = tester.getRect(
        find.byKey(const ValueKey<String>('kpi-received')),
      );
      expect(a.top, b.top);
      expect(tester.takeException(), isNull);
    });

    testWidgets('широкий экран — графики парами', (tester) async {
      _size(tester, const Size(1400, 1000));
      await tester.pumpWidget(_app(_load()));
      await tester.pumpAndSettle();
      final revenue = tester.getRect(
        find.byKey(const ValueKey<String>('chart-revenue')),
      );
      final methods = tester.getRect(
        find.byKey(const ValueKey<String>('chart-methods')),
      );
      expect(methods.left, greaterThan(revenue.right));
      expect(methods.top, revenue.top);
      expect(tester.takeException(), isNull);
    });
  });

  group('Чистая часть «Обзора»', () {
    test('шаг по умолчанию — по длине периода', () {
      DateRange days(int n) =>
          DateRange(DateTime(2026, 1, 1), DateTime(2026, 1, n));
      expect(defaultTimeGroup(days(1)), LedgerGroup.day);
      expect(defaultTimeGroup(days(31)), LedgerGroup.day);
      expect(
        defaultTimeGroup(DateRange(DateTime(2026, 1, 1), DateTime(2026, 3, 1))),
        LedgerGroup.week,
      );
      expect(
        defaultTimeGroup(
          DateRange(DateTime(2026, 1, 1), DateTime(2026, 12, 31)),
        ),
        LedgerGroup.month,
      );
      expect(
        defaultTimeGroup(DateRange(DateTime(2023, 1, 1), DateTime(2026, 1, 1))),
        LedgerGroup.year,
      );
    });

    test('рейтинг: топ + «Прочие» — сумма сохраняется, расшифровка та же', () {
      final docs = <RawDoc>[
        for (var i = 0; i < 12; i++)
          _pay(
            'p$i',
            total: 1000 + i * 100,
            method: 'cash',
            service: 'Услуга $i',
            serviceId: 's$i',
            performer: 'Врач $i',
            patient: 'Пациент $i',
          ),
      ];
      final l = _load(payments: docs).compute();
      final buckets = l.buckets(LedgerGroup.service);
      final chart = rankBuckets(buckets, value: (b) => b.accrued, top: 8);
      expect(chart.rows.length, 9);
      expect(chart.rows.last.isOthers, isTrue);
      expect(chart.rows.last.othersCount, 4);
      final sum = chart.rows.fold<num>(0, (s, r) => s + r.value);
      expect(sum, l.totals.accrued);
      // «Прочие» раскрываются в операции именно свёрнутых услуг.
      final drill = drillRankedRow(l, LedgerGroup.service, chart.rows.last);
      expect(drill.accrued, chart.rows.last.value);
      expect(drill.count, 4);
      // По убыванию: самая дорогая — первой.
      expect(chart.rows.first.label, 'Услуга 11');
      // Без ограничения — все строки.
      expect(
        rankBuckets(buckets, value: (b) => b.accrued, top: null).rows.length,
        12,
      );
    });

    test('рейтинг: значение не посчитано — сбой, а не пустота', () {
      final l = _load(failExpenses: true).compute();
      final chart = rankBuckets(
        l.buckets(LedgerGroup.expenseCategory),
        value: (b) => b.expenses,
      );
      expect(chart.failed || chart.isEmpty, isTrue);
      final flow = l.buckets(LedgerGroup.day).single;
      expect(flow.expenses, isNull);
      expect(flow.result, isNull);
    });

    test('отбор операций не пересчитывает суммы', () {
      final l = _load().compute();
      final day = l.buckets(LedgerGroup.day).single;
      final all = l.drill(LedgerGroup.day, day.key);
      final income = filterDrill(all, opIncome);
      expect(income.received, day.received);
      expect(income.expenses, 0);
      expect(filterDrill(all, opExpense).expenses, day.expenses);
      expect(
        income.operations.every((o) => o.type != LedgerOpType.expense),
        isTrue,
      );
    });

    test('ось: красивый шаг и короткие суммы', () {
      expect(niceStep(6500), 2000);
      expect(niceStep(1000), 250);
      expect(niceStep(0), 1);
      expect(compactSom(0), '0');
      expect(compactSom(900), '900');
      expect(compactSom(12000), '12 тыс');
      expect(compactSom(1500000), '1,5 млн');
      expect(compactSom(-2500), '−2,5 тыс');
    });

    test('дельта словами и смысловой тон', () {
      final received = kOverviewKpis.firstWhere(
        (s) => s.metric == LedgerMetric.received,
      );
      final expenses = kOverviewKpis.firstWhere(
        (s) => s.metric == LedgerMetric.expenses,
      );
      expect(kpiTone(received.trend, 100), KpiTone.good);
      expect(kpiTone(expenses.trend, 100), KpiTone.bad);
      expect(kpiTone(expenses.trend, -100), KpiTone.good);
      expect(
        kpiDeltaText(received, const LedgerDelta(null, 100)),
        'нет данных для сравнения',
      );
      expect(
        kpiDeltaText(received, const LedgerDelta(100, 0)),
        '${financeMoneySigned(100)} к прошлому (было 0)',
      );
      expect(
        kpiDeltaText(received, const LedgerDelta(100, 100)),
        'без изменений к прошлому',
      );
    });
  });
}
