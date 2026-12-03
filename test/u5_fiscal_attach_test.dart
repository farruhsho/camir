import 'dart:io';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/payments/data/payments_repository.dart';
import 'package:cadmir/features/payments/domain/fiscal.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/presentation/payment_receipt_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель U, волна 5, RV-CASHIER-4. Привязка номера чека ККМ читала
// платёж из кэша и писала прямым update() без таймаута: без связи Future не
// завершался никогда, окно «Чек» крутилось — обе кнопки неактивны, ни слова
// о связи, а в регистратуре вся очередь без «Оплатить», пока окно не
// закроют щелчком мимо.

class _FakePayments implements PaymentsRepository {
  _FakePayments(this.result);

  /// Что делает привязка: `null` — успех, иначе бросает это.
  final Object? result;
  final attached = <(String, String)>[];

  @override
  Future<void> attachFiscalNumber(String id, String number) async {
    attached.add((id, number));
    final r = result;
    if (r != null) throw r;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _payment = Payment(
  id: 'p1',
  patientName: 'Иванов',
  items: <PaymentItem>[PaymentItem(service: 'Приём', price: 1500)],
  total: 1500,
  method: kPayCash,
  status: kPayPaid,
  day: '2026-12-03',
);

Future<void> _open(WidgetTester tester, _FakePayments fake) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [paymentsRepositoryProvider.overrideWithValue(fake)],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPaymentReceipt(context, _payment),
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
  await tester.enterText(find.byType(TextField), '000123');
  await tester.pump();
  await tester.tap(find.text('Привязать и закрыть'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('нет подтверждения сервера — окно закрыто, «в очереди»', (
    tester,
  ) async {
    final fake = _FakePayments(const WriteNotConfirmed('номер чека'));
    await _open(tester, fake);
    expect(fake.attached, <(String, String)>[('p1', '000123')]);
    // Окно закрылось само — не висит с крутилкой и неактивными кнопками.
    expect(find.text('Привязать и закрыть'), findsNothing);
    expect(find.text(kFiscalQueuedMessage), findsOneWidget);
    expect(kFiscalQueuedMessage, contains('повторно не вводите'));
    // Не общий текст про платёж: «НЕ проводите повторно» здесь не о том.
    expect(find.textContaining('НЕ проводите повторно'), findsNothing);
  });

  testWidgets('зеркало: подтверждено — «привязан» и окно закрыто', (
    tester,
  ) async {
    final fake = _FakePayments(null);
    await _open(tester, fake);
    expect(find.text('Привязать и закрыть'), findsNothing);
    expect(find.text('Чек № 000123 привязан'), findsOneWidget);
  });

  testWidgets('нет связи до записи — окно остаётся, номер не теряется', (
    tester,
  ) async {
    final fake = _FakePayments(const PaymentException(kFiscalOfflineMessage));
    await _open(tester, fake);
    expect(find.text('Привязать и закрыть'), findsOneWidget);
    // Текст ЭТОГО окна — с «Позже» (Y6: общий текст репозитория кнопок не
    // называет, снэк Кассы говорит про «Чек ККМ»).
    expect(find.text(kFiscalOfflineReceiptMessage), findsOneWidget);
    expect(kFiscalOfflineReceiptMessage, contains('Нажмите «Позже»'));
    // Кнопки снова доступны: можно нажать «Позже».
    final later = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'Позже'),
    );
    expect(later.onPressed, isNotNull);
    expect(find.text('000123'), findsOneWidget);
  });

  group('сторож: привязка номера — с сервера и с ожиданием подтверждения', () {
    final src = File(
      'lib/features/payments/data/payments_repository.dart',
    ).readAsStringSync();

    String body(String method) {
      final at = src.indexOf(method);
      expect(at, isNonNegative, reason: method);
      final next = src.indexOf('\n  /// ', at);
      return src.substring(at, next < 0 ? src.length : next);
    }

    test('attachFiscalNumber и attachFiscalRefundNumber', () {
      for (final m in <String>[
        'Future<void> attachFiscalNumber(',
        'Future<void> attachFiscalRefundNumber(',
      ]) {
        final b = body(m);
        expect(b, contains('_fiscalTarget(ref)'), reason: m);
        expect(b, contains('_attachFiscal('), reason: m);
        expect(b, isNot(contains('.update(')), reason: m);
        expect(b, isNot(contains('.get()')), reason: m);
      }
    });

    test('чтение — с сервера, запись — updateConfirmed', () {
      final target = body(
        'Future<DocumentSnapshot<Map<String, dynamic>>> '
        '_fiscalTarget(',
      );
      expect(target, contains('Source.server'));
      expect(target, contains('kFiscalOfflineMessage'));
      final write = body('Future<void> _attachFiscal(');
      expect(write, contains('updateConfirmed('));
      expect(write, contains('on WriteNotConfirmed'));
      expect(write, contains('ожидает отправки'));
    });

    test('чек документа возврата — так же', () {
      final s = File(
        'lib/features/payments/data/refunds_repository.dart',
      ).readAsStringSync();
      final at = s.indexOf('Future<void> attachFiscalNumber(');
      expect(at, isNonNegative);
      final b = s.substring(at, s.indexOf('\n  Future<void> _fiscalAudit', at));
      expect(b, contains('ref.get(_server)'));
      expect(b, contains('updateConfirmed('));
      expect(b, contains('kFiscalOfflineMessage'));
      expect(b, isNot(contains('.update(')));
    });
  });
}
