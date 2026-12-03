import 'dart:async';
import 'dart:io';

import 'package:cadmir/core/utils/server_ack.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/payments/application/rejected_write.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Исполнитель B, волна 3, D2: изъятие или расход, ушедшие в очередь без
// связи и ПОЗЖЕ отклонённые сервером (смену закрыли на другом месте), раньше
// исчезали молча — без строки в журнале ошибок и в журнале действий.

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

void main() {
  test('отказ сервера — в журнал ошибок и в журнал действий, с суммой', () {
    final c = _Calls();
    final handler = rejectedMoneyWrite(
      operation: 'withdrawal_rejected',
      entity: 'cash_withdrawal',
      clinicId: 'c1',
      summary: 'Изъятие 5 000 сом НЕ принято сервером',
      changes: const <String, dynamic>{'amount': 5000},
      report: c.report,
      audit: c.audit,
    );
    final error = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    handler(error);
    expect(c.reports, hasLength(1));
    expect(c.reports.single.$1, same(error));
    expect(c.reports.single.$2, 'payments');
    expect(c.reports.single.$3, 'withdrawal_rejected');
    expect(c.audits, hasLength(1));
    final a = c.audits.single;
    expect(a['action'], kAuditActionRejected);
    expect(a['entity'], 'cash_withdrawal');
    expect(a['summary'], contains('5 000'));
    expect((a['changes']! as Map)['amount'], 5000);
    // Клиника — та, в которой писали, а не та, что открыта в момент отказа.
    expect(a['clinic_id'], 'c1');
  });

  test('у кода «rejected» есть русская подпись в журнале', () {
    expect(kAuditActionLabels[kAuditActionRejected], isNotNull);
    expect(auditActionLabel(kAuditActionRejected), isNot(kAuditActionRejected));
  });

  test('отказ ПОСЛЕ таймаута доходит до обработчика (а не теряется)', () async {
    final write = Completer<void>();
    Object? seen;
    await expectLater(
      awaitWriteConfirmed(
        write.future,
        'изъятие',
        const Duration(milliseconds: 10),
        (e) => seen = e,
      ),
      throwsA(isA<WriteNotConfirmed>()),
    );
    final error = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'permission-denied',
    );
    write.completeError(error);
    await Future<void>.delayed(Duration.zero);
    expect(seen, same(error));
  });

  group('сторож: изъятие и расход передают обработчик отказа', () {
    // Без этого сторожа тест выше остался бы зелёным, а репозиторий снова
    // перестал бы передавать onRejected — и отказ опять пропадал бы молча.
    String body(String path, String method) {
      final src = File(path).readAsStringSync();
      final at = src.indexOf(method);
      expect(at, isNonNegative, reason: '$method в $path');
      final next = src.indexOf('\n  Future<', at + method.length);
      return src.substring(at, next < 0 ? src.length : next);
    }

    test('CashRepository.withdraw', () {
      final b = body(
        'lib/features/payments/data/cash_repository.dart',
        'Future<void> withdraw(',
      );
      expect(b, contains('onRejected: rejectedMoneyWrite('));
      expect(b, contains("operation: 'withdrawal_rejected'"));
      expect(b, contains('clinicId: clinic'));
    });

    test('ExpensesRepository.addExpense', () {
      final b = body(
        'lib/features/payments/data/expenses_repository.dart',
        'Future<void> addExpense(',
      );
      expect(b, contains('onRejected: rejectedMoneyWrite('));
      expect(b, contains("operation: 'expense_rejected'"));
      expect(b, contains('clinicId: clinic'));
    });
  });
}
