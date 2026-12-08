import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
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

/// Экран «Настройки клиники» без Firebase: кто его видит, что сказано про
/// запасные значения бланка, пределы формы до сервера, что уходит в запись.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeRepo implements ClinicSettingsRepository {
  ClinicSettings? saved;
  ClinicSettings? base;
  var calls = 0;

  @override
  Future<Map<String, Object?>> save(
    ClinicSettings draft, {
    required ClinicSettings? base,
  }) async {
    calls++;
    saved = draft;
    this.base = base;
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

const _cashier = AuthUser(
  id: 'u2',
  email: 'k@ibs.kg',
  fullName: 'Кассир',
  permissions: <String>['payments.create'],
  clinicId: 'ibs',
);

const Clinic _ibs = Clinic(
  id: 'ibs',
  name: 'Ибн Сина',
  type: 'laboratory',
  subtitle: 'Лаборатория',
  modules: <String>{},
  address: 'Ош, ул. Старая, 1',
);

Widget _app(
  _FakeRepo repo,
  AuthUser user, {
  ClinicSettings? saved,
  Stream<ClinicSettings?>? stream,
}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(_ibs)),
    clinicSettingsProvider.overrideWith(
      (ref) => stream ?? Stream<ClinicSettings?>.value(saved),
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

Finder _field(String label) => find.widgetWithText(TextFormField, label);

void main() {
  setUp(() {
    ClinicScope.current = 'ibs';
    ClinicScope.homeClinic = 'ibs';
  });
  tearDown(ClinicScope.clear);

  test('доступ: супер-админ клиники и владелец платформы — те же, кого '
      'пускают правила', () {
    expect(clinicSettingsAllowed(_super), isTrue);
    expect(
      clinicSettingsAllowed(
        const AuthUser(
          id: 'o',
          email: 'o@c.kg',
          fullName: 'Владелец',
          isPlatformAdmin: true,
        ),
      ),
      isTrue,
    );
    expect(clinicSettingsAllowed(_cashier), isFalse);
    expect(clinicSettingsAllowed(null), isFalse);
    // Пункт меню — по тем же правам; маршрут структурный (модулями не
    // гасится: реквизиты нужны клинике с любым набором).
    final menu = kAppDestinations.firstWhere(
      (d) => d.route == '/clinic-settings',
    );
    expect(menu.allowedFor(_super), isTrue);
    expect(menu.allowedFor(_cashier), isFalse);
    expect(kStructuralRoutes, contains('/clinic-settings'));
  });

  test('настройки — в списке сброса при смене клиники', () {
    expect(kClinicScopedProviders, contains(clinicSettingsProvider));
    final src = File('lib/app/router.dart').readAsStringSync();
    expect(src, contains("path: '/clinic-settings'"));
  });

  testWidgets('кассиру — словами, без формы', (tester) async {
    await tester.pumpWidget(_app(_FakeRepo(), _cashier));
    await tester.pumpAndSettle();
    // Фаза 5д: ведут супер-админ, держатель settings.manage и владелец.
    expect(find.textContaining('ведут супер-админ клиники'), findsOneWidget);
    expect(
      find.textContaining('с правом на настройки клиники'),
      findsOneWidget,
    );
    expect(find.byType(TextFormField), findsNothing);
  });

  testWidgets('без настроек: сказано, что печатается из реестра; запасной '
      'адрес назван', (tester) async {
    await _tall(tester);
    await tester.pumpWidget(_app(_FakeRepo(), _super));
    await tester.pumpAndSettle();
    expect(find.textContaining('Настройки ещё не сохранялись'), findsOneWidget);
    expect(
      find.text(
        'Пусто — на бланке будет «Ош, ул. Старая, 1» из реестра клиник',
      ),
      findsOneWidget,
    );
    expect(find.text(kFourEyesLabel), findsOneWidget);
    // Модуля «Лабораторный процесс» у клиники нет — сказано, что настройка
    // на работу не влияет (фаза 3: действует только с ним).
    expect(
      find.textContaining('Действует только с модулем «Лабораторный процесс»'),
      findsOneWidget,
    );
    // Не задано — не пишется, пока не тронуто (решение 2 — только для
    // «Ибн Сина»: первое сохранение реквизитов «Цадмир» его не ставит).
    expect(
      find.textContaining('Не задано — запишется, только'),
      findsOneWidget,
    );
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
  });

  testWidgets('длинный адрес и ИНН с буквами — отказ формы, сервер не '
      'спрашивается', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo, _super));
    await tester.pumpAndSettle();
    // maxLength обрезает ввод, поэтому длинный адрес — через контроллер.
    final address = tester.widget<TextFormField>(_field('Адрес'));
    address.controller!.text = 'Я' * (kClinicSettingsTextMax['address']! + 1);
    await tester.enterText(_field('Короткий код клиники'), 'X');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.calls, 0);
    expect(find.text('Не длиннее 300 символов'), findsOneWidget);
    expect(find.textContaining('От 2 до 6'), findsOneWidget);
  });

  testWidgets('сохранение: реквизиты, телефоны, код заглавными; «четыре '
      'глаза» не тронуты — не пишутся', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo, _super));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Юридическое лицо'), 'ОсОО «Ибн Сина»');
    await tester.enterText(_field('ИНН'), '0123456789');
    await tester.enterText(_field('Телефон 1'), '+996 700 111 222');
    await tester.tap(find.text('Ещё телефон'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Телефон 2'), '+996 555 333 444');
    await tester.enterText(_field('Короткий код клиники'), 'ibs');
    await tester.enterText(_field('Строка внизу чека'), 'Спасибо!');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.calls, 1);
    final s = repo.saved!;
    expect(s.clinicId, 'ibs');
    expect(s.legalName, 'ОсОО «Ибн Сина»');
    expect(s.inn, '0123456789');
    expect(s.phones, <String>['+996 700 111 222', '+996 555 333 444']);
    expect(s.shortCode, 'IBS');
    expect(s.fourEyes, isNull);
    expect(repo.base, isNull);
    expect(s.receiptFooter, 'Спасибо!');
    // Пустое не пишется пустой строкой.
    expect(s.address, isNull);
    expect(s.logoPng, isNull);
  });

  testWidgets('телефонов не больше пяти', (tester) async {
    await _tall(tester);
    await tester.pumpWidget(_app(_FakeRepo(), _super));
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.text('Ещё телефон'));
      await tester.pumpAndSettle();
    }
    expect(_field('Телефон 5'), findsOneWidget);
    expect(find.text('Ещё телефон'), findsNothing);
    expect(
      find.text('Телефонов — не больше $kClinicPhonesMax.'),
      findsOneWidget,
    );
  });

  testWidgets('«четыре глаза» переключили — пишется явно', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    await tester.pumpWidget(_app(repo, _super));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.saved!.fourEyes, isTrue);
  });

  testWidgets('в подписке ещё настройки прежней клиники — не форма, а '
      '«загружаются»: пустая форма поверх настоящих стёрла бы реквизиты', (
    tester,
  ) async {
    await _tall(tester);
    await tester.pumpWidget(
      _app(
        _FakeRepo(),
        _super,
        saved: const ClinicSettings(clinicId: 'default', legalName: 'Цадмир'),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Цадмир'), findsNothing);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Сохранить'), findsNothing);
    expect(find.text(kClinicSettingsLoadingText), findsOneWidget);
    expect(find.textContaining('Настройки ещё не сохранялись'), findsNothing);
  });

  testWidgets('настройки пришли, пока форма была открыта на пустых: форма '
      'без правок показывает их, запись сверяется с ними', (tester) async {
    await _tall(tester);
    final repo = _FakeRepo();
    final ctl = StreamController<ClinicSettings?>();
    addTearDown(ctl.close);
    await tester.pumpWidget(_app(repo, _super, stream: ctl.stream));
    ctl.add(null);
    await tester.pumpAndSettle();
    expect(find.textContaining('Настройки ещё не сохранялись'), findsOneWidget);
    const real = ClinicSettings(
      clinicId: 'ibs',
      legalName: 'ОсОО «Ибн Сина»',
      inn: '0123456789',
    );
    ctl.add(real);
    await tester.pumpAndSettle();
    expect(find.text('ОсОО «Ибн Сина»'), findsOneWidget);
    expect(find.text('0123456789'), findsOneWidget);
    await tester.enterText(_field('Адрес'), 'Ош, ул. Новая, 2');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(repo.base, real);
    final changes = clinicSettingsChanges(repo.base, repo.saved!);
    expect(changes, <String, Object?>{'address': 'Ош, ул. Новая, 2'});
  });

  testWidgets('с правками форма не перезаписывается пришедшими настройками', (
    tester,
  ) async {
    await _tall(tester);
    final repo = _FakeRepo();
    final ctl = StreamController<ClinicSettings?>();
    addTearDown(ctl.close);
    await tester.pumpWidget(_app(repo, _super, stream: ctl.stream));
    ctl.add(null);
    await tester.pumpAndSettle();
    await tester.enterText(_field('Юридическое лицо'), 'Моя правка');
    ctl.add(const ClinicSettings(clinicId: 'ibs', legalName: 'Чужая'));
    await tester.pumpAndSettle();
    expect(find.text('Моя правка'), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    // База — та, с которой начата правка: репозиторий сверит её с
    // сервером и откажет словами.
    expect(repo.base, isNull);
  });
}
