import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Правила для выкатки — копия firestore.rules без строк-комментариев
/// (tool/rules_for_deploy.mjs), потому что Firebase не принимает правила
/// больше 262 144 байт. 04.12.2026 выкатка остановилась именно на этом:
/// правила с пояснениями доросли до 340 КБ, и никто не знал, пока сервер не
/// отказал.
///
/// Сторож держит три вещи:
///  * копия укладывается в предел С ЗАПАСОМ — рост правил виден в тестах, а
///    не на выкатке;
///  * копия отличается от исходника ТОЛЬКО убранными строками-комментариями
///    и пустыми строками: каждая строка кода на месте и в том же порядке
///    (эмулятор проверяет исходник, на сервер уходит копия);
///  * выкатка правил и индексов идёт через firebase.deploy.json, который
///    указывает на копию: голый «firebase deploy --only firestore:rules»
///    снова упёрся бы в предел.
const int kFirebaseRulesLimit = 262144;
const int kDeployBudget = 240000;

String stripRules(String source) {
  final out = <String>[];
  for (final line in source.split('\n')) {
    final t = line.trim();
    if (t.isEmpty || t.startsWith('//')) continue;
    out.add(line.endsWith('\r') ? line.substring(0, line.length - 1) : line);
  }
  return '${out.join('\n')}\n';
}

void main() {
  final source = File('firestore.rules').readAsStringSync();
  final stripped = stripRules(source);

  test('правила для выкатки укладываются в предел Firebase с запасом', () {
    final bytes = utf8.encode(stripped).length;
    expect(
      bytes,
      lessThan(kDeployBudget),
      reason:
          'firestore.rules без комментариев — $bytes байт, предел Firebase '
          '$kFirebaseRulesLimit (сторож требует меньше $kDeployBudget): '
          'сократите правила, иначе выкатка остановится на индексах',
    );
  });

  test(
    'копия = исходник без строк-комментариев: код на месте и по порядку',
    () {
      final code = <String>[
        for (final l in source.split('\n'))
          if (l.trim().isNotEmpty && !l.trim().startsWith('//'))
            l.endsWith('\r') ? l.substring(0, l.length - 1) : l,
      ];
      final kept = stripped.split('\n')..removeLast();
      expect(kept, code);
      // Ничего не похоже на комментарий, оставшийся отдельной строкой.
      expect(kept.where((l) => l.trim().startsWith('//')), isEmpty);
    },
  );

  test('скрипт выкатки и Dart-сторож режут правила одинаково', () {
    final js = File('tool/rules_for_deploy.mjs').readAsStringSync();
    expect(js, contains("t === '' || t.startsWith('//')"));
    expect(js, contains('DEPLOY_BUDGET = $kDeployBudget'));
    expect(js, contains('DEPLOY_LIMIT = $kFirebaseRulesLimit'));
  });

  test(
    'правила и индексы выкатываются через firebase.deploy.json с копией',
    () {
      final deployCfg =
          jsonDecode(File('firebase.deploy.json').readAsStringSync())
              as Map<String, dynamic>;
      final mainCfg =
          jsonDecode(File('firebase.json').readAsStringSync())
              as Map<String, dynamic>;
      final fs = deployCfg['firestore'] as Map<String, dynamic>;
      expect(fs['rules'], 'build/deploy/firestore.rules');
      expect(
        fs['indexes'],
        (mainCfg['firestore'] as Map<String, dynamic>)['indexes'],
      );
      final sh = File('tool/deploy.sh').readAsStringSync();
      expect(sh, contains('node tool/rules_for_deploy.mjs'));
      final firestoreDeploys = RegExp(
        r'firebase deploy --only firestore:(rules|indexes)[^\n]*',
      ).allMatches(sh).map((m) => m.group(0)!).toList();
      expect(firestoreDeploys, hasLength(2));
      for (final cmd in firestoreDeploys) {
        expect(cmd, contains('--config firebase.deploy.json'), reason: cmd);
      }
      // Копия готовится ДО первой команды, которая компилирует правила.
      expect(
        sh.indexOf('node tool/rules_for_deploy.mjs'),
        lessThan(sh.indexOf('firebase deploy --only firestore:indexes')),
      );
    },
  );
}
