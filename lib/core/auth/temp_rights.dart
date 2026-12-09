/// Временные права (фаза 5е «Ибн Сина», docs/ibn_sina/PHASE5_TZ.md: 3.1,
/// 4.0 п. 5, 4.6, 5.1, 5.9).
///
/// ЗАЧЕМ. Право «до даты» (замещение кассира или заведующего на время
/// отпуска) снимается само — правилами, без записи: `permAs` даёт код, пока
/// `request.time < temp_until[код]`. Клиент вторит той же формуле: кнопка
/// по временному коду есть, пока срок в будущем, и пропадает в момент
/// истечения (таймер `AuthController`), а не только при следующем входе.
///
/// Здесь — чистые функции и пределы, общие для редактора (запись карты),
/// сборки прав клиента (`profilePermissions`) и денежного замка
/// (`lockForMoney`). Числа [kTempRightsMax] и [kTempRightsDays] — те же, что
/// в правилах (`tempOk`, `tempValOk`); совпадение держит
/// test/p5d_rules_constants_test.dart.
library;

import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import '../../features/auth/domain/auth_user.dart';
import 'role_catalog.dart';
import 'session_clock.dart';

/// Не больше стольких временных кодов у сотрудника (`tempOk`:
/// `t.size() <= 5`).
const int kTempRightsMax = 5;

/// Срок — не дальше стольких дней от «сейчас» сервера (`tempValOk`:
/// `request.time + duration.value(31, 'd')`).
const int kTempRightsDays = 31;

/// «дня / дней» после «не дольше N», «не дальше N» (родительный падеж):
/// «1 дня», «21 дня», «31 дня», но «2 дней», «11 дней», «30 дней».
String tempDaysWord(int n) {
  final m100 = n % 100;
  if (m100 % 10 == 1 && m100 != 11) return 'дня';
  return 'дней';
}

/// Коды, которые временными не бывают (ТЗ 3.1; правила `tempForbidden()`):
/// управление персоналом, настройками и клиниками. Правила берут
/// `staff.manage` и `settings.manage` постоянным кодом (`hasFixedPerm`), а
/// `clinics.manage` клиент выводит из флага владельца — карта, заложенная в
/// обход приложения, их не даёт ни в базе, ни на экране.
const Set<String> kTempForbiddenPermissions = <String>{
  'staff.manage',
  'settings.manage',
  'clinics.manage',
};

/// Денежную операцию по ВРЕМЕННОМУ коду не начинать за столько до его
/// конца (ТЗ 5.9): офлайн-запись, долетевшая после срока, будет отклонена
/// правилами (`request.time` — момент синхронизации), а кассиру уже сказано
/// «не проводите повторно».
const Duration kTempMoneyStop = Duration(minutes: 15);

/// Самый долгий шаг таймера истечения. Браузер держит задержку
/// `setTimeout` в 32 битах (≈ 24,8 суток): задержка в 31 день переполнилась
/// бы и сработала СРАЗУ. Поэтому таймер не ставится дальше этого шага, а
/// на шаге — пересчёт и новый таймер.
const Duration kTempRecheckMax = Duration(hours: 6);

/// Запас при записи карты: код, чей срок кончается раньше, чем через
/// столько, выбрасывается как истёкший. Правило требует каждое значение
/// строго позже `request.time` — а оно наступает после нажатия «Сохранить»
/// (и при медленной связи — заметно после): ключ, истекающий «вот-вот»,
/// дал бы отказ всей записи.
const Duration kTempWriteMargin = Duration(minutes: 2);

/// «Сейчас» для временных прав: серверное (часы компьютера плюс поправка
/// из свежего токена, [SessionClock.serverNow]), а без поправки — часы
/// компьютера. Правила судят по серверному времени; часы компьютера —
/// лучшее, что есть без связи.
DateTime tempNow() => SessionClock.serverNow() ?? SessionClock.localNow();

/// Значение карты → время или `null` (не Timestamp: такое право правила не
/// дают — `request.time < строка` ошибка, то есть отказ).
DateTime? tempValueToDate(Object? v) {
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  return null;
}

/// Все записи карты `temp_until`, которые могут давать право: ключ — строка
/// не из [kTempForbiddenPermissions], значение — отметка времени. Истёкшие —
/// тоже (для плитки и журнала); действующие — [activeTempRights].
Map<String, DateTime> tempRightsOf(Object? raw) {
  final out = <String, DateTime>{};
  if (raw is! Map) return out;
  for (final e in raw.entries) {
    final k = e.key;
    if (k is! String || kTempForbiddenPermissions.contains(k)) continue;
    final t = tempValueToDate(e.value);
    if (t != null) out[k] = t;
  }
  return out;
}

/// Действующие временные коды: срок строго позже [now] — как у правил
/// (`request.time < temp_until[код]`): в самый момент срока права уже нет.
Map<String, DateTime> activeTempRights(Object? raw, DateTime now) => {
  for (final e in tempRightsOf(raw).entries)
    if (now.isBefore(e.value)) e.key: e.value,
};

/// Через сколько пересчитать права, чтобы временный код пропал в момент
/// истечения; `null` — временных кодов нет. Не дольше [kTempRecheckMax].
Duration? tempRecheckDelay(Map<String, DateTime> temp, DateTime now) {
  DateTime? next;
  for (final t in temp.values) {
    if (next == null || t.isBefore(next)) next = t;
  }
  if (next == null) return null;
  final left = next.difference(now);
  if (left.isNegative) return Duration.zero;
  return left > kTempRecheckMax ? kTempRecheckMax : left;
}

/// [u] без временных кодов, чей срок наступил к [now] (таймер истечения).
/// Ничего не истекло — тот же объект: состояние сессии не меняется и
/// провайдеры не перезапускаются.
AuthUser dropExpiredTempRights(AuthUser u, DateTime now) {
  final expired = <String>{
    for (final e in u.tempUntil.entries)
      if (!now.isBefore(e.value)) e.key,
  };
  if (expired.isEmpty) return u;
  return u.copyWith(
    permissions: [
      for (final c in u.permissions)
        if (!expired.contains(c)) c,
    ],
    tempUntil: {
      for (final e in u.tempUntil.entries)
        if (!expired.contains(e.key)) e.key: e.value,
    },
  );
}

/// Есть ли у [u] код [code] ПОСТОЯННО — не только временным ключом.
/// Зеркало правил: супер-флаг даёт всё, кроме явных кодов утверждения и
/// `clinics.manage` (как `AuthUser.can` / `hasExplicitPermission`).
bool holdsPermanently(AuthUser u, String code) {
  if (u.isSuperuser &&
      code != 'clinics.manage' &&
      !kExplicitOnlyPermissions.contains(code)) {
    return true;
  }
  return !u.tempUntil.containsKey(code) && u.permissions.contains(code);
}

/// Срок кода [code], если он у [u] ТОЛЬКО временный; иначе `null`.
DateTime? tempOnlyUntil(AuthUser? u, String code) =>
    u == null || holdsPermanently(u, code) ? null : u.tempUntil[code];

String _two(int v) => v.toString().padLeft(2, '0');

/// «12.12 18:00» — срок для плитки и журнала.
String formatTempUntil(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.day)}.${_two(l.month)} ${_two(l.hour)}:${_two(l.minute)}';
}

/// «до 18:00» (сегодня) или «до 12.12 18:00» — срок на кнопке (ТЗ 5.9).
String tempUntilShort(DateTime t, {DateTime? now}) {
  final l = t.toLocal();
  final n = (now ?? tempNow()).toLocal();
  final sameDay = l.year == n.year && l.month == n.month && l.day == n.day;
  return sameDay
      ? 'до ${_two(l.hour)}:${_two(l.minute)}'
      : 'до ${formatTempUntil(l)}';
}

/// Подпись к кнопке денежной операции по коду [code]: « (до 18:00)», если
/// код у [user] только временный, иначе пусто. Кнопка «Касса» тогда
/// читается «Принять оплату (до 18:00)».
String tempRightButtonSuffix(AuthUser? user, String code, {DateTime? now}) {
  final t = tempOnlyUntil(user, code);
  return t == null ? '' : ' (${tempUntilShort(t, now: now)})';
}

/// Короткое имя денежного кода для сообщения: «Касса», «Выплаты».
String tempMoneyAreaOf(String code) {
  if (code.startsWith('payroll.')) return 'выплаты';
  return 'касса';
}

/// Денежный ли код (ТЗ 5.9: `payments.*`, `cash.*`; выплата процента идёт
/// из кассы тем же замком — тоже).
bool isMoneyPermission(String code) =>
    code.startsWith('payments.') ||
    code.startsWith('cash.') ||
    code == 'payroll.manage';

/// Права сессии для денежного замка — кладёт `AuthController` при каждом
/// новом состоянии (как `AuditSession`): `lockForMoney` зовут репозитории
/// без `ref`.
class TempRightsGuard {
  TempRightsGuard._();

  static AuthUser? user;
}

/// Денежная операция не начата: право на неё — временное и кончается
/// меньше чем через [kTempMoneyStop] (ТЗ 5.9).
class TempRightEndingSoon implements Exception {
  const TempRightEndingSoon(this.code, this.until);

  final String code;
  final DateTime until;

  @override
  String toString() {
    final l = until.toLocal();
    return 'Временное право (${tempMoneyAreaOf(code)}) действует до '
        '${_two(l.hour)}:${_two(l.minute)} ${_two(l.day)}.${_two(l.month)}. '
        'За ${kTempMoneyStop.inMinutes} минут до конца срока денежная '
        'операция не начинается: запись, дошедшая до сервера после срока, '
        'будет отклонена. Денежная операция не начата, ничего не записано. '
        'Продлить право может администратор.';
  }
}

/// Проверка перед НАЧАЛОМ денежной операции, которой нужен ЛЮБОЙ из кодов
/// [anyOf] (так проверяют правила: изъятие — `payments.create` или
/// `cash.adjust`). Бросает [TempRightEndingSoon], если ни одного из них нет
/// постоянно, а самый долгий временный кончается не позже чем через
/// [kTempMoneyStop]. Ни одного кода нет вовсе — ничего (кнопки не было бы;
/// решают правила). Сессии нет — ничего.
void ensureTempRightAllowsMoney(
  Iterable<String> anyOf, {
  AuthUser? user,
  DateTime? now,
}) {
  final u = user ?? TempRightsGuard.user;
  if (u == null) return;
  String? bestCode;
  DateTime? best;
  for (final c in anyOf) {
    if (holdsPermanently(u, c)) return;
    final t = u.tempUntil[c];
    if (t != null && (best == null || t.isAfter(best))) {
      best = t;
      bestCode = c;
    }
  }
  if (best == null || bestCode == null) return;
  final n = now ?? tempNow();
  if (best.difference(n) <= kTempMoneyStop) {
    throw TempRightEndingSoon(bestCode, best);
  }
}

/// Что может выдать временно автор — коды мастер-списка вне
/// [kTempForbiddenPermissions] (правила `tempOk`: ключи ⊆
/// `knownPermissionCodes()`), а у управляющего ([managerPermanent] не
/// `null`) — только свои ПОСТОЯННЫЕ коды вне `managerForbidden()`
/// (`mgrTempKeysOk`).
List<String> tempGrantableCodes({Set<String>? managerPermanent}) => [
  for (final c in kAssignablePermissions)
    if (!kTempForbiddenPermissions.contains(c) &&
        (managerPermanent == null ||
            (managerPermanent.contains(c) &&
                !kManagerForbiddenPermissions.contains(c))))
      c,
];

/// Карта, которую писать, — ЦЕЛИКОМ (ТЗ 4.6: `update({'temp_until': map})`;
/// путь `temp_until.payments.create` Firestore понял бы как вложенный).
///
/// [current] — карта в профиле, как прочитана в транзакции (значения —
/// Timestamp как есть: неизменённый ключ остаётся тем же значением, иначе
/// правила сочли бы его «изменённым»). [grant] — выдать или продлить
/// (код → срок), [revoke] — снять. Выбрасываются: истёкшие и истекающие в
/// пределах [kTempWriteMargin], коды вне мастер-списка и из
/// [kTempForbiddenPermissions] (правила их не пропустят — снять их может
/// любой, кто пишет ветку).
Map<String, Object> tempMapToWrite({
  required Object? current,
  Map<String, DateTime> grant = const <String, DateTime>{},
  Set<String> revoke = const <String>{},
  required DateTime now,
}) {
  final keepAfter = now.add(kTempWriteMargin);
  final out = <String, Object>{};
  if (current is Map) {
    for (final e in current.entries) {
      final k = e.key;
      if (k is! String || revoke.contains(k) || grant.containsKey(k)) continue;
      if (!kAssignablePermissions.contains(k) ||
          kTempForbiddenPermissions.contains(k)) {
        continue;
      }
      final t = tempValueToDate(e.value);
      if (t == null || !t.isAfter(keepAfter)) continue;
      out[k] = e.value as Object;
    }
  }
  for (final e in grant.entries) {
    out[e.key] = Timestamp.fromDate(e.value);
  }
  return out;
}

/// Почему выдачу [grant] при карте [current] правила не примут — словами;
/// `null` — примут (насколько клиент может знать: «сейчас» сервера он знает
/// с точностью часов).
String? tempGrantProblem({
  required Map<String, DateTime> grant,
  required Map<String, Object> mapAfter,
  required DateTime now,
}) {
  if (mapAfter.length > kTempRightsMax) {
    return 'Временных прав у сотрудника не больше $kTempRightsMax. Снимите '
        'одно из действующих или дождитесь его срока.';
  }
  for (final e in grant.entries) {
    if (kTempForbiddenPermissions.contains(e.key)) {
      return 'Управление персоналом, настройками и клиниками временно не '
          'выдаётся.';
    }
    if (!kAssignablePermissions.contains(e.key)) {
      return 'Неизвестный код права: ${e.key}.';
    }
    if (!e.value.isAfter(now.add(kTempWriteMargin))) {
      return 'Срок должен быть позже, чем через '
          '${kTempWriteMargin.inMinutes} минуты.';
    }
    if (e.value.isAfter(now.add(const Duration(days: kTempRightsDays)))) {
      return 'Срок — не дальше $kTempRightsDays '
          '${tempDaysWord(kTempRightsDays)} от сегодняшнего.';
    }
  }
  return null;
}
