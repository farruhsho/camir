import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../auth/clinic_scope.dart';

/// Куда уходят ошибки, которые приложение пережило.
///
/// ЗАЧЕМ. В коде больше сотни `catch`-блоков, и десятки из них заканчивались
/// вызовом `debugPrint`. В отладочной сборке это строка в консоли; в
/// РЕЛИЗНОЙ ВЕБ-СБОРКЕ — ровно ничего. То есть каждый раз, когда дашборд
/// показывал нули вместо выручки или бланк выходил без номера, наружу не
/// попадало ни следа: клиника звонила и говорила «не работает», а посмотреть
/// было некуда.
///
/// Cloud Functions в проекте нет (решение владельца о тарифе Blaze не
/// принято), поэтому Crashlytics и серверный сбор недоступны. Firestore —
/// доступен, и коллекции `client_errors` достаточно, чтобы вопрос «что
/// случилось у кассира во вторник» перестал быть безответным.
///
/// ЧТО СЮДА НЕЛЬЗЯ ПИСАТЬ: ФИО, диагнозы, телефоны, суммы — вообще любые
/// данные пациента. Отчёт об ошибке читают не те, кому открыта медицинская
/// карта, и он не должен становиться обходным путём к ней. Поэтому у
/// [reportError] нет параметра под «данные документа»: только модуль,
/// операция и текст самой ошибки.
Future<void> reportError(
  Object error, {
  required String module,
  required String operation,
  StackTrace? stack,
}) async {
  // Печатаем всегда: в отладке консоль остаётся самым быстрым каналом.
  debugPrint('$module/$operation: $error');
  try {
    await FirebaseFirestore.instance.collection('client_errors').add(
      <String, dynamic>{
        'clinic_id': ClinicScope.current,
        'module': module,
        'operation': operation,
        // Обрезаем: длинный стек в документе Firestore — это плата за запись
        // и ничего сверх первых строк он обычно не объясняет.
        'message': _clip(error.toString(), 900),
        'stack': ?(stack == null ? null : _clip(stack.toString(), 2000)),
        'uid': FirebaseAuth.instance.currentUser?.uid,
        'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
        'release': kReleaseMode,
        'created_at': FieldValue.serverTimestamp(),
      },
    );
  } catch (e) {
    // Отчёт об ошибке, роняющий приложение, — худшее из возможного.
    // Молчим осознанно: единственный оставшийся канал уже задействован выше.
    debugPrint('error_reporter: не удалось отправить отчёт: $e');
  }
}

String _clip(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}…';
