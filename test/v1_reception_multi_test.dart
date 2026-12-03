import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/presentation/visit_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';
import 'r8_reception_fakes.dart';

// Фаза 1 «Ибн Сина»: Регистратура записывает пациента на несколько анализов
// (модуль «Несколько услуг в посещении», C1), одна оплата строками (C3),
// один чек.
//
// Приёмка владельца: пять анализов и одна оплата — не больше ШЕСТИ действий
// после того, как пациент выбран. Здесь действия считаются: каждый тап —
// одно действие (прокрутки нет — окно высокое, всё на экране).
//
// И главное для живой клиники: без модуля (так у «Цадмир (основная)») и
// пока клиника неизвестна, Регистратура — прежняя, с направлением и одной
// услугой.

const _lab = ReferralKind(id: 'c1__lab', key: 'lab', name: 'Анализы');

const _labServices = <ServiceItem>[
  ServiceItem(id: 's-oak', name: 'ОАК', price: 300, referral: 'lab'),
  ServiceItem(id: 's-glu', name: 'Глюкоза крови', price: 200, referral: 'lab'),
  ServiceItem(id: 's-alt', name: 'АЛТ', price: 200, referral: 'lab'),
  ServiceItem(id: 's-ast', name: 'АСТ', price: 200, referral: 'lab'),
  ServiceItem(id: 's-crea', name: 'Креатинин', price: 250, referral: 'lab'),
  ServiceItem(
    id: 's-hba',
    name: 'Гликогемоглобин',
    price: null,
    referral: 'lab',
  ),
  ServiceItem(id: 's-cons', name: 'Консультация врача', price: 800),
];

const _five = <String>['s-oak', 's-glu', 's-alt', 's-ast', 's-crea'];

/// Итог пяти анализов: 300 + 200 + 200 + 200 + 250.
const num _fiveTotal = 1150;

/// «Ибн Сина»: все модули, включая «Несколько услуг в посещении».
Clinic _ibnSina({
  String receptionPayment = kReceptionPayAtRegistration,
  bool registerPriced = false,
  bool cashOverrideAllowed = true,
  String id = kClinicId,
}) => Clinic(
  id: id,
  name: 'Ибн Сина',
  type: 'hepatology',
  subtitle: 'Лаборатория',
  modules: kAllModules.toSet(),
  receptionPayment: receptionPayment,
  registerPricedWhenCashClosed: registerPriced,
  cashOverrideAllowed: cashOverrideAllowed,
);

/// Высокое окно: форма целиком на экране, тапы — без прокрутки.
void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Счётчик действий регистратора.
class _Actions {
  _Actions(this.tester);

  final WidgetTester tester;
  int count = 0;

  /// Тап по [f] — только если он виден на экране (иначе это была бы ещё и
  /// прокрутка, то есть лишнее действие).
  Future<void> tap(Finder f) async {
    expect(f, findsOneWidget);
    final center = tester.getCenter(f);
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(
      center.dx >= 0 &&
          center.dy >= 0 &&
          center.dx <= size.width &&
          center.dy <= size.height,
      isTrue,
      reason: 'не на экране: $f',
    );
    await tester.tap(f);
    await tester.pumpAndSettle();
    count++;
  }
}

Finder _pick(String id) => find.byKey(Key('service-pick-$id'));
Finder _mainButton() => find.byType(GradientButton);
String _mainLabel(WidgetTester tester) =>
    tester.widget<GradientButton>(_mainButton()).label;

Widget _app({
  required Clinic? clinic,
  required FakeVisits visits,
  required FakePayments payments,
  FakeReceiptPrinter? printer,
  CashAvailability? cash,
  List<Visit> queue = const <Visit>[],
}) => receptionApp(
  user: kRegistrarWithPay,
  clinic: clinic,
  visits: visits,
  payments: payments,
  kinds: const <ReferralKind>[_lab],
  services: _labServices,
  printer: printer,
  cash: cash,
  queue: queue,
);

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  useClinicScope();

  group('модуль включён: несколько анализов, одна оплата', () {
    testWidgets('5 анализов и оплата — 6 действий после выбора пациента; '
        'один платёж с пятью строками; один чек', (tester) async {
      _tall(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(),
          visits: visits,
          payments: payments,
          printer: printer,
        ),
      );
      await tester.pumpAndSettle();
      // Пациент уже выбран (намерение «записать» из карты): дальше — счёт.
      expect(find.text(kPatient.fullName), findsOneWidget);
      // Поля «Направление» нет — направление у каждой услуги своё, список
      // сгруппирован по ним.
      expect(find.byKey(const Key('reception-lines')), findsOneWidget);
      expect(find.byType(DropdownMenu<String>), findsNothing);
      expect(find.text('Анализы'), findsOneWidget);
      // Ниже в списке (за прокруткой) — группа «Без направления» и услуга
      // без цены: словами, а не «0 сом».
      expect(
        find.text(kServicesWithoutReferral, skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.text(kServiceNoPriceLabel, skipOffstage: false),
        findsOneWidget,
      );

      final act = _Actions(tester);
      for (final id in _five) {
        await act.tap(_pick(id));
      }
      // Итог — на виду и на кнопке оплаты в форме.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('reception-lines-total')))
            .data,
        formatMoney('$_fiveTotal'),
      );
      expect(
        find.textContaining(
          'Оплата при регистрации · ${formatMoney('$_fiveTotal')}',
        ),
        findsOneWidget,
      );
      expect(_mainLabel(tester), kRegisterAndPayLabel);
      await act.tap(_mainButton());

      expect(act.count, lessThanOrEqualTo(6));
      expect(act.count, 6);

      // Посещение — со строками; цену и сводку считает репозиторий.
      final created = visits.created.single;
      expect(created['service_id'], isNull);
      expect(created['service_price'], _fiveTotal);
      expect(created['service_name'], 'ОАК, Глюкоза крови +3');
      final items = created['items']! as List<VisitItem>;
      expect(items.map((i) => i.serviceId), _five);
      expect(items.first.referral, 'lab');
      expect(items.first.referralName, 'Анализы');
      // Все строки — одно направление: оно же у посещения (снэк «К
      // анализам» и прочее, что знает одно направление на приём).
      expect(created['referral'], 'lab');

      // ОДИН платёж, строка на каждую услугу, итог = цена посещения.
      final call = payments.calls.single;
      expect(call['visit_id'], 'v-new');
      final lines = call['items']! as List<PaymentItem>;
      expect(lines.map((l) => l.serviceId), _five);
      expect(lines.map((l) => l.price), <num>[300, 200, 200, 200, 250]);
      expect(lines.every((l) => l.qty == 1 && l.discount == 0), isTrue);
      expect(lines.fold<num>(0, (s, l) => s + l.gross), _fiveTotal);
      // Окна «Оплата приёма» не было — оплата тем же нажатием.
      expect(find.text('Оплата приёма'), findsNothing);

      // ОДИН чек со всеми строками.
      expect(find.text('Чек'), findsOneWidget);
      await tester.tap(find.text('Печать чека'));
      await tester.pumpAndSettle();
      expect(printer.docs, hasLength(1));
      final doc = printer.docs.single;
      expect(doc.lines.map((l) => l.name), <String>[
        'ОАК',
        'Глюкоза крови',
        'АЛТ',
        'АСТ',
        'Креатинин',
      ]);
      expect(doc.total, _fiveTotal);
    });

    testWidgets('количество, «убрать» и итог меняются на глазах; без цены — '
        'не выбирается', (tester) async {
      _tall(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: visits,
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      String total() => tester
          .widget<Text>(find.byKey(const Key('reception-lines-total')))
          .data!;

      final hba = find.byKey(
        const Key('service-pick-s-hba'),
        skipOffstage: false,
      );
      await tester.ensureVisible(hba);
      await tester.pumpAndSettle();
      await tester.tap(hba);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reception-lines-total')), findsNothing);
      await tester.ensureVisible(
        find.byKey(const Key('service-pick-s-oak'), skipOffstage: false),
      );
      await tester.pumpAndSettle();

      await tester.tap(_pick('s-oak'));
      await tester.tap(_pick('s-glu'));
      await tester.pumpAndSettle();
      expect(total(), formatMoney('500'));
      await tester.tap(find.byKey(const Key('reception-line-plus-s-glu')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(find.byKey(const Key('reception-line-qty-s-glu')))
            .data,
        '2',
      );
      expect(total(), formatMoney('700'));
      await tester.tap(find.byKey(const Key('reception-line-remove-s-oak')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reception-line-s-oak')), findsNothing);
      expect(total(), formatMoney('400'));
      // Повторный тап по отмеченной услуге в списке тоже снимает её.
      await tester.tap(_pick('s-glu'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reception-line-s-glu')), findsNothing);

      // Пусто — записать нельзя, и это сказано у поля.
      await tester.tap(_mainButton());
      await tester.pumpAndSettle();
      expect(visits.created, isEmpty);
      expect(find.text('Выберите хотя бы одну услугу'), findsOneWidget);

      // Количество уходит в строку посещения.
      await tester.tap(_pick('s-glu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reception-line-plus-s-glu')));
      await tester.pumpAndSettle();
      await tester.tap(_mainButton());
      await tester.pumpAndSettle();
      final items = visits.created.single['items']! as List<VisitItem>;
      expect(items.single.qty, 2);
      expect(visits.created.single['service_price'], 400);
    });

    testWidgets('поиск по названию сужает список; «ничего» — со словами, где '
        'искали', (tester) async {
      _tall(tester);
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(),
          visits: FakeVisits(),
          payments: FakePayments(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('service-picker-search')),
        'глюк',
      );
      await tester.pumpAndSettle();
      expect(_pick('s-glu'), findsOneWidget);
      expect(_pick('s-oak'), findsNothing);
      await tester.enterText(
        find.byKey(const Key('service-picker-search')),
        'спермограмма',
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Среди услуг для записи нет «спермограмма»'),
        findsOneWidget,
      );
    });
  });

  group('модуль выключен или клиника неизвестна — Регистратура прежняя', () {
    Future<void> expectOldForm(WidgetTester tester, Clinic? clinic) async {
      _tall(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: clinic,
          visits: visits,
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      // Прежнее дерево: выпадашка «Направление» и поле «Услуга» с поиском;
      // списка нескольких услуг нет.
      expect(find.byKey(const Key('reception-lines')), findsNothing);
      expect(find.byKey(const Key('service-picker-search')), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is DropdownButtonFormField<String>),
        findsOneWidget,
      );
      expect(find.text('Направление'), findsOneWidget);
      // Пока направление не выбрано — «сначала направление», как было.
      expect(find.text(kPickReferralFirst), findsOneWidget);
      expect(find.byType(DropdownMenu<String>), findsNothing);
      // Прежний путь: направление → услуга → одна строка платежа.
      await pickReferral(tester, 'Консультация');
      expect(find.byType(DropdownMenu<String>), findsOneWidget);
      await pickService(tester, 'Консультация гепатолога');
      await tester.tap(_mainButton());
      await tester.pumpAndSettle();
      final created = visits.created.single;
      expect(created['items'], isNull);
      expect(created['service_id'], 's-old');
      expect(created['service_price'], 800);
    }

    testWidgets('«Цадмир (основная)»: модуля нет', (tester) async {
      await expectOldForm(tester, testClinic());
    });

    testWidgets('клиника ещё не загружена — прежняя форма, хотя '
        'moduleOnProvider при неизвестности отвечает «да»', (tester) async {
      await expectOldForm(tester, null);
    });

    testWidgets('загружен документ ДРУГОЙ клиники (переключение не '
        'догрузилось) — прежняя форма', (tester) async {
      await expectOldForm(tester, _ibnSina(id: 'other'));
    });
  });

  group('касса закрыта при «оплате при регистрации»', () {
    const closed = CashAvailability(status: CashStatus.closed);

    testWidgets('нет флага клиники — «Зарегистрировать и оплатить» не '
        'предлагается: кнопка выключена, причина и что делать — словами', (
      tester,
    ) async {
      _tall(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(),
          visits: visits,
          payments: payments,
          cash: closed,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_pick('s-oak'));
      await tester.pumpAndSettle();
      expect(_mainLabel(tester), kReceptionButtonCashClosed);
      expect(tester.widget<GradientButton>(_mainButton()).onPressed, isNull);
      expect(find.text(kReceptionRegistrationClosed), findsOneWidget);
      expect(
        find.byKey(const Key('reception-pay-at-registration')),
        findsNothing,
      );
      await tester.tap(_mainButton());
      await tester.pumpAndSettle();
      expect(visits.created, isEmpty);
      expect(payments.calls, isEmpty);
    });

    testWidgets('флаг «платная запись без смены» — «Записать без оплаты»: '
        'посещение ждёт оплаты, денег не берём', (tester) async {
      _tall(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(registerPriced: true),
          visits: visits,
          payments: payments,
          cash: closed,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_pick('s-oak'));
      await tester.tap(_pick('s-glu'));
      await tester.pumpAndSettle();
      expect(_mainLabel(tester), kReceptionRegisterWithoutPayment);
      expect(find.text(kReceptionRegistrationWithoutPayment), findsOneWidget);
      expect(
        find.byKey(const Key('reception-pay-at-registration')),
        findsNothing,
      );
      await tester.tap(_mainButton());
      await tester.pumpAndSettle();
      expect(visits.created, hasLength(1));
      expect(visits.created.single['service_price'], 500);
      expect(visits.created.single['override_reason'], isNull);
      expect(payments.calls, isEmpty);
      expect(find.text('Чек'), findsNothing);
      expect(
        find.text('Приём № 7 создан — ждёт оплаты. $kReceptionCashClosed'),
        findsOneWidget,
      );
    });

    testWidgets('исключение «без смены» выключено клиникой — поля причины '
        'нет, и сказано почему', (tester) async {
      CashAvailability cash({required bool allowed}) => resolveCashAvailability(
        moduleOn: true,
        signedIn: true,
        canRead: true,
        canOverride: true,
        clinicAllowsOverride: allowed,
        registerLoaded: true,
        register: const CashRegister(id: 'c1__main', clinicId: kClinicId),
        shiftLoaded: true,
      );
      Finder reason() => find.widgetWithText(
        TextFormField,
        'Причина записи и оплаты при закрытой кассе',
      );
      _tall(tester);
      // Как было (флага нет): у держателя права — поле причины исключения.
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(),
          visits: FakeVisits(),
          payments: FakePayments(),
          cash: cash(allowed: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_pick('s-oak'));
      await tester.pumpAndSettle();
      expect(reason(), findsOneWidget);

      final visits = FakeVisits();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(cashOverrideAllowed: false),
          visits: visits,
          payments: FakePayments(),
          cash: cash(allowed: false),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(_pick('s-oak'));
      await tester.pumpAndSettle();
      expect(reason(), findsNothing);
      // У кнопки записи и над очередью — почему исключения нет.
      expect(find.textContaining(kCashOverrideOffByClinic), findsWidgets);
      expect(_mainLabel(tester), kReceptionButtonCashClosed);
      expect(tester.widget<GradientButton>(_mainButton()).onPressed, isNull);
    });
  });

  group('кассир оплачивает посещение из нескольких услуг', () {
    Visit multiVisit({num? price}) => Visit(
      id: 'v-multi',
      patientId: 'pat1',
      mrn: '000777',
      patientName: 'Асанова Айгуль',
      birthYear: 1980,
      status: kVisitAwaitingPayment,
      queueNumber: 3,
      day: kToday,
      registerId: 'reg1',
      serviceName: 'ОАК, Глюкоза крови +1',
      servicePrice: price ?? 900,
      items: const <VisitItem>[
        VisitItem(serviceId: 's-oak', name: 'ОАК', price: 300),
        VisitItem(
          serviceId: 's-glu',
          name: 'Глюкоза крови',
          price: 200,
          qty: 2,
        ),
        VisitItem(serviceId: 's-alt', name: 'АЛТ', price: 200),
      ],
    );

    testWidgets('плитка — сводкой и итогом; окно оплаты — строками; один '
        'платёж с тремя строками; чек со строками', (tester) async {
      _tall(tester);
      final payments = FakePayments();
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: FakeVisits(),
          payments: payments,
          printer: printer,
          queue: <Visit>[multiVisit()],
        ),
      );
      await tester.pumpAndSettle();
      // Плитка: сводка и итог, а не «0 сом» и не пустая услуга.
      expect(
        find.text('ОАК, Глюкоза крови +1 · ${formatMoney('900')}'),
        findsOneWidget,
      );
      await tester.tap(find.text('Оплатить'));
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsOneWidget);
      // Что оплачивают — каждой строкой.
      expect(
        find.text('Глюкоза крови × 2 · ${formatMoney('400')}'),
        findsOneWidget,
      );
      await tester.tap(find.text('Оплатить · ${formatMoney('900')}'));
      await tester.pumpAndSettle();

      final call = payments.calls.single;
      expect(call['visit_id'], 'v-multi');
      final lines = call['items']! as List<PaymentItem>;
      expect(lines, hasLength(3));
      expect(lines[1].serviceId, 's-glu');
      expect(lines[1].qty, 2);
      expect(lines[1].price, 200);
      expect(lines.fold<num>(0, (s, l) => s + l.gross), 900);

      expect(find.text('Чек'), findsOneWidget);
      await tester.tap(find.text('Печать чека'));
      await tester.pumpAndSettle();
      final doc = printer.docs.single;
      expect(doc.lines, hasLength(3));
      expect(doc.lines[1].qty, 2);
      expect(doc.total, 900);
    });

    testWidgets('итог строк не равен цене — окно оплаты не открывается, '
        'причина и что делать — словами', (tester) async {
      _tall(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: FakeVisits(),
          payments: payments,
          queue: <Visit>[multiVisit(price: 700)],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Оплатить'));
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsNothing);
      expect(payments.calls, isEmpty);
      expect(find.textContaining('не совпадает с его ценой'), findsOneWidget);
    });

    testWidgets('детали плитки — каждая услуга строкой и итог', (tester) async {
      _tall(tester);
      await tester.pumpWidget(
        _app(
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: FakeVisits(),
          payments: FakePayments(),
          queue: <Visit>[multiVisit()],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(VisitTile),
          matching: find.text('Асанова Айгуль'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Услуги'), findsWidgets);
      expect(find.text('ОАК · ${formatMoney('300')}'), findsOneWidget);
      expect(
        find.text('Глюкоза крови × 2 · ${formatMoney('400')}'),
        findsOneWidget,
      );
      expect(find.text('Итого'), findsOneWidget);
    });
  });
}
