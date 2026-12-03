/// Идентификатор сборки и сверка его с опубликованным.
///
/// ЗАЧЕМ. После выкатки новых правил вкладка со старой сборкой не проводит
/// ни платежей, ни открытия и закрытия смены — правила отвечают
/// «недостаточно прав». Обычный F5 её не лечит: service worker Flutter
/// отдаёт прежние `flutter_bootstrap.js` и `main.dart.js` из своего кэша, и
/// новая сборка приходит только со второй перезагрузки. Узнать об этом
/// кассиру было неоткуда — механизма обновления в приложении не было.
///
/// КАК. `tool/deploy.sh` вшивает в сборку идентификатор
/// (`--dart-define=BUILD_ID=…`) и кладёт его рядом файлом
/// [kBuildIdFileName]. Вкладка периодически читает файл в обход кэшей и,
/// если опубликован другой идентификатор, просит обновиться
/// (`NewVersionBanner`).
///
/// Нет идентификатора (локальная разработка, тесты, сборка не через
/// deploy.sh) или файл не прочитался — «не знаем», и тогда НИЧЕГО не
/// показывается: баннер без оснований приучил бы не верить баннеру.
library;

/// Идентификатор, вшитый при сборке. Пустая строка — не задан.
const String kEmbeddedBuildId = String.fromEnvironment('BUILD_ID');

/// Файл с идентификатором опубликованной сборки — рядом с `index.html`.
/// Имя держит в паре `tool/deploy.sh` (пишет файл) и `firebase.json`
/// (запрет кэширования); сверку держит test/m5_update_contract_test.dart.
const String kBuildIdFileName = 'build_id.txt';

/// Допустимая форма: то, что собирает deploy.sh (короткий хеш коммита,
/// `-dirty`, время) — латиница, цифры, точка, дефис, подчёркивание.
final RegExp _buildIdShape = RegExp(r'^[A-Za-z0-9._-]{1,80}$');

/// Идентификатор из текста файла или null, если текст на него не похож.
///
/// Firebase Hosting на отсутствующий файл отвечает `index.html` с кодом 200
/// (переадресация всего сайта на приложение), Netlify — страницей 404. Ни
/// то, ни другое не идентификатор, а «не знаем».
String? parseBuildId(String? raw) {
  if (raw == null) return null;
  final text = raw.trim();
  return _buildIdShape.hasMatch(text) ? text : null;
}

/// Опубликована ли другая сборка, чем та, что работает во вкладке.
///
/// true — только когда ОБА идентификатора известны и различаются. Любое
/// «не знаем» (свой не вшит, файл не прочитан, в файле не идентификатор) —
/// false: тревога без оснований хуже её отсутствия.
bool isNewBuildPublished({
  required String embedded,
  required String? published,
}) {
  final mine = parseBuildId(embedded);
  final theirs = parseBuildId(published);
  return mine != null && theirs != null && mine != theirs;
}

/// Чем закончилась попытка перейти на опубликованную сборку.
enum ReloadOutcome {
  /// Страница перезагружается — дальше работает новая сборка.
  reloading,

  /// Нет связи с сервером: страница НЕ перезагружена. Без связи и без
  /// кэша service worker'а она не открылась бы вовсе.
  offline,

  /// Сервер отвечает, но опубликованную версию не узнать (файла версии нет
  /// или в нём не идентификатор): страница НЕ перезагружена, обновить —
  /// вручную. «Нет связи» здесь было бы неправдой.
  unverified,

  /// Автоматически не вышло (не веб или браузер не дал снять service
  /// worker) — обновить вручную, Ctrl+Shift+R.
  manual,
}

/// Время сборки по Бишкеку (UTC+6, без перехода на летнее) из
/// идентификатора deploy.sh `<коммит>[-dirty]-<ГГГГММДДччммсс UTC>` —
/// «03.12.2026 16:15». `null` — времени в идентификаторе нет.
///
/// Тот же расчёт печатает deploy.sh (build_local_time): оператор сверяет
/// напечатанное с названием вкладки.
String? buildTimeText(String buildId) {
  final m = RegExp(
    r'-(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$',
  ).firstMatch(buildId.trim());
  if (m == null) return null;
  final p = <int>[for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
  final utc = DateTime.utc(p[0], p[1], p[2], p[3], p[4], p[5]);
  // Неверная дата (месяц 13) DateTime молча переносит — это не время сборки.
  if (utc.year != p[0] ||
      utc.month != p[1] ||
      utc.day != p[2] ||
      utc.hour != p[3] ||
      utc.minute != p[4] ||
      utc.second != p[5]) {
    return null;
  }
  final t = utc.add(const Duration(hours: 6));
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(t.day)}.${two(t.month)}.${t.year} ${two(t.hour)}:${two(t.minute)}';
}

/// Название вкладки браузера с версией сборки: «Цадмир · версия от
/// 03.12.2026 16:15».
///
/// ЗАЧЕМ. После выкатки на каждом рабочем месте проверяют, что вкладка
/// перешла на новую сборку. Признака, видного КАЖДОЙ роли, не было: пункт
/// меню «ККМ» есть у кассира и «Ресепшена», но не у регистратора, врача или
/// лаборанта — им оставалось гадать. Название вкладки видно всем, места на
/// экране не занимает и на табло очереди ничего не закрывает.
///
/// Идентификатор не вшит (локальная разработка, тесты) — название как есть.
String tabTitleWithBuild(String appTitle, String embeddedBuildId) {
  final id = parseBuildId(embeddedBuildId);
  if (id == null) return appTitle;
  final time = buildTimeText(id);
  final version = time == null ? 'версия $id' : 'версия от $time';
  return appTitle.trim().isEmpty ? version : '$appTitle · $version';
}
