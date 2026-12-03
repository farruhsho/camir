// Полоса «Вышла новая версия» (lib/core/update): сверка идентификаторов
// сборки и поведение виджета. Находка RV-ROLLOUT-3: после выкатки правил
// вкладка со старой сборкой не проводит денег, а обычный F5 открывает её же
// из кэша service worker'а — механизма обновления не было.
import 'package:cadmir/core/update/build_id.dart';
import 'package:cadmir/core/update/new_version_banner.dart';
import 'package:cadmir/core/update/reload_plan.dart';
import 'package:cadmir/core/update/update_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _bannerText =
    'Вышла новая версия — сохраните работу и нажмите «Обновить».';

/// Опубликованный идентификатор, который тест меняет по ходу.
class _Server {
  _Server(this.published);

  String? published;
  Object? error;
  int calls = 0;

  Future<String?> fetch() async {
    calls++;
    if (error != null) throw error!;
    return published;
  }
}

class _Reloader {
  _Reloader(this.outcome);

  ReloadOutcome outcome;
  int calls = 0;

  Future<ReloadOutcome> reload() async {
    calls++;
    return outcome;
  }
}

/// Как в приложении (lib/app/app.dart): полоса в builder MaterialApp, над
/// навигатором; [home] — экран под ней.
Widget _app({
  required String embedded,
  required _Server server,
  _Reloader? reloader,
  DateTime Function()? now,
  Widget? home,
}) => MaterialApp(
  builder: (context, child) => NewVersionBanner(
    embeddedBuildId: embedded,
    fetchPublished: server.fetch,
    reload: (reloader ?? _Reloader(ReloadOutcome.reloading)).reload,
    now: now ?? DateTime.now,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home ?? const Scaffold(body: Center(child: Text('экран приложения'))),
);

void main() {
  group('parseBuildId / isNewBuildPublished', () {
    test('идентификатор из файла: пробелы и перевод строки срезаются', () {
      expect(
        parseBuildId('abc1234567-20261203101500\n'),
        'abc1234567-20261203101500',
      );
      expect(
        parseBuildId('  abc1234567-dirty-20261203101500 '),
        'abc1234567-dirty-20261203101500',
      );
    });

    test('не идентификатор — «не знаем», а не новая версия', () {
      // Firebase Hosting на отсутствующий файл отдаёт index.html с кодом 200.
      expect(parseBuildId('<!DOCTYPE html>\n<html><head>'), isNull);
      expect(parseBuildId('Not Found'), isNull);
      expect(parseBuildId(''), isNull);
      expect(parseBuildId(null), isNull);
      expect(parseBuildId('a' * 81), isNull);
    });

    test('новая версия — только когда оба известны и различаются', () {
      expect(isNewBuildPublished(embedded: 'b1', published: 'b2'), isTrue);
      expect(isNewBuildPublished(embedded: 'b1', published: 'b1\n'), isFalse);
      expect(isNewBuildPublished(embedded: 'b1', published: null), isFalse);
      expect(
        isNewBuildPublished(embedded: 'b1', published: '<html></html>'),
        isFalse,
      );
      // Без вшитого идентификатора (разработка, тесты) — никогда.
      expect(isNewBuildPublished(embedded: '', published: 'b2'), isFalse);
    });

    test('в тестах BUILD_ID не задан — механизм выключен', () {
      expect(kEmbeddedBuildId, isEmpty);
    });

    test('вне веба опубликованной сборки нет, перезагрузки тоже', () async {
      expect(await fetchPublishedBuildId(), isNull);
      expect(await reloadToPublishedBuild(), ReloadOutcome.manual);
    });
  });

  group('NewVersionBanner', () {
    testWidgets('без BUILD_ID — ни запросов, ни полосы, дерево как есть', (
      tester,
    ) async {
      final server = _Server('другая-сборка');
      await tester.pumpWidget(_app(embedded: '', server: server));
      await tester.pump(const Duration(minutes: 20));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(server.calls, 0);
      expect(find.text(_bannerText), findsNothing);
      expect(find.text('экран приложения'), findsOneWidget);
      expect(find.byType(NewVersionBanner), findsOneWidget);
    });

    testWidgets(
      'опубликована та же сборка — полосы нет; проверка повторяется',
      (tester) async {
        final server = _Server('b1');
        await tester.pumpWidget(_app(embedded: 'b1', server: server));
        await tester.pump();
        expect(server.calls, 1, reason: 'проверка сразу после запуска');
        expect(find.text(_bannerText), findsNothing);
        await tester.pump(const Duration(minutes: 5));
        expect(server.calls, 2, reason: 'периодическая проверка');
        expect(find.text(_bannerText), findsNothing);
      },
    );

    testWidgets('опубликована другая сборка — полоса с кнопкой «Обновить»', (
      tester,
    ) async {
      final server = _Server('b2');
      await tester.pumpWidget(_app(embedded: 'b1', server: server));
      await tester.pump();
      expect(find.text(_bannerText), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Обновить'), findsOneWidget);
      // Экран приложения под полосой — на месте.
      expect(find.text('экран приложения'), findsOneWidget);
      // Новая версия найдена — сервер больше не спрашиваем.
      await tester.pump(const Duration(minutes: 30));
      expect(server.calls, 1);
    });

    testWidgets(
      'выкатка во время работы: полоса появляется на очередной проверке',
      (tester) async {
        final server = _Server('b1');
        await tester.pumpWidget(_app(embedded: 'b1', server: server));
        await tester.pump();
        expect(find.text(_bannerText), findsNothing);
        server.published = 'b2';
        await tester.pump(const Duration(minutes: 5));
        expect(find.text(_bannerText), findsOneWidget);
      },
    );

    testWidgets(
      'файл не прочитан, сбой запроса, HTML вместо идентификатора — полосы нет',
      (tester) async {
        for (final setup in <void Function(_Server)>[
          (s) => s.published = null,
          (s) => s.error = Exception('нет связи'),
          (s) => s.published = '<!DOCTYPE html><html></html>',
        ]) {
          final server = _Server('b1');
          setup(server);
          await tester.pumpWidget(_app(embedded: 'b1', server: server));
          await tester.pump();
          await tester.pump(const Duration(minutes: 5));
          expect(server.calls, 2);
          expect(find.text(_bannerText), findsNothing);
          expect(find.text('экран приложения'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );

    testWidgets(
      '«Обновить» — переход на новую сборку; кнопка не жмётся дважды',
      (tester) async {
        final server = _Server('b2');
        final reloader = _Reloader(ReloadOutcome.reloading);
        await tester.pumpWidget(
          _app(embedded: 'b1', server: server, reloader: reloader),
        );
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Обновить'));
        await tester.pump();
        expect(reloader.calls, 1);
        // Страница перезагружается — кнопка остаётся неактивной.
        final button = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Обновление…'),
        );
        expect(button.onPressed, isNull);
      },
    );

    testWidgets(
      'без связи — страница не тронута, сказано почему, можно повторить',
      (tester) async {
        final server = _Server('b2');
        final reloader = _Reloader(ReloadOutcome.offline);
        await tester.pumpWidget(
          _app(embedded: 'b1', server: server, reloader: reloader),
        );
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Обновить'));
        await tester.pump();
        expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
        expect(find.text(_bannerText), findsOneWidget);
        reloader.outcome = ReloadOutcome.reloading;
        await tester.tap(find.widgetWithText(FilledButton, 'Обновить'));
        await tester.pump();
        expect(reloader.calls, 2);
      },
    );

    testWidgets('автоматически не вышло — подсказка Ctrl+Shift+R', (
      tester,
    ) async {
      final server = _Server('b2');
      final reloader = _Reloader(ReloadOutcome.manual);
      await tester.pumpWidget(
        _app(embedded: 'b1', server: server, reloader: reloader),
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Обновить'));
      await tester.pump();
      expect(find.textContaining('Ctrl+Shift+R'), findsOneWidget);
    });

    testWidgets('появление полосы не стирает набранное на экране', (
      tester,
    ) async {
      final server = _Server('b1');
      await tester.pumpWidget(
        _app(
          embedded: 'b1',
          server: server,
          home: const Scaffold(body: Center(child: TextField())),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'сумма 1500');
      server.published = 'b2';
      await tester.pump(const Duration(minutes: 5));
      expect(find.text(_bannerText), findsOneWidget);
      expect(find.text('сумма 1500'), findsOneWidget);
    });

    testWidgets(
      'состояние экрана без GlobalKey тоже переживает появление полосы',
      (tester) async {
        // Навигатор приложения держится на GlobalKey и переживёт что угодно;
        // а вот виджет без ключа сохраняется, только если дерево под полосой
        // не перестраивается целиком.
        final server = _Server('b1');
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => NewVersionBanner(
              embeddedBuildId: 'b1',
              fetchPublished: server.fetch,
              reload: _Reloader(ReloadOutcome.reloading).reload,
              child: const _Counter(),
            ),
            home: const SizedBox.shrink(),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('нажато 0'));
        await tester.pump();
        await tester.tap(find.text('нажато 1'));
        await tester.pump();
        expect(find.text('нажато 2'), findsOneWidget);
        server.published = 'b2';
        await tester.pump(const Duration(minutes: 5));
        expect(find.text(_bannerText), findsOneWidget);
        expect(find.text('нажато 2'), findsOneWidget);
      },
    );

    testWidgets('возврат на вкладку — проверка, но не чаще раза в minGap', (
      tester,
    ) async {
      var clock = DateTime(2026, 12, 3, 10);
      final server = _Server('b1');
      await tester.pumpWidget(
        _app(embedded: 'b1', server: server, now: () => clock),
      );
      await tester.pump();
      expect(server.calls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(server.calls, 1, reason: 'через 0 с после проверки — рано');
      clock = clock.add(const Duration(seconds: 31));
      server.published = 'b2';
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      // Ответ сервера приходит микрозадачей ПОСЛЕ события: pump(zero) сперва
      // её выполняет, потом рисует кадр (pump() без времени кадр бы пропустил).
      await tester.pump(Duration.zero);
      expect(server.calls, 2);
      expect(find.text(_bannerText), findsOneWidget);
    });
  });

  _wave6();
}

/// Волна 6 (исполнитель Z): хвосты кнопки «Обновить» и признак новой
/// версии, видный любой роли.
void _wave6() {
  group('кнопка «Обновить»: что проверяет и что говорит', () {
    test('сервер не ответил — «нет связи», страница не трогается', () {
      expect(reloadPrecheck(FetchResult.noAnswer, null), ReloadOutcome.offline);
    });

    test('сервер ответил, а версию не узнать — НЕ «нет связи»', () {
      // 404 у Netlify: файла версии нет (выкатили без deploy.sh).
      expect(
        reloadPrecheck(FetchResult.httpError, null),
        ReloadOutcome.unverified,
      );
      // Hosting на отсутствующий файл отдаёт index.html с кодом 200.
      expect(
        reloadPrecheck(FetchResult.ok, '<!DOCTYPE html><html></html>'),
        ReloadOutcome.unverified,
      );
      expect(
        reloadProblemText(ReloadOutcome.unverified),
        'Не удалось проверить новую версию — обновите страницу '
        '(Ctrl+Shift+R).',
      );
      expect(
        reloadProblemText(ReloadOutcome.unverified),
        isNot(contains('Нет связи')),
      );
    });

    test('зеркало: версия прочитана — обновление идёт дальше', () {
      expect(reloadPrecheck(FetchResult.ok, 'b2\n'), isNull);
      expect(reloadProblemText(ReloadOutcome.reloading), isNull);
      expect(
        reloadProblemText(ReloadOutcome.offline),
        startsWith('Нет связи с сервером'),
      );
    });

    test('шрифты иконок и манифесты перекачиваются мимо кэша', () {
      final paths = <String>[for (final f in kRefreshFiles) f.path];
      expect(
        paths,
        containsAll(<String>[
          'flutter_bootstrap.js',
          'main.dart.js',
          'assets/fonts/MaterialIcons-Regular.otf',
          'assets/packages/cupertino_icons/assets/CupertinoIcons.ttf',
          'assets/FontManifest.json',
        ]),
      );
      // Без загрузчика и кода новая сборка не запустится — они обязательны.
      for (final f in kRefreshFiles) {
        expect(
          f.required,
          f.path == 'flutter_bootstrap.js' || f.path == 'main.dart.js',
          reason: f.path,
        );
      }
    });

    test('перекачка: обрыв — «нет связи»; ошибка сервера — по файлу', () {
      const main = RefreshFile('main.dart.js');
      const font = RefreshFile(
        'assets/fonts/MaterialIcons-Regular.otf',
        required: false,
      );
      expect(refetchOutcome(main, FetchResult.ok), isNull);
      expect(refetchOutcome(font, FetchResult.ok), isNull);
      expect(refetchOutcome(main, FetchResult.noAnswer), ReloadOutcome.offline);
      expect(refetchOutcome(font, FetchResult.noAnswer), ReloadOutcome.offline);
      // Сервер ответил ошибкой на код — связь есть, обновить вручную.
      expect(refetchOutcome(main, FetchResult.httpError), ReloadOutcome.manual);
      // Шрифта в этой сборке нет — пропустить, а не застрять на старой.
      expect(refetchOutcome(font, FetchResult.httpError), isNull);
    });

    testWidgets('полоса: версия не проверена — «обновите страницу», а не '
        '«нет связи»', (tester) async {
      final server = _Server('b2');
      final reloader = _Reloader(ReloadOutcome.unverified);
      await tester.pumpWidget(
        _app(embedded: 'b1', server: server, reloader: reloader),
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Обновить'));
      await tester.pump();
      expect(
        find.text(
          'Не удалось проверить новую версию — обновите страницу '
          '(Ctrl+Shift+R).',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Нет связи'), findsNothing);
      // Кнопка снова доступна.
      expect(find.widgetWithText(FilledButton, 'Обновить'), findsOneWidget);
    });
  });

  group('название вкладки — признак новой версии для любой роли', () {
    test('время сборки — по Бишкеку, как его печатает deploy.sh', () {
      expect(
        buildTimeText('abc1234567-dirty-20261203101500'),
        '03.12.2026 16:15',
      );
      expect(buildTimeText('nogit-20261231200000'), '01.01.2027 02:00');
      // Не время — null, а не выдуманная дата.
      expect(buildTimeText('abc1234567'), isNull);
      expect(buildTimeText('abc-20261340101500'), isNull);
      expect(buildTimeText('abc-20261203106000'), isNull);
    });

    test('название: приложение · версия; без BUILD_ID — как есть', () {
      expect(
        tabTitleWithBuild('Цадмир', 'abc1234567-20261203101500'),
        'Цадмир · версия от 03.12.2026 16:15',
      );
      expect(
        tabTitleWithBuild('Цадмир', 'local-build'),
        'Цадмир · версия local-build',
      );
      expect(tabTitleWithBuild('Цадмир', ''), 'Цадмир');
      expect(tabTitleWithBuild('Цадмир', '<html>'), 'Цадмир');
    });

    Future<List<String>> titles(WidgetTester tester, String embedded) async {
      final labels = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setApplicationSwitcherDescription') {
            labels.add((call.arguments as Map)['label'] as String);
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
      final server = _Server(embedded.isEmpty ? null : embedded);
      await tester.pumpWidget(
        MaterialApp(
          title: 'Цадмир',
          builder: (context, child) => NewVersionBanner(
            embeddedBuildId: embedded,
            fetchPublished: server.fetch,
            reload: _Reloader(ReloadOutcome.reloading).reload,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: Text('экран')),
        ),
      );
      await tester.pump();
      return labels;
    }

    testWidgets('вшит BUILD_ID — вкладка «Цадмир · версия от …»', (
      tester,
    ) async {
      final labels = await titles(tester, 'abc1234567-20261203101500');
      // Последнее слово — за вложенным Title: его и видит браузер.
      expect(labels.last, 'Цадмир · версия от 03.12.2026 16:15');
    });

    testWidgets('появление полосы не возвращает название без версии', (
      tester,
    ) async {
      final labels = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setApplicationSwitcherDescription') {
            labels.add((call.arguments as Map)['label'] as String);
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
      final server = _Server('abc1234567-20261203101500');
      await tester.pumpWidget(
        MaterialApp(
          title: 'Цадмир',
          builder: (context, child) => NewVersionBanner(
            embeddedBuildId: 'abc1234567-20261203101500',
            fetchPublished: server.fetch,
            reload: _Reloader(ReloadOutcome.reloading).reload,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: Text('экран')),
        ),
      );
      await tester.pump();
      server.published = 'def7654321-20261204101500';
      await tester.pump(const Duration(minutes: 5));
      expect(find.text(_bannerText), findsOneWidget);
      expect(labels.last, 'Цадмир · версия от 03.12.2026 16:15');
    });

    testWidgets('зеркало: без BUILD_ID — название приложения как есть', (
      tester,
    ) async {
      final labels = await titles(tester, '');
      expect(labels, isNotEmpty);
      expect(labels.last, 'Цадмир');
    });
  });
}

/// Экран со своим состоянием и без ключа.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _n = 0;

  @override
  Widget build(BuildContext context) => Center(
    child: GestureDetector(
      onTap: () => setState(() => _n++),
      child: Text('нажато $_n', textDirection: TextDirection.ltr),
    ),
  );
}
