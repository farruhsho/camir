import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/application/kkm_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/kkm_repository.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/kkm_shift.dart';
import 'package:cadmir/features/finance/presentation/finance_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Каркас «Финансов» на телефоне и на широком экране: вкладки по правам,
/// полоса периода, состояния — без Firebase (провайдеры подменены данными,
/// собранными чистым загрузчиком).
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

FinanceLoad _load({bool failedExpenses = false}) {
  final now = DateTime.now();
  final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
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
            <String, dynamic>{'service': 'Фиброскан', 'price': 2500, 'qty': 1},
          ],
          'total': 2500,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'created_by': 'u1',
          'created_at': now,
        },
      ),
    ]),
    expenses: failedExpenses
        ? const RawSection.failed('нет связи')
        : RawSection.empty,
    shifts: RawSection(<RawDoc>[
      (
        id: 's1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'day': day,
          'opening_amount': 1000,
          'status': 'open',
          'opened_at': DateTime(now.year, now.month, now.day),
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

Widget _app(AuthUser user, FinanceLoad load) {
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(user)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
      kkmShiftsProvider.overrideWith(
        (ref) async => KkmShiftList(
          items: <KkmShift>[
            KkmShift(
              id: 'k1',
              status: kKkmOpen,
              openedAt: DateTime.now().subtract(const Duration(hours: 2)),
            ),
          ],
        ),
      ),
    ],
    child: const MaterialApp(home: FinanceScreen()),
  );
}

const _accountant = AuthUser(
  id: 'u1',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>[
    'finance.view',
    'finance.export',
    'payments.read',
    'visits.read',
    'kkm.manage',
  ],
);

void main() {
  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    testWidgets('вкладки и полоса периода — ${size.width.toInt()} px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_app(_accountant, _load()));
      await tester.pumpAndSettle();

      for (final t in <String>['Обзор', 'Смены', 'ККМ', 'Отчёты']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      // Выбранный пресет виден и на телефоне (чип прокручен в видимую часть).
      final chip = find.widgetWithText(ChoiceChip, 'Этот месяц');
      expect(chip, findsOneWidget);
      expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
      final r = tester.getRect(chip);
      expect(r.left >= 0 && r.right <= size.width, isTrue, reason: '$r');
      expect(find.textContaining('сравнение с:'), findsOneWidget);
      // Обзор: настоящая сумма из расчёта, а не заглушка; нажатие —
      // расшифровка до операций (лист на телефоне, диалог на широком).
      expect(find.text('Поступило'), findsWidgets);
      await tester.tap(find.text('Поступило').first);
      await tester.pumpAndSettle();
      expect(find.text('Иванова Анна'), findsOneWidget);
      expect(find.text('Операций'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'петров');
      await tester.pumpAndSettle();
      expect(find.text('Иванова Анна'), findsNothing);
      expect(find.textContaining('Показано 0 из 1'), findsOneWidget);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      expect(find.text('Иванова Анна'), findsNothing);

      await tester.tap(find.text('ККМ'));
      await tester.pumpAndSettle();
      // У ККМ свой список: полоса периода на него не влияет и скрыта.
      expect(find.textContaining('сравнение с:'), findsNothing);
      expect(find.text('Закрыть с Z-отчётом'), findsOneWidget);

      await tester.tap(find.text('Отчёты'));
      await tester.pumpAndSettle();
      expect(find.text('Финансовые операции (реестр)'), findsOneWidget);

      await tester.tap(find.text('Смены'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Смена '), findsWidgets);
    });
  }

  testWidgets('сбой раздела — полоса неполноты словами, а не ноль', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_app(_accountant, _load(failedExpenses: true)));
    await tester.pumpAndSettle();
    expect(find.textContaining('не все показатели посчитаны'), findsOneWidget);
    expect(find.textContaining('не посчитано'), findsWidgets);
  });

  testWidgets('кассир без finance.view видит только ККМ', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const cashier = AuthUser(
      id: 'u2',
      email: 'c@c.kg',
      fullName: 'Кассир',
      permissions: <String>['payments.read', 'kkm.manage'],
    );
    await tester.pumpWidget(_app(cashier, _load()));
    await tester.pumpAndSettle();
    expect(find.text('ККМ'), findsOneWidget);
    expect(find.text('Обзор'), findsNothing);
    expect(find.text('Отчёты'), findsNothing);
  });

  test('в расчёте сбой раздела расходов — результат не посчитан', () {
    final ledger = _load(failedExpenses: true).compute();
    expect(ledger.isFailed(LedgerMetric.result), isTrue);
  });
}
