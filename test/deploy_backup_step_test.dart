// Сторож шага «резервная копия базы» в tool/deploy.sh (сверка 09.12, §2
// п. 1): ни одна выкатка индексов, правил или приложения — без снятой и
// проверенной копии Firestore. Раньше копию снимали руками «как перед каждым
// подэтапом» (PHASE5*.md), и ничто не мешало о ней забыть.
//
// Две части. Порядок команд — по тексту скрипта (без комментариев и
// heredoc, как в m5_update_contract_test.dart). Поведение остановок — запуском
// самого deploy.sh в bash с подменёнными flutter/firebase/gcloud/netlify:
// каждый сценарий обрывается на шаге 0, до сборки, и подмены записывают,
// что их звали, — ни сборки, ни выкатки быть не должно. Нет bash — вторая
// часть пропускается.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// Строки скрипта без комментариев и heredoc — судим по командам.
List<String> _code(String src) {
  final out = <String>[];
  String? heredocEnd;
  for (final raw in src.split('\n')) {
    final line = raw.trim();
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

int _first(List<String> code, String needle) =>
    code.indexWhere((l) => l.contains(needle));

void main() {
  final deploy = _read('tool/deploy.sh');
  final code = _code(deploy);

  group('deploy.sh: копия базы — до индексов, правил и приложения', () {
    final build = _first(code, 'flutter build web');
    final firstDeploy = _first(code, 'firebase deploy');
    final netlify = _first(code, 'netlify deploy --prod');
    final take = _first(code, '--out="\$BACKUP_DIR" --execute');
    final verifyTaken = _first(code, 'verify_backup "\$BACKUP_FILE"');
    final stage = _first(code, 'DEPLOY_STAGE="backup"');

    test('копия снимается после сборки и до первой выкатки', () {
      expect(take, isNot(-1), reason: 'deploy.sh не снимает копию');
      expect(build, isNot(-1));
      expect(firstDeploy, isNot(-1));
      expect(take, greaterThan(build));
      expect(take, lessThan(firstDeploy));
      expect(take, lessThan(netlify));
      expect(stage, allOf(greaterThan(build), lessThan(take)));
      // Тот же скрипт копии и сразу отдельная проверка снятого файла.
      expect(code[take - 1], contains('node tool/backup_firestore.js'));
      expect(verifyTaken, allOf(greaterThan(take), lessThan(firstDeploy)));
    });

    test('проверка — --verify с возрастом снимка; токен не печатается', () {
      final fn = RegExp(
        r'verify_backup\(\) \{[\s\S]*?\n\}',
      ).firstMatch(deploy)?.group(0);
      expect(fn, isNotNull);
      expect(fn, contains('--verify="\$1"'));
      expect(fn, contains('--max-age-hours="\$BACKUP_MAX_AGE_HOURS"'));
      expect(fn, contains('--key-file="\$BACKUP_KEY_FILE"'));
      // Токен — только в окружение процесса копии.
      expect(
        code.where((l) => l.contains('echo') && l.contains('token')),
        isEmpty,
      );
      expect(code[take - 1], startsWith('TOKEN="\$token"'));
    });

    test('BACKUP_DONE проверяется до сборки; без него ключ и папка — тоже', () {
      for (final needle in <String>[
        '[ ! -f "\$BACKUP_DONE" ]',
        'verify_backup "\$BACKUP_DONE"',
        '[ ! -f "\$BACKUP_KEY_FILE" ]',
        '[ ! -d "\$BACKUP_DIR" ]',
      ]) {
        final at = _first(code, needle);
        expect(at, isNot(-1), reason: needle);
        expect(at, lessThan(build), reason: '$needle — после сборки');
      }
      // node — среди обязательных программ шага 0.
      expect(
        code.firstWhere((l) => l.startsWith('for tool in ')),
        contains(' node;'),
      );
    });

    test('сбой копии — своя остановка: прод не тронут, как продолжить', () {
      expect(deploy, contains('ОСТАНОВКА на резервной копии'));
      expect(deploy, contains('BACKUP_DONE=<файл .cadmir-backup>'));
      // Итог и откат называют копию.
      expect(deploy, contains('Копия базы до выкатки: \$BACKUP_FILE'));
    });
  });

  group('deploy.sh в bash: остановки шага 0 — ни сборки, ни выкатки', () {
    late Directory tmp;
    late String stubDir;
    late String logFile;
    late String key;

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('cadmir-deploy-guard-');
      stubDir = '${tmp.path}/stubs';
      Directory(stubDir).createSync();
      logFile = '${tmp.path}/calls.log';
      File(logFile).writeAsStringSync('');
      // Подмены: пишут вызов в журнал и отвечают «успех». Входы проверяются
      // только командами чтения — им достаточно кода 0.
      for (final name in <String>['flutter', 'firebase', 'gcloud', 'netlify']) {
        final f = File('$stubDir/$name');
        f.writeAsStringSync(
          '#!/usr/bin/env bash\n'
          'echo "$name \$*" >> "\$STUB_LOG"\n'
          'if [ "$name \$1 \$2" = "gcloud auth print-access-token" ]; then echo fake-token; fi\n'
          'exit 0\n',
        );
      }
      Directory('${tmp.path}/backups').createSync();
      final keyDir = Directory('${tmp.path}/key')..createSync();
      key = '${keyDir.path}/backup.key';
      final r = await Process.run('node', <String>[
        'tool/backup_firestore.js',
        '--new-key',
        '--key-file=$key',
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    });

    tearDownAll(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    /// Запуск deploy.sh с подменами впереди PATH. null — bash недоступен.
    Future<ProcessResult?> runDeploy(Map<String, String> env) async {
      final base = <String, String>{
        'MIGRATION_ACK': 'finance-2026-12',
        'CLINIC_CLOSED': 'yes',
        // Не боевой проект и не сайт клиники — даже если подмена не сработала.
        'PROJECT': 'demo-deploy-guard',
        'NETLIFY_SITE': 'demo-site',
        'STUB_DIR': stubDir,
        'STUB_LOG': logFile,
        'BACKUP_KEY_FILE': key,
        'BACKUP_DIR': '${tmp.path}/backups',
        // Переменные копии оператора (BACKUP_DONE при выкатке) не должны
        // протекать во вложенный запуск: пустое значение = «не задано».
        'BACKUP_DONE': '',
        'BACKUP_MAX_AGE_HOURS': '6',
      };
      File(logFile).writeAsStringSync('');
      try {
        final r = await Process.run(
          'bash',
          <String>[
            '-c',
            r'd="$(cygpath -u "$STUB_DIR" 2>/dev/null || echo "$STUB_DIR")"; '
                r'chmod +x "$d"/*; PATH="$d:$PATH"; export PATH; '
                r'command -v firebase | grep -q "$d" || { echo NO_STUBS; exit 99; }; '
                'bash tool/deploy.sh </dev/null',
          ],
          environment: <String, String>{...base, ...env},
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        if (r.exitCode == 99 && '${r.stdout}'.contains('NO_STUBS')) {
          return null;
        }
        return r;
      } on ProcessException {
        return null;
      }
    }

    void expectNothingBuiltOrDeployed() {
      final calls = File(logFile).readAsStringSync();
      expect(calls, isNot(contains('flutter build')));
      expect(calls, isNot(contains('flutter pub get')));
      expect(calls, isNot(contains('firebase deploy')));
      expect(calls, isNot(contains('netlify deploy')));
      expect(calls, isNot(contains('print-access-token')));
    }

    test('BACKUP_DONE на несуществующий файл — остановка до сборки', () async {
      final r = await runDeploy(<String, String>{
        'BACKUP_DONE': '${tmp.path}/no-such.cadmir-backup',
      });
      if (r == null) {
        markTestSkipped('bash с подменами недоступен');
        return;
      }
      expect(r.exitCode, 4, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stdout}', contains('такого файла нет'));
      expectNothingBuiltOrDeployed();
    });

    test(
      'BACKUP_DONE — не копия (или не этим ключом) — остановка до сборки',
      () async {
        final fake = File('${tmp.path}/fake.cadmir-backup')
          ..writeAsStringSync('не копия');
        final r = await runDeploy(<String, String>{'BACKUP_DONE': fake.path});
        if (r == null) {
          markTestSkipped('bash с подменами недоступен');
          return;
        }
        expect(r.exitCode, 6, reason: '${r.stdout}\n${r.stderr}');
        expect('${r.stdout}', contains('не прошёл проверку'));
        expectNothingBuiltOrDeployed();
      },
    );

    test('нет ключа копии — остановка до сборки', () async {
      final r = await runDeploy(<String, String>{
        'BACKUP_KEY_FILE': '${tmp.path}/no-key/backup.key',
      });
      if (r == null) {
        markTestSkipped('bash с подменами недоступен');
        return;
      }
      expect(r.exitCode, 4, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stdout}', contains('нет ключа'));
      expectNothingBuiltOrDeployed();
    });

    test('тесты выкатки идут без переменных копии оператора', () {
      final code = File('tool/deploy.sh').readAsStringSync();
      final unset = code.indexOf('env -u BACKUP_DONE');
      expect(unset, greaterThan(0));
      expect(
        code.indexOf('flutter test --concurrency=1', unset),
        greaterThan(unset),
      );
    });

    test('нет папки копий — остановка до сборки', () async {
      final r = await runDeploy(<String, String>{
        'BACKUP_DIR': '${tmp.path}/no-such-dir',
      });
      if (r == null) {
        markTestSkipped('bash с подменами недоступен');
        return;
      }
      expect(r.exitCode, 4, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stdout}', contains('нет папки'));
      expectNothingBuiltOrDeployed();
    });
  });
}
