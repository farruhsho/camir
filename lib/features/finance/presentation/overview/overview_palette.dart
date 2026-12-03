import 'package:flutter/material.dart';

import '../../../../core/charts/chart_palette.dart';
import '../../../../core/theme/app_colors.dart';

/// Палитра «Обзора»: поверхности и текст — из темы приложения, цвета рядов
/// графиков — отдельные ступени для светлой и тёмной темы.
///
/// ЗАЧЕМ СВОЯ, А НЕ `AppColors` НАПРЯМУЮ. Константы `AppColors` — светлые: в
/// тёмной теме белая карточка с белой подписью оси читалась бы как пустое
/// место. Поверхности и текст поэтому берутся из `ColorScheme`, а цвета рядов
/// подобраны и проверены валидатором палитры (различимость при цветовой
/// слепоте, контраст к поверхности) отдельно для каждой темы. Цвет следует
/// СУЩНОСТИ, а не знаку и не месту в рейтинге: «Результат» фиолетовый и в
/// плюсе, и в минусе — знак показывает ось, а не краска.
///
/// Цвета рядов — те же утверждённые константы, что у общего набора графиков
/// (`ChartHex`/`ChartHexDark`). Раньше здесь жили свои: «Расходы» были
/// янтарными `#D9822B` — тем же тоном, что пометка «данные неполные», и
/// директор читал расходы как предупреждение; «Перевод» на кольце способов
/// оплаты красился тем же янтарём, что и расходы. Теперь расходы —
/// терракота, перевод — охра, как в отчётах и на дашборде.
@immutable
class FinancePalette {
  const FinancePalette._({
    required this.dark,
    required this.surface,
    required this.ink,
    required this.sub,
    required this.muted,
    required this.line,
    required this.income,
    required this.accrued,
    required this.expense,
    required this.result,
    required this.patients,
    required this.previous,
    required this.transfer,
    required this.other,
    required this.tooltipBg,
    required this.tooltipFg,
    required this.good,
    required this.bad,
    required this.warn,
    required this.goodBg,
    required this.badBg,
    required this.warnBg,
    required this.infoBg,
    required this.info,
  });

  factory FinancePalette.of(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return FinancePalette._(
      dark: dark,
      surface: cs.surface,
      ink: cs.onSurface,
      sub: cs.onSurfaceVariant,
      muted: cs.outline,
      line: cs.outlineVariant,
      income: dark ? ChartHexDark.income : ChartHex.income,
      accrued: dark ? ChartHexDark.accrued : ChartHex.accrued,
      expense: dark ? ChartHexDark.expense : ChartHex.expense,
      result: dark ? ChartHexDark.result : ChartHex.result,
      patients: dark ? ChartHexDark.accrued : ChartHex.accrued,
      previous: dark ? ChartHexDark.previous : ChartHex.previous,
      transfer: dark ? ChartHexDark.transfer : ChartHex.transfer,
      other: dark ? ChartHexDark.other : ChartHex.other,
      tooltipBg: dark ? const Color(0xFF2A3A37) : AppColors.ink,
      tooltipFg: dark ? AppColors.darkInk : Colors.white,
      good: AppColors.green,
      bad: AppColors.red,
      warn: AppColors.amber,
      goodBg: dark ? const Color(0xFF16302A) : AppColors.greenBg,
      badBg: dark ? AppColors.darkRedBg : AppColors.redBg,
      warnBg: dark ? const Color(0xFF3A2E1A) : AppColors.amberBg,
      infoBg: dark ? const Color(0xFF16283A) : AppColors.blueBg,
      info: AppColors.blue,
    );
  }

  final bool dark;

  // Поверхности и текст — из темы.
  final Color surface;
  final Color ink;
  final Color sub;
  final Color muted;
  final Color line;

  // Ряды графиков.
  /// Поступления (и чистые поступления).
  final Color income;

  /// Начислено.
  final Color accrued;

  /// Расходы.
  final Color expense;

  /// Финансовый результат.
  final Color result;

  /// Пациенты.
  final Color patients;

  /// Прошлый период — нейтральный серый, всегда с подписью в легенде.
  final Color previous;

  /// Способ «Перевод».
  final Color transfer;

  /// «Прочие» и «способ не распознан» — нейтральный серый.
  final Color other;

  final Color tooltipBg;
  final Color tooltipFg;

  // Состояния: только со значком и словом, не цветом в одиночку.
  final Color good;
  final Color bad;
  final Color warn;
  final Color goodBg;
  final Color badBg;
  final Color warnBg;
  final Color infoBg;
  final Color info;

  /// Цвета способов оплаты — в постоянном порядке (наличные, карта,
  /// перевод), а «способ не распознан» — нейтральным серым. Те же, что у
  /// `methodTone` общего набора: «Перевод» раньше был цвета расходов.
  Color method(String key) => switch (key) {
    'cash' => income,
    'card' => result,
    'transfer' => transfer,
    _ => other,
  };

  /// Рамка карточки.
  BoxDecoration card({Color? border}) => BoxDecoration(
    color: surface,
    borderRadius: BorderRadius.circular(AppColors.rCard),
    border: Border.all(color: border ?? line),
  );
}
