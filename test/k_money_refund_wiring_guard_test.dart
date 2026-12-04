import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Сторож проводки возврата по строкам (K1, фаза 4б «Ибн Сина»), которую не
/// проверить без Firestore.
///
/// Чистые функции покрыты тестами (`k1_refund_lines_test.dart`):
/// `refundLinesFreshProblem` отказывает на уже возвращённой строке, а
/// `buildRefundWrite` — на непрочитанных прежних строках. А то, что
/// `RefundsRepository.refund` ЧИТАЕТ строки прежних возвратов с сервера и
/// отдаёт их этой проверке ДО пакета записи, не держал ни один тест: фейка
/// Firestore у репозитория нет.
///
/// ЗАЧЕМ. Ревью фазы 4б нашло возврат «Глюкозы» второй раз: окно читает
/// прежние строки один раз, при открытии, и запись сверяла выбор только с
/// самим платежом. Исправление — свежее чтение строк в `refund()` и сверка в
/// `buildRefundWrite`. Если из `refund()` уйдёт `previousLines:` (или
/// чтение заменят пустым списком), все тесты останутся зелёными, а деньги
/// за строку снова уйдут дважды. Правила этого не поймают: строки они не
/// пересчитывают (циклов нет).
///
/// Разбор текстовый, как у `lab3_tx_wiring_guard_test.dart`. Каждая
/// проверка сама доказывает, что видит то, что охраняет: та же функция на
/// испорченном тексте обязана найти дефект.
void main() {
  final repoSrc = File(
    'lib/features/payments/data/refunds_repository.dart',
  ).readAsStringSync();
  final docsSrc = File(
    'lib/features/payments/data/cash_docs.dart',
  ).readAsStringSync();

  group('RefundsRepository.refund: строки прежних возвратов — с сервера, в '
      'сверку, до пакета', () {
    test('проводка на месте', () {
      expect(refundWiringProblems(repoSrc), isEmpty);
    });

    test('сторож видит поломку: без previousLines, без чтения, чтение из '
        'кэша, без сверки перед пакетом', () {
      String broken(String from, String to) {
        final s = repoSrc.replaceFirst(from, to);
        expect(s, isNot(repoSrc), reason: 'нет текста «$from»');
        return s;
      }

      expect(
        refundWiringProblems(broken('previousLines: previousLines,', '')),
        isNotEmpty,
      );
      expect(
        refundWiringProblems(
          broken(
            'await refundedLines(payment.id)',
            'const <List<RefundLine>?>[]',
          ),
        ),
        isNotEmpty,
      );
      expect(refundWiringProblems(broken('lines: lines,', '')), isNotEmpty);
      expect(
        refundWiringProblems(broken('payment: fresh,', 'payment: payment,')),
        isNotEmpty,
      );
      expect(
        refundWiringProblems(broken('final write = buildRefundWrite(', '(')),
        isNotEmpty,
      );
      // Чтение строк из кэша: окно, открытое до чужого возврата, вернуло
      // бы строку второй раз.
      final at = repoSrc.indexOf('Future<PreviousRefundLines> refundedLines(');
      expect(at, greaterThanOrEqualTo(0));
      final cached =
          repoSrc.substring(0, at) +
          repoSrc.substring(at).replaceFirst('.get(_server)', '.get()');
      expect(refundWiringProblems(cached), isNotEmpty);
      // Пакет пишет не проверенный документ.
      expect(
        refundWiringProblems(
          broken('..set(rref, write.refundDoc)', '..set(rref, {})'),
        ),
        isNotEmpty,
      );
    });
  });

  group('buildRefundWrite: непрочитанные строки — отказ; сверка свежих — до '
      'документа', () {
    test('проводка на месте', () {
      expect(buildWriteProblems(docsSrc), isEmpty);
    });

    test('сторож видит поломку: без отказа на null, без сверки, без броска '
        'по её ответу', () {
      String broken(String from, String to) {
        final s = docsSrc.replaceFirst(from, to);
        expect(s, isNot(docsSrc), reason: 'нет текста «$from»');
        return s;
      }

      expect(
        buildWriteProblems(
          broken('if (previousLines == null) {', 'if (false) {'),
        ),
        isNotEmpty,
      );
      expect(
        buildWriteProblems(
          broken('if (problem != null) throw PaymentException(problem);', ''),
        ),
        isNotEmpty,
      );
      expect(
        buildWriteProblems(
          broken('previous: previousLines,', 'previous: const [],'),
        ),
        isNotEmpty,
      );
      expect(
        buildWriteProblems(
          broken(
            'final problem = refundLinesFreshProblem(',
            'final problem = _skip(',
          ),
        ),
        isNotEmpty,
      );
    });
  });
}

/// Тело метода класса по [signature] — до следующего члена класса (по
/// отступу в два пробела, как в `lab3_tx_wiring_guard_test.dart`).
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

/// Тело функции верхнего уровня по [signature] — до закрывающей `}` в
/// начале строки.
String _topLevelBody(String src, String signature) {
  final start = src.indexOf(signature);
  if (start < 0) return '';
  final end = src.indexOf('\n}\n', start);
  return src.substring(start, end < 0 ? src.length : end);
}

/// Аргументы вызова `name(` в [body] — до парной закрывающей скобки.
String _callArgs(String body, String name) {
  final start = body.indexOf('$name(');
  if (start < 0) return '';
  var depth = 0;
  for (var i = start + name.length; i < body.length; i++) {
    final ch = body[i];
    if (ch == '(') depth++;
    if (ch == ')') {
      depth--;
      if (depth == 0) return body.substring(start, i + 1);
    }
  }
  return body.substring(start);
}

/// Проблемы проводки возврата в `RefundsRepository.refund`.
List<String> refundWiringProblems(String src) {
  final body = _methodBody(src, 'Future<PaymentRefund> refund(');
  if (body.isEmpty) return ['не найден RefundsRepository.refund'];
  final problems = <String>[];

  final read = RegExp(
    r'final previousLines = \([^;]*\?\s*null\s*:\s*await refundedLines\('
    r'payment\.id\);',
  ).firstMatch(body);
  if (read == null) {
    problems.add(
      'строки прежних возвратов не читаются refundedLines(payment.id) '
      'при возврате по строкам',
    );
  }

  final reader = _methodBody(src, 'Future<PreviousRefundLines> refundedLines(');
  if (reader.isEmpty) {
    problems.add('не найден RefundsRepository.refundedLines');
  } else {
    if (!reader.contains('.get(_server)')) {
      problems.add('refundedLines читает не с сервера');
    }
    if (!reader.contains("'payment_id', isEqualTo: paymentId")) {
      problems.add('refundedLines читает не возвраты этого платежа');
    }
  }

  final callAt = body.indexOf('final write = buildRefundWrite(');
  final args = _callArgs(body, 'buildRefundWrite');
  if (callAt < 0 || args.isEmpty) {
    problems.add('нет вызова buildRefundWrite (сверки строк) в refund()');
  } else {
    for (final a in const <String>[
      'payment: fresh,',
      'lines: lines,',
      'previousLines: previousLines,',
    ]) {
      if (!args.contains(a)) {
        problems.add('buildRefundWrite вызывается без «$a»');
      }
    }
  }

  final batchAt = body.indexOf('_db.batch()');
  final commitAt = body.indexOf('batch.commit()');
  if (batchAt < 0 || commitAt < 0) {
    problems.add('нет пакета записи возврата');
  } else {
    if (read != null && read.start > batchAt) {
      problems.add('строки прежних возвратов читаются после пакета');
    }
    if (callAt >= 0 && callAt > batchAt) {
      problems.add('сверка строк (buildRefundWrite) — после пакета');
    }
    if (commitAt < batchAt) problems.add('commit раньше пакета');
    if (!body.contains('..set(rref, write.refundDoc)')) {
      problems.add('пакет пишет не проверенный документ возврата');
    }
  }
  return problems;
}

/// Проблемы сверки строк в `buildRefundWrite` (cash_docs.dart).
List<String> buildWriteProblems(String src) {
  final body = _topLevelBody(src, 'RefundWrite buildRefundWrite(');
  if (body.isEmpty) return ['не найден buildRefundWrite'];
  final problems = <String>[];
  if (!body.contains(
    'final picked = (lines == null || lines.isEmpty) ? null : lines;',
  )) {
    problems.add('выбор строк берётся не из lines');
  }
  final pickedAt = body.indexOf('if (picked != null) {');
  final nullRefuse = RegExp(
    r'if \(previousLines == null\) \{\s*throw ',
  ).firstMatch(body);
  final check = body.indexOf('final problem = refundLinesFreshProblem(');
  final args = _callArgs(body, 'refundLinesFreshProblem');
  final thrown = body.indexOf(
    'if (problem != null) throw PaymentException(problem);',
  );
  final docAt = body.indexOf('final refundDoc =');
  if (pickedAt < 0) problems.add('нет ветки возврата по строкам');
  if (nullRefuse == null) {
    problems.add('непрочитанные строки прежних возвратов не дают отказа');
  }
  if (check < 0) {
    problems.add('нет сверки refundLinesFreshProblem');
  } else {
    for (final a in const <String>[
      'payment: payment,',
      'previous: previousLines,',
      'picked: picked,',
    ]) {
      if (!args.contains(a)) {
        problems.add('refundLinesFreshProblem вызывается без «$a»');
      }
    }
  }
  if (thrown < 0) problems.add('ответ сверки не превращается в отказ');
  if (docAt < 0) {
    problems.add('не найден документ возврата');
  } else {
    for (final (name, at) in <(String, int)>[
      ('отказ на непрочитанных строках', nullRefuse?.start ?? -1),
      ('сверка', check),
      ('отказ по сверке', thrown),
    ]) {
      if (at >= 0 && (at > docAt || (pickedAt >= 0 && at < pickedAt))) {
        problems.add('$name — не в ветке строк до документа возврата');
      }
    }
    if (nullRefuse != null && check >= 0 && nullRefuse.start > check) {
      problems.add('отказ на непрочитанных строках — после сверки');
    }
  }
  return problems;
}
