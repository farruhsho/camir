import 'dart:io';

import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/core/widgets/pay_method_selector.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';
import 'r8_reception_fakes.dart';

// Исполнитель C, волна 8: «Оплата при регистрации» — настройка клиники,
// которую ставит владелец платформы в «Клиниках». Главная клиника хочет,
// чтобы регистрация платного приёма сразу принимала оплату — без отдельного
// «Оплатить» и окна подтверждения.
//
// Раньше (и сейчас в режиме «через кассу»): приём записывался «ждёт
// оплаты», а у сотрудника с правом оплаты открывалось окно «Оплата приёма»
// со способом и кнопкой «Оплатить» — второе нажатие на каждого пациента.
//
// Что держим тестами: оплата идёт ТЕМ ЖЕ путём, что «Оплатить» на плитке
// (один вызов репозитория, id попытки, окно «Чек»); сбой оплаты не теряет
// приём и говорит, что он ждёт оплаты; без права оплаты — только запись;
// режим «через кассу» и незагруженная клиника — как раньше.

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  useClinicScope();

  // «Консультация» и услуга «Без направления» есть и в прежней версии
  // Регистратуры: так тест доходит до оплаты и на старом коде и падает там
  // по нужной причине (окно «Оплата приёма»), а зеркала на нём проходят.
  Future<void> fill(WidgetTester tester) async {
    await pickReferral(tester, 'Консультация');
    await pickService(tester, 'Консультация гепатолога');
  }

  Finder mainButton() => find.byType(GradientButton);

  String mainLabel(WidgetTester tester) =>
      tester.widget<GradientButton>(mainButton()).label;

  Future<void> press(WidgetTester tester) async {
    await tester.ensureVisible(mainButton());
    await tester.pumpAndSettle();
    await tester.tap(mainButton());
    await tester.pumpAndSettle();
  }

  group('режим «оплата при регистрации»', () {
    Widget app({
      required FakeVisits visits,
      required FakePayments payments,
      FakeReceiptPrinter? printer,
    }) => receptionApp(
      user: kRegistrarWithPay,
      clinic: testClinic(receptionPayment: kReceptionPayAtRegistration),
      visits: visits,
      payments: payments,
      printer: printer,
    );

    testWidgets('способ оплаты в форме и «Зарегистрировать и оплатить»', (
      tester,
    ) async {
      wide(tester);
      await tester.pumpWidget(
        app(visits: FakeVisits(), payments: FakePayments()),
      );
      await tester.pumpAndSettle();
      // Пока услуга не выбрана — платить не за что.
      expect(
        find.byKey(const Key('reception-pay-at-registration')),
        findsNothing,
      );
      expect(mainLabel(tester), isNot(kRegisterAndPayLabel));
      await fill(tester);
      expect(
        find.byKey(const Key('reception-pay-at-registration')),
        findsOneWidget,
      );
      expect(find.byType(PayMethodSelector), findsOneWidget);
      expect(
        find.textContaining('Оплата при регистрации · 800'),
        findsOneWidget,
      );
      expect(mainLabel(tester), kRegisterAndPayLabel);
    });

    testWidgets('одно нажатие: приём записан и оплачен, без окна «Оплата '
        'приёма», затем «Чек»', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(app(visits: visits, payments: payments));
      await tester.pumpAndSettle();
      await fill(tester);
      // Способ — картой, выбран в форме.
      await tester.tap(
        find.descendant(
          of: find.byType(PayMethodSelector),
          matching: find.text(kPayMethodLabels[kPayCard]!),
        ),
      );
      await tester.pumpAndSettle();
      await press(tester);

      expect(visits.created, hasLength(1));
      expect(visits.created.single['service_id'], 's-old');
      expect(visits.created.single['referral'], 'consultation');
      // Окна подтверждения оплаты НЕ было.
      expect(find.text('Оплата приёма'), findsNothing);
      expect(find.textContaining('Оплатить ·'), findsNothing);
      // Платёж — тем же путём, что «Оплатить» у плитки: за этот приём,
      // с id попытки, выбранным способом и ценой из прайса.
      final call = payments.calls.single;
      expect(call['visit_id'], 'v-new');
      expect(call['payment_id'], 'p-attempt-1');
      expect(call['method'], kPayCard);
      final items = call['items']! as List<PaymentItem>;
      expect(items.single.serviceId, 's-old');
      expect(items.single.price, 800);
      // Окно «Чек» — как после любой оплаты.
      expect(find.text('Чек'), findsOneWidget);
    });

    testWidgets('автопечать рабочего места соблюдается', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ws_receipt_auto_print': true,
      });
      wide(tester);
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        app(visits: FakeVisits(), payments: FakePayments(), printer: printer),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      await press(tester);
      expect(find.text('Чек'), findsOneWidget);
      expect(printer.docs, hasLength(1));
      expect(printer.docs.single.paymentId, 'p-attempt-1');
    });

    testWidgets('оплата не прошла — приём записан и ждёт оплаты, так и '
        'сказано', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments(
        error: const PaymentException('Сервер отклонил платёж'),
      );
      await tester.pumpWidget(app(visits: visits, payments: payments));
      await tester.pumpAndSettle();
      await fill(tester);
      await press(tester);

      expect(visits.created, hasLength(1));
      expect(payments.calls, hasLength(1));
      expect(find.text('Чек'), findsNothing);
      final msg = registrationPaymentFailedText(
        queueNumber: 7,
        reason: 'Сервер отклонил платёж',
      );
      expect(find.text(msg), findsOneWidget);
      expect(msg, contains('Приём № 7 записан, но оплата не прошла'));
      expect(msg, contains('Деньги не приняты'));
      expect(msg, contains('ждёт оплаты в очереди'));
      expect(msg, contains('«Оплатить»'));
    });

    testWidgets('касса закрыта во время оплаты — тот же ответ: приём ждёт', (
      tester,
    ) async {
      wide(tester);
      final payments = FakePayments(
        error: const PaymentException(kNoShiftMessage),
      );
      await tester.pumpWidget(app(visits: FakeVisits(), payments: payments));
      await tester.pumpAndSettle();
      await fill(tester);
      await press(tester);
      expect(
        find.textContaining('Приём № 7 записан, но оплата не прошла'),
        findsOneWidget,
      );
    });

    testWidgets('без права оплаты — только запись, «оплату примет кассир»', (
      tester,
    ) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarNoPay,
          clinic: testClinic(receptionPayment: kReceptionPayAtRegistration),
          visits: visits,
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(find.byType(PayMethodSelector), findsNothing);
      expect(find.textContaining(kPaymentByCashier), findsOneWidget);
      expect(mainLabel(tester), isNot(kRegisterAndPayLabel));
      await press(tester);
      expect(visits.created, hasLength(1));
      expect(payments.calls, isEmpty);
      expect(
        find.text('Приём № 7 создан — ждёт оплаты, $kPaymentByCashier'),
        findsOneWidget,
      );
    });

    testWidgets('телефон 390 px: форма с оплатой без переполнения', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final payments = FakePayments();
      await tester.pumpWidget(app(visits: FakeVisits(), payments: payments));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await fill(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byType(PayMethodSelector));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(mainLabel(tester), kRegisterAndPayLabel);
      await press(tester);
      expect(tester.takeException(), isNull);
      expect(payments.calls, hasLength(1));
    });
  });

  group('зеркало: режим «через кассу» — как раньше', () {
    for (final (title, clinic) in <(String, Clinic?)>[
      ('настройка «через кассу»', testClinic()),
      // Документ клиники не загружен — закрыто: прежнее поведение, а не
      // деньги «по догадке».
      ('документ клиники не загружен', null),
    ]) {
      testWidgets('$title: запись, затем окно «Оплата приёма»', (tester) async {
        wide(tester);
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
        await fill(tester);
        expect(find.byType(PayMethodSelector), findsNothing);
        expect(mainLabel(tester), 'Зарегистрировать приём');
        await press(tester);
        expect(visits.created, hasLength(1));
        // Деньги — только после подтверждения в окне, как всегда.
        expect(find.text('Оплата приёма'), findsOneWidget);
        expect(payments.calls, isEmpty);
        await tester.tap(find.textContaining('Оплатить ·'));
        await tester.pumpAndSettle();
        expect(payments.calls.single['visit_id'], 'v-new');
      });
    }
  });

  test('сторож: оплата при регистрации идёт путём плитки, а не копией', () {
    final src = File(
      'lib/features/reception/presentation/reception_screen.dart',
    ).readAsStringSync();
    // Ровно одно проведение платежа в экране — общее для плитки и записи.
    // С фазы 4б (K3) оно — вызов общего контроллера оплаты, а сам
    // `payments.create(` живёт только в нём, тоже ровно один раз.
    expect(RegExp(r'payments\.create\(').allMatches(src), isEmpty);
    expect(RegExp(r'_payController\.charge\(').allMatches(src), hasLength(1));
    final ctl = File(
      'lib/features/payments/application/visit_payment_controller.dart',
    ).readAsStringSync();
    expect(RegExp(r'payments\.create\(').allMatches(ctl), hasLength(1));
    final reg = src.indexOf('Future<void> _payAtRegistration(');
    expect(reg, isNonNegative);
    final next = src.indexOf('Future<void> _charge(', reg);
    expect(next, greaterThan(reg));
    expect(src.substring(reg, next), contains('await _charge('));
    // Без окна подтверждения: в пути записи нет _askPaymentMethod.
    expect(src.substring(reg, next), isNot(contains('_askPaymentMethod(')));
  });
}
