import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Отметка «локальный кэш Firestore нужно стереть при следующем старте».
const String _kPendingKey = 'cadmir_cache_clear_pending';

/// Ставится при ВЫХОДЕ из системы.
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

/// Стирает локальный кэш, если отметка стоит. Вызывать на СТАРТЕ, после
/// `Firebase.initializeApp` и ДО первого обращения к Firestore.
///
/// Возвращает `true`, если кэш был стёрт — вызывающий может об этом сообщить.
Future<bool> clearCacheIfPending() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_kPendingKey) != true) return false;
    await FirebaseFirestore.instance.clearPersistence();
    await prefs.remove(_kPendingKey);
    return true;
  } catch (e) {
    // Если очистить не удалось, отметку НЕ снимаем: попробуем на следующем
    // старте. Снять её здесь значило бы молча отказаться от очистки навсегда.
    debugPrint('cache_reset: не удалось стереть кэш: $e');
    return false;
  }
}
