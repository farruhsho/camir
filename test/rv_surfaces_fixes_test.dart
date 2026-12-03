import 'dart:io';
import 'dart:math' as math;

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/charts/charts.dart';
import 'package:cadmir/core/theme/app_typography.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/dashboard/data/dashboard_repository.dart';
import 'package:cadmir/features/dashboard/presentation/dashboard_screen.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/overview/comparison_card.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart'
    hide KpiCard;
import 'package:cadmir/features/finance/presentation/overview/time_charts.dart';
import 'package:cadmir/features/finance/presentation/period_bar.dart';
import 'package:cadmir/features/finance/presentation/reports/reports_tab.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/data/reports_repository.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/reports/presentation/reports_screen.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Поверхности отчётов после проверки: вес переменных шрифтов, деньги без
/// хвоста float, контраст выбранного чипа периода, глифы, которых нет в
/// шрифтах, цвет значков отчётов и подписи графиков «Обзора».

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _user = AuthUser(
  id: 'dir',
  email: 'd@c.kg',
  fullName: 'Директор',
  permissions: <String>[
    'finance.view',
    'reports.view',
    'dashboard.view',
    'payments.read',
    'visits.read',
  ],
);

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Контраст WCAG двух непрозрачных цветов.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Payment _sale(
  String id,
  num price, {
  required String day,
  String? patient,
  String method = kPayCash,
}) => Payment(
  id: id,
  patientId: patient ?? 'pt-$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[PaymentItem(service: 'Консультация', price: price)],
  total: price,
  method: method,
  status: kPayPaid,
  day: day,
);

// ─────────────────────────────────────────────────────────────────────────────
// Чтение таблицы cmap шрифта (форматы 4 и 12) — для сторожа глифов.
// ─────────────────────────────────────────────────────────────────────────────

Set<int> _cmap(String path) {
  final b = ByteData.sublistView(File(path).readAsBytesSync());
  final tables = b.getUint16(4);
  int? at;
  for (var i = 0; i < tables; i++) {
    final rec = 12 + 16 * i;
    final tag = String.fromCharCodes(<int>[
      for (var k = 0; k < 4; k++) b.getUint8(rec + k),
    ]);
    if (tag == 'cmap') at = b.getUint32(rec + 8);
  }
  if (at == null) throw StateError('нет таблицы cmap в $path');
  final out = <int>{};
  final n = b.getUint16(at + 2);
  for (var i = 0; i < n; i++) {
    final rec = at + 4 + 8 * i;
    final off = at + b.getUint32(rec + 4);
    final format = b.getUint16(off);
    if (format == 12) {
      final groups = b.getUint32(off + 12);
      for (var g = 0; g < groups; g++) {
        final r = off + 16 + 12 * g;
        final start = b.getUint32(r), end = b.getUint32(r + 4);
        final glyph = b.getUint32(r + 8);
        for (var c = start; c <= end; c++) {
          if (glyph + (c - start) != 0) out.add(c);
        }
      }
    } else if (format == 4) {
      final segX2 = b.getUint16(off + 6);
      final ends = off + 14;
      final starts = ends + segX2 + 2;
      final deltas = starts + segX2;
      final ranges = deltas + segX2;
      for (var s = 0; s < segX2 ~/ 2; s++) {
        final end = b.getUint16(ends + 2 * s);
        final start = b.getUint16(starts + 2 * s);
        final delta = b.getInt16(deltas + 2 * s);
        final ro = b.getUint16(ranges + 2 * s);
        for (var c = start; c <= end && c != 0xFFFF; c++) {
          var g = 0;
          if (ro == 0) {
            g = (c + delta) & 0xFFFF;
          } else {
            g = b.getUint16(ranges + 2 * s + ro + 2 * (c - start));
            if (g != 0) g = (g + delta) & 0xFFFF;
          }
          if (g != 0) out.add(c);
        }
      }
    }
  }
  return out;
}

/// Файлы и каталоги поверхностей, за которые отвечает этот набор.
const List<String> _glyphScope = <String>[
  'lib/features/dashboard',
  'lib/features/reports',
  'lib/features/finance/presentation/overview',
  'lib/features/finance/presentation/reports/reports_tab.dart',
  'lib/features/finance/presentation/period_bar.dart',
  'lib/features/finance/presentation/finance_states.dart',
  'lib/features/finance/presentation/finance_screen.dart',
  // Отчёты и набор графиков: здесь «≠» в подписи остатка рейтинга
  // («сумма чека ≠ сумма строк») рисовался пустым квадратом — в Golos Text
  // этого знака нет.
  'lib/features/finance/presentation/reports',
  'lib/features/finance/reports',
  'lib/core/charts',
];

/// Golos Text и Manrope из `fonts/` — для проверок ширины текста.
Future<void> _realFonts(WidgetTester tester) => tester.runAsync(() async {
  Future<ByteData> read(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  await (FontLoader(
    AppTypography.golos,
  )..addFont(read('fonts/GolosText.ttf'))).load();
  await (FontLoader(
    AppTypography.manrope,
  )..addFont(read('fonts/Manrope.ttf'))).load();
});

Iterable<File> _dartFiles(String path) sync* {
  final f = File(path);
  if (f.existsSync()) {
    yield f;
    return;
  }
  for (final e in Directory(path).listSync(recursive: true)) {
    if (e is File && e.path.endsWith('.dart')) yield e;
  }
}

void main() {
  // ── 1. Переменные шрифты: вес — это ось wght ────────────────────────────
  group('Переменные шрифты: fontWeight вместе с осью wght', () {
    void expectAxis(TextStyle? s, String what) {
      expect(s, isNotNull, reason: what);
      final w = s!.fontWeight;
      if (w == null) return;
      expect(
        s.fontVariations,
        contains(FontVariation.weight(w.value.toDouble())),
        reason: '$what: вес ${w.value} без оси wght рисуется тонким',
      );
    }

    test('каждый стиль textTheme с весом несёт ось того же веса', () {
      for (final (name, theme) in <(String, ThemeData)>[
        ('светлая', KozTheme.light()),
        ('тёмная', KozTheme.dark()),
      ]) {
        final t = theme.textTheme;
        final styles = <String, TextStyle?>{
          'displayLarge': t.displayLarge,
          'displayMedium': t.displayMedium,
          'displaySmall': t.displaySmall,
          'headlineLarge': t.headlineLarge,
          'headlineMedium': t.headlineMedium,
          'headlineSmall': t.headlineSmall,
          'titleLarge': t.titleLarge,
          'titleMedium': t.titleMedium,
          'titleSmall': t.titleSmall,
          'bodyLarge': t.bodyLarge,
          'bodyMedium': t.bodyMedium,
          'bodySmall': t.bodySmall,
          'labelLarge': t.labelLarge,
          'labelMedium': t.labelMedium,
          'labelSmall': t.labelSmall,
        };
        for (final e in styles.entries) {
          expectAxis(e.value, '$name ${e.key}');
        }
      }
    });

    test('AppTypography.number — ось по весу (плитки KpiCard, дашборд)', () {
      expectAxis(AppTypography.number(24), 'number(24)');
      expectAxis(
        AppTypography.number(17, weight: FontWeight.w600),
        'number(17, w600)',
      );
    });

    test('тема: заголовок AppBar, подпись чипа, текст кнопки', () {
      for (final theme in <ThemeData>[KozTheme.light(), KozTheme.dark()]) {
        expectAxis(theme.appBarTheme.titleTextStyle, 'appBar title');
        expectAxis(theme.chipTheme.labelStyle, 'chip label');
        expectAxis(
          theme.filledButtonTheme.style!.textStyle!.resolve(<WidgetState>{}),
          'filledButton',
        );
      }
    });

    testWidgets('«Финансы и аналитика» и цифра KpiCard рисуются с осью '
        'wght 800', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(
            appBar: AppBar(title: const Text('Финансы и аналитика')),
            body: const Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 220,
                height: 130,
                child: KpiCard(
                  icon: Icons.wallet,
                  value: '107 460 сом',
                  label: 'В кассе',
                ),
              ),
            ),
          ),
        ),
      );
      for (final text in <String>['Финансы и аналитика', '107 460 сом']) {
        final style = tester
            .renderObject<RenderParagraph>(find.text(text))
            .text
            .style!;
        expect(
          style.fontVariations,
          contains(const FontVariation.weight(800)),
          reason: text,
        );
      }
    });
  });

  // ── 2. Деньги на экране: до тыйына, средние — целым сомом ───────────────
  group('Деньги на экране без хвоста float', () {
    test('financeMoney: до тыйына; whole — целый сом; знак — после '
        'округления', () {
      expect(financeMoney(2896.196), formatMoney('2896.2'));
      expect(financeMoney(1234.567), formatMoney('1234.57'));
      expect(financeMoney(2896.196, whole: true), formatMoney('2896'));
      expect(financeMoney(12500), formatMoney('12500'));
      expect(financeMoney(null), '—');
      expect(financeMoney(null, whole: true, empty: 'нет'), 'нет');
      expect(financeMoneySigned(73.843), '+${formatMoney('73.84')}');
      expect(financeMoneySigned(73.843, whole: true), '+${formatMoney('74')}');
      expect(financeMoneySigned(-12.5), '−${formatMoney('12.5')}');
      // −0,004 сом на экране — это ноль, а не «−0 сом».
      expect(financeMoneySigned(-0.004), formatMoney('0'));
      expect(financeMoneySigned(0.4, whole: true), formatMoney('0'));
    });

    test('«Средний чек» — целым сомом, прочие деньги — до тыйына', () {
      KpiSpec spec(LedgerMetric m) =>
          kOverviewKpis.firstWhere((s) => s.metric == m);
      final avg = spec(LedgerMetric.averageCheck);
      final received = spec(LedgerMetric.received);
      expect(kpiValueText(avg, 2896.196), formatMoney('2896'));
      expect(kpiSignedText(avg, 73.843), '+${formatMoney('74')}');
      expect(kpiValueText(received, 1234.567), formatMoney('1234.57'));
      expect(kpiSignedText(received, -0.333), '−${formatMoney('0.33')}');
    });

    testWidgets('таблица «Этот период vs прошлый»: средний чек и его '
        'изменение — целым сомом', (tester) async {
      _size(tester, const Size(1200, 1600));
      final today = DateTime(2026, 9, 1);
      final cur = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 3)),
          today: today,
          payments: <Payment>[
            _sale('a', 1000, day: '2026-08-01'),
            _sale('b', 1000, day: '2026-08-02'),
            _sale('c', 1001, day: '2026-08-03'),
          ],
        ),
      );
      final prev = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2026, 7, 29), DateTime(2026, 7, 31)),
          today: today,
          payments: <Payment>[
            _sale('x', 900, day: '2026-07-29'),
            _sale('y', 900, day: '2026-07-30'),
          ],
        ),
      );
      expect(cur.totals.averageCheck, closeTo(1000.333, 0.001));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ComparisonCard(
                current: cur,
                previous: prev,
                periodLabel: '01.08–03.08',
                previousLabel: '29.07–31.07',
                running: false,
                today: today,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(',333'), findsNothing);
      expect(find.textContaining(',33 '), findsNothing);
      expect(find.text(formatMoney('1000')), findsOneWidget);
      expect(find.textContaining('+${formatMoney('100')}'), findsOneWidget);
    });

    // Настоящий Golos Text: ширина плашки «из N» — свойство шрифта, а
    // встроенный шрифт теста рисует каждую букву квадратом в кегль и
    // переполнил бы любую плашку длиннее пяти знаков.
    for (final (width, total) in <(double, int)>[(344, 12840), (375, 1840)]) {
      testWidgets('дашборд: средний чек целым; «Новых пациентов» — «из N», '
          'а не «∑», и плашка помещается — ${width.toInt()} px', (
        tester,
      ) async {
        await _realFonts(tester);
        _size(tester, Size(width, 812));
        final now = DateTime.now();
        final today = DateRange.iso(now);
        final money = dashboardMoneyOf(
          LedgerInput(
            range: dashboardWindow(now),
            today: now,
            payments: <Payment>[
              _sale('a', 1000, day: today),
              _sale('b', 1000, day: today),
              _sale('c', 1001, day: today),
            ],
          ),
          now: now,
        );
        expect(money.averageCheckToday, closeTo(1000.333, 0.001));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authControllerProvider.overrideWith(() => _FakeAuth(_user)),
              currentClinicProvider.overrideWith(
                (ref) => Stream<Clinic?>.value(null),
              ),
              dashboardProvider.overrideWith(
                (ref) async => DashboardData(
                  money: DashboardMoneyResult(money: money),
                  newPatientsToday: 4,
                  totalPatients: total,
                  analysesToday: 5,
                  fibroscanToday: 1,
                  visitsCountToday: 9,
                  visitsByStatus: const <String, int>{'done': 9},
                  inventoryLowCount: 0,
                  inventoryExpiryCount: 0,
                ),
              ),
            ],
            child: MaterialApp(
              theme: KozTheme.light(),
              home: const DashboardScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final avgTile = find.ancestor(
          of: find.text('Средний чек'),
          matching: find.byType(KpiCard),
        );
        expect(
          find.descendant(
            of: avgTile,
            matching: find.text(formatMoney('1000')),
          ),
          findsOneWidget,
        );
        expect(find.textContaining(',333'), findsNothing);
        expect(find.textContaining('∑'), findsNothing);
        expect(find.text('из ${formatInt(total)}'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('старые «Отчёты»: плитка «Средний чек» целым; Excel — '
        'точное значение', (tester) async {
      _size(tester, const Size(1400, 900));
      final range = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));
      final r = buildPeriodReport(
        range: range,
        money: LedgerInput(
          range: range,
          today: DateTime(2026, 9, 1),
          payments: <Payment>[
            _sale('a', 1000, day: '2026-08-10'),
            _sale('b', 1000, day: '2026-08-11'),
            _sale('c', 1001, day: '2026-08-12'),
          ],
        ),
        visits: const [],
      );
      expect(r.averageCheck, closeTo(1000.333, 0.001));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_user)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(null),
            ),
            periodReportProvider.overrideWith((ref, range) async => r),
          ],
          child: const MaterialApp(home: ReportsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final tile = find.ancestor(
        of: find.text('Средний чек'),
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_InfoTile',
        ),
      );
      expect(tile, findsOneWidget);
      expect(
        find.descendant(of: tile, matching: find.text(formatMoney('1000'))),
        findsOneWidget,
      );
      expect(find.textContaining(',333'), findsNothing);
      // Выгрузка уходит из системы и живёт своей жизнью: там — точное
      // значение расчёта, а не экранное округление.
      final row = periodReportXlsxRows(
        r,
        paymentsOn: true,
      ).firstWhere((x) => x[1] == 'Средний чек');
      expect(row[3], r.averageCheck);
    });
  });

  // ── 3. Чип периода: контраст выбранного ─────────────────────────────────
  group('Полоса периода: выбранный чип читается', () {
    for (final dark in <bool>[false, true]) {
      testWidgets('«30 дней» и «Сравнивать…» — контраст ≥ 4,5 '
          '(${dark ? 'тёмная' : 'светлая'})', (tester) async {
        _size(tester, const Size(1440, 400));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authControllerProvider.overrideWith(() => _FakeAuth(_user)),
              financePeriodProvider.overrideWith(
                (ref) => PeriodSelection.of(PeriodPreset.last30),
              ),
              financeCompareProvider.overrideWith((ref) => true),
            ],
            child: MaterialApp(
              theme: dark ? KozTheme.dark() : KozTheme.light(),
              home: const Scaffold(body: FinancePeriodBar()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Finder chip(String label) =>
            find.ancestor(of: find.text(label), matching: find.byType(RawChip));
        Color bg(String label) {
          final ink = tester.widget<Ink>(
            find.descendant(of: chip(label), matching: find.byType(Ink)).first,
          );
          return (ink.decoration! as ShapeDecoration).color!;
        }

        Color fg(String label) => tester
            .renderObject<RenderParagraph>(find.text(label))
            .text
            .style!
            .color!;

        BorderSide side(String label) {
          final m = tester.widget<Material>(
            find
                .descendant(of: chip(label), matching: find.byType(Material))
                .first,
          );
          return (m.shape! as OutlinedBorder).side;
        }

        const selected = <String>['30 дней', 'Сравнивать с прошлым периодом'];
        for (final l in <String>[...selected, 'Сегодня', 'Этот месяц']) {
          final c = _contrast(fg(l), bg(l));
          expect(
            c,
            greaterThanOrEqualTo(4.5),
            reason: '«$l»: ${fg(l)} на ${bg(l)} — контраст $c',
          );
        }
        // Выбранный отличается от невыбранного не только галочкой.
        expect(
          bg('30 дней') != bg('Сегодня') ||
              side('30 дней').color != side('Сегодня').color,
          isTrue,
        );
      });
    }
  });

  // ── 4. Глифы: только те, что есть в Golos Text и Manrope ────────────────
  group('Глифы поверхностей есть в шрифтах', () {
    final golos = _cmap('fonts/GolosText.ttf');
    final manrope = _cmap('fonts/Manrope.ttf');

    test('чтение cmap сверено с fontTools', () {
      // Сторож без проверки самого чтения ничего не охраняет: значения —
      // из fontTools (`TTFont(...).getBestCmap()`).
      expect(golos, contains(0x0416)); // Ж
      expect(manrope, contains(0x0416));
      expect(golos, contains(0x2248)); // ≈
      expect(golos, contains(0x20B8)); // ₸
      expect(manrope, isNot(contains(0x20B8)));
      expect(golos, isNot(contains(0x2211))); // ∑
      expect(manrope, contains(0x2211));
      expect(golos, isNot(contains(0x2194))); // ↔
      expect(manrope, isNot(contains(0x2194)));
    });

    test('в коде поверхностей нет символов, которых нет в шрифтах', () {
      final missing = <String>[];
      for (final root in _glyphScope) {
        for (final f in _dartFiles(root)) {
          final lines = f.readAsLinesSync();
          for (var i = 0; i < lines.length; i++) {
            final line = lines[i];
            if (line.trimLeft().startsWith('//')) continue;
            final code = line.replaceFirst(RegExp(r'\s//\s.*$'), '');
            for (final r in code.runes) {
              if (r < 0x80) continue;
              if (golos.contains(r) && manrope.contains(r)) continue;
              missing.add(
                '${f.path}:${i + 1}: «${String.fromCharCode(r)}» '
                'U+${r.toRadixString(16).toUpperCase()}',
              );
            }
          }
        }
      }
      expect(missing, isEmpty, reason: missing.join('\n'));
    });
  });

  // ── 5. Цвет значка отчёта ───────────────────────────────────────────────
  group('Значок отчёта: закреплённый цвет — только по смыслу', () {
    for (final dark in <bool>[false, true]) {
      testWidgets('«Расходы» — терракота, и только они '
          '(${dark ? 'тёмная' : 'светлая'})', (tester) async {
        late ChartPalette p;
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? KozTheme.dark() : KozTheme.light(),
            home: Builder(
              builder: (c) {
                p = ChartPalette.of(c);
                return const SizedBox();
              },
            ),
          ),
        );
        ReportDefinition def(String id) =>
            kFinanceReports.firstWhere((d) => d.id == id);
        expect(reportAccent(def('expenses'), p), p.expense);
        final byMeaning = <String, Color>{
          'income': p.accrued,
          'expenses': p.expense,
          'cashflow': p.income,
          'methods': p.income,
          'refunds': p.refunds,
          'cashbook': p.cash,
          'shifts': p.cash,
        };
        final reserved = <Color>{
          p.income,
          p.debtPayments,
          p.accrued,
          p.accruedInvoices,
          p.expense,
          p.result,
          p.saldo,
          p.transfer,
          p.refunds,
          p.previous,
          p.other,
        };
        for (final d in kFinanceReports) {
          final a = reportAccent(d, p);
          if (reserved.contains(a)) {
            expect(
              a,
              byMeaning[d.id],
              reason:
                  '«${d.title}»: цвет $a закреплён за другим смыслом в '
                  'графиках',
            );
          }
        }
        final groups = <Color>[
          for (final g in kReportGroups)
            if (g != kReportGroupMoney && g != kReportGroupCash)
              reportGroupColor(g, p),
        ];
        for (final c in groups) {
          expect(reserved.contains(c), isFalse, reason: '$c');
        }
        expect(groups.toSet().length, groups.length);
      });
    }

    testWidgets('каталог: значок «Расходы» терракотовый, «Кассового '
        'отчёта» — нет', (tester) async {
      _size(tester, const Size(1440, 1800));
      final now = DateTime.now();
      final range = PeriodSelection.of(PeriodPreset.thisMonth).range;
      final load = mergeClinicLoads(
        <ClinicLoad>[
          buildClinicLoad(
            const ClinicRaw(
              clinicId: 'c1',
              clinicName: 'Цадмир',
              payments: RawSection.empty,
              receivables: ReceivablesRaw(invoices: RawSection.empty),
            ),
            range: range,
            today: now,
          ),
        ],
        range: range,
        today: now,
      );
      final ledger = load.compute();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authControllerProvider.overrideWith(() => _FakeAuth(_user)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(null),
            ),
            currentFinanceLoadProvider.overrideWith((ref) async => load),
            currentLedgerProvider.overrideWith((ref) async => ledger),
            previousLedgerProvider.overrideWith((ref) async => null),
          ],
          child: const MaterialApp(home: Scaffold(body: FinanceReportsTab())),
        ),
      );
      await tester.pumpAndSettle();
      final expenses = tester.widget<Icon>(
        find.byIcon(Icons.shopping_cart_outlined),
      );
      expect(expenses.color, ChartHex.expense);
      final cashbook = tester.widget<Icon>(
        find.byIcon(Icons.account_balance_wallet_outlined),
      );
      expect(cashbook.color, isNot(ChartHex.expense));
    });
  });

  // ── 6. Графики «Обзора» ─────────────────────────────────────────────────
  group('Динамика пациентов', () {
    FinanceLedger ledger(DateTime from, int days, List<int> perDay) =>
        FinanceLedger.compute(
          LedgerInput(
            range: DateRange(from, from.add(Duration(days: days - 1))),
            today: DateTime(2026, 9, 1),
            payments: <Payment>[
              for (var d = 0; d < perDay.length; d++)
                for (var k = 0; k < perDay[d]; k++)
                  _sale(
                    'p$d-$k',
                    500,
                    day: DateRange.iso(from.add(Duration(days: d))),
                    patient: 'pt$d-$k',
                  ),
            ],
          ),
        );

    Future<void> pump(
      WidgetTester tester,
      FinanceLedger cur,
      FinanceLedger? prev,
    ) async {
      _size(tester, const Size(900, 900));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PatientsTimeCard(
                current: cur,
                previous: prev,
                periodLabel: 'август',
                previousLabel: 'июль',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('нет точки прошлого периода — разрыв линии (nullSpot), а '
        'не соединение через пропуск', (tester) async {
      final cur = ledger(DateTime(2026, 8, 1), 5, <int>[2, 3, 1, 4, 2]);
      // Прошлый период на день короче: у пятой точки прошлого нет.
      final prev = ledger(DateTime(2026, 7, 27), 4, <int>[1, 2, 2, 3]);
      await pump(tester, cur, prev);
      final chart = tester.widget<LineChart>(find.byType(LineChart));
      final spots = chart.data.lineBarsData[1].spots;
      expect(spots.length, 5, reason: 'точка на каждый слот, по индексу');
      expect(spots[4].isNull(), isTrue);
      expect(spots[3], const FlSpot(3, 3));
    });

    testWidgets('последнее значение подписано над точкой', (tester) async {
      final cur = ledger(DateTime(2026, 8, 1), 5, <int>[2, 3, 1, 4, 7]);
      await pump(tester, cur, null);
      final label = find.byKey(const ValueKey<String>('patients-last-label'));
      expect(label, findsOneWidget);
      expect(tester.widget<Text>(label).data, '7');
      // Точка — по той же геометрии, что у графика: ось слева 36 px,
      // подписи снизу 24 px, x от −0,5 до n − 0,5.
      final box = tester.getRect(find.byType(LineChart));
      const n = 5;
      final step = math.max(1.0, chartNiceStep(7)).ceilToDouble();
      final maxY = math.max(step, (7 / step).ceil() * step);
      final plotW = box.width - 36;
      final plotH = box.height - 24;
      final dot = Offset(
        box.left + 36 + (n - 1 + 0.5) / n * plotW,
        box.top + (1 - 7 / maxY) * plotH,
      );
      final r = tester.getRect(label);
      expect(r.overlaps(Rect.fromCircle(center: dot, radius: 6)), isFalse);
      expect(r.left <= dot.dx && r.right >= dot.dx, isTrue, reason: '$r $dot');
      expect((r.bottom - dot.dy).abs(), lessThan(30), reason: '$r $dot');
    });
  });

  group('Доходы, расходы и результат: выноска подписи', () {
    Future<Rect> pump(WidgetTester tester, List<FlowPoint> pts) async {
      tester.view.physicalSize = const Size(800, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 600,
                child: FlowColumnChart(points: pts, onTap: (_, _) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const axisW = 48.0;
      final geo = ColumnGeometry.compute(
        columns: FlowColumnChart.columnsOf(pts),
        size: const Size(
          600 - axisW,
          260 - ColumnChart.topPad - ColumnChart.axisBand,
        ),
        labels: ColumnLabels.none,
      );
      final origin =
          tester.getTopLeft(find.byType(FlowColumnChart)) +
          const Offset(axisW, ColumnChart.topPad);
      final last = pts.length - 1;
      return Rect.fromCircle(
        center: origin + Offset(geo.x(last), geo.y(pts[last].result!)),
        radius: 4,
      );
    }

    testWidgets('подпись поднята над соседним столбцом — 1 px выноска до '
        'точки', (tester) async {
      final dot = await pump(tester, <FlowPoint>[
        for (var i = 0; i < 19; i++)
          FlowPoint(label: '${i + 1}', net: 50000, expenses: 0, result: 50000),
        const FlowPoint(
          label: '20',
          net: 5000,
          expenses: 0,
          result: 5000,
          running: true,
        ),
      ]);
      final leader = find.byKey(const ValueKey<String>('flow-leader'));
      expect(leader, findsOneWidget);
      final l = tester.getRect(leader);
      final label = tester.getRect(find.text('+5 тыс'));
      expect(l.width, 1);
      expect((l.center.dx - dot.center.dx).abs(), lessThanOrEqualTo(1));
      expect((l.top - label.bottom).abs(), lessThanOrEqualTo(2));
      expect(l.bottom, lessThanOrEqualTo(dot.top));
      expect(l.bottom, greaterThan(dot.top - 6));
    });

    testWidgets('подпись на своём месте — выноски нет', (tester) async {
      await pump(tester, <FlowPoint>[
        for (var i = 0; i < 20; i++)
          FlowPoint(label: '${i + 1}', net: 5000, expenses: 0, result: 5000),
      ]);
      expect(find.text('+5 тыс'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('flow-leader')), findsNothing);
    });
  });
}
