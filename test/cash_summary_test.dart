import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

const String _day = '2026-08-02';

/// Смена открыта в 08:00. Записи без `shift_id` относятся к смене по моменту
/// операции (общее правило `belongsToShift`), поэтому фикстуры по умолчанию
/// создаются в 12:00 — внутри окна смены, как и легаси-записи, проведённые в
/// ней до появления поля.
final DateTime _opened = DateTime(2026, 8, 2, 8);
final DateTime _noon = DateTime(2026, 8, 2, 12);

Payment _pay({
  required String id,
  required num total,
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  String? shiftId,
  String? refundShiftId,
  DateTime? createdAt,
  DateTime? refundedAt,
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
  refundShiftId: refundShiftId,
  createdAt: createdAt ?? _noon,
  refundedAt: refundedAt,
  refundDay: status == kPayRefunded ? _day : null,
);

CashExpense _expense({
  required String id,
  required num amount,
  String method = kPayCash,
  String category = 'Аренда',
  String? shiftId,
}) => CashExpense(
  id: id,
  amount: amount,
  category: category,
  method: method,
  day: _day,
  shiftId: shiftId,
  createdAt: _noon,
);

CashWithdrawal _withdrawal({
  required String id,
  required num amount,
  String? shiftId,
}) => CashWithdrawal(
  id: id,
  amount: amount,
  day: _day,
  shiftId: shiftId,
  createdAt: _noon,
);

CashShift _shift({
  String id = 's1',
  num opening = 1000,
  bool open = true,
  DateTime? closedAt,
}) => CashShift(
  id: id,
  day: _day,
  openedAt: _opened,
  closedAt: closedAt,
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

  group('Разбивки в том же охвате, что и итоги', () {
    // РАНЬШЕ разбивки считались экраном и печатным отчётом по ВСЕМ платежам
    // дня, а итоги рядом приходили из сводки, сужённой до открытой смены. Две
    // разные выборки стояли в одной таблице со знаками «−» и выделенным
    // итогом: строки не складывались, и сверить кассу по отчёту было нельзя.
    final shift = _shift(id: 'sh-2');

    test('приход по способам сужается до открытой смены', () {
      final sum = CashSummary.of(
        shift: shift,
        payments: [
          _pay(id: 'p-prev', total: 700, shiftId: 'sh-1'),
          _pay(id: 'p-mine', total: 300, shiftId: 'sh-2'),
        ],
        refunds: const [],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.grossIncome, 300, reason: 'выручка чужой смены не моя');
      expect(sum.incomeByMethod[kPayCash], 300);
      // Сумма разбивки обязана совпадать с приходом — иначе таблица врёт.
      expect(
        sum.incomeByMethod.values.fold<num>(0, (a, b) => a + b),
        sum.grossIncome,
      );
    });

    test('смешанный платёж разносится по частям и сходится с приходом', () {
      final sum = CashSummary.of(
        shift: null,
        payments: [
          _pay(
            id: 'p1',
            total: 1000,
            method: kPayMixed,
            splits: <String, num>{kPayCash: 400, kPayCard: 600},
          ),
        ],
        refunds: const [],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.incomeByMethod[kPayCash], 400);
      expect(sum.incomeByMethod[kPayCard], 600);
      expect(
        sum.incomeByMethod.values.fold<num>(0, (a, b) => a + b),
        sum.grossIncome,
      );
    });

    test('расходы по статьям сужаются так же, как их итог', () {
      final sum = CashSummary.of(
        shift: shift,
        payments: const [],
        refunds: const [],
        withdrawals: const [],
        expenses: [
          _expense(
            id: 'e1',
            amount: 100,
            category: 'Хозтовары',
            shiftId: 'sh-2',
          ),
          _expense(
            id: 'e2',
            amount: 50,
            category: 'хозтовары',
            shiftId: 'sh-2',
          ),
          _expense(id: 'e3', amount: 999, category: 'Прочее', shiftId: 'sh-1'),
        ],
      );
      // Регистр не должен плодить две строки об одной статье.
      expect(sum.expensesByCategory.length, 1);
      expect(sum.expensesByCategory.values.first, 150);
      expect(
        sum.expensesByCategory.values.fold<num>(0, (a, b) => a + b),
        sum.expenses,
        reason: 'итог расходов и разбивка считаются по одной выборке',
      );
    });

    test('наличная цепочка ящика сходится в inDrawer', () {
      // Именно эта арифметика печатается в отчёте отдельной таблицей: все
      // слагаемые наличные, поэтому итог получается их сложением, а не
      // смешением способов оплаты.
      final sum = CashSummary.of(
        shift: shift,
        payments: [
          _pay(id: 'p1', total: 500),
          _pay(id: 'p2', total: 800, method: kPayCard),
        ],
        refunds: [_pay(id: 'r1', total: 100, status: kPayRefunded)],
        withdrawals: [_withdrawal(id: 'w1', amount: 200, shiftId: 'sh-2')],
        expenses: [_expense(id: 'e1', amount: 50, shiftId: 'sh-2')],
      );
      expect(
        sum.opening +
            sum.cashIncome -
            sum.cashRefunds -
            sum.withdrawals -
            sum.cashExpenses,
        sum.inDrawer,
      );
      // Карта в ящик не попадает, но в оборот попадает — это и есть причина,
      // по которой одна таблица на то и другое не годилась.
      expect(sum.cashIncome, 500);
      expect(sum.grossIncome, 1300);
    });
  });

  group('Возврат относится к смене, в которой отдали деньги', () {
    test('возврат вчерашнего чека вычитается из СЕГОДНЯШНЕГО ящика', () {
      // Раньше возврат относили к смене ПЛАТЕЖА: чек вчерашней смены,
      // возвращённый сегодня, выпадал из сегодняшней сверки. Кассир отдавал
      // пациенту наличные, а при закрытии ему писали недостачу.
      final sum = CashSummary.of(
        shift: _shift(id: 'today'),
        payments: const [],
        refunds: [
          _pay(
            id: 'p-yesterday',
            total: 5000,
            status: kPayRefunded,
            shiftId: 'yesterday',
            refundShiftId: 'today',
          ),
        ],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.cashRefunds, 5000);
      expect(sum.inDrawer, 1000 - 5000);
    });

    test('возврат, оформленный в ДРУГУЮ смену, сюда не попадает', () {
      final sum = CashSummary.of(
        shift: _shift(id: 'today'),
        payments: const [],
        refunds: [
          _pay(
            id: 'p1',
            total: 700,
            status: kPayRefunded,
            shiftId: 'today',
            refundShiftId: 'other',
          ),
        ],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.cashRefunds, 0);
    });
  });

  group('Сводка смены прошлого дня', () {
    // Смена, забытая открытой, закрывается позже — и её ожидание считается
    // строго по её shift_id. Записи без смены в обычной сводке приписываются
    // текущему срезу, но для смены недельной давности это означало бы
    // посчитать в её ожидании чужие деньги.
    test('учитываются только движения этой смены', () {
      final shift = _shift(id: 'old', opening: 2000);
      final sum = CashSummary.forShift(
        shift: shift,
        payments: [
          _pay(id: 'mine', total: 1500, shiftId: 'old'),
          _pay(id: 'other', total: 9000, shiftId: 'new'),
          // Запись без смены, сделанная ДО открытия этой смены, — чужие
          // деньги: к смене её относило бы только старое «всё без shift_id —
          // текущей смене».
          _pay(id: 'orphan', total: 4000, createdAt: DateTime(2026, 8, 1, 12)),
        ],
        refunds: const [],
        withdrawals: [_withdrawal(id: 'w', amount: 500, shiftId: 'old')],
        expenses: [_expense(id: 'e', amount: 200, shiftId: 'new')],
      );
      expect(sum.cashIncome, 1500);
      expect(sum.withdrawals, 500);
      expect(sum.cashExpenses, 0);
      expect(sum.inDrawer, 2000 + 1500 - 500);
    });

    test('старый возврат без поля смены возврата — по моменту возврата', () {
      // РАНЬШЕ forShift относил такой возврат к смене ПЛАТЕЖА, а `of` — к
      // текущей открытой смене (аудит, расхождение G). Возврат, оформленный
      // после полуночи из ящика ещё открытой вчерашней смены, при закрытии
      // её «как смены прошлого дня» выпадал из расчёта, если платёж был из
      // более ранней смены, — и кассиру писали недостачу. Теперь решает
      // момент возврата: деньги ушли из того ящика, что был открыт.
      final sum = CashSummary.forShift(
        shift: _shift(id: 'old'),
        payments: const [],
        refunds: [
          _pay(
            id: 'r',
            total: 300,
            status: kPayRefunded,
            shiftId: 'older',
            refundedAt: DateTime(2026, 8, 3, 0, 30),
          ),
        ],
        withdrawals: const [],
        expenses: const [],
      );
      expect(sum.cashRefunds, 300);
    });
  });
}
