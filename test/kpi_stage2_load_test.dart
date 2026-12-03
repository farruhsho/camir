import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/reports/report_table.dart';
import 'package:cadmir/features/finance/presentation/reports/report_view.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_price_deviation.dart';
import 'package:cadmir/features/finance/reports/report_service_kpi.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// ТЗ «KPI по услугам», этап 2: ленивая загрузка норм, цен склада, ставок и
/// прайса для отчёта 15, реестр отчётов и экран.
///
/// Что держат эти тесты:
///  * право проверяется ДО запроса, условием правил: без права коллекция
///    не запрашивается вовсе (иначе отказ правил — «сбой» в журнале);
///  * у каждого источника своё состояние: отказ, выключенный модуль, сбой,
///    усечение, «все клиники»;
///  * в реестре 15 отчётов; причина скрытого отчёта — его собственная;
///  * экран отчёта 15 открывается на столе и на телефоне.

/// Читатель-заглушка: отдаёт заданные документы и запоминает запросы.
class _FakeReader implements ServiceKpiReader {
  _FakeReader(this.docs, {this.failing = const <String>{}});

  final Map<String, List<KpiDoc>> docs;
  final Set<String> failing;
  final List<String> asked = <String>[];

  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async {
    asked.add('$collection@$clinicId');
    if (failing.contains(collection)) {
      throw StateError('permission-denied');
    }
    final all = docs[collection] ?? const <KpiDoc>[];
    return all.length > limit ? all.sublist(0, limit) : all;
  }
}

final Map<String, List<KpiDoc>> _docs = <String, List<KpiDoc>>{
  'service_materials': <KpiDoc>[
    (
      id: 'n1',
      data: <String, dynamic>{
        'service_id': 'fib',
        'product_id': 'gel',
        'product_name': 'Гель',
        'qty_per_service': 20,
      },
    ),
  ],
  'stock_batches': <KpiDoc>[
    // Средневзвешенная по ОСТАТКАМ: (10 × 1 + 30 × 0,6) / 40 = 0,7.
    (
      id: 'b1',
      data: <String, dynamic>{
        'product_id': 'gel',
        'qty': 50,
        'remaining': 10,
        'unit_cost': 1,
      },
    ),
    (
      id: 'b2',
      data: <String, dynamic>{
        'product_id': 'gel',
        'qty': 30,
        'remaining': 30,
        'unit_cost': 0.6,
      },
    ),
    // Партия без цены — не «бесплатная»: в среднюю не входит.
    (id: 'b3', data: <String, dynamic>{'product_id': 'gel', 'qty': 100}),
    // У товара только партии без цены — цены нет вовсе (не 0).
    (id: 'b4', data: <String, dynamic>{'product_id': 'glv', 'qty': 5}),
  ],
  'staff': <KpiDoc>[
    (
      id: 'dA',
      data: <String, dynamic>{'full_name': 'Врач А', 'salary_percent': 20},
    ),
    (id: 'dC', data: <String, dynamic>{'full_name': 'Врач В'}),
  ],
  'services': <KpiDoc>[
    (id: 'fib', data: <String, dynamic>{'name': 'Фиброскан'}),
  ],
};

/// Для экрана: у консультации тоже есть норма (гель 10 мл), а ставки у
/// врача В нет — её вклад «не более».
final Map<String, List<KpiDoc>> _screenDocs = <String, List<KpiDoc>>{
  ..._docs,
  'service_materials': <KpiDoc>[
    ..._docs['service_materials']!,
    (
      id: 'n2',
      data: <String, dynamic>{
        'service_id': 'cons',
        'product_id': 'gel',
        'product_name': 'Гель',
        'qty_per_service': 10,
      },
    ),
  ],
};

const List<String> _director = <String>[
  'finance.view',
  'finance.export',
  'payments.read',
  'dashboard.view',
  'payroll.manage',
  'inventory.read',
  'services.read',
];

bool Function(String) _can(List<String> perms) => perms.contains;

void main() {
  group('план чтения — право и модуль до запроса', () {
    ServiceKpiPlan plan(
      List<String> perms, {
      bool inventory = true,
      bool costing = true,
      bool all = false,
      bool platform = false,
    }) => planServiceKpi(
      can: _can(perms),
      isPlatformAdmin: platform,
      inventoryOn: inventory,
      costingOn: costing,
      allClinics: all,
    );

    test('директор читает всё', () {
      final p = plan(_director);
      expect(p.norms, KpiSourceState.loaded);
      expect(p.prices, KpiSourceState.loaded);
      expect(p.rates, KpiSourceState.loaded);
      expect(p.catalog, KpiSourceState.loaded);
    });

    test('без «Склад: просмотр» — нормы и цены «нет доступа», ставки '
        'читаются', () {
      final p = plan(<String>['finance.view', 'payroll.manage']);
      expect(p.norms, KpiSourceState.denied);
      expect(p.prices, KpiSourceState.denied);
      expect(p.rates, KpiSourceState.loaded);
      expect(p.catalog, KpiSourceState.denied);
    });

    test('прайс и касса не открывают склад: services.read и payments.create '
        '— нормы и цены «нет доступа», прайс читается', () {
      // В правилах service_materials читается и с services.read, а
      // stock_batches — ТОЛЬКО с inventory.read. Регистратор, кассир и
      // администратор несут services.read без склада: «упростить» условие
      // до «склад или прайс» значило бы послать запрос, который правила
      // отклонят целиком, и записать отказ в журнал ошибок как сбой.
      final p = plan(<String>[
        'finance.view',
        'payroll.manage',
        'services.read',
        'payments.create',
      ]);
      expect(p.norms, KpiSourceState.denied);
      expect(p.prices, KpiSourceState.denied);
      expect(p.rates, KpiSourceState.loaded);
      expect(p.catalog, KpiSourceState.loaded);
    });

    test('ставки — с payroll.manage, dashboard.view или владельцу платформы; '
        'иначе «скрыто правами»', () {
      expect(plan(<String>['dashboard.view']).rates, KpiSourceState.loaded);
      expect(plan(<String>['payroll.manage']).rates, KpiSourceState.loaded);
      expect(
        plan(<String>['finance.view', 'inventory.read']).rates,
        KpiSourceState.denied,
      );
      expect(
        plan(const <String>[], platform: true).rates,
        KpiSourceState.loaded,
      );
    });

    test('модуль «Нормы расхода» или «Склад» выключен — «модуль выключен»', () {
      expect(plan(_director, costing: false).norms, KpiSourceState.moduleOff);
      expect(plan(_director, costing: false).prices, KpiSourceState.moduleOff);
      expect(plan(_director, inventory: false).norms, KpiSourceState.moduleOff);
      // Ставки к модулям склада не привязаны.
      expect(plan(_director, costing: false).rates, KpiSourceState.loaded);
    });

    test('«Все клиники» — не читается ничего', () {
      final p = plan(_director, all: true);
      for (final s in <KpiSourceState>[p.norms, p.prices, p.rates, p.catalog]) {
        expect(s, KpiSourceState.allClinics);
      }
    });
  });

  group('загрузка источников', () {
    test(
      'всё прочитано: средняя по остаткам, ставка «не задана» ≠ 0',
      () async {
        final reader = _FakeReader(_docs);
        final s = await loadServiceKpiSources(
          planServiceKpi(
            can: _can(_director),
            isPlatformAdmin: false,
            inventoryOn: true,
            costingOn: true,
            allClinics: false,
          ),
          clinicId: 'c1',
          reader: reader,
        );
        expect(s.norms, KpiSourceState.loaded);
        expect(s.materials.single.qtyPerService, 20);
        expect(s.unitCosts['gel'], closeTo(0.7, 1e-9));
        expect(s.unitCosts.containsKey('glv'), isFalse);
        expect(s.staffRates['dA'], 20);
        expect(s.staffRates.containsKey('dC'), isTrue);
        expect(s.staffRates['dC'], isNull);
        expect(s.staffNames['dC'], 'Врач В');
        expect(s.serviceNames['fib'], 'Фиброскан');
        // Каждая коллекция — по своей клинике.
        expect(reader.asked.every((a) => a.endsWith('@c1')), isTrue);
      },
    );

    test('без права коллекция НЕ запрашивается', () async {
      final reader = _FakeReader(_docs);
      final s = await loadServiceKpiSources(
        planServiceKpi(
          can: _can(<String>['finance.view']),
          isPlatformAdmin: false,
          inventoryOn: true,
          costingOn: true,
          allClinics: false,
        ),
        clinicId: 'c1',
        reader: reader,
      );
      expect(reader.asked, isEmpty);
      expect(s.norms, KpiSourceState.denied);
      expect(s.rates, KpiSourceState.denied);
      expect(s.catalog, KpiSourceState.denied);
    });

    test('сбой одного источника — его «не загрузилось», остальные '
        'прочитаны, сбой сообщён', () async {
      final errors = <String>[];
      final s = await loadServiceKpiSources(
        planServiceKpi(
          can: _can(_director),
          isPlatformAdmin: false,
          inventoryOn: true,
          costingOn: true,
          allClinics: false,
        ),
        clinicId: 'c1',
        reader: _FakeReader(_docs, failing: <String>{'stock_batches'}),
        onError: (e, st, what) => errors.add(what),
      );
      expect(s.prices, KpiSourceState.failed);
      expect(s.unitCosts, isEmpty);
      expect(s.norms, KpiSourceState.loaded);
      expect(s.rates, KpiSourceState.loaded);
      expect(errors, <String>['stock_batches']);
    });

    test('упор в потолок — «прочитано не всё»', () async {
      final s = await loadServiceKpiSources(
        planServiceKpi(
          can: _can(_director),
          isPlatformAdmin: false,
          inventoryOn: true,
          costingOn: true,
          allClinics: false,
        ),
        clinicId: 'c1',
        reader: _FakeReader(_docs),
        ceiling: 1,
      );
      expect(s.prices, KpiSourceState.truncated);
      expect(s.rates, KpiSourceState.truncated);
      expect(s.norms, KpiSourceState.loaded);
    });

    test('клиника сессии неизвестна — «не загрузилось», а не пусто', () async {
      final s = await loadServiceKpiSources(
        planServiceKpi(
          can: _can(_director),
          isPlatformAdmin: false,
          inventoryOn: true,
          costingOn: true,
          allClinics: false,
        ),
        clinicId: '',
        reader: _FakeReader(_docs),
      );
      expect(s.norms, KpiSourceState.failed);
      expect(s.rates, KpiSourceState.failed);
    });
  });

  group('реестр отчётов', () {
    test('16 отчётов: 15-й — «Прибыльность услуг» в «Разрезах», 16-й — '
        '«Отклонение цены от прайса»', () {
      expect(kFinanceReports, hasLength(16));
      expect(kFinanceReports[14], same(kReportServiceKpi));
      expect(kReportServiceKpi.number, 15);
      expect(kFinanceReports.last, same(kReportPriceDeviation));
      expect(kReportPriceDeviation.number, 16);
      expect(kReportServiceKpi.group, kReportGroupSlices);
      expect(reportById('service_kpi'), same(kReportServiceKpi));
      expect(
        kFinanceReports.map((d) => d.id).toSet(),
        hasLength(kFinanceReports.length),
      );
      expect(kFinanceReports.map((d) => d.number).toList(), <int>[
        for (var i = 1; i <= 16; i++) i,
      ]);
    });

    test('у каждого отчёта — сводка карточки и свой значок', () {
      for (final d in kFinanceReports) {
        expect(reportCardSummaryFor(d.id), isNotNull, reason: d.id);
      }
      expect(reportIcon('service_kpi'), isNot(reportIcon('нет такого')));
      expect(reportIcon('price_deviation'), isNot(reportIcon('нет такого')));
    });

    test('причина скрытого отчёта — его собственная', () {
      expect(
        reportHiddenReason(kReportAudit, moduleOff: false),
        '«Аудит действий» — нет права на журнал изменений.',
      );
      expect(
        reportHiddenReason(kReportAudit, moduleOff: true),
        '«Аудит действий» — у клиники выключен модуль журнала.',
      );
      // Другой отчёт с правом и модулем не получает слов о журнале.
      final other = ReportDefinition(
        id: 'x',
        number: 99,
        title: 'Другой',
        description: '',
        group: kReportGroupSlices,
        sections: const <String>{},
        filtersOf: (_) => const <ReportFilter>[],
        build: (_, _) => const ReportData(columns: [], rows: []),
        permission: 'inventory.read',
        module: 'service_costing',
      );
      // Без своих слов — название права и модуля по-русски, а не код.
      expect(
        reportHiddenReason(other, moduleOff: false),
        '«Другой» — нет права «Склад: просмотр».',
      );
      expect(
        reportHiddenReason(other, moduleOff: true),
        '«Другой» — у клиники выключен модуль «Нормы расхода и '
        'себестоимость».',
      );
    });
  });

  group('экран отчёта 15', () {
    final range = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
    final today = DateTime(2027, 1, 5, 12);

    FinanceView view() {
      final input = LedgerInput(
        range: range,
        today: today,
        payments: <Payment>[
          for (var i = 0; i < 3; i++)
            Payment(
              id: 'F$i',
              clinicId: 'c1',
              patientId: 'p$i',
              patientName: 'Пациент $i',
              items: const <PaymentItem>[
                PaymentItem(
                  service: 'Фиброскан',
                  price: 1000,
                  serviceId: 'fib',
                  performerId: 'dA',
                  performerName: 'Врач А',
                ),
                // Врач без ставки — вклад «не более».
                PaymentItem(
                  service: 'Консультация',
                  price: 800,
                  serviceId: 'cons',
                  performerId: 'dC',
                  performerName: 'Врач В',
                ),
              ],
              total: 1800,
              method: kPayCash,
              status: kPayPaid,
              day: '2026-12-0${i + 2}',
              createdBy: 'k1',
              createdAt: DateTime(2026, 12, i + 2, 12),
            ),
        ],
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      final load = FinanceLoad(
        range: range,
        today: today,
        input: input,
        clinics: <ClinicLoad>[
          ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: input),
        ],
      );
      return FinanceView(
        period: PeriodSelection.custom(range, now: today),
        current: FinanceLedger.compute(input),
        load: load,
        previous: const AsyncValue<FinanceLedger?>.data(null),
      );
    }

    test('нормы, цены и ставки — в контексте обоих периодов (они текущие)', () {
      final v = view();
      // Прошлый — ровно прошлый период выбора: чужой расчёт экран не берёт.
      final prev = FinanceLedger.compute(
        LedgerInput(
          range: v.period.previous,
          today: today,
          staffNames: const <String, String>{'k1': 'Кассир'},
          clinicNames: const <String, String>{'c1': 'Цадмир'},
        ),
      );
      final withPrev = FinanceView(
        period: v.period,
        current: v.current,
        load: v.load,
        previous: AsyncValue<FinanceLedger?>.data(prev),
      );
      const s = ServiceKpiSources(rates: KpiSourceState.denied);
      final ctx = reportContextOf(withPrev, serviceKpi: s);
      expect(ctx.serviceKpi, same(s));
      expect(ctx.previous.ctx!.serviceKpi, same(s));
      // Остальные отчёты строятся без них — поле пустое, а не «ноль».
      expect(reportContextOf(withPrev).serviceKpi, isNull);
      expect(ctx.withAudit(null).serviceKpi, same(s));
    });

    Widget app(_FakeReader reader) => ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(() => _FakeAuth(_user)),
        serviceKpiReaderProvider.overrideWithValue(reader),
      ],
      child: MaterialApp(
        theme: KozTheme.light(),
        home: Scaffold(
          body: ReportView(def: kReportServiceKpi, view: view(), onBack: () {}),
        ),
      ),
    );

    setUp(() => ClinicScope.current = 'c1');
    tearDown(() => ClinicScope.current = null);

    test('HONESTY-7 / RULES-1: «Все клиники» с одной ЧУЖОЙ клиникой — нормы '
        'и ставки клиники сессии к её чекам не прикладываются', () {
      final own = view();
      expect(serviceKpiQueryOf(own).allClinics, isFalse);
      expect(serviceKpiQueryOf(own).clinicId, 'c1');
      // Владелец платформы в «Все клиники»: «Касса» есть у одной клиники
      // c2, а сессия — в c1. Клиник одна, но чеки — не клиники сессии.
      final foreign = FinanceView(
        period: own.period,
        current: own.current,
        previous: own.previous,
        load: FinanceLoad(
          range: own.load.range,
          today: own.load.today,
          input: own.load.input,
          clinics: <ClinicLoad>[
            ClinicLoad(
              clinicId: 'c2',
              clinicName: 'Филиал',
              input: own.load.input,
            ),
          ],
        ),
      );
      expect(foreign.load.isMultiClinic, isFalse);
      expect(serviceKpiQueryOf(foreign).allClinics, isTrue);
    });

    testWidgets('стол 1440 px: колонки, «не более», пояснение', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reader = _FakeReader(_screenDocs);
      await tester.pumpWidget(app(reader));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Ленивое чтение — только своей клиники и только потому, что отчёт
      // открыт.
      expect(reader.asked, isNotEmpty);
      expect(reader.asked.every((a) => a.endsWith('@c1')), isTrue);
      expect(find.text('Вклад, сом'), findsOneWidget);
      expect(find.text('Процент врачам, сом'), findsOneWidget);
      // Консультация: 2 400 − 21 (гель 10 × 0,7 × 3) − не менее 0 = не
      // более 2 379; фиброскан точен: 3 000 − 42 − 600 = 2 358.
      expect(find.textContaining(RegExp(r'не более\s2\s379')), findsWidgets);
      expect(find.textContaining(RegExp(r'^2\s358$')), findsWidgets);
      // Итог — тоже граница.
      expect(find.textContaining(RegExp(r'не более\s4\s737')), findsWidgets);
    });

    testWidgets('«Все клиники» — нормы, цены и ставки не читаются вовсе', (
      tester,
    ) async {
      // Нормы и ставки у каждой клиники свои: приложить нормы клиники
      // сессии к чекам всех клиник значило бы выдумать вклад.
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final one = view();
      final multi = FinanceView(
        period: one.period,
        current: one.current,
        previous: one.previous,
        load: FinanceLoad(
          range: one.load.range,
          today: one.load.today,
          input: one.load.input,
          clinics: <ClinicLoad>[
            ClinicLoad(
              clinicId: 'c1',
              clinicName: 'Цадмир',
              input: one.load.input,
            ),
            ClinicLoad(
              clinicId: 'c2',
              clinicName: 'Филиал',
              input: one.load.input,
            ),
          ],
        ),
      );
      final reader = _FakeReader(_screenDocs);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_user)),
            serviceKpiReaderProvider.overrideWithValue(reader),
          ],
          child: MaterialApp(
            theme: KozTheme.light(),
            home: Scaffold(
              body: ReportView(
                def: kReportServiceKpi,
                view: multi,
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(reader.asked, isEmpty);
      expect(find.textContaining(kKpiWordAllClinics), findsWidgets);
    });

    testWidgets('телефон 360 px: карточки без наездов', (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(_FakeReader(_screenDocs)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final card = find.textContaining('не более');
      for (var i = 0; i < 20 && card.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
        await tester.pump();
      }
      expect(card, findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}

/// Директор: все права отчёта 15.
const AuthUser _user = AuthUser(
  id: 'u1',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: _director,
);

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}
