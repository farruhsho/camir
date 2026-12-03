import 'package:web/web.dart' as web;

/// Режимы отображения «своим окном»: `standalone` — окно `--app` и
/// установленная страница, `minimal-ui` и `window-controls-overlay` —
/// установленная страница с другим оформлением окна.
const List<String> _appWindowModes = <String>[
  'standalone',
  'minimal-ui',
  'window-controls-overlay',
];

bool isDesktopAppWindow() {
  try {
    for (final mode in _appWindowModes) {
      if (web.window.matchMedia('(display-mode: $mode)').matches) return true;
    }
  } catch (_) {
    // Медиазапрос не поддержан — не знаем, значит не утверждаем «вы в окне».
  }
  return false;
}

bool startInstallerDownload(String url) {
  try {
    // Ссылка с download: файл сохраняется, страница программы остаётся на
    // месте. Сервер к тому же отдаёт его с Content-Disposition: attachment
    // (firebase.json, web/_headers).
    web.HTMLAnchorElement()
      ..href = url
      ..download = 'cadmir-install.cmd'
      ..click();
    return true;
  } catch (_) {
    return false;
  }
}
