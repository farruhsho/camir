import 'package:cadmir/features/service_costing/domain/service_material.dart';
import 'package:flutter_test/flutter_test.dart';

ServiceMaterial _m(
  String serviceId,
  String productId, {
  num qty = 1,
  String name = 'Реактив',
}) => ServiceMaterial(
  id: '$serviceId-$productId',
  serviceId: serviceId,
  productId: productId,
  productName: name,
  qtyPerService: qty,
);

/// Прайс цен товаров: `null` — цены нет ни в одной партии.
num? Function(String) _prices(Map<String, num?> map) =>
    (id) => map[id];

({String serviceId, String serviceName, int count, num revenue}) _rev(
  String id,
  String name, {
  required int count,
  required num revenue,
}) => (serviceId: id, serviceName: name, count: count, revenue: revenue);

void main() {
  group('Себестоимость услуги по нормам', () {
    test('считается как норма × цена единицы', () {
      final c = costOfService(
        serviceId: 'oak',
        materials: [
          _m('oak', 'реагент', qty: 2),
          _m('oak', 'пробирка', qty: 1),
        ],
        unitCostOf: _prices({'реагент': 100, 'пробирка': 15}),
      );
      expect(c.knownCost, 215);
      expect(c.complete, isTrue);
    });

    test('дробная норма поддерживается', () {
      final c = costOfService(
        serviceId: 'oak',
        materials: [_m('oak', 'уп', qty: 0.5)],
        unitCostOf: _prices({'уп': 1200}),
      );
      expect(c.knownCost, 600);
    });

    test('позиция без цены не оценивается нулём', () {
      // Ноль означал бы «достаётся бесплатно», а это не то же самое, что
      // «мы не знаем цену».
      final c = costOfService(
        serviceId: 'oak',
        materials: [
          _m('oak', 'есть-цена', qty: 1),
          _m('oak', 'нет-цены', qty: 1),
        ],
        unitCostOf: _prices({'есть-цена': 100, 'нет-цены': null}),
      );
      expect(c.knownCost, 100);
      expect(c.unpricedLines, 1);
      expect(c.complete, isFalse, reason: 'неполная с/с не выдаётся за полную');
    });

    test('нормы не заведены — это НЕ нулевая себестоимость', () {
      final c = costOfService(
        serviceId: 'консультация',
        materials: const [],
        unitCostOf: _prices({}),
      );
      expect(c.hasNoNorms, isTrue);
      expect(c.cost, isNull);
      expect(c.complete, isFalse);
    });

    test('нормы чужой услуги не приплюсовываются', () {
      final c = costOfService(
        serviceId: 'oak',
        materials: [_m('oak', 'a'), _m('фиброскан', 'b')],
        unitCostOf: _prices({'a': 10, 'b': 9999}),
      );
      expect(c.knownCost, 10);
      expect(c.totalLines, 1);
    });
  });

  group('Маржа по услуге', () {
    test('маржа и процент считаются от выручки периода', () {
      final ms = buildServiceMargins(
        revenueByService: [_rev('oak', 'ОАК', count: 10, revenue: 3500)],
        materials: [_m('oak', 'реагент', qty: 1)],
        unitCostOf: _prices({'реагент': 100}),
      );
      final m = ms.single;
      expect(m.totalCost, 1000, reason: '100 × 10 оказаний');
      expect(m.margin, 2500);
      expect(m.marginPercent, closeTo(71.4, 0.1));
      expect(m.isLoss, isFalse);
    });

    test('услуга без норм не выглядит стопроцентно прибыльной', () {
      // Самая опасная ловушка отчёта: нулевая себестоимость сделала бы такую
      // услугу лидером рентабельности, и решение приняли бы по цифре, которой
      // не существует.
      final ms = buildServiceMargins(
        revenueByService: [
          _rev('консультация', 'Приём', count: 5, revenue: 4000),
        ],
        materials: const [],
        unitCostOf: _prices({}),
      );
      final m = ms.single;
      expect(m.margin, isNull);
      expect(m.marginPercent, isNull);
      expect(m.cost.hasNoNorms, isTrue);
    });

    test('убыточная услуга — первой строкой', () {
      // Отчёт открывают, чтобы найти проблему, а не полюбоваться лидерами.
      final ms = buildServiceMargins(
        revenueByService: [
          _rev('выгодная', 'Фиброскан', count: 1, revenue: 2500),
          _rev('убыточная', 'ОАК по акции', count: 10, revenue: 1000),
        ],
        materials: [
          _m('выгодная', 'дешёвый', qty: 1),
          _m('убыточная', 'дорогой', qty: 1),
        ],
        unitCostOf: _prices({'дешёвый': 100, 'дорогой': 150}),
      );
      expect(ms.first.serviceId, 'убыточная');
      expect(ms.first.isLoss, isTrue);
      expect(ms.first.margin, -500);
    });

    test('услуги без норм уходят в конец', () {
      final ms = buildServiceMargins(
        revenueByService: [
          _rev('без-норм', 'Приём', count: 1, revenue: 9999),
          _rev('с-нормой', 'ОАК', count: 1, revenue: 350),
        ],
        materials: [_m('с-нормой', 'реагент', qty: 1)],
        unitCostOf: _prices({'реагент': 100}),
      );
      expect(ms.first.serviceId, 'с-нормой');
      expect(ms.last.serviceId, 'без-норм');
    });

    test('убыток при НЕПОЛНОЙ себестоимости не объявляется', () {
      // Иначе «убыток» мог бы оказаться артефактом недосчитанной позиции.
      final ms = buildServiceMargins(
        revenueByService: [_rev('oak', 'ОАК', count: 1, revenue: 50)],
        materials: [_m('oak', 'есть', qty: 1), _m('oak', 'нет', qty: 1)],
        unitCostOf: _prices({'есть': 100, 'нет': null}),
      );
      expect(ms.single.margin, -50);
      expect(ms.single.isLoss, isFalse, reason: 'с/с посчитана не полностью');
    });
  });

  group('Сводка по марже', () {
    test('выручка без норм считается ОТДЕЛЬНО и не входит в маржу', () {
      final ms = buildServiceMargins(
        revenueByService: [
          _rev('с-нормой', 'ОАК', count: 10, revenue: 3500),
          _rev('без-норм', 'Приём', count: 5, revenue: 4000),
        ],
        materials: [_m('с-нормой', 'реагент', qty: 1)],
        unitCostOf: _prices({'реагент': 100}),
      );
      final s = summarizeMargins(ms);
      expect(s.revenueCovered, 3500);
      expect(s.costCovered, 1000);
      expect(s.margin, 2500);
      expect(s.revenueWithoutNorms, 4000);
      expect(s.servicesWithoutNorms, 1);
      expect(s.isComplete, isFalse);
    });

    test('охват показывает, какую долю выручки отчёт вообще описывает', () {
      final ms = buildServiceMargins(
        revenueByService: [
          _rev('a', 'A', count: 1, revenue: 300),
          _rev('b', 'B', count: 1, revenue: 700),
        ],
        materials: [_m('a', 'реагент', qty: 1)],
        unitCostOf: _prices({'реагент': 10}),
      );
      expect(summarizeMargins(ms).coverage, closeTo(0.3, 0.001));
    });

    test('пустой период не делит на ноль', () {
      final s = summarizeMargins(const []);
      expect(s.coverage, 0);
      expect(s.margin, 0);
      expect(s.isComplete, isTrue);
    });

    test('убыточные услуги пересчитываются', () {
      final ms = buildServiceMargins(
        revenueByService: [_rev('a', 'A', count: 1, revenue: 50)],
        materials: [_m('a', 'дорогой', qty: 1)],
        unitCostOf: _prices({'дорогой': 200}),
      );
      expect(summarizeMargins(ms).lossMaking, 1);
    });
  });
}
