import 'package:cadmir/features/finance/domain/doc_parse.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

Payment _pay(
  String id,
  num total, {
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  num? refundedAmount,
  String? refundDay,
  String? invoiceId,
}) => Payment(
  id: id,
  patientName: 'Пациент',
  items: <PaymentItem>[PaymentItem(service: 'Услуга', price: total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: '2026-12-01',
  refundedAmount: refundedAmount,
  refundDay: refundDay ?? (status == kPayRefunded ? '2026-12-02' : null),
  invoiceId: invoiceId,
);

PaymentRefund _doc(String id, String paymentId, MethodAmounts a) =>
    PaymentRefund(
      id: id,
      paymentId: paymentId,
      amount: a.total,
      amounts: a,
      reason: 'Отказ',
      refundDay: '2026-12-02',
    );

void main() {
  group('MethodAmounts — одна разбивка для всех', () {
    test('из способа, из разбивки, неизвестный способ — отдельно', () {
      expect(
        paymentMethodAmounts(method: kPayCard, total: 700),
        const MethodAmounts(card: 700),
      );
      expect(
        paymentMethodAmounts(
          method: kPayMixed,
          splits: <String, num>{kPayCash: 300, kPayTransfer: 200},
          total: 500,
        ),
        const MethodAmounts(cash: 300, transfer: 200),
      );
      // mixed без splits: способ неизвестен — не наличные и не ноль.
      final odd = paymentMethodAmounts(method: kPayMixed, total: 400);
      expect(odd.cash, 0);
      expect(odd.other, 400);
      expect(odd.total, 400);
      expect(odd.toBreakdown(), <String, num>{kPayUnknownMethod: 400});
    });

    test('поля документа для записи', () {
      expect(const MethodAmounts(cash: 1, card: 2).toFields(), <String, num>{
        'cash_amount': 1,
        'card_amount': 2,
        'transfer_amount': 0,
      });
    });

    test('равенство с точностью до тыйына', () {
      expect(
        const MethodAmounts(cash: 0.1 + 0.2),
        const MethodAmounts(cash: 0.3),
      );
      expect(
        const MethodAmounts(cash: 0.1 + 0.2).hashCode,
        const MethodAmounts(cash: 0.3).hashCode,
      );
    });
  });

  group('Payment — новые поля и старые документы', () {
    test('старый платёж: разбивка из method/splits, возвратов нет', () {
      final p = Payment.fromMap(<String, dynamic>{
        'id': 'p1',
        'total': 1000,
        'method': kPayMixed,
        'splits': <String, dynamic>{'cash': 400, 'card': 600},
        'status': kPayPaid,
        'day': '2026-12-01',
      });
      expect(p.storedAmounts, isNull);
      expect(p.amounts, const MethodAmounts(cash: 400, card: 600));
      expect(p.cashAmount, 400);
      expect(p.refundedAmount, isNull);
      expect(p.tracksRefundDocs, isFalse);
      expect(p.refundedTotal, 0);
      expect(p.retainedAmount, 1000);
    });

    test('новый платёж: денормализованные поля и всё, что пишет касса', () {
      final p = Payment.fromMap(<String, dynamic>{
        'id': 'p2',
        'clinic_id': 'c1',
        'register_id': 'c1__main',
        'total': 1000,
        'method': kPayCash,
        'cash_amount': 1000,
        'card_amount': 0,
        'transfer_amount': 0,
        'refunded_amount': 300,
        'status': kPayPaid,
        'day': '2026-12-01',
        'override_reason': 'Касса закрыта, срочный приём',
        'visit_id': 'v1',
        'invoice_id': 'i1',
      });
      expect(p.clinicId, 'c1');
      expect(p.registerId, 'c1__main');
      expect(p.storedAmounts, const MethodAmounts(cash: 1000));
      expect(p.tracksRefundDocs, isTrue);
      expect(p.isPartiallyRefunded, isTrue);
      expect(p.retainedAmount, 700);
      expect(p.isOverride, isTrue);
      expect(p.visitId, 'v1');
      expect(p.isDebtPayment, isTrue);
    });

    test('старый возврат: refund_day читается, возвращено всё', () {
      final p = Payment.fromMap(<String, dynamic>{
        'id': 'p3',
        'total': 500,
        'method': kPayCash,
        'status': kPayRefunded,
        'day': '2026-12-01',
        'refund_day': '2026-12-03',
        'refunded_by': 'u-kassir',
      });
      expect(p.refundDay, '2026-12-03');
      expect(p.refundedBy, 'u-kassir');
      expect(p.isLegacyRefund, isTrue);
      expect(p.isFullyRefunded, isTrue);
      expect(p.retainedAmount, 0);
    });

    test('испорченная сумма возврата — ошибка чтения, а не ноль', () {
      expect(
        () => Payment.fromMap(<String, dynamic>{
          'id': 'p4',
          'total': 500,
          'refunded_amount': '300',
        }),
        throwsFormatException,
      );
    });
  });

  group('Возвраты двух схем — без двойного учёта', () {
    test('старый возврат = один полный возврат по способам чека', () {
      final events = refundEventsOf(
        refundedPayments: <Payment>[
          _pay(
            'p1',
            1000,
            method: kPayMixed,
            splits: <String, num>{kPayCash: 400, kPayCard: 600},
            status: kPayRefunded,
          ),
        ],
      );
      expect(events.length, 1);
      expect(events.single.legacy, isTrue);
      expect(events.single.day, '2026-12-02');
      expect(events.single.amounts, const MethodAmounts(cash: 400, card: 600));
      expect(events.single.sourceCollection, 'payments');
    });

    test('платёж новой схемы в выборке возвратов пропускается', () {
      // Полный возврат по новой схеме: документ + статус refunded на платеже.
      // Выборка по refund_day вернёт и платёж — его нельзя считать вторым
      // возвратом.
      final events = refundEventsOf(
        refunds: <PaymentRefund>[
          _doc('r1', 'p1', const MethodAmounts(cash: 700)),
          _doc('r2', 'p1', const MethodAmounts(cash: 300)),
        ],
        refundedPayments: <Payment>[
          _pay('p1', 1000, status: kPayRefunded, refundedAmount: 1000),
        ],
      );
      expect(events.length, 2);
      expect(events.fold<num>(0, (s, e) => s + e.amount), 1000);
      expect(events.every((e) => !e.legacy), isTrue);
    });

    test('повтор документа в выборках не удваивает возврат', () {
      final r = _doc('r1', 'p1', const MethodAmounts(card: 200));
      expect(refundEventsOf(refunds: <PaymentRefund>[r, r]).length, 1);
    });

    test('неоплаченный «возврат» (статус paid) — не возврат', () {
      expect(
        refundEventsOf(refundedPayments: <Payment>[_pay('p', 100)]),
        isEmpty,
      );
    });
  });

  group('Проверка возврата', () {
    final card = _pay('pc', 1000, method: kPayCard, refundedAmount: 0);

    test('частичный возврат тем же способом — можно', () {
      expect(
        validateRefund(
          payment: card,
          amounts: const MethodAmounts(card: 400),
          reason: 'Отказ от части услуг',
        ),
        isNull,
      );
    });

    test('сверх суммы платежа — нельзя', () {
      final err = validateRefund(
        payment: _pay('p', 1000, method: kPayCard, refundedAmount: 700),
        amounts: const MethodAmounts(card: 400),
        reason: 'Отказ',
        previous: <PaymentRefund>[
          _doc('r0', 'p', const MethodAmounts(card: 700)),
        ],
      );
      expect(err, contains('не больше 300'));
    });

    test('наличными за оплату картой — нельзя по умолчанию', () {
      final err = validateRefund(
        payment: card,
        amounts: const MethodAmounts(cash: 400),
        reason: 'Отказ',
      );
      expect(err, isNotNull);
      expect(
        validateRefund(
          payment: card,
          amounts: const MethodAmounts(cash: 400),
          reason: 'Отказ',
          strictMethods: false,
        ),
        isNull,
      );
    });

    test('без причины, ноль, минус, неизвестный способ — нельзя', () {
      expect(
        validateRefund(
          payment: card,
          amounts: const MethodAmounts(card: 400),
          reason: ' ',
        ),
        isNotNull,
      );
      expect(
        validateRefund(
          payment: card,
          amounts: MethodAmounts.zero,
          reason: 'Отказ',
        ),
        isNotNull,
      );
      expect(
        validateRefund(
          payment: card,
          amounts: const MethodAmounts(card: -1),
          reason: 'Отказ',
        ),
        isNotNull,
      );
      expect(
        validateRefund(
          payment: card,
          amounts: const MethodAmounts(other: 10),
          reason: 'Отказ',
        ),
        isNotNull,
      );
    });

    test('старый полный возврат повторить нельзя', () {
      expect(
        validateRefund(
          payment: _pay('p', 100, status: kPayRefunded),
          amounts: const MethodAmounts(cash: 10),
          reason: 'Отказ',
        ),
        'Платёж уже возвращён полностью.',
      );
    });

    test(
      'документы возврата не загружены — остаток по способам неизвестен',
      () {
        final p = _pay('p', 1000, refundedAmount: 300);
        expect(refundableByMethod(p, const <PaymentRefund>[]), isNull);
        expect(
          refundableByMethod(p, <PaymentRefund>[
            _doc('r', 'p', const MethodAmounts(cash: 300)),
          ]),
          const MethodAmounts(cash: 700),
        );
      },
    );
  });

  group('Документ возврата', () {
    test('чтение и запись без потерь', () {
      final r = PaymentRefund.fromMap(<String, dynamic>{
        'id': 'r1',
        'clinic_id': 'c1',
        'payment_id': 'p1',
        'amount': 500,
        'cash_amount': 200,
        'card_amount': 300,
        'transfer_amount': 0,
        'reason': 'Отказ',
        'shift_id': 's1',
        'register_id': 'c1__main',
        'refund_day': '2026-12-02',
        'created_by': 'u1',
      });
      expect(r.isConsistent, isTrue);
      expect(r.amounts, const MethodAmounts(cash: 200, card: 300));
      final m = r.toMap();
      expect(m['payment_id'], 'p1');
      expect(m['cash_amount'], 200);
      expect(m['refund_day'], '2026-12-02');
      expect(m.containsKey('created_at'), isFalse);
    });

    test('без суммы, платежа или дня — нечитаем', () {
      expect(
        () => PaymentRefund.fromMap(<String, dynamic>{
          'payment_id': 'p',
          'refund_day': '2026-12-02',
        }),
        throwsFormatException,
      );
      expect(
        () => PaymentRefund.fromMap(<String, dynamic>{
          'amount': 1,
          'refund_day': '2026-12-02',
        }),
        throwsFormatException,
      );
      expect(
        () => PaymentRefund.fromMap(<String, dynamic>{
          'amount': 1,
          'payment_id': 'p',
        }),
        throwsFormatException,
      );
    });

    test('без разбивки способ неизвестен — не наличные', () {
      final r = PaymentRefund.fromMap(<String, dynamic>{
        'payment_id': 'p',
        'amount': 100,
        'refund_day': '2026-12-02',
      });
      expect(r.amounts.cash, 0);
      expect(r.amounts.other, 100);
    });
  });

  group('Долг после частичного возврата', () {
    test('вернули часть оплаты по счёту — долг снова на эту часть', () {
      final inv = Invoice(
        id: 'i1',
        patientName: 'Пациент',
        items: const <PaymentItem>[PaymentItem(service: 'Курс', price: 5000)],
        total: 5000,
        status: kInvoicePaid,
        day: '2026-12-01',
      );
      final balances = balancesOf(
        <Invoice>[inv],
        <Payment>[_pay('p1', 5000, invoiceId: 'i1', refundedAmount: 2000)],
      );
      expect(balances.single.paid, 3000);
      expect(balances.single.due, 2000);
      expect(balances.single.reopenedByRefund, isTrue);
    });
  });

  group('Разбор документов', () {
    test('битые документы не роняют раздел, но считаются', () {
      final parsed = parseDocs<CashExpense>(
        <({String id, Map<String, dynamic> data})>[
          (
            id: 'e1',
            data: <String, dynamic>{'amount': 100, 'day': '2026-12-01'},
          ),
          (
            id: 'e2',
            data: <String, dynamic>{'amount': 'сто', 'day': '2026-12-01'},
          ),
        ],
        CashExpense.fromMap,
      );
      expect(parsed.items.single.id, 'e1');
      expect(parsed.unreadable, 1);
      expect(parsed.unreadableIds, <String>['e2']);
      expect(parsed.isClean, isFalse);
    });

    test('сторно расхода читается и выбывает из расчётов', () {
      final e = CashExpense.fromMap(<String, dynamic>{
        'id': 'e',
        'amount': 100,
        'day': '2026-12-01',
        'voided': true,
        'void_reason': 'Введён дважды',
        'voided_by': 'u-buh',
      });
      expect(e.voided, isTrue);
      expect(e.counts, isFalse);
      expect(e.voidReason, 'Введён дважды');
      expect(validateVoidReason('ошибка'), isNotNull);
      expect(validateVoidReason('Расход введён дважды'), isNull);
    });
  });
}
