import 'build_id.dart';

// Не веб (тесты, десктоп): опубликованной сборки рядом нет, перезагружать
// нечего. «Не знаем» — и баннер молчит.

Future<String?> fetchPublishedBuildId() async => null;

Future<ReloadOutcome> reloadToPublishedBuild() async => ReloadOutcome.manual;
