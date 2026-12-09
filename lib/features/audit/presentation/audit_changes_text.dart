import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/auth/clinic_types.dart' show kModuleLabels;
import '../../clinic_settings/domain/clinic_settings.dart'
    show kClinicSettingsLabels;
import '../../staff/presentation/staff_tile.dart' show kPermissionLabels;

/// Как экран журнала показывает «Изменения» записи (фаза 5б, ТЗ 5.10).
///
/// До 5б блок выводил сырые ключи (`permissions`, `salary_percent`) и
/// принимал ЛЮБОЙ список из двух элементов за переход «a → b»: права
/// «касса, возврат» читались как «касса сменилась на возврат». Теперь:
/// * русские названия полей;
/// * права — «добавлены: …; сняты: …», модули — «включены: …; выключены: …»;
/// * пара — только карта `{from, to}` (с 5б) или `{было, стало}` (анализы
///   до 5б); список — всегда перечисление.

/// Русские названия полей записей журнала. Нет в словаре — ключ как есть
/// (код хотя бы поддаётся расследованию).
const Map<String, String> kAuditFieldLabels = <String, String>{
  // Настройки клиники, фаза 5ж: разрешение владельцу платформы на медданные
  // (было/стало — срок строкой «ДД.ММ.ГГГГ ЧЧ:ММ», null — закрыто).
  'platform_medical_read_until': 'Доступ владельца платформы к медданным до',
  // Сотрудники.
  'permissions': 'Права',
  'role': 'Роль',
  'role_ids': 'Роли',
  'is_superuser': 'Супер-админ',
  'is_platform_admin': 'Владелец платформы',
  'disabled': 'Доступ отключён',
  'disabled_kind': 'Вид отключения',
  'blocked_reason': 'Причина отключения',
  'blocked_by': 'Кто отключил (uid)',
  'blocked_by_name': 'Кто отключил',
  'blocked_by_super': 'Отключил супер-админ',
  'salary_percent': 'Ставка процента',
  'sessions_valid_after': 'Сеансы до',
  'sessions_valid_after_by': 'Кто завершил сеансы (uid)',
  'temp_until': 'Временные права',
  'full_name': 'ФИО',
  'email': 'Email',
  'position': 'Должность',
  'clinic_id': 'Клиника',
  // Клиника.
  'name': 'Название',
  'type': 'Профиль клиники',
  'modules': 'Модули',
  'active': 'Клиника работает',
  'paid_until': 'Оплачено по',
  'address': 'Адрес',
  'phone': 'Телефон',
  'license_no': 'Лицензия',
  'stamp_png': 'Штамп',
  'reception_payment': 'Оплата в Регистратуре',
  'reception_auto_pay': 'Оплата без подтверждений',
  'cash_override_allowed': 'Деньги без открытой смены',
  'register_priced_when_cash_closed': 'Платная запись при закрытой кассе',
  'session_max_hours': 'Срок сеанса, ч',
  // Карта пациента.
  'last_name': 'Фамилия',
  'first_name': 'Имя',
  'middle_name': 'Отчество',
  'sex': 'Пол',
  'pin': 'ПИН',
  'blood_group': 'Группа крови',
  'rh_factor': 'Резус-фактор',
  'allergies': 'Аллергии',
  'icd_code': 'Код МКБ',
  'birth_year': 'Год рождения',
  'birth_date': 'Дата рождения',
  'messaging_consent': 'Согласие на сообщения',
  'disease': 'Заболевание',
  'referral': 'Направление',
  'consultation': 'Консультация',
  'duplicate_note': 'Похожие карты',
  // Анализы.
  'status': 'Статус',
  'result': 'Результат',
  'result_value': 'Результат',
  'analysis_type': 'Вид анализа',
  'patient_id': 'Карта пациента',
  'date': 'Дата',
  'superseded_by_id': 'Заменён редакцией',
  'supersedes_id': 'Заменяет запись',
  'revision': 'Редакция',
  'correction_reason': 'Причина исправления',
  'void_reason': 'Причина аннулирования',
  'void_kind': 'Вид аннулирования',
};

/// Русское название поля [key].
String auditFieldLabel(String key) =>
    kAuditFieldLabels[key] ?? kClinicSettingsLabels[key] ?? key;

/// Пара «было/стало» из значения изменения или `null`, если это не пара.
///
/// Пара — только карта: `{from, to}` (с 5б, [auditDiff]) или `{было, стало}`
/// (записи анализов до 5б). Список из двух элементов — НЕ пара: это два
/// значения (права «касса, возврат»), а не переход.
({Object? from, Object? to})? auditPairOf(Object? value) {
  if (value is! Map) return null;
  if (value.containsKey('from') || value.containsKey('to')) {
    if (value.keys.any((k) => k != 'from' && k != 'to')) return null;
    return (from: value['from'], to: value['to']);
  }
  if (value.containsKey('было') || value.containsKey('стало')) {
    return (from: value['было'], to: value['стало']);
  }
  return null;
}

/// Текст одного изменения для блока «Изменения».
String auditChangeText(String key, Object? value) {
  final pair = auditPairOf(value);
  if (pair != null) {
    if (key == 'permissions' || key == 'role_ids') {
      return _setDiff(pair.from, pair.to, _permLabel, 'добавлены', 'сняты');
    }
    // Временные права (5е): карта код → срок. «выданы: Касса: приём
    // оплаты до 12.12 18:00; продлены: …; сняты: …» — а не сырые карты.
    if (key == 'temp_until') return tempUntilDiffText(pair.from, pair.to);
    if (key == 'modules') {
      return _setDiff(
        pair.from,
        pair.to,
        _moduleLabel,
        'включены',
        'выключены',
      );
    }
    return '${_scalar(key, pair.from)} → ${_scalar(key, pair.to)}';
  }
  if (value is List) {
    if (value.isEmpty) return 'пусто';
    final label = key == 'permissions'
        ? _permLabel
        : (key == 'modules' ? _moduleLabel : (Object? v) => _scalar(key, v));
    return value.map(label).join(', ');
  }
  if (value is Map) {
    return value.entries
        .map(
          (e) =>
              '${auditFieldLabel('${e.key}')}: ${_scalar('${e.key}', e.value)}',
        )
        .join(', ');
  }
  return _scalar(key, value);
}

String _permLabel(Object? c) => kPermissionLabels['$c'] ?? '$c';

/// «Было/стало» временных прав (5е) словами: выданы, продлены (другой
/// срок), сняты. Истёкший код, выброшенный при записи, — тоже «сняты»: в
/// базе его больше нет.
String tempUntilDiffText(Object? from, Object? to) {
  Map<String, Object?> asMap(Object? v) =>
      v is Map ? {for (final e in v.entries) '${e.key}': e.value} : {};
  final before = asMap(from);
  final after = asMap(to);
  String item(String code, Object? until) =>
      '${_permLabel(code)} до ${_scalar('temp_until', until)}';
  final granted = [
    for (final e in after.entries)
      if (!before.containsKey(e.key)) item(e.key, e.value),
  ];
  final extended = [
    for (final e in after.entries)
      if (before.containsKey(e.key) && !_sameInstant(before[e.key], e.value))
        item(e.key, e.value),
  ];
  final removed = [
    for (final k in before.keys)
      if (!after.containsKey(k)) _permLabel(k),
  ];
  if (granted.isEmpty && extended.isEmpty && removed.isEmpty) {
    return 'без изменений';
  }
  return <String>[
    if (granted.isNotEmpty) 'выданы: ${granted.join(', ')}',
    if (extended.isNotEmpty) 'срок изменён: ${extended.join(', ')}',
    if (removed.isNotEmpty) 'сняты: ${removed.join(', ')}',
  ].join('; ');
}

bool _sameInstant(Object? a, Object? b) {
  DateTime? d(Object? v) =>
      v is Timestamp ? v.toDate() : (v is DateTime ? v : null);
  final x = d(a);
  final y = d(b);
  return x != null && y != null ? x.isAtSameMomentAs(y) : a == b;
}

String _moduleLabel(Object? c) => kModuleLabels['$c'] ?? '$c';

/// «добавлены: А, Б; сняты: В» по спискам до и после.
String _setDiff(
  Object? from,
  Object? to,
  String Function(Object?) label,
  String addedWord,
  String removedWord,
) {
  Set<String> asSet(Object? v) =>
      v is List ? v.map((e) => '$e').toSet() : <String>{};
  final before = asSet(from);
  final after = asSet(to);
  final added = [
    for (final c in after)
      if (!before.contains(c)) c,
  ];
  final removed = [
    for (final c in before)
      if (!after.contains(c)) c,
  ];
  if (added.isEmpty && removed.isEmpty) return 'без изменений';
  return <String>[
    if (added.isNotEmpty) '$addedWord: ${added.map(label).join(', ')}',
    if (removed.isNotEmpty) '$removedWord: ${removed.map(label).join(', ')}',
  ].join('; ');
}

String _two(int v) => v.toString().padLeft(2, '0');

String _scalar(String key, Object? v) {
  if (v == null) return '—';
  if (v is bool) return v ? 'да' : 'нет';
  if (v is Timestamp) v = v.toDate();
  if (v is DateTime) {
    final d = v.toLocal();
    return '${_two(d.day)}.${_two(d.month)}.${d.year} '
        '${_two(d.hour)}:${_two(d.minute)}';
  }
  if (key == 'disabled_kind') {
    return switch (v) {
      'blocked' => 'заблокирован',
      'deactivated' => 'деактивирован',
      _ => '$v',
    };
  }
  if (key == 'salary_percent' && v is num) return '$v%';
  // Метка сеансов (5г) — целые секунды Unix: на экране — дата и время.
  if (key == 'sessions_valid_after' && v is num) {
    final d = DateTime.fromMillisecondsSinceEpoch(v.toInt() * 1000);
    return '${_two(d.day)}.${_two(d.month)}.${d.year} '
        '${_two(d.hour)}:${_two(d.minute)}';
  }
  if (v is List) return v.isEmpty ? 'пусто' : v.map((e) => '$e').join(', ');
  if (v is Map) {
    return v.entries.map((e) => '${e.key}: ${e.value}').join(', ');
  }
  return '$v';
}
