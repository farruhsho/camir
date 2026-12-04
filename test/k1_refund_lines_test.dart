// K1 фазы 4б «Ибн Сина»: возврат по строкам платежа посещения и отмена
// назначений лаборатории возвращённых строк.
//
// Firestore нет: чистые функции (`refund_lines.dart`, `buildRefundWrite`),
// шаг назначений с подменёнными чтением и записью и окно возврата.

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/payments/application/refund_orders.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/refund_lines.dart';
import 'package:cadmir/features/payments/presentation/cash_dialogs.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _day = '2026-12-04';

/// Платёж посещения: ОАК 300, Глюкоза 2 × 200 со скидкой 40, Коагулограмма
/// 500 — итог 1 160.
const _payment = Payment(
  id: 'pay1',
  patientName: 'Асанова Айгуль',
  visitId: 'v1',
  items: <PaymentItem>[
    PaymentItem(service: 'ОАК', price: 300, serviceId: 'oak'),
    PaymentItem(
      service: 'Глюкоза',
      price: 200,
      qty: 2,
      discount: 40,
      serviceId: 'glu',
    ),
    PaymentItem(service: 'Коагулограмма', price: 500, serviceId: 'coag'),
  ],
  total: 1160,
  method: kPayCash,
  status: kPayPaid,
  day: _day,
  refundedAmount: 0,
);

LabOrder _order(
  String id,
  String service,
  String status, {
  String visit = 'v1',
  String type = 'A',
}) => LabOrder(
  id: id,
  patientId: 'pat1',
  patientName: 'Асанова Айгуль',
  visitId: visit,
  kind: kOrderKindAnalysis,
  analysisTypeId: '$service-$type',
  analysisTypeName: '$service $type',
  serviceId: service,
  status: status,
  day: _day,
);

const _lock = CashLock.shift(registerId: 'c1__main', shiftId: 's1');

extension on Payment {
  /// Тот же платёж с возвратом [amount] (по строкам).
  Payment copyWithRefunded(num amount) => Payment(
    id: id,
    patientName: patientName,
    visitId: visitId,
    items: items,
    total: total,
    method: method,
    status: status,
    day: day,
    refundedAmount: amount,
  );
}

void main() {
  group('строки возврата — чистые функции', () {
    test('без прежних возвратов: всё доступно, сумма — цена после скидки', () {
      final st = lineRefundStates(_payment, const [])!;
      expect(st.map((s) => s.leftQty), <int>[1, 2, 1]);
      // Глюкоза: (400 − 40) / 2 = 180 за единицу; обе — ровно 360.
      expect(st[1].amountFor(1), 180);
      expect(st[1].amountFor(2), 360);
      final lines = planRefundLines(st, <int, int>{1: 1, 2: 1});
      expect(lines.map((l) => l.lineIndex), <int>[1, 2]);
      expect(refundLinesTotal(lines), 680);
      expect(lines.first.toMap(), <String, dynamic>{
        'line_index': 1,
        'service_id': 'glu',
        'name': 'Глюкоза',
        'qty': 1,
        'amount': 180,
      });
    });

    test('прежние возвраты по строкам вычитаются; остаток — ровно остаток', () {
      final st = lineRefundStates(_payment, <List<RefundLine>?>[
        const <RefundLine>[
          RefundLine(
            lineIndex: 1,
            serviceId: 'glu',
            name: 'Глюкоза',
            qty: 1,
            amount: 180,
          ),
        ],
      ])!;
      expect(st[1].leftQty, 1);
      expect(st[1].leftAmount, 180);
      expect(refundLinesProblem(st, <int, int>{1: 2}), contains('не больше 1'));
      expect(refundLinesProblem(st, <int, int>{1: 1}), isNull);
    });

    test('прежний возврат СУММОЙ — строки неизвестны: null, а не «0 '
        'возвращено»', () {
      expect(
        lineRefundStates(_payment, const <List<RefundLine>?>[null]),
        isNull,
      );
      expect(kLineRefundUnknownPrevious, contains('неизвестно'));
    });

    test('один платёж из одной строки — выбора строк нет', () {
      expect(lineRefundApplies(_payment), isTrue);
      expect(
        lineRefundApplies(
          const Payment(
            id: 'p',
            patientName: 'А',
            items: <PaymentItem>[PaymentItem(service: 'Приём', price: 800)],
            total: 800,
            method: kPayCash,
            status: kPayPaid,
            day: _day,
          ),
        ),
        isFalse,
      );
    });
  });

  group('документ возврата со строками', () {
    RefundWrite write(
      MethodAmounts a, {
      List<RefundLine>? lines,
      Payment payment = _payment,
      PreviousRefundLines? previousLines = const <List<RefundLine>?>[],
    }) => buildRefundWrite(
      payment: payment,
      amounts: a,
      reason: 'Пациент отказался',
      refundId: 'r1',
      lock: _lock,
      clinicId: 'ibn',
      day: _day,
      by: 'u1',
      serverTime: '<st>',
      lines: lines,
      previousLines: previousLines,
    );
    const glu = RefundLine(
      lineIndex: 1,
      serviceId: 'glu',
      name: 'Глюкоза',
      qty: 1,
      amount: 180,
    );

    test('строки пишутся в items, сумма = сумма строк', () {
      final w = write(const MethodAmounts(cash: 180), lines: const [glu]);
      expect(w.refundDoc['items'], <Map<String, dynamic>>[glu.toMap()]);
      expect(w.refundDoc['amount'], 180);
    });

    test('сумма по способам ≠ сумме строк — отказ ДО записи', () {
      expect(
        () => write(const MethodAmounts(cash: 200), lines: const [glu]),
        throwsA(
          isA<PaymentException>().having(
            (e) => e.message,
            'message',
            contains('сумме выбранных строк'),
          ),
        ),
      );
    });

    test('строка не из платежа — отказ', () {
      expect(
        () => write(
          const MethodAmounts(cash: 180),
          lines: const [
            RefundLine(
              lineIndex: 7,
              serviceId: 'x',
              name: 'X',
              qty: 1,
              amount: 180,
            ),
          ],
        ),
        throwsA(isA<PaymentException>()),
      );
    });

    // Ревью фазы 4б: окно читает прежние строки ОДИН раз, при открытии. Ту
    // же строку за это время вернули на другом рабочем месте — запись
    // перечитывала платёж и сумму возвратов, но строки сверяла только с
    // самим платежом (qty ≤ qty строки), и «ОАК» возвращался второй раз:
    // деньги за строку уходили дважды, а назначения других строк
    // оставались. Сверка — по СВЕЖИМ строкам прежних возвратов.
    group('строки уже вернули на другом месте — отказ до записи', () {
      const oak = RefundLine(
        lineIndex: 0,
        serviceId: 'oak',
        name: 'ОАК',
        qty: 1,
        amount: 300,
      );
      const oakRefunded = Payment(
        id: 'pay1',
        patientName: 'Асанова Айгуль',
        visitId: 'v1',
        items: <PaymentItem>[
          PaymentItem(service: 'ОАК', price: 300, serviceId: 'oak'),
          PaymentItem(
            service: 'Глюкоза',
            price: 200,
            qty: 2,
            discount: 40,
            serviceId: 'glu',
          ),
          PaymentItem(service: 'Коагулограмма', price: 500, serviceId: 'coag'),
        ],
        total: 1160,
        method: kPayCash,
        status: kPayPaid,
        day: _day,
        refundedAmount: 300,
      );

      test('«ОАК» уже вернули строкой — второй раз не вернуть', () {
        expect(
          () => write(
            const MethodAmounts(cash: 300),
            lines: const [oak],
            payment: oakRefunded,
            previousLines: const <List<RefundLine>?>[
              <RefundLine>[oak],
            ],
          ),
          throwsA(
            isA<PaymentException>().having(
              (e) => e.message,
              'message',
              kLineRefundStale,
            ),
          ),
        );
      });

      test('другую строку после прежнего возврата строки — можно', () {
        final w = write(
          const MethodAmounts(cash: 180),
          lines: const [glu],
          payment: oakRefunded,
          previousLines: const <List<RefundLine>?>[
            <RefundLine>[oak],
          ],
        );
        expect(w.refundDoc['items'], <Map<String, dynamic>>[glu.toMap()]);
        expect(w.paymentUpdate['refunded_amount'], 480);
      });

      test('«Глюкоза» 2 шт.: одну вернули — вторую можно, третью нет', () {
        final one = oakRefunded.copyWithRefunded(180);
        final prev = const <List<RefundLine>?>[
          <RefundLine>[glu],
        ];
        expect(
          write(
            const MethodAmounts(cash: 180),
            lines: const [glu],
            payment: one,
            previousLines: prev,
          ).refundDoc['amount'],
          180,
        );
        expect(
          () => write(
            const MethodAmounts(cash: 360),
            lines: const [
              RefundLine(
                lineIndex: 1,
                serviceId: 'glu',
                name: 'Глюкоза',
                qty: 2,
                amount: 360,
              ),
            ],
            payment: one,
            previousLines: prev,
          ),
          throwsA(isA<PaymentException>()),
        );
      });

      test('прежний возврат СУММОЙ — строками нельзя (неизвестно, что '
          'вернули)', () {
        expect(
          () => write(
            const MethodAmounts(cash: 180),
            lines: const [glu],
            payment: oakRefunded,
            previousLines: const <List<RefundLine>?>[null],
          ),
          throwsA(
            isA<PaymentException>().having(
              (e) => e.message,
              'message',
              kLineRefundUnknownPrevious,
            ),
          ),
        );
      });

      test('строки прежних возвратов не покрывают сумму возвратов платежа '
          '(не дочитались) — отказ, а не «ничего не возвращали»', () {
        expect(
          () => write(
            const MethodAmounts(cash: 300),
            lines: const [oak],
            payment: oakRefunded,
            previousLines: const <List<RefundLine>?>[],
          ),
          throwsA(
            isA<PaymentException>().having(
              (e) => e.message,
              'message',
              kLineRefundHistoryMismatch,
            ),
          ),
        );
      });

      // Перепроверка фазы 4б: платёж прочитан с возвратом 300, а прежние
      // строки — чуть позже, когда на другом месте уже вернули ещё и
      // «Глюкозу» (180). Строк на 480, по платежу — 300: отказ тот же, но
      // текст «не все возвраты прочитаны» назвал бы не ту причину.
      test('между чтением платежа и строк прошёл чужой возврат — отказ, и '
          'текст называет обе причины', () {
        const coag = RefundLine(
          lineIndex: 2,
          serviceId: 'coag',
          name: 'Коагулограмма',
          qty: 1,
          amount: 500,
        );
        expect(
          () => write(
            const MethodAmounts(cash: 500),
            lines: const [coag],
            payment: oakRefunded,
            previousLines: const <List<RefundLine>?>[
              <RefundLine>[oak],
              <RefundLine>[glu],
            ],
          ),
          throwsA(
            isA<PaymentException>().having(
              (e) => e.message,
              'message',
              kLineRefundHistoryMismatch,
            ),
          ),
        );
        expect(kLineRefundHistoryMismatch, contains('изменились'));
        expect(kLineRefundHistoryMismatch, contains('прочитаны не все'));
        expect(
          kLineRefundHistoryMismatch,
          contains('Закройте окно и откройте возврат заново'),
        );
      });

      test('строки прежних возвратов не прочитаны вовсе — отказ', () {
        expect(
          () => write(
            const MethodAmounts(cash: 300),
            lines: const [oak],
            payment: _payment,
            previousLines: null,
          ),
          throwsA(isA<PaymentException>()),
        );
      });

      test('сумма строки не та, что стоит строка, — отказ (окно считало '
          'по старому остатку)', () {
        expect(
          () => write(
            const MethodAmounts(cash: 200),
            lines: const [
              RefundLine(
                lineIndex: 1,
                serviceId: 'glu',
                name: 'Глюкоза',
                qty: 1,
                amount: 200,
              ),
            ],
          ),
          throwsA(isA<PaymentException>()),
        );
      });

      test('одна строка дважды в одном возврате — отказ', () {
        expect(
          () => write(const MethodAmounts(cash: 360), lines: const [glu, glu]),
          throwsA(isA<PaymentException>()),
        );
      });
    });

    test('возврат суммой (вся «Цадмир») — без ключа items', () {
      final w = write(const MethodAmounts(cash: 1160));
      expect(w.refundDoc.containsKey('items'), isFalse);
      expect(w.full, isTrue);
    });
  });

  group('назначения возвращённых строк', () {
    const glu1 = RefundLine(
      lineIndex: 1,
      serviceId: 'glu',
      name: 'Глюкоза',
      qty: 1,
      amount: 180,
    );
    const coag = RefundLine(
      lineIndex: 2,
      serviceId: 'coag',
      name: 'Коагулограмма',
      qty: 1,
      amount: 500,
    );

    test('не взятые — отменить; взятые — только назвать; чужое посещение и '
        'отменённые — не трогать', () {
      final plan = planRefundOrderCancels(
        visitId: 'v1',
        orders: <LabOrder>[
          _order('g1', 'glu', kOrderOrdered),
          _order('g2', 'glu', kOrderOrdered),
          _order('c1', 'coag', kOrderCollected),
          _order('c0', 'coag', kOrderCancelled),
          _order('x1', 'coag', kOrderOrdered, visit: 'v2'),
          _order('o1', 'oak', kOrderOrdered),
        ],
        lines: const [glu1, coag],
        refundReason: ' Пациент отказался ',
      );
      // Глюкоза 1 из 2 — ОДНО назначение; ОАК не возвращали.
      expect(plan.toCancel.map((o) => o.id), <String>['g1']);
      expect(plan.kept.map((o) => o.id), <String>['c1']);
      // Номер строки — в ДОКУМЕНТЕ ВОЗВРАТА (0 — Глюкоза), не в платеже.
      expect(plan.refundLineOf, <String, int>{'g1': 0});
      expect(plan.reason, 'Возврат оплаты: Пациент отказался');
    });

    test('несколько видов анализа у услуги — по одному каждого вида', () {
      final plan = planRefundOrderCancels(
        visitId: 'v1',
        orders: <LabOrder>[
          _order('a', 'coag', kOrderOrdered, type: 'A'),
          _order('b', 'coag', kOrderOrdered, type: 'B'),
        ],
        lines: const [coag],
        refundReason: 'отказ',
      );
      expect(plan.toCancel.map((o) => o.id).toSet(), <String>{'a', 'b'});
    });

    Future<List<LabOrder>> orders(String _) async => <LabOrder>[
      _order('g1', 'glu', kOrderOrdered),
      _order('c1', 'coag', kOrderInProgress),
    ];

    test(
      'отмена — одним пакетом со ссылкой на возврат и номер строки',
      () async {
        final calls = <(String, String, List<({String orderId, int line})>)>[];
        final r = await cancelOrdersAfterRefund(
          payment: _payment,
          refundId: 'r1',
          lines: const [glu1, coag],
          refundReason: 'Пациент отказался',
          ordersOn: true,
          canRead: true,
          listForVisit: orders,
          cancelBatch: (rid, reason, c) async => calls.add((rid, reason, c)),
        );
        expect(calls.single.$1, 'r1');
        expect(calls.single.$2, 'Возврат оплаты: Пациент отказался');
        expect(calls.single.$3, <({String orderId, int line})>[
          (orderId: 'g1', line: 0),
        ]);
        expect(r!.cancelled.map((o) => o.id), <String>['g1']);
        expect(r.text, contains('Отменено назначений лаборатории: 1'));
        // Взятый материал — словами, для лаборатории.
        expect(r.text, contains(kRefundOrderKeptText));
        expect(r.clean, isFalse);
      },
    );

    test('нет связи — «в очереди», отказ — «НЕ удалось отменить»', () async {
      final queued = await cancelOrdersAfterRefund(
        payment: _payment,
        refundId: 'r1',
        lines: const [glu1],
        refundReason: 'отказ',
        ordersOn: true,
        canRead: true,
        listForVisit: orders,
        cancelBatch: (_, _, _) async =>
            throw const WriteNotConfirmed('отмену назначений'),
      );
      expect(queued!.text, contains('НЕ удалось отменить'));
      expect(queued.text, contains('в очереди'));
      final denied = await cancelOrdersAfterRefund(
        payment: _payment,
        refundId: 'r1',
        lines: const [glu1],
        refundReason: 'отказ',
        ordersOn: true,
        canRead: true,
        listForVisit: orders,
        cancelBatch: (_, _, _) async => throw StateError('permission-denied'),
      );
      expect(denied!.failed.map((o) => o.id), <String>['g1']);
      expect(denied.text, contains('Сообщите в лабораторию'));
    });

    // Интеграция фазы 4б: пакет отмены — «всё или ничего». Если между
    // чтением и записью лаборатория взяла материал по одному назначению,
    // правила отклоняют весь пакет. Раньше кассир читал «НЕ удалось
    // отменить: все — Недостаточно прав», и назначение, по которому
    // материал НЕ брали, оставалось «назначено». Сломать: убрать повтор по
    // одному — g1 окажется в failed, тест краснеет.
    test('пакет отклонён (материал взяли в эту секунду) — перечитать и '
        'отменить по одному; взятое — словами', () async {
      var reads = 0;
      final writes = <List<({String orderId, int line})>>[];
      final r = await cancelOrdersAfterRefund(
        payment: _payment,
        refundId: 'r1',
        lines: const [
          RefundLine(
            lineIndex: 1,
            serviceId: 'glu',
            name: 'Глюкоза',
            qty: 2,
            amount: 360,
          ),
        ],
        refundReason: 'отказ',
        ordersOn: true,
        canRead: true,
        listForVisit: (_) async => <LabOrder>[
          _order('g1', 'glu', kOrderOrdered),
          // Первое чтение — «назначено», второе — материал уже взят.
          _order('g2', 'glu', reads++ == 0 ? kOrderOrdered : kOrderCollected),
        ],
        cancelBatch: (_, _, c) async {
          writes.add(c);
          if (c.length > 1) throw StateError('permission-denied');
        },
      );
      expect(writes.first.map((c) => c.orderId), <String>['g1', 'g2']);
      expect(writes.last.map((c) => c.orderId), <String>['g1']);
      expect(r!.cancelled.map((o) => o.id), <String>['g1']);
      expect(r.failed, isEmpty);
      expect(r.plan.kept.map((o) => o.id), <String>['g2']);
      expect(r.text, contains('Отменено назначений лаборатории: 1'));
      expect(r.text, contains(kRefundOrderKeptText));
      expect(r.text, isNot(contains('НЕ удалось')));
    });

    test('без права видеть назначения / не прочитались — словами, без '
        'записи', () async {
      var wrote = false;
      final noRead = await cancelOrdersAfterRefund(
        payment: _payment,
        refundId: 'r1',
        lines: const [glu1],
        refundReason: 'отказ',
        ordersOn: true,
        canRead: false,
        listForVisit: orders,
        cancelBatch: (_, _, _) async => wrote = true,
      );
      expect(noRead!.text, contains('НЕ отменены'));
      final failed = await cancelOrdersAfterRefund(
        payment: _payment,
        refundId: 'r1',
        lines: const [glu1],
        refundReason: 'отказ',
        ordersOn: true,
        canRead: true,
        listForVisit: (_) async => throw StateError('нет связи'),
        cancelBatch: (_, _, _) async => wrote = true,
      );
      expect(failed!.text, contains('не прочитались'));
      expect(wrote, isFalse);
    });

    test(
      'не посещение, без строк, без «Назначений» — сказать нечего',
      () async {
        Future<RefundOrdersOutcome?> run({
          Payment p = _payment,
          List<RefundLine> lines = const [glu1],
          bool on = true,
        }) => cancelOrdersAfterRefund(
          payment: p,
          refundId: 'r1',
          lines: lines,
          refundReason: 'отказ',
          ordersOn: on,
          canRead: true,
          listForVisit: orders,
          cancelBatch: (_, _, _) async {},
        );
        expect(await run(lines: const []), isNull);
        expect(await run(on: false), isNull);
        expect(
          await run(
            p: const Payment(
              id: 'p',
              patientName: 'А',
              items: <PaymentItem>[PaymentItem(service: 'x', price: 1)],
              total: 1,
              method: kPayCash,
              status: kPayPaid,
              day: _day,
            ),
          ),
          isNull,
        );
      },
    );
  });

  group('окно возврата по строкам', () {
    Future<void> show(WidgetTester tester, Widget form) async {
      tester.view.physicalSize = const Size(1200, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () =>
                    showDialog<void>(context: ctx, builder: (_) => form),
                child: const Text('открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть'));
      await tester.pumpAndSettle();
    }

    PaymentRefund done(MethodAmounts a, String reason) => PaymentRefund(
      id: 'r1',
      paymentId: 'pay1',
      amount: a.total,
      amounts: a,
      reason: reason,
      refundDay: _day,
    );

    testWidgets('выбрал строку — сумма встала сама; возврат уходит со '
        'строками', (tester) async {
      final calls = <(MethodAmounts, List<RefundLine>)>[];
      await show(
        tester,
        CashRefundForm(
          payment: _payment,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(_payment, const <PaymentRefund>[]),
          lineStates: lineRefundStates(_payment, const []),
          onRefund: (a, r, o) async => throw StateError('не суммой'),
          onRefundLines: (a, r, o, lines) async {
            calls.add((a, lines));
            return done(a, r);
          },
        ),
      );
      expect(find.text('Что вернуть — по строкам'), findsOneWidget);
      await tester.tap(find.byKey(const Key('refund-line-plus-1')));
      await tester.pump();
      expect(find.text(cashMoney(180)), findsWidgets);
      final cash = tester.widget<TextField>(
        find.byKey(const Key('cash-refund-cash')),
      );
      expect(cash.controller!.text, moneyInputText(180));
      await tester.enterText(
        find.byKey(const Key('cash-refund-reason')),
        'Пациент отказался',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('cash-refund-submit')));
      await tester.pumpAndSettle();
      expect(calls.single.$1, const MethodAmounts(cash: 180));
      expect(calls.single.$2.single.lineIndex, 1);
    });

    testWidgets('сумма по способам не равна строкам — кнопка выключена и '
        'сказано почему', (tester) async {
      await show(
        tester,
        CashRefundForm(
          payment: _payment,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(_payment, const <PaymentRefund>[]),
          lineStates: lineRefundStates(_payment, const []),
          onRefund: (a, r, o) async => throw StateError('x'),
          onRefundLines: (a, r, o, l) async => throw StateError('x'),
        ),
      );
      await tester.tap(find.byKey(const Key('refund-line-plus-0')));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('cash-refund-cash')), '250');
      await tester.enterText(
        find.byKey(const Key('cash-refund-reason')),
        'Пациент отказался',
      );
      await tester.pump();
      expect(find.text(refundLinesMismatchText(300)), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('cash-refund-submit')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('прежний возврат суммой — строки недоступны, словами', (
      tester,
    ) async {
      await show(
        tester,
        CashRefundForm(
          payment: _payment,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(_payment, const <PaymentRefund>[]),
          linesNote: kLineRefundUnknownPrevious,
          onRefund: (a, r, o) async => throw StateError('x'),
        ),
      );
      expect(find.text(kLineRefundUnknownPrevious), findsOneWidget);
      expect(find.text('Что вернуть — по строкам'), findsNothing);
    });

    testWidgets('без строк (как в «Цадмир») — прежнее окно', (tester) async {
      await show(
        tester,
        CashRefundForm(
          payment: _payment,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(_payment, const <PaymentRefund>[]),
          onRefund: (a, r, o) async => throw StateError('x'),
        ),
      );
      expect(find.text('Что вернуть — по строкам'), findsNothing);
      expect(find.byKey(const Key('refund-line-plus-0')), findsNothing);
      expect(find.byKey(const Key('cash-refund-lines-note')), findsNothing);
    });

    // Ревью фазы 4б: возврат «Глюкоза (часть)» по строке отменял назначение
    // Глюкозы, а счёт на остаток по-прежнему требовал оплатить другую часть
    // той же — уже отменённой — услуги (аннулировать счёт можно только
    // целиком, вместе с остальными строками долга). Часть строки по строке
    // не возвращается — словами; целые строки того же платежа — как прежде.
    testWidgets('K2: часть строки — без выбора и со словами; целая строка — '
        'выбирается', (tester) async {
      await show(
        tester,
        CashRefundForm(
          payment: _k2Payment,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(_k2Payment, const <PaymentRefund>[]),
          lineStates: lineRefundStates(_k2Payment, const []),
          onRefund: (a, r, o) async => throw StateError('x'),
          onRefundLines: (a, r, o, l) async => throw StateError('x'),
        ),
      );
      final plusPart = tester.widget<IconButton>(
        find.byKey(const Key('refund-line-plus-1')),
      );
      expect(plusPart.onPressed, isNull);
      expect(find.textContaining(kLineRefundPartLine), findsOneWidget);
      final plusWhole = tester.widget<IconButton>(
        find.byKey(const Key('refund-line-plus-0')),
      );
      expect(plusWhole.onPressed, isNotNull);
    });
  });

  group('K2: часть строки по строке не возвращается', () {
    final states = lineRefundStates(_k2Payment, const [])!;

    test('выбор части — причина словами; целой строки — можно', () {
      expect(
        refundLinesProblem(states, <int, int>{1: 1}),
        contains(kLineRefundPartLine),
      );
      expect(refundLinesProblem(states, <int, int>{0: 1}), isNull);
    });

    test('запись: строка-часть — отказ до записи (последний рубеж)', () {
      expect(
        () => buildRefundWrite(
          payment: _k2Payment,
          amounts: const MethodAmounts(cash: 100),
          reason: 'Пациент отказался',
          refundId: 'r1',
          lock: _lock,
          clinicId: 'ibn',
          day: _day,
          by: 'u1',
          serverTime: '<st>',
          lines: const <RefundLine>[
            RefundLine(
              lineIndex: 1,
              serviceId: 'glu',
              name: 'Глюкоза (часть)',
              qty: 1,
              amount: 100,
            ),
          ],
          previousLines: const <List<RefundLine>?>[],
        ),
        throwsA(
          isA<PaymentException>().having(
            (e) => e.message,
            'message',
            contains(kLineRefundPartLine),
          ),
        ),
      );
    });
  });
}

/// Оплата части посещения (K2): ОАК целиком, Глюкоза — часть 100 (остаток
/// Глюкозы и Коагулограмма — в счёте на долг).
const _k2Payment = Payment(
  id: 'pay2',
  patientName: 'Асанова Айгуль',
  visitId: 'v2',
  items: <PaymentItem>[
    PaymentItem(service: 'ОАК', price: 300, serviceId: 'oak'),
    PaymentItem(
      service: 'Глюкоза (часть)',
      price: 100,
      serviceId: 'glu',
      partUnits: 1,
    ),
  ],
  total: 400,
  method: kPayCash,
  status: kPayPaid,
  day: _day,
  note: 'Остаток в долг: 600 сом — счёт на пациента, оплата в «Долгах»',
  refundedAmount: 0,
);
