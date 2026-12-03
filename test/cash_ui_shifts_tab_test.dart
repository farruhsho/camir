import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/presentation/shifts/shifts_tab.dart';
import 'package:cadmir/features/payments/presentation/cash_shift_line_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Вкладка «Смены» в «Финансах»: итоги закрытой смены — из СНИМКА,
/// расхождение снимка с пересчётом и поправки после закрытия видны на
/// строке, фильтр «требуют внимания» работает, «Операции» раскрывает
/// операции смены. Без Firebase: провайдеры подменены данными, собранными
/// чистым загрузчиком.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _accountant = AuthUser(
  id: 'u1',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>['finance.view', 'payments.read', 'cash.adjust'],
);

FinanceLoad _load() {
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
  final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
  final day = DateRange.iso(now);
  // Снимок закрытой смены s0: ожидалось 1000 (операций при закрытии не
  // было), пересчитано 950. После закрытия в смену «попал» платёж 300
  // наличными — пересчёт разойдётся со снимком на +300.
  const snapshot = ShiftReport(
    opening: 1000,
    expectedCash: 1000,
    counted: 950,
    difference: -50,
  );
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(<RawDoc>[
      (
        id: 'p0',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'patient_name': 'Петров Пётр',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{'service': 'Приём', 'price': 300, 'qty': 1},
          ],
          'total': 300,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'shift_id': 's0',
          'created_by': 'u9',
          'created_at': start.add(const Duration(seconds: 10)),
        },
      ),
    ]),
    adjustments: RawSection(<RawDoc>[
      (
        id: 'a1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'type': 'correction_in',
          'amount': 200,
          'method': 'cash',
          'reason': 'не учтён приход в смене',
          'day': day,
          'target_shift_id': 's0',
          'created_by': 'u1',
          'created_at': start.add(const Duration(minutes: 5)),
        },
      ),
    ]),
    shifts: RawSection(<RawDoc>[
      (
        id: 's0',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'day': day,
          'opening_amount': 1000,
          'status': 'closed',
          'opened_at': start,
          'closed_at': start.add(const Duration(seconds: 30)),
          'counted_amount': 950,
          'expected_amount': 1000,
          'difference': -50,
          'report': snapshot.toMap(),
        },
      ),
      (
        id: 's1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'day': day,
          'opening_amount': 950,
          'status': 'open',
          'opened_at': start.add(const Duration(minutes: 1)),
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

Widget _app(FinanceLoad load) {
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
    ],
    child: const MaterialApp(home: Scaffold(body: FinanceShiftsTab())),
  );
}

void main() {
  test('расчёт: снимок, пересчёт, расхождение и поправки строки смены', () {
    final ledger = _load().compute();
    final s0 = ledger.shiftLines.firstWhere((l) => l.key == 's0');
    expect(s0.snapshot?.expectedCash, 1000);
    expect(s0.recomputed?.expectedCash, 1300);
    expect(s0.drift, 300);
    expect(s0.postCloseNet, 200);
    // Итоги строки — из снимка, а не из пересчёта.
    final values = Map<String, num?>.fromEntries(
      shiftLineValues(s0).map((e) => MapEntry(e.$1, e.$2)),
    );
    expect(values['Приход'], 0);
    expect(values['Ожидалось'], 1000);
    expect(values['Пересчитано'], 950);
    expect(shiftLineSource(s0), 'итоги из снимка закрытия');
    expect(shiftLineNeedsAttention(s0, DateTime.now()), isTrue);
    final s1 = ledger.shiftLines.firstWhere((l) => l.key == 's1');
    expect(shiftLineNeedsAttention(s1, DateTime.now()), isFalse);
  });

  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    testWidgets(
      'строки смен, фильтр и расшифровка — ${size.width.toInt()} px',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_app(_load()));
        await tester.pumpAndSettle();

        expect(find.textContaining('Смена '), findsWidgets);
        expect(find.text('итоги из снимка закрытия'), findsOneWidget);
        expect(find.textContaining('пересчёт ≠ снимок: +300'), findsOneWidget);
        expect(
          find.textContaining('поправки после закрытия: +200'),
          findsOneWidget,
        );
        expect(find.textContaining('недостача 50'), findsOneWidget);
        expect(find.text('открыта'), findsOneWidget);

        // Фильтр: открытая смена без проблем уходит из списка.
        await tester.tap(find.textContaining('Требуют внимания'));
        await tester.pumpAndSettle();
        expect(find.text('открыта'), findsNothing);
        expect(find.textContaining('пересчёт ≠ снимок'), findsOneWidget);

        // Расшифровка операций смены — до платежа.
        await tester.tap(find.widgetWithText(TextButton, 'Операции').first);
        await tester.pumpAndSettle();
        expect(find.text('Петров Пётр'), findsOneWidget);
      },
    );
  }
}
