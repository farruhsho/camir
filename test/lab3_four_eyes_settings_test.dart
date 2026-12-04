import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinic_settings/data/clinic_settings_repository.dart';
import 'package:cadmir/features/clinic_settings/domain/clinic_settings.dart';
import 'package:cadmir/features/clinic_settings/presentation/clinic_settings_screen.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Двойная проверка результатов» в «Настройках клиники» (фаза 3, P3):
/// у клиники с «Лабораторным процессом» без сохранённого значения —
/// ВКЛЮЧЕНО (так решают правила: `four_eyes ?? true`), записывается
/// значение только после переключения. У клиники без модуля — как в
/// фазе 1.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeRepo implements ClinicSettingsRepository {
  ClinicSettings? saved;
  var calls = 0;

  @override
  Future<Map<String, Object?>> save(
    ClinicSettings draft, {
    required ClinicSettings? base,
  }) async {
    calls++;
    saved = draft;
    return clinicSettingsChanges(base, draft);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _super = AuthUser(
  id: 'u1',
  email: 's@ibs.kg',
  fullName: 'Супер',
  isSuperuser: true,
  clinicId: 'ibs',
);

Clinic _clinic({required bool lab}) => Clinic(
  id: 'ibs',
  name: 'Ибн Сина',
  type: 'laboratory',
  subtitle: 'Лаборатория',
  modules: <String>{kModAnalyses, if (lab) kModLabWorkflow},
);

Widget _app(_FakeRepo repo, {required bool lab, ClinicSettings? saved}) =>
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_super)),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(_clinic(lab: lab)),
        ),
        clinicSettingsProvider.overrideWith(
          (ref) => Stream<ClinicSettings?>.value(saved),
        ),
        clinicSettingsRepositoryProvider.overrideWithValue(repo),
      ],
      child: const MaterialApp(home: ClinicSettingsScreen()),
    );

Future<void> _tall(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

bool _switchValue(WidgetTester tester) => tester
    .widget<SwitchListTile>(find.byKey(const ValueKey('four_eyes_switch')))
    .value;

void main() {
  setUp(() {
    ClinicScope.current = 'ibs';
    ClinicScope.homeClinic = 'ibs';
  });
  tearDown(ClinicScope.clear);

  test('что показывает переключатель: явное — как есть, иначе по модулю', () {
    expect(fourEyesShown(labWorkflow: true, explicitValue: null), isTrue);
    expect(fourEyesShown(labWorkflow: false, explicitValue: null), isFalse);
    expect(fourEyesShown(labWorkflow: true, explicitValue: false), isFalse);
    expect(fourEyesShown(labWorkflow: false, explicitValue: true), isTrue);
  });

  testWidgets('лаборатория, не задано: показано ВКЛЮЧЁННЫМ и сказано, что '
      'по умолчанию; сохранение реквизитов значение не пишет', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo, lab: true));
    await tester.pumpAndSettle();
    expect(_switchValue(tester), isTrue);
    expect(find.textContaining(kFourEyesDefaultOnNote), findsOneWidget);
    expect(find.textContaining(kFourEyesNoteLab), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Юридическое лицо'),
      'ОсОО «Ибн Сина»',
    );
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.calls, 1);
    expect(repo.saved!.fourEyes, isNull);
  });

  testWidgets('лаборатория: выключили — пишется явное false', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo, lab: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('four_eyes_switch')));
    await tester.pumpAndSettle();
    expect(_switchValue(tester), isFalse);
    expect(find.textContaining(kFourEyesDefaultOnNote), findsNothing);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.saved!.fourEyes, isFalse);
  });

  testWidgets('лаборатория, сохранено false — показано выключенным', (
    tester,
  ) async {
    await _tall(tester);
    await tester.pumpWidget(
      _app(
        _FakeRepo(),
        lab: true,
        saved: const ClinicSettings(clinicId: 'ibs', fourEyes: false),
      ),
    );
    await tester.pumpAndSettle();
    expect(_switchValue(tester), isFalse);
    expect(find.textContaining(kFourEyesDefaultOnNote), findsNothing);
  });

  testWidgets('клиника без модуля, не задано — выключено, «на работу не '
      'влияет» (как в фазе 1)', (tester) async {
    await _tall(tester);
    await tester.pumpWidget(_app(_FakeRepo(), lab: false));
    await tester.pumpAndSettle();
    expect(_switchValue(tester), isFalse);
    expect(find.textContaining(kFourEyesNote), findsOneWidget);
    expect(find.textContaining(kFourEyesDefaultOnNote), findsNothing);
  });
}
