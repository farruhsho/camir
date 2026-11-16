import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

Invoice _inv({
  String id = 'i1',
  num total = 5000,
  String status = kInvoiceOpen,
  String day = '2026-08-07',
}) => Invoice(
  id: id,
  patientName: 'Иванов',
  items: [PaymentItem(service: 'Пакет обследования', price: total)],
  total: total,
  status: status,
  day: day,
);

Payment _pay({
  String id = 'p1',
  required String invoiceId,
  required num total,
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: [PaymentItem(service: 'Оплата по счёту', price: total)],
  total: total,
  method: kPayCash,
  status: status,
  day: '2026-08-07',
  invoiceId: invoiceId,
);

void main() {
  group('Остаток по счёту', () {
    test('частичная оплата оставляет долг', () {
      final b = balancesOf(
        [_inv(total: 5000)],
        [_pay(invoiceId: 'i1', total: 2000)],
      ).single;
      expect(b.paid, 2000);
      expect(b.due, 3000);
      expect(b.isSettled, isFalse);
      expect(b.paidShare, closeTo(0.4, 0.001));
    });

    test('несколько оплат складываются и закрывают счёт', () {
      final b = balancesOf(
        [_inv(total: 5000)],
        [
          _pay(id: 'p1', invoiceId: 'i1', total: 2000),
          _pay(id: 'p2', invoiceId: 'i1', total: 3000),
        ],
      ).single;
      expect(b.due, 0);
      expect(b.isSettled, isTrue);
    });

    test('ВОЗВРАЩЁННЫЙ платёж долг не гасит', () {
      // Деньги вернулись пациенту — значит он снова должен. Иначе возврат
      // обнулял бы задолженность бесплатно.
      final b = balancesOf(
        [_inv(total: 5000)],
        [
          _pay(id: 'p1', invoiceId: 'i1', total: 2000),
          _pay(id: 'p2', invoiceId: 'i1', total: 3000, status: kPayRefunded),
        ],
      ).single;
      expect(b.paid, 2000);
      expect(b.due, 3000);
    });

    test('платежи чужого счёта не засчитываются', () {
      final b = balancesOf(
        [_inv(id: 'i1', total: 5000)],
        [_pay(invoiceId: 'i2', total: 5000)],
      ).single;
      expect(b.due, 5000);
      expect(b.untouched, isTrue);
    });

    test('переплата не превращается в отрицательный долг', () {
      // Иначе она спряталась бы за нулём вместо того, чтобы быть замеченной.
      final b = balancesOf(
        [_inv(total: 1000)],
        [_pay(invoiceId: 'i1', total: 1500)],
      ).single;
      expect(b.due, 0);
      expect(b.overpaid, 500);
    });
  });

  group('Список задолженностей', () {
    test('самые старые долги сверху', () {
      // Чем дольше висит долг, тем меньше шансов вернуть: разбирать надо
      // с хвоста, а не с крупных сумм.
      final debts = outstandingDebts(
        balancesOf([
          _inv(id: 'свежий', total: 9000, day: '2026-08-07'),
          _inv(id: 'старый', total: 500, day: '2026-06-01'),
        ], const []),
      );
      expect(debts.first.invoice.id, 'старый');
    });

    test('оплаченные и аннулированные в долги не попадают', () {
      final debts = outstandingDebts(
        balancesOf(
          [
            _inv(id: 'закрыт', total: 1000),
            _inv(id: 'аннулирован', total: 2000, status: kInvoiceCancelled),
            _inv(id: 'должен', total: 3000),
          ],
          [_pay(invoiceId: 'закрыт', total: 1000)],
        ),
      );
      expect(debts.map((d) => d.invoice.id), ['должен']);
    });

    test('общая задолженность суммируется', () {
      final balances = balancesOf(
        [_inv(id: 'a', total: 1000), _inv(id: 'b', total: 2000)],
        [_pay(invoiceId: 'a', total: 400)],
      );
      expect(totalDebt(balances), 2600);
    });

    test('пустой список долгов даёт ноль', () {
      expect(totalDebt(const []), 0);
    });
  });

  group('Приём оплаты по счёту', () {
    InvoiceBalance bal(num total, num paid) => InvoiceBalance(
      invoice: _inv(total: total),
      paid: paid,
    );

    test('оплата в пределах остатка принимается', () {
      expect(
        validateInvoicePayment(balance: bal(5000, 2000), amount: 3000),
        isNull,
      );
    });

    test('больше остатка принять нельзя', () {
      // Лишние деньги в кассе ничем не объясняются и всплывут расхождением
      // при закрытии смены.
      expect(
        validateInvoicePayment(balance: bal(5000, 2000), amount: 3500),
        contains('осталось'),
      );
    });

    test('нулевая и отрицательная оплата отклоняются', () {
      expect(
        validateInvoicePayment(balance: bal(5000, 0), amount: 0),
        contains('больше нуля'),
      );
      expect(
        validateInvoicePayment(balance: bal(5000, 0), amount: -100),
        contains('больше нуля'),
      );
    });

    test('по аннулированному счёту оплату не принимают', () {
      final b = InvoiceBalance(
        invoice: _inv(status: kInvoiceCancelled),
        paid: 0,
      );
      expect(
        validateInvoicePayment(balance: b, amount: 100),
        contains('аннулирован'),
      );
    });
  });

  group('Возврат платежа возвращает долг', () {
    test('счёт, закрытый оплатой, после возврата снова долг', () {
      // РАНЬШЕ долг определялся статусом счёта: `settleIfPaid` ставил `paid`,
      // счёт уходил из списка НАВСЕГДА, и возврат платежа его не возвращал.
      // Деньги пациенту вернули, услуга осталась неоплаченной, обязательство
      // исчезло из учёта бесследно.
      final balances = balancesOf(
        [_inv(total: 5000, status: kInvoicePaid)],
        [_pay(invoiceId: 'i1', total: 5000, status: kPayRefunded)],
      );
      final b = balances.single;
      expect(b.paid, 0, reason: 'возвращённый платёж не считается оплатой');
      expect(b.due, 5000);
      expect(b.isSettled, isFalse);

      final debts = outstandingDebts(balances);
      expect(debts.length, 1);
      expect(totalDebt(balances), 5000);
    });

    test('такой счёт помечен, чтобы кассир не принял оплату дважды', () {
      final b = balancesOf(
        [_inv(total: 5000, status: kInvoicePaid)],
        [_pay(invoiceId: 'i1', total: 5000, status: kPayRefunded)],
      ).single;
      expect(b.reopenedByRefund, isTrue);
    });

    test('честно оплаченный счёт в долгах не появляется', () {
      // Обратная сторона: условие по арифметике не должно вернуть в список
      // всё, что когда-либо было оплачено.
      final balances = balancesOf(
        [_inv(total: 5000, status: kInvoicePaid)],
        [_pay(invoiceId: 'i1', total: 5000)],
      );
      expect(outstandingDebts(balances), isEmpty);
      expect(totalDebt(balances), 0);
      expect(balances.single.reopenedByRefund, isFalse);
    });

    test('аннулированный счёт долгом не становится никогда', () {
      // Даже с нулевой оплатой: аннулирование — это решение не брать деньги.
      final balances = balancesOf([
        _inv(total: 5000, status: kInvoiceCancelled),
      ], const []);
      expect(outstandingDebts(balances), isEmpty);
      expect(totalDebt(balances), 0);
    });

    test('частичный возврат оставляет частичный долг', () {
      final balances = balancesOf(
        [_inv(total: 5000, status: kInvoicePaid)],
        [
          _pay(id: 'p1', invoiceId: 'i1', total: 3000),
          _pay(id: 'p2', invoiceId: 'i1', total: 2000, status: kPayRefunded),
        ],
      );
      expect(balances.single.paid, 3000);
      expect(balances.single.due, 2000);
      expect(outstandingDebts(balances).single.due, 2000);
    });
  });
}
