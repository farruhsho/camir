// Ключ свободной продажи в «Кассе» (сверка 09.12.2026): та же продажа после
// перезагрузки страницы уходит с id первой попытки, другая — нет.
import 'package:cadmir/features/payments/data/pending_payment_attempts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String key({
    String day = '2026-12-09',
    String? id,
    String name = 'Иванов Иван',
    List<({String service, num price, int qty})>? items,
    num total = 700,
  }) => freeSaleKey(
    day: day,
    patientId: id,
    patientName: name,
    items:
        items ??
        const [
          (service: 'ОАК', price: 300, qty: 1),
          (service: 'Глюкоза', price: 400, qty: 1),
        ],
    total: total,
  );

  test('та же продажа — тот же ключ (порядок позиций и пробелы не важны)', () {
    expect(
      key(
        name: '  иванов   Иван ',
        items: const [
          (service: 'Глюкоза', price: 400, qty: 1),
          (service: 'ОАК ', price: 300, qty: 1),
        ],
      ),
      key(),
    );
  });

  test('другая продажа — другой ключ', () {
    expect(key(total: 800), isNot(key()));
    expect(key(day: '2026-12-10'), isNot(key()));
    expect(key(name: 'Петров Пётр'), isNot(key()));
    expect(key(id: 'p1'), isNot(key(id: 'p2')));
    expect(
      key(items: const [(service: 'ОАК', price: 300, qty: 2)], total: 600),
      isNot(
        key(items: const [(service: 'ОАК', price: 600, qty: 1)], total: 600),
      ),
    );
  });

  test('попытка продажи подписана как продажа, а не приём', () {
    final p = PendingVisitPayment(
      clinicId: 'c',
      visitId: key(),
      attemptId: 'a',
      amount: 700,
      patientName: 'Иванов Иван',
      queueNumber: 0,
      day: '2026-12-09',
      startedAt: DateTime(2026, 12, 9),
    );
    expect(p.isFreeSale, isTrue);
    expect(p.label, startsWith('Продажа в кассе (Иванов Иван)'));
    // «Не дошла» у продажи не отсылает к оплате посещения.
    const miss = PendingCheck(PendingCheckStatus.notLanded);
    expect(miss.textFor(p), contains('«Кассе»'));
    expect(miss.textFor(p), isNot(contains('посещения')));
  });
}
