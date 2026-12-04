// K3 и K6 фазы 4б «Ибн Сина»: общий путь оплаты посещения
// (`VisitPaymentController`) и незавершённые попытки в хранилище рабочего
// места.
//
// Firestore нет: репозиторий платежей подменён, хранилище —
// `SharedPreferences.setMockInitialValues`.

import 'dart:io';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/payments/application/cash_providers.dart';
import 'package:cadmir/features/payments/application/visit_payment_controller.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/pending_payment_attempts.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/reception/domain/reception_pay_options.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _today = '2026-12-04';

Visit _visit({
  String id = 'v1',
  num? price = 800,
  List<VisitItem>? items,
  String status = kVisitAwaitingPayment,
}) => Visit(
  id: id,
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceId: items == null ? 's1' : null,
  serviceName: items == null ? 'Консультация' : 'ОАК, Глюкоза',
  servicePrice: price,
  status: status,
  queueNumber: 7,
  day: _today,
  registerId: 'reg1',
  items: items,
);

const _lines = <VisitItem>[
  VisitItem(serviceId: 'oak', name: 'ОАК', price: 300),
  VisitItem(serviceId: 'glu', name: 'Глюкоза', price: 200, qty: 2),
];

/// Платежи без Firestore: запоминает вызовы, бросает [error], может
/// «позже отклонить» через сохранённый обработчик.
class _Payments implements PaymentsRepository {
  _Payments({this.prefix = 'p-attempt'});

  /// Начало id попыток: у «перезагруженной» вкладки — другое, чтобы тест
  /// отличал восстановленный id от совпавшего нового.
  final String prefix;
  Object? error;
  final calls = <Map<String, Object?>>[];
  void Function(Object)? rejectLater;
  var _n = 0;

  @override
  String newPaymentId() => '$prefix-${++_n}';

  @override
  Future<Payment> create({
    String? patientId,
    required String patientName,
    String? mrn,
    String? visitId,
    required List<PaymentItem> items,
    required String method,
    Map<String, num>? splits,
    String? note,
    String? fiscalNumber,
    String? discountReason,
    String? invoiceId,
    String? paymentId,
    String? overrideReason,
    void Function(Object error)? onRejectedLater,
    VisitDebt? visitDebt,
  }) async {
    calls.add(<String, Object?>{
      'visit_id': visitId,
      'payment_id': paymentId,
      'method': method,
      'splits': splits,
      'items': items,
      'override_reason': overrideReason,
      'discount_reason': discountReason,
      'visit_debt': visitDebt,
    });
    rejectLater = onRejectedLater;
    final e = error;
    if (e != null) throw e;
    return Payment(
      id: paymentId ?? 'p-new',
      patientName: patientName,
      visitId: visitId,
      items: items,
      total: items.fold<num>(0, (s, i) => s + i.subtotal),
      method: method,
      status: kPayPaid,
      day: _today,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _cash = VisitPayChoice(
  method: kPayCash,
  performerId: null,
  performerName: null,
);

final _shift = CashShift(
  id: 's1',
  day: _today,
  openingAmount: 0,
  openedAt: DateTime(2026, 12, 4, 8),
  openedBy: 'u1',
  status: kShiftOpen,
);

void main() {
  group('planVisitPayment — решение «можно ли оплатить»', () {
    final open = CashAvailability(status: CashStatus.open, shift: _shift);
    test('нет цены — текст, окно не открывается', () {
      final p = planVisitPayment(_visit(price: null), open);
      expect(p.problem, kVisitNoPriceText);
      expect(p.canPay, isFalse);
    });
    test('строки посещения не сходятся с ценой — текст словами', () {
      final p = planVisitPayment(_visit(price: 999, items: _lines), open);
      expect(p.problem, contains('не совпадает'));
      expect(p.canPay, isFalse);
    });
    test('касса закрыта без исключения — cashClosed', () {
      final p = planVisitPayment(
        _visit(),
        const CashAvailability(status: CashStatus.closed),
      );
      expect(p.problem, isNull);
      expect(p.cashClosed, isTrue);
      expect(p.canPay, isFalse);
    });
    test('касса закрыта с исключением — нужна причина', () {
      final p = planVisitPayment(
        _visit(),
        const CashAvailability(status: CashStatus.closedWithOverride),
      );
      expect(p.canPay, isTrue);
      expect(p.needsReason, isTrue);
      expect(p.gate, ReceptionCashGate.needsOverride);
    });
    test('смена открыта — можно, без причины', () {
      final p = planVisitPayment(_visit(price: 700, items: _lines), open);
      expect(p.canPay, isTrue);
      expect(p.needsReason, isFalse);
    });
  });

  group('VisitPaymentController.charge — проведение и итог', () {
    test('успех: один платёж со строками посещения, тем же id попытки; '
        'следующая оплата — новая попытка', () async {
      final pay = _Payments();
      final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
      final v = _visit(price: 700, items: _lines);
      final r = await c.charge(payments: pay, visit: v, choice: _cash);
      expect(r, isA<VisitCharged>());
      expect(pay.calls, hasLength(1));
      final call = pay.calls.single;
      expect(call['visit_id'], 'v1');
      expect(call['payment_id'], 'p-attempt-1');
      final items = call['items']! as List<PaymentItem>;
      expect(items.map((i) => i.service), <String>['ОАК', 'Глюкоза']);
      expect(items.map((i) => i.qty), <int>[1, 2]);
      expect(items.map((i) => i.serviceId), <String?>['oak', 'glu']);
      // Подтверждено — попытка закрыта.
      expect(c.attempts.isPending('v1'), isFalse);
    });

    test(
      'без связи: «в очереди», попытка остаётся (повтор — тот же id)',
      () async {
        final pay = _Payments()..error = const WriteNotConfirmed('платёж');
        final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
        final r = await c.charge(payments: pay, visit: _visit(), choice: _cash);
        expect(r, isA<VisitChargeQueued>());
        expect(c.attempts.isPending('v1'), isTrue);
        pay.error = null;
        await c.charge(payments: pay, visit: _visit(), choice: _cash);
        expect(pay.calls.map((x) => x['payment_id']), <String>[
          'p-attempt-1',
          'p-attempt-1',
        ]);
      },
    );

    test('смену закрыли — NoShift; иной отказ — текстом', () async {
      final pay = _Payments()..error = const PaymentException(kNoShiftMessage);
      final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
      expect(
        await c.charge(payments: pay, visit: _visit(), choice: _cash),
        isA<VisitChargeNoShift>(),
      );
      pay.error = const PaymentException('Приём уже оплачен.');
      final r = await c.charge(payments: pay, visit: _visit(), choice: _cash);
      expect(r, isA<VisitChargeFailed>());
      expect((r as VisitChargeFailed).message, 'Приём уже оплачен.');
      // Отказ — попытка та же (как было у Регистратуры).
      expect(c.attempts.isPending('v1'), isTrue);
    });

    test('причина исключения уходит в платёж', () async {
      final pay = _Payments();
      final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
      await c.charge(
        payments: pay,
        visit: _visit(),
        choice: _cash.withOverride('кассир задерживается до обеда'),
      );
      expect(
        pay.calls.single['override_reason'],
        'кассир задерживается до обеда',
      );
    });

    test('отказ из очереди позже — обработчик получает взятую сумму', () async {
      final pay = _Payments()..error = const WriteNotConfirmed('платёж');
      final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
      num? taken;
      await c.charge(
        payments: pay,
        visit: _visit(price: 700, items: _lines),
        choice: _cash,
        onRejectedLater: (t) => taken = t,
      );
      pay.rejectLater!(StateError('permission-denied'));
      expect(taken, 700);
    });

    // K2: частичная оплата — тот же вызов create, остаток — visitDebt
    // (счёт пишется ТЕМ ЖЕ пакетом в репозитории). Сломать: передавать
    // visitDebt: null — тест краснеет (платёж меньше цены без счёта
    // правила отвергли бы, а здесь — нет остатка в вызове).
    test('K2: часть сейчас — платёж 350 и остаток 350 одним вызовом; '
        'сумма «до скидок» + долг = цена', () async {
      final pay = _Payments();
      final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
      final r = await c.charge(
        payments: pay,
        visit: _visit(price: 700, items: _lines),
        choice: const VisitPayChoice(
          method: kPayCash,
          performerId: 'doc1',
          performerName: 'Врач',
          options: ReceptionPayOptions(payNow: 350),
        ),
      );
      expect(r, isA<VisitCharged>());
      expect(pay.calls, hasLength(1));
      final call = pay.calls.single;
      final items = call['items']! as List<PaymentItem>;
      final debt = call['visit_debt']! as VisitDebt;
      num sum(Iterable<PaymentItem> l, num Function(PaymentItem) f) =>
          l.fold<num>(0, (s, i) => s + f(i));
      expect(sum(items, (i) => i.subtotal), 350);
      expect(debt.total, 350);
      expect(sum(items, (i) => i.gross) + debt.total, 700);
      // Исполнитель — и у строк счёта: когда долг оплатят в «Долгах»,
      // процент уйдёт тому же врачу.
      expect(debt.items.every((i) => i.performerId == 'doc1'), isTrue);
      // Полная оплата — без остатка.
      await c.charge(
        payments: pay,
        visit: _visit(id: 'v2'),
        choice: _cash,
      );
      expect(pay.calls.last['visit_debt'], isNull);
    });

    test(
      'K2: «часть» не меньше суммы — отказ словами, денег не берём',
      () async {
        final pay = _Payments();
        final c = VisitPaymentController(newPaymentId: pay.newPaymentId);
        final r = await c.charge(
          payments: pay,
          visit: _visit(price: 700, items: _lines),
          choice: const VisitPayChoice(
            method: kPayCash,
            performerId: null,
            performerName: null,
            options: ReceptionPayOptions(payNow: 700),
          ),
        );
        expect(r, isA<VisitChargeFailed>());
        expect((r as VisitChargeFailed).message, kPayPartialBad);
        expect(pay.calls, isEmpty);
      },
    );
  });

  group('K6: незавершённые попытки в хранилище рабочего места', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

    VisitPaymentController ctl(_Payments pay, {bool persist = true}) =>
        VisitPaymentController(
          newPaymentId: pay.newPaymentId,
          store: PendingPaymentAttemptsStore(),
          persist: () => persist,
          clinicId: () => 'ibn',
        );

    test('отправлено без ответа — запись есть; после перезагрузки повтор '
        'идёт ТЕМ ЖЕ id', () async {
      final pay = _Payments()..error = const WriteNotConfirmed('платёж');
      final first = ctl(pay);
      await first.charge(payments: pay, visit: _visit(), choice: _cash);
      final saved = await PendingPaymentAttemptsStore().load('ibn');
      expect(saved.items.single.attemptId, 'p-attempt-1');
      expect(saved.items.single.amount, 800);
      expect(saved.items.single.label, contains('№ 7'));
      // «Перезагрузка страницы»: новый контроллер, новый генератор id.
      final pay2 = _Payments(prefix: 'p-reloaded');
      final again = ctl(pay2);
      final r = await again.charge(
        payments: pay2,
        visit: _visit(),
        choice: _cash,
      );
      expect(r, isA<VisitCharged>());
      expect(pay2.calls.single['payment_id'], 'p-attempt-1');
      // Подтверждено — запись ушла.
      expect((await PendingPaymentAttemptsStore().load('ibn')).items, isEmpty);
    });

    test('подтверждено сразу — записи нет', () async {
      final pay = _Payments();
      await ctl(pay).charge(payments: pay, visit: _visit(), choice: _cash);
      expect((await PendingPaymentAttemptsStore().load('ibn')).items, isEmpty);
    });

    test('отказ сервера — «незавершённой» не считается', () async {
      final pay = _Payments()
        ..error = const PaymentException('Приём уже оплачен.');
      await ctl(pay).charge(payments: pay, visit: _visit(), choice: _cash);
      expect((await PendingPaymentAttemptsStore().load('ibn')).items, isEmpty);
    });

    test('«Цадмир» (без lab_reception): хранилище не трогается', () async {
      final pay = _Payments()..error = const WriteNotConfirmed('платёж');
      await ctl(
        pay,
        persist: false,
      ).charge(payments: pay, visit: _visit(), choice: _cash);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
    });

    test('попытки другой клиники не видны', () async {
      final store = PendingPaymentAttemptsStore();
      await store.put(
        PendingVisitPayment(
          clinicId: 'other',
          visitId: 'v9',
          attemptId: 'p9',
          amount: 100,
          patientName: 'Х',
          queueNumber: 1,
          day: _today,
          startedAt: DateTime(2026),
        ),
      );
      expect((await store.load('ibn')).items, isEmpty);
      expect((await store.load('other')).items, hasLength(1));
    });

    test('испорченная запись — «не читается», а не «нет»', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'pay_attempts_pending_v1': '[{"clinic_id":"ibn"}, 5]',
      });
      final l = await PendingPaymentAttemptsStore().load('ibn');
      expect(l.items, isEmpty);
      expect(l.unreadable, 2);
      expect(l.failed, isFalse);
    });

    test('хранилище отказало — failed, оплату не роняет', () async {
      final store = PendingPaymentAttemptsStore(
        open: () async => throw StateError('localStorage запрещён'),
      );
      expect((await store.load('ibn')).failed, isTrue);
      final pay = _Payments();
      final c = VisitPaymentController(
        newPaymentId: pay.newPaymentId,
        store: store,
        persist: () => true,
        clinicId: () => 'ibn',
      );
      expect(
        await c.charge(payments: pay, visit: _visit(), choice: _cash),
        isA<VisitCharged>(),
      );
    });
  });

  group('«Проверить» спрашивает сервер', () {
    final p = PendingVisitPayment(
      clinicId: 'ibn',
      visitId: 'v1',
      attemptId: 'p1',
      amount: 800,
      patientName: 'Асанова',
      queueNumber: 7,
      day: _today,
      startedAt: DateTime(2026, 12, 4, 9),
    );
    test('платёж есть — проведена', () async {
      final r = await checkPendingVisitPayment(
        p,
        (id) async => Payment(
          id: id,
          patientName: 'А',
          items: const <PaymentItem>[PaymentItem(service: 'x', price: 800)],
          total: 800,
          method: kPayCash,
          status: kPayPaid,
          day: _today,
        ),
      );
      expect(r.status, PendingCheckStatus.landed);
      expect(r.text, contains('второй раз не брать'));
    });
    test('платежа нет — не дошла, оплатить тем же номером', () async {
      final r = await checkPendingVisitPayment(p, (_) async => null);
      expect(r.status, PendingCheckStatus.notLanded);
      expect(r.text, contains('НЕ получил'));
    });
    test('нет связи — offline, а не «нет платежа»', () async {
      final r = await checkPendingVisitPayment(
        p,
        (_) async => throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'unavailable',
        ),
      );
      expect(r.status, PendingCheckStatus.offline);
    });
    test('отказ — failed: «это не значит, что платежа нет»', () async {
      final r = await checkPendingVisitPayment(
        p,
        (_) async => throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
        ),
      );
      expect(r.status, PendingCheckStatus.failed);
      expect(r.text, contains('не значит'));
    });
  });

  test('сторож: Регистратура и «К оплате» платят ОДНИМ путём', () {
    final ctl = File(
      'lib/features/payments/application/visit_payment_controller.dart',
    ).readAsStringSync();
    expect(RegExp(r'payments\.create\(').allMatches(ctl), hasLength(1));
    for (final path in <String>[
      'lib/features/reception/presentation/reception_screen.dart',
      'lib/features/payments/presentation/awaiting_payment_tab.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src, contains('.charge('), reason: path);
      expect(
        RegExp(r'payments\.create\(').hasMatch(src),
        isFalse,
        reason: '$path: своя копия проведения',
      );
    }
  });
}
