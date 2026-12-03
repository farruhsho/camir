# Цадмир на рабочем столе — установщик ярлыка для Windows 10/11.
#
# ЗАЧЕМ. «Цадмир» — сайт. Во вкладке браузера программа теряется среди других
# вкладок, а чек после оплаты каждый раз проходит через окно печати. Этот
# установщик делает ярлык «Цадмир»: двойной щелчок открывает программу своим
# окном (браузер в режиме приложения, --app) — без вкладок и адресной строки,
# и это всегда последняя версия, потому что это тот же сайт. На компьютере
# кассы — ещё ярлык «Цадмир — касса» с --kiosk-printing: чек печатается одной
# кнопкой, сразу на принтер по умолчанию, без окна печати.
#
# Что делает (и ничего больше):
#   1. находит Microsoft Edge (есть в каждой Windows 10/11) или Google Chrome;
#   2. скачивает значок программы в %LOCALAPPDATA%\Cadmir\cadmir.ico; не
#      скачался — у ярлыка значок браузера, установка идёт дальше;
#   3. кладёт ярлык «Цадмир» на рабочий стол и в меню «Пуск»;
#   4. спрашивает, касса ли это. «Д» — ещё ярлык «Цадмир — касса»; «Н» —
#      убирает «Цадмир — касса», если он остался от прошлой установки (иначе
#      на обычном компьютере всё печаталось бы молча на принтер по умолчанию).
# Прав администратора не нужно: всё пишется в папки текущего пользователя.
# Повторный запуск перезаписывает те же ярлыки — дублей не бывает.
#
# ОТДЕЛЬНЫЙ ПРОФИЛЬ (--user-data-dir). Ключи командной строки браузер берёт
# только при запуске своего процесса. Без отдельного профиля окно открывалось
# бы внутри уже запущенного обычного Edge/Chrome, и --kiosk-printing молча не
# действовал бы. По той же причине у «Цадмир — касса» профиль свой
# (profile-kassa), а не общий с «Цадмир»: открой кассир сначала обычное окно —
# касса печатала бы через окно печати.
#
# Этот файл — для чтения человеком и для проверки. Запускает его
# cadmir-install.cmd: там тот же текст в base64 (UTF-16LE), а
# test/d7_desktop_installer_test.dart следит, что они совпадают. Поменял этот
# файл — пересобери .cmd:
#   flutter test test/d7_desktop_installer_test.dart --update-goldens
#
# Проверка без настоящего рабочего стола (тот же тест): CADMIR_TEST_ROOT —
# папка, в которой вместо рабочего стола, меню «Пуск» и %LOCALAPPDATA%
# создаются подпапки. Только вместе с ней действуют CADMIR_TEST_ANSWER (ответ
# на вопрос о кассе), CADMIR_TEST_BROWSER (путь к браузеру или «none») и
# CADMIR_TEST_ICON_URL (откуда брать значок).

# Адрес программы. Единственное место в установщике.
$CadmirSite = 'https://cozy-squirrel-3e5059.netlify.app/'

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ShortcutName = 'Цадмир'
$KassaShortcutName = 'Цадмир — касса'

$TestRoot = $env:CADMIR_TEST_ROOT
$IsTest = -not [string]::IsNullOrEmpty($TestRoot)

function Write-Title([string]$Text) {
  Write-Host ''
  Write-Host $Text -ForegroundColor Cyan
}

function Write-Line([string]$Text) {
  Write-Host "  $Text"
}

function Wait-AnyKey {
  if ($IsTest) { return }
  Write-Host ''
  Write-Host 'Нажмите любую клавишу, чтобы закрыть это окно.'
  try {
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
  } catch {
    try { $null = Read-Host } catch { }
  }
}

function Stop-Install([string]$Why) {
  Write-Host ''
  Write-Host 'Установка не выполнена.' -ForegroundColor Red
  foreach ($line in ($Why -split "`n")) { Write-Line $line }
  Wait-AnyKey
  exit 1
}

# Edge первым: он есть в каждой Windows 10/11 и обновляется вместе с ней.
function Find-Browser {
  if ($IsTest -and $env:CADMIR_TEST_BROWSER) {
    if ($env:CADMIR_TEST_BROWSER -eq 'none') { return $null }
    return [pscustomobject]@{ Name = 'браузер для проверки'; Path = $env:CADMIR_TEST_BROWSER }
  }
  $kinds = @(
    @{ Name = 'Microsoft Edge'; Exe = 'msedge.exe'; Dir = 'Microsoft\Edge\Application' },
    @{ Name = 'Google Chrome'; Exe = 'chrome.exe'; Dir = 'Google\Chrome\Application' }
  )
  foreach ($kind in $kinds) {
    $paths = @()
    foreach ($hive in @('HKCU:', 'HKLM:')) {
      try {
        $key = "$hive\Software\Microsoft\Windows\CurrentVersion\App Paths\$($kind.Exe)"
        $value = (Get-Item -LiteralPath $key -ErrorAction Stop).GetValue('')
        if ($value) { $paths += ([string]$value).Trim('"') }
      } catch { }
    }
    foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, $env:LOCALAPPDATA)) {
      if ($base) { $paths += (Join-Path $base (Join-Path $kind.Dir $kind.Exe)) }
    }
    foreach ($path in $paths) {
      if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{ Name = $kind.Name; Path = $path }
      }
    }
  }
  return $null
}

# Ответ на вопрос о кассе: $true — да, $false — нет, $null — не понят.
function ConvertTo-KassaAnswer([string]$Text) {
  if ($null -eq $Text) { return $null }
  $t = $Text.Trim().ToLowerInvariant()
  if ($t -eq 'д' -or $t -eq 'да') { return $true }
  if ($t -eq 'н' -or $t -eq 'нет') { return $false }
  return $null
}

# Ответ на вопрос о кассе: 'yes', 'no' или 'unclear' (не понят за 5 попыток).
# Непонятый ответ — НЕ «нет»: ярлык кассы не создаётся, но и уже стоящий не
# убирается (убирает только явное «Н»).
function Read-KassaAnswer {
  Write-Title 'Это компьютер кассы с чековым принтером по умолчанию?'
  Write-Line 'Тогда чеки будут печататься сразу, без окна печати.'
  if ($IsTest) {
    $answer = ConvertTo-KassaAnswer $env:CADMIR_TEST_ANSWER
    if ($null -ne $answer) { if ($answer) { return 'yes' } else { return 'no' } }
    Write-Line 'Ответ не понят — ярлык кассы не создаю.'
    return 'unclear'
  }
  for ($try = 0; $try -lt 5; $try++) {
    $answer = ConvertTo-KassaAnswer (Read-Host '  Введите Д (да) или Н (нет) и нажмите Enter (Д/Н)')
    if ($null -ne $answer) { if ($answer) { return 'yes' } else { return 'no' } }
    Write-Line 'Нужна одна буква: Д или Н (русская раскладка).'
  }
  Write-Line 'Ответ не понят — ярлык кассы не создаю.'
  return 'unclear'
}

function Test-IcoBytes([byte[]]$Bytes) {
  # Заголовок .ico: 00 00 01 00. Firebase Hosting на отсутствующий файл
  # отвечает страницей программы (index.html) с кодом 200 — её в значок не
  # класть.
  return ($null -ne $Bytes -and $Bytes.Length -gt 22 -and $Bytes[0] -eq 0 -and
    $Bytes[1] -eq 0 -and $Bytes[2] -eq 1 -and $Bytes[3] -eq 0)
}

# 'fresh' — скачан сейчас; 'old' — не скачался, но годный остался от прошлой
# установки; 'none' — значка нет.
function Save-Icon([string]$Url, [string]$Target) {
  try {
    try {
      [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
    $request = [Net.WebRequest]::Create($Url)
    $request.Timeout = 20000
    $response = $request.GetResponse()
    try {
      $buffer = New-Object IO.MemoryStream
      $response.GetResponseStream().CopyTo($buffer)
      $bytes = $buffer.ToArray()
    } finally {
      $response.Close()
    }
    if (-not (Test-IcoBytes $bytes)) { throw 'по адресу значка не значок' }
    [IO.File]::WriteAllBytes($Target, $bytes)
    return 'fresh'
  } catch {
    try {
      if ((Test-Path -LiteralPath $Target) -and
        (Test-IcoBytes ([IO.File]::ReadAllBytes($Target)))) { return 'old' }
    } catch { }
    return 'none'
  }
}

function Get-BrowserArguments([string]$ProfileDir, [bool]$Kassa) {
  $arguments = "--app=$CadmirSite --user-data-dir=`"$ProfileDir`" --no-first-run --no-default-browser-check"
  if ($Kassa) { $arguments += ' --kiosk-printing' }
  return $arguments
}

function Set-Shortcut([string]$Path, [string]$Browser, [string]$Arguments, [string]$Icon, [string]$Description) {
  $shell = New-Object -ComObject WScript.Shell
  $link = $shell.CreateShortcut($Path)
  $link.TargetPath = $Browser
  $link.Arguments = $Arguments
  $link.WorkingDirectory = Split-Path -Parent $Browser
  $link.Description = $Description
  if ($Icon) { $link.IconLocation = "$Icon,0" } else { $link.IconLocation = "$Browser,0" }
  $link.Save()
}

try {
  Write-Host 'Цадмир на рабочем столе — установка ярлыка' -ForegroundColor Cyan
  Write-Line "Программа: $CadmirSite"

  if ($IsTest) {
    $desktopDir = Join-Path $TestRoot 'Desktop'
    $programsDir = Join-Path $TestRoot 'StartMenu'
    $dataDir = Join-Path $TestRoot 'LocalAppData\Cadmir'
  } else {
    $desktopDir = [Environment]::GetFolderPath('Desktop')
    if (-not $desktopDir) { $desktopDir = Join-Path $env:USERPROFILE 'Desktop' }
    $programsDir = [Environment]::GetFolderPath('Programs')
    $dataDir = Join-Path $env:LOCALAPPDATA 'Cadmir'
  }

  $browser = Find-Browser
  if (-not $browser) {
    Stop-Install ("Не найден ни Microsoft Edge, ни Google Chrome.`n" +
      'Установите один из них и запустите этот файл ещё раз.')
  }
  Write-Line "Браузер: $($browser.Name) — $($browser.Path)"

  $kassaAnswer = Read-KassaAnswer
  $isKassa = $kassaAnswer -eq 'yes'

  foreach ($dir in @($desktopDir, $programsDir, $dataDir)) {
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  }
  $shortcutDirs = @($desktopDir, $programsDir) | Where-Object { $_ }

  $iconPath = Join-Path $dataDir 'cadmir.ico'
  $iconUrl = $CadmirSite + 'desktop/cadmir.ico'
  if ($IsTest -and $env:CADMIR_TEST_ICON_URL) { $iconUrl = $env:CADMIR_TEST_ICON_URL }
  $iconState = Save-Icon $iconUrl $iconPath
  $icon = $null
  if ($iconState -ne 'none') { $icon = $iconPath }

  $normalArguments = Get-BrowserArguments (Join-Path $dataDir 'profile') $false
  foreach ($dir in $shortcutDirs) {
    Set-Shortcut (Join-Path $dir "$ShortcutName.lnk") $browser.Path $normalArguments $icon 'Цадмир — программа клиники своим окном'
  }

  $kassaRemoved = $false
  $kassaKept = $false
  if ($isKassa) {
    $kassaArguments = Get-BrowserArguments (Join-Path $dataDir 'profile-kassa') $true
    foreach ($dir in $shortcutDirs) {
      Set-Shortcut (Join-Path $dir "$KassaShortcutName.lnk") $browser.Path $kassaArguments $icon 'Цадмир — касса: печать сразу на принтер по умолчанию'
    }
  } else {
    foreach ($dir in $shortcutDirs) {
      $old = Join-Path $dir "$KassaShortcutName.lnk"
      if (Test-Path -LiteralPath $old) {
        if ($kassaAnswer -eq 'no') {
          Remove-Item -LiteralPath $old -Force
          $kassaRemoved = $true
        } else {
          $kassaKept = $true
        }
      }
    }
  }
} catch {
  Stop-Install ("Ошибка: $($_.Exception.Message)`n" +
    'Сообщите этот текст администратору программы.')
}

Write-Title 'Готово.'
Write-Line 'Ярлык «Цадмир» — на рабочем столе и в меню «Пуск».'
if ($isKassa) {
  Write-Line 'Ярлык «Цадмир — касса» — на рабочем столе и в меню «Пуск».'
}
if ($kassaRemoved) {
  Write-Line 'Ярлык «Цадмир — касса» убран: вы ответили, что это не касса.'
}
if ($kassaKept) {
  Write-Line 'Ярлык «Цадмир — касса» оставлен как был: ответ не понят. Убрать его —'
  Write-Line 'запустите установщик ещё раз и ответьте «Н».'
}
if ($iconState -eq 'old') {
  Write-Line 'Значок не скачался — оставлен прежний.'
} elseif ($iconState -eq 'none') {
  Write-Line 'Значок не скачался — у ярлыка значок браузера. Программа работает так же.'
}

Write-Title 'Как пользоваться'
Write-Line '- Двойной щелчок по «Цадмир» открывает программу своим окном — без вкладок'
Write-Line '  и адресной строки.'
Write-Line '- Это тот же сайт, поэтому в окне всегда последняя версия программы.'
Write-Line '- В первый раз войдите в программу: почта и пароль — как обычно.'
Write-Line '- Настройки этого компьютера у окна свои: выберите их в окне заново.'
Write-Line '  Бумага для чеков — в «Кассе», значок принтера вверху справа'
Write-Line '  («Печать чеков»).'

if ($isKassa) {
  Write-Title 'Касса: окно «Цадмир — касса»'
  Write-Line '- В этом окне ВСЕ документы печатаются сразу на принтер по умолчанию,'
  Write-Line '  без окна печати: чек — одной кнопкой.'
  Write-Line '- Принтер по умолчанию должен быть чековым: Пуск → Параметры → Устройства'
  Write-Line '  (в Windows 11 — Bluetooth и устройства) → Принтеры и сканеры. Там же'
  Write-Line '  выключите «Разрешить Windows управлять принтером, используемым по'
  Write-Line '  умолчанию» — иначе Windows сама сменит принтер.'
  Write-Line '- Счета, отчёты и другие документы на листе A4 или на другом принтере'
  Write-Line '  печатайте из обычного окна «Цадмир»: там открывается окно печати и'
  Write-Line '  принтер можно выбрать.'
  Write-Line '- В окне «Цадмир — касса» войдите отдельно и выберите там «Печать чеков»'
  Write-Line '  («Касса» → значок принтера вверху справа; лента 80 или 58 мм, лист A4):'
  Write-Line '  у этого окна свои настройки. Проверьте пробной печатью — уже ПОСЛЕ того,'
  Write-Line '  как чековый принтер стал принтером по умолчанию.'
  Write-Line '- Окно запоминает принтер первой печати. Чек ушёл не на тот принтер?'
  Write-Line '  Сначала в окне кассы, при связи с интернетом, убедитесь, что нет операций'
  Write-Line '  «в очереди» (все оплаты подтверждены): папка окна хранит и их, и'
  Write-Line '  неотправленное пропадёт. Затем закройте окно кассы, удалите папку'
  Write-Line '  %LOCALAPPDATA%\Cadmir\profile-kassa и откройте «Цадмир — касса» снова'
  Write-Line '  (войти придётся заново). Не уверены — позовите администратора.'
  Write-Line '- Было открыто окно «Цадмир — касса»? Закройте его и откройте снова.'
} else {
  Write-Title 'Компьютер кассы?'
  Write-Line 'Запустите установщик ещё раз и ответьте «Д»: появится ярлык'
  Write-Line '«Цадмир — касса» — чек печатается одной кнопкой, без окна печати.'
}

Wait-AnyKey
exit 0
