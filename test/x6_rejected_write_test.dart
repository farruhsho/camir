import 'dart:io';

import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/payments/application/rejected_write.dart';
import 'package:cadmir/features/payments/data/cash_docs.dart';
import 'package:cadmir/features/payroll/data/payroll_repository.dart';
import 'package:cadmir/features/payroll/domain/doctor_payout.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

// Волна 6, исполнитель X: хвосты волны 5 по отказам денежных записей.
//
// Пункт 3. Отказ выплаты процента уходил в раздел журнала «Касса»
// (rejectedMoneyWrite жёстко задавал модуль), а запись «Выплачен процент …
// (без связи, ожидает отправки)» — в «Выработку и процент». С фильтром по
// разделу руководитель видел выплату в очереди, но не её отказ.
//
// Пункт 4. Текст отказа оплаты приёма утверждал «Приём снова ждёт оплаты …
// проведите оплату заново» — даже когда сервер отклонил платёж потому, что
// приём УЖЕ оплатили на другом месте. Тогда пациент заплатил дважды, и
// третья оплата по совету журнала только усугубила бы дело.
//
// Пункт 1 (контракт с правилами). Обычный расход не может занять id
// выплаты: окончание, которое правила запрещают обычному расходу, обязано
// совпадать с тем, что пишет payoutExpenseId().
//
// Пункт 5. Библиотечный комментарий rejected_write.dart говорит, кто
// оставляет след с суммой, и называет известное ограничение.

class _Calls {
  final reports = <(String, String)>[];
  final audits = <Map<String, dynamic>>[];

  Future<void> report(
    Object error, {
    required String module,
    required String operation,
    StackTrace? stack,
  }) async => reports.add((module, operation));

  Future<void> audit({
    required String module,
    required String entity,
    String? entityId,
    required String action,
    String? summary,
    Map<String, dynamic>? changes,
    String? clinicId,
  }) async => audits.add(<String, dynamic>{
    // Ровно те ключи, что пишет logAudit в документ `audit`.
    'module': module,
    'entity': entity,
    'action': action,
    'summary': summary,
    'changes': changes,
    'clinic_id': clinicId,
  });
}

FirebaseException _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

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

String _src(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  group('Раздел журнала у записи об отказе (пункт 3)', () {
    test('отказ выплаты — в «Выработку и процент», и в журнал ошибок тоже', () {
      final c = _Calls();
      payoutRejectedHandler(
        run: _run,
        method: 'cash',
        lock: const CashLock.shift(registerId: 'c1__main', shiftId: 'sh-1'),
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      )(_denied());
      expect(c.reports.single, ('payroll', 'payout_rejected'));
      final a = c.audits.single;
      expect(a['module'], 'payroll');
      expect(a['action'], kAuditActionRejected);
      // Так запись увидит журнал: раздел «Выработка и процент», действие
      // подписано по-русски.
      final e = AuditEntry.fromMap(<String, dynamic>{'id': 'a1', ...a});
      expect(e.module, 'payroll');
      expect(auditModuleLabel(e.module), 'Выработка и процент');
      expect(auditActionLabel(e.action), isNot(kAuditActionRejected));
    });

    test('отказ лежит в том же разделе, что и выплата «ожидает отправки»', () {
      // Фильтр журнала сравнивает раздел записи с выбранным
      // (audit_log_screen: e.module == _module). Значит, раздел отказа
      // обязан совпадать с разделом записи о выплате в очереди.
      final screen = _src(
        'lib/features/audit/presentation/audit_log_screen.dart',
      );
      expect(screen, contains('e.module == _module'));
      final repo = _src('lib/features/payroll/data/payroll_repository.dart');
      final at = repo.indexOf('Future<void> _auditPayout(');
      expect(at, isNonNegative);
      final body = repo.substring(at, repo.indexOf('PayoutRun _map(', at));
      expect(body, contains('ожидает отправки'));
      final queued = RegExp(r"module: '([a-z_]+)'").firstMatch(body)![1];

      final c = _Calls();
      payoutRejectedHandler(
        run: _run,
        method: 'transfer',
        lock: const CashLock.shift(registerId: 'c1__main', shiftId: 'sh-1'),
        clinicId: 'c1',
        report: c.report,
        audit: c.audit,
      )(_denied());
      expect(c.audits.single['module'], queued);
    });

    test('зеркало: по умолчанию — «Касса», как у платежа, возврата, '
        'изъятия и расхода', () {
      final c = _Calls();
      rejectedMoneyWrite(
        operation: 'expense_rejected',
        entity: 'cash_expense',
        clinicId: 'c1',
        summary: 'Расход 300 сом НЕ принят сервером',
        report: c.report,
        audit: c.audit,
      )(_denied());
      expect(c.reports.single, ('payments', 'expense_rejected'));
      expect(c.audits.single['module'], 'payments');
    });

    test('заданный раздел уходит в оба журнала', () {
      final c = _Calls();
      rejectedMoneyWrite(
        operation: 'x_rejected',
        entity: 'x',
        clinicId: 'c1',
        summary: 's',
        module: 'payroll',
        report: c.report,
        audit: c.audit,
      )(_denied());
      expect(c.reports.single.$1, 'payroll');
      expect(c.audits.single['module'], 'payroll');
    });
  });

  group('Отказ оплаты приёма: обе возможности, а не «оплатите заново» '
      '(пункт 4)', () {
    String visit() => rejectedPaymentSummary(
      patientName: 'Иванов Иван',
      total: 2500,
      methodLabel: 'Наличные',
      visit: true,
    );

    test('сценарий находки: приём могли оплатить на другом месте', () {
      final s = visit();
      // Главное — не брать второй раз.
      expect(s, contains('деньги уже взяты, повторно с пациента не брать'));
      // Причина названа честно: различить нельзя.
      expect(s, contains('точно неизвестно'));
      expect(s, contains('приём там уже оплатили'));
      // Ветка «ждёт оплаты» — условная.
      expect(
        s,
        contains(
          'Приём снова ждёт оплаты? Тогда проведите оплату заново в '
          'открытой смене',
        ),
      );
      // Ветка «уже оплачен» — двойная оплата: без новой оплаты и БЕЗ
      // возврата в программе (возврат пришлось бы оформить по принятому
      // платежу — он настоящий, а у отклонённого документа нет); деньги
      // отклонённой оплаты возвращаются мимо программы.
      expect(s, contains('Приём уже оплачен на другом месте?'));
      expect(s, contains('деньги взяты дважды'));
      expect(s, contains('новую оплату НЕ проводите'));
      expect(s, contains('возврат в программе НЕ оформляйте'));
      expect(s, contains('отменой операции на терминале'));
      expect(s, isNot(contains('оформите пациенту возврат')));
      // Прежнее безусловное утверждение не вернулось.
      expect(s, isNot(contains('Приём снова ждёт оплаты —')));
      // Сумма и пациент на месте.
      expect(s, contains('Иванов Иван'));
      expect(s, contains('500'));
      expect(s, contains('Наличные'));
    });

    test('исключение «без смены» не теряется', () {
      final s = rejectedPaymentSummary(
        patientName: 'Иванов',
        total: 2500,
        methodLabel: 'Карта',
        visit: true,
        overrideReason: 'ККМ на ремонте, смену открыть нельзя',
      );
      expect(s, contains('без смены: ККМ на ремонте'));
      expect(s, contains('Приём уже оплачен на другом месте?'));
    });

    test('зеркало: долг и продажа — без ветки «оплачен на другом месте»', () {
      final debt = rejectedPaymentSummary(
        patientName: 'Петров',
        total: 1000,
        methodLabel: 'Карта',
        invoice: true,
      );
      final sale = rejectedPaymentSummary(
        patientName: '',
        total: 300,
        methodLabel: 'Наличные',
      );
      for (final s in <String>[debt, sale]) {
        expect(s, contains('проведите оплату заново в открытой смене'));
        expect(s, contains('повторно с пациента не брать'));
        expect(s, isNot(contains('Приём')));
        expect(s, isNot(contains('возврат')));
      }
      expect(debt, contains('Долг по счёту не уменьшился'));
      expect(sale, contains('Платежа в кассе нет'));
    });
  });

  group('Контракт с firestore.rules: id выплаты не занять (пункт 1)', () {
    final rules = _src('firestore.rules');
    final block = RegExp(
      r'match /cash_expenses/\{id\} \{.*?allow create: if (.*?);',
      dotAll: true,
    ).firstMatch(rules);

    test('правило расходов найдено', () {
      expect(block, isNotNull);
    });

    test('обычный расход отклоняет то же окончание, что у id выплаты', () {
      final create = block![1]!;
      final payout = RegExp(
        r"id == request\.resource\.data\.payroll_run_id \+ '([^']+)'",
      ).firstMatch(create);
      final plain = RegExp(r"!id\.matches\('\.\*([^']+)'\)").firstMatch(create);
      expect(payout, isNotNull, reason: 'нет проверки id в ветке выплаты');
      expect(
        plain,
        isNotNull,
        reason: 'обычный расход может занять id выплаты',
      );
      expect(plain![1], payout![1]);
      const runId = 'c1__doc-1__2026-08-01_2026-08-31';
      expect(payoutExpenseId(runId), '$runId${plain[1]}');
      // Запрет стоит в ветке ОБЫЧНОГО расхода (рядом с payments.create), а
      // не на всём правиле — иначе закрылась бы и сама выплата.
      final ordinary = create.indexOf("in ['', null]");
      expect(ordinary, isNonNegative);
      expect(create.indexOf('!id.matches('), greaterThan(ordinary));
      expect(
        create.indexOf('!id.matches('),
        lessThan(create.indexOf("hasPerm('payments.create')")),
      );
    });
  });

  group('Библиотечный комментарий не обещает лишнего (пункт 5)', () {
    final doc = _src(
      'lib/features/payments/application/rejected_write.dart',
    ).split('\nlibrary;').first;

    // Кто, по словам комментария, оставляет след с суммой, — и где это в
    // коде. Если обработчик где-то уберут, комментарий начнёт врать, и
    // этот тест покраснеет.
    const named = <String, (String, String)>{
      'PaymentsRepository.create': (
        'lib/features/payments/data/payments_repository.dart',
        'rejectedMoneyWrite(',
      ),
      'RefundsRepository.refund': (
        'lib/features/payments/data/refunds_repository.dart',
        'rejectedMoneyWrite(',
      ),
      'CashAdjustmentsRepository': (
        'lib/features/payments/data/cash_adjustments_repository.dart',
        'rejectedMoneyWrite(',
      ),
      'CashRepository.withdraw': (
        'lib/features/payments/data/cash_repository.dart',
        'rejectedMoneyWrite(',
      ),
      'ExpensesRepository.addExpense': (
        'lib/features/payments/data/expenses_repository.dart',
        'rejectedMoneyWrite(',
      ),
      'payoutRejectedHandler': (
        'lib/features/payroll/data/payroll_repository.dart',
        'payoutRejectedHandler(',
      ),
    };

    for (final e in named.entries) {
      test('${e.key}: назван в комментарии и правда оставляет след', () {
        expect(doc, contains('`${e.key}`'));
        expect(_src(e.value.$1), contains(e.value.$2));
      });
    }

    test('известное ограничение названо: перезагрузка вкладки до связи', () {
      expect(doc, contains('ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ'));
      expect(doc, contains('перезагрузили'));
      expect(doc, contains('`onRejected` НЕ сработает'));
    });
  });
}
