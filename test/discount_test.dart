import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Скидка на строку чека', () {
    test('уменьшает сумму строки, не трогая цену', () {
      // Цена должна остаться прайсовой: иначе в отчёте по услугам не отличить
      // «продали дешевле» от «изменили прайс».
      const it = PaymentItem(service: 'ОАК', price: 350, qty: 2, discount: 100);
      expect(it.gross, 700);
      expect(it.subtotal, 600);
      expect(it.price, 350);
      expect(it.hasDiscount, isTrue);
    });

    test('процент вычисляется, но не хранится', () {
      // Хранить процент нельзя: 33% от 350 — бесконечная дробь, и сумма,
      // восстановленная из процента, разошлась бы с пробитым чеком.
      const it = PaymentItem(service: 'ОАК', price: 1000, discount: 250);
      expect(it.discountPercent, 25);
    });

    test('строка без скидки ведёт себя как раньше', () {
      const it = PaymentItem(service: 'ОАК', price: 350, qty: 2);
      expect(it.subtotal, 700);
      expect(it.hasDiscount, isFalse);
      expect(it.discountPercent, 0);
      expect(it.toMap().containsKey('discount'), isFalse);
    });

    test('скидка переживает сохранение и чтение', () {
      const it = PaymentItem(service: 'ОАК', price: 350, discount: 50);
      expect(PaymentItem.fromMap(it.toMap()).discount, 50);
    });

    test('старый документ без поля читается как «без скидки»', () {
      final it = PaymentItem.fromMap(<String, dynamic>{
        'service': 'ОАК',
        'price': 350,
        'qty': 1,
      });
      expect(it.discount, 0);
      expect(it.subtotal, 350);
    });
  });

  group('Скидка по чеку', () {
    Payment pay(List<PaymentItem> items, {String? reason}) => Payment(
      id: 'p1',
      patientName: 'Иванов',
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: kPayCash,
      status: kPayPaid,
      day: '2026-08-07',
      discountReason: reason,
    );

    test('сумма скидок и цена до скидок считаются по строкам', () {
      final p = pay(const [
        PaymentItem(service: 'ОАК', price: 350, discount: 50),
        PaymentItem(service: 'АЛТ', price: 200, discount: 20),
      ]);
      expect(p.grossTotal, 550);
      expect(p.discountTotal, 70);
      expect(p.total, 480);
      expect(p.hasDiscount, isTrue);
    });

    test('чек без скидок не считается скидочным', () {
      final p = pay(const [PaymentItem(service: 'ОАК', price: 350)]);
      expect(p.discountTotal, 0);
      expect(p.hasDiscount, isFalse);
    });
  });

  group('Проверка скидок', () {
    test('скидка больше стоимости строки отклоняется', () {
      // Иначе чек ушёл бы в минус — то есть выдача денег из кассы под видом
      // продажи.
      final err = validateDiscounts(
        items: const [PaymentItem(service: 'ОАК', price: 350, discount: 400)],
        reason: 'акция',
      );
      expect(err, contains('больше стоимости'));
    });

    test('скидка ровно в стоимость услуги допустима', () {
      // Бесплатное оказание — законный случай (сотруднику, по договору).
      final err = validateDiscounts(
        items: const [PaymentItem(service: 'ОАК', price: 350, discount: 350)],
        reason: 'сотруднику клиники',
      );
      expect(err, isNull);
    });

    test('отрицательная скидка отклоняется', () {
      final err = validateDiscounts(
        items: const [PaymentItem(service: 'ОАК', price: 350, discount: -10)],
        reason: 'акция',
      );
      expect(err, contains('отрицательной'));
    });

    test('скидка без основания отклоняется', () {
      // Без него «скидка 50%» — это канал вывода денег: сумма меньше,
      // объяснения нет.
      expect(
        validateDiscounts(
          items: const [PaymentItem(service: 'ОАК', price: 350, discount: 50)],
          reason: null,
        ),
        contains('основание'),
      );
      expect(
        validateDiscounts(
          items: const [PaymentItem(service: 'ОАК', price: 350, discount: 50)],
          reason: '  -  ',
        ),
        contains('основание'),
      );
    });

    test('чек без скидок основания не требует', () {
      final err = validateDiscounts(
        items: const [PaymentItem(service: 'ОАК', price: 350)],
        reason: null,
      );
      expect(err, isNull);
    });
  });
}
