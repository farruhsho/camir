import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/service_kpi_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/referrals/data/referral_kinds_repository.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран: «Доходы → По направлениям» читает прайс и направления ЛЕНИВО —
/// только когда выбран этот разрез, только прайс (не нормы, не склад, не
/// ставки), — и без права на прайс говорит это словами, а не рисует нули.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _Reader implements ServiceKpiReader {
  final List<String> asked = <String>[];

  @override
  Future<List<KpiDoc>> query(
    String collection,
    String clinicId,
    int limit,
  ) async {
    asked.add('$collection@$clinicId');
    if (collection != 'services') return const <KpiDoc>[];
    return const <KpiDoc>[
      (
        id: 'fib',
        data: <String, dynamic>{'name': 'Фиброскан', 'referral': 'fibroscan'},
      ),
    ];
  }
}

FinanceLoad _load({DateRange? over, DateTime? at, num price = 2500}) {
  final now = at ?? DateTime.now();
  final range = over ?? PeriodSelection.of(PeriodPreset.thisMonth).range;
  final day = DateRange.iso(now);
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(<RawDoc>[
      (
        id: 'p1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'patient_id': 'pt1',
          'patient_name': 'Иванова Анна',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'service': 'Фиброскан',
              'service_id': 'fib',
              'price': price,
              'qty': 1,
            },
          ],
          'total': price,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'created_by': 'u1',
          'created_at': now,
        },
      ),
    ]),
    receivables: const ReceivablesRaw(invoices: RawSection.empty),
  );
  return mergeClinicLoads(
    <ClinicLoad>[buildClinicLoad(raw, range: range, today: now)],
    range: range,
    today: now,
  );
}

Widget _app(AuthUser user, _Reader reader, {FinanceLedger? previous}) {
  final load = _load();
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(user)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => previous),
      serviceKpiReaderProvider.overrideWithValue(reader),
      allReferralKindsProvider.overrideWith(
        (ref) async => const ReferralKindsLoad(
          kinds: <ReferralKind>[
            ReferralKind(
              id: 'c1__fibroscan',
              key: 'fibroscan',
              name: 'Эластография',
            ),
          ],
          standardFallback: false,
        ),
      ),
    ],
    child: const MaterialApp(home: Scaffold(body: FinanceReportsTab())),
  );
}

const AuthUser _director = AuthUser(
  id: 'u1',
  email: 'd@c.kg',
  fullName: 'Директор',
  // Как у роли «Директор»: dashboard.view открыл бы и ставки врачей
  // (`staff`), если бы разрез читал источники отчёта 15 целиком.
  permissions: <String>[
    'finance.view',
    'dashboard.view',
    'services.read',
    'payments.read',
  ],
);

const AuthUser _noPrice = AuthUser(
  id: 'u2',
  email: 'a@c.kg',
  fullName: 'Без прайса',
  permissions: <String>['finance.view', 'payments.read'],
);

Future<void> _openByDirection(WidgetTester tester) async {
  await tester.tap(find.text('Доходы'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Разрез: По дням'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.widgetWithText(CheckedPopupMenuItem<String>, 'По направлениям'),
  );
  await tester.pumpAndSettle();
  expect(find.text('Разрез: По направлениям'), findsOneWidget);
}

void main() {
  setUp(() => ClinicScope.current = 'c1');
  tearDown(() => ClinicScope.current = null);

  void wide(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('прайс читается только при выборе разреза — и только прайс', (
    tester,
  ) async {
    wide(tester);
    final reader = _Reader();
    await tester.pumpWidget(_app(_director, reader));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Доходы'));
    await tester.pumpAndSettle();
    // «По дням» прайс не нужен — его и не читали.
    expect(reader.asked, isEmpty);
    await tester.tap(find.text('Разрез: По дням'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'По направлениям'),
    );
    await tester.pumpAndSettle();
    expect(reader.asked, <String>['services@c1']);
    // Строка — направление услуги с названием из справочника клиники.
    expect(find.text('Эластография'), findsWidgets);
    expect(find.text('Начислено по направлениям'), findsWidgets);
    expect(find.text('Направление'), findsWidgets);
  });

  testWidgets('сравнение с прошлым периодом считается с прайсом, а не с '
      'пустым разрезом первого кадра', (tester) async {
    // Разрез не ждёт прайс: на первом кадре направлений ещё нет, и прежде
    // сравнение, посчитанное тогда (прошлый период — ноль «Начислено»),
    // оставалось в кэше: «↑ +2 500 сом» вместо «+1 500 сом».
    wide(tester);
    final sel = PeriodSelection.of(PeriodPreset.thisMonth);
    final prevRange = sel.previous.normalized();
    final previous = _load(
      over: prevRange,
      at: prevRange.from,
      price: 1000,
    ).compute();
    await tester.pumpWidget(_app(_director, _Reader(), previous: previous));
    await tester.pumpAndSettle();
    await _openByDirection(tester);
    expect(find.textContaining('+1 500 сом'), findsWidgets);
    expect(find.textContaining('+2 500 сом'), findsNothing);
  });

  testWidgets('без права на прайс — словами, без строк и без запроса', (
    tester,
  ) async {
    wide(tester);
    final reader = _Reader();
    await tester.pumpWidget(_app(_noPrice, reader));
    await tester.pumpAndSettle();
    await _openByDirection(tester);
    expect(reader.asked, isEmpty);
    expect(find.textContaining('прайс скрыт правами'), findsWidgets);
    expect(find.text('Эластография'), findsNothing);
  });
}
