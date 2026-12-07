/// Профиль сотрудника `staff/{uid}` → права и сессия клиента. Чистые
/// функции: ни Firebase, ни `ClinicScope` (docs/ibn_sina/PHASE5_TZ.md, 5.1,
/// 5.2).
///
/// ЗАЧЕМ ОТДЕЛЬНО. До фазы 5а единственным сборщиком `AuthUser` был
/// `AuthRepository._userFromUid`: он читал профиль, по пути ставил
/// `ClinicScope.current` в ДОМАШНЮЮ клинику и раскрывал права из РОЛИ.
/// Первое делало его непригодным для подписки на свой профиль (каждое
/// событие возвращало бы владельца, переключённого в «Ибн Сина», в
/// «Цадмир» — новые записи получили бы чужой `clinic_id`), второе — разводило
/// кнопки с правилами. Здесь сборка из снимка, которая ни того, ни другого
/// не делает; сессию ставит только вход и восстановление.
library;

import 'dart:async';

import '../../../core/auth/session_verdict.dart';
import 'auth_user.dart';

/// Код, который клиент выводит из флага владельца платформы, а не из списка.
///
/// Правила открывают реестр клиник по `is_platform_admin`, а не по коду в
/// `permissions` (ТЗ 4.0, п. 1): иначе правка прав владельца другим
/// владельцем отнимала бы у него «Клиники».
const String kClinicsManagePermission = 'clinics.manage';

/// Права клиента по профилю — ТА ЖЕ формула, что у правил
/// (`permAs`: `s.get('permissions', [])`), плюс `clinics.manage` по флагу.
///
/// * Поля нет или оно не список — пустой список. Запасного пути «права по
///   роли» нет: он снова развёл бы кнопки и правила. Раньше клиент брал
///   `permissionsForRole(role)`, и сотрудник видел кнопки роли, которых в
///   базе у него нет («Недостаточно прав»), и не видел выданных галочкой.
/// * Элементы — только строки: правила сравнивают код как строку, число в
///   списке права не даёт и на экране не должно.
/// * `clinics.manage` из списка у НЕ владельца не берётся: правила дают
///   реестр клиник только по флагу, и кнопка по такому коду вела бы к
///   отказу.
/// * Временные права (`temp_until`) добавятся в 5е; до того карта не
///   читается, даже если её кто-то записал в обход.
///
/// Ту же формулу (и [signInRefusal]) считает сухой прогон перед выкаткой —
/// `tool/staff_rights_dry_run.js`, `clientAfter5a`. Совпадение держит общая
/// таблица `test/p5a_rights_formula_cases.json` (Dart-сторона —
/// `test/p5a_rights_formula_parity_test.dart`): поменял формулу здесь —
/// поменяй и там, иначе прогон ответит владельцу «кнопки не меняются» по
/// старой формуле.
List<String> profilePermissions(Map<String, dynamic> data) {
  final raw = data['permissions'];
  final platform = data['is_platform_admin'] == true;
  final out = <String>[];
  if (raw is List) {
    for (final e in raw) {
      if (e is! String || out.contains(e)) continue;
      if (e == kClinicsManagePermission && !platform) continue;
      out.add(e);
    }
  }
  if (platform && !out.contains(kClinicsManagePermission)) {
    out.add(kClinicsManagePermission);
  }
  return out;
}

/// Есть ли у профиля поле `permissions` списком. Профиль без поля на
/// плитке — «права не записаны — назначьте роль» (ТЗ 3.6): пустой список
/// и отсутствие поля для правил одинаковы, а для администратора нет —
/// второе значит, что права никто не назначал.
bool profileHasPermissionsField(Map<String, dynamic> data) =>
    data['permissions'] is List;

/// Отказ во входе по профилю словами или `null` — пускать.
///
/// [data] `null` — документа профиля нет. Порядок: профиль, отключение
/// (текст вердикта — [sessionEndText]), клиника, роль-или-права.
String? signInRefusal(Map<String, dynamic>? data) {
  if (data == null) {
    return 'Профиль сотрудника не найден. Обратитесь к администратору для '
        'создания учётной записи и назначения роли.';
  }
  final verdict = sessionVerdict(data);
  if (verdict is SessionDisabled) return sessionEndText(verdict);
  final isSuper = data['is_superuser'] == true;
  final isPlatform = data['is_platform_admin'] == true;
  // Мульти-клиничность: без назначенной клиники нет доступа к данным.
  // Супер и владелец платформы входят и без клиники (первый администратор,
  // реестр клиник); их запросы всё равно ограничены ClinicScope.
  if (_trimmed(data['clinic_id']).isEmpty && !isSuper && !isPlatform) {
    return 'Сотруднику не назначена клиника. Обратитесь к администратору.';
  }
  // Роль ИЛИ непустой список прав (ТЗ 5.1). Раньше без роли не пускали
  // вовсе, хотя права сотрудника — список в профиле, а роль — только его
  // подпись: сотрудник с правами, выданными галочками, войти не мог.
  if (_trimmed(data['role']).isEmpty &&
      profilePermissions(data).isEmpty &&
      !isSuper &&
      !isPlatform) {
    return 'Сотруднику не назначены ни роль, ни права. Обратитесь к '
        'администратору.';
  }
  return null;
}

/// Снимок профиля → [AuthUser]. Ничего не читает и НЕ трогает
/// `ClinicScope` (`current`, `homeClinic`, `isPlatformAdmin`): клинику
/// сессии меняют только вход, восстановление и переключение клиники.
///
/// [fallbackEmail] — адрес из учётной записи входа, если в профиле его нет.
///
/// Супер-флаг — только из поля `is_superuser`, не из имени роли: иначе
/// самостоятельно записанная роль «Супер-админ» подняла бы клиентскую сессию
/// до супера. Владелец платформы — только по явному флагу
/// `is_platform_admin`: супер-админ клиники-арендатора владельцем не
/// становится (раньше «|| isSuper» снимал изоляцию чтения между клиниками).
AuthUser authUserFromProfile(
  String uid,
  Map<String, dynamic> data, {
  String? fallbackEmail,
}) {
  final role = _trimmed(data['role']);
  final clinicId = _trimmed(data['clinic_id']);
  return AuthUser(
    id: uid,
    email: (data['email'] as String?) ?? fallbackEmail ?? '',
    fullName: (data['full_name'] as String?) ?? '',
    roles: role.isEmpty ? const <String>[] : <String>[role],
    permissions: profilePermissions(data),
    isSuperuser: data['is_superuser'] == true,
    clinicId: clinicId.isEmpty ? null : clinicId,
    isPlatformAdmin: data['is_platform_admin'] == true,
    position: _trimmedOrNull(data['position']),
    signaturePng: _trimmedOrNull(data['signature_png']),
  );
}

/// Изменились ли ПРАВА одного и того же сотрудника между двумя состояниями
/// сессии — для полосы «Ваши права изменены администратором».
///
/// Только права: должность, ФИО и факсимиле меняют профиль, но не то, что
/// человеку открыто. Порядок кодов не важен.
bool rightsChangedBetween(AuthUser? before, AuthUser? after) {
  if (before == null || after == null || before.id != after.id) return false;
  if (before.isSuperuser != after.isSuperuser) return true;
  if (before.isPlatformAdmin != after.isPlatformAdmin) return true;
  final a = before.permissions.toSet();
  final b = after.permissions.toSet();
  return a.length != b.length || !a.containsAll(b);
}

/// Время текущего входа из клеймов токена (`auth_time`, целые секунды Unix)
/// или `null`, если клейма нет или он не число.
///
/// `(… as num).toInt()`: на web клейм может прийти дробным `num` (ТЗ 5.2,
/// в браузере не проверено), а строка — запасной путь на случай, если
/// платформа отдаст клеймы текстом.
int? authTimeSecFromClaims(Map<String, dynamic>? claims) {
  final v = claims?['auth_time'];
  if (v is num) return v.toInt();
  if (v is String) return num.tryParse(v)?.toInt();
  return null;
}

/// «ДД.ММ.ГГГГ ЧЧ:ММ» по местному времени для целых секунд Unix.
String formatAuthTime(int sec) {
  final d = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year} '
      '${two(d.hour)}:${two(d.minute)}';
}

String _trimmed(dynamic v) => v is String ? v.trim() : '';

String? _trimmedOrNull(dynamic v) {
  final s = v?.toString().trim();
  return (s == null || s.isEmpty) ? null : s;
}

/// Событие подписки на свой профиль (`ownStaffProvider`).
sealed class OwnProfileEvent {
  const OwnProfileEvent();
}

/// Вход Firebase в этом браузере закончился: выход в другой вкладке или
/// вход больше не действует (`authStateChanges` прислал `null`).
final class OwnProfileSignedOut extends OwnProfileEvent {
  const OwnProfileSignedOut();
}

/// Снимок `staff/{uid}`. [data] `null` — документа нет; [fromCache] —
/// снимок из локального кэша, сервер его ещё не подтвердил.
final class OwnProfileSnapshot extends OwnProfileEvent {
  const OwnProfileSnapshot({
    required this.uid,
    required this.data,
    required this.fromCache,
    this.authEmail,
  });

  final String uid;
  final Map<String, dynamic>? data;
  final bool fromCache;

  /// Адрес из учётной записи входа (если в профиле его нет).
  final String? authEmail;
}

/// Поток событий своего профиля: вход Firebase ([users]) переключает
/// подписку на `staff/{uid}` ([profileOf]); «никто не вошёл» —
/// [OwnProfileSignedOut].
///
/// Переключение, а не `asyncExpand`: подписка на профиль не кончается
/// никогда, и `asyncExpand` ждал бы её конца, прежде чем заметить выход в
/// другой вкладке, — то есть не заметил бы его вовсе. Прежняя подписка
/// на профиль отменяется при каждом новом событии входа.
Stream<OwnProfileEvent> ownProfileEvents(
  Stream<({String uid, String? email})?> users,
  Stream<OwnProfileSnapshot> Function(String uid, String? email) profileOf,
) {
  late final StreamController<OwnProfileEvent> out;
  StreamSubscription<({String uid, String? email})?>? outer;
  StreamSubscription<OwnProfileSnapshot>? inner;
  out = StreamController<OwnProfileEvent>(
    onListen: () {
      outer = users.listen((u) {
        final previous = inner;
        inner = null;
        unawaited(previous?.cancel());
        if (u == null) {
          out.add(const OwnProfileSignedOut());
          return;
        }
        inner = profileOf(
          u.uid,
          u.email,
        ).listen(out.add, onError: out.addError);
      }, onError: out.addError);
    },
    // Сначала внешний поток — синхронно, до первого ожидания: после
    // `cancel()` подписка событий больше не получает. Раньше здесь сначала
    // ждали отмену подписки на профиль (у Firestore она асинхронная), а
    // поток входа был ещё подписан: событие входа в это окно (вход, выход,
    // смена клиники — ровно когда провайдер пересоздаётся) открывало
    // подписку на staff/{uid}, которую не отменял уже никто (ревью 5а).
    onCancel: () async {
      final o = outer;
      final i = inner;
      outer = null;
      inner = null;
      await Future.wait<void>([?o?.cancel(), ?i?.cancel()]);
    },
  );
  return out.stream;
}
