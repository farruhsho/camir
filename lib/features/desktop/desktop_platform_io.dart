// Не веб (тесты, сборки под устройство): окна браузера нет, скачивать
// установщик нечем.

bool isDesktopAppWindow() => false;

bool startInstallerDownload(String url) => false;
