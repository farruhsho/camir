import 'package:cadmir/app/router.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/result_status.dart';
import 'package:cadmir/features/auth/data/auth_repository.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// Сухой прогон 5а на четырёх работающих сотрудниках прода (ТЗ 1.6):
/// после перехода на права из профиля НИ ОДНА видимая кнопка не меняется.
///
/// Формы профилей — из маскированного снимка `staff` (05.12.2026 09:22
/// UTC): роль, флаги и сохранённые права, без ФИО, почты и полных uid.
/// «Сегодня» — замороженная копия прежней формулы клиента
/// (`permissionsForRole(role)` + `clinics.manage` владельцу); «после» —
/// настоящий вход `AuthRepository.login`. Сравнивается то, что видит
/// человек: каждое `can()`, каждое явное право, пункты меню и домашний экран
/// при любом наборе модулей.
///
/// Если этот тест краснеет — у кого-то из работающих меняются кнопки, и 5а
/// выкатывать нельзя (раздел 6: «должен ответить 0»).
const Map<String, Map<String, dynamic>> _prodShapes =
    <String, Map<String, dynamic>>{
      '4EjN6S (Цадмир, владелец)': <String, dynamic>{
        'clinic_id': 'default',
        'role': 'Супер-админ',
        'is_superuser': true,
        'is_platform_admin': true,
        'disabled': false,
        'permissions': <String>['clinics.manage'],
      },
      'SQOkmA (Цадмир, владелец)': <String, dynamic>{
        'clinic_id': 'default',
        'role': 'Супер-админ',
        'is_superuser': true,
        'is_platform_admin': true,
        'disabled': false,
        'permissions': <String>['clinics.manage'],
      },
      'Rr71jv (Цадмир, Ресепшен)': <String, dynamic>{
        'clinic_id': 'default',
        'role': 'Ресепшен',
        'is_superuser': false,
        'is_platform_admin': false,
        'disabled': false,
        // Порядок — как в базе (после миграции финансов), не как в роли.
        'permissions': <String>[
          'analyses.read',
          'analyses.write',
          'attachments.read',
          'attachments.write',
          'audit.read',
          'catalog.manage',
          'encounters.read',
          'fibroscan.read',
          'fibroscan.write',
          'followup.view',
          'inventory.manage',
          'inventory.read',
          'inventory.write_off',
          'orders.read',
          'orders.write',
          'patients.create',
          'patients.read',
          'patients.update',
          'payments.create',
          'payments.discount',
          'payments.read',
          'payments.refund',
          'reports.view',
          'services.manage',
          'services.read',
          'visits.create',
          'visits.read',
          'visits.update',
          'kkm.manage',
        ],
      },
      'ofT5Vf (Ибн Сина, супер)': <String, dynamic>{
        'clinic_id': 'ibn-sina',
        'role': 'Супер-админ',
        'is_superuser': true,
        'is_platform_admin': false,
        'disabled': false,
        'permissions': <String>[],
      },
    };

/// Запись анализа без статуса — все записи «Цадмир» и «Ибн Сина» по снимку.
final AnalysisRecord _legacy = AnalysisRecord.fromJson(<String, dynamic>{
  'id': 'a1',
  'full_name': 'Пациент',
  'birth_year': 1970,
  'analysis_type': 'АЛТ',
  'result': '42',
  'date': '2026-12-01',
});

/// Прежняя формула клиента (до 5а), заморожена здесь: с ней сравниваем.
AuthUser _before(String uid, Map<String, dynamic> d) {
  final role = (d['role'] as String?)?.trim() ?? '';
  final platform = d['is_platform_admin'] == true;
  final base = permissionsForRole(role);
  return AuthUser(
    id: uid,
    email: 'x@clinic.kg',
    fullName: '',
    roles: role.isEmpty ? const <String>[] : <String>[role],
    permissions: platform && !base.contains('clinics.manage')
        ? <String>[...base, 'clinics.manage']
        : base,
    isSuperuser: d['is_superuser'] == true,
    isPlatformAdmin: platform,
    clinicId: d['clinic_id'] as String?,
  );
}

/// Всё, что из прав видно на экране.
Map<String, Object?> _visible(AuthUser u) {
  final codes = <String>{
    ...kAssignablePermissions,
    'clinics.manage',
    'staff.manage',
    'settings.manage',
  };
  final moduleSets = <String, Set<String>?>{
    'клиника не загружена': null,
    'все модули': kAllModules.toSet(),
    'без модулей': <String>{},
  };
  return <String, Object?>{
    'superuser': u.isSuperuser,
    'platform': u.isPlatformAdmin,
    'roles': u.roles,
    for (final c in codes) 'can $c': u.can(c),
    for (final c in kExplicitOnlyPermissions)
      'explicit $c': hasExplicitPermission(u, c),
    for (final e in moduleSets.entries) ...<String, Object?>{
      'меню, ${e.key}': [
        for (final d in allowedDestinations(u, e.value)) d.route,
      ],
      'дом, ${e.key}': homeFor(u, e.value),
    },
  };
}

void main() {
  tearDown(ClinicScope.clear);

  for (final e in _prodShapes.entries) {
    test('${e.key}: видимые права после 5а те же, что сегодня', () async {
      final uid = e.key.substring(0, 6);
      final db = FakeStaffDb(<String, Map<String, dynamic>?>{
        'staff/$uid': e.value,
      });
      final auth = FakeFirebaseAuth(uid: uid, email: 'x@clinic.kg');
      final after = await AuthRepository(auth, db).login('x@clinic.kg', 'pw');
      expect(_visible(after), _visible(_before(uid, e.value)));
      // Анализы: до 5а у записи без статуса в клинике без «Лабораторного
      // процесса» (по снимку — обе живые клиники) «Изменить», «Погасить»
      // и «Привязать к карте» видел КАЖДЫЙ (`actionsByRole`). С 5а — по
      // `analyses.write` из профиля; у четырёх работающих они остаются.
      expect(canEdit(_legacy, after, labWorkflow: false), isTrue);
      expect(canVoid(_legacy, after, labWorkflow: false), isTrue);
      expect(canLinkToCard(_legacy, after, labWorkflow: false), isTrue);
      // И вход ничего не записал.
      // Фаза 5в: вход пишет только свой след (login_events и
      // last_login_at своей узкой веткой) — прав не трогает.
      await pumpEventQueue();
      expect(db.writesBesidesLoginTrail, isEmpty);
    });
  }

  test('проверка ловит расхождение: профиль с урезанными правами — другой '
      'набор', () {
    // Сторож, который не может покраснеть, ничего не стережёт: те же
    // функции сравнения на заведомо разных профилях обязаны различаться.
    final rec = _prodShapes['Rr71jv (Цадмир, Ресепшен)']!;
    final cut = AuthUser(
      id: 'Rr71jv',
      email: 'x@clinic.kg',
      fullName: '',
      roles: const <String>['Ресепшен'],
      permissions: const <String>['patients.read'],
    );
    expect(_visible(cut), isNot(_visible(_before('Rr71jv', rec))));
  });
}
