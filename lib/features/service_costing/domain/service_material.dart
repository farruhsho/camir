/// Нормы расхода на услугу и себестоимость по ним.
///
/// ЗАЧЕМ. Партии склада (Волна 3) дали себестоимость ТОВАРА: сколько стоило
/// то, что списали. Но списание не привязано к услуге — медсестра списывает
/// реактивы пачкой, а не «вот эти два миллилитра на ОАК Иванова». Поэтому
/// вопрос «сколько мы зарабатываем на ОАК» из движений склада не выводится
/// в принципе, а выводить его из совпадения дат было бы выдумкой, а не учётом.
///
/// Мост между деньгами и складом — СПРАВОЧНИК НОРМ: сколько чего уходит на
/// одну услугу. Это нормативная, а не фактическая себестоимость, и так она и
/// называется во всех подписях: считается по норме и по текущей цене остатка,
/// а не по конкретным израсходованным партиям.
library;

/// Строка нормы: сколько товара уходит на ОДНУ единицу услуги.
class ServiceMaterial {
  const ServiceMaterial({
    required this.id,
    required this.serviceId,
    required this.productId,
    required this.productName,
    required this.qtyPerService,
    this.unit,
    this.note,
    this.archived = false,
  });

  /// Норма из документа `service_materials` (ключи snake_case).
  ///
  /// [archived] — только явное `true`: у норм, заведённых до архива, поля
  /// нет, и они действующие.
  factory ServiceMaterial.fromMap(String id, Map<String, dynamic> d) =>
      ServiceMaterial(
        id: id,
        serviceId: (d['service_id'] as String?) ?? '',
        productId: (d['product_id'] as String?) ?? '',
        productName: (d['product_name'] as String?) ?? 'товар',
        qtyPerService: (d['qty_per_service'] as num?) ?? 0,
        unit: d['unit'] as String?,
        note: d['note'] as String?,
        archived: d['archived'] == true,
      );

  final String id;
  final String serviceId;

  final String productId;

  /// Денормализованное название товара: норма должна читаться и после того,
  /// как товар переименовали или архивировали.
  final String productName;

  /// Расход на одну услугу. Дробный: «0.5 уп» — нормальная запись.
  final num qtyPerService;

  final String? unit;
  final String? note;

  /// Норма в АРХИВЕ — вместо удаления (фаза 0 «Ибн Сина»).
  ///
  /// Раньше норму удаляли одним нажатием: себестоимость и маржа услуги за
  /// прошлые периоды пересчитывались по другому составу, а в базе не
  /// оставалось следа, что норма была. Теперь правила удаление запрещают;
  /// архивная норма лежит в базе с причиной, но в себестоимость
  /// ([costOfService]) и автосписание (planWriteOff) НЕ входит — так же, как
  /// удалённая раньше.
  final bool archived;
}

/// Действующие нормы — без архивных. Всё, что считает деньги или списывает
/// склад, работает только с ними.
List<ServiceMaterial> liveMaterials(Iterable<ServiceMaterial> all) =>
    all.where((m) => !m.archived).toList();

/// Себестоимость одной услуги по нормам.
class ServiceCost {
  const ServiceCost({
    required this.serviceId,
    required this.knownCost,
    required this.pricedLines,
    required this.unpricedLines,
    required this.totalLines,
  });

  final String serviceId;

  /// Себестоимость по тем позициям нормы, у которых есть цена.
  final num knownCost;

  final int pricedLines;

  /// Позиции нормы, для которых цену взять неоткуда: у товара нет ни одной
  /// партии с ценой. Их стоимость НЕ подставляется нулём — ноль означал бы
  /// «достаётся бесплатно», а это не то же самое, что «мы не знаем».
  final int unpricedLines;

  final int totalLines;

  /// Норма для услуги вообще не заведена.
  ///
  /// Ключевое отличие от «себестоимость ноль»: услуга без нормы выглядела бы
  /// стопроцентно прибыльной, и директор принял бы решение по цифре, которой
  /// нет. Поэтому такие услуги в отчёте помечаются отдельно, а не считаются
  /// самыми выгодными.
  bool get hasNoNorms => totalLines == 0;

  /// Себестоимость известна полностью.
  bool get complete => !hasNoNorms && unpricedLines == 0;

  /// Себестоимость, которую можно показывать. `null` — показывать нечего.
  num? get cost => hasNoNorms ? null : knownCost;
}

/// Считает себестоимость услуги по нормам.
///
/// [unitCostOf] отдаёт цену единицы товара — обычно средневзвешенную по
/// непустым партиям ([averageUnitCost] из `stock_batch.dart`). Возвращает
/// `null`, если цены нет: такая позиция уходит в [ServiceCost.unpricedLines],
/// а не оценивается нулём.
ServiceCost costOfService({
  required String serviceId,
  required List<ServiceMaterial> materials,
  required num? Function(String productId) unitCostOf,
}) {
  // Архивная норма в себестоимость не входит, даже если её передали:
  // иначе отправленная в архив норма продолжала бы «стоить» в отчёте.
  final lines = materials
      .where((m) => m.serviceId == serviceId && !m.archived)
      .toList();
  num cost = 0;
  var priced = 0;
  var unpriced = 0;
  for (final m in lines) {
    final unit = unitCostOf(m.productId);
    if (unit == null) {
      unpriced++;
      continue;
    }
    priced++;
    cost += unit * m.qtyPerService;
  }
  return ServiceCost(
    serviceId: serviceId,
    knownCost: cost,
    pricedLines: priced,
    unpricedLines: unpriced,
    totalLines: lines.length,
  );
}

/// Маржа по одной позиции прайса за период.
class ServiceMargin {
  const ServiceMargin({
    required this.serviceId,
    required this.serviceName,
    required this.count,
    required this.revenue,
    required this.cost,
  });

  final String serviceId;
  final String serviceName;

  /// Сколько раз услуга оказана за период.
  final int count;

  /// Выручка по услуге за период.
  final num revenue;

  /// Себестоимость по нормам (уже умноженная на [count]). `null` — нормы не
  /// заведены, считать нечего.
  final ServiceCost cost;

  /// Себестоимость за период. `null`, когда норм нет.
  num? get totalCost {
    final c = cost.cost;
    return c == null ? null : c * count;
  }

  /// Маржа в сомах. `null`, когда себестоимость неизвестна: показать здесь
  /// выручку значило бы выдать «не считали» за «затрат нет».
  num? get margin {
    final c = totalCost;
    return c == null ? null : revenue - c;
  }

  /// Маржинальность в процентах. `null` при неизвестной себестоимости или
  /// нулевой выручке.
  double? get marginPercent {
    final m = margin;
    if (m == null || revenue == 0) return null;
    return (m / revenue) * 100;
  }

  /// Услуга продаётся В УБЫТОК — то, ради чего отчёт и открывают.
  ///
  /// Только когда себестоимость известна ПОЛНОСТЬЮ: при неполной норме
  /// «убыток» мог бы оказаться артефактом недосчитанной позиции, а при
  /// неизвестной — вообще выдумкой.
  bool get isLoss {
    final m = margin;
    return m != null && cost.complete && m < 0;
  }
}

/// Строит отчёт по марже за период.
///
/// [revenueByService] — выручка и количество по каждой услуге (из
/// `PeriodReport.byService`). Услуги, которых не было в периоде, в отчёт не
/// попадают: маржа по неоказанной услуге — это не ноль, это отсутствие данных.
///
/// Сортировка — сначала УБЫТОЧНЫЕ, потом по убыванию маржи, и только затем
/// услуги без норм. Отчёт читают, чтобы найти проблему, а не чтобы полюбоваться
/// на лидеров: то, что продаётся ниже себестоимости, обязано быть первой
/// строкой, а не потеряться в хвосте.
List<ServiceMargin> buildServiceMargins({
  required List<
    ({String serviceId, String serviceName, int count, num revenue})
  >
  revenueByService,
  required List<ServiceMaterial> materials,
  required num? Function(String productId) unitCostOf,
}) {
  final out = <ServiceMargin>[
    for (final r in revenueByService)
      ServiceMargin(
        serviceId: r.serviceId,
        serviceName: r.serviceName,
        count: r.count,
        revenue: r.revenue,
        cost: costOfService(
          serviceId: r.serviceId,
          materials: materials,
          unitCostOf: unitCostOf,
        ),
      ),
  ];

  out.sort((a, b) {
    // Услуги без норм — всегда в конец: по ним сказать нечего.
    if (a.cost.hasNoNorms != b.cost.hasNoNorms) {
      return a.cost.hasNoNorms ? 1 : -1;
    }
    if (a.isLoss != b.isLoss) return a.isLoss ? -1 : 1;
    final am = a.margin;
    final bm = b.margin;
    if (am == null && bm == null) return b.revenue.compareTo(a.revenue);
    if (am == null) return 1;
    if (bm == null) return -1;
    return am.compareTo(bm) * (a.isLoss && b.isLoss ? 1 : -1);
  });
  return out;
}

/// Сводка по марже за период — то, что показывается крупными цифрами.
class MarginSummary {
  const MarginSummary({
    required this.revenueCovered,
    required this.costCovered,
    required this.revenueWithoutNorms,
    required this.servicesWithoutNorms,
    required this.servicesIncomplete,
    required this.lossMaking,
  });

  /// Выручка по услугам, для которых себестоимость посчитана.
  final num revenueCovered;

  final num costCovered;

  /// Выручка по услугам БЕЗ норм — в марже не участвует вовсе.
  ///
  /// Показывается отдельной строкой: пока эта доля велика, отчёт о марже
  /// описывает лишь часть бизнеса, и молчать об этом нельзя.
  final num revenueWithoutNorms;

  final int servicesWithoutNorms;

  /// Услуги, у которых часть позиций нормы без цены.
  final int servicesIncomplete;

  final int lossMaking;

  num get margin => revenueCovered - costCovered;

  /// Какая доля выручки вообще охвачена расчётом маржи.
  double get coverage {
    final total = revenueCovered + revenueWithoutNorms;
    return total == 0 ? 0 : revenueCovered / total;
  }

  bool get isComplete => servicesWithoutNorms == 0 && servicesIncomplete == 0;
}

MarginSummary summarizeMargins(List<ServiceMargin> margins) {
  num revenueCovered = 0;
  num costCovered = 0;
  num revenueWithoutNorms = 0;
  var withoutNorms = 0;
  var incomplete = 0;
  var loss = 0;

  for (final m in margins) {
    if (m.cost.hasNoNorms) {
      revenueWithoutNorms += m.revenue;
      withoutNorms++;
      continue;
    }
    revenueCovered += m.revenue;
    costCovered += m.totalCost ?? 0;
    if (!m.cost.complete) incomplete++;
    if (m.isLoss) loss++;
  }

  return MarginSummary(
    revenueCovered: revenueCovered,
    costCovered: costCovered,
    revenueWithoutNorms: revenueWithoutNorms,
    servicesWithoutNorms: withoutNorms,
    servicesIncomplete: incomplete,
    lossMaking: loss,
  );
}
