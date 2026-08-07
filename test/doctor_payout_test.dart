import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:flutter_test/flutter_test.dart';

Payment _pay({
  String id = 'p1',
  required List<PaymentItem> items,
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: status,
  day: '2026-08-07',
);

num? Function(String) _rates(Map<String, num?> m) =>
    (id) => m[id];

void main() {
  group('Выработка специалиста', () {
    test('считается по строкам, где он исполнитель', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(
                service: 'Фиброскан',
                price: 2500,
                performerId: 'doc-1',
                performerName: 'Сидорова А. А.',
              ),
              PaymentItem(service: 'ОАК', price: 350),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': 20}),
      );
      expect(e.single.performerId, 'doc-1');
      expect(
        e.single.revenue,
        2500,
        reason: 'ОАК без исполнителя не считается',
      );
      expect(e.single.accrued, 500);
    });

    test('ВОЗВРАЩЁННЫЙ чек в выработку не идёт', () {
      // Врач не заработал на услуге, деньги за которую вернули пациенту.
      final e = earningsByPerformer(
        payments: [
          _pay(
            id: 'ok',
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
          _pay(
            id: 'возврат',
            status: kPayRefunded,
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': 50}),
      );
      expect(e.single.revenue, 1000);
      expect(e.single.accrued, 500);
    });

    test('скидка уменьшает выработку', () {
      // Процент считается от того, что реально взяли, а не от прайса.
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(
                service: 'Приём',
                price: 1000,
                performerId: 'doc-1',
                discount: 200,
              ),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': 10}),
      );
      expect(e.single.revenue, 800);
      expect(e.single.accrued, 80);
    });

    test('количество в строке учитывается', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(
                service: 'Инъекция',
                price: 100,
                qty: 3,
                performerId: 'doc-1',
              ),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': 10}),
      );
      expect(e.single.revenue, 300);
      expect(e.single.itemsCount, 3);
    });

    test('без ставки начисление не выдумывается', () {
      // «Ставка не задана» и «ставка ноль» — разные вещи: во втором случае врач
      // на окладе, в первом про него забыли.
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': null}),
      );
      expect(e.single.hasRate, isFalse);
      expect(e.single.accrued, isNull);
      expect(e.single.revenue, 1000, reason: 'выработка видна и без ставки');
    });

    test('нулевая ставка даёт нулевое начисление, а не «неизвестно»', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(service: 'Приём', price: 1000, performerId: 'doc-1'),
            ],
          ),
        ],
        rateOf: _rates({'doc-1': 0}),
      );
      expect(e.single.hasRate, isTrue);
      expect(e.single.accrued, 0);
    });

    test('самая большая выработка сверху', () {
      final e = earningsByPerformer(
        payments: [
          _pay(
            items: const [
              PaymentItem(service: 'A', price: 100, performerId: 'мало'),
              PaymentItem(service: 'B', price: 9000, performerId: 'много'),
            ],
          ),
        ],
        rateOf: _rates({}),
      );
      expect(e.first.performerId, 'много');
    });
  });

  group('Идентификатор начисления', () {
    test('склеивается из клиники, специалиста и периода', () {
      // Повторное начисление за тот же месяц не пройдёт даже мимо приложения:
      // документ с таким id уже существует.
      final id = payoutDocId(
        clinicId: 'c1',
        performerId: 'doc-1',
        fromIso: '2026-08-01',
        toIso: '2026-08-31',
      );
      expect(id, 'c1__doc-1__2026-08-01_2026-08-31');
    });

    test('разные периоды дают разные идентификаторы', () {
      final a = payoutDocId(
        clinicId: 'c1',
        performerId: 'd',
        fromIso: '2026-08-01',
        toIso: '2026-08-31',
      );
      final b = payoutDocId(
        clinicId: 'c1',
        performerId: 'd',
        fromIso: '2026-09-01',
        toIso: '2026-09-30',
      );
      expect(a, isNot(b));
    });
  });

  group('Проверка перед начислением', () {
    PerformerEarnings e({num? percent, num revenue = 1000}) =>
        PerformerEarnings(
          performerId: 'd',
          performerName: 'Сидорова',
          revenue: revenue,
          itemsCount: 1,
          percent: percent,
        );

    test('без ставки начислять нельзя', () {
      expect(validatePayout(e(percent: null)), contains('ставка'));
    });

    test('ставка вне 0–100 отклоняется', () {
      expect(validatePayout(e(percent: 150)), contains('от 0 до 100'));
      expect(validatePayout(e(percent: -5)), contains('от 0 до 100'));
    });

    test('без выработки начислять нечего', () {
      expect(validatePayout(e(percent: 20, revenue: 0)), contains('выработки'));
    });

    test('нулевое начисление отклоняется', () {
      expect(validatePayout(e(percent: 0)), contains('нулевым'));
    });

    test('нормальный случай проходит', () {
      expect(validatePayout(e(percent: 20)), isNull);
    });
  });
}
