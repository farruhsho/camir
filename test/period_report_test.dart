import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/reports/data/reports_repository.dart';
import 'package:cadmir/features/reports/presentation/reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cadmir/features/encounters/domain/encounter.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/inventory/domain/warehouse_movement.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

// Отчёт за период («Отчёты») считает деньги ЕДИНЫМ расчётом (FinanceLedger),
// а не своей формулой. Эти тесты закрепляют поведение отчёта поверх него:
// арифметику карточек, разрезы, скидки, полноту. Совпадение с «Финансами»,
// кассой и дашбордом на одной выборке — test/dashboard_money_test.dart.

final _range = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));

Payment _pay({
  required String id,
  required List<PaymentItem> items,
  String status = kPayPaid,
  String day = '2026-08-10',
  String? refundDay,
  num? refundedAmount,
  String method = kPayCash,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: method,
  status: status,
  day: day,
  refundDay: refundDay,
  refundedAmount: refundedAmount,
);

CashExpense _exp(String category, num amount, {bool voided = false}) =>
    CashExpense(
      id: 'e-$category-$amount-$voided',
      amount: amount,
      category: category,
      method: kPayCash,
      day: '2026-08-10',
      voided: voided,
      voidReason: voided ? 'Введён дважды по ошибке' : null,
    );

Visit _visit(String status) => Visit(
  id: 'v-$status',
  mrn: '1',
  patientName: 'Иванов',
  birthYear: 1980,
  status: status,
  day: '2026-08-10',
);

void main() {
  group('Экран «Отчёты»', _screenTests);

  group('Итоги периода — из единого расчёта', () {
    test('результат = поступило − возвраты − расходы', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        refunds: [
          // Июльский платёж, возвращённый в августе (старая схема: статус
          // refunded без refunded_amount) — деньги ушли из кассы сейчас.
          _pay(
            id: 'p0',
            items: const [PaymentItem(service: 'АЛТ', price: 200)],
            status: kPayRefunded,
            day: '2026-07-28',
            refundDay: '2026-08-12',
          ),
        ],
        expenses: [_exp('Аренда', 300)],
        visits: const [],
      );
      expect(r.ledger, isNotNull);
      expect(r.received, 1000);
      expect(r.refunds, 200);
      expect(r.expenses, 300);
      expect(r.result, 500);
      expect(r.received! - r.refunds! - r.expenses!, r.result);
    });

    test('поступление валовое: возвращённый чек — в поступлениях и в '
        'возвратах, ровно по разу', () {
      // Самый частый вид возврата: пробили не ту услугу, пациент ушёл до
      // процедуры. Деньги пришли и ушли — результат ноль, а не минус.
      final p = _pay(
        id: 'p1',
        items: const [PaymentItem(service: 'ОАК', price: 1000)],
        status: kPayRefunded,
        refundDay: '2026-08-10',
      );
      final r = buildPeriodReport(
        range: _range,
        payments: [p], // создан в периоде
        refunds: [p], // и возвращён в нём же — ТОТ ЖЕ id
        visits: const [],
      );
      expect(r.received, 1000);
      expect(r.refunds, 1000);
      expect(r.result, 0, reason: 'поступило 1000 − возврат 1000');
      expect(r.paymentsCount, 1);
    });

    test('частичный возврат (документ payment_refunds) виден в отчёте', () {
      // Раньше отчёт читал только платежи со статусом refunded: частичный
      // возврат 500 из 2000 в нём не существовал, и результат был завышен.
      final p = _pay(
        id: 'p1',
        items: const [PaymentItem(service: 'Пакет', price: 2000)],
        method: kPayCard,
        refundedAmount: 500,
      );
      final r = buildPeriodReport(
        range: _range,
        payments: [p],
        refundDocs: const [
          PaymentRefund(
            id: 'r1',
            paymentId: 'p1',
            amount: 500,
            amounts: MethodAmounts(card: 500),
            reason: 'Отказ от части пакета',
            refundDay: '2026-08-11',
          ),
        ],
        visits: const [],
      );
      expect(r.received, 2000);
      expect(r.refunds, 500);
      expect(r.result, 1500);
    });

    test('возврат без даты возврата не угадывается, а называется', () {
      // День возврата неизвестен — к какому периоду его отнести, система не
      // знает. Молча вычесть его «куда-нибудь» значило бы соврать.
      final r = buildPeriodReport(
        range: _range,
        refunds: [
          _pay(
            id: 'p0',
            items: const [PaymentItem(service: 'АЛТ', price: 200)],
            status: kPayRefunded,
          ),
        ],
        visits: const [],
      );
      expect(r.refunds, 0);
      expect(
        r.ledger!.warnings.any((w) => w.contains('без даты возврата')),
        isTrue,
      );
    });

    test('средний чек без чеков — «нет», а не 0', () {
      final r = buildPeriodReport(range: _range, visits: const []);
      expect(r.averageCheck, isNull);
      expect(r.result, 0);
    });
  });

  group('Начислено по услугам', () {
    test('группируется по service_id, а не по названию', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(service: 'ОАК', price: 350, serviceId: 'svc-oak'),
              PaymentItem(
                service: 'ОАК (переименован)',
                price: 350,
                serviceId: 'svc-oak',
              ),
            ],
          ),
        ],
        visits: const [],
      );
      // Переименование позиции в прайсе не должно расщеплять её на две строки.
      expect(r.byService.length, 1);
      expect(r.byService.single.amount, 700);
      expect(r.byService.single.count, 2);
    });

    test('строки без service_id — одной строкой «не разложено»', () {
      // Иначе отчёт выглядел бы полным, хотя связь с прайсом потеряна и
      // цифры не сойдутся с прайс-листом.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(service: 'ОАК', price: 350, serviceId: 'svc-oak'),
              PaymentItem(service: 'Приём', price: 800),
              PaymentItem(service: 'Своя услуга', price: 200),
            ],
          ),
        ],
        visits: const [],
      );
      final unlinked = r.byService.where((l) => l.key == kUnlinkedKey);
      expect(unlinked.single.amount, 1000);
      expect(r.unlinkedAccrued, 1000);
      expect(r.servicedShare, closeTo(350 / 1350, 0.001));
      // Сумма строк разреза = начислено: ничего не теряется и не двоится.
      expect(r.byService.fold<num>(0, (s, l) => s + l.amount!), r.accrued);
    });

    test('доля разложенного равна единице, когда начислять нечего', () {
      final r = buildPeriodReport(range: _range, visits: const []);
      expect(r.servicedShare, 1);
    });

    test('самое денежное — сверху', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(service: 'АЛТ', price: 200, serviceId: 's-alt'),
              PaymentItem(service: 'Фиброскан', price: 2500, serviceId: 's-fs'),
            ],
          ),
        ],
        visits: const [],
      );
      expect(r.byService.first.label, 'Фиброскан');
    });

    test('полный возврат известной услуги — возвратом по этой услуге', () {
      final p = _pay(
        id: 'p1',
        items: const [
          PaymentItem(service: 'Фиброскан', price: 2500, serviceId: 's-fs'),
        ],
        status: kPayRefunded,
        refundDay: '2026-08-12',
      );
      final r = buildPeriodReport(
        range: _range,
        payments: [p],
        refunds: [p],
        visits: const [],
      );
      final line = r.byService.firstWhere((l) => l.key == 's-fs');
      expect(line.amount, 2500, reason: 'начислено — до возврата');
      expect(line.refunds, 2500);
    });
  });

  group('Выработка специалистов', () {
    test('считается по performer_id; без исполнителя — своей строкой', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [
              PaymentItem(
                service: 'Фиброскан',
                price: 2500,
                serviceId: 's-fs',
                performerId: 'doc-1',
                performerName: 'Сидорова А. А.',
              ),
              PaymentItem(service: 'ОАК', price: 350, serviceId: 's-oak'),
            ],
          ),
        ],
        visits: const [],
      );
      final doc = r.byPerformer.firstWhere((l) => l.key == 'doc-1');
      expect(doc.label, 'Сидорова А. А.');
      expect(doc.amount, 2500);
      final none = r.byPerformer.firstWhere((l) => l.key == kUnlinkedKey);
      expect(none.amount, 350);
    });
  });

  group('Разрезы по статусам', () {
    test('приёмы и назначения считаются по статусам с подписями', () {
      final r = buildPeriodReport(
        range: _range,
        visits: [
          _visit(kVisitDone),
          Visit(
            id: 'v2',
            mrn: '1',
            patientName: 'Иванов',
            birthYear: 1980,
            status: kVisitDone,
            day: '2026-08-10',
          ),
          _visit(kVisitCancelled),
        ],
        orders: const [
          LabOrder(
            id: 'o1',
            patientId: 'p1',
            patientName: 'Иванов',
            kind: kOrderKindAnalysis,
            analysisTypeName: 'ОАК',
            status: kOrderOrdered,
            day: '2026-08-10',
          ),
        ],
      );
      expect(r.visitsByStatus.first.count, 2);
      expect(r.visitsByStatus.first.label, 'Завершён');
      expect(r.ordersByStatus.single.label, 'Назначено');
    });

    test('в выработку врача идут только ПОДПИСАННЫЕ приёмы', () {
      // Черновик — ещё не работа; включать его значит завышать показатели.
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        encounters: const [
          Encounter(
            id: 'e1',
            patientId: 'p1',
            patientName: 'Иванов',
            day: '2026-08-10',
            status: kEncounterSigned,
            doctorName: 'Сидорова',
          ),
          Encounter(
            id: 'e2',
            patientId: 'p2',
            patientName: 'Петров',
            day: '2026-08-10',
            status: kEncounterDraft,
            doctorName: 'Сидорова',
          ),
        ],
      );
      expect(r.encountersByDoctor.single.count, 1);
    });
  });

  group('Себестоимость израсходованного', () {
    test('суммируется по расходам и НЕ вычитается из результата', () {
      // Закупку обычно проводят ещё и кассовым расходом: вычесть оба значило
      // бы посчитать одни деньги дважды.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        visits: const [],
        stockMovements: const [
          WarehouseMovement(
            id: 'm1',
            productId: 'prod-1',
            kind: WarehouseMovement.kOut,
            qty: 2,
            date: '2026-08-10',
            cost: 300,
          ),
        ],
      );
      expect(r.costOfGoods, 300);
      expect(r.result, 1000, reason: 'себестоимость не уменьшает результат');
      expect(r.cogsComplete, isTrue);
    });

    test('приход на склад не считается затратой', () {
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        stockMovements: const [
          WarehouseMovement(
            id: 'm1',
            productId: 'prod-1',
            kind: WarehouseMovement.kIn,
            qty: 10,
            date: '2026-08-10',
            cost: 12000,
          ),
        ],
      );
      expect(r.costOfGoods, 0);
    });

    test('количество без известной цены считается отдельно', () {
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        stockMovements: const [
          WarehouseMovement(
            id: 'm1',
            productId: 'prod-1',
            kind: WarehouseMovement.kOut,
            qty: 5,
            date: '2026-08-10',
            cost: 200,
            uncostedQty: 3,
          ),
        ],
      );
      expect(r.costOfGoods, 200);
      expect(r.uncostedWriteOffQty, 3);
      expect(
        r.cogsComplete,
        isFalse,
        reason: 'неполная с/с не выдаётся за полную',
      );
    });
  });

  group('Расходы по статьям', () {
    test('суммируются, сортируются по величине; погашенные не считаются', () {
      final r = buildPeriodReport(
        range: _range,
        expenses: [
          _exp('Реклама', 100),
          _exp('Аренда', 500),
          _exp('Аренда', 300),
          // Сторно: видно в расшифровке перечёркнутым, но в суммы и «штуки»
          // статьи не входит.
          _exp('Аренда', 999, voided: true),
        ],
        visits: const [],
      );
      expect(r.expensesByCategory.first.label, 'Аренда');
      expect(r.expensesByCategory.first.amount, 800);
      expect(r.expensesByCategory.first.count, 2);
      expect(r.expenses, 900);
    });
  });

  group('Полнота отчёта', () {
    // Молчание о неполноте — это утверждение, что отчёт полный. По нему
    // сверяют выручку и считают процент врачам, поэтому ноль из-за сбоя и
    // ноль по факту обязаны выглядеть по-разному.
    test('по умолчанию отчёт считается полным', () {
      final r = buildPeriodReport(range: _range, visits: const []);
      expect(r.isComplete, isTrue);
      expect(r.failedSections, isEmpty);
      expect(r.truncatedSections, isEmpty);
      expect(r.deniedSections, isEmpty);
    });

    test('непрочитанный раздел назван и отличим от пустого', () {
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        failedSections: const {'назначения'},
      );
      expect(r.isComplete, isFalse);
      expect(r.failed('назначения'), isTrue);
      expect(r.failed('склад'), isFalse);
      // Счётчики при этом пусты — именно поэтому и нужен признак: по самим
      // числам отличить сбой от отсутствия данных невозможно.
      expect(r.ordersByStatus, isEmpty);
    });

    test('усечение и сбой — разные состояния', () {
      // «Не прочитали вовсе» просит повторить попытку, «прочитали часть» —
      // сузить период. Сводить их в один флаг значит давать неверный совет.
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        failedSections: const {'склад'},
        truncatedSections: const {'приёмы'},
      );
      expect(r.failed('склад'), isTrue);
      expect(r.truncated('склад'), isFalse);
      expect(r.truncated('приёмы'), isTrue);
      expect(r.failed('приёмы'), isFalse);
      expect(r.isComplete, isFalse);
    });

    test('«нет доступа» — не сбой: раздел назван отдельно', () {
      // Раньше раздел без права выглядел как «не загрузилось», и бухгалтер
      // искал неполадку там, где её нет.
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        deniedSections: const {'назначения'},
      );
      expect(r.denied('назначения'), isTrue);
      expect(r.failed('назначения'), isFalse);
      expect(r.isComplete, isTrue);
    });

    test('деньги недоступны — расчёта нет, и это не «0»', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        visits: const [],
        moneyUnavailable: 'Нет доступа к денежным показателям.',
      );
      expect(r.ledger, isNull);
      expect(r.received, isNull);
      expect(r.result, isNull);
      expect(r.byService, isEmpty);
      expect(r.isComplete, isFalse);
    });

    test('сбой раздела платежей — показатели не посчитаны, а не 0', () {
      final r = buildPeriodReport(
        range: _range,
        money: LedgerInput(
          range: _range,
          completeness: const LedgerCompleteness(failed: {kSecPayments}),
        ),
        visits: const [],
      );
      expect(r.received, isNull);
      expect(r.result, isNull);
      expect(r.moneyPartial, isTrue);
      expect(r.isComplete, isFalse);
    });

    test('без «Кассы» денежных разделов нет вовсе', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        visits: const [],
        paymentsOn: false,
      );
      expect(r.ledger, isNull);
      expect(r.moneyUnavailable, isNull);
      expect(r.received, isNull);
      expect(r.isComplete, isTrue);
    });
  });

  group('Скидки за период — из двух источников', () {
    Invoice inv({
      String id = 'i1',
      num price = 10000,
      num discount = 3000,
      String status = kInvoiceOpen,
      String day = '2026-08-10',
    }) => Invoice(
      id: id,
      patientName: 'Иванов',
      items: [
        PaymentItem(service: 'Курс ПВТ', price: price, discount: discount),
      ],
      total: price - discount,
      status: status,
      day: day,
    );

    test('скидка при выставлении счёта попадает в отчёт', () {
      // САМЫЙ ЧАСТЫЙ СЛУЧАЙ, когда скидку вообще дают: курс ПВТ со скидкой и
      // рассрочкой.
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        invoices: [inv()],
      );
      expect(r.discounts, 3000);
      expect(r.discountsOnInvoices, 3000);
      expect(r.discountedChecks, 1);
      // По прайсу = начислено + скидки (счёт начислен за вычетом скидки).
      expect(r.accrued, 7000);
      expect(r.accruedBeforeDiscounts, 10000);
      expect(r.discountShare, closeTo(0.3, 0.0001));
    });

    test('скидки чеков и счетов складываются, но не двоятся', () {
      // Платёж в погашение счёта несёт строку «Оплата по счёту» БЕЗ скидки —
      // скидка уже учтена в самом счёте, поэтому двойного счёта нет.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p-direct',
            items: const [
              PaymentItem(service: 'Консультация', price: 1000, discount: 200),
            ],
          ),
          _pay(
            id: 'p-by-invoice',
            items: const [PaymentItem(service: 'Оплата по счёту', price: 7000)],
          ),
        ],
        visits: const [],
        invoices: [inv()],
      );
      expect(r.discounts, 3200);
      expect(r.discountsOnInvoices, 3000);
      expect(r.discountedChecks, 2);
    });

    test('аннулированный счёт скидкой не считается', () {
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        invoices: [inv(status: kInvoiceCancelled)],
      );
      expect(r.discounts, 0);
      expect(r.discountsOnInvoices, 0);
      expect(r.discountedChecks, 0);
    });

    test('счёт без скидки в разрез не попадает', () {
      final r = buildPeriodReport(
        range: _range,
        visits: const [],
        invoices: [inv(discount: 0)],
      );
      expect(r.discounts, 0);
      expect(r.discountedChecks, 0);
    });
  });

  group('База маржи = «оплачено услуг» единого расчёта', () {
    test('полностью возвращённые чеки и оплата долгов не входят', () {
      final input = LedgerInput(
        range: _range,
        payments: [
          _pay(
            id: 'a',
            items: const [
              PaymentItem(service: 'ОАК', price: 400, serviceId: 'svc-oak'),
              PaymentItem(service: 'Своя', price: 100),
            ],
          ),
          _pay(
            id: 'b',
            items: const [
              PaymentItem(service: 'ОАК', price: 400, serviceId: 'svc-oak'),
            ],
            status: kPayRefunded,
            refundDay: '2026-08-11',
          ),
          Payment(
            id: 'debt',
            patientName: 'Иванов',
            items: const [PaymentItem(service: 'Оплата по счёту', price: 900)],
            total: 900,
            method: kPayCash,
            status: kPayPaid,
            day: '2026-08-12',
            invoiceId: 'I1',
          ),
        ],
      );
      final rendered = renderedServicesOf(input);
      final total = rendered.fold<num>(0, (s, x) => s + x.revenue);
      final ledger = FinanceLedger.compute(input);
      // Одно определение «оказано» в отчёте и в «Финансах».
      expect(total, ledger.totals.paidServicesAmount);
      expect(total, 500);
      final oak = rendered.firstWhere((x) => x.serviceId == 'svc-oak');
      expect(oak.count, 1);
      expect(oak.revenue, 400);
    });
  });
}

// ── Экран «Отчёты»: деньги, «нет доступа» и «не загрузилось» — разные слова ──

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _accountant = AuthUser(
  id: 'acc',
  email: 'a@c.kg',
  fullName: 'Бухгалтер',
  permissions: <String>['reports.view', 'payments.read', 'visits.read'],
);

Widget _reportsApp(PeriodReport report) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(() => _FakeAuth(_accountant)),
    currentClinicProvider.overrideWith((ref) => Stream<Clinic?>.value(null)),
    periodReportProvider.overrideWith((ref, range) async => report),
  ],
  child: const MaterialApp(home: ReportsScreen()),
);

void _screenTests() {
  for (final size in <Size>[const Size(375, 812), const Size(1400, 900)]) {
    final w = size.width.toInt();
    testWidgets('деньги ledger и «нет доступа» отдельно от сбоя — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final report = buildPeriodReport(
        range: DateRange.month(DateTime.now()),
        payments: [
          _pay(
            id: 'p1',
            day: DateRange.iso(DateTime.now()),
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        visits: const [],
        deniedSections: const {'назначения', 'приёмы врача'},
      );
      await tester.pumpWidget(_reportsApp(report));
      await tester.pumpAndSettle();
      expect(find.text('Поступило'), findsOneWidget);
      expect(find.text('Результат (кассовый)'), findsOneWidget);
      expect(find.textContaining('Нет доступа: назначения'), findsOneWidget);
      expect(find.textContaining('Не загрузилось'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('деньги недоступны — причина словами, без «0 сом» — $w px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final report = buildPeriodReport(
        range: DateRange.month(DateTime.now()),
        visits: const [],
        moneyUnavailable:
            'Денежные показатели не загрузились — нажмите '
            '«Обновить». Это НЕ ноль.',
      );
      await tester.pumpWidget(_reportsApp(report));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Денежные показатели не загрузились'),
        findsWidgets,
      );
      expect(find.text('Поступило'), findsNothing);
      expect(find.text('0 сом'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
