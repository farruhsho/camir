import 'package:cadmir/core/auth/module_access.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/core/storage/workstation_prefs.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/payment_receipt_dialog.dart';
import 'package:cadmir/features/payments/presentation/receipt_print.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p7_receipt_fakes.dart';

// Исполнитель P, волна 7: окно «Чек» после оплаты.
//
// Было: окно только показывало чек на экране, а у наличных и карты всегда
// спрашивало «Номер чека ККМ» — и в клинике, где ККМ нет вовсе. Стало:
// главная кнопка «Печать чека» (Enter), автопечать по настройке рабочего
// места, поле ККМ — только при модуле «ККМ».

class _FakeAuth extends AuthController {
  @override
  AuthState build() => const AuthState(
    AuthStatus.authenticated,
    AuthUser(
      id: 'u1',
      email: 'c@c.kg',
      fullName: 'Иванова Айгуль',
      permissions: <String>['payments.read', 'payments.create'],
    ),
  );
}

class _FakePayments implements PaymentsRepository {
  _FakePayments({this.server});

  final attached = <(String, String)>[];

  /// Платёж «на сервере» для повторной печати (`null` — не найден).
  final Payment? server;
  final reads = <(String, bool)>[];

  @override
  Future<Payment?> byId(String id, {bool fromServer = false}) async {
    reads.add((id, fromServer));
    return server;
  }

  @override
  Future<void> attachFiscalNumber(String id, String number) async {
    attached.add((id, number));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _cash = Payment(
  id: 'pay-000123',
  patientName: 'Асанова Айгуль',
  items: const <PaymentItem>[PaymentItem(service: 'Приём', price: 1500)],
  total: 1500,
  method: kPayCash,
  status: kPayPaid,
  day: '2026-12-03',
  createdBy: 'u1',
  createdAt: DateTime.utc(2026, 12, 3, 8, 35),
);

Future<FakeReceiptPrinter> _open(
  WidgetTester tester, {
  required bool kkm,
  bool afterPayment = true,
  Map<String, Object> prefs = const <String, Object>{},
  WorkstationPrefs? store,
  FakeReceiptPrinter? printer,
  _FakePayments? payments,
  Payment? payment,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = printer ?? FakeReceiptPrinter();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_FakeAuth.new),
        kkmEnabledProvider.overrideWithValue(kkm),
        pdfBrandProvider.overrideWithValue(PdfBrand.fallback),
        receiptPrinterProvider.overrideWithValue(p),
        workstationPrefsProvider.overrideWithValue(store ?? WorkstationPrefs()),
        paymentsRepositoryProvider.overrideWithValue(
          payments ?? _FakePayments(),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPaymentReceipt(
                context,
                payment ?? _cash,
                afterPayment: afterPayment,
              ),
              child: const Text('открыть'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('открыть'));
  await tester.pumpAndSettle();
  expect(find.text('Чек'), findsOneWidget);
  return p;
}

Finder _btn(String text) => find.ancestor(
  of: find.text(text),
  matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
);

void main() {
  group('модуль ККМ выключен', () {
    testWidgets(
      'нет поля ККМ и ни слова о ККМ; главная кнопка — «Печать чека»',
      (tester) async {
        final printer = await _open(tester, kkm: false);
        expect(find.byType(TextField), findsNothing);
        expect(find.textContaining('ККМ'), findsNothing);
        expect(find.text('Позже'), findsNothing);
        expect(_btn('Печать чека'), findsOneWidget);
        // Автопечать по умолчанию выключена — само ничего не печатается.
        expect(printer.docs, isEmpty);

        await tester.tap(_btn('Печать чека'));
        await tester.pumpAndSettle();
        expect(printer.docs, hasLength(1));
        final d = printer.docs.single;
        expect(d.paymentId, 'pay-000123');
        expect(d.kkmOn, isFalse);
        expect(d.cashier, 'Иванова Айгуль');
        // Умолчания рабочего места: лента 80 мм, одна копия.
        expect(printer.settings.single, ReceiptPrintSettings.defaults);
        expect(find.text(kReceiptSentMessage), findsOneWidget);
        // После печати главное — «Готово», печать — ещё раз по кнопке.
        expect(_btn('Готово'), findsOneWidget);
        expect(_btn('Печать ещё раз'), findsOneWidget);
        expect(find.textContaining('ККМ'), findsNothing);
      },
    );

    testWidgets('Enter — печать, второй Enter — «Готово» закрывает окно', (
      tester,
    ) async {
      final printer = await _open(tester, kkm: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(printer.docs, hasLength(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Чек'), findsNothing);
      expect(printer.docs, hasLength(1));
    });

    testWidgets('сбой печати — словами в окне, окно не закрывается', (
      tester,
    ) async {
      final printer = await _open(
        tester,
        kkm: false,
        printer: FakeReceiptPrinter(error: Exception('принтер не отвечает')),
      );
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(printer.docs, hasLength(1));
      expect(find.textContaining('Чек не напечатан'), findsOneWidget);
      expect(_btn('Печать чека'), findsOneWidget);
    });

    testWidgets('печать отменена в окне печати — так и сказано', (
      tester,
    ) async {
      await _open(
        tester,
        kkm: false,
        printer: FakeReceiptPrinter(result: false),
      );
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(find.text(kReceiptCancelledMessage), findsOneWidget);
    });
  });

  group('автопечать', () {
    const auto = <String, Object>{
      'ws_receipt_auto_print': true,
      'ws_receipt_paper': 'roll58',
      'ws_receipt_copies': 2,
    };

    testWidgets('включена — чек печатается сам при открытии после оплаты', (
      tester,
    ) async {
      final printer = await _open(tester, kkm: false, prefs: auto);
      expect(printer.docs, hasLength(1));
      expect(
        printer.settings.single,
        const ReceiptPrintSettings(
          paper: ReceiptPaper.roll58,
          autoPrint: true,
          copies: 2,
        ),
      );
      expect(find.text(kReceiptSentMessage), findsOneWidget);
      expect(_btn('Готово'), findsOneWidget);
    });

    testWidgets(
      'окно не после оплаты (привязка из реестра ККМ) — не печатает',
      (tester) async {
        final printer = await _open(
          tester,
          kkm: true,
          prefs: auto,
          afterPayment: false,
        );
        expect(printer.docs, isEmpty);
      },
    );

    testWidgets('хранилище недоступно — умолчание «по кнопке», окно работает', (
      tester,
    ) async {
      final printer = await _open(
        tester,
        kkm: false,
        store: WorkstationPrefs(
          open: () async => throw Exception('localStorage запрещён'),
        ),
      );
      expect(printer.docs, isEmpty);
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(printer.settings.single, ReceiptPrintSettings.defaults);
    });
  });

  group('зеркало: модуль ККМ включён — всё прежнее на месте', () {
    testWidgets('поле номера ККМ, «Позже», «Привязать и закрыть» и печать', (
      tester,
    ) async {
      final payments = _FakePayments();
      final printer = await _open(tester, kkm: true, payments: payments);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Номер чека ККМ'), findsOneWidget);
      expect(_btn('Позже'), findsOneWidget);
      expect(_btn('Привязать и закрыть'), findsOneWidget);
      expect(_btn('Печать чека'), findsOneWidget);

      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(printer.docs.single.kkmOn, isTrue);
      // Поле номера на месте и после печати.
      await tester.enterText(find.byType(TextField), '000123');
      await tester.pump();
      await tester.tap(_btn('Привязать и закрыть'));
      await tester.pumpAndSettle();
      expect(payments.attached, <(String, String)>[('pay-000123', '000123')]);
      expect(find.text('Чек № 000123 привязан'), findsOneWidget);
    });

    testWidgets('перевод — поля нет (ККМ не нужна), печать главной кнопкой', (
      tester,
    ) async {
      final transfer = Payment(
        id: 'pay-t',
        patientName: 'Асанова',
        items: const <PaymentItem>[PaymentItem(service: 'Приём', price: 900)],
        total: 900,
        method: kPayTransfer,
        status: kPayPaid,
        day: '2026-12-03',
      );
      final printer = await _open(tester, kkm: true, payment: transfer);
      expect(find.byType(TextField), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(printer.docs.single.paymentId, 'pay-t');
    });
  });

  group('настройки «Печать чеков» из окна «Чек»', () {
    testWidgets('выбор 58 мм сохраняется; пробная печать — ОБРАЗЕЦ', (
      tester,
    ) async {
      final printer = await _open(tester, kkm: false);
      await tester.tap(
        find.byTooltip('Настройки печати чеков на этом компьютере'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Печать чеков'), findsOneWidget);
      expect(find.textContaining('ККМ'), findsNothing);
      // Умолчания: лента 80 мм, 1 копия, автопечать выключена.
      ChoiceChip chip(String key) =>
          tester.widget<ChoiceChip>(find.byKey(Key(key)));
      expect(chip('receipt-paper-roll80').selected, isTrue);
      expect(chip('receipt-copies-1').selected, isTrue);
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('receipt-auto-print')))
            .value,
        isFalse,
      );

      await tester.tap(find.byKey(const Key('receipt-paper-roll58')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('receipt-auto-print')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('receipt-auto-print')));
      await tester.pumpAndSettle();
      final stored = await SharedPreferences.getInstance();
      expect(stored.getString('ws_receipt_paper'), 'roll58');
      expect(stored.getBool('ws_receipt_auto_print'), isTrue);

      await tester.tap(find.byKey(const Key('receipt-test-print')));
      await tester.pumpAndSettle();
      expect(printer.docs.single.sample, isTrue);
      expect(printer.settings.single.paper, ReceiptPaper.roll58);
      expect(find.text('Образец отправлен на печать'), findsOneWidget);
    });

    testWidgets('хранилище не пишет — сказано словами, выбор действует', (
      tester,
    ) async {
      final store = WorkstationPrefs(
        open: () async => throw Exception('нет доступа'),
      );
      final printer = await _open(tester, kkm: false, store: store);
      await tester.tap(
        find.byTooltip('Настройки печати чеков на этом компьютере'),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('receipt-settings-storage')), findsOneWidget);
      await tester.tap(find.byKey(const Key('receipt-paper-a4')));
      await tester.pumpAndSettle();
      expect(find.textContaining('до перезагрузки страницы'), findsOneWidget);
      await tester.tap(_btn('Готово'));
      await tester.pumpAndSettle();
      // Окно настроек открыли снова: на экране — несохранённый выбор (A4), и
      // сказано именно это, а не «показаны стандартные: лента 80 мм».
      await tester.tap(
        find.byTooltip('Настройки печати чеков на этом компьютере'),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('до перезагрузки страницы'), findsOneWidget);
      expect(find.textContaining('показаны стандартные'), findsNothing);
      await tester.tap(_btn('Готово'));
      await tester.pumpAndSettle();
      // Следующий чек в этой вкладке — уже на A4.
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(printer.settings.single.paper, ReceiptPaper.a4);
    });
  });

  group('повторная печать — с сервера', () {
    testWidgets('второй чек в окне после оплаты печатается по платежу с '
        'сервера: там уже есть возврат', (tester) async {
      final payments = _FakePayments(
        server: Payment(
          id: _cash.id,
          patientName: _cash.patientName,
          items: _cash.items,
          total: _cash.total,
          method: _cash.method,
          status: kPayPaid,
          day: _cash.day,
          createdBy: 'u1',
          createdAt: _cash.createdAt,
          refundedAmount: 500,
        ),
      );
      final printer = await _open(tester, kkm: false, payments: payments);
      // Первый чек — сразу после оплаты, по платежу на руках.
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(payments.reads, isEmpty);
      expect(printer.docs.single.refundState, isNull);
      // Ещё раз — платёж перечитан с сервера, на чеке пометка возврата.
      await tester.tap(find.text('Печать ещё раз'));
      await tester.pumpAndSettle();
      expect(payments.reads, [(_cash.id, true)]);
      expect(printer.docs, hasLength(2));
      expect(printer.docs.last.refundState, isNotNull);
    });

    testWidgets('окно не после оплаты (реестр ККМ) — печать по платежу с '
        'сервера', (tester) async {
      final payments = _FakePayments(server: _cash);
      final printer = await _open(
        tester,
        kkm: true,
        afterPayment: false,
        payments: payments,
      );
      await tester.tap(_btn('Печать чека'));
      await tester.pumpAndSettle();
      expect(payments.reads, [(_cash.id, true)]);
      expect(printer.docs, hasLength(1));
    });
  });
}
