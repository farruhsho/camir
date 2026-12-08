import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:cadmir/features/staff/domain/login_history.dart';
import 'package:cadmir/features/staff/presentation/my_signature_screen.dart';
import 'package:cadmir/features/staff/presentation/staff_card_extras.dart'
    show myLoginHistoryProvider;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// «Моя подпись»: строка «Текущий вход» и «Обновить сведения о входе» —
/// для проверки V1 владельцем после выкатки 5а (ТЗ 5.2, раздел 6).
///
/// Через настоящий `AuthRepository` на подделке входа: проверяется, что
/// время берётся из `auth_time` токена и что кнопка обновляет токен
/// принудительно (`getIdToken(true)`), а не перечитывает старый.
class _FakeAuth extends AuthController {
  @override
  AuthState build() => const AuthState(
    AuthStatus.authenticated,
    AuthUser(id: 'u1', email: 'u1@clinic.kg', fullName: 'Владелец'),
  );
}

Future<void> _pump(
  WidgetTester tester,
  FakeFirebaseAuth auth, {
  List<LoginEvent> history = const <LoginEvent>[],
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_FakeAuth.new),
        authRepositoryProvider.overrideWithValue(
          AuthRepository(auth, FakeStaffDb()),
        ),
        // Свои входы (5в) — без Firestore.
        myLoginHistoryProvider.overrideWith((ref, uid) async => history),
      ],
      child: const MaterialApp(home: MySignatureScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  tearDown(ClinicScope.clear);

  testWidgets('«Текущий вход: ДД.ММ.ГГГГ ЧЧ:ММ» из auth_time токена', (
    tester,
  ) async {
    final t1 = DateTime(2026, 12, 7, 9, 5);
    final auth = FakeFirebaseAuth(
      signedIn: true,
      // Дробное число — как может прийти на web.
      claims: <String, dynamic>{
        'auth_time': t1.millisecondsSinceEpoch / 1000 + 0.0,
      },
    );
    await _pump(tester, auth);
    expect(find.text('Текущий вход: 07.12.2026 09:05'), findsOneWidget);
    expect(auth.forcedRefreshes, 0);
  });

  testWidgets('«Обновить сведения о входе» — принудительно обновляет токен '
      'и показывает новое время', (tester) async {
    final t1 = DateTime(2026, 12, 7, 9, 5);
    final t2 = DateTime(2026, 12, 7, 9, 8);
    final auth =
        FakeFirebaseAuth(
            signedIn: true,
            claims: <String, dynamic>{
              'auth_time': t1.millisecondsSinceEpoch ~/ 1000,
            },
          )
          ..refreshedClaims = <String, dynamic>{
            'auth_time': t2.millisecondsSinceEpoch ~/ 1000,
          };
    await _pump(tester, auth);
    await tester.tap(find.text('Обновить сведения о входе'));
    await tester.pumpAndSettle();
    expect(auth.forcedRefreshes, 1);
    expect(
      find.text(
        'Текущий вход: ${formatAuthTime(t2.millisecondsSinceEpoch ~/ 1000)}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('нет auth_time — так и сказано, без даты-заглушки', (
    tester,
  ) async {
    final auth = FakeFirebaseAuth(signedIn: true);
    await _pump(tester, auth);
    expect(
      find.text('Текущий вход: время неизвестно — в сведениях о входе его нет'),
      findsOneWidget,
    );
  });

  testWidgets('«Мои входы» (5в, проверка V0): строка своего входа видна', (
    tester,
  ) async {
    final auth = FakeFirebaseAuth(signedIn: true);
    await _pump(
      tester,
      auth,
      history: <LoginEvent>[
        LoginEvent(
          id: 'u1__1765170000',
          uid: 'u1',
          outcome: 'ok',
          at: DateTime(2026, 12, 9, 8, 30),
          userAgent:
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/131.0 Safari/537.36',
          buildId: 'b1',
          platform: 'web',
        ),
      ],
    );
    expect(find.text('Мои входы'), findsOneWidget);
    expect(find.textContaining('09.12.2026 08:30 · вход'), findsOneWidget);
  });

  testWidgets('«Мои входы»: записей нет — так и сказано', (tester) async {
    await _pump(tester, FakeFirebaseAuth(signedIn: true));
    expect(find.text('Записанных входов нет.'), findsOneWidget);
  });
}
