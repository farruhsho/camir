// Установщик «Цадмир на рабочем столе» (web/desktop) отдаётся ФАЙЛОМ и без
// долгого кэша — и на Firebase Hosting (firebase.json), и на Netlify
// (web/_headers → build/web/_headers). Без Content-Disposition браузер мог бы
// открыть .ps1 страницей вместо сохранения, а с кэшем после выкатки
// раздавался бы прежний установщик.
//
// Сторожит и tool/deploy.sh: он пишет build/web/_headers ПОСЛЕ сборки. Пиши
// он файл заново только с правилом версии — правила установщика, которые
// сборка скопировала из web/_headers, молча пропали бы с Netlify.
import 'dart:convert';
import 'dart:io';

import 'package:cadmir/core/update/build_id.dart';
import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

/// Файлы установщика, как они лягут на сайт (build/web/desktop/…).
List<String> _desktopFiles() =>
    Directory('web/desktop')
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toList()
      ..sort();

/// Блоки web/_headers: путь → заголовки (Netlify: путь с начала строки,
/// заголовки с отступом, # — комментарий).
Map<String, Map<String, String>> _netlifyHeaders(String src) {
  final out = <String, Map<String, String>>{};
  String? path;
  for (final raw in const LineSplitter().convert(src)) {
    final line = raw.trimRight();
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith(' ') && !line.startsWith('\t')) {
      path = line.trim();
      out[path] = <String, String>{};
      continue;
    }
    final at = line.indexOf(':');
    expect(path, isNotNull, reason: 'заголовок без пути: $line');
    out[path]![line.substring(0, at).trim()] = line.substring(at + 1).trim();
  }
  return out;
}

void main() {
  test('в web/desktop — установщик, его исходник и значок', () {
    expect(_desktopFiles(), <String>[
      'cadmir-install.cmd',
      'cadmir-install.ps1',
      'cadmir.ico',
    ]);
  });

  group('Firebase Hosting (firebase.json)', () {
    final hosting =
        (jsonDecode(_read('firebase.json')) as Map<String, dynamic>)['hosting']
            as Map<String, dynamic>;
    final rules = (hosting['headers'] as List).cast<Map<String, dynamic>>();

    Map<String, String> headersOf(
      Map<String, dynamic> rule,
    ) => <String, String>{
      for (final h in (rule['headers'] as List).cast<Map<String, dynamic>>())
        h['key'] as String: h['value'] as String,
    };

    test('/desktop/** — файлом (attachment), без долгого кэша', () {
      final rule = rules.singleWhere((r) => r['source'] == '/desktop/**');
      final h = headersOf(rule);
      expect(h['Content-Disposition'], 'attachment');
      expect(h['Cache-Control'], 'no-cache');
      expect(h['X-Content-Type-Options'], 'nosniff');
      // m5_update_contract_test читает у правила ПЕРВЫЙ заголовок как
      // Cache-Control.
      expect(((rule['headers'] as List).first as Map)['key'], 'Cache-Control');
      // Hosting применяет последнее подходящее правило: общее ** не должно
      // стоять ниже и перебивать кэш установщика.
      final all = rules.indexWhere((r) => r['source'] == '**');
      expect(rules.indexOf(rule), greaterThan(all));
    });

    test('файлы установщика публикуются: ignore их не отсекает', () {
      expect(hosting['public'], 'build/web');
      final ignore = (hosting['ignore'] as List).cast<String>();
      expect(ignore, isNot(contains('desktop/**')));
      for (final f in _desktopFiles()) {
        expect(f.startsWith('.'), isFalse, reason: '**/.* в ignore: $f');
      }
    });
  });

  group('Netlify (web/_headers и tool/deploy.sh)', () {
    test('web/_headers: /desktop/* — файлом, без долгого кэша', () {
      final h = _netlifyHeaders(_read('web/_headers'));
      expect(h.keys, contains('/desktop/*'));
      expect(h['/desktop/*'], <String, String>{
        'Cache-Control': 'no-cache',
        'Content-Disposition': 'attachment',
        'X-Content-Type-Options': 'nosniff',
      });
    });

    test('deploy.sh дописывает правило версии К web/_headers, а не вместо', () {
      final deploy = _read('tool/deploy.sh');
      final group = RegExp(
        r"\{\n  cat web/_headers\n  echo\n  cat <<'EOF'\n"
        r'/build_id\.txt\n  Cache-Control: no-cache, no-store, must-revalidate\n'
        r'EOF\n\} > build/web/_headers\n',
      );
      expect(
        group.hasMatch(deploy.replaceAll('\r\n', '\n')),
        isTrue,
        reason: 'build/web/_headers = web/_headers + правило $kBuildIdFileName',
      );
      // Других записей в build/web/_headers нет: ни перезаписи, ни дописки.
      final writes = RegExp(
        r'>>?\s*build/web/_headers',
      ).allMatches(deploy).length;
      expect(writes, 1);
    });

    test('deploy.sh: собранный _headers содержит оба правила (bash)', () async {
      final deploy = _read('tool/deploy.sh').replaceAll('\r\n', '\n');
      final block = RegExp(
        r'\{\n  cat web/_headers\n[\s\S]*?\n\} > build/web/_headers\n',
      ).firstMatch(deploy)?.group(0);
      expect(block, isNotNull);
      final tmp = Directory.systemTemp.createTempSync('cadmir_d7_hdr_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      Directory('${tmp.path}/web').createSync();
      Directory('${tmp.path}/build/web').createSync(recursive: true);
      File('web/_headers').copySync('${tmp.path}/web/_headers');
      ProcessResult r;
      try {
        r = await Process.run('bash', <String>[
          '-ec',
          block!,
        ], workingDirectory: tmp.path);
      } on ProcessException {
        markTestSkipped('bash недоступен');
        return;
      }
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final h = _netlifyHeaders(
        File('${tmp.path}/build/web/_headers').readAsStringSync(),
      );
      expect(h['/desktop/*']?['Content-Disposition'], 'attachment');
      expect(
        h['/$kBuildIdFileName']?['Cache-Control'],
        'no-cache, no-store, must-revalidate',
      );
    });
  });

  group('deploy.sh: установщик уходит на сайт с CRLF', () {
    // cmd.exe читает .cmd с одними LF неверно: длинная строка загрузчика
    // рвётся, и куски base64 выполняются как команды (проверено вручную
    // 03.12.2026: ни одного ярлыка). Git с core.autocrlf=false или Linux
    // дают в сборке LF — deploy.sh обязан привести файл к CRLF до выкатки.
    final deploy = _read('tool/deploy.sh').replaceAll('\r\n', '\n');
    final start = deploy.indexOf(
      'installer=build/web/desktop/cadmir-install.cmd',
    );
    final end = deploy.indexOf('mv "\$installer.crlf" "\$installer"\n');

    test('после сборки и до любой выкатки', () {
      expect(start, isNot(-1));
      expect(end, greaterThan(start));
      expect(start, greaterThan(deploy.indexOf('flutter build web')));
      for (final d in <String>[
        'firebase deploy --only firestore:indexes',
        'netlify deploy --prod',
        'firebase deploy --only hosting',
      ]) {
        final at = deploy.indexOf('\n$d');
        expect(at, greaterThan(end), reason: d);
      }
    });

    test(
      'LF → CRLF, CRLF не удваивается; нет файла — остановка (bash)',
      () async {
        final block =
            '${deploy.substring(start, end)}'
            'mv "\$installer.crlf" "\$installer"\n';
        final tmp = Directory.systemTemp.createTempSync('cadmir_d7_crlf_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        Future<ProcessResult?> run() async {
          try {
            return await Process.run(
              'bash',
              <String>['-ec', block],
              workingDirectory: tmp.path,
              stdoutEncoding: utf8,
              stderrEncoding: utf8,
            );
          } on ProcessException {
            return null;
          }
        }

        // Файла нет — остановка, а не молчаливая выкатка без установщика.
        final missing = await run();
        if (missing == null) {
          markTestSkipped('bash недоступен');
          return;
        }
        expect(missing.exitCode, isNot(0));
        expect(missing.stdout as String, contains('ОСТАНОВКА'));

        final dir = Directory('${tmp.path}/build/web/desktop')
          ..createSync(recursive: true);
        final file = File('${dir.path}/cadmir-install.cmd');
        final text = File(
          'web/desktop/cadmir-install.cmd',
        ).readAsStringSync().replaceAll('\r\n', '\n');
        for (final input in <String>[text, text.replaceAll('\n', '\r\n')]) {
          file.writeAsStringSync(input);
          final r = await run();
          expect(r!.exitCode, 0, reason: '${r.stderr}');
          final out = file.readAsStringSync();
          expect(out, text.replaceAll('\n', '\r\n'));
          expect(out.contains('\r\r'), isFalse);
        }
      },
    );
  });
}
