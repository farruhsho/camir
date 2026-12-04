import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож проводки транзакций фазы 3 «Ибн Сина», которую не проверить без
/// Firestore: чистые функции (`visitLabOrderDoc`, `planOrderCollection`)
/// тестами покрыты, а то, что репозиторий их ВЫЗЫВАЕТ и пишет их результат
/// внутри своей транзакции, — нет.
///
/// ЗАЧЕМ. Проверка интеграции фазы 3 заменила в `VisitRepository.create`
/// цикл записи назначений на цикл по пустому списку — и все тесты остались
/// зелёными: регистрация «Ибн Сина» писала бы «В лабораторию назначено
/// анализов: 3», а назначений не было бы ни одного, и правила этого не
/// заметили бы (назначение без приёма им не нужно). Так же молча прошло
/// удаление шага счётчика из взятия материала — там отказ правил лаборант
/// прочитал бы как «приём не оплачен».
///
/// Разбор текстовый. Каждая проверка сама доказывает, что видит то, что
/// охраняет: та же функция на испорченном тексте обязана найти дефект.
void main() {
  final visitSrc = File(
    'lib/features/visits/data/visit_repository.dart',
  ).readAsStringSync();
  final ordersSrc = File(
    'lib/features/orders/data/orders_repository.dart',
  ).readAsStringSync();

  group('Регистрация: назначения пишутся в транзакции посещения (P1)', () {
    test('цикл по назначениям посещения пишет visitLabOrderDoc в tx', () {
      expect(visitOrdersProblems(visitSrc), isEmpty);
    });

    test('сторож видит поломку: цикл по пустому списку, без tx.set, вне '
        'транзакции', () {
      final empty = visitSrc.replaceFirst(
        'for (final o in orders) {',
        'for (final o in const <LabOrderDraft>[]) {',
      );
      expect(empty, isNot(visitSrc));
      expect(visitOrdersProblems(empty), isNotEmpty);

      final noSet = visitSrc.replaceFirst(
        RegExp(r"tx\.set\(\s*_db\.collection\('orders'\)"),
        "_db.collection('orders')",
      );
      expect(noSet, isNot(visitSrc));
      expect(visitOrdersProblems(noSet), isNotEmpty);

      final noDraft = visitSrc.replaceFirst(
        'final orders = labOrders ?? const <LabOrderDraft>[];',
        'final orders = const <LabOrderDraft>[];',
      );
      expect(noDraft, isNot(visitSrc));
      expect(visitOrdersProblems(noDraft), isNotEmpty);
    });
  });

  group('Взятие материала: шаг счётчика и назначение — одной транзакцией '
      '(P2)', () {
    test('collectNumbered пишет счётчик и назначение в tx', () {
      expect(collectionProblems(ordersSrc), isEmpty);
    });

    test('сторож видит поломку: без шага счётчика, без правки назначения', () {
      final noCounter = ordersSrc.replaceFirst(
        'tx.set(counterRef, w.counterData, SetOptions(merge: true));',
        '',
      );
      expect(noCounter, isNot(ordersSrc));
      expect(collectionProblems(noCounter), isNotEmpty);

      final noOrder = ordersSrc.replaceFirst(
        'tx.update(orderRef, w.orderUpdate);',
        '',
      );
      expect(noOrder, isNot(ordersSrc));
      expect(collectionProblems(noOrder), isNotEmpty);
    });
  });
}

/// Тело метода [name] (от сигнатуры до следующего метода класса) — грубо,
/// по отступу в два пробела у следующего члена класса.
String _methodBody(String src, String signature) {
  final start = src.indexOf(signature);
  if (start < 0) return '';
  final next =
      RegExp(
            r'\n  (?:Future|static|void|String|bool|int|[A-Z]\w*'
            r'(?:<[^>]*>)?\??) \w+\(|\n  /// ',
          )
          .allMatches(src, start + signature.length)
          .map((m) => m.start)
          .firstWhere((_) => true, orElse: () => src.length);
  return src.substring(start, next);
}

/// Проблемы проводки назначений в `VisitRepository.create`.
List<String> visitOrdersProblems(String src) {
  final body = _methodBody(src, 'Future<Visit> create(');
  final problems = <String>[];
  if (body.isEmpty) return ['не найден VisitRepository.create'];
  if (!body.contains('final orders = labOrders ?? const <LabOrderDraft>[];')) {
    problems.add('назначения посещения берутся не из labOrders');
  }
  final tx = body.indexOf('runTransaction(');
  final loop = RegExp(
    r"for \(final o in orders\) \{\s*tx\.set\(\s*_db\.collection\('orders'\)"
    r'\.doc\(\),\s*visitLabOrderDoc\(\s*draft: o,\s*visitId: docRef\.id,',
  ).firstMatch(body);
  final txEnd = body.indexOf('} on FirebaseException');
  if (tx < 0) problems.add('нет транзакции посещения');
  if (loop == null) {
    problems.add('нет цикла tx.set(orders, visitLabOrderDoc(draft: o, …))');
  } else if (tx < 0 || loop.start < tx || (txEnd >= 0 && loop.start > txEnd)) {
    problems.add('назначения пишутся вне транзакции посещения');
  }
  return problems;
}

/// Проблемы проводки взятия материала в `OrdersRepository.collectNumbered`.
List<String> collectionProblems(String src) {
  final body = _methodBody(src, 'Future<LabOrder> collectNumbered(');
  if (body.isEmpty) return ['не найден OrdersRepository.collectNumbered'];
  final problems = <String>[];
  final tx = body.indexOf('runTransaction<CollectionTxOutcome>(');
  final txEnd = body.indexOf('} catch (e)');
  if (tx < 0 || txEnd < 0) return ['нет транзакции взятия материала'];
  final inTx = body.substring(tx, txEnd);
  if (!inTx.contains(
    'tx.set(counterRef, w.counterData, SetOptions(merge: true));',
  )) {
    problems.add('шаг счётчика исследований не пишется в транзакции');
  }
  if (!inTx.contains('tx.update(orderRef, w.orderUpdate);')) {
    problems.add('назначение не переводится в транзакции');
  }
  if (!inTx.contains('planOrderCollection(')) {
    problems.add('записи не из planOrderCollection');
  }
  return problems;
}
