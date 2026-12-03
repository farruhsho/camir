import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/overview/comparison_card.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_data.dart';
import 'package:cadmir/features/finance/presentation/overview/time_charts.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Графики «Обзора» в общем наборе: каждое число на графике — из того же
/// расчёта, что таблица и карточки. Своих сумм у графиков нет: части
/// столбца складываются ровно в строку ledger, спарклайн — строки ledger
/// по порядку, а неизвестное — `null` (разрыв, «—»), а не ноль.

final DateRange _range = DateRange(
  DateTime(2026, 11, 28),
  DateTime(2026, 12, 3),
);
final DateTime _today = DateTime(2026, 12, 3, 15);

String _d(int month, int day) =>
    '2026-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

Payment _pay(
  String id,
  String day,
  num total, {
  String? invoiceId,
  String status = kPayPaid,
  String method = kPayCash,
  num? refundedAmount,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[
    PaymentItem(
      service: invoiceId == null ? 'Фиброскан' : 'Оплата по счёту',
      price: total,
      serviceId: invoiceId == null ? 'svc-fib' : null,
    ),
  ],
  total: total,
  method: method,
  status: status,
  day: day,
  invoiceId: invoiceId,
  refundedAmount: refundedAmount,
  createdBy: 'k1',
  createdAt: DateTime.parse('${day}T10:00:00'),
);

Invoice _inv(
  String id,
  String day,
  num total, {
  String status = kInvoiceOpen,
}) => Invoice(
  id: id,
  clinicId: 'c1',
  patientId: 'pt-$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[
    PaymentItem(service: 'Курс ПВТ', price: total, serviceId: 'svc-pvt'),
  ],
  total: total,
  status: status,
  day: day,
  createdBy: 'k1',
  createdAt: DateTime.parse('${day}T09:00:00'),
  cancelReason: status == kInvoiceCancelled ? 'Ошибка' : null,
);

CashExpense _exp(String id, String day, num amount, {bool voided = false}) =>
    CashExpense(
      id: id,
      clinicId: 'c1',
      amount: amount,
      category: 'Хозтовары',
      method: kPayCash,
      day: day,
      createdBy: 'k1',
      createdAt: DateTime.parse('${day}T12:00:00'),
      voided: voided,
      voidReason: voided ? 'Введён дважды' : null,
    );

LedgerInput _input({LedgerCompleteness? completeness}) => LedgerInput(
  range: _range,
  today: _today,
  payments: <Payment>[
    _pay('a', _d(11, 28), 2500),
    _pay('b', _d(11, 28), 1800, invoiceId: 'I0'),
    _pay('c', _d(11, 30), 4000, method: kPayCard),
    // Частичный возврат 500 из 3000 — по дню возврата, в «Поступило» платёж
    // входит целиком.
    _pay('d', _d(12, 2), 3000, refundedAmount: 500),
    _pay('e', _d(12, 3), 1200, invoiceId: 'I1'),
    _pay('f', _d(12, 3), 900),
  ],
  refunds: <PaymentRefund>[
    PaymentRefund(
      id: 'r1',
      clinicId: 'c1',
      paymentId: 'd',
      amount: 500,
      amounts: const MethodAmounts(cash: 500),
      reason: 'Отказ',
      refundDay: _d(12, 2),
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, 2, 14),
    ),
  ],
  invoices: <Invoice>[
    _inv('I1', _d(11, 29), 6000),
    _inv('I2', _d(12, 1), 2000),
    // Аннулированный счёт — не начисление.
    _inv('I3', _d(12, 1), 700, status: kInvoiceCancelled),
  ],
  expenses: <CashExpense>[
    _exp('x1', _d(11, 30), 300),
    // Погашенный расход — ни в столбцах, ни в результате.
    _exp('x2', _d(12, 1), 9999, voided: true),
    _exp('x3', _d(12, 2), 5200),
  ],
  completeness: completeness ?? const LedgerCompleteness(),
);

void main() {
  group('Поступления и начисления: части столбца = строка ledger', () {
    for (final g in <LedgerGroup>[LedgerGroup.day, LedgerGroup.week]) {
      test('по ${g.name}: прямые продажи + оплата долгов = «Поступило»', () {
        final l = FinanceLedger.compute(_input());
        num sumParts = 0;
        for (final b in l.buckets(g)) {
          final (direct, debt) = revenueParts(l, g, b, accrued: false);
          expect(direct! + debt!, b.received, reason: b.label);
          sumParts += direct + debt;
        }
        // И весь график — это итог карточки «Поступило».
        expect(sumParts, l.totals.receivedTotal);
      });

      test('по ${g.name}: продажи + счета в долг = «Начислено»', () {
        final l = FinanceLedger.compute(_input());
        num sumParts = 0;
        for (final b in l.buckets(g)) {
          final (sales, invoiced) = revenueParts(l, g, b, accrued: true);
          expect(sales! + invoiced!, b.accrued, reason: b.label);
          sumParts += sales + invoiced;
        }
        expect(sumParts, l.totals.accrued);
      });
    }

    test('оплата долга — во второй части, а не в прямых продажах', () {
      final l = FinanceLedger.compute(_input());
      final b = l
          .buckets(LedgerGroup.day)
          .firstWhere((x) => x.key == _d(11, 28));
      final (direct, debt) = revenueParts(
        l,
        LedgerGroup.day,
        b,
        accrued: false,
      );
      expect(direct, 2500);
      expect(debt, 1800);
    });

    test('платежи не загрузились — частей нет (null), а не нули', () {
      final l = FinanceLedger.compute(
        _input(completeness: const LedgerCompleteness(failed: {kSecPayments})),
      );
      for (final b in l.buckets(LedgerGroup.day)) {
        expect(revenueParts(l, LedgerGroup.day, b, accrued: false), (
          null,
          null,
        ));
      }
    });
  });

  group('Доходы, расходы и результат: расходящиеся столбцы', () {
    test('над нулём — чистые поступления, под нулём — расходы, точка — '
        'результат; суммы = итоги расчёта', () {
      final l = FinanceLedger.compute(_input());
      final slots = alignTimeSlots(l, null, LedgerGroup.day);
      final points = <FlowPoint>[
        for (final s in slots)
          FlowPoint(
            label: s.current.label,
            net: s.current.net,
            expenses: s.current.expenses,
            result: s.current.result,
          ),
      ];
      final cols = FlowColumnChart.columnsOf(points);
      num above = 0, below = 0, result = 0;
      for (var i = 0; i < cols.length; i++) {
        final c = cols[i];
        // Результат точки — ровно верх минус низ того же столбца.
        expect(c.aboveKnown - c.belowKnown, points[i].result);
        above += c.aboveKnown;
        below += c.belowKnown;
        result += points[i].result!;
      }
      final t = l.totals;
      expect(above - below, t.result);
      expect(result, t.result);
      // Погашенный расход 9 999 не попал никуда.
      expect(below, t.expensesTotal);
    });

    test('отрицательные чистые поступления рисуются вниз, а не пропадают', () {
      const p = FlowPoint(
        label: '02.12',
        net: -500,
        expenses: 200,
        result: -700,
      );
      final c = FlowColumnChart.columnsOf(<FlowPoint>[p]).single;
      expect(c.aboveKnown, 0);
      expect(c.below, <num?>[200, 500]);
      expect(c.aboveKnown - c.belowKnown, p.result);
    });

    test('расходы не загрузились — «неизвестно», а не ноль', () {
      final l = FinanceLedger.compute(
        _input(completeness: const LedgerCompleteness(failed: {kSecExpenses})),
      );
      final s = alignTimeSlots(l, null, LedgerGroup.day).first;
      final c = FlowColumnChart.columnsOf(<FlowPoint>[
        FlowPoint(
          label: s.current.label,
          net: s.current.net,
          expenses: s.current.expenses,
          result: s.current.result,
        ),
      ]).single;
      expect(c.belowUnknown, isTrue);
      expect(s.current.result, isNull);
    });
  });

  group('Спарклайны плиток', () {
    test('точки — строки ledger по порядку', () {
      final l = FinanceLedger.compute(_input());
      final buckets = l.buckets(defaultTimeGroup(l.range));
      expect(kpiSparkline(LedgerMetric.received, l), <num?>[
        for (final b in buckets) b.received,
      ]);
      expect(kpiSparkline(LedgerMetric.netReceipts, l), <num?>[
        for (final b in buckets) b.net,
      ]);
      expect(kpiSparkline(LedgerMetric.expenses, l), <num?>[
        for (final b in buckets) b.expenses,
      ]);
    });

    test('раздел не загрузился — разрыв линии (null), а не ноль', () {
      final l = FinanceLedger.compute(
        _input(completeness: const LedgerCompleteness(failed: {kSecExpenses})),
      );
      final s = kpiSparkline(LedgerMetric.expenses, l)!;
      expect(s, isNotEmpty);
      expect(s.every((v) => v == null), isTrue);
    });

    test('у величин «на сейчас» спарклайна нет', () {
      final l = FinanceLedger.compute(_input());
      expect(kpiSparkline(LedgerMetric.cashOnHand, l), isNull);
      expect(kpiSparkline(LedgerMetric.receivables, l), isNull);
      expect(kpiSparkline(LedgerMetric.averageCheck, l), isNull);
    });
  });

  group('«Ещё идёт»', () {
    test('помечена только строка с сегодняшним днём', () {
      final l = FinanceLedger.compute(_input());
      final days = l.buckets(LedgerGroup.day);
      expect(
        days.where((b) => isRunningBucket(b, _today)).map((b) => b.key),
        <String>[_d(12, 3)],
      );
      final weeks = l.buckets(LedgerGroup.week);
      expect(weeks.where((b) => isRunningBucket(b, _today)).length, 1);
      expect(isRunningBucket(weeks.last, _today), isTrue);
      // Сегодня неизвестно — ничего не помечаем.
      expect(days.any((b) => isRunningBucket(b, null)), isFalse);
    });
  });

  group('Прошлый период короче — словами', () {
    test('линия обрывается — сказано, сколько строк', () {
      final cur = FinanceLedger.compute(_input());
      final prev = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2026, 11, 26), DateTime(2026, 11, 27)),
          today: _today,
        ),
      );
      final slots = alignTimeSlots(cur, prev, LedgerGroup.day);
      expect(shorterPreviousNote(slots), contains('2 из 6'));
      expect(
        shorterPreviousNote(alignTimeSlots(cur, cur, LedgerGroup.day)),
        isNull,
      );
    });
  });

  // Проверка сверщика: подпись последнего результата ставилась на 22 px над
  // его точкой без оглядки на соседей — «+16,8 тыс» на снимке «Обзора»
  // лежала поверх соседнего столбца, чёрным по бирюзе.
  group('Доходы, расходы и результат: подписи', () {
    testWidgets('подпись последнего результата не ложится на столбцы и '
        'точки соседей', (tester) async {
      tester.view.physicalSize = const Size(800, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pts = <FlowPoint>[
        for (var i = 0; i < 19; i++)
          FlowPoint(label: '${i + 1}', net: 50000, expenses: 0, result: 50000),
        const FlowPoint(
          label: '20',
          net: 5000,
          expenses: 0,
          result: 5000,
          running: true,
        ),
      ];
      const width = 600.0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: FlowColumnChart(points: pts, onTap: (_, _) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Та же геометрия, что у виджета: ось 48 px (ширина ≥ 520), высота 260.
      const axisW = 48.0;
      final geo = ColumnGeometry.compute(
        columns: FlowColumnChart.columnsOf(pts),
        size: const Size(
          width - axisW,
          260 - ColumnChart.topPad - ColumnChart.axisBand,
        ),
        labels: ColumnLabels.none,
      );
      final origin =
          tester.getTopLeft(find.byType(FlowColumnChart)) +
          const Offset(axisW, ColumnChart.topPad);
      final label = tester.getRect(find.text('+5 тыс'));
      for (final m in geo.marks) {
        expect(
          m.rect.shift(origin).overlaps(label),
          isFalse,
          reason: 'подпись легла на столбец ${m.column}',
        );
      }
      for (var i = 0; i < pts.length - 1; i++) {
        final dot = Rect.fromCircle(
          center: origin + Offset(geo.x(i), geo.y(pts[i].result!)),
          radius: 6,
        );
        expect(
          dot.overlaps(label),
          isFalse,
          reason: "подпись на точке $i: $dot $label",
        );
      }
      expect(tester.takeException(), isNull);
    });
  });

  // Блок сравнения рисует строки по kComparedGroups, а kComparedMetrics
  // остался списком «что сравнивается»: показатель, дописанный только в
  // один из них, молча пропал бы из блока или из проверок.
  test('группы блока сравнения — ровно kComparedMetrics, без повторов', () {
    final grouped = <LedgerMetric>[
      for (final (_, metrics) in kComparedGroups) ...metrics,
    ];
    expect(grouped.toSet().length, grouped.length);
    expect(grouped.toSet(), kComparedMetrics.toSet());
  });

  // Проверка сверщика: прошлый период прочитан, но его платежи — нет. Линия
  // прошлого периода просто не рисовалась, а легенда и подзаголовок
  // по-прежнему обещали «линия — прошлый период»: пропажа без слов.
  testWidgets('платежи прошлого периода не загрузились — сказано словами', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cur = FinanceLedger.compute(_input());
    final prev = FinanceLedger.compute(
      LedgerInput(
        range: DateRange(DateTime(2026, 11, 22), DateTime(2026, 11, 27)),
        today: _today,
        completeness: const LedgerCompleteness(failed: <String>{kSecPayments}),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: <Widget>[
                RevenueTimeCard(
                  current: cur,
                  previous: prev,
                  periodLabel: 'период',
                  previousLabel: 'прошлый',
                  today: _today,
                ),
                PatientsTimeCard(
                  current: cur,
                  previous: prev,
                  periodLabel: 'период',
                  previousLabel: 'прошлый',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Прошлый период не загрузился'),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
  });
}
