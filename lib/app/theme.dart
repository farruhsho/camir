import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_typography.dart';

/// «Clinic OS» theme — explicit, token-driven [ColorScheme]s (no `fromSeed`) so
/// the whole app matches the prototype: teal brand #0F9D8F, cards radius 18,
/// Manrope/Golos type. Two genuine variants share one builder:
///
/// * [light] — light canvas #ECF1EF, white cards, ink text.
/// * [dark]  — calm deep-teal-tinted dark canvas, dark surfaces, light text,
///   the same teal accent. `themeMode.system` therefore renders a real dark UI.
///
/// The dark-teal sidebar is painted by the shell directly (always dark in both
/// modes), so the dark theme stays visually consistent with it. All surface and
/// text colours come from [AppColors]; recolouring happens here in one place.
class KozTheme {
  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static const ColorScheme _light = ColorScheme.light(
    primary: AppColors.accent,
    onPrimary: Colors.white,
    primaryContainer: AppColors.tealBg,
    onPrimaryContainer: AppColors.tealDark,
    secondary: AppColors.mint,
    onSecondary: Colors.white,
    secondaryContainer: AppColors.tealBg,
    onSecondaryContainer: AppColors.tealDark,
    surface: AppColors.card,
    onSurface: AppColors.ink,
    surfaceContainerHighest: AppColors.line2,
    surfaceContainerHigh: AppColors.line2,
    onSurfaceVariant: AppColors.sub,
    outline: AppColors.muted,
    outlineVariant: AppColors.line,
    error: AppColors.red,
    onError: Colors.white,
    errorContainer: AppColors.redBg,
    onErrorContainer: AppColors.red,
  );

  static const ColorScheme _dark = ColorScheme.dark(
    primary: AppColors.accent,
    onPrimary: Colors.white,
    primaryContainer: AppColors.tealDark,
    onPrimaryContainer: AppColors.onDark,
    secondary: AppColors.mint,
    onSecondary: AppColors.sidebarBottom,
    secondaryContainer: AppColors.tealDark,
    onSecondaryContainer: AppColors.onDark,
    surface: AppColors.darkCard,
    onSurface: AppColors.darkInk,
    surfaceContainerHighest: AppColors.darkCard2,
    surfaceContainerHigh: AppColors.darkCard2,
    onSurfaceVariant: AppColors.darkSub,
    outline: AppColors.darkMuted,
    outlineVariant: AppColors.darkLine,
    error: AppColors.red,
    onError: Colors.white,
    errorContainer: AppColors.darkRedBg,
    onErrorContainer: AppColors.red,
  );

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = dark ? _dark : _light;

    // Per-mode surface/text tokens (light values reproduce the original theme
    // exactly; dark values come from the additive AppColors.dark* tokens).
    final canvas = dark ? AppColors.darkBg : AppColors.bg;
    final surface = dark ? AppColors.darkCard : AppColors.card;
    final field = dark ? AppColors.darkCard2 : AppColors.card;
    final line = dark ? AppColors.darkLine : AppColors.line;
    final ink = dark ? AppColors.darkInk : AppColors.ink;
    final sub = dark ? AppColors.darkSub : AppColors.sub;
    // Чипы — по утверждённому макету (.chip / .chip.on): невыбранный — белый
    // (в тёмной — поверхность) с тонкой рамкой и основным текстом; выбранный
    // — бирюзовая подложка #E8F6F3, рамка #0F9D8F, текст #0B7468 (5,1 : 1).
    //
    // Раньше выбранный чип заливался самой бирюзой #0F9D8F, а текст
    // оставался тёмно-бирюзовым #0B7468 — 1,7 : 1, «30 дней» и «Сравнивать с
    // прошлым периодом» на полосе периода почти не читались. Белый текст на
    // #0F9D8F тоже не годится: 3,4 : 1 при нужных 4,5. В тёмной теме —
    // те же ступени, что у «выбранного» в наборе графиков (ChartPalette
    // chipOn*): подложка darkCard2, рамка tealLight, текст mintLight (7,9 : 1).
    final chipBg = dark ? AppColors.darkCard : AppColors.card;
    final chipFg = ink;
    final chipOnBg = dark ? AppColors.darkCard2 : AppColors.tealBg;
    final chipOnFg = dark ? AppColors.mintLight : AppColors.tealDark;
    final chipOnLine = dark ? AppColors.tealLight : AppColors.accent;
    final chipDisabledFg = dark ? AppColors.darkMuted : AppColors.muted;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      textTheme: dark
          ? AppTypography.textTheme(
              ink: AppColors.darkInk,
              sub: AppColors.darkSub,
              muted: AppColors.darkMuted,
            )
          : AppTypography.textTheme(),
      appBarTheme: AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: ink,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        // Ось wght — вместе с весом: Manrope переменный, и без оси заголовок
        // раздела («Финансы и аналитика») рисовался тонким (см.
        // AppTypography).
        titleTextStyle: TextStyle(
          fontFamily: 'Manrope',
          color: ink,
          fontWeight: FontWeight.w800,
          fontVariations: AppTypography.weight(FontWeight.w800),
          fontSize: 19,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppColors.rCard),
          side: BorderSide(color: line),
        ),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: field,
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppColors.rField),
          borderSide: BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppColors.rField),
          borderSide: BorderSide(color: line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppColors.rField),
          borderSide: const BorderSide(color: AppColors.accent, width: 1.6),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: const StadiumBorder(),
        side: WidgetStateBorderSide.resolveWith(
          (states) => BorderSide(
            color: states.contains(WidgetState.selected) ? chipOnLine : line,
          ),
        ),
        backgroundColor: chipBg,
        selectedColor: chipOnBg,
        checkmarkColor: chipOnFg,
        // Семейство — явно: M3 берёт labelStyle чипа КАК ЕСТЬ, без слияния
        // с textTheme, а у ThemeData своего семейства нет. Без него подписи
        // чипов (полоса периода над «Финансами») в вебе шли шрифтом движка
        // — Roboto с Google Fonts, а не встроенным Golos Text; на рабочем
        // месте без интернета (ради него шрифты и лежат в сборке) они могли
        // не отрисоваться вовсе.
        labelStyle: TextStyle(
          fontFamily: AppTypography.golos,
          color: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? chipDisabledFg
                : (states.contains(WidgetState.selected) ? chipOnFg : chipFg),
          ),
          fontWeight: FontWeight.w600,
          fontVariations: AppTypography.weight(FontWeight.w600),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          // Height-only minimum. `Size.fromHeight` sets width=infinity, which
          // throws "BoxConstraints forces an infinite width" for any button
          // placed in a Row (loose width). Full-width buttons get their width
          // from a tight parent (stretch Column / SizedBox), not from here.
          minimumSize: const Size(0, 48),
          backgroundColor: AppColors.accent,
          foregroundColor: Colors.white,
          // Семейство — явно, как у чипов: textStyle кнопки M3 берёт КАК
          // ЕСТЬ (widget ?? theme ?? default, без слияния с textTheme). Без
          // него «Готово», «Провести оплату» и все FilledButton в вебе шли
          // шрифтом движка, а соседняя TextButton — Golos Text.
          textStyle: TextStyle(
            fontFamily: AppTypography.golos,
            fontWeight: FontWeight.w700,
            fontVariations: AppTypography.weight(FontWeight.w700),
            fontSize: 14,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppColors.rField),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          // Height-only minimum (see filledButtonTheme above): avoid infinite
          // width when an outlined button sits in a Row.
          minimumSize: const Size(0, 46),
          foregroundColor: sub,
          side: BorderSide(color: line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppColors.rField),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: dark ? AppColors.mintLight : AppColors.tealDark,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: dark ? AppColors.darkCard2 : AppColors.sidebarTop,
        // Семейство — явно: снэкбар оборачивает текст в DefaultTextStyle
        // ровно этого стиля, без слияния с textTheme. Без семейства все
        // уведомления внизу экрана в вебе шли шрифтом движка.
        contentTextStyle: TextStyle(
          fontFamily: AppTypography.golos,
          color: dark ? AppColors.darkInk : AppColors.onDark,
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
