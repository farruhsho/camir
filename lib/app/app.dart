import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/theme_controller.dart';
import '../core/utils/day_rollover.dart';
import 'router.dart';
import 'theme.dart';

/// Единственная локаль приложения — русский (ru_RU).
///
/// Интерфейс целиком написан по-русски, поэтому системные виджеты Material
/// (`showDatePicker`, `showTimePicker`, контекстное меню полей ввода, подписи
/// прокрутки) обязаны говорить на том же языке. Без делегатов локализации
/// Flutter отдаёт `en_US`, и календарь выбора даты рождения показывает
/// «Sun/Mon», «SELECT DATE» и «CANCEL» посреди русского экрана.
const Locale kRuLocale = Locale('ru', 'RU');

class CadmirApp extends ConsumerWidget {
  const CadmirApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'Цадмир',
      debugShowCheckedModeBanner: false,
      // Локаль зафиксирована, а не берётся из системы: приложение
      // одноязычное, и подмена языка ОС не должна ломать интерфейс.
      locale: kRuLocale,
      supportedLocales: const <Locale>[kRuLocale],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: KozTheme.light(),
      darkTheme: KozTheme.dark(),
      themeMode: ref.watch(themeModeProvider),
      routerConfig: router,
      // Сторож смены суток оборачивает ВСЁ приложение, а не отдельный экран:
      // дневные подписки живут дольше любого экрана, и следить за датой должен
      // тот, кто живёт столько же (см. DayRolloverGuard).
      builder: (context, child) =>
          DayRolloverGuard(child: child ?? const SizedBox.shrink()),
    );
  }
}
