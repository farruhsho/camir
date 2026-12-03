import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/presentation/shifts/shifts_tab.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// M1 (показ): поправки закрытой смены, внесённые ПОСЛЕ конца периода, —
/// в отчётах 4 и 5 и на вкладке «Смены». Не дочитаны — «—» и слова
/// «поправки после закрытия не проверены», а не 0. Дочитаны — сумма.
///
/// D4 (показ): приём «ждёт оплаты» с проведённым платежом — строкой со
/// словами в отчёте 8, не в сумме долга.

// Ноябрь 2026, «сегодня» — 03.12.2026: период целиком в прошлом.
final DateRange _nov = DateRange(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
final DateTime _today = DateTime(2026, 12, 3, 12);

final CashShift _s28 = CashShift(
  id: 's28',
  day: '2026-11-28',
  openedAt: DateTime(2026, 11, 28, 8),
  openedBy: 'k1',
  closedAt: DateTime(2026, 11, 28, 20),
  closedBy: 'k1',
  openingAmount: 1000,
  countedAmount: 980,
  expectedAmount: 1000,
  difference: -20,
  status: kShiftClosed,
);

/// Поправка закрытой смены 28.11, внесённая 02.12 (день внесения — после
/// конца периода: правило требует текущий день).
final CashAdjustment _late = CashAdjustment(
  id: 'A9',
  clinicId: 'c1',
  type: kAdjCorrectionOut,
  amount: 70,
  method: kPayCash,
  reason: 'Не проведён расход на воду',
  day: '2026-12-02',
  targetShiftId: 's28',
  createdBy: 'buh',
  createdAt: DateTime(2026, 12, 2, 11),
);

Visit _visit(String id, String day, {num? price}) => Visit(
  id: id,
  patientId: 'p$id',
  mrn: 'M-$id',
  patientName: 'Пациент $id',
  birthYear: 1980,
  serviceName: 'Консультация',
  servicePrice: price,
  status: kVisitAwaitingPayment,
  day: day,
);

ReportContext _ctx({
  List<CashAdjustment>? post,
  LedgerCompleteness completeness = const LedgerCompleteness(),
}) {
  final input = LedgerInput(
    range: _nov,
    today: _today,
    shifts: <CashShift>[_s28],
    postCloseAdjustments: post,
    completeness: completeness,
    receivables: ReceivablesSnapshot(
      awaitingVisits: <Visit>[_visit('V1', '2026-11-10', price: 1500)],
      paidAwaitingVisits: <Visit>[_visit('V9', '2026-11-12', price: 800)],
    ),
    staffNames: const <String, String>{'k1': 'Кассир', 'buh': 'Главбух'},
    clinicNames: const <String, String>{'c1': 'Цадмир'},
  );
  return ReportContext(
    ledger: FinanceLedger.compute(input),
    input: input,
    periodLabel: 'ноябрь 2026',
    today: _today,
    clinicLabel: 'Цадмир',
  );
}

ReportTable _table(
  ReportContext ctx,
  ReportDefinition def, [
  Map<String, String?> f = const <String, String?>{},
]) => buildReportTable(buildReport(def, ctx, f), const ReportViewState());

void main() {
  group('M1: поправки после закрытия, внесённые после периода', () {
    test('не дочитаны — «—» и слова, а не 0 (отчёты 5 и 4)', () {
      final ctx = _ctx();
      final line = ctx.ledger.shiftLines.single;
      expect(line.postCloseKnown, isFalse);

      final r5 = _table(ctx, kReportShifts);
      final row5 = r5.rows.firstWhere((r) => r.id == 's28');
      expect(row5.applies('postClose'), isTrue);
      expect(row5['postClose'], isNull);
      expect(
        row5.marks,
        contains(startsWith('поправки после закрытия не проверены')),
      );
      expect(
        reportCellText(
          row5,
          r5.columns.firstWhere((c) => c.key == 'postClose'),
        ),
        '—',
      );

      final r4 = _table(ctx, kReportCashbook);
      final row4 = r4.rows.firstWhere((r) => r.id == 's28');
      expect(row4['postClose'], isNull);
      expect(
        row4.marks,
        contains(startsWith('поправки после закрытия не проверены')),
      );
    });

    test('дочитаны — сумма поправки у смены ноября', () {
      final ctx = _ctx(post: <CashAdjustment>[_late]);
      final r5 = _table(ctx, kReportShifts);
      final row5 = r5.rows.firstWhere((r) => r.id == 's28');
      expect(row5['postClose'], -70);
      expect(
        row5.marks.where((m) => m.startsWith('поправки после закрытия')),
        isEmpty,
      );
      final r4 = _table(ctx, kReportCashbook);
      expect(r4.rows.firstWhere((r) => r.id == 's28')['postClose'], -70);
      // В движение периода поправка не входит.
      expect(r4.totals['saldo'], 0);
    });

    test('дочитка упала — «—», найденное — в пометке, раздел в оговорках', () {
      final ctx = _ctx(
        post: const <CashAdjustment>[],
        completeness: const LedgerCompleteness(failed: <String>{kSecPostClose}),
      );
      final data = buildReport(kReportShifts, ctx, const <String, String?>{});
      final row = data.rows.firstWhere((r) => r.id == 's28');
      expect(row['postClose'], isNull);
      expect(
        data.warnings.join(' '),
        contains('Поправки закрытых смен после периода'),
      );
    });

    testWidgets('вкладка «Смены»: «С поправками» — не меньше, со словами', (
      tester,
    ) async {
      final lines = _ctx().ledger.shiftLines;
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(body: ShiftsSummary(lines: lines, shifts: 1)),
        ),
      );
      expect(find.text('не меньше 0'), findsOneWidget);
      expect(
        find.text('поправки после периода не проверены у 1'),
        findsOneWidget,
      );
    });
  });

  group('D4: оплачено, но приём не отмечен', () {
    test('строкой со словами, не в сумме долга', () {
      final ctx = _ctx();
      final r = _table(ctx, kReportReceivables);
      final paid = r.rows.firstWhere((x) => x.id == 'paid_visits/V9');
      expect(paid['kind'], 'Оплачен, не отмечен');
      expect(paid.applies('due'), isFalse);
      expect(paid.applies('accrued'), isFalse);
      expect(paid.marks.single, contains('это не долг'));
      // Долг — только неоплаченный приём V1.
      expect(r.totals['due'], 1500);
      expect(r.totals['due'], ctx.totals.receivablesTotal);
      final data = buildReport(
        kReportReceivables,
        ctx,
        const <String, String?>{},
      );
      expect(
        data.warnings.join(' '),
        contains('Оплачено, но приём не отмечен: 1'),
      );
      expect(
        data.summary
            .firstWhere((f) => f.label == 'Оплачено, приём не отмечен')
            .value,
        1,
      );
    });

    test('отбор «Оплачено, приём не отмечен» и отбор по возрасту', () {
      final ctx = _ctx();
      final only = _table(ctx, kReportReceivables, <String, String?>{
        'kind': 'paidUnmarked',
      });
      expect(only.rows.map((r) => r.id), <String>['paid_visits/V9']);
      final debts = _table(ctx, kReportReceivables, <String, String?>{
        'kind': 'visit',
      });
      expect(debts.rows.map((r) => r.id), <String>['visits/V1']);
      // Возраст долга к не-долгу не относится.
      final aged = _table(ctx, kReportReceivables, <String, String?>{
        'age': 'a30',
      });
      expect(aged.rows.any((r) => r.id.startsWith('paid_visits/')), isFalse);
    });
  });
}
