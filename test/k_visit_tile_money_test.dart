// Фаза 4б: плитка очереди не говорит «Оплачено» о посещении, деньги
// которого вернули (разрешённое изменение и у «Цадмир»). Статус — той же
// функцией, что у журнала посещений, по платежам дня одной подпиской.

import 'dart:io';

import 'package:cadmir/core/auth/clinic_session.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reception/presentation/reception_screen.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal_status.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/domain/visit_queue_money.dart';
import 'package:cadmir/features/visits/presentation/visit_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r8_reception_fakes.dart';

const _day = '2026-12-04';

Visit _visit({String status = kVisitPaid, num? price = 800}) => Visit(
  id: 'v1',
  patientId: 'pat1',
  mrn: '000777',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceName: 'Консультация',
  servicePrice: price,
  status: status,
  queueNumber: 7,
  day: _day,
  paymentId: 'p1',
);

Payment _pay({num refunded = 0, String visit = 'v1'}) => Payment(
  id: 'p1',
  patientName: 'Асанова Айгуль',
  visitId: visit,
  items: const <PaymentItem>[PaymentItem(service: 'Консультация', price: 800)],
  total: 800,
  method: kPayCash,
  status: refunded >= 800 ? kPayRefunded : kPayPaid,
  day: _day,
  refundedAmount: refunded,
);

QueueDayPayments _known(List<Payment> p) => QueueDayPayments.known(p);

void main() {
  group('queueVisitStatus — журнальной функцией', () {
    test('оплачено, возвратов нет', () {
      final s = queueVisitStatus(
        _visit(),
        cashModuleOn: true,
        day: _known([_pay()]),
      );
      expect(s.status, JournalStatus.paid);
      expect(s.refund, VisitRefund.none);
      expect(queueMoneyDetail(s), 'Возвратов нет');
    });
    test('частично возвращено', () {
      final s = queueVisitStatus(
        _visit(),
        cashModuleOn: true,
        day: _known([_pay(refunded: 300)]),
      );
      expect(s.status, JournalStatus.refunded);
      expect(s.refund, VisitRefund.partial);
      expect(queueMoneyDetail(s), contains('Возвращено'));
    });
    test('возвращено полностью — и у завершённого', () {
      final s = queueVisitStatus(
        _visit(status: kVisitDone),
        cashModuleOn: true,
        day: _known([_pay(refunded: 800)]),
      );
      expect(s.status, JournalStatus.refunded);
      expect(s.refund, VisitRefund.full);
    });
    test('неизвестно: роль не видит кассу, сбой, кэш, платёж не среди '
        'дневных', () {
      for (final day in <QueueDayPayments>[
        const QueueDayPayments.unknown(QueueMoneyGap.noAccess),
        const QueueDayPayments.unknown(QueueMoneyGap.failed),
        const QueueDayPayments.unknown(QueueMoneyGap.offline),
        const QueueDayPayments.unknown(QueueMoneyGap.loading),
        _known([_pay(visit: 'другое')]),
      ]) {
        final s = queueVisitStatus(_visit(), cashModuleOn: true, day: day);
        expect(s.refund, VisitRefund.unknown, reason: '${day.gap}');
        expect(queueMoneyDetail(s, gap: day.gap), contains('не проверены'));
        // «см. кассу» — только той роли, которой «Касса» открывается
        // (повторная проверка 4б): роли без кассы — словами журнала.
        if (day.gap == QueueMoneyGap.noAccess) {
          expect(
            queueMoneyDetail(s, gap: day.gap),
            'Возвраты не проверены — касса вашей роли не видна',
          );
        } else {
          expect(
            queueMoneyDetail(s, gap: day.gap),
            contains('см. кассу'),
            reason: '${day.gap}',
          );
        }
      }
    });
    test('без «Кассы» и бесплатно — о деньгах не говорит', () {
      final s1 = queueVisitStatus(
        _visit(),
        cashModuleOn: false,
        day: const QueueDayPayments.unknown(QueueMoneyGap.noAccess),
      );
      expect(s1.refund, VisitRefund.notApplicable);
      final s2 = queueVisitStatus(
        _visit(price: null),
        cashModuleOn: true,
        day: const QueueDayPayments.unknown(QueueMoneyGap.noAccess),
      );
      expect(s2.refund, VisitRefund.notApplicable);
      expect(queueMoneyDetail(s2), isNull);
    });
  });

  group('плитка', () {
    Future<void> pump(WidgetTester tester, Visit v, QueueDayPayments day) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VisitTile(
                visit: v,
                money: queueVisitStatus(v, cashModuleOn: true, day: day),
              ),
            ),
          ),
        );

    testWidgets('оплачено без возвратов — «Оплачено», как было', (
      tester,
    ) async {
      await pump(tester, _visit(), _known([_pay()]));
      expect(find.text('Оплачено'), findsOneWidget);
      expect(find.byKey(const Key('visit-tile-money-note')), findsNothing);
    });

    testWidgets('частично возвращено — «Возвращено частично», не «Оплачено»', (
      tester,
    ) async {
      await pump(tester, _visit(), _known([_pay(refunded: 300)]));
      expect(find.text('Возвращено частично'), findsOneWidget);
      expect(find.text('Оплачено'), findsNothing);
    });

    testWidgets('полностью возвращено — «Возвращено»', (tester) async {
      await pump(tester, _visit(), _known([_pay(refunded: 800)]));
      expect(find.text('Возвращено'), findsOneWidget);
      expect(find.text('Оплачено'), findsNothing);
    });

    // Ревью фазы 4б: деньги не проверены — стадия «оплачено» остаётся (как
    // «Оплачен?» в журнале), а не подменяется на «Оплата: см. кассу». Та
    // подпись у «Регистратора» без payments.read стояла на КАЖДОЙ оплаченной
    // плитке (и у Ресепшена — на секунды загрузки) и читалась как «отправьте
    // пациента в кассу», хотя приём оплачен: известен статус и payment_id.
    // Не проверены только ВОЗВРАТЫ — это и сказано строкой под значком
    // тому, кто может открыть «Кассу».
    //
    // Повторная проверка 4б: и строка «возвраты не проверены — см. кассу»
    // у «Регистратора» стояла под каждой оплаченной плиткой весь день,
    // отправляя на экран, которого у роли нет. Теперь у роли без кассы
    // (noAccess) — только «Оплачено?» тоном журнала; у роли с кассой на
    // время загрузки, сбоя и ответа из кэша строка остаётся.
    for (final gap in QueueMoneyGap.values) {
      final withNote = gap != QueueMoneyGap.noAccess;
      final note = withNote ? 'со строкой' : 'БЕЗ строки';
      testWidgets('неизвестно (${gap.name}) — «Оплачено?» тоном журнала, '
          '$note «возвраты не проверены — см. кассу»', (tester) async {
        final day = QueueDayPayments.unknown(gap);
        await pump(tester, _visit(), day);
        expect(find.text('Оплачено?'), findsOneWidget);
        expect(find.text('Оплачено'), findsNothing);
        expect(find.text('Оплата: см. кассу'), findsNothing);
        expect(
          find.byKey(const Key('visit-tile-money-note')),
          withNote ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(kQueueMoneyUnknown),
          withNote ? findsOneWidget : findsNothing,
        );
        expect(kQueueMoneyUnknown, contains('возвраты не проверены'));
        final badge = tester.widget<StatusBadge>(find.byType(StatusBadge));
        // Тон — тот же, каким журнал посещений рисует «Оплачен?» этого
        // посещения (сейчас warning; меняется журнал — меняется и плитка).
        final journal = queueVisitStatus(
          _visit(),
          cashModuleOn: true,
          day: day,
        );
        expect(badge.kind, journal.kind);
        expect(badge.kind, BadgeKind.warning);
      });
    }

    // Строка под значком на телефоне не должна выдавливать имя пациента:
    // столбец значка берёт ширину самого широкого ребёнка (полный прогон
    // нашёл переполнение на 44 px в p7_receipt_reprint_test, 375 px).
    // Строка теперь только у роли с кассой — проверяется на сбое платежей.
    testWidgets('телефон 375 px: «Оплачено?» со строкой — без переполнения', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(
        tester,
        _visit(),
        const QueueDayPayments.unknown(QueueMoneyGap.failed),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(kQueueMoneyUnknown), findsOneWidget);
    });

    testWidgets(
      'платёж не среди сегодняшних — тоже «Оплачено?», не «Оплачено»',
      (tester) async {
        await pump(tester, _visit(), _known([_pay(visit: 'другое')]));
        expect(find.text('Оплачено?'), findsOneWidget);
        expect(find.text(kQueueMoneyUnknown), findsOneWidget);
      },
    );

    // Повторная проверка 4б: завершённый платный приём с непроверенными
    // возвратами писался «Завершён» без вопроса — то же утверждение
    // «возвратов нет», что и «Оплачено». Журнал о нём же — «Завершён?».
    for (final gap in QueueMoneyGap.values) {
      final withNote = gap != QueueMoneyGap.noAccess;
      final note = withNote ? 'со строкой' : 'БЕЗ строки';
      testWidgets('завершённый, возвраты не проверены (${gap.name}) — '
          '«Завершён?» тоном журнала, $note «возвраты не проверены — см. '
          'кассу»', (tester) async {
        final v = _visit(status: kVisitDone);
        final day = QueueDayPayments.unknown(gap);
        await pump(tester, v, day);
        expect(find.text('Завершён?'), findsOneWidget);
        expect(find.text('Завершён'), findsNothing);
        expect(
          find.text(kQueueMoneyUnknown),
          withNote ? findsOneWidget : findsNothing,
        );
        final badge = tester.widget<StatusBadge>(find.byType(StatusBadge));
        final journal = queueVisitStatus(v, cashModuleOn: true, day: day);
        expect(journal.shortLabel, 'Завершён?');
        expect(badge.kind, journal.kind);
      });
    }

    testWidgets('завершённый, платёж не среди сегодняшних — тоже «Завершён?»', (
      tester,
    ) async {
      await pump(
        tester,
        _visit(status: kVisitDone),
        _known([_pay(visit: 'другое')]),
      );
      expect(find.text('Завершён?'), findsOneWidget);
      expect(find.text(kQueueMoneyUnknown), findsOneWidget);
    });

    testWidgets('завершённый без возвратов — «Завершён», как было', (
      tester,
    ) async {
      await pump(tester, _visit(status: kVisitDone), _known([_pay()]));
      expect(find.text('Завершён'), findsOneWidget);
      expect(find.text('Завершён?'), findsNothing);
      expect(find.byKey(const Key('visit-tile-money-note')), findsNothing);
      final badge = tester.widget<StatusBadge>(find.byType(StatusBadge));
      expect(badge.kind, BadgeKind.success);
    });

    testWidgets('без сведений о деньгах (money == null) — прежняя плитка', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: VisitTile(visit: _visit())),
        ),
      );
      expect(find.text('Оплачено'), findsOneWidget);
    });
  });

  test('сторож: очередь Регистратуры передаёт плитке деньги дня', () {
    final src = File(
      'lib/features/reception/presentation/reception_screen.dart',
    ).readAsStringSync();
    final tile = src.indexOf('VisitTile(');
    expect(tile, isNonNegative);
    final end = src.indexOf('onPay:', tile);
    final args = src.substring(tile, end);
    expect(args, contains('money: queueVisitStatus('));
    expect(args, contains('day: dayPayments'));
    // Одна подписка на всю очередь, и только с правом кассы.
    final day = src.indexOf('QueueDayPayments _queueDayPayments(');
    expect(day, isNonNegative);
    // Файл с CRLF: конец метода ищем по следующему doc-комментарию.
    final body = src.substring(
      day,
      src.indexOf('/// Плитка приёма и под ней', day),
    );
    expect(body, contains("can('payments.read')"));
    expect(body, contains('todayPaymentsLiveProvider'));
  });

  // Ревью фазы 4б: платежи дня плиток — autoDispose-подписка, которую
  // держит открытая Регистратура. Её не пересоздавали ни полночь
  // (DayRolloverGuard сбрасывает только kClinicScopedProviders), ни кнопка
  // «Обновить» очереди (она сбрасывала одни приёмы). Наутро после ночи с
  // открытым экраном каждая оплаченная сегодня плитка «Цадмир» говорила
  // «не проверено» с ложной причиной «платёж не среди сегодняшних», а
  // упавшую подписку («платежи дня не загрузились») не повторить, не уйдя
  // с экрана.
  group('платежи дня очереди переподписываются', () {
    useClinicScope();

    final paid = Visit(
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
      paymentId: 'p1',
    );

    Future<int Function()> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var subscriptions = 0;
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: testClinic(),
          visits: FakeVisits(),
          payments: FakePayments(),
          prefill: null,
          queue: <Visit>[paid],
          extraOverrides: <Override>[
            todayPaymentsLiveProvider.overrideWith((ref) {
              subscriptions++;
              return Stream<TodayPaymentsSnapshot>.value(
                TodayPaymentsSnapshot(<Payment>[
                  _pay(visit: 'v-paid'),
                ], fromCache: false),
              );
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Оплачено'), findsOneWidget);
      return () => subscriptions;
    }

    testWidgets('«Обновить» над очередью пересоздаёт и платежи дня', (
      tester,
    ) async {
      final subs = await open(tester);
      expect(subs(), 1);
      await tester.tap(find.byKey(const Key('reception-queue-refresh')));
      await tester.pumpAndSettle();
      expect(subs(), 2);
    });

    testWidgets('сброс полуночи (invalidateClinicScoped) пересоздаёт платежи '
        'дня открытой Регистратуры', (tester) async {
      final subs = await open(tester);
      expect(subs(), 1);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReceptionScreen)),
      );
      invalidateClinicScoped(container.invalidate);
      await tester.pumpAndSettle();
      expect(subs(), 2);
    });
  });
}
