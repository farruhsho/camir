import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:flutter_test/flutter_test.dart';

Payment _pay({
  required String id,
  required List<PaymentItem> items,
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: status,
  day: '2026-08-10',
);

void main() {
  group('Выработка по исполнителю', () {
    test('позиция без исполнителя в выработку не попадает', () {
      // Это и было состояние проекта: performer_id не записывался ниоткуда,
      // поэтому выработка всегда выходила пустой, а экран читался как
      // «специалисты ничего не принесли».
      final earnings = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'Приём', price: 1000)],
          ),
        ],
        rateOf: (_) => 20,
      );
      expect(earnings, isEmpty);
    });

    test('позиция с исполнителем даёт выработку и начисление', () {
      final earnings = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(
                service: 'Приём',
                price: 1000,
                performerId: 'doc-1',
                performerName: 'Иванов И.И.',
              ),
            ],
          ),
        ],
        rateOf: (_) => 20,
      );
      expect(earnings.length, 1);
      expect(earnings.first.performerName, 'Иванов И.И.');
      expect(earnings.first.revenue, 1000);
      expect(earnings.first.accrued, 200);
    });

    test('возвращённый чек в выработку не идёт', () {
      // Иначе процент начислялся бы с денег, которые вернули пациенту.
      final earnings = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            status: kPayRefunded,
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: (_) => 20,
      );
      expect(earnings, isEmpty);
    });

    test('без ставки выработка видна, а начисление — null, не ноль', () {
      // Ноль означал бы «решили не платить», отсутствие — «ставку не задали».
      // Это разные вещи, и на экране они подписаны по-разному.
      final earnings = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: (_) => null,
      );
      expect(earnings.first.revenue, 1000);
      expect(earnings.first.accrued, isNull);
      expect(earnings.first.hasRate, isFalse);
    });

    test('ставка 0 — это решение, а не отсутствие ставки', () {
      final earnings = earningsByPerformer(
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: (_) => 0,
      );
      expect(earnings.first.hasRate, isTrue, reason: 'оклад, а не «не решили»');
      expect(earnings.first.accrued, 0);
    });

    test('смешанный чек: часть зачтена, часть нет', () {
      // Так выглядит реальный чек после подключения выбора специалиста:
      // консультация на врача, расходник — ни на кого.
      final payments = [
        _pay(
          id: 'p1',
          items: const [
            PaymentItem(
              service: 'Консультация',
              price: 800,
              performerId: 'doc-1',
            ),
            PaymentItem(service: 'Расходник', price: 200),
          ],
        ),
      ];
      final earnings = earningsByPerformer(
        payments: payments,
        rateOf: (_) => 50,
      );
      expect(earnings.first.revenue, 800);
      expect(earnings.first.accrued, 400);

      // Непривязанные 200 сом не исчезают: их считает экран «Выработка»
      // отдельной строкой, иначе разница между чеком и выработкой выглядела
      // бы необъяснимой.
      num unassigned = 0;
      for (final p in payments) {
        for (final i in p.items) {
          final id = i.performerId;
          if (id == null || id.isEmpty) unassigned += i.subtotal;
        }
      }
      expect(unassigned, 200);
      expect(earnings.first.revenue + unassigned, payments.first.total);
    });
  });
}
