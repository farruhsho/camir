import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Записи клиента в `staff` против правил фазы 5а
/// (docs/ibn_sina/PHASE5_TZ.md 4.1, 4.0 п. 8).
///
/// ЗАЧЕМ. С 5а правила отказывают:
/// * созданию профиля с любым служебным ключом (`createServiceKeysFree`);
/// * записи своего профиля чем-либо, кроме подписи и должности (своя
///   ветка), — ключи прав себе не пишет никто, даже владелец платформы.
///
/// Тесты правил держат это на ФИКСТУРАХ — копиях нынешних `createStaff`,
/// `createClinicAdmin` и `setOwnSignature`. Допиши завтра в заведение
/// сотрудника `'signature_png'` или `'last_login_at'` — тесты правил
/// останутся зелёными (фикстура старая), а живое «Добавить сотрудника»
/// начнёт падать «Недостаточно прав». Этот сторож сверяет сами записи
/// клиента со списками ИЗ firestore.rules.
///
/// И то, что видит человек: у своей плитки меню нет, и карточка говорит
/// почему, — кнопка, которой правила откажут, была бы дефектом.
List<String> _quotedKeys(String s) =>
    RegExp(r"'([a-z_]+)'\s*:").allMatches(s).map((m) => m.group(1)!).toList();

List<String> _quotedList(String s) =>
    RegExp(r"'([a-z_]+)'").allMatches(s).map((m) => m.group(1)!).toList();

/// Тело карты-литерала после [anchor] в [src] — до парной `}`.
String _mapAfter(String src, String anchor) {
  final at = src.indexOf(anchor);
  expect(at, isNot(-1), reason: 'не найдено: $anchor');
  final open = src.indexOf('{', at + anchor.length - 1);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(open + 1, i);
  }
  fail('карта после «$anchor» не закрыта');
}

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

const _owner = AuthUser(
  id: 'owner',
  email: 'owner@clinic.kg',
  fullName: 'Владелец',
  isSuperuser: true,
  isPlatformAdmin: true,
  clinicId: 'c1',
  permissions: <String>['clinics.manage'],
);

void main() {
  final rules = _read(
    Platform.environment['CADMIR_RULES'] ?? 'firestore.rules',
  );

  final serviceKeys = _quotedList(
    RegExp(
          r'function createServiceKeysFree\(d\)\s*\{\s*return !d\.keys\(\)'
          r'\.hasAny\(\[([^\]]*)\]\)',
        ).firstMatch(rules)?.group(1) ??
        '',
  );
  final ownBranchKeys = _quotedList(
    RegExp(
          r'allow update: if request\.auth\.uid == uid\s*&& isActive\(\)\s*'
          r'&& request\.resource\.data\.diff\(resource\.data\)\.affectedKeys\(\)'
          r'\s*\.hasOnly\(\[([^\]]*)\]\)',
        ).firstMatch(rules)?.group(1) ??
        '',
  );

  test('списки разобраны из firestore.rules, а не пусты', () {
    // Пустой разбор сделал бы сверки ниже зелёными, ничего не проверив.
    expect(serviceKeys, containsAll(<String>['signature_png', 'temp_until']));
    expect(serviceKeys.length, greaterThanOrEqualTo(10));
    expect(ownBranchKeys, containsAll(<String>['signature_png', 'position']));
  });

  for (final (path, anchor) in <(String, String)>[
    (
      'lib/features/staff/data/staff_repository.dart',
      // С 5б профиль пишется одним пакетом с журналом (createStaffProfile);
      // его поля — эта карта.
      'final profile = <String, dynamic>{',
    ),
    (
      'lib/features/clinics/data/clinics_repository.dart',
      'final profile = <String, dynamic>{',
    ),
  ]) {
    test('заведение профиля без служебных ключей: $path', () {
      final keys = _quotedKeys(_mapAfter(_read(path), anchor));
      // Разбор нашёл настоящую запись профиля, а не пустоту.
      expect(keys, containsAll(<String>['role', 'permissions', 'clinic_id']));
      expect(
        keys.where(serviceKeys.contains),
        isEmpty,
        reason:
            'правила (createServiceKeysFree) откажут созданию профиля с '
            'этим ключом: «Добавить сотрудника» упадёт «Недостаточно прав»',
      );
    });
  }

  test('своя запись профиля — только ключи своей ветки правил', () {
    final src = _read('lib/features/staff/data/staff_repository.dart');
    final start = src.indexOf('Future<void> setOwnSignature(');
    expect(start, isNot(-1));
    final keys = _quotedKeys(
      _mapAfter(
        src.substring(start),
        '_staff.doc(uid).update(<String, dynamic>{',
      ),
    );
    expect(keys, containsAll(<String>['signature_png', 'position']));
    expect(
      keys.where((k) => !ownBranchKeys.contains(k)),
      isEmpty,
      reason:
          'свой профиль правила пишут только своей веткой; ключ вне неё — '
          'отказ «Моей подписи» (а ключ прав себе не пишет никто)',
    );
  });

  testWidgets('своя плитка: меню нет, карточка говорит, кто меняет права', (
    tester,
  ) async {
    const me = StaffMember(
      uid: 'owner',
      email: 'owner@clinic.kg',
      fullName: 'Владелец',
      role: 'Супер-админ',
      clinicId: 'c1',
      isSuperuser: true,
      isPlatformAdmin: true,
      permissions: <String>['clinics.manage'],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _FakeAuth(_owner)),
          currentClinicProvider.overrideWith(
            (ref) => Stream<Clinic?>.value(
              Clinic(
                id: 'c1',
                name: 'Цадмир',
                type: 'hepatology',
                subtitle: 'Гепатология',
                modules: kAllModules.toSet(),
              ),
            ),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StaffTile(staff: me, isSelf: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Владелец платформы смотрит САМ НА СЕБЯ: меню нет и у него — правила
    // откажут ему в своих ключах прав так же, как суперу клиники.
    expect(find.byIcon(Icons.more_vert), findsNothing);
    await tester.tap(find.text('Владелец'));
    await tester.pumpAndSettle();
    expect(find.text(kOwnProfileRightsNote), findsOneWidget);
    expect(kOwnProfileRightsNote, contains('другой супер-админ'));
    expect(kOwnProfileRightsNote, contains('владелец платформы'));
  });
}
