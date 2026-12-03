import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

/// Целостность денег на стороне клиента (проверка волны 3: S4, S5/C1/K1,
/// S12, M4; решение владельца D-3).
///
/// Правила Firestore сверяют `paid_amount` счёта и накопленные возвраты по
/// способам ТОЧНОЙ арифметикой «прежнее + сумма». Ошибись построитель на
/// тыйын или забудь ключ — кассир получит «недостаточно прав» перед
/// пациентом, а заметно это только на эмуляторе. Поэтому всё, что решает,
/// КАКИЕ числа уйдут в пакет, проверяется здесь.
void main() {
  const st = '<serverTime>';
  const uid = 'u1';
  const lock = CashLock.shift(registerId: 'c1__main', shiftId: 's1');

  Invoice invoice({
    num total = 5000,
    String status = kInvoiceOpen,
    num? paidAmount = 0,
    String? overrideReason,
  }) => Invoice(
    id: 'i1',
    patientName: 'Иванов',
    items: [PaymentItem(service: 'Курс', price: total)],
    total: total,
    status: status,
    day: '2026-12-01',
    paidAmount: paidAmount,
    overrideReason: overrideReason,
  );

  group('Счёт: разбор документа', () {
    test('paid_amount есть — читается; нет — null, а не ноль', () {
      final withField = Invoice.fromMap(<String, dynamic>{
        'id': 'i1',
        'total': 5000,
        'paid_amount': 1200,
        'status': kInvoiceOpen,
      });
      expect(withField.paidAmount, 1200);
      expect(withField.isLegacyPaidAmount, isFalse);
      // Счёт старше поля: «ничего не платили» сказать нельзя — платили или
      // нет, документ не знает.
      final legacy = Invoice.fromMap(<String, dynamic>{
        'id': 'i2',
        'total': 5000,
        'status': kInvoiceOpen,
      });
      expect(legacy.paidAmount, isNull);
      expect(legacy.isLegacyPaidAmount, isTrue);
    });

    test('счёт вне смены помечен исключением (override_reason)', () {
      final o = Invoice.fromMap(<String, dynamic>{
        'id': 'i1',
        'total': 100,
        'override_reason': 'Касса закрыта, пациент уезжает',
      });
      expect(o.isOverride, isTrue);
      expect(o.overrideReason, 'Касса закрыта, пациент уезжает');
      final plain = Invoice.fromMap(<String, dynamic>{
        'id': 'i2',
        'total': 100,
        'override_reason': '',
      });
      expect(plain.isOverride, isFalse);
    });
  });

  group('Оплата по счёту (paid_amount, D-3)', () {
    test('копеечный платёж не закрывает счёт — только прибавляется', () {
      final u = buildInvoicePaymentUpdate(
        invoice: invoice(),
        paymentId: 'p1',
        amount: 1,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isFalse);
      expect(u.fields.keys.toSet(), {'paid_amount', 'last_payment_id'});
      expect(u.fields['paid_amount'], 1);
    });

    test('счёт старше поля: правила считают от нуля — клиент тоже', () {
      // По арифметике счёт оплачен на 4000 (старые платежи), но правило
      // видит paid_amount = 0 и закрыть счёт платежом 1000 не даст. Клиент
      // обязан решать так же, иначе отказ перед пациентом.
      final u = buildInvoicePaymentUpdate(
        invoice: invoice(paidAmount: null),
        paymentId: 'p1',
        amount: 1000,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isFalse);
      expect(u.fields['paid_amount'], 1000);
    });

    test('дошли до итога с точностью до полтыйына — закрытие', () {
      final u = buildInvoicePaymentUpdate(
        invoice: invoice(total: 0.3, paidAmount: 0.1),
        paymentId: 'p1',
        amount: 0.2,
        by: uid,
        serverTime: st,
      );
      expect(u.settles, isTrue);
      expect(u.fields['status'], kInvoicePaid);
      expect(u.fields['settle_payment_id'], 'p1');
    });

    test('переплата, закрытый и аннулированный счёт — отказ до записи', () {
      expect(
        () => buildInvoicePaymentUpdate(
          invoice: invoice(paidAmount: 4000),
          paymentId: 'p1',
          amount: 1500,
          by: uid,
          serverTime: st,
        ),
        throwsA(isA<PaymentException>()),
      );
      for (final status in [kInvoicePaid, kInvoiceCancelled]) {
        expect(
          () => buildInvoicePaymentUpdate(
            invoice: invoice(status: status),
            paymentId: 'p1',
            amount: 100,
            by: uid,
            serverTime: st,
          ),
          throwsA(isA<PaymentException>()),
        );
      }
    });
  });

  group('Возврат по счёту (paid_amount, D-3)', () {
    test('«оплаченный» счёт с вернувшимся долгом снова открыт', () {
      final r = buildInvoiceRefundUpdate(
        invoice: invoice(status: kInvoicePaid, paidAmount: 5000),
        refundId: 'r1',
        amount: 2000,
      );
      expect(r.reopens, isTrue);
      expect(r.fields, {
        'paid_amount': 3000,
        'last_refund_id': 'r1',
        'status': kInvoiceOpen,
        'settle_payment_id': null,
      });
    });

    test('открытый счёт после возврата статус не меняет', () {
      final r = buildInvoiceRefundUpdate(
        invoice: invoice(paidAmount: 3000),
        refundId: 'r1',
        amount: 1000,
      );
      expect(r.reopens, isFalse);
      expect(r.fields, {'paid_amount': 2000, 'last_refund_id': 'r1'});
    });

    test('счёт старше поля: от нуля, как в правилах', () {
      final r = buildInvoiceRefundUpdate(
        invoice: invoice(status: kInvoicePaid, paidAmount: null),
        refundId: 'r1',
        amount: 5000,
      );
      expect(r.fields['paid_amount'], -5000);
      expect(r.reopens, isTrue);
    });
  });

  group('Пакет возврата: способы и счёт', () {
    Payment mixed({
      String? invoiceId,
      num? refundedAmount,
      MethodAmounts? refundedParts,
    }) => Payment(
      id: 'pay1',
      patientName: 'Иванов',
      items: const [PaymentItem(service: 'Курс', price: 1000)],
      total: 1000,
      method: kPayMixed,
      splits: const {kPayCash: 400, kPayCard: 600},
      status: kPayPaid,
      day: '2026-12-01',
      invoiceId: invoiceId,
      refundedAmount: refundedAmount,
      refundedParts: refundedParts,
    );

    RefundWrite write(
      Payment p,
      MethodAmounts a, {
      Invoice? inv,
      List<PaymentRefund> previous = const [],
    }) => buildRefundWrite(
      payment: p,
      amounts: a,
      reason: 'Часть курса не оказана',
      refundId: 'r2',
      lock: lock,
      clinicId: 'c1',
      day: '2026-12-03',
      by: uid,
      serverTime: st,
      previous: previous,
      invoice: inv,
    );

    test('первый возврат: накопленные по способам = части документа', () {
      final w = write(mixed(), const MethodAmounts(cash: 300, card: 100));
      expect(w.paymentUpdate['refunded_cash'], 300);
      expect(w.paymentUpdate['refunded_card'], 100);
      expect(w.paymentUpdate['refunded_transfer'], 0);
      expect(w.invoiceId, isNull);
      expect(w.invoiceUpdate, isNull);
      expect(w.refundDoc.containsKey('invoice_id'), isFalse);
    });

    test('следующий возврат прибавляется к накопленному на платеже', () {
      const first = MethodAmounts(cash: 300);
      final w = write(
        mixed(refundedAmount: 300, refundedParts: first),
        const MethodAmounts(cash: 100, card: 200),
        previous: [
          const PaymentRefund(
            id: 'r1',
            paymentId: 'pay1',
            amount: 300,
            amounts: first,
            reason: 'часть',
            refundDay: '2026-12-02',
          ),
        ],
      );
      expect(w.paymentUpdate['refunded_amount'], 600);
      expect(w.paymentUpdate['refunded_cash'], 400);
      expect(w.paymentUpdate['refunded_card'], 200);
    });

    test(
      'платёж по счёту: документ несёт invoice_id, счёт правится тем же пакетом',
      () {
        final w = write(
          mixed(invoiceId: 'i1'),
          const MethodAmounts(cash: 400, card: 600),
          inv: invoice(total: 1000, status: kInvoicePaid, paidAmount: 1000),
        );
        expect(w.refundDoc['invoice_id'], 'i1');
        expect(w.invoiceId, 'i1');
        expect(w.invoiceReopens, isTrue);
        expect(w.invoiceUpdate, {
          'paid_amount': 0,
          'last_refund_id': 'r2',
          'status': kInvoiceOpen,
          'settle_payment_id': null,
        });
      },
    );

    test('платёж по счёту без прочитанного счёта — отказ до записи', () {
      expect(
        () => write(mixed(invoiceId: 'i1'), const MethodAmounts(cash: 100)),
        throwsA(isA<PaymentException>()),
      );
      // Счёт не тот — тоже отказ: иначе вернули бы долг по чужому счёту.
      final other = Invoice(
        id: 'i9',
        patientName: 'Петров',
        items: const [],
        total: 1000,
        status: kInvoicePaid,
        day: '2026-12-01',
        paidAmount: 1000,
      );
      expect(
        () => write(
          mixed(invoiceId: 'i1'),
          const MethodAmounts(cash: 100),
          inv: other,
        ),
        throwsA(isA<PaymentException>()),
      );
    });
  });

  group('Платёж: накопленные возвраты по способам', () {
    test('полей нет — null (правила считают с нуля)', () {
      final p = Payment.fromMap(<String, dynamic>{'id': 'p', 'total': 100});
      expect(p.refundedParts, isNull);
    });

    test('поля есть — читаются; отсутствующее при остальных — 0', () {
      final p = Payment.fromMap(<String, dynamic>{
        'id': 'p',
        'total': 1000,
        'refunded_cash': 300,
        'refunded_card': 100,
      });
      expect(p.refundedParts?.cash, 300);
      expect(p.refundedParts?.card, 100);
      expect(p.refundedParts?.transfer, 0);
    });

    test('не число — ошибка разбора, а не ноль', () {
      expect(
        () => Payment.fromMap(<String, dynamic>{
          'id': 'p',
          'total': 1000,
          'refunded_cash': 'много',
        }),
        throwsFormatException,
      );
    });
  });

  group('Аннулирование счёта', () {
    Payment paid(num amount) => Payment(
      id: 'p1',
      patientName: 'Иванов',
      items: [PaymentItem(service: 'Оплата по счёту', price: amount)],
      total: amount,
      method: kPayCash,
      status: kPayPaid,
      day: '2026-12-02',
      invoiceId: 'i1',
    );

    test('без оплаты — можно', () {
      final b = balancesOf([invoice()], const []).single;
      expect(b.cancellable, isTrue);
      expect(invoiceCancelBlock(b), isNull);
    });

    test('частично оплаченный — нельзя, текст говорит, что делать', () {
      final b = balancesOf([invoice(paidAmount: 1000)], [paid(1000)]).single;
      expect(b.cancellable, isFalse);
      final why = invoiceCancelBlock(b);
      expect(why, contains('1000'));
      expect(why, contains('Примите остаток'));
    });

    test(
      'paid_amount на сервере есть, а платежи не прочитаны — тоже нельзя',
      () {
        final b = balancesOf([invoice(paidAmount: 500)], const []).single;
        expect(b.cancellable, isFalse);
        expect(invoiceCancelBlock(b), contains('500'));
      },
    );

    test('правка: кто, когда и причина без пробелов по краям', () {
      final u = buildInvoiceCancelUpdate(
        reason: '  ошибка оформления  ',
        by: uid,
        serverTime: st,
      );
      expect(u, {
        'status': kInvoiceCancelled,
        'cancel_reason': 'ошибка оформления',
        'cancelled_by': uid,
        'cancelled_at': st,
      });
      expect(
        () => buildInvoiceCancelUpdate(reason: '   ', by: uid, serverTime: st),
        throwsA(isA<PaymentException>()),
      );
    });
  });
}
