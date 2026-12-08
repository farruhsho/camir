import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

/// Вердикт о сеансе по своему профилю (docs/ibn_sina/PHASE5_TZ.md, 5.2).
///
/// ЗАЧЕМ. До фазы 5а приложение не слушало свой профиль: блокировка
/// доходила до открытой вкладки только после перезапуска, а до того
/// сотрудник работал дальше и получал на каждое действие «Недостаточно
/// прав» без объяснения. Правила (`staffOk`, `workingAs`) отказывают
/// отключённому сразу, поэтому клиент обязан выйти сам и сказать почему.
///
/// Вердикты: [SessionOk], [SessionDisabled] (5а), [SessionEnded] — вход
/// раньше метки «сеансы до этого момента недействительны» и
/// [SessionExpired] — вышел срок сеанса клиники (5г).
sealed class SessionVerdict {
  const SessionVerdict();
}

/// Работать можно.
final class SessionOk extends SessionVerdict {
  const SessionOk();
}

/// Доступ закрыт: профиль отключён (`disabled == true`) или его нет.
///
/// Поля вида, причины, автора и времени пишет блокировка с причиной
/// (подэтап 5б). У профиля, отключённого раньше, их нет — тогда `null`, и
/// текст говорит «не записано», а не придумывает.
final class SessionDisabled extends SessionVerdict {
  const SessionDisabled({
    this.kind,
    this.reason,
    this.byName,
    this.at,
    this.profileMissing = false,
  });

  /// `'blocked'` | `'deactivated'` | `null` (вид не записан).
  final String? kind;
  final String? reason;
  final String? byName;
  final DateTime? at;

  /// Документа профиля нет (подтверждено сервером).
  final bool profileMissing;
}

/// Сеанс завершён меткой `sessions_valid_after` (5г): время текущего входа
/// не позже неё.
final class SessionEnded extends SessionVerdict {
  const SessionEnded({this.markSec, this.bySelf = false, this.broken = false});

  /// Метка, целые секунды Unix (`null` — метка не число, см. [broken]).
  final int? markSec;

  /// Метку поставил сам сотрудник («Выйти на всех устройствах»).
  final bool bySelf;

  /// Метка записана не числом (`null`, строка, отметка времени — в обход
  /// приложения): правила на ней падают ошибкой и не пускают НИ ОДИН вход,
  /// в том числе новый. Сказать это словами — честнее, чем «Недостаточно
  /// прав» на каждом экране.
  final bool broken;
}

/// Вышел срок сеанса клиники (5г): от входа прошло [hours] часов.
final class SessionExpired extends SessionVerdict {
  const SessionExpired({required this.loginAt, required this.hours});

  final DateTime loginAt;
  final int hours;
}

/// Вердикт по профилю [profile] (`null` — документа нет).
///
/// Повторяет формулу правил:
/// * `s.get('disabled', false) != true` — отключён ТОЛЬКО профиль с
///   `disabled == true`; строка `'true'` или `1` правилами за отключение не
///   считаются, и клиент не выкидывает того, кого правила пускают;
/// * `sessOk`: `auth_time > s.get('sessions_valid_after', -1)` — строгое
///   `>`: вход в ту же секунду, что метка, тоже завершён. Нет ключа —
///   проверки нет. Ключ есть, но не число — правила падают ошибкой, то есть
///   отказ ([SessionEnded.broken]);
/// * срок сеанса (`clinicStateOk`): `request.time < auth_time + N ч`;
///   владельца платформы не ограничивает (ТЗ 4.0 п. 6 — его пускают
///   раньше).
///
/// [authTimeSec] — время текущего входа (`null` — неизвестно: метку и срок
/// тогда не судим, решают правила). [uid] — чей вход (метку поставил он
/// сам — другой текст). [sessionMaxHours] — срок клиники сеанса;
/// [serverNow] — серверное «сейчас» (часы компьютера с поправкой из
/// токена); без него по сроку клиент НЕ выходит (ТЗ 5.2): компьютер с
/// неверной датой выкидывало бы сразу после входа, хотя правила его
/// пускают.
SessionVerdict sessionVerdict(
  Map<String, dynamic>? profile, {
  int? authTimeSec,
  String? uid,
  int? sessionMaxHours,
  DateTime? serverNow,
}) {
  if (profile == null) return const SessionDisabled(profileMissing: true);
  if (profile['disabled'] == true) {
    return SessionDisabled(
      kind: _text(profile['disabled_kind']),
      reason: _text(profile['blocked_reason']),
      byName: _text(profile['blocked_by_name']),
      at: _time(profile['blocked_at']),
    );
  }
  if (authTimeSec == null) return const SessionOk();
  if (profile.containsKey('sessions_valid_after')) {
    final mark = profile['sessions_valid_after'];
    final by = profile['sessions_valid_after_by'];
    final self = uid != null && by is String && by == uid;
    if (mark is! num) return SessionEnded(bySelf: self, broken: true);
    if (!(authTimeSec > mark)) {
      return SessionEnded(markSec: mark.toInt(), bySelf: self);
    }
  }
  if (profile['is_platform_admin'] != true &&
      sessionMaxHours != null &&
      serverNow != null) {
    final deadline = DateTime.fromMillisecondsSinceEpoch(
      (authTimeSec + sessionMaxHours * 3600) * 1000,
    );
    if (!serverNow.isBefore(deadline)) {
      return SessionExpired(
        loginAt: DateTime.fromMillisecondsSinceEpoch(authTimeSec * 1000),
        hours: sessionMaxHours,
      );
    }
  }
  return const SessionOk();
}

/// Срок сеанса клиники из документа `clinics/{id}` (`session_max_hours`)
/// или `null`: нет поля, `null`, не целое число. Значение вне 8–72 правила
/// при записи не пропустят; уже лежащее — читается как есть (правила
/// считают с ним).
int? sessionMaxHoursOf(Object? raw) {
  if (raw is int) return raw > 0 ? raw : null;
  if (raw is num && raw == raw.roundToDouble() && raw > 0) return raw.toInt();
  return null;
}

/// Текст экрана выхода по вердикту «не ok» (ТЗ 5.12).
String sessionVerdictText(SessionVerdict v) => switch (v) {
  SessionOk() => '',
  SessionDisabled() => sessionEndText(v),
  SessionEnded() => sessionEndedText(v),
  SessionExpired() => sessionExpiredText(v),
};

/// «Сеанс завершён администратором ДД.ММ ЧЧ:ММ» / «Вы вышли на всех
/// устройствах ДД.ММ ЧЧ:ММ» (ТЗ 5.12).
String sessionEndedText(SessionEnded v) {
  if (v.broken) {
    return 'Сеанс закрыт: отметка «сеансы завершены» в вашем профиле '
        'записана неверно, и база не пускает ни один вход. Обратитесь к '
        'администратору.';
  }
  final sec = v.markSec;
  final when = sec == null
      ? ''
      : ' ${_ddMmHhMm(DateTime.fromMillisecondsSinceEpoch(sec * 1000))}';
  return v.bySelf
      ? 'Вы вышли на всех устройствах$when. Войдите заново.'
      : 'Сеанс завершён администратором$when. Войдите заново.';
}

/// «Сеанс истёк: вход был ДД.ММ ЧЧ:ММ, срок сеанса клиники — N ч» (ТЗ 5.12).
String sessionExpiredText(SessionExpired v) =>
    'Сеанс истёк: вход был ${_ddMmHhMm(v.loginAt)}, срок сеанса клиники — '
    '${v.hours} ч. Войдите заново.';

/// Текст экрана выхода по вердикту (ТЗ 5.12, «Выкинуло: заблокирован»).
///
/// Чего нет в профиле — сказано словами: «Недостаточно прав» вместо
/// причины отправлял человека выяснять свою роль, а выдуманная дата или
/// причина хуже признанного незнания.
String sessionEndText(SessionDisabled v) {
  if (v.profileMissing) {
    return 'Профиль сотрудника не найден. Обратитесь к администратору.';
  }
  final at = v.at;
  final when = at == null ? ' (когда — не записано)' : ' ${_ddMmHhMm(at)}';
  final what = v.kind == 'deactivated'
      ? 'Учётная запись деактивирована$when.'
      : 'Доступ закрыт администратором$when.';
  final reason = v.reason;
  final why = reason == null
      ? ' Причина не записана.'
      : ' Причина: ${_withoutFinalDot(reason)}.';
  return '$what$why Обратитесь к администратору.';
}

/// Текст выхода, когда вход Firebase в этом браузере закончился сам
/// (`authStateChanges` прислал «никто не вошёл»).
///
/// Причину клиент не знает: выход в другой вкладке того же браузера,
/// смена пароля или вход, который больше не действует, выглядят одинаково.
/// Поэтому названы все — а не «вы вышли в другой вкладке», которое было бы
/// догадкой.
const String kSignedOutElsewhereText =
    'Сеанс входа завершён: выход выполнен в другой вкладке этого браузера '
    'или вход больше не действует. Войдите заново.';

/// Текст выхода, когда вход Firebase в этом браузере сменился на ДРУГОГО
/// сотрудника без промежуточного «никто не вошёл».
///
/// ЗАЧЕМ. Вход Firebase у вкладок одного браузера общий. Если в другой
/// вкладке X вышел и вошёл Y, эта вкладка (особенно фоновая — она опрашивает
/// хранилище входа реже) видит сразу Y. Раньше такое событие считалось
/// «от прежней подписки» и отбрасывалось: вкладка показывала X с его меню и
/// кнопками, а каждый запрос и каждая запись (`created_by`) шли уже от
/// имени Y. Сеанс здесь закрывается — но вход Y не трогается: выход отсюда
/// выкинул бы Y и из его вкладки.
const String kOtherUserSignedInText =
    'В этом браузере выполнен вход другим сотрудником (в другой вкладке или '
    'окне), поэтому сеанс в этой вкладке закрыт. Войдите заново.';

/// Текст выхода, когда эта вкладка сама закончила «Выйти», нажатое в
/// ДРУГОЙ вкладке и брошенное там (ревью 07.12.2026, вторая вкладка).
///
/// ЗАЧЕМ. «Выйти» до 5 секунд ждёт очередь записей и только потом делает
/// `signOut`. Закрыли ту вкладку в эти секунды — вход Firebase ушедшего
/// оставался в браузере, а вторая открытая вкладка событий входа не
/// получала: следующий за этим компьютером работал в ней под ушедшим, с
/// его правами и его `created_by`. Теперь она замечает давнюю отметку
/// «Выйти» и заканчивает выход сама (`AuthController`).
///
/// Что ту вкладку закрыли — вывод, а не знание (она могла и зависнуть),
/// поэтому «по всей видимости». О записях здесь ни слова: что о них
/// известно, говорит заметка экрана входа («могли остаться»).
const String kAbandonedExitFinishedText =
    'Выход, начатый в другой вкладке, закончен здесь: там нажали «Выйти», '
    'а вкладку, по всей видимости, закрыли, не дождавшись конца. '
    'Войдите заново.';

/// Причина, по которой сеанс закрыт, для [friendlyError] (чистая функция
/// без `ref`) — как `ClinicScope.accessLevel`.
///
/// ЗАЧЕМ. Между вердиктом «не ok» и выходом открытые экраны ещё успевают
/// получить отказ правил на свои запросы. Без этого поля сотрудник читал бы
/// «Недостаточно прав» за мгновение до экрана с настоящей причиной.
///
/// Ставит контроллер входа при вердикте «не ok», снимает — успешный вход.
/// `ClinicScope.clear()` его НЕ трогает: выход как раз и ставит причину.
class SessionEnd {
  SessionEnd._();

  static String? reason;
}

String? _text(dynamic v) {
  if (v is! String) return null;
  final t = v.trim();
  return t.isEmpty ? null : t;
}

DateTime? _time(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  return null;
}

String _withoutFinalDot(String s) =>
    s.endsWith('.') ? s.substring(0, s.length - 1) : s;

String _ddMmHhMm(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
}
