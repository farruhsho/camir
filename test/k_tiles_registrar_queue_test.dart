// Повторная проверка фазы 4б: очередь Регистратуры «Цадмир» целиком, на
// экране, а не одна плитка.
//
// ЗАЧЕМ ЭКРАН. Решение «роль без кассы не подписывается на платежи дня»
// живёт в одной строке Регистратуры (`if (!canRead) return …noAccess` в
// `_queueDayPayments`). Её выключение пережило все 86 связанных тестов:
// плиточные тесты получают статус готовым, а экранные гоняли только
// Ресепшен с `payments.read`. Без этой строки «Регистратор» каждый день
// открывал бы подписку, которую правила отклоняют, а при отданных правилами
// платежах (смена прав, кэш) видел бы деньги, которые его роли не видны.
//
// Что видят две роли «Цадмир» об оплаченном и завершённом посещении,
// возвраты которых очередь проверить не смогла:
//  * Регистратор (нет `payments.read`, «Кассу» не открыть): «Оплачено?» /
//    «Завершён?» тоном журнала посещений и БЕЗ строки «возвраты не
//    проверены — см. кассу» — она отправляла на экран, которого у роли нет,
//    и стояла на каждой оплаченной плитке весь день;
//  * Ресепшен (`payments.read` есть): те же «?», и строка остаётся — пока
//    платежи дня грузятся, не загрузились или пришли из кэша, «Касса» у
//    него открывается.

import 'dart:async';

import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/domain/visit_queue_money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r8_reception_fakes.dart';

/// Оплаченное посещение очереди дня.
final _paid = Visit(
  id: 'v-paid',
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceId: 'svc-fib',
  serviceName: 'Фиброскан',
  servicePrice: 800,
  status: kVisitPaid,
  queueNumber: 5,
  day: kToday,
  paymentId: 'p-paid',
);

/// Завершённое платное посещение очереди дня.
final _done = Visit(
  id: 'v-done',
  patientId: 'pat2',
  mrn: '000778',
  patientName: 'Бекова Нургуль',
  birthYear: 1975,
  serviceId: 'svc-fib',
  serviceName: 'Фиброскан',
  servicePrice: 800,
  status: kVisitDone,
  queueNumber: 6,
  day: kToday,
  paymentId: 'p-done',
);

/// Платёж посещения [visit], возвращённый ПОЛНОСТЬЮ: если бы очередь его
/// прочитала, плитка сказала бы «Возвращено».
Payment _refunded(String id, String visit) => Payment(
  id: id,
  patientName: 'пациент',
  visitId: visit,
  items: const <PaymentItem>[PaymentItem(service: 'Фиброскан', price: 800)],
  total: 800,
  method: kPayCash,
  status: kPayRefunded,
  day: kToday,
  refundedAmount: 800,
);

/// Платежи дня по умолчанию: оба посещения возвращены полностью.
Stream<TodayPaymentsSnapshot> _refundedDay({bool fromCache = false}) =>
    Stream<TodayPaymentsSnapshot>.value(
      TodayPaymentsSnapshot(<Payment>[
        _refunded('p-paid', 'v-paid'),
        _refunded('p-done', 'v-done'),
      ], fromCache: fromCache),
    );

/// Открывает Регистратуру «Цадмир» под [user] с очередью «оплачено +
/// завершено» и показывает «Все». Возвращает счётчик подписок на платежи
/// дня очереди.
Future<int Function()> _open(
  WidgetTester tester, {
  required AuthUser user,
  Stream<TodayPaymentsSnapshot> Function()? day,
}) async {
  tester.view.physicalSize = const Size(1400, 1700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  var subscriptions = 0;
  await tester.pumpWidget(
    receptionApp(
      user: user,
      // «Цадмир» как в проде: «Касса» включена, лабораторных модулей нет.
      clinic: testClinic(),
      visits: FakeVisits(),
      payments: FakePayments(),
      prefill: null,
      queue: <Visit>[_paid, _done],
      extraOverrides: <Override>[
        todayPaymentsLiveProvider.overrideWith((ref) {
          subscriptions++;
          return (day ?? _refundedDay)();
        }),
      ],
    ),
  );
  await tester.pumpAndSettle();
  // Завершённое — в «Все», не в «Активных» (фильтр по умолчанию).
  await tester.tap(find.text('Все · 2'));
  await tester.pumpAndSettle();
  return () => subscriptions;
}

/// Значок статуса с подписью [label].
StatusBadge _badge(WidgetTester tester, String label) =>
    tester.widget<StatusBadge>(
      find.byWidgetPredicate((w) => w is StatusBadge && w.label == label),
    );

/// Тон, которым журнал посещений рисует «?» того же посещения.
BadgeKind _journalKind(Visit v, QueueMoneyGap gap) => queueVisitStatus(
  v,
  cashModuleOn: true,
  day: QueueDayPayments.unknown(gap),
).kind;

void main() {
  useClinicScope();

  group('Регистратор без кассы (нет payments.read)', () {
    testWidgets('«Оплачено?» и «Завершён?» без строки «см. кассу» и без '
        'подписки на платежи дня', (tester) async {
      final subs = await _open(tester, user: kRegistrarNoPay);

      // Подписки нет вовсе: правила роли её отклонят, а ответ спрашивать
      // незачем. С подпиской (поломка ранней проверки права) возвращённые
      // платежи дня дали бы «Возвращено» — их и подсовывает подмена.
      expect(subs(), 0);
      expect(find.text('Возвращено'), findsNothing);
      expect(find.textContaining('Возвращено'), findsNothing);

      expect(find.text('Оплачено?'), findsOneWidget);
      expect(find.text('Оплачено'), findsNothing);
      expect(find.text('Завершён?'), findsOneWidget);
      expect(find.text('Завершён'), findsNothing);

      // Строки «возвраты не проверены — см. кассу» нет ни на одной плитке:
      // «Кассу» этой роли не открыть.
      expect(find.byKey(const Key('visit-tile-money-note')), findsNothing);
      expect(find.text(kQueueMoneyUnknown), findsNothing);
      expect(find.textContaining('см. кассу'), findsNothing);
      expect(find.textContaining('возвраты не проверены'), findsNothing);

      // Тон — журнала посещений для тех же «Оплачен?» / «Завершён?».
      expect(
        _badge(tester, 'Оплачено?').kind,
        _journalKind(_paid, QueueMoneyGap.noAccess),
      );
      expect(
        _badge(tester, 'Завершён?').kind,
        _journalKind(_done, QueueMoneyGap.noAccess),
      );
    });

    testWidgets('детали по тапу объясняют: касса роли не видна — без «см. '
        'кассу»', (tester) async {
      await _open(tester, user: kRegistrarNoPay);
      await tester.tap(find.text('Асанова Айгуль'));
      await tester.pumpAndSettle();
      expect(find.text('Деньги'), findsOneWidget);
      expect(
        find.text('Возвраты не проверены — касса вашей роли не видна'),
        findsOneWidget,
      );
      expect(find.textContaining('см. кассу'), findsNothing);
    });
  });

  group('Ресепшен (payments.read есть)', () {
    testWidgets('платежи дня прочитаны — «Возвращено», одна подписка на '
        'всю очередь', (tester) async {
      final subs = await _open(tester, user: kRegistrarWithPay);
      expect(subs(), 1);
      expect(find.text('Возвращено'), findsNWidgets(2));
      expect(find.text('Оплачено?'), findsNothing);
      expect(find.text(kQueueMoneyUnknown), findsNothing);
    });

    final transient = <QueueMoneyGap, Stream<TodayPaymentsSnapshot> Function()>{
      QueueMoneyGap.failed: () => Stream<TodayPaymentsSnapshot>.error(
        StateError('платежи дня не загрузились'),
      ),
      QueueMoneyGap.offline: () => _refundedDay(fromCache: true),
    };
    for (final MapEntry(key: gap, value: day) in transient.entries) {
      testWidgets('${gap.name}: «Оплачено?» / «Завершён?» и строка «см. '
          'кассу» — «Касса» роли открывается', (tester) async {
        await _open(tester, user: kRegistrarWithPay, day: day);
        expect(find.text('Оплачено?'), findsOneWidget);
        expect(find.text('Завершён?'), findsOneWidget);
        expect(find.text('Возвращено'), findsNothing);
        expect(find.text(kQueueMoneyUnknown), findsNWidgets(2));
        expect(_badge(tester, 'Оплачено?').kind, _journalKind(_paid, gap));
        expect(_badge(tester, 'Завершён?').kind, _journalKind(_done, gap));
      });
    }

    testWidgets('loading: платежи дня ещё не пришли — «Оплачено?» и строка', (
      tester,
    ) async {
      final pending = StreamController<TodayPaymentsSnapshot>();
      addTearDown(pending.close);
      await _open(tester, user: kRegistrarWithPay, day: () => pending.stream);
      expect(find.text('Оплачено?'), findsOneWidget);
      expect(find.text('Завершён?'), findsOneWidget);
      expect(find.text(kQueueMoneyUnknown), findsNWidgets(2));
    });
  });
}
