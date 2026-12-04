// Общие подмены для тестов Регистратуры r8_reception_*: направления из
// справочника клиники, услуги по направлениям и оплата при регистрации.
//
// Firestore в тестах нет — репозитории подменяются целиком, а форма
// заполняется так, как это делает регистратор: пациент из картотеки
// (намерение «записать на приём»), направление, услуга.

import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/navigation/patient_intents.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/widgets/pay_method_selector.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/cabinets/data/cabinets_repository.dart';
import 'package:cadmir/features/cabinets/domain/cabinet.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/orders/domain/visit_lab_orders.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/payments/presentation/receipt_print.dart';
import 'package:cadmir/features/reception/presentation/reception_screen.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p7_receipt_fakes.dart';

class FakeAuth extends AuthController {
  FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

/// Регистратор с правом принимать оплату (Ресепшен).
const kRegistrarWithPay = AuthUser(
  id: 'u1',
  email: 'r@c.kg',
  fullName: 'Ресепшен',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'visits.create',
    'visits.read',
    'visits.update',
    'payments.read',
    'payments.create',
    'services.read',
  ],
);

/// Регистратор БЕЗ права принимать оплату.
const kRegistrarNoPay = AuthUser(
  id: 'u2',
  email: 'n@c.kg',
  fullName: 'Регистратор',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'visits.create',
    'visits.read',
    'visits.update',
    'services.read',
  ],
);

const kClinicId = 'c1';

final kToday = DateRange.iso(DateTime.now());

/// Клиника теста. По умолчанию — как «Цадмир (основная)» в проде: все
/// модули, КРОМЕ «Несколько услуг в посещении» ([kModLabReception]) и
/// «Лабораторного процесса» ([kModLabWorkflow]) — у неё они выключены, и
/// Регистратура обязана остаться прежней (без назначений в лабораторию).
Clinic testClinic({
  String receptionPayment = kReceptionPayCashier,
  Set<String>? modules,
  bool cashOverrideAllowed = true,
  bool registerPricedWhenCashClosed = false,
  bool receptionAutoPay = false,
  String id = kClinicId,
}) => Clinic(
  id: id,
  name: 'Цадмир',
  type: 'hepatology',
  subtitle: 'Гепатология',
  modules:
      modules ??
      (kAllModules.toSet()
        ..remove(kModLabReception)
        ..remove(kModLabWorkflow)),
  receptionPayment: receptionPayment,
  cashOverrideAllowed: cashOverrideAllowed,
  registerPricedWhenCashClosed: registerPricedWhenCashClosed,
  receptionAutoPay: receptionAutoPay,
);

const kPatient = Patient(
  id: 'pat1',
  mrn: '000777',
  lastName: 'Асанова',
  firstName: 'Айгуль',
  birthYear: 1980,
  referral: 'analyses',
);

/// Справочник направлений: стандартный набор, «сохранённый» клиникой.
List<ReferralKind> savedStandardKinds() => <ReferralKind>[
  for (final k in kStandardReferralKinds)
    k.copyWith(id: '${kClinicId}__${k.key}'),
];

/// Прайс: услуги по направлениям, одна «без направления» и одна без цены.
const kServices = <ServiceItem>[
  ServiceItem(
    id: 's-fibro',
    name: 'Фиброскан печени',
    price: 2500,
    referral: 'fibroscan',
  ),
  ServiceItem(
    id: 's-vac',
    name: 'Прививка от гепатита B',
    price: 900,
    referral: 'vaccination',
  ),
  ServiceItem(
    id: 's-vac2',
    name: 'Прививка без цены',
    price: null,
    referral: 'vaccination',
  ),
  ServiceItem(id: 's-old', name: 'Консультация гепатолога', price: 800),
];

/// Приёмы без Firestore: [create] запоминает, что записано.
class FakeVisits implements VisitRepository {
  FakeVisits({this.queueNumber = 7});

  final int queueNumber;
  final created = <Map<String, Object?>>[];
  Visit? last;

  @override
  Future<Visit> create({
    String? patientId,
    required String mrn,
    required String patientName,
    required int birthYear,
    String? phone,
    String? referral,
    String? referralName,
    String? serviceId,
    String? serviceName,
    num? servicePrice,
    String? note,
    String? overrideReason,
    List<VisitItem>? items,
    List<LabOrderDraft>? labOrders,
  }) async {
    // Как настоящий репозиторий: у посещения со строками цену и сводку
    // считает create(), вызывающий их не передаёт.
    if (items != null) {
      expect(serviceId, isNull);
      expect(serviceName, isNull);
      expect(servicePrice, isNull);
      servicePrice = visitItemsTotal(items);
      serviceName = visitItemsSummary(items);
    }
    created.add(<String, Object?>{
      'patient_id': patientId,
      'referral': referral,
      'referral_name': referralName,
      'service_id': serviceId,
      'service_name': serviceName,
      'service_price': servicePrice,
      'override_reason': overrideReason,
      'items': items,
      // Назначения в лабораторию (фаза 3): `null` — их не передали вовсе,
      // как у клиники без «Лабораторного процесса».
      'lab_orders': labOrders,
    });
    return last = Visit(
      id: 'v-new',
      patientId: patientId,
      mrn: mrn,
      patientName: patientName,
      birthYear: birthYear,
      referral: referral,
      referralName: referralName,
      serviceId: serviceId,
      serviceName: serviceName,
      servicePrice: servicePrice,
      status: kVisitAwaitingPayment,
      queueNumber: queueNumber,
      day: kToday,
      registerId: 'reg1',
      items: items,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Платежи без Firestore. [error] — бросить при проведении.
class FakePayments implements PaymentsRepository {
  FakePayments({this.error});

  Object? error;
  final calls = <Map<String, Object?>>[];
  var _n = 0;

  @override
  String newPaymentId() => 'p-attempt-${++_n}';

  @override
  Future<Payment> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    required String method,
    Map<String, num>? splits,
    String? note,
    String? fiscalNumber,
    String? discountReason,
    String? invoiceId,
    String? paymentId,
    String? overrideReason,
    void Function(Object error)? onRejectedLater,
    VisitDebt? visitDebt,
  }) async {
    calls.add(<String, Object?>{
      'visit_id': visitId,
      'payment_id': paymentId,
      'method': method,
      'items': items,
      'override_reason': overrideReason,
    });
    final e = error;
    if (e != null) throw e;
    return Payment(
      id: paymentId ?? 'p-new',
      patientName: patientName,
      mrn: mrn,
      visitId: visitId,
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: method,
      status: kPayPaid,
      day: kToday,
      createdBy: 'u1',
      createdAt: DateTime.now(),
    );
  }

  @override
  Future<Payment?> byId(String id, {bool fromServer = false}) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final kOpenShift = CashShift(
  id: 's1',
  day: kToday,
  openingAmount: 0,
  openedAt: DateTime.now().subtract(const Duration(hours: 1)),
  openedBy: 'u1',
  status: kShiftOpen,
);

/// Регистратура с подменами. [kinds] `null` — справочник не загрузился.
Widget receptionApp({
  required AuthUser user,
  required Clinic? clinic,
  required FakeVisits visits,
  required FakePayments payments,
  List<ReferralKind>? kinds,
  Object? kindsError,
  bool kindsFromCache = false,
  List<ServiceItem> services = kServices,
  Patient? prefill = kPatient,
  FakeReceiptPrinter? printer,
  CashAvailability? cash,
  String lastMethod = kPayCash,
  List<StaffMember> specialists = const <StaffMember>[],
  List<Visit> queue = const <Visit>[],
  Visit? payVisit,
  List<Override> extraOverrides = const <Override>[],
}) {
  final all = kinds ?? savedStandardKinds();
  return ProviderScope(
    overrides: <Override>[
      authControllerProvider.overrideWith(() => FakeAuth(user)),
      currentClinicProvider.overrideWith(
        (ref) => Stream<Clinic?>.value(clinic),
      ),
      cashAvailabilityProvider.overrideWithValue(
        cash ?? CashAvailability(status: CashStatus.open, shift: kOpenShift),
      ),
      todayVisitsProvider.overrideWith(
        (ref) => Stream<List<Visit>>.value(queue),
      ),
      activeServicesProvider.overrideWith((ref) async => services),
      allReferralKindsProvider.overrideWith((ref) async {
        if (kindsError != null) throw kindsError;
        return ReferralKindsLoad(
          kinds: all,
          standardFallback: kinds == null,
          fromCache: kindsFromCache,
        );
      }),
      activeReferralKindsProvider.overrideWith((ref) async {
        if (kindsError != null) throw kindsError;
        return <ReferralKind>[
          for (final k in all)
            if (k.active) k,
        ];
      }),
      cabinetsProvider.overrideWith((ref) async => const <Cabinet>[]),
      specialistsProvider.overrideWith((ref) async => specialists),
      visitRepositoryProvider.overrideWithValue(visits),
      paymentsRepositoryProvider.overrideWithValue(payments),
      lastPayMethodProvider.overrideWith((ref) => lastMethod),
      receptionPrefillProvider.overrideWith((ref) => prefill),
      // «Оплатить» из Журнала посещений — посещение для окна оплаты.
      receptionPayVisitProvider.overrideWith((ref) => payVisit),
      ...extraOverrides,
      receiptPrinterProvider.overrideWithValue(printer ?? FakeReceiptPrinter()),
      workstationPrefsProvider.overrideWithValue(WorkstationPrefs()),
      pdfBrandProvider.overrideWithValue(PdfBrand.fallback),
    ],
    child: MaterialApp(
      theme: KozTheme.light(),
      home: const Scaffold(body: ReceptionScreen()),
    ),
  );
}

/// Настоящие шрифты: тестовый рисует каждую букву квадратом в кегль и
/// переполняет всё подряд, а проверять надо ширину, которую увидит
/// регистратор.
Future<void> loadRealFonts() async {
  Future<ByteData> read(String path) async {
    final bytes = await File(path).readAsBytes();
    return ByteData.view(bytes.buffer);
  }

  await (FontLoader(
    AppTypography.golos,
  )..addFont(read('fonts/GolosText.ttf'))).load();
  await (FontLoader(
    AppTypography.manrope,
  )..addFont(read('fonts/Manrope.ttf'))).load();
}

/// Широкое окно (форма и очередь двумя колонками).
void wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Клиника сессии — для провайдеров модулей и режима оплаты.
void useClinicScope() {
  setUp(() => ClinicScope.current = kClinicId);
  tearDown(ClinicScope.clear);
}

/// Выбирает направление [name] в выпадашке «Направление».
Future<void> pickReferral(WidgetTester tester, String name) async {
  final field = find.byWidgetPredicate(
    (w) => w is DropdownButtonFormField<String>,
  );
  await tester.ensureVisible(field.first);
  await tester.tap(field.first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(name).last);
  await tester.pumpAndSettle();
}

/// Открывает меню «Услуга».
Future<void> openServiceMenu(WidgetTester tester) async {
  final menu = find.byType(DropdownMenu<String>);
  await tester.ensureVisible(menu);
  await tester.tap(menu);
  await tester.pumpAndSettle();
}

/// Выбирает услугу [name] в меню «Услуга».
Future<void> pickService(WidgetTester tester, String name) async {
  await openServiceMenu(tester);
  await tester.tap(find.text(name).last);
  await tester.pumpAndSettle();
}

/// Пункт меню услуг с подписью [label] (полная подпись «имя · цена»).
DropdownMenuEntry<String>? serviceEntry(WidgetTester tester, String value) {
  final menu = tester.widget<DropdownMenu<String>>(
    find.byType(DropdownMenu<String>),
  );
  for (final e in menu.dropdownMenuEntries) {
    if (e.value == value) return e;
  }
  return null;
}
