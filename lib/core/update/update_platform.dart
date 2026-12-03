import 'build_id.dart';
import 'update_platform_io.dart'
    if (dart.library.js_interop) 'update_platform_web.dart'
    as impl;

/// Идентификатор опубликованной сборки (файл [kBuildIdFileName]) или null,
/// если его не узнать: не веб, нет связи, файла нет, в нём не
/// идентификатор. Никогда не бросает.
Future<String?> fetchPublishedBuildId() => impl.fetchPublishedBuildId();

/// Перейти на опубликованную сборку: снять service worker'ы, очистить их
/// кэш и перезагрузить страницу. Без связи страницу НЕ трогает.
Future<ReloadOutcome> reloadToPublishedBuild() => impl.reloadToPublishedBuild();
