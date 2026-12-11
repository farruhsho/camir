// Сверка 09.12, §2 строка 2 и §6 этап 3: статус посещения «Ожидает
// результатов» / «Результаты готовы» — выводится из назначений посещения и
// утверждения их результатов, только у клиники с «Лабораторным процессом».
// Регистратору результаты не видны: «Результаты внесены» и «утверждение не
// проверено» словами, а не «готовы».

import 'package:cadmir/core/widgets/koz_widgets.dart';
import 'dart:async';

import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/visit_journal/data/visit_journal_repository.dart';
import 'package:cadmir/features/orders/presentation/reception_lab_orders.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal.dart';
import 'package:cadmir/features/visit_journal/domain/visit_journal_status.dart';
import 'package:cadmir/features/visit_journal/domain/visit_lab_status.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:cadmir/features/visits/domain/visit_queue_money.dart';
import 'package:cadmir/features/visits/presentation/visit_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _day = '2026-12-09';

Visit _visit({String status = kVisitPaid, String id = 'v1'}) => Visit(
  id: id,
  patientId: 'pat1',
  mrn: '000123',
  patientName: 'Пациент Тестовый',
  birthYear: 1990,
  serviceName: 'ОАК, Глюкоза',
  servicePrice: 900,
  status: status,
  queueNumber: 3,
  day: _day,
  paymentId: status == kVisitPaid || status == kVisitDone ? 'p1' : null,
);

Payment _pay({num refunded = 0}) => Payment(
  id: 'p1',
  patientName: 'Пациент Тестовый',
  visitId: 'v1',
  items: const <PaymentItem>[PaymentItem(service: 'ОАК', price: 900)],
  total: 900,
  method: kPayCash,
  status: refunded >= 900 ? kPayRefunded : kPayPaid,
  day: _day,
  refundedAmount: refunded,
);

LabOrder _order(
  String id,
  String status, {
  String visitId = 'v1',
  String? resultId,
  String kind = kOrderKindAnalysis,
}) => LabOrder(
  id: id,
  patientId: 'pat1',
  patientName: 'Пациент Тестовый',
  visitId: visitId,
  kind: kind,
  analysisTypeName: 'ОАК',
  status: status,
  day: _day,
  resultId: resultId,
);

const _approved = LabResultFact(status: 'approved');
const _verified = LabResultFact(status: 'verified');

void main() {
  group('deriveVisitLab — этап результатов посещения', () {
    test('назначений нет (или все отменены) — этапа нет', () {
      expect(
        deriveVisitLab('v1', const VisitLabFacts.known(<LabOrder>[])),
        isNull,
      );
      expect(
        deriveVisitLab(
          'v1',
          VisitLabFacts.known(<LabOrder>[_order('o1', kOrderCancelled)]),
        ),
        isNull,
      );
    });

    test('материал не взят — «Оплачен» остаётся (подписи этапа нет)', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(<LabOrder>[
          _order('o1', kOrderOrdered),
          _order('o2', kOrderOrdered),
        ]),
      )!;
      expect(v.stage, VisitLabStage.notStarted);
      expect(v.shortLabel, isNull);
    });

    test('взят материал по одному из двух — «Ожидает результатов»', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(<LabOrder>[
          _order('o1', kOrderCollected),
          _order('o2', kOrderOrdered),
          _order('o3', kOrderCancelled),
        ]),
      )!;
      expect(v.stage, VisitLabStage.awaitingResults);
      expect(v.total, 2);
      expect(v.shortLabel, 'Ожидает результатов');
      expect(v.kind, BadgeKind.warning);
    });

    test('все внесены и утверждены — «Результаты готовы»', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(
          <LabOrder>[
            _order('o1', kOrderResulted, resultId: 'a1'),
            _order('o2', kOrderResulted, resultId: 'a2'),
          ],
          results: const <String, LabResultFact>{
            'a1': _approved,
            'a2': _approved,
          },
        ),
      )!;
      expect(v.stage, VisitLabStage.resultsReady);
      expect(v.shortLabel, 'Результаты готовы');
      expect(v.kind, BadgeKind.success);
    });

    test('внесены, но один только проверен — «Ожидает результатов», '
        'ждёт утверждения словами', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(
          <LabOrder>[
            _order('o1', kOrderResulted, resultId: 'a1'),
            _order('o2', kOrderResulted, resultId: 'a2'),
          ],
          results: const <String, LabResultFact>{
            'a1': _approved,
            'a2': _verified,
          },
        ),
      )!;
      expect(v.stage, VisitLabStage.awaitingResults);
      expect(v.note, contains('ждут утверждения: 1'));
    });

    test('утверждённый, но погашенный или заменённый — не «готово»', () {
      for (final fact in const <LabResultFact>[
        LabResultFact(status: 'approved', voided: true),
        LabResultFact(status: 'approved', superseded: true),
      ]) {
        final v = deriveVisitLab(
          'v1',
          VisitLabFacts.known(
            <LabOrder>[_order('o1', kOrderResulted, resultId: 'a1')],
            results: <String, LabResultFact>{'a1': fact},
          ),
        )!;
        expect(v.stage, isNot(VisitLabStage.resultsReady));
      }
    });

    test('LabResultFact.fromMap читает гашение и замену редакцией', () {
      expect(
        LabResultFact.fromMap(const <String, dynamic>{
          'status': 'approved',
        }).approved,
        isTrue,
      );
      expect(
        LabResultFact.fromMap(const <String, dynamic>{
          'status': 'approved',
          'superseded_by_id': 'a2',
        }).approved,
        isFalse,
      );
      expect(
        LabResultFact.fromMap(const <String, dynamic>{
          'status': 'approved',
          'voided': true,
        }).approved,
        isFalse,
      );
    });

    test('регистратор (результаты не видны) — «Результаты внесены», '
        'НЕ «готовы»', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(<LabOrder>[
          _order('o1', kOrderResulted, resultId: 'a1'),
        ], approvalGap: LabApprovalGap.noAccess),
      )!;
      expect(v.stage, VisitLabStage.resultsEntered);
      expect(v.shortLabel, 'Результаты внесены');
      expect(v.note, contains('утверждение не проверено'));
      expect(v.note, contains('вашей роли не видны'));
    });

    test('результат не прочитан — «внесены», утверждение не проверено', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(<LabOrder>[
          _order('o1', kOrderResulted, resultId: 'a1'),
        ]),
      )!;
      expect(v.stage, VisitLabStage.resultsEntered);
      expect(v.unchecked, 1);
    });

    test('эластометрия закрывается без утверждения — готова', () {
      final v = deriveVisitLab(
        'v1',
        VisitLabFacts.known(<LabOrder>[
          _order(
            'o1',
            kOrderResulted,
            resultId: 'f1',
            kind: kOrderKindFibroscan,
          ),
        ], approvalGap: LabApprovalGap.noAccess),
      )!;
      expect(v.stage, VisitLabStage.resultsReady);
    });

    test('назначения не загрузились — «статус результатов неизвестен», '
        'а не «Оплачен»', () {
      final v = deriveVisitLab(
        'v1',
        const VisitLabFacts.unknown(VisitLabUnknown.failed),
      )!;
      expect(v.stage, VisitLabStage.unknown);
      expect(v.shortLabel, isNot('Оплачен'));
      expect(v.note, contains('статус результатов неизвестен'));
    });

    test('назначения чужого посещения не считаются', () {
      expect(
        deriveVisitLab(
          'v1',
          VisitLabFacts.known(<LabOrder>[
            _order('o1', kOrderCollected, visitId: 'v2'),
          ]),
        ),
        isNull,
      );
    });

    test('labResultIdsToCheck — только внесённые лабораторные', () {
      expect(
        labResultIdsToCheck(<LabOrder>[
          _order('o1', kOrderResulted, resultId: 'b'),
          _order('o2', kOrderResulted, resultId: 'a'),
          _order('o3', kOrderInProgress, resultId: 'c'),
          _order(
            'o4',
            kOrderResulted,
            resultId: 'f',
            kind: kOrderKindFibroscan,
          ),
          _order('o5', kOrderResulted),
        ]),
        <String>['a', 'b'],
      );
    });
  });

  group('deriveVisitStatus с этапом результатов', () {
    final collecting = VisitLabFacts.known(<LabOrder>[
      _order('o1', kOrderInProgress),
    ]);

    test('оплачен + в работе — «Ожидает результатов», статус для отбора и '
        'итогов — по-прежнему «Оплачен»', () {
      final s = deriveVisitStatus(
        _visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[_pay()]),
        lab: collecting,
      );
      expect(s.status, JournalStatus.paid);
      expect(s.shortLabel, 'Ожидает результатов');
      expect(s.label, startsWith('Ожидает результатов'));
      expect(s.kind, BadgeKind.warning);
      expect(s.labNote, isNotNull);
      expect(
        journalRowMatches(
          JournalRow(visit: _visit(), status: s),
          JournalStatus.paid,
        ),
        isTrue,
      );
      expect(
        journalTotals(<JournalRow>[
          JournalRow(visit: _visit(), status: s),
        ]).paidSum,
        900,
      );
    });

    test('без фактов назначений — прежний «Оплачен» (клиника без модуля)', () {
      final s = deriveVisitStatus(
        _visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[_pay()]),
      );
      expect(s.label, 'Оплачен');
      expect(s.labShown, isFalse);
      expect(s.labNote, isNull);
    });

    test('возврат важнее анализов — «Возвращено»', () {
      final s = deriveVisitStatus(
        _visit(),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[_pay(refunded: 900)]),
        lab: collecting,
      );
      expect(s.status, JournalStatus.refunded);
      expect(s.shortLabel, 'Возвращено');
      expect(s.labShown, isFalse);
    });

    test('завершённый остаётся «Завершён»', () {
      final s = deriveVisitStatus(
        _visit(status: kVisitDone),
        cashModuleOn: true,
        money: VisitMoneyFacts.known(<Payment>[_pay()]),
        lab: collecting,
      );
      expect(s.shortLabel, 'Завершён');
      expect(s.labShown, isFalse);
    });

    test('возвраты не проверены — этап на значке, оговорка о деньгах в '
        'полной подписи', () {
      final s = deriveVisitStatus(
        _visit(),
        cashModuleOn: true,
        money: const VisitMoneyFacts.unknown(VisitMoneyUnknown.noAccess),
        lab: collecting,
      );
      expect(s.shortLabel, 'Ожидает результатов');
      expect(s.label, contains('возвраты не проверены'));
      expect(s.note, contains('возвраты не проверены'));
    });
  });

  group('Регистратура: факты плитки из назначений дня', () {
    final orders = <String, List<LabOrder>>{
      'v1': <LabOrder>[_order('o1', kOrderResulted, resultId: 'a1')],
    };

    test('клиника без модуля (подписки нет) — фактов нет', () {
      expect(receptionLabFacts(null, 'v1', canReadAnalyses: true), isNull);
    });

    test('назначения дня ещё грузятся — фактов нет; сбой — «неизвестно»', () {
      expect(
        receptionLabFacts(
          const AsyncValue<Map<String, List<LabOrder>>>.loading(),
          'v1',
          canReadAnalyses: false,
        ),
        isNull,
      );
      final failed = receptionLabFacts(
        AsyncValue<Map<String, List<LabOrder>>>.error('x', StackTrace.empty),
        'v1',
        canReadAnalyses: false,
      )!;
      expect(failed.unknown, VisitLabUnknown.failed);
    });

    test(
      'регистратор — «утверждение не проверено», результаты не читаются',
      () {
        final f = receptionLabFacts(
          AsyncValue.data(orders),
          'v1',
          canReadAnalyses: false,
        )!;
        expect(f.approvalGap, LabApprovalGap.noAccess);
        expect(receptionResultIdsKey(orders), 'a1');
      },
    );

    test('роль с результатами — утверждение из чтения', () {
      final f = receptionLabFacts(
        AsyncValue.data(orders),
        'v1',
        canReadAnalyses: true,
        results: const AsyncValue.data((
          facts: <String, LabResultFact>{'a1': _approved},
          gap: null,
        )),
      )!;
      expect(deriveVisitLab('v1', f)!.stage, VisitLabStage.resultsReady);
      final loading = receptionLabFacts(
        AsyncValue.data(orders),
        'v1',
        canReadAnalyses: true,
        results: const AsyncValue.loading(),
      )!;
      expect(loading.approvalGap, LabApprovalGap.loading);
    });

    test(
      'утверждение после загрузки — «Результаты готовы» без «Обновить»',
      () async {
        // Ревью сверки: утверждение меняет только analyses, ключ назначений
        // прежний — провайдер обязан быть живым, а не разовым чтением.
        final live =
            StreamController<
              ({Map<String, LabResultFact> facts, LabApprovalGap? gap})
            >();
        final repo = _LiveRepo(live.stream);
        final c = ProviderContainer(
          overrides: [visitJournalRepositoryProvider.overrideWithValue(repo)],
        );
        addTearDown(c.dispose);
        addTearDown(live.close);
        final key = receptionResultIdsKey(orders)!;
        final sub = c.listen(todayLabResultFactsProvider(key), (_, _) {});
        addTearDown(sub.close);
        VisitLabStage? stage() => deriveVisitLab(
          'v1',
          receptionLabFacts(
            AsyncValue.data(orders),
            'v1',
            canReadAnalyses: true,
            results: c.read(todayLabResultFactsProvider(key)),
          )!,
        )!.stage;

        live.add((facts: const {'a1': _verified}, gap: null));
        await Future<void>.delayed(Duration.zero);
        expect(stage(), VisitLabStage.awaitingResults);
        live.add((facts: const {'a1': _approved}, gap: null));
        await Future<void>.delayed(Duration.zero);
        expect(stage(), VisitLabStage.resultsReady);
        expect(repo.watched, <List<String>>[
          <String>['a1'],
        ]);
      },
    );

    test('внесённых результатов нет — ключа нет', () {
      expect(
        receptionResultIdsKey(<String, List<LabOrder>>{
          'v1': <LabOrder>[_order('o1', kOrderCollected)],
        }),
        isNull,
      );
    });
  });

  group('плитка Регистратуры', () {
    Future<void> pump(WidgetTester tester, VisitLabFacts? lab) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VisitTile(
                visit: _visit(),
                money: queueVisitStatus(
                  _visit(),
                  cashModuleOn: true,
                  day: QueueDayPayments.known(<Payment>[_pay()]),
                  lab: lab,
                ),
              ),
            ),
          ),
        );

    testWidgets('в работе — «Ожидает результатов» вместо «Оплачено»', (
      tester,
    ) async {
      await pump(
        tester,
        VisitLabFacts.known(<LabOrder>[_order('o1', kOrderCollected)]),
      );
      expect(find.text('Ожидает результатов'), findsOneWidget);
      expect(find.text('Оплачено'), findsNothing);
    });

    testWidgets('все утверждены — «Результаты готовы»', (tester) async {
      await pump(
        tester,
        VisitLabFacts.known(
          <LabOrder>[_order('o1', kOrderResulted, resultId: 'a1')],
          results: const <String, LabResultFact>{'a1': _approved},
        ),
      );
      expect(find.text('Результаты готовы'), findsOneWidget);
    });

    testWidgets('без фактов (клиника без модуля) — «Оплачено», как было', (
      tester,
    ) async {
      await pump(tester, null);
      expect(find.text('Оплачено'), findsOneWidget);
      expect(find.textContaining('результат'), findsNothing);
    });
  });
}

class _LiveRepo implements VisitJournalRepository {
  _LiveRepo(this.stream);

  final Stream<({Map<String, LabResultFact> facts, LabApprovalGap? gap})>
  stream;
  final watched = <List<String>>[];

  @override
  Stream<({Map<String, LabResultFact> facts, LabApprovalGap? gap})>
  watchResultFacts(List<String> ids) {
    watched.add(ids);
    return stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
