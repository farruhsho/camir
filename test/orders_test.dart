import 'dart:io';

import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

LabOrder _order({
  String id = 'o1',
  String status = kOrderOrdered,
  String priority = kOrderRoutine,
  String day = '2026-08-07',
  String patientName = 'Иванов И.',
}) => LabOrder(
  id: id,
  patientId: 'p1',
  patientName: patientName,
  kind: kOrderKindAnalysis,
  analysisTypeName: 'ОАК (панель)',
  status: status,
  priority: priority,
  day: day,
);

void main() {
  group('Маршрут статусов заказа', () {
    test('ordered ведёт только в «материал взят» или в отмену', () {
      expect(canTransitionOrder(kOrderOrdered, kOrderCollected), isTrue);
      expect(canTransitionOrder(kOrderOrdered, kOrderCancelled), isTrue);
      // Хранимого «оплачено» больше нет (фаза 0 «Ибн Сина»): переход давал
      // «оплаченное» назначение без платежа любому с orders.write.
      expect(canTransitionOrder(kOrderOrdered, kOrderPaid), isFalse);
      // Оплату не пропустить: в работу — только через «материал взят».
      expect(canTransitionOrder(kOrderOrdered, kOrderInProgress), isFalse);
      expect(canTransitionOrder(kOrderOrdered, kOrderResulted), isFalse);
    });

    test('«материал взят» ведёт в работу или в отмену', () {
      expect(canTransitionOrder(kOrderCollected, kOrderInProgress), isTrue);
      expect(canTransitionOrder(kOrderCollected, kOrderCancelled), isTrue);
      expect(canTransitionOrder(kOrderCollected, kOrderResulted), isFalse);
      expect(canTransitionOrder(kOrderCollected, kOrderPaid), isFalse);
    });

    test('в «оплачено» не входит ни один статус — из старого только выход', () {
      for (final from in kOrderTransitions.keys) {
        expect(canTransitionOrder(from, kOrderPaid), isFalse, reason: from);
      }
      expect(canTransitionOrder(kOrderPaid, kOrderInProgress), isTrue);
      expect(canTransitionOrder(kOrderPaid, kOrderCancelled), isTrue);
    });

    test('маршрут клиента совпадает с orderStepOk в firestore.rules', () {
      // Правила — граница; клиент проверяет маршрут ДО записи, чтобы вместо
      // «недостаточно прав» прийти с понятной ошибкой. Разойдутся — кнопка
      // будет вести в отказ, или правило пропустит то, чего клиент не
      // покажет. Сверяем пары (из → в), выписанные в правилах.
      final rules = File(
        'firestore.rules',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final body = RegExp(
        r'function orderStepOk\(was, now\)\s*\{(.*?)\n    \}',
        dotAll: true,
      ).firstMatch(rules)?.group(1);
      expect(body, isNotNull, reason: 'orderStepOk не найдена в правилах');
      // Каждая ветка — «(was == 'из' && … 'в' …)»: всё, что в кавычках до
      // следующего «was ==», — статусы, в которые из неё можно перейти.
      final pairs = <String>{};
      for (final chunk in body!.split("was == '").skip(1)) {
        final q = chunk.indexOf("'");
        final from = chunk.substring(0, q);
        for (final to in RegExp(
          r"'([a-z_]+)'",
        ).allMatches(chunk.substring(q + 1))) {
          pairs.add('$from→${to.group(1)}');
        }
      }
      final client = <String>{
        for (final e in kOrderTransitions.entries)
          for (final to in e.value) '${e.key}→$to',
      };
      expect(pairs.length, greaterThan(5), reason: 'сломан разбор правил');
      expect(client, pairs);
    });

    test('результат вносится только из «в работе»', () {
      expect(canTransitionOrder(kOrderInProgress, kOrderResulted), isTrue);
      expect(canTransitionOrder(kOrderPaid, kOrderResulted), isFalse);
    });

    test('закрытый заказ не воскрешается', () {
      // Иначе по одному назначению можно было бы выдать второй результат.
      for (final to in <String>[
        kOrderOrdered,
        kOrderCollected,
        kOrderPaid,
        kOrderInProgress,
        kOrderCancelled,
      ]) {
        expect(canTransitionOrder(kOrderResulted, to), isFalse, reason: to);
      }
      for (final to in <String>[
        kOrderOrdered,
        kOrderCollected,
        kOrderPaid,
        kOrderInProgress,
      ]) {
        expect(canTransitionOrder(kOrderCancelled, to), isFalse, reason: to);
      }
    });

    test('обратных переходов нет', () {
      expect(canTransitionOrder(kOrderPaid, kOrderOrdered), isFalse);
      expect(canTransitionOrder(kOrderCollected, kOrderOrdered), isFalse);
      expect(canTransitionOrder(kOrderInProgress, kOrderCollected), isFalse);
      expect(canTransitionOrder(kOrderInProgress, kOrderPaid), isFalse);
    });

    test('неизвестный статус не открывает переходов', () {
      expect(canTransitionOrder('legacy', kOrderPaid), isFalse);
    });

    test('canMoveTo согласован с таблицей переходов', () {
      expect(_order(status: kOrderPaid).canMoveTo(kOrderInProgress), isTrue);
      expect(_order(status: kOrderPaid).canMoveTo(kOrderResulted), isFalse);
      expect(_order().canMoveTo(kOrderInProgress), isFalse);
      expect(_order().canMoveTo(kOrderCollected), isTrue);
    });

    test(
      'в работу можно взять из «назначено», «материал взят» и старого «оплачено»',
      () {
        // Кнопка «В работу» и скан пробирки: из «назначено» репозиторий сам
        // проходит «материал взят».
        expect(_order().canTakeInWork, isTrue);
        expect(_order(status: kOrderCollected).canTakeInWork, isTrue);
        expect(_order(status: kOrderPaid).canTakeInWork, isTrue);
        expect(_order(status: kOrderInProgress).canTakeInWork, isFalse);
        expect(_order(status: kOrderResulted).canTakeInWork, isFalse);
        expect(_order(status: kOrderCancelled).canTakeInWork, isFalse);
      },
    );
  });

  group('Предикаты заказа', () {
    test('открытость и ожидание оплаты', () {
      expect(_order().isOpen, isTrue);
      expect(_order().awaitsPayment, isTrue);
      expect(_order(status: kOrderPaid).awaitsPayment, isFalse);
      expect(_order(status: kOrderResulted).isOpen, isFalse);
      expect(_order(status: kOrderCancelled).isOpen, isFalse);
    });

    test('срочность', () {
      expect(_order(priority: kOrderCito).isCito, isTrue);
      expect(_order().isCito, isFalse);
    });

    test('у каждого статуса есть подпись и цвет', () {
      for (final st in <String>[
        kOrderOrdered,
        kOrderCollected,
        kOrderPaid,
        kOrderInProgress,
        kOrderResulted,
        kOrderCancelled,
      ]) {
        expect(kOrderStatusLabels[st], isNotNull, reason: st);
        expect(kOrderStatusKind[st], isNotNull, reason: st);
      }
    });
  });

  group('Отказ «материал взят» — понятным текстом', () {
    // Найдено проверкой фазы 0: отказ бросался как StateError, и лаборант
    // читал «Bad state: Материал …». А на web ошибка Firestore приходит и
    // без типа — тогда ветка `on FirebaseException` не срабатывала вовсе, и
    // вместо «приём не оплачен» выходило общее «Недостаточно прав».
    test('сообщение без «Bad state»', () {
      final e = OrderException(orderCollectDeniedMessage('АЛТ'));
      expect(e.toString(), startsWith('Материал по назначению «АЛТ»'));
      expect(friendlyError(e), e.message);
      expect(friendlyError(e), isNot(contains('Bad state')));
    });

    test('отказ правил узнаётся и по коду, и по тексту', () {
      expect(
        isPermissionDenied(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        ),
        isTrue,
      );
      expect(
        isPermissionDenied(
          FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
        ),
        isFalse,
      );
      // Не типизированная ошибка web.
      expect(
        isPermissionDenied(
          Exception(
            'Dart exception thrown from converted Future: '
            '[cloud_firestore/permission-denied] Missing or insufficient '
            'permissions.',
          ),
        ),
        isTrue,
      );
      expect(isPermissionDenied(Exception('network down')), isFalse);
    });
  });

  group('Сортировка рабочего списка', () {
    test('cito поднимается наверх независимо от даты', () {
      final list = <LabOrder>[
        _order(id: 'a', day: '2026-08-01'),
        _order(id: 'b', day: '2026-08-07', priority: kOrderCito),
      ]..sort(compareOrdersForWorklist);
      expect(list.first.id, 'b');
    });

    test('внутри одной срочности — самые давние первыми', () {
      // Иначе свежие назначения всё время перекрывали бы старые, и заказ
      // «залёживался» бы навсегда.
      final list = <LabOrder>[
        _order(id: 'new', day: '2026-08-07'),
        _order(id: 'old', day: '2026-07-01'),
      ]..sort(compareOrdersForWorklist);
      expect(list.first.id, 'old');
    });

    test('при равных дате и срочности — по алфавиту', () {
      final list = <LabOrder>[
        _order(id: 'b', patientName: 'Борисов'),
        _order(id: 'a', patientName: 'Алексеев'),
      ]..sort(compareOrdersForWorklist);
      expect(list.first.patientName, 'Алексеев');
    });
  });

  group('Сериализация', () {
    test('round-trip сохраняет связи', () {
      const o = LabOrder(
        id: 'o1',
        patientId: 'p1',
        patientName: 'Иванов И.',
        mrn: '00042',
        visitId: 'v1',
        kind: kOrderKindFibroscan,
        analysisTypeId: 't1',
        analysisTypeName: 'Эластометрия печени',
        serviceId: 'svc-1',
        priority: kOrderCito,
        status: kOrderInProgress,
        day: '2026-08-07',
        paymentId: 'pay-1',
        resultId: 'res-1',
      );
      final back = LabOrder.fromMap({...o.toMap(), 'id': o.id});
      expect(back.patientId, 'p1');
      expect(back.visitId, 'v1');
      expect(back.serviceId, 'svc-1');
      expect(back.paymentId, 'pay-1');
      expect(back.resultId, 'res-1');
      expect(back.isCito, isTrue);
      expect(back.kindLabel, 'Эластометрия');
    });

    test('связь с результатом сохраняется в обе стороны', () {
      // По заказу видно, каким документом он закрыт; обратную сторону —
      // `AnalysisRecord.orderId` — проверяет analyses-тест.
      const o = LabOrder(
        id: 'o1',
        patientId: 'p1',
        patientName: 'Иванов',
        kind: kOrderKindAnalysis,
        analysisTypeName: 'АЛТ',
        status: kOrderResulted,
        day: '2026-08-07',
        resultId: 'analysis-77',
      );
      expect(
        LabOrder.fromMap({...o.toMap(), 'id': o.id}).resultId,
        'analysis-77',
      );
      expect(o.isOpen, isFalse);
    });

    test('минимальный документ читается без падения', () {
      final o = LabOrder.fromMap(<String, dynamic>{
        'id': 'x',
        'patient_id': 'p1',
        'patient_name': 'Петров',
        'analysis_type_name': 'АЛТ',
        'day': '2026-08-07',
      });
      expect(o.status, kOrderOrdered, reason: 'дефолт — «назначено»');
      expect(o.kind, kOrderKindAnalysis);
      expect(o.priority, kOrderRoutine);
      expect(o.paymentId, isNull);
    });
  });
}
