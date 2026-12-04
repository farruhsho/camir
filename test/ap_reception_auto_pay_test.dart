import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/patients/domain/patient_duplicates.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/reception/domain/reception_auto_pay.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';
import 'r8_reception_fakes.dart';

// «Оплата без подтверждений» (`clinics/{id}.reception_auto_pay`) —
// переключатель владельца платформы для «Цадмир (основная)».
//
// Было: после «Зарегистрировать и оплатить» всегда вставало окно «Чек»
// («Готово» на каждого пациента у живой очереди), а при закрытой смене
// кнопка была «Касса закрыта» — регистратор шёл в Кассу и вписывал ту же
// сумму, что вчера пересчитал кассир.
//
// Держим тестами: без флага (и у «Ибн Сина», и при неизвестной или чужой
// клинике, и в режиме «через кассу») — всё как было; с флагом — окна «Чек»
// нет, снэк с кнопкой «Чек» его открывает; закрытая смена открывается сама
// РОВНО с остатком последнего пересчёта и ДО записи приёма; неизвестный
// пересчёт и незакрытая смена прошлого дня — не открывается, и сказано
// почему; исключение «без смены» флаг не создаёт никогда.

/// Касса без Firestore: [openShift] запоминает остаток и причину.
class FakeRegisters implements CashRegisterRepository {
  FakeRegisters({this.error, this.onOpen});

  final Object? error;

  /// Вызывается в момент открытия — проверить, что приёма ещё нет.
  final void Function()? onOpen;

  final openings = <num>[];
  final reasons = <String?>[];

  @override
  Future<CashShift> openShift({required num opening, String? reason}) async {
    onOpen?.call();
    openings.add(opening);
    reasons.add(reason);
    final e = error;
    if (e != null) throw e;
    return CashShift(
      id: 'auto-shift',
      day: kToday,
      openingAmount: opening,
      status: kShiftOpen,
      registerId: '${kClinicId}__main',
      openedBy: 'u1',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Касса закрыта; [lastCounted] — пересчёт последней закрытой смены.
CashAvailability closedCash({
  num? lastCounted = 12000,
  bool override = false,
  bool fromCache = false,
}) => CashAvailability(
  status: override ? CashStatus.closedWithOverride : CashStatus.closed,
  register: CashRegister(
    id: '${kClinicId}__main',
    clinicId: kClinicId,
    lastCounted: lastCounted,
    lastClosedShiftId: 'yesterday',
  ),
  canOverride: override,
  fromCache: fromCache,
);

final kOldShift = CashShift(
  id: 'old',
  day: '2026-12-02',
  openingAmount: 5000,
  status: kShiftOpen,
  registerId: '${kClinicId}__main',
);

/// Картотека без Firestore: проверка дублей чистая; [onCheck] и
/// [onCreate] отмечают порядок шагов записи нового пациента.
class _OrderedPatients implements PatientsRepository {
  _OrderedPatients(this.steps);

  final List<String> steps;

  @override
  Future<DuplicateCheck> checkDuplicates(PatientDraft draft) async {
    steps.add('duplicates');
    return const DuplicateCheck(
      matches: <DuplicateMatch>[],
      gaps: <DuplicateGap>{},
      unindexed: 0,
    );
  }

  @override
  Future<Patient> create({
    required String lastName,
    required String firstName,
    String? middleName,
    String? sex,
    String? address,
    String? pin,
    String? email,
    String? bloodGroup,
    String? rhFactor,
    String? allergies,
    String? icdCode,
    required int birthYear,
    DateTime? birthDate,
    String? phone,
    String? disease,
    String? referral,
    String? consultation,
    bool? messagingConsent,
    String? duplicateNote,
  }) async {
    steps.add('patient');
    return Patient(
      id: 'pat-new',
      mrn: '000900',
      lastName: lastName,
      firstName: firstName,
      birthYear: birthYear,
      birthDate: birthDate,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('чьё: только клиника СЕССИИ, только с «при регистрации»', () {
    Clinic c({
      String id = kClinicId,
      bool flag = true,
      String mode = kReceptionPayAtRegistration,
    }) => testClinic(id: id, receptionAutoPay: flag, receptionPayment: mode);

    test('флаг клиники сессии в режиме «при регистрации» — действует', () {
      expect(
        receptionAutoPayFor(clinic: c(), sessionClinicId: kClinicId),
        isTrue,
      );
    });

    test('клиника неизвестна, чужая или сессии нет — как было', () {
      expect(
        receptionAutoPayFor(clinic: null, sessionClinicId: kClinicId),
        isFalse,
      );
      expect(
        receptionAutoPayFor(
          clinic: c(id: 'ibn'),
          sessionClinicId: kClinicId,
        ),
        isFalse,
      );
      expect(receptionAutoPayFor(clinic: c(), sessionClinicId: null), isFalse);
    });

    test('без флага или «через кассу» — как было', () {
      expect(
        receptionAutoPayFor(clinic: c(flag: false), sessionClinicId: kClinicId),
        isFalse,
      );
      expect(
        receptionAutoPayFor(
          clinic: c(mode: kReceptionPayCashier),
          sessionClinicId: kClinicId,
        ),
        isFalse,
      );
    });

    test('документ: включает только явное true', () {
      Clinic read(Object? raw) => Clinic.fromMap(<String, dynamic>{
        'id': kClinicId,
        'reception_payment': kReceptionPayAtRegistration,
        kReceptionAutoPayField: ?raw,
      });
      expect(read(null).receptionAutoPay, isFalse);
      expect(read(true).receptionAutoPay, isTrue);
      expect(read(false).receptionAutoPay, isFalse);
      // Мусор из консоли не убирает окно «Чек» и не открывает смены.
      for (final junk in <Object>['true', 1, 'да', <String>[]]) {
        expect(read(junk).receptionAutoPay, isFalse, reason: '$junk');
      }
    });
  });

  group('смена: откроется сама или почему нет', () {
    test('закрыта, пересчёт известен, старых смен нет — откроется ровно с '
        'пересчётом', () {
      final a = receptionAutoShift(
        cash: closedCash(lastCounted: 12000),
        olderShifts: const <CashShift>[],
        canOpenShift: true,
      );
      expect(a.kind, AutoShiftKind.willOpen);
      expect(a.opening, 12000);
      expect(a.text, autoShiftWillOpenText(12000));
      expect(
        a.text,
        startsWith('Смена кассы закрыта — откроется автоматически с остатком'),
      );
      expect(a.text, endsWith('сом (последний пересчёт)'));
    });

    test('пересчёт ноль — это известный ноль, а не «нет данных»', () {
      final a = receptionAutoShift(
        cash: closedCash(lastCounted: 0),
        olderShifts: const <CashShift>[],
        canOpenShift: true,
      );
      expect(a.kind, AutoShiftKind.willOpen);
      expect(a.opening, 0);
    });

    test('закрыта с исключением у сотрудника — тоже открыть смену, а не '
        'исключение', () {
      final a = receptionAutoShift(
        cash: closedCash(override: true),
        olderShifts: const <CashShift>[],
        canOpenShift: true,
      );
      expect(a.kind, AutoShiftKind.willOpen);
    });

    test('пересчёт неизвестен или кассы нет — не открывать, сказать', () {
      for (final cash in <CashAvailability>[
        closedCash(lastCounted: null),
        const CashAvailability(status: CashStatus.closed),
      ]) {
        final a = receptionAutoShift(
          cash: cash,
          olderShifts: const <CashShift>[],
          canOpenShift: true,
        );
        expect(a.kind, AutoShiftKind.lastCountedUnknown);
        expect(a.willOpen, isFalse);
        expect(a.blocked, isTrue);
        expect(a.text, contains('неизвестен остаток последнего пересчёта'));
      }
    });

    test('не закрыта смена прошлого дня — не открывать, назвать день', () {
      final a = receptionAutoShift(
        cash: closedCash(),
        olderShifts: <CashShift>[kOldShift],
        canOpenShift: true,
      );
      expect(a.kind, AutoShiftKind.olderShiftOpen);
      expect(a.text, contains('не закрыта смена за 02.12.2026'));
    });

    test('старые смены не прочитаны — «неизвестно», а не «их нет»', () {
      final a = receptionAutoShift(
        cash: closedCash(),
        olderShifts: null,
        canOpenShift: true,
      );
      expect(a.kind, AutoShiftKind.olderShiftsUnknown);
      expect(a.blocked, isTrue);
    });

    test('старые смены ещё читаются — «проверяю», а не «не удалось '
        'проверить»', () {
      final a = receptionAutoShift(
        cash: closedCash(),
        olderShifts: null,
        canOpenShift: true,
        olderShiftsLoading: true,
      );
      expect(a.kind, AutoShiftKind.olderShiftsLoading);
      expect(a.text, contains('проверяю'));
      expect(a.text, isNot(contains('не удалось')));
      // Смена при этом сама ещё не открывается: «их нет» не утверждаем.
      expect(a.willOpen, isFalse);
    });

    test('без связи и без права — не открывать', () {
      expect(
        receptionAutoShift(
          cash: closedCash(fromCache: true),
          olderShifts: const <CashShift>[],
          canOpenShift: true,
        ).kind,
        AutoShiftKind.offline,
      );
      expect(
        receptionAutoShift(
          cash: closedCash(),
          olderShifts: const <CashShift>[],
          canOpenShift: false,
        ).kind,
        AutoShiftKind.noRight,
      );
    });

    test('смена открыта, касса неизвестна или не ведётся — открывать '
        'нечего', () {
      for (final cash in <CashAvailability>[
        CashAvailability(status: CashStatus.open, shift: kOpenShift),
        const CashAvailability(
          status: CashStatus.unknown,
          unknownReason: CashUnknownReason.offline,
        ),
        const CashAvailability.notUsed(),
      ]) {
        final a = receptionAutoShift(
          cash: cash,
          olderShifts: const <CashShift>[],
          canOpenShift: true,
        );
        expect(a.kind, AutoShiftKind.notNeeded, reason: '${cash.status}');
        expect(a.text, isNull);
      }
    });

    test('снэк: «Оплачено: сумма · талон № n», без талона № 0', () {
      expect(
        autoPaidText(amount: 800, queueNumber: 7),
        'Оплачено: 800 сом · талон № 7',
      );
      expect(autoPaidText(amount: 800, queueNumber: 0), 'Оплачено: 800 сом');
    });
  });

  group('Регистратура', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    Future<void> fill(WidgetTester tester) async {
      await pickReferral(tester, 'Консультация');
      await pickService(tester, 'Консультация гепатолога');
    }

    Finder mainButton() => find.byType(GradientButton);
    GradientButton button(WidgetTester tester) =>
        tester.widget<GradientButton>(mainButton());

    Future<void> press(WidgetTester tester) async {
      await tester.ensureVisible(mainButton());
      await tester.pumpAndSettle();
      await tester.tap(mainButton());
      await tester.pumpAndSettle();
    }

    Finder receiptDialog() => find.widgetWithText(AlertDialog, 'Чек');

    Widget app({
      Clinic? clinic,
      bool clinicGiven = false,
      AuthUser user = kRegistrarWithPay,
      required FakeVisits visits,
      required FakePayments payments,
      FakeRegisters? registers,
      CashAvailability? cash,
      List<CashShift> older = const <CashShift>[],
      FakeReceiptPrinter? printer,
    }) => receptionApp(
      user: user,
      clinic: clinicGiven
          ? clinic
          : testClinic(
              receptionPayment: kReceptionPayAtRegistration,
              receptionAutoPay: true,
            ),
      visits: visits,
      payments: payments,
      cash: cash,
      printer: printer,
      extraOverrides: <Override>[
        cashRegisterRepositoryProvider.overrideWithValue(
          registers ?? FakeRegisters(),
        ),
        staleOpenShiftsProvider.overrideWith(
          (ref) => Stream<List<CashShift>>.value(older),
        ),
      ],
    );

    testWidgets('флага нет (как у «Ибн Сина») — окно «Чек» открывается, как '
        'раньше', (tester) async {
      wide(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        app(
          clinicGiven: true,
          clinic: testClinic(receptionPayment: kReceptionPayAtRegistration),
          visits: FakeVisits(),
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(find.byKey(const Key('reception-auto-pay-note')), findsNothing);
      await press(tester);
      expect(payments.calls, hasLength(1));
      expect(receiptDialog(), findsOneWidget);
      expect(find.byKey(const Key('reception-auto-paid')), findsNothing);
    });

    testWidgets('флаг есть — окна «Чек» нет; снэк «Оплачено · талон» с '
        'кнопкой «Чек», которая открывает окно', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      final printer = FakeReceiptPrinter();
      await tester.pumpWidget(
        app(visits: visits, payments: payments, printer: printer),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      // До нажатия сказано, что окна не будет.
      expect(find.text(kAutoPayReceiptNote), findsOneWidget);
      expect(button(tester).label, kRegisterAndPayLabel);
      await press(tester);

      expect(visits.created, hasLength(1));
      final call = payments.calls.single;
      expect(call['visit_id'], 'v-new');
      expect(call['override_reason'], isNull);
      expect(receiptDialog(), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      // Автопечать на этом месте выключена — сама бумага не печатается.
      expect(printer.docs, isEmpty);
      expect(find.byKey(const Key('reception-auto-paid')), findsOneWidget);
      expect(find.text('Оплачено: 800 сом · талон № 7'), findsOneWidget);

      await tester.tap(find.widgetWithText(SnackBarAction, 'Чек'));
      await tester.pumpAndSettle();
      expect(receiptDialog(), findsOneWidget);
      expect(find.text('Печать чека'), findsOneWidget);
    });

    testWidgets('флаг есть и автопечать рабочего места — чек печатается сам, '
        'без окна', (tester) async {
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
      expect(receiptDialog(), findsNothing);
      expect(printer.docs, hasLength(1));
      expect(printer.docs.single.paymentId, 'p-attempt-1');
      expect(
        find.text('Оплачено: 800 сом · талон № 7 · чек отправлен на печать'),
        findsOneWidget,
      );
    });

    testWidgets('смена закрыта, пересчёт известен — открывается сама ровно с '
        'пересчётом, ДО записи, затем оплата; окон нет', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      final registers = FakeRegisters(
        // Смена — до записи приёма: при закрытой кассе правила его не
        // примут.
        onOpen: () {
          expect(visits.created, isEmpty);
          expect(payments.calls, isEmpty);
        },
      );
      await tester.pumpWidget(
        app(
          visits: visits,
          payments: payments,
          registers: registers,
          cash: closedCash(lastCounted: 12000),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      // До нажатия — словами, и кнопка не «Касса закрыта».
      expect(find.text(autoShiftWillOpenText(12000)), findsOneWidget);
      expect(find.text(kReceptionRegistrationClosed), findsNothing);
      expect(button(tester).label, kRegisterAndPayLabel);
      expect(button(tester).onPressed, isNotNull);
      await press(tester);

      expect(registers.openings, <num>[12000]);
      // Остаток равен пересчёту — причина не нужна и не придумывается.
      expect(registers.reasons, <String?>[null]);
      expect(visits.created, hasLength(1));
      expect(visits.created.single['override_reason'], isNull);
      expect(payments.calls.single['override_reason'], isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Оплачено: 800 сом · талон № 7'), findsOneWidget);
    });

    testWidgets('НОВЫЙ пациент при закрытой смене: дубли → смена → карта → '
        'приём → оплата (без смены правила не примут приём, а карта без '
        'приёма осталась бы висеть)', (tester) async {
      wide(tester);
      final steps = <String>[];
      final visits = FakeVisits();
      final payments = FakePayments();
      final registers = FakeRegisters(
        onOpen: () {
          steps.add('shift');
          expect(visits.created, isEmpty);
          expect(payments.calls, isEmpty);
        },
      );
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(
            receptionPayment: kReceptionPayAtRegistration,
            receptionAutoPay: true,
          ),
          visits: visits,
          payments: payments,
          cash: closedCash(lastCounted: 12000),
          prefill: null,
          extraOverrides: <Override>[
            cashRegisterRepositoryProvider.overrideWithValue(registers),
            staleOpenShiftsProvider.overrideWith(
              (ref) => Stream<List<CashShift>>.value(const <CashShift>[]),
            ),
            patientsRepositoryProvider.overrideWithValue(
              _OrderedPatients(steps),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Фамилия'),
        'Асанова',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Имя'),
        'Айгуль',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Дата рождения'),
        '15.03.1980',
      );
      await tester.pumpAndSettle();
      await fill(tester);
      await press(tester);

      expect(steps, <String>['duplicates', 'shift', 'patient']);
      expect(registers.openings, <num>[12000]);
      expect(visits.created, hasLength(1));
      expect(visits.created.single['patient_id'], 'pat-new');
      expect(payments.calls, hasLength(1));
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('держатель исключения при закрытой кассе — открывается '
        'смена, а не исключение «без смены»', (tester) async {
      wide(tester);
      const director = AuthUser(
        id: 'u1',
        email: 'd@c.kg',
        fullName: 'Директор',
        permissions: <String>[...kRegistrarPerms, 'cash.override'],
      );
      final visits = FakeVisits();
      final payments = FakePayments();
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          user: director,
          visits: visits,
          payments: payments,
          registers: registers,
          cash: closedCash(lastCounted: 3500, override: true),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      // Поля причины исключения нет — исключение не понадобится.
      expect(
        find.text('Причина записи и оплаты при закрытой кассе'),
        findsNothing,
      );
      await press(tester);
      expect(registers.openings, <num>[3500]);
      expect(visits.created.single['override_reason'], isNull);
      expect(payments.calls.single['override_reason'], isNull);
    });

    testWidgets('пересчёт неизвестен — смена сама не открывается, сказано '
        'почему, кнопка как раньше', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          visits: visits,
          payments: FakePayments(),
          registers: registers,
          cash: closedCash(lastCounted: null),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(
        find.textContaining('неизвестен остаток последнего пересчёта'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('reception-auto-shift')), findsNothing);
      expect(button(tester).label, kReceptionButtonCashClosed);
      expect(button(tester).onPressed, isNull);
      expect(registers.openings, isEmpty);
      expect(visits.created, isEmpty);
    });

    testWidgets('не закрыта смена прошлого дня — смена сама не открывается, '
        'день назван', (tester) async {
      wide(tester);
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          visits: FakeVisits(),
          payments: FakePayments(),
          registers: registers,
          cash: closedCash(),
          older: <CashShift>[kOldShift],
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(
        find.textContaining('не закрыта смена за 02.12.2026'),
        findsOneWidget,
      );
      expect(button(tester).label, kReceptionButtonCashClosed);
      expect(registers.openings, isEmpty);
    });

    testWidgets('смена не открылась — приём не записан, денег нет, причина '
        'словами', (tester) async {
      wide(tester);
      final visits = FakeVisits();
      final payments = FakePayments();
      const why =
          'Смену только что открыли на другом рабочем месте — '
          'работайте в ней.';
      await tester.pumpWidget(
        app(
          visits: visits,
          payments: payments,
          registers: FakeRegisters(error: const PaymentException(why)),
          cash: closedCash(),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      await press(tester);
      expect(visits.created, isEmpty);
      expect(payments.calls, isEmpty);
      expect(find.text(autoShiftFailedText(why)), findsOneWidget);
      expect(find.byKey(const Key('reception-auto-paid')), findsNothing);
    });

    testWidgets('документ клиники не загружен — как было: смена не '
        'открывается сама, слов о ней нет', (tester) async {
      wide(tester);
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          clinicGiven: true,
          clinic: null,
          visits: FakeVisits(),
          payments: FakePayments(),
          registers: registers,
          cash: closedCash(),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(find.byKey(const Key('reception-auto-shift')), findsNothing);
      expect(find.byKey(const Key('reception-auto-pay-note')), findsNothing);
      expect(button(tester).label, kReceptionButtonCashClosed);
      expect(registers.openings, isEmpty);
    });

    testWidgets('сотрудник без права принимать оплату — смена сама не '
        'открывается, сказано почему', (tester) async {
      wide(tester);
      // Видит кассу (payments.read), записывает приёмы, но денег не берёт.
      const noPay = AuthUser(
        id: 'u3',
        email: 'v@c.kg',
        fullName: 'Без оплаты',
        permissions: <String>[
          'patients.read',
          'patients.create',
          'visits.create',
          'visits.read',
          'visits.update',
          'payments.read',
          'services.read',
        ],
      );
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          user: noPay,
          visits: FakeVisits(),
          payments: FakePayments(),
          registers: registers,
          cash: closedCash(),
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(
        find.textContaining(
          'у вас нет права принимать оплату и открывать '
          'смену кассы',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('reception-auto-shift')), findsNothing);
      expect(find.byKey(const Key('reception-auto-pay-note')), findsNothing);
      expect(button(tester).label, kReceptionButtonCashClosed);
      expect(registers.openings, isEmpty);
    });

    testWidgets('документ ЧУЖОЙ клиники с флагом (владелец переключился) — '
        'как было', (tester) async {
      wide(tester);
      final registers = FakeRegisters();
      await tester.pumpWidget(
        app(
          clinicGiven: true,
          clinic: testClinic(
            id: 'other',
            receptionPayment: kReceptionPayAtRegistration,
            receptionAutoPay: true,
          ),
          visits: FakeVisits(),
          payments: FakePayments(),
          registers: registers,
          cash: closedCash(),
        ),
      );
      await tester.pumpAndSettle();
      expect(ClinicScope.current, kClinicId);
      await fill(tester);
      expect(find.byKey(const Key('reception-auto-shift')), findsNothing);
      expect(button(tester).label, kReceptionButtonCashClosed);
      expect(registers.openings, isEmpty);
    });

    testWidgets('режим «через кассу» флаг не включает: окно оплаты, как '
        'раньше', (tester) async {
      wide(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        app(
          clinicGiven: true,
          clinic: testClinic(receptionAutoPay: true),
          visits: FakeVisits(),
          payments: payments,
        ),
      );
      await tester.pumpAndSettle();
      await fill(tester);
      expect(find.byKey(const Key('reception-auto-pay-note')), findsNothing);
      await press(tester);
      // Окно выбора способа оплаты, как у любой клиники «через кассу».
      expect(find.text('Оплата приёма'), findsOneWidget);
      expect(payments.calls, isEmpty);
      expect(find.byKey(const Key('reception-auto-paid')), findsNothing);
    });
  });
}

/// Права Ресепшена из [kRegistrarWithPay] — для сотрудника с исключением.
const kRegistrarPerms = <String>[
  'patients.read',
  'patients.create',
  'visits.create',
  'visits.read',
  'visits.update',
  'payments.read',
  'payments.create',
  'services.read',
];
