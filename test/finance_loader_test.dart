import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/features/finance/data/finance_load.dart';
import 'package:cadmir/features/finance/data/finance_repository.dart';
import 'package:cadmir/features/finance/data/kkm_repository.dart';
import 'package:cadmir/features/finance/domain/finance_ledger.dart';
import 'package:cadmir/features/finance/domain/kkm_shift.dart';
import 'package:cadmir/features/finance/domain/ledger_operation.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/operations_sheet.dart';
import 'package:cadmir/features/payments/data/open_shift.dart';
import 'package:cadmir/features/payments/domain/cash_shift.dart';
import 'package:flutter_test/flutter_test.dart';

/// Загрузчик «Финансов»: чистая сборка входа расчёта из прочитанного.
///
/// Здесь проверяется всё, что загрузчик РЕШАЕТ, — без Firestore: что сбой
/// раздела становится «не посчитано», а не нулём; что усечение и битые
/// документы доходят до неполноты; какая смена считается открытой; как
/// складываются клиники. Запросы к Firestore (finance_repository.dart)
/// только читают и передают сюда.

final DateTime _today = DateTime(2026, 12, 3, 15);
final DateRange _december = DateRange(
  DateTime(2026, 12, 1),
  DateTime(2026, 12, 31),
);
final DateRange _november = DateRange(
  DateTime(2026, 11, 1),
  DateTime(2026, 11, 30),
);

RawDoc _doc(String id, Map<String, dynamic> data) => (id: id, data: data);

RawSection _sec(List<RawDoc> docs, {bool truncated = false}) =>
    RawSection(docs, truncated: truncated);

RawDoc _pay(
  String id,
  num total, {
  String day = '2026-12-02',
  String method = 'cash',
  String? by = 'u1',
  String? invoiceId,
  String? patientId = 'p1',
  String clinic = 'c1',
  DateTime? at,
}) => _doc(id, <String, dynamic>{
  'clinic_id': clinic,
  'patient_id': ?patientId,
  'patient_name': 'Пациент $id',
  'items': <Map<String, dynamic>>[
    <String, dynamic>{'service': 'Приём', 'price': total, 'qty': 1},
  ],
  'total': total,
  'method': method,
  'status': 'paid',
  'day': day,
  'created_by': ?by,
  'created_at': at ?? DateTime(2026, 12, 2, 10),
  'invoice_id': ?invoiceId,
});

RawDoc _expense(String id, num amount, {String day = '2026-12-02'}) =>
    _doc(id, <String, dynamic>{
      'clinic_id': 'c1',
      'amount': amount,
      'category': 'Хозтовары',
      'method': 'cash',
      'day': day,
      'created_by': 'u2',
      'created_at': DateTime(2026, 12, 2, 12),
    });

RawDoc _invoice(
  String id,
  num total, {
  String status = 'open',
  String day = '2026-11-20',
}) => _doc(id, <String, dynamic>{
  'clinic_id': 'c1',
  'patient_id': 'p9',
  'patient_name': 'Должник',
  'items': <Map<String, dynamic>>[
    <String, dynamic>{'service': 'Курс', 'price': total, 'qty': 1},
  ],
  'total': total,
  'status': status,
  'day': day,
  'created_at': DateTime(2026, 11, 20, 9),
});

CashShift _shift(
  String id, {
  String day = '2026-12-02',
  DateTime? opened,
  DateTime? closed,
  num opening = 1000,
}) => CashShift.fromMap(<String, dynamic>{
  'id': id,
  'clinic_id': 'c1',
  'day': day,
  'opening_amount': opening,
  'status': closed == null ? kShiftOpen : kShiftClosed,
  'opened_at': opened ?? DateTime(2026, 12, 2, 8),
  'closed_at': ?closed,
});

RawDoc _shiftDoc(CashShift s) => _doc(s.id, <String, dynamic>{
  'clinic_id': 'c1',
  'day': s.day,
  'opening_amount': s.openingAmount,
  'status': s.status,
  'opened_at': ?s.openedAt,
  'closed_at': ?s.closedAt,
});

ClinicRaw _raw({
  String clinicId = 'c1',
  String? name = 'Клиника 1',
  RawSection payments = RawSection.empty,
  RawSection? invoices = RawSection.empty,
  RawSection expenses = RawSection.empty,
  RawSection shifts = RawSection.empty,
  RawSection? visits = RawSection.empty,
  bool visitsDenied = false,
  OpenCash? openCash,
  Object? openCashError,
  RawSection? openShifts,
  ShiftWindowRaw? window,
  ReceivablesRaw? receivables = const ReceivablesRaw(
    invoices: RawSection.empty,
  ),
  RawSection lookup = RawSection.empty,
  RawSection? staff,
}) => ClinicRaw(
  clinicId: clinicId,
  clinicName: name,
  payments: payments,
  invoices: invoices,
  expenses: expenses,
  shifts: shifts,
  visits: visits,
  visitsDenied: visitsDenied,
  openCash: openCash,
  openCashError: openCashError,
  openShifts: openShifts,
  openShiftWindow: window,
  receivables: receivables,
  lookup: lookup,
  staff: staff,
);

ClinicLoad _build(ClinicRaw raw, {DateRange? range}) =>
    buildClinicLoad(raw, range: range ?? _december, today: _today);

void main() {
  group('разделы: сбой, усечение, нечитаемые', () {
    test('сбой раздела — «не посчитано», а не ноль', () {
      final load = _build(
        _raw(
          payments: const RawSection.failed('нет связи'),
          expenses: _sec(<RawDoc>[_expense('e1', 300)]),
        ),
      );
      final ledger = FinanceLedger.compute(load.input);
      expect(load.input.completeness.isFailed(kSecPayments), isTrue);
      expect(ledger.totals.received, isNull);
      expect(ledger.totals.result, isNull);
      // Расходы прочитались — и посчитаны: сбой одного раздела не гасит
      // остальные.
      expect(ledger.totals.expensesTotal, 300);
      expect(ledger.warnings.join(' '), contains('НЕ ноль'));
    });

    test('усечение и битый документ доходят до неполноты', () {
      final load = _build(
        _raw(
          payments: _sec(<RawDoc>[
            _pay('a', 1000),
            _doc('bad', <String, dynamic>{'total': 'сто', 'day': '2026-12-02'}),
          ], truncated: true),
        ),
      );
      final c = load.input.completeness;
      expect(c.isTruncated(kSecPayments), isTrue);
      expect(c.unreadableIn(kSecPayments), 1);
      final ledger = FinanceLedger.compute(load.input);
      expect(ledger.totals.receivedTotal, 1000);
      expect(ledger.isPartial(LedgerMetric.received), isTrue);
    });

    test('модуль выключен — не сбой, а пояснение', () {
      final load = _build(_raw(invoices: null, visits: null));
      expect(load.input.completeness.isComplete, isTrue);
      expect(load.info.join(' '), contains('«Долги» выключены'));
    });

    test('нет права на приёмы — пациенты не посчитаны, сказано словами', () {
      final load = _build(
        _raw(
          payments: _sec(<RawDoc>[_pay('a', 500)]),
          visits: null,
          visitsDenied: true,
        ),
      );
      final ledger = FinanceLedger.compute(load.input);
      expect(ledger.totals.patients, isNull);
      expect(load.notes.join(' '), contains('Нет права на просмотр приёмов'));
    });

    test('RawSection.combine: сбой любой пачки — сбой всей выборки', () {
      final ok = _sec(<RawDoc>[_pay('a', 1)]);
      expect(
        RawSection.combine(<RawSection>[
          ok,
          const RawSection.failed('x'),
        ]).failed,
        isTrue,
      );
      final both = RawSection.combine(<RawSection>[
        ok,
        _sec(<RawDoc>[_pay('b', 2)], truncated: true),
      ]);
      expect(both.docs.length, 2);
      expect(both.truncated, isTrue);
    });
  });

  group('смены', () {
    test('в период входят смены, пересекающие его', () {
      final before = _shift(
        'before',
        day: '2026-11-25',
        opened: DateTime(2026, 11, 25, 8),
        closed: DateTime(2026, 11, 25, 20),
      );
      final overnight = _shift(
        'overnight',
        day: '2026-11-30',
        opened: DateTime(2026, 11, 30, 20),
        closed: DateTime(2026, 12, 1, 8),
      );
      final inside = _shift(
        'inside',
        opened: DateTime(2026, 12, 2, 8),
        closed: DateTime(2026, 12, 2, 20),
      );
      final load = _build(
        _raw(
          shifts: _sec(<RawDoc>[
            _shiftDoc(before),
            _shiftDoc(overnight),
            _shiftDoc(inside),
          ]),
        ),
      );
      expect(load.input.shifts.map((s) => s.id), <String>[
        'overnight',
        'inside',
      ]);
    });

    test('открытая смена — та, что выбрала касса; «сироты» названы', () {
      final open = _shift('s1');
      final orphan = _shift('old', day: '2026-11-28');
      final pick = pickOpenShift(
        cash: OpenCash(registerId: 'c1__main', shift: open),
        openShifts: _sec(<RawDoc>[_shiftDoc(open), _shiftDoc(orphan)]),
      );
      expect(pick.shift?.id, 's1');
      expect(pick.notes.single, contains('Незакрытых смен вне текущей: 1'));
    });

    test('касса не прочиталась — состояние неизвестно, сказано словами', () {
      final pick = pickOpenShift(cash: null, cashError: 'отказ');
      expect(pick.shift, isNull);
      expect(pick.notes.single, contains('открыта ли смена'));
      expect(pick.notes.single, contains('неизвестно'));
      // M2: «смена не открыта» здесь было бы незнанием, выданным за факт.
      final load = _build(_raw(openCashError: 'отказ'));
      expect(load.input.cashStateUnknown, isTrue);
      expect(load.input.cashState, CashState.unknown);
      expect(load.input.closedCash, isNull);
      // Закрытая смена в ответе кассы — не открытая.
      final closed = _shift('s1', closed: DateTime(2026, 12, 2, 20));
      expect(
        pickOpenShift(
          cash: OpenCash(registerId: 'c1__main', shift: closed),
        ).shift,
        isNull,
      );
    });

    test('остаток наличных: смена в периоде — по документам периода', () {
      final open = _shift('s1', opening: 1000);
      final load = _build(
        _raw(
          payments: _sec(<RawDoc>[
            _pay('a', 700, at: DateTime(2026, 12, 2, 9)),
            _pay('b', 300, method: 'card', at: DateTime(2026, 12, 2, 9)),
          ]),
          expenses: _sec(<RawDoc>[_expense('e1', 200)]),
          openCash: OpenCash(registerId: 'c1__main', shift: open),
        ),
      );
      expect(needsOpenShiftDocs(open, _december, _today), isFalse);
      final ledger = FinanceLedger.compute(load.input);
      // 1000 на начало + 700 наличными − 200 расход наличными.
      expect(ledger.totals.cashOnHand, 1500);
    });

    test(
      'смена открыта до периода — нужны её документы; без них — словами',
      () {
        final open = _shift(
          's1',
          day: '2026-11-30',
          opened: DateTime(2026, 11, 30, 20),
        );
        expect(needsOpenShiftDocs(open, _december, _today), isTrue);
        final w = openShiftWindow(open, _today);
        expect(w.fromIso, '2026-11-27');
        expect(w.toIso, '2026-12-04');

        final missing = _build(
          _raw(
            openCash: OpenCash(registerId: 'c1__main', shift: open),
          ),
        );
        // M2: документы окна не загрузились — неизвестен ОСТАТОК, а не то,
        // что смена открыта (замок кассы прочитан). Раньше смена обнулялась,
        // и экраны писали «смена кассы не открыта».
        expect(missing.input.openShift?.id, 's1');
        expect(missing.input.cashState, CashState.open);
        expect(missing.input.openShiftDocsMissing, isTrue);
        expect(FinanceLedger.compute(missing.input).totals.cashOnHand, isNull);
        expect(missing.notes.join(' '), contains('не загрузились'));
        // Одна пометка, а не две: расчёт не добавляет свою вторую.
        expect(
          FinanceLedger.compute(
            missing.input,
          ).warnings.where((w) => w.contains('Остаток наличных')),
          isEmpty,
        );

        final withDocs = _build(
          _raw(
            openCash: OpenCash(registerId: 'c1__main', shift: open),
            window: ShiftWindowRaw(
              payments: _sec(<RawDoc>[
                _pay(
                  'late',
                  400,
                  day: '2026-11-30',
                  at: DateTime(2026, 11, 30, 21),
                ),
              ]),
            ),
          ),
        );
        expect(withDocs.input.openShiftDocs, isNotNull);
        expect(FinanceLedger.compute(withDocs.input).totals.cashOnHand, 1400);

        final truncated = _build(
          _raw(
            openCash: OpenCash(registerId: 'c1__main', shift: open),
            window: ShiftWindowRaw(payments: _sec(<RawDoc>[], truncated: true)),
          ),
        );
        expect(truncated.input.openShift?.id, 's1');
        expect(
          FinanceLedger.compute(truncated.input).totals.cashOnHand,
          isNull,
        );
        expect(truncated.notes.join(' '), contains('больше, чем удалось'));
      },
    );

    test('прошлый период — остатка «на сейчас» нет вовсе', () {
      // Даже с документами смены на руках: остаток — величина «на сейчас»,
      // и к прошлому месяцу его не пристёгивают.
      final load = _build(
        _raw(
          openCash: OpenCash(registerId: 'c1__main', shift: _shift('s1')),
          window: ShiftWindowRaw(payments: _sec(<RawDoc>[_pay('a', 100)])),
        ),
        range: _november,
      );
      expect(load.input.openShift, isNull);
      expect(load.input.openShiftDocs, isNull);
      expect(load.notes, isEmpty);
      final merged = mergeClinicLoads(
        <ClinicLoad>[load],
        range: _november,
        today: _today,
      );
      expect(merged.cashOnHandApplies, isFalse);
      expect(
        mergeClinicLoads(
          <ClinicLoad>[_build(_raw())],
          range: _december,
          today: _today,
        ).cashOnHandApplies,
        isTrue,
      );
    });
  });

  group('задолженность', () {
    test('открытый счёт с частичной оплатой — остаток, аннулированный — '
        'не долг', () {
      final load = _build(
        _raw(
          receivables: ReceivablesRaw(
            invoices: _sec(<RawDoc>[
              _invoice('i1', 5000),
              _invoice('i2', 900, status: 'cancelled'),
            ]),
            payments: _sec(<RawDoc>[
              _pay('p1', 2000, invoiceId: 'i1', day: '2026-11-25'),
            ]),
          ),
        ),
      );
      final ledger = FinanceLedger.compute(load.input);
      expect(ledger.totals.receivablesTotal, 3000);
    });

    test('сбой вспомогательной выборки — задолженность не посчитана', () {
      final load = _build(
        _raw(
          receivables: ReceivablesRaw(
            invoices: _sec(<RawDoc>[_invoice('i1', 5000)]),
            scans: const <RawSection>[RawSection.failed('нет связи')],
          ),
        ),
      );
      expect(load.input.completeness.isFailed(kSecReceivables), isTrue);
      expect(FinanceLedger.compute(load.input).totals.receivables, isNull);
    });

    test('задолженность не ведётся — null и пояснение, а не ноль', () {
      final load = _build(_raw(receivables: null));
      expect(FinanceLedger.compute(load.input).totals.receivables, isNull);
      expect(load.info.join(' '), contains('не ведётся'));
    });

    test('какие счета дочитать: вернувшийся долг и оплата после даты «на»', () {
      final ids = receivableExtraInvoiceIds(
        openInvoices: <RawDoc>[_invoice('open', 100)],
        refundedPayments: <RawDoc>[
          _pay('r1', 50, invoiceId: 'paidA'),
          _pay('r2', 50),
        ],
        refundDocPayments: <RawDoc>[_pay('r3', 50, invoiceId: 'paidB')],
        laterPayments: <RawDoc>[
          _pay('l1', 50, invoiceId: 'paidC'),
          _pay('l2', 50, invoiceId: 'open'),
        ],
      );
      expect(ids, <String>{'paidA', 'paidB', 'paidC'});
      expect(
        missingRefundPaymentIds(
          <RawDoc>[
            _doc('d1', <String, dynamic>{'payment_id': 'known'}),
            _doc('d2', <String, dynamic>{'payment_id': 'far'}),
            _doc('d3', <String, dynamic>{}),
          ],
          <String>{'known'},
        ),
        <String>{'far'},
      );
    });

    test('прошлый период — пояснение, как посчитан долг', () {
      final load = _build(_raw(), range: _november);
      expect(load.info.join(' '), contains('Задолженность — на 30.11.2026'));
    });
  });

  group('имена сотрудников и платежи вне периода', () {
    test('имя из справочника; без имени — «Сотрудник без имени», не uid', () {
      final load = _build(
        _raw(
          payments: _sec(<RawDoc>[
            _pay('a', 100, by: 'u1'),
            _pay('b', 100, by: 'ghost-uid-7f2a'),
          ]),
          staff: _sec(<RawDoc>[
            _doc('u1', <String, dynamic>{'full_name': ' Айгуль Т. '}),
          ]),
        ),
      );
      expect(load.input.staffNames['u1'], 'Айгуль Т.');
      expect(
        load.input.staffNames['ghost-uid-7f2a'],
        'Сотрудник без имени · 7f2a',
      );
      final cashiers = FinanceLedger.compute(
        load.input,
      ).buckets(LedgerGroup.cashier);
      expect(
        cashiers.map((b) => b.label),
        containsAll(<String>['Айгуль Т.', 'Сотрудник без имени · 7f2a']),
      );
    });

    test('справочник не прочитался — не падаем, говорим словами', () {
      final load = _build(
        _raw(
          payments: _sec(<RawDoc>[_pay('a', 100, by: 'u1')]),
          staff: const RawSection.failed('permission-denied'),
        ),
      );
      expect(load.input.staffNames['u1'], 'Сотрудник без имени · u1');
      expect(load.notes.join(' '), contains('Имена сотрудников'));
    });

    test('платёж возврата прошлого периода — в справочнике платежей', () {
      final load = _build(
        _raw(lookup: _sec(<RawDoc>[_pay('old', 800, day: '2026-10-01')])),
      );
      expect(load.input.paymentLookup['old']?.total, 800);
      final failed = _build(_raw(lookup: const RawSection.failed('x')));
      expect(failed.notes.join(' '), contains('дочитать платежи'));
    });
  });

  group('слияние клиник', () {
    test('одна клиника — как есть, «нет связи» — в пояснениях', () {
      final c = buildClinicLoad(
        _raw(payments: RawSection(<RawDoc>[_pay('a', 1)], fromCache: true)),
        range: _december,
        today: _today,
      );
      final m = mergeClinicLoads(
        <ClinicLoad>[c],
        range: _december,
        today: _today,
      );
      expect(identical(m.input, c.input), isTrue);
      expect(m.isMultiClinic, isFalse);
      expect(m.allNotes, contains(kFromCacheNote));
    });

    test('две клиники: документы сложены, сбой одной — сбой суммы', () {
      final a = _build(
        _raw(
          payments: _sec(<RawDoc>[_pay('a1', 1000)]),
          openCash: OpenCash(registerId: 'c1__main', shift: _shift('s1')),
        ),
      );
      final b = _build(
        _raw(
          clinicId: 'c2',
          name: 'Клиника 2',
          payments: _sec(<RawDoc>[_pay('b1', 500, clinic: 'c2')]),
          expenses: const RawSection.failed('x'),
        ),
      );
      final m = mergeClinicLoads(
        <ClinicLoad>[a, b],
        range: _december,
        today: _today,
      );
      final ledger = m.compute();
      expect(ledger.totals.receivedTotal, 1500);
      expect(ledger.totals.expenses, isNull);
      expect(ledger.buckets(LedgerGroup.clinic).map((x) => x.label), <String>{
        'Клиника 1',
        'Клиника 2',
      });
      // Остаток в одно число не складывается — он по клиникам.
      expect(m.input.openShift, isNull);
      expect(ledger.totals.cashOnHand, isNull);
      expect(m.cashOnHandByClinic['c1'], 1000 + 1000);
      expect(m.cashOnHandByClinic['c2'], isNull);
      expect(m.info.join(' '), contains('не складывается'));
    });

    test('ни одной клиники с «Кассой» — недоступно, а не нули', () {
      expect(
        () => mergeClinicLoads(
          const <ClinicLoad>[],
          range: _december,
          today: _today,
        ),
        throwsA(isA<FinanceUnavailable>()),
      );
    });

    test('ключ загрузки сравнивается по значению', () {
      const a = FinanceSources(clinicId: 'c1', clinicName: 'К');
      final q1 = FinanceQuery(_december, const <FinanceSources>[a]);
      final q2 = FinanceQuery(
        DateRange(DateTime(2026, 12, 31), DateTime(2026, 12, 1)),
        const <FinanceSources>[FinanceSources(clinicId: 'c1', clinicName: 'К')],
      );
      expect(q1, q2);
      expect(q1.hashCode, q2.hashCode);
      expect(
        q1 ==
            FinanceQuery(_december, const <FinanceSources>[
              FinanceSources(clinicId: 'c1', clinicName: 'К', debts: false),
            ]),
        isFalse,
      );
    });
  });

  group('ККМ: ввод Z-отчёта и окно смены', () {
    test('пустое поле — не ноль: закрыть нельзя', () {
      expect(
        validateKkmClose(zNumber: 'Z-1', cash: 100, card: null, refunds: 0),
        contains('все три итога'),
      );
      expect(
        validateKkmClose(zNumber: '  ', cash: 1, card: 1, refunds: 1),
        isNotNull,
      );
      expect(
        validateKkmClose(zNumber: 'Z-1', cash: -1, card: 0, refunds: 0),
        isNotNull,
      );
      expect(
        validateKkmClose(zNumber: 'Z-1', cash: 0, card: 0, refunds: 0),
        isNull,
      );
    });

    test('окно дней шире смены — с запасом под день устройства', () {
      final s = KkmShift(
        id: 'k',
        status: kKkmClosed,
        openedAt: DateTime(2026, 12, 2, 8),
        closedAt: DateTime(2026, 12, 2, 21),
      );
      final w = kkmDayWindow(s, _today);
      expect(w.fromIso, '2026-11-29');
      expect(w.toIso, '2026-12-03');
    });
  });

  group('расшифровка: поиск и пустые состояния', () {
    LedgerOperation op({
      LedgerOpType type = LedgerOpType.sale,
      num amount = 12500,
      String? patient = 'Иванова Анна',
      String? by = 'u1',
    }) => LedgerOperation(
      type: type,
      day: '2026-12-02',
      amount: amount,
      collection: 'payments',
      docId: 'x',
      patientName: patient,
      by: by,
    );

    test('поиск по пациенту, сотруднику и сумме', () {
      const names = <String, String>{'u1': 'Кассир Бектур'};
      expect(operationMatchesQuery(op(), 'иванова', names), isTrue);
      expect(operationMatchesQuery(op(), 'бектур', names), isTrue);
      expect(operationMatchesQuery(op(), '12 500', names), isTrue);
      expect(operationMatchesQuery(op(), '12500', names), isTrue);
      expect(operationMatchesQuery(op(), '999', names), isFalse);
      expect(operationMatchesQuery(op(), 'петров', names), isFalse);
      expect(operationAuthor(op(by: 'zz-9a1b'), names), contains('без имени'));
    });

    test('фильтр видов операций', () {
      expect(
        operationMatchesFilter(
          op(type: LedgerOpType.debtPayment),
          OperationFilter.income,
        ),
        isTrue,
      );
      expect(
        operationMatchesFilter(
          op(type: LedgerOpType.withdrawal),
          OperationFilter.other,
        ),
        isTrue,
      );
      expect(
        operationMatchesFilter(
          op(type: LedgerOpType.refund),
          OperationFilter.expenses,
        ),
        isFalse,
      );
      expect(operationSign(op(type: LedgerOpType.refund)), -1);
      expect(operationSign(op(type: LedgerOpType.invoice)), 0);
    });

    test('«операций нет» — только при полностью загруженных разделах', () {
      expect(
        financeEmptyText(const LedgerCompleteness()),
        'За период операций нет',
      );
      expect(
        financeEmptyText(
          const LedgerCompleteness(failed: <String>{kSecExpenses}),
        ),
        contains('Не загрузились: Расходы'),
      );
      expect(
        financeEmptyText(
          const LedgerCompleteness(truncated: <String>{kSecPayments}),
          sections: const <String>{kSecPayments},
        ),
        contains('загружено не всё'),
      );
      // Неполнота ДРУГОГО раздела этот раздел не касается.
      expect(
        financeEmptyText(
          const LedgerCompleteness(failed: <String>{kSecVisits}),
          sections: const <String>{kSecShifts},
          complete: 'Смен нет',
        ),
        'Смен нет',
      );
      expect(financeMoney(null), '—');
    });
  });
}
