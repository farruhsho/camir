import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/finance_repository.dart';
import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/overview/kpi_cards.dart';
import 'package:cadmir/features/finance/presentation/overview/overview_data.dart';
import 'package:cadmir/features/payments/data/cash_history_repository.dart';
import 'package:cadmir/features/payments/data/open_shift.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Исправления волны 3 в учёте и загрузке «Финансов» (исполнитель Ma):
/// поправки закрытых смен после конца периода (M1), три состояния кассы
/// (M2) и пересчёт закрытой кассы (C7), исключения «без смены» у расходов,
/// изъятий и счетов (M4), неполные недели (M5), дебиторка на прошлую дату
/// без поздних возвратов (M6), «оплачено, но приём не отмечен» (D4), те же
/// прошедшие дни прошлого периода (D-4) и имена без права на справочник
/// (K7).

final DateTime _today = DateTime(2026, 12, 3, 15);
final DateRange _november = DateRange(
  DateTime(2026, 11, 1),
  DateTime(2026, 11, 30),
);
final DateRange _december = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);

RawDoc _doc(String id, Map<String, dynamic> data) => (id: id, data: data);

RawSection _sec(List<RawDoc> docs, {bool truncated = false}) =>
    RawSection(docs, truncated: truncated);

CashShift _closedShift(
  String id, {
  required DateTime opened,
  required DateTime closed,
  num opening = 1000,
  num counted = 1000,
}) => CashShift(
  id: id,
  day: DateRange.iso(opened),
  openedAt: opened,
  closedAt: closed,
  openingAmount: opening,
  countedAmount: counted,
  status: kShiftClosed,
);

CashAdjustment _postClose(
  String id,
  String shiftId,
  String day,
  num amount, {
  String type = kAdjCorrectionOut,
}) => CashAdjustment(
  id: id,
  clinicId: 'c1',
  type: type,
  amount: amount,
  method: kPayCash,
  reason: 'Не проведён расход на воду',
  day: day,
  targetShiftId: shiftId,
  createdBy: 'buh',
  createdAt: DateTime.parse('${day}T11:00:00'),
);

Map<String, dynamic> _adjMap(CashAdjustment a) => <String, dynamic>{
  ...a.toMap(),
  'created_at': a.createdAt,
};

Map<String, dynamic> _shiftMap(CashShift s) => <String, dynamic>{
  'clinic_id': 'c1',
  'day': s.day,
  'opening_amount': s.openingAmount,
  'counted_amount': ?s.countedAmount,
  'status': s.status,
  'opened_at': ?s.openedAt,
  'closed_at': ?s.closedAt,
};

void main() {
  // ───────────────────────────────────────────────────────────────────────
  group('M1: поправки закрытой смены после конца периода', () {
    final s28 = _closedShift(
      's28',
      opened: DateTime(2026, 11, 28, 8),
      closed: DateTime(2026, 11, 28, 20),
    );
    final late = _postClose('A9', 's28', '2026-12-02', 70);

    test('дочитанная поправка — у смены, а не в оборотах периода', () {
      final ledger = FinanceLedger.compute(
        LedgerInput(
          range: _november,
          today: _today,
          shifts: <CashShift>[s28],
          postCloseAdjustments: <CashAdjustment>[late],
        ),
      );
      final line = ledger.shiftLines.firstWhere((l) => l.key == 's28');
      expect(line.postCloseOut, 70);
      expect(line.postCloseCount, 1);
      expect(line.postCloseKnown, isTrue);
      expect(line.knownPostCloseNet, -70);
      // В обороты ноября поправка от 02.12 не входит.
      expect(ledger.totals.correctionsOut, 0);
      expect(ledger.totals.cashMovement, 0);
      expect(ledger.operations, isEmpty);
    });

    test('одна поправка обеими выборками — не задваивается', () {
      final lastDay = _postClose('A8', 's28', '2026-11-30', 30);
      final ledger = FinanceLedger.compute(
        LedgerInput(
          range: _november,
          today: _today,
          shifts: <CashShift>[s28],
          adjustments: <CashAdjustment>[lastDay],
          postCloseAdjustments: <CashAdjustment>[lastDay, late],
        ),
      );
      final line = ledger.shiftLines.firstWhere((l) => l.key == 's28');
      expect(line.postCloseOut, 100);
      expect(line.postCloseCount, 2);
    });

    test('не дочитывали — поправки неизвестны, а не 0, и сказано словами', () {
      final ledger = FinanceLedger.compute(
        LedgerInput(range: _november, today: _today, shifts: <CashShift>[s28]),
      );
      final line = ledger.shiftLines.single;
      expect(line.postCloseKnown, isFalse);
      expect(line.knownPostCloseNet, isNull);
      expect(
        ledger.warnings.join(' '),
        contains('внесённые после конца периода, не загружались'),
      );
    });

    test('сбой дочитки — неизвестны, своими словами', () {
      final ledger = FinanceLedger.compute(
        LedgerInput(
          range: _november,
          today: _today,
          shifts: <CashShift>[s28],
          postCloseAdjustments: const <CashAdjustment>[],
          completeness: const LedgerCompleteness(
            failed: <String>{kSecPostClose},
          ),
        ),
      );
      expect(ledger.shiftLines.single.knownPostCloseNet, isNull);
      expect(ledger.warnings.join(' '), contains('не загрузились'));
      // Ни один показатель периода от этого раздела не зависит.
      expect(ledger.totals.receivedTotal, 0);
      expect(ledger.totals.cashMovement, 0);
    });

    test('период до сегодня — дочитывать нечего, поправки известны', () {
      final s2 = _closedShift(
        's2',
        opened: DateTime(2026, 12, 2, 8),
        closed: DateTime(2026, 12, 2, 20),
      );
      final ledger = FinanceLedger.compute(
        LedgerInput(range: _december, today: _today, shifts: <CashShift>[s2]),
      );
      expect(ledger.shiftLines.single.postCloseKnown, isTrue);
      expect(ledger.warnings.join(' '), isNot(contains('поправки')));
    });

    test('загрузчик: дочитка — отдельный раздел, сбой — неизвестно', () {
      final raw = ClinicRaw(
        clinicId: 'c1',
        shifts: _sec(<RawDoc>[_doc('s28', _shiftMap(s28))]),
        postCloseAdjustments: _sec(<RawDoc>[_doc('A9', _adjMap(late))]),
      );
      final load = buildClinicLoad(raw, range: _november, today: _today);
      expect(load.input.postCloseAdjustments!.single.id, 'A9');
      expect(load.input.adjustments, isEmpty);
      final line = FinanceLedger.compute(load.input).shiftLines.single;
      expect(line.knownPostCloseNet, -70);

      final failed = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          shifts: _sec(<RawDoc>[_doc('s28', _shiftMap(s28))]),
          postCloseAdjustments: const RawSection.failed('нет связи'),
        ),
        range: _november,
        today: _today,
      );
      expect(failed.input.completeness.isFailed(kSecPostClose), isTrue);
      final fl = FinanceLedger.compute(failed.input);
      expect(fl.shiftLines.single.knownPostCloseNet, isNull);
      // Сбой дочитки не делает неизвестными обороты периода.
      expect(fl.isFailed(LedgerMetric.received), isFalse);
      expect(fl.isFailed(LedgerMetric.cashMovement), isFalse);
    });

    test('в следующем периоде поправка — строкой своей смены, не «не '
        'загружена»', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          // Смена 28.11 прочитана с запасом назад, но декабрь не пересекает.
          shifts: _sec(<RawDoc>[_doc('s28', _shiftMap(s28))]),
          adjustments: _sec(<RawDoc>[_doc('A9', _adjMap(late))]),
        ),
        range: _december,
        today: _today,
      );
      expect(load.input.shifts, isEmpty);
      final ledger = FinanceLedger.compute(load.input);
      final b = ledger
          .buckets(LedgerGroup.shift)
          .firstWhere((x) => x.key == 's28');
      expect(b.label, contains('28.11'));
      expect(b.label, contains('вне периода'));
      expect(b.label, isNot(contains('не загружена')));
    });

    test('история кассы: какие смены дочитывать и полнота дочитки', () {
      final open = CashShift(
        id: 'o',
        day: '2026-11-29',
        openingAmount: 0,
        status: kShiftOpen,
      );
      expect(
        postCloseShiftIds(<CashShift>[s28, open], _november, _today),
        <String>['s28'],
      );
      // Период до сегодня — дочитывать нечего.
      expect(postCloseShiftIds(<CashShift>[s28], _december, _today), isNull);
      final h = CashHistory(
        range: _november,
        payments: const <Payment>[],
        refunds: const <Payment>[],
        withdrawals: const <CashWithdrawal>[],
        expenses: const <CashExpense>[],
        shifts: <CashShift>[s28],
        truncated: const <String>{},
        postCloseFailed: true,
      );
      expect(h.postCloseCompleteness.isFailed(kSecPostClose), isTrue);
      expect(
        CashHistory(
          range: _november,
          payments: const <Payment>[],
          refunds: const <Payment>[],
          withdrawals: const <CashWithdrawal>[],
          expenses: const <CashExpense>[],
          shifts: const <CashShift>[],
          truncated: const <String>{},
          postCloseUnreadable: 2,
        ).postCloseCompleteness.isPartial(kSecPostClose),
        isTrue,
      );
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('M2 и C7: три состояния кассы и пересчёт закрытой', () {
    final cashSpec = kOverviewKpis.firstWhere(
      (s) => s.metric == LedgerMetric.cashOnHand,
    );
    KpiInputs inputs(LedgerInput i) => KpiInputs(
      range: i.range,
      today: _today,
      cashOnHandApplies: true,
      multiClinic: false,
      hasOpenShift: i.openShift != null,
      cashState: i.cashState,
      closedCash: i.closedCash,
      fullyRefundedPaymentIds: const <String>{},
      openSheetCash: () {},
      openSheetReceivables: () {},
    );

    final lastShift = _closedShift(
      'sLast',
      opened: DateTime(2026, 12, 2, 8),
      closed: DateTime(2026, 12, 2, 18, 40),
      counted: 12000,
    );
    OpenCash closedCash({num? lastCounted = 12000, String? sid = 'sLast'}) =>
        OpenCash(
          registerId: 'c1__main',
          register: CashRegister(
            id: 'c1__main',
            clinicId: 'c1',
            lastCounted: lastCounted,
            lastClosedShiftId: sid,
          ),
        );

    test('касса закрыта — пересчёт при закрытии, с датой и словами', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          openCash: closedCash(),
          closedShift: _sec(<RawDoc>[_doc('sLast', _shiftMap(lastShift))]),
          closedShiftAdjustments: _sec(<RawDoc>[
            _doc('A1', _adjMap(_postClose('A1', 'sLast', '2026-12-03', 70))),
          ]),
        ),
        range: _december,
        today: _today,
      );
      final i = load.input;
      expect(i.cashState, CashState.closed);
      expect(i.closedCash!.lastCounted, 12000);
      expect(i.closedCash!.closedAt, DateTime(2026, 12, 2, 18, 40));
      expect(i.closedCash!.postCloseNet, -70);
      final ledger = FinanceLedger.compute(i);
      expect(ledger.totals.cashOnHand, isNull);
      // На карточке — пересчёт, а не прочерк; подпись — что это пересчёт.
      expect(kpiValue(cashSpec, ledger, inputs(i)), 12000);
      final note = kpiNote(cashSpec, ledger, inputs(i))!.text;
      expect(note, contains('пересчитано при закрытии смены 02.12 18:40'));
      expect(note, contains('смена не открыта'));
      expect(note, contains('в пересчёт не входят'));
    });

    test('пересчёт неизвестен — «неизвестен» словами, а не 0', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          openCash: closedCash(lastCounted: null, sid: null),
        ),
        range: _december,
        today: _today,
      );
      final ledger = FinanceLedger.compute(load.input);
      expect(kpiValue(cashSpec, ledger, inputs(load.input)), isNull);
      expect(
        kpiNote(cashSpec, ledger, inputs(load.input))!.text,
        contains('пересчёт при закрытии неизвестен'),
      );
    });

    test('касса не прочиталась — «состояние неизвестно», не «не открыта»', () {
      final load = buildClinicLoad(
        const ClinicRaw(clinicId: 'c1', openCashError: 'отказ'),
        range: _december,
        today: _today,
      );
      final ledger = FinanceLedger.compute(load.input);
      final note = kpiNote(cashSpec, ledger, inputs(load.input))!;
      expect(note.text, contains('состояние кассы неизвестно'));
      expect(note.text, isNot(contains('не открыта')));
      expect(kpiValue(cashSpec, ledger, inputs(load.input)), isNull);
    });

    test('смена открыта, документы окна не загрузились — «не посчитан»', () {
      final open = CashShift(
        id: 's1',
        day: '2026-11-30',
        openedAt: DateTime(2026, 11, 30, 20),
        openingAmount: 1000,
        status: kShiftOpen,
      );
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          openCash: OpenCash(registerId: 'c1__main', shift: open),
          openShiftWindow: const ShiftWindowRaw(
            payments: RawSection.failed('нет связи'),
          ),
        ),
        range: _december,
        today: _today,
      );
      final ledger = FinanceLedger.compute(load.input);
      final note = kpiNote(cashSpec, ledger, inputs(load.input))!;
      expect(note.text, contains('не посчитан'));
      expect(note.text, isNot(contains('не открыта')));
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('M4: исключения «без смены» у расхода, изъятия и счёта', () {
    test('override_reason читается и помечает операцию', () {
      final e = CashExpense.fromMap(<String, dynamic>{
        'id': 'e1',
        'amount': 3000,
        'category': 'Хозтовары',
        'method': 'cash',
        'day': '2026-12-02',
        'override_reason': 'Касса закрыта, срочная покупка',
      });
      final w = CashWithdrawal.fromMap(<String, dynamic>{
        'id': 'w1',
        'amount': 500,
        'day': '2026-12-02',
        'override_reason': 'Касса закрыта, инкассация',
      });
      expect(e.isOverride, isTrue);
      expect(w.isOverride, isTrue);
      expect(
        CashExpense.fromMap(<String, dynamic>{
          'id': 'e0',
          'amount': 1,
          'day': '2026-12-02',
        }).isOverride,
        isFalse,
      );

      final inv = Invoice(
        id: 'i1',
        clinicId: 'c1',
        patientId: 'p',
        patientName: 'Пациент',
        items: const <PaymentItem>[PaymentItem(service: 'Курс', price: 900)],
        total: 900,
        status: kInvoiceOpen,
        day: '2026-12-02',
        overrideReason: 'Касса закрыта, долг',
      );
      final voided = CashExpense.fromMap(<String, dynamic>{
        'id': 'e2',
        'amount': 99,
        'day': '2026-12-02',
        'voided': true,
        'override_reason': 'Касса закрыта, ошибка',
      });
      final ledger = FinanceLedger.compute(
        LedgerInput(
          range: _december,
          today: _today,
          expenses: <CashExpense>[e, voided],
          withdrawals: <CashWithdrawal>[w],
          invoices: <Invoice>[inv],
        ),
      );
      for (final id in <String>['e1', 'w1', 'i1']) {
        expect(
          ledger.operations.firstWhere((o) => o.docId == id).isOverride,
          isTrue,
          reason: id,
        );
      }
      // Погашенный расход в счётчик не входит — его нет и в итогах.
      expect(ledger.totals.overrideCount, 3);
      expect(
        ledger.operations.where((o) => o.isOverride).map((o) => o.type).toSet(),
        containsAll(<LedgerOpType>[
          LedgerOpType.expense,
          LedgerOpType.withdrawal,
          LedgerOpType.invoice,
        ]),
      );
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('M5: неполные недели', () {
    // 01.11.2026 — воскресенье, 30.11 — понедельник, 01.10 — четверг.
    final october = DateRange(DateTime(2026, 10, 1), DateTime(2026, 10, 31));

    test('подпись недели — пересечение с периодом, у строки — число дней', () {
      final nov = FinanceLedger.compute(
        LedgerInput(range: _november, today: _today),
      );
      final weeks = nov.buckets(LedgerGroup.week);
      expect(weeks.map((b) => b.label).toList(), <String>[
        '01.11',
        '02.11 – 08.11',
        '09.11 – 15.11',
        '16.11 – 22.11',
        '23.11 – 29.11',
        '30.11',
      ]);
      expect(weeks.map((b) => b.days).toList(), <int>[1, 7, 7, 7, 7, 1]);
      expect(weeks.first.fullUnit, isFalse);
      expect(weeks[1].fullUnit, isTrue);
      expect(timeAxisLabelOf(weeks.first), '01.11');
      final dec = FinanceLedger.compute(
        LedgerInput(range: _december, today: DateTime(2026, 12, 31)),
      );
      // Раньше — «30.11 – 06.12», хотя данные в ней только с 1 декабря.
      expect(dec.buckets(LedgerGroup.week).first.label, '01.12 – 06.12');
    });

    test('недели с разным числом дней не сопоставляются — и это сказано', () {
      final nov = FinanceLedger.compute(
        LedgerInput(range: _november, today: _today),
      );
      final oct = FinanceLedger.compute(
        LedgerInput(range: october, today: _today),
      );
      final slots = alignTimeSlots(nov, oct, LedgerGroup.week);
      // 1 день против 4 — не сравниваются; полные недели — сравниваются;
      // 5-я: 7 дней против 6 — нет.
      expect(slots[0].previous, isNull);
      expect(slots[0].unmatched?.days, 4);
      expect(slots[1].previous?.days, 7);
      expect(slots[4].previous, isNull);
      expect(slots[4].unmatched?.days, 6);
      expect(slots[5].previous, isNull);
      expect(unmatchedSlotsNote(slots), contains('не сравниваются'));
      // По дням всё сопоставимо, подписи нет.
      expect(
        unmatchedSlotsNote(alignTimeSlots(nov, oct, LedgerGroup.day)),
        isNull,
      );
    });

    test('февраль 28 и 29 дней — оба целые месяцы, сравниваются', () {
      final y28 = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2028, 1, 1), DateTime(2028, 12, 31)),
          today: DateTime(2029, 1, 5),
        ),
      );
      final y27 = FinanceLedger.compute(
        LedgerInput(
          range: DateRange(DateTime(2027, 1, 1), DateTime(2027, 12, 31)),
          today: DateTime(2029, 1, 5),
        ),
      );
      final slots = alignTimeSlots(y28, y27, LedgerGroup.month);
      expect(slots[1].current.days, 29);
      expect(slots[1].previous?.days, 28);
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('M6: дебиторка на прошлую дату — без поздних возвратов', () {
    final invoice = Invoice(
      id: 'I',
      clinicId: 'c1',
      patientId: 'p',
      patientName: 'Пациент',
      items: const <PaymentItem>[PaymentItem(service: 'Курс', price: 5000)],
      total: 5000,
      status: kInvoicePaid,
      day: '2026-11-20',
    );
    Payment pay({
      String status = kPayPaid,
      num? refundedAmount,
      String? refundDay,
    }) => Payment(
      id: 'P',
      clinicId: 'c1',
      patientName: 'Пациент',
      items: const <PaymentItem>[PaymentItem(service: 'Курс', price: 5000)],
      total: 5000,
      method: kPayCash,
      status: status,
      day: '2026-11-25',
      invoiceId: 'I',
      refundedAmount: refundedAmount,
      refundDay: refundDay,
    );

    test('документ возврата 03.12: на 30.11 счёт закрыт, сейчас — долг', () {
      final s = ReceivablesSnapshot(
        invoices: <Invoice>[invoice],
        payments: <Payment>[
          pay(
            status: kPayRefunded,
            refundedAmount: 5000,
            refundDay: '2026-12-03',
          ),
        ],
        refunds: <PaymentRefund>[
          const PaymentRefund(
            id: 'R',
            paymentId: 'P',
            amount: 5000,
            amounts: MethodAmounts(cash: 5000),
            reason: 'Отказ от курса',
            refundDay: '2026-12-03',
          ),
        ],
      );
      expect(receivablesOf(s, asOfIso: '2026-11-30').invoicesDue, 0);
      expect(receivablesOf(s, asOfIso: '2026-12-03').invoicesDue, 5000);
      expect(receivablesOf(s).invoicesDue, 5000);
    });

    test('старая схема (refund_day на платеже) — так же', () {
      final s = ReceivablesSnapshot(
        invoices: <Invoice>[invoice],
        payments: <Payment>[pay(status: kPayRefunded, refundDay: '2026-12-03')],
      );
      expect(receivablesOf(s, asOfIso: '2026-11-30').invoicesDue, 0);
      expect(receivablesOf(s).invoicesDue, 5000);
    });

    test('частичный возврат после даты — возвращается только его часть', () {
      final s = ReceivablesSnapshot(
        invoices: <Invoice>[invoice],
        payments: <Payment>[pay(refundedAmount: 2000)],
        refunds: <PaymentRefund>[
          const PaymentRefund(
            id: 'R1',
            paymentId: 'P',
            amount: 500,
            amounts: MethodAmounts(cash: 500),
            reason: 'Часть',
            refundDay: '2026-11-28',
          ),
          const PaymentRefund(
            id: 'R2',
            paymentId: 'P',
            amount: 1500,
            amounts: MethodAmounts(cash: 1500),
            reason: 'Часть',
            refundDay: '2026-12-02',
          ),
        ],
      );
      // На 30.11 возвращено только 500 → долг 500; сейчас — 2000.
      expect(receivablesOf(s, asOfIso: '2026-11-30').invoicesDue, 500);
      expect(receivablesOf(s).invoicesDue, 2000);
    });

    test('возврат без даты — считается раньше даты, и это сказано', () {
      final s = ReceivablesSnapshot(
        invoices: <Invoice>[invoice],
        payments: <Payment>[pay(status: kPayRefunded)],
      );
      final r = receivablesOf(s, asOfIso: '2026-11-30');
      expect(r.invoicesDue, 5000);
      expect(r.undatedRefunds, 1);
      final ledger = FinanceLedger.compute(
        LedgerInput(range: _november, today: _today, receivables: s),
      );
      expect(
        ledger.warnings.join(' '),
        contains('Возвратов по счетам без даты'),
      );
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('D4: «оплачено, но приём не отмечен»', () {
    RawDoc visit(String id, num price) => _doc(id, <String, dynamic>{
      'clinic_id': 'c1',
      'patient_id': 'p$id',
      'patient_name': 'Пациент $id',
      'service_name': 'Консультация',
      'service_price': price,
      'status': kVisitAwaitingPayment,
      'day': '2026-11-20',
    });
    RawDoc payFor(String id, String visitId, {String status = kPayPaid}) =>
        _doc(id, <String, dynamic>{
          'clinic_id': 'c1',
          'visit_id': visitId,
          'status': status,
          'total': 1500,
        });

    test('приём с проведённым платежом — не долг, отдельный список', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          receivables: ReceivablesRaw(
            invoices: RawSection.empty,
            awaitingVisits: _sec(<RawDoc>[
              visit('V1', 1500),
              visit('V2', 2000),
              visit('V3', 700),
            ]),
            visitPayments: _sec(<RawDoc>[
              payFor('P1', 'V1'),
              // Возвращённый платёж — приём действительно не оплачен.
              payFor('P3', 'V3', status: kPayRefunded),
            ]),
          ),
        ),
        range: _december,
        today: _today,
      );
      final s = load.input.receivables!;
      expect(s.awaitingVisits.map((v) => v.id), <String>['V2', 'V3']);
      expect(s.paidAwaitingVisits.map((v) => v.id), <String>['V1']);
      final t = FinanceLedger.compute(load.input).totals;
      expect(t.receivables!.visitsDue, 2700);
      expect(t.receivables!.paidAwaitingCount, 1);
      expect(t.unpaidServicesCount, 2);
      expect(load.info.join(' '), contains('Оплачено, но приём не отмечен: 1'));
    });

    test('сбой проверки — словами: долг может быть меньше', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          receivables: ReceivablesRaw(
            invoices: RawSection.empty,
            awaitingVisits: _sec(<RawDoc>[visit('V1', 1500)]),
            visitPayments: const RawSection.failed('нет связи'),
          ),
        ),
        range: _december,
        today: _today,
      );
      final ledger = FinanceLedger.compute(load.input);
      expect(ledger.totals.receivables!.visitsUnchecked, isTrue);
      expect(ledger.totals.receivables!.visitsDue, 1500);
      expect(ledger.warnings.join(' '), contains('могут быть уже оплаченные'));
      final spec = kOverviewKpis.firstWhere(
        (s) => s.metric == LedgerMetric.receivables,
      );
      final note = kpiNote(
        spec,
        ledger,
        KpiInputs(
          range: _december,
          today: _today,
          cashOnHandApplies: true,
          multiClinic: false,
          hasOpenShift: false,
          fullyRefundedPaymentIds: const <String>{},
          openSheetCash: () {},
          openSheetReceivables: () {},
        ),
      )!;
      // Ошибка — в сторону большего долга: «не меньше» было бы неправдой.
      expect(note.text, contains('может быть меньше'));
      expect(note.text, isNot(contains('не меньше')));
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('K7: имена сотрудников без права на справочник', () {
    test('права, при которых правила откроют specialists', () {
      bool can(Set<String> perms) => canReadStaffNames(perms.contains);
      expect(can(<String>{'payments.read'}), isFalse);
      expect(can(<String>{'payments.read', 'payments.create'}), isTrue);
      expect(can(<String>{'dashboard.view'}), isTrue);
      expect(can(<String>{'finance.view'}), isTrue);
      expect(can(<String>{'payroll.manage'}), isTrue);
    });

    test('не читали по праву — «Сотрудник», без пометки о сбое', () {
      final load = buildClinicLoad(
        ClinicRaw(
          clinicId: 'c1',
          staffDenied: true,
          payments: _sec(<RawDoc>[
            _doc('a', <String, dynamic>{
              'clinic_id': 'c1',
              'items': <Map<String, dynamic>>[
                <String, dynamic>{'service': 'Приём', 'price': 100},
              ],
              'total': 100,
              'method': 'cash',
              'status': 'paid',
              'day': '2026-12-02',
              'created_by': 'uid-7f2a',
            }),
          ]),
        ),
        range: _december,
        today: _today,
      );
      expect(load.input.staffNames['uid-7f2a'], 'Сотрудник · 7f2a');
      expect(load.notes, isEmpty);
      expect(load.info.join(' '), contains('Имена сотрудников не показаны'));
    });
  });

  // ───────────────────────────────────────────────────────────────────────
  group('D-4: загрузчик берёт те же прошедшие дни прошлого периода', () {
    test('«этот месяц» 3 декабря — прошлый период 1–3 ноября', () async {
      final c = ProviderContainer(
        overrides: [
          financePeriodProvider.overrideWith(
            (ref) => PeriodSelection.of(PeriodPreset.thisMonth, now: _today),
          ),
          financeClinicsProvider.overrideWith(
            (ref) async => const <FinanceSources>[
              FinanceSources(clinicId: 'c1'),
            ],
          ),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(previousFinanceQueryProvider, (_, _) {});
      addTearDown(sub.close);
      final q = await c.read(previousFinanceQueryProvider.future);
      expect(q!.range.fromIso, '2026-11-01');
      expect(q.range.toIso, '2026-11-03');
    });

    test('дельта карточки — «к тем же дням прошлого месяца»', () {
      final received = kOverviewKpis.firstWhere(
        (s) => s.metric == LedgerMetric.received,
      );
      expect(
        kpiDeltaText(
          received,
          const LedgerDelta(100, 100),
          versus: 'к тем же дням прошлого месяца',
        ),
        'без изменений к тем же дням прошлого месяца',
      );
    });
  });
}
