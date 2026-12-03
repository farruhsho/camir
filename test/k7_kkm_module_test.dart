import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/module_access.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/finance/application/kkm_providers.dart';
import 'package:cadmir/features/finance/data/kkm_repository.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/presentation/finance_screen.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/data/cash_register_repository.dart'
    show ShiftCloseResult, ShiftDocsLoad;
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/refunds_repository.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_summary.dart';
import 'package:cadmir/features/payments/domain/fiscal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_dialogs.dart';
import 'package:cadmir/features/payments/presentation/cash_shift_line_card.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Модуль «ККМ» (K7): клиника без кассового аппарата не видит ККМ нигде.
///
/// ЗАЧЕМ. ККМ была частью «Кассы», и клиника, у которой аппарата нет вовсе,
/// получала его повсюду: окно закрытия смены писало «N чеков без номера
/// ККМ», отчёт смены на экране, в PDF и Excel — раздел «ККМ», история и
/// «Финансы» — пометки «без чека ККМ» у каждой смены, в меню висел «ККМ».
/// Здесь проверено, что без модуля всего этого нет, что «чеков без номера»
/// не «0», а «не применяется» (null), и ЗЕРКАЛО: с модулем всё как раньше.
///
/// Правила (коллекции ККМ и привязка номера чека под moduleOn('kkm')) —
/// в test/rules/rules.test.js, блок «Модуль «ККМ»».

final CashShift _open = CashShift(
  id: 's1',
  day: '2026-12-03',
  openingAmount: 500,
  openedAt: DateTime(2026, 12, 3, 8),
  status: kShiftOpen,
);

/// Наличный платёж без номера чека — у клиники с ККМ это «пропуск».
Payment _pay(String id, {String? fiscal, String method = kPayCash}) => Payment(
  id: id,
  patientName: 'Пациент $id',
  items: const <PaymentItem>[PaymentItem(service: 'Приём', price: 1000)],
  total: 1000,
  method: method,
  status: kPayPaid,
  day: '2026-12-03',
  shiftId: 's1',
  createdAt: DateTime(2026, 12, 3, 10),
  fiscalNumber: fiscal,
);

final List<Payment> _payments = <Payment>[
  _pay('p1'),
  _pay('p2', fiscal: 'Ф-1'),
  _pay('p3', method: kPayTransfer),
];

ShiftReport _report({required bool kkm}) =>
    ShiftReport.compute(shift: _open, payments: _payments, kkm: kkm);

/// Закрытая смена со снимком, сохранённым ДО модуля «ККМ»: в нём два чека
/// без номера — так выглядят снимки всех смен клиники «Цадмир».
CashShift _closedWithGaps() => CashShift(
  id: 's0',
  day: '2026-12-02',
  openingAmount: 500,
  openedAt: DateTime(2026, 12, 2, 8),
  closedAt: DateTime(2026, 12, 2, 20),
  countedAmount: 1500,
  expectedAmount: 1500,
  difference: 0,
  status: kShiftClosed,
  report: const ShiftReport(
    opening: 500,
    expectedCash: 1500,
    counted: 1500,
    difference: 0,
    fiscalGapIds: <String>['a', 'b'],
  ),
);

/// Подставная база: любое обращение — ошибка. Нужна, чтобы проверить, что
/// репозиторий отказывает ДО чтения и записи.
class _NoDb implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('обращение к базе');
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeKkm implements KkmRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _showDialog(WidgetTester tester, Widget dialog) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  showDialog<void>(context: ctx, builder: (_) => dialog),
              child: const Text('открыть'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('открыть'));
  await tester.pumpAndSettle();
}

void main() {
  group(
    'домен: без модуля «ККМ» чеков без номера не 0, а «не применяется»',
    () {
      test('compute: без модуля — null; с модулем — пропуски как раньше', () {
        final off = _report(kkm: false);
        expect(off.fiscalGapIds, isNull);
        expect(off.fiscalGapCount, isNull);
        expect(off.kkmApplies, isFalse);
        // Зеркало: наличный без номера — пропуск, с номером и перевод — нет.
        final on = _report(kkm: true);
        expect(on.fiscalGapIds, <String>['p1']);
        expect(on.fiscalGapCount, 1);
        expect(on.kkmApplies, isTrue);
      });

      test('деньги от модуля не зависят', () {
        final off = _report(kkm: false);
        final on = _report(kkm: true);
        expect(off.expectedCash, on.expectedCash);
        expect(off.income.total, on.income.total);
        expect(off.income.count, on.income.count);
      });

      test(
        'снимок без модуля — без ключа fiscal и читается обратно как null',
        () {
          final off = _report(kkm: false).withCounted(2500);
          expect(
            off.fiscalGapIds,
            isNull,
            reason: 'withCounted не теряет «нет»',
          );
          final map = off.toMap();
          expect(map.containsKey('fiscal'), isFalse);
          expect(ShiftReport.fromMap(map)!.fiscalGapCount, isNull);
          // Зеркало: с модулем ключ есть, номера пропусков сохраняются.
          final on = _report(kkm: true).toMap();
          expect(on['fiscal'], <String, dynamic>{
            'gap_count': 1,
            'gap_ids': <String>['p1'],
          });
          expect(ShiftReport.fromMap(on)!.fiscalGapIds, <String>['p1']);
        },
      );

      test('снимок с fiscal без списка номеров — 0, а не «не применяется»', () {
        final r = ShiftReport.fromMap(<String, dynamic>{
          'v': 1,
          'opening': 0,
          'expected_cash': 0,
          'fiscal': <String, dynamic>{'gap_count': 0},
        })!;
        expect(r.fiscalGapCount, 0);
      });

      test('forKkm: старый снимок без модуля — без чеков; с модулем — как '
          'есть', () {
        final snap = _closedWithGaps().report!;
        expect(snap.forKkm(false).fiscalGapCount, isNull);
        expect(snap.forKkm(false).expectedCash, snap.expectedCash);
        expect(identical(snap.forKkm(true), snap), isTrue);
        // Снимок, закрытый без модуля, задним числом чеков не получает.
        final closedOff = _report(kkm: false);
        expect(closedOff.forKkm(true).fiscalGapCount, isNull);
      });

      test('CashSummary.of и forShift передают признак в отчёт', () {
        CashSummary of({required bool kkm, CashShift? shift}) => CashSummary.of(
          shift: shift,
          payments: _payments,
          refunds: const <Payment>[],
          withdrawals: const [],
          expenses: const [],
          kkm: kkm,
        );
        expect(of(kkm: false, shift: _open).report.fiscalGapCount, isNull);
        expect(of(kkm: false).report.fiscalGapCount, isNull);
        expect(of(kkm: true, shift: _open).report.fiscalGapCount, 1);
        expect(of(kkm: true).report.fiscalGapCount, 1);
        final forShift = CashSummary.forShift(
          shift: _open,
          payments: _payments,
          refunds: const <Payment>[],
          withdrawals: const [],
          expenses: const [],
          kkm: false,
        );
        expect(forShift.report.fiscalGapCount, isNull);
      });

      test('документы смены: reportFor(kkm) — тот же признак', () {
        final load = ShiftDocsLoad(docs: ShiftDocs(payments: _payments));
        expect(load.reportFor(_open, kkm: false).fiscalGapCount, isNull);
        expect(load.reportFor(_open).fiscalGapCount, 1);
      });

      test('закрытие смены без модуля пишет снимок без fiscal', () {
        final off = buildShiftCloseUpdate(
          report: _report(kkm: false).withCounted(2500),
          by: 'u1',
          serverTime: 'ts',
        );
        expect((off['report'] as Map).containsKey('fiscal'), isFalse);
        expect(off.containsKey('fiscal_gap_count'), isFalse);
        final on = buildShiftCloseUpdate(
          report: _report(kkm: true).withCounted(2500),
          by: 'u1',
          serverTime: 'ts',
        );
        expect((on['report'] as Map)['fiscal'], isNotNull);
      });
    },
  );

  group('интерфейс: без модуля о ККМ ни слова, с модулем — как раньше', () {
    test('пояснение о чеках без номера', () {
      expect(fiscalGapNote(null), isNull);
      expect(fiscalGapNote(0), isNull);
      expect(fiscalGapNote(2), contains('без номера ККМ'));
    });

    test('отчёт смены (экран, PDF, Excel): раздел ККМ только с модулем', () {
      final off = shiftReportRows(_report(kkm: false));
      expect(off.where((r) => r.label.contains('ККМ')), isEmpty);
      expect(
        off.where((r) => (r.text ?? '').contains('ККМ')),
        isEmpty,
        reason: 'ни строки, ни текста о ККМ',
      );
      final on = shiftReportRows(_report(kkm: true));
      expect(on.map((r) => r.label), containsAll(<String>['ККМ']));
      expect(
        on.firstWhere((r) => r.label == 'Чеков без номера ККМ').text,
        '1 — попадут в реестр ККМ',
      );
      // С модулем и без пропусков — «нет», а не пусто.
      final clean = shiftReportRows(
        ShiftReport.compute(
          shift: _open,
          payments: <Payment>[_pay('p2', fiscal: 'Ф-1')],
        ),
      );
      expect(
        clean.firstWhere((r) => r.label == 'Чеков без номера ККМ').text,
        'нет',
      );
    });

    test('строка смены: «без чека ККМ» только с модулем', () {
      final line = ShiftLine(
        key: 's0',
        label: 'Смена 02.12',
        shift: _closedWithGaps(),
      );
      expect(shiftLineFiscalFlag(line, kkm: false), isNull);
      expect(shiftLineFiscalFlag(line, kkm: true), 'без чека ККМ: 2');
    });

    testWidgets('окно закрытия смены без модуля о ККМ молчит', (tester) async {
      await _showDialog(
        tester,
        CashCloseShiftDialog(
          shift: _open,
          report: _report(kkm: false),
          onClose: (_, _, _) async => throw UnimplementedError(),
        ),
      );
      expect(find.byKey(const Key('cash-close-fiscal')), findsNothing);
      expect(find.textContaining('ККМ'), findsNothing);
      // Пересчёт по-прежнему спрашивается.
      expect(find.byKey(const Key('cash-close-counted')), findsOneWidget);
    });

    testWidgets('окно закрытия смены с модулем — пояснение и раздел ККМ', (
      tester,
    ) async {
      await _showDialog(
        tester,
        CashCloseShiftDialog(
          shift: _open,
          report: _report(kkm: true),
          onClose: (_, _, _) async => throw UnimplementedError(),
        ),
      );
      expect(find.byKey(const Key('cash-close-fiscal')), findsOneWidget);
      expect(find.text('Чеков без номера ККМ'), findsOneWidget);
    });

    // Каждый вариант — отдельным тестом: открытое окно прошлого варианта
    // перекрыло бы кнопку следующего.
    for (final kkm in <bool>[false, true]) {
      testWidgets(
        'итог закрытия, модуль «ККМ» ${kkm ? 'включён — пояснение' : 'выключен — ни слова'}',
        (tester) async {
          await _showDialog(
            tester,
            CashShiftClosedDialog(
              result: ShiftCloseResult(
                shift: _open,
                report: _report(kkm: kkm).withCounted(2500),
                releasedLock: true,
              ),
              onPrint: () async {},
            ),
          );
          expect(find.text('Смена закрыта'), findsOneWidget);
          expect(find.textContaining('ККМ'), kkm ? findsWidgets : findsNothing);
        },
      );
    }

    test(
      'отчёт «По каждой смене»: колонка «Без чека ККМ» только с модулем',
      () {
        final input = LedgerInput(
          range: DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31)),
          today: DateTime(2026, 12, 3, 15),
          shifts: <CashShift>[_closedWithGaps()],
          postCloseAdjustments: const [],
        );
        ReportContext ctx({required bool kkm}) => ReportContext(
          ledger: FinanceLedger.compute(input),
          input: input,
          periodLabel: 'декабрь 2026',
          today: DateTime(2026, 12, 3, 15),
          kkm: kkm,
        );
        final off = buildReport(kReportShifts, ctx(kkm: false));
        expect(off.columns.map((c) => c.key), isNot(contains('fiscalGaps')));
        expect(
          off.columns.map((c) => c.label).where((l) => l.contains('ККМ')),
          isEmpty,
        );
        for (final r in off.rows) {
          expect(r.values.containsKey('fiscalGaps'), isFalse);
        }
        // Зеркало: колонка есть, значение — из снимка.
        final on = buildReport(kReportShifts, ctx(kkm: true));
        expect(on.columns.map((c) => c.key), contains('fiscalGaps'));
        final row = on.rows.firstWhere((r) => r.id == 's0');
        expect(row.values['fiscalGaps'], 2);
        // withAudit не теряет признак.
        expect(ctx(kkm: false).withAudit(null).kkm, isFalse);
      },
    );

    testWidgets('«Финансы»: вкладка «ККМ» только с модулем', (tester) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // Кассир: kkm.manage без finance.view — до «Финансов» он доходит
      // только ради ККМ.
      const cashier = AuthUser(
        id: 'u1',
        email: 'c@c.kg',
        fullName: 'Кассир',
        permissions: <String>['payments.read', 'kkm.manage'],
      );
      Widget app({required bool kkm}) => ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(cashier)),
          kkmEnabledProvider.overrideWithValue(kkm),
          kkmRepositoryProvider.overrideWithValue(_FakeKkm()),
          kkmShiftsProvider.overrideWith(
            (ref) async => const KkmShiftList(items: []),
          ),
        ],
        child: const MaterialApp(home: FinanceScreen()),
      );
      await tester.pumpWidget(app(kkm: false));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Tab, 'ККМ'), findsNothing);
      expect(find.textContaining('ККМ'), findsNothing);

      await tester.pumpWidget(app(kkm: true));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Tab, 'ККМ'), findsOneWidget);
    });
  });

  group('данные: без модуля ККМ не запрашивается и не пишется', () {
    test('фискальные смены не запрашиваются — объяснение словами', () async {
      final container = ProviderContainer(
        overrides: [kkmEnabledProvider.overrideWithValue(false)],
      );
      addTearDown(container.dispose);
      final sub = container.listen(kkmShiftsProvider, (_, _) {});
      addTearDown(sub.close);
      await expectLater(
        container.read(kkmShiftsProvider.future),
        throwsA(
          isA<KkmException>().having(
            (e) => e.message,
            'message',
            contains('«ККМ»'),
          ),
        ),
      );
    });

    test('номер чека к платежу и возврату — отказ ДО базы', () async {
      final payments = PaymentsRepository(_NoDb(), kkmOn: () => false);
      final refunds = RefundsRepository(_NoDb(), kkmOn: () => false);
      final refused = isA<PaymentException>().having(
        (e) => e.message,
        'message',
        kKkmModuleOffMessage,
      );
      await expectLater(
        payments.attachFiscalNumber('p1', 'Ф-1'),
        throwsA(refused),
      );
      await expectLater(
        payments.attachFiscalRefundNumber('p1', 'Ф-В-1'),
        throwsA(refused),
      );
      await expectLater(
        refunds.attachFiscalNumber('r1', 'Ф-В-2'),
        throwsA(refused),
      );
      // Зеркало: с модулем проверка пройдена, дальше — обращение к базе.
      final on = PaymentsRepository(_NoDb(), kkmOn: () => true);
      await expectLater(
        on.attachFiscalNumber('p1', 'Ф-1'),
        throwsA(isA<StateError>()),
      );
      final onRefunds = RefundsRepository(_NoDb(), kkmOn: () => true);
      await expectLater(
        onRefunds.attachFiscalNumber('r1', 'Ф-В-2'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('сторож: отчёт смены везде получает признак модуля «ККМ»', () {
    // Признак модуля — один источник (kkmEnabledProvider), но доходит до
    // отчёта только если его передали. Забытый `kkm:` молча вернул бы
    // «N чеков без номера ККМ» клинике без аппарата: параметр по умолчанию
    // `true` — ради тестов и прежнего поведения, а не для экранов.
    test('вызовы вне домена передают kkm:', () {
      final missing = kkmCallsWithoutFlag(Directory('lib'));
      expect(
        missing,
        isEmpty,
        reason:
            'Эти вызовы считают отчёт смены без признака модуля «ККМ». '
            'Передайте kkm: ref.watch(kkmEnabledProvider) (или kkm-замыкание '
            'репозитория), либо внесите место в _kkmExempt с объяснением:\n  '
            '${missing.join('\n  ')}',
      );
    });

    test('сторож видит то, что охраняет', () {
      final dir = Directory.systemTemp.createTempSync('k7_guard');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/lib/features/x/data/x.dart')
        ..createSync(recursive: true);
      f.writeAsStringSync('''
final a = CashSummary.of(
  shift: s,
  payments: p,
);
final b = load.reportFor(shift, counted: 1);
final c = docs.reportFor(shift, kkm: kkm);
ShiftReport reportFor(CashShift shift, {num? counted}) => x;
''');
      final found = kkmCallsWithoutFlag(Directory('${dir.path}/lib'));
      expect(found, hasLength(2), reason: found.join('\n'));
      expect(found.first, contains('CashSummary.of'));
      expect(found.last, contains('reportFor'));
      // Сама проверка по настоящему коду нашла бы вызовы — иначе зелёный
      // сторож ничего бы не значил.
      expect(kkmCallSites(Directory('lib')), greaterThanOrEqualTo(5));
    });
  });

  test('каталог: «ККМ» — модуль, а пункт «ККМ» — под ним', () {
    expect(kAllModules, contains(kModKkm));
    expect(moduleInfo(kModKkm)!.requires, contains(kModPayments));
  });
}

/// Места вне домена, где отчёт смены считают без признака модуля, и
/// почему это не ошибка.
const Map<String, String> _kkmExempt = <String, String>{
  'lib/features/payments/data/cash_history_repository.dart':
      'Сводка истории за период (CashHistory.summary): экраны берут из неё '
      'деньги, о ККМ она не показывает ничего — пометки смен идут через '
      'ShiftLineCard(kkm:).',
  'lib/features/finance/presentation/overview/overview_sheets.dart':
      'Разбивка остатка наличных открытой смены: из отчёта берутся только '
      'суммы ящика.',
};

final RegExp _kkmCall = RegExp(
  r'(CashSummary\.of\(|CashSummary\.forShift\(|ShiftReport\.compute\(|'
  r'ShiftReport\.fromScoped\(|\breportFor\()',
);

Iterable<(String, String)> _kkmCalls(Directory lib) sync* {
  for (final e in lib.listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final path = e.path.replaceAll(r'\', '/');
    // Домен — чистые функции: признак приходит в них параметром.
    if (path.contains('/domain/')) continue;
    final rel = path.substring(path.indexOf('lib/'));
    final src = e.readAsStringSync();
    for (final m in _kkmCall.allMatches(src)) {
      // Объявление метода (`ShiftReport reportFor(`) — не вызов.
      final before = src.substring(
        (m.start - 12).clamp(0, src.length),
        m.start,
      );
      if (before.endsWith('ShiftReport ')) continue;
      final lineStart = src.lastIndexOf('\n', m.start) + 1;
      if (src.substring(lineStart, m.start).trimLeft().startsWith('//')) {
        continue;
      }
      var depth = 0;
      var i = m.end - 1;
      for (; i < src.length; i++) {
        if (src[i] == '(') depth++;
        if (src[i] == ')' && --depth == 0) break;
      }
      yield (rel, src.substring(m.start, i + 1));
    }
  }
}

/// Сколько вызовов сторож разобрал (чтобы «ничего не нашёл» не сходило за
/// «всё в порядке»).
int kkmCallSites(Directory lib) => _kkmCalls(lib).length;

/// Вызовы, считающие отчёт смены без `kkm:` (вне [_kkmExempt]).
List<String> kkmCallsWithoutFlag(Directory lib) => <String>[
  for (final (file, call) in _kkmCalls(lib))
    if (!call.contains('kkm:') && !_kkmExempt.containsKey(file))
      '$file: ${call.split('\n').first}',
];
