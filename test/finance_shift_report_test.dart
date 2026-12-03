import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

const String _day = '2026-12-02';
final DateTime _opened = DateTime(2026, 12, 2, 8);
final DateTime _noon = DateTime(2026, 12, 2, 12);

CashShift _shift({
  String id = 's1',
  num opening = 1000,
  bool open = true,
  DateTime? openedAt,
  DateTime? closedAt,
  num? counted,
}) => CashShift(
  id: id,
  day: _day,
  openedAt: openedAt ?? _opened,
  closedAt: closedAt,
  openingAmount: opening,
  countedAmount: counted,
  status: open ? kShiftOpen : kShiftClosed,
);

Payment _pay(
  String id,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  String? shiftId = 's1',
  String? refundShiftId,
  String? invoiceId,
  String? fiscal,
  DateTime? createdAt,
  DateTime? refundedAt,
  num? refundedAmount,
}) => Payment(
  id: id,
  patientName: 'Пациент',
  items: <PaymentItem>[PaymentItem(service: 'Услуга', price: total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: _day,
  shiftId: shiftId,
  refundShiftId: refundShiftId,
  invoiceId: invoiceId,
  fiscalNumber: fiscal,
  createdAt: createdAt ?? _noon,
  refundedAt: refundedAt,
  refundDay: status == kPayRefunded ? _day : null,
  refundedAmount: refundedAmount,
);

PaymentRefund _refund(
  String id,
  String paymentId,
  MethodAmounts amounts, {
  String? shiftId = 's1',
  DateTime? at,
}) => PaymentRefund(
  id: id,
  paymentId: paymentId,
  amount: amounts.total,
  amounts: amounts,
  reason: 'Отказ от услуги',
  refundDay: _day,
  shiftId: shiftId,
  createdAt: at ?? _noon,
);

CashExpense _exp(
  String id,
  num amount, {
  String method = kPayCash,
  bool voided = false,
  String category = 'Хозтовары',
  String? shiftId = 's1',
}) => CashExpense(
  id: id,
  amount: amount,
  category: category,
  method: method,
  day: _day,
  shiftId: shiftId,
  createdAt: _noon,
  voided: voided,
  voidReason: voided ? 'Введён дважды по ошибке' : null,
);

CashWithdrawal _wd(String id, num amount, {bool voided = false}) =>
    CashWithdrawal(
      id: id,
      amount: amount,
      day: _day,
      shiftId: 's1',
      createdAt: _noon,
      voided: voided,
    );

CashAdjustment _adj(
  String id,
  String type,
  num amount, {
  String method = kPayCash,
  String? shiftId = 's1',
  String? target,
}) => CashAdjustment(
  id: id,
  type: type,
  amount: amount,
  method: method,
  reason: 'Причина корректировки',
  day: _day,
  shiftId: shiftId,
  targetShiftId: target,
  createdAt: _noon,
);

Invoice _inv(String id, num total, {String status = kInvoiceOpen}) => Invoice(
  id: id,
  patientName: 'Пациент',
  items: <PaymentItem>[PaymentItem(service: 'Курс', price: total)],
  total: total,
  status: status,
  day: _day,
  shiftId: 's1',
  createdAt: _noon,
);

/// Полный набор документов смены s1 с известной арифметикой.
({
  List<Payment> payments,
  List<Payment> refundedPayments,
  List<PaymentRefund> refunds,
  List<CashExpense> expenses,
  List<CashWithdrawal> withdrawals,
  List<CashAdjustment> adjustments,
  List<Invoice> invoices,
})
_docs() => (
  payments: <Payment>[
    _pay('p-cash', 500, fiscal: 'Ч-1'),
    _pay('p-card', 700, method: kPayCard),
    _pay(
      'p-mixed',
      500,
      method: kPayMixed,
      splits: <String, num>{kPayCash: 300, kPayCard: 200},
      fiscal: 'Ч-3',
    ),
    _pay('p-debt', 400, invoiceId: 'i-1', fiscal: 'Ч-4'),
    _pay('p-transfer', 100, method: kPayTransfer),
  ],
  refundedPayments: <Payment>[
    // Старый полный возврат наличными, оформленный в этой смене.
    _pay(
      'p-old',
      100,
      status: kPayRefunded,
      shiftId: 'older',
      refundShiftId: 's1',
    ),
  ],
  refunds: <PaymentRefund>[
    _refund('r-1', 'p-card', const MethodAmounts(card: 150)),
  ],
  expenses: <CashExpense>[
    _exp('e-cash', 50),
    _exp('e-card', 80, method: kPayCard),
    _exp('e-void', 999, voided: true),
  ],
  withdrawals: <CashWithdrawal>[
    _wd('w-1', 200),
    _wd('w-void', 300, voided: true),
  ],
  adjustments: <CashAdjustment>[
    _adj('a-dep', kAdjDeposit, 1000),
    _adj('a-in', kAdjCorrectionIn, 30),
    _adj('a-out', kAdjCorrectionOut, 20),
    // Безналичная корректировка ящик не трогает.
    _adj('a-card', kAdjCorrectionOut, 10, method: kPayCard),
    // Поправка ДРУГОЙ, закрытой смены — тоже нет.
    _adj('a-post', kAdjCorrectionIn, 70, target: 's0'),
  ],
  invoices: <Invoice>[
    _inv('i-1', 2000),
    _inv('i-x', 500, status: kInvoiceCancelled),
  ],
);

ShiftReport _computeS1({num? counted}) {
  final d = _docs();
  return ShiftReport.compute(
    shift: _shift(),
    payments: d.payments,
    refundedPayments: d.refundedPayments,
    refunds: d.refunds,
    expenses: d.expenses,
    withdrawals: d.withdrawals,
    adjustments: d.adjustments,
    invoices: d.invoices,
    counted: counted,
  );
}

void main() {
  group('ShiftReport — арифметика снимка', () {
    test('приход, возвраты, расходы — по способам', () {
      final r = _computeS1();
      expect(r.income.cash, 500 + 300 + 400);
      expect(r.income.card, 700 + 200);
      expect(r.income.transfer, 100);
      expect(r.income.total, 2200);
      expect(r.income.count, 5);
      expect(r.refunds.cash, 100, reason: 'старый возврат — по способу чека');
      expect(r.refunds.card, 150, reason: 'частичный возврат картой');
      expect(r.refunds.count, 2);
      expect(r.expenses.total, 130, reason: 'погашенный расход не в счёт');
      expect(r.expenses.cash, 50);
      expect(r.withdrawals.total, 200, reason: 'погашенное изъятие не в счёт');
      expect(r.withdrawals.count, 1);
      expect(r.deposits.total, 1000);
      expect(r.adjustmentsIn, 30);
      expect(r.adjustmentsOut, 20);
      expect(r.adjustmentsCount, 2);
      expect(r.debtIssued, 2000, reason: 'аннулированный счёт не выдан');
      expect(r.debtCollected, 400);
    });

    test('ожидаемый остаток — единая формула §2.3', () {
      final r = _computeS1();
      // 1000 + 1200 − 100 − 200 − 50 + 1000 + 30 − 20
      expect(r.expectedCash, 2860);
      expect(
        r.expectedCash,
        expectedCashOf(
          opening: r.opening,
          cashIncome: r.income.cash,
          cashRefunds: r.refunds.cash,
          withdrawals: r.withdrawals.total,
          cashExpenses: r.expenses.cash,
          deposits: r.deposits.total,
          adjustmentsIn: r.adjustmentsIn,
          adjustmentsOut: r.adjustmentsOut,
        ),
      );
    });

    test('разница = пересчитано − ожидалось', () {
      final r = _computeS1(counted: 2800);
      expect(r.counted, 2800);
      expect(r.difference, -60);
      final r2 = _computeS1().withCounted(2900);
      expect(r2.difference, 40);
      expect(
        _computeS1().difference,
        isNull,
        reason: 'нет пересчёта — нет разницы',
      );
    });

    test('фискальный разрыв — платежи без номера чека, перевод не нужен', () {
      final r = _computeS1();
      expect(r.fiscalGapIds, <String>['p-card']);
      expect(r.fiscalGapCount, 1);
    });
  });

  group('ShiftReport — снимок пишется и читается без потерь', () {
    test('round-trip toMap → fromMap', () {
      final r = _computeS1(counted: 2850);
      final back = ShiftReport.fromMap(r.toMap())!;
      expect(back.v, ShiftReport.kVersion);
      expect(back.opening, r.opening);
      expect(back.income.amounts, r.income.amounts);
      expect(back.income.count, r.income.count);
      expect(back.refunds.amounts, r.refunds.amounts);
      expect(back.expenses.amounts, r.expenses.amounts);
      expect(back.withdrawals.total, r.withdrawals.total);
      expect(back.deposits.total, r.deposits.total);
      expect(back.adjustmentsIn, r.adjustmentsIn);
      expect(back.adjustmentsOut, r.adjustmentsOut);
      expect(back.adjustmentsCount, r.adjustmentsCount);
      expect(back.expectedCash, r.expectedCash);
      expect(back.counted, 2850);
      expect(back.difference, -10);
      expect(back.fiscalGapIds, r.fiscalGapIds);
      expect(back.debtIssued, r.debtIssued);
      expect(back.debtCollected, r.debtCollected);
    });

    test('состав полей — как в PLAN.md §2.3 (на него опираются правила)', () {
      final m = _computeS1(counted: 2860).toMap();
      expect(m.keys.toSet(), <String>{
        'v',
        'opening',
        'income',
        'refunds',
        'expenses',
        'withdrawals',
        'deposits',
        'adjustments',
        'expected_cash',
        'counted',
        'difference',
        'fiscal',
        'debt_issued',
        'debt_collected',
      });
      expect((m['income'] as Map).keys.toSet(), <String>{
        'cash',
        'card',
        'transfer',
        'total',
        'count',
      });
      expect((m['adjustments'] as Map).keys.toSet(), <String>{
        'in',
        'out',
        'count',
      });
      expect((m['fiscal'] as Map).keys.toSet(), <String>{
        'gap_count',
        'gap_ids',
      });
      expect(
        m['difference'],
        (m['counted'] as num) - (m['expected_cash'] as num),
      );
    });

    test('нет снимка — null, а не нули', () {
      expect(ShiftReport.fromMap(null), isNull);
      expect(ShiftReport.fromMap('мусор'), isNull);
      expect(ShiftReport.fromMap(<String, dynamic>{'v': 1}), isNull);
    });

    test('сумма под нераспознанным способом не теряется при чтении', () {
      final back = ShiftReport.fromMap(<String, dynamic>{
        'v': 1,
        'opening': 0,
        'income': <String, dynamic>{
          'cash': 100,
          'card': 0,
          'transfer': 0,
          'total': 150,
          'count': 2,
        },
        'expected_cash': 100,
      })!;
      expect(back.income.total, 150);
      expect(back.income.other, 50);
    });

    test('смена читает снимок, кассу и причины', () {
      final s = CashShift.fromMap(<String, dynamic>{
        'id': 's9',
        'day': _day,
        'status': kShiftClosed,
        'opening_amount': 1000,
        'register_id': 'c1__main',
        'opening_reason': 'Инкассация после закрытия',
        'difference_reason': 'Сдача без чека',
        'report': _computeS1(counted: 2860).toMap(),
      });
      expect(s.registerId, 'c1__main');
      expect(s.openingReason, 'Инкассация после закрытия');
      expect(s.differenceReason, 'Сдача без чека');
      expect(s.report?.expectedCash, 2860);
      expect(CashShift.fromMap(<String, dynamic>{'id': 'x'}).report, isNull);
    });

    test('смена дольше суток подсвечивается', () {
      final s = _shift();
      expect(s.isLongOpen(DateTime(2026, 12, 2, 20)), isFalse);
      expect(s.isLongOpen(DateTime(2026, 12, 3, 9)), isTrue);
      expect(
        CashShift(
          id: 'x',
          day: _day,
          openingAmount: 0,
          status: kShiftOpen,
        ).isLongOpen(DateTime(2026, 12, 9)),
        isNull,
        reason: 'момент открытия неизвестен — не «нет»',
      );
    });
  });

  group('Касса = снимок: одна формула', () {
    test('CashSummary.of с открытой сменой равен ShiftReport.compute', () {
      final d = _docs();
      final sum = CashSummary.of(
        shift: _shift(),
        payments: d.payments,
        refunds: d.refundedPayments,
        withdrawals: d.withdrawals,
        expenses: d.expenses,
        refundDocs: d.refunds,
        adjustments: d.adjustments,
        invoices: d.invoices,
      );
      final r = _computeS1();
      expect(sum.inDrawer, r.expectedCash);
      expect(sum.grossIncome, r.income.total);
      expect(sum.refunds, r.refunds.total);
      expect(sum.expenses, r.expenses.total);
      expect(sum.deposits, 1000);
      expect(sum.adjustmentsIn - sum.adjustmentsOut, 10);
      expect(sum.refundsByMethod, <String, num>{kPayCash: 100, kPayCard: 150});
    });

    test('средний чек — без оплат долга; без чеков — null', () {
      final d = _docs();
      final sum = CashSummary.of(
        shift: _shift(),
        payments: d.payments,
        refunds: const [],
        withdrawals: const [],
        expenses: const [],
      );
      // 500 + 700 + 500 + 100 = 1800 на 4 прямые продажи; долг 400 не в счёт.
      expect(sum.averageCheckOrNull, 450);
      final empty = CashSummary.of(
        payments: const [],
        refunds: const [],
        withdrawals: const [],
        expenses: const [],
      );
      expect(empty.averageCheckOrNull, isNull);
      expect(empty.averageCheck, 0);
    });

    test('погашенный расход не попадает и в разбивку по статьям', () {
      final sum = CashSummary.of(
        shift: _shift(),
        payments: const [],
        refunds: const [],
        withdrawals: const [],
        expenses: <CashExpense>[
          _exp('e1', 100),
          _exp('e2', 50, category: 'хозтовары'),
          _exp('e3', 999, voided: true),
        ],
      );
      expect(sum.expensesByCategory, <String, num>{'Хозтовары': 150});
      expect(sum.expenses, 150);
    });
  });

  group('Отнесение к смене — одно правило для of и forShift (G/H)', () {
    test('ссылка на смену решает сама', () {
      final s = _shift();
      expect(belongsToShift(s, shiftId: 's1', at: null), isTrue);
      expect(
        belongsToShift(s, shiftId: 's2', at: _noon),
        isFalse,
        reason: 'время в окне, но ссылка на другую смену',
      );
    });

    test('без ссылки — по моменту операции внутри окна смены', () {
      final closed = _shift(open: false, closedAt: DateTime(2026, 12, 2, 20));
      expect(belongsToShift(closed, shiftId: null, at: _noon), isTrue);
      expect(
        belongsToShift(closed, shiftId: null, at: DateTime(2026, 12, 2, 7)),
        isFalse,
      );
      expect(
        belongsToShift(closed, shiftId: null, at: DateTime(2026, 12, 2, 21)),
        isFalse,
      );
    });

    test('неподтверждённая запись (нет времени) — только открытой смене', () {
      expect(belongsToShift(_shift(), shiftId: null, at: null), isTrue);
      final closed = _shift(open: false, closedAt: DateTime(2026, 12, 2, 20));
      expect(belongsToShift(closed, shiftId: null, at: null), isFalse);
    });

    test('окно смены неизвестно — не гадаем', () {
      final s = CashShift(
        id: 's1',
        day: _day,
        openingAmount: 0,
        status: kShiftOpen,
      );
      expect(belongsToShift(s, shiftId: null, at: _noon), isFalse);
    });

    test('возврат без refund_shift_id: of и forShift дают одно и то же', () {
      // Возврат оформлен ДО открытия смены (касса была закрыта). Раньше `of`
      // вычитал его из ожидания открытой смены, а `forShift` — нет: остаток
      // одной смены зависел от пути закрытия.
      final early = _pay(
        'p-x',
        300,
        status: kPayRefunded,
        shiftId: 'older',
        refundedAt: DateTime(2026, 12, 2, 7, 30),
      );
      final shift = _shift();
      final viaOf = CashSummary.of(
        shift: shift,
        payments: const [],
        refunds: <Payment>[early],
        withdrawals: const [],
        expenses: const [],
      );
      final viaForShift = CashSummary.forShift(
        shift: shift,
        payments: const [],
        refunds: <Payment>[early],
        withdrawals: const [],
        expenses: const [],
      );
      expect(viaOf.inDrawer, viaForShift.inDrawer);
      expect(viaOf.cashRefunds, 0);
      // Не исчез молча — показан как «вне смены».
      expect(viaOf.unassignedCount, 1);
      expect(viaOf.unassignedCash, -300);
    });

    test('тот же возврат в окне смены — в обеих сводках', () {
      final inside = _pay(
        'p-y',
        300,
        status: kPayRefunded,
        shiftId: 'older',
        refundedAt: DateTime(2026, 12, 2, 10),
      );
      final shift = _shift();
      final viaOf = CashSummary.of(
        shift: shift,
        payments: const [],
        refunds: <Payment>[inside],
        withdrawals: const [],
        expenses: const [],
      );
      final viaForShift = CashSummary.forShift(
        shift: shift,
        payments: const [],
        refunds: <Payment>[inside],
        withdrawals: const [],
        expenses: const [],
      );
      expect(viaOf.cashRefunds, 300);
      expect(viaForShift.cashRefunds, 300);
      expect(viaOf.unassignedCount, 0);
    });

    test(
      'запись без смены до открытия: of и forShift её одинаково исключают',
      () {
        final orphan = _pay(
          'p-o',
          900,
          shiftId: null,
          createdAt: DateTime(2026, 12, 2, 7),
        );
        final shift = _shift();
        final a = CashSummary.of(
          shift: shift,
          payments: <Payment>[orphan],
          refunds: const [],
          withdrawals: const [],
          expenses: const [],
        );
        final b = CashSummary.forShift(
          shift: shift,
          payments: <Payment>[orphan],
          refunds: const [],
          withdrawals: const [],
          expenses: const [],
        );
        expect(a.grossIncome, 0);
        expect(b.grossIncome, 0);
        expect(a.unassignedCount, 1);
        expect(a.unassignedCash, 900);
      },
    );
  });

  group('Возвраты в кассе — без двойного учёта', () {
    test('«возврат» со статусом paid не вычитается (фантомный возврат)', () {
      // Аудит 6.1.1: платёж создавали сразу с refund_day, а сводка не
      // смотрела статус — он считался и приходом, и возвратом, и из ящика
      // можно было забрать наличные при «сходящейся» смене.
      final sum = CashSummary.of(
        shift: _shift(),
        payments: const [],
        refunds: <Payment>[_pay('fake', 5000)],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.refunds, 0);
      expect(sum.inDrawer, 1000);
    });

    test('полный возврат новой схемы: документ + статус = ОДИН возврат', () {
      final paid = _pay(
        'p-new',
        800,
        status: kPayRefunded,
        refundedAmount: 800,
      );
      final sum = CashSummary.of(
        shift: _shift(opening: 0),
        payments: const [],
        refunds: <Payment>[paid],
        withdrawals: const [],
        expenses: const [],
        refundDocs: <PaymentRefund>[
          _refund('r-new', 'p-new', const MethodAmounts(cash: 800)),
        ],
      );
      expect(sum.refunds, 800);
      expect(sum.cashRefunds, 800);
      expect(sum.inDrawer, -800);
    });
  });

  group('Касса (кассовое место)', () {
    test('id — клиника__код', () {
      expect(cashRegisterId('c1'), 'c1__main');
      expect(cashRegisterId('c1', 'second'), 'c1__second');
    });

    test('остаток на начало ≠ прошлому пересчёту — нужна причина', () {
      const reg = CashRegister(
        id: 'c1__main',
        clinicId: 'c1',
        lastCounted: 5000,
      );
      expect(reg.openingNeedsReason(5000), isFalse);
      expect(reg.openingNeedsReason(4500), isTrue);
      expect(validateShiftOpening(register: reg, opening: 4500), isNotNull);
      expect(
        validateShiftOpening(
          register: reg,
          opening: 4500,
          reason: 'Инкассация 500 после закрытия',
        ),
        isNull,
      );
    });

    test('без прошлого пересчёта сравнивать не с чем', () {
      const reg = CashRegister(id: 'c1__main', clinicId: 'c1');
      expect(reg.openingNeedsReason(123), isFalse);
      expect(validateShiftOpening(register: reg, opening: 123), isNull);
    });

    test('вторая смена на кассе и отрицательный остаток — отказ', () {
      const busy = CashRegister(
        id: 'c1__main',
        clinicId: 'c1',
        openShiftId: 's1',
      );
      expect(validateShiftOpening(register: busy, opening: 0), isNotNull);
      expect(validateShiftOpening(register: null, opening: -1), isNotNull);
    });

    test('чтение документа кассы', () {
      final r = CashRegister.fromMap(<String, dynamic>{
        'id': 'c1__main',
        'clinic_id': 'c1',
        'open_shift_id': 's7',
        'last_counted': 1200,
      });
      expect(r.hasOpenShift, isTrue);
      expect(r.lastCounted, 1200);
      expect(r.name, kMainRegisterName);
      expect(
        () => CashRegister.fromMap(<String, dynamic>{'last_counted': '1200'}),
        throwsFormatException,
      );
    });
  });

  group('Корректировки и внесения', () {
    test('проверка перед записью', () {
      expect(
        validateAdjustment(
          type: kAdjDeposit,
          amount: 500,
          method: kPayCash,
          reason: 'Размен',
        ),
        isNull,
      );
      expect(
        validateAdjustment(
          type: kAdjDeposit,
          amount: 500,
          method: kPayCard,
          reason: 'Размен',
        ),
        isNotNull,
        reason: 'внесение — только наличные',
      );
      expect(
        validateAdjustment(
          type: kAdjCorrectionOut,
          amount: 100,
          method: kPayCash,
          reason: 'ошибка',
        ),
        isNotNull,
        reason: 'причина корректировки — от 10 символов',
      );
      expect(
        validateAdjustment(
          type: kAdjCorrectionIn,
          amount: 0,
          method: kPayCash,
          reason: 'Найдена купюра при пересчёте',
        ),
        isNotNull,
      );
    });

    test('поправки закрытой смены считаются отдельно от её снимка', () {
      final post = postCloseCorrections('s0', <CashAdjustment>[
        _adj('a1', kAdjCorrectionIn, 70, target: 's0'),
        _adj('a2', kAdjCorrectionOut, 20, target: 's0'),
        _adj('a3', kAdjCorrectionOut, 999, target: 'другая'),
        _adj('a4', kAdjCorrectionOut, 999),
      ]);
      expect(post.inAmount, 70);
      expect(post.outAmount, 20);
      expect(post.count, 2);
    });

    test('документ без суммы нечитаем, а не «ноль»', () {
      expect(
        () => CashAdjustment.fromMap(<String, dynamic>{
          'type': kAdjDeposit,
          'amount': '500',
        }),
        throwsFormatException,
      );
    });

    test('нераспознанный тип ящик не трогает', () {
      final a = _adj('a', 'mystery', 100);
      expect(a.affectsDrawer, isFalse);
      expect(a.signedAmount, 0);
    });
  });
}
