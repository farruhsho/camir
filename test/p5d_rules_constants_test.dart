import 'dart:io';

import 'package:cadmir/core/auth/session_clock.dart'
    show kSessionMaxHoursMax, kSessionMaxHoursMin;
import 'package:cadmir/core/auth/temp_rights.dart'
    show kTempForbiddenPermissions, kTempRightsDays, kTempRightsMax;
import 'package:cadmir/features/staff/data/staff_change.dart'
    show kBlockReasonMax, kBlockReasonMin;
import 'package:cadmir/features/staff/data/staff_media_repository.dart'
    show kStaffPhotoMax;
import 'package:cadmir/features/staff/domain/clinic_roles.dart'
    show kClinicRoleNameMax, kClinicRolePermissionsMax, kRoleIdsMax;
import 'package:flutter_test/flutter_test.dart';

/// Фаза 5д (PHASE5_TZ 7, «5д — готово, когда»): константы клиента = числа
/// в firestore.rules (идиома `kServiceAnalysisTypesMax`). Расхождение дало
/// бы «Недостаточно прав» при сохранении формы, которую клиент пропустил.
///
/// С 5е — и `kTempRightsMax` (5), `kTempRightsDays` (31) и список кодов,
/// которые временными не бывают (`tempForbidden()`).

/// Число из правил: первая группа [pattern] внутри функции/фрагмента,
/// который начинается с [anchor].
int? _ruleNumber(String rules, String anchor, String pattern) {
  final at = rules.indexOf(anchor);
  if (at < 0) return null;
  final m = RegExp(pattern).firstMatch(rules.substring(at));
  return m == null ? null : int.parse(m.group(1)!);
}

/// Все проверки: (что, число в правилах, константа клиента).
List<(String, int?, int)> _checks(String rules) => <(String, int?, int)>[
  (
    'причина блокировки: минимум',
    _ruleNumber(
      rules,
      'd.blocked_reason is string',
      r'd\.blocked_reason\.size\(\) >= (\d+)',
    ),
    kBlockReasonMin,
  ),
  (
    'причина блокировки: максимум',
    _ruleNumber(
      rules,
      'd.blocked_reason is string',
      r'd\.blocked_reason\.size\(\) <= (\d+)',
    ),
    kBlockReasonMax,
  ),
  (
    'фото сотрудника',
    _ruleNumber(rules, 'photo_png', r'd\.photo_png\.size\(\) <= (\d+)'),
    kStaffPhotoMax,
  ),
  (
    'ролей у сотрудника (role_ids)',
    _ruleNumber(rules, 'function roleIdsOk', r'l\.size\(\) <= (\d+)'),
    kRoleIdsMax,
  ),
  (
    'прав в роли клиники',
    _ruleNumber(
      rules,
      'function roleDocOk',
      r'd\.permissions\.size\(\) <= (\d+)',
    ),
    kClinicRolePermissionsMax,
  ),
  (
    'имя роли клиники',
    _ruleNumber(rules, 'function roleDocOk', r'd\.name\.size\(\) <= (\d+)'),
    kClinicRoleNameMax,
  ),
  (
    'срок сеанса: минимум',
    _ruleNumber(
      rules,
      'request.resource.data.session_max_hours is int',
      r'session_max_hours >= (\d+)',
    ),
    kSessionMaxHoursMin,
  ),
  (
    'срок сеанса: максимум',
    _ruleNumber(
      rules,
      'request.resource.data.session_max_hours is int',
      r'session_max_hours <= (\d+)',
    ),
    kSessionMaxHoursMax,
  ),
  (
    'временных прав сразу (tempOk)',
    _ruleNumber(rules, 'function tempOk', r't\.size\(\) <= (\d+)'),
    kTempRightsMax,
  ),
  (
    'срок временного права, дней (tempValOk)',
    _ruleNumber(rules, 'function tempValOk', r"duration\.value\((\d+), 'd'\)"),
    kTempRightsDays,
  ),
];

/// Коды из `function tempForbidden()` правил.
Set<String>? _tempForbidden(String rules) {
  final m = RegExp(
    r'function tempForbidden\(\)\s*\{\s*return\s*\[([^\]]*)\]',
  ).firstMatch(rules);
  if (m == null) return null;
  return RegExp(
    r"'([^']+)'",
  ).allMatches(m.group(1)!).map((x) => x.group(1)!).toSet();
}

void main() {
  final rules = File('firestore.rules').readAsStringSync();

  test('константы клиента = числа в правилах', () {
    for (final (what, inRules, client) in _checks(rules)) {
      expect(inRules, isNotNull, reason: '$what: в правилах не найдено');
      expect(
        inRules,
        client,
        reason: '$what: правила $inRules, клиент $client',
      );
    }
    // Числа из ТЗ — чтобы «сошлось» не значило «оба поменяли по ошибке».
    expect(
      <int>[
        kBlockReasonMin,
        kBlockReasonMax,
        kStaffPhotoMax,
        kRoleIdsMax,
        kSessionMaxHoursMin,
        kSessionMaxHoursMax,
        kTempRightsMax,
        kTempRightsDays,
      ],
      <int>[3, 500, 150000, 5, 8, 72, 5, 31],
    );
  });

  test('коды, которые временными не бывают: клиент = правила (5е)', () {
    expect(_tempForbidden(rules), kTempForbiddenPermissions);
    // Поломка: код убран из правил — красный.
    final broken = rules.replaceFirst(
      "return ['staff.manage', 'settings.manage', 'clinics.manage'];",
      "return ['staff.manage', 'clinics.manage'];",
    );
    expect(broken, isNot(rules), reason: 'список tempForbidden не найден');
    expect(_tempForbidden(broken), isNot(kTempForbiddenPermissions));
  });

  test('поломка: другое число в правилах — красный', () {
    final spoiled = <String, String>{
      'd.blocked_reason.size() <= 500': 'd.blocked_reason.size() <= 400',
      'd.photo_png.size() <= 150000': 'd.photo_png.size() <= 100000',
      'l is list && l.size() <= 5': 'l is list && l.size() <= 6',
      'd.permissions.size() <= 45': 'd.permissions.size() <= 40',
      'session_max_hours <= 72': 'session_max_hours <= 48',
      't is map && t.size() <= 5': 't is map && t.size() <= 6',
      "duration.value(31, 'd')": "duration.value(30, 'd')",
    };
    for (final e in spoiled.entries) {
      final broken = rules.replaceFirst(e.key, e.value);
      expect(broken, isNot(rules), reason: 'не найдено: ${e.key}');
      final bad = _checks(broken).where((c) => c.$2 != c.$3).toList();
      expect(bad, isNotEmpty, reason: '${e.key} испорчено, а сторож молчит');
    }
  });
}
