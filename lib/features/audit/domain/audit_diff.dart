import 'package:cloud_firestore/cloud_firestore.dart';

/// «Было/стало» для журнала — ОДНА форма на все модули (фаза 5б, ТЗ 3.3,
/// 5.10): `{поле: {'from': прежнее, 'to': новое}}`.
///
/// ЗАЧЕМ ОДИН ПОМОЩНИК. До 5б каждый модуль писал изменения по-своему:
/// сотрудники — только новое значение (`{'permissions': [...]}`), анализы —
/// парой `{'было', 'стало'}`, клиника — новым значением или словом
/// «обновлён». По такой записи нельзя было ответить, ЧТО стояло до правки, а
/// экран журнала выдавал список прав из двух кодов за переход «a → b». С 5б
/// правила сверяют пары ключей прав профиля с самим профилем (`pairOk`,
/// ТЗ 4.2): `from` — то, что лежало в документе ДО записи, `to` — после.
///
/// Правила:
/// * в разницу попадают только ключи, значение которых действительно
///   изменилось (сравнение глубокое: списки — по порядку, карты — по
///   ключам), — как `diff().affectedKeys()` в правилах;
/// * нет ключа и `null` — одно и то же («не задано»): `from`/`to` тогда
///   `null`, и пара всё равно пишется ОБОИМИ ключами — правило сравнивает
///   карту целиком (`{'from': o.get(k, null), 'to': d.get(k, null)}`);
/// * значения-заглушки Firestore (`FieldValue.serverTimestamp()` и т. п.) в
///   разницу не идут: их значение знает только сервер;
/// * [only] — рассматривать только эти ключи (`null` — все ключи [next]);
///   [skip] — никогда не рассматривать (служебные метки).
Map<String, Map<String, Object?>> auditDiff(
  Map<String, Object?>? prev,
  Map<String, Object?> next, {
  Iterable<String>? only,
  Set<String> skip = kAuditDiffServiceKeys,
}) {
  final before = prev ?? const <String, Object?>{};
  final keys = only ?? next.keys;
  final out = <String, Map<String, Object?>>{};
  for (final k in keys) {
    if (skip.contains(k)) continue;
    final was = before[k];
    final now = next[k];
    if (was is FieldValue || now is FieldValue) continue;
    if (auditValuesEqual(was, now)) continue;
    out[k] = <String, Object?>{'from': was, 'to': now};
  }
  return out;
}

/// Служебные ключи, которые в «было/стало» не пишутся: кто и когда правил —
/// и так в самой записи журнала, а ссылка на запись журнала — это она сама.
const Set<String> kAuditDiffServiceKeys = <String>{
  'updated_at',
  'updated_by',
  'created_at',
  'created_by',
  'change_id',
};

/// Глубокое сравнение значений документа: списки — поэлементно по порядку,
/// карты — по ключам, остальное — `==` (у чисел `10 == 10.0`).
bool auditValuesEqual(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!auditValuesEqual(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !auditValuesEqual(a[k], b[k])) return false;
    }
    return true;
  }
  return a == b;
}
