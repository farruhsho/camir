import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/core/widgets/patient_search.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/patients/data/patients_repository.dart';
import 'package:cadmir/features/patients/domain/patient.dart';
import 'package:cadmir/features/patients/domain/patient_duplicates.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/payments/presentation/service_picker.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/referrals/domain/lab_price_list.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

// Интеграция фазы 1 «Ибн Сина» (docs/ibn_sina/PHASE1.md): то, что строили
// разные группы и что сходится только вместе.
//
//  * «Оплатить» в Журнале посещений кладёт посещение в
//    receptionPayVisitProvider — Регистратура обязана открыть окно оплаты.
//    Раньше намерение никто не забирал: кнопка без действия.
//  * Проверка дублей по ФИО и дате рождения (группа P) — в самой
//    Регистратуре, где заводят карты. Раньше там жил только телефон.
//  * Поиск по ПИН в общем окне поиска: «не найдено» по одному полю — не
//    «пациента нет», и «Новый пациент» по нему не предлагается.
//  * Пять анализов и оплата — 6 действий на НАСТОЯЩЕМ экране (1366×768,
//    1920×969), а не только в высоком окне теста.
//  * Форма документа посещения со строками — контракт с правилами.
//  * Дебиторка показывает посещение из строк сводкой и строками.

const _lab = ReferralKind(id: 'c1__lab', key: 'lab', name: kLabDirectionName);

/// Прайс «Зелёный Мир» (37 позиций) в порядке, в каком его отдаёт
/// репозиторий (`orderBy('name')`).
final List<ServiceItem> _labPrice = <ServiceItem>[
  for (final p in kLabPriceList)
    ServiceItem(
      id: 'lab-${p.code}',
      name: p.name,
      price: p.price,
      referral: 'lab',
      category: p.group,
      kind: 'analysis',
    ),
]..sort((a, b) => a.name.compareTo(b.name));

Clinic _ibnSina({String receptionPayment = kReceptionPayAtRegistration}) =>
    Clinic(
      id: kClinicId,
      name: 'Ибн Сина',
      type: 'hepatology',
      subtitle: 'Лаборатория',
      modules: kAllModules.toSet(),
      receptionPayment: receptionPayment,
    );

/// Тап, который не требует прокрутки: цель целиком на экране, а строка
/// прайса — ещё и в видимой части своего списка.
Future<void> _tapVisible(WidgetTester tester, Finder f, {Rect? within}) async {
  expect(f, findsOneWidget);
  final r = tester.getRect(f);
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  final screen = Offset.zero & size;
  expect(
    screen.contains(r.topLeft) && screen.contains(r.bottomRight),
    isTrue,
    reason: 'за краем экрана: $f, $r, экран $size',
  );
  if (within != null) {
    expect(
      within.contains(r.center),
      isTrue,
      reason: 'за прокруткой списка: $f, $r, список $within',
    );
  }
  await tester.tap(f);
  await tester.pumpAndSettle();
}

class _FakePatients implements PatientsRepository {
  _FakePatients({
    this.check = const DuplicateCheck(
      matches: <DuplicateMatch>[],
      gaps: <DuplicateGap>{},
      unindexed: 0,
    ),
    this.searchResult,
  });

  DuplicateCheck check;
  PatientSearchResult? searchResult;
  final drafts = <PatientDraft>[];
  final created = <Map<String, Object?>>[];

  @override
  Future<DuplicateCheck> checkDuplicates(PatientDraft draft) async {
    drafts.add(draft);
    return check;
  }

  @override
  Future<PatientSearchResult> search({
    required String query,
    int limit = 8,
  }) async =>
      searchResult ??
      const PatientSearchResult(
        items: <Patient>[],
        truncated: false,
        tooShort: false,
      );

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
    created.add(<String, Object?>{
      'last_name': lastName,
      'first_name': firstName,
      'birth_date': birthDate,
      'phone': phone,
      'duplicate_note': duplicateNote,
    });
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

/// Вчерашнее неоплаченное посещение из нескольких анализов — его журнал
/// передаёт Регистратуре.
Visit _yesterdayMulti() => const Visit(
  id: 'v-yday',
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceName: 'ОАК, Глюкоза крови',
  servicePrice: 500,
  status: kVisitAwaitingPayment,
  queueNumber: 3,
  day: '2026-12-03',
  registerId: 'reg1',
  items: <VisitItem>[
    VisitItem(serviceId: 'lab-К1', name: 'ОАК', price: 300),
    VisitItem(serviceId: 'lab-Б1', name: 'Глюкоза крови', price: 200),
  ],
);

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  useClinicScope();

  group('«Оплатить» из Журнала посещений', () {
    testWidgets('Регистратура открывает окно оплаты этого посещения и '
        'проводит ОДИН платёж строками', (tester) async {
      wide(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: FakeVisits(),
          payments: payments,
          kinds: const <ReferralKind>[_lab],
          services: _labPrice,
          prefill: null,
          payVisit: _yesterdayMulti(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsOneWidget);
      await tester.tap(find.text('Оплатить · ${formatMoney('500')}'));
      await tester.pumpAndSettle();
      final call = payments.calls.single;
      expect(call['visit_id'], 'v-yday');
      final lines = call['items']! as List<PaymentItem>;
      expect(lines.map((l) => l.serviceId), <String>['lab-К1', 'lab-Б1']);
      expect(lines.fold<num>(0, (s, l) => s + l.gross), 500);
    });

    testWidgets('«Цадмир»: вчерашний приём с одной услугой — та же оплата '
        'одной строкой', (tester) async {
      wide(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: FakeVisits(),
          payments: payments,
          prefill: null,
          payVisit: const Visit(
            id: 'v-old',
            patientId: 'pat1',
            mrn: '000777',
            patientName: 'Асанова Айгуль',
            birthYear: 1980,
            serviceId: 'svc-fib',
            serviceName: 'Фиброскан',
            servicePrice: 2500,
            status: kVisitAwaitingPayment,
            day: '2026-12-03',
            registerId: 'reg1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsOneWidget);
      await tester.tap(find.text('Оплатить · ${formatMoney('2500')}'));
      await tester.pumpAndSettle();
      final lines = payments.calls.single['items']! as List<PaymentItem>;
      expect(lines, hasLength(1));
      expect(lines.single.serviceId, 'svc-fib');
    });

    testWidgets('без права оплаты окно не открывается (как кнопки в очереди)', (
      tester,
    ) async {
      wide(tester);
      final payments = FakePayments();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarNoPay,
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: FakeVisits(),
          payments: payments,
          kinds: const <ReferralKind>[_lab],
          services: _labPrice,
          prefill: null,
          payVisit: _yesterdayMulti(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsNothing);
      expect(payments.calls, isEmpty);
    });
  });

  group('проверка дублей при регистрации нового пациента', () {
    Future<void> fillNewPatient(WidgetTester tester) async {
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
      await tester.enterText(
        find.byKey(const Key('service-picker-search')),
        'Глюкоза',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('service-pick-lab-Б1')));
      await tester.pumpAndSettle();
    }

    testWidgets('похожая карта по ФИО и дате — окно; «Это он» записывает на '
        'неё, новой карты нет', (tester) async {
      wide(tester);
      const twin = Patient(
        id: 'pat-twin',
        mrn: '000123',
        lastName: 'Асанова',
        firstName: 'Айгуль',
        birthYear: 1980,
      );
      final patients = _FakePatients(
        check: const DuplicateCheck(
          matches: <DuplicateMatch>[
            DuplicateMatch(twin, <DuplicateReason>{
              DuplicateReason.nameAndBirthYear,
            }),
          ],
          gaps: <DuplicateGap>{},
          unindexed: 0,
        ),
      );
      final visits = FakeVisits();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[_lab],
          services: _labPrice,
          prefill: null,
          extraOverrides: <Override>[
            patientsRepositoryProvider.overrideWithValue(patients),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await fillNewPatient(tester);
      await tester.tap(find.byType(GradientButton));
      // Кнопка крутит индикатор, пока открыто окно дублей: без settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Проверка шла по ФИО и дате рождения, а не только по телефону.
      expect(patients.drafts.single.lastName, 'Асанова');
      expect(patients.drafts.single.birthIso, '1980-03-15');
      expect(find.text('Похожая карта уже есть'), findsOneWidget);
      await tester.tap(find.text('Это он — записать на эту карту'));
      await tester.pumpAndSettle();
      expect(patients.created, isEmpty);
      expect(visits.created.single['patient_id'], 'pat-twin');
    });

    testWidgets('проверка чистая — окна нет, карта заводится', (tester) async {
      wide(tester);
      final patients = _FakePatients();
      final visits = FakeVisits();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[_lab],
          services: _labPrice,
          prefill: null,
          extraOverrides: <Override>[
            patientsRepositoryProvider.overrideWithValue(patients),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await fillNewPatient(tester);
      await tester.tap(find.byType(GradientButton));
      await tester.pumpAndSettle();
      expect(patients.drafts, hasLength(1));
      expect(find.text('Похожая карта уже есть'), findsNothing);
      expect(patients.created.single['duplicate_note'], isNull);
      expect(visits.created.single['patient_id'], 'pat-new');
    });

    testWidgets('проверка неполная — окно говорит, что проверено не всё; '
        '«Всё равно создать» пишет это в журнал', (tester) async {
      wide(tester);
      final patients = _FakePatients(
        check: const DuplicateCheck(
          matches: <DuplicateMatch>[],
          gaps: <DuplicateGap>{DuplicateGap.offline},
          unindexed: 0,
        ),
      );
      final visits = FakeVisits();
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: _ibnSina(receptionPayment: kReceptionPayCashier),
          visits: visits,
          payments: FakePayments(),
          kinds: const <ReferralKind>[_lab],
          services: _labPrice,
          prefill: null,
          extraOverrides: <Override>[
            patientsRepositoryProvider.overrideWithValue(patients),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await fillNewPatient(tester);
      await tester.tap(find.byType(GradientButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Проверка дублей неполная'), findsOneWidget);
      await tester.tap(find.text('Всё равно создать новую'));
      await tester.pumpAndSettle();
      expect(
        patients.created.single['duplicate_note'],
        contains('проверка дублей неполная'),
      );
      expect(visits.created, hasLength(1));
    });
  });

  group('поиск по ПИН в общем окне поиска', () {
    Widget app(_FakePatients patients, List<PatientPick?> out) => ProviderScope(
      overrides: <Override>[
        patientsRepositoryProvider.overrideWithValue(patients),
        unindexedCountProvider.overrideWith((ref) async => 0),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => out.add(await pickPatientOrNew(context)),
              child: const Text('искать'),
            ),
          ),
        ),
      ),
    );

    testWidgets('ПИН не найден — «карты с этим ПИН нет», без «Новый '
        'пациент»', (tester) async {
      final patients = _FakePatients(
        searchResult: const PatientSearchResult(
          items: <Patient>[],
          truncated: false,
          tooShort: false,
          byPin: true,
        ),
      );
      await tester.pumpWidget(app(patients, <PatientPick?>[]));
      await tester.tap(find.text('искать'));
      await tester.pumpAndSettle();
      expect(find.text('ФИО / № карты / телефон / ПИН'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '21503198000123');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.textContaining('Карты с этим ПИН нет'), findsOneWidget);
      expect(find.text('Ничего не найдено'), findsNothing);
      expect(find.text('Новый пациент'), findsNothing);
    });

    testWidgets('ФИО не найдено при полной картотеке — «Ничего не найдено» и '
        '«Новый пациент», как раньше', (tester) async {
      await tester.pumpWidget(app(_FakePatients(), <PatientPick?>[]));
      await tester.tap(find.text('искать'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Асанова');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Ничего не найдено'), findsOneWidget);
      expect(find.text('Новый пациент'), findsOneWidget);
    });
  });

  group('приёмка: 5 анализов и оплата — 6 действий на настоящем экране', () {
    for (final size in const <Size>[Size(1366, 768), Size(1920, 969)]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()}, прайс '
          '«Зелёный Мир» (37 позиций)', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final visits = FakeVisits();
        final payments = FakePayments();
        await tester.pumpWidget(
          receptionApp(
            user: kRegistrarWithPay,
            clinic: _ibnSina(),
            visits: visits,
            payments: payments,
            kinds: const <ReferralKind>[_lab],
            services: _labPrice,
          ),
        );
        await tester.pumpAndSettle();
        // Пациент выбран (намерение из карты) — дальше счёт действий.
        final list = tester.getRect(
          find.descendant(
            of: find.byType(ServicePickerList),
            matching: find.byType(ListView),
          ),
        );
        // Первые пять анализов в списке — без прокрутки и поиска.
        final rows = find.descendant(
          of: find.byType(ServicePickerList),
          matching: find.byType(ListTile),
        );
        final ids = <String>[];
        for (var i = 0; ids.length < 5; i++) {
          final key = tester.widget<ListTile>(rows.at(i)).key! as ValueKey;
          ids.add((key.value as String).replaceFirst('service-pick-', ''));
        }
        var actions = 0;
        for (final id in ids) {
          await _tapVisible(
            tester,
            find.byKey(Key('service-pick-$id')),
            within: list,
          );
          actions++;
        }
        final button = find.byType(GradientButton);
        expect(
          tester.widget<GradientButton>(button).label,
          kRegisterAndPayLabel,
        );
        await _tapVisible(tester, button);
        actions++;
        expect(actions, 6);
        final items = visits.created.single['items']! as List<VisitItem>;
        expect(items.map((i) => i.serviceId), ids);
        final lines = payments.calls.single['items']! as List<PaymentItem>;
        expect(lines, hasLength(5));
      });
    }
  });

  group('форма документа посещения — контракт с правилами (visitItemsOk)', () {
    const items = <VisitItem>[
      VisitItem(serviceId: 'lab-К1', name: 'ОАК', price: 300),
      VisitItem(
        serviceId: 'lab-Б1',
        name: 'Глюкоза крови',
        price: 200,
        qty: 2,
        referral: 'lab',
        referralName: kLabDirectionName,
        analysisTypeIds: <String>['glucose'],
      ),
    ];

    test('строки: итог в service_price, сводка в service_name, service_id '
        'нет', () {
      final m = visitContentFields(
        patientId: 'pat1',
        mrn: '000777',
        patientName: 'Асанова Айгуль',
        birthYear: 1980,
        items: items,
      );
      expect(m.containsKey('service_id'), isFalse);
      expect(m['service_price'], 700);
      final name = m['service_name'] as String;
      expect(name, 'ОАК, Глюкоза крови');
      expect(name.length, inInclusiveRange(1, 200));
      final list = m['items'] as List;
      expect(list, hasLength(2));
      expect(list.last, <String, dynamic>{
        'service_id': 'lab-Б1',
        'name': 'Глюкоза крови',
        'price': 200,
        'qty': 2,
        'referral': 'lab',
        'referral_name': kLabDirectionName,
        'analysis_type_ids': <String>['glucose'],
      });
      // Строки читаются обратно той же моделью.
      final back = Visit.fromMap(<String, dynamic>{
        ...m,
        'id': 'v1',
        'status': kVisitAwaitingPayment,
        'day': '2026-12-04',
      });
      expect(back.itemsTotal, 700);
      expect(back.itemsUnreadable, 0);
    });

    test('строки вместе с одной услугой — отказ: две правды о цене', () {
      expect(
        () => visitContentFields(
          mrn: '1',
          patientName: 'А',
          birthYear: 1980,
          serviceId: 'svc',
          items: items,
        ),
        throwsArgumentError,
      );
    });

    test('41 строка — отказ словами (правила примут не больше 40)', () {
      expect(
        () => visitContentFields(
          mrn: '1',
          patientName: 'А',
          birthYear: 1980,
          items: List<VisitItem>.filled(
            41,
            const VisitItem(serviceId: 's', name: 'ОАК', price: 1),
          ),
        ),
        throwsA(isA<VisitException>()),
      );
    });

    test('прежний приём «Цадмир» — без items, с service_id, как было', () {
      final m = visitContentFields(
        patientId: 'pat1',
        mrn: '000777',
        patientName: 'Асанова Айгуль',
        birthYear: 1980,
        referral: 'fibroscan',
        referralName: 'Фиброскан',
        serviceId: 'svc-fib',
        serviceName: 'Фиброскан',
        servicePrice: 2500,
      );
      expect(m.containsKey('items'), isFalse);
      expect(m['service_id'], 'svc-fib');
      expect(m['service_price'], 2500);
      expect(m['referral_name'], 'Фиброскан');
    });
  });

  group('дебиторка: посещение из нескольких услуг', () {
    final now = DateTime(2026, 11, 14, 12);
    final range = DateRange(DateTime(2026, 11, 10), DateTime(2026, 11, 14));

    ReportContext ctx(List<Visit> visits) {
      final input = LedgerInput(
        range: range,
        today: now,
        receivables: ReceivablesSnapshot(awaitingVisits: visits),
        staffNames: const <String, String>{'u1': 'Кассир'},
        clinicNames: const <String, String>{kClinicId: 'Ибн Сина'},
      );
      return ReportContext(
        ledger: FinanceLedger.compute(input),
        input: input,
        periodLabel: 'п',
        today: now,
        clinicLabel: 'Ибн Сина',
      );
    }

    test('сводкой в строке и каждой услугой в деталях; прежний приём — '
        'одной услугой', () {
      final multi = _yesterdayMulti().copyWithDay('2026-11-12');
      const single = Visit(
        id: 'v-old',
        patientId: 'pat2',
        mrn: '000778',
        patientName: 'Бакиров Бакыт',
        birthYear: 1970,
        serviceId: 'svc-fib',
        serviceName: 'Фиброскан',
        servicePrice: 2500,
        status: kVisitAwaitingPayment,
        day: '2026-11-12',
      );
      final data = buildReport(kReportReceivables, ctx(<Visit>[multi, single]));
      final rows = <String, dynamic>{for (final r in data.rows) r.id: r};
      final m = rows['visits/v-yday'];
      expect(m['services'], 'ОАК, Глюкоза крови');
      expect(m['due'], 500);
      final details = (m.details as List<(String, String)> Function())();
      final services = details.firstWhere((d) => d.$1 == 'Услуги').$2;
      expect(services, contains('ОАК'));
      expect(services, contains('Глюкоза крови'));
      expect(services.split('\n'), hasLength(2));
      final s = rows['visits/v-old'];
      expect(s['services'], 'Фиброскан');
      final sd = (s.details as List<(String, String)> Function())();
      expect(sd.firstWhere((d) => d.$1 == 'Услуга').$2, 'Фиброскан');
    });
  });
}

extension on Visit {
  Visit copyWithDay(String day) => Visit(
    id: id,
    patientId: patientId,
    mrn: mrn,
    patientName: patientName,
    birthYear: birthYear,
    serviceName: serviceName,
    servicePrice: servicePrice,
    status: status,
    queueNumber: queueNumber,
    day: day,
    registerId: registerId,
    items: items,
  );
}
