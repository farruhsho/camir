import 'dart:io';

import 'package:cadmir/features/reception/domain/payment_attempts.dart';
import 'package:flutter_test/flutter_test.dart';

// K9: регистратура передаёт id попытки в PaymentsRepository.create при
// оплате приёма. Повтор той же попытки (ответ сервера потерялся, кассир жмёт
// «Оплатить» ещё раз) идёт с ТЕМ ЖЕ id — репозиторий найдёт уже проведённый
// платёж и не создаст второй; новая оплата (после подтверждённой) — с новым.

VisitPaymentAttempts _attempts() {
  var n = 0;
  return VisitPaymentAttempts(() => 'pay-${++n}');
}

void main() {
  test('повтор оплаты того же приёма — тот же id', () {
    final a = _attempts();
    final first = a.idFor('v1');
    // Сбой, отмена окна, «нет связи» — попытка продолжается.
    expect(a.idFor('v1'), first);
    expect(a.idFor('v1'), first);
    expect(a.isPending('v1'), isTrue);
  });

  test('разные приёмы — разные id', () {
    final a = _attempts();
    expect(a.idFor('v1'), isNot(a.idFor('v2')));
  });

  test('после подтверждённой оплаты — новая попытка с новым id', () {
    final a = _attempts();
    final first = a.idFor('v1');
    a.finish('v1');
    expect(a.isPending('v1'), isFalse);
    expect(a.idFor('v1'), isNot(first));
  });

  test('завершение одного приёма не сбрасывает попытку другого', () {
    final a = _attempts();
    final v2 = a.idFor('v2');
    a.idFor('v1');
    a.finish('v1');
    expect(a.idFor('v2'), v2);
  });

  // Сторож связи логики с экраном: без него «id попытки» мог бы снова
  // перестать доходить до репозитория, и тест выше остался бы зелёным.
  test('регистратура передаёт id попытки в оплату приёма', () {
    // С фазы 4б (K3) оплата приёма — общий контроллер Регистратуры и «К
    // оплате»: экран зовёт его, а id попытки живёт в нём.
    final screen = File(
      'lib/features/reception/presentation/reception_screen.dart',
    ).readAsStringSync();
    expect(screen, contains('_payController.charge('));
    final src = File(
      'lib/features/payments/application/visit_payment_controller.dart',
    ).readAsStringSync();
    final call = src.indexOf('await payments.create(');
    expect(call, isNonNegative, reason: 'оплата приёма в контроллере');
    final end = src.indexOf(');', call);
    final args = src.substring(call, end);
    expect(args, contains('visitId: v.id'));
    expect(args, contains('paymentId: attemptId'));
    // id берётся из попыток ЭТОГО приёма и сбрасывается только после
    // подтверждённой оплаты.
    expect(src, contains('attempts.idFor(v.id)'));
    final finish = src.indexOf('attempts.finish(v.id)', call);
    expect(finish, greaterThan(call));
    final queued = src.indexOf('on WriteNotConfirmed', call);
    expect(
      finish,
      lessThan(queued),
      reason: 'сброс — в ветке успеха, а не после «нет связи»',
    );
  });
}
