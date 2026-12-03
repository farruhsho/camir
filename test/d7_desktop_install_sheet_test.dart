// Лист «Цадмир на рабочем столе» и ссылка «Установить на компьютер» на
// экране входа.
//
// На машине тестов kIsWeb всегда false, поэтому окружение подменяется
// (debugDesktopInstallContextOverride / параметр environment): иначе лист
// проверялся бы только в состоянии «не Windows».
import 'package:cadmir/features/auth/presentation/login_screen.dart';
import 'package:cadmir/features/desktop/desktop_install.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _windowsTab = DesktopInstallContext(
  isWeb: true,
  isWindows: true,
  inAppWindow: false,
);
const _windowsWindow = DesktopInstallContext(
  isWeb: true,
  isWindows: true,
  inAppWindow: true,
);
const _macTab = DesktopInstallContext(
  isWeb: true,
  isWindows: false,
  inAppWindow: false,
);
const _nativeApp = DesktopInstallContext(
  isWeb: false,
  isWindows: true,
  inAppWindow: false,
);

/// Высокое окно: ListView строит только видимое, а проверяются и нижние
/// разделы листа (строка «Объект»).
void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _pumpSheet(
  WidgetTester tester,
  DesktopInstallContext env, {
  bool Function(String url)? onDownload,
}) async {
  _tallView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DesktopInstallSheet(environment: env, onDownload: onDownload),
      ),
    ),
  );
}

void main() {
  tearDown(() => debugDesktopInstallContextOverride = null);

  group('лист на Windows в браузере', () {
    testWidgets('что это, шаги установки и предупреждения браузера и Windows', (
      tester,
    ) async {
      await _pumpSheet(tester, _windowsTab);
      expect(find.text('Цадмир на рабочем столе'), findsOneWidget);
      expect(find.textContaining('Своё окно'), findsOneWidget);
      expect(find.textContaining('Всегда последняя версия'), findsOneWidget);
      expect(find.textContaining('Чек одной кнопкой'), findsOneWidget);
      expect(find.byKey(const Key('desktop-download')), findsOneWidget);
      expect(find.text('Скачать установщик'), findsOneWidget);
      expect(find.textContaining('«Всё равно сохранить»'), findsOneWidget);
      expect(
        find.textContaining('«Подробнее» → «Выполнить в любом случае»'),
        findsOneWidget,
      );
      expect(find.textContaining('Прав администратора'), findsOneWidget);
      // Не в окне — фразы «вы уже в окне» нет.
      expect(find.byKey(const Key('desktop-in-window')), findsNothing);
    });

    testWidgets('режим кассы: --kiosk-printing, принтер по умолчанию, A4', (
      tester,
    ) async {
      await _pumpSheet(tester, _windowsTab);
      expect(find.textContaining('с ключом --kiosk-printing'), findsOneWidget);
      expect(
        find.textContaining('ВСЕ документы печатаются сразу на принтер по '),
        findsOneWidget,
      );
      expect(
        find.textContaining('Принтер по умолчанию должен быть чековым'),
        findsOneWidget,
      );
      expect(
        find.textContaining('всё на листе A4 или на другом принтере'),
        findsOneWidget,
      );
    });

    testWidgets('строки «Объект» и копирование в буфер', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _pumpSheet(tester, _windowsTab);

      final normal = desktopShortcutTarget(kassa: false);
      final kassa = desktopShortcutTarget(kassa: true);
      expect(find.text(normal), findsOneWidget);
      expect(find.text(kassa), findsOneWidget);
      expect(normal, contains('--app=$kCadmirSiteUrl'));
      expect(
        normal,
        contains(r'--user-data-dir="%LOCALAPPDATA%\Cadmir\profile"'),
      );
      expect(normal, isNot(contains('--kiosk-printing')));
      expect(kassa, contains(r'\Cadmir\profile-kassa"'));
      expect(kassa, endsWith('--kiosk-printing'));
      expect(
        find.textContaining('«Создать» → «Ярлык»'),
        findsOneWidget,
        reason: 'как создать ярлык вручную',
      );

      final normalBox = find.byKey(const Key('desktop-target-normal'));
      await tester.tap(
        find.descendant(of: normalBox, matching: find.text('Копировать')),
      );
      await tester.pump();
      expect(copied, <String>[normal]);
      expect(
        find.descendant(of: normalBox, matching: find.text('Скопировано')),
        findsOneWidget,
      );

      final kassaBox = find.byKey(const Key('desktop-target-kassa'));
      await tester.tap(
        find.descendant(of: kassaBox, matching: find.text('Копировать')),
      );
      await tester.pump();
      expect(copied, <String>[normal, kassa]);
    });

    testWidgets('«Скачать установщик» скачивает /desktop/cadmir-install.cmd', (
      tester,
    ) async {
      final urls = <String>[];
      await _pumpSheet(
        tester,
        _windowsTab,
        onDownload: (url) {
          urls.add(url);
          return true;
        },
      );
      await tester.tap(find.byKey(const Key('desktop-download')));
      await tester.pump();
      expect(urls, hasLength(1));
      expect(urls.single, endsWith('/$kDesktopInstallerPath'));
      expect(kDesktopInstallerPath, 'desktop/cadmir-install.cmd');
      expect(
        find.textContaining('Файл cadmir-install.cmd скачивается'),
        findsOneWidget,
      );
    });

    testWidgets('скачивание не началось — сказано и дан адрес', (tester) async {
      await _pumpSheet(tester, _windowsTab, onDownload: (_) => false);
      await tester.tap(find.byKey(const Key('desktop-download')));
      await tester.pump();
      expect(
        find.textContaining('Браузер не начал скачивание'),
        findsOneWidget,
      );
      expect(find.textContaining(kDesktopInstallerPath), findsWidgets);
    });

    testWidgets('уже в окне «Цадмир» — лист так и говорит', (tester) async {
      await _pumpSheet(tester, _windowsWindow);
      expect(find.byKey(const Key('desktop-in-window')), findsOneWidget);
      expect(find.textContaining('Вы уже в окне «Цадмир»'), findsOneWidget);
      // Установщик по-прежнему доступен: добавить ярлык кассы.
      expect(find.byKey(const Key('desktop-download')), findsOneWidget);
    });
  });

  group('не Windows — только для Windows', () {
    testWidgets('браузер на Mac/телефоне', (tester) async {
      await _pumpSheet(tester, _macTab);
      expect(find.byKey(const Key('desktop-only-windows')), findsOneWidget);
      expect(find.textContaining('только для Windows'), findsOneWidget);
      expect(find.byKey(const Key('desktop-download')), findsNothing);
      expect(find.textContaining('--app='), findsNothing);
    });

    testWidgets('программа не в браузере', (tester) async {
      await _pumpSheet(tester, _nativeApp);
      expect(find.textContaining('только для Windows'), findsOneWidget);
      expect(find.byKey(const Key('desktop-download')), findsNothing);
    });
  });

  group('вход в лист', () {
    Future<void> pumpLogin(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      _tallView(tester);
      // Сначала снять прежний экран: тот же const-виджет Flutter не
      // перестраивает, и новое окружение не было бы прочитано.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: LoginScreen())),
      );
      await tester.pump();
    }

    testWidgets('экран входа на Windows: «Установить на компьютер» → лист', (
      tester,
    ) async {
      debugDesktopInstallContextOverride = _windowsTab;
      await pumpLogin(tester);
      final link = find.byKey(const Key('desktop-install-link'));
      expect(link, findsOneWidget);
      expect(find.text('Установить на компьютер'), findsOneWidget);
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.text('Цадмир на рабочем столе'), findsOneWidget);
      expect(find.text('Скачать установщик'), findsOneWidget);
    });

    testWidgets('экран входа: в окне «Цадмир» и не на Windows ссылки нет', (
      tester,
    ) async {
      for (final env in <DesktopInstallContext>[
        _windowsWindow,
        _macTab,
        _nativeApp,
      ]) {
        debugDesktopInstallContextOverride = env;
        await pumpLogin(tester);
        expect(
          find.byKey(const Key('desktop-install-link')),
          findsNothing,
          reason:
              'isWeb=${env.isWeb} windows=${env.isWindows} '
              'inWindow=${env.inAppWindow}',
        );
        // Сам экран входа на месте.
        expect(find.text('Войти'), findsOneWidget);
      }
    });

    testWidgets('пункт меню открывает лист; предлагается только в браузере '
        'на Windows', (tester) async {
      debugDesktopInstallContextOverride = _windowsWindow;
      expect(desktopInstallOffered, isTrue, reason: 'ярлык кассы — из окна');
      debugDesktopInstallContextOverride = _macTab;
      expect(desktopInstallOffered, isFalse, reason: 'не Windows');
      debugDesktopInstallContextOverride = _windowsTab;
      expect(desktopInstallOffered, isTrue);
      _tallView(tester);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: DesktopInstallMenuTile())),
      );
      expect(find.text('Цадмир на рабочем столе'), findsOneWidget);
      await tester.tap(find.byType(DesktopInstallMenuTile));
      await tester.pumpAndSettle();
      expect(find.text('Скачать установщик'), findsOneWidget);

      debugDesktopInstallContextOverride = _nativeApp;
      expect(desktopInstallOffered, isFalse);
    });
  });
}
