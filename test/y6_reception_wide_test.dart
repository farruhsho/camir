import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/cabinets/data/cabinets_repository.dart';
import 'package:cadmir/features/cabinets/domain/cabinet.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/presentation/reception_screen.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель Y, волна 6. Регистратура держала контроллер вкладок ленивым
// `late final`: в широкой раскладке (форма и очередь двумя колонками) вкладки
// не строились, и первым обращением к контроллеру оказывался
// `_tabs.dispose()`. Контроллер создавался прямо в dispose, тикер искал
// предка уже снятого виджета — «Looking up a deactivated widget's ancestor
// is unsafe» при каждом уходе с регистратуры на компьютере. Поэтому и тест
// регистратуры проходил только на 375 px.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _reception = AuthUser(
  id: 'r1',
  email: 'r@c.kg',
  fullName: 'Ресепшен',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'visits.create',
    'visits.read',
    'visits.update',
    'payments.read',
    'payments.create',
    'services.read',
  ],
);

/// Только очередь: без права регистрации форма и вкладки не строятся.
const _queueOnly = AuthUser(
  id: 'r2',
  email: 'q@c.kg',
  fullName: 'Кассир',
  permissions: <String>['visits.read', 'payments.read', 'payments.create'],
);

Widget _app(AuthUser user) => ProviderScope(
  overrides: <Override>[
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    cashAvailabilityProvider.overrideWithValue(
      const CashAvailability(status: CashStatus.closed),
    ),
    todayVisitsProvider.overrideWith(
      (ref) => Stream<List<Visit>>.value(const <Visit>[]),
    ),
    activeServicesProvider.overrideWith((ref) async => const <ServiceItem>[]),
    // Направления — справочник клиники (волна 8). Без подмены форма
    // строилась бы с «не загрузился» (Firebase в тестах нет), и ширину
    // проверяли бы не у той выпадашки, что видит регистратор.
    allReferralKindsProvider.overrideWith(
      (ref) async => const ReferralKindsLoad(
        kinds: kStandardReferralKinds,
        standardFallback: true,
      ),
    ),
    activeReferralKindsProvider.overrideWith(
      (ref) async => kStandardReferralKinds,
    ),
    cabinetsProvider.overrideWith((ref) async => const <Cabinet>[]),
    specialistsProvider.overrideWith((ref) async => const <StaffMember>[]),
  ],
  child: MaterialApp(
    theme: KozTheme.light(),
    home: const Scaffold(body: ReceptionScreen()),
  ),
);

Future<void> _loadRealFonts() async {
  Future<ByteData> read(String path) async {
    final bytes = await File(path).readAsBytes();
    return ByteData.view(bytes.buffer);
  }

  await (FontLoader(
    AppTypography.golos,
  )..addFont(read('fonts/GolosText.ttf'))).load();
  await (FontLoader(
    AppTypography.manrope,
  )..addFont(read('fonts/Manrope.ttf'))).load();
}

/// Монтирует регистратуру на ширине [size], затем снимает её — как уход
/// на другой экран. Ошибки и монтажа, и снятия — в [WidgetTester.takeException].
Future<void> _mountAndLeave(
  WidgetTester tester,
  Size size,
  AuthUser user,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(_app(user));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: 'монтаж');

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: 'уход с экрана');
}

void main() {
  setUpAll(_loadRealFonts);

  testWidgets('сценарий: широкий экран — ушли с регистратуры без ошибки', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(_reception));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Действительно широкая раскладка: две колонки, вкладок нет.
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('Регистратура'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('без права регистрации (только очередь) — тоже без ошибки', (
    tester,
  ) async {
    await _mountAndLeave(tester, const Size(1400, 900), _queueOnly);
  });

  testWidgets('зеркало: узкий экран — вкладки есть и работают, уход чистый', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(_reception));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(TabBar), findsOneWidget);
    await tester.tap(find.text('Очередь · 0'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('смена ширины на ходу: узкий → широкий → уход', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(_reception));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
