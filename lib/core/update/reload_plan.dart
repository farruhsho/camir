/// Что делает кнопка «Обновить» и что она говорит, если обновить не вышло, —
/// без браузера, чтобы это проверялось тестами (`update_platform_web.dart`
/// только выполняет).
library;

import 'build_id.dart';

/// Файл сборки, который кнопка «Обновить» перекачивает мимо HTTP-кэша
/// браузера (`cache: 'reload'`).
class RefreshFile {
  const RefreshFile(this.path, {this.required = true});

  /// Путь от корня сайта (как в `build/web`), без ведущего «/».
  final String path;

  /// Без этого файла новая сборка не запустится. Необязательный файл, на
  /// который сервер ответил ошибкой, пропускается: в этой сборке его может
  /// не быть (у Flutter меняется состав ассетов), и это не повод оставлять
  /// человека на старой версии.
  final bool required;
}

/// Файлы без хеша в имени, чьи прежние версии могут лежать в HTTP-кэше.
///
/// ЗАЧЕМ ШРИФТЫ. Firebase Hosting до 03.12.2026 отдавал всё `*.js`,
/// `*.ttf`, `*.otf` с `public, max-age=31536000, immutable`. Шрифт иконок
/// `MaterialIcons-Regular.otf` — урезанный при сборке набор ТОЛЬКО
/// использованных иконок, и называется одинаково в каждой сборке. Браузер,
/// открывавший программу на cadmir-erp.web.app раньше, держит старый набор
/// год и не спрашивает сервер — новые иконки (меню «ККМ», полоса новой
/// версии) выходят пустыми. Ctrl+Shift+R его не обновляет: шрифты Flutter
/// грузит после события load, а жёсткая перезагрузка в Chromium обходит
/// кэш только для того, что запрошено до него. Раньше здесь были только
/// `flutter_bootstrap.js` и `main.dart.js`.
///
/// Манифесты ассетов под годовое правило не попадали (`.json`, `.bin`), но
/// Hosting по умолчанию отдавал их с `max-age=3600`: в первый час после
/// выкатки браузер мог взять список шрифтов прежней сборки. Перекачать их
/// дёшево. `AssetManifest.json` текущий Flutter не собирает — его нет.
const List<RefreshFile> kRefreshFiles = <RefreshFile>[
  RefreshFile('flutter_bootstrap.js'),
  RefreshFile('main.dart.js'),
  RefreshFile('assets/FontManifest.json', required: false),
  RefreshFile('assets/AssetManifest.bin', required: false),
  RefreshFile('assets/AssetManifest.bin.json', required: false),
  RefreshFile('assets/fonts/MaterialIcons-Regular.otf', required: false),
  RefreshFile(
    'assets/packages/cupertino_icons/assets/CupertinoIcons.ttf',
    required: false,
  ),
];

/// Чем ответил сервер на запрос файла.
enum FetchResult {
  /// Ответ 2xx, тело дочитано.
  ok,

  /// Сервер ответил, но ошибкой (404, 5xx): связь ЕСТЬ.
  httpError,

  /// Ответа нет: сеть, обрыв, таймаут.
  noAnswer,
}

/// Первый шаг кнопки — запрос файла версии [kBuildIdFileName]: `null` —
/// можно снимать service worker и перезагружать; иначе — чем закончить, НЕ
/// трогая страницу.
///
/// Раньше любой непрочитанный файл версии означал «нет связи». Но если файл
/// пропал (выкатка обычной `flutter build web` без deploy.sh стирает
/// build/web), сервер отвечает — 404 у Netlify или `index.html` у Hosting, —
/// и полоса просила проверить интернет, который в порядке.
ReloadOutcome? reloadPrecheck(FetchResult result, String? publishedText) =>
    switch (result) {
      FetchResult.noAnswer => ReloadOutcome.offline,
      FetchResult.httpError => ReloadOutcome.unverified,
      FetchResult.ok =>
        parseBuildId(publishedText) == null ? ReloadOutcome.unverified : null,
    };

/// Перекачка файла [file]: `null` — дальше; иначе — чем закончить.
///
/// Нет ответа — «нет связи». Ошибка сервера на обязательном файле — вручную
/// (связь есть, Ctrl+Shift+R поможет); на необязательном — пропустить.
ReloadOutcome? refetchOutcome(RefreshFile file, FetchResult result) =>
    switch (result) {
      FetchResult.ok => null,
      FetchResult.noAnswer => ReloadOutcome.offline,
      FetchResult.httpError => file.required ? ReloadOutcome.manual : null,
    };

/// Что написать в полосе, если обновить не вышло; `null` — страница
/// перезагружается, писать нечего.
String? reloadProblemText(ReloadOutcome outcome) => switch (outcome) {
  ReloadOutcome.reloading => null,
  ReloadOutcome.offline =>
    'Нет связи с сервером — обновить сейчас нельзя. Проверьте интернет и '
        'нажмите «Обновить» ещё раз.',
  ReloadOutcome.unverified =>
    'Не удалось проверить новую версию — обновите страницу (Ctrl+Shift+R).',
  ReloadOutcome.manual =>
    'Обновить автоматически не получилось. Нажмите Ctrl+Shift+R.',
};
