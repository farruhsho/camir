import 'dart:convert';
import 'dart:io';

import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/auth/domain/staff_profile.dart';
import 'package:flutter_test/flutter_test.dart';

/// Формула прав клиента после 5а = формула сухого прогона.
///
/// ЗАЧЕМ. `tool/staff_rights_dry_run.js` перед выкаткой отвечает владельцу
/// «у работающих кнопки не меняются» (ТЗ 3.6, раздел 6) — и считает
/// «после 5а» своей копией формулы клиента на JavaScript. До этого теста
/// копию держал только комментарий «зеркало staff_profile.dart»: поправь
/// `profilePermissions` или `signInRefusal` здесь — прогон продолжал бы
/// отвечать по старой формуле, то есть «0» там, где кнопки на деле
/// пропадут. Теперь обе стороны сверяются с ОДНОЙ таблицей
/// `test/p5a_rights_formula_cases.json`: эта — клиент, вторая —
/// `node tool/staff_rights_dry_run_test.js` («общая таблица формулы»).
/// Разошлась любая сторона — краснеет её тест.
void main() {
  final table =
      jsonDecode(File('test/p5a_rights_formula_cases.json').readAsStringSync())
          as Map<String, dynamic>;
  final universe = (table['universe'] as List).cast<String>();
  final cases = (table['cases'] as List).cast<Map<String, dynamic>>();

  test('таблица задевает каждую ветку формулы, а не одну', () {
    // Без явного кода, clinics.manage и обычного кода в universe сверка
    // видимости проходила бы, не проверив hasExplicitPermission и особый
    // случай clinics.manage.
    expect(universe.where(kExplicitOnlyPermissions.contains), isNotEmpty);
    expect(universe, contains('clinics.manage'));
    expect(universe.where(kAssignablePermissions.contains), isNotEmpty);
    expect(cases.where((c) => c['login'] == true), isNotEmpty);
    expect(cases.where((c) => c['login'] == false), isNotEmpty);
  });

  for (final c in cases) {
    test('клиент: ${c['name']}', () {
      final profile = c['profile'] as Map<String, dynamic>;
      final refusal = signInRefusal(profile);
      expect(
        refusal == null,
        c['login'],
        reason: 'вход: ${refusal ?? 'пускает'}',
      );
      if (refusal != null) return;
      final user = authUserFromProfile('u1', profile);
      expect(user.isSuperuser, c['isSuper'], reason: 'супер-флаг');
      expect(
        [...user.permissions]..sort(),
        (c['permissions'] as List).cast<String>(),
        reason: 'AuthUser.permissions',
      );
      // Видимость — так, как решают экраны: явные коды утверждения —
      // hasExplicitPermission (только список), остальное — AuthUser.can.
      final visible = <String>[
        for (final code in universe)
          if (kExplicitOnlyPermissions.contains(code)
              ? hasExplicitPermission(user, code)
              : user.can(code))
            code,
      ]..sort();
      expect(visible, (c['visible'] as List).cast<String>(), reason: 'кнопки');
    });
  }
}
