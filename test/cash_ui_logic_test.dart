import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/cash_withdrawal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_report_pdf.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:flutter_test/flutter_test.dart';

/// Чистая логика экранов кассы: то, на чём держатся закрытие смены
/// (расхождение и обязательное объяснение), открытие (причина при
/// расхождении с пересчётом), возврат (лимит по способам), строки отчёта
/// (одна цепочка для экрана, PDF и Excel) и операции смены.

final _open = DateTime(2026, 12, 3, 9, 12);

CashShift _shift({
  String id = 's1',
  num opening = 500,
  DateTime? openedAt,
  DateTime? closedAt,
  String status = kShiftOpen,
}) => CashShift(
  id: id,
  day: '2026-12-03',
  openingAmount: opening,
  openedAt: openedAt ?? _open,
  closedAt: closedAt,
  status: status,
  openedBy: 'u1',
);

Payment _pay(
  String id,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  String? shiftId = 's1',
  DateTime? at,
  num? refundedAmount,
  String status = kPayPaid,
  String day = '2026-12-03',
  String? fiscal,
}) => Payment(
  id: id,
  patientName: 'Пациент $id',
  items: <PaymentItem>[PaymentItem(service: 'Услуга', price: total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: day,
  shiftId: shiftId,
  createdAt: at ?? _open.add(const Duration(hours: 1)),
  refundedAmount: refundedAmount,
  fiscalNumber: fiscal,
);

ShiftReport _report() {
  final s = _shift();
  final at = _open.add(const Duration(hours: 2));
  return ShiftReport.compute(
    shift: s,
    payments: <Payment>[
      _pay('p1', 1000, fiscal: '1'),
      _pay('p2', 500, method: kPayCard),
    ],
    refunds: <PaymentRefund>[
      PaymentRefund(
        id: 'r1',
        paymentId: 'p1',
        amount: 100,
        amounts: const MethodAmounts(cash: 100),
        reason: 'Отказ',
        refundDay: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
    ],
    expenses: <CashExpense>[
      CashExpense(
        id: 'e1',
        amount: 50,
        category: 'Вода',
        method: kPayCash,
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
      // Погашенный расход в суммы не входит.
      CashExpense(
        id: 'e2',
        amount: 999,
        category: 'Ошибка',
        method: kPayCash,
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
        voided: true,
        voidReason: 'проведено дважды по ошибке',
      ),
    ],
    withdrawals: <CashWithdrawal>[
      CashWithdrawal(
        id: 'w1',
        amount: 200,
        reason: 'инкассация',
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
    ],
    adjustments: <CashAdjustment>[
      CashAdjustment(
        id: 'a1',
        type: kAdjDeposit,
        amount: 300,
        method: kPayCash,
        reason: 'размен',
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
      CashAdjustment(
        id: 'a2',
        type: kAdjCorrectionIn,
        amount: 20,
        method: kPayCash,
        reason: 'не проведён приход',
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
      CashAdjustment(
        id: 'a3',
        type: kAdjCorrectionOut,
        amount: 10,
        method: kPayCash,
        reason: 'лишний приход в кассе',
        day: '2026-12-03',
        shiftId: 's1',
        createdAt: at,
      ),
    ],
  );
}

void main() {
  group('ввод суммы', () {
    test('пробелы, запятая, пусто и мусор', () {
      expect(parseMoneyInput('1 200,50'), 1200.5);
      expect(parseMoneyInput('0'), 0);
      expect(parseMoneyInput(''), isNull);
      expect(parseMoneyInput('  '), isNull);
      expect(parseMoneyInput('abc'), isNull);
    });

    test('деньги на экране — со знаком минус, а не дефисом', () {
      expect(cashMoney(1200), '1 200 сом');
      expect(cashMoney(-50.5), '−50,50 сом');
      expect(cashMoneySigned(200), '+200 сом');
      expect(cashMoneySigned(-200), '−200 сом');
      expect(cashMoneySigned(0), '0 сом');
    });

    test('русское число', () {
      expect(ruPlural(1, 'чек', 'чека', 'чеков'), 'чек');
      expect(ruPlural(3, 'чек', 'чека', 'чеков'), 'чека');
      expect(ruPlural(11, 'чек', 'чека', 'чеков'), 'чеков');
      expect(ruPlural(22, 'чек', 'чека', 'чеков'), 'чека');
      expect(ruPlural(25, 'чек', 'чека', 'чеков'), 'чеков');
    });
  });

  group('открытие смены', () {
    const reg = CashRegister(
      id: 'c1__main',
      clinicId: 'c1',
      name: 'Основная касса',
      lastCounted: 1000,
    );

    test('остаток совпал с пересчётом — причина не нужна', () {
      final c = checkShiftOpening(register: reg, amountText: '1000');
      expect(c.canSubmit, isTrue);
      expect(c.needsReason, isFalse);
      expect(c.lastCounted, 1000);
    });

    test('остаток расходится — без причины от 10 символов нельзя', () {
      final no = checkShiftOpening(register: reg, amountText: '900');
      expect(no.needsReason, isTrue);
      expect(no.canSubmit, isFalse);
      final short = checkShiftOpening(
        register: reg,
        amountText: '900',
        reason: 'инкасс',
      );
      expect(short.canSubmit, isFalse);
      final ok = checkShiftOpening(
        register: reg,
        amountText: '900',
        reason: 'инкассация вечером',
      );
      expect(ok.canSubmit, isTrue);
    });

    test('пересчёт прошлой смены неизвестен — сравнивать не с чем', () {
      final c = checkShiftOpening(register: null, amountText: '700');
      expect(c.canSubmit, isTrue);
      expect(c.needsReason, isFalse);
      expect(c.lastCounted, isNull);
    });

    test('пустое поле — не ноль, а «введите сумму»', () {
      final c = checkShiftOpening(register: reg, amountText: '');
      expect(c.canSubmit, isFalse);
      expect(c.opening, isNull);
      expect(c.error, isNotNull);
    });

    test('замок на закрытую смену касса не держит — открыть можно', () {
      const stale = CashRegister(
        id: 'c1__main',
        clinicId: 'c1',
        name: 'Основная касса',
        openShiftId: 'old',
        lastCounted: 1000,
      );
      expect(
        checkShiftOpening(register: stale, amountText: '1000').canSubmit,
        isTrue,
      );
    });
  });

  group('закрытие смены', () {
    final expected = _report();

    test('ожидаемый остаток — одна формула', () {
      // 500 + 1000 − 100 − 50 − 200 + 300 + 20 − 10
      expect(expected.expectedCash, 1460);
    });

    test('сходится — объяснение не нужно', () {
      final c = checkShiftClose(expected: expected, countedText: '1460');
      expect(c.difference, 0);
      expect(c.needsReason, isFalse);
      expect(c.canSubmit, isTrue);
      expect(differenceLabel(c.difference!), 'Касса сходится');
    });

    test('расхождение в пределах тыйына — ноль', () {
      final c = checkShiftClose(expected: expected, countedText: '1460,004');
      expect(c.difference, 0);
      expect(c.canSubmit, isTrue);
    });

    test('недостача — без объяснения от 10 символов закрыть нельзя', () {
      final c = checkShiftClose(expected: expected, countedText: '1410');
      expect(c.difference, -50);
      expect(c.needsReason, isTrue);
      expect(c.canSubmit, isFalse);
      expect(c.error, contains('Недостача'));
      expect(differenceLabel(-50), startsWith('Недостача 50'));
      final short = checkShiftClose(
        expected: expected,
        countedText: '1410',
        reason: 'сдача',
      );
      expect(short.canSubmit, isFalse);
      final ok = checkShiftClose(
        expected: expected,
        countedText: '1410',
        reason: 'выдана лишняя сдача пациенту',
      );
      expect(ok.canSubmit, isTrue);
    });

    test('излишек тоже требует объяснения', () {
      final c = checkShiftClose(expected: expected, countedText: '1500');
      expect(c.difference, 40);
      expect(c.needsReason, isTrue);
      expect(c.error, contains('Излишек'));
    });

    test('пересчёт не введён — закрывать нечего', () {
      final c = checkShiftClose(expected: expected, countedText: '');
      expect(c.counted, isNull);
      expect(c.canSubmit, isFalse);
    });

    test('чеки без номера ККМ — информативно, закрытию не мешают', () {
      expect(expected.fiscalGapCount, 1); // p2 картой без номера
      expect(fiscalGapNote(0), isNull);
      expect(
        fiscalGapNote(1),
        '1 чек без номера ККМ — смену можно закрыть, он попадёт в реестр ККМ.',
      );
      expect(fiscalGapNote(3), startsWith('3 чека без номера ККМ'));
      expect(fiscalGapNote(5), contains('они попадут в реестр ККМ'));
      // Пропуски не делают закрытие невозможным.
      expect(
        checkShiftClose(expected: expected, countedText: '1460').canSubmit,
        isTrue,
      );
    });
  });

  group('возврат', () {
    final mixed = _pay(
      'm1',
      500,
      method: kPayMixed,
      splits: <String, num>{kPayCash: 300, kPayCard: 200},
      refundedAmount: 0,
    );
    final left = refundableByMethod(mixed, const <PaymentRefund>[]);

    test('способы возврата — только те, которыми платили', () {
      expect(refundMethodsOf(mixed), <String>[kPayCash, kPayCard]);
      expect(refundMethodsOf(_pay('x', 100, method: kPayCard)), <String>[
        kPayCard,
      ]);
    });

    test('наличными не больше наличной части', () {
      final c = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '400'},
        reason: 'Отказ',
      );
      expect(c.canSubmit, isFalse);
      expect(c.error, isNotNull);
    });

    test('полный возврат — все способы до конца', () {
      final c = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '300', kPayCard: '200'},
        reason: 'Отказ пациента',
      );
      expect(c.canSubmit, isTrue);
      expect(c.full, isTrue);
      expect(c.amounts, const MethodAmounts(cash: 300, card: 200));
    });

    test('частичный возврат и обязательная причина', () {
      final noReason = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '100'},
        reason: '',
      );
      expect(noReason.canSubmit, isFalse);
      final ok = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '100'},
        reason: 'Отказ',
      );
      expect(ok.canSubmit, isTrue);
      expect(ok.full, isFalse);
    });

    test('второй частичный — по остатку после первого', () {
      final p = _pay(
        'm2',
        500,
        method: kPayMixed,
        splits: <String, num>{kPayCash: 300, kPayCard: 200},
        refundedAmount: 100,
      );
      final prev = <PaymentRefund>[
        const PaymentRefund(
          id: 'r1',
          paymentId: 'm2',
          amount: 100,
          amounts: MethodAmounts(cash: 100),
          reason: 'Отказ',
          refundDay: '2026-12-03',
        ),
      ];
      final l = refundableByMethod(p, prev);
      expect(l, const MethodAmounts(cash: 200, card: 200));
      final over = checkRefund(
        payment: p,
        previous: prev,
        left: l,
        inputs: <String, String>{kPayCash: '250'},
        reason: 'Отказ',
      );
      expect(over.canSubmit, isFalse);
      final ok = checkRefund(
        payment: p,
        previous: prev,
        left: l,
        inputs: <String, String>{kPayCash: '200', kPayCard: '200'},
        reason: 'Отказ',
      );
      expect(ok.canSubmit, isTrue);
      expect(ok.full, isTrue);
    });

    test('разбивка остатка неизвестна — возврат не оформляется', () {
      final c = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: null,
        inputs: <String, String>{kPayCash: '100'},
        reason: 'Отказ',
      );
      expect(c.canSubmit, isFalse);
      expect(c.error, kRefundBreakdownUnknown);
    });

    test('касса закрыта — без причины исключения нельзя', () {
      final no = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '100'},
        reason: 'Отказ',
        needsOverride: true,
        overrideReason: 'ККМ',
      );
      expect(no.canSubmit, isFalse);
      final ok = checkRefund(
        payment: mixed,
        previous: const <PaymentRefund>[],
        left: left,
        inputs: <String, String>{kPayCash: '100'},
        reason: 'Отказ',
        needsOverride: true,
        overrideReason: 'смену откроет кассир в 10:00',
      );
      expect(ok.canSubmit, isTrue);
    });

    test('подпись у платежа: «возвращено N из M», полностью — отдельно', () {
      expect(refundProgressLabel(_pay('a', 500, refundedAmount: 0)), isNull);
      expect(
        refundProgressLabel(_pay('b', 500, refundedAmount: 100)),
        'возвращено ${cashMoney(100)} из ${cashMoney(500)}',
      );
      expect(
        refundProgressLabel(_pay('c', 500, refundedAmount: 500)),
        'возвращён полностью',
      );
      // Старая схема: статус «возвращён» без суммы — полный возврат.
      expect(
        refundProgressLabel(_pay('d', 500, status: kPayRefunded)),
        'возвращён полностью',
      );
    });
  });

  group('изъятие, внесение, корректировка, сторно, расход', () {
    test('изъятие без причины — нельзя', () {
      expect(checkWithdrawal(amountText: '100', reason: ''), isNotNull);
      expect(checkWithdrawal(amountText: '0', reason: 'банк'), isNotNull);
      expect(checkWithdrawal(amountText: '100', reason: 'инкассация'), isNull);
      expect(
        checkWithdrawal(
          amountText: '100',
          reason: 'инкассация',
          needsOverride: true,
          overrideReason: 'коротко',
        ),
        isNotNull,
      );
    });

    test('внесение — только наличные, корректировка — причина от 10', () {
      expect(
        checkAdjustment(
          type: kAdjDeposit,
          amountText: '100',
          method: kPayCard,
          reason: 'размен',
        ),
        isNotNull,
      );
      expect(
        checkAdjustment(
          type: kAdjDeposit,
          amountText: '100',
          method: kPayCash,
          reason: 'размен',
        ),
        isNull,
      );
      expect(
        checkAdjustment(
          type: kAdjCorrectionOut,
          amountText: '100',
          method: kPayCash,
          reason: 'ошибка',
        ),
        isNotNull,
      );
      expect(
        checkAdjustment(
          type: kAdjCorrectionOut,
          amountText: '100',
          method: kPayCash,
          reason: 'ошибка в сумме изъятия',
        ),
        isNull,
      );
    });

    test('сторно — причина от 10 символов', () {
      expect(checkVoid('ошибка'), isNotNull);
      expect(checkVoid('проведено дважды'), isNull);
    });

    test('расход — сумма, статья и при исключении — причина', () {
      expect(checkExpense(amountText: '50', category: ''), isNotNull);
      expect(checkExpense(amountText: '50', category: 'Вода'), isNull);
      expect(
        checkExpense(
          amountText: '50',
          category: 'Вода',
          needsOverride: true,
          overrideReason: '',
        ),
        isNotNull,
      );
    });
  });

  group('строки отчёта смены — одни для экрана, PDF и Excel', () {
    final r = _report();

    test('цепочка наличных сходится в ожидаемый остаток', () {
      final rows = shiftReportRows(r);
      final highlight = rows.firstWhere(
        (x) => x.kind == CashReportRowKind.highlight,
      );
      expect(highlight.value, r.expectedCash);
      num sum = 0;
      for (final x in rows) {
        if (identical(x, highlight)) break;
        if (x.isSection || x.value == null) continue;
        sum += x.sign < 0 ? -x.value! : x.value!;
      }
      expect(sum, r.expectedCash);
      // Погашенный расход 999 не попал никуда.
      expect(rows.firstWhere((x) => x.label == 'Расходы наличными').value, 50);
    });

    test('все разделы отчёта на месте', () {
      final labels = shiftReportRows(r).map((x) => x.label).toList();
      for (final l in <String>[
        'Остаток на начало смены',
        'Приход наличными',
        'Возвраты наличными',
        'Расходы наличными',
        'Изъятия',
        'Внесения',
        'Корректировки в ящик',
        'Корректировки из ящика',
        'Ожидаемый остаток наличных',
        'Приход по способам оплаты',
        'Возвраты по способам',
        'Расходы по способам',
        'Выдано в долг (счета)',
        'Чеков без номера ККМ',
      ]) {
        expect(labels, contains(l));
      }
    });

    test('с пересчётом — пересчитано и расхождение', () {
      final rows = shiftReportRows(r.withCounted(1400));
      expect(
        rows.firstWhere((x) => x.label == 'Пересчитано фактически').value,
        1400,
      );
      expect(
        rows.firstWhere((x) => x.label == 'Расхождение').text,
        contains('недостача'),
      );
    });

    test('дневной срез без смены — без остатка на начало', () {
      final labels = shiftReportRows(
        r,
        hasShift: false,
      ).map((x) => x.label).toList();
      expect(labels, isNot(contains('Остаток на начало смены')));
      expect(labels.any((l) => l.startsWith('Движение наличных')), isTrue);
    });

    test('Excel: суммы цепочки со знаком складываются в остаток', () {
      const meta = CashReportMeta(
        title: 'Отчёт смены кассы',
        periodLine: 'Смена 03.12.2026',
        fileName: 'x',
      );
      final rows = cashReportXlsxRows(r, meta);
      num sum = 0;
      for (final row in rows.skip(1)) {
        if (row[0] == 'Ожидаемый остаток наличных') {
          expect(row[1], r.expectedCash);
          break;
        }
        if (row[1] is num) sum += row[1] as num;
      }
      expect(sum, r.expectedCash);
    });

    test('Excel: неполнота — в заголовке файла', () {
      const meta = CashReportMeta(
        title: 'Отчёт',
        periodLine: 'день',
        fileName: 'x',
        warnings: <String>['платежи — не загрузились'],
      );
      expect(cashReportXlsxTitle(meta), contains('ДАННЫЕ НЕПОЛНЫЕ'));
    });
  });

  group('операции смены', () {
    test('по ссылке и по времени; чужая и до открытия — не в смене', () {
      final s = _shift();
      final docs = ShiftDocs(
        payments: <Payment>[
          _pay('in1', 100),
          // Через полночь: следующий день, ссылка на смену.
          _pay('in2', 200, day: '2026-12-04', at: DateTime(2026, 12, 4, 0, 30)),
          // Старая запись без ссылки, во время смены — по времени.
          _pay('in3', 300, shiftId: null),
          // До открытия смены — не её.
          _pay('out1', 400, shiftId: null, at: DateTime(2026, 12, 3, 8, 0)),
          // Другая смена.
          _pay('other', 500, shiftId: 's0'),
        ],
        expenses: <CashExpense>[
          CashExpense(
            id: 'e1',
            amount: 50,
            category: 'Вода',
            method: kPayCash,
            day: '2026-12-03',
            shiftId: 's1',
            createdAt: _open.add(const Duration(hours: 3)),
            voided: true,
            voidReason: 'проведено дважды',
          ),
        ],
      );
      final ops = shiftOperations(
        shift: s,
        docs: docs,
        now: DateTime(2026, 12, 4, 9),
      );
      final ids = ops.map((o) => o.docId).toSet();
      expect(ids, containsAll(<String>['in1', 'in2', 'in3', 'e1']));
      expect(ids, isNot(contains('out1')));
      expect(ids, isNot(contains('other')));
      expect(ops.firstWhere((o) => o.docId == 'in3').shiftInferred, isTrue);
      final voided = ops.firstWhere((o) => o.docId == 'e1');
      expect(voided.voided, isTrue);
      expect(voided.type, LedgerOpType.expense);
      // Свежие сверху.
      expect(ops.first.docId, 'in2');
    });

    test('экран кассы: операции вне открытой смены не теряются', () {
      final s = _shift();
      final now = DateTime(2026, 12, 3, 15);
      final docs = ShiftDocs(
        payments: <Payment>[
          _pay('in1', 100),
          _pay('before', 400, shiftId: null, at: DateTime(2026, 12, 3, 8, 0)),
        ],
      );
      final o = cashScreenOperations(shift: s, docs: docs, now: now);
      expect(o.current.map((x) => x.docId), <String>['in1']);
      expect(o.outside.map((x) => x.docId), <String>['before']);
      final none = cashScreenOperations(shift: null, docs: docs, now: now);
      expect(none.current.length, 2);
      expect(none.outside, isEmpty);
    });
  });

  group('шапка кассы', () {
    test('смена открыта: время, кассир, остаток на начало', () {
      final a = CashAvailability(status: CashStatus.open, shift: _shift());
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3, 12),
        reach: const CashOverrideReach(),
        cashierName: 'Иванова',
      );
      expect(t.title, 'Смена открыта с 09:12');
      expect(t.subtitle, contains('кассир Иванова'));
      expect(t.subtitle, contains('на начало ${cashMoney(500)}'));
      expect(t.warning, isNull);
    });

    test('смена открыта больше суток — предупреждение', () {
      final a = CashAvailability(status: CashStatus.open, shift: _shift());
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 4, 12),
        reach: const CashOverrideReach(),
      );
      expect(t.title, 'Смена открыта с вчера 09:12');
      expect(t.warning, isNotNull);
    });

    test('касса закрыта: что нельзя и что работает', () {
      const a = CashAvailability(status: CashStatus.closed);
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3),
        reach: const CashOverrideReach(),
      );
      expect(t.title, 'Касса закрыта');
      expect(t.lines, contains(kCashClosedBlocked));
      expect(t.lines, contains(kCashClosedWorks));
      expect(kCashClosedBlocked, contains('оплата'));
      expect(kCashClosedBlocked, contains('платный приём'));
      expect(kCashClosedBlocked, contains('возврат'));
      expect(kCashClosedBlocked, contains('выдача в долг'));
      expect(kCashClosedWorks, contains('ЭМК'));
    });

    test('закрыта, но есть право исключения — сказано про причину', () {
      const a = CashAvailability(
        status: CashStatus.closedWithOverride,
        canOverride: true,
      );
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3),
        reach: const CashOverrideReach(money: true, refunds: true),
      );
      expect(t.lines.last, contains('$kOverrideReasonMinLength символов'));
    });

    test('неизвестно — не «закрыто»', () {
      const a = CashAvailability(
        status: CashStatus.unknown,
        unknownReason: CashUnknownReason.offline,
      );
      final t = cashHeaderText(
        a,
        now: DateTime(2026, 12, 3),
        reach: const CashOverrideReach(),
      );
      expect(t.title, isNot('Касса закрыта'));
      expect(t.lines.single, contains('Нет связи'));
    });
  });

  group('полнота истории', () {
    test('подписи разделов → разделы расчёта; неизвестная не теряется', () {
      final c = historyCompleteness(
        truncated: <String>{'платежи', 'документы возврата', 'что-то ещё'},
        unreadable: <String, int>{'внесения и корректировки': 2},
      );
      expect(c.truncated, containsAll(<String>[kSecPayments, kSecRefunds]));
      expect(c.truncated, contains('что-то ещё'));
      expect(c.unreadableIn(kSecAdjustments), 2);
      expect(c.isComplete, isFalse);
      expect(
        historyCompleteness(truncated: const <String>{}).isComplete,
        isTrue,
      );
    });

    test('сбой и усечение называются разными словами', () {
      final p = completenessProblems(
        const LedgerCompleteness(
          failed: <String>{kSecRefunds},
          truncated: <String>{kSecPayments},
          unreadable: <String, int>{kSecExpenses: 2},
        ),
      );
      expect(p, hasLength(3));
      expect(p.where((x) => x.endsWith('не загрузилось')), hasLength(1));
      expect(p.where((x) => x.endsWith('прочитано не всё')), hasLength(1));
      expect(
        p.where((x) => x.contains('нечитаемых документов 2')),
        hasLength(1),
      );
      expect(completenessProblems(const LedgerCompleteness()), isEmpty);
    });
  });

  group('поправки и расхождение снимка — словами', () {
    test('поправки после закрытия', () {
      expect(postCloseLabel((inAmount: 0, outAmount: 0, count: 0)), isNull);
      expect(
        postCloseLabel((inAmount: 300, outAmount: 100, count: 2)),
        'Скорректировано после закрытия: +200 сом (2 поправки)',
      );
    });

    test('расхождение снимка с пересчётом', () {
      expect(driftLabel(null), isNull);
      expect(driftLabel(0.001), isNull);
      expect(driftLabel(-150), contains('−150 сом'));
    });
  });
}
