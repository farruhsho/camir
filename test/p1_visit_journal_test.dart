// Фаза 1 «Ибн Сина»: журнал посещений и история пациента
// (docs/ibn_sina/PLAN.md, 2.4 и фаза 1).
//
// Главное, что здесь держится тестом: возвращённый визит НЕ показывает
// «Оплачено»; непрочитанный платёж — не «оплачен», а «возвраты не
// проверены»; «сегодня» журнала — по Бишкеку; усечённый список и итоги
// говорят, что они усечены; кнопки — по тем же правам, что в Регистратуре.

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visit_journal/data/visit_journal_repository.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal_status.dart';
import 'package:cadmir/features/visit_journal/domain/visit_lab_status.dart';
import 'package:cadmir/features/visit_journal/presentation/visit_journal_screen.dart';
import 'package:cadmir/features/visit_journal/presentation/visit_row_parts.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Visit visit({
  String id = 'v1',
  String status = kVisitPaid,
  num? price = 1500,
  String day = '2026-12-02',
  DateTime? createdAt,
  String? createdBy,
}) => Visit(
  id: id,
  patientId: 'pat1',
  mrn: '00012',
  patientName: 'Асанова Айгуль',
  birthYear: 1980,
  serviceName: 'ОАК, Глюкоза крови +3',
  servicePrice: price,
  status: status,
  day: day,
  createdAt: createdAt,
  createdBy: createdBy,
  paymentId: status == kVisitPaid || status == kVisitDone ? 'pay1' : null,
);

Payment payment({
  String id = 'pay1',
  String visitId = 'v1',
  num total = 1500,
  String status = kPayPaid,
  num? refundedAmount,
}) => Payment.fromMap(<String, dynamic>{
  'id': id,
  'visit_id': visitId,
  'patient_name': 'Асанова Айгуль',
  'items': <Map<String, dynamic>>[
    <String, dynamic>{'service': 'ОАК', 'price': total, 'qty': 1},
  ],
  'total': total,
  'method': kPayCash,
  'status': status,
  'day': '2026-12-02',
  'clinic_id': 'c1',
  'refunded_amount': ?refundedAmount,
});

AuthUser user(List<String> perms, {String id = 'u1'}) => AuthUser(
  id: id,
  email: '$id@c.kg',
  fullName: 'Сотрудник',
  permissions: perms,
);

void main() {
  group('статус посещения из платежа', () {
    test('оплачен без возвратов — «Оплачен»', () {
      final s = deriveVisitStatus(
        visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[payment()]),
      );
      expect(s.status, JournalStatus.paid);
      expect(s.refund, VisitRefund.none);
      expect(s.label, 'Оплачен');
      expect(s.paid, 1500);
    });

    test('полный возврат — «Возвращено полностью», НЕ «Оплачено»', () {
      final s = deriveVisitStatus(
        visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[
          payment(status: kPayRefunded, refundedAmount: 1500),
        ]),
      );
      expect(s.status, JournalStatus.refunded);
      expect(s.refund, VisitRefund.full);
      expect(s.label, 'Возвращено полностью');
      expect(s.label, isNot(contains('Оплач')));
      expect(s.shortLabel, isNot(contains('Оплач')));
    });

    test('полный возврат СТАРОЙ схемы (статус refunded без суммы) — тоже '
        'возврат', () {
      final s = deriveVisitStatus(
        visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[payment(status: kPayRefunded)]),
      );
      expect(s.refund, VisitRefund.full);
      expect(s.label, isNot(contains('Оплач')));
    });

    test('частичный возврат — «Возвращено частично» с суммами', () {
      final s = deriveVisitStatus(
        visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[payment(refundedAmount: 500)]),
      );
      expect(s.status, JournalStatus.refunded);
      expect(s.refund, VisitRefund.partial);
      expect(s.label, 'Возвращено частично');
      expect(s.label, isNot(contains('Оплач')));
      expect(s.refunded, 500);
      expect(s.paid, 1500);
    });

    test('завершённый с частичным возвратом — тоже «Возвращено»', () {
      final s = deriveVisitStatus(
        visit(status: kVisitDone),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[payment(refundedAmount: 1)]),
      );
      expect(s.status, JournalStatus.refunded);
    });

    test('платёж не прочитан — «возвраты не проверены», а не «Оплачен»', () {
      for (final why in VisitMoneyUnknown.values) {
        final s = deriveVisitStatus(
          visit(),
          cashModuleOn: true,
          money: VisitMoneyFacts.unknown(why),
        );
        expect(s.refund, VisitRefund.unknown, reason: why.name);
        expect(s.label, contains('возвраты не проверены'), reason: why.name);
        expect(s.shortLabel, isNot('Оплачен'), reason: why.name);
        expect(kMoneyUnknownText[why], isNotNull, reason: why.name);
      }
      // Платежей не передали вовсе — тоже не «Оплачен».
      final none = deriveVisitStatus(visit(), cashModuleOn: true);
      expect(none.refund, VisitRefund.unknown);
    });

    test('прочитали, но платежа этого посещения нет — «платёж не найден»', () {
      final s = deriveVisitStatus(
        visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[payment(visitId: 'other')]),
      );
      expect(s.unknown, VisitMoneyUnknown.notFound);
      expect(s.label, contains('платёж не найден'));
    });

    test('ждёт оплаты / зарегистрирован / отменён / не явился', () {
      expect(
        deriveVisitStatus(
          visit(status: kVisitAwaitingPayment),
          cashModuleOn: true,
        ).status,
        JournalStatus.awaitingPayment,
      );
      // Бесплатно или клиника без кассы — оплачивать нечего: «Зарегистрирован».
      expect(
        deriveVisitStatus(
          visit(status: kVisitAwaitingPayment, price: 0),
          cashModuleOn: true,
        ).status,
        JournalStatus.registered,
      );
      expect(
        deriveVisitStatus(
          visit(status: kVisitAwaitingPayment),
          cashModuleOn: false,
        ).status,
        JournalStatus.registered,
      );
      expect(
        deriveVisitStatus(
          visit(status: kVisitCancelled),
          cashModuleOn: true,
        ).label,
        'Отменён',
      );
      expect(
        deriveVisitStatus(
          visit(status: kVisitNoShow),
          cashModuleOn: true,
        ).label,
        'Не явился',
      );
    });

    test('клиника без кассы: завершённый — «Завершён», платежи не нужны', () {
      final v = visit(status: kVisitDone);
      expect(visitNeedsMoneyFacts(v, cashModuleOn: false), isFalse);
      final s = deriveVisitStatus(v, cashModuleOn: false);
      expect(s.label, 'Завершён');
      expect(s.refund, VisitRefund.notApplicable);
    });

    test('каждый статус экрана отбирается хранимыми статусами', () {
      // Сторож «новый статус забыли в карте серверного отбора»: журнал с
      // таким фильтром спросил бы сервер с пустым whereIn.
      for (final s in JournalStatus.values) {
        expect(kJournalStoredStatuses[s], isNotEmpty, reason: s.name);
        expect(kJournalStatusLabels[s], isNotNull, reason: s.name);
      }
      // «Возвращено» ищется среди оплаченных И завершённых.
      expect(kJournalStoredStatuses[JournalStatus.refunded], <String>{
        kVisitPaid,
        kVisitDone,
      });
    });
  });

  group('период журнала — по Бишкеку', () {
    test('после полуночи по Бишкеку «сегодня» — уже новый день', () {
      // 03.12 19:30 UTC = 04.12 01:30 в Бишкеке.
      final now = DateTime.utc(2026, 12, 3, 19, 30);
      final today = journalRange(PeriodPreset.today, now: now);
      expect(today.fromIso, '2026-12-04');
      expect(today.toIso, '2026-12-04');
      final yesterday = journalRange(PeriodPreset.yesterday, now: now);
      expect(yesterday.fromIso, '2026-12-03');
      expect(yesterday.toIso, '2026-12-03');
    });

    test('за минуту до полуночи по Бишкеку — ещё прежний день', () {
      final now = DateTime.utc(2026, 12, 3, 17, 59);
      expect(journalRange(PeriodPreset.today, now: now).fromIso, '2026-12-03');
    });

    test('неделя — семь дней по сегодня, месяц — календарный', () {
      final now = DateTime.utc(2026, 12, 3, 19, 30);
      final week = journalRange(PeriodPreset.last7, now: now);
      expect(week.fromIso, '2026-11-28');
      expect(week.toIso, '2026-12-04');
      final month = journalRange(PeriodPreset.thisMonth, now: now);
      expect(month.fromIso, '2026-12-01');
      expect(month.toIso, '2026-12-31');
      // Переход года: 31.12 20:00 UTC — это уже 01.01 в Бишкеке.
      final ny = journalRange(
        PeriodPreset.yesterday,
        now: DateTime.utc(2026, 12, 31, 20),
      );
      expect(ny.fromIso, '2026-12-31');
    });

    test('произвольный период с перепутанными границами выправляется', () {
      final r = journalRange(
        PeriodPreset.custom,
        custom: DateRange(DateTime(2026, 12, 5), DateTime(2026, 12, 1)),
      );
      expect(r.fromIso, '2026-12-01');
      expect(r.toIso, '2026-12-05');
    });

    test('время записи — по Бишкеку; без момента — null, не «00:00»', () {
      expect(
        journalTimeOf(visit(createdAt: DateTime.utc(2026, 12, 3, 3, 5))),
        '09:05',
      );
      expect(journalTimeOf(visit()), isNull);
    });

    test('пресеты журнала: сегодня, вчера, неделя, месяц, произвольный', () {
      expect(kJournalPresets.map(journalPresetLabel), <String>[
        'Сегодня',
        'Вчера',
        'Неделя',
        'Месяц',
        'Произвольный',
      ]);
    });
  });

  group('итоги и усечение', () {
    JournalRow row(Visit v, VisitMoneyFacts? m) => JournalRow(
      visit: v,
      status: deriveVisitStatus(v, cashModuleOn: true, money: m),
    );

    test('суммы: отменённые и неявки не входят; непрочитанные посчитаны '
        'отдельно', () {
      final rows = <JournalRow>[
        row(visit(id: 'v1'), VisitMoneyFacts.known(<Payment>[payment()])),
        row(
          visit(id: 'v2'),
          VisitMoneyFacts.known(<Payment>[
            payment(id: 'p2', visitId: 'v2', refundedAmount: 500),
          ]),
        ),
        row(visit(id: 'v3', status: kVisitAwaitingPayment, price: 700), null),
        row(visit(id: 'v4', status: kVisitCancelled, price: 999), null),
        row(visit(id: 'v5', status: kVisitNoShow, price: 999), null),
        row(
          visit(id: 'v6'),
          const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess),
        ),
      ];
      final t = journalTotals(rows);
      expect(t.count, 6);
      expect(t.registeredSum, 1500 + 1500 + 700 + 1500);
      expect(t.awaitingCount, 1);
      expect(t.awaitingSum, 700);
      expect(t.paidSum, 3000);
      expect(t.refundedSum, 500);
      expect(t.moneyUnknown, 1);
      expect(t.cancelled, 1);
      expect(t.noShow, 1);
    });

    test('отбор по статусу: «Оплачен» не включает возвращённые', () {
      final paid = row(
        visit(id: 'v1'),
        VisitMoneyFacts.known(<Payment>[payment()]),
      );
      final refunded = row(
        visit(id: 'v2'),
        VisitMoneyFacts.known(<Payment>[
          payment(id: 'p2', visitId: 'v2', refundedAmount: 1500),
        ]),
      );
      expect(journalRowMatches(paid, JournalStatus.paid), isTrue);
      expect(journalRowMatches(refunded, JournalStatus.paid), isFalse);
      expect(journalRowMatches(refunded, JournalStatus.refunded), isTrue);
      expect(journalRowMatches(refunded, null), isTrue);
    });

    test('оговорка итогов: усечённый период назван словами', () {
      expect(
        journalTotalsCaveat(
          hasMore: false,
          offline: false,
          loaded: 10,
          moneyUnknown: 0,
        ),
        isNull,
      );
      final cut = journalTotalsCaveat(
        hasMore: true,
        offline: false,
        loaded: 200,
        moneyUnknown: 0,
      )!;
      expect(cut, contains('Загружены первые 200'));
      expect(cut, contains('за период их больше'));
      expect(cut, contains('только по загруженным'));
      final off = journalTotalsCaveat(
        hasMore: false,
        offline: true,
        loaded: 3,
        moneyUnknown: 2,
      )!;
      expect(off, contains('Нет связи'));
      expect(off, contains('У 2 оплаченных посещений платёж не прочитан'));
    });

    test('«посещений нет» — только по полному ответу сервера', () {
      expect(
        journalEmptyText(
          hasMore: true,
          offline: false,
          filter: null,
          patientPicked: false,
        ),
        contains('загружен не весь период'),
      );
      expect(
        journalEmptyText(
          hasMore: false,
          offline: true,
          filter: null,
          patientPicked: false,
        ),
        contains('Журнал не проверен'),
      );
      expect(
        journalEmptyText(
          hasMore: false,
          offline: false,
          filter: JournalStatus.awaitingPayment,
          patientPicked: false,
        ),
        'Посещений со статусом «Ожидает оплаты» за период нет',
      );
    });

    // Интеграция фазы 1: под «Возвращено» посещения с непрочитанным
    // платежом выпадали молча, и экран регистратора без права кассы
    // уверенно писал «возвращённых нет» — ни одного платежа при этом не
    // прочитав.
    test('«Возвращено»: непроверенные возвраты не дают «нет»', () {
      final rows = <JournalRow>[
        row(
          visit(id: 'v1'),
          const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess),
        ),
        row(
          visit(id: 'v2', status: kVisitDone),
          const VisitMoneyFacts.unknown(VisitMoneyUnknown.offline),
        ),
        row(
          visit(id: 'v3'),
          VisitMoneyFacts.known(<Payment>[payment(id: 'p3', visitId: 'v3')]),
        ),
      ];
      expect(journalUncheckedHidden(rows, JournalStatus.refunded), 2);
      // Под «Оплачен» и «Завершён» такие строки видны («Оплачен?») —
      // скрытых нет; без отбора — тоже.
      expect(journalUncheckedHidden(rows, JournalStatus.paid), 0);
      expect(journalUncheckedHidden(rows, JournalStatus.done), 0);
      expect(journalUncheckedHidden(rows, null), 0);
      final empty = journalEmptyText(
        hasMore: false,
        offline: false,
        filter: JournalStatus.refunded,
        patientPicked: false,
        uncheckedHidden: 2,
      );
      expect(empty, isNot(contains('за период нет')));
      expect(empty, contains('у 2 оплаченных посещений возвраты не проверены'));
      expect(empty, contains('Это НЕ значит'));
      final caveat = journalTotalsCaveat(
        hasMore: false,
        offline: false,
        loaded: 3,
        moneyUnknown: 0,
        uncheckedHidden: 2,
      );
      expect(caveat, contains('Ещё у 2 оплаченных посещений'));
      // Зеркало: все платежи прочитаны — «нет» честное.
      final checked = <JournalRow>[
        row(
          visit(id: 'v3'),
          VisitMoneyFacts.known(<Payment>[payment(id: 'p3', visitId: 'v3')]),
        ),
      ];
      expect(journalUncheckedHidden(checked, JournalStatus.refunded), 0);
      expect(
        journalEmptyText(
          hasMore: false,
          offline: false,
          filter: JournalStatus.refunded,
          patientPicked: false,
        ),
        'Посещений со статусом «Возвращено» за период нет',
      );
    });
  });

  group('права и навигация', () {
    tearDown(() {
      ClinicScope.isPlatformAdmin = false;
      ClinicScope.current = null;
      ClinicScope.homeClinic = null;
    });

    test('оплатить — те же права, что у «Оплатить» в Регистратуре', () {
      final cashier = user(<String>[
        'payments.read',
        'payments.create',
        'visits.read',
        'visits.update',
      ]);
      final registrar = user(<String>['visits.read', 'visits.update']);
      final payNoVisit = user(<String>['payments.create', 'visits.read']);
      expect(journalCanPay(cashier, cashModuleOn: true), isTrue);
      expect(journalCanPay(cashier, cashModuleOn: false), isFalse);
      expect(journalCanPay(registrar, cashModuleOn: true), isFalse);
      expect(journalCanPay(payNoVisit, cashModuleOn: true), isFalse);
      expect(journalCanPay(null, cashModuleOn: true), isFalse);
    });

    test('отменить — visits.update; директор (только чтение) — нет', () {
      expect(journalCanCancel(user(<String>['visits.update'])), isTrue);
      expect(
        journalCanCancel(user(<String>['visits.read', 'dashboard.view'])),
        isFalse,
      );
    });

    test('владелец платформы в чужой клинике кнопок записи не видит', () {
      final owner = AuthUser(
        id: 'o',
        email: 'o@c.kg',
        fullName: 'Владелец',
        isSuperuser: true,
        isPlatformAdmin: true,
      );
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibn';
      expect(journalCanPay(owner, cashModuleOn: true), isFalse);
      expect(journalCanCancel(owner), isFalse);
      ClinicScope.current = 'default';
      expect(journalCanPay(owner, cashModuleOn: true), isTrue);
    });

    test('пункт меню: право visits.read и модуль Регистратуры', () {
      expect(kAppDestinations.map((d) => d.route), contains('/visit-journal'));
      expect(kRouteModule['/visit-journal'], kModReception);
      final all = kAllModules.toSet();
      final reader = user(<String>['visits.read']);
      expect(shellRouteAllowed('/visit-journal', reader, all), isTrue);
      expect(
        shellRouteAllowed(
          '/visit-journal',
          reader,
          all.difference(<String>{kModReception}),
        ),
        isFalse,
      );
      expect(
        shellRouteAllowed(
          '/visit-journal',
          user(<String>['patients.read']),
          all,
        ),
        isFalse,
      );
      // Журнал не становится домом: Регистратура с тем же правом — раньше.
      final order = kAppDestinations.map((d) => d.route).toList();
      expect(
        order.indexOf('/reception'),
        lessThan(order.indexOf('/visit-journal')),
      );
    });
  });

  group('экран журнала', () {
    setUp(() => ClinicScope.current = 'c1');
    tearDown(() => ClinicScope.current = null);

    Widget app(_FakeRepo repo, AuthUser u, {Set<String>? modules}) =>
        ProviderScope(
          overrides: <Override>[
            authControllerProvider.overrideWith(() => _FakeAuth(u)),
            currentClinicProvider.overrideWith(
              (ref) => Stream<Clinic?>.value(
                Clinic(
                  id: 'c1',
                  name: 'Ибн Сина',
                  type: 'hepatology',
                  subtitle: '',
                  modules: modules ?? kAllModules.toSet(),
                ),
              ),
            ),
            visitJournalRepositoryProvider.overrideWithValue(repo),
          ],
          child: const MaterialApp(home: VisitJournalScreen()),
        );

    final cashier = user(<String>[
      'payments.read',
      'payments.create',
      'visits.read',
      'visits.update',
      'patients.read',
    ]);

    testWidgets('усечённый период — «за период их больше» и «Загрузить ещё»', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[
            visit(id: 'v1', status: kVisitAwaitingPayment, day: '2026-12-02'),
          ],
          hasMore: true,
          cursor: null,
          offline: false,
        ),
      );
      await tester.pumpWidget(app(repo, cashier));
      await tester.pumpAndSettle();
      expect(find.textContaining('за период их больше'), findsWidgets);
      expect(find.text('Загрузить ещё'), findsOneWidget);
      expect(find.text('Оплатить'), findsOneWidget);
      expect(find.text('Отменить'), findsOneWidget);
    });

    // Сверка 09.12, §2 строка 2: «Ожидает результатов» в журнале.
    final registrarLab = user(<String>[
      'visits.read',
      'visits.update',
      'patients.read',
      'orders.read',
    ]);
    LabOrder labOrder(String id, String status, {String? resultId}) => LabOrder(
      id: id,
      patientId: 'pat1',
      patientName: 'Пациент',
      visitId: 'v1',
      kind: kOrderKindAnalysis,
      analysisTypeName: 'ОАК',
      status: status,
      day: '2026-12-02',
      resultId: resultId,
    );

    testWidgets('лаборатория взяла материал — «Ожидает результатов» и '
        'строка «внесены 0 из 2»', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo =
          _FakeRepo(
              page: JournalPage(
                visits: <Visit>[visit(id: 'v1')],
                hasMore: false,
                cursor: null,
                offline: false,
              ),
            )
            ..lab = <String, VisitLabFacts>{
              'v1': VisitLabFacts.known(<LabOrder>[
                labOrder('o1', kOrderCollected),
                labOrder('o2', kOrderOrdered),
              ]),
            };
      await tester.pumpWidget(app(repo, registrarLab));
      await tester.pumpAndSettle();
      expect(repo.labOnAsked, isTrue);
      expect(
        find.widgetWithText(VisitStatusBadge, 'Ожидает результатов'),
        findsOneWidget,
      );
      expect(find.widgetWithText(VisitStatusBadge, 'Оплачен?'), findsNothing);
      expect(find.text('Анализы: результаты внесены: 0 из 2'), findsOneWidget);
      // Отбор и итоги — по-прежнему «Оплачен» (деньги), не по анализам.
    });

    testWidgets('регистратор: все результаты внесены — «Результаты внесены», '
        'утверждение не проверено словами', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo =
          _FakeRepo(
              page: JournalPage(
                visits: <Visit>[visit(id: 'v1')],
                hasMore: false,
                cursor: null,
                offline: false,
              ),
            )
            ..lab = <String, VisitLabFacts>{
              'v1': VisitLabFacts.known(<LabOrder>[
                labOrder('o1', kOrderResulted, resultId: 'a1'),
              ], approvalGap: LabApprovalGap.noAccess),
            };
      await tester.pumpWidget(app(repo, registrarLab));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(VisitStatusBadge, 'Результаты внесены'),
        findsOneWidget,
      );
      expect(find.textContaining('Результаты готовы'), findsNothing);
      expect(
        find.textContaining(
          'утверждение не проверено — результаты вашей '
          'роли не видны',
        ),
        findsOneWidget,
      );
    });

    testWidgets('клиника без «Лабораторного процесса» — назначения не '
        'спрашиваются, статус прежний', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo =
          _FakeRepo(
              page: JournalPage(
                visits: <Visit>[visit(id: 'v1')],
                hasMore: false,
                cursor: null,
                offline: false,
              ),
            )
            ..lab = <String, VisitLabFacts>{
              'v1': VisitLabFacts.known(<LabOrder>[
                labOrder('o1', kOrderCollected),
              ]),
            };
      await tester.pumpWidget(
        app(
          repo,
          registrarLab,
          modules: kAllModules.toSet()..remove(kModLabWorkflow),
        ),
      );
      await tester.pumpAndSettle();
      expect(repo.labOnAsked, isFalse);
      expect(find.textContaining('Ожидает результатов'), findsNothing);
      expect(find.widgetWithText(VisitStatusBadge, 'Оплачен?'), findsOneWidget);
    });

    testWidgets('возвращённый визит в журнале — не «Оплачен»', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[visit(id: 'v1')],
          hasMore: false,
          cursor: null,
          offline: false,
        ),
        money: <String, VisitMoneyFacts>{
          'v1': VisitMoneyFacts.known(<Payment>[
            payment(status: kPayRefunded, refundedAmount: 1500),
          ]),
        },
      );
      await tester.pumpWidget(app(repo, cashier));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(VisitStatusBadge, 'Возвращено'),
        findsOneWidget,
      );
      expect(find.widgetWithText(VisitStatusBadge, 'Оплачен'), findsNothing);
      // Оплатить и отменить оплаченный (возвращённый) визит нельзя.
      expect(find.text('Оплатить'), findsNothing);
      expect(find.text('Отменить'), findsNothing);
    });

    testWidgets('регистратор без кассы: «Оплатить» нет, возвраты — словами', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final registrar = user(<String>[
        'visits.read',
        'visits.update',
        'patients.read',
      ]);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[
            visit(id: 'v1'),
            visit(id: 'v2', status: kVisitAwaitingPayment),
          ],
          hasMore: false,
          cursor: null,
          offline: false,
        ),
      );
      await tester.pumpWidget(app(repo, registrar));
      await tester.pumpAndSettle();
      expect(repo.canReadPaymentsAsked, isFalse);
      expect(find.text('Оплатить'), findsNothing);
      expect(find.text('Отменить'), findsOneWidget);
      expect(find.textContaining('касса вашей роли не видна'), findsWidgets);
    });

    testWidgets('регистратор без кассы, отбор «Возвращено» — не «нет», а '
        '«возвраты не проверены»', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final registrar = user(<String>[
        'visits.read',
        'visits.update',
        'patients.read',
      ]);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[
            visit(id: 'v1'),
            visit(id: 'v2'),
          ],
          hasMore: false,
          cursor: null,
          offline: false,
        ),
      );
      await tester.pumpWidget(app(repo, registrar));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Все статусы').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Возвращено').last);
      await tester.pumpAndSettle();
      expect(
        find.text('Посещений со статусом «Возвращено» за период нет'),
        findsNothing,
      );
      expect(
        find.textContaining('Это НЕ значит, что возвратов не было'),
        findsOneWidget,
      );
      expect(find.textContaining('Ещё у 2 оплаченных посещений'), findsOne);
    });

    // Интеграция фазы 1: «Загрузить ещё» перезаписывал признак «нет связи»
    // ответом последней страницы, и строки первой (из кэша) теряли оговорку.
    testWidgets('«нет связи» первой страницы не пропадает после «Загрузить '
        'ещё» с сервера', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[visit(id: 'v1', status: kVisitAwaitingPayment)],
          hasMore: true,
          cursor: null,
          offline: true,
        ),
      );
      await tester.pumpWidget(app(repo, cashier));
      await tester.pumpAndSettle();
      expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
      repo.page = JournalPage(
        visits: <Visit>[visit(id: 'v2', status: kVisitAwaitingPayment)],
        hasMore: false,
        cursor: null,
        offline: false,
      );
      await tester.tap(find.text('Загрузить ещё'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Нет связи с сервером'), findsOneWidget);
    });

    testWidgets('смена фильтра и сбой — строки прежнего фильтра не остаются '
        'под новым', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _FakeRepo(
        page: JournalPage(
          visits: <Visit>[visit(id: 'v1', status: kVisitAwaitingPayment)],
          hasMore: false,
          cursor: null,
          offline: false,
        ),
      );
      await tester.pumpWidget(app(repo, cashier));
      await tester.pumpAndSettle();
      expect(find.textContaining('Асанова Айгуль'), findsOneWidget);
      repo.error = StateError('нет связи');
      await tester.tap(find.text('Вчера'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Журнал не загрузился'), findsOneWidget);
      expect(find.textContaining('Асанова Айгуль'), findsNothing);
    });

    testWidgets('сбой загрузки — «это не «посещений нет»»', (tester) async {
      final repo = _FakeRepo(error: StateError('нет связи'));
      await tester.pumpWidget(app(repo, cashier));
      await tester.pumpAndSettle();
      expect(find.textContaining('Журнал не загрузился'), findsOneWidget);
      expect(find.textContaining('посещений нет'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
    });
  });
}

class _FakeAuth extends AuthController {
  _FakeAuth(this.u);

  final AuthUser u;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, u);
}

class _FakeRepo implements VisitJournalRepository {
  _FakeRepo({this.page, this.money = const {}, this.error});

  /// Страница ответа; тест может подменить её между «Загрузить ещё».
  JournalPage? page;
  final Map<String, VisitMoneyFacts> money;
  Object? error;
  bool canReadPaymentsAsked = false;

  @override
  Future<JournalPage> periodPage(
    DateRange range, {
    Set<String>? statuses,
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async {
    if (error != null) throw error!;
    return page!;
  }

  @override
  Future<JournalPage> patientPeriodPage(
    String patientId,
    DateRange range, {
    int limit = kJournalPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async => page!;

  @override
  Future<JournalPage> patientPage(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async => page!;

  @override
  Future<Map<String, VisitMoneyFacts>> moneyFor(
    Iterable<Visit> visits, {
    required bool cashModuleOn,
    required bool canReadPayments,
  }) async {
    canReadPaymentsAsked = canReadPayments;
    if (!canReadPayments) {
      return <String, VisitMoneyFacts>{
        for (final v in visits)
          if (visitNeedsMoneyFacts(v, cashModuleOn: cashModuleOn))
            v.id: const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess),
      };
    }
    return money;
  }

  @override
  Future<PaymentsPage> patientPayments(
    String patientId, {
    int limit = kPatientHistoryPageSize,
    DocumentSnapshot<Map<String, dynamic>>? after,
  }) async => const PaymentsPage(
    payments: <Payment>[],
    unreadable: 0,
    hasMore: false,
    cursor: null,
    offline: false,
  );

  @override
  Future<Map<String, String>?> staffNames() async => const <String, String>{};

  /// Что экран спросил о назначениях: `labOn` — `null`, если не спрашивал.
  bool? labOnAsked;
  Map<String, VisitLabFacts> lab = const <String, VisitLabFacts>{};

  @override
  Future<Map<String, VisitLabFacts>> labFor(
    Iterable<Visit> visits, {
    required bool labOn,
    required bool canReadOrders,
    required bool canReadAnalyses,
  }) async {
    labOnAsked = labOn;
    return labOn && canReadOrders ? lab : const <String, VisitLabFacts>{};
  }

  @override
  Future<({Map<String, LabResultFact> facts, LabApprovalGap? gap})> resultFacts(
    List<String> ids,
  ) async => (facts: const <String, LabResultFact>{}, gap: null);
  @override
  Stream<({Map<String, LabResultFact> facts, LabApprovalGap? gap})>
  watchResultFacts(List<String> ids) =>
      Stream.value((facts: const <String, LabResultFact>{}, gap: null));
}
