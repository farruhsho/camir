import 'dart:io';

import 'package:cadmir/features/finance/data/kkm_repository.dart';
import 'package:cadmir/features/finance/domain/kkm_shift.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _at(int hour) => DateTime(2026, 12, 2, hour);

Payment _pay(
  String id,
  num total, {
  String method = kPayCash,
  DateTime? at,
  String? fiscal,
}) => Payment(
  id: id,
  patientName: 'Пациент',
  items: const <PaymentItem>[],
  total: total,
  method: method,
  status: kPayPaid,
  day: '2026-12-02',
  createdAt: at,
  fiscalNumber: fiscal,
);

KkmShift _kkm({DateTime? closed, KkmZTotals? z}) => KkmShift(
  id: 'k1',
  status: closed == null ? kKkmOpen : kKkmClosed,
  openedAt: _at(8),
  closedAt: closed,
  zTotals: z,
);

void main() {
  group('Фискальная смена ККМ', () {
    test('чтение и запись Z-отчёта', () {
      final k = KkmShift.fromMap(<String, dynamic>{
        'id': 'k1',
        'status': kKkmClosed,
        'register_id': 'c1__main',
        'z_number': 'Z-0042',
        'z_totals': <String, dynamic>{'cash': 1000, 'card': 500, 'refunds': 0},
      });
      expect(k.isClosed, isTrue);
      expect(k.zNumber, 'Z-0042');
      expect(k.zTotals!.isComplete, isTrue);
      expect(k.toMap()['z_totals'], <String, dynamic>{
        'cash': 1000,
        'card': 500,
        'refunds': 0,
      });
    });

    test('не введённое поле Z-отчёта — null, а не ноль', () {
      final z = KkmZTotals.fromMap(<String, dynamic>{'cash': 1000});
      expect(z!.card, isNull);
      expect(z.isComplete, isFalse);
    });
  });

  group('Сверка «система — Z-отчёт»', () {
    final payments = <Payment>[
      _pay('in-1', 1000, at: _at(9), fiscal: 'Ч-1'),
      _pay('in-2', 700, method: kPayCard, at: _at(10)),
      _pay('in-3', 300, method: kPayTransfer, at: _at(11)),
      _pay('before', 5000, at: _at(7), fiscal: 'Ч-0'),
      _pay('after', 9000, at: _at(21), fiscal: 'Ч-9'),
    ];
    final refunds = <PaymentRefund>[
      PaymentRefund(
        id: 'r1',
        paymentId: 'in-1',
        amount: 200,
        amounts: const MethodAmounts(cash: 200),
        reason: 'Отказ',
        refundDay: '2026-12-02',
        createdAt: _at(12),
      ),
    ];

    test('в окне смены ККМ — только её операции; перевод мимо ККМ', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(
          closed: _at(20),
          z: const KkmZTotals(cash: 1000, card: 700, refunds: 200),
        ),
        payments: payments,
        refunds: refunds,
      );
      expect(r.systemCash, 1000);
      expect(r.systemCard, 700);
      expect(r.systemRefunds, 200);
      expect(r.cashDiff, 0);
      expect(r.matches, isTrue);
      expect(r.unfiscalized.map((p) => p.id), <String>['in-2']);
    });

    test('расхождение с Z-отчётом видно по полям', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(
          closed: _at(20),
          z: const KkmZTotals(cash: 900, card: 700, refunds: 200),
        ),
        payments: payments,
        refunds: refunds,
      );
      expect(r.cashDiff, -100);
      expect(r.matches, isFalse);
    });

    test('Z-отчёт не введён — сверки нет, а не «сошлось»', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(closed: _at(20)),
        payments: payments,
      );
      expect(r.cashDiff, isNull);
      expect(r.matches, isFalse);
    });

    test('неподтверждённая запись — в окне открытой смены и помечена', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(),
        payments: <Payment>[_pay('pending', 400)],
      );
      expect(r.systemCash, 400);
      expect(r.undatedCount, 1);
      final closed = KkmReconciliation.compute(
        shift: _kkm(closed: _at(20)),
        payments: <Payment>[_pay('pending', 400)],
      );
      expect(closed.systemCash, 0);
    });
  });

  group('Возвраты без номера чека ККМ (K3)', () {
    PaymentRefund refund(String id, MethodAmounts amounts, {DateTime? at}) =>
        PaymentRefund(
          id: id,
          paymentId: 'p-$id',
          amount: amounts.total,
          amounts: amounts,
          reason: 'Часть курса не оказана',
          refundDay: '2026-12-02',
          createdAt: at,
        );
    final refunds = <PaymentRefund>[
      // Частичный наличными — номера нет.
      refund('r-cash', const MethodAmounts(cash: 300), at: _at(10)),
      // Частичный картой — номер есть.
      refund('r-card', const MethodAmounts(card: 200), at: _at(11)),
      // Переводом — через ККМ не идёт, чек не нужен.
      refund('r-transfer', const MethodAmounts(transfer: 500), at: _at(12)),
      // Смешанный: карточная часть идёт через аппарат.
      refund(
        'r-mixed',
        const MethodAmounts(transfer: 100, card: 50),
        at: _at(13),
      ),
      // Вне окна смены.
      refund('r-before', const MethodAmounts(cash: 900), at: _at(7)),
    ];

    test('отдаёт возвраты окна без номера; перевод и чужое окно — нет', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(closed: _at(20)),
        refunds: refunds,
        fiscalizedRefundIds: <String>{'r-card'},
      );
      expect(r.unfiscalizedRefunds!.map((x) => x.id), <String>[
        'r-cash',
        'r-mixed',
      ]);
      // Суммы сверки не изменились: возвраты считаются, как раньше.
      expect(r.systemRefunds, 300 + 200 + 50);
    });

    test('номера не проверены — null («не проверено»), а не пустой список', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(closed: _at(20)),
        refunds: refunds,
      );
      expect(r.unfiscalizedRefunds, isNull);
    });

    test(
      'возвратов, которым нужен чек, нет — пусто и без проверки номеров',
      () {
        final r = KkmReconciliation.compute(
          shift: _kkm(closed: _at(20)),
          refunds: <PaymentRefund>[refunds[2]],
        );
        expect(r.unfiscalizedRefunds, isEmpty);
      },
    );

    test('один документ из двух выборок не попадает в список дважды', () {
      final r = KkmReconciliation.compute(
        shift: _kkm(closed: _at(20)),
        refunds: <PaymentRefund>[refunds[0], refunds[0]],
        fiscalizedRefundIds: const <String>{},
      );
      expect(r.unfiscalizedRefunds!.map((x) => x.id), <String>['r-cash']);
    });

    test('номер чека из документа: обрезанный, пустой — нет номера', () {
      expect(
        kkmFiscalNumberOf(<String, dynamic>{'fiscal_number': ' В-7 '}),
        'В-7',
      );
      expect(
        kkmFiscalNumberOf(<String, dynamic>{'fiscal_number': '  '}),
        isNull,
      );
      expect(kkmFiscalNumberOf(<String, dynamic>{}), isNull);
      expect(kkmFiscalNumberOf(null), isNull);
    });
  });

  group(
    'Замок фискальной смены (S11): что пишет клиент — пропускают правила',
    () {
      final rules = File('firestore.rules').readAsStringSync();

      Set<String> listAfter(String anchor, String opener) {
        final a = rules.indexOf(anchor);
        expect(a, greaterThan(-1), reason: 'В firestore.rules нет «$anchor»');
        final o = rules.indexOf(opener, a);
        expect(o, greaterThan(-1), reason: 'После «$anchor» нет «$opener»');
        final start = o + opener.length;
        final end = rules.indexOf(']', start);
        final keys = RegExp(r"'([a-z_]+)'")
            .allMatches(rules.substring(start, end))
            .map((m) => m.group(1)!)
            .toSet();
        expect(keys, isNotEmpty, reason: 'Список после «$anchor» не разобран');
        return keys;
      }

      test('документ замка — ровно ключи kkmLockKeys()', () {
        final lock = buildKkmLockDoc(
          clinicId: 'c1',
          shiftId: 'k1',
          by: 'u1',
          serverTime: '<serverTime>',
        );
        expect(
          lock.keys.toSet(),
          listAfter('function kkmLockKeys()', 'return ['),
        );
        // Свободный замок — явный null, а не удалённое поле: правило сверяет
        // open_kkm_shift_id == null после пакета.
        final free = buildKkmLockDoc(
          clinicId: 'c1',
          shiftId: null,
          by: 'u1',
          serverTime: '<serverTime>',
        );
        expect(free.containsKey('open_kkm_shift_id'), isTrue);
        expect(free['open_kkm_shift_id'], isNull);
      });

      test('открытие и закрытие смены — в пределах ключей правил', () {
        final open = buildKkmShiftOpenDoc(
          clinicId: 'c1',
          registerId: 'c1__main',
          by: 'u1',
          note: 'аппарат 2',
          serverTime: '<serverTime>',
        );
        final createKeys = listAfter('match /kkm_shifts/{id}', 'hasOnly([');
        expect(
          createKeys.containsAll(open.keys),
          isTrue,
          reason: '${open.keys.toSet().difference(createKeys)}',
        );
        expect(open['status'], kKkmOpen);
        expect(
          buildKkmShiftOpenDoc(
            clinicId: 'c1',
            registerId: 'c1__main',
            by: 'u1',
            note: '   ',
            serverTime: '<serverTime>',
          ).containsKey('note'),
          isFalse,
        );
        final close = buildKkmCloseUpdate(
          zNumber: ' Z-9 ',
          totals: const KkmZTotals(cash: 1, card: 2, refunds: 0),
          by: 'u1',
          note: 'ок',
          serverTime: '<serverTime>',
        );
        final closeKeys = listAfter('function kkmClosing()', 'hasOnly([');
        expect(
          closeKeys.containsAll(close.keys),
          isTrue,
          reason: '${close.keys.toSet().difference(closeKeys)}',
        );
        expect(close['z_number'], 'Z-9');
      });

      test(
        'освобождать замок при закрытии — только если он держит эту смену',
        () {
          expect(
            kkmLockHolds(<String, dynamic>{'open_kkm_shift_id': 'k1'}, 'k1'),
            isTrue,
          );
          // Смена, открытая ДО замка: замок держит другую (или ничего).
          expect(
            kkmLockHolds(<String, dynamic>{'open_kkm_shift_id': 'k2'}, 'k1'),
            isFalse,
          );
          expect(
            kkmLockHolds(<String, dynamic>{'open_kkm_shift_id': null}, 'k1'),
            isFalse,
          );
          expect(kkmLockHolds(null, 'k1'), isFalse);
        },
      );
    },
  );
}
