import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/audit/data/audit_repository.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart'
    show KpiSourceState;
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_income_direction.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

/// C6: у каждого из 15 отчётов — фильтры и группировка, а подытоги групп
/// складываются в итог без двойного счёта (смешанная оплата, возвраты).
///
/// ЗАЧЕМ. У семи отчётов группировки не было вовсе, у «По клиникам» и «По
/// кассирам» — ни одного фильтра: бухгалтер выгружал Excel и сводил руками,
/// то есть уже вне системы и без пометок о неполноте. Новые разрезы
/// («способ × вид операции», «врач × услуга», «кассир × смена») делят
/// операции на доли — и именно здесь легко сложить смешанный чек дважды.

// ── Период 01.12–14.12.2026 (две недели), «сегодня» — 14.12 ──────────────

final DateRange _range = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 14),
);
final DateTime _today = DateTime(2026, 12, 14, 18);

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _item(String service, num price, {String? svc, String? doc}) =>
    PaymentItem(
      service: service,
      price: price,
      serviceId: svc,
      performerId: doc,
      performerName: doc == null ? null : 'Врач $doc',
    );

Payment _pay(
  String id,
  int day,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  List<PaymentItem>? items,
  String status = kPayPaid,
  String? invoiceId,
  String? shiftId,
  num? refundedAmount,
  int? refundDay,
  String by = 'k1',
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: items ?? <PaymentItem>[_item('Оплата по счёту', total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: _d(day),
  invoiceId: invoiceId,
  shiftId: shiftId,
  refundShiftId: refundDay == null ? null : shiftId,
  refundDay: refundDay == null ? null : _d(refundDay),
  refundedAmount: refundedAmount,
  createdBy: by,
  createdAt: _at(day),
  refundedAt: refundDay == null ? null : _at(refundDay, 13),
  refundedBy: refundDay == null ? null : by,
  refundReason: refundDay == null ? null : 'Отказ',
);

final List<Payment> _payments = <Payment>[
  // Смешанная: 500 наличными + 1000 картой; две строки — два врача.
  _pay(
    'P1',
    2,
    1500,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 500, kPayCard: 1000},
    shiftId: 's1',
    items: <PaymentItem>[
      _item('Фиброскан', 1000, svc: 'fib', doc: 'd1'),
      _item('Консультация', 500, svc: 'cons', doc: 'd2'),
    ],
  ),
  // Сумма чека больше суммы строк: остаток 100 — «не разложено».
  _pay(
    'P2',
    3,
    900,
    shiftId: 's1',
    items: <PaymentItem>[_item('Консультация', 800, svc: 'cons', doc: 'd1')],
  ),
  // Оплата долга по счёту I1 (переводом).
  _pay('P3', 4, 2000, method: kPayTransfer, invoiceId: 'I1', shiftId: 's1'),
  // Старый полный возврат (без документа возврата) 09.12.
  _pay(
    'P4',
    8,
    600,
    status: kPayRefunded,
    shiftId: 's2',
    refundDay: 9,
    by: 'k2',
    items: <PaymentItem>[_item('УЗИ', 600, svc: 'uzi', doc: 'd2')],
  ),
  // Частичный возврат новой схемы: 300 из 1200 картой.
  _pay(
    'P5',
    10,
    1200,
    method: kPayCard,
    shiftId: 's2',
    refundedAmount: 300,
    by: 'k2',
    items: <PaymentItem>[_item('Пакет', 1200, svc: 'pack', doc: 'd1')],
  ),
  // Ещё одна смешанная во второй неделе, второй кассир.
  _pay(
    'P6',
    11,
    1000,
    method: kPayMixed,
    splits: <String, num>{kPayCash: 400, kPayTransfer: 600},
    shiftId: 's2',
    by: 'k2',
    items: <PaymentItem>[_item('Фиброскан', 1000, svc: 'fib', doc: 'd2')],
  ),
];

final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P5',
    amount: 300,
    amounts: const MethodAmounts(card: 300),
    reason: 'Часть пакета не оказана',
    refundDay: _d(12),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(12, 14),
  ),
];

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'pI1',
    patientName: 'Пациент I1',
    items: <PaymentItem>[_item('Фиброскан', 5000, svc: 'fib', doc: 'd1')],
    total: 5000,
    status: kInvoiceOpen,
    day: _d(1),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(1, 10),
  ),
];

final List<CashExpense> _expenses = <CashExpense>[
  CashExpense(
    id: 'E1',
    clinicId: 'c1',
    amount: 150,
    category: 'Хозтовары',
    method: kPayCash,
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 15),
  ),
  CashExpense(
    id: 'E2',
    clinicId: 'c1',
    amount: 999,
    category: 'Аренда',
    method: kPayCash,
    day: _d(3),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(3, 16),
    voided: true,
    voidReason: 'Введён дважды',
  ),
];

final List<CashWithdrawal> _withdrawals = <CashWithdrawal>[
  CashWithdrawal(
    id: 'W1',
    clinicId: 'c1',
    amount: 200,
    reason: 'Инкассация',
    day: _d(11),
    shiftId: 's2',
    createdBy: 'k2',
    createdAt: _at(11, 16),
  ),
];

final List<CashAdjustment> _adjustments = <CashAdjustment>[
  CashAdjustment(
    id: 'A1',
    clinicId: 'c1',
    type: kAdjDeposit,
    amount: 500,
    method: kPayCash,
    reason: 'Размен',
    day: _d(1),
    shiftId: 's1',
    createdBy: 'k1',
    createdAt: _at(1, 9),
  ),
];

CashShift _shift(String id, int day, {int? closeDay, String by = 'k1'}) =>
    CashShift(
      id: id,
      day: _d(day),
      openedAt: _at(day, 8),
      openedBy: by,
      closedAt: closeDay == null ? null : _at(closeDay, 20),
      closedBy: closeDay == null ? null : by,
      openingAmount: 0,
      status: closeDay == null ? kShiftOpen : kShiftClosed,
    );

final CashShift _s1 = _shift('s1', 1, closeDay: 4);
final CashShift _s2 = _shift('s2', 8, by: 'k2');

ReportContext _ctx() {
  final input = LedgerInput(
    range: _range,
    today: _today,
    payments: _payments,
    refundedPayments: _payments.where((p) => p.isRefunded).toList(),
    refunds: _refunds,
    invoices: _invoices,
    expenses: _expenses,
    withdrawals: _withdrawals,
    adjustments: _adjustments,
    shifts: <CashShift>[_s1, _s2],
    openShift: _s2,
    receivables: ReceivablesSnapshot(
      invoices: _invoices,
      payments: _payments.where((p) => p.invoiceId != null).toList(),
    ),
    staffNames: const <String, String>{
      'k1': 'Кассир Первая',
      'k2': 'Кассир Вторая',
    },
    clinicNames: const <String, String>{'c1': 'Цадмир'},
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 14.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
    audit: const AuditPage(entries: [], truncated: false),
    // Прайс с направлениями — чтобы «каждый разрез каждого отчёта» ниже
    // проверял и «Доходы → По направлениям» на настоящих строках (без
    // прайса разрез пуст и проверять в нём нечего). «uzi» в прайсе нет.
    directions: const DirectionSources(
      catalog: KpiSourceState.loaded,
      serviceReferrals: <String, String?>{
        'fib': 'fibroscan',
        'cons': 'consultation',
        'pack': null,
      },
      kindsState: KpiSourceState.loaded,
    ),
  );
}

ReportTable _table(
  ReportContext ctx,
  ReportDefinition def, [
  Map<String, String?> filters = const <String, String?>{},
  String? groupKey,
]) => buildReportTable(
  buildReport(def, ctx, filters),
  ReportViewState(groupKey: groupKey),
);

/// Подытоги групп: подпись группы → итоги.
Map<String, ReportTotals> _subtotals(ReportTable t) => <String, ReportTotals>{
  for (final l in t.lines)
    if (l.kind == ReportLineKind.subtotal) l.label!: l.totals!,
};

void main() {
  final ctx = _ctx();
  final totals = ctx.totals;

  test('фикстура: показатели ledger', () {
    expect(totals.receivedTotal, 1500 + 900 + 2000 + 600 + 1200 + 1000);
    expect(
      totals.received,
      const MethodAmounts(
        cash: 500 + 900 + 600 + 400,
        card: 2200,
        transfer: 2600,
      ),
    );
    expect(totals.refundsTotal, 600 + 300);
    expect(totals.debtCollected, 2000);
  });

  group('у каждого из 15 отчётов есть фильтры и группировка', () {
    for (final def in kFinanceReports) {
      test(def.fullTitle, () {
        final filters = def.filtersOf(ctx);
        expect(filters, isNotEmpty, reason: 'нет ни одного фильтра');
        // Группировка — хотя бы в одном разрезе отчёта.
        final variants = <Map<String, String?>>[
          const <String, String?>{},
          for (final f in filters)
            if (f.isChoice)
              for (final o in f.options) <String, String?>{f.key: o.value},
        ];
        final groupable = <String>{
          for (final v in variants)
            for (final c in buildReport(def, ctx, v).columns)
              if (c.groupable) c.key,
        };
        expect(groupable, isNotEmpty, reason: 'нет группировки');
      });
    }
  });

  test('отчёты 11 и 12: отбор способа оплаты и вида операции', () {
    final ids = <String>{for (final f in kReportClinics.filtersOf(ctx)) f.key};
    expect(ids, containsAll(<String>['view', 'method', 'type', 'staff']));
    final ids12 = <String>{
      for (final f in kReportCashiers.filtersOf(ctx)) f.key,
    };
    expect(ids12, containsAll(<String>['view', 'method', 'type']));
  });

  group('подытоги групп = итог, без двойного счёта', () {
    // Каждый разрез × каждая группируемая колонка: сумма подытогов по
    // каждой суммируемой графе равна общему итогу. Смешанный чек, деленный
    // по способам, и возврат, отнесённый к паре, здесь сложились бы дважды.
    for (final def in kFinanceReports) {
      if (def.id == kReportAudit.id) continue;
      final filters = def.filtersOf(ctx);
      final variants = <Map<String, String?>>[
        const <String, String?>{},
        for (final f in filters)
          if (f.isChoice)
            for (final o in f.options) <String, String?>{f.key: o.value},
      ];
      for (final v in variants) {
        final data = buildReport(def, ctx, v);
        for (final g in data.columns.where((c) => c.groupable)) {
          test('${def.fullTitle} $v по «${g.label}»', () {
            final t = buildReportTable(data, ReportViewState(groupKey: g.key));
            expect(t.groupColumn?.key, g.key);
            final subs = _subtotals(t);
            expect(subs, isNotEmpty);
            for (final c in t.columns.where((c) => c.summable)) {
              final total = t.totals[c.key];
              if (total == null) continue;
              final sum = subs.values.fold<num>(
                0,
                (s, x) => s + (x[c.key] ?? 0),
              );
              expect(
                sum,
                moreOrLessEquals(total.toDouble(), epsilon: .005),
                reason: c.key,
              );
            }
            // Колонка «только для группировки» в показ не идёт.
            if (g.groupOnly) {
              expect(t.columns.any((c) => c.key == g.key), isFalse);
            }
          });
        }
      }
    }
  });

  group('6. По способам: способ × вид операции', () {
    test('по виду: оплаты, оплаты долгов, возвраты — как в ledger', () {
      final t = _table(ctx, kReportMethods, <String, String?>{
        'view': 'type',
      }, 'kind');
      final subs = _subtotals(t);
      expect(subs['Оплата']!['received'], 1500 + 900 + 600 + 1200 + 1000);
      expect(subs['Оплата долга']!['received'], 2000);
      expect(subs['Возврат']!['refunds'], totals.refundsTotal);
      // У пары «… × Возврат» графы «Поступило» нет: неприменимо, а не 0.
      final refundRow = t.rows.firstWhere((r) => r.id == '$kPayCash|refund');
      expect(refundRow.applies('received'), isFalse);
      expect(refundRow['net'], -600);
    });

    test('по способу: смешанный чек разложен, а не задвоен', () {
      final t = _table(ctx, kReportMethods, <String, String?>{
        'view': 'type',
      }, 'name');
      final subs = _subtotals(t);
      for (final m in kPayMethods) {
        expect(
          subs[kPayMethodLabels[m]]!['received'],
          totals.received!.of(m),
          reason: m,
        );
      }
      expect(t.totals['received'], totals.receivedTotal);
      // «Платежей» не складываются: смешанный чек — в двух строках.
      expect(t.totals.values.containsKey('checks'), isFalse);
    });

    test('отбор «Возвраты» — графы поступлений нет, итог = возвраты', () {
      final t = _table(ctx, kReportMethods, <String, String?>{
        'type': 'refund',
      });
      expect(t.columns.any((c) => c.key == 'received'), isFalse);
      expect(t.totals['refunds'], totals.refundsTotal);
      expect(t.totals['net'], -totals.refundsTotal!);
    });

    test('наличные / безналичные — группа способа', () {
      final t = _table(
        ctx,
        kReportMethods,
        const <String, String?>{},
        'channel',
      );
      final subs = _subtotals(t);
      expect(subs['Наличные']!['received'], totals.received!.cash);
      expect(
        subs['Безналичные']!['received'],
        totals.received!.card + totals.received!.transfer,
      );
    });
  });

  group('9–10. Врач × услуга', () {
    test('подытог по врачу = строке «итого по врачу»', () {
      final total = _table(ctx, kReportPerformers);
      final cross = _table(ctx, kReportPerformers, <String, String?>{
        'view': 'cross',
      }, 'name');
      final subs = _subtotals(cross);
      for (final r in total.rows) {
        final label = r['name']! as String;
        expect(subs[label]!['accrued'], r['accrued'], reason: label);
        expect(subs[label]!['refunds'], r['refunds'], reason: label);
        expect(subs[label]!['qty'], r['qty'], reason: label);
      }
      expect(cross.totals['accrued'], totals.accrued);
    });

    test(
      'подытог по услуге в «врач × услуга» = строке отчёта «По услугам»',
      () {
        final services = _table(ctx, kReportServices);
        final cross = _table(ctx, kReportPerformers, <String, String?>{
          'view': 'cross',
        }, 'cross');
        final subs = _subtotals(cross);
        for (final r in services.rows) {
          final label = r['name']! as String;
          expect(subs[label]!['accrued'], r['accrued'], reason: label);
          expect(subs[label]!['refunds'], r['refunds'], reason: label);
        }
      },
    );

    test('остаток «сумма чека ≠ сумма строк» — в паре без исполнителя', () {
      final cross = _table(ctx, kReportServices, <String, String?>{
        'view': 'cross',
      });
      final rest = cross.rows.firstWhere(
        (r) => r['name'] == 'Не разложено по прайсу',
      );
      expect(rest['cross'], 'Без исполнителя');
      expect(rest['accrued'], 100);
    });

    test('ABC: крупнейшая строка — A, остатки класса не получают', () {
      final t = _table(ctx, kReportServices);
      final fib = t.rows.firstWhere((r) => r.id == 'fib');
      expect((fib['abc']! as ReportText).key, 'A');
      final rest = t.rows.firstWhere((r) => r.id == '~unlinked');
      expect(rest['abc'], isNull);
    });
  });

  group('11–12. Разрезы и отборы', () {
    test('12: способ «Карта» — только карточная доля смешанных чеков', () {
      final t = _table(ctx, kReportCashiers, <String, String?>{
        'method': kPayCard,
      });
      expect(t.totals['received'], totals.received!.card);
      expect(t.columns.any((c) => c.key == 'cash'), isFalse);
    });

    test('12: вид «Возвраты» — графы поступлений не показаны', () {
      final t = _table(ctx, kReportCashiers, <String, String?>{
        'type': 'refund',
      });
      expect(t.columns.any((c) => c.key == 'received'), isFalse);
      expect(t.totals['refunds'], totals.refundsTotal);
    });

    test('12: кассир × смена — подытог по смене = поступления смены', () {
      final t = _table(ctx, kReportCashiers, <String, String?>{
        'view': 'shift',
      }, 'shift');
      final byShift = <String, num?>{
        for (final l in ctx.ledger.shiftLines) l.label: l.bucket?.received,
      };
      final subs = _subtotals(t);
      for (final e in byShift.entries) {
        if (e.value == null || e.value == 0) continue;
        expect(subs[e.key]!['received'], e.value, reason: e.key);
      }
    });

    test('11: клиника × способ — начисление по способу не делится', () {
      final t = _table(ctx, kReportClinics, <String, String?>{
        'view': 'method',
      }, 'method');
      expect(t.columns.any((c) => c.key == 'accrued'), isFalse);
      expect(t.totals['received'], totals.receivedTotal);
      final subs = _subtotals(t);
      expect(subs['Наличные']!['received'], totals.received!.cash);
    });

    test('11: отбор «Расходы» — без результата и поступлений', () {
      final t = _table(ctx, kReportClinics, <String, String?>{
        'type': 'expense',
      });
      expect(t.columns.map((c) => c.key), isNot(contains('result')));
      expect(t.columns.map((c) => c.key), isNot(contains('received')));
      expect(t.totals['expenses'], totals.expensesTotal);
    });
  });

  group('группировка по времени', () {
    test('1. Доходы по дням → по неделям = разрез ledger по неделям', () {
      final t = _table(ctx, kReportIncome, const <String, String?>{}, 'week');
      final subs = _subtotals(t);
      for (final w in ctx.ledger.buckets(LedgerGroup.week)) {
        if ((w.received ?? 0) == 0) continue;
        // Ключ недели ledger — понедельник; подпись группы — в периоде.
        final first = w.key.compareTo(_range.fromIso) < 0
            ? _range.fromIso
            : w.key;
        final label = reportWeekOf(first, _range)!.text;
        expect(subs[label]?['received'], w.received, reason: w.label);
        expect(subs[label]?['refunds'], w.refunds, reason: w.label);
      }
      // Неделя 30.11–06.12 подписана в границах периода.
      expect(subs.keys, contains('01.12 – 06.12'));
      // Неделя — колонка только для группировки: в таблице её нет.
      expect(t.columns.any((c) => c.key == 'week'), isFalse);
    });

    test('подпись недели не выходит за период; день недели', () {
      expect(reportWeekOf('2026-12-02', _range)!.text, '01.12 – 06.12');
      expect(reportWeekOf('2026-12-14', _range)!.text, '14.12 – 14.12');
      expect(reportWeekdayOf('2026-12-07')!.text, 'понедельник');
      expect(reportMonthOf('2026-12-07')!.text, 'декабрь 2026');
      expect(reportQuarterOf('2026-12')!.text, 'IV квартал 2026');
    });
  });

  test('abcClasses: 80/15/5 по нарастающей, самая крупная — всегда A', () {
    final c = abcClasses(<String, num>{
      'a': 9000,
      'b': 500,
      'c': 300,
      'd': 200,
    });
    expect(c['a']!.key, 'A');
    expect(c['b']!.key, 'B');
    expect(c['c']!.key, 'C');
    expect(abcClasses(<String, num>{'x': 10})['x']!.key, 'A');
  });
}
