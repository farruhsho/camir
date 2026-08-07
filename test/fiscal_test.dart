import 'package:cadmir/features/payments/domain/fiscal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter_test/flutter_test.dart';

Payment _pay({
  String id = 'p1',
  String method = kPayCash,
  Map<String, num>? splits,
  String status = kPayPaid,
  String? shiftId = 'shift-1',
  String? fiscal,
  String? fiscalRefund,
  num total = 1000,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: [PaymentItem(service: 'ОАК', price: total)],
  total: total,
  method: method,
  splits: splits,
  status: status,
  day: '2026-08-07',
  shiftId: shiftId,
  fiscalNumber: fiscal,
  fiscalRefundNumber: fiscalRefund,
);

void main() {
  group('Кому нужен чек ККМ', () {
    test('наличные и карта — нужен, перевод на счёт — нет', () {
      expect(paymentNeedsFiscal(_pay(method: kPayCash)), isTrue);
      expect(paymentNeedsFiscal(_pay(method: kPayCard)), isTrue);
      expect(paymentNeedsFiscal(_pay(method: kPayTransfer)), isFalse);
    });

    test('смешанный платёж с карточной частью тоже проходит через ККМ', () {
      // Смотрим каждую часть: «часть картой, часть переводом» всё равно
      // пробивается карточной частью.
      final p = _pay(
        method: kPayMixed,
        splits: <String, num>{kPayCard: 400, kPayTransfer: 600},
        total: 1000,
      );
      expect(paymentNeedsFiscal(p), isTrue);
    });

    test('смешанный платёж целиком мимо ККМ чека не требует', () {
      final p = _pay(
        method: kPayMixed,
        splits: <String, num>{kPayTransfer: 1000},
      );
      expect(paymentNeedsFiscal(p), isFalse);
    });
  });

  group('Разрыв фискализации по смене', () {
    test('платёж без номера чека попадает в разрыв', () {
      final gap = findFiscalGaps([
        _pay(id: 'a', fiscal: 'ККМ-1'),
        _pay(id: 'b'),
      ], shiftId: 'shift-1');
      expect(gap.missing.single.id, 'b');
      expect(gap.isClean, isFalse);
      expect(gap.checkedCount, 2);
    });

    test('пустая строка в номере — это отсутствие чека, а не чек', () {
      final gap = findFiscalGaps([
        _pay(id: 'a', fiscal: '   '),
      ], shiftId: 'shift-1');
      expect(gap.missing.single.id, 'a');
    });

    test('перевод на счёт в разрыв не попадает', () {
      final gap = findFiscalGaps([
        _pay(id: 'a', method: kPayTransfer),
      ], shiftId: 'shift-1');
      expect(gap.isClean, isTrue);
    });

    test('платежи ЧУЖОЙ смены не проверяются', () {
      // Приписать их закрываемой смене мы не можем, а требовать от кассира
      // объяснения за чужой разрыв — значит наказать не того.
      final gap = findFiscalGaps([
        _pay(id: 'свой'),
        _pay(id: 'чужой', shiftId: 'shift-2'),
      ], shiftId: 'shift-1');
      expect(gap.missing.single.id, 'свой');
      expect(gap.checkedCount, 1);
    });

    test('платежи без смены вообще не проверяются', () {
      // Записи, созданные до появления shift_id, остаются навсегда: превращать
      // их в вечный разрыв нельзя.
      final gap = findFiscalGaps([
        _pay(id: 'легаси', shiftId: null),
      ], shiftId: 'shift-1');
      expect(gap.isClean, isTrue);
      expect(gap.checkedCount, 0);
    });

    test('возврат без чека возврата — отдельный разрыв', () {
      // На ККМ возврат это отдельная операция со своим чеком.
      final gap = findFiscalGaps([
        _pay(id: 'a', status: kPayRefunded, fiscal: 'ККМ-1'),
      ], shiftId: 'shift-1');
      expect(gap.missing, isEmpty);
      expect(gap.missingRefunds.single.id, 'a');
      expect(gap.missingCount, 1);
    });

    test('возврат с обоими чеками разрыва не даёт', () {
      final gap = findFiscalGaps([
        _pay(
          id: 'a',
          status: kPayRefunded,
          fiscal: 'ККМ-1',
          fiscalRefund: 'ККМ-В-1',
        ),
      ], shiftId: 'shift-1');
      expect(gap.isClean, isTrue);
    });

    test('сумма без чека считается по продажам', () {
      final gap = findFiscalGaps([
        _pay(id: 'a', total: 700),
        _pay(id: 'b', total: 300, fiscal: 'ККМ-1'),
      ], shiftId: 'shift-1');
      expect(gap.missingAmount, 700);
    });

    test('чистая смена сообщает об этом прямо', () {
      final gap = findFiscalGaps([
        _pay(id: 'a', fiscal: 'ККМ-1'),
      ], shiftId: 'shift-1');
      expect(gap.label, contains('фискализированы'));
    });
  });

  group('Причина закрытия с разрывом', () {
    test('отписка не проходит за объяснение', () {
      expect(isValidFiscalGapReason('-'), isFalse);
      expect(isValidFiscalGapReason('ок'), isFalse);
      expect(isValidFiscalGapReason('   '), isFalse);
      expect(isValidFiscalGapReason(null), isFalse);
    });

    test('внятная причина принимается', () {
      expect(isValidFiscalGapReason('ККМ не работала с 14:00'), isTrue);
    });
  });
}
