import 'dart:io';

import 'package:cadmir/core/auth/clinic_scope.dart';
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/platform_med_access.dart';
import 'package:cadmir/core/utils/error_messages.dart';
import 'package:cadmir/core/widgets/app_shell.dart';
import 'package:cadmir/core/widgets/koz_widgets.dart' show BadgeKind;
import 'package:cadmir/features/referrals/presentation/directions_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

/// Владелец платформы в ЧУЖОЙ клинике (docs/ibn_sina/PLAN.md §2.2, п. 3).
///
/// Правила дают ему читать любую клинику, а писать пациентов, приёмы, деньги
/// и справочники — только в домашней (`createSameClinic()`). Раньше в чужой
/// клинике он видел все кнопки записи и получал «Недостаточно прав».
/// Здесь: признак «чужая клиника», полоса «только просмотр», текст отказа и
/// то, что прячут экраны группы — сверено с правилами: что владелец МОЖЕТ
/// писать в чужой клинике, не прячется.

FirebaseException _denied() => FirebaseException(
  plugin: 'cloud_firestore',
  code: 'permission-denied',
  message: 'Missing or insufficient permissions.',
);

void main() {
  tearDown(ClinicScope.clear);

  group('ClinicScope.isForeign', () {
    test('владелец в домашней клинике — своя', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'default';
      expect(ClinicScope.isForeign, isFalse);
    });

    test('владелец переключился в другую — чужая', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibs';
      expect(ClinicScope.isForeign, isTrue);
    });

    test('владелец без домашней клиники — любая чужая', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = null;
      ClinicScope.current = 'ibs';
      expect(ClinicScope.isForeign, isTrue);
    });

    test('сотрудник клиники — никогда не «чужая» (переключаться он не '
        'может)', () {
      ClinicScope.isPlatformAdmin = false;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibs';
      expect(ClinicScope.isForeign, isFalse);
    });

    test('выход сбрасывает домашнюю клинику', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibs';
      ClinicScope.clear();
      expect(ClinicScope.homeClinic, isNull);
      expect(ClinicScope.isForeign, isFalse);
    });

    test('вход ставит домашнюю клинику там же, где клинику сессии', () {
      // Сторож источника: AuthRepository выставляет current и homeClinic
      // одним местом — иначе после входа isForeign считал бы по прошлой
      // сессии.
      //
      // С фазы 5а сессию ставит `_startSession` (вход и восстановление),
      // обе клиники — из одного `user.clinicId`. Пересборка профиля из
      // подписки (`staff_profile.dart`) и контроллер клинику сессии не
      // трогают вовсе: иначе владелец, переключённый в другую клинику,
      // возвращался бы в домашнюю на каждом событии своего профиля.
      final src = File(
        'lib/features/auth/data/auth_repository.dart',
      ).readAsStringSync();
      final at = src.indexOf('ClinicScope.current = user.clinicId');
      expect(at, greaterThan(0));
      final home = src.indexOf('ClinicScope.homeClinic = user.clinicId');
      expect(home, greaterThan(at));
      for (final f in [
        'lib/features/auth/domain/staff_profile.dart',
        'lib/features/auth/application/auth_controller.dart',
      ]) {
        expect(
          RegExp(
            r'ClinicScope\.(current|homeClinic|isPlatformAdmin)\s*=[^=]',
          ).hasMatch(File(f).readAsStringSync()),
          isFalse,
          reason: f,
        );
      }
      // Переключение клиники домашнюю не трогает.
      final session = File(
        'lib/core/auth/clinic_session.dart',
      ).readAsStringSync();
      expect(session.contains('homeClinic ='), isFalse);
    });
  });

  group('friendlyError в чужой клинике', () {
    test('отказ правил назван своей причиной, а не «нет прав»', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibs';
      // Клиника открыла владельцу медданные (5ж) — причина только «чужая
      // клиника».
      ClinicScope.medGrantClinic = 'ibs';
      ClinicScope.medGrantUntil = DateTime.now().add(const Duration(hours: 1));
      expect(friendlyError(_denied()), kForeignClinicDeniedMessage);
      // Нетипизированная ошибка веба — тот же текст.
      expect(
        friendlyError(Exception('[cloud_firestore/permission-denied] x')),
        kForeignClinicDeniedMessage,
      );
    });

    test('медданные клиники закрыты (5ж) — сказано и это', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'ibs';
      expect(
        friendlyError(_denied()),
        '$kForeignClinicDeniedMessage $kPlatformMedClosedText',
      );
    });

    test('в домашней клинике — прежний текст', () {
      ClinicScope.isPlatformAdmin = true;
      ClinicScope.homeClinic = 'default';
      ClinicScope.current = 'default';
      expect(friendlyError(_denied()), 'Недостаточно прав для этого действия.');
    });

    test('сотруднику с истёкшей оплатой — по-прежнему про оплату', () {
      ClinicScope.isPlatformAdmin = false;
      ClinicScope.homeClinic = 'ibs';
      ClinicScope.current = 'ibs';
      ClinicScope.accessLevel = ClinicAccessLevel.readOnly;
      expect(friendlyError(_denied()), contains('Оплата платформы истекла'));
    });
  });

  group('полоса «только просмотр»', () {
    test('нет чужой клиники — полоса о доступе как была', () {
      const access = ClinicAccessNotice('Оплата истекла', BadgeKind.info);
      expect(withForeignClinicNotice(access, foreign: false), same(access));
      expect(withForeignClinicNotice(null, foreign: false), isNull);
    });

    test('чужая клиника — «только просмотр» с названием, и полоса об оплате '
        'не пропадает', () {
      final n = withForeignClinicNotice(
        const ClinicAccessNotice(
          'Оплата этой клиники истекла.',
          BadgeKind.info,
        ),
        foreign: true,
        clinicName: 'Ибн Сина',
      )!;
      expect(
        n.text,
        startsWith('Только просмотр: вы смотрите клинику «Ибн Сина»'),
      );
      expect(n.text, endsWith('Оплата этой клиники истекла.'));
      expect(n.kind, BadgeKind.warning);
      expect(
        withForeignClinicNotice(null, foreign: true)!.text,
        contains('эту клинику'),
      );
    });
  });

  group('что прячется — сверено с правилами', () {
    final rules = File('firestore.rules').readAsStringSync();

    String block(String match) {
      final at = rules.indexOf('match /$match/');
      expect(at, greaterThan(0), reason: match);
      final end = rules.indexOf('\n    match /', at + 1);
      return rules.substring(at, end < 0 ? rules.length : end);
    }

    test('направления и прайс владельцу в чужой клинике закрыты — кнопки '
        'скрыты', () {
      for (final c in <String>['services', 'referral_kinds']) {
        final b = block(c);
        final writes = RegExp(
          r'allow (create|update)[^;]*;',
        ).allMatches(b).map((m) => m.group(0)!).toList();
        expect(writes, isNotEmpty, reason: c);
        for (final w in writes) {
          expect(w.contains('isPlatform()'), isFalse, reason: '$c: $w');
          expect(w.contains('createSameClinic()'), isTrue, reason: '$c: $w');
        }
      }
      expect(
        labPriceSeedAllowed(isSuperuser: true, paymentsOn: true, foreign: true),
        isFalse,
      );
      expect(
        labPriceSeedAllowed(
          isSuperuser: true,
          paymentsOn: true,
          foreign: false,
        ),
        isTrue,
      );
    });

    test('сотрудники, зеркало и настройки клиники владельцу открыты — их не '
        'прячем', () {
      for (final c in <String>['staff', 'specialists']) {
        final b = block(c);
        expect(
          RegExp(r'allow (create|update)[^;]*isPlatform\(\)').hasMatch(b),
          isTrue,
          reason: '$c: запись владельцу разрешена правилами',
        );
      }
      // Настройки: запись — через clinicSettingsWriter, а он пускает
      // владельца платформы.
      final settings = block('clinic_settings');
      expect(settings.contains('clinicSettingsWriter(cid)'), isTrue);
      final writer = rules.substring(
        rules.indexOf('function clinicSettingsWriter('),
        rules.indexOf('match /clinic_settings/'),
      );
      expect(writer.contains('isPlatform()'), isTrue);
      // Экраны этих разделов на isForeign не смотрят вовсе.
      for (final f in <String>[
        'lib/features/staff/presentation/staff_tile.dart',
        'lib/features/staff/presentation/staff_screen.dart',
        'lib/features/clinic_settings/presentation/clinic_settings_screen.dart',
        'lib/features/clinics/presentation/clinics_screen.dart',
      ]) {
        expect(
          File(f).readAsStringSync().contains('isForeign'),
          isFalse,
          reason: f,
        );
      }
    });
  });
}
