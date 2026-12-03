import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/theme/app_colors.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart'
    show isFinanceAudit;
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/data/reports_repository.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/reports/presentation/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// M3: старые «Отчёты» — несчитанное начисление разрезов не ноль.
///
/// Раньше `amount: b.accrued ?? 0`: упали счета (или платежи) — карточка
/// итогов писала «Начислено —», а строки ниже «Фиброскан · 1 шт · 0 сом»,
/// и Excel уносил 0 в каждую строку услуги и специалиста.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _accountant = AuthUser(
  id: 'acc',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>['reports.view', 'payments.read', 'visits.read'],
);

PeriodReport _report({required Set<String> failed}) {
  final today = DateTime.now();
  final range = DateRange.month(today);
  final day = DateRange.iso(today);
  return buildPeriodReport(
    range: range,
    money: LedgerInput(
      range: range,
      today: today,
      payments: <Payment>[
        Payment(
          id: 'p1',
          patientName: 'Иванов',
          items: const <PaymentItem>[
            PaymentItem(
              service: 'Фиброскан',
              price: 2500,
              serviceId: 'fib',
              performerId: 'd1',
              performerName: 'Врач Первый',
            ),
          ],
          total: 2500,
          method: kPayCash,
          status: kPayPaid,
          day: day,
        ),
      ],
      expenses: <CashExpense>[
        CashExpense(
          id: 'e1',
          amount: 300,
          category: 'Хозтовары',
          method: kPayCash,
          day: day,
        ),
      ],
      completeness: LedgerCompleteness(failed: failed),
    ),
    visits: const [],
  );
}

Widget _app(PeriodReport report, {ThemeData? theme}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    periodReportProvider.overrideWith((ref, range) async => report),
  ],
  child: MaterialApp(theme: theme, home: const ReportsScreen()),
);

void main() {
  group('разрезы при несчитанном начислении', () {
    test('упали счета — суммы строк null, а не 0; причина словами', () {
      final r = _report(failed: <String>{kSecInvoices});
      expect(r.accrued, isNull);
      expect(r.byService, isNotEmpty);
      expect(r.byService.every((l) => l.amount == null), isTrue);
      expect(r.byPerformer.every((l) => l.amount == null), isTrue);
      // Количество известно — штуки остаются.
      expect(r.byService.single.count, 1);
      expect(r.sliceGaps, hasLength(2));
      expect(r.sliceGaps.first, contains('Начислено по услугам не посчитано'));
      expect(r.sliceGaps.first, contains('Счета'));
      // Расходы загружены — их суммы посчитаны.
      expect(r.expensesByCategory.single.amount, 300);
    });

    test('данные полные — суммы посчитаны, оговорок нет', () {
      final r = _report(failed: const <String>{});
      expect(r.byService.single.amount, 2500);
      expect(r.byPerformer.single.amount, 2500);
      expect(r.sliceGaps, isEmpty);
    });

    test('Excel: пустая ячейка вместо 0 и строка «ВНИМАНИЕ» с причиной', () {
      final rows = periodReportXlsxRows(
        _report(failed: <String>{kSecInvoices}),
        paymentsOn: true,
      );
      final service = rows.firstWhere(
        (x) => x[0] == 'Начислено по услугам' && x[1] == 'Фиброскан',
      );
      expect(service[2], 1);
      expect(service[3], '');
      final doctor = rows.firstWhere((x) => x[0] == 'Специалисты (начислено)');
      expect(doctor[3], '');
      expect(
        rows.where(
          (x) =>
              x[0] == 'ВНИМАНИЕ' &&
              (x[1]! as String).contains('Начислено по услугам не посчитано'),
        ),
        hasLength(1),
      );
      // Посчитанное — числом.
      final expense = rows.firstWhere((x) => x[0] == 'Расходы');
      expect(expense[3], 300);
    });

    test('Excel при полных данных — суммы числами, без «ВНИМАНИЕ»', () {
      final rows = periodReportXlsxRows(
        _report(failed: const <String>{}),
        paymentsOn: true,
      );
      final service = rows.firstWhere((x) => x[0] == 'Начислено по услугам');
      expect(service[3], 2500);
      expect(rows.where((x) => x[0] == 'ВНИМАНИЕ'), isEmpty);
    });
  });

  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    testWidgets(
      'экран: «—» и «не посчитано», а не «0 сом» — ${size.width.toInt()} px',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(_report(failed: <String>{kSecInvoices})));
        await tester.pumpAndSettle();
        expect(find.text('1 шт · —'), findsWidgets);
        expect(find.text('не посчитано'), findsWidgets);
        expect(find.textContaining('1 шт · 0 сом'), findsNothing);
        expect(
          find.textContaining('Начислено по услугам не посчитано'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('тёмная тема: текст и подложки экрана — из темы', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(_report(failed: <String>{kSecInvoices}), theme: KozTheme.dark()),
    );
    await tester.pumpAndSettle();
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, isNot(AppColors.bg));
    // Плитки и «пилюли» итогов — общие виджеты KpiCard и Pill
    // (core/widgets), их цвета вне этого экрана; проверяем тексты самого
    // экрана.
    final own = find.byWidgetPredicate((w) => w is Text, skipOffstage: false);
    for (final e in own.evaluate()) {
      final inKpi = find
          .ancestor(
            of: find.byWidget(e.widget),
            matching: find.byWidgetPredicate((w) => w is KpiCard || w is Pill),
          )
          .evaluate()
          .isNotEmpty;
      if (inKpi) continue;
      final t = e.widget as Text;
      final c = t.style?.color;
      expect(
        c == AppColors.ink || c == AppColors.sub,
        isFalse,
        reason: 'светлый цвет текста на тёмной теме: «${t.data}»',
      );
    }
  });

  test('U8: выгрузка старого отчёта видна в «Аудите действий» «Финансов»', () {
    AuditEntry e(String module, String action) => AuditEntry(
      id: '$module-$action',
      module: module,
      entity: 'report',
      action: action,
      createdAt: DateTime(2026, 12, 3),
    );
    expect(isFinanceAudit(e('reports', 'export')), isTrue);
    // Прочие записи «Отчётов» — не финансовые.
    expect(isFinanceAudit(e('reports', 'view')), isFalse);
  });
}
