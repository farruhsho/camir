import 'dart:io';

import 'package:cadmir/features/finance/domain/cash_adjustment.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/refund_lines.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож совпадения ключей: что пишет клиент — и что пропускают правила.
///
/// ЗАЧЕМ. Правила закрыли набор ключей каждого денежного документа
/// (`hasOnly`) — docs/finance/PLAN.md §2. Лишний ключ на клиенте — это отказ
/// кассиру с непрозрачным «недостаточно прав» прямо перед пациентом, и
/// ловится он только на эмуляторе, которого в `flutter test` нет. Обратное
/// расхождение (правила разрешили новый ключ, а клиент его не пишет) тоже
/// стоит знать: так однажды остался бы ненаписанным `register_id`.
///
/// Поэтому тест читает `firestore.rules` КАК ТЕКСТ, вынимает списки
/// `hasOnly([...])` (и списки функций `paymentKeys()`, `expenseKeys()`…) и
/// сверяет их с ключами, которые строят чистые функции
/// `lib/features/payments/data/cash_docs.dart` — те самые, что пишут
/// репозитории. Каждое допустимое расхождение названо ниже с причиной.
void main() {
  final rules = File('firestore.rules').readAsStringSync();

  Set<String> listAfter(String anchor, {String opener = 'hasOnly(['}) {
    final a = rules.indexOf(anchor);
    expect(a, greaterThan(-1), reason: 'В firestore.rules нет «$anchor»');
    final o = rules.indexOf(opener, a);
    expect(o, greaterThan(-1), reason: 'После «$anchor» нет «$opener»');
    final start = o + opener.length;
    final end = rules.indexOf(']', start);
    final keys = RegExp(
      r"'([a-z_]+)'",
    ).allMatches(rules.substring(start, end)).map((m) => m.group(1)!).toSet();
    // Пустой разбор — сломался сам сторож, а не код: молча «пройти» нельзя.
    expect(keys, isNotEmpty, reason: 'Список после «$anchor» не разобран');
    return keys;
  }

  const st = '<serverTime>';
  const uid = 'u1';
  const clinic = 'c1';
  const shiftLock = CashLock.shift(registerId: 'c1__main', shiftId: 's1');
  const overrideLock = CashLock.override(
    registerId: 'c1__main',
    reason: 'Касса сломана, директор разрешил',
  );
  const items = <PaymentItem>[
    PaymentItem(service: 'Приём', price: 1000, discount: 100),
  ];

  Map<String, dynamic> payment(CashLock lock) => buildPaymentDoc(
    clinicId: clinic,
    patientId: 'p1',
    patientName: 'Иванов',
    mrn: '00001',
    visitId: 'v1',
    invoiceId: 'i1',
    items: items,
    method: kPayMixed,
    splits: const {kPayCash: 500, kPayCard: 400},
    note: 'примечание',
    fiscalNumber: '123',
    discountReason: 'льгота',
    day: '2026-12-03',
    lock: lock,
    createdBy: uid,
    serverTime: st,
  );

  test('платёж: ключи клиента = paymentKeys() правил', () {
    final client = <String>{
      ...payment(shiftLock).keys,
      ...payment(overrideLock).keys,
    };
    expect(client, listAfter('function paymentKeys()', opener: '['));
  });

  test('платёж на создании НЕ несёт полей возврата', () {
    // Правила не пускают refunded_amount / last_refund_id / refund_day на
    // создании: возврат бывает только документом возврата.
    final keys = payment(shiftLock).keys.toSet();
    expect(
      keys.intersection({'refunded_amount', 'last_refund_id', 'refund_day'}),
      isEmpty,
    );
  });

  final paid = Payment(
    id: 'pay1',
    patientName: 'Иванов',
    items: const [PaymentItem(service: 'Приём', price: 1000)],
    total: 1000,
    method: kPayCash,
    status: kPayPaid,
    day: '2026-12-03',
  );

  // Платёж по счёту и сам счёт (оплаченный) — для возврата, который
  // переоткрывает счёт тем же пакетом.
  final paidByInvoice = Payment(
    id: 'pay2',
    patientName: 'Иванов',
    items: const [PaymentItem(service: 'Оплата по счёту', price: 1000)],
    total: 1000,
    method: kPayCash,
    status: kPayPaid,
    day: '2026-12-03',
    invoiceId: 'i1',
  );
  Invoice invoice({String status = kInvoiceOpen, num paidAmount = 0}) =>
      Invoice(
        id: 'i1',
        patientName: 'Иванов',
        items: const [PaymentItem(service: 'Курс', price: 1000)],
        total: 1000,
        status: status,
        day: '2026-12-03',
        paidAmount: paidAmount,
      );

  RefundWrite refund(CashLock lock, num amount, {bool byInvoice = false}) =>
      buildRefundWrite(
        payment: byInvoice ? paidByInvoice : paid,
        amounts: MethodAmounts(cash: amount),
        reason: 'Пациент отказался',
        refundId: 'r1',
        lock: lock,
        clinicId: clinic,
        day: '2026-12-03',
        by: uid,
        serverTime: st,
        fiscalNumber: '77',
        invoice: byInvoice
            ? invoice(status: kInvoicePaid, paidAmount: 1000)
            : null,
      );

  test('возврат: ключи документа = hasOnly payment_refunds', () {
    // Возврат по строкам (K1, фаза 4б) пишет ещё и items — какие строки.
    final byLines = buildRefundWrite(
      payment: Payment(
        id: 'pay3',
        patientName: 'Иванов',
        items: const [
          PaymentItem(service: 'ОАК', price: 300, serviceId: 'oak'),
          PaymentItem(service: 'Глюкоза', price: 200, serviceId: 'glu'),
        ],
        total: 500,
        method: kPayCash,
        status: kPayPaid,
        day: '2026-12-03',
      ),
      amounts: const MethodAmounts(cash: 200),
      reason: 'Пациент отказался',
      refundId: 'r2',
      lock: shiftLock,
      clinicId: clinic,
      day: '2026-12-03',
      by: uid,
      serverTime: st,
      lines: const <RefundLine>[
        RefundLine(
          lineIndex: 1,
          serviceId: 'glu',
          name: 'Глюкоза',
          qty: 1,
          amount: 200,
        ),
      ],
      previousLines: const <List<RefundLine>?>[],
    );
    final client = <String>{
      ...refund(shiftLock, 300).refundDoc.keys,
      ...refund(overrideLock, 300, byInvoice: true).refundDoc.keys,
      ...byLines.refundDoc.keys,
    };
    expect(client, listAfter('match /payment_refunds/{id}'));
    // Возврат суммой (вся «Цадмир») — без items, как раньше.
    expect(refund(shiftLock, 300).refundDoc.containsKey('items'), isFalse);
  });

  test('отмена назначения возвратом строки: ключи = ветка правил orders', () {
    // Кассир отменяет назначение возвращённой строки по ветке правил для
    // payments.refund (K1): лишний ключ (например clinic_id) — отказ.
    final keys = buildRefundOrderCancel(
      refundId: 'r1',
      line: 0,
      reason: 'Возврат оплаты: отказ',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    expect(
      keys,
      listAfter(
        "touched().hasOnly(['status', 'cancel_reason', 'cancel_refund_id'",
        opener: '([',
      ),
    );
  });

  test('возврат: правка платежа = hasOnly refundUpdate', () {
    final full = refund(shiftLock, 1000).paymentUpdate.keys.toSet();
    final partial = refund(shiftLock, 300).paymentUpdate.keys.toSet();
    final allowed = listAfter('function refundUpdate(pid)');
    expect(full, allowed);
    expect(allowed.containsAll(partial), isTrue);
    // Накопленные по способам пишутся при ЛЮБОМ возврате: правило требует
    // их после пакета (умолчание −1 не сходится ни с одной частью).
    expect(
      partial,
      containsAll(<String>[
        'refunded_cash',
        'refunded_card',
        'refunded_transfer',
      ]),
    );
  });

  test('возврат по счёту: правка счёта = hasOnly invoiceRefunding()', () {
    final reopen = refund(
      shiftLock,
      300,
      byInvoice: true,
    ).invoiceUpdate!.keys.toSet();
    final allowed = listAfter('function invoiceRefunding()');
    expect(reopen, allowed);
    final stillOpen = buildInvoiceRefundUpdate(
      invoice: invoice(paidAmount: 500),
      refundId: 'r1',
      amount: 100,
    ).fields.keys.toSet();
    expect(allowed.containsAll(stillOpen), isTrue);
    expect(stillOpen, {'paid_amount', 'last_refund_id'});
  });

  test('внесение и корректировки: ключи = hasOnly cash_adjustments', () {
    final open = buildAdjustmentDoc(
      clinicId: clinic,
      type: kAdjCorrectionIn,
      amount: 100,
      method: kPayCash,
      reason: 'Нашли ошибку пересчёта',
      day: '2026-12-03',
      lock: shiftLock,
      createdBy: uid,
      serverTime: st,
    );
    final closed = buildAdjustmentDoc(
      clinicId: clinic,
      type: kAdjCorrectionOut,
      amount: 100,
      method: kPayCash,
      reason: 'Поправка закрытой смены',
      day: '2026-12-03',
      targetShiftId: 's0',
      createdBy: uid,
      serverTime: st,
    );
    expect(<String>{
      ...open.keys,
      ...closed.keys,
    }, listAfter('match /cash_adjustments/{id}'));
  });

  test('расход: ключи = expenseKeys() правил', () {
    Map<String, dynamic> e(CashLock lock) => buildExpenseDoc(
      clinicId: clinic,
      amount: 100,
      category: 'Зарплата (процент)',
      description: 'описание',
      method: kPayCash,
      day: '2026-12-03',
      lock: lock,
      payrollRunId: 'run1',
      createdBy: uid,
      serverTime: st,
    );
    expect(<String>{
      ...e(shiftLock).keys,
      ...e(overrideLock).keys,
    }, listAfter('function expenseKeys()', opener: '['));
  });

  test('изъятие: ключи = withdrawalKeys() правил', () {
    Map<String, dynamic> w(CashLock lock) => buildWithdrawalDoc(
      clinicId: clinic,
      amount: 100,
      reason: 'Инкассация',
      day: '2026-12-03',
      lock: lock,
      createdBy: uid,
      serverTime: st,
    );
    expect(<String>{
      ...w(shiftLock).keys,
      ...w(overrideLock).keys,
    }, listAfter('function withdrawalKeys()', opener: '['));
  });

  test('сторно: ровно voidKeys() правил', () {
    final keys = buildVoidUpdate(
      reason: 'Расход введён дважды',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    expect(keys, listAfter('function voidKeys()', opener: '['));
  });

  test('открытие смены: ключи = hasOnly cash_shifts create', () {
    final keys = buildShiftOpenDoc(
      clinicId: clinic,
      registerId: 'c1__main',
      day: '2026-12-03',
      opening: 500,
      reason: 'Утром внесли размен',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    expect(keys, listAfter('match /cash_shifts/{id}'));
  });

  test('закрытие смены: ключи ⊆ shiftClosing(), без фискального разрыва', () {
    final shift = CashShift(
      id: 's1',
      day: '2026-12-03',
      openingAmount: 0,
      status: kShiftOpen,
      openedAt: DateTime(2026, 12, 3, 9),
    );
    final report = ShiftReport.compute(shift: shift, counted: 50);
    final keys = buildShiftCloseUpdate(
      report: report,
      differenceReason: 'Излишек: не провели чек',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    final allowed = listAfter('function shiftClosing()');
    expect(
      allowed.containsAll(keys),
      isTrue,
      reason: '${keys.difference(allowed)}',
    );
    // Закрытие больше не зависит от ККМ: поля старого разрыва клиент не
    // пишет, пропуски лежат в report.fiscal.
    expect(allowed.difference(keys), {'fiscal_gap_count', 'fiscal_gap_reason'});
  });

  test('касса: создание, замок и освобождение = списки правил', () {
    final create = buildRegisterCreateDoc(
      clinicId: clinic,
      openShiftId: 's1',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    final allowedCreate = listAfter('match /cash_registers/{rid}');
    expect(allowedCreate.containsAll(create), isTrue);
    // last_counted и last_closed_shift_id при создании пишет только
    // миграция: правило клиенту их не даёт.
    expect(allowedCreate.difference(create), {
      'last_counted',
      'last_closed_shift_id',
    });
    expect(
      buildRegisterOpenUpdate(
        shiftId: 's1',
        by: uid,
        serverTime: st,
      ).keys.toSet(),
      listAfter('function registerOpens(rid)'),
    );
    expect(
      buildRegisterReleaseUpdate(
        shiftId: 's1',
        counted: 10,
        by: uid,
        serverTime: st,
      ).keys.toSet(),
      listAfter('function registerReleases()'),
    );
    // Детерминированный id кассы — тот, что сверяют правила.
    expect(cashRegisterId(clinic), 'c1__main');
    expect(rules.contains("+ '__main'"), isTrue);
  });

  test('выплата: отметка начисления = hasOnly payroll_runs update', () {
    final keys = buildRunPaidUpdate(
      by: uid,
      byName: 'Директор',
      serverTime: st,
    ).keys.toSet();
    expect(keys, listAfter('match /payroll_runs/{id}'));
  });

  test('оплата приёма не трогает закреплённые ключи приёма', () {
    final pinned = listAfter(
      'function visitStatusOk(vid)',
      opener: 'keys.hasAny([',
    );
    expect(kVisitPinnedKeys.toSet(), pinned);
    final update = buildVisitPaidUpdate(
      paymentId: 'pay1',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    expect(update.intersection(pinned), isEmpty);
    expect(update, containsAll(<String>['status', 'payment_id']));
  });

  // K2 (частичная оплата посещения): приём «оплачен» со ссылкой на счёт
  // остатка. Ссылка ставится только переходом в «оплачен» — во всех прочих
  // переходах правила её закрепляют тем же списком, что payment_id. Клиент,
  // переставший писать invoice_id, получил бы отказ на платеже меньше цены
  // (paysBack), а правила, забывшие закрепить ключ, — переписываемую ссылку.
  test(
    'частичная оплата: invoice_id приёма — только переходом в «оплачен»',
    () {
      final pinned = listAfter(
        'function visitStatusOk(vid)',
        opener: 'keys.hasAny([',
      );
      final update = buildVisitPaidUpdate(
        paymentId: 'pay1',
        by: uid,
        serverTime: st,
        invoiceId: visitDebtInvoiceId('pay1'),
      );
      expect(update['invoice_id'], 'pay1__debt');
      expect(update.keys.toSet().intersection(pinned), isEmpty);
      // Прочие переходы: invoice_id закреплён рядом с payment_id.
      final others = listAfter(
        'function visitStatusOk(vid)',
        opener: ": (!keys.hasAny([",
      );
      expect(others, containsAll(<String>['payment_id', 'invoice_id']));
      // Полная оплата — без ключа (ровно прежняя правка «Цадмир»).
      expect(
        buildVisitPaidUpdate(
          paymentId: 'pay1',
          by: uid,
          serverTime: st,
        ).containsKey('invoice_id'),
        isFalse,
      );
    },
  );

  test('счёт: ключи создания = invoiceKeys() правил', () {
    Map<String, dynamic> inv(CashLock lock) => buildInvoiceDoc(
      clinicId: clinic,
      patientId: 'p1',
      patientName: 'Иванов',
      mrn: '00001',
      visitId: 'v1',
      items: items,
      discountReason: 'льгота',
      note: 'примечание',
      day: '2026-12-03',
      lock: lock,
      createdBy: uid,
      serverTime: st,
    );
    expect(<String>{
      ...inv(shiftLock).keys,
      ...inv(overrideLock).keys,
    }, listAfter('function invoiceKeys()', opener: '['));
  });

  test('оплата по счёту: правка счёта = hasOnly invoicePaying()', () {
    final allowed = listAfter('function invoicePaying()');
    final settle = buildInvoicePaymentUpdate(
      invoice: invoice(paidAmount: 400),
      paymentId: 'pay1',
      amount: 600,
      by: uid,
      serverTime: st,
    );
    expect(settle.settles, isTrue);
    expect(settle.fields.keys.toSet(), allowed);
    final part = buildInvoicePaymentUpdate(
      invoice: invoice(),
      paymentId: 'pay1',
      amount: 100,
      by: uid,
      serverTime: st,
    );
    expect(part.fields.keys.toSet(), {'paid_amount', 'last_payment_id'});
    // Платёж ссылается на счёт, а счёт — на платёж: это поле читает
    // правило платежа (payLinksOk) через getAfter.
    expect(rules.contains(".get('last_payment_id', '') == pid"), isTrue);
  });

  test('аннулирование счёта: ключи = hasOnly правила аннулирования', () {
    final keys = buildInvoiceCancelUpdate(
      reason: 'ошибка оформления',
      by: uid,
      serverTime: st,
    ).keys.toSet();
    // Якорь — с третьим ключом: с фазы 4б «hasOnly(['status',
    // 'cancel_reason'» начинается и ветка отмены назначения возвратом
    // (orders), и короткий якорь находил её вместо счёта.
    expect(
      keys,
      listAfter(
        "hasOnly(['status', 'cancel_reason', 'cancelled_by'",
        opener: '([',
      ),
    );
  });
}
