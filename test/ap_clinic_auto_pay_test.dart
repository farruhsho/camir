import 'dart:io';

import 'package:cadmir/app/theme.dart';
import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/clinics/presentation/clinics_screen.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r8_reception_fakes.dart' show FakeAuth, kClinicId, testClinic;

// «Оплата без подтверждений» в «Клиниках» — решение владельца платформы о
// том, открывает ли Регистратура клиники смену кассы сама и показывает ли
// окно «Чек». Пишет только владелец (правила `clinics`: isPlatform();
// экран — только платформенному администратору), со строкой в журнале
// ЭТОЙ клиники; ничего не поменяли — ничего не пишем.

/// Реестр клиник без Firestore: [written] — как поле записано (`null` —
/// поля нет), [sets] — что просили записать.
class FakeClinicsRepo implements ClinicsRepository {
  FakeClinicsRepo({this.written, this.readError});

  bool? written;
  final Object? readError;
  final sets = <(String, bool)>[];

  @override
  Future<bool?> readReceptionAutoPay(String clinicId) async {
    final e = readError;
    if (e != null) throw e;
    return written;
  }

  @override
  Future<bool> setReceptionAutoPay(String clinicId, bool on) async {
    sets.add((clinicId, on));
    // Как настоящий: сравнение по действующему значению (нет поля = выкл).
    if ((written ?? false) == on) return false;
    written = on;
    return true;
  }

  /// С каким названием форма реквизитов просила сохранить клинику.
  final names = <String?>[];

  @override
  Future<void> updateClinic(
    String id, {
    String? name,
    String? type,
    String? address,
    String? phone,
    String? licenseNo,
    String? stampPng,
  }) async => names.add(name);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const kOwner = AuthUser(
  id: 'owner',
  email: 'o@p.kg',
  fullName: 'Владелец',
  isPlatformAdmin: true,
  permissions: <String>['clinics.manage'],
);

const kClinicSuper = AuthUser(
  id: 'super',
  email: 's@c.kg',
  fullName: 'Супер-админ клиники',
  isSuperuser: true,
  permissions: <String>['clinics.manage', 'staff.manage'],
);

void main() {
  group('слова журнала и диалога', () {
    test('журнал: «Оплата без подтверждений «клиника»: стало (было: …)»', () {
      expect(
        receptionAutoPayAuditSummary('Цадмир (основная)', on: true, was: false),
        'Оплата без подтверждений «Цадмир (основная)»: включено (было: '
        'выключено)',
      );
      expect(
        receptionAutoPayAuditSummary('  ', on: false, was: true),
        'Оплата без подтверждений: выключено (было: включено)',
      );
    });

    test('нет поля — «выключено (по умолчанию)», записанное — как есть', () {
      expect(receptionAutoPayLabel(null), 'выключено (по умолчанию)');
      expect(receptionAutoPayLabel(false), 'выключено');
      expect(receptionAutoPayLabel(true), 'включено');
    });
  });

  group('запись в документ клиники (ClinicsRepository)', () {
    final src = File(
      'lib/features/clinics/data/clinics_repository.dart',
    ).readAsStringSync();
    final body = src.substring(
      src.indexOf('Future<bool> setReceptionAutoPay('),
      src.indexOf('Future<CashFlags> readCashFlags('),
    );

    test('ничего не поменяли — не пишем ни документ, ни журнал', () {
      final noop = body.indexOf('if (was == on) return false;');
      expect(noop, greaterThan(0));
      expect(noop, lessThan(body.indexOf('.update(')));
      expect(noop, lessThan(body.indexOf('logAudit(')));
      // «Было» — действующее значение: нет поля = выключено.
      expect(body, contains('current?[kReceptionAutoPayField] == true'));
    });

    test('пишет поле, кто и когда, и строку в журнал ЭТОЙ клиники', () {
      expect(body, contains('kReceptionAutoPayField: on,'));
      expect(body, contains("'updated_by': _auth.currentUser?.uid,"));
      expect(body, contains("'updated_at': FieldValue.serverTimestamp(),"));
      expect(body, contains('receptionAutoPayAuditSummary('));
      expect(body, contains('clinicId: clinicId,'));
      expect(kReceptionAutoPayField, 'reception_auto_pay');
    });

    test('правила: клинику правит только владелец платформы, удалить '
        'нельзя никому', () {
      final rules = File('firestore.rules').readAsStringSync();
      final block = rules.substring(
        rules.indexOf('match /clinics/{id} {'),
        rules.indexOf('// ---- настройки клиники'),
      );
      expect(block, contains('allow update: if isPlatform() && '));
      expect(block, contains('allow create: if isPlatform() && '));
      expect(block, contains('allow delete: if false;'));
    });
  });

  group('диалог «Оплата без подтверждений»', () {
    /// Открывает диалог; ответ диалога — в [results] после закрытия.
    Future<List<bool?>> open(
      WidgetTester tester,
      FakeClinicsRepo repo, {
      Clinic? clinic,
    }) async {
      final results = <bool?>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            clinicsRepositoryProvider.overrideWithValue(repo),
          ],
          child: MaterialApp(
            theme: KozTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    results.add(
                      await showDialog<bool>(
                        context: context,
                        builder: (_) => ReceptionAutoPayDialog(
                          clinic:
                              clinic ??
                              testClinic(
                                receptionPayment: kReceptionPayAtRegistration,
                              ),
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
      await tester.pumpAndSettle();
    }

    testWidgets('нет поля — «выключено (по умолчанию)»; включили — записано '
        '«включено»', (tester) async {
      final repo = FakeClinicsRepo();
      final results = await open(tester, repo);
      expect(find.text(kAutoPayTitle), findsOneWidget);
      expect(find.text('Сейчас: выключено (по умолчанию).'), findsOneWidget);
      // Слова: что делает, с чем работает, что «через кассу» не трогает.
      expect(find.textContaining('окно «Чек» не открывается'), findsOneWidget);
      expect(
        find.textContaining('с остатком последнего пересчёта'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Действует только вместе с «Оплата в '
          'Регистратуре: при регистрации»',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'В режиме «через кассу» настройка ни на что не '
          'влияет',
        ),
        findsOneWidget,
      );
      final sw = tester.widget<SwitchListTile>(
        find.byKey(const Key('auto-pay-switch')),
      );
      expect(sw.value, isFalse);
      await tester.tap(find.byKey(const Key('auto-pay-switch')));
      await tester.pumpAndSettle();
      await save(tester);
      expect(repo.sets, <(String, bool)>[(kClinicId, true)]);
      expect(repo.written, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(results, <bool?>[true]);
    });

    testWidgets('«Сохранить», ничего не меняя, — запись не идёт дальше '
        'репозитория (он отвечает «ничего не записано»)', (tester) async {
      final repo = FakeClinicsRepo(written: true);
      final results = await open(tester, repo);
      expect(find.text('Сейчас: включено.'), findsOneWidget);
      await save(tester);
      expect(repo.sets, <(String, bool)>[(kClinicId, true)]);
      expect(repo.written, isTrue);
      // `false` — экран скажет «Изменений нет — ничего не записано».
      expect(results, <bool?>[false]);
    });

    testWidgets('клиника «через кассу» — сказано, что настройка пока не '
        'действует', (tester) async {
      await open(tester, FakeClinicsRepo(), clinic: testClinic());
      expect(
        find.textContaining(
          'Сейчас у клиники «Оплата в Регистратуре: через '
          'кассу»',
        ),
        findsOneWidget,
      );
    });

    testWidgets('документ не прочитан — не «выключено», а «не показана»; '
        'сохранить нельзя', (tester) async {
      final repo = FakeClinicsRepo(readError: Exception('нет связи'));
      await open(tester, repo);
      expect(
        find.textContaining('это не значит, что она выключена'),
        findsOneWidget,
      );
      final saveBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Сохранить'),
      );
      expect(saveBtn.onPressed, isNull);
    });
  });

  group('экран «Клиники»', () {
    setUp(() => ClinicScope.current = 'owner-clinic');
    tearDown(ClinicScope.clear);

    Widget screen(
      AuthUser user,
      FakeClinicsRepo repo,
      Clinic clinic,
    ) => ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith(() => FakeAuth(user)),
        clinicsProvider.overrideWith((ref) async => <Clinic>[clinic]),
        staffListProvider.overrideWith((ref) async => const <StaffMember>[]),
        clinicsRepositoryProvider.overrideWithValue(repo),
      ],
      child: MaterialApp(theme: KozTheme.light(), home: const ClinicsScreen()),
    );

    Future<void> openMenuItem(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text(kAutoPayTitle));
      await tester.pumpAndSettle();
    }

    testWidgets('реквизиты: нетронутое название не пишется (в базе прежнее, '
        'на экране — исправленное), изменённое — пишется', (tester) async {
      final repo = FakeClinicsRepo();
      final c = Clinic.fromMap(const <String, dynamic>{
        'id': kClinicId,
        'name': 'Ибн Сина',
        'type': 'hepatology',
      });
      await tester.pumpWidget(screen(kOwner, repo, c));
      await tester.pumpAndSettle();
      for (final rename in <String?>[null, 'Новое название']) {
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Переименовать / сменить тип'));
        await tester.pumpAndSettle();
        final name = find.widgetWithText(TextFormField, 'ОсОО «Зеленый Мир»');
        expect(name, findsOneWidget);
        if (rename != null) await tester.enterText(name, rename);
        await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
        await tester.pumpAndSettle();
      }
      expect(repo.names, <String?>[null, 'Новое название']);
    });

    testWidgets('супер-админ клиники (не владелец платформы) — ни раздела, '
        'ни переключателя', (tester) async {
      final repo = FakeClinicsRepo();
      await tester.pumpWidget(
        screen(
          kClinicSuper,
          repo,
          testClinic(receptionPayment: kReceptionPayAtRegistration),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Раздел доступен только платформенному администратору.'),
        findsOneWidget,
      );
      expect(find.text(kAutoPayTitle), findsNothing);
      expect(repo.sets, isEmpty);
    });

    testWidgets('владелец: пункт меню рядом с «Оплатой в Регистратуре», '
        'включение — «сохранено», повтор — «ничего не записано»', (
      tester,
    ) async {
      final repo = FakeClinicsRepo();
      final c = testClinic(receptionPayment: kReceptionPayAtRegistration);
      await tester.pumpWidget(screen(kOwner, repo, c));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      // Рядом: сразу под «Оплатой в Регистратуре».
      final items = tester
          .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
          .map((i) => i.value)
          .toList();
      expect(items.indexOf('auto_pay'), items.indexOf('reception_payment') + 1);
      await tester.tap(find.text(kAutoPayTitle));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('auto-pay-switch')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.sets, <(String, bool)>[(kClinicId, true)]);
      expect(
        find.text('Оплата без подтверждений клиники «Цадмир»: сохранено.'),
        findsOneWidget,
      );
      ScaffoldMessenger.of(
        tester.element(find.byType(ClinicsScreen)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();

      await openMenuItem(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Сохранить'));
      await tester.pumpAndSettle();
      expect(repo.sets, hasLength(2));
      expect(find.text(kAutoPayNothingWritten), findsOneWidget);
    });
  });
}
