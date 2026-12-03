import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// Построение денежных документов кассы (lib/features/payments/data/
/// cash_docs.dart) — то, что репозитории пишут в Firestore одним пакетом.
///
/// Firestore в тестах нет, поэтому всё, что решает «какой документ уйдёт»,
/// вынесено в чистые функции и проверяется здесь: обязательные сценарии
/// задания (идемпотентность, частичная оплата, возврат полный/частичный/
/// сверх суммы, сторно, закрытие смены без ККМ, выплата).
void main() {
  const st = '<serverTime>';
  const uid = 'u1';
  const clinic = 'c1';
  const shiftLock = CashLock.shift(registerId: 'c1__main', shiftId: 's1');

  Map<String, dynamic> pay({
    String method = kPayCash,
    Map<String, num>? splits,
    List<PaymentItem> items = const [
      PaymentItem(service: 'Приём', price: 1000),
    ],
    CashLock lock = shiftLock,
    String? visitId,
    String? invoiceId,
  }) => buildPaymentDoc(
    clinicId: clinic,
    patientName: 'Иванов',
    visitId: visitId,
    invoiceId: invoiceId,
    items: items,
    method: method,
    splits: splits,
    day: '2026-12-03',
    lock: lock,
    createdBy: uid,
    serverTime: st,
  );

  group('Касса для записи (cashLockFor)', () {
    test('открытая смена — register_id и shift_id', () {
      final l = cashLockFor(clinicId: clinic, openShiftId: 's1');
      expect(l.toFields(), {'register_id': 'c1__main', 'shift_id': 's1'});
      expect(l.isOverride, isFalse);
    });

    test('при открытой смене причина исключения НЕ используется', () {
      // Запись без shift_id во время смены всё равно отнеслась бы к ней по
      // времени, но числилась бы «исключением».
      final l = cashLockFor(
        clinicId: clinic,
        openShiftId: 's1',
        overrideReason: 'Достаточно длинная причина',
      );
      expect(l.isOverride, isFalse);
      expect(l.toFields().containsKey('override_reason'), isFalse);
    });

    test('закрытая касса без причины — отказ словами «смена не открыта»', () {
      expect(
        () => cashLockFor(clinicId: clinic, openShiftId: null),
        throwsA(
          isA<PaymentException>().having(
            (e) => e.message,
            'message',
            kNoShiftMessage,
          ),
        ),
      );
    });

    test('исключение: причина короче 10 символов — отказ', () {
      expect(
        () => cashLockFor(
          clinicId: clinic,
          openShiftId: null,
          overrideReason: 'сломано',
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('исключение: без shift_id, с причиной и кассой', () {
      final l = cashLockFor(
        clinicId: clinic,
        openShiftId: null,
        overrideReason: '  ККМ сломана, касса закрыта  ',
      );
      expect(l.isOverride, isTrue);
      expect(l.toFields(), {
        'register_id': 'c1__main',
        'override_reason': 'ККМ сломана, касса закрыта',
      });
    });
  });

  group('Платёж', () {
    test('наличный: разбивка по способам точно равна итогу', () {
      final d = pay();
      expect(d['method'], kPayCash);
      expect(d['cash_amount'], 1000);
      expect(d['card_amount'], 0);
      expect(d['transfer_amount'], 0);
      expect(d.containsKey('splits'), isFalse);
      expect(d['status'], kPayPaid);
      expect(d['created_at'], st);
      expect(d['shift_id'], 's1');
      expect(d['register_id'], 'c1__main');
    });

    test('смешанный: нулевые части отброшены, разбивка = splits', () {
      final d = pay(
        method: kPayMixed,
        splits: const {kPayCash: 600, kPayCard: 400, kPayTransfer: 0},
      );
      expect(d['method'], kPayMixed);
      expect(d['splits'], {kPayCash: 600, kPayCard: 400});
      expect(d['cash_amount'], 600);
      expect(d['card_amount'], 400);
      expect(d['transfer_amount'], 0);
    });

    test('разбивка из одного способа — обычный одиночный платёж', () {
      final d = pay(method: kPayMixed, splits: const {kPayCard: 1000});
      expect(d['method'], kPayCard);
      expect(d.containsKey('splits'), isFalse);
      expect(d['card_amount'], 1000);
    });

    test('разбивка не сходится с итогом — отказ', () {
      expect(
        () => pay(
          method: kPayMixed,
          splits: const {kPayCash: 300, kPayCard: 300},
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('отрицательная часть разбивки — отказ', () {
      expect(
        () => pay(
          method: kPayMixed,
          splits: const {kPayCash: 1200, kPayCard: -200},
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('скидка: total после скидки, gross_total до неё', () {
      final d = pay(
        items: const [
          PaymentItem(service: 'Приём', price: 1000, discount: 200),
        ],
      );
      expect(d['total'], 800);
      expect(d['gross_total'], 1000);
      expect(d['cash_amount'], 800);
    });

    test('исключение «без смены»: нет shift_id, есть причина', () {
      final d = pay(
        lock: const CashLock.override(
          registerId: 'c1__main',
          reason: 'Касса закрыта, срочная оплата',
        ),
      );
      expect(d.containsKey('shift_id'), isFalse);
      expect(d['override_reason'], 'Касса закрыта, срочная оплата');
    });

    test('оплата приёма: та же попытка — та же ссылка в приёме', () {
      // Платёж и отметка приёма уходят одним пакетом: приём несёт payment_id
      // ИМЕННО этого платежа — по нему правила и отличают повтор той же
      // попытки от второй оплаты.
      final d = pay(visitId: 'v1');
      final u = buildVisitPaidUpdate(
        paymentId: 'pay1',
        by: uid,
        serverTime: st,
      );
      expect(d['visit_id'], 'v1');
      expect(u['status'], 'paid');
      expect(u['payment_id'], 'pay1');
      expect(u['paid_at'], st);
    });
  });

  group('Повторное проведение платежа (идемпотентность)', () {
    test('приём ждёт оплаты — можно', () {
      expect(
        visitPaymentBlock(
          status: 'awaiting_payment',
          paidBy: null,
          paymentId: 'pay1',
        ),
        isNull,
      );
    });

    test('приём оплачен ЭТОЙ ЖЕ попыткой — повтор не ошибка', () {
      // Связь пропала после записи, кассир нажал ещё раз той же попыткой:
      // второй платёж не создаётся, ошибки нет.
      expect(
        visitPaymentBlock(status: 'paid', paidBy: 'pay1', paymentId: 'pay1'),
        isNull,
      );
    });

    test(
      'приём оплачен ДРУГИМ платежом — понятный отказ, не второй платёж',
      () {
        final msg = visitPaymentBlock(
          status: 'paid',
          paidBy: 'pay0',
          paymentId: 'pay1',
        );
        expect(msg, contains('уже оплачен'));
        expect(
          visitPaymentBlock(status: 'done', paidBy: 'pay0', paymentId: 'pay1'),
          contains('уже оплачен'),
        );
      },
    );

    test('отменённый приём оплатить нельзя', () {
      expect(
        visitPaymentBlock(status: 'cancelled', paidBy: null, paymentId: 'pay1'),
        contains('закрыт'),
      );
    });
  });

  group('Частичная оплата долга', () {
    Invoice invoice(num total, {num? paidAmount = 0}) => Invoice(
      id: 'i1',
      patientName: 'Иванов',
      items: [PaymentItem(service: 'Курс', price: total)],
      total: total,
      status: kInvoiceOpen,
      day: '2026-12-01',
      paidAmount: paidAmount,
    );
    Payment paid(String id, num amount, {num? refunded}) => Payment(
      id: id,
      patientName: 'Иванов',
      items: [PaymentItem(service: 'Оплата по счёту', price: amount)],
      total: amount,
      method: kPayCash,
      status: kPayPaid,
      day: '2026-12-02',
      invoiceId: 'i1',
      refundedAmount: refunded,
    );

    test('часть долга — счёт остаётся открытым, paid_amount растёт', () {
      final inv = invoice(5000, paidAmount: 2000);
      final b = balancesOf([inv], [paid('p1', 2000)]).single;
      expect(validateInvoicePayment(balance: b, amount: 1000), isNull);
      final u = buildInvoicePaymentUpdate(
        invoice: inv,
        paymentId: 'p2',
        amount: 1000,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isFalse);
      expect(u.fields, {'paid_amount': 3000, 'last_payment_id': 'p2'});
    });

    test('платёж на остаток закрывает счёт тем же пакетом', () {
      final u = buildInvoicePaymentUpdate(
        invoice: invoice(5000, paidAmount: 2000),
        paymentId: 'p2',
        amount: 3000,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isTrue);
      expect(u.fields['paid_amount'], 5000);
      expect(u.fields['status'], kInvoicePaid);
      expect(u.fields['settle_payment_id'], 'p2');
      expect(u.fields['settled_by'], uid);
      expect(u.fields['settled_at'], st);
    });

    test('больше остатка принять нельзя', () {
      final b = balancesOf([invoice(5000)], [paid('p1', 2000)]).single;
      expect(validateInvoicePayment(balance: b, amount: 3500), isNotNull);
    });

    test('частичный возврат оплаты по счёту возвращает часть долга', () {
      final b = balancesOf(
        [invoice(5000, paidAmount: 3500)],
        [paid('p1', 5000, refunded: 1500)],
      ).single;
      expect(b.due, 1500);
      // Счёт после возврата открыт с paid_amount 3500: оплата остатка
      // закрывает его обычным путём.
      final u = buildInvoicePaymentUpdate(
        invoice: b.invoice,
        paymentId: 'p3',
        amount: 1500,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isTrue);
    });

    test('счёт несёт кассу и смену', () {
      final d = buildInvoiceDoc(
        clinicId: clinic,
        patientName: '',
        items: const [PaymentItem(service: 'Курс', price: 5000)],
        day: '2026-12-03',
        lock: shiftLock,
        createdBy: uid,
        serverTime: st,
      );
      expect(d['register_id'], 'c1__main');
      expect(d['shift_id'], 's1');
      expect(d['status'], kInvoiceOpen);
      expect(d['patient_name'], 'Без карты');
      expect(d['total'], 5000);
      // По новому счёту ничего не принято (решение D-3): правила создают
      // счёт только с нулём.
      expect(d['paid_amount'], 0);
    });
  });

  group('Возврат', () {
    final card = Payment(
      id: 'pay1',
      patientName: 'Иванов',
      items: const [PaymentItem(service: 'Приём', price: 1000)],
      total: 1000,
      method: kPayMixed,
      splits: const {kPayCash: 600, kPayCard: 400},
      status: kPayPaid,
      day: '2026-12-01',
    );

    RefundWrite refund(
      Payment p,
      MethodAmounts a, {
      List<PaymentRefund> previous = const [],
      String reason = 'Пациент отказался',
    }) => buildRefundWrite(
      payment: p,
      amounts: a,
      reason: reason,
      refundId: 'r2',
      lock: shiftLock,
      clinicId: clinic,
      day: '2026-12-03',
      by: uid,
      serverTime: st,
      previous: previous,
    );

    test('полный: статус refunded, день, refunded_amount ровно итог', () {
      final w = refund(card, const MethodAmounts(cash: 600, card: 400));
      expect(w.full, isTrue);
      expect(w.paymentUpdate['refunded_amount'], 1000);
      expect(w.paymentUpdate['status'], kPayRefunded);
      expect(w.paymentUpdate['refund_day'], '2026-12-03');
      expect(w.paymentUpdate['last_refund_id'], 'r2');
      expect(w.refundDoc['amount'], 1000);
      expect(w.refundDoc['shift_id'], 's1');
    });

    test('частичный: статус и день платежа НЕ трогаются', () {
      final w = refund(card, const MethodAmounts(cash: 200));
      expect(w.full, isFalse);
      expect(w.paymentUpdate['refunded_amount'], 200);
      expect(w.paymentUpdate.containsKey('status'), isFalse);
      expect(w.paymentUpdate.containsKey('refund_day'), isFalse);
      expect(w.refundDoc['cash_amount'], 200);
      expect(w.refundDoc['card_amount'], 0);
    });

    test('второй частичный — к прежней сумме прибавляется новая', () {
      final after = Payment(
        id: card.id,
        patientName: card.patientName,
        items: card.items,
        total: card.total,
        method: card.method,
        splits: card.splits,
        status: kPayPaid,
        day: card.day,
        refundedAmount: 200,
      );
      final first = PaymentRefund(
        id: 'r1',
        paymentId: 'pay1',
        amount: 200,
        amounts: const MethodAmounts(cash: 200),
        reason: 'часть',
        refundDay: '2026-12-02',
      );
      final w = refund(
        after,
        const MethodAmounts(cash: 400, card: 400),
        previous: [first],
      );
      expect(w.paymentUpdate['refunded_amount'], 1000);
      expect(w.full, isTrue);
    });

    test('сверх оставшейся суммы — отказ домена, до записи', () {
      expect(
        () => refund(card, const MethodAmounts(cash: 600, card: 500)),
        throwsA(isA<PaymentException>()),
      );
    });

    test('наличными больше, чем платили наличными, — отказ', () {
      // Возврат карточной части наличными вынимал бы из ящика деньги,
      // которых там никогда не было.
      expect(
        () => refund(card, const MethodAmounts(cash: 700)),
        throwsA(isA<PaymentException>()),
      );
    });

    test('без причины — отказ', () {
      expect(
        () => refund(card, const MethodAmounts(cash: 100), reason: ' '),
        throwsA(isA<PaymentException>()),
      );
    });

    test('уже возвращённый целиком — отказ', () {
      final gone = Payment(
        id: 'old',
        patientName: 'Иванов',
        items: const [PaymentItem(service: 'Приём', price: 500)],
        total: 500,
        method: kPayCash,
        status: kPayRefunded,
        day: '2026-11-30',
      );
      expect(
        () => refund(gone, const MethodAmounts(cash: 100)),
        throwsA(isA<PaymentException>()),
      );
    });
  });

  group('Сторно, внесение, корректировка', () {
    test('сторно — все четыре поля гашения, причина от 10 символов', () {
      final u = buildVoidUpdate(
        reason: '  Расход введён дважды  ',
        by: uid,
        serverTime: st,
      );
      expect(u, {
        'voided': true,
        'void_reason': 'Расход введён дважды',
        'voided_by': uid,
        'voided_at': st,
      });
      expect(
        () => buildVoidUpdate(reason: 'ошибка', by: uid, serverTime: st),
        throwsA(isA<PaymentException>()),
      );
    });

    test('внесение — только наличными и только в открытую смену', () {
      final d = buildAdjustmentDoc(
        clinicId: clinic,
        type: kAdjDeposit,
        amount: 1000,
        method: kPayCash,
        reason: 'Размен',
        day: '2026-12-03',
        lock: shiftLock,
        createdBy: uid,
        serverTime: st,
      );
      expect(d['shift_id'], 's1');
      expect(d.containsKey('target_shift_id'), isFalse);
      expect(
        () => buildAdjustmentDoc(
          clinicId: clinic,
          type: kAdjDeposit,
          amount: 1000,
          method: kPayCash,
          reason: 'Размен',
          day: '2026-12-03',
          lock: const CashLock.override(
            registerId: 'c1__main',
            reason: 'Касса закрыта весь день',
          ),
          createdBy: uid,
          serverTime: st,
        ),
        throwsA(isA<PaymentException>()),
      );
      expect(
        () => buildAdjustmentDoc(
          clinicId: clinic,
          type: kAdjDeposit,
          amount: 1000,
          method: kPayCard,
          reason: 'Размен',
          day: '2026-12-03',
          lock: shiftLock,
          createdBy: uid,
          serverTime: st,
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('поправка закрытой смены — target_shift_id и БЕЗ shift_id', () {
      final d = buildAdjustmentDoc(
        clinicId: clinic,
        type: kAdjCorrectionOut,
        amount: 50,
        method: kPayCash,
        reason: 'Нашли неучтённый расход',
        day: '2026-12-03',
        targetShiftId: 's0',
        createdBy: uid,
        serverTime: st,
      );
      expect(d['target_shift_id'], 's0');
      expect(d.containsKey('shift_id'), isFalse);
      expect(d['register_id'], 'c1__main');
    });

    test('корректировка открытой смены без смены — отказ', () {
      expect(
        () => buildAdjustmentDoc(
          clinicId: clinic,
          type: kAdjCorrectionIn,
          amount: 50,
          method: kPayCash,
          reason: 'Нашли неучтённый приход',
          day: '2026-12-03',
          createdBy: uid,
          serverTime: st,
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('изъятие без причины — отказ', () {
      expect(
        () => buildWithdrawalDoc(
          clinicId: clinic,
          amount: 100,
          reason: ' ',
          day: '2026-12-03',
          lock: shiftLock,
          createdBy: uid,
          serverTime: st,
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    test('расход любым способом несёт смену', () {
      final d = buildExpenseDoc(
        clinicId: clinic,
        amount: 300,
        category: ' Хозтовары ',
        method: kPayCard,
        day: '2026-12-03',
        lock: shiftLock,
        createdBy: uid,
        serverTime: st,
      );
      expect(d['shift_id'], 's1');
      expect(d['category'], 'Хозтовары');
      expect(d.containsKey('payroll_run_id'), isFalse);
    });
  });

  group('Смена: открытие и закрытие без ККМ', () {
    test('остаток на начало в пределах тыйына — ровно last_counted', () {
      // Правило сверяет opening_amount == last_counted точным равенством.
      const reg = CashRegister(
        id: 'c1__main',
        clinicId: clinic,
        lastCounted: 1000,
      );
      expect(normalizedOpening(reg, 1000.001), 1000);
      expect(normalizedOpening(reg, 900), 900);
      expect(normalizedOpening(null, 900), 900);
    });

    test('пустая причина открытия не пишется', () {
      final d = buildShiftOpenDoc(
        clinicId: clinic,
        registerId: 'c1__main',
        day: '2026-12-03',
        opening: 1000,
        reason: '  ',
        by: uid,
        serverTime: st,
      );
      expect(d.containsKey('opening_reason'), isFalse);
      expect(d['status'], kShiftOpen);
    });

    final shift = CashShift(
      id: 's1',
      day: '2026-12-03',
      openingAmount: 1000,
      status: kShiftOpen,
      openedAt: DateTime(2026, 12, 3, 9),
    );
    // Наличный платёж без номера чека ККМ — фискальный разрыв.
    final noCheck = Payment(
      id: 'p1',
      patientName: 'Иванов',
      items: const [PaymentItem(service: 'Приём', price: 500)],
      total: 500,
      method: kPayCash,
      status: kPayPaid,
      day: '2026-12-03',
      shiftId: 's1',
    );

    test('смена закрывается при пропущенных чеках ККМ — без объяснения', () {
      final report = ShiftReport.compute(
        shift: shift,
        payments: [noCheck],
        counted: 1500,
      );
      expect(report.fiscalGapCount, 1);
      final u = buildShiftCloseUpdate(report: report, by: uid, serverTime: st);
      expect(u.containsKey('fiscal_gap_reason'), isFalse);
      expect(u.containsKey('fiscal_gap_count'), isFalse);
      expect(u.containsKey('difference_reason'), isFalse);
      expect(u['status'], kShiftClosed);
      expect(u['difference'], 0);
      expect(u['expected_amount'], 1500);
      final snap = u['report'] as Map<String, dynamic>;
      expect(snap['fiscal'], {
        'gap_count': 1,
        'gap_ids': ['p1'],
      });
      // То, что сверяют правила.
      expect(snap['counted'], u['counted_amount']);
      expect(snap['expected_cash'], u['expected_amount']);
      expect(snap['difference'], u['difference']);
      expect(snap['opening'], shift.openingAmount);
    });

    test('расхождение без объяснения — отказ; с объяснением — пишется', () {
      final report = ShiftReport.compute(
        shift: shift,
        payments: [noCheck],
        counted: 1400,
      );
      expect(
        () => buildShiftCloseUpdate(report: report, by: uid, serverTime: st),
        throwsA(isA<PaymentException>()),
      );
      final u = buildShiftCloseUpdate(
        report: report,
        differenceReason: 'Сдачу дали неверно',
        by: uid,
        serverTime: st,
      );
      expect(u['difference'], -100);
      expect(u['difference_reason'], 'Сдачу дали неверно');
      expect((u['report'] as Map)['difference'], -100);
    });

    test('расхождение в пределах тыйына пишется нулём и там, и там', () {
      final report = ShiftReport.compute(
        shift: shift,
        payments: [noCheck],
        counted: 1500.001,
      );
      final u = buildShiftCloseUpdate(report: report, by: uid, serverTime: st);
      expect(u['difference'], 0);
      expect((u['report'] as Map)['difference'], 0);
    });

    test('освобождение замка: явный null и last_counted = пересчёт', () {
      final u = buildRegisterReleaseUpdate(
        shiftId: 's1',
        counted: 1500,
        by: uid,
        serverTime: st,
      );
      expect(u.containsKey('open_shift_id'), isTrue);
      expect(u['open_shift_id'], isNull);
      expect(u['last_counted'], 1500);
      expect(u['last_closed_shift_id'], 's1');
    });
  });

  group('Выплата процента', () {
    test('расход выплаты: статья, ссылка на начисление, смена', () {
      final d = buildExpenseDoc(
        clinicId: clinic,
        amount: 700,
        category: 'Зарплата (процент)',
        method: kPayCash,
        day: '2026-12-03',
        lock: shiftLock,
        payrollRunId: 'c1__doc1__2026-11-01_2026-11-30',
        createdBy: uid,
        serverTime: st,
      );
      expect(d['payroll_run_id'], 'c1__doc1__2026-11-01_2026-11-30');
      expect(d['amount'], 700);
      expect(d['shift_id'], 's1');
    });

    test('отметка начисления: время сервера, кто и ФИО', () {
      expect(buildRunPaidUpdate(by: uid, byName: ' ', serverTime: st), {
        'paid_at': st,
        'paid_by': uid,
      });
      expect(
        buildRunPaidUpdate(by: uid, byName: 'Директор', serverTime: st),
        containsPair('paid_by_name', 'Директор'),
      );
    });
  });

  group('Платный приём и касса', () {
    test('бесплатный приём и клиника без кассы — без полей кассы', () {
      expect(
        visitCashFields(clinicId: clinic, servicePrice: 0, cashModuleOn: true),
        isEmpty,
      );
      expect(
        visitCashFields(
          clinicId: clinic,
          servicePrice: 1000,
          cashModuleOn: false,
        ),
        isEmpty,
      );
    });

    test('платный приём несёт кассу своей клиники', () {
      expect(
        visitCashFields(
          clinicId: clinic,
          servicePrice: 1000,
          cashModuleOn: true,
        ),
        {'register_id': 'c1__main'},
      );
    });

    test('исключение при закрытой кассе — с причиной от 10 символов', () {
      expect(
        visitCashFields(
          clinicId: clinic,
          servicePrice: 1000,
          cashModuleOn: true,
          overrideReason: ' Касса откроется через час ',
        ),
        {
          'register_id': 'c1__main',
          'override_reason': 'Касса откроется через час',
        },
      );
      expect(
        () => visitCashFields(
          clinicId: clinic,
          servicePrice: 1000,
          cashModuleOn: true,
          overrideReason: 'потом',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
