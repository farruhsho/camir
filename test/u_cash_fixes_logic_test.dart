import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart'
    show kOverrideReasonMinLength;
import 'package:cadmir/features/payments/application/cash_availability.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:flutter_test/flutter_test.dart';

// Исправления проверки кассы (волна 3): исключение «без смены» обещается
// только там, где у человека есть кнопка (U5); счётчики и пустые списки при
// незагрузившемся разделе — не «0» и не «не было» (U3); возврат платежа из
// прошлой смены — одно правило для кассы, карточки смены и истории (K2).

bool Function(String) _perms(Iterable<String> list) {
  final set = list.toSet();
  return set.contains;
}

final _now = DateTime(2026, 12, 3, 12);

final _current = CashShift(
  id: 'cur',
  day: '2026-12-03',
  openingAmount: 500,
  openedAt: DateTime(2026, 12, 3, 9),
  status: kShiftOpen,
);

Payment _pay(
  String id, {
  num total = 1000,
  num? refunded,
  String? shiftId = 'old',
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Пациент',
  items: <PaymentItem>[PaymentItem(service: 'Приём', price: total)],
  total: total,
  method: kPayCash,
  status: status,
  day: '2026-12-01',
  shiftId: shiftId,
  refundedAmount: refunded,
);

const _closed = CashAvailability(status: CashStatus.closed);
const _override = CashAvailability(
  status: CashStatus.closedWithOverride,
  canOverride: true,
);
final _open = CashAvailability(status: CashStatus.open, shift: _current);
const _unknown = CashAvailability(
  status: CashStatus.unknown,
  unknownReason: CashUnknownReason.offline,
);

void main() {
  group('U5: где действует исключение «без смены»', () {
    test('без cash.override — нигде, сколько бы ни было других прав', () {
      final r = cashOverrideReach(
        hasOverride: false,
        can: _perms(<String>['payments.create', 'payroll.manage']),
      );
      expect(r.any, isFalse);
    });

    test('директор до D-1 (без payments.create): только выплата', () {
      final r = cashOverrideReach(
        hasOverride: true,
        can: _perms(<String>[
          'payments.read',
          'cash.override',
          'payroll.manage',
        ]),
      );
      expect(r.money, isFalse);
      expect(r.refunds, isFalse);
      expect(r.payouts, isTrue);
    });

    test('без модуля «Выработка» выплату не обещаем', () {
      final r = cashOverrideReach(
        hasOverride: true,
        can: _perms(<String>['payroll.manage']),
        payrollOn: false,
      );
      expect(r.any, isFalse);
    });

    test('директор после D-1 (payments.create/refund): касса целиком', () {
      final r = cashOverrideReach(
        hasOverride: true,
        can: _perms(<String>[
          'payments.create',
          'payments.refund',
          'cash.override',
          'payroll.manage',
        ]),
      );
      expect(r.money && r.refunds && r.payouts, isTrue);
    });

    test('каталог ролей: главный бухгалтер исключения не имеет вовсе', () {
      final perms = kRolePermissions[roleChiefAccountant]!;
      final r = cashOverrideReach(
        hasOverride: perms.contains('cash.override'),
        can: _perms(perms),
      );
      expect(r.any, isFalse);
    });

    test('шапка: исключение без кнопок — не «вам доступно исключение»', () {
      final t = cashHeaderText(
        _override,
        now: _now,
        reach: const CashOverrideReach(payouts: true),
      );
      expect(t.title, 'Касса закрыта');
      expect(t.subtitle, isNot(contains('вам доступно исключение')));
      final all = t.lines.join(' ');
      expect(all, isNot(contains('У вас есть право провести операцию')));
      // Сказано, где исключение у него действует.
      expect(all, contains('«Выработка»'));
      expect(all, contains('Принимать оплату без смены вы не можете'));
      expect(t.lines, contains(kCashClosedBlocked));
    });

    test(
      'шапка: cash.override без единого права на операцию — как закрыто',
      () {
        final t = cashHeaderText(
          _override,
          now: _now,
          reach: const CashOverrideReach(),
        );
        final closed = cashHeaderText(
          _closed,
          now: _now,
          reach: const CashOverrideReach(),
        );
        expect(t.subtitle, closed.subtitle);
        expect(t.lines, closed.lines);
      },
    );

    test('шапка: есть кнопки исключения — обещание и перечень', () {
      final t = cashHeaderText(
        _override,
        now: _now,
        reach: const CashOverrideReach(
          money: true,
          refunds: true,
          payouts: true,
        ),
      );
      expect(t.subtitle, contains('вам доступно исключение'));
      expect(t.lines.last, contains('оплату'));
      expect(t.lines.last, contains('возврат'));
      expect(t.lines.last, contains('Выработке'));
      expect(t.lines.last, contains('$kOverrideReasonMinLength символов'));
    });
  });

  group('U3: счётчики и пустые списки при неполных разделах', () {
    const ok = LedgerCompleteness();
    const failedPay = LedgerCompleteness(failed: <String>{kSecPayments});
    const truncated = LedgerCompleteness(truncated: <String>{kSecExpenses});

    test('всё загружено — само число', () {
      expect(cashCountText(0, ok, const <String>[kSecPayments]), '0');
      expect(cashCountText(3, ok, const <String>[kSecPayments]), '3');
    });

    test('раздел не загрузился и ничего не прочитано — неизвестно, не 0', () {
      expect(cashCountText(0, failedPay, const <String>[kSecPayments]), isNull);
      expect(
        cashListTitle('Платежи смены', 0, failedPay, const <String>[
          kSecPayments,
        ]),
        'Платежи смены',
      );
    });

    test('прочитана часть — «не меньше N»', () {
      expect(
        cashCountText(2, failedPay, const <String>[kSecPayments]),
        'не меньше 2',
      );
      expect(cashCountText(5, truncated, kCashOpsSections), 'не меньше 5');
    });

    test('сбой ЧУЖОГО раздела на счётчик не влияет', () {
      expect(cashCountText(4, failedPay, kCashOpsSections), '4');
    });

    test('«Операций не было» — только при всех загруженных разделах', () {
      expect(cashOpsEmptyText(ok, kCashOpsSections), kCashOpsNone);
      for (final s in kCashOpsSections) {
        expect(
          cashOpsEmptyText(
            LedgerCompleteness(failed: <String>{s}),
            kCashOpsSections,
          ),
          kCashOpsFailed,
          reason: s,
        );
      }
      expect(cashOpsEmptyText(truncated, kCashOpsSections), kCashOpsPartial);
    });
  });

  group('K2: возврат платежа из прошлой смены', () {
    test('без права payments.refund — кнопки нет', () {
      final a = refundAccess(payment: _pay('p'), canRefund: false, cash: _open);
      expect(a.visible, isFalse);
    });

    test('возвращено всё — кнопки нет (обе схемы)', () {
      expect(
        refundAccess(
          payment: _pay('p', refunded: 1000, status: kPayRefunded),
          canRefund: true,
          cash: _open,
        ).visible,
        isFalse,
      );
      // Старый полный возврат: статус без refunded_amount.
      expect(
        refundAccess(
          payment: _pay('p', status: kPayRefunded),
          canRefund: true,
          cash: _open,
        ).visible,
        isFalse,
      );
    });

    test('частично возвращённый прошлой смены — можно, из текущей смены', () {
      final a = refundAccess(
        payment: _pay('p', refunded: 300),
        canRefund: true,
        cash: _open,
      );
      expect(a.enabled, isTrue);
      expect(a.needsOverride, isFalse);
      expect(a.note, kRefundFromCurrentShift);
    });

    test('платёж текущей смены — без пояснения про другую смену', () {
      final a = refundAccess(
        payment: _pay('p', shiftId: 'cur'),
        canRefund: true,
        cash: _open,
      );
      expect(a.enabled, isTrue);
      expect(a.note, isNull);
    });

    test('касса закрыта без исключения — неактивна, с объяснением', () {
      final a = refundAccess(
        payment: _pay('p'),
        canRefund: true,
        cash: _closed,
      );
      expect(a.visible, isTrue);
      expect(a.enabled, isFalse);
      expect(a.note, kRefundNeedsOpenShift);
    });

    test('касса закрыта, есть cash.override — исключение с причиной', () {
      final a = refundAccess(
        payment: _pay('p'),
        canRefund: true,
        cash: _override,
      );
      expect(a.enabled, isTrue);
      expect(a.needsOverride, isTrue);
      expect(a.note, contains('$kOverrideReasonMinLength символов'));
    });

    test('состояние кассы неизвестно — решит сервер', () {
      final a = refundAccess(
        payment: _pay('p'),
        canRefund: true,
        cash: _unknown,
      );
      expect(a.enabled, isTrue);
      expect(a.note, kRefundCashUnknown);
    });

    test('касса не ведётся — возврата нет', () {
      final a = refundAccess(
        payment: _pay('p'),
        canRefund: true,
        cash: const CashAvailability.notUsed(),
      );
      expect(a.visible, isFalse);
    });

    test('кнопка — только у продажи и оплаты долга', () {
      LedgerOperation op(LedgerOpType t, String col) => LedgerOperation(
        type: t,
        day: '2026-12-01',
        amount: 1,
        collection: col,
        docId: 'x',
      );
      expect(isPaymentOperation(op(LedgerOpType.sale, 'payments')), isTrue);
      expect(
        isPaymentOperation(op(LedgerOpType.debtPayment, 'payments')),
        isTrue,
      );
      expect(
        isPaymentOperation(op(LedgerOpType.refund, 'payment_refunds')),
        isFalse,
      );
      expect(
        isPaymentOperation(op(LedgerOpType.expense, 'cash_expenses')),
        isFalse,
      );
    });
  });
}
