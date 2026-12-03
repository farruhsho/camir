/// Смысловой цвет ряда графика — БЕЗ Flutter: им пользуются чистые модели
/// графиков (`report_visuals.dart`), которые проверяются тестами без
/// виджетов. Сам цвет по теме даёт `ChartPalette.tone`.
///
/// ЗАЧЕМ СМЫСЛ, А НЕ ЦВЕТ. Раньше каждый экран брал свою краску: «Расходы» на
/// «Обзоре» были янтарными — того же тона, что полоса «данные неполные», и
/// директор читал расходы как предупреждение. Цвет закреплён за сущностью:
/// «Поступило» всегда бирюзовое, «Расходы» всегда терракотовые, в любой теме
/// и на любом экране. Модель называет сущность, палитра знает её краску.
enum ChartTone {
  /// Поступило, доход, чистые поступления.
  income,

  /// Оплата долгов — светлая ступень «Поступило».
  debtPayments,

  /// Начислено.
  accrued,

  /// Счета в долг — светлая ступень «Начислено».
  accruedInvoices,

  /// Расходы (терракота — не «внимание»).
  expense,

  /// Финансовый результат.
  result,

  /// Сальдо в «мосте» движения денег.
  saldo,

  /// Способы оплаты: наличные, карта, перевод, не распознан.
  cash,
  card,
  transfer,
  unknownMethod,

  /// Возвраты — нейтральный, рисуются вниз от нуля.
  refunds,

  /// Прошлый период — тонкая ступенчатая линия.
  previous,

  /// «Прочие» — свёрнутый хвост категорий.
  other,

  /// Категориальные слоты — в ПОСТОЯННОМ порядке, когда рядов ≥ 2 и они
  /// не связаны смыслом (кассиры, модули журнала). Девятого нет: хвост
  /// сворачивается в [other].
  cat1,
  cat2,
  cat3,
  cat4,
  cat5,
  cat6,
  cat7,
  cat8,

  /// Порядковая шкала (возраст долга) — светлее → темнее.
  ord1,
  ord2,
  ord3,
  ord4,
}

/// Категориальные слоты по порядку.
const List<ChartTone> kCategoricalTones = <ChartTone>[
  ChartTone.cat1,
  ChartTone.cat2,
  ChartTone.cat3,
  ChartTone.cat4,
  ChartTone.cat5,
  ChartTone.cat6,
  ChartTone.cat7,
  ChartTone.cat8,
];

/// Порядковые ступени по порядку (младшая — светлее).
const List<ChartTone> kOrdinalTones = <ChartTone>[
  ChartTone.ord1,
  ChartTone.ord2,
  ChartTone.ord3,
  ChartTone.ord4,
];

/// Категориальный слот [index] (с нуля). Начиная с девятого — «Прочие»:
/// новый цвет не придумывается, хвост сворачивается.
ChartTone categoricalTone(int index) =>
    index >= 0 && index < kCategoricalTones.length
    ? kCategoricalTones[index]
    : ChartTone.other;

/// Порядковая ступень [index] из [count] (возраст долга: 0–30 … >90).
ChartTone ordinalTone(int index, int count) {
  if (count <= 1) return ChartTone.ord3;
  final i = (index * (kOrdinalTones.length - 1) / (count - 1)).round();
  return kOrdinalTones[i.clamp(0, kOrdinalTones.length - 1)];
}

/// Цвет способа оплаты по ключу (`cash`, `card`, `transfer`, прочее —
/// «не распознан»).
ChartTone methodTone(String method) => switch (method) {
  'cash' => ChartTone.cash,
  'card' => ChartTone.card,
  'transfer' => ChartTone.transfer,
  _ => ChartTone.unknownMethod,
};
