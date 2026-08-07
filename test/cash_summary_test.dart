import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

const String _day = '2026-08-02';

Payment _pay({
  required String id,
  required num total,
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  String? shiftId,
}) => Payment(
  id: id,
  patientName: 'Иванов И.',
  items: <PaymentItem>[PaymentItem(service: 'ОАК', price: total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: _day,
  shiftId: shiftId,
);

CashExpense _expense({
  required String id,
  required num amount,
  String method = kPayCash,
  String? shiftId,
}) => CashExpense(
  id: id,
  amount: amount,
  category: 'Аренда',
  method: method,
  day: _day,
  shiftId: shiftId,
);

CashWithdrawal _withdrawal({
  required String id,
  required num amount,
  String? shiftId,
}) => CashWithdrawal(id: id, amount: amount, day: _day, shiftId: shiftId);

CashShift _shift({String id = 's1', num opening = 1000, bool open = true}) =>
    CashShift(
      id: id,
      day: _day,
      openingAmount: opening,
      status: open ? kShiftOpen : kShiftClosed,
    );

void main() {
  group('CashSummary — денежный ящик считает только наличные', () {
    test('карта и перевод не попадают в остаток, но попадают в выручку', () {
      final s = CashSummary.of(
        shift: _shift(opening: 1000),
        payments: <Payment>[
          _pay(id: 'p1', total: 500),
          _pay(id: 'p2', total: 700, method: kPayCard),
          _pay(id: 'p3', total: 300, method: kPayTransfer),
        ],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.grossIncome, 1500, reason: 'выручка — по всем способам');
      expect(s.cashIncome, 500, reason: 'в ящик легли только наличные');
      expect(s.inDrawer, 1500, reason: '1000 остаток + 500 наличных');
    });

    test('смешанный платёж отдаёт в ящик только наличную часть', () {
      final s = CashSummary.of(
        shift: _shift(opening: 0),
        payments: <Payment>[
          _pay(
            id: 'p1',
            total: 1000,
            method: kPayMixed,
            splits: <String, num>{kPayCash: 400, kPayCard: 600},
          ),
        ],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.grossIncome, 1000);
      expect(s.cashIncome, 400);
      expect(s.inDrawer, 400);
    });

    test('безналичный расход не уменьшает остаток в ящике', () {
      final s = CashSummary.of(
        shift: _shift(opening: 1000),
        payments: const <Payment>[],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: <CashExpense>[
          _expense(id: 'e1', amount: 200),
          _expense(id: 'e2', amount: 300, method: kPayCard),
        ],
      );
      expect(s.expenses, 500, reason: 'на прибыль влияют оба расхода');
      expect(s.cashExpenses, 200, reason: 'из ящика ушли только наличные');
      expect(s.inDrawer, 800, reason: '1000 − 200, карта ящик не трогает');
    });

    test('возврат вынимает из ящика только наличную часть', () {
      final s = CashSummary.of(
        shift: _shift(opening: 0),
        payments: <Payment>[_pay(id: 'p1', total: 1000)],
        refunds: <Payment>[
          _pay(id: 'p0', total: 900, method: kPayCard, status: kPayRefunded),
        ],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.refunds, 900);
      expect(s.cashRefunds, 0);
      expect(s.inDrawer, 1000, reason: 'возврат ушёл на карту, не из ящика');
    });

    test('изъятие всегда уменьшает ящик', () {
      final s = CashSummary.of(
        shift: _shift(opening: 500),
        payments: <Payment>[_pay(id: 'p1', total: 1000)],
        refunds: const <Payment>[],
        withdrawals: <CashWithdrawal>[_withdrawal(id: 'w1', amount: 700)],
        expenses: const <CashExpense>[],
      );
      expect(s.withdrawals, 700);
      expect(s.inDrawer, 800);
    });
  });

  group('CashSummary — привязка к смене', () {
    test('операции чужой смены в расчёт не попадают', () {
      final s = CashSummary.of(
        shift: _shift(id: 's2', opening: 100),
        payments: <Payment>[
          _pay(id: 'p1', total: 500, shiftId: 's2'),
          _pay(id: 'p2', total: 900, shiftId: 's1'), // первая смена этого дня
        ],
        refunds: const <Payment>[],
        withdrawals: <CashWithdrawal>[
          _withdrawal(id: 'w1', amount: 50, shiftId: 's1'),
        ],
        expenses: const <CashExpense>[],
      );
      expect(s.paymentsCount, 1);
      expect(s.grossIncome, 500);
      expect(s.withdrawals, 0, reason: 'изъятие было в прошлой смене');
      expect(s.inDrawer, 600);
    });

    test('записи без shift_id (легаси) относятся к текущей смене', () {
      final s = CashSummary.of(
        shift: _shift(id: 's2', opening: 0),
        payments: <Payment>[_pay(id: 'p1', total: 400)],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.paymentsCount, 1);
      expect(s.inDrawer, 400);
    });

    test('без открытой смены берётся весь день, а остаток на начало = 0', () {
      final s = CashSummary.of(
        shift: _shift(open: false, opening: 5000),
        payments: <Payment>[
          _pay(id: 'p1', total: 500, shiftId: 's1'),
          _pay(id: 'p2', total: 300, shiftId: 's2'),
        ],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.hasOpenShift, isFalse);
      expect(s.opening, 0);
      expect(s.paymentsCount, 2);
      expect(s.inDrawer, 800, reason: 'движение наличных за день');
    });
  });

  group('CashSummary — производные показатели', () {
    test('net = выручка − возвраты − расходы (изъятия не в счёт)', () {
      final s = CashSummary.of(
        shift: _shift(opening: 0),
        payments: <Payment>[_pay(id: 'p1', total: 1000)],
        refunds: <Payment>[_pay(id: 'p0', total: 200, status: kPayRefunded)],
        withdrawals: <CashWithdrawal>[_withdrawal(id: 'w1', amount: 400)],
        expenses: <CashExpense>[_expense(id: 'e1', amount: 100)],
      );
      expect(s.net, 700);
    });

    test('средний чек равен нулю, когда платежей не было', () {
      final s = CashSummary.of(
        shift: null,
        payments: const <Payment>[],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
      );
      expect(s.averageCheck, 0);
      expect(s.inDrawer, 0);
    });
  });
}
