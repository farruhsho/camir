import 'dart:io';

import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/formatters.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payroll/data/payroll_repository.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:cadmir/features/payroll/presentation/payroll_screen.dart';
import 'package:flutter_test/flutter_test.dart';

// Волна 6, исполнитель X, пункт 2 (хвост RV-CASHIER-3 (в)).
//
// unassignedRevenue() уже знала, какая часть выручки без исполнителя пришла
// ОПЛАТАМИ ДОЛГОВ, а unassignedRevenueNote() умела сказать об этом
// конкретно. Но PayrollPeriod этой разбивки не нёс, и «Выработка» писала
// обе причины сразу: «не был выбран при оплате в Кассе или не указан в
// счёте» — руководитель не знал, кого спрашивать: кассира или того, кто
// выставлял счёт.

final _range = DateRange.month(DateTime(2026, 8));

Payment _pay(
  String id,
  List<PaymentItem> items, {
  String? invoiceId,
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: status,
  day: '2026-08-10',
  invoiceId: invoiceId,
);

/// Прямая продажа без исполнителя (специалиста не выбрали в Кассе).
final _sale = _pay('p-sale', const <PaymentItem>[
  PaymentItem(service: 'УЗИ', price: 300),
]);

/// Оплата долга по счёту, где исполнитель не указан.
final _debt = _pay('p-debt', const <PaymentItem>[
  PaymentItem(service: 'Оплата по счёту', price: 200),
], invoiceId: 'inv-1');

/// Услуга с исполнителем — в выработку врача, а не в «без исполнителя».
final _assigned = _pay('p-doc', const <PaymentItem>[
  PaymentItem(
    service: 'Приём',
    price: 1000,
    performerId: 'doc-1',
    performerName: 'Сидорова А. А.',
  ),
]);

PayrollPeriod _period(List<Payment> payments) =>
    buildPayrollPeriod(range: _range, payments: payments, rateOf: (_) => 20);

const _debtCause = 'оплаты долгов по счетам, где специалист не указан';
const _cashierCause = 'не был выбран';
// Текст «разбивка неизвестна — обе причины сразу».
const _bothCauses = 'не указан в счёте, по которому оплачен долг';

void main() {
  group('Период «Выработки» несёт долю оплат долгов', () {
    test('сценарий находки: смесь продажи и оплаты долга без исполнителя', () {
      final p = _period(<Payment>[_sale, _debt, _assigned]);
      expect(p.unassignedRevenue, 500);
      expect(p.unassignedChecks, 2);
      expect(p.unassignedDebtRevenue, 200);
      expect(p.unassignedDebtChecks, 1);
      // Выработка врача от этого не меняется.
      expect(p.earnings.single.revenue, 1000);

      final t = payrollUnassignedNote(p);
      // Конкретно: сколько из них — долги, и почему.
      expect(t, contains('Без исполнителя: ${formatMoney('500')} в 2 чеках'));
      expect(t, contains('из них ${formatMoney('200')} в 1 чеке —'));
      expect(t, contains(_debtCause));
      // Остальное — по-прежнему касса.
      expect(t, contains(_cashierCause));
      // Больше не «то ли касса, то ли счёт».
      expect(t, isNot(contains(_bothCauses)));
    });

    test('вся выручка без исполнителя — долги: кассу не винит', () {
      final p = _period(<Payment>[_debt, _assigned]);
      expect(p.unassignedDebtRevenue, 200);
      expect(p.unassignedDebtChecks, 1);
      final t = payrollUnassignedNote(p);
      expect(t, contains('это $_debtCause'));
      expect(t, isNot(contains(_cashierCause)));
      expect(t, isNot(contains(_bothCauses)));
      // «в 1 чеке», а не «в 1 чеках».
      expect(t, contains('${formatMoney('200')} в 1 чеке —'));
    });

    test('число чеков — по-русски: 1, 21 — «чеке»; 2, 11 — «чеках»', () {
      String money(num v) => '$v сом';
      String note(int n) =>
          unassignedRevenueNote(revenue: 100, checks: n, money: money);
      expect(note(1), contains('100 сом в 1 чеке —'));
      expect(note(21), contains('100 сом в 21 чеке —'));
      expect(note(2), contains('100 сом в 2 чеках —'));
      expect(note(11), contains('100 сом в 11 чеках —'));
      expect(note(5), contains('100 сом в 5 чеках —'));
    });

    test('ни одной услуги с исполнителем — текст вместо пустого списка '
        'тоже точный', () {
      final p = _period(<Payment>[_debt]);
      expect(p.earnings, isEmpty);
      final t = payrollUnassignedNote(p, nobodyAssigned: true);
      expect(t, contains('Ни у одной услуги периода не указан исполнитель'));
      expect(t, contains('это $_debtCause'));
      expect(t, isNot(contains(_bothCauses)));
    });

    test('зеркало: долгов среди них нет — прежняя причина «не выбран»', () {
      final p = _period(<Payment>[_sale, _assigned]);
      expect(p.unassignedDebtRevenue, 0);
      expect(p.unassignedDebtChecks, 0);
      final t = payrollUnassignedNote(p);
      expect(t, contains('при оплате специалист не был выбран'));
      expect(t, isNot(contains(_debtCause)));
      expect(t, isNot(contains(_bothCauses)));
    });

    test('полностью возвращённая оплата долга в долю не входит', () {
      // Те же правила, что у выработки: возвращённый чек не участвует.
      final refunded = _pay(
        'p-debt-r',
        const <PaymentItem>[
          PaymentItem(service: 'Оплата по счёту', price: 200),
        ],
        invoiceId: 'inv-2',
        status: kPayRefunded,
      );
      final p = _period(<Payment>[_sale, refunded]);
      expect(p.unassignedRevenue, 300);
      expect(p.unassignedDebtRevenue, 0);
      expect(p.unassignedDebtChecks, 0);
    });

    test('разбивка неизвестна — null, не ноль: названы обе причины', () {
      // Период, собранный без разбивки, не должен утверждать «долгов нет»
      // и сваливать всё на кассу.
      final p = PayrollPeriod(
        range: _range,
        earnings: const [],
        runs: const {},
        unassignedRevenue: 500,
        unassignedChecks: 2,
      );
      expect(p.unassignedDebtRevenue, isNull);
      expect(p.unassignedDebtChecks, isNull);
      final t = payrollUnassignedNote(p);
      expect(t, contains(_bothCauses));
      expect(t, isNot(contains('при оплате специалист не был выбран.')));
    });
  });

  group('сторож: экран и репозиторий пользуются разбивкой', () {
    String src(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

    test('PayrollRepository.forPeriod собирает период buildPayrollPeriod', () {
      final s = src('lib/features/payroll/data/payroll_repository.dart');
      final at = s.indexOf('Future<PayrollPeriod> forPeriod(');
      expect(at, isNonNegative);
      final body = s.substring(
        at,
        s.indexOf('Future<PayoutRun> accrueAndPay('),
      );
      expect(body, contains('buildPayrollPeriod('));
      // Второй, «ручной» сборки периода без разбивки в методе нет.
      // (buildPayrollPeriod( сюда не попадает: перед именем — буква.)
      expect(RegExp(r'(?<![A-Za-z])PayrollPeriod\(').hasMatch(body), isFalse);
    });

    test('«Выработка» передаёт долю долгов в текст — в обоих местах', () {
      final s = src('lib/features/payroll/presentation/payroll_screen.dart');
      expect(s, contains('debtRevenue: p.unassignedDebtRevenue'));
      expect(s, contains('debtChecks: p.unassignedDebtChecks'));
      // Обе плашки (пустой список и под списком) идут через одну функцию.
      expect(
        RegExp(r'unassignedRevenueNote\(').allMatches(s).length,
        1,
        reason: 'второй вызов без разбивки снова написал бы обе причины',
      );
      expect(s, contains('payrollUnassignedNote(p, nobodyAssigned:'));
    });
  });
}
