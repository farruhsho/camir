import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'build_id.dart';
import 'reload_plan.dart';

/// Сколько ждать ответа на запрос файла версии: висящий запрос — то же
/// «не знаем», что и упавший.
const Duration _fetchTimeout = Duration(seconds: 15);

/// Запрос файла версии: чем ответил сервер и что в файле (только при
/// [FetchResult.ok]).
Future<(FetchResult, String?)> _probePublished() async {
  web.Response res;
  try {
    // Метка времени в адресе и no-store: ответ не берётся ни из HTTP-кэша,
    // ни из кэша service worker'а Flutter (он узнаёт только адреса из своего
    // списка, а файл версии в этот список не входит — deploy.sh пишет его
    // после сборки).
    final url = '$kBuildIdFileName?t=${DateTime.now().millisecondsSinceEpoch}';
    res = await web.window
        .fetch(url.toJS, web.RequestInit(cache: 'no-store'))
        .toDart
        .timeout(_fetchTimeout);
  } catch (_) {
    return (FetchResult.noAnswer, null);
  }
  // Сервер ответил ошибкой — связь есть (404 у Netlify, если файла нет).
  if (!res.ok) return (FetchResult.httpError, null);
  try {
    final text = (await res.text().toDart.timeout(_fetchTimeout)).toDart;
    return (FetchResult.ok, text);
  } catch (_) {
    // Тело оборвалось — связь ненадёжна: как «нет ответа».
    return (FetchResult.noAnswer, null);
  }
}

Future<String?> fetchPublishedBuildId() async {
  final (result, text) = await _probePublished();
  return result == FetchResult.ok ? parseBuildId(text) : null;
}

Future<ReloadOutcome> reloadToPublishedBuild() async {
  // 1. Связь и опубликованная версия — ДО того, как что-то снимать. Без
  //    service worker'а и его кэша страница без связи не открылась бы
  //    вовсе: кассир остался бы с ошибкой браузера вместо работающей (пусть
  //    и старой) программы. Сервер отвечает, а версию не узнать —
  //    «обновите вручную», а не «нет связи» (reloadPrecheck).
  final (probe, text) = await _probePublished();
  final stop = reloadPrecheck(probe, text);
  if (stop != null) return stop;

  // 2. Снять service worker'ы. Пока он зарегистрирован, перезагрузка снова
  //    получает прежнюю сборку из его кэша.
  if (!await _unregisterServiceWorkers()) return ReloadOutcome.manual;

  // 3. Очистить Cache Storage — там лежит прежняя сборка.
  if (!await _clearCacheStorage()) return ReloadOutcome.manual;

  // 4. Обновить HTTP-кэш файлов без хеша в имени (kRefreshFiles: загрузчик,
  //    код и шрифты иконок). Firebase Hosting отдавал их с годовым
  //    immutable-кэшем (firebase.json до 03.12.2026), и после снятия service
  //    worker'а перезагрузка взяла бы прежние файлы уже из HTTP-кэша.
  //    cache: 'reload' идёт в сеть мимо кэша и кладёт в него свежий ответ.
  //    Страница ещё под снятым service worker'ом, но его кэш пуст, и он сам
  //    идёт в сеть с тем же режимом.
  for (final file in kRefreshFiles) {
    final stopAt = refetchOutcome(file, await _refetch(file.path));
    if (stopAt != null) return stopAt;
  }

  // 5. Ещё раз Cache Storage: снятый service worker, отвечая на шаг 4, мог
  //    положить ответы обратно в свой кэш.
  if (!await _clearCacheStorage()) return ReloadOutcome.manual;

  web.window.location.reload();
  return ReloadOutcome.reloading;
}

Future<bool> _unregisterServiceWorkers() async {
  try {
    final navigator = web.window.navigator;
    // Вне защищённого контекста (http не на localhost) service worker'ов нет
    // вовсе — снимать нечего.
    if (!navigator.has('serviceWorker')) return true;
    final regs =
        (await navigator.serviceWorker.getRegistrations().toDart).toDart;
    for (final reg in regs) {
      await reg.unregister().toDart;
    }
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _clearCacheStorage() async {
  try {
    if (!web.window.has('caches')) return true;
    final caches = web.window.caches;
    final keys = (await caches.keys().toDart).toDart;
    for (final key in keys) {
      await caches.delete(key.toDart).toDart;
    }
    return true;
  } catch (_) {
    return false;
  }
}

Future<FetchResult> _refetch(String file) async {
  web.Response res;
  try {
    res = await web.window
        .fetch(file.toJS, web.RequestInit(cache: 'reload'))
        .toDart
        .timeout(const Duration(minutes: 2));
  } catch (_) {
    return FetchResult.noAnswer;
  }
  if (!res.ok) return FetchResult.httpError;
  try {
    // Дочитать тело: оборванный ответ в кэш не ляжет, и перезагрузка
    // снова взяла бы прежний файл.
    await res.arrayBuffer().toDart.timeout(const Duration(minutes: 2));
    return FetchResult.ok;
  } catch (_) {
    return FetchResult.noAnswer;
  }
}
