import 'package:flutter/material.dart';

import 'chart_tone.dart';

/// Утверждённые цвета графиков «Цадмир» — светлая тема.
///
/// Проверены на различимость при цветовой слепоте и контраст к белой
/// карточке (`Palette.dc.html` макета). Менять по одному нельзя: соседние
/// пары подобраны вместе. Расходы — терракота `#C8693B`, а не прежний
/// янтарный `#D9822B`: янтарный — цвет предупреждения «данные неполные»,
/// и расходы читались как тревога.
class ChartHex {
  const ChartHex._();

  static const Color surface = Color(0xFFFFFFFF);
  static const Color ink = Color(0xFF12201E);
  static const Color sub = Color(0xFF5C6F6A);
  static const Color muted = Color(0xFF8C9C97);
  static const Color border = Color(0xFFE1E8E5);
  static const Color grid = Color(0xFFEEF3F1);
  static const Color zero = Color(0xFF8C9C97);

  static const Color income = Color(0xFF0F9D8F);
  static const Color debtPayments = Color(0xFF7CCBBF);
  static const Color accrued = Color(0xFF3E7CC4);

  /// Светлая ступень «Начислено» — по тому же правилу, что `#7CCBBF` к
  /// `#0F9D8F` (≈45 % к белому). В утверждённом списке отдельной строкой её
  /// нет: «счета в долг» — часть начисленного, как «оплата долгов» — часть
  /// поступившего.
  static const Color accruedInvoices = Color(0xFF95B7DF);
  static const Color expense = Color(0xFFC8693B);
  static const Color result = Color(0xFF7B68C8);

  /// Сальдо в «мосте» — тёмная бирюза из утверждённого макета
  /// `Cashflow.dc.html`.
  static const Color saldo = Color(0xFF0B4F47);
  static const Color transfer = Color(0xFFB07A2A);
  static const Color refunds = Color(0xFF6F817C);
  static const Color previous = Color(0xFFA9B7B2);
  static const Color other = Color(0xFFB3C1BC);

  /// «Ещё идёт»: штриховка 135° бирюзой по светлой бирюзе.
  static const Color runningLight = Color(0xFFBFE6E0);

  /// «Не загрузилось»: серая штриховка по белому с рамкой 1 px.
  static const Color unknownStripe = Color(0xFF8C9C97);

  static const List<Color> categorical = <Color>[
    Color(0xFF0F9D8F),
    Color(0xFFC8693B),
    Color(0xFF3E7CC4),
    Color(0xFFC4508A),
    Color(0xFF5E9E3E),
    Color(0xFF7B68C8),
    Color(0xFFB07A2A),
    Color(0xFF2C9CC0),
  ];

  /// Возраст долга: светлее → темнее.
  static const List<Color> ordinal = <Color>[
    Color(0xFF5FBFB1),
    Color(0xFF2A9F91),
    Color(0xFF0E7F73),
    Color(0xFF0A5A52),
  ];

  /// Тепловая карта: пять ступеней одного тона.
  static const List<Color> heat = <Color>[
    Color(0xFFC5E9E3),
    Color(0xFF8FD3C9),
    Color(0xFF4FB8AA),
    Color(0xFF1A998B),
    Color(0xFF0B6F64),
  ];

  // Состояния — ТОЛЬКО со значком и словом.
  static const Color good = Color(0xFF1FA971);
  static const Color goodText = Color(0xFF17895D);
  static const Color warn = Color(0xFFE0962A);
  static const Color bad = Color(0xFFE0564F);
  static const Color badText = Color(0xFFC2453F);

  // Главная цифра — тёмная плитка в обеих темах.
  static const Color heroTop = Color(0xFF0E332D);
  static const Color heroBottom = Color(0xFF0A2521);
  static const Color heroLabel = Color(0xFF9FC4BC);
  static const Color heroAccent = Color(0xFF34D3BE);

  static const Color tealDark = Color(0xFF0B7468);
  static const Color tealBg = Color(0xFFE8F6F3);
}

/// Тёмная тема: свои ступени тех же рядов, проверенные на тёмной карточке
/// `#14201E`, а не автоматический переворот светлых.
class ChartHexDark {
  const ChartHexDark._();

  static const Color surface = Color(0xFF14201E);
  static const Color ink = Color(0xFFE9F1EE);
  static const Color sub = Color(0xFFA4B7B2);
  static const Color muted = Color(0xFF6F847F);
  static const Color border = Color(0xFF243330);
  static const Color grid = Color(0xFF1F2D2A);
  static const Color zero = Color(0xFF6F847F);

  static const List<Color> categorical = <Color>[
    Color(0xFF13B3A1),
    Color(0xFFD9824F),
    Color(0xFF5FA2E0),
    Color(0xFFD96BA3),
    Color(0xFF6AA84A),
    Color(0xFF9D8CE0),
    Color(0xFFC9923C),
    Color(0xFF3FA6C6),
  ];

  static const Color income = Color(0xFF13B3A1);
  static const Color accrued = Color(0xFF5FA2E0);
  static const Color expense = Color(0xFFD9824F);
  static const Color result = Color(0xFF9D8CE0);
  static const Color transfer = Color(0xFFC9923C);
  static const Color saldo = Color(0xFF9FC4BC);
  static const Color refunds = Color(0xFF8A9C97);
  static const Color previous = Color(0xFF5A6E69);
  static const Color other = Color(0xFF4F625D);

  /// На тёмной карточке «светлая ступень» — та, что ближе к фону: она
  /// так же отступает на второй план, как светлая на белом.
  static Color get debtPayments => Color.lerp(income, surface, 0.42)!;
  static Color get accruedInvoices => Color.lerp(accrued, surface, 0.42)!;

  /// Возраст долга на тёмном: старше — ярче (заметнее на тёмном фоне).
  static const List<Color> ordinal = <Color>[
    Color(0xFF1F6E64),
    Color(0xFF1A998B),
    Color(0xFF34BCAB),
    Color(0xFF7ED8CC),
  ];

  static const List<Color> heat = <Color>[
    Color(0xFF1B3B36),
    Color(0xFF1E5A52),
    Color(0xFF1F7D71),
    Color(0xFF2FA494),
    Color(0xFF7ED8CC),
  ];

  static const Color goodText = Color(0xFF3CC48A);
  static const Color badText = Color(0xFFF07A73);
}

/// Цвета графиков по теме контекста.
///
/// Поверхности и текст — свои ступени для светлой и тёмной темы (белая
/// плашка посреди тёмного экрана читалась бы как пустое место), цвета рядов
/// — по смыслу ([ChartTone]). Текст никогда не красится цветом ряда:
/// подписи, значения и легенда — чернилами [ink]/[sub], цвет несёт только
/// метка рядом.
@immutable
class ChartPalette {
  const ChartPalette._({
    required this.dark,
    required this.surface,
    required this.ink,
    required this.sub,
    required this.muted,
    required this.border,
    required this.grid,
    required this.zero,
    required this.track,
    required this.income,
    required this.debtPayments,
    required this.accrued,
    required this.accruedInvoices,
    required this.expense,
    required this.result,
    required this.saldo,
    required this.transfer,
    required this.refunds,
    required this.previous,
    required this.other,
    required this.categorical,
    required this.ordinal,
    required this.heat,
    required this.heatTextLight,
    required this.heatTextDark,
    required this.unknownStripe,
    required this.unknownBg,
    required this.tooltipBg,
    required this.tooltipFg,
    required this.tooltipSub,
    required this.tooltipMuted,
    required this.goodText,
    required this.badText,
    required this.warn,
    required this.warnBg,
    required this.warnBorder,
    required this.warnText,
    required this.badBg,
    required this.segTrack,
    required this.segSelected,
    required this.segSelectedText,
    required this.chipOnBg,
    required this.chipOnBorder,
    required this.chipOnText,
    required this.shadow,
  });

  factory ChartPalette.of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? _dark : _light;

  static final ChartPalette _light = ChartPalette._(
    dark: false,
    surface: ChartHex.surface,
    ink: ChartHex.ink,
    sub: ChartHex.sub,
    muted: ChartHex.muted,
    border: ChartHex.border,
    grid: ChartHex.grid,
    zero: ChartHex.zero,
    track: ChartHex.grid,
    income: ChartHex.income,
    debtPayments: ChartHex.debtPayments,
    accrued: ChartHex.accrued,
    accruedInvoices: ChartHex.accruedInvoices,
    expense: ChartHex.expense,
    result: ChartHex.result,
    saldo: ChartHex.saldo,
    transfer: ChartHex.transfer,
    refunds: ChartHex.refunds,
    previous: ChartHex.previous,
    other: ChartHex.other,
    categorical: ChartHex.categorical,
    ordinal: ChartHex.ordinal,
    heat: ChartHex.heat,
    heatTextLight: ChartHex.ink,
    heatTextDark: const Color(0xFFFFFFFF),
    unknownStripe: ChartHex.unknownStripe,
    unknownBg: ChartHex.surface,
    tooltipBg: ChartHex.ink,
    tooltipFg: const Color(0xFFFFFFFF),
    tooltipSub: const Color(0xFFA4B7B2),
    tooltipMuted: const Color(0xFFD7E4E0),
    goodText: ChartHex.goodText,
    badText: ChartHex.badText,
    warn: ChartHex.warn,
    warnBg: const Color(0xFFFFF4E2),
    warnBorder: const Color(0xFFF2D9AE),
    warnText: const Color(0xFF5C4A2A),
    badBg: const Color(0xFFFDECEC),
    segTrack: ChartHex.grid,
    segSelected: ChartHex.surface,
    segSelectedText: ChartHex.tealDark,
    chipOnBg: ChartHex.tealBg,
    chipOnBorder: ChartHex.income,
    chipOnText: ChartHex.tealDark,
    shadow: const <BoxShadow>[
      BoxShadow(color: Color(0x0A12201E), blurRadius: 2, offset: Offset(0, 1)),
      BoxShadow(color: Color(0x0D12201E), blurRadius: 24, offset: Offset(0, 8)),
    ],
  );

  static final ChartPalette _dark = ChartPalette._(
    dark: true,
    surface: ChartHexDark.surface,
    ink: ChartHexDark.ink,
    sub: ChartHexDark.sub,
    muted: ChartHexDark.muted,
    border: ChartHexDark.border,
    grid: ChartHexDark.grid,
    zero: ChartHexDark.zero,
    track: const Color(0xFF1B2926),
    income: ChartHexDark.income,
    debtPayments: ChartHexDark.debtPayments,
    accrued: ChartHexDark.accrued,
    accruedInvoices: ChartHexDark.accruedInvoices,
    expense: ChartHexDark.expense,
    result: ChartHexDark.result,
    saldo: ChartHexDark.saldo,
    transfer: ChartHexDark.transfer,
    refunds: ChartHexDark.refunds,
    previous: ChartHexDark.previous,
    other: ChartHexDark.other,
    categorical: ChartHexDark.categorical,
    ordinal: ChartHexDark.ordinal,
    heat: ChartHexDark.heat,
    heatTextLight: ChartHexDark.ink,
    heatTextDark: const Color(0xFF0B1413),
    unknownStripe: ChartHexDark.muted,
    unknownBg: ChartHexDark.surface,
    tooltipBg: const Color(0xFF2A3A37),
    tooltipFg: ChartHexDark.ink,
    tooltipSub: ChartHexDark.sub,
    tooltipMuted: const Color(0xFFC9D8D4),
    goodText: ChartHexDark.goodText,
    badText: ChartHexDark.badText,
    warn: ChartHex.warn,
    warnBg: const Color(0xFF3A2E1A),
    warnBorder: const Color(0xFF5A4626),
    warnText: const Color(0xFFE8D6B8),
    badBg: const Color(0xFF3A1E1E),
    segTrack: const Color(0xFF1B2926),
    segSelected: const Color(0xFF2A3A37),
    segSelectedText: ChartHex.heroAccent,
    chipOnBg: const Color(0xFF1B2926),
    chipOnBorder: ChartHexDark.income,
    chipOnText: ChartHex.heroAccent,
    shadow: const <BoxShadow>[],
  );

  final bool dark;

  // Поверхности и текст.
  final Color surface;
  final Color ink;
  final Color sub;
  final Color muted;

  /// Рамка карточки.
  final Color border;

  /// Сетка — тонкая сплошная линия.
  final Color grid;

  /// Линия нуля.
  final Color zero;

  /// Дорожка под полосой рейтинга.
  final Color track;

  // Ряды по смыслу.
  final Color income;
  final Color debtPayments;
  final Color accrued;
  final Color accruedInvoices;
  final Color expense;
  final Color result;
  final Color saldo;
  final Color transfer;
  final Color refunds;
  final Color previous;
  final Color other;

  Color get cash => income;
  Color get card => result;
  Color get unknownMethod => other;

  /// Категориальные слоты в постоянном порядке (8).
  final List<Color> categorical;

  /// Порядковая шкала (4 ступени).
  final List<Color> ordinal;

  /// Тепловая шкала (5 ступеней) и цвет текста на ней.
  final List<Color> heat;
  final Color heatTextLight;
  final Color heatTextDark;

  /// «Не загрузилось» — серая штриховка с рамкой.
  final Color unknownStripe;
  final Color unknownBg;

  // Подсказка.
  final Color tooltipBg;
  final Color tooltipFg;
  final Color tooltipSub;
  final Color tooltipMuted;

  // Состояния (только со значком и словами).
  final Color goodText;
  final Color badText;
  final Color warn;
  final Color warnBg;
  final Color warnBorder;
  final Color warnText;
  final Color badBg;

  // Переключатели и чипы.
  final Color segTrack;
  final Color segSelected;
  final Color segSelectedText;
  final Color chipOnBg;
  final Color chipOnBorder;
  final Color chipOnText;

  final List<BoxShadow> shadow;

  /// Цвет смысла [t].
  Color tone(ChartTone t) => switch (t) {
    ChartTone.income => income,
    ChartTone.debtPayments => debtPayments,
    ChartTone.accrued => accrued,
    ChartTone.accruedInvoices => accruedInvoices,
    ChartTone.expense => expense,
    ChartTone.result => result,
    ChartTone.saldo => saldo,
    ChartTone.cash => cash,
    ChartTone.card => card,
    ChartTone.transfer => transfer,
    ChartTone.unknownMethod => unknownMethod,
    ChartTone.refunds => refunds,
    ChartTone.previous => previous,
    ChartTone.other => other,
    ChartTone.cat1 => categorical[0],
    ChartTone.cat2 => categorical[1],
    ChartTone.cat3 => categorical[2],
    ChartTone.cat4 => categorical[3],
    ChartTone.cat5 => categorical[4],
    ChartTone.cat6 => categorical[5],
    ChartTone.cat7 => categorical[6],
    ChartTone.cat8 => categorical[7],
    ChartTone.ord1 => ordinal[0],
    ChartTone.ord2 => ordinal[1],
    ChartTone.ord3 => ordinal[2],
    ChartTone.ord4 => ordinal[3],
  };

  /// Светлая полоса штриховки «ещё идёт» к цвету [c]: у бирюзы —
  /// утверждённая `#BFE6E0`, у прочих — та же ступень к фону.
  Color runningTint(Color c) {
    if (!dark && c == ChartHex.income) return ChartHex.runningLight;
    return Color.lerp(c, surface, dark ? 0.6 : 0.7)!;
  }

  /// Ступень тепловой шкалы для доли [t] ∈ [0, 1].
  Color heatOf(double t) {
    final i = (t.clamp(0.0, 1.0) * (heat.length - 1)).round();
    return heat[i];
  }

  /// Текст поверх ступени тепловой шкалы [index]: на первых четырёх —
  /// [heatTextLight], на последней, самой контрастной к фону, — [heatTextDark]
  /// (белый в светлой теме, почти чёрный в тёмной).
  Color heatText(int index) =>
      index >= heat.length - 1 ? heatTextDark : heatTextLight;

  /// Белый или почти чёрный текст внутри заливки [fill] — по её яркости.
  Color onFill(Color fill) => fill.computeLuminance() > 0.42
      ? (dark ? const Color(0xFF0B1413) : ChartHex.ink)
      : const Color(0xFFFFFFFF);

  /// Карточка графика: белая (тёмная) поверхность, радиус 18, рамка и
  /// мягкая тень.
  BoxDecoration cardDecoration({double radius = 18}) => BoxDecoration(
    color: surface,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: border),
    boxShadow: shadow,
  );
}
