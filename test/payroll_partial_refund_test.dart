import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:flutter_test/flutter_test.dart';

/// Выработка с частичными возвратами новой схемы.
///
/// Раньше возврат был только полным, и выработка просто пропускала
/// возвращённый чек. С частичными возвратами пропуск чека недоплатил бы
/// врачу, а учёт целиком — переплатил бы за возвращённые деньги. Сумма
/// возврата берётся из ОДНОГО места (`retainedAmount`), поэтому полный
/// возврат новой схемы (документ + статус «refunded» на платеже) не
/// вычитается дважды.
Payment _pay({
  required String id,
  required List<PaymentItem> items,
  String status = kPayPaid,
  num? refunded,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: status,
  day: '2026-11-10',
  refundedAmount: refunded,
);

void main() {
  group('Выработка и частичный возврат', () {
    test('чек одного врача: выработка — остаток после возврата', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            refunded: 300,
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc'),
            ],
          ),
        ],
        rateOf: (_) => 10,
      ).single;
      expect(e.revenue, 700);
      expect(e.accrued, 70);
      expect(e.partialRefundChecks, 1);
    });

    test('чек двух врачей: возврат делится пропорционально строкам', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            refunded: 200,
            items: const [
              PaymentItem(service: 'Фиброскан', price: 600, performerId: 'a'),
              PaymentItem(service: 'Приём', price: 400, performerId: 'b'),
            ],
          ),
        ],
        rateOf: (_) => 10,
      );
      final byId = {for (final x in e) x.performerId: x};
      expect(byId['a']!.revenue, 480);
      expect(byId['b']!.revenue, 320);
      // Сумма строк = остаток чека: ни тыйына не потеряно и не добавлено.
      expect(byId['a']!.revenue + byId['b']!.revenue, 800);
      expect(byId['a']!.partialRefundChecks, 1);
    });

    test('полный возврат новой схемы не вычитается дважды', () {
      // Документ возврата + статус «refunded» на платеже — ОДИН возврат.
      // Двойной вычет дал бы отрицательную выработку вместо нуля.
      final e = earningsByPerformer(
        payments: [
          _pay(
            id: 'full',
            status: kPayRefunded,
            refunded: 1000,
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc'),
            ],
          ),
          _pay(
            id: 'ok',
            items: const [
              PaymentItem(service: 'Приём', price: 500, performerId: 'doc'),
            ],
          ),
        ],
        rateOf: (_) => 10,
      ).single;
      expect(e.revenue, 500);
      expect(e.partialRefundChecks, 0);
    });

    test('старый полный возврат (без refunded_amount) — чек не идёт', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            id: 'legacy',
            status: kPayRefunded,
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc'),
            ],
          ),
        ],
        rateOf: (_) => 10,
      );
      expect(e, isEmpty);
    });

    test('округление до тыйына: сумма строк равна остатку', () {
      final p = _pay(
        id: 'p1',
        refunded: 100,
        items: const [
          PaymentItem(service: 'А', price: 100),
          PaymentItem(service: 'Б', price: 100),
          PaymentItem(service: 'В', price: 100),
        ],
      );
      final kept = retainedItemAmounts(p);
      expect(kept.fold<num>(0, (a, b) => a + b), 200);
      for (final k in kept) {
        expect((k * 100).round(), anyOf(6667, 6666));
      }
    });

    test('выручка без исполнителя считается тем же правилом', () {
      final p = _pay(
        id: 'p1',
        refunded: 500,
        items: const [
          PaymentItem(service: 'Приём', price: 1000, performerId: 'doc'),
          PaymentItem(service: 'ОАК', price: 1000),
        ],
      );
      final un = unassignedRevenue([p]);
      final e = earningsByPerformer(payments: [p], rateOf: (_) => 10).single;
      expect(un.revenue, 750);
      expect(e.revenue, 750);
      // Сложенные вместе — ровно то, что осталось у клиники.
      expect(un.revenue + e.revenue, p.retainedAmount);
    });

    test('без возврата строки не меняются', () {
      final p = _pay(
        id: 'p1',
        items: const [
          PaymentItem(service: 'Приём', price: 1000, discount: 100),
        ],
      );
      expect(retainedItemAmounts(p), [900]);
    });
  });
}
