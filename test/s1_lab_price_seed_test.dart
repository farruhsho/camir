import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/lab_price_list.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/presentation/directions_screen.dart';
import 'package:cadmir/features/referrals/presentation/lab_price_seed_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// «Заполнить из прайса лаборатории» (docs/ibn_sina/PLAN.md §4.7, решение
/// владельца 3): все 37 позиций прайса «Зелёный Мир» построчно, без дублей,
/// только по нажатию администратора, в направление «Лабораторные анализы»
/// ЭТОЙ клиники и с видом «Анализ».

/// Строки прайса из PLAN.md §4.7: код → (напечатано, цена).
Map<String, (String, num)> _planTable() {
  final out = <String, (String, num)>{};
  final row = RegExp(r'^\| ([КБ]\d+) \| (.+?) \| (\d+) \|');
  for (final line in File('docs/ibn_sina/PLAN.md').readAsLinesSync()) {
    final m = row.firstMatch(line);
    if (m != null) out[m.group(1)!] = (m.group(2)!, num.parse(m.group(3)!));
  }
  return out;
}

ServiceItem _svc(String id, String name, {bool active = true}) =>
    ServiceItem(id: id, name: name, price: 100, active: active);

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _super = AuthUser(
  id: 'u1',
  email: 's@ibs.kg',
  fullName: 'Супер Ибн Сина',
  isSuperuser: true,
  clinicId: 'ibs',
);

const _reception = AuthUser(
  id: 'u2',
  email: 'r@ibs.kg',
  fullName: 'Ресепшен',
  permissions: <String>['services.read', 'services.manage'],
  clinicId: 'ibs',
);

class _FakeKinds implements ReferralKindsRepository {
  _FakeKinds(this.state);

  ReferralKindsLoad state;
  final calls = <String>[];

  @override
  Future<ReferralKindsLoad> load() async => state;

  @override
  Future<ReferralKind> create({
    required String name,
    String? targetModule,
  }) async {
    calls.add('create:$name');
    final k = ReferralKind(id: 'ibs__klab', key: 'klab', name: name, order: 9);
    state = ReferralKindsLoad(
      kinds: [...state.kinds, k],
      standardFallback: false,
    );
    return k;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeServices implements ServicesRepository {
  _FakeServices(this.items);

  List<ServiceItem> items;
  final added = <NewService>[];
  String? summary;

  @override
  Future<List<ServiceItem>> list({bool activeOnly = false}) async => items;

  @override
  Future<int> addAll(
    List<NewService> services, {
    required String summary,
  }) async {
    added.addAll(services);
    this.summary = summary;
    return services.length;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

ReferralKindsLoad _saved() => ReferralKindsLoad(
  kinds: [
    for (final k in sortReferralKinds(kStandardReferralKinds))
      k.copyWith(id: 'ibs__${k.key}'),
  ],
  standardFallback: false,
);

Widget _app(_FakeKinds kinds, _FakeServices services, AuthUser user) =>
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(user)),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(
            Clinic(
              id: 'ibs',
              name: 'Ибн Сина',
              type: 'laboratory',
              subtitle: 'Лаборатория',
              modules: kAllModules.toSet(),
            ),
          ),
        ),
        referralKindsRepositoryProvider.overrideWithValue(kinds),
        servicesRepositoryProvider.overrideWithValue(services),
      ],
      child: const MaterialApp(home: DirectionsScreen()),
    );

void main() {
  group('прайс «Зелёный Мир» в коде = фото 4 (PLAN.md §4.7)', () {
    final plan = _planTable();

    test('все 37 позиций, построчно: код, напечатанное название, цена', () {
      expect(plan, hasLength(37), reason: 'разбор таблицы PLAN.md');
      expect(kLabPriceList, hasLength(37));
      for (final item in kLabPriceList) {
        final row = plan[item.code];
        expect(row, isNotNull, reason: item.code);
        expect(item.printed, row!.$1, reason: item.code);
        expect(item.price, row.$2, reason: item.code);
      }
      expect(kLabPriceList.map((i) => i.code).toSet(), plan.keys.toSet());
    });

    test('читаемые названия исправлены и не повторяются', () {
      final names = {for (final i in kLabPriceList) labServiceKey(i.name)};
      expect(names, hasLength(37), reason: 'два одинаковых названия — дубль');
      String nameOf(String code) =>
          kLabPriceList.firstWhere((i) => i.code == code).name;
      expect(nameOf('Б21'), 'Д-димер');
      expect(nameOf('Б22'), 'Прокальцитонин');
      expect(nameOf('К8'), 'Железо');
      expect(nameOf('К7'), 'Желчные пигменты');
      for (final i in kLabPriceList) {
        expect(i.name.length, lessThanOrEqualTo(kServiceNameMax));
        expect(i.price, greaterThan(0));
      }
    });

    test('раздел каталога у каждой позиции, разделы — по плану', () {
      expect(kLabPriceGroups, <String>[
        'Гематология',
        'Общеклинические',
        'Биохимия',
        'Коагуляция',
        'Иммунохимия',
        'Гормоны',
        'Серология',
      ]);
      for (final g in kLabPriceGroups) {
        expect(kLabPriceList.any((i) => i.group == g), isTrue, reason: g);
      }
      expect(
        kLabPriceList.every((i) => kLabPriceGroups.contains(i.group)),
        isTrue,
      );
    });

    test('норм в прайсе нет нигде', () {
      final src = File(
        'lib/features/referrals/domain/lab_price_list.dart',
      ).readAsStringSync();
      for (final w in <String>['ref_', 'норма:', 'reference']) {
        expect(src.contains(w), isFalse, reason: w);
      }
    });
  });

  group('без дублей', () {
    test('уже заведённая услуга (по исправленному или напечатанному '
        'названию, в том числе скрытая) — «уже есть»', () {
      final rows = labPriceRows(<ServiceItem>[
        _svc('a', 'общий анализ крови  (развёрнутый)'),
        _svc('b', 'ОАМ'), // напечатанное название К3
        _svc('c', 'АЛТ', active: false),
      ]);
      bool there(String code) =>
          rows.firstWhere((r) => r.item.code == code).alreadyThere;
      expect(there('К1'), isTrue);
      expect(there('К3'), isTrue);
      expect(there('Б6'), isTrue);
      expect(there('Б7'), isFalse);
      expect(rows.where((r) => r.alreadyThere), hasLength(3));
    });

    test('перед записью — ещё раз: появившееся тем временем не пишется', () {
      final chosen = <LabPriceChoice>[
        for (final i in kLabPriceList.take(3)) LabPriceChoice(i, i.price),
        LabPriceChoice(kLabPriceList.first, 999), // повтор той же позиции
      ];
      final toAdd = labPriceToAdd(chosen, <ServiceItem>[
        _svc('x', kLabPriceList[1].name),
      ]);
      expect(toAdd.map((c) => c.item.code), <String>[
        kLabPriceList[0].code,
        kLabPriceList[2].code,
      ]);
    });

    test('цена: те же пределы, что у услуги', () {
      expect(labPriceError('300'), isNull);
      expect(labPriceError('12,5'), isNull);
      expect(labPriceError('0'), isNotNull);
      expect(labPriceError(''), isNotNull);
      expect(labPriceError('1000000000'), isNotNull);
    });
  });

  group('направление «Лабораторные анализы»', () {
    test('ищется среди СОХРАНЁННЫХ направлений клиники, и скрытое тоже', () {
      expect(findLabDirection(_saved()), isNull);
      final hidden = ReferralKind(
        id: 'ibs__klab',
        key: 'klab',
        name: 'лабораторные  анализы',
        order: 5,
        active: false,
      );
      final found = findLabDirection(
        ReferralKindsLoad(
          kinds: [..._saved().kinds, hidden],
          standardFallback: false,
        ),
      );
      expect(found?.key, 'klab');
      expect(labDirectionNote(found), contains('СКРЫТО'));
      expect(labDirectionNote(null), contains('Будет создано'));
      // Несохранённый стандартный пункт с тем же именем — не «найден».
      final unsaved = ReferralKind(
        id: 'klab',
        key: 'klab',
        name: kLabDirectionName,
        order: 0,
      );
      expect(
        findLabDirection(
          ReferralKindsLoad(kinds: [unsaved], standardFallback: true),
        ),
        isNull,
      );
    });

    test('журнал называет изменённую цену и цену прайса', () {
      final i = kLabPriceList.first;
      final s = labSeedAuditSummary(<LabPriceChoice>[LabPriceChoice(i, 350)]);
      expect(s, contains('Зелёный Мир'));
      expect(s, contains('«${i.name}»'));
      expect(s, contains('в прайсе'));
    });
  });

  group('экран «Направления и услуги»', () {
    setUp(() {
      ClinicScope.current = 'ibs';
      ClinicScope.homeClinic = 'ibs';
    });
    tearDown(ClinicScope.clear);

    Future<void> wide(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('кнопка — только администратору клиники', (tester) async {
      await wide(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices(<ServiceItem>[]);
      await tester.pumpWidget(_app(kinds, services, _reception));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Заполнить из прайса лаборатории'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(kinds, services, _super));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Заполнить из прайса лаборатории'), findsOneWidget);
    });

    testWidgets('ничего не пишется без «Добавить»; отмеченное — одним '
        'пакетом, в новое направление, с видом «Анализ»', (tester) async {
      await wide(tester);
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices(<ServiceItem>[_svc('s1', 'АЛТ')]);
      await tester.pumpWidget(_app(kinds, services, _super));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Заполнить из прайса лаборатории'));
      await tester.pumpAndSettle();
      expect(find.text(kLabPriceWarning), findsOneWidget);
      expect(
        find.textContaining('Уже в прайсе клиники: 1 из 37'),
        findsOneWidget,
      );
      // Ничего не отмечено заранее — «Добавить» выключено.
      final add = find.widgetWithText(FilledButton, 'Добавить');
      expect(tester.widget<FilledButton>(add).onPressed, isNull);
      // Отмена — ничего не записано.
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(services.added, isEmpty);
      expect(kinds.calls, isEmpty);

      // Снова: «отметить все» и «Добавить».
      await tester.tap(find.byTooltip('Заполнить из прайса лаборатории'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Отметить все'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Добавить (36)'));
      await tester.pumpAndSettle();

      expect(kinds.calls, <String>['create:$kLabDirectionName']);
      expect(services.added, hasLength(36));
      expect(
        services.added.every((s) => s.kind == kServiceKindAnalysis),
        isTrue,
      );
      expect(services.added.every((s) => s.referral == 'klab'), isTrue);
      expect(services.added.any((s) => s.name == 'АЛТ'), isFalse);
      expect(
        services.added.firstWhere((s) => s.name == 'Д-димер').category,
        'Иммунохимия',
      );
      expect(services.summary, contains('добавлено услуг: 36'));
    });

    testWidgets('владелец платформы в чужой клинике: только просмотр — кнопок '
        'правки нет, сказано почему', (tester) async {
      await wide(tester);
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      const owner = AuthUser(
        id: 'o1',
        email: 'o@cadmir.kg',
        fullName: 'Владелец',
        isSuperuser: true,
        isPlatformAdmin: true,
        clinicId: 'default',
        permissions: <String>['clinics.manage'],
      );
      final kinds = _FakeKinds(_saved());
      final services = _FakeServices(<ServiceItem>[
        const ServiceItem(id: 's1', name: 'ОАК', price: 300, referral: 'test'),
      ]);
      await tester.pumpWidget(_app(kinds, services, owner));
      await tester.pumpAndSettle();
      expect(find.text(kDirectionsForeignNote), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byTooltip('Заполнить из прайса лаборатории'), findsNothing);
      expect(find.byTooltip('Добавить стандартные услуги'), findsNothing);
      expect(find.byTooltip('Действия с направлением'), findsNothing);
      expect(find.text('Добавить услугу'), findsNothing);
      // Прайс при этом виден — читать правила разрешают.
      expect(find.text('ОАК'), findsOneWidget);

      // Своя клиника — кнопки на месте.
      ClinicScope.homeClinic = 'ibs';
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(kinds, services, owner));
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.text(kDirectionsForeignNote), findsNothing);
    });
  });
}
