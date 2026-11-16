import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/encounters/domain/encounter.dart';
import 'package:cadmir/features/inventory/domain/warehouse_movement.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/payments/domain/cash_expense.dart';
import 'package:cadmir/features/payments/domain/invoice.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/reports/domain/period_report.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter_test/flutter_test.dart';

final _range = DateRange(DateTime(2026, 8, 1), DateTime(2026, 8, 31));

Payment _pay({
  required String id,
  required List<PaymentItem> items,
  String status = kPayPaid,
}) => Payment(
  id: id,
  patientName: 'Иванов',
  items: items,
  total: items.fold<num>(0, (s, i) => s + i.subtotal),
  method: kPayCash,
  status: status,
  day: '2026-08-10',
);

CashExpense _exp(String category, num amount) => CashExpense(
  id: 'e-$category-$amount',
  amount: amount,
  category: category,
  method: kPayCash,
  day: '2026-08-10',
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
  group('Итоги периода', () {
    test('net = выручка − возвраты − расходы', () {
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        refunds: [
          _pay(
            id: 'p0',
            items: const [PaymentItem(service: 'АЛТ', price: 200)],
            status: kPayRefunded,
          ),
        ],
        expenses: [_exp('Аренда', 300)],
        visits: const [],
      );
      expect(r.revenue, 1000);
      expect(r.refunds, 200);
      expect(r.expenses, 300);
      expect(r.net, 500);
    });

    test('приход валовый, а «оказано» считается без возвращённых', () {
      // revenue — ВАЛОВЫЙ приход (как CashSummary.grossIncome): возвращённые
      // платежи вычитает строка «Возвраты», ровно один раз. paidRevenue —
      // то, что реально оказано; от него считаются разрезы по услугам.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
            status: kPayRefunded,
          ),
        ],
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      expect(r.revenue, 1000);
      expect(r.paidRevenue, 0);
      expect(r.paymentsCount, 1);
      expect(r.byService, isEmpty, reason: 'возвращённая услуга не оказана');
    });

    test('средний чек не делит на ноль', () {
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      expect(r.averageCheck, 0);
      expect(r.net, 0);
    });
  });

  group('Возврат внутри того же периода', () {
    test('платёж, возвращённый в том же периоде, не вычитается дважды', () {
      // Самый частый вид возврата: пробили не ту услугу, пациент ушёл до
      // процедуры. Деньги пришли и ушли — итог ноль, а не минус.
      final p = _pay(
        id: 'p1',
        items: const [PaymentItem(service: 'ОАК', price: 1000)],
        status: kPayRefunded,
      );
      final r = buildPeriodReport(
        range: _range,
        payments: [p], // создан в периоде
        refunds: [p], // и возвращён в нём же — ТОТ ЖЕ id
        expenses: const [],
        visits: const [],
      );
      expect(r.refunds, 1000);
      expect(r.net, 0, reason: 'приход 1000 − возврат 1000');
    });

    test('возврат платежа ПРОШЛОГО периода уменьшает итог', () {
      // Деньги ушли из кассы именно сейчас, а выручку по ним записали раньше.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'сегодняшний',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        refunds: [
          _pay(
            id: 'июльский',
            items: const [PaymentItem(service: 'АЛТ', price: 300)],
            status: kPayRefunded,
          ),
        ],
        expenses: const [],
        visits: const [],
      );
      expect(r.net, 700);
    });

    test('видимая арифметика сходится: приход − возвраты − расходы', () {
      // Директор складывает карточки на экране глазами; если Итог не сходится
      // с ними, он перестаёт верить отчёту целиком.
      final p = _pay(
        id: 'возвращённый',
        items: const [PaymentItem(service: 'ОАК', price: 1000)],
        status: kPayRefunded,
      );
      final r = buildPeriodReport(
        range: _range,
        payments: [
          p,
          _pay(
            id: 'обычный',
            items: const [PaymentItem(service: 'АЛТ', price: 500)],
          ),
        ],
        refunds: [p],
        expenses: [_exp('Аренда', 200)],
        visits: const [],
      );
      expect(r.revenue - r.refunds - r.expenses, r.net);
      expect(r.net, 300);
    });
  });

  group('Выручка по услугам', () {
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
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      // Переименование позиции в прайсе не должно расщеплять её на две строки.
      expect(r.byService.length, 1);
      expect(r.byService.single.amount, 700);
      expect(r.byService.single.count, 2);
    });

    test(
      'строки без service_id сводятся в «не разложено», а не по названию',
      () {
        // Иначе отчёт выглядел бы полным, хотя связь с прайсом потеряна и цифры
        // не сойдутся с прайс-листом.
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
          refunds: const [],
          expenses: const [],
          visits: const [],
        );
        expect(r.byService.length, 1, reason: 'только позиции с id');
        expect(r.unlinkedRevenue, 1000);
        expect(r.servicedShare, closeTo(350 / 1350, 0.001));
      },
    );

    test('доля разложенного равна единице, когда выручки нет', () {
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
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
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      expect(r.byService.first.label, 'Фиброскан');
    });
  });

  group('Выработка специалистов', () {
    test('считается по performer_id', () {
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
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      expect(r.byPerformer.length, 1);
      expect(r.byPerformer.single.label, 'Сидорова А. А.');
      expect(r.byPerformer.single.amount, 2500);
    });
  });

  group('Разрезы по статусам', () {
    test('приёмы и назначения считаются по статусам с подписями', () {
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: [
          _visit(kVisitDone),
          _visit(kVisitDone),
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
        payments: const [],
        refunds: const [],
        expenses: const [],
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
    test('суммируется по расходам и НЕ вычитается из итога', () {
      // Закупку обычно проводят ещё и кассовым расходом: вычесть оба значило бы
      // посчитать одни деньги дважды.
      final r = buildPeriodReport(
        range: _range,
        payments: [
          _pay(
            id: 'p1',
            items: const [PaymentItem(service: 'ОАК', price: 1000)],
          ),
        ],
        refunds: const [],
        expenses: const [],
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
      expect(r.net, 1000, reason: 'себестоимость не уменьшает итог');
      expect(r.cogsComplete, isTrue);
    });

    test('приход не считается затратой', () {
      // Приход — не расход денег, а перекладывание их в товар.
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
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
        payments: const [],
        refunds: const [],
        expenses: const [],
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
    test('суммируются и сортируются по величине', () {
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: [
          _exp('Реклама', 100),
          _exp('Аренда', 500),
          _exp('Аренда', 300),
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
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
      );
      expect(r.isComplete, isTrue);
      expect(r.failedSections, isEmpty);
      expect(r.truncatedSections, isEmpty);
    });

    test('непрочитанный раздел назван и отличим от пустого', () {
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
        failedSections: const {'назначения'},
      );
      expect(r.isComplete, isFalse);
      expect(r.failed('назначения'), isTrue);
      expect(r.failed('склад'), isFalse);
      // Счётчики при этом остаются нулями — именно поэтому и нужен признак:
      // по самим числам отличить сбой от отсутствия данных невозможно.
      expect(r.ordersByStatus, isEmpty);
    });

    test('усечение и сбой — разные состояния', () {
      // «Не прочитали вовсе» просит повторить попытку, «прочитали часть» —
      // сузить период. Сводить их в один флаг значит давать неверный совет.
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
        failedSections: const {'склад'},
        truncatedSections: const {'платежи'},
      );
      expect(r.failed('склад'), isTrue);
      expect(r.truncated('склад'), isFalse);
      expect(r.truncated('платежи'), isTrue);
      expect(r.failed('платежи'), isFalse);
      expect(r.isComplete, isFalse);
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
      // рассрочкой. В отчёте его не было вовсе — строка «Скидки за период»
      // показывала только то, что раздали прямой оплатой в кассе.
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
        invoices: [inv()],
      );
      expect(r.discounts, 3000);
      expect(r.discountsOnInvoices, 3000);
      expect(r.discountedChecks, 1);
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
        refunds: const [],
        expenses: const [],
        visits: const [],
        invoices: [inv()],
      );
      expect(r.discounts, 3200);
      expect(r.discountsOnInvoices, 3000);
      expect(r.discountedChecks, 2);
    });

    test('аннулированный счёт скидкой не считается', () {
      // Услуга не выставлена вовсе — скидка по ней не состоялась.
      final r = buildPeriodReport(
        range: _range,
        payments: const [],
        refunds: const [],
        expenses: const [],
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
        payments: const [],
        refunds: const [],
        expenses: const [],
        visits: const [],
        invoices: [inv(discount: 0)],
      );
      expect(r.discounts, 0);
      expect(r.discountedChecks, 0);
    });
  });
}
