import 'dart:io';

import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/visits/data/visit_repository.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Сторож договора «запись приёма»: что пишет клиент — то пропускают
/// правила `visits` create (visitCreateOk + visitCashOk).
///
/// ЗАЧЕМ. Правила теперь требуют у создаваемого приёма статус «ждёт оплаты»
/// (S1), а у исключения «платный приём при закрытой кассе» — причину не
/// короче N символов (C5). Если клиент и правила разойдутся (клиент начнёт
/// принимать причину в 5 символов, правила потребуют 10), регистратура
/// получит непрозрачное «недостаточно прав» на каждой такой записи — а
/// ловится это только на эмуляторе, которого в `flutter test` нет.
void main() {
  final rules = File('firestore.rules').readAsStringSync();

  String fn(String name) {
    final a = rules.indexOf('function $name(');
    expect(a, greaterThan(-1), reason: 'В firestore.rules нет $name()');
    final end = rules.indexOf('\n    }', a);
    expect(end, greaterThan(a), reason: '$name(): не найден конец функции');
    return rules.substring(a, end);
  }

  test('приём рождается в статусе, который пишет клиент', () {
    expect(
      fn('visitCreateOk'),
      contains("d.get('status', '') == '$kVisitAwaitingPayment'"),
    );
    // Следы оплаты на создании запрещены — клиент их не пишет. С фазы 4б
    // след оплаты — и ссылка на счёт остатка частичной оплаты (invoice_id):
    // приём, рождённый с ней, нельзя было оплатить уже никогда.
    expect(
      fn('visitCreateOk'),
      contains("'payment_id', 'invoice_id', 'paid_at', 'done_at'"),
    );
  });

  test('причина исключения: правило и клиент требуют одну длину', () {
    final m = RegExp(
      r'd\.override_reason\.trim\(\)\.size\(\) >= (\d+)',
    ).firstMatch(fn('visitCashOk'));
    expect(m, isNotNull, reason: 'visitCashOk не проверяет причину');
    expect(int.parse(m!.group(1)!), kOverrideReasonMinLength);
  });

  group('visitCashFields — поля кассы платного приёма', () {
    test('платный приём при «Кассе» несёт кассу; причина — только честная', () {
      final open = visitCashFields(
        clinicId: 'c1',
        servicePrice: 2500,
        cashModuleOn: true,
      );
      expect(open, <String, dynamic>{'register_id': 'c1__main'});

      final override = visitCashFields(
        clinicId: 'c1',
        servicePrice: 2500,
        cashModuleOn: true,
        overrideReason: '  Касса закрыта, пациент из района  ',
      );
      expect(override['register_id'], 'c1__main');
      // Обрезанная причина: правило меряет trim().size().
      expect(override['override_reason'], 'Касса закрыта, пациент из района');

      expect(
        () => visitCashFields(
          clinicId: 'c1',
          servicePrice: 2500,
          cashModuleOn: true,
          overrideReason: '   коротко  ',
        ),
        throwsArgumentError,
      );
    });

    test('бесплатный приём и клиника без «Кассы» — без полей кассы', () {
      for (final price in <num?>[null, 0]) {
        expect(
          visitCashFields(
            clinicId: 'c1',
            servicePrice: price,
            cashModuleOn: true,
          ),
          isEmpty,
        );
      }
      expect(
        visitCashFields(
          clinicId: 'c1',
          servicePrice: 2500,
          cashModuleOn: false,
        ),
        isEmpty,
      );
    });
  });
}
