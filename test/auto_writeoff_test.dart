import 'package:cadmir/features/inventory/domain/stock_math.dart';
import 'package:cadmir/features/service_costing/domain/auto_writeoff.dart';
import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:flutter_test/flutter_test.dart';

ServiceMaterial _m(String serviceId, String productId, {num qty = 1}) =>
    ServiceMaterial(
      id: '$serviceId-$productId',
      serviceId: serviceId,
      productId: productId,
      productName: productId,
      qtyPerService: qty,
    );

WriteOffLine _line(String product, num qty) =>
    WriteOffLine(productId: product, productName: product, qty: qty);

void main() {
  group('План списания', () {
    test('берёт нормы только своей услуги', () {
      final p = planWriteOff(
        serviceId: 'oak',
        materials: [_m('oak', 'реактив', qty: 2), _m('фиброскан', 'гель')],
      );
      expect(p.lines.map((l) => l.productId), ['реактив']);
      expect(p.lines.single.qty, 2);
    });

    test('количество умножает норму', () {
      // Два ОАК расходуют вдвое больше реактива.
      final p = planWriteOff(
        serviceId: 'oak',
        materials: [_m('oak', 'реактив', qty: 2)],
        times: 3,
      );
      expect(p.lines.single.qty, 6);
    });

    test('дробная норма переживает умножение', () {
      final p = planWriteOff(
        serviceId: 'oak',
        materials: [_m('oak', 'уп', qty: 0.5)],
        times: 3,
      );
      expect(p.lines.single.qty, 1.5);
    });

    test('услуга без норм даёт пустой план — это не ошибка', () {
      // У консультации расходников нет, и это нормально.
      final p = planWriteOff(serviceId: 'приём', materials: const []);
      expect(p.isEmpty, isTrue);
    });

    test('нулевое количество отклоняется', () {
      expect(
        () => planWriteOff(serviceId: 'oak', materials: const [], times: 0),
        throwsA(isA<WarehouseException>()),
      );
    });
  });

  group('Итог списания', () {
    test('полное списание сообщает об успехе', () {
      const o = WriteOffOutcome(written: [], failed: []);
      expect(o.isEmpty, isTrue);
      expect(o.summary, contains('не заданы'));
    });

    test('нехватка НЕ прячется', () {
      // Расхождение между системой и полкой должно быть видно тому, кто его
      // создал, в момент создания.
      final o = WriteOffOutcome(
        written: [_line('реактив', 1)],
        failed: [
          (line: _line('пробирка', 1), reason: 'Недостаточно на складе'),
        ],
      );
      expect(o.isComplete, isFalse);
      expect(o.summary, contains('пробирка'));
      expect(o.summary, contains('разошёлся'));
    });

    test('успешное списание перечисляет позиции', () {
      final o = WriteOffOutcome(
        written: [_line('реактив', 1), _line('пробирка', 1)],
        failed: const [],
      );
      expect(o.isComplete, isTrue);
      expect(o.summary, contains('2'));
    });
  });
}
