import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/auth/clinic_scope.dart';
import '../core/auth/clinic_types.dart';
import '../core/auth/module_access.dart';
import '../core/theme/theme_controller.dart';
import '../core/update/new_version_banner.dart';
import '../core/utils/day_rollover.dart';
import '../features/auth/application/auth_controller.dart';
import 'router.dart';
import 'theme.dart';

/// Ключ корневого ScaffoldMessenger — того, через который показываются все
/// всплывающие сообщения приложения.
///
/// ЗАЧЕМ. Снэк с кнопкой (например, «Запись добавлена · Печать заключения»)
/// сам не закрывается, а выход из системы страницу не перезагружает. Такой
/// снэк переживал выход: следующий сотрудник видел его на экране входа и после
/// входа мог нажать «Печать» — и напечатать заключение чужого пациента с
/// подписью прежнего специалиста. По этому ключу [CadmirApp] убирает все
/// снэки в момент выхода.
final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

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
    // Сотрудник вышел (или сессия сменилась на другого) — снэки прежней
    // сессии, вместе с их кнопками и захваченными в них данными, убираем
    // сразу, включая стоящие в очереди.
    ref.listen<AuthState>(authControllerProvider, (prev, next) {
      final was = prev?.user;
      if (was != null && next.user?.id != was.id) {
        rootScaffoldMessengerKey.currentState?.clearSnackBars();
      }
    });
    // Режим доступа клиники — в статик для friendlyError (чистая функция без
    // ref): отказ правил при истёкшей оплате должен называться оплатой, а не
    // «нет прав». Слушает корень приложения, а не оболочка: на экране
    // приостановки оболочки нет, а сообщения об ошибках там тоже бывают.
    ref.listen<ClinicAccess?>(clinicAccessProvider, (_, next) {
      ClinicScope.accessLevel = next?.level;
      ClinicScope.paidUntilUnreadable = next?.paidUntilUnreadable ?? false;
    });
    return MaterialApp.router(
      title: 'Цадмир',
      scaffoldMessengerKey: rootScaffoldMessengerKey,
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
      // Полоса «Вышла новая версия» — там же, над навигатором: она видна на
      // экране входа и на любом экране после него, и вход/выход её не
      // сбрасывает (см. NewVersionBanner).
      builder: (context, child) => DayRolloverGuard(
        child: NewVersionBanner(child: child ?? const SizedBox.shrink()),
      ),
    );
  }
}
