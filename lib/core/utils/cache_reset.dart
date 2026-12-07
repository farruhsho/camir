import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Отметка «локальный кэш Firestore нужно стереть при следующем старте».
const String _kPendingKey = 'cadmir_cache_clear_pending';

/// Ставится при ВЫХОДЕ из системы — и только когда очередь записей
/// уходящего сотрудника подтверждённо ушла на сервер (см. [rememberUnsentWrites]).
///
/// ЗАЧЕМ ОТЛОЖЕННАЯ ОЧИСТКА, А НЕ СРАЗУ. Офлайн-персистентность включена без
/// ограничения размера (`main.dart`), поэтому каждый прочитанный за смену
/// документ — карты пациентов, платежи, результаты анализов — ложится на диск:
/// IndexedDB в вебе, SQLite на десктопе. Инвалидация провайдеров при выходе
/// убирает это из памяти, но не с диска, и на общем рабочем месте в
/// регистратуре картотека клиники остаётся лежать на чужом компьютере.
///
/// Стереть её в момент выхода невозможно: `clearPersistence()` работает только
/// до первого обращения к Firestore либо после `terminate()`, а
/// терминированный экземпляр — синглтон, и следующий вход после него просто не
/// состоялся бы. Поэтому выход ставит отметку, а чистит старт приложения — до
/// того, как кто-либо успеет что-то прочитать. Данные лежат на диске между
/// выходом и следующим запуском, но прочитать их можно только через само
/// приложение, которое на запуске их и стирает.
Future<void> markCacheClearPending() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPendingKey, true);
  } catch (e) {
    // Отметка не поставилась — кэш переживёт выход. Хуже, чем хотелось, но
    // ронять выход из-за этого нельзя: невозможность выйти опаснее
    // оставшегося кэша.
    debugPrint('cache_reset: не удалось поставить отметку: $e');
  }
}

/// Префикс ключей «у сотрудника с этим uid на этом компьютере могли
/// остаться неотправленные записи». Один ключ на uid, а не общий список:
/// вкладки одного браузера пишут в одно хранилище, и «прочитать список —
/// дописать — записать» из двух вкладок теряло бы чужую запись. В ключе и
/// значении — только uid и состояние, ни ФИО, ни адреса.
///
/// ЗАЧЕМ (решение владельца 07.12.2026). Очередь неотправленных записей
/// Firestore своя у каждого входа (в вебе — в IndexedDB, по uid) и уходит
/// на сервер, только пока вошёл ЕЁ сотрудник. Раньше «Выйти» ставил отметку
/// очистки при любой очереди, а старт перед `clearPersistence` ждал очередь
/// только ТЕКУЩЕГО входа — после выхода ничьего: платёж, проведённый без
/// связи («запись уйдёт сама, не проводите повторно»), и затем «Выйти» —
/// стирался бы на следующем старте молча. Теперь выход, который не
/// дождался очереди или не мог её проверить, кэш к очистке не помечает и
/// запоминает uid, а старт не чистит кэш, пока помнит хоть один.
const String kUnsentWritesKeyPrefix = 'cadmir_unsent_writes__';

/// Очередь не ушла за отведённое время, пока вход был ещё этого сотрудника.
const String _kPending = 'pending';

/// Очередь проверить было нельзя (вход Firebase к моменту выхода уже не
/// этой вкладки, ожидание сорвалось) — «неизвестно», а не «пусто».
const String _kUnknown = 'unknown';

/// Что известно о неотправленных записях на этом компьютере.
enum UnsentWrites {
  /// Ни один uid не запомнен.
  none,

  /// Запомнены только uid, чью очередь проверить было нельзя.
  unknown,

  /// Хотя бы у одного uid очередь не ушла до выхода.
  pending,
}

/// Запомнить: у [uid] на этом компьютере могли остаться неотправленные
/// записи. [confirmedPending] — очередь точно не ушла (ожидание истекло,
/// пока вход был его); иначе — «неизвестно». «Не ушла» не понижается до
/// «неизвестно».
///
/// Не запомнилось (хранилище браузера отказало) — снимаем отметку очистки:
/// иначе ближайший старт стёр бы эту очередь, ничего о ней не зная.
Future<void> rememberUnsentWrites(
  String uid, {
  bool confirmedPending = false,
}) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    // Другая вкладка могла записать то же раньше — читаем хранилище, а не
    // память этой вкладки.
    await prefs.reload();
    final key = '$kUnsentWritesKeyPrefix$uid';
    if (!confirmedPending && prefs.getString(key) == _kPending) return;
    final ok = await prefs.setString(
      key,
      confirmedPending ? _kPending : _kUnknown,
    );
    if (!ok) throw StateError('хранилище не приняло запись');
  } catch (e) {
    debugPrint('cache_reset: не удалось запомнить неотправленные записи: $e');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPendingKey);
    } catch (_) {
      // Хранилище не работает вовсе — старт его тоже не прочитает и кэш не
      // сотрёт (clearCacheIfPending при сбое чтения ничего не делает).
    }
  }
}

/// Забыть [uid]: его очередь подтверждённо ушла на сервер, пока вход был
/// его (повторный вход или выход с дождавшейся очередью). Сбой — не беда:
/// запомненный лишний раз uid только откладывает очистку кэша.
Future<void> forgetUnsentWrites(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await prefs.remove('$kUnsentWritesKeyPrefix$uid');
  } catch (e) {
    debugPrint('cache_reset: не удалось снять запись о неотправленных: $e');
  }
}

/// Запомнен ли [uid]. Сбой чтения — `false`: ответ нужен только, чтобы
/// решить, проверять ли очередь после входа ради [forgetUnsentWrites], а
/// не проверить её значит лишь дольше помнить uid.
Future<bool> isUnsentWritesRemembered(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.containsKey('$kUnsentWritesKeyPrefix$uid');
  } catch (_) {
    return false;
  }
}

/// Префикс ключа «сотрудник с этим uid нажал „Выйти“, а выход ещё не
/// закончился». Только uid — ни ФИО, ни адреса; значение — время нажатия
/// (миллисекунды Unix).
///
/// ЗАЧЕМ (ревью 07.12.2026). «Выйти» до 5 секунд ждёт очередь записей,
/// пока вход ещё его, и только потом делает `signOut` (`AuthController`).
/// Закрыл человек вкладку в эти секунды — а так делают сразу после
/// «Выйти» — `signOut` не случался, вход Firebase оставался в браузере, и
/// следующий, кто откроет приложение на этом компьютере, работал бы под
/// ушедшим: с его правами и его `created_by`. Отметка ставится ДО ожидания
/// и снимается, когда выход закончен; старт, нашедший её у восстановленного
/// входа, заканчивает выход сам (`AuthController._finishInterruptedExit`).
///
/// ВРЕМЯ, А НЕ `true` (ревью дельты 07.12.2026, вторая вкладка). Вход
/// Firebase у вкладок браузера общий, и вторая открытая вкладка того же
/// сотрудника после закрытой первой оставалась в его сессии: события входа
/// она не получала, а отметку читал только старт. Теперь она сама
/// заканчивает выход, когда отметка старше всего ожидания выхода
/// (`AuthController`, `kAbandonedExitAfter`), — а для этого нужно знать,
/// когда «Выйти» нажали: живая вкладка, которая ещё ждёт очередь, должна
/// успеть закончить сама.
const String kExitRequestedKeyPrefix = 'cadmir_exit_requested__';

/// Отметить: [uid] нажал «Выйти» сейчас. `true` — отметка записана. Не
/// записалось — выход идёт дальше: хуже отметки только невозможность выйти.
Future<bool> markExitRequested(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return await prefs.setInt(
      '$kExitRequestedKeyPrefix$uid',
      DateTime.now().millisecondsSinceEpoch,
    );
  } catch (e) {
    debugPrint('cache_reset: не удалось отметить выход: $e');
    return false;
  }
}

/// Забрать отметку «Выйти» [uid] себе: снять её, если она есть. `true` —
/// отметка была, и брошенный выход заканчивает вызывающий (старт или
/// другая вкладка, `AuthController`).
///
/// ЗАЧЕМ ЗАБИРАТЬ ДО `signOut`, а не снимать после (ревью дельты
/// 07.12.2026). Вкладка, где нажали «Выйти», может оказаться живой, но
/// опоздавшей, и о `signOut` другой вкладки она узнаёт не сразу: сверка
/// входа у неё ещё видит этого сотрудника. Пропажа СВОЕЙ отметки говорит
/// ей, что выход забрали ([isExitMarkGone]): тогда она не забывает uid, не
/// помечает кэш к очистке и не делает второй `signOut`.
///
/// Сбой чтения — `false`, «отметки нет». Не снялась — всё равно `true`:
/// выход важнее отметки, а оставшаяся отметка при закрытой сессии ничего не
/// делает.
Future<bool> takeExitRequested(String uid) async {
  final key = '$kExitRequestedKeyPrefix$uid';
  final SharedPreferences prefs;
  try {
    prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (_exitTime(prefs.get(key)) == null) return false;
  } catch (_) {
    return false;
  }
  try {
    await prefs.remove(key);
  } catch (e) {
    debugPrint('cache_reset: не удалось снять отметку выхода: $e');
  }
  return true;
}

/// Отметки «Выйти» [uid] точно нет: хранилище прочитано, ключа нет. Сбой
/// чтения — `false`: «не знаем» — не «забрали» (`AuthController` по
/// «забрали» отказывается от своего `signOut`).
Future<bool> isExitMarkGone(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return _exitTime(prefs.get('$kExitRequestedKeyPrefix$uid')) == null;
  } catch (_) {
    return false;
  }
}

/// Когда [uid] нажал «Выйти», не дождавшись конца выхода; `null` — отметки
/// нет.
///
/// Отметка без времени (`true` писала сборка до 07.12.2026, до выкатки она
/// была только у разработчика) — «очень давно»: выход по ней давно брошен.
/// Сбой чтения — `null`, «отметки нет», как у [isExitRequested]: иначе сбой
/// хранилища браузера выкидывал бы каждого.
Future<DateTime?> exitRequestedAt(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return _exitTime(prefs.get('$kExitRequestedKeyPrefix$uid'));
  } catch (_) {
    return null;
  }
}

DateTime? _exitTime(Object? stored) => switch (stored) {
  null || false => null,
  final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
  _ => DateTime.fromMillisecondsSinceEpoch(0),
};

/// Снять отметку «Выйти» [uid]: выход закончен или [uid] вошёл заново.
Future<void> clearExitRequested(String uid) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await prefs.remove('$kExitRequestedKeyPrefix$uid');
  } catch (e) {
    debugPrint('cache_reset: не удалось снять отметку выхода: $e');
  }
}

/// Нажимал ли [uid] «Выйти», не дождавшись конца выхода — при любом
/// значении отметки (время или `true` прежней сборки). Сбой чтения —
/// `false`: сеанс восстанавливается, как до этой отметки, — иначе сбой
/// хранилища браузера выкидывал бы каждого на каждом старте.
Future<bool> isExitRequested(String uid) async =>
    await exitRequestedAt(uid) != null;

/// Что запомнено о неотправленных записях на этом компьютере (для экрана
/// входа). Сбой чтения — [UnsentWrites.unknown]: «не смогли прочитать» —
/// не «записей нет».
Future<UnsentWrites> unsentWritesOnDevice() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return _unsentWrites(prefs);
  } catch (_) {
    return UnsentWrites.unknown;
  }
}

UnsentWrites _unsentWrites(SharedPreferences prefs) {
  var result = UnsentWrites.none;
  for (final k in prefs.getKeys()) {
    if (!k.startsWith(kUnsentWritesKeyPrefix)) continue;
    if (prefs.get(k) == _kPending) return UnsentWrites.pending;
    result = UnsentWrites.unknown;
  }
  return result;
}

/// Стирает локальный кэш, если отметка стоит. Вызывать на СТАРТЕ, после
/// `Firebase.initializeApp` и ДО первого обращения к Firestore. [db] — для
/// тестов; по умолчанию `FirebaseFirestore.instance`.
///
/// Возвращает `true`, если кэш был стёрт — вызывающий может об этом сообщить.
///
/// ИЗВЕСТНОЕ ОГРАНИЧЕНИЕ (07.12.2026, не исправлено). `waitForPendingWrites`
/// ниже настраивает экземпляр Firestore, а после этого `clearPersistence`
/// отказывает: «Persistence can only be cleared before a Firestore instance
/// is initialized…» (failed-precondition; проверено на Firebase JS SDK
/// 11.10.0 — @firebase/firestore 4.8.0, приложение грузит 12.17.0, проверка
/// там та же). Ошибку ловит `catch` ниже, отметка остаётся — то есть в
/// вебе очистка, по всей видимости, не происходит вовсе. Менять порядок
/// без проверки ВСЕЙ очереди на диске нельзя: первая настоящая очистка
/// стёрла бы очереди, оставленные до этой правки (их uid никто не
/// запомнил). Подробно — docs/ibn_sina/PHASE5A.md.
Future<bool> clearCacheIfPending([FirebaseFirestore? db]) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(_kPendingKey) != true) return false;

    // СНАЧАЛА — очереди сотрудников, которые вышли, не дождавшись своих
    // записей (или когда проверить их было нельзя). Очередь Firestore своя у
    // каждого входа, и `waitForPendingWrites` ниже видит только очередь
    // ТЕКУЩЕГО входа — после «Выйти» ничью. Раньше этой проверки не было,
    // и выход ЛЮБОГО сотрудника на этом компьютере (его очередь пуста —
    // отметка ставится) стирал на следующем старте неотправленную очередь
    // другого. Отметку не снимаем: очистка случится, когда очередь
    // запомненного сотрудника уйдёт и его uid будет забыт. Firestore здесь
    // не трогаем вовсе.
    if (_unsentWrites(prefs) != UnsentWrites.none) {
      debugPrint(
        'cache_reset: очистка отложена — на этом компьютере могли остаться '
        'неотправленные записи вышедшего сотрудника',
      );
      return false;
    }

    final firestore = db ?? FirebaseFirestore.instance;

    // Очередь ТЕКУЩЕГО входа (сеанс восстановлен на старте).
    //
    // `clearPersistence()` стирает локальную базу ЦЕЛИКОМ, вместе с очередью
    // записей, которые ещё не ушли на сервер. А система этим записям дала
    // прямое обещание: текст `WriteNotConfirmed` говорит кассиру «запись уже
    // поставлена в очередь и уйдёт на сервер сама, не проводите повторно».
    // Стереть её на следующем старте — значит уничтожить платёж, который
    // пациент уже оплатил, и сделать это молча.
    //
    // Приватность кэша на общем рабочем месте важна, но она НЕ СТОИТ
    // потерянных денег пациента: при непустой очереди очистка откладывается,
    // отметка остаётся, и попытка повторится на следующем старте — когда
    // записи уже уйдут.
    try {
      await firestore.waitForPendingWrites().timeout(kPendingWritesWait);
    } on TimeoutException {
      debugPrint('cache_reset: очистка отложена — есть неотправленные записи');
      return false;
    }

    await firestore.clearPersistence();
    await prefs.remove(_kPendingKey);
    return true;
  } catch (e) {
    // Если очистить не удалось, отметку НЕ снимаем: попробуем на следующем
    // старте. Снять её здесь значило бы молча отказаться от очистки навсегда.
    debugPrint('cache_reset: не удалось стереть кэш: $e');
    return false;
  }
}

/// Сколько ждать, пока очередь записей опустеет, прежде чем отложить очистку.
///
/// Пять секунд: при живой связи очередь уходит почти мгновенно, а ждать
/// дольше на старте приложения нельзя — пользователь смотрит на пустой экран.
const Duration kPendingWritesWait = Duration(seconds: 5);
