import 'package:cadmir/core/auth/session_verdict.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/presentation/login_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Экран выхода с причиной (ТЗ фазы 5, 5.2 и 5.12): сессию закрыл вердикт
/// подписки — человек видит на экране входа, почему, а не пустую форму.
class _SignedOut extends AuthController {
  _SignedOut(this.reason);

  final String? reason;

  @override
  AuthState build() => AuthState(AuthStatus.unauthenticated, null, reason);
}

Future<void> _pump(
  WidgetTester tester,
  String? reason, {
  Map<String, Object> prefs = const <String, Object>{},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _SignedOut(reason)),
      ],
      child: const MaterialApp(home: LoginScreen()),
    ),
  );
  await tester.pump();
}

const _unsent = Key('login-unsent-writes');

void main() {
  testWidgets('доступ закрыт — причина на экране входа', (tester) async {
    const reason =
        'Доступ закрыт администратором (когда — не записано). Причина не '
        'записана. Обратитесь к администратору.';
    await _pump(tester, reason);
    expect(find.text(reason), findsOneWidget);
  });

  testWidgets('выход в другой вкладке — так и сказано', (tester) async {
    await _pump(tester, kSignedOutElsewhereText);
    expect(find.text(kSignedOutElsewhereText), findsOneWidget);
  });

  testWidgets('выход по кнопке — без полосы причины', (tester) async {
    await _pump(tester, null);
    expect(find.byKey(const Key('login-exit-reason')), findsNothing);
    expect(find.byKey(_unsent), findsNothing);
  });

  // Решение владельца 07.12.2026: «Выйти» с неотправленной очередью кэш не
  // стирает и запоминает uid (только uid) — экран входа говорит, что записи
  // остались на этом компьютере, что войти нужно снова при связи и что
  // вводить их повторно нельзя. Заметка — из запомненного на компьютере,
  // поэтому видна и после перезапуска, и любому, кто подошёл к экрану.
  group('неотправленные записи на этом компьютере', () {
    testWidgets('очередь не ушла до выхода — «остались», не вводить повторно', (
      tester,
    ) async {
      await _pump(tester, null, prefs: {'cadmir_unsent_writes__X': 'pending'});
      expect(find.byKey(_unsent), findsOneWidget);
      expect(find.text(kUnsentWritesKeptText), findsOneWidget);
      expect(kUnsentWritesKeptText, contains('остались'));
      expect(kUnsentWritesKeptText, contains('Не вводите их повторно'));
      expect(kUnsentWritesKeptText, contains('при работающей связи'));
    });

    testWidgets('проверить очередь было нельзя — «могли остаться»', (
      tester,
    ) async {
      await _pump(
        tester,
        kSignedOutElsewhereText,
        prefs: {'cadmir_unsent_writes__X': 'unknown'},
      );
      expect(find.text(kSignedOutElsewhereText), findsOneWidget);
      expect(find.text(kUnsentWritesMaybeKeptText), findsOneWidget);
      expect(kUnsentWritesMaybeKeptText, contains('могли остаться'));
      expect(kUnsentWritesMaybeKeptText, contains('Не вводите их повторно'));
    });

    testWidgets('хоть один «остались» — говорим «остались»', (tester) async {
      await _pump(
        tester,
        null,
        prefs: {
          'cadmir_unsent_writes__X': 'unknown',
          'cadmir_unsent_writes__Y': 'pending',
        },
      );
      expect(find.text(kUnsentWritesKeptText), findsOneWidget);
      expect(find.text(kUnsentWritesMaybeKeptText), findsNothing);
    });

    testWidgets('ничего не запомнено — заметки нет (и не устаревает)', (
      tester,
    ) async {
      await _pump(tester, null, prefs: {'cadmir_cache_clear_pending': true});
      expect(find.byKey(_unsent), findsNothing);
    });
  });
}
