import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_sheets.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Волна 6, исполнитель Z: хвосты волны 5 в отчётах 3–4 и в листе «Остаток
/// наличных» при НЕПОЛНЫХ данных (раздел усечён потолком выборки или в нём
/// есть нечитаемые документы). Каждый пункт — сценарием находки (теперь
/// верно) и зеркалом: при полных данных законные числа, в том числе
/// настоящий 0, на месте.

final DateRange _dec = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
final DateTime _today = DateTime(2026, 12, 3, 15);

Payment _pay(
  String id,
  String day,
  num total, {
  required String shiftId,
  String method = kPayCash,
}) => Payment(
  id: id,
  clinicId: 'c1',
  patientId: 'p$id',
  patientName: 'Пациент $id',
  items: <PaymentItem>[PaymentItem(service: 'Приём', price: total)],
  total: total,
  method: method,
  status: kPayPaid,
  day: day,
  shiftId: shiftId,
  createdBy: 'k1',
  createdAt: DateTime.parse('${day}T10:00:00'),
);

CashAdjustment _adj(
  String id,
  String type,
  num amount, {
  required String shiftId,
  String day = '2026-12-03',
}) => CashAdjustment(
  id: id,
  clinicId: 'c1',
  type: type,
  amount: amount,
  method: kPayCash,
  reason: 'Размен из сейфа',
  day: day,
  shiftId: shiftId,
  createdBy: 'k1',
  createdAt: DateTime.parse('${day}T11:00:00'),
);

/// Закрытая смена 01.12: на начало 500, приход 1000 наличными (P1),
/// ожидалось и пересчитано 1500.
final CashShift _s1 = CashShift(
  id: 's1',
  day: '2026-12-01',
  openedAt: DateTime(2026, 12, 1, 8),
  openedBy: 'k1',
  closedAt: DateTime(2026, 12, 1, 20),
  closedBy: 'k1',
  openingAmount: 500,
  countedAmount: 1500,
  expectedAmount: 1500,
  difference: 0,
  status: kShiftClosed,
  report: const ShiftReport(
    opening: 500,
    expectedCash: 1500,
    counted: 1500,
    difference: 0,
  ),
);

/// Открытая сегодня смена: на начало 300, приход 1200 наличными (P2).
final CashShift _s2 = CashShift(
  id: 's2',
  day: '2026-12-03',
  openedAt: DateTime(2026, 12, 3, 8),
  openedBy: 'k1',
  openingAmount: 300,
  status: kShiftOpen,
);

final Payment _p1 = _pay('P1', '2026-12-01', 1000, shiftId: 's1');
final Payment _p2 = _pay('P2', '2026-12-03', 1200, shiftId: 's2');

LedgerInput _input({
  List<Payment>? payments,
  List<CashAdjustment> adjustments = const <CashAdjustment>[],
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) => LedgerInput(
  range: _dec,
  today: _today,
  payments: payments ?? <Payment>[_p1, _p2],
  shifts: <CashShift>[_s1, _s2],
  openShift: _s2,
  adjustments: adjustments,
  completeness: completeness,
  postCloseAdjustments: const <CashAdjustment>[],
  staffNames: const <String, String>{'k1': 'Кассир'},
  clinicNames: const <String, String>{'c1': 'Цадмир'},
);

ReportContext _ctx(LedgerInput input) => ReportContext(
  ledger: FinanceLedger.compute(input),
  input: input,
  periodLabel: 'декабрь 2026',
  today: _today,
  clinicLabel: 'Цадмир',
);

ReportTable _table(
  ReportContext ctx,
  ReportDefinition def, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReportTable(buildReport(def, ctx, f), const ReportViewState());

ReportRow _row(ReportTable t, String id) =>
    t.rows.firstWhere((r) => r.id == id);

/// Платёж P1 закрытой смены s1 не попал в выборку: платежи прочитаны не
/// все. Смены прочитаны полностью.
final LedgerCompleteness _payTruncated = const LedgerCompleteness(
  truncated: <String>{kSecPayments},
);

void main() {
  // ─────────────────────────────────────────────────────────────────────────
  group('Отчёт 4 «По сменам»: платежи смены не попали в выборку', () {
    final partial = _ctx(
      _input(payments: <Payment>[_p2], completeness: _payTruncated),
    );

    test('«Поступило» и «Движение» — «—», а не 0; как в отчёте 5', () {
      final r4 = _table(partial, kReportCashbook);
      final s1 = _row(r4, 's1');
      expect(s1['received'], isNull);
      expect(s1['saldo'], isNull);
      expect(s1['closing'], isNull);
      expect(s1.marks, contains(kFlowPartialMark));
      // Отчёт 5 о той же смене говорит то же самое.
      final r5 = _table(partial, kReportShifts);
      expect(_row(r5, 's1')['received'], isNull);
      expect(s1['received'], _row(r5, 's1')['received']);
    });

    test('найденное — «не меньше»: у смены с найденным платежом число', () {
      final r4 = _table(partial, kReportCashbook);
      final s2 = _row(r4, 's2');
      expect(s2['received'], 1200);
      // Движение со знаком по части операций не ограничено — «—».
      expect(s2['saldo'], isNull);
      expect(r4.totals['received'], 1200);
      expect(r4.totals.isPartial('received'), isTrue);
      expect(
        formatReportTotal(
          r4.totals,
          r4.columns.firstWhere((c) => c.key == 'received'),
        ),
        startsWith('не менее'),
      );
      expect(r4.totals['saldo'], isNull);
    });

    test('предупреждение словами и подсказка к итогу периода', () {
      final data = buildReport(kReportCashbook, partial);
      expect(
        data.warnings.join(' '),
        contains('Сальдо (движение) по строкам не посчитано'),
      );
      // Не упали корректировки — и предупреждения о них нет: их числа в
      // таблице настоящие.
      expect(
        data.warnings.join(' '),
        isNot(contains('Корректировки и поправки закрытых смен')),
      );
      final movement = data.summary.firstWhere(
        (f) => f.label == 'Движение наличных за период',
      );
      expect(movement.hint, 'по неполным данным — может измениться');
    });

    test('зеркало: полные данные — числа на месте, пометок нет', () {
      final full = _ctx(_input());
      final r4 = _table(full, kReportCashbook);
      expect(_row(r4, 's1')['received'], 1000);
      expect(_row(r4, 's1')['saldo'], 1000);
      expect(_row(r4, 's1')['closing'], 1500);
      expect(_row(r4, 's2')['saldo'], 1200);
      expect(r4.totals['saldo'], full.totals.cashMovement);
      expect(r4.totals.isPartial('received'), isFalse);
      for (final r in r4.rows) {
        expect(r.marks, isNot(contains(kFlowPartialMark)), reason: r.id);
      }
      final data = buildReport(kReportCashbook, full);
      expect(data.warnings.join(' '), isNot(contains('Сальдо (движение)')));
      expect(
        data.summary
            .firstWhere((f) => f.label == 'Движение наличных за период')
            .hint,
        isNull,
      );
    });

    test('зеркало: полные данные, у смены платежей нет — настоящий 0', () {
      final full = _ctx(_input(payments: <Payment>[_p2]));
      final s1 = _row(_table(full, kReportCashbook), 's1');
      expect(s1['received'], 0);
      expect(s1['saldo'], 0);
      expect(s1.marks, isNot(contains(kFlowPartialMark)));
    });

    test('нечитаемый документ — то же, что усечение', () {
      final ctx = _ctx(
        _input(
          payments: <Payment>[_p2],
          completeness: const LedgerCompleteness(
            unreadable: <String, int>{kSecPayments: 1},
          ),
        ),
      );
      final s1 = _row(_table(ctx, kReportCashbook), 's1');
      expect(s1['received'], isNull);
      expect(s1['saldo'], isNull);
    });

    test(
      'сбой раздела — «—» без пометки неполноты (сказано «не загрузились»)',
      () {
        final ctx = _ctx(
          _input(
            payments: const <Payment>[],
            completeness: const LedgerCompleteness(
              failed: <String>{kSecPayments},
            ),
          ),
        );
        final r4 = _table(ctx, kReportCashbook);
        final s1 = _row(r4, 's1');
        expect(s1['received'], isNull);
        expect(s1['saldo'], isNull);
        expect(s1.marks, isNot(contains(kFlowPartialMark)));
      },
    );
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('Отчёт 3 «Движение денежных средств» при неполных платежах', () {
    final cardPay = _pay(
      'P3',
      '2026-12-03',
      700,
      shiftId: 's2',
      method: kPayCard,
    );
    final partial = _ctx(
      _input(payments: <Payment>[_p2], completeness: _payTruncated),
    );

    test('по способам: без найденных платежей способом — «—», не 0', () {
      final r = _table(partial, kReportCashflow);
      expect(_row(r, kPayCash)['received'], 1200);
      expect(_row(r, kPayCard)['received'], isNull);
      expect(_row(r, kPayTransfer)['received'], isNull);
      for (final row in r.rows) {
        expect(row['saldo'], isNull, reason: row.id);
        expect(row.marks, contains(kFlowPartialMark), reason: row.id);
      }
      expect(r.totals['received'], 1200);
      expect(r.totals.isPartial('received'), isTrue);
    });

    test('по дням: найденный день — «не меньше», сальдо и наличными — «—»', () {
      final r = _table(partial, kReportCashflow, <String, String?>{
        'view': 'day',
      });
      final day = _row(r, '2026-12-03');
      expect(day['received'], 1200);
      expect(day['saldo'], isNull);
      expect(day['saldoCash'], isNull);
    });

    test('корректировки известны, если неполны только платежи', () {
      final ctx = _ctx(
        _input(
          payments: <Payment>[_p2],
          adjustments: <CashAdjustment>[
            _adj('A1', kAdjCorrectionIn, 50, shiftId: 's2'),
          ],
          completeness: _payTruncated,
        ),
      );
      final cash = _row(_table(ctx, kReportCashflow), kPayCash);
      expect(cash['corrections'], 50);
      expect(cash['saldo'], isNull);
    });

    test('внесения усечены: найденное — число, корректировки — «—»', () {
      final ctx = _ctx(
        _input(
          adjustments: <CashAdjustment>[
            _adj('A1', kAdjDeposit, 400, shiftId: 's2'),
            _adj('A2', kAdjCorrectionIn, 50, shiftId: 's2'),
          ],
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecAdjustments},
          ),
        ),
      );
      final r = _table(ctx, kReportCashbook);
      expect(_row(r, 's2')['deposits'], 400);
      expect(_row(r, 's2')['corrections'], isNull);
      // У s1 внесений не нашлось — неизвестно, а не 0.
      expect(_row(r, 's1')['deposits'], isNull);
      // Поступления полные — у s1 по-прежнему 1000.
      expect(_row(r, 's1')['received'], 1000);
    });

    test('зеркало: полные данные — карта 700, сальдо наличных = движение', () {
      final full = _ctx(_input(payments: <Payment>[_p1, _p2, cardPay]));
      final r = _table(full, kReportCashflow);
      expect(_row(r, kPayCard)['received'], 700);
      expect(_row(r, kPayTransfer)['received'], 0);
      expect(_row(r, kPayCash)['saldo'], full.totals.cashMovement);
      expect(r.totals.isPartial('received'), isFalse);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('Неполные данные: сумма строк = итогу (как finance_consistency)', () {
    final modes = <String, LedgerInput>{
      'платежи усечены': _input(
        payments: <Payment>[_p2],
        adjustments: <CashAdjustment>[
          _adj('A1', kAdjDeposit, 400, shiftId: 's2'),
        ],
        completeness: _payTruncated,
      ),
      'внесения усечены': _input(
        adjustments: <CashAdjustment>[
          _adj('A1', kAdjDeposit, 400, shiftId: 's2'),
          _adj('A2', kAdjCorrectionOut, 30, shiftId: 's2'),
        ],
        completeness: const LedgerCompleteness(
          truncated: <String>{kSecAdjustments},
        ),
      ),
    };
    for (final m in modes.entries) {
      final ctx = _ctx(m.value);
      for (final def in <ReportDefinition>[kReportCashflow, kReportCashbook]) {
        final views = def.filtersOf(ctx).firstWhere((f) => f.key == 'view');
        for (final o in views.options) {
          test('${m.key}: ${def.fullTitle} ${o.value}', () {
            final table = _table(ctx, def, <String, String?>{'view': o.value});
            for (final c in table.columns.where((c) => c.summable)) {
              final total = table.totals[c.key];
              num sum = 0;
              var unknown = 0;
              for (final r in table.rows) {
                if (r.voided || !r.applies(c.key)) continue;
                final v = r[c.key];
                if (v is num) {
                  sum += v;
                } else {
                  unknown++;
                }
              }
              if (total == null) {
                // «—» в итоге — только если «—» во всех строках.
                expect(sum, 0, reason: c.key);
                continue;
              }
              expect(
                total,
                moreOrLessEquals(sum.toDouble(), epsilon: .005),
                reason: c.key,
              );
              // Итог по неполной колонке — «не менее», а не точное число.
              // Колонка неполного раздела — «не менее» и без «—» в строках:
              // раньше это зависело от того, нашлась ли в каждой строке
              // операция вида (сверщик «honesty»: один день из одного
              // возврата переключал итог «Поступило»).
              const sectionOf = <String, String>{
                'received': kSecPayments,
                'refunds': kSecRefunds,
                'expenses': kSecExpenses,
                'withdrawals': kSecWithdrawals,
                'deposits': kSecAdjustments,
              };
              final sec = sectionOf[c.key];
              final sectionPartial =
                  sec != null && ctx.completeness.isPartial(sec);
              expect(
                table.totals.isPartial(c.key),
                unknown > 0 || sectionPartial,
                reason: c.key,
              );
            }
            // Сальдо (движение) со знаком по неполным данным — «—» везде.
            if (table.columns.any((c) => c.key == 'saldo')) {
              expect(table.totals['saldo'], isNull);
            }
          });
        }
      }
    }
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('Лист «Остаток наличных»: открытая смена, разделы усечены', () {
    test('чистая функция: пояснение, когда суммы есть, а разбивки нет', () {
      expect(
        cashOnHandBreakdownNote(
          shift: _s2,
          breakdown: null,
          value: 1500,
          partial: true,
        ),
        contains('по неполным данным'),
      );
      // Зеркала: разбивка есть, суммы нет, смены нет — объяснять нечего.
      expect(
        cashOnHandBreakdownNote(
          shift: _s2,
          breakdown: const ShiftReport(opening: 300, expectedCash: 1500),
          value: 1500,
          partial: true,
        ),
        isNull,
      );
      expect(
        cashOnHandBreakdownNote(
          shift: _s2,
          breakdown: null,
          value: null,
          partial: true,
        ),
        isNull,
      );
      expect(
        cashOnHandBreakdownNote(
          shift: null,
          breakdown: null,
          value: null,
          partial: false,
        ),
        isNull,
      );
    });

    Future<void> pumpSheet(WidgetTester tester, LedgerInput input) async {
      final load = FinanceLoad(
        range: _dec,
        today: _today,
        input: input,
        clinics: <ClinicLoad>[
          ClinicLoad(clinicId: 'c1', clinicName: 'Цадмир', input: input),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(
            body: CashOnHandView(
              data: OverviewSheetData(
                ledger: FinanceLedger.compute(input),
                load: load,
                periodLabel: 'декабрь 2026',
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('сумма по неполным данным — и честная строка, почему нет '
        'разбивки', (tester) async {
      final input = _input(completeness: _payTruncated);
      final ledger = FinanceLedger.compute(input);
      // Карточка «Финансов» пишет «по неполным данным» — лист тоже.
      expect(ledger.totals.cashOnHand, 1500);
      expect(ledger.isPartial(LedgerMetric.cashOnHand), isTrue);
      await pumpSheet(tester, input);
      expect(
        find.textContaining('Остаток посчитан по неполным данным'),
        findsOneWidget,
      );
      expect(find.text('Приход наличными'), findsNothing);
      expect(find.text('Ожидается в ящике'), findsOneWidget);
      expect(find.text(financeMoney(1500)), findsOneWidget);
    });

    testWidgets('зеркало: полные данные — разбивка есть, пояснения нет', (
      tester,
    ) async {
      await pumpSheet(tester, _input());
      expect(find.text('Приход наличными'), findsOneWidget);
      expect(find.text('Остаток на начало смены'), findsOneWidget);
      expect(
        find.textContaining('Остаток посчитан по неполным данным'),
        findsNothing,
      );
      expect(find.textContaining('Разбивку не показываем'), findsNothing);
    });
  });
}
