import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Центр отчётов на телефоне и на широком экране — на данных, собранных
/// чистым загрузчиком (без Firebase): список, открытый отчёт, отбор, поиск,
/// расшифровка, права на выгрузку.
class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

FinanceLoad _load({bool paymentsTruncated = false}) {
  final now = DateTime.now();
  final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
  final day = DateRange.iso(now);
  final raw = ClinicRaw(
    clinicId: 'c1',
    clinicName: 'Цадмир',
    payments: RawSection(truncated: paymentsTruncated, <RawDoc>[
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
              'price': 2500,
              'qty': 1,
            },
          ],
          'total': 2500,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': now,
        },
      ),
    ]),
    expenses: RawSection(<RawDoc>[
      (
        id: 'e1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'amount': 300,
          'category': 'Хозтовары',
          'method': 'cash',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': now,
        },
      ),
      (
        id: 'e2',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'amount': 999,
          'category': 'Аренда',
          'method': 'cash',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': now,
          'voided': true,
          'void_reason': 'Введён дважды по ошибке',
        },
      ),
    ]),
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

Widget _app(AuthUser user, {bool paymentsTruncated = false}) {
  final load = _load(paymentsTruncated: paymentsTruncated);
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(user)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
    ],
    child: const MaterialApp(home: Scaffold(body: FinanceReportsTab())),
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
    'audit.read',
  ],
);

const _viewer = AuthUser(
  id: 'u2',
  email: 'd@c.kg',
  fullName: 'Без выгрузки',
  permissions: <String>['finance.view', 'payments.read'],
);

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  final today = DateRange.dmy(DateTime.now());

  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    final w = size.width.toInt();

    testWidgets('список 15 отчётов и открытый отчёт — $w px', (tester) async {
      _size(tester, size);
      await tester.pumpWidget(_app(_accountant));
      await tester.pumpAndSettle();

      expect(find.text('Бухгалтерские отчёты'), findsOneWidget);
      expect(find.text('Доходы'), findsOneWidget);
      // Ключевая цифра — из расчёта, а не заглушка.
      expect(find.textContaining('2 500 сом'), findsWidgets);
      // Список ленивый: дальние карточки строятся при прокрутке.
      await tester.scrollUntilVisible(
        find.text('Аудит действий'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Финансовые операции (реестр)'), findsOneWidget);
      // 15-й отчёт (ТЗ «KPI по услугам») — в списке, в «Разрезах».
      expect(find.text('Прибыльность услуг'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Доходы'),
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Доходы'));
      await tester.pumpAndSettle();
      expect(find.text('Все отчёты'), findsOneWidget);
      expect(find.text('Разрез: По дням'), findsOneWidget);
      // Выгрузка — у держателя finance.export.
      if (w >= 760) {
        expect(find.text('Excel'), findsOneWidget);
        expect(find.text('PDF'), findsOneWidget);
        expect(find.text('Печать'), findsOneWidget);
        expect(find.text('Поступило, сом'), findsOneWidget);
        expect(find.text('Итого (1)'), findsOneWidget);
      } else {
        expect(find.byTooltip('Выгрузить отчёт'), findsOneWidget);
        expect(find.text('Итого (1)'), findsOneWidget);
      }

      // Строка → расшифровка до операций. Над строками теперь плитки и
      // график: на телефоне строка списка строится только при прокрутке.
      // Карточка сегодняшнего дня на телефоне подписана «· сегодня» (как в
      // макете) — ищем по началу подписи.
      final row = w < 760 ? find.textContaining(today) : find.text(today);
      await tester.scrollUntilVisible(
        row,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(row.first);
      await tester.pumpAndSettle();
      await tester.tap(row.first);
      await tester.pumpAndSettle();
      if (w < 760) {
        // Телефон: карточка короткая, нажатие раскрывает её на месте до всех
        // колонок; расшифровка — кнопкой раскрытой карточки.
        expect(find.text('Иванова Анна'), findsNothing);
        final drill = find.text('Операции строки');
        await tester.ensureVisible(drill);
        await tester.pumpAndSettle();
        await tester.tap(drill);
        await tester.pumpAndSettle();
      }
      expect(find.text('Иванова Анна'), findsOneWidget);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();

      // Смена разреза — фильтр работает на самом деле.
      await tester.ensureVisible(find.text('Разрез: По дням'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Разрез: По дням'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'По услугам'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Разрез: По услугам'), findsOneWidget);
      expect(find.text('Фиброскан'), findsWidgets);

      // Поиск без совпадений — честно, что искали среди строк.
      await tester.enterText(find.byType(TextField), 'петров');
      await tester.pumpAndSettle();
      expect(find.textContaining('ничего не найдено среди 1'), findsOneWidget);

      await tester.ensureVisible(find.text('Все отчёты'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Все отчёты'));
      await tester.pumpAndSettle();
      expect(find.text('Бухгалтерские отчёты'), findsOneWidget);
    });
  }

  testWidgets('расходы списком: сторно видно, но не в итоге', (tester) async {
    _size(tester, const Size(1400, 900));
    await tester.pumpWidget(_app(_accountant));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Расходы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разрез: По статьям'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Списком'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Аренда'), findsOneWidget);
    final style = tester.widget<Text>(find.text('Аренда')).style!;
    expect(style.decoration, TextDecoration.lineThrough);
    expect(find.textContaining('погашено — не в итогах'), findsOneWidget);
    // Итог — только действующий расход.
    expect(find.text('300'), findsWidgets);
    expect(find.textContaining('Погашенных: 1'), findsOneWidget);
  });

  testWidgets('без права finance.export кнопок выгрузки нет', (tester) async {
    _size(tester, const Size(1400, 900));
    await tester.pumpWidget(_app(_viewer));
    await tester.pumpAndSettle();
    // Без audit.read отчёт «Аудит действий» не показан — сказано почему.
    await tester.scrollUntilVisible(
      find.textContaining('нет права на журнал изменений'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Аудит действий'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Доходы'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Доходы'));
    await tester.pumpAndSettle();
    expect(find.text('Excel'), findsNothing);
    expect(find.text('PDF'), findsNothing);
    expect(find.text('Печать'), findsNothing);
    expect(find.byTooltip('Выгрузить отчёт'), findsNothing);
  });

  // Проверка сверщика: цифра карточки стала крупной (Manrope 20), а по
  // усечённым платежам печаталась без оговорки — «1 120 600 сом» читалось
  // как полный итог. Оговорка «не менее» едет вместе с цифрой.
  testWidgets('платежи усечены — цифра карточки «не менее», а не итог', (
    tester,
  ) async {
    _size(tester, const Size(1400, 900));
    await tester.pumpWidget(_app(_accountant, paymentsTruncated: true));
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Доходы'),
      matching: find.byType(InkWell),
    );
    expect(
      find.descendant(
        of: card.first,
        matching: find.textContaining('не менее'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('полные данные — без оговорки «не менее»', (tester) async {
    _size(tester, const Size(1400, 900));
    await tester.pumpWidget(_app(_accountant));
    await tester.pumpAndSettle();
    final card = find.ancestor(
      of: find.text('Доходы'),
      matching: find.byType(InkWell),
    );
    expect(
      find.descendant(
        of: card.first,
        matching: find.textContaining('не менее'),
      ),
      findsNothing,
    );
  });
}
