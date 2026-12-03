import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/theme/app_colors.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/presentation/shifts/shifts_tab.dart';
import 'package:cadmir/features/payments/presentation/cash_shift_line_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Вкладки «Финансов»: U4 (сводка смен при сбое раздела — «—», а не 0),
/// K4 (тёмная тема — цвета из темы, а не светлые AppColors), K5 (вид
/// отчёта не сбрасывается при переходе между вкладками и смене периода).
/// Без Firebase: провайдеры подменены данными чистого загрузчика.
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
  permissions: <String>[
    'finance.view',
    'finance.export',
    'payments.read',
    'cash.adjust',
  ],
);

/// [shifts] — раздел смен: прочитан, усечён или упал.
FinanceLoad _load({RawSection? shifts}) {
  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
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
          'patient_name': 'Петров Пётр',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{'service': 'Приём', 'price': 300, 'qty': 1},
          ],
          'total': 300,
          'method': 'cash',
          'status': 'paid',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': start.add(const Duration(minutes: 10)),
        },
      ),
    ]),
    expenses: RawSection(<RawDoc>[
      (
        id: 'e1',
        data: <String, dynamic>{
          'clinic_id': 'c1',
          'amount': 120,
          'category': 'Хозтовары',
          'method': 'cash',
          'day': day,
          'shift_id': 's1',
          'created_by': 'u1',
          'created_at': start.add(const Duration(minutes: 20)),
        },
      ),
    ]),
    shifts:
        shifts ??
        RawSection(<RawDoc>[
          (
            id: 's1',
            data: <String, dynamic>{
              'clinic_id': 'c1',
              'day': day,
              'opening_amount': 1000,
              'status': 'open',
              'opened_by': 'u1',
              'opened_at': start,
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

Widget _app(FinanceLoad load, Widget body, {ThemeData? theme}) {
  final ledger = load.compute();
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
      currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
      currentFinanceLoadProvider.overrideWith((ref) async => load),
      currentLedgerProvider.overrideWith((ref) async => ledger),
      previousLedgerProvider.overrideWith((ref) async => null),
    ],
    child: MaterialApp(
      theme: theme,
      home: Scaffold(body: body),
    ),
  );
}

void _wide(WidgetTester tester, [Size size = const Size(1400, 900)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Светлые константы, которых в тёмной теме быть не должно: белая
/// карточка, светлый фон, тёмный текст, бледные подложки.
final Set<Color> _lightSurfaces = <Color>{
  AppColors.card,
  AppColors.bg,
  AppColors.line2,
  AppColors.tealBg,
  AppColors.amberBg,
  AppColors.redBg,
  AppColors.blueBg,
  AppColors.greenBg,
};
final Set<Color> _lightText = <Color>{AppColors.ink, AppColors.sub};

/// Проверяет виджеты под [scope], пропуская поддеревья [skip] (чужие общие
/// виджеты: карточка строки смены из кассы).
void _expectThemed(WidgetTester tester, Finder scope, {Type? skip}) {
  final bad = <String>[];
  bool skipped(Element e) {
    if (skip == null) return false;
    var hit = false;
    e.visitAncestorElements((a) {
      if (a.widget.runtimeType == skip) {
        hit = true;
        return false;
      }
      return true;
    });
    return hit;
  }

  for (final e
      in find
          .descendant(of: scope, matching: find.byWidgetPredicate((_) => true))
          .evaluate()) {
    if (skipped(e)) continue;
    final w = e.widget;
    if (w is Text) {
      final c = w.style?.color;
      if (c != null && _lightText.contains(c)) {
        bad.add('текст «${w.data}»');
      }
    }
    Color? bg;
    if (w is Container) {
      bg =
          w.color ??
          (w.decoration is BoxDecoration
              ? (w.decoration! as BoxDecoration).color
              : null);
    } else if (w is DecoratedBox && w.decoration is BoxDecoration) {
      bg = (w.decoration as BoxDecoration).color;
    } else if (w is Material) {
      bg = w.color;
    }
    if (bg != null && _lightSurfaces.contains(bg)) {
      bad.add('подложка ${w.runtimeType} $bg');
    }
  }
  expect(bad, isEmpty, reason: 'светлые цвета в тёмной теме');
}

void main() {
  group('U4: сводка «Смен» при неполном разделе смен', () {
    testWidgets('смены не загрузились — «—» и слова, а не 0', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _app(
          _load(shifts: const RawSection.failed('permission-denied')),
          const FinanceShiftsTab(),
        ),
      );
      await tester.pumpAndSettle();
      final summary = find.byType(ShiftsSummary);
      expect(summary, findsOneWidget);
      String tile(String label) {
        final col = find.ancestor(
          of: find.descendant(of: summary, matching: find.text(label)),
          matching: find.byType(Column),
        );
        final texts = find.descendant(
          of: col.first,
          matching: find.byType(Text),
        );
        return tester.widget<Text>(texts.at(1)).data!;
      }

      for (final label in <String>[
        'Смен в периоде',
        'Открыто сейчас',
        'С расхождением',
        'Пересчёт ≠ снимок',
        'С поправками',
      ]) {
        expect(tile(label), '—', reason: label);
      }
      expect(
        find.descendant(
          of: summary,
          matching: find.text('смены не загрузились'),
        ),
        findsNWidgets(5),
      );
      // «0» — только у «Операций вне смен»: он считается по операциям,
      // которые загрузились, и от раздела смен не зависит.
      expect(
        find.descendant(of: summary, matching: find.text('0')),
        findsOneWidget,
      );
      expect(tile('Операций вне смен'), '0');
      // «Требуют внимания» — помечен неполным.
      expect(
        find.textContaining('Требуют внимания: не меньше'),
        findsOneWidget,
      );
      expect(find.textContaining('смены не загрузились'), findsWidgets);
    });

    testWidgets('смены загружены не все — «не меньше N»', (tester) async {
      _wide(tester);
      final day = DateRange.iso(DateTime.now());
      final now = DateTime.now();
      await tester.pumpWidget(
        _app(
          _load(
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
            ], truncated: true),
          ),
          const FinanceShiftsTab(),
        ),
      );
      await tester.pumpAndSettle();
      final summary = find.byType(ShiftsSummary);
      expect(
        find.descendant(of: summary, matching: find.text('не меньше 1')),
        findsNWidgets(2), // смен в периоде и открыто сейчас
      );
      expect(
        find.descendant(
          of: summary,
          matching: find.text('загружены не все смены'),
        ),
        findsWidgets,
      );
      expect(
        find.textContaining('Требуют внимания: не меньше'),
        findsOneWidget,
      );
    });

    testWidgets('смены загружены целиком — точные числа', (tester) async {
      _wide(tester);
      await tester.pumpWidget(_app(_load(), const FinanceShiftsTab()));
      await tester.pumpAndSettle();
      final summary = find.byType(ShiftsSummary);
      expect(
        find.descendant(of: summary, matching: find.text('1')),
        findsWidgets,
      );
      expect(find.textContaining('не меньше'), findsNothing);
      expect(find.text('Требуют внимания: 0'), findsOneWidget);
    });
  });

  group('K4: тёмная тема', () {
    testWidgets('отчёты: список, открытый отчёт, расшифровка', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _app(_load(), const FinanceReportsTab(), theme: KozTheme.dark()),
      );
      await tester.pumpAndSettle();
      _expectThemed(tester, find.byType(FinanceReportsTab));
      await tester.tap(find.text('Расходы').first);
      await tester.pumpAndSettle();
      _expectThemed(tester, find.byType(FinanceReportsTab));
      // Расшифровка строки — лист операций.
      await tester.tap(find.text('Хозтовары').first);
      await tester.pumpAndSettle();
      _expectThemed(tester, find.byType(BottomSheet));
    });

    testWidgets('отчёт на телефоне — карточки и закреплённый итог', (
      tester,
    ) async {
      _wide(tester, const Size(375, 812));
      await tester.pumpWidget(
        _app(_load(), const FinanceReportsTab(), theme: KozTheme.dark()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Доходы').first);
      await tester.pumpAndSettle();
      _expectThemed(tester, find.byType(FinanceReportsTab));
    });

    testWidgets('смены и полоса неполноты', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _app(
          _load(shifts: const RawSection.failed('unavailable')),
          const FinanceShiftsTab(),
          theme: KozTheme.dark(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FinanceIncompleteBanner), findsOneWidget);
      // Карточка строки смены — общий виджет кассы, его проверяет касса.
      _expectThemed(tester, find.byType(FinanceShiftsTab), skip: ShiftLineCard);
    });
  });

  group('K5: вид отчёта не сбрасывается', () {
    testWidgets('переход на дальнюю вкладку и обратно', (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _app(
          _load(),
          // Четыре вкладки, как в «Финансах»: соседнюю TabBarView держит
          // построенной, дальнюю — уничтожает.
          const DefaultTabController(
            length: 4,
            child: Column(
              children: [
                TabBar(
                  tabs: [
                    Tab(text: 'Отчёты'),
                    Tab(text: 'Б'),
                    Tab(text: 'В'),
                    Tab(text: 'Другая'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      FinanceReportsTab(),
                      Center(child: Text('—б—')),
                      Center(child: Text('—в—')),
                      Center(child: Text('—2—')),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Расходы').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Хоз');
      await tester.pumpAndSettle();
      expect(find.textContaining('Найдено строк: 1'), findsOneWidget);
      // Поле поиска в фокусе само держит вкладку живой — снимаем фокус,
      // чтобы проверять именно вкладку.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      await tester.tap(find.text('Другая'));
      await tester.pumpAndSettle();
      expect(find.text('—2—'), findsOneWidget);
      // Вкладка отчётов держится живой, пока открыта дальняя.
      expect(
        find.byType(FinanceReportsTab, skipOffstage: false),
        findsOneWidget,
      );
      await tester.tap(find.text('Отчёты'));
      await tester.pumpAndSettle();

      // Открыт тот же отчёт, поиск на месте.
      expect(find.text('Все отчёты'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'Хоз');
      expect(find.textContaining('Найдено строк: 1'), findsOneWidget);
    });

    testWidgets('смена периода (скелет загрузки) не сбрасывает вид', (
      tester,
    ) async {
      _wide(tester);
      await tester.pumpWidget(_app(_load(), const FinanceReportsTab()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Расходы').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Хоз');
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(FinanceReportsTab)),
      );
      // Другой период: расчёт за него «грузится» — на месте отчёта скелет.
      container.read(financePeriodProvider.notifier).state = PeriodSelection.of(
        PeriodPreset.lastMonth,
      );
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      container.read(financePeriodProvider.notifier).state = PeriodSelection.of(
        PeriodPreset.thisMonth,
      );
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'Хоз');
      expect(find.textContaining('Найдено строк: 1'), findsOneWidget);
    });
  });
}
