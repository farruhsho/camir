import 'dart:io';

import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart'
    show buildVisitPaidUpdate, kVisitPinnedKeys;
import 'package:cadmir/features/payments/data/open_shift.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель B, волна 3: запись платного приёма до заведения кассы (D3),
// причина отказа типом, а не префиксом текста (K8), и приём «ждёт оплаты»,
// по которому платёж уже проведён (D4).

const _reg = CashRegister(id: 'c1__main', clinicId: 'c1');
final _legacyShift = CashShift(
  id: 'old',
  day: '2026-12-03',
  openingAmount: 0,
  status: kShiftOpen,
);

Payment _pay(
  String id, {
  String visit = 'v1',
  String clinic = 'c1',
  String status = 'paid',
  num total = 1500,
  DateTime? at,
  String day = '2026-11-20',
  String method = 'cash',
}) => Payment.fromMap(<String, dynamic>{
  'id': id,
  'clinic_id': clinic,
  'visit_id': visit,
  'status': status,
  'total': total,
  'method': method,
  'day': day,
  'patient_name': 'Пациент',
  'items': <Map<String, dynamic>>[],
  if (at != null) 'created_at': Timestamp.fromDate(at),
});

Visit _visit({String status = kVisitAwaitingPayment, String id = 'v1'}) =>
    Visit.fromMap(<String, dynamic>{
      'id': id,
      'mrn': 'M-1',
      'patient_name': 'Пациент',
      'birth_year': 1980,
      'status': status,
      'queue_number': 7,
      'day': '2026-11-20',
      'service_price': 1500,
      'clinic_id': 'c1',
    });

void main() {
  group('D3: касса перед платной записью', () {
    test('кассы нет (смена старой схемы), право кассы — завести', () {
      expect(
        visitShouldSetUpRegister(
          registerMissing: true,
          canCreatePayments: true,
        ),
        isTrue,
      );
    });

    test('без payments.create — не заводим (правило кассы не пустит)', () {
      expect(
        visitShouldSetUpRegister(
          registerMissing: true,
          canCreatePayments: false,
        ),
        isFalse,
      );
    });

    test('касса есть — заводить нечего', () {
      expect(
        visitShouldSetUpRegister(
          registerMissing: false,
          canCreatePayments: true,
        ),
        isFalse,
      );
    });

    test('сторож: касса заводится ДО транзакции, причина отказа — после', () {
      final src = File(
        'lib/features/visits/data/visit_repository.dart',
      ).readAsStringSync();
      final create = src.indexOf('Future<Visit> create(');
      final check = src.indexOf('await _setUpRegister()', create);
      final tx = src.indexOf('_db.runTransaction', create);
      expect(check, greaterThan(create));
      expect(check, lessThan(tx), reason: 'касса заводится до записи');
      // Причину отказа читают с кассой, которую эта же запись только что
      // завела (05.12.2026: иначе отставшая подписка отвечала «кассы нет»,
      // см. test/cash_first_open_test.dart).
      expect(
        src.indexOf(
          'throw visitCashRefusal(await _cashAfterRefusal(ensured))',
          tx,
        ),
        greaterThan(tx),
      );
      expect(src, contains('await _registers.ensureRegister()'));
      // Признак — из живого состояния кассы экрана, не отдельным запросом.
      expect(
        src,
        contains('ref.read(cashAvailabilityProvider).registerMissing'),
      );
    });
  });

  group('K8: причина отказа — типом', () {
    test('касса не видна сотруднику — причина неизвестна, текст про обе', () {
      final e = visitCashRefusal(null);
      expect(e.failure, VisitFailure.cashUnknown);
      expect(e.message, contains('не открыта'));
      expect(e.message, contains('не заведена'));
    });

    test('кассы нет — «не заведена», а не «закрыта»', () {
      final e = visitCashRefusal(
        OpenCash(registerId: 'c1__main', shift: _legacyShift),
      );
      expect(e.failure, VisitFailure.cashNotSetUp);
      expect(e.message, isNot(startsWith('Касса закрыта')));
    });

    test('касса есть — закрыта', () {
      final e = visitCashRefusal(
        const OpenCash(registerId: 'c1__main', register: _reg),
      );
      expect(e.failure, VisitFailure.cashClosed);
    });

    test('ни один текст не советует «записать без услуги»', () {
      for (final m in <String>[
        kVisitCashClosedMessage,
        kVisitCashNotSetUpMessage,
        kVisitCashUnknownMessage,
      ]) {
        expect(m, isNot(contains('без услуги')));
      }
      final src = File(
        'lib/features/visits/data/visit_repository.dart',
      ).readAsStringSync();
      expect(src, isNot(contains("'без услуги")));
    });

    test('регистратура переводит отказ по причине, а не по тексту', () {
      expect(
        receptionVisitError(
          visitCashRefusal(
            const OpenCash(registerId: 'c1__main', register: _reg),
          ),
        ),
        kReceptionRegistrationClosed,
      );
      expect(
        receptionVisitError(
          visitCashRefusal(
            OpenCash(registerId: 'c1__main', shift: _legacyShift),
          ),
        ),
        kReceptionRegistrationNoRegister,
      );
      expect(
        receptionVisitError(visitCashRefusal(null)),
        kVisitCashUnknownMessage,
      );
      // Текст, похожий на «Касса закрыта», без причины — не подменяется:
      // решение по типу, не по префиксу.
      const other = VisitException('Касса закрыта — но причина другая');
      expect(receptionVisitError(other), other.message);
    });

    test('сторож: регистратура не сравнивает текст отказа по префиксу', () {
      final src = File(
        'lib/features/reception/presentation/reception_screen.dart',
      ).readAsStringSync();
      expect(src, isNot(contains("startsWith('Касса закрыта')")));
      expect(src, contains('receptionVisitError(e)'));
    });
  });

  group('D4: платёж по приёму уже проведён', () {
    test(
      'в счёт идут только проведённые платежи ЭТОГО приёма своей клиники',
      () {
        final found = visitPaidPaymentsOf(
          <Payment>[
            _pay('late', at: DateTime(2026, 11, 20, 12)),
            _pay('other-visit', visit: 'v2'),
            _pay('refunded', status: 'refunded'),
            _pay('alien', clinic: 'c2'),
            _pay('early', at: DateTime(2026, 11, 20, 9)),
            _pay('no-time'),
          ],
          visitId: 'v1',
          clinicId: 'c1',
        );
        expect(found.map((p) => p.id), <String>['early', 'late', 'no-time']);
        final r = VisitPaidPayments(found);
        expect(r.known, isTrue);
        expect(r.toLink!.id, 'early');
        expect(r.duplicated, isTrue);
      },
    );

    test('проверку ждут только приёмы старого потока (без register_id)', () {
      final legacy = _visit();
      expect(legacy.registerId, isNull);
      expect(visitMayHavePaidPayment(legacy), isTrue);
      final fresh = Visit.fromMap(<String, dynamic>{
        'id': 'v2',
        'mrn': 'M-2',
        'patient_name': 'Пациент',
        'birth_year': 1980,
        'status': kVisitAwaitingPayment,
        'queue_number': 1,
        'day': '2026-12-03',
        'service_price': 1500,
        'register_id': 'c1__main',
      });
      expect(visitMayHavePaidPayment(fresh), isFalse);
      expect(visitMayHavePaidPayment(_visit(status: kVisitPaid)), isFalse);
    });

    test('проверка не удалась — «платежей нет» не утверждаем', () {
      const r = VisitPaidPayments.unknown();
      expect(r.known, isFalse);
      expect(r.found, isFalse);
      expect(r.toLink, isNull);
    });

    test('привязка — только к приёму «ждёт оплаты», платёж его и проведён', () {
      expect(visitLinkBlock(_visit(), _pay('p1')), isNull);
      expect(visitLinkBlock(_visit(status: kVisitPaid), _pay('p1')), isNotNull);
      expect(visitLinkBlock(_visit(), _pay('p1', visit: 'v2')), isNotNull);
      expect(
        visitLinkBlock(_visit(), _pay('p1', status: 'refunded')),
        isNotNull,
      );
    });

    test('правка приёма — ключи пакета оплаты, закреплённые не трогает', () {
      final at = DateTime.utc(2026, 11, 20, 5);
      final u = buildVisitLinkUpdate(
        payment: _pay('p1', at: at),
        by: 'uid',
        serverTime: 'ST',
      );
      expect(u['status'], kVisitPaid);
      expect(u['payment_id'], 'p1');
      // Момент оплаты — время платежа, а не привязки.
      expect(u['paid_at'], Timestamp.fromDate(at));
      expect(u['updated_at'], 'ST');
      // Те же ключи, что у отметки в пакете платежа (её правило знает).
      final paid = buildVisitPaidUpdate(
        paymentId: 'p1',
        by: 'uid',
        serverTime: 'ST',
      );
      expect(u.keys.toSet(), paid.keys.toSet());
      for (final k in kVisitPinnedKeys) {
        expect(u.containsKey(k), isFalse, reason: k);
      }
      // Время платежа неизвестно — время отметки.
      expect(
        buildVisitLinkUpdate(
          payment: _pay('p1'),
          by: 'u',
          serverTime: 'ST',
        )['paid_at'],
        'ST',
      );
    });

    test(
      'предложение привязки говорит сумму, день, способ и про двойную оплату',
      () {
        final one = visitLinkOfferText(
          VisitPaidPayments(<Payment>[_pay('p1', method: 'card')]),
        );
        expect(one, contains(RegExp(r'1\s500')));
        expect(one, contains('20.11.2026'));
        expect(one, contains(kPayMethodLabels['card']!));
        expect(one, isNot(contains('дважды')));
        final two = visitLinkOfferText(
          VisitPaidPayments(<Payment>[_pay('p1'), _pay('p2')]),
        );
        expect(two, contains('дважды'));
        expect(two, contains('верните'));
      },
    );

    test('сторож: регистратура проверяет оплату ДО окна оплаты', () {
      final src = File(
        'lib/features/reception/presentation/reception_screen.dart',
      ).readAsStringSync();
      final pay = src.indexOf('Future<bool> _pay(Visit v');
      final check = src.indexOf('.findPaidPayments(v.id)', pay);
      final gateAt = src.indexOf('visitMayHavePaidPayment(v)', pay);
      expect(gateAt, greaterThan(pay));
      expect(gateAt, lessThan(check));
      final dialog = src.indexOf('_askPaymentMethod(', pay);
      // Проведение — общим путём (K3, фаза 4б): `_charge` зовёт контроллер.
      final create = src.indexOf('await _charge(v, choice)', pay);
      expect(check, greaterThan(pay));
      expect(check, lessThan(dialog));
      expect(check, lessThan(create));
      // Привязка — тем же методом слоя данных, и попытка оплаты закрывается.
      final link = src.indexOf('Future<bool> _linkExistingPayment(');
      expect(link, isNonNegative);
      final call = src.indexOf('.linkExistingPayment(visit, payment)', link);
      final finish = src.indexOf('_payController.finish(visit.id)', link);
      expect(call, greaterThan(link));
      expect(finish, greaterThan(call));
    });
  });
}
