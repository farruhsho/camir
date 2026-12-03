import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/payments/application/rejected_write.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payroll/data/payroll_repository.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Волна 5, исполнитель R.
//
// RV-CASHIER-2 (выплаты): выплата процента, ушедшая без связи в очередь и
// ПОЗЖЕ отклонённая сервером (смену закрыли на другом месте), исчезала
// молча — только строка в журнале ошибок без суммы и исполнителя. Деньги
// специалисту выданы, расхода нет, начисление снова «не выплачено».
//
// RV-2: id расхода выплаты — «<начисление>__payout», и правила требуют
// именно его. Клиент и правила обязаны совпадать, иначе каждая выплата
// получала бы отказ.

class _Calls {
  final reports = <(Object, String, String)>[];
  final audits = <Map<String, Object?>>[];

  Future<void> report(
    Object error, {
    required String module,
    required String operation,
    StackTrace? stack,
  }) async => reports.add((error, module, operation));

  Future<void> audit({
    required String module,
    required String entity,
    String? entityId,
    required String action,
    String? summary,
    Map<String, dynamic>? changes,
    String? clinicId,
  }) async => audits.add(<String, Object?>{
    'module': module,
    'entity': entity,
    'action': action,
    'summary': summary,
    'changes': changes,
    'clinic_id': clinicId,
  });
}

const _run = PayoutRun(
  id: 'c1__doc-1__2026-08-01_2026-08-31',
  performerId: 'doc-1',
  performerName: 'Сидорова А. А.',
  fromIso: '2026-08-01',
  toIso: '2026-08-31',
  revenue: 50000,
  percent: 20,
  amount: 10000,
);

const _shift = CashLock.shift(registerId: 'c1__main', shiftId: 'sh-1');

FirebaseException _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

void main() {
  group('Выплата, отклонённая сервером после очереди', () {
    test('след в обоих журналах: сумма, исполнитель, период, что делать', () {
      final c = _Calls();
      final handler = payoutRejectedHandler(
        run: _run,
        method: 'cash',
        lock: _shift,
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      );
      final error = _denied();
      handler(error);

      expect(c.reports, hasLength(1));
      expect(c.reports.single.$1, same(error));
      expect(c.reports.single.$3, 'payout_rejected');
      // Раздел — «Выработка и процент», как у записи о выплате в очереди
      // (волна 6, X6: раньше отказ уходил в «Кассу»).
      expect(c.reports.single.$2, 'payroll');

      expect(c.audits, hasLength(1));
      final a = c.audits.single;
      expect(a['action'], kAuditActionRejected);
      expect(a['entity'], 'payout');
      expect(a['module'], 'payroll');
      // Клиника — та, в которой писали, а не та, что открыта при отказе.
      expect(a['clinic_id'], 'c1');
      final s = a['summary']! as String;
      expect(s, contains('10000 сом'));
      expect(s, contains('Сидорова А. А.'));
      expect(s, contains('01.08.2026 – 31.08.2026'));
      expect(s, contains('НЕ принята сервером'));
      expect(s, contains('Наличные из кассы уже выданы'));
      expect(s, contains('Оформите выплату заново в открытой смене'));
      expect(s, contains('второй раз не выдавайте'));
      // Без технических терминов: кассир читает журнал, а не код.
      expect(s, isNot(contains('permission')));
      expect(s, isNot(contains('payroll')));

      final ch = a['changes']! as Map;
      expect(ch['payroll_run_id'], _run.id);
      expect(ch['expense_id'], payoutExpenseId(_run.id));
      expect(ch['performer_id'], 'doc-1');
      expect(ch['amount'], 10000);
      expect(ch['method'], 'cash');
      expect(ch['shift_id'], 'sh-1');
      expect(ch.containsKey('override_reason'), isFalse);
    });

    test('перевод: «перечислены», а не «выданы из кассы»', () {
      final c = _Calls();
      payoutRejectedHandler(
        run: _run,
        method: 'transfer',
        lock: _shift,
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      )(_denied());
      final s = c.audits.single['summary']! as String;
      expect(s, contains('(перевод)'));
      expect(s, contains('Деньги уже перечислены'));
      expect(s, isNot(contains('из кассы уже выданы')));
    });

    test('исключение «без смены»: причина в тексте и в изменениях', () {
      final c = _Calls();
      payoutRejectedHandler(
        run: _run,
        method: 'cash',
        lock: const CashLock.override(
          registerId: 'c1__main',
          reason: 'Касса закрыта, выплата по графику',
        ),
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      )(_denied());
      final a = c.audits.single;
      expect(
        a['summary'],
        contains('без смены (исключение): Касса закрыта, выплата по графику'),
      );
      final ch = a['changes']! as Map;
      expect(ch['override_reason'], 'Касса закрыта, выплата по графику');
      expect(ch.containsKey('shift_id'), isFalse);
    });

    test('отказ ПОСЛЕ таймаута доходит до обработчика выплаты', () async {
      final c = _Calls();
      final write = Completer<void>();
      await expectLater(
        awaitWriteConfirmed(
          write.future,
          'выплату',
          const Duration(milliseconds: 10),
          payoutRejectedHandler(
            run: _run,
            method: 'cash',
            lock: _shift,
            clinicId: 'c1',
            report: c.report,
            audit: c.audit,
          ),
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      expect(c.audits, isEmpty);
      write.completeError(_denied());
      await Future<void>.delayed(Duration.zero);
      expect(c.reports, hasLength(1));
      expect(c.audits, hasLength(1));
    });

    test('зеркало: выплата, принятая сервером (сразу или из очереди), следа '
        '«отклонено» не оставляет', () async {
      final c = _Calls();
      void Function(Object) handler() => payoutRejectedHandler(
        run: _run,
        method: 'cash',
        lock: _shift,
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      );
      // Связь есть: сервер подтвердил сразу.
      await awaitWriteConfirmed(
        Future<void>.value(),
        'выплату',
        const Duration(seconds: 1),
        handler(),
      );
      // Связи не было: запись ушла из очереди позже — и принята.
      final late = Completer<void>();
      await expectLater(
        awaitWriteConfirmed(
          late.future,
          'выплату',
          const Duration(milliseconds: 10),
          handler(),
        ),
        throwsA(isA<WriteNotConfirmed>()),
      );
      late.complete();
      await Future<void>.delayed(Duration.zero);
      expect(c.reports, isEmpty);
      expect(c.audits, isEmpty);
    });
  });

  group('сторож: PayrollRepository._payOut', () {
    // Без сторожа тесты выше оставались бы зелёными, а репозиторий снова
    // перестал бы передавать обработчик — и отказ опять пропадал бы молча.
    final src = File(
      'lib/features/payroll/data/payroll_repository.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final start = src.indexOf('Future<void> _payOut(');
    final end = src.indexOf('Future<void> _auditPayout(', start);
    final body = src.substring(start, end);

    test('метод найден', () {
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
    });

    test(
      'отказ после очереди — через payoutRejectedHandler, клиника записи',
      () {
        expect(body, contains('payoutRejectedHandler('));
        expect(body, contains('clinicId: clinic,'));
        // Клиника берётся ДО записи, а не в момент отказа.
        final clinicAt = body.indexOf('final clinic = ClinicScope.current');
        expect(clinicAt, isNonNegative);
        expect(clinicAt, lessThan(body.indexOf('batch.commit()')));
        // Старый обработчик «только в журнал ошибок» не вернулся.
        expect(body, isNot(contains("operation: 'payout_rejected'")));
      },
    );

    test('расход выплаты пишется с детерминированным id', () {
      expect(
        body,
        contains(".collection('cash_expenses').doc(payoutExpenseId(run.id))"),
      );
    });
  });

  group('контракт с firestore.rules', () {
    final rules = File(
      'firestore.rules',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('id расхода выплаты: тот же суффикс, что требуют правила (RV-2)', () {
      final m = RegExp(
        r"id == request\.resource\.data\.payroll_run_id \+ '([^']+)'",
      ).firstMatch(rules);
      expect(m, isNotNull, reason: 'В правилах нет проверки id выплаты');
      const runId = 'c1__doc-1__2026-08-01_2026-08-31';
      expect(payoutExpenseId(runId), '$runId${m![1]}');
      // Зеркало: неверный суффикс сторож бы заметил.
      expect(payoutExpenseId(runId), isNot('${runId}__pay'));
    });

    test('окно дня открытия смены — по поясу клиники (RV-3)', () {
      // Правила считают «местные сегодня или вчера» сдвигом UTC+6. Если
      // пояс клиник в Dart поменяют, окно правил обязано поменяться вместе
      // с ним, иначе смена откроется не тем днём или не откроется вовсе.
      final fn = RegExp(
        r'function shiftOpenDayOk\(d\)\s*\{(.*?)\n    \}',
        dotAll: true,
      ).firstMatch(rules);
      expect(fn, isNotNull, reason: 'В правилах нет shiftOpenDayOk');
      final body = fn![1]!;
      final back = RegExp(
        r"request\.time - duration\.value\((\d+), 'h'\)",
      ).firstMatch(body);
      final ahead = RegExp(
        r"request\.time \+ duration\.value\((\d+), 'h'\)",
      ).firstMatch(body);
      expect(back, isNotNull);
      expect(ahead, isNotNull);
      final offset = kClinicUtcOffset.inHours;
      expect(int.parse(ahead![1]!), offset);
      // Двое суток назад от местного «сейчас»: сегодня и вчера, не глубже.
      expect(int.parse(back![1]!), 48 - offset);
      // Открытие смены — именно этим окном, а не окном денежных
      // документов (−3 суток).
      final create = RegExp(
        r'match /cash_shifts/\{id\} \{.*?allow create: if (.*?);',
        dotAll: true,
      ).firstMatch(rules);
      expect(create, isNotNull);
      expect(create![1], contains('shiftOpenDayOk('));
      expect(create[1], isNot(contains('isCurrentDay(')));
    });
  });
}
