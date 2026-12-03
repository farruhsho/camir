import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_tab.dart';
import 'package:cadmir/features/finance/presentation/shifts/shifts_tab.dart';
import 'package:cadmir/features/finance/reports/report_context.dart';
import 'package:cadmir/features/finance/reports/report_definitions.dart';
import 'package:cadmir/features/finance/reports/report_engine.dart';
import 'package:cadmir/features/finance/reports/report_export.dart';
import 'package:cadmir/features/payments/data/open_shift.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_shift_line_card.dart';
import 'package:excel/excel.dart' as xls;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Волна 5, исполнитель L (учёт и отчёты): находки независимой проверки
/// ACC-1, ACC-2, ACC-3, ACC-4, ACC-6. Каждая — сценарием из находки (теперь
/// верно) и зеркалом: законный путь по-прежнему работает.

// Декабрь 2026, «сегодня» — 03.12.2026.
final DateRange _dec = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
final DateRange _nov = DateRange(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
final DateTime _today = DateTime(2026, 12, 3, 15);

Payment _pay(
  String id,
  String day,
  num total, {
  String? shiftId,
  String method = kPayCash,
  DateTime? at,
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
  createdAt: at ?? DateTime.parse('${day}T10:00:00'),
);

/// Закрытая смена 01.12: на начало 500, приход 1000 наличными, в снимке
/// ожидалось [expected], пересчитано 1500.
CashShift _closedS1({num expected = 1500}) => CashShift(
  id: 's1',
  day: '2026-12-01',
  openedAt: DateTime(2026, 12, 1, 8),
  openedBy: 'k1',
  closedAt: DateTime(2026, 12, 1, 20),
  closedBy: 'k1',
  openingAmount: 500,
  countedAmount: 1500,
  expectedAmount: expected,
  difference: 1500 - expected,
  status: kShiftClosed,
  report: ShiftReport(
    opening: 500,
    expectedCash: expected,
    counted: 1500,
    difference: 1500 - expected,
  ),
);

/// Открытая сегодня смена: на начало 500.
final CashShift _openS2 = CashShift(
  id: 's2',
  day: '2026-12-03',
  openedAt: DateTime(2026, 12, 3, 8),
  openedBy: 'k1',
  openingAmount: 500,
  status: kShiftOpen,
);

LedgerInput _input({
  List<Payment>? payments,
  List<CashShift>? shifts,
  CashShift? openShift,
  List<CashAdjustment> adjustments = const <CashAdjustment>[],
  LedgerCompleteness completeness = const LedgerCompleteness(),
  DateRange? range,
}) => LedgerInput(
  range: range ?? _dec,
  today: _today,
  payments:
      payments ?? <Payment>[_pay('P1', '2026-12-01', 1000, shiftId: 's1')],
  shifts: shifts ?? <CashShift>[_closedS1()],
  openShift: openShift,
  adjustments: adjustments,
  completeness: completeness,
  postCloseAdjustments: const <CashAdjustment>[],
  staffNames: const <String, String>{'k1': 'Кассир', 'buh': 'Главбух'},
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

ShiftLine _line(FinanceLedger l, String key) =>
    l.shiftLines.firstWhere((x) => x.key == key);

void main() {
  // ─────────────────────────────────────────────────────────────────────────
  group('ACC-1: пересчёт смены — только по полным данным', () {
    // Платёж P1 закрытой смены не попал в выборку: усечение (потолок) или
    // раздел «Платежи» не загрузился вовсе. Смены прочитаны полностью.
    final modes = <String, LedgerCompleteness>{
      'усечены': const LedgerCompleteness(truncated: <String>{kSecPayments}),
      'не загрузились': const LedgerCompleteness(
        failed: <String>{kSecPayments},
      ),
      'нечитаемый документ': const LedgerCompleteness(
        unreadable: <String, int>{kSecPayments: 1},
      ),
    };
    for (final m in modes.entries) {
      test('платежи ${m.key} — нет ложной недостачи у закрытой смены', () {
        final l = FinanceLedger.compute(
          _input(payments: const <Payment>[], completeness: m.value),
        );
        final s1 = _line(l, 's1');
        expect(s1.recomputeKnown, isFalse);
        expect(s1.partial, isFalse, reason: 'смена целиком в периоде');
        expect(s1.recomputed, isNull);
        expect(s1.fullRecomputed, isNull);
        expect(s1.drift, isNull);
        expect(s1.hasDrift, isFalse);
        expect(shiftLineNeedsAttention(s1, _today), isFalse);
        // Снимок при этом виден как есть.
        expect(s1.storedExpected, 1500);
      });
    }

    test('любой раздел остатка неполон — пересчёта нет', () {
      for (final s in kShiftRecomputeSections) {
        final l = FinanceLedger.compute(
          _input(completeness: LedgerCompleteness(truncated: <String>{s})),
        );
        // Раздел «Смены» усечён — строка смены есть (прочитана), но
        // пересчёта нет.
        final s1 = _line(l, 's1');
        expect(s1.recomputeKnown, isFalse, reason: s);
        expect(s1.drift, isNull, reason: s);
      }
      // Разделы, от которых остаток не зависит, пересчёт не гасят.
      final l = FinanceLedger.compute(
        _input(
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecVisits, kSecInvoices},
          ),
        ),
      );
      expect(_line(l, 's1').recomputeKnown, isTrue);
    });

    test('зеркало: полные данные — пересчёт есть, расхождение видно', () {
      // Снимок сошёлся: 500 + 1000 = 1500.
      final ok = _line(FinanceLedger.compute(_input()), 's1');
      expect(ok.recomputeKnown, isTrue);
      expect(ok.fullRecomputed!.expectedCash, 1500);
      expect(ok.drift, 0);
      expect(ok.hasDrift, isFalse);
      // Снимок записал 1400 — расхождение +100 по-прежнему видно.
      final bad = _line(
        FinanceLedger.compute(
          _input(shifts: <CashShift>[_closedS1(expected: 1400)]),
        ),
        's1',
      );
      expect(bad.drift, 100);
      expect(bad.hasDrift, isTrue);
      expect(shiftLineNeedsAttention(bad, _today), isTrue);
    });

    test('отчёт 5: «Пересчёт системы» и разница — «—» со словами', () {
      final ctx = _ctx(
        _input(
          payments: const <Payment>[],
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
      );
      final data = buildReport(kReportShifts, ctx, const <String, String?>{});
      final t = buildReportTable(data, const ReportViewState());
      final row = t.rows.firstWhere((r) => r.id == 's1');
      expect(row['recomputed'], isNull);
      expect(row['drift'], isNull);
      expect(row.applies('recomputed'), isTrue, reason: '«—», а не пусто');
      expect(row['stored'], 1500);
      // Платежи прочитаны не все, у смены не нашлось ни одного — «—», а
      // не 0.
      expect(row['received'], isNull);
      expect(row.marks, contains(kShiftRecomputeUnknownMark));
      expect(row.marks, isNot(contains('пересчёт не сходится со снимком')));
      expect(data.warnings.join(' '), contains('Пересчёт системы не посчитан'));
      // Упавшие платежи — то же.
      final failed = _table(
        _ctx(
          _input(
            payments: const <Payment>[],
            completeness: const LedgerCompleteness(
              failed: <String>{kSecPayments},
            ),
          ),
        ),
        kReportShifts,
      ).rows.firstWhere((r) => r.id == 's1');
      expect(failed['recomputed'], isNull);
      expect(failed['drift'], isNull);
      expect(failed['received'], isNull);
    });

    test('отчёт 5: найденные при усечении платежи — показаны', () {
      final row = _table(
        _ctx(
          _input(
            completeness: const LedgerCompleteness(
              truncated: <String>{kSecPayments},
            ),
          ),
        ),
        kReportShifts,
      ).rows.firstWhere((r) => r.id == 's1');
      expect(row['received'], 1000);
      expect(row['recomputed'], isNull);
    });

    test('зеркало, отчёт 5: полные данные — пересчёт и разница', () {
      final data = buildReport(
        kReportShifts,
        _ctx(_input(shifts: <CashShift>[_closedS1(expected: 1400)])),
        const <String, String?>{},
      );
      final row = data.rows.firstWhere((r) => r.id == 's1');
      expect(row['received'], 1000);
      expect(row['recomputed'], 1500);
      expect(row['drift'], 100);
      expect(row.marks, contains('пересчёт не сходится со снимком'));
      expect(row.marks, isNot(contains(kShiftRecomputeUnknownMark)));
      expect(
        data.warnings.join(' '),
        isNot(contains('Пересчёт системы не посчитан')),
      );
    });

    test('отчёт 4: «На конец (расчёт)» при неполных данных — «—»', () {
      final row = _table(
        _ctx(
          _input(
            payments: const <Payment>[],
            completeness: const LedgerCompleteness(
              truncated: <String>{kSecPayments},
            ),
          ),
        ),
        kReportCashbook,
      ).rows.firstWhere((r) => r.id == 's1');
      expect(row['closing'], isNull);
      expect(row['counted'], 1500);
      expect(
        row.marks,
        contains('остаток на конец не посчитан: данные неполные'),
      );
      // Усечены расходы (платежи полные) — тоже: сальдо по части операций.
      final exp = _table(
        _ctx(
          _input(
            completeness: const LedgerCompleteness(
              truncated: <String>{kSecExpenses},
            ),
          ),
        ),
        kReportCashbook,
      ).rows.firstWhere((r) => r.id == 's1');
      expect(exp['closing'], isNull);
    });

    test('зеркало, отчёт 4: полные данные — остаток на конец', () {
      final row = _table(
        _ctx(_input()),
        kReportCashbook,
      ).rows.firstWhere((r) => r.id == 's1');
      expect(row['closing'], 1500);
      expect(row.marks.where((m) => m.contains('данные неполные')), isEmpty);
    });

    test('карточка открытой смены: «Ожидается сейчас» — только по полным', () {
      final pays = <Payment>[_pay('P2', '2026-12-03', 1000, shiftId: 's2')];
      List<String> labels(ShiftLine l) => <String>[
        for (final (label, _) in shiftLineValues(l)) label,
      ];
      final broken = _line(
        FinanceLedger.compute(
          _input(
            payments: const <Payment>[],
            shifts: <CashShift>[_openS2],
            openShift: _openS2,
            completeness: const LedgerCompleteness(
              failed: <String>{kSecPayments},
            ),
          ),
        ),
        's2',
      );
      expect(labels(broken), isNot(contains('Ожидается сейчас')));
      // Приход неизвестен — «—», а не остаток без прихода.
      expect(
        shiftLineValues(broken).firstWhere((v) => v.$1 == 'Приход').$2,
        isNull,
      );
      expect(shiftLineSource(broken), contains('данные неполные'));

      final ok = _line(
        FinanceLedger.compute(
          _input(
            payments: pays,
            shifts: <CashShift>[_openS2],
            openShift: _openS2,
          ),
        ),
        's2',
      );
      final values = shiftLineValues(ok);
      expect(values.firstWhere((v) => v.$1 == 'Ожидается сейчас').$2, 1500);
      expect(values.firstWhere((v) => v.$1 == 'Приход').$2, 1000);
    });

    test('«Требуют внимания» при непроверенном пересчёте — «не меньше»', () {
      final unknown = FinanceLedger.compute(
        _input(
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
      );
      expect(shiftsDriftUnknown(unknown.shiftLines), isTrue);
      expect(
        attentionCompletenessOf(unknown.shiftLines, unknown.completeness),
        ShiftsCompleteness.partial,
      );
      expect(
        attentionEmptyText(unknown.shiftLines, unknown.completeness),
        contains('пересчёт со снимком не сверялся'),
      );
      final full = FinanceLedger.compute(_input());
      expect(shiftsDriftUnknown(full.shiftLines), isFalse);
      expect(
        attentionCompletenessOf(full.shiftLines, full.completeness),
        ShiftsCompleteness.complete,
      );
    });

    testWidgets('сводка «Смен»: «Пересчёт ≠ снимок» — «—», а не 0', (
      tester,
    ) async {
      final lines = FinanceLedger.compute(
        _input(
          completeness: const LedgerCompleteness(
            truncated: <String>{kSecPayments},
          ),
        ),
      ).shiftLines;
      await tester.pumpWidget(
        MaterialApp(
          theme: KozTheme.light(),
          home: Scaffold(body: ShiftsSummary(lines: lines, shifts: 1)),
        ),
      );
      final tile = find.ancestor(
        of: find.text('Пересчёт ≠ снимок'),
        matching: find.byType(Column),
      );
      expect(
        find.descendant(of: tile.first, matching: find.text('—')),
        findsOneWidget,
      );
      expect(find.text('не посчитан: данные неполные'), findsOneWidget);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('ACC-2: сбой раздела «Смены» при открытой смене', () {
    final sOpen = CashShift(
      id: 'sOpen',
      day: '2026-12-03',
      openedAt: DateTime(2026, 12, 3, 8),
      openingAmount: 300,
      status: kShiftOpen,
    );
    final sOld = CashShift(
      id: 'sOld',
      day: '2026-12-02',
      openedAt: DateTime(2026, 12, 2, 8),
      closedAt: DateTime(2026, 12, 2, 20),
      openingAmount: 0,
      countedAmount: 300,
      status: kShiftClosed,
    );
    final pays = <Payment>[
      _pay('P1', '2026-12-03', 1000, shiftId: 'sOpen'),
      _pay('P2', '2026-12-02', 300, shiftId: 'sOld'),
    ];

    num sumReceived(FinanceLedger l) =>
        l.shiftLines.fold<num>(0, (s, x) => s + (x.bucket?.received ?? 0));

    test('строка открытой смены не пропадает: Σ строк == «Поступило»', () {
      final input = _input(
        payments: pays,
        shifts: const <CashShift>[],
        openShift: sOpen,
        completeness: const LedgerCompleteness(failed: <String>{kSecShifts}),
      );
      final l = FinanceLedger.compute(input);
      expect(l.totals.receivedTotal, 1300);
      expect(l.shiftLines.map((x) => x.key).toSet(), <String>{'sOpen', 'sOld'});
      expect(sumReceived(l), l.totals.receivedTotal);
      final open = _line(l, 'sOpen');
      // Подпись — известной смены, пересчёта нет: смены не прочитаны.
      expect(open.label, startsWith('Смена 03.12.2026'));
      expect(open.recomputed, isNull);
      expect(open.drift, isNull);
      // Отчёт 5: итог «Поступило» равен «Поступило» периода.
      final t = _table(_ctx(input), kReportShifts);
      expect(t.totals['received'], l.totals.receivedTotal);
    });

    test('зеркало: смены прочитаны — те же суммы, строки без повторов', () {
      final input = _input(
        payments: pays,
        shifts: <CashShift>[sOpen, sOld],
        openShift: sOpen,
      );
      final l = FinanceLedger.compute(input);
      expect(l.shiftLines.map((x) => x.key).toList()..sort(), <String>[
        'sOld',
        'sOpen',
      ]);
      expect(sumReceived(l), 1300);
      expect(_line(l, 'sOpen').shift, isNotNull);
      expect(
        _table(_ctx(input), kReportShifts).totals['received'],
        l.totals.receivedTotal,
      );
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('ACC-3: кассовый отчёт — только наличные поправки', () {
    CashAdjustment corr(String id, String method, num amount) => CashAdjustment(
      id: id,
      clinicId: 'c1',
      type: kAdjCorrectionOut,
      amount: amount,
      method: method,
      reason: 'Терминал провёл лишнее',
      day: '2026-12-02',
      targetShiftId: 's1',
      createdBy: 'buh',
      createdAt: DateTime(2026, 12, 2, 11),
    );

    num? postCloseTotal(ReportContext ctx, String view) => _table(
      ctx,
      kReportCashbook,
      <String, String?>{'view': view},
    ).totals['postClose'];

    test('поправка картой: отчёт 4 одинаков по сменам и по дням — 0', () {
      final ctx = _ctx(
        _input(adjustments: <CashAdjustment>[corr('A1', kPayCard, 500)]),
      );
      final line = _line(ctx.ledger, 's1');
      expect(line.postCloseNet, -500);
      expect(line.postCloseCashNet, 0);
      expect(line.knownPostCloseCashNet, 0);
      expect(postCloseTotal(ctx, 'shift') ?? 0, 0);
      expect(postCloseTotal(ctx, 'day') ?? 0, 0);
      expect(
        _table(
          ctx,
          kReportCashbook,
        ).rows.firstWhere((r) => r.id == 's1')['postClose'],
        0,
      );
      // Отчёт 5 — все способы: безналичная поправка видна.
      final r5 = _table(ctx, kReportShifts);
      expect(r5.rows.firstWhere((r) => r.id == 's1')['postClose'], -500);
    });

    test('зеркало: наличная поправка — в обоих разрезах одна сумма', () {
      final ctx = _ctx(
        _input(
          adjustments: <CashAdjustment>[
            corr('A1', kPayCard, 500),
            corr('A2', kPayCash, 70),
          ],
        ),
      );
      expect(postCloseTotal(ctx, 'shift'), -70);
      expect(postCloseTotal(ctx, 'day'), -70);
      expect(
        _table(
          ctx,
          kReportShifts,
        ).rows.firstWhere((r) => r.id == 's1')['postClose'],
        -570,
      );
    });

    test('postCloseCorrections: отбор по способу', () {
      final all = <CashAdjustment>[
        corr('A1', kPayCard, 500),
        corr('A2', kPayCash, 70),
        corr('A3', kPayTransfer, 30),
      ];
      final every = postCloseCorrections('s1', all);
      expect(every.outAmount, 600);
      expect(every.count, 3);
      final cash = postCloseCorrections('s1', all, method: kPayCash);
      expect(cash.outAmount, 70);
      expect(cash.count, 1);
    });

    test('«Остаток наличных» при закрытой кассе — наличные поправки', () {
      Map<String, dynamic> adjMap(CashAdjustment a) => <String, dynamic>{
        ...a.toMap(),
        'created_at': a.createdAt,
      };
      CashAdjustment last(String id, String method, num amount) =>
          CashAdjustment(
            id: id,
            clinicId: 'c1',
            type: kAdjCorrectionOut,
            amount: amount,
            method: method,
            reason: 'Терминал провёл лишнее',
            day: '2026-12-03',
            targetShiftId: 'sLast',
            createdBy: 'buh',
            createdAt: DateTime(2026, 12, 3, 11),
          );
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          openCash: const OpenCash(
            registerId: 'c1__main',
            register: CashRegister(
              id: 'c1__main',
              clinicId: 'c1',
              lastCounted: 12000,
              lastClosedShiftId: 'sLast',
            ),
          ),
          closedShift: RawSection(<RawDoc>[
            (
              id: 'sLast',
              data: <String, dynamic>{
                'clinic_id': 'c1',
                'day': '2026-12-02',
                'opening_amount': 1000,
                'counted_amount': 12000,
                'status': 'closed',
                'opened_at': DateTime(2026, 12, 2, 8),
                'closed_at': DateTime(2026, 12, 2, 18, 40),
              },
            ),
          ]),
          closedShiftAdjustments: RawSection(<RawDoc>[
            (id: 'A1', data: adjMap(last('A1', kPayCard, 500))),
            (id: 'A2', data: adjMap(last('A2', kPayCash, 70))),
          ]),
        ),
        range: _dec,
        today: _today,
      );
      final cc = load.input.closedCash!;
      expect(cc.postCloseNet, -70);
      expect(cc.postCloseCount, 1);
      final note = closedCashNote(cc);
      expect(note, contains('поправки наличными'));
      expect(note, contains('в пересчёт не входят'));
      expect(note, isNot(contains('570')));
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('ACC-4: «Все клиники», прошедший период — о кассе молчим', () {
    RawDoc payDoc(String id, String clinic, String day, num total) => (
      id: id,
      data: <String, dynamic>{
        'clinic_id': clinic,
        'patient_id': 'p$id',
        'patient_name': 'Пациент $id',
        'items': <Map<String, dynamic>>[
          <String, dynamic>{'service': 'Приём', 'price': total, 'qty': 1},
        ],
        'total': total,
        'method': 'cash',
        'status': 'paid',
        'day': day,
        'shift_id': 's$clinic',
        'created_by': 'k1',
        'created_at': DateTime.parse('${day}T10:00:00'),
      },
    );
    CashShift openShift(String clinic) => CashShift(
      id: 's$clinic',
      day: '2026-12-03',
      openedAt: DateTime(2026, 12, 3, 8),
      openingAmount: 1000,
      status: kShiftOpen,
    );

    /// Клиника A — смена открыта прямо сейчас; B — касса закрыта; C — касса
    /// не прочиталась.
    FinanceLoad load(DateRange r, String day) => mergeClinicLoads(
      <ClinicLoad>[
        buildClinicLoad(
          ClinicRaw(
            clinicId: 'cA',
            clinicName: 'Клиника A',
            payments: RawSection(<RawDoc>[payDoc('a1', 'cA', day, 400)]),
            openCash: OpenCash(registerId: 'cA__main', shift: openShift('cA')),
          ),
          range: r,
          today: _today,
        ),
        buildClinicLoad(
          ClinicRaw(
            clinicId: 'cB',
            clinicName: 'Клиника B',
            payments: RawSection(<RawDoc>[payDoc('b1', 'cB', day, 200)]),
            openCash: const OpenCash(
              registerId: 'cB__main',
              register: CashRegister(
                id: 'cB__main',
                clinicId: 'cB',
                lastCounted: 500,
              ),
            ),
          ),
          range: r,
          today: _today,
        ),
        buildClinicLoad(
          ClinicRaw(
            clinicId: 'cC',
            clinicName: 'Клиника C',
            payments: RawSection(<RawDoc>[payDoc('c1', 'cC', day, 100)]),
            openCashError: 'unavailable',
          ),
          range: r,
          today: _today,
        ),
      ],
      range: r,
      today: _today,
    );

    test('прошлый месяц: ни «смена не открыта», ни остатков', () {
      final l = load(_nov, '2026-11-20');
      expect(l.cashOnHandApplies, isFalse);
      expect(l.cashOnHandByClinic, isEmpty);
      for (final id in <String>['cA', 'cB', 'cC']) {
        expect(clinicCashDetail(l, id), isNull, reason: id);
      }
      // Строки клиник при этом есть — молчим только о кассе.
      expect(l.compute().buckets(LedgerGroup.clinic).length, 3);
    });

    test('зеркало: период по сегодня — состояние каждой кассы словами', () {
      final l = load(_dec, '2026-12-03');
      expect(l.cashOnHandApplies, isTrue);
      expect(clinicCashDetail(l, 'cA'), contains('в кассе'));
      expect(l.cashOnHandByClinic['cA'], 1000 + 400);
      expect(clinicCashDetail(l, 'cB'), 'в кассе смена не открыта');
      expect(clinicCashDetail(l, 'cC'), 'в кассе состояние кассы неизвестно');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  group('ACC-6: Excel — погашенная строка приглушена целиком', () {
    const cols = <ReportColumn>[
      ReportColumn('day', 'День', type: ReportValueType.date),
      ReportColumn('who', 'Статья', primary: true),
      ReportColumn(
        'sum',
        'Сумма, сом',
        type: ReportValueType.money,
        summable: true,
      ),
    ];
    final data = ReportData(
      columns: cols,
      rows: const <ReportRow>[
        ReportRow(
          id: 'live',
          values: <String, Object?>{
            'day': '2026-12-02',
            'who': 'Хозтовары',
            'sum': 1200,
          },
        ),
        ReportRow(
          id: 'void',
          values: <String, Object?>{
            'day': '2026-12-03',
            'who': 'Аренда',
            'sum': 5000,
          },
          voided: true,
          voidReason: 'Введён дважды',
        ),
      ],
    );
    final meta = ReportExportMeta(
      title: '2. Расходы',
      clinic: 'Цадмир',
      period: 'декабрь 2026',
      generatedAt: DateTime(2026, 12, 3, 14, 5),
      generatedBy: 'Главный бухгалтер',
    );
    // Цвет — в том виде, в каком его хранит стиль ячейки (ARGB без «#»).
    final muted = xls.CellStyle(
      fontColorHex: xls.ExcelColor.fromHexString(kReportExportMutedHex),
    ).fontColor.colorHex;

    List<xls.Data?> rowWith(xls.Sheet sheet, String text) =>
        sheet.rows.firstWhere((r) => r.any((c) => c?.value.toString() == text));

    void check(xls.Sheet sheet) {
      final voided = rowWith(sheet, 'Аренда');
      final live = rowWith(sheet, 'Хозтовары');
      // Сумма и дата погашенной — приглушённым цветом, как текст.
      expect(voided[2]!.value, isA<xls.IntCellValue>());
      expect(voided[2]!.cellStyle?.fontColor.colorHex, muted);
      expect(voided[0]!.cellStyle?.fontColor.colorHex, muted);
      expect(voided[1]!.cellStyle?.fontColor.colorHex, muted);
      // Число осталось числом с денежным форматом.
      expect(
        voided[2]!.cellStyle?.numberFormat,
        live[2]!.cellStyle?.numberFormat,
      );
      // Действующая строка — обычным цветом.
      expect(live[2]!.cellStyle?.fontColor.colorHex, isNot(muted));
      expect(live[0]!.cellStyle?.fontColor.colorHex, isNot(muted));
    }

    test('сумма и дата погашенной строки — приглушённым стилем', () {
      final table = buildReportTable(data, const ReportViewState());
      final book = buildReportWorkbook(table, meta);
      check(book.tables[safeSheetName(meta.title)]!);
      // Итог — без погашенного.
      expect(table.totals['sum'], 1200);
    });

    test('стиль переживает сохранение файла', () {
      final table = buildReportTable(data, const ReportViewState());
      final book = xls.Excel.decodeBytes(encodeReportWorkbook(table, meta));
      check(book.tables[safeSheetName(meta.title)]!);
    });
  });
}
