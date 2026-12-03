import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/domain/reception_lines.dart';
import 'package:cadmir/features/reception/domain/reception_referrals.dart';
import 'package:cadmir/features/reception/presentation/reception_cash_notice.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Фаза 1 «Ибн Сина»: форма нескольких услуг Регистратуры (модуль
// `lab_reception`, C1) и флаги кассы клиники (C6) — чистая логика.
//
// Главное, что держим: у «Цадмир (основная)» (модуля нет, флагов нет) всё
// как было — форма одной услуги, касса закрыта = запись закрыта, исключение
// «без смены» у держателя права есть.

Clinic _clinic({
  String id = 'c1',
  Set<String>? modules,
  bool cashOverrideAllowed = true,
  bool registerPriced = false,
}) => Clinic(
  id: id,
  name: 'Клиника',
  type: 'hepatology',
  subtitle: '',
  modules: modules ?? kAllModules.toSet(),
  cashOverrideAllowed: cashOverrideAllowed,
  registerPricedWhenCashClosed: registerPriced,
);

const _kinds = <ReferralKind>[
  ReferralKind(id: 'c1__lab', key: 'lab', name: 'Лаборатория'),
  ReferralKind(id: 'c1__cons', key: 'cons', name: 'Консультация'),
];

const _oak = ServiceItem(
  id: 's-oak',
  name: 'ОАК',
  price: 300,
  referral: 'lab',
  analysisTypeIds: <String>['t-oak'],
);
const _glu = ServiceItem(
  id: 's-glu',
  name: 'Глюкоза',
  price: 200,
  referral: 'lab',
);
const _cons = ServiceItem(
  id: 's-cons',
  name: 'Консультация',
  price: 800,
  referral: 'cons',
);
const _hidden = ServiceItem(
  id: 's-fib',
  name: 'Фиброскан',
  price: 2500,
  referral: 'fibroscan',
);
const _free = ServiceItem(id: 's-old', name: 'Без направления', price: 100);
const _noPrice = ServiceItem(
  id: 's-np',
  name: 'Без цены',
  price: null,
  referral: 'lab',
);

void main() {
  group('модуль «Несколько услуг в посещении» (C1)', () {
    test('в каталоге: рядом с «Регистратурой», требует её, по умолчанию '
        'выключен', () {
      final info = moduleInfo(kModLabReception)!;
      expect(kModLabReception, 'lab_reception');
      expect(info.label, 'Несколько услуг в посещении');
      expect(info.group, kGroupFront);
      expect(info.requires, <String>{kModReception});
      expect(info.hint, contains('несколько услуг'));
      expect(
        kAllModules.indexOf(kModLabReception),
        kAllModules.indexOf(kModReception) + 1,
      );
      expect(kModulesAddedInV2, isNot(contains(kModLabReception)));
      for (final t in kClinicTypes) {
        expect(t.modules, isNot(contains(kModLabReception)), reason: t.key);
      }
    });

    test('«Цадмир (основная)»: modules_v 2 без ключа — выключен', () {
      final live = Clinic.fromMap(<String, dynamic>{
        'id': 'default',
        'modules': <String>[
          for (final k in kAllModules)
            if (k != kModLabReception && k != kModKkm) k,
        ],
        'modules_v': 2,
      });
      expect(live.has(kModReception), isTrue);
      expect(live.has(kModLabReception), isFalse);
      // Старый список без modules_v — тоже выключен.
      final old = Clinic.fromMap(<String, dynamic>{
        'id': 'old',
        'modules': <String>[kModReception, kModPatients],
      });
      expect(old.has(kModLabReception), isFalse);
    });

    test('включает владелец; без «Регистратуры» не работает', () {
      final on = Clinic.fromMap(<String, dynamic>{
        'id': 'ibn',
        'modules': <String>[kModReception, kModLabReception],
        'modules_v': 2,
      });
      expect(on.has(kModLabReception), isTrue);
      final noReception = Clinic.fromMap(<String, dynamic>{
        'id': 'ibn',
        'modules': <String>[kModLabReception],
        'modules_v': 2,
      });
      expect(noReception.storedModules, contains(kModLabReception));
      expect(noReception.has(kModLabReception), isFalse);
    });

    test('форма — только у ЗАГРУЖЕННОЙ клиники сессии с модулем', () {
      final on = _clinic();
      final off = _clinic(
        modules: kAllModules.toSet()..remove(kModLabReception),
      );
      bool f(Clinic? c, {String? sid = 'c1', bool moduleOn = true}) =>
          labReceptionEnabled(
            clinic: c,
            sessionClinicId: sid,
            moduleOn: moduleOn,
          );
      expect(f(on), isTrue);
      // Клиника не загружена: moduleOnProvider отвечает «да», а форма —
      // прежняя (закрыто при неизвестности).
      expect(f(null), isFalse);
      // Загружен документ прежней клиники после переключения.
      expect(f(on, sid: 'other'), isFalse);
      expect(f(off), isFalse);
      expect(f(on, moduleOn: false), isFalse);
    });
  });

  group('флаги кассы клиники (C6)', () {
    test('нет полей — как было: исключение есть, платной записи без смены '
        'нет', () {
      final c = Clinic.fromMap(<String, dynamic>{'id': 'default'});
      expect(c.cashOverrideAllowed, isTrue);
      expect(c.registerPricedWhenCashClosed, isFalse);
    });

    test('только явные значения меняют поведение — как в правилах', () {
      Clinic of(Object? a, Object? b) => Clinic.fromMap(<String, dynamic>{
        'id': 'x',
        'cash_override_allowed': a,
        'register_priced_when_cash_closed': b,
      });
      expect(of(false, true).cashOverrideAllowed, isFalse);
      expect(of(false, true).registerPricedWhenCashClosed, isTrue);
      // Мусор в документе: правила читают `!= false` и `== true`.
      expect(of('false', 'true').cashOverrideAllowed, isTrue);
      expect(of('false', 'true').registerPricedWhenCashClosed, isFalse);
      expect(of(null, null).cashOverrideAllowed, isTrue);
    });

    test('флаг платной записи — только у загруженной клиники сессии', () {
      final c = _clinic(registerPriced: true);
      expect(
        registerPricedWhenCashClosedFor(clinic: c, sessionClinicId: 'c1'),
        isTrue,
      );
      expect(
        registerPricedWhenCashClosedFor(clinic: c, sessionClinicId: 'c2'),
        isFalse,
      );
      expect(
        registerPricedWhenCashClosedFor(clinic: null, sessionClinicId: 'c1'),
        isFalse,
      );
    });

    group('исключение «без смены» выключено клиникой', () {
      CashAvailability resolve({required bool allowed, bool open = false}) =>
          resolveCashAvailability(
            moduleOn: true,
            signedIn: true,
            canRead: true,
            canOverride: true,
            clinicAllowsOverride: allowed,
            registerLoaded: true,
            register: const CashRegister(id: 'c1__main', clinicId: 'c1'),
            shiftLoaded: true,
          );

      test('без флага — у держателя права исключение, как было', () {
        final a = resolve(allowed: true);
        expect(a.status, CashStatus.closedWithOverride);
        expect(a.canOverride, isTrue);
        expect(a.overrideOffByClinic, isFalse);
        expect(paymentGate(a), ReceptionCashGate.needsOverride);
      });

      test('флаг false — касса просто закрыта, и это сказано словами', () {
        final a = resolve(allowed: false);
        expect(a.status, CashStatus.closed);
        expect(a.canOverride, isFalse);
        expect(a.requiresOverrideReason, isFalse);
        expect(a.overrideOffByClinic, isTrue);
        expect(a.explanation, contains(kCashOverrideOffByClinic));
        expect(paymentGate(a), ReceptionCashGate.blocked);
        // Регистратура: плашка у кнопки и над очередью объясняет.
        expect(
          ReceptionCashNotice.textFor(a, ReceptionCashPlace.registration),
          contains(kCashOverrideOffByClinic),
        );
        expect(
          ReceptionCashNotice.textFor(a, ReceptionCashPlace.queue),
          contains(kCashOverrideOffByClinic),
        );
        // Касса: шапка тоже.
        final h = cashHeaderText(
          a,
          now: DateTime.now(),
          reach: cashOverrideReach(
            hasOverride: a.canOverride,
            can: (_) => true,
          ),
        );
        expect(h.lines, contains(kCashOverrideOffByClinic));
      });

      test('у сотрудника без права — флаг ни о чём не говорит', () {
        final a = resolveCashAvailability(
          moduleOn: true,
          signedIn: true,
          canRead: true,
          canOverride: false,
          clinicAllowsOverride: false,
          registerLoaded: true,
          shiftLoaded: true,
        );
        expect(a.status, CashStatus.closed);
        expect(a.overrideOffByClinic, isFalse);
        expect(a.explanation, isNot(contains(kCashOverrideOffByClinic)));
      });
    });

    test('провайдер кассы читает флаг клиники СЕССИИ', () async {
      const director = AuthUser(
        id: 'd1',
        email: 'd@c.kg',
        fullName: 'Директор',
        permissions: <String>['payments.read', 'cash.override'],
      );
      Future<CashAvailability> availability(Clinic clinic) async {
        final container = ProviderContainer(
          overrides: <Override>[
            authControllerProvider.overrideWith(() => _FakeAuth(director)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(clinic),
            ),
            cashRegisterProvider.overrideWith(
              (ref) => Stream<RegisterSnapshot>.value(
                const RegisterSnapshot(
                  register: CashRegister(id: 'c1__main', clinicId: 'c1'),
                ),
              ),
            ),
            currentShiftProvider.overrideWith(
              (ref) =>
                  Stream<OpenShiftSnapshot>.value(const OpenShiftSnapshot()),
            ),
          ],
        );
        addTearDown(container.dispose);
        final subs = <ProviderSubscription<Object?>>[
          container.listen(currentClinicProvider, (_, _) {}),
          container.listen(cashRegisterProvider, (_, _) {}),
          container.listen(currentShiftProvider, (_, _) {}),
        ];
        await container.read(currentClinicProvider.future);
        await container.read(cashRegisterProvider.future);
        await container.read(currentShiftProvider.future);
        final a = container.read(cashAvailabilityProvider);
        for (final s in subs) {
          s.close();
        }
        return a;
      }

      ClinicScope.current = 'c1';
      addTearDown(ClinicScope.clear);
      expect(
        (await availability(_clinic())).status,
        CashStatus.closedWithOverride,
      );
      final off = await availability(_clinic(cashOverrideAllowed: false));
      expect(off.status, CashStatus.closed);
      expect(off.overrideOffByClinic, isTrue);
      // Документ ЧУЖОЙ клиники (переключение не догрузилось) за текущую не
      // решает — как было.
      expect(
        (await availability(
          _clinic(id: 'c2', cashOverrideAllowed: false),
        )).status,
        CashStatus.closedWithOverride,
      );
    });
  });

  group('запись при закрытой кассе с флагом клиники', () {
    const closed = CashAvailability(status: CashStatus.closed);
    const override = CashAvailability(
      status: CashStatus.closedWithOverride,
      canOverride: true,
    );
    const open = CashAvailability(status: CashStatus.open);

    test('без флага — как было', () {
      expect(
        registrationGate(paymentsOn: true, servicePrice: 900, cash: closed),
        ReceptionCashGate.blocked,
      );
      expect(
        registrationGate(paymentsOn: true, servicePrice: 900, cash: override),
        ReceptionCashGate.needsOverride,
      );
      expect(
        registrationFormGate(paymentsOn: true, cash: closed),
        paymentGate(closed),
      );
      expect(
        registrationFormGate(paymentsOn: true, cash: override),
        paymentGate(override),
      );
    });

    test('с флагом — записать без оплаты; открытая касса — как обычно', () {
      for (final c in <CashAvailability>[closed, override]) {
        expect(
          registrationGate(
            paymentsOn: true,
            servicePrice: 900,
            cash: c,
            registerPricedWhenCashClosed: true,
          ),
          ReceptionCashGate.registerOnly,
        );
        expect(
          registrationFormGate(
            paymentsOn: true,
            cash: c,
            registerPricedWhenCashClosed: true,
          ),
          ReceptionCashGate.registerOnly,
        );
        // Оплата при этом закрыта — флаг про запись, а не про деньги.
        expect(paymentGate(c), isNot(ReceptionCashGate.allowed));
      }
      expect(
        registrationGate(
          paymentsOn: true,
          servicePrice: 900,
          cash: open,
          registerPricedWhenCashClosed: true,
        ),
        ReceptionCashGate.allowed,
      );
      expect(
        ReceptionCashNotice.textFor(
          closed,
          ReceptionCashPlace.registration,
          registerPricedWhenCashClosed: true,
        ),
        kReceptionRegistrationWithoutPayment,
      );
      // Над очередью — про оплату, она закрыта.
      expect(
        ReceptionCashNotice.textFor(
          closed,
          ReceptionCashPlace.queue,
          registerPricedWhenCashClosed: true,
        ),
        kReceptionPaymentClosed,
      );
    });
  });

  group('строки формы', () {
    final selectable = _kinds;

    test('услуги для выбора: по направлениям справочника, затем «Без '
        'направления»; услуги скрытых направлений не предлагаются', () {
      final catalog = <ServiceItem>[_free, _cons, _hidden, _oak, _glu];
      final offered = receptionLineCatalog(catalog, selectable);
      expect(offered.map((s) => s.id), <String>[
        's-oak',
        's-glu',
        's-cons',
        's-old',
      ]);
      expect(receptionLineGroup(_oak, selectable), 'Лаборатория');
      expect(receptionLineGroup(_free, selectable), kServicesWithoutReferral);
      // Направлений для выбора нет — весь прайс, без групп (как в форме
      // одной услуги).
      expect(receptionLineCatalog(catalog, const <ReferralKind>[]), catalog);
      expect(receptionLineGroup(_oak, const <ReferralKind>[]), isNull);
    });

    test(
      'итог — по нынешнему прайсу; без цены или без услуги — неизвестен',
      () {
        final lines = <ReceptionLine>[
          const ReceptionLine(_oak),
          const ReceptionLine(_glu, qty: 3),
        ];
        expect(receptionLinesTotal(lines, <ServiceItem>[_oak, _glu]), 900);
        // Цену поправили, пока форма открыта, — итог новый.
        const glu2 = ServiceItem(
          id: 's-glu',
          name: 'Глюкоза',
          price: 250,
          referral: 'lab',
        );
        expect(receptionLinesTotal(lines, <ServiceItem>[_oak, glu2]), 1050);
        expect(receptionLinesTotal(lines, <ServiceItem>[_oak]), isNull);
        expect(
          receptionLinesTotal(
            <ReceptionLine>[const ReceptionLine(_noPrice)],
            <ServiceItem>[_noPrice],
          ),
          isNull,
        );
        expect(
          receptionLinesTotal(const <ReceptionLine>[], <ServiceItem>[_oak]),
          isNull,
        );
      },
    );

    test('что мешает записать — словами', () {
      final catalog = <ServiceItem>[_oak, _glu, _noPrice];
      expect(
        receptionLinesProblem(const <ReceptionLine>[], catalog),
        'Выберите хотя бы одну услугу',
      );
      expect(
        receptionLinesProblem(<ReceptionLine>[
          const ReceptionLine(_cons),
        ], catalog),
        contains('больше нет в прайсе'),
      );
      expect(
        receptionLinesProblem(<ReceptionLine>[
          const ReceptionLine(_noPrice),
        ], catalog),
        contains(kServiceNoPrice),
      );
      expect(
        receptionLinesProblem(<ReceptionLine>[
          const ReceptionLine(_oak, qty: 100),
        ], catalog),
        contains('от 1 до 99'),
      );
      expect(
        receptionLinesProblem(
          <ReceptionLine>[
            for (var i = 0; i < 41; i++)
              ReceptionLine(ServiceItem(id: 's$i', name: 'У$i', price: 1)),
          ],
          <ServiceItem>[
            for (var i = 0; i < 41; i++)
              ServiceItem(id: 's$i', name: 'У$i', price: 1),
          ],
        ),
        contains('не больше 40'),
      );
      expect(
        receptionLinesProblem(<ReceptionLine>[
          const ReceptionLine(_oak),
          const ReceptionLine(_glu, qty: 2),
        ], catalog),
        isNull,
      );
    });

    test('строки посещения: нынешние цена и название, снимок направления, '
        'виды анализов', () {
      final items = buildVisitItems(
        <ReceptionLine>[
          const ReceptionLine(_oak, qty: 2),
          const ReceptionLine(_free),
        ],
        <ServiceItem>[_oak, _free],
        _kinds,
      );
      expect(items, hasLength(2));
      expect(items[0].serviceId, 's-oak');
      expect(items[0].price, 300);
      expect(items[0].qty, 2);
      expect(items[0].referral, 'lab');
      expect(items[0].referralName, 'Лаборатория');
      expect(items[0].analysisTypeIds, <String>['t-oak']);
      expect(items[1].referral, isNull);
      expect(items[1].referralName, isNull);
      expect(
        () => buildVisitItems(
          <ReceptionLine>[const ReceptionLine(_noPrice)],
          <ServiceItem>[_noPrice],
          _kinds,
        ),
        throwsStateError,
      );
    });

    test('направление посещения — общее у всех строк, иначе нет', () {
      expect(commonReferral(const <ReceptionLine>[]), isNull);
      expect(
        commonReferral(<ReceptionLine>[
          const ReceptionLine(_oak),
          const ReceptionLine(_glu),
        ]),
        'lab',
      );
      expect(
        commonReferral(<ReceptionLine>[
          const ReceptionLine(_oak),
          const ReceptionLine(_cons),
        ]),
        isNull,
      );
      expect(
        commonReferral(<ReceptionLine>[
          const ReceptionLine(_oak),
          const ReceptionLine(_free),
        ]),
        isNull,
      );
    });
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}
