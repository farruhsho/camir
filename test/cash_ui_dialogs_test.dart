import 'dart:async';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/finance/domain/cash_register.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/domain/shift_report.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart'
    show PaymentException;
import 'package:cadmir/features/payments/data/cash_register_repository.dart'
    show ShiftCloseResult;
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/cash_dialogs.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Окна кассы, на которых держатся деньги: закрытие смены (расхождение
/// вживую, обязательное объяснение, ККМ закрытию не мешает, повторное
/// нажатие не проводит дважды), возврат (лимит по способам) и открытие
/// смены (причина при расхождении с пересчётом).

final _shift = CashShift(
  id: 's1',
  day: '2026-12-03',
  openingAmount: 500,
  openedAt: DateTime(2026, 12, 3, 9, 12),
  status: kShiftOpen,
);

const _report = ShiftReport(
  opening: 500,
  income: MethodTotals(amounts: MethodAmounts(cash: 1000, card: 500), count: 2),
  expectedCash: 1460,
  fiscalGapIds: <String>['p2', 'p3'],
);

class _Holder<T> {
  T? value;
  bool closed = false;
}

/// Открывает [dialog] через showDialog и складывает результат в holder.
Future<_Holder<T>> _show<T>(WidgetTester tester, Widget dialog) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = _Holder<T>();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              onPressed: () async {
                h.value = await showDialog<T>(
                  context: ctx,
                  builder: (_) => dialog,
                );
                h.closed = true;
              },
              child: const Text('открыть'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('открыть'));
  await tester.pumpAndSettle();
  return h;
}

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<FilledButton>(find.byKey(key)).onPressed != null;

void main() {
  group('закрытие смены', () {
    testWidgets('сходится — закрывается с ожидаемым, который видел кассир', (
      tester,
    ) async {
      final calls = <(num, String?, num)>[];
      final h = await _show<ShiftCloseResult>(
        tester,
        CashCloseShiftDialog(
          shift: _shift,
          report: _report,
          onClose: (counted, reason, seen) async {
            calls.add((counted, reason, seen));
            return ShiftCloseResult(
              shift: _shift,
              report: _report.withCounted(counted),
              releasedLock: true,
            );
          },
        ),
      );
      // Полный отчёт виден до подтверждения.
      expect(find.text('Ожидаемый остаток наличных'), findsOneWidget);
      expect(find.text('Приход по способам оплаты'), findsOneWidget);
      // Чеки без номера ККМ — сказано, но закрытию не мешают.
      expect(find.text(fiscalGapNote(2)!), findsOneWidget);
      const submit = Key('cash-close-submit');
      expect(_enabled(tester, submit), isFalse);

      await tester.enterText(
        find.byKey(const Key('cash-close-counted')),
        '1460',
      );
      await tester.pump();
      expect(find.byKey(const Key('cash-close-diff')), findsOneWidget);
      expect(find.text('Касса сходится'), findsOneWidget);
      expect(find.byKey(const Key('cash-close-reason')), findsNothing);
      expect(_enabled(tester, submit), isTrue);

      await tester.tap(find.byKey(submit));
      await tester.pumpAndSettle();
      expect(calls, <(num, String?, num)>[(1460, null, 1460)]);
      expect(h.closed, isTrue);
      expect(h.value?.report.difference, 0);
    });

    testWidgets('недостача — без объяснения от 10 символов не закрыть', (
      tester,
    ) async {
      final calls = <(num, String?, num)>[];
      await _show<ShiftCloseResult>(
        tester,
        CashCloseShiftDialog(
          shift: _shift,
          report: _report,
          onClose: (counted, reason, seen) async {
            calls.add((counted, reason, seen));
            return ShiftCloseResult(
              shift: _shift,
              report: _report.withCounted(counted),
              releasedLock: true,
            );
          },
        ),
      );
      const submit = Key('cash-close-submit');
      await tester.enterText(
        find.byKey(const Key('cash-close-counted')),
        '1400',
      );
      await tester.pump();
      expect(find.textContaining('Недостача 60'), findsWidgets);
      expect(find.byKey(const Key('cash-close-reason')), findsOneWidget);
      expect(_enabled(tester, submit), isFalse);

      await tester.enterText(
        find.byKey(const Key('cash-close-reason')),
        'сдача',
      );
      await tester.pump();
      expect(_enabled(tester, submit), isFalse);

      await tester.enterText(
        find.byKey(const Key('cash-close-reason')),
        'выдана лишняя сдача пациенту',
      );
      await tester.pump();
      expect(_enabled(tester, submit), isTrue);
      await tester.tap(find.byKey(submit));
      await tester.pumpAndSettle();
      expect(calls.single.$1, 1400);
      expect(calls.single.$2, 'выдана лишняя сдача пациенту');
      expect(calls.single.$3, 1460);
    });

    testWidgets('отказ слоя данных — в окне; «Пересчитать отчёт» обновляет', (
      tester,
    ) async {
      final h = await _show<ShiftCloseResult>(
        tester,
        CashCloseShiftDialog(
          shift: _shift,
          report: _report,
          onReload: () async =>
              const ShiftReport(opening: 500, expectedCash: 1500),
          onClose: (counted, reason, seen) async =>
              throw const PaymentException(
                'Пока шёл пересчёт, в смене появились операции.',
              ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('cash-close-counted')),
        '1460',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('cash-close-submit')));
      await tester.pumpAndSettle();
      // Окно осталось, введённое не потеряно, причина названа.
      expect(h.closed, isFalse);
      expect(
        find.text('Пока шёл пересчёт, в смене появились операции.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Пересчитать отчёт'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Ожидается ${cashMoney(1500)}'),
        findsOneWidget,
      );
      // Пересчёт 1460 против нового ожидания 1500 — недостача.
      expect(find.textContaining('Недостача 40'), findsWidgets);
    });

    testWidgets('двойное нажатие не закрывает смену дважды', (tester) async {
      var calls = 0;
      final gate = Completer<ShiftCloseResult>();
      await _show<ShiftCloseResult>(
        tester,
        CashCloseShiftDialog(
          shift: _shift,
          report: _report,
          onClose: (counted, reason, seen) {
            calls++;
            return gate.future;
          },
        ),
      );
      const submit = Key('cash-close-submit');
      await tester.enterText(
        find.byKey(const Key('cash-close-counted')),
        '1460',
      );
      await tester.pump();
      await tester.tap(find.byKey(submit));
      await tester.pump();
      expect(_enabled(tester, submit), isFalse);
      await tester.tap(find.byKey(submit), warnIfMissed: false);
      await tester.pump();
      expect(calls, 1);
      gate.complete(
        ShiftCloseResult(
          shift: _shift,
          report: _report.withCounted(1460),
          releasedLock: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('нет связи — запись в очереди, повторить нельзя', (
      tester,
    ) async {
      var calls = 0;
      await _show<ShiftCloseResult>(
        tester,
        CashCloseShiftDialog(
          shift: _shift,
          report: _report,
          onClose: (counted, reason, seen) async {
            calls++;
            throw const WriteNotConfirmed('закрытие смены');
          },
        ),
      );
      const submit = Key('cash-close-submit');
      await tester.enterText(
        find.byKey(const Key('cash-close-counted')),
        '1460',
      );
      await tester.pump();
      await tester.tap(find.byKey(submit));
      await tester.pumpAndSettle();
      expect(find.textContaining('НЕ проводите повторно'), findsOneWidget);
      expect(find.text('Ожидает связи'), findsOneWidget);
      expect(_enabled(tester, submit), isFalse);
      expect(calls, 1);
    });
  });

  group('возврат', () {
    final mixed = Payment(
      id: 'm1',
      patientName: 'Иванова Анна',
      items: const <PaymentItem>[PaymentItem(service: 'Фиброскан', price: 500)],
      total: 500,
      method: kPayMixed,
      splits: const <String, num>{kPayCash: 300, kPayCard: 200},
      status: kPayPaid,
      day: '2026-12-03',
      refundedAmount: 0,
    );

    testWidgets('наличными не больше наличной части; частичный проходит', (
      tester,
    ) async {
      final calls = <MethodAmounts>[];
      await _show<PaymentRefund>(
        tester,
        CashRefundForm(
          payment: mixed,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(mixed, const <PaymentRefund>[]),
          onRefund: (amounts, reason, override) async {
            calls.add(amounts);
            return PaymentRefund(
              id: 'r1',
              paymentId: 'm1',
              amount: amounts.total,
              amounts: amounts,
              reason: reason,
              refundDay: '2026-12-03',
            );
          },
        ),
      );
      const submit = Key('cash-refund-submit');
      // Поля — только способами, которыми платили.
      expect(find.byKey(const Key('cash-refund-cash')), findsOneWidget);
      expect(find.byKey(const Key('cash-refund-card')), findsOneWidget);
      expect(find.byKey(const Key('cash-refund-transfer')), findsNothing);

      await tester.enterText(find.byKey(const Key('cash-refund-cash')), '400');
      await tester.enterText(
        find.byKey(const Key('cash-refund-reason')),
        'Отказ пациента',
      );
      await tester.pump();
      expect(find.byKey(const Key('cash-refund-error')), findsOneWidget);
      expect(_enabled(tester, submit), isFalse);

      await tester.enterText(find.byKey(const Key('cash-refund-cash')), '300');
      await tester.pump();
      expect(find.byKey(const Key('cash-refund-error')), findsNothing);
      expect(find.text('Частичный возврат'), findsOneWidget);
      expect(_enabled(tester, submit), isTrue);
      await tester.tap(find.byKey(submit));
      await tester.pumpAndSettle();
      expect(calls, <MethodAmounts>[const MethodAmounts(cash: 300)]);
    });

    testWidgets('«Весь остаток» — полный возврат по способам', (tester) async {
      await _show<PaymentRefund>(
        tester,
        CashRefundForm(
          payment: mixed,
          previous: const <PaymentRefund>[],
          left: refundableByMethod(mixed, const <PaymentRefund>[]),
          onRefund: (a, r, o) async => throw UnimplementedError(),
        ),
      );
      await tester.tap(find.text('Весь остаток'));
      await tester.pump();
      expect(find.text('Полный возврат'), findsOneWidget);
    });

    testWidgets('разбивка остатка неизвестна — возврат не оформляется', (
      tester,
    ) async {
      await _show<PaymentRefund>(
        tester,
        CashRefundForm(
          payment: mixed,
          previous: const <PaymentRefund>[],
          left: null,
          onRefund: (a, r, o) async => throw UnimplementedError(),
        ),
      );
      expect(find.text(kRefundBreakdownUnknown), findsOneWidget);
      expect(_enabled(tester, const Key('cash-refund-submit')), isFalse);
    });
  });

  group('открытие смены', () {
    testWidgets('предзаполнено пересчётом; расхождение — причина от 10', (
      tester,
    ) async {
      final calls = <(num, String?)>[];
      await _show<CashShift>(
        tester,
        CashOpenShiftDialog(
          register: const CashRegister(
            id: 'c1__main',
            clinicId: 'c1',
            name: 'Основная касса',
            lastCounted: 1000,
          ),
          onOpen: (opening, reason) async {
            calls.add((opening, reason));
            return _shift;
          },
        ),
      );
      final field = tester.widget<TextField>(
        find.byKey(const Key('cash-open-amount')),
      );
      expect(field.controller!.text, '1000');
      expect(find.byKey(const Key('cash-open-reason')), findsNothing);

      await tester.enterText(find.byKey(const Key('cash-open-amount')), '900');
      await tester.pump();
      expect(find.byKey(const Key('cash-open-reason')), findsOneWidget);
      final submit = find.widgetWithText(FilledButton, 'Открыть смену');
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);

      await tester.enterText(
        find.byKey(const Key('cash-open-reason')),
        'инкассация вечером',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(calls, <(num, String?)>[(900, 'инкассация вечером')]);
    });
  });
}
