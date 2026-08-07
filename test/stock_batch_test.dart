import 'package:cadmir/features/inventory/domain/stock_batch.dart';
import 'package:cadmir/features/inventory/domain/stock_math.dart';
import 'package:flutter_test/flutter_test.dart';

StockBatch _b(
  String id, {
  required num remaining,
  num? cost,
  String? expiry,
  String date = '2026-01-01',
}) => StockBatch(
  id: id,
  productId: 'p1',
  qty: remaining,
  remaining: remaining,
  unitCost: cost,
  expiry: expiry,
  date: date,
);

void main() {
  group('Порядок списания (FEFO)', () {
    test('первой уходит партия с ближайшим сроком, а не самая старая', () {
      // Медсестра берёт с полки то, что раньше испортится. Классический FIFO
      // дал бы «красивую» себестоимость, не совпадающую с фактом.
      final a = allocateBatches([
        _b(
          'old',
          remaining: 10,
          cost: 100,
          expiry: '2027-01-01',
          date: '2026-01-01',
        ),
        _b(
          'new',
          remaining: 10,
          cost: 150,
          expiry: '2026-09-01',
          date: '2026-06-01',
        ),
      ], 5);
      expect(a.draws.single.batchId, 'new');
      expect(a.knownCost, 750);
    });

    test('при равных сроках — та, что пришла раньше', () {
      final a = allocateBatches([
        _b(
          'b',
          remaining: 10,
          cost: 150,
          expiry: '2026-09-01',
          date: '2026-06-01',
        ),
        _b(
          'a',
          remaining: 10,
          cost: 100,
          expiry: '2026-09-01',
          date: '2026-02-01',
        ),
      ], 5);
      expect(a.draws.single.batchId, 'a');
    });

    test('бессрочные партии уходят последними', () {
      final a = allocateBatches([
        _b('нет срока', remaining: 10, cost: 100),
        _b('со сроком', remaining: 4, cost: 200, expiry: '2026-12-01'),
      ], 6);
      expect(a.draws.first.batchId, 'со сроком');
      expect(a.draws.first.qty, 4);
      expect(a.draws.last.qty, 2);
      expect(a.knownCost, 4 * 200 + 2 * 100);
    });

    test('расход режется на несколько партий', () {
      final a = allocateBatches([
        _b('1', remaining: 3, cost: 100, expiry: '2026-09-01'),
        _b('2', remaining: 5, cost: 200, expiry: '2026-10-01'),
      ], 7);
      expect(a.draws.length, 2);
      expect(a.knownCost, 3 * 100 + 4 * 200);
      expect(a.uncoveredQty, 0);
    });

    test('исчерпанные партии пропускаются', () {
      final a = allocateBatches([
        _b('пустая', remaining: 0, cost: 100, expiry: '2026-01-01'),
        _b('живая', remaining: 5, cost: 200, expiry: '2026-09-01'),
      ], 2);
      expect(a.draws.single.batchId, 'живая');
    });

    test('нулевое количество отклоняется', () {
      expect(
        () => allocateBatches([_b('1', remaining: 5)], 0),
        throwsA(isA<WarehouseException>()),
      );
    });
  });

  group('Непокрытое количество', () {
    test('остаток без партий списывается, но без себестоимости', () {
      // Партии появились позже склада: накопленный до них остаток партиями не
      // покрыт. Списать его нужно, а придумывать ему цену — нельзя.
      final a = allocateBatches([_b('1', remaining: 2, cost: 100)], 5);
      expect(a.uncoveredQty, 3);
      expect(a.knownQty, 2);
      expect(a.knownCost, 200);
      expect(a.fullyCosted, isFalse);
    });

    test('партия без цены не оценивается по соседней партии', () {
      final a = allocateBatches([
        _b('без цены', remaining: 4, expiry: '2026-09-01'),
        _b('с ценой', remaining: 4, cost: 500, expiry: '2026-10-01'),
      ], 4);
      expect(a.knownCost, 0);
      expect(a.unknownCostQty, 4);
      expect(a.fullyCosted, isFalse);
    });

    test('полностью покрытый расход помечается как оценённый', () {
      final a = allocateBatches([_b('1', remaining: 5, cost: 100)], 5);
      expect(a.fullyCosted, isTrue);
      expect(a.unknownCostQty, 0);
    });
  });

  group('Оценка остатка', () {
    test('средняя цена не разбавляется партиями без цены', () {
      // Иначе бесплатный на вид товар занижал бы среднюю цену всего остатка.
      final avg = averageUnitCost([
        _b('1', remaining: 10, cost: 100),
        _b('2', remaining: 10),
      ]);
      expect(avg, 100);
    });

    test('без единой цены средняя не выдумывается', () {
      expect(averageUnitCost([_b('1', remaining: 10)]), isNull);
    });

    test('стоимость склада считается отдельно от неоценённого количества', () {
      final v = valuateBatches([
        _b('1', remaining: 10, cost: 100),
        _b('2', remaining: 4),
        _b('3', remaining: 0, cost: 999),
      ]);
      expect(v.cost, 1000);
      expect(v.costedQty, 10);
      expect(v.uncostedQty, 4);
      expect(v.complete, isFalse);
    });
  });
}
