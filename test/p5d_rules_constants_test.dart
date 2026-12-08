import 'dart:io';

import 'package:cadmir/core/auth/session_clock.dart'
    show kSessionMaxHoursMax, kSessionMaxHoursMin;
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
/// `kTempRightsMax` (5) и `kTempRightsDays` (31) — подэтап 5е: в клиенте и
/// правилах их ещё нет; проверка добавится вместе с ними.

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
];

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
      ],
      <int>[3, 500, 150000, 5, 8, 72],
    );
  });

  test('поломка: другое число в правилах — красный', () {
    final spoiled = <String, String>{
      'd.blocked_reason.size() <= 500': 'd.blocked_reason.size() <= 400',
      'd.photo_png.size() <= 150000': 'd.photo_png.size() <= 100000',
      'l is list && l.size() <= 5': 'l is list && l.size() <= 6',
      'd.permissions.size() <= 45': 'd.permissions.size() <= 40',
      'session_max_hours <= 72': 'session_max_hours <= 48',
    };
    for (final e in spoiled.entries) {
      final broken = rules.replaceFirst(e.key, e.value);
      expect(broken, isNot(rules), reason: 'не найдено: ${e.key}');
      final bad = _checks(broken).where((c) => c.$2 != c.$3).toList();
      expect(bad, isNotEmpty, reason: '${e.key} испорчено, а сторож молчит');
    }
  });
}
