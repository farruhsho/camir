import 'desktop_platform_io.dart'
    if (dart.library.js_interop) 'desktop_platform_web.dart'
    as impl;

/// Программа открыта своим окном — ярлыком «Цадмир» (браузер с `--app`) или
/// установленной страницей, а не вкладкой браузера. Вне веба — false.
///
/// Признак — медиазапрос `display-mode`. Проверено на Edge и Chrome
/// (03.12.2026): окно `--app` отвечает `standalone`, обычная вкладка —
/// `browser`. Метку в адресе ярлыка (`?desktop=1`) не ставим: такой адрес
/// service worker Flutter не узнаёт (в его списке есть только `/`), и без
/// связи ярлык открывал бы ошибку браузера вместо программы.
bool isDesktopAppWindow() => impl.isDesktopAppWindow();

/// Начать скачивание установщика по адресу [url]. false — платформа скачать
/// не может (не веб): показывать кнопку там нечем.
bool startInstallerDownload(String url) => impl.startInstallerDownload(url);
