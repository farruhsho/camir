// «Цадмир на рабочем столе»: ярлык Windows, который открывает программу своим
// окном (браузер в режиме приложения), всегда последней версии, а на кассе —
// с печатью чека одной кнопкой (--kiosk-printing).
//
// Сам ярлык делает установщик web/desktop/cadmir-install.cmd (исходник —
// cadmir-install.ps1 рядом). Здесь — лист в программе: что это, откуда
// скачать, что нажимать на предупреждениях браузера и Windows, и запасной путь
// без файла: строка «Объект» для ярлыка, созданного руками.
//
// Вход в лист: ссылка «Установить на компьютер» на экране входа
// ([DesktopInstallLink]) и пункт меню пользователя ([DesktopInstallMenuTile],
// подключает оболочка приложения).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import 'desktop_platform.dart';

/// Адрес программы, который открывает ярлык. Тот же, что `$CadmirSite` в
/// web/desktop/cadmir-install.ps1 — совпадение держит
/// test/d7_desktop_installer_test.dart. Сайт Netlify: по нему клиника
/// работает (tool/deploy.sh выкатывает его первым).
const String kCadmirSiteUrl = 'https://cozy-squirrel-3e5059.netlify.app/';

/// Установщик относительно сайта: web/desktop попадает в build/web/desktop
/// (flutter build web копирует web/** целиком).
const String kDesktopInstallerPath = 'desktop/cadmir-install.cmd';

/// Где Microsoft Edge лежит в Windows 10/11 — для строки «Объект» ярлыка,
/// созданного руками. Установщик ищет браузер сам и от этого пути не зависит.
const String kEdgeExePath =
    r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe';

/// Название ярлыка; у кассы — [kKassaShortcutName]. Те же, что в установщике.
const String kShortcutName = 'Цадмир';
const String kKassaShortcutName = 'Цадмир — касса';

/// Строка «Объект» ярлыка, созданного руками (Создать → Ярлык). Ключи — те
/// же, что ставит установщик; профиль — `%LOCALAPPDATA%`, его Windows
/// раскрывает при запуске ярлыка (проверено 03.12.2026).
///
/// Отдельный профиль (`--user-data-dir`) обязателен: без него окно
/// открывается в уже запущенном браузере, и `--kiosk-printing` не действует.
/// У кассы профиль свой — по той же причине.
String desktopShortcutTarget({required bool kassa}) {
  final profile = kassa ? 'profile-kassa' : 'profile';
  final parts = <String>[
    '"$kEdgeExePath"',
    '--app=$kCadmirSiteUrl',
    '--user-data-dir="%LOCALAPPDATA%\\Cadmir\\$profile"',
    '--no-first-run',
    '--no-default-browser-check',
    if (kassa) '--kiosk-printing',
  ];
  return parts.join(' ');
}

/// Где открыт лист: от этого зависит, предлагать ли установку.
@immutable
class DesktopInstallContext {
  const DesktopInstallContext({
    required this.isWeb,
    required this.isWindows,
    required this.inAppWindow,
  });

  /// Текущее окружение. На вебе [defaultTargetPlatform] Flutter берёт из
  /// браузера (Windows → [TargetPlatform.windows]).
  factory DesktopInstallContext.current() {
    final override = debugDesktopInstallContextOverride;
    if (override != null) return override;
    return DesktopInstallContext(
      isWeb: kIsWeb,
      isWindows: defaultTargetPlatform == TargetPlatform.windows,
      inAppWindow: kIsWeb && isDesktopAppWindow(),
    );
  }

  /// Программа открыта в браузере (а не собрана под устройство).
  final bool isWeb;

  /// Компьютер с Windows: установщик — файл .cmd, ярлык — Windows.
  final bool isWindows;

  /// Уже открыта своим окном (ярлыком «Цадмир»), а не вкладкой.
  final bool inAppWindow;

  /// Установщик здесь работает.
  bool get canInstall => isWeb && isWindows;
}

/// Подмена окружения в тестах: на виртуальной машине тестов [kIsWeb] всегда
/// false, и иначе лист нельзя было бы проверить в состоянии «Windows».
@visibleForTesting
DesktopInstallContext? debugDesktopInstallContextOverride;

/// Пункт «Цадмир на рабочем столе» в меню — только в браузере на Windows:
/// собранной под устройство программе ставить нечего, а на телефоне или Mac
/// пункт вёл бы к листу «только для Windows» и лишь занимал место в меню.
/// В самом окне «Цадмир» пункт остаётся: из него ставят ярлык кассы.
bool get desktopInstallOffered => DesktopInstallContext.current().canInstall;

/// Открыть лист «Цадмир на рабочем столе». [onDownload] — для тестов: вместо
/// скачивания получает адрес установщика и возвращает, началось ли
/// скачивание.
Future<void> showDesktopInstallSheet(
  BuildContext context, {
  bool Function(String url)? onDownload,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
        maxWidth: 720,
      ),
      child: DesktopInstallSheet(onDownload: onDownload),
    ),
  );
}

/// Пункт меню пользователя для оболочки приложения. Показывать, когда
/// [desktopInstallOffered]. [onTap] — если меню нужно сначала закрыть (лист
/// «Ещё»); без него пункт сам открывает лист.
class DesktopInstallMenuTile extends StatelessWidget {
  const DesktopInstallMenuTile({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.install_desktop_outlined),
      title: const Text('Цадмир на рабочем столе'),
      subtitle: const Text('Своё окно, чек одной кнопкой'),
      onTap: onTap ?? () => showDesktopInstallSheet(context),
    );
  }
}

/// Маленькая ссылка «Установить на компьютер» внизу экрана входа. Видна в
/// браузере на Windows, пока программа открыта вкладкой: в окне «Цадмир» она
/// уже стоит, а на других системах установщик не работает.
class DesktopInstallLink extends StatelessWidget {
  const DesktopInstallLink({super.key});

  @override
  Widget build(BuildContext context) {
    final env = DesktopInstallContext.current();
    if (!env.canInstall || env.inAppWindow) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Center(
        child: TextButton.icon(
          key: const Key('desktop-install-link'),
          onPressed: () => showDesktopInstallSheet(context),
          icon: const Icon(Icons.install_desktop_outlined, size: 16),
          label: const Text('Установить на компьютер'),
          style: TextButton.styleFrom(
            foregroundColor: AppColors.sub,
            textStyle: const TextStyle(fontSize: 12.5),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ),
    );
  }
}

/// Содержимое листа «Цадмир на рабочем столе».
class DesktopInstallSheet extends StatelessWidget {
  const DesktopInstallSheet({super.key, this.environment, this.onDownload});

  /// Окружение; null — текущее ([DesktopInstallContext.current]).
  final DesktopInstallContext? environment;

  /// Скачивание установщика; null — браузером ([startInstallerDownload]).
  final bool Function(String url)? onDownload;

  @override
  Widget build(BuildContext context) {
    final env = environment ?? DesktopInstallContext.current();
    final textTheme = Theme.of(context).textTheme;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        Text(
          'Цадмир на рабочем столе',
          // Шрифты переменные: жирность задаёт ось wght. Стили темы несут
          // её сами (800 у titleLarge), и copyWith(fontWeight:) без оси
          // оставлял заголовок на 800.
          style: textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            fontVariations: AppTypography.weight(FontWeight.w700),
          ),
        ),
        const SizedBox(height: 12),
        if (!env.canInstall)
          _OnlyWindows(isWeb: env.isWeb)
        else ...[
          if (env.inAppWindow) ...[
            const _Note(
              key: Key('desktop-in-window'),
              icon: Icons.check_circle_outline,
              color: AppColors.green,
              background: AppColors.greenBg,
              text:
                  'Вы уже в окне «Цадмир»: ярлык на этом компьютере стоит. '
                  'Установщик ниже нужен, чтобы добавить ярлык кассы или '
                  'поставить ярлык заново.',
            ),
            const SizedBox(height: 16),
          ],
          const _What(),
          const SizedBox(height: 16),
          _Download(onDownload: onDownload),
          const SizedBox(height: 20),
          const _Section('Касса: чек одной кнопкой'),
          const _Kassa(),
          const SizedBox(height: 20),
          const _Section('Без установщика — ярлык вручную'),
          const _Manual(),
        ],
      ],
    );
  }
}

class _OnlyWindows extends StatelessWidget {
  const _OnlyWindows({required this.isWeb});

  final bool isWeb;

  @override
  Widget build(BuildContext context) {
    return _Note(
      key: const Key('desktop-only-windows'),
      icon: Icons.info_outline,
      color: AppColors.blue,
      background: AppColors.blueBg,
      text: isWeb
          ? 'Ярлык «Цадмир» — только для Windows. На этом устройстве '
                'программа работает в браузере: добавьте её в закладки. '
                'Чтобы поставить ярлык, откройте программу в Edge или Chrome '
                'на компьютере с Windows.'
          : 'Ярлык «Цадмир» — только для Windows и ставится из браузера: '
                'откройте программу в Edge или Chrome на компьютере с Windows '
                'и нажмите «Установить на компьютер».',
    );
  }
}

class _What extends StatelessWidget {
  const _What();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Ярлык «Цадмир» на рабочем столе открывает программу двойным '
          'щелчком:',
        ),
        SizedBox(height: 8),
        _Bullet(
          icon: Icons.web_asset_outlined,
          title: 'Своё окно',
          text: 'без вкладок и адресной строки — не теряется среди сайтов.',
        ),
        _Bullet(
          icon: Icons.update,
          title: 'Всегда последняя версия',
          text: 'это тот же сайт, обновлять ничего не нужно.',
        ),
        _Bullet(
          icon: Icons.receipt_long_outlined,
          title: 'Чек одной кнопкой',
          text:
              'на компьютере кассы чек печатается сразу, без окна '
              'печати.',
        ),
      ],
    );
  }
}

class _Download extends StatefulWidget {
  const _Download({this.onDownload});

  final bool Function(String url)? onDownload;

  @override
  State<_Download> createState() => _DownloadState();
}

class _DownloadState extends State<_Download> {
  /// null — ещё не нажимали; true — скачивание началось; false — не вышло.
  bool? _started;

  void _download() {
    final url = Uri.base.resolve(kDesktopInstallerPath).toString();
    final started = (widget.onDownload ?? startInstallerDownload)(url);
    setState(() => _started = started);
  }

  @override
  Widget build(BuildContext context) {
    final url = Uri.base.resolve(kDesktopInstallerPath).toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const Key('desktop-download'),
            onPressed: _download,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Скачать установщик'),
          ),
        ),
        if (_started == true) ...[
          const SizedBox(height: 8),
          const Text(
            'Файл cadmir-install.cmd скачивается — дальше по шагам ниже.',
            style: TextStyle(color: AppColors.sub),
          ),
        ],
        if (_started == false) ...[
          const SizedBox(height: 8),
          Text(
            'Браузер не начал скачивание. Откройте этот адрес в Edge или '
            'Chrome: $url',
            style: const TextStyle(color: AppColors.red),
          ),
        ],
        const SizedBox(height: 12),
        const _Step(
          1,
          'Браузер может предупредить, что файл .cmd «может быть опасен» или '
          '«обычно не скачивается» — так он встречает любой установщик. '
          'Нажмите «Сохранить» или «Всё равно сохранить» (в Edge: «…» рядом '
          'с файлом → «Сохранить» → «Показать больше» → «Всё равно '
          'сохранить»).',
        ),
        const _Step(
          2,
          'Откройте скачанный файл cadmir-install.cmd — в списке загрузок '
          'браузера или в папке «Загрузки».',
        ),
        const _Step(
          3,
          'Windows может показать «Windows защитила ваш компьютер» — нажмите '
          '«Подробнее» → «Выполнить в любом случае». Спросит «Запустить этот '
          'файл?» — «Запустить». Прав администратора установщику не нужно.',
        ),
        const _Step(
          4,
          'Ответьте на вопрос о кассе: «Д» — это компьютер кассы с чековым '
          'принтером, «Н» — обычный компьютер.',
        ),
        const _Step(
          5,
          'На рабочем столе и в меню «Пуск» появится «Цадмир». Откройте его и '
          'войдите в программу — как обычно. Настройки этого компьютера у '
          'окна свои — выберите их в окне заново. Бумага для чеков — в '
          '«Кассе», значок принтера вверху справа («Печать чеков»).',
        ),
      ],
    );
  }
}

class _Kassa extends StatelessWidget {
  const _Kassa();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Ответ «Д» добавляет второй ярлык — «$kKassaShortcutName». Он '
          'открывает программу с ключом --kiosk-printing: в этом окне ВСЕ '
          'документы печатаются сразу на принтер по умолчанию Windows, без '
          'окна печати. Чек после оплаты — одной кнопкой.',
        ),
        SizedBox(height: 8),
        _Note(
          icon: Icons.print_outlined,
          color: AppColors.amber,
          background: AppColors.amberBg,
          text:
              'Принтер по умолчанию должен быть чековым: Пуск → Параметры → '
              'Устройства (в Windows 11 — Bluetooth и устройства) → Принтеры '
              'и сканеры. Там же выключите «Разрешить Windows управлять '
              'принтером, используемым по умолчанию», иначе Windows сама '
              'сменит принтер. Счета, отчёты и всё на листе A4 или на другом '
              'принтере печатайте из обычного окна «Цадмир» — там открывается '
              'окно печати.',
        ),
        SizedBox(height: 8),
        Text(
          'В окне «$kKassaShortcutName» войдите отдельно и выберите там '
          '«Печать чеков» («Касса» → значок принтера вверху справа; лента 80 '
          'или 58 мм, лист A4): настройки у этого окна свои, отдельно от '
          'обычного окна и от браузера. Проверьте пробной печатью — уже '
          'после того, как чековый принтер стал принтером по умолчанию.',
          style: TextStyle(color: AppColors.sub),
        ),
        SizedBox(height: 8),
        Text(
          'Окно запоминает принтер первой печати. Чек ушёл не на тот '
          'принтер? Сначала в окне кассы, при связи с интернетом, убедитесь, '
          'что нет операций «в очереди» (все оплаты подтверждены): папка '
          'окна хранит и их, и неотправленное пропадёт. Затем закройте окно '
          'кассы, удалите папку '
          r'%LOCALAPPDATA%\Cadmir\profile-kassa и откройте '
          '«$kKassaShortcutName» снова — войти придётся заново. Не уверены — '
          'позовите администратора.',
          style: TextStyle(color: AppColors.sub),
        ),
      ],
    );
  }
}

class _Manual extends StatelessWidget {
  const _Manual();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Если файл скачать нельзя: щёлкните правой кнопкой мыши по рабочему '
          'столу → «Создать» → «Ярлык». В поле «Укажите расположение объекта» '
          'вставьте строку ниже → «Далее» → имя «$kShortcutName» → «Готово».',
        ),
        const SizedBox(height: 10),
        _TargetLine(
          key: const Key('desktop-target-normal'),
          label: kShortcutName,
          target: desktopShortcutTarget(kassa: false),
        ),
        const SizedBox(height: 10),
        _TargetLine(
          key: const Key('desktop-target-kassa'),
          label: '$kKassaShortcutName — только на компьютере кассы',
          target: desktopShortcutTarget(kassa: true),
        ),
        const SizedBox(height: 8),
        const Text(
          'Windows отвечает, что не находит объект, — значит, Edge стоит в '
          'другой папке. Тогда воспользуйтесь установщиком: он находит Edge '
          'или Chrome сам.',
          style: TextStyle(color: AppColors.sub),
        ),
      ],
    );
  }
}

/// Строка «Объект» с кнопкой «Копировать». Подтверждение — на самой кнопке:
/// SnackBar лёг бы под лист и остался бы невидим.
class _TargetLine extends StatefulWidget {
  const _TargetLine({super.key, required this.label, required this.target});

  final String label;
  final String target;

  @override
  State<_TargetLine> createState() => _TargetLineState();
}

class _TargetLineState extends State<_TargetLine> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.target));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Объект для ярлыка «${widget.label}»',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontVariations: AppTypography.weight(FontWeight.w600),
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            widget.target,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _copy,
              icon: Icon(_copied ? Icons.check : Icons.copy_outlined, size: 18),
              label: Text(_copied ? 'Скопировано' : 'Копировать'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        // Ось wght вместе с fontWeight — см. заголовок листа.
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          fontVariations: AppTypography.weight(FontWeight.w700),
        ),
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AppColors.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$title — ',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontVariations: AppTypography.weight(FontWeight.w700),
                    ),
                  ),
                  TextSpan(text: text),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.number, this.text);

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 11,
            backgroundColor: AppColors.tealBg,
            child: Text(
              '$number',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                fontVariations: AppTypography.weight(FontWeight.w700),
                color: AppColors.tealDark,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({
    super.key,
    required this.icon,
    required this.color,
    required this.background,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final Color background;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: const TextStyle(color: AppColors.ink)),
          ),
        ],
      ),
    );
  }
}
