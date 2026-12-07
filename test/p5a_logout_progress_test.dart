import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/widgets/logout_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Окно «Выходим…» на время ожидания очереди записей при «Выйти»
/// (решение владельца 07.12.2026: выход до 5 с ждёт очередь, пока экран
/// открыт).
///
/// ДЕФЕКТ, который закрывает окно. Без него «Выйти» несколько секунд «ничего
/// не делал»: человек нажимал снова, закрывал вкладку или продолжал работать
/// — запись, сделанная в эти секунды, могла уже не попасть в проверку
/// очереди. Окно говорит, что идёт выход, и закрывает экран от новых
/// действий до его конца.
void main() {
  Widget host(Future<void> Function() logout) => MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => runLogoutWithProgress(context, logout),
            child: const Text('Выйти'),
          ),
        ),
      ),
    ),
  );

  testWidgets('пока выход ждёт очередь — окно «Выходим…», и закрыть его '
      'нельзя; выход кончился — окна нет', (t) async {
    final gate = Completer<void>();
    await t.pumpWidget(host(() => gate.future));
    await t.tap(find.text('Выйти'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('logout-progress')), findsOneWidget);
    expect(find.text(kLogoutProgressText), findsOneWidget);

    // Ни щелчок мимо окна, ни «назад» его не закрывают.
    await t.tapAt(const Offset(5, 5));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(kLogoutProgressText), findsOneWidget);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    await nav.maybePop();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(kLogoutProgressText), findsOneWidget);

    gate.complete();
    await t.pumpAndSettle();
    expect(find.text(kLogoutProgressText), findsNothing);
    // Под окном — тот же экран: снято именно окно, а не страница.
    expect(find.text('Выйти'), findsOneWidget);
  });

  testWidgets('выход увёл на /login раньше, чем кончился, — окно ушло со '
      'страницей, и ничего лишнего не закрыто', (t) async {
    final gate = Completer<void>();
    late final GoRouter router;
    router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (context, _) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => runLogoutWithProgress(context, () async {
                  // Как AuthController: состояние «вышел» → маршрутизатор
                  // уводит на /login, а сам выход ещё дописывает своё.
                  router.go('/login');
                  await gate.future;
                }),
                child: const Text('Выйти'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/login',
          builder: (_, _) => const Scaffold(body: Text('Вход')),
        ),
      ],
    );
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    await t.tap(find.text('Выйти'));
    await t.pumpAndSettle();
    expect(find.text('Вход'), findsOneWidget);
    expect(find.text(kLogoutProgressText), findsNothing);

    gate.complete();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    // `pop` вместо снятия своего маршрута закрыл бы здесь экран входа.
    expect(find.text('Вход'), findsOneWidget);
    expect(find.text(kLogoutProgressText), findsNothing);
  });

  testWidgets('выход упал — окно всё равно снято, ошибка — вызывающему', (
    t,
  ) async {
    Object? caught;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                try {
                  await runLogoutWithProgress(
                    context,
                    () async => throw StateError('signOut'),
                  );
                } catch (e) {
                  caught = e;
                }
              },
              child: const Text('Выйти'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Выйти'));
    await t.pumpAndSettle();
    expect(caught, isA<StateError>());
    expect(find.text(kLogoutProgressText), findsNothing);
    expect(find.text('Выйти'), findsOneWidget);
  });

  test('сторож: каждое «Выйти» в lib идёт через окно ожидания', () {
    final direct = <String>[];
    final wrapped = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final src = f.readAsStringSync();
      final p = f.path.replaceAll(r'\', '/');
      // Прямой вызов выхода вне слоя входа (экран, меню) — мимо окна.
      // Сам контроллер и репозиторий зовут `_repo.logout()` — это и есть
      // выход, а не кнопка.
      if (!p.startsWith('lib/features/auth/') &&
          RegExp(r'\.logout\(\s*\)').hasMatch(src)) {
        direct.add(p);
      }
      if (src.contains('runLogoutWithProgress(') &&
          !p.endsWith('logout_progress.dart')) {
        wrapped.add(p);
      }
    }
    expect(direct, isEmpty, reason: 'выход без окна ожидания: $direct');
    // Сторож не молчит: обе кнопки «Выйти» найдены.
    expect(
      wrapped,
      containsAll(<String>[
        'lib/core/widgets/app_shell.dart',
        'lib/features/clinics/presentation/clinic_suspended_screen.dart',
      ]),
    );
  });
}
