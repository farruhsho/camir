import 'dart:async';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/presentation/direction_dialogs.dart'
    show kServicePriceVariableHint;
import 'package:cadmir/features/referrals/presentation/directions_logic.dart';
import 'package:cadmir/features/referrals/presentation/directions_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Направления и услуги» без Firebase: раскладка прайса по направлениям,
/// стандартный набор (гепатология, а не гематология; каждая услуга — в своё
/// направление), «цена не задана» словами, пометка «стандартный список не
/// сохранён», права и модуль «Касса», запись через репозитории. На телефоне
/// 390 px — без переполнений.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _reception = AuthUser(
  id: 'u1',
  email: 'r@c.kg',
  fullName: 'Асанова Айгуль',
  permissions: <String>['services.read', 'services.manage', 'visits.read'],
);

const _cashier = AuthUser(
  id: 'u2',
  email: 'k@c.kg',
  fullName: 'Кассир',
  permissions: <String>['services.read', 'payments.read', 'payments.create'],
);

/// Справочник направлений в памяти: что загружено и что записано.
class _FakeKinds implements ReferralKindsRepository {
  _FakeKinds(this.state);

  ReferralKindsLoad state;
  final calls = <String>[];

  @override
  Future<ReferralKindsLoad> load() async => state;

  @override
  Future<void> seedStandard() async {
    calls.add('seed');
    if (!state.standardFallback) return;
    state = ReferralKindsLoad(
      kinds: [for (final k in state.kinds) k.copyWith(id: 'c1__${k.key}')],
      standardFallback: false,
    );
  }

  @override
  Future<ReferralKind> create({
    required String name,
    String? targetModule,
  }) async {
    calls.add('create:$name:$targetModule');
    final k = ReferralKind(
      id: 'c1__knew',
      key: 'knew',
      name: name,
      order: state.kinds.length,
      targetModule: targetModule,
    );
    state = ReferralKindsLoad(
      kinds: [...state.kinds, k],
      standardFallback: false,
    );
    return k;
  }

  @override
  Future<void> update(ReferralKind k) async =>
      calls.add('update:${k.key}:${k.name}:${k.targetModule}');

  @override
  Future<void> setActive(String id, bool active) async =>
      calls.add('active:$id:$active');

  @override
  Future<void> saveOrder(List<String> idsInOrder) async =>
      calls.add('order:${idsInOrder.join(',')}');

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Прайс в памяти.
class _FakeServices implements ServicesRepository {
  _FakeServices(this.items, {this.fail = false, this.failAddAt});

  List<ServiceItem> items;
  final bool fail;

  /// Номер вызова `add` (с нуля), на котором запись «падает».
  final int? failAddAt;
  var _adds = 0;
  final calls = <String>[];

  @override
  Future<List<ServiceItem>> list({bool activeOnly = false}) async {
    if (fail) throw Exception('Нет связи с сервером.');
    return activeOnly ? items.where((s) => s.active).toList() : items;
  }

  @override
  Future<void> add({
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
    List<String>? analysisTypeIds,
    bool priceFixed = true,
  }) async {
    if (_adds++ == failAddAt) throw Exception('Нет связи с сервером.');
    calls.add(
      'add:$name:$price:$category:$referral${kind == null ? '' : ':$kind'}'
      '${analysisTypeIds == null ? '' : ':types=${analysisTypeIds.join(',')}'}'
      '${priceFixed ? '' : ':price_fixed=false'}',
    );
  }

  @override
  Future<void> update(
    String id, {
    required String name,
    required num price,
    String? category,
    String? referral,
    String? kind,
    List<String>? analysisTypeIds,
    bool? priceFixed,
  }) async => calls.add(
    'update:$id:$name:$price:$category:$referral'
    '${kind == null ? '' : ':$kind'}'
    '${analysisTypeIds == null ? '' : ':types=${analysisTypeIds.join(',')}'}'
    '${priceFixed == null ? '' : ':price_fixed=$priceFixed'}',
  );

  @override
  Future<void> setActive(String id, bool active) async =>
      calls.add('active:$id:$active');

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _fibro = ServiceItem(
  id: 's1',
  name: 'Фиброскан печени (эластометрия)',
  price: 2500,
  category: 'Диагностика',
  referral: 'fibroscan',
);
const _noPrice = ServiceItem(
  id: 's2',
  name: 'Вакцина от гепатита B',
  price: null,
  referral: 'vaccination',
);
const _legacy = ServiceItem(id: 's3', name: 'ОАК', price: 350);
const _hidden = ServiceItem(
  id: 's4',
  name: 'Старая консультация',
  price: 500,
  active: false,
  referral: 'consultation',
);

Clinic _clinic(Set<String> modules) => Clinic(
  id: 'c1',
  name: 'Цадмир',
  type: 'hepatology',
  subtitle: 'Гепатология',
  modules: modules,
);

// «Цадмир» — без «Лабораторного процесса» (как в проде): с ним экран
// читает справочник анализов и показывает связь услуг с видами анализов —
// это проверяет test/lab3_orders_test.dart.
final _allModules = kAllModules.toSet()..remove(kModLabWorkflow);

ReferralKindsLoad _fallback() => ReferralKindsLoad(
  kinds: sortReferralKinds(kStandardReferralKinds),
  standardFallback: true,
);

ReferralKindsLoad _saved({bool hideTest = false}) => ReferralKindsLoad(
  kinds: [
    for (final k in sortReferralKinds(kStandardReferralKinds))
      k.copyWith(id: 'c1__${k.key}', active: !(hideTest && k.key == 'test')),
  ],
  standardFallback: false,
);

Widget _app({
  required _FakeKinds kinds,
  required _FakeServices services,
  AuthUser user = _reception,
  Set<String>? modules,
}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(user)),
    currentClinicProvider.overrideWith(
      (ref) => Stream<Clinic?>.value(_clinic(modules ?? _allModules)),
    ),
    referralKindsRepositoryProvider.overrideWithValue(kinds),
    servicesRepositoryProvider.overrideWithValue(services),
  ],
  child: const MaterialApp(home: DirectionsScreen()),
);

Future<void> _phone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Кнопка «⋮» карточки направления [name].
Finder _directionMenu(String name) => find.descendant(
  of: find.ancestor(of: find.text(name), matching: find.byType(Row)).first,
  matching: find.byTooltip('Действия с направлением'),
);

Finder _serviceMenu(String name) => find.descendant(
  of: find.ancestor(of: find.text(name), matching: find.byType(Row)).first,
  matching: find.byTooltip('Действия с услугой'),
);

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(ClinicScope.clear);

  group('раскладка прайса по направлениям', () {
    test('услуга — в своём направлении; без направления и с чужим ключом — '
        'отдельно; скрытые — в конце', () {
      const ghost = ServiceItem(
        id: 'g',
        name: 'Призрак',
        price: 10,
        referral: 'gone',
      );
      const zFibro = ServiceItem(
        id: 's9',
        name: 'Аа скрытый фиброскан',
        price: 1,
        active: false,
        referral: 'fibroscan',
      );
      final layout = layoutDirections(_saved().kinds, const [
        _fibro,
        _noPrice,
        _legacy,
        ghost,
        zFibro,
      ]);
      expect(layout.sections.map((s) => s.kind.key), [
        'fibroscan',
        'vaccination',
        'test',
        'consultation',
        'medication',
        'custom',
      ]);
      final fibro = layout.sections.first.services;
      expect(fibro.map((s) => s.id), ['s1', 's9']);
      expect(layout.sections[1].services.single.id, 's2');
      // Неизвестный ключ не пропадает с экрана — иначе услугу с ценой
      // нельзя было бы перенести.
      expect(layout.unassigned.map((s) => s.id), ['s3', 'g']);
    });

    test('перестановка вверх/вниз; за край — без изменений', () {
      expect(moveInOrder(['a', 'b', 'c'], 0, 1), ['b', 'a', 'c']);
      expect(moveInOrder(['a', 'b', 'c'], 2, -1), ['a', 'c', 'b']);
      expect(moveInOrder(['a', 'b', 'c'], 0, -1), ['a', 'b', 'c']);
      expect(moveInOrder(['a', 'b', 'c'], 2, 1), ['a', 'b', 'c']);
    });
  });

  group('стандартный набор услуг', () {
    test('гепатология, а не гематология; каждая услуга — в направлении', () {
      final names = kStandardServices.map((s) => s.name).toList();
      expect(names, contains('Консультация гепатолога'));
      expect(names.where((n) => n.contains('гематолог')), isEmpty);
      final byName = {for (final s in kStandardServices) s.name: s.referral};
      expect(byName['Консультация гепатолога'], 'consultation');
      expect(byName['Фиброскан печени (эластометрия)'], 'fibroscan');
      expect(byName['ОАК'], 'test');
      expect(byName['Биохимия крови'], 'test');
      expect(byName['ПЦР'], 'test');
      final keys = {for (final k in kStandardReferralKinds) k.key};
      for (final s in kStandardServices) {
        expect(keys, contains(s.referral), reason: s.name);
        expect(s.price, greaterThan(0), reason: s.name);
      }
    });

    final active = {for (final k in kStandardReferralKinds) k.key};

    test('пустой прайс — добавляется всё; без модуля «Фиброскан» — без '
        'фиброскана', () {
      final all = planStandardServices(
        existing: const [],
        activeDirections: active,
        moduleOn: (_) => true,
      );
      expect(all.toAdd.length, kStandardServices.length);
      final noFibro = planStandardServices(
        existing: const [],
        activeDirections: active,
        moduleOn: (m) => m != kModFibroscan,
      );
      expect(
        noFibro.toAdd.map((s) => s.name),
        isNot(contains('Фиброскан печени (эластометрия)')),
      );
      expect(noFibro.hiddenDirection, isEmpty);
    });

    test('заведённая прежней кнопкой без направления — получает направление; '
        'без цены — не переносится; с направлением — не трогается', () {
      const oakNoPrice = ServiceItem(id: 'x1', name: 'ОАК', price: null);
      const pcrMine = ServiceItem(
        id: 'x2',
        name: 'ПЦР',
        price: 1500,
        referral: 'custom',
      );
      final plan = planStandardServices(
        existing: const [_fibro, oakNoPrice, pcrMine, _legacy],
        activeDirections: active,
        moduleOn: (_) => true,
      );
      // _legacy — тот же «ОАК» с ценой: ему ставим направление, дубль не
      // заводим. Фиброскан уже в направлении, ПЦР — в своём «custom».
      expect(plan.toAssign.map((e) => (e.$1.id, e.$2.referral)), [
        ('s3', 'test'),
      ]);
      expect(plan.noPrice, isEmpty);
      expect(plan.toAdd.map((s) => s.name), [
        'Консультация гепатолога',
        'Биохимия крови',
      ]);

      final onlyNoPrice = planStandardServices(
        existing: const [oakNoPrice],
        activeDirections: active,
        moduleOn: (_) => true,
      );
      expect(onlyNoPrice.noPrice.single.id, 'x1');
      expect(onlyNoPrice.toAssign, isEmpty);
      expect(onlyNoPrice.toAdd.map((s) => s.name), isNot(contains('ОАК')));
    });

    test('скрытое направление — услуги не добавляются, и это сказано', () {
      final plan = planStandardServices(
        existing: const [],
        activeDirections: active.difference({'test'}),
        moduleOn: (_) => true,
      );
      expect(plan.hiddenDirection.map((s) => s.name), [
        'ОАК',
        'Биохимия крови',
        'ПЦР',
      ]);
      expect(plan.toAdd.map((s) => s.referral), isNot(contains('test')));
    });
  });

  group('маршрут и меню', () {
    test("'/directions' — ядро (как МКБ) и право services.manage", () {
      expect(kRouteModule['/directions'], kModPatients);
      final item = kAppDestinations.singleWhere(
        (d) => d.route == '/directions',
      );
      expect(item.label, 'Направления и услуги');
      expect(item.permissions, ['services.manage']);
      expect(shellRouteAllowed('/directions', _reception, _allModules), isTrue);
      expect(shellRouteAllowed('/directions', _cashier, _allModules), isFalse);
      // Без «Кассы» экран открывается: направления ведут и без неё.
      expect(
        shellRouteAllowed(
          '/directions',
          _reception,
          _allModules.difference({kModPayments}),
        ),
        isTrue,
      );
    });
  });

  group('экран', () {
    testWidgets('стандартный список не сохранён — сказано, кнопка сохраняет; '
        'прайс по направлениям, без цены — словами; 390 px', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(_fallback());
      final services = _FakeServices([_fibro, _noPrice, _legacy, _hidden]);
      await tester.pumpWidget(_app(kinds: kinds, services: services));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        find.text('Стандартный список — ещё не сохранён для клиники'),
        findsOneWidget,
      );
      // Направления — в порядке справочника; «Анализов» больше нет.
      for (final n in [
        'Фиброскан',
        'Вакцинация',
        'Тест',
        'Консультация',
        'Лекарство',
        'Свои услуги',
      ]) {
        expect(find.text(n), findsOneWidget, reason: n);
      }
      expect(find.text('Анализы'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Фиброскан')).dy,
        lessThan(tester.getTopLeft(find.text('Вакцинация')).dy),
      );

      // Услуга с ценой — цена; без цены — «цена не задана», а не 0 сом.
      expect(find.text(_fibro.name), findsOneWidget);
      expect(find.text(formatMoney('2500')), findsOneWidget);
      expect(find.text(kNoPriceLabel), findsOneWidget);
      expect(find.text(formatMoney('0')), findsNothing);
      // «Фиброскан» ведёт в раздел — сказано на карточке.
      expect(find.text('ведёт в «Фиброскан»'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Без направления'), 300);
      expect(find.text('ОАК'), findsOneWidget);
      expect(find.textContaining('скрыта'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.text('Сохранить стандартный список'),
        -300,
      );
      await tester.tap(find.text('Сохранить стандартный список'));
      await tester.pumpAndSettle();
      expect(kinds.calls, ['seed']);
      // После сохранения — список клиники, пометки нет.
      expect(
        find.text('Стандартный список — ещё не сохранён для клиники'),
        findsNothing,
      );
    });

    testWidgets('нет права services.manage — «нет доступа», ни кнопок, ни '
        'запросов', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices([_fibro]);
      await tester.pumpWidget(
        _app(kinds: kinds, services: services, user: _cashier),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Нет доступа'), findsOneWidget);
      expect(find.text('Направление'), findsNothing);
      expect(find.text(_fibro.name), findsNothing);
    });

    testWidgets('без «Кассы» — услуги не правятся, сказано почему; '
        'направления правятся', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices([_fibro]);
      await tester.pumpWidget(
        _app(
          kinds: kinds,
          services: services,
          modules: _allModules.difference({kModPayments}),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Модуль «Касса» у клиники выключен'), findsOneWidget);
      expect(find.text('Добавить услугу'), findsNothing);
      expect(find.byTooltip('Добавить стандартные услуги'), findsNothing);
      // В меню услуги — только «Нормы расхода» (модуль включён); правки
      // цены и видимости нет.
      await tester.tap(find.byTooltip('Действия с услугой'));
      await tester.pumpAndSettle();
      expect(find.text('Нормы расхода'), findsOneWidget);
      expect(find.text('Изменить'), findsNothing);
      expect(find.text('Скрыть услугу'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      // Цена видна, а направления по-прежнему переставляются.
      expect(find.text(formatMoney('2500')), findsOneWidget);
      await tester.tap(find.byTooltip('Ниже').first);
      await tester.pumpAndSettle();
      expect(kinds.calls, [
        'order:c1__vaccination,c1__fibroscan,c1__test,c1__consultation,'
            'c1__medication,c1__custom',
      ]);
    });

    testWidgets('прайс не загрузился — «не загрузились», а не «услуг нет»', (
      tester,
    ) async {
      await _phone(tester);
      await tester.pumpWidget(
        _app(
          kinds: _FakeKinds(_saved()),
          services: _FakeServices(const [], fail: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Услуги не загрузились'), findsOneWidget);
      expect(find.text('Услуг пока нет'), findsNothing);
      expect(find.text('услуги не загрузились'), findsWidgets);
      expect(find.text('Добавить услугу'), findsNothing);
    });

    testWidgets('«Добавить услугу» — направление задано, цена > 0 '
        'обязательна; при несохранённом списке сначала сохраняет его', (
      tester,
    ) async {
      await _phone(tester);
      final kinds = _FakeKinds(_fallback());
      final services = _FakeServices([_fibro]);
      await tester.pumpWidget(_app(kinds: kinds, services: services));
      await tester.pumpAndSettle();

      // Вторая карточка — «Вакцинация».
      await tester.ensureVisible(find.text('Добавить услугу').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить услугу').at(1));
      await tester.pumpAndSettle();
      expect(find.text('Новая услуга'), findsOneWidget);
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text('Вакцинация')),
        findsOneWidget,
      );

      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextFormField),
      );
      await tester.enterText(fields.at(0), 'Вакцина от гепатита B');
      await tester.enterText(fields.at(1), '0');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Введите цену больше нуля'), findsOneWidget);
      expect(services.calls, isEmpty);

      await tester.enterText(fields.at(1), '1200');
      await tester.enterText(fields.at(2), 'Прививки');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(kinds.calls, ['seed']);
      expect(services.calls, [
        'add:Вакцина от гепатита B:1200:Прививки:vaccination',
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('новое направление: дубль названия отклоняется; сохраняется '
        'через репозиторий', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      await tester.pumpWidget(
        _app(kinds: kinds, services: _FakeServices(const [])),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Направление'));
      await tester.pumpAndSettle();
      expect(find.text('Новое направление'), findsOneWidget);
      final name = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(name, 'тест');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Такое направление уже есть'), findsOneWidget);
      expect(kinds.calls, isEmpty);

      await tester.enterText(name, 'УЗИ печени');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(kinds.calls, ['create:УЗИ печени:null']);
      expect(find.text('УЗИ печени'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('переименовать направление и снять раздел; ключ тот же', (
      tester,
    ) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      await tester.pumpWidget(
        _app(kinds: kinds, services: _FakeServices(const [])),
      );
      await tester.pumpAndSettle();

      await tester.tap(_directionMenu('Фиброскан'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Переименовать / раздел'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextFormField)),
        'Фиброскан печени',
      );
      await tester.tap(
        find.descendant(
          of: dialog,
          matching: find.byType(DropdownButtonFormField<String?>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('— нет своего раздела —').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(kinds.calls, ['update:fibroscan:Фиброскан печени:null']);
    });

    testWidgets('правка услуги без цены: поле пустое, а не «0»; сохраняется '
        'с ценой', (tester) async {
      await _phone(tester);
      final services = _FakeServices([_noPrice]);
      await tester.pumpWidget(
        _app(kinds: _FakeKinds(_saved()), services: services),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(_noPrice.name));
      await tester.pumpAndSettle();
      expect(find.text('Услуга'), findsOneWidget);
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      final price = tester.widget<TextFormField>(fields.at(1));
      expect(price.controller!.text, isEmpty);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Введите цену больше нуля'), findsOneWidget);
      await tester.enterText(fields.at(1), '950,5');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(services.calls, [
        'update:s2:Вакцина от гепатита B:950.5:null:vaccination',
      ]);
    });

    testWidgets('скрыть направление — после подтверждения; скрытое помечено', (
      tester,
    ) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved(hideTest: true));
      await tester.pumpWidget(
        _app(kinds: kinds, services: _FakeServices(const [])),
      );
      await tester.pumpAndSettle();
      expect(find.text('скрыто из Регистратуры'), findsOneWidget);

      await tester.tap(_directionMenu('Вакцинация'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скрыть направление'));
      await tester.pumpAndSettle();
      expect(find.text('Скрыть направление «Вакцинация»?'), findsOneWidget);
      await tester.tap(find.text('Скрыть'));
      await tester.pumpAndSettle();
      expect(kinds.calls, ['active:c1__vaccination:false']);

      // Скрытое возвращается без вопросов.
      await tester.tap(_directionMenu('Тест'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Показать направление'));
      await tester.pumpAndSettle();
      expect(kinds.calls.last, 'active:c1__test:true');
    });

    testWidgets('услуга без направления переносится в направление', (
      tester,
    ) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices([_legacy]);
      await tester.pumpWidget(_app(kinds: kinds, services: services));
      await tester.pumpAndSettle();

      await tester.ensureVisible(_serviceMenu('ОАК'));
      await tester.pumpAndSettle();
      await tester.tap(_serviceMenu('ОАК'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Перенести в направление'));
      await tester.pumpAndSettle();
      expect(find.text('Перенести в направление'), findsOneWidget);

      // Без выбора направления не сохраняется.
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Выберите направление'), findsOneWidget);
      expect(services.calls, isEmpty);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButtonFormField<String?>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Тест').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(services.calls, ['update:s3:ОАК:350:null:test']);
      // Список направлений уже сохранён — повторно не сохраняется.
      expect(kinds.calls, isEmpty);
    });

    testWidgets('«Добавить стандартные услуги»: новые — в направления, '
        'старая того же названия — получает направление', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices([_fibro, _legacy]);
      await tester.pumpWidget(_app(kinds: kinds, services: services));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Добавить стандартные услуги'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      expect(services.calls, [
        'add:Консультация гепатолога:800:Консультации:consultation',
        'add:Биохимия крови:900:Лаборатория:test',
        'add:ПЦР:1200:Лаборатория:test',
        'update:s3:ОАК:350:null:test',
      ]);
      expect(
        find.text('Добавлено услуг: 3; отнесено к направлениям: 1'),
        findsOneWidget,
      );
      // Список направлений клиники уже сохранён — не дополняется молча.
      expect(kinds.calls, isEmpty);
    });

    testWidgets('сбой на середине — сказано, сколько успело, а не «все уже '
        'есть»', (tester) async {
      await _phone(tester);
      final services = _FakeServices([_fibro, _legacy], failAddAt: 1);
      await tester.pumpWidget(
        _app(kinds: _FakeKinds(_saved()), services: services),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Добавить стандартные услуги'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      expect(services.calls, [
        'add:Консультация гепатолога:800:Консультации:consultation',
      ]);
      expect(find.textContaining('Нет связи'), findsOneWidget);
      // Второй снэк — после первого.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Заполнение прервано: добавлено услуг 1 из 3, отнесено к '
          'направлениям 0 из 1',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Все стандартные услуги уже есть в прайсе'),
        findsNothing,
      );
    });
  });

  // Сводная проверка после трёх групп: то, в чём экран расходился с
  // Регистратурой и правилами.
  group('сверка с Регистратурой и правилами', () {
    testWidgets('«Без направления» — текст совпадает с Регистратурой; '
        'чужой ключ — «не предлагается»', (tester) async {
      await _phone(tester);
      const unknownKey = ServiceItem(
        id: 's9',
        name: 'Прививка по старому ключу',
        price: 700,
        referral: 'k-old',
      );
      await tester.pumpWidget(
        _app(
          kinds: _FakeKinds(_saved()),
          services: _FakeServices([_legacy, unknownKey]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text(kUnassignedServicesNote), 300);
      // Раньше экран обещал, что Регистратура такие услуги не предложит, а
      // она показывала их группой «Без направления» при любом направлении.
      expect(kUnassignedServicesNote, contains('при любом направлении'));
      expect(find.textContaining(kUnknownDirectionServiceNote), findsOneWidget);
      expect(find.textContaining('k-old'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('скрытое направление: сказано, что его услуги в Регистратуре '
        'не предлагаются', (tester) async {
      await _phone(tester);
      await tester.pumpWidget(
        _app(
          kinds: _FakeKinds(_saved(hideTest: true)),
          services: _FakeServices(const []),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text(kHiddenDirectionServicesNote),
        300,
      );
      expect(find.text(kHiddenDirectionServicesNote), findsOneWidget);
      // У видимых направлений этой пометки нет.
      expect(find.text(kTargetOffDirectionServicesNote), findsNothing);
    });

    testWidgets('стандартный список из кэша без связи — «Сохранить» '
        'выключено, сказано почему', (tester) async {
      await _phone(tester);
      final kinds = _FakeKinds(
        ReferralKindsLoad(
          kinds: sortReferralKinds(kStandardReferralKinds),
          standardFallback: true,
          fromCache: true,
        ),
      );
      await tester.pumpWidget(
        _app(kinds: kinds, services: _FakeServices(const [])),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Сохранить стандартный список'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(button.onPressed, isNull);
      expect(kinds.calls, isEmpty);
    });

    testWidgets('«Направление», пока список грузится, — не молчит', (
      tester,
    ) async {
      await _phone(tester);
      await tester.pumpWidget(
        _app(kinds: _PendingKinds(), services: _FakeServices(const [])),
      );
      await tester.pump();
      await tester.tap(find.text('Направление'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.text('Список направлений ещё загружается — подождите секунду'),
        findsOneWidget,
      );
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('цена и название сверх пределов правил — отказ в форме, а '
        'не «недостаточно прав» от сервера', (tester) async {
      await _phone(tester);
      final services = _FakeServices(const []);
      await tester.pumpWidget(
        _app(kinds: _FakeKinds(_saved()), services: services),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить услугу').first);
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(fields.at(0), 'Я' * (kServiceNameMax + 1));
      await tester.enterText(fields.at(1), '1000000000');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Не длиннее $kServiceNameMax символов'), findsOneWidget);
      expect(find.textContaining('Цена должна быть меньше'), findsOneWidget);
      expect(services.calls, isEmpty);

      // Зеркало: ровно на пределе — сохраняется.
      await tester.enterText(fields.at(0), 'Я' * kServiceNameMax);
      await tester.enterText(fields.at(1), '999999999');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(services.calls, hasLength(1));
      expect(services.calls.single, contains(':999999999:'));
    });

    testWidgets('«Фиксированная цена»: выключатель уходит в запись услуги; '
        'правка без него поле не трогает; свободная цена видна в строке', (
      tester,
    ) async {
      await _phone(tester);
      const variable = ServiceItem(
        id: 's9',
        name: 'Фиброскан с CAP',
        price: 1800,
        referral: 'fibroscan',
        priceFixed: false,
      );
      final services = _FakeServices([_fibro, variable]);
      await tester.pumpWidget(
        _app(kinds: _FakeKinds(_saved()), services: services),
      );
      await tester.pumpAndSettle();
      // Свободная цена — словами рядом с ценой; у фиксированной пометки нет.
      expect(
        find.byKey(const Key('service-price-variable-s9')),
        findsOneWidget,
      );
      expect(find.text(kServicePriceAtRegistration), findsOneWidget);
      expect(find.byKey(const Key('service-price-variable-s1')), findsNothing);

      // Правка цены без выключателя — поле price_fixed не пишется.
      await tester.tap(find.text(_fibro.name));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(fields.at(1), '2600');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(services.calls.last, isNot(contains('price_fixed')));

      // Выключили — уходит price_fixed=false, цена прайса остаётся.
      await tester.tap(find.text(_fibro.name));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('service-price-fixed')));
      await tester.pumpAndSettle();
      expect(find.text(kServicePriceVariableHint), findsOneWidget);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(
        services.calls.last,
        'update:s1:${_fibro.name}:2500:Диагностика:fibroscan'
        ':price_fixed=false',
      );

      // Новая услуга с выключенной — add с price_fixed=false.
      await tester.tap(find.text('Добавить услугу').first);
      await tester.pumpAndSettle();
      final add = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(add.at(0), 'Фиброскан детский');
      await tester.enterText(add.at(1), '1000');
      await tester.tap(find.byKey(const Key('service-price-fixed')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(services.calls.last, endsWith(':price_fixed=false'));
      expect(services.calls.last, startsWith('add:Фиброскан детский:1000:'));
      expect(tester.takeException(), isNull);
    });
  });
}

/// Справочник, который ещё грузится (ответ не приходит).
class _PendingKinds extends _FakeKinds {
  _PendingKinds() : super(_fallback());

  @override
  Future<ReferralKindsLoad> load() => Completer<ReferralKindsLoad>().future;
}
