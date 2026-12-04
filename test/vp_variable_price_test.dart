import 'package:cadmir/core/auth/clinic_types.dart' show kAllModules;
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/service_contribution.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_price_deviation.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_lines.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart'
    show kRegisterAndPayLabel;
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/presentation/direction_dialogs.dart';
import 'package:cadmir/features/visits/domain/visit.dart' show VisitItem;
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

// «Фиксированная цена» услуги (просьба владельца «Цадмир»: у фиброскана
// сумма меняется — при регистрации вводить стоимость услуги).
//
// Раньше цена приёма бралась ТОЛЬКО из прайса: регистратор не мог взять за
// фиброскан другую сумму и уходил в «Свою» строку Кассы без ссылки на
// услугу — фиброскан пропадал из выручки по направлениям. Теперь у услуги
// выключатель `services.price_fixed`; нет поля — фиксированная, как было.
//
// Держим тестами: старый документ без поля — фиксированная цена; выключатель
// пишется диалогом; Регистратура у нефиксированной услуги спрашивает сумму
// (с ценой прайса подсказкой) и пишет ВВЕДЁННУЮ в приём, платёж и чек;
// неверная сумма — отказ словами; фиксированная услуга — без поля, как
// раньше; отчёт 16 не зовёт такую сумму отклонением, но и не прячет её.

/// Прайс Регистратуры: два нефиксированных фиброскана и фиксированная
/// консультация «без направления».
const _fibro = ServiceItem(
  id: 's-fibro',
  name: 'Фиброскан печени',
  price: 1200,
  referral: 'fibroscan',
  priceFixed: false,
);
const _fibroCap = ServiceItem(
  id: 's-fibro-cap',
  name: 'Фиброскан с CAP',
  price: 1800,
  referral: 'fibroscan',
  priceFixed: false,
);
const _fixed = ServiceItem(
  id: 's-fixed',
  name: 'Фиброскан стандарт',
  price: 900,
  referral: 'fibroscan',
);
const _services = <ServiceItem>[_fibro, _fibroCap, _fixed];

Finder _priceField() => find.byKey(const Key('reception-service-price'));

String _priceText(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(of: _priceField(), matching: find.byType(EditableText)),
    )
    .controller
    .text;

void main() {
  group('модель и документ услуги', () {
    test('нет поля price_fixed — цена фиксированная (как у всех старых '
        'услуг); только ровно false — свободная', () {
      ServiceItem read(Object? v) => ServiceItem.fromMap(<String, dynamic>{
        'id': 's',
        'name': 'Фиброскан',
        'price': 1200,
        'price_fixed': v,
      });
      expect(
        ServiceItem.fromMap(const <String, dynamic>{
          'id': 's',
          'name': 'Фиброскан',
          'price': 1200,
        }).priceFixed,
        isTrue,
      );
      expect(read(null).priceFixed, isTrue);
      expect(read(true).priceFixed, isTrue);
      expect(read(false).priceFixed, isFalse);
      // Мусор ручной правки — не повод отдать цену регистратору.
      expect(read('false').priceFixed, isTrue);
      expect(read(0).priceFixed, isTrue);
    });

    test('новая услуга: фиксированная — документ прежний, без поля; '
        'свободная — price_fixed: false', () {
      final fixed = newServiceData(
        clinicId: 'c1',
        uid: 'u1',
        name: 'Консультация',
        price: 800,
      );
      expect(fixed.containsKey('price_fixed'), isFalse);
      final variable = newServiceData(
        clinicId: 'c1',
        uid: 'u1',
        name: 'Фиброскан',
        price: 1200,
        priceFixed: false,
      );
      expect(variable['price_fixed'], isFalse);
      expect(variable['price'], 1200);
    });

    test('правка услуги: null — выключатель не трогается; true/false — '
        'пишется', () {
      Map<String, dynamic> upd(bool? f) => serviceUpdateData(
        uid: 'u1',
        name: 'Фиброскан',
        price: 1200,
        priceFixed: f,
      );
      expect(upd(null).containsKey('price_fixed'), isFalse);
      expect(upd(false)['price_fixed'], isFalse);
      expect(upd(true)['price_fixed'], isTrue);
      // Журнал говорит о свободной цене словами.
      expect(priceFixedAuditNote(false), contains('при регистрации'));
      expect(priceFixedAuditNote(true), isEmpty);
      expect(priceFixedAuditNote(true, changed: true), contains('фиксир'));
    });

    test('сумма при регистрации: число > 0 и < 10^9, иначе — словами', () {
      expect(parseRegistrationPrice('1500'), 1500);
      expect(parseRegistrationPrice(' 900 '), 900);
      // Пробелы между разрядами — да.
      expect(parseRegistrationPrice('1 500'), 1500);
      expect(parseRegistrationPrice('1 500'), 1500);
      // Запятая и точка — НЕТ: «1,500» прежде записывало 1,5 сома.
      for (final sep in <String>['1,500', '1.500', '1500,5', '1500.0']) {
        expect(parseRegistrationPrice(sep), isNull, reason: sep);
        expect(
          validateRegistrationPrice(sep),
          contains('целое число сом'),
          reason: sep,
        );
      }
      for (final bad in <String?>[null, '', '0', '-5', 'abc', '1000000000']) {
        expect(parseRegistrationPrice(bad), isNull, reason: '$bad');
        expect(validateRegistrationPrice(bad), isNotNull, reason: '$bad');
      }
      expect(validateRegistrationPrice(''), 'Введите стоимость услуги');
      expect(validateRegistrationPrice('0'), 'Стоимость — число больше нуля');
      expect(
        validateRegistrationPrice('1000000000'),
        'Стоимость должна быть меньше 1 000 000 000 сом',
      );
      expect(validateRegistrationPrice('999999999'), isNull);
    });

    test('цена записи: фиксированная — из прайса, что бы ни набрали; '
        'свободная — набранная', () {
      expect(registrationPriceOf(_fixed, '5000'), 900);
      expect(registrationPriceOf(_fibro, '1500'), 1500);
      expect(registrationPriceOf(_fibro, ''), isNull);
      // Без цены в прайсе услугу не продают и при свободной цене.
      const noPrice = ServiceItem(
        id: 'n',
        name: 'Без цены',
        price: null,
        priceFixed: false,
      );
      expect(registrationPriceOf(noPrice, '1500'), isNull);
    });
  });

  group('диалог услуги', () {
    Future<ServiceDraft?> save(
      WidgetTester tester,
      ServiceItem existing, {
      bool toggle = true,
    }) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ServiceDraft? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showServiceDialog(
                  context,
                  existing: existing,
                  kinds: const <ReferralKind>[],
                  onSave: (d) async => saved = d,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      if (toggle) {
        await tester.tap(find.byKey(const Key('service-price-fixed')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      return saved;
    }

    testWidgets('по умолчанию включена; выключили — подсказка словами и '
        'priceFixed: false в сохранении', (tester) async {
      const old = ServiceItem(id: 's1', name: 'Фиброскан', price: 1200);
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ServiceDraft? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showServiceDialog(
                  context,
                  existing: old,
                  kinds: const <ReferralKind>[],
                  onSave: (d) async => saved = d,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final sw = find.byKey(const Key('service-price-fixed'));
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(find.text(kServicePriceVariableHint), findsNothing);
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(find.text(kServicePriceVariableHint), findsOneWidget);
      expect(find.text('Цена в прайсе (подсказка), сом'), findsOneWidget);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.priceFixed, isFalse);
      // Цена прайса остаётся обязательной — подсказка регистратору.
      expect(saved!.price, 1200);
    });

    testWidgets('свободную цену можно вернуть к фиксированной', (tester) async {
      final d = await save(tester, _fibro);
      expect(d!.priceFixed, isTrue);
    });

    testWidgets('не трогали — прежнее значение', (tester) async {
      final d = await save(tester, _fibro, toggle: false);
      expect(d!.priceFixed, isFalse);
    });
  });

  group('Регистратура: одна услуга, оплата при регистрации', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    Widget app(FakeVisits visits, FakePayments payments) => receptionApp(
      user: kRegistrarWithPay,
      clinic: testClinic(receptionPayment: kReceptionPayAtRegistration),
      visits: visits,
      payments: payments,
      services: _services,
    );

    Future<void> press(WidgetTester tester) async {
      final b = find.byType(GradientButton);
      await tester.ensureVisible(b);
      await tester.pumpAndSettle();
      await tester.tap(b);
      await tester.pumpAndSettle();
    }

    Future<void> typePrice(WidgetTester tester, String text) async {
      await tester.ensureVisible(_priceField());
      await tester.enterText(_priceField(), text);
      await tester.pumpAndSettle();
    }

    testWidgets('свободная цена: поле с ценой прайса; введённая сумма — в '
        'приём, блок оплаты, строку платежа и чек', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(app(visits, payments));
      await tester.pumpAndSettle();
      expect(_priceField(), findsNothing);
      await pickReferral(tester, 'Фиброскан');
      await pickService(tester, _fibro.name);

      expect(_priceField(), findsOneWidget);
      expect(_priceText(tester), '1200');
      expect(
        find.text('Оплата при регистрации · ${formatMoney('1200')}'),
        findsOneWidget,
      );

      await typePrice(tester, '1500');
      expect(
        find.text('Оплата при регистрации · ${formatMoney('1500')}'),
        findsOneWidget,
      );
      await press(tester);

      expect(visits.created, hasLength(1));
      expect(visits.created.single['service_id'], _fibro.id);
      expect(visits.created.single['service_price'], 1500);
      final items = payments.calls.single['items']! as List<PaymentItem>;
      expect(items.single.serviceId, _fibro.id);
      expect(items.single.price, 1500);
      // Чек — по платежу: та же сумма.
      expect(find.text('Чек'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(formatMoney('1500')),
        ),
        findsWidgets,
      );
    });

    testWidgets('неверная сумма — отказ словами, приём не записан; пока '
        'сумму набирают, оплата при регистрации не пропадает', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(app(visits, payments));
      await tester.pumpAndSettle();
      await pickReferral(tester, 'Фиброскан');
      await pickService(tester, _fibro.name);

      await typePrice(tester, '');
      expect(
        find.text('Оплата при регистрации · стоимость не введена'),
        findsOneWidget,
      );
      expect(
        tester.widget<GradientButton>(find.byType(GradientButton)).label,
        kRegisterAndPayLabel,
      );
      await press(tester);
      expect(find.text('Введите стоимость услуги'), findsOneWidget);
      expect(visits.created, isEmpty);
      expect(payments.calls, isEmpty);

      await typePrice(tester, '0');
      await press(tester);
      expect(find.text('Стоимость — число больше нуля'), findsOneWidget);
      expect(visits.created, isEmpty);

      await typePrice(tester, '1000000000');
      await press(tester);
      expect(
        find.text('Стоимость должна быть меньше 1 000 000 000 сом'),
        findsOneWidget,
      );
      expect(visits.created, isEmpty);
      expect(payments.calls, isEmpty);
    });

    testWidgets('смена услуги — в поле цена новой услуги; фиксированная — '
        'поля нет, цена из прайса', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(app(visits, payments));
      await tester.pumpAndSettle();
      await pickReferral(tester, 'Фиброскан');
      await pickService(tester, _fibro.name);
      await typePrice(tester, '1500');

      await pickService(tester, _fibroCap.name);
      expect(_priceText(tester), '1800');

      await pickService(tester, _fixed.name);
      expect(_priceField(), findsNothing);
      expect(
        find.text('Оплата при регистрации · ${formatMoney('900')}'),
        findsOneWidget,
      );
      await press(tester);
      expect(visits.created.single['service_id'], _fixed.id);
      expect(visits.created.single['service_price'], 900);
      final items = payments.calls.single['items']! as List<PaymentItem>;
      expect(items.single.price, 900);
    });
  });

  group('отчёт 16', () {
    final range = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
    final today = DateTime(2026, 12, 20, 12);

    Payment pay(String id, List<PaymentItem> items) => Payment(
      id: id,
      clinicId: 'c1',
      patientName: 'Пациент $id',
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: kPayCash,
      status: kPayPaid,
      day: '2026-12-03',
      createdBy: 'k1',
      createdAt: DateTime(2026, 12, 3, 12),
    );

    ReportData build(List<Payment> payments) {
      final input = LedgerInput(
        range: range,
        today: today,
        payments: payments,
        staffNames: const <String, String>{'k1': 'Кассир'},
        clinicNames: const <String, String>{'c1': 'Цадмир'},
      );
      return buildReport(
        kReportPriceDeviation,
        ReportContext(
          ledger: FinanceLedger.compute(input),
          input: input,
          periodLabel: periodLabel(range, bare: true),
          today: today,
          clinicLabel: 'Цадмир',
          serviceKpi: const ServiceKpiSources(
            catalog: KpiSourceState.loaded,
            servicePrices: <String, num?>{'fib': 1200, 'cons': 800},
            serviceActive: <String, bool>{'fib': true, 'cons': true},
            servicePriceFixed: <String, bool>{'fib': false, 'cons': true},
          ),
        ),
        const <String, String?>{},
      );
    }

    PaymentItem item(String id, num price, {int qty = 1}) => PaymentItem(
      service: 'Услуга $id',
      price: price,
      qty: qty,
      serviceId: id,
    );

    test('состояние строки: нефиксированная и другая сумма — «цена при '
        'регистрации», а не «отличается»', () {
      const c = PriceCatalog(
        state: KpiSourceState.loaded,
        prices: <String, num?>{'fib': 1200, 'cons': 800, 'old': 500},
        active: <String, bool>{'fib': true, 'cons': true, 'old': true},
        fixed: <String, bool>{'fib': false, 'cons': true},
      );
      PriceLine line(String id, num price) => PriceLine(
        id: 'x',
        source: kPriceSourcePayment,
        day: '2026-12-01',
        document: 'Чек',
        patient: 'П',
        service: 'У',
        qty: 1,
        price: price,
        serviceId: id,
      );
      expect(priceLineState(line('fib', 1500), c), PriceLineState.variable);
      expect(priceLineState(line('fib', 1200), c), PriceLineState.same);
      expect(priceLineState(line('cons', 900), c), PriceLineState.differs);
      // Нет ключа в карте — фиксированная, как документ без поля.
      expect(priceLineState(line('old', 400), c), PriceLineState.differs);
    });

    test('отдельная группа с числом и суммой; в «Отклонение по строке» не '
        'входит; настоящее отклонение — как раньше', () {
      final d = build(<Payment>[
        pay('A', <PaymentItem>[item('fib', 1500), item('fib', 1000)]),
        pay('B', <PaymentItem>[item('cons', 750), item('fib', 1200)]),
      ]);
      final states = <String, Object?>{
        for (final r in d.rows) r.id: r.values['state'],
      };
      expect(states, <String, Object?>{
        'payments/A#0': 'Цена при регистрации (меняется)',
        'payments/A#1': 'Цена при регистрации (меняется)',
        'payments/B#0': 'Цена отличается',
      });
      final v = d.rows.firstWhere((r) => r.id == 'payments/A#0');
      expect(v.values['listPrice'], 1200);
      expect(v.values['amount'], 1500);
      expect(v.applies('diffTotal'), isFalse);
      expect(v.marks, contains('сумма введена при регистрации'));
      expect(v.marks.any((m) => m.contains('прайса')), isFalse);

      final t = buildReportTable(d, const ReportViewState());
      // Только консультация: 750 − 800.
      expect(t.totals['diffTotal'], -50);
      final note = d.notes.firstWhere(
        (n) => n.startsWith('Цена при регистрации (меняется)'),
      );
      expect(note, contains('2 строк'));
      expect(note, contains(formatMoney('2500')));
      expect(
        d.notes.any((n) => n.contains('цена при регистрации — 2')),
        isTrue,
        reason: d.notes.join('\n'),
      );
    });

    test('загрузчик прайса отдаёт выключатель из того же чтения', () async {
      final s = await loadServiceKpiSources(
        const ServiceKpiPlan(
          norms: KpiSourceState.notLoaded,
          prices: KpiSourceState.notLoaded,
          rates: KpiSourceState.notLoaded,
          catalog: KpiSourceState.loaded,
        ),
        clinicId: 'c1',
        reader: _Reader(),
      );
      expect(s.servicePriceFixed, <String, bool>{'a': true, 'b': false});
    });
  });

  group('несколько услуг в посещении (форма «Ибн Сина»)', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    const lab = ReferralKind(id: 'c1__lab', key: 'lab', name: 'Анализы');
    const uzi = ServiceItem(
      id: 's-uzi',
      name: 'УЗИ печени',
      price: 1000,
      referral: 'lab',
      priceFixed: false,
    );
    const oak = ServiceItem(
      id: 's-oak',
      name: 'ОАК',
      price: 300,
      referral: 'lab',
    );

    testWidgets('у нефиксированной строки — поле суммы с ценой прайса; '
        'набранная — в итог, строку посещения и платёж', (tester) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: Clinic(
            id: kClinicId,
            name: 'Ибн Сина',
            type: 'hepatology',
            subtitle: 'Лаборатория',
            modules: kAllModules.toSet(),
            receptionPayment: kReceptionPayAtRegistration,
          ),
          visits: visits,
          payments: payments,
          kinds: const <ReferralKind>[lab],
          services: const <ServiceItem>[uzi, oak],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('service-pick-s-uzi')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('service-pick-s-oak')));
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('reception-line-price-s-uzi'));
      expect(field, findsOneWidget);
      expect(find.byKey(const Key('reception-line-price-s-oak')), findsNothing);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        '1000',
      );
      await tester.enterText(field, '1300');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('reception-lines-total')))
            .data,
        formatMoney('1600'),
      );
      final b = find.byType(GradientButton);
      await tester.tap(b);
      await tester.pumpAndSettle();

      final created = visits.created.single;
      expect(created['service_price'], 1600);
      final items = created['items']! as List<VisitItem>;
      expect(items.map((i) => i.price), <num>[1300, 300]);
      final paid = payments.calls.single['items']! as List<PaymentItem>;
      expect(paid.map((i) => i.price), <num>[1300, 300]);
    });
  });

  group('несколько услуг в посещении (строки)', () {
    test('нефиксированная строка: сразу цена прайса, набранная сумма — в '
        'итог и строку посещения; неверная — словами', () {
      const catalog = <ServiceItem>[_fibro, _fixed];
      var lines = toggleLine(const <ReceptionLine>[], _fibro);
      lines = toggleLine(lines, _fixed);
      expect(lines.first.priceText, '1200');
      expect(lines.last.priceText, isNull);
      expect(receptionLinesTotal(lines, catalog), 2100);

      lines = setLinePrice(lines, _fibro.id, '1500');
      lines = setLineQty(lines, _fibro.id, 2);
      expect(lines.first.priceText, '1500', reason: 'количество не стирает');
      expect(receptionLinesTotal(lines, catalog), 3900);
      expect(receptionLinesTotal(lines, catalog, listPrices: true), 3300);
      expect(receptionLinesProblem(lines, catalog), isNull);
      final items = buildVisitItems(lines, catalog, const <ReferralKind>[]);
      expect(items.first.price, 1500);
      expect(items.first.qty, 2);
      expect(items.last.price, 900);

      // Фиксированной строке набранная сумма не применяется.
      final forced = setLinePrice(lines, _fixed.id, '1');
      expect(lineUnitPrice(forced.last, _fixed), 900);

      final bad = setLinePrice(lines, _fibro.id, '0');
      expect(receptionLinesTotal(bad, catalog), isNull);
      expect(
        receptionLinesProblem(bad, catalog),
        'Стоимость «${_fibro.name}»: Стоимость — число больше нуля',
      );
    });
  });
}

class _Reader implements ServiceKpiReader {
  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async => <KpiDoc>[
    (id: 'a', data: <String, dynamic>{'name': 'ОАК', 'price': 300}),
    (
      id: 'b',
      data: <String, dynamic>{
        'name': 'Фиброскан',
        'price': 1200,
        'price_fixed': false,
      },
    ),
  ];
}
