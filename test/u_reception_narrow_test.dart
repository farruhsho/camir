import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/cabinets/data/cabinets_repository.dart';
import 'package:cadmir/features/cabinets/domain/cabinet.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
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

// U6: кнопка регистрации при закрытой кассе на телефоне 375 px.
//
// Раньше подпись кнопки менялась на «Касса закрыта — откройте смену в
// Кассе.», а GradientButton клал текст в Row без Flexible: на 375 px
// (375 − 2×16 отступа − 2×20 карточки = 303 px под кнопку) подпись с
// значком не помещалась, RenderFlex переполнялся, и конец белой подписи
// уходил за край кнопки.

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

Widget _app(CashAvailability cash) => ProviderScope(
  overrides: <Override>[
    authControllerProvider.overrideWith(() => _FakeAuth(_reception)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    cashAvailabilityProvider.overrideWithValue(cash),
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
  // Тема приложения и НАСТОЯЩИЕ шрифты (Golos Text, Manrope): тестовый
  // шрифт по умолчанию рисует каждую букву квадратом в кегль и переполняет
  // всё подряд, а проверять надо ширину, которую увидит регистратор.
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

void main() {
  setUpAll(_loadRealFonts);

  testWidgets('375 px, касса закрыта: короткая подпись, без переполнения', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(const CashAvailability(status: CashStatus.closed)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final button = find.byType(GradientButton);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final b = tester.widget<GradientButton>(button);
    expect(b.label, kReceptionButtonCashClosed);
    expect(b.onPressed, isNull, reason: 'при закрытой кассе — неактивна');
    // Объяснение и переход — в плашке над кнопкой, не в подписи.
    expect(find.text(kReceptionRegistrationClosed), findsOneWidget);
  });

  testWidgets('GradientButton: длинная подпись обрезается внутри кнопки', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 303,
              child: GradientButton(
                label: 'Касса закрыта — откройте смену в Кассе. Очень длинно',
                icon: Icons.lock_outline,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final text = tester.widget<Text>(
      find.descendant(
        of: find.byType(GradientButton),
        matching: find.byType(Text),
      ),
    );
    expect(text.overflow, TextOverflow.ellipsis);
    expect(text.maxLines, 1);
  });
}
