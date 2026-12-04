// Интеграция фазы 4б «Ибн Сина»: выключатели, на которых держится то, что
// у «Цадмир (основная)» касса НЕ изменилась.
//
// Проверка поломкой у верификаторов фазы показала два выключателя, которые
// не держал ни один тест:
//  * `lineRefundOn` (окно возврата по строкам, K1): `&&` → `||` — и 239
//    тестов оставались зелёными, а у «Цадмир» каждый платёж из нескольких
//    строк предлагал бы выбор строк, который правила отвергают
//    (`refundItemsOk` требует lab_reception) — кассир читал бы «Недостаточно
//    прав» вместо возврата;
//  * `persist: _multiOn` контроллера оплаты Регистратуры (K6): `() => true`
//    — и «Цадмир» молча начинала писать попытки оплаты в хранилище рабочего
//    места, без баннера, который их показывает.
// Каждый тест ниже краснеет на своей поломке (проверено при интеграции).

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/payments/domain/receipt.dart';
import 'package:cadmir/features/payments/presentation/cash_refund_action.dart';
import 'package:cadmir/features/payments/presentation/cash_ui_logic.dart';
import 'package:cadmir/features/payments/presentation/receipt_pdf.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

const _key = 'pay_attempts_pending_v1';

Payment _payment({int lines = 2}) => Payment(
  id: 'pay1',
  patientName: 'Асанова Айгуль',
  visitId: 'v1',
  items: <PaymentItem>[
    for (var i = 0; i < lines; i++)
      PaymentItem(service: 'Анализ $i', price: 100, serviceId: 's$i'),
  ],
  total: 100 * lines,
  method: kPayCash,
  status: kPayPaid,
  day: kToday,
);

Clinic _ibn({String id = kClinicId}) =>
    testClinic(id: id, modules: kAllModules.toSet());

/// Что ответит `lineRefundOn` для платежа [p] при клинике [clinic] сессии.
Future<bool> _lineRefundOn(
  WidgetTester tester,
  Clinic? clinic,
  Payment p,
) async {
  bool? out;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(clinic),
        ),
      ],
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            // Документ клиники читается подпиской: ждём его, как окно
            // возврата открывается уже на загруженной «Кассе».
            ref.watch(currentClinicProvider);
            out = lineRefundOn(ref, p);
            return const SizedBox();
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return out!;
}

void main() {
  group('K1: возврат по строкам — только клиника сессии с lab_reception', () {
    setUp(() => ClinicScope.current = kClinicId);
    tearDown(ClinicScope.clear);

    testWidgets('«Цадмир» (без lab_reception) — окно возврата прежнее', (
      tester,
    ) async {
      expect(await _lineRefundOn(tester, testClinic(), _payment()), isFalse);
    });

    testWidgets('документ клиники неизвестен — закрыто', (tester) async {
      expect(await _lineRefundOn(tester, null, _payment()), isFalse);
    });

    testWidgets('документ ЧУЖОЙ клиники (не сессии) — закрыто', (tester) async {
      expect(
        await _lineRefundOn(tester, _ibn(id: 'other'), _payment()),
        isFalse,
      );
    });

    testWidgets('«Ибн Сина»: платёж из одной строки — суммой, как раньше', (
      tester,
    ) async {
      expect(await _lineRefundOn(tester, _ibn(), _payment(lines: 1)), isFalse);
    });

    testWidgets('«Ибн Сина», платёж из нескольких строк — по строкам', (
      tester,
    ) async {
      expect(await _lineRefundOn(tester, _ibn(), _payment()), isTrue);
    });
  });

  group('K6: попытки оплаты в хранилище — только у lab_reception', () {
    setUpAll(loadRealFonts);
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    const awaiting = Visit(
      id: 'v-q',
      patientId: 'pat1',
      mrn: '000777',
      patientName: 'Асанова Айгуль',
      birthYear: 1980,
      serviceId: 'svc-fib',
      serviceName: 'Фиброскан',
      servicePrice: 2500,
      status: kVisitAwaitingPayment,
      queueNumber: 5,
      day: '2026-12-03',
      registerId: 'reg1',
    );

    /// Оплата с плитки, которая ушла в очередь без связи (сервер не
    /// подтвердил): у клиники с lab_reception попытка остаётся в хранилище
    /// (перезагрузка не начнёт новую), у «Цадмир» — только в памяти экрана.
    Future<List<String>?> payQueued(WidgetTester tester, Clinic clinic) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        receptionApp(
          user: kRegistrarWithPay,
          clinic: clinic,
          visits: FakeVisits(),
          payments: FakePayments(error: const WriteNotConfirmed('платёж')),
          prefill: null,
          queue: const <Visit>[awaiting],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Оплатить'));
      await tester.pumpAndSettle();
      expect(find.text('Оплата приёма'), findsOneWidget);
      await tester.tap(find.byKey(const Key('visit-pay-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Оплата не подтверждена'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.get(_key);
      if (raw == null) return null;
      return raw is List ? raw.cast<String>() : <String>[raw.toString()];
    }

    testWidgets('«Цадмир»: оплата без ответа сервера хранилище не трогает', (
      tester,
    ) async {
      expect(await payQueued(tester, testClinic()), isNull);
    });

    testWidgets('«Ибн Сина»: оплата без ответа сервера — попытка в '
        'хранилище (тот же номер после перезагрузки)', (tester) async {
      final saved = await payQueued(tester, _ibn());
      expect(saved, isNotNull);
      expect(saved!.join(), contains('p-attempt-1'));
    });
  });

  // K2: оплата части посещения узнаётся по пометке платежа. Чек печатает
  // её (пациент уносит чек на часть — без строки он выглядел бы оплатой
  // целиком), окно возврата говорит, что долг остаётся. Примечание обычного
  // платежа «Кассы» (оно бывает у «Цадмир») на чек по-прежнему не попадает.
  group('K2: остаток в долг — на чеке и в окне возврата', () {
    Payment paid({String? visitId = 'v1', String? note}) => Payment(
      id: 'pay1',
      patientName: 'Асанова Айгуль',
      visitId: visitId,
      items: const <PaymentItem>[
        PaymentItem(service: 'ОАК', price: 350, serviceId: 'oak'),
      ],
      total: 350,
      method: kPayCash,
      status: kPayPaid,
      day: kToday,
      note: note,
    );

    test('часть посещения: пометка на чеке и слова в окне возврата', () {
      final p = paid(note: visitDebtNote(150));
      expect(p.leftVisitDebt, isTrue);
      final t = receiptText(
        receiptOfPayment(p, kkmOn: false, cashier: 'Кассир'),
        PdfBrand.fallback,
      );
      expect(t.notes.any((n) => n.startsWith(kVisitDebtNotePrefix)), isTrue);
      const access = RefundAccess(RefundButtonState.enabled);
      expect(refundDialogNote(access, p), contains('НЕ гасит'));
    });

    test('«Цадмир»: примечание кассы — не долг; чек и окно прежние', () {
      for (final p in <Payment>[
        paid(note: 'по просьбе пациента'),
        paid(),
        // Пометка без посещения — не оплата части посещения.
        paid(visitId: null, note: visitDebtNote(150)),
      ]) {
        expect(p.leftVisitDebt, isFalse);
        final t = receiptText(
          receiptOfPayment(p, kkmOn: false, cashier: 'Кассир'),
          PdfBrand.fallback,
        );
        expect(t.notes.any((n) => n.startsWith(kVisitDebtNotePrefix)), isFalse);
        const access = RefundAccess(
          RefundButtonState.enabled,
          note: 'прежнее пояснение',
        );
        expect(refundDialogNote(access, p), 'прежнее пояснение');
      }
    });
  });
}
