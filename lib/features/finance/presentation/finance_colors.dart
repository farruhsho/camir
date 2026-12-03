import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';

/// Цвета экранов «Финансов» (смены, отчёты, расшифровка, состояния) — из
/// темы приложения.
///
/// ЗАЧЕМ. Константы `AppColors` — светлые: белая карточка, тёмно-зелёный
/// текст, бледные подложки предупреждений. В тёмной теме виджеты, бравшие их
/// напрямую, рисовали белые плашки посреди тёмного экрана, а подписи
/// `AppColors.ink` на тёмной поверхности сливались с фоном — полоса «данные
/// неполные» читалась как пустое место. Поверхности и текст поэтому
/// берутся из `ColorScheme`, а подложки состояний — отдельными ступенями
/// для тёмной темы (те же, что у палитры «Обзора»). Цвета статусов
/// (красный, янтарный, зелёный, синий) — средние по яркости и читаются на
/// обеих темах, их оставляем.
@immutable
class FinanceColors {
  const FinanceColors._({
    required this.dark,
    required this.canvas,
    required this.surface,
    required this.line,
    required this.line2,
    required this.ink,
    required this.sub,
    required this.muted,
    required this.accent,
    required this.accentBg,
    required this.accentFg,
    required this.redBg,
    required this.amberBg,
    required this.greenBg,
    required this.blueBg,
  });

  factory FinanceColors.of(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return FinanceColors._(
      dark: dark,
      canvas: theme.scaffoldBackgroundColor,
      surface: cs.surface,
      line: cs.outlineVariant,
      line2: cs.surfaceContainerHighest,
      ink: cs.onSurface,
      sub: cs.onSurfaceVariant,
      muted: cs.outline,
      accent: cs.primary,
      accentBg: dark ? AppColors.darkCard2 : AppColors.tealBg,
      accentFg: dark ? AppColors.mintLight : AppColors.tealDark,
      redBg: cs.errorContainer,
      amberBg: dark ? const Color(0xFF3A2E1A) : AppColors.amberBg,
      greenBg: dark ? const Color(0xFF16302A) : AppColors.greenBg,
      blueBg: dark ? const Color(0xFF16283A) : AppColors.blueBg,
    );
  }

  final bool dark;

  /// Фон экрана (под карточками).
  final Color canvas;

  /// Карточка, таблица, лист.
  final Color surface;

  /// Линии и рамки.
  final Color line;

  /// Слабая подложка: зебра, подытог, заголовок группы.
  final Color line2;

  /// Основной текст.
  final Color ink;

  /// Второстепенный текст.
  final Color sub;

  /// Третьестепенный текст, значки, «—».
  final Color muted;

  /// Фирменный бирюзовый.
  final Color accent;

  /// Подложка выделенного (активный чип, шапка таблицы, итог) и текст на ней.
  final Color accentBg;
  final Color accentFg;

  /// Подложки состояний: сбой, неполнота, хорошо, пояснение.
  final Color redBg;
  final Color amberBg;
  final Color greenBg;
  final Color blueBg;

  // Цвета статусов — одинаковые в обеих темах.
  Color get red => AppColors.red;
  Color get amber => AppColors.amber;
  Color get green => AppColors.green;
  Color get blue => AppColors.blue;
}

/// `context.fc` — цвета «Финансов» по теме контекста.
extension FinanceColorsContext on BuildContext {
  FinanceColors get fc => FinanceColors.of(this);
}
