// Сторож выкатки и обновления клиента: то, что держится на согласии трёх
// файлов (tool/deploy.sh, firebase.json, lib/core/update) и ломается молча.
// Переименуй файл версии в одном месте — вкладка будет получать 404 или
// index.html, считать это «не знаем» и НИКОГДА не покажет полосу новой
// версии; ни один экранный тест этого не заметит.
//
// Находки: RV-DEPLOY-2 (вход в Netlify проверялся после выкатки правил),
// RV-ROLLOUT-3 (старая сборка из кэша service worker'а после выкатки).
import 'dart:convert';
import 'dart:io';

import 'package:cadmir/core/update/build_id.dart';
import 'package:cadmir/core/update/reload_plan.dart';
import 'package:flutter_test/flutter_test.dart';

/// Текст файла с переводами строк LF. В репозитории core.autocrlf=true, и
/// рабочая копия бывает выписана в CRLF; тогда поиск `'\n}\n'` давал −1 и
/// сторож падал с RangeError при верном коде.
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Строки скрипта без комментариев и без текста heredoc (`<<EOF` … `EOF`):
/// сторож судит по командам, а не по словам в пояснениях. Иначе команда
/// восстановления `firebase deploy …`, напечатанная в тексте для
/// оператора, сошла бы за саму выкатку.
List<String> _code(String src) {
  final out = <String>[];
  String? heredocEnd;
  for (final raw in src.split('\n')) {
    final line = raw.trimLeft().trimRight();
    if (heredocEnd != null) {
      if (line == heredocEnd) heredocEnd = null;
      continue;
    }
    if (line.isEmpty || line.startsWith('#')) continue;
    out.add(line);
    final m = RegExp(r"<<-?'?(\w+)'?").firstMatch(line);
    if (m != null) heredocEnd = m.group(1);
  }
  return out;
}

int _firstLine(List<String> code, String needle) =>
    code.indexWhere((l) => l.contains(needle));

void main() {
  final deploy = _read('tool/deploy.sh');
  final code = _code(deploy);

  group('deploy.sh: идентификатор сборки', () {
    test('сборка получает BUILD_ID, файл версии пишется после сборки', () {
      final build = _firstLine(code, 'flutter build web');
      expect(build, isNot(-1));
      expect(code[build], contains('--dart-define=BUILD_ID="\$BUILD_ID"'));
      final write = _firstLine(code, 'build/web/$kBuildIdFileName');
      expect(write, isNot(-1), reason: 'deploy.sh не пишет $kBuildIdFileName');
      // После сборки: иначе файл попадёт в список service worker'а Flutter,
      // и тот будет отдавать вкладке СТАРЫЙ идентификатор из своего кэша.
      expect(write, greaterThan(build));
      expect(code[write], contains('\$BUILD_ID'));
    });

    test(
      'идентификатор, который собирает deploy.sh, проходит parseBuildId',
      () {
        // Форма из deploy.sh: <коммит>[-dirty]-<время UTC>.
        expect(parseBuildId('abc1234567-dirty-20261203101500'), isNotNull);
        expect(parseBuildId('nogit-20261203101500'), isNotNull);
        final assign = code.firstWhere(
          (l) => l.startsWith('BUILD_ID="\${commit}'),
        );
        expect(assign, contains(r'$(date -u +%Y%m%d%H%M%S)'));
      },
    );

    test('Netlify получает запрет кэшировать файл версии', () {
      expect(deploy, contains('build/web/_headers'));
      expect(
        deploy,
        contains('/$kBuildIdFileName\n  Cache-Control: no-cache, no-store'),
      );
    });
  });

  group('deploy.sh: все предусловия — до сборки и любой выкатки', () {
    test(
      'вход в Netlify, firebase, gcloud и MIGRATION_ACK проверяются до сборки',
      () {
        final build = _firstLine(code, 'flutter build web');
        final firstDeploy = _firstLine(code, 'firebase deploy');
        expect(firstDeploy, greaterThan(build));
        for (final check in <String>[
          'MIGRATION_ACK',
          'netlify api getCurrentUser',
          'netlify api getSite',
          'firebase firestore:indexes',
          'gcloud firestore indexes composite list',
          'CLINIC_CLOSED',
        ]) {
          final at = _firstLine(code, check);
          expect(at, isNot(-1), reason: '$check не проверяется');
          expect(
            at,
            lessThan(build),
            reason: '$check проверяется после сборки',
          );
        }
      },
    );

    test(
      'сбой после правил ловит trap: клиника на старом клиенте — сказано',
      () {
        expect(deploy, contains('set -Eeuo pipefail'));
        final trap = _firstLine(code, 'trap on_deploy_error ERR');
        final rules = _firstLine(
          code,
          'firebase deploy --only firestore:rules',
        );
        expect(trap, isNot(-1));
        expect(trap, lessThan(rules));
        expect(
          deploy,
          contains('клиника на СТАРОМ клиенте — касса не работает'),
        );
      },
    );

    test('в конце и при сбое — жёсткая перезагрузка всех рабочих мест', () {
      expect(deploy, contains('Ctrl+Shift+R'));
      expect(deploy, contains('ВЫКАТЫВАТЬ ТОЛЬКО КОГДА КЛИНИКА ЗАКРЫТА'));
      final finalLines = code.sublist(_firstLine(code, 'step "7/7'));
      expect(finalLines.join('\n'), contains('reload_workplaces'));
      expect(finalLines.join('\n'), contains('after_deploy_migration'));
    });
  });

  group('firebase.json: кэш Hosting', () {
    final hosting =
        (jsonDecode(_read('firebase.json')) as Map<String, dynamic>)['hosting']
            as Map<String, dynamic>;
    final rules = (hosting['headers'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (r) => (
            source: r['source'] as String,
            value: ((r['headers'] as List).first as Map)['value'] as String,
          ),
        )
        .toList();

    /// Hosting применяет ВСЕ подходящие правила, последнее побеждает (так
    /// /flutter_service_worker.js получал годовой кэш от правила **/*.js,
    /// стоявшего ниже). Поэтому значение для пути — последнее подходящее.
    String effective(String path) {
      String? out;
      for (final r in rules) {
        if (r.source == '**' || r.source == path) out = r.value;
        if (r.source.startsWith('**/*.') && path.endsWith('.js')) out = r.value;
      }
      return out ?? '(по умолчанию Hosting: max-age=3600)';
    }

    test('файл версии, index.html и service worker не кэшируются', () {
      for (final path in <String>[
        '/$kBuildIdFileName',
        '/index.html',
        '/flutter_service_worker.js',
      ]) {
        expect(effective(path), contains('no-store'), reason: path);
      }
    });

    test('годового immutable-кэша нет: у файлов Flutter нет хеша в имени', () {
      // main.dart.js и flutter_bootstrap.js называются одинаково в каждой
      // сборке. С immutable на год браузер после снятия service worker'а
      // брал бы их из HTTP-кэша — то есть прежнюю версию.
      for (final r in rules) {
        expect(r.value, isNot(contains('immutable')), reason: r.source);
        expect(r.value, isNot(contains('max-age=31536000')), reason: r.source);
      }
      for (final path in <String>[
        '/main.dart.js',
        '/flutter_bootstrap.js',
        '/',
      ]) {
        expect(effective(path), startsWith('no-cache'), reason: path);
      }
    });

    test('_headers для Netlify не публикуется на Hosting', () {
      expect((hosting['ignore'] as List), contains('_headers'));
    });
  });

  group('волна 6: признак новой версии и шрифты иконок', () {
    final app = _read('lib/app/app.dart');
    final appTitle = RegExp(
      r"MaterialApp\.router\(\s*title: '([^']+)'",
    ).firstMatch(app)?.group(1);
    final reload = deploy.substring(
      deploy.indexOf('reload_workplaces() {'),
      deploy.indexOf('\n}\n', deploy.indexOf('reload_workplaces() {')),
    );

    test('deploy.sh называет признак, видный любой роли: название вкладки', () {
      expect(
        appTitle,
        isNotNull,
        reason: 'title у MaterialApp.router не найден',
      );
      // Название в тексте оператору — то же, что строит клиент
      // (tabTitleWithBuild): название приложения из app.dart · версия.
      expect(reload, contains('«$appTitle · \$(build_version_label)»'));
      expect(
        tabTitleWithBuild(appTitle!, 'abc1234567-20261203101500'),
        '$appTitle · версия от 03.12.2026 16:15',
      );
      // Прежний признак неверен для роли «Регистратор» (нет kkm.manage):
      // ни в тексте оператору, ни в шаге 4 PLAN §9 его больше нет.
      expect(reload, isNot(contains('регистратуры')));
      expect(
        _read('docs/finance/PLAN.md'),
        isNot(contains('Признак новой версии: у кассира')),
      );
    });

    test('deploy.sh: пустые значки на web.app — очистить кэш, не cookie', () {
      expect(
        reload,
        contains('ТОЛЬКО «Изображения и другие файлы, сохранённые в кэше»'),
      );
      expect(reload, contains('«Файлы cookie и другие'));
      expect(reload, contains('НЕ отмечать'));
      expect(reload, contains('Netlify'));
    });

    test('время в тексте deploy.sh = время в названии вкладки', () async {
      // Тот же BUILD_ID через build_version_label из deploy.sh (bash, GNU
      // date) и через buildTimeText. Нет bash — проверять нечем.
      const id = 'abc1234567-dirty-20261231200000';
      final fn = RegExp(
        r'build_version_label\(\) \{[\s\S]*?\n\}',
      ).firstMatch(deploy)?.group(0);
      expect(fn, isNotNull);
      ProcessResult r;
      try {
        r = await Process.run(
          'bash',
          <String>['-c', '$fn\nBUILD_ID="$id"; build_version_label'],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
      } on ProcessException {
        markTestSkipped('bash недоступен');
        return;
      }
      if (r.exitCode != 0 || (r.stdout as String).trim().isEmpty) {
        markTestSkipped('bash не выполнил функцию: ${r.stderr}');
        return;
      }
      expect((r.stdout as String).trim(), 'версия от ${buildTimeText(id)}');
      expect(buildTimeText(id), '01.01.2027 02:00');
    });

    test('«Обновить» перекачивает шрифты иконок, которые собирает Flutter', () {
      final pubspec = _read('pubspec.yaml');
      final paths = <String>{for (final f in kRefreshFiles) f.path};
      if (RegExp(
        r'^\s*uses-material-design:\s*true',
        multiLine: true,
      ).hasMatch(pubspec)) {
        expect(paths, contains('assets/fonts/MaterialIcons-Regular.otf'));
      }
      if (RegExp(r'^\s+cupertino_icons:', multiLine: true).hasMatch(pubspec)) {
        expect(
          paths,
          contains('assets/packages/cupertino_icons/assets/CupertinoIcons.ttf'),
        );
      }
      // Веб-часть берёт список отсюда, а не держит свой: иначе шрифты снова
      // выпали бы из перекачки молча.
      final web = _read('lib/core/update/update_platform_web.dart');
      expect(web, contains('for (final file in kRefreshFiles)'));
      expect(web, contains("cache: 'reload'"));
      expect(web, isNot(contains("'main.dart.js'")));
    });
  });

  group('app.dart: полоса новой версии над всем приложением', () {
    test(
      'NewVersionBanner стоит в builder MaterialApp — на входе и после него',
      () {
        final app = _read('lib/app/app.dart');
        final builder = app.indexOf('builder: (context, child)');
        expect(builder, isNot(-1));
        final tail = app.substring(builder);
        expect(
          tail.indexOf('NewVersionBanner('),
          allOf(isNot(-1), lessThan(tail.indexOf('),\n    );'))),
        );
      },
    );
  });
}
