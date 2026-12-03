// «Цадмир на рабочем столе»: установщик ярлыка web/desktop/cadmir-install.cmd.
//
// .cmd запускается двойным щелчком, а читать человеку удобно .ps1. Их
// согласие держит этот тест: в .cmd лежит ровно .ps1 в base64 (UTF-16LE).
// Поправил .ps1 и не пересобрал .cmd — клиника скачает прежний установщик, а
// ревью увидит новый текст. Пересобрать:
//   flutter test test/d7_desktop_installer_test.dart --update-goldens
//
// ПОЧЕМУ НЕ ОДНА СТРОКА `powershell -EncodedCommand <весь скрипт>`. cmd.exe
// не читает строки длиннее 8191 знака, а скрипт с русскими пояснениями в
// base64 UTF-16LE — больше 20 000. Поэтому -EncodedCommand несёт короткий
// загрузчик, а сам скрипт лежит строками `::PS1 …` после `exit /b`: cmd до
// них не доходит, загрузчик читает их из файла (путь — через переменную
// окружения, так кириллица и кавычки в пути ничего не ломают).
//
// На Windows тест ещё и запускает настоящий .cmd «вхолостую»: CADMIR_TEST_ROOT
// уводит рабочий стол, меню «Пуск» и %LOCALAPPDATA% во временную папку, и
// проверяются созданные ярлыки.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cadmir/features/desktop/desktop_install.dart';
import 'package:flutter_test/flutter_test.dart';

const _ps1Path = 'web/desktop/cadmir-install.ps1';
const _cmdPath = 'web/desktop/cadmir-install.cmd';
const _icoPath = 'web/desktop/cadmir.ico';

/// Префикс строк с base64 скрипта в .cmd.
const _payloadPrefix = '::PS1 ';

/// Загрузчик, который несёт -EncodedCommand: достаёт скрипт из строк
/// [_payloadPrefix] своего же .cmd и выполняет. `exit` внутри скрипта
/// завершает PowerShell с его кодом — его и видит .cmd.
const _bootstrap = r'''
$ErrorActionPreference = 'Stop'
try {
  $lines = [IO.File]::ReadAllLines($env:CADMIR_INSTALLER)
  $b64 = -join ($lines | Where-Object { $_.StartsWith('::PS1 ') } | ForEach-Object { $_.Substring(6).Trim() })
  $text = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($b64))
  $block = [ScriptBlock]::Create($text)
} catch {
  Write-Host 'Файл установщика повреждён или не прочитан. Скачайте cadmir-install.cmd заново.' -ForegroundColor Red
  exit 2
}
try {
  & $block
} catch {
  Write-Host ('Установка прервана ошибкой: ' + $_.Exception.Message) -ForegroundColor Red
  exit 3
}
exit 0
''';

String _normalize(String s) {
  var out = s.replaceAll('\r\n', '\n');
  if (out.startsWith('\uFEFF')) out = out.substring(1);
  return out;
}

Uint8List _utf16le(String s) {
  final units = s.codeUnits;
  final bytes = Uint8List(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    bytes[2 * i] = units[i] & 0xFF;
    bytes[2 * i + 1] = units[i] >> 8;
  }
  return bytes;
}

String _fromUtf16le(List<int> bytes) {
  final units = <int>[
    for (var i = 0; i + 1 < bytes.length; i += 2)
      bytes[i] | (bytes[i + 1] << 8),
  ];
  return String.fromCharCodes(units);
}

/// .cmd, собранный из текста .ps1. Строки до `exit /b` — только ASCII, кроме
/// сообщения о сбое, которое печатается после `chcp 65001`: до него cmd
/// читает файл в кодировке консоли (866/437), и кириллица превратилась бы в
/// мусор.
String buildInstallerCmd(String ps1) {
  final bootstrap = base64.encode(_utf16le(_normalize(_bootstrap)));
  final payload = base64.encode(_utf16le(_normalize(ps1)));
  final lines = <String>[
    '@echo off',
    'rem Cadmir: desktop shortcut installer for Windows 10/11, no admin rights.',
    'rem Readable source: cadmir-install.ps1 next to this file on the site.',
    'rem The installer itself is the base64 text at the end of this file.',
    'setlocal',
    'set "CADMIR_INSTALLER=%~f0"',
    '"%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" '
        '-NoProfile -ExecutionPolicy Bypass -EncodedCommand $bootstrap',
    'set "CADMIR_CODE=%errorlevel%"',
    'if "%CADMIR_CODE%"=="0" (endlocal & exit /b 0)',
    'if "%CADMIR_CODE%"=="1" (endlocal & exit /b 1)',
    "for /f \"tokens=*\" %%a in ('chcp') do for %%b in (%%a) do "
        'set "CADMIR_CP=%%~nb"',
    'chcp 65001 >nul',
    'echo.',
    'echo Установка не выполнена (код %CADMIR_CODE%).',
    'echo Сообщите этот текст администратору программы.',
    'echo.',
    'echo Нажмите любую клавишу, чтобы закрыть это окно.',
    'pause >nul',
    'if defined CADMIR_CP chcp %CADMIR_CP% >nul',
    'endlocal & exit /b %CADMIR_CODE%',
    '',
    ':: ---------------------------------------------------------------------',
    ':: Ниже — сам установщик: cadmir-install.ps1 в base64 (UTF-16LE). cmd до',
    ':: этих строк не доходит (выше exit /b); их читает и запускает PowerShell.',
    ':: Собрано из cadmir-install.ps1 тестом:',
    '::   flutter test test/d7_desktop_installer_test.dart --update-goldens',
    ':: ---------------------------------------------------------------------',
    for (var i = 0; i < payload.length; i += 76)
      '$_payloadPrefix${payload.substring(i, i + 76 > payload.length ? payload.length : i + 76)}',
  ];
  return '${lines.join('\r\n')}\r\n';
}

/// Строки .cmd, которые cmd.exe действительно выполняет (до `exit /b`).
List<String> _executedLines(String cmd) {
  final lines = _normalize(cmd).split('\n');
  final end = lines.indexWhere((l) => l.startsWith('endlocal & exit /b'));
  expect(end, isNot(-1), reason: 'в .cmd нет завершающего exit /b');
  return lines.sublist(0, end + 1);
}

String _decodePayload(String cmd) {
  final b64 = _normalize(cmd)
      .split('\n')
      .where((l) => l.startsWith(_payloadPrefix))
      .map((l) => l.substring(_payloadPrefix.length).trim())
      .join();
  return _fromUtf16le(base64.decode(b64));
}

String _decodeBootstrap(String cmd) {
  final line = _executedLines(
    cmd,
  ).firstWhere((l) => l.contains('-EncodedCommand '));
  final b64 = line.substring(line.indexOf('-EncodedCommand ') + 16).trim();
  return _fromUtf16le(base64.decode(b64));
}

/// Строки .ps1 без комментариев: проверки судят по коду, а не по словам в
/// пояснениях.
List<String> _ps1Code(String ps1) => _normalize(ps1)
    .split('\n')
    .where((l) => l.trim().isNotEmpty && !l.trimLeft().startsWith('#'))
    .toList();

// ---------------------------------------------------------------------------
// Запуск PowerShell и самого .cmd (только Windows).

final String _powershell =
    '${Platform.environment['SystemRoot'] ?? r'C:\Windows'}'
    r'\System32\WindowsPowerShell\v1.0\powershell.exe';

bool get _canRunPowerShell =>
    Platform.isWindows && File(_powershell).existsSync();

/// Выполнить [script] в Windows PowerShell. Скрипт уходит -EncodedCommand:
/// ни кавычки, ни кириллица в нём не зависят от разбора командной строки.
Future<ProcessResult> _ps(String script, {Map<String, String>? env}) {
  return Process.run(
    _powershell,
    <String>[
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-EncodedCommand',
      base64.encode(_utf16le(script)),
    ],
    environment: env,
    stdoutEncoding: const Utf8Codec(allowMalformed: true),
    stderrEncoding: const Utf8Codec(allowMalformed: true),
  ).timeout(const Duration(seconds: 90));
}

/// Запустить настоящий .cmd «вхолостую» с CADMIR_TEST_ROOT=[root].
///
/// Запускается копия с CRLF — такой файл и уходит на сайт (tool/deploy.sh
/// приводит его к CRLF: с одними LF cmd.exe рвёт длинную строку загрузчика).
/// Копия лежит в папке с кириллицей и пробелом — как «Загрузки» у
/// пользователя с русским именем.
Future<int> _runInstaller(Directory root, Map<String, String> env) async {
  final dir = Directory('${root.path}\\Загрузки Иван')
    ..createSync(recursive: true);
  final copy = File('${dir.path}\\cadmir-install.cmd')
    ..writeAsStringSync(
      _normalize(File(_cmdPath).readAsStringSync()).replaceAll('\n', '\r\n'),
    );
  final process = await Process.start(
    'cmd.exe',
    <String>['/c', copy.path],
    environment: <String, String>{'CADMIR_TEST_ROOT': root.path, ...env},
  );
  // Окно «нажмите любую клавишу» в проверке не ждёт: stdin закрыт сразу.
  await process.stdin.close();
  final out = process.stdout.transform(const Utf8Decoder(allowMalformed: true));
  final err = process.stderr.transform(const Utf8Decoder(allowMalformed: true));
  final log = StringBuffer();
  final done = Future.wait(<Future<void>>[
    out.forEach(log.write),
    err.forEach(log.write),
  ]);
  final code = await process.exitCode.timeout(const Duration(seconds: 90));
  await done;
  _lastLog = log.toString();
  return code;
}

String _lastLog = '';

class _Link {
  _Link(Map<String, dynamic> j)
    : path = j['Path'] as String,
      target = j['Target'] as String,
      arguments = j['Arguments'] as String,
      icon = j['Icon'] as String;

  final String path;
  final String target;
  final String arguments;
  final String icon;

  String get name => path.split(r'\').last;
}

/// Ярлыки под [dir] — как их видит сама Windows (WScript.Shell).
Future<List<_Link>> _links(Directory dir) async {
  final out = File('${dir.path}\\links.json');
  final r = await _ps(
    r'''
$ErrorActionPreference = 'Stop'
$shell = New-Object -ComObject WScript.Shell
$list = @()
foreach ($f in (Get-ChildItem -LiteralPath $env:D7_DIR -Recurse -Filter *.lnk)) {
  $l = $shell.CreateShortcut($f.FullName)
  $list += [pscustomobject]@{ Path = $f.FullName; Target = $l.TargetPath; Arguments = $l.Arguments; Icon = $l.IconLocation }
}
[IO.File]::WriteAllText($env:D7_OUT, (ConvertTo-Json -InputObject @($list) -Depth 3), (New-Object Text.UTF8Encoding($false)))
''',
    env: <String, String>{'D7_DIR': dir.path, 'D7_OUT': out.path},
  );
  expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
  final raw = jsonDecode(out.readAsStringSync());
  out.deleteSync();
  final list = raw is List ? raw : <dynamic>[raw];
  return [for (final j in list) _Link(j as Map<String, dynamic>)];
}

void main() {
  final ps1 = File(_ps1Path).readAsStringSync();

  group('cadmir-install.cmd = cadmir-install.ps1', () {
    test('.cmd собран из текущего .ps1 (иначе — пересобрать, см. шапку)', () {
      final expected = buildInstallerCmd(ps1);
      final file = File(_cmdPath);
      if (autoUpdateGoldenFiles) {
        file.writeAsStringSync(expected, flush: true);
      }
      expect(
        file.existsSync(),
        isTrue,
        reason: 'нет $_cmdPath — запустите с --update-goldens',
      );
      expect(
        _normalize(file.readAsStringSync()),
        _normalize(expected),
        reason:
            '.cmd не совпадает с .ps1: flutter test '
            'test/d7_desktop_installer_test.dart --update-goldens',
      );
    });

    test('base64 в .cmd ровно кодирует .ps1 (UTF-16LE)', () {
      final cmd = File(_cmdPath).readAsStringSync();
      expect(_decodePayload(cmd), _normalize(ps1));
    });

    test('загрузчик: -EncodedCommand, читает свой файл через переменную', () {
      final cmd = File(_cmdPath).readAsStringSync();
      final exec = _executedLines(cmd);
      final run = exec.firstWhere((l) => l.contains('-EncodedCommand '));
      expect(run, contains('powershell.exe'));
      expect(run, contains('-NoProfile'));
      expect(run, contains('-ExecutionPolicy Bypass'));
      expect(exec, contains('set "CADMIR_INSTALLER=%~f0"'));
      final boot = _decodeBootstrap(cmd);
      expect(boot, contains(r'$env:CADMIR_INSTALLER'));
      expect(boot, contains("StartsWith('$_payloadPrefix')"));
      expect(boot, contains('[ScriptBlock]::Create'));
    });

    test('cmd.exe не упирается в 8191 знак и не читает кириллицу до chcp', () {
      final exec = _executedLines(File(_cmdPath).readAsStringSync());
      final chcp = exec.indexOf('chcp 65001 >nul');
      expect(chcp, isNot(-1));
      for (var i = 0; i < exec.length; i++) {
        expect(exec[i].length, lessThan(8191), reason: 'строка ${i + 1}');
        if (i < chcp) {
          expect(
            exec[i].codeUnits.every((c) => c < 128),
            isTrue,
            reason: 'строка ${i + 1} до chcp 65001 не ASCII: ${exec[i]}',
          );
        }
      }
      // Многострочных блоков в скобках нет: cmd читает блок целиком ДО того,
      // как выполнит chcp внутри него, — кириллица в блоке была бы мусором.
      for (final l in exec) {
        expect(l.trimRight(), isNot(endsWith('(')), reason: l);
      }
    });

    test('.ps1 — UTF-8 с BOM: Windows PowerShell 5.1 без BOM читает ANSI', () {
      final bytes = File(_ps1Path).readAsBytesSync();
      expect(bytes.sublist(0, 3), <int>[0xEF, 0xBB, 0xBF]);
    });
  });

  group('cadmir-install.ps1: что делает', () {
    final code = _ps1Code(ps1);

    test('адрес сайта — одна константа, та же, что в программе', () {
      final site = RegExp(
        r"^\$CadmirSite = '([^']+)'$",
        multiLine: true,
      ).allMatches(_normalize(ps1)).toList();
      expect(site, hasLength(1));
      expect(site.single.group(1), kCadmirSiteUrl);
      // Других адресов в коде нет: всё строится от $CadmirSite.
      final urls = code.where((l) => l.contains('https://')).toList();
      expect(urls, hasLength(1), reason: urls.join('\n'));
    });

    test('ярлык: --app на сайт и отдельный профиль', () {
      final args = code.firstWhere((l) => l.contains(r'--app=$CadmirSite'));
      expect(args, contains(r'--user-data-dir=`"$ProfileDir`"'));
      expect(args, contains('--no-first-run'));
      expect(code.join('\n'), contains("Join-Path \$dataDir 'profile'"));
      expect(code.join('\n'), contains("Join-Path \$dataDir 'profile-kassa'"));
      expect(
        code.join('\n'),
        contains(r"Join-Path $env:LOCALAPPDATA 'Cadmir'"),
      );
    });

    test('вопрос о кассе и --kiosk-printing только по ответу «да»', () {
      final text = _normalize(ps1);
      expect(
        text,
        contains('Это компьютер кассы с чековым принтером по умолчанию?'),
      );
      expect(
        text,
        contains('Тогда чеки будут печататься сразу, без окна печати.'),
      );
      final kiosk = code.where((l) => l.contains('--kiosk-printing')).toList();
      expect(kiosk, hasLength(1));
      expect(kiosk.single, contains(r'if ($Kassa)'));
      // В выводе объяснено: ВСЕ документы — на принтер по умолчанию, A4 —
      // из обычного окна.
      expect(text, contains('ВСЕ документы печатаются сразу на принтер'));
      expect(text, contains('A4'));
    });

    test('ничего не требует прав администратора', () {
      final text = code.join('\n');
      expect(text, isNot(contains('RunAs')));
      expect(text, isNot(contains('HKLM:\\Software\\Classes')));
      expect(text, isNot(contains('CommonDesktop')));
      expect(text, isNot(contains('ProgramData')));
      expect(text, contains("GetFolderPath('Desktop')"));
      expect(text, contains("GetFolderPath('Programs')"));
    });
  });

  group('cadmir.ico', () {
    test('настоящий .ico: заголовок, кадры 16…256, PNG внутри', () {
      final b = File(_icoPath).readAsBytesSync();
      final d = ByteData.sublistView(b);
      expect(d.getUint16(0, Endian.little), 0, reason: 'reserved');
      expect(d.getUint16(2, Endian.little), 1, reason: 'тип: значок');
      final count = d.getUint16(4, Endian.little);
      expect(count, greaterThanOrEqualTo(4));
      final sizes = <int>{};
      for (var i = 0; i < count; i++) {
        final e = 6 + 16 * i;
        final w = b[e] == 0 ? 256 : b[e];
        sizes.add(w);
        final len = d.getUint32(e + 8, Endian.little);
        final off = d.getUint32(e + 12, Endian.little);
        expect(off + len, lessThanOrEqualTo(b.length), reason: 'кадр $w');
        expect(b.sublist(off, off + 4), <int>[0x89, 0x50, 0x4E, 0x47]);
      }
      expect(sizes, containsAll(<int>[16, 32, 48, 256]));
    });
  });

  group('строка «Объект» в программе = ключи установщика', () {
    test('короче 260 знаков: дальше поле мастера ярлыка не принимает', () {
      for (final kassa in <bool>[false, true]) {
        final t = desktopShortcutTarget(kassa: kassa);
        expect(t.length, lessThan(260), reason: t);
        expect(t, startsWith('"$kEdgeExePath" --app=$kCadmirSiteUrl '));
        expect(t.contains('--kiosk-printing'), kassa);
      }
    });
  });

  group('запуск .cmd вхолостую (Windows)', () {
    final skip = _canRunPowerShell ? null : 'нужен Windows PowerShell';
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('cadmir_d7_');
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('.ps1 и загрузчик разбираются PowerShell без ошибок', () async {
      final r = await _ps(
        r'''
$t = $null; $e = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($env:D7_PS1, [ref]$t, [ref]$e)
$e2 = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($env:D7_BOOT, [ref]$t, [ref]$e2)
foreach ($x in @($e) + @($e2)) { [Console]::Out.WriteLine($x.Message) }
exit (@($e).Count + @($e2).Count)
''',
        env: <String, String>{
          'D7_PS1': File(_ps1Path).absolute.path,
          'D7_BOOT': _decodeBootstrap(File(_cmdPath).readAsStringSync()),
        },
      );
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    }, skip: skip);

    test('касса «Д»: два ярлыка на столе и в «Пуске», киоск — только у кассы; '
        'потом «Н» убирает кассу, повтор без дублей', () async {
      final icoUri = File(_icoPath).absolute.uri.toString();
      final code = await _runInstaller(tmp, <String, String>{
        'CADMIR_TEST_ANSWER': 'Д',
        'CADMIR_TEST_BROWSER': _powershell,
        'CADMIR_TEST_ICON_URL': icoUri,
      });
      expect(code, 0, reason: _lastLog);

      final data = '${tmp.path}\\LocalAppData\\Cadmir';
      final icon = File('$data\\cadmir.ico');
      expect(icon.readAsBytesSync(), File(_icoPath).readAsBytesSync());

      var links = await _links(tmp);
      expect(
        links.map((l) => l.path.substring(tmp.path.length)).toSet(),
        <String>{
          '\\Desktop\\$kShortcutName.lnk',
          '\\Desktop\\$kKassaShortcutName.lnk',
          '\\StartMenu\\$kShortcutName.lnk',
          '\\StartMenu\\$kKassaShortcutName.lnk',
        },
      );
      for (final l in links) {
        final kassa = l.name == '$kKassaShortcutName.lnk';
        expect(l.target.toLowerCase(), _powershell.toLowerCase());
        expect(l.icon, '${icon.path},0');
        expect(l.arguments, startsWith('--app=$kCadmirSiteUrl '));
        final profile = kassa ? 'profile-kassa' : 'profile';
        expect(l.arguments, contains('--user-data-dir="$data\\$profile"'));
        expect(l.arguments.contains('--kiosk-printing'), kassa, reason: l.path);
        // Те же ключи, что в строке «Объект» листа в программе.
        final manual = desktopShortcutTarget(kassa: kassa);
        expect(
          l.arguments.replaceAll(data, r'%LOCALAPPDATA%\Cadmir'),
          manual.substring(manual.indexOf(' --app=') + 1),
        );
      }

      // Непонятный ответ — не «нет»: уже стоящий ярлык кассы остаётся (его
      // убирает только явное «Н»), новых ярлыков и дублей нет.
      final unclear = await _runInstaller(tmp, <String, String>{
        'CADMIR_TEST_ANSWER': 'может быть',
        'CADMIR_TEST_BROWSER': _powershell,
        'CADMIR_TEST_ICON_URL': icoUri,
      });
      expect(unclear, 0, reason: _lastLog);
      links = await _links(tmp);
      expect(links, hasLength(4), reason: _lastLog);
      expect(
        links.where((l) => l.arguments.contains('--kiosk-printing')).length,
        2,
      );

      // «Н»: этот компьютер не касса — ярлык кассы убран, обычный на месте.
      for (var run = 0; run < 2; run++) {
        final again = await _runInstaller(tmp, <String, String>{
          'CADMIR_TEST_ANSWER': 'н',
          'CADMIR_TEST_BROWSER': _powershell,
          'CADMIR_TEST_ICON_URL': icoUri,
        });
        expect(again, 0, reason: _lastLog);
        links = await _links(tmp);
        expect(
          links.map((l) => l.path.substring(tmp.path.length)).toSet(),
          <String>{
            '\\Desktop\\$kShortcutName.lnk',
            '\\StartMenu\\$kShortcutName.lnk',
          },
          reason: 'запуск ${run + 2}',
        );
        expect(links, hasLength(2));
        expect(
          links.every((l) => !l.arguments.contains('--kiosk-printing')),
          isTrue,
        );
      }
    }, skip: skip);

    test('нет ни Edge, ни Chrome — код 1 и ни одного ярлыка', () async {
      final code = await _runInstaller(tmp, <String, String>{
        'CADMIR_TEST_ANSWER': 'Д',
        'CADMIR_TEST_BROWSER': 'none',
      });
      expect(code, 1, reason: _lastLog);
      final lnk = tmp
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.lnk'));
      expect(lnk, isEmpty);
    }, skip: skip);

    test('значок не скачался (там не .ico) — ярлык со значком браузера, '
        'установка не падает; непонятный ответ — не касса', () async {
      final code = await _runInstaller(tmp, <String, String>{
        'CADMIR_TEST_ANSWER': 'может быть',
        'CADMIR_TEST_BROWSER': _powershell,
        // Firebase Hosting на отсутствующий файл отвечает index.html с
        // кодом 200 — в значок его класть нельзя.
        'CADMIR_TEST_ICON_URL': File('web/index.html').absolute.uri.toString(),
      });
      expect(code, 0, reason: _lastLog);
      expect(
        File('${tmp.path}\\LocalAppData\\Cadmir\\cadmir.ico').existsSync(),
        isFalse,
      );
      final links = await _links(tmp);
      expect(links, hasLength(2));
      for (final l in links) {
        expect(l.name, '$kShortcutName.lnk');
        expect(l.icon.toLowerCase(), '${_powershell.toLowerCase()},0');
      }
    }, skip: skip);
  });
}
