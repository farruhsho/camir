import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/payments/application/rejected_write.dart';
import 'package:cadmir/features/reception/domain/reception_cash.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель U, волна 5, RV-CASHIER-2. Платёж без связи уходил в очередь, а
// сервер ПОЗЖЕ его отклонял (смену закрыли на другом месте, приём оплатили
// там же): SDK откатывал и платёж, и отметку приёма, а в журнале действий
// оставалось «Проведён платёж (без связи, ожидает отправки)». Отказ шёл
// только в журнал ошибок — без суммы и ФИО. Деньги лежали в ящике без
// документа, приём снова «ждал оплаты», плитка регистратуры так и стояла
// «в очереди». То же — у возврата, внесения и корректировки.

class _Calls {
  final reports = <String>[];
  final audits = <Map<String, Object?>>[];

  Future<void> report(
    Object error, {
    required String module,
    required String operation,
    StackTrace? stack,
  }) async => reports.add(operation);

  Future<void> audit({
    required String module,
    required String entity,
    String? entityId,
    required String action,
    String? summary,
    Map<String, dynamic>? changes,
    String? clinicId,
  }) async => audits.add(<String, Object?>{
    'entity': entity,
    'action': action,
    'summary': summary,
    'changes': changes,
    'clinic_id': clinicId,
  });
}

/// Тело метода [method] в файле [path] — до следующего метода класса.
String _body(String path, String method) {
  final src = File(path).readAsStringSync();
  final at = src.indexOf(method);
  expect(at, isNonNegative, reason: '$method в $path');
  final next = src.indexOf(
    RegExp(r'\n  (Future<|Stream<|static |void |///)'),
    at + method.length,
  );
  return src.substring(at, next < 0 ? src.length : next);
}

void main() {
  group('текст отказа — что делать кассиру', () {
    test('платёж за приём: деньги уже взяты, приём снова ждёт оплаты', () {
      final s = rejectedPaymentSummary(
        patientName: 'Иванов Иван',
        total: 2500,
        methodLabel: 'Наличные',
        visit: true,
      );
      expect(s, contains('НЕ принят сервером'));
      expect(s, contains('Иванов Иван'));
      expect(s, contains('2'));
      expect(s, contains('500'));
      expect(s, contains('Наличные'));
      expect(s, contains('Приём снова ждёт оплаты'));
      expect(s, contains('деньги уже взяты'));
      expect(s, contains('повторно с пациента не брать'));
      expect(s, contains('проведите оплату заново в открытой смене'));
    });

    test('оплата долга и продажа без приёма — свой хвост, без «приёма»', () {
      final debt = rejectedPaymentSummary(
        patientName: 'Петров',
        total: 1000,
        methodLabel: 'Карта',
        invoice: true,
      );
      expect(debt, contains('Долг по счёту не уменьшился'));
      expect(debt, isNot(contains('Приём')));
      final sale = rejectedPaymentSummary(
        patientName: '',
        total: 300,
        methodLabel: 'Наличные',
        overrideReason: 'ККМ на ремонте, смену открыть нельзя',
      );
      expect(sale, contains('Без карты'));
      expect(sale, contains('без смены: ККМ на ремонте'));
      expect(sale, contains('повторно с пациента не брать'));
    });

    test('возврат: деньги выданы, записи нет', () {
      final s = rejectedRefundSummary(
        patientName: 'Сидоров',
        amount: 700,
        reason: 'пациент отказался',
      );
      expect(s, contains('Возврат НЕ принят сервером'));
      expect(s, contains('700'));
      expect(s, contains('пациент отказался'));
      expect(s, contains('уже выданы'));
    });

    test('внесение и корректировка', () {
      final dep = rejectedAdjustmentSummary(
        what: 'Внесение',
        amount: 5000,
        reason: 'размен',
        deposit: true,
      );
      expect(dep, startsWith('Внесение'));
      expect(dep, contains('НЕ принята сервером'));
      expect(dep, contains('Наличные уже в ящике'));
      final cor = rejectedAdjustmentSummary(
        what: 'Корректировка «+»',
        amount: 120,
        reason: 'ошибка способа оплаты',
        methodLabel: 'Карта',
      );
      expect(cor, contains('Карта'));
      expect(cor, contains('оформите её заново'));
      expect(cor, isNot(contains('в ящике')));
    });

    test('регистратура: «УЖЕ взяты», без утверждения «ждёт оплаты»', () {
      final s = receptionPaymentRejectedText(
        queueNumber: 12,
        patientName: 'Иванов',
        amount: 2500,
      );
      expect(s, contains('№ 12'));
      expect(s, contains('Иванов'));
      expect(s, contains('НЕ принята сервером'));
      expect(s, contains('УЖЕ взяты'));
      expect(s, contains('повторно НЕ берите'));
      // Причина отказа точно неизвестна (могли и оплатить на другом месте) —
      // экран просит проверить, а не утверждает.
      expect(s, contains('если он снова «ждёт оплаты»'));
    });
  });

  group('отказ после таймаута доходит до журнала действий', () {
    test('сценарий находки: в очереди → отклонён → запись с суммой', () async {
      final c = _Calls();
      final write = Completer<void>();
      final handler = rejectedMoneyWrite(
        operation: 'create_rejected',
        entity: 'payment',
        clinicId: 'c1',
        summary: rejectedPaymentSummary(
          patientName: 'Иванов',
          total: 2500,
          methodLabel: 'Наличные',
          visit: true,
        ),
        changes: const <String, dynamic>{'visit_id': 'v12', 'amount': 2500},
        report: c.report,
        audit: c.audit,
      );
      await expectLater(
        awaitWriteConfirmed(
          write.future,
          'платёж',
          const Duration(milliseconds: 10),
          handler,
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      expect(c.audits, isEmpty, reason: 'пока сервер молчит — отказа нет');
      write.completeError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.reports, <String>['create_rejected']);
      expect(c.audits, hasLength(1));
      final a = c.audits.single;
      expect(a['action'], kAuditActionRejected);
      expect(a['entity'], 'payment');
      expect(a['clinic_id'], 'c1');
      expect(a['summary'] as String, contains('Приём снова ждёт оплаты'));
      expect((a['changes']! as Map)['visit_id'], 'v12');
    });

    test(
      'зеркало: принятая сервером запись следа отказа не оставляет',
      () async {
        final c = _Calls();
        final handler = rejectedMoneyWrite(
          operation: 'create_rejected',
          entity: 'payment',
          clinicId: 'c1',
          summary: 'не должно попасть в журнал',
          report: c.report,
          audit: c.audit,
        );
        await awaitWriteConfirmed(
          Future<void>.value(),
          'платёж',
          const Duration(seconds: 1),
          handler,
        );
        await Future<void>.delayed(Duration.zero);
        expect(c.reports, isEmpty);
        expect(c.audits, isEmpty);
      },
    );

    test('зеркало: принятая ПОСЛЕ таймаута запись — тоже без отказа', () async {
      final c = _Calls();
      final write = Completer<void>();
      await expectLater(
        awaitWriteConfirmed(
          write.future,
          'платёж',
          const Duration(milliseconds: 10),
          rejectedMoneyWrite(
            operation: 'create_rejected',
            entity: 'payment',
            clinicId: 'c1',
            summary: 'x',
            report: c.report,
            audit: c.audit,
          ),
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      write.complete();
      await Future<void>.delayed(Duration.zero);
      expect(c.audits, isEmpty);
    });
  });

  group('сторож: денежные записи передают обработчик отказа', () {
    // Без сторожа тексты выше остались бы зелёными, а репозиторий снова
    // передавал бы в onRejected один reportError — и отказ опять уходил бы
    // в журнал без суммы и ФИО.
    test('PaymentsRepository.create', () {
      final b = _body(
        'lib/features/payments/data/payments_repository.dart',
        'Future<Payment> create(',
      );
      expect(b, contains('rejectedMoneyWrite('));
      expect(b, contains("operation: 'create_rejected'"));
      expect(b, contains('clinicId: clinic'));
      expect(b, contains('rejectedPaymentSummary('));
      expect(b, contains('onRejectedLater?.call(error)'));
      // Оба коммита (первый и повтор после смены) идут с этим обработчиком.
      expect(b, contains('rejected(lock)'));
      expect(
        b,
        isNot(contains('reportError(')),
        reason: 'голый reportError вместо записи в журнал действий',
      );
    });

    test('RefundsRepository.refund', () {
      final b = _body(
        'lib/features/payments/data/refunds_repository.dart',
        'Future<PaymentRefund> refund(',
      );
      expect(b, contains('rejectedMoneyWrite('));
      expect(b, contains("operation: 'refund_rejected'"));
      expect(b, contains('clinicId: clinic'));
      expect(b, contains('rejectedRefundSummary('));
    });

    test('CashAdjustmentsRepository._create (внесение, корректировка)', () {
      final b = _body(
        'lib/features/payments/data/cash_adjustments_repository.dart',
        'Future<CashAdjustment> _create(',
      );
      expect(b, contains('rejectedMoneyWrite('));
      expect(b, contains("operation: 'adjustment_rejected'"));
      // Клиника — из самого документа, т.е. на момент записи.
      expect(b, contains("doc['clinic_id']"));
      expect(b, contains('clinicId: clinic'));
      expect(b, contains('rejectedAdjustmentSummary('));
    });

    test('регистратура снимает «в очереди», когда пришёл откат', () {
      // С фазы 4б (K3) платёж проводит общий контроллер: он передаёт
      // обработчик отказа репозиторию, экран — свой обработчик контроллеру.
      final ctl = File(
        'lib/features/payments/application/visit_payment_controller.dart',
      ).readAsStringSync();
      final create = ctl.indexOf('await payments.create(');
      expect(create, isNonNegative);
      final createEnd = ctl.indexOf('\n      );', create);
      expect(
        ctl.substring(create, createEnd),
        contains('onRejectedLater?.call(req.total)'),
      );
      final src = File(
        'lib/features/reception/presentation/reception_screen.dart',
      ).readAsStringSync();
      final call = src.indexOf('await _payController.charge(');
      expect(call, isNonNegative);
      final end = src.indexOf(');', call);
      expect(
        src.substring(call, end),
        contains(
          'onRejectedLater: (taken) => _queuedPaymentRejected(v, taken)',
        ),
      );
      final handler = _body(
        'lib/features/reception/presentation/reception_screen.dart',
        'void _queuedPaymentRejected(',
      );
      expect(handler, contains('_queuedOffline.remove(v.id)'));
      expect(handler, contains('receptionPaymentRejectedText('));
      expect(handler, contains('ref.invalidate(todayVisitsProvider)'));
    });
  });
}
