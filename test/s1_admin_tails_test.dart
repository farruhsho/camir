import 'dart:io';

import 'package:cadmir/features/auth/domain/password_reset.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/payments/data/services_repository.dart';
import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_password_reset.dart';
import 'package:flutter_test/flutter_test.dart';

/// Хвосты администрирования фазы 1 «Ибн Сина»: флаги кассы владельца
/// платформы (C6), зеркало первого администратора клиники, сброс пароля
/// сотрудника и вид услуги (C4).

void main() {
  final rules = File('firestore.rules').readAsStringSync();

  group('флаги кассы (C6)', () {
    test('нет поля — умолчание, и оно названо словами', () {
      final none = CashFlags.fromMap(const <String, dynamic>{});
      expect(none.overrideAllowed, isNull);
      expect(none.registerPriced, isNull);
      expect(none.effectiveOverride, isTrue);
      expect(none.effectiveRegisterPriced, isFalse);
      expect(none.overrideLabel, startsWith('не задано — разрешено'));
      expect(none.registerPricedLabel, startsWith('не задано — запрещено'));
      expect(CashFlags.fromMap(null).effectiveOverride, isTrue);
    });

    test('записанное — как записано', () {
      final f = CashFlags.fromMap(const <String, dynamic>{
        kCashOverrideAllowedField: false,
        kRegisterPricedField: true,
      });
      expect(f.overrideLabel, 'запрещено');
      expect(f.registerPricedLabel, 'разрешено');
      expect(f.effectiveOverride, isFalse);
      expect(f.effectiveRegisterPriced, isTrue);
    });

    test('диалог и модель клиники читают документ одинаково — как правила '
        '(`!= false` и `== true`)', () {
      for (final raw in <Map<String, dynamic>>[
        const <String, dynamic>{},
        const <String, dynamic>{
          kCashOverrideAllowedField: false,
          kRegisterPricedField: true,
        },
        const <String, dynamic>{
          kCashOverrideAllowedField: true,
          kRegisterPricedField: false,
        },
        // Мусор из консоли: исключение разрешено, запись запрещена.
        const <String, dynamic>{
          kCashOverrideAllowedField: 'нет',
          kRegisterPricedField: 'да',
        },
      ]) {
        final c = Clinic.fromMap(<String, dynamic>{...raw, 'id': 'c1'});
        final f = CashFlags.fromMap(raw);
        expect(c.cashOverrideAllowed, f.effectiveOverride, reason: '$raw');
        expect(
          c.registerPricedWhenCashClosed,
          f.effectiveRegisterPriced,
          reason: '$raw',
        );
      }
    });

    test('имена полей — те, что принимают и проверяют правила', () {
      final fields = rules.substring(
        rules.indexOf('function clinicFieldsOk()'),
        rules.indexOf('match /clinics/{id}'),
      );
      expect(fields, contains("'$kCashOverrideAllowedField'"));
      expect(fields, contains("'$kRegisterPricedField'"));
    });

    test('экран «Клиники»: оба переключателя с нужными словами', () {
      final src = File(
        'lib/features/clinics/presentation/clinics_screen.dart',
      ).readAsStringSync();
      expect(
        src,
        contains('Разрешить проводить деньги без открытой смены (с причиной)'),
      );
      expect(
        src,
        contains('Разрешить записывать платный визит при закрытой кассе'),
      );
      expect(src, contains('.setCashFlags('));
    });
  });

  group('первый администратор клиники в зеркале specialists', () {
    final src = File(
      'lib/features/clinics/data/clinics_repository.dart',
    ).readAsStringSync();
    final body = src.substring(
      src.indexOf('Future<void> createClinicAdmin('),
      src.indexOf('Future<FirebaseApp> _secondaryApp()'),
    );

    test('зеркало пишется — и ПОСЛЕ профиля staff (иначе правила '
        'mirrorOfMyStaff откажут)', () {
      // С 5б профиль и журнал — одним пакетом (createStaffProfile).
      final staff = body.indexOf('createStaffProfile(');
      final mirror = body.indexOf('writeSpecialistMirror(');
      expect(staff, greaterThan(0));
      expect(mirror, greaterThan(staff));
    });

    test('та же реализация, что у «Сотрудников», без лишних полей', () {
      final staffSrc = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      expect(staffSrc, contains('writeSpecialistMirror('));
      final data = specialistMirrorData(
        fullName: 'Иванов',
        role: 'Супер-админ',
        clinicId: 'ibs',
        disabled: false,
      );
      expect(data.keys.toSet(), <String>{
        'clinic_id',
        'full_name',
        'role',
        'disabled',
        'updated_at',
      });
    });
  });

  group('сброс пароля сотрудника', () {
    const s = StaffMember(
      uid: 'u1',
      email: 'kassir@ibnsina.kg',
      fullName: 'Кассир Айгуль',
      role: 'Кассир',
    );

    test('предлагается работающему сотруднику с e-mail', () {
      expect(staffPasswordResetOffered(s), isTrue);
      expect(
        staffPasswordResetOffered(
          const StaffMember(
            uid: 'u2',
            email: ' ',
            fullName: 'Без почты',
            role: '',
          ),
        ),
        isFalse,
      );
      expect(
        staffPasswordResetOffered(
          const StaffMember(
            uid: 'u3',
            email: 'a@b.kg',
            fullName: 'Уволен',
            role: '',
            disabled: true,
          ),
        ),
        isFalse,
      );
    });

    test('слова: куда уйдёт письмо — и то же предупреждение о ящике, что '
        'на входе', () {
      final p = staffPasswordResetPrompt(s);
      expect(p, contains('kassir@ibnsina.kg'));
      expect(p, contains('Кассир Айгуль'));
      expect(p, contains(kPasswordResetMailboxNote));
    });

    test(
      'ответ не говорит больше экрана входа: «нет такого» = «отправлено»',
      () {
        // Отправка — тот же AuthRepository.requestPasswordReset; его исход для
        // несуществующего адреса — текст успеха.
        expect(
          passwordResetResultForCode('user-not-found').message,
          kPasswordResetSentMessage,
        );
        final src = File(
          'lib/features/staff/presentation/staff_password_reset.dart',
        ).readAsStringSync();
        expect(src, contains('.requestPasswordReset('));
        expect(src, contains('result.message'));
        expect(src.contains('sendPasswordResetEmail'), isFalse);
      },
    );
  });

  group('вид услуги (C4)', () {
    test('чтение: вид, виды анализов; мусор отброшен, нет — пусто', () {
      final s = ServiceItem.fromMap(<String, dynamic>{
        'id': 's1',
        'name': 'ОАК',
        'price': 300,
        'kind': 'analysis',
        'analysis_type_ids': <Object?>['cbc', '', 5, ' at2 '],
      });
      expect(s.kind, kServiceKindAnalysis);
      expect(s.isAnalysis, isTrue);
      expect(s.analysisTypeIds, <String>['cbc', 'at2']);
      final old = ServiceItem.fromMap(const <String, dynamic>{
        'id': 's2',
        'name': 'Консультация',
        'price': 800,
      });
      expect(old.kind, isNull);
      expect(old.analysisTypeIds, isEmpty);
      expect(serviceKindLabel(null), kServiceKindUnsetLabel);
      expect(serviceKindLabel('imaging'), contains('неизвестен'));
    });

    test('проверка: только четыре вида, не больше 20 видов анализов', () {
      for (final k in kServiceKinds.keys) {
        expect(validateServiceKind(k), isNull);
      }
      expect(validateServiceKind(null), isNull);
      expect(validateServiceKind('surgery'), isNotNull);
      expect(
        validateServiceAnalysisTypeIds(
          List<String>.filled(kServiceAnalysisTypesMax, 'x'),
        ),
        isNull,
      );
      expect(
        validateServiceAnalysisTypeIds(
          List<String>.filled(kServiceAnalysisTypesMax + 1, 'x'),
        ),
        isNotNull,
      );
    });

    test('виды — ровно те, что принимают правила `services`', () {
      expect(kServiceKinds.keys.toList(), <String>[
        'analysis',
        'consultation',
        'procedure',
        'other',
      ]);
      final services = rules.substring(
        rules.indexOf('function serviceFieldsOk('),
        rules.indexOf('match /services/{id}'),
      );
      // Правила появились в той же фазе (группа правил): если вид в них
      // проверяется, список обязан совпасть.
      final m = RegExp(r"kind in \[([^\]]*)\]").firstMatch(services);
      if (m != null) {
        final inRules = RegExp(
          r"'([a-z]+)'",
        ).allMatches(m.group(1)!).map((x) => x.group(1)!).toSet();
        expect(inRules, kServiceKinds.keys.toSet());
      }
    });

    test('документ новой услуги: вид пишется только заданный — прежняя '
        'услуга без вида выглядит как раньше', () {
      final old = newServiceData(
        clinicId: 'c1',
        uid: 'u1',
        name: ' ОАК ',
        price: 300,
      );
      expect(old.keys.toSet(), <String>{
        'clinic_id',
        'name',
        'price',
        'active',
        'created_by',
        'created_at',
      });
      expect(old['name'], 'ОАК');
      final lab = newServiceData(
        clinicId: 'c1',
        uid: 'u1',
        name: 'ОАК',
        price: 300,
        category: 'Гематология',
        referral: 'klab',
        kind: kServiceKindAnalysis,
      );
      expect(lab['kind'], 'analysis');
      expect(lab['category'], 'Гематология');
      expect(lab['referral'], 'klab');
    });
  });
}
