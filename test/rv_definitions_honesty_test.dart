import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_visuals.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

import 'report_visuals_helpers.dart';

/// Честность ячеек определений отчётов при сбое и неполноте разделов.
///
/// ЗАЧЕМ. Ячейка, посчитанная из раздела, который не загрузился или прочитан
/// не весь, обязана быть либо `null` («—»), либо честным «не менее». Здесь
/// пойманы места, где это нарушалось:
///  * «Количество» / «Услуг» в отчётах 1, 9, 10 оставалось числом при упавших
///    «Платежах» — «Итого» показывало количество одних счетов как полное;
///  * «Поступило» отчёта 6 у способа или дня, где при неполных платежах не
///    нашлось ни одного платежа, было 0, а в отчёте 3 то же самое — «—»;
///  * то же правило «ни одной найденной операции — «—»» не соблюдали отчёты
///    1, 2, 9–12;
///  * разности («за вычетом возвратов», «чистыми», «результат»), доли,
///    средние цены и группы ABC по части операций не ограничены ни снизу, ни
///    сверху — «не менее» у них было бы неправдой;
///  * «Операций» отчёта 12 при упавшем разделе считало только загруженное.
/// Каждый сценарий — с зеркалом: при полных данных числа, в том числе
/// настоящий 0, на месте.

final DateRange _week = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 7));
final DateTime _today = DateTime(2026, 12, 7, 18);

String _d(int day) => '2026-12-${day.toString().padLeft(2, '0')}';
DateTime _at(int day, [int hour = 12]) => DateTime(2026, 12, day, hour);

PaymentItem _item(
  String service,
  num price, {
  String? svc,
  String? doc,
  int qty = 1,
}) => PaymentItem(
  service: service,
  price: price,
  qty: qty,
  serviceId: svc,
  performerId: doc,
  performerName: doc == null ? null : 'Врач $doc',
);

Payment _pay(
  String id,
  int day,
  num total, {
  String method = kPayCash,
  required List<PaymentItem> items,
  String? invoiceId,
  String by = 'k1',
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: items,
  total: total,
  method: method,
  status: kPayPaid,
  day: _d(day),
  invoiceId: invoiceId,
  createdBy: by,
  createdAt: _at(day),
);

/// P1 01.12 — Фиброскан наличными; P2 02.12 — две консультации картой;
/// P3 03.12 — оплата долга по счёту I1 наличными.
final List<Payment> _payments = <Payment>[
  _pay(
    'P1',
    1,
    1000,
    items: <PaymentItem>[_item('Фиброскан', 1000, svc: 'fib', doc: 'd1')],
  ),
  _pay(
    'P2',
    2,
    500,
    method: kPayCard,
    items: <PaymentItem>[
      _item('Консультация', 250, svc: 'cons', doc: 'd2', qty: 2),
    ],
  ),
  _pay(
    'P3',
    3,
    300,
    invoiceId: 'I1',
    items: <PaymentItem>[_item('Оплата по счёту', 300)],
  ),
];

/// Платёж прошлого месяца — его полный возврат 05.12 относится к услуге
/// «Эластография», которой в декабре не продавали: строка из одного возврата.
final Payment _p0 = Payment(
  id: 'P0',
  clinicId: 'c1',
  patientId: 'pP0',
  patientName: 'Пациент P0',
  items: <PaymentItem>[_item('Эластография', 600, svc: 'elast', doc: 'd3')],
  total: 600,
  method: kPayCash,
  status: kPayPaid,
  day: '2026-11-20',
  createdBy: 'k1',
  createdAt: DateTime(2026, 11, 20, 12),
);

final List<Invoice> _invoices = <Invoice>[
  Invoice(
    id: 'I1',
    clinicId: 'c1',
    patientId: 'pI1',
    patientName: 'Пациент I1',
    items: <PaymentItem>[_item('УЗИ', 800, svc: 'uzi', doc: 'd1')],
    total: 800,
    status: kInvoiceOpen,
    day: _d(2),
    createdBy: 'k1',
    createdAt: _at(2, 10),
  ),
];

/// R1 04.12 — полный возврат P2 картой (день из одного возврата: «Карта ×
/// 04.12»); R2 05.12 — полный возврат P0 наличными («Наличные × 05.12»);
/// R3 06.12 — частичный возврат P1: строкой «Возвраты без разбивки».
final List<PaymentRefund> _refunds = <PaymentRefund>[
  PaymentRefund(
    id: 'R1',
    clinicId: 'c1',
    paymentId: 'P2',
    amount: 500,
    amounts: const MethodAmounts(card: 500),
    reason: 'Отказ',
    refundDay: _d(4),
    createdBy: 'k1',
    createdAt: _at(4, 14),
  ),
  PaymentRefund(
    id: 'R2',
    clinicId: 'c1',
    paymentId: 'P0',
    amount: 600,
    amounts: const MethodAmounts(cash: 600),
    reason: 'Отказ',
    refundDay: _d(5),
    createdBy: 'k1',
    createdAt: _at(5, 14),
  ),
  PaymentRefund(
    id: 'R3',
    clinicId: 'c1',
    paymentId: 'P1',
    amount: 200,
    amounts: const MethodAmounts(cash: 200),
    reason: 'Часть не оказана',
    refundDay: _d(6),
    createdBy: 'k1',
    createdAt: _at(6, 14),
  ),
];

CashExpense _exp(
  String id,
  int day,
  num amount, {
  String method = kPayCash,
  String category = 'Хозтовары',
  bool voided = false,
  String by = 'k2',
}) => CashExpense(
  id: id,
  clinicId: 'c1',
  amount: amount,
  category: category,
  method: method,
  day: _d(day),
  createdBy: by,
  createdAt: _at(day, 15),
  voided: voided,
  voidReason: voided ? 'Введён дважды по ошибке' : null,
);

/// Расходы провёл только k2: у его строки в отчёте 12 платежей нет вовсе.
/// «Связь» — статья из одного погашенного расхода.
final List<CashExpense> _expenses = <CashExpense>[
  _exp('E1', 1, 200),
  _exp('E2', 2, 300, method: kPayCard),
  _exp('E3', 3, 100, category: 'Связь', voided: true),
];

const LedgerCompleteness _complete = LedgerCompleteness();
const LedgerCompleteness _payFailed = LedgerCompleteness(
  failed: <String>{kSecPayments},
);
const LedgerCompleteness _invFailed = LedgerCompleteness(
  failed: <String>{kSecInvoices},
);
const LedgerCompleteness _payTruncated = LedgerCompleteness(
  truncated: <String>{kSecPayments},
);
const LedgerCompleteness _payUnreadable = LedgerCompleteness(
  unreadable: <String, int>{kSecPayments: 1},
);
const LedgerCompleteness _refTruncated = LedgerCompleteness(
  truncated: <String>{kSecRefunds},
);
const LedgerCompleteness _expTruncated = LedgerCompleteness(
  truncated: <String>{kSecExpenses},
);

ReportContext _ctx(LedgerCompleteness c) {
  // Раздел не загрузился — его документов нет вовсе (так отдаёт загрузчик).
  final input = LedgerInput(
    range: _week,
    today: _today,
    payments: c.isFailed(kSecPayments) ? const <Payment>[] : _payments,
    invoices: c.isFailed(kSecInvoices) ? const <Invoice>[] : _invoices,
    refunds: c.isFailed(kSecRefunds) ? const <PaymentRefund>[] : _refunds,
    expenses: c.isFailed(kSecExpenses) ? const <CashExpense>[] : _expenses,
    paymentLookup: <String, Payment>{'P0': _p0},
    completeness: c,
    staffNames: const <String, String>{'k1': 'Кассир', 'k2': 'Завхоз'},
    clinicNames: const <String, String>{'c1': 'Цадмир'},
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: '01.12.2026 – 07.12.2026',
    today: _today,
    clinicLabel: 'Цадмир',
  );
}

ReportData _data(
  ReportDefinition def,
  LedgerCompleteness c, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReport(def, _ctx(c), f);

ReportTable _table(
  ReportDefinition def,
  LedgerCompleteness c, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReportTable(_data(def, c, f), const ReportViewState());

ReportRow _row(ReportTable t, String id) => t.rows.firstWhere(
  (r) => r.id == id,
  orElse: () => throw StateError(
    'нет строки «$id» среди ${t.rows.map((r) => r.id).toList()}',
  ),
);

ReportColumn _col(ReportTable t, String key) =>
    t.columns.firstWhere((c) => c.key == key);

/// Ячейка как на экране.
String _cell(ReportTable t, String rowId, String key) =>
    formatReportValue(_row(t, rowId)[key], _col(t, key));

/// «Итого» колонки как на экране.
String _total(ReportTable t, String key) =>
    formatReportTotal(t.totals, _col(t, key));

void main() {
  // ── 1. Количество услуг — от тех же разделов, что «Начислено» ──────────
  group('количество при упавших «Платежах» или «Счетах» — «—»', () {
    const failures = <String, LedgerCompleteness>{
      'платежи не загрузились': _payFailed,
      'счета не загрузились': _invFailed,
    };
    for (final m in failures.entries) {
      test('1. Доходы «По услугам»: ${m.key}', () {
        final t = _table(kReportIncome, m.value, const <String, String?>{
          'view': 'service',
        });
        expect(t.rows, isNotEmpty);
        for (final r in t.rows) {
          expect(r['qty'], isNull, reason: r.id);
          expect(r.applies('qty'), isTrue, reason: '«—», а не пусто');
        }
        expect(t.totals['qty'], isNull);
        expect(_total(t, 'qty'), '—');
        expect(_cell(t, t.rows.first.id, 'qty'), '—');
      });

      for (final def in <ReportDefinition>[
        kReportPerformers,
        kReportServices,
      ]) {
        for (final view in <String>['total', 'cross']) {
          test('${def.number}. ${def.title} «$view»: ${m.key}', () {
            final t = _table(def, m.value, <String, String?>{'view': view});
            expect(t.rows, isNotEmpty);
            for (final r in t.rows) {
              expect(r['qty'], isNull, reason: r.id);
            }
            expect(t.totals['qty'], isNull);
            expect(_total(t, 'qty'), '—');
          });
        }
      }
    }

    test('зеркало: при полных данных количество на месте', () {
      final income = _table(kReportIncome, _complete, const <String, String?>{
        'view': 'service',
      });
      expect(_row(income, 'fib')['qty'], 1);
      expect(_row(income, 'cons')['qty'], 2);
      expect(_row(income, 'uzi')['qty'], 1);
      // Строка из одного возврата: услуг в периоде не оказано — настоящий 0.
      expect(_row(income, 'elast')['qty'], 0);
      expect(income.totals['qty'], 4);
      expect(income.totals.isPartial('qty'), isFalse);

      final services = _table(kReportServices, _complete);
      expect(services.totals['qty'], 4);
      expect(_row(services, 'cons')['avg'], 250);
      final doctors = _table(kReportPerformers, _complete);
      expect(doctors.totals['qty'], 4);
      expect(_row(doctors, 'd1')['qty'], 2);
    });
  });

  // ── 2. Отчёт 6: «Поступило» — тем же правилом, что отчёт 3 ─────────────
  group('6. По способам: неполные платежи', () {
    for (final m in <String, LedgerCompleteness>{
      'усечены': _payTruncated,
      'нечитаемый документ': _payUnreadable,
    }.entries) {
      test('способ × день из одного возврата — «—», а не «Поступило 0» '
          '(${m.key})', () {
        final t = _table(kReportMethods, m.value, const <String, String?>{
          'view': 'day',
        });
        final refundOnly = _row(t, '$kPayCard|${_d(4)}');
        expect(refundOnly['received'], isNull);
        expect(refundOnly['checks'], isNull);
        expect(refundOnly['share'], isNull);
        expect(refundOnly['refunds'], 500, reason: 'возвраты прочитаны все');
        expect(_cell(t, '$kPayCard|${_d(4)}', 'received'), '—');
        expect(_row(t, '$kPayCash|${_d(5)}')['received'], isNull);
        // Найденное — найденное: «не менее» в итоге.
        expect(_row(t, '$kPayCash|${_d(1)}')['received'], 1000);
        expect(t.totals['received'], 1800);
        expect(_total(t, 'received'), startsWith('не менее'));

        // Отчёт 3 о том же дне — тоже «—»: два отчёта говорят одно.
        final flow = _table(kReportCashflow, m.value, const <String, String?>{
          'view': 'methodDay',
        });
        expect(_row(flow, '$kPayCard|${_d(4)}')['received'], isNull);
      });
    }

    test('способ без найденных платежей — «—»; при полных данных — 0', () {
      final t = _table(kReportMethods, _payTruncated);
      expect(_row(t, kPayTransfer)['received'], isNull);
      expect(_row(t, kPayTransfer)['checks'], isNull);
      expect(_row(t, kPayTransfer)['refunds'], 0, reason: 'возвраты полные');
      expect(_row(t, kPayCash)['received'], 1300);

      final full = _table(kReportMethods, _complete);
      expect(_row(full, kPayTransfer)['received'], 0);
      expect(_row(full, kPayTransfer)['checks'], 0);
      expect(_row(full, kPayTransfer)['share'], 0);
      expect(_row(full, kPayTransfer)['net'], 0);
    });

    test('при полных данных день из одного возврата — «Поступило 0»', () {
      final t = _table(kReportMethods, _complete, const <String, String?>{
        'view': 'day',
      });
      expect(_row(t, '$kPayCard|${_d(4)}')['received'], 0);
      expect(_row(t, '$kPayCard|${_d(4)}')['checks'], 0);
      expect(_row(t, '$kPayCard|${_d(4)}')['net'], -500);
    });

    test('доли и «чистыми» по части платежей — «—», итог «—»', () {
      final t = _table(kReportMethods, _payTruncated);
      for (final r in t.rows) {
        expect(r['share'], isNull, reason: r.id);
        expect(r['net'], isNull, reason: r.id);
      }
      expect(t.totals['net'], isNull);
      final full = _table(kReportMethods, _complete);
      expect(_row(full, kPayCash)['share'], closeTo(1300 / 1800 * 100, 1e-9));
      expect(_row(full, kPayCash)['net'], 1300 - 800);
    });

    test('возвраты прочитаны не все: способ без возвратов — «—»', () {
      final t = _table(kReportMethods, _refTruncated);
      expect(_row(t, kPayTransfer)['refunds'], isNull);
      expect(_row(t, kPayCash)['refunds'], 800);
      expect(_row(t, kPayCash)['received'], 1300, reason: 'платежи полные');
      for (final r in t.rows) {
        expect(r['net'], isNull, reason: r.id);
      }
      expect(_total(t, 'net'), '—');
      // Отбор «Возвраты»: «чистыми» = −возвраты — по части не ограничено.
      final only = _table(
        kReportMethods,
        _refTruncated,
        const <String, String?>{'type': 'refund'},
      );
      for (final r in only.rows) {
        expect(r['net'], isNull, reason: r.id);
      }
    });
  });

  // ── 3. Остальные отчёты: то же правило ──────────────────────────────────
  group('1. Доходы по дням: неполные разделы', () {
    test('день без найденных платежей — «Поступило —», а не 0', () {
      final t = _table(kReportIncome, _payTruncated);
      final refundDay = _row(t, _d(4));
      expect(refundDay['received'], isNull);
      expect(refundDay['debt'], isNull);
      expect(refundDay['checks'], isNull);
      // Начислений в этот день не нашлось при неполных платежах — тоже «—».
      expect(refundDay['accrued'], isNull);
      // Счета прочитаны все: «из них счетами» этого дня — настоящий 0.
      expect(refundDay['invoiced'], 0);
      expect(refundDay['refunds'], 500);
      // День с найденными платежами — найденное.
      expect(_row(t, _d(1))['received'], 1000);
      expect(_row(t, _d(1))['debt'], 0, reason: 'часть найденного');
      expect(_row(t, _d(2))['accrued'], 1300);
      expect(_row(t, _d(2))['invoiced'], 800);
      // «Чистые поступления» по части платежей не ограничены снизу.
      for (final r in t.rows) {
        expect(r['net'], isNull, reason: r.id);
      }
      expect(_total(t, 'net'), '—');
      expect(t.rows.any((r) => r['received'] == null), isTrue);
      expect(_total(t, 'received'), startsWith('не менее'));
    });

    test('возвраты прочитаны не все: день без возвратов — «—»', () {
      final t = _table(kReportIncome, _refTruncated);
      expect(_row(t, _d(1))['refunds'], isNull);
      expect(_row(t, _d(4))['refunds'], 500);
      expect(_row(t, _d(1))['received'], 1000);
      for (final r in t.rows) {
        expect(r['net'], isNull, reason: r.id);
      }
    });

    test('зеркало: при полных данных нули и разности на месте', () {
      final t = _table(kReportIncome, _complete);
      expect(_row(t, _d(4))['received'], 0);
      expect(_row(t, _d(4))['accrued'], 0);
      expect(_row(t, _d(4))['checks'], 0);
      expect(_row(t, _d(4))['net'], -500);
      expect(_row(t, _d(1))['refunds'], 0);
      expect(_row(t, _d(1))['net'], 1000);
      expect(t.totals['net'], 1800 - 1300);
    });

    test('«По услугам»: строка из одного возврата при неполных платежах', () {
      final t = _table(kReportIncome, _payTruncated, const <String, String?>{
        'view': 'service',
      });
      final elast = _row(t, 'elast');
      expect(elast['accrued'], isNull);
      expect(elast['qty'], isNull);
      expect(elast['refunds'], 600);
      expect(elast['net'], isNull);
      // Средняя цена и группа ABC по части операций — «—».
      expect(_row(t, 'cons')['qty'], 2);
      expect(_row(t, 'cons')['avg'], isNull);
      for (final r in t.rows) {
        expect(r['abc'], isNull, reason: r.id);
        expect(r['net'], isNull, reason: r.id);
      }
      expect(
        _data(kReportIncome, _payTruncated, const <String, String?>{
          'view': 'service',
        }).warnings.join(' '),
        contains('средн'),
      );
      final full = _table(kReportIncome, _complete, const <String, String?>{
        'view': 'service',
      });
      expect(_row(full, 'elast')['accrued'], 0);
      expect(_row(full, 'elast')['net'], -600);
      expect(_row(full, 'fib')['abc'], isA<ReportText>());
    });
  });

  group('9–10. По врачам и услугам: неполные платежи', () {
    test('строка из одного возврата — «—»; доли и средние — «—»', () {
      final t = _table(kReportServices, _payTruncated);
      final elast = _row(t, 'elast');
      expect(elast['accrued'], isNull);
      expect(elast['qty'], isNull);
      expect(elast['refunds'], 600);
      for (final r in t.rows) {
        expect(r['share'], isNull, reason: r.id);
        expect(r['avg'], isNull, reason: r.id);
        expect(r['net'], isNull, reason: r.id);
        expect(r['abc'], isNull, reason: r.id);
      }
      expect(_row(t, 'fib')['accrued'], 1000);
      expect(_row(t, 'fib')['qty'], 1);

      final pairs = _table(
        kReportServices,
        _payTruncated,
        const <String, String?>{'view': 'cross'},
      );
      final pair = _row(pairs, 'elast|d3');
      expect(pair['accrued'], isNull);
      expect(pair['qty'], isNull);
      for (final r in pairs.rows) {
        expect(r['share'], isNull, reason: r.id);
        expect(r['avg'], isNull, reason: r.id);
      }
    });

    test('«Возвраты без разбивки» — начислений там не бывает: 0, не «—»', () {
      for (final def in <ReportDefinition>[
        kReportServices,
        kReportPerformers,
      ]) {
        final rest = _row(_table(def, _payTruncated), kUnallocatedRefundKey);
        expect(rest['accrued'], 0, reason: def.title);
        expect(rest['qty'], 0, reason: def.title);
        expect(rest['refunds'], 200, reason: def.title);
      }
      final income = _row(
        _table(kReportIncome, _payTruncated, const <String, String?>{
          'view': 'service',
        }),
        kUnallocatedRefundKey,
      );
      expect(income['accrued'], 0);
      expect(income['qty'], 0);
      final doctors = _table(kReportPerformers, _payTruncated);
      expect(_row(doctors, 'd3')['accrued'], isNull);
      expect(_row(doctors, 'd1')['accrued'], 1800);
    });

    test('зеркало: при полных данных строка возврата — нули и разность', () {
      final t = _table(kReportServices, _complete);
      expect(_row(t, 'elast')['accrued'], 0);
      expect(_row(t, 'elast')['qty'], 0);
      expect(_row(t, 'elast')['net'], -600);
      expect(_row(t, 'elast')['share'], 0);
      expect(_row(t, 'fib')['share'], closeTo(1000 / 2300 * 100, 1e-9));
      expect(_row(t, 'fib')['avg'], 1000);
    });

    test('отбор «Счета в долг»: возвратов в строках нет — их неполнота '
        'строк не трогает', () {
      final t = _table(kReportServices, _refTruncated, const <String, String?>{
        'accrual': 'invoice',
      });
      final uzi = _row(t, 'uzi');
      expect(uzi['accrued'], 800);
      expect(uzi['refunds'], 0);
      expect(uzi['net'], 800);
    });
  });

  group('2. Расходы: неполный раздел', () {
    test('статья из одного погашенного — «—»; «наличными» без наличных — '
        'по найденному', () {
      final t = _table(kReportExpenses, _expTruncated);
      final voidedOnly = _row(t, 'связь');
      expect(voidedOnly['amount'], isNull);
      expect(voidedOnly['count'], isNull);
      expect(voidedOnly['cash'], isNull);
      expect(voidedOnly['voided'], 100);
      final house = _row(t, 'хозтовары');
      expect(house['amount'], 500);
      expect(house['cash'], 200);
      expect(house['noncash'], 300);
      expect(house['count'], 2);
      // Погашенных в статье не нашлось при неполном разделе — «—».
      expect(house['voided'], isNull);

      final full = _table(kReportExpenses, _complete);
      expect(_row(full, 'связь')['amount'], 0);
      expect(_row(full, 'связь')['count'], 0);
      expect(_row(full, 'хозтовары')['voided'], 0);
    });
  });

  group('11. По клиникам: неполные платежи', () {
    test('день без найденных платежей — «—»; результат по части — «—»', () {
      final t = _table(kReportClinics, _payTruncated, const <String, String?>{
        'view': 'day',
      });
      final refundDay = _row(t, 'c1|${_d(4)}');
      expect(refundDay['received'], isNull);
      expect(refundDay['checks'], isNull);
      expect(refundDay['accrued'], isNull);
      expect(refundDay['refunds'], 500);
      for (final r in t.rows) {
        expect(r['result'], isNull, reason: r.id);
      }
      expect(_total(t, 'result'), '—');

      final full = _table(kReportClinics, _complete, const <String, String?>{
        'view': 'day',
      });
      expect(_row(full, 'c1|${_d(4)}')['received'], 0);
      expect(_row(full, 'c1|${_d(4)}')['result'], -500);
      expect(_row(full, 'c1|${_d(1)}')['result'], 1000 - 200);
    });

    test('расходы прочитаны не все: «Расходы» без найденных — «—»', () {
      final t = _table(kReportClinics, _expTruncated, const <String, String?>{
        'view': 'day',
      });
      expect(_row(t, 'c1|${_d(4)}')['expenses'], isNull);
      expect(_row(t, 'c1|${_d(1)}')['expenses'], 200);
      for (final r in t.rows) {
        expect(r['result'], isNull, reason: r.id);
      }
    });
  });

  group('12. По кассирам', () {
    test('платежи не загрузились: «Операций» — «—», а не счёт остального', () {
      final t = _table(kReportCashiers, _payFailed);
      for (final r in t.rows) {
        expect(r['ops'], isNull, reason: r.id);
      }
      expect(_total(t, 'ops'), '—');
      expect(
        _data(kReportCashiers, _invFailed).failedSections,
        contains(kLedgerSectionLabels[kSecInvoices]),
        reason: 'счета входят в «Операций» — их сбой назван словами',
      );
      final inv = _table(kReportCashiers, _invFailed);
      expect(_row(inv, 'k1')['ops'], isNull);
      // Отбор «Расходы»: счета и платежи к строкам не относятся.
      final exp = _table(kReportCashiers, _payFailed, const <String, String?>{
        'type': 'expense',
      });
      expect(_row(exp, 'k2')['ops'], 3);
    });

    test('неполные платежи: у кассира без найденных платежей — «—»', () {
      final t = _table(kReportCashiers, _payTruncated);
      final k2 = _row(t, 'k2');
      expect(k2['received'], isNull);
      expect(k2['checks'], isNull);
      expect(k2['cash'], isNull);
      expect(k2['noncash'], isNull);
      expect(k2['expenses'], 500);
      expect(k2['ops'], 3, reason: 'найденное — «не менее»');
      expect(_row(t, 'k1')['received'], 1800);

      final full = _table(kReportCashiers, _complete);
      expect(_row(full, 'k2')['received'], 0);
      expect(_row(full, 'k2')['ops'], 3);
      expect(_row(full, 'k1')['ops'], 7);
    });
  });

  group('сводные цифры по неполным данным', () {
    test('1. средний чек и счётчики — со словами о неполноте', () {
      final data = _data(kReportIncome, _payTruncated);
      ReportFigure fig(String label) =>
          data.summary.firstWhere((f) => f.label == label);
      expect(fig('Средний чек').value, isNotNull);
      expect(fig('Средний чек').hint, contains('неполным данным'));
      expect(fig('Уникальных пациентов').hint, contains('не менее'));
      final full = _data(kReportIncome, _complete);
      expect(
        full.summary.firstWhere((f) => f.label == 'Средний чек').hint,
        'прямые продажи без оплат долга',
      );
    });

    test('6. «Платежей за период» — «не менее»', () {
      final data = _data(kReportMethods, _payTruncated);
      expect(
        data.summary.firstWhere((f) => f.label == 'Платежей за период').hint,
        contains('не менее'),
      );
      expect(
        _data(
          kReportMethods,
          _complete,
        ).summary.firstWhere((f) => f.label == 'Платежей за период').hint,
        isNull,
      );
    });

    test('4. «Расхождения закрытых смен» по части смен — «—» со словами', () {
      ReportData book(LedgerCompleteness c) {
        final shift = CashShift(
          id: 's1',
          day: _d(1),
          openedAt: _at(1, 8),
          openedBy: 'k1',
          closedAt: _at(1, 20),
          closedBy: 'k1',
          openingAmount: 0,
          countedAmount: 900,
          expectedAmount: 1000,
          difference: -100,
          status: kShiftClosed,
          report: const ShiftReport(
            opening: 0,
            expectedCash: 1000,
            counted: 900,
            difference: -100,
          ),
        );
        final input = LedgerInput(
          range: _week,
          today: _today,
          shifts: c.isFailed(kSecShifts)
              ? const <CashShift>[]
              : <CashShift>[shift],
          completeness: c,
          postCloseAdjustments: const [],
          staffNames: const <String, String>{'k1': 'Кассир'},
        );
        return buildReport(
          kReportCashbook,
          ReportContext(
            ledger: FinanceLedger.compute(input),
            input: input,
            periodLabel: 'неделя',
            today: _today,
          ),
        );
      }

      ReportFigure diffs(ReportData d) =>
          d.summary.firstWhere((f) => f.label == 'Расхождения закрытых смен');
      final partial = diffs(
        book(const LedgerCompleteness(truncated: <String>{kSecShifts})),
      );
      expect(partial.value, isNull);
      expect(partial.hint, contains('прочитаны не все'));
      // Смены не загрузились — цифра не пропадает молча, а «—» со словами.
      final failed = diffs(
        book(const LedgerCompleteness(failed: <String>{kSecShifts})),
      );
      expect(failed.value, isNull);
      expect(failed.hint, contains('НЕ ноль'));
      expect(diffs(book(_complete)).value, -100);
    });
  });

  // ── Наглядная часть переносит новые «—» ──────────────────────────────────
  group('графики строятся по ячейкам со «—» без падений', () {
    const states = <String, LedgerCompleteness>{
      'платежи не загрузились': _payFailed,
      'счета не загрузились': _invFailed,
      'платежи усечены': _payTruncated,
      'нечитаемый платёж': _payUnreadable,
      'возвраты усечены': _refTruncated,
      'расходы усечены': _expTruncated,
    };
    final views = <(ReportDefinition, Map<String, String?>)>[
      (kReportIncome, const <String, String?>{}),
      (kReportIncome, const <String, String?>{'view': 'service'}),
      (kReportExpenses, const <String, String?>{}),
      (kReportExpenses, const <String, String?>{'view': 'day'}),
      (kReportMethods, const <String, String?>{}),
      (kReportMethods, const <String, String?>{'view': 'type'}),
      (kReportMethods, const <String, String?>{'view': 'day'}),
      (kReportMethods, const <String, String?>{'type': 'refund'}),
      (kReportPerformers, const <String, String?>{}),
      (kReportPerformers, const <String, String?>{'view': 'cross'}),
      (kReportServices, const <String, String?>{}),
      (kReportServices, const <String, String?>{'view': 'cross'}),
      (kReportClinics, const <String, String?>{}),
      (kReportClinics, const <String, String?>{'view': 'day'}),
      (kReportClinics, const <String, String?>{'view': 'method'}),
      (kReportCashiers, const <String, String?>{}),
      (kReportCashiers, const <String, String?>{'view': 'day'}),
    ];
    for (final st in states.entries) {
      test(st.key, () {
        for (final (def, f) in views) {
          final input = visualInputFor(def, _ctx(st.value), filters: f);
          final ReportVisual? v;
          try {
            v = reportVisualFor(def.id)?.build(input);
          } catch (e) {
            fail('${def.number} $f: построитель упал на «—»: $e');
          }
          // Наглядная часть не пропала молча из-за «—» в ячейках.
          expect(v, isNotNull, reason: '${def.number} $f');
        }
      });
    }
  });
}
