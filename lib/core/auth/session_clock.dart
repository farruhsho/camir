/// Время текущего входа и серверное «сейчас» для сеансов (фаза 5г,
/// docs/ibn_sina/PHASE5_TZ.md: 4.4, 5.2, 5.7).
///
/// ЗАЧЕМ. Правила сравнивают время входа токена (`auth_time`) с меткой
/// «сеансы до этого момента недействительны» и со сроком сеанса клиники по
/// СЕРВЕРНЫМ часам (`request.time`). Клиент вторит им (вердикт, полоса
/// продления, запрет денег за 5 минут до конца), и ему нужны те же два
/// числа:
/// * время входа — из клеймов токена;
/// * «сейчас» — часы компьютера ПЛЮС поправка, узнанная, когда сервер
///   выдал свежий токен: `iat` (секунды выдачи сервером) минус местное
///   время в тот момент. Поправки нет — серверного «сейчас» нет, и по сроку
///   сеанса клиент сам не выходит: компьютер с неверной датой иначе
///   выкидывало бы сразу после каждого входа, хотя правила его пускают.
///
/// Статик, как `SessionEnd` и `AuditSession`: читают его и контроллер
/// входа, и денежные репозитории без `ref`.
library;

/// Секунды выдачи токена сервером (`iat`) или `null`.
///
/// `(… as num).toInt()`: на web клейм может прийти дробным `num` (ТЗ 5.2,
/// в браузере не проверено); строка — запасной путь.
int? iatSecFromClaims(Map<String, dynamic>? claims) {
  final v = claims?['iat'];
  if (v is num) return v.toInt();
  if (v is String) return num.tryParse(v)?.toInt();
  return null;
}

/// Время входа (`auth_time`, целые секунды) — та же формула, что
/// `authTimeSecFromClaims` в staff_profile.dart (не импортируется отсюда,
/// чтобы ядро не зависело от слоя входа).
int? _authTimeFromClaims(Map<String, dynamic>? claims) {
  final v = claims?['auth_time'];
  if (v is num) return v.toInt();
  if (v is String) return num.tryParse(v)?.toInt();
  return null;
}

/// Наибольшее расхождение часов, которое ещё считается поправкой. `iat`
/// токена, взятого из кэша, может быть старше часа — тогда это не поправка,
/// а возраст токена; такой токен поправку не даёт (см. [SessionClock.note]).
const Duration kClockSkewSane = Duration(days: 2);

class SessionClock {
  SessionClock._();

  /// Время текущего входа этой вкладки (`auth_time`), секунды Unix.
  static int? authTimeSec;

  /// uid, к чьему входу относится [authTimeSec] (защита от позднего ответа
  /// токена прежнего сотрудника).
  static String? uid;

  /// Серверное время минус местное, узнанное по свежему токену.
  static Duration? skew;

  /// Часы компьютера — подменяются в тестах.
  static DateTime Function() localNow = DateTime.now;

  /// Клеймы токена [claims] входа [forUid].
  ///
  /// [fresh] — токен только что выдан сервером (вход паролем,
  /// принудительное обновление, продление паролем): только тогда `iat` —
  /// это «сейчас» сервера, и из него берётся поправка. Токен из кэша её не
  /// даёт: его `iat` — время выдачи, а не время ответа.
  ///
  /// [newLogin] — вход паролем или продление паролем: время входа этой
  /// вкладки становится новым. Иначе узнанное время входа НЕ заменяется:
  /// если прод переносит `auth_time` на вход с другого компьютера (исход V1
  /// «переносится»), обновлённый токен принёс бы время ЧУЖОГО входа, а срок
  /// сеанса и «завершено» приложение считает по входу этой вкладки
  /// (вариант (а) вопроса 4).
  static void note(
    Map<String, dynamic>? claims, {
    required String forUid,
    required bool fresh,
    bool newLogin = false,
    DateTime? localAt,
  }) {
    if (uid != forUid) {
      uid = forUid;
      authTimeSec = null;
      skew = null;
    }
    final at = _authTimeFromClaims(claims);
    if (at != null && (authTimeSec == null || newLogin)) authTimeSec = at;
    if (!fresh) return;
    final iat = iatSecFromClaims(claims);
    if (iat == null) return;
    final local = localAt ?? localNow();
    final s = Duration(milliseconds: iat * 1000 - local.millisecondsSinceEpoch);
    if (s.abs() <= kClockSkewSane) skew = s;
  }

  /// Серверное «сейчас» или `null`, если поправки нет.
  static DateTime? serverNow() {
    final s = skew;
    return s == null ? null : localNow().add(s);
  }

  /// Сброс при выходе и перед новым входом.
  static void clear() {
    authTimeSec = null;
    uid = null;
    skew = null;
  }
}

/// Предупредить о конце сеанса — за 30 минут (ТЗ 5.7).
const Duration kSessionRenewWarning = Duration(minutes: 30);

/// Денежную операцию не начинать — за 5 минут до конца (ТЗ 5.7).
const Duration kSessionMoneyStop = Duration(minutes: 5);

/// Пределы срока сеанса клиники (`clinics.session_max_hours`, ТЗ 3.4) —
/// те же числа, что в правилах `clinicFieldsOk` (сверка — подэтап 5д, ТЗ 7).
const int kSessionMaxHoursMin = 8;
const int kSessionMaxHoursMax = 72;

/// Конец сеанса: время входа + срок клиники (так считают правила:
/// `request.time < auth_time * 1000 + duration(h)`). `null` — срока нет или
/// время входа неизвестно.
DateTime? sessionDeadline({int? authTimeSec, int? sessionMaxHours}) {
  if (authTimeSec == null || sessionMaxHours == null) return null;
  return DateTime.fromMillisecondsSinceEpoch(
    (authTimeSec + sessionMaxHours * 3600) * 1000,
  );
}

/// Где сеанс относительно своего конца.
enum SessionPhase {
  /// Срока нет, или неизвестно время входа, или нет серверного «сейчас».
  unknown,

  /// До конца больше 30 минут.
  ok,

  /// Меньше 30 минут — полоса «Продлить».
  renewSoon,

  /// Меньше 5 минут — денежные операции не начинаются.
  moneyStopped,

  /// Срок вышел (правила уже отказывают).
  expired,
}

SessionPhase sessionPhase({DateTime? deadline, DateTime? serverNow}) {
  if (deadline == null || serverNow == null) return SessionPhase.unknown;
  if (!serverNow.isBefore(deadline)) return SessionPhase.expired;
  final left = deadline.difference(serverNow);
  if (left <= kSessionMoneyStop) return SessionPhase.moneyStopped;
  if (left <= kSessionRenewWarning) return SessionPhase.renewSoon;
  return SessionPhase.ok;
}

/// Конец текущего сеанса для денежного запрета — ставит оболочка
/// приложения (полоса сеанса) по сроку клиники и времени входа. `null` —
/// срока нет (у «Цадмир» срок не задан: запрет не действует вовсе) или
/// сеанс владельца платформы (срок его не ограничивает, ТЗ 4.0 п. 6).
class SessionGuard {
  SessionGuard._();

  static DateTime? deadline;
}

/// Денежная операция не начата: до конца сеанса меньше 5 минут (ТЗ 5.7).
class SessionEndingSoon implements Exception {
  const SessionEndingSoon(this.deadline);

  final DateTime deadline;

  @override
  String toString() {
    String two(int v) => v.toString().padLeft(2, '0');
    final d = deadline;
    return 'Сеанс закончится в ${two(d.hour)}:${two(d.minute)} — сначала '
        'продлите сеанс (кнопка «Продлить» в полосе вверху экрана, ввести '
        'пароль). Денежная операция не начата, ничего не записано.';
  }
}

/// Проверка перед НАЧАЛОМ денежной операции: бросает [SessionEndingSoon],
/// если до конца сеанса меньше [kSessionMoneyStop]. Без срока или без
/// серверного «сейчас» — ничего (решают правила).
///
/// ЗАЧЕМ. Запись, ушедшая в очередь за минуту до конца срока и долетевшая
/// после, будет отклонена правилами — платёж, о котором кассир уже сказал
/// пациенту «проведено». Лучше не начинать.
void ensureSessionAllowsMoney({DateTime? deadline, DateTime? serverNow}) {
  final d = deadline ?? SessionGuard.deadline;
  final now = serverNow ?? SessionClock.serverNow();
  if (d == null || now == null) return;
  final phase = sessionPhase(deadline: d, serverNow: now);
  if (phase == SessionPhase.moneyStopped || phase == SessionPhase.expired) {
    throw SessionEndingSoon(d);
  }
}
