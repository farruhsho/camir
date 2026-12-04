// K6 фазы 4б «Ибн Сина»: незавершённые оплаты этого рабочего места —
// словами и с «Проверить», которая спрашивает сервер.

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/data/pending_payment_attempts.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/pending_payments_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _day = '2026-12-04';

final _pending = PendingVisitPayment(
  clinicId: 'ibn',
  visitId: 'v1',
  attemptId: 'p-attempt-1',
  amount: 700,
  patientName: 'Асанова Айгуль',
  queueNumber: 7,
  day: _day,
  startedAt: DateTime(2026, 12, 4, 9),
);

class _Payments implements PaymentsRepository {
  _Payments(this.found);
  final Payment? found;
  final asked = <(String, bool)>[];

  @override
  Future<Payment?> byId(String id, {bool fromServer = false}) async {
    asked.add((id, fromServer));
    return found;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(_Payments payments) => ProviderScope(
  overrides: [paymentsRepositoryProvider.overrideWithValue(payments)],
  child: const MaterialApp(home: Scaffold(body: PendingPaymentsBanner())),
);

void main() {
  setUp(() async {
    ClinicScope.current = 'ibn';
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await PendingPaymentAttemptsStore().put(_pending);
  });
  tearDown(ClinicScope.clear);

  testWidgets('незавершённая оплата — словами; «Проверить» → сервер: '
      'проведена — запись уходит', (tester) async {
    final pay = _Payments(
      const Payment(
        id: 'p-attempt-1',
        patientName: 'Асанова Айгуль',
        items: <PaymentItem>[PaymentItem(service: 'ОАК', price: 700)],
        total: 700,
        method: kPayCash,
        status: kPayPaid,
        day: _day,
      ),
    );
    await tester.pumpWidget(_app(pay));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending-payments')), findsOneWidget);
    expect(find.textContaining('Оплата приёма № 7'), findsOneWidget);
    expect(find.textContaining('Асанова Айгуль'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pending-check-v1')));
    await tester.pumpAndSettle();
    // Спросили именно сервер и именно id попытки.
    expect(pay.asked, <(String, bool)>[('p-attempt-1', true)]);
    expect(find.textContaining('второй раз не брать'), findsOneWidget);
    expect((await PendingPaymentAttemptsStore().load('ibn')).items, isEmpty);
  });

  testWidgets('сервер платежа не получил — «оплатить тем же номером», '
      'и «Убрать»', (tester) async {
    await tester.pumpWidget(_app(_Payments(null)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pending-check-v1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('НЕ получил'), findsOneWidget);
    // Запись остаётся: повтор оплаты пойдёт тем же id.
    expect(
      (await PendingPaymentAttemptsStore().load('ibn')).items,
      hasLength(1),
    );
    await tester.tap(find.byKey(const Key('pending-forget-v1')));
    await tester.pumpAndSettle();
    expect((await PendingPaymentAttemptsStore().load('ibn')).items, isEmpty);
  });

  testWidgets('хранилище не прочиталось — «неизвестно», а не тишина', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingPaymentAttemptsStoreProvider.overrideWithValue(
            PendingPaymentAttemptsStore(
              open: () async => throw StateError('нет localStorage'),
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: PendingPaymentsBanner())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending-payments-unknown')), findsOneWidget);
  });

  testWidgets('незавершённых нет — ничего не рисует', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(_app(_Payments(null)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending-payments')), findsNothing);
    expect(find.byKey(const Key('pending-payments-unknown')), findsNothing);
  });
}
