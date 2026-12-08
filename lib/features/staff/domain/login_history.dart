import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import 'staff_status.dart';

/// История входов в карточке сотрудника и подсказки к ней (фаза 5в, ТЗ 5.7).

/// Сколько последних входов показывает карточка (и среди скольких ищется
/// «новое устройство»).
const int kLoginHistoryLimit = 30;

/// Подпись под историей — всегда (ТЗ 5.7, 5.12).
String loginHistoryCaption({DateTime? trackingSince}) =>
    'Входы, записанные приложением; вход в обход приложения или вход, '
    'запись которого не дошла, сюда не попадает; входы до '
    '${staffDate(trackingSince ?? kLoginTrackingSince)} не записывались.';

/// Подпись под подсказками.
const String kLoginHintsCaption = 'Подсказки приложения, а не защита сервера.';

/// Запись истории входов.
class LoginEvent {
  const LoginEvent({
    required this.id,
    required this.uid,
    required this.outcome,
    this.at,
    this.authTime,
    this.userAgent = '',
    this.buildId = '',
    this.platform = '',
  });

  final String id;
  final String uid;

  /// `ok` | `blocked`.
  final String outcome;

  /// Серверное время записи; `null` — не подтверждена сервером.
  final DateTime? at;
  final int? authTime;
  final String userAgent;
  final String buildId;
  final String platform;

  bool get blocked => outcome == 'blocked';

  factory LoginEvent.fromMap(String id, Map<String, dynamic> m) {
    String str(Object? v) => v is String ? v.trim() : '';
    final at = m['at'];
    final t = m['auth_time'];
    return LoginEvent(
      id: id,
      uid: str(m['uid']),
      outcome: str(m['outcome']),
      at: at is Timestamp ? at.toDate() : (at is DateTime ? at : null),
      authTime: t is num ? t.toInt() : null,
      userAgent: str(m['user_agent']),
      buildId: str(m['build_id']),
      platform: str(m['platform']),
    );
  }
}

/// Устройство словами БЕЗ номера версии: «Chrome · Windows».
///
/// Без версии нарочно (ТЗ 5.7, ревью Ч19): иначе каждое обновление браузера
/// давало бы ложное «новое устройство».
String loginDeviceFamily(String userAgent, {String platform = ''}) {
  final ua = userAgent;
  String? browser;
  if (ua.contains('YaBrowser/')) {
    browser = 'Яндекс Браузер';
  } else if (ua.contains('Edg/') || ua.contains('Edge/')) {
    browser = 'Edge';
  } else if (ua.contains('OPR/') || ua.contains('Opera')) {
    browser = 'Opera';
  } else if (ua.contains('Firefox/')) {
    browser = 'Firefox';
  } else if (ua.contains('Chrome/') || ua.contains('CriOS/')) {
    browser = 'Chrome';
  } else if (ua.contains('Safari/')) {
    browser = 'Safari';
  }
  final low = ua.toLowerCase();
  String? os;
  if (low.contains('android')) {
    os = 'Android';
  } else if (low.contains('iphone') || low.contains('ipad')) {
    os = 'iOS';
  } else if (low.contains('windows')) {
    os = 'Windows';
  } else if (low.contains('mac os') || low.contains('macos')) {
    os = 'macOS';
  } else if (low.contains('cros')) {
    os = 'ChromeOS';
  } else if (low.contains('linux')) {
    os = 'Linux';
  }
  if (browser == null && os == null) {
    if (platform == 'windows') return 'Приложение · Windows';
    return ua.isEmpty ? 'устройство не записано' : 'другое устройство';
  }
  if (browser == null) return 'Приложение · $os';
  return os == null ? browser : '$browser · $os';
}

/// Время по Бишкеку (UTC+6, без перехода на летнее время).
DateTime bishkekTime(DateTime t) => t.toUtc().add(const Duration(hours: 6));

/// Подсказки к входу.
enum LoginHint {
  newDevice('новое устройство'),
  night('ночью'),
  blocked('попытка войти в заблокированную учётку');

  const LoginHint(this.label);

  final String label;
}

/// Подсказки к каждой записи [events] (новые сверху, как отдаёт запрос) —
/// по индексу записи.
///
/// * «новое устройство» — семейство браузера и система без версии не
///   встречались в БОЛЕЕ РАННИХ входах среди показанных; у самого раннего
///   входа окна сравнивать не с чем — подсказки нет;
/// * «ночью» — 00:00–06:00 по Бишкеку;
/// * «попытка войти в заблокированную учётку» — исход `blocked`.
List<Set<LoginHint>> loginHints(List<LoginEvent> events) {
  final out = <Set<LoginHint>>[];
  for (var i = 0; i < events.length; i++) {
    final e = events[i];
    final hints = <LoginHint>{};
    if (e.blocked) hints.add(LoginHint.blocked);
    final at = e.at;
    if (at != null && bishkekTime(at).hour < 6) hints.add(LoginHint.night);
    final older = events.sublist(i + 1);
    if (older.isNotEmpty) {
      final fam = loginDeviceFamily(e.userAgent, platform: e.platform);
      final seen = older.any(
        (o) => loginDeviceFamily(o.userAgent, platform: o.platform) == fam,
      );
      if (!seen) hints.add(LoginHint.newDevice);
    }
    out.add(hints);
  }
  return out;
}

// ---- Фаза 5г: «Входы, которые ещё могут действовать» (ТЗ 5.7, 5.12) ----

/// Сколько последних входов клиники читает окно «Срок сеанса» в
/// «Клиниках», чтобы назвать число входов старше срока.
const int kClinicLoginScanLimit = 500;

/// Входы с исходом `ok`, которые ещё могут действовать: время входа позже
/// метки «сеансы до этого момента недействительны» ([markSec]; `null` —
/// метки нет) и, если у клиники есть срок ([maxHours]), не старше срока на
/// [now] (серверное «сейчас»; `null` — по сроку не отсекаем).
///
/// Метка не числом ([markBroken]) — правила не пускают ни один вход: список
/// пуст.
///
/// ЧЕГО СПИСОК НЕ ЗНАЕТ (экран говорит это словами,
/// [activeLoginsNotes]): входы, не записанные приложением; добровольные
/// выходы; что все вкладки одного браузера — один вход.
List<LoginEvent> possiblyActiveLogins(
  List<LoginEvent> events, {
  int? markSec,
  bool markBroken = false,
  int? maxHours,
  DateTime? now,
}) {
  if (markBroken) return const <LoginEvent>[];
  return <LoginEvent>[
    for (final e in events)
      if (!e.blocked &&
          e.outcome == 'ok' &&
          e.authTime != null &&
          (markSec == null || e.authTime! > markSec) &&
          (maxHours == null ||
              now == null ||
              now.isBefore(
                DateTime.fromMillisecondsSinceEpoch(
                  (e.authTime! + maxHours * 3600) * 1000,
                ),
              )))
        e,
  ];
}

/// Нужна ли полоса «Список неполный» (ТЗ 5.7): метки нет или она раньше
/// начала записи входов — входы до [trackingSince] не записывались и могут
/// действовать.
bool activeLoginsIncomplete({
  required int? markSec,
  DateTime? trackingSince,
}) {
  if (markSec == null) return true;
  final since = trackingSince ?? kLoginTrackingSince;
  return markSec * 1000 < since.millisecondsSinceEpoch;
}

/// Полоса «Список неполный» (ТЗ 5.7, 5.12).
String activeLoginsIncompleteText({DateTime? trackingSince}) =>
    'Список неполный: входы до '
    '${staffDate(trackingSince ?? kLoginTrackingSince)} не записывались и '
    'могут действовать. Чтобы список стал полным, нажмите «Завершить все '
    'сеансы».';

/// Подписи под списком «Входы, которые ещё могут действовать» — всегда.
List<String> activeLoginsNotes({
  required String? authTimeCaveat,
  required String passwordChangeText,
}) => <String>[
  'Входы, записанные приложением; вход в обход приложения или вход, запись '
      'которого не дошла, сюда не попадает.',
  'Добровольные выходы не учитываются; все вкладки одного браузера — один '
      'вход.',
  '${passwordChangeText[0].toUpperCase()}${passwordChangeText.substring(1)}.',
  ?authTimeCaveat,
];

/// Сколько входов клиники старше [hours] часов на [now] — для
/// подтверждения срока сеанса в «Клиниках» (ТЗ 5.7). По истории: только
/// записанные приложением входы `ok`, добровольные выходы не учитываются.
int loginsOlderThan(
  List<LoginEvent> events, {
  required int hours,
  required DateTime now,
}) {
  final edge = now.subtract(Duration(hours: hours));
  var n = 0;
  for (final e in events) {
    if (e.blocked || e.outcome != 'ok') continue;
    final at = e.authTime == null
        ? e.at
        : DateTime.fromMillisecondsSinceEpoch(e.authTime! * 1000);
    if (at != null && at.isBefore(edge)) n++;
  }
  return n;
}
