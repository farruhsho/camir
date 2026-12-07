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

Future<void> _pump(WidgetTester tester, String? reason) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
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
  });
}
