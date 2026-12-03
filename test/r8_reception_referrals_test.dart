import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/widgets/app_shell.dart' show kRouteModule;
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/patients/presentation/patients_screen.dart'
    show PatientReferralField;
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/presentation/visit_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r8_reception_fakes.dart';

// Исполнитель C, волна 8: «Направления» в Регистратуре и в карте пациента
// берутся из справочника клиники, а «Услуга» — из услуг выбранного
// направления с фиксированной ценой.
//
// Раньше: три зашитые константы (fibroscan / analyses / consultation),
// «Анализы» нельзя было убрать без выпуска программы; карта «направление →
// модуль» жила в двух копиях; «Услуга» показывала весь прайс плюс «+ Своя
// услуга» с ценой, набранной руками; услуга с битой ценой приходила как
// «0 сом»; форма карты показывала пустое поле для записанных «Анализов» и
// молча переписывала их при сохранении.

const _fibro = ReferralKind(
  id: 'c1__fibroscan',
  key: 'fibroscan',
  name: 'Фиброскан',
  targetModule: kModFibroscan,
);
const _vac = ReferralKind(
  id: 'c1__vaccination',
  key: 'vaccination',
  name: 'Вакцинация',
  order: 1,
);
const _cons = ReferralKind(
  id: 'c1__consultation',
  key: 'consultation',
  name: 'Консультация',
  order: 3,
);

void main() {
  group('чистая логика направлений', () {
    test(
      'выбор: только активные, раздел — по модулю клиники, порядок свой',
      () {
        const hidden = ReferralKind(
          id: 'c1__test',
          key: 'test',
          name: 'Тест',
          active: false,
        );
        final all = <ReferralKind>[_vac, _fibro, hidden, _cons];
        expect(
          selectableReferralKinds(all, (_) => true).map((k) => k.key),
          <String>['vaccination', 'fibroscan', 'consultation'],
        );
        expect(
          selectableReferralKinds(
            all,
            (m) => m != kModFibroscan,
          ).map((k) => k.key),
          <String>['vaccination', 'consultation'],
          reason: 'без модуля «Фиброскан» направление туда не предлагается',
        );
      },
    );

    test('«analyses» в старой записи — «Анализы (архив)», не пусто', () {
      final c = referralChoices(
        selectable: const <ReferralKind>[_fibro, _vac],
        all: const <ReferralKind>[_fibro, _vac],
        keep: const <String?>['analyses', null, ''],
      );
      expect(c.map((x) => x.key), <String>[
        'fibroscan',
        'vaccination',
        'analyses',
      ]);
      expect(c.last.label, 'Анализы (архив)');
      expect(c.last.retired, isTrue);
    });

    test('выбранное и выбираемое не дублируется и не помечается', () {
      final c = referralChoices(
        selectable: const <ReferralKind>[_fibro, _vac],
        all: const <ReferralKind>[_fibro, _vac],
        keep: const <String?>['vaccination'],
      );
      expect(c.length, 2);
      expect(c.every((x) => !x.retired), isTrue);
    });

    test('неизвестный ключ — «Направление «key» (архив)», не слаг', () {
      final c = referralChoices(
        selectable: const <ReferralKind>[],
        all: const <ReferralKind>[],
        keep: const <String?>['zzz'],
      );
      expect(c.single.label, 'Направление «zzz» (архив)');
    });

    test('услуги направления + отдельная группа «Без направления»', () {
      final g = servicesForReferral(
        kServices,
        'vaccination',
        referralsConfigured: true,
      );
      expect(g.ofReferral.map((s) => s.id), <String>['s-vac', 's-vac2']);
      expect(g.unassigned.map((s) => s.id), <String>['s-old']);
      expect(g.needsReferral, isFalse);
    });

    test(
      'направления есть, но не выбрано — услуг нет, сначала направление',
      () {
        final g = servicesForReferral(
          kServices,
          null,
          referralsConfigured: true,
        );
        expect(g.needsReferral, isTrue);
        expect(g.isEmpty, isTrue);
      },
    );

    test('направлений у клиники нет — весь прайс одним списком', () {
      final g = servicesForReferral(
        kServices,
        null,
        referralsConfigured: false,
      );
      expect(g.ofReferral.length, kServices.length);
      expect(g.unassigned, isEmpty);
      expect(g.needsReferral, isFalse);
    });

    test('услуга другого направления при смене сбрасывается', () {
      final fibro = kServices.first;
      final old = kServices.last;
      expect(serviceFitsReferral(fibro, 'fibroscan'), isTrue);
      expect(serviceFitsReferral(fibro, 'vaccination'), isFalse);
      expect(serviceFitsReferral(old, 'vaccination'), isTrue);
    });

    test('раздел направления — из справочника, а не из зашитого switch', () {
      const custom = ReferralKind(
        id: 'c1__lab',
        key: 'lab',
        name: 'Лаборатория',
        targetModule: kModAnalyses,
      );
      const cabinets = ReferralKind(
        id: 'c1__cab',
        key: 'cab',
        name: 'Кабинет',
        targetModule: kModCabinets,
      );
      final all = const <ReferralKind>[_fibro, _vac, custom, cabinets];
      expect(
        referralTargetRoute('fibroscan', all, routeModules: kRouteModule),
        '/fibroscan',
      );
      expect(
        referralTargetRoute('lab', all, routeModules: kRouteModule),
        '/analyses',
      );
      // Модуль без записи в kReferralTargetRoutes — первый маршрут оболочки.
      expect(
        referralTargetRoute('cab', all, routeModules: kRouteModule),
        '/cabinets',
      );
      expect(
        referralTargetRoute('vaccination', all, routeModules: kRouteModule),
        isNull,
      );
      // Снятые «Анализы» в справочнике не значатся — раздела нет.
      expect(
        referralTargetRoute('analyses', all, routeModules: kRouteModule),
        isNull,
      );
    });

    test('снимок названия — из справочника, для «analyses» — «Анализы»', () {
      expect(referralNameFor('vaccination', const [_vac]), 'Вакцинация');
      expect(referralNameFor('analyses', const []), 'Анализы');
      expect(referralNameFor(null, const [_vac]), isNull);
    });
  });

  group('Регистратура: направления из справочника', () {
    setUpAll(loadRealFonts);
    useClinicScope();

    Future<void> mount(
      WidgetTester tester, {
      List<ReferralKind>? kinds,
      Clinic? clinic,
      List<ServiceItem> services = kServices,
    }) async {
      wide(tester);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: clinic ?? testClinic(),
          visits: FakeVisits(),
          payments: FakePayments(),
          kinds: kinds,
          services: services,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    List<String> referralItems(WidgetTester tester) {
      final f = tester.widget<DropdownButton<String>>(
        find.byWidgetPredicate((w) => w is DropdownButton<String>).first,
      );
      return [for (final i in f.items!) ((i.child as Text).data ?? '')];
    }

    testWidgets('список — справочник клиники в его порядке, без «Анализов»', (
      tester,
    ) async {
      await mount(tester);
      expect(referralItems(tester), <String>[
        'Фиброскан',
        'Вакцинация',
        'Тест',
        'Консультация',
        'Лекарство',
        'Свои услуги',
      ]);
      expect(find.text('Анализы'), findsNothing);
    });

    testWidgets(
      'переименованное и переупорядоченное клиникой — как в справочнике',
      (tester) async {
        await mount(
          tester,
          kinds: const <ReferralKind>[
            ReferralKind(
              id: 'c1__custom',
              key: 'custom',
              name: 'Платные процедуры',
              order: 0,
            ),
            _vac,
            ReferralKind(
              id: 'c1__test',
              key: 'test',
              name: 'Тест',
              order: 2,
              active: false,
            ),
          ],
        );
        expect(referralItems(tester), <String>[
          'Платные процедуры',
          'Вакцинация',
        ]);
      },
    );

    testWidgets('модуль «Фиброскан» выключен — направления в него нет', (
      tester,
    ) async {
      await mount(
        tester,
        // Без фиброскана — и без «Несколько услуг в посещении», как у
        // «Цадмир (основная)»: проверяется прежняя форма с направлением.
        clinic: testClinic(
          modules: kAllModules.toSet()
            ..remove(kModFibroscan)
            ..remove(kModLabReception),
        ),
      );
      expect(referralItems(tester), isNot(contains('Фиброскан')));
      expect(referralItems(tester), contains('Вакцинация'));
    });

    testWidgets('направление обязательно, пока они есть', (tester) async {
      await mount(tester);
      await tester.tap(find.text('Зарегистрировать приём'));
      await tester.pumpAndSettle();
      expect(find.text('Выберите направление'), findsOneWidget);
    });

    testWidgets('направлений нет — не обязательно, подсказка где настроить', (
      tester,
    ) async {
      final visits = FakeVisits();
      wide(tester);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[
            ReferralKind(id: 'c1__x', key: 'x', name: 'X', active: false),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kReferralsNotConfigured), findsOneWidget);
      // Весь прайс одним списком — услугу выбрать можно.
      await pickService(tester, 'Консультация гепатолога');
      // Режим «через кассу»: окно оплаты откроется после записи — здесь
      // важно лишь, что запись прошла без направления.
      await tester.tap(find.text('Зарегистрировать приём'));
      await tester.pumpAndSettle();
      expect(find.text('Выберите направление'), findsNothing);
      expect(visits.created.single['referral'], isNull);
    });

    testWidgets('направлений нет — услуга С направлением тоже записывается '
        '(не тупик)', (tester) async {
      // Находка проверки: без выбираемых направлений список показывает весь
      // прайс, а проверка формы отвергала любую услугу, у которой
      // направление задано («Услуга не относится к выбранному направлению»),
      // — и поля «Направление», чтобы это исправить, на экране нет.
      final visits = FakeVisits();
      wide(tester);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarNoPay,
          clinic: testClinic(),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[
            ReferralKind(id: 'c1__x', key: 'x', name: 'X', active: false),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await pickService(tester, 'Фиброскан печени');
      await tester.tap(find.text('Зарегистрировать приём'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('не относится к выбранному направлению'),
        findsNothing,
      );
      final w = visits.created.single;
      expect(w['service_id'], 's-fibro');
      expect(w['referral'], isNull);
    });

    testWidgets('справочник не загрузился — сказано словами, запись не идёт', (
      tester,
    ) async {
      wide(tester);
      final visits = FakeVisits();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: visits,
          payments: FakePayments(),
          kindsError: StateError('нет связи'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Список направлений не загрузился'),
        findsWidgets,
      );
      // «Направления не настроены» здесь было бы неправдой.
      expect(find.text(kReferralsNotConfigured), findsNothing);
      // Зарегистрировать «без направления» по догадке нельзя.
      await tester.tap(find.text('Зарегистрировать приём'));
      await tester.pumpAndSettle();
      expect(visits.created, isEmpty);
      expect(find.textContaining('нажмите «Повторить»'), findsOneWidget);
    });

    // Без связи и с пустым кэшем справочник отдаёт стандартный набор из
    // программы. Раньше Регистратура предлагала его молча, как список
    // клиники (с направлениями, которые клиника, может быть, скрыла).
    testWidgets('стандартный список из кэша без связи — сказано словами', (
      tester,
    ) async {
      wide(tester);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: FakeVisits(),
          payments: FakePayments(),
          kindsFromCache: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(kReferralsUnverified), findsOneWidget);
      // Выбирать можно: стандартные ключи у клиники те же.
      expect(referralItems(tester), contains('Вакцинация'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('стандартный список С СЕРВЕРА — без пометки (зеркало)', (
      tester,
    ) async {
      await mount(tester);
      expect(find.text(kReferralsUnverified), findsNothing);
    });
  });

  group('Регистратура: услуги выбранного направления', () {
    setUpAll(loadRealFonts);
    useClinicScope();

    Future<void> mount(
      WidgetTester tester, {
      List<ServiceItem>? services,
    }) async {
      wide(tester);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: FakeVisits(),
          payments: FakePayments(),
          services: services ?? kServices,
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('до выбора направления — «Сначала выберите направление»', (
      tester,
    ) async {
      await mount(tester);
      expect(find.text(kPickReferralFirst), findsOneWidget);
      expect(find.byType(DropdownMenu<String>), findsNothing);
    });

    testWidgets('только услуги направления и группа «Без направления»', (
      tester,
    ) async {
      await mount(tester);
      await pickReferral(tester, 'Вакцинация');
      final menu = tester.widget<DropdownMenu<String>>(
        find.byType(DropdownMenu<String>),
      );
      expect(menu.dropdownMenuEntries.map((e) => e.value), <String>[
        's-vac',
        's-vac2',
        '__group_unassigned__',
        's-old',
      ]);
      // Чужого направления нет.
      expect(
        menu.dropdownMenuEntries.where((e) => e.value == 's-fibro'),
        isEmpty,
      );
      // «+ Своя услуга» убрана: свободной цены у стойки нет.
      expect(
        menu.dropdownMenuEntries.where((e) => e.label.contains('Своя')),
        isEmpty,
      );
      await openServiceMenu(tester);
      expect(find.text(kServicesWithoutReferral), findsWidgets);
      expect(find.text('+ Своя услуга'), findsNothing);
      expect(find.text('Цена, сом'), findsNothing);
    });

    testWidgets('услуга без цены — «цена не задана» и не выбирается', (
      tester,
    ) async {
      await mount(tester);
      await pickReferral(tester, 'Вакцинация');
      final e = serviceEntry(tester, 's-vac2')!;
      expect(e.enabled, isFalse);
      expect(e.label, contains(kServiceNoPrice));
      expect(e.label, isNot(contains('0 сом')));
      await openServiceMenu(tester);
      // Меню держит невидимую копию пунктов для расчёта ширины.
      expect(find.text(kServiceNoPrice), findsWidgets);
    });

    testWidgets('смена направления сбрасывает услугу другого направления', (
      tester,
    ) async {
      await mount(tester);
      await pickReferral(tester, 'Фиброскан');
      await pickService(tester, 'Фиброскан печени');
      final field = tester.widget<DropdownMenu<String>>(
        find.byType(DropdownMenu<String>),
      );
      expect(field.controller!.text, contains('Фиброскан печени'));
      await pickReferral(tester, 'Вакцинация');
      final after = tester.widget<DropdownMenu<String>>(
        find.byType(DropdownMenu<String>),
      );
      expect(after.controller!.text, isEmpty);
    });

    testWidgets('услуга «Без направления» при смене направления остаётся', (
      tester,
    ) async {
      await mount(tester);
      await pickReferral(tester, 'Фиброскан');
      await pickService(tester, 'Консультация гепатолога');
      await pickReferral(tester, 'Вакцинация');
      final after = tester.widget<DropdownMenu<String>>(
        find.byType(DropdownMenu<String>),
      );
      expect(after.controller!.text, contains('Консультация гепатолога'));
    });

    testWidgets('у направления нет услуг — сказано, куда их добавить', (
      tester,
    ) async {
      await mount(
        tester,
        services: kServices.where((s) => s.referral != null).toList(),
      );
      await pickReferral(tester, 'Тест');
      expect(find.text(kReferralHasNoServices), findsOneWidget);
    });

    testWidgets('при запросе без совпадений — где искали, а не «прайс пуст»', (
      tester,
    ) async {
      await mount(tester);
      await pickReferral(tester, 'Вакцинация');
      await openServiceMenu(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(DropdownMenu<String>),
          matching: find.byType(TextField),
        ),
        'ЯЯЯ',
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Среди услуг этого направления нет «ЯЯЯ»'),
        findsWidgets,
      );
    });

    testWidgets('приём пишет ключ направления и снимок его названия', (
      tester,
    ) async {
      wide(tester);
      final visits = FakeVisits();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarNoPay,
          clinic: testClinic(),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[
            ReferralKind(
              id: 'c1__vaccination',
              key: 'vaccination',
              name: 'Прививки детям',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await pickReferral(tester, 'Прививки детям');
      await pickService(tester, 'Прививка от гепатита B');
      await tester.tap(find.text('Зарегистрировать приём'));
      await tester.pumpAndSettle();
      final w = visits.created.single;
      expect(w['referral'], 'vaccination');
      expect(w['referral_name'], 'Прививки детям');
      expect(w['service_id'], 's-vac');
      expect(w['service_price'], 900);
    });
  });

  group('карта пациента: поле «Направление»', () {
    Widget field({
      required String? stored,
      List<ReferralKind>? kinds,
      Clinic? clinic,
      void Function(String?)? onChanged,
    }) => ProviderScope(
      overrides: <Override>[
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(clinic ?? testClinic()),
        ),
        allReferralKindsProvider.overrideWith(
          (ref) async => ReferralKindsLoad(
            kinds: kinds ?? savedStandardKinds(),
            standardFallback: false,
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: _FieldHost(stored: stored, onChanged: onChanged),
        ),
      ),
    );

    useClinicScope();

    testWidgets('записанные «Анализы» видны как «Анализы (архив)»', (
      tester,
    ) async {
      await tester.pumpWidget(field(stored: 'analyses'));
      await tester.pumpAndSettle();
      expect(find.text('Анализы (архив)'), findsOneWidget);
      final dd = tester.widget<DropdownButton<String>>(
        find.byWidgetPredicate((w) => w is DropdownButton<String>),
      );
      // Значение не пустое: раньше здесь было null при сохранении 'analyses'.
      expect(dd.value, 'analyses');
    });

    testWidgets(
      'список — справочник клиники; выбрать «Анализы» заново нельзя',
      (tester) async {
        await tester.pumpWidget(field(stored: null));
        await tester.pumpAndSettle();
        final dd = tester.widget<DropdownButton<String>>(
          find.byWidgetPredicate((w) => w is DropdownButton<String>),
        );
        expect(dd.items!.map((i) => i.value), <String>[
          'fibroscan',
          'vaccination',
          'test',
          'consultation',
          'medication',
          'custom',
        ]);
      },
    );

    testWidgets('скрытое направление — под своим именем с пометкой', (
      tester,
    ) async {
      await tester.pumpWidget(
        field(
          stored: 'vaccination',
          kinds: const <ReferralKind>[
            _fibro,
            ReferralKind(
              id: 'c1__vaccination',
              key: 'vaccination',
              name: 'Вакцинация',
              active: false,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Вакцинация (архив)'), findsOneWidget);
    });

    testWidgets('выбор другого направления меняет значение', (tester) async {
      String? picked = 'unchanged';
      await tester.pumpWidget(
        field(stored: 'analyses', onChanged: (v) => picked = v),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Анализы (архив)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Вакцинация').last);
      await tester.pumpAndSettle();
      expect(picked, 'vaccination');
    });
  });

  group('плитка приёма: подпись направления', () {
    testWidgets('снимок важнее справочника; без снимка — по справочнику', (
      tester,
    ) async {
      Visit visit(String key, {String? snap}) => Visit(
        id: 'v-$key',
        mrn: '1',
        patientName: 'Пациент',
        birthYear: 1980,
        referral: key,
        referralName: snap,
        status: kVisitAwaitingPayment,
        day: kToday,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                VisitTile(
                  visit: visit('custom', snap: 'Свои услуги (старое имя)'),
                  referralKinds: const <ReferralKind>[
                    ReferralKind(
                      id: 'c1__custom',
                      key: 'custom',
                      name: 'Новое имя',
                    ),
                  ],
                ),
                VisitTile(
                  visit: visit('procedures'),
                  referralKinds: const <ReferralKind>[
                    ReferralKind(
                      id: 'c1__procedures',
                      key: 'procedures',
                      name: 'Процедуры',
                    ),
                  ],
                ),
                VisitTile(visit: visit('analyses')),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Свои услуги (старое имя)'), findsOneWidget);
      expect(find.text('Новое имя'), findsNothing);
      expect(find.text('Процедуры'), findsOneWidget);
      expect(find.text('Анализы'), findsOneWidget);
    });
  });

  test('сторож: в Регистратуре нет «своей услуги» со свободной ценой', () {
    final src = File(
      'lib/features/reception/presentation/reception_screen.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('_kCustomService')));
    expect(src, isNot(contains("'Цена, сом'")));
    expect(src, isNot(contains('kReferralLabels')));
    expect(src, isNot(contains('_routeForReferral')));
  });
}

/// Держит значение поля, как форма карты.
class _FieldHost extends StatefulWidget {
  const _FieldHost({required this.stored, this.onChanged});

  final String? stored;
  final void Function(String?)? onChanged;

  @override
  State<_FieldHost> createState() => _FieldHostState();
}

class _FieldHostState extends State<_FieldHost> {
  late String? _value = widget.stored;

  @override
  Widget build(BuildContext context) => PatientReferralField(
    stored: widget.stored,
    value: _value,
    onChanged: (v) {
      setState(() => _value = v);
      widget.onChanged?.call(v);
    },
  );
}
