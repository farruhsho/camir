import 'dart:io';
import 'dart:math';

import 'package:cadmir/core/pdf/pdf_signature.dart' show kFacsimileMaxBase64;
import 'package:cadmir/features/access_log/data/access_log_repository.dart';
import 'package:cadmir/features/access_log/domain/access_log_entry.dart';
import 'package:cadmir/features/audit/domain/audit_entry.dart';
import 'package:cadmir/features/auth/domain/password_reset.dart';
import 'package:cadmir/features/staff/data/staff_invite.dart';
import 'package:cadmir/features/staff/data/staff_media_repository.dart';
import 'package:cadmir/features/staff/data/staff_repository.dart'
    show kStaffPhoneMax, normalizeStaffPhone;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p5a_auth_fakes.dart';

/// Фаза 5в: приглашение письмом (ТЗ 5.5), фото и факсимиле в `staff_media`
/// (ТЗ 3.2, 4.3), `session_id` в журнале доступа.
const PasswordResetResult _sent = PasswordResetResult(
  PasswordResetOutcome.sent,
  kPasswordResetSentMessage,
);
const PasswordResetResult _notSent = PasswordResetResult(
  PasswordResetOutcome.network,
  kPasswordResetNetworkMessage,
);

void main() {
  group('приглашение письмом', () {
    test('случайный пароль — 32 знака, каждый раз другой', () {
      final a = randomInvitePassword();
      final b = randomInvitePassword();
      expect(a, hasLength(kInvitePasswordLength));
      expect(kInvitePasswordLength, 32);
      expect(a, isNot(b));
      expect(randomInvitePassword(random: Random(1)), hasLength(32));
    });

    test('пароль уходит только в заведение учётной записи; письмо ушло — '
        'отметка invite_sent_at', () async {
      final steps = <String>[];
      String? seen;
      final r = await runInvite(
        password: () => 'SECRET-PASSWORD',
        createAccount: (p) async {
          seen = p;
          steps.add('account');
          return 'u9';
        },
        writeProfile: (uid) async => steps.add('profile $uid'),
        rollbackAccount: () async => steps.add('rollback'),
        sendMail: () async {
          steps.add('mail');
          return _sent;
        },
        markSent: (uid) async => steps.add('mark $uid'),
      );
      expect(seen, 'SECRET-PASSWORD');
      expect(steps, ['account', 'profile u9', 'mail', 'mark u9']);
      expect(r.mailSent, isTrue);
      expect(r.sentMarkFailed, isFalse);
      // В итоге пароля нет ни в каком виде.
      expect('${r.uid} ${r.mail.message}', isNot(contains('SECRET')));
    });

    test(
      'письмо не ушло — отметки нет (статус «письмо не отправлено»)',
      () async {
        final steps = <String>[];
        final r = await runInvite(
          createAccount: (_) async => 'u9',
          writeProfile: (_) async {},
          rollbackAccount: () async => steps.add('rollback'),
          sendMail: () async => _notSent,
          markSent: (_) async => steps.add('mark'),
        );
        expect(r.mailSent, isFalse);
        expect(steps, isEmpty);
      },
    );

    test(
      'отметка не записалась — итог это говорит, приглашение не падает',
      () async {
        final r = await runInvite(
          createAccount: (_) async => 'u9',
          writeProfile: (_) async {},
          rollbackAccount: () async {},
          sendMail: () async => _sent,
          markSent: (_) async => throw StateError('нет связи'),
        );
        expect(r.mailSent, isTrue);
        expect(r.sentMarkFailed, isTrue);
      },
    );

    test(
      'профиль не записался — учётная запись отменена, письма нет',
      () async {
        final steps = <String>[];
        await expectLater(
          runInvite(
            createAccount: (_) async => 'u9',
            writeProfile: (_) async => throw StateError('permission-denied'),
            rollbackAccount: () async => steps.add('rollback'),
            sendMail: () async {
              steps.add('mail');
              return _sent;
            },
            markSent: (_) async => steps.add('mark'),
          ),
          throwsA(isA<InviteProfileFailed>()),
        );
        expect(steps, ['rollback']);
      },
    );

    test('исходник: invited_at — время сервера при создании, отметка — '
        'писателем с журналом, пароль не в журнале', () {
      final src = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      expect(src, contains("'invited_at': FieldValue.serverTimestamp()"));
      expect(src, contains("'invite_sent_at': FieldValue.serverTimestamp()"));
      expect(src, contains("action: 'invite_sent'"));
      expect(auditActionLabel('invite_sent'), 'Отправлено приглашение');
    });

    test('телефон: до 40 знаков, как в правиле; пусто — null', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('d.phone.size() <= $kStaffPhoneMax'));
      expect(normalizeStaffPhone('  '), isNull);
      expect(normalizeStaffPhone(' +996 555 '), '+996 555');
    });
  });

  group('staff_media', () {
    final rules = File('firestore.rules').readAsStringSync();

    test('ключи — ровно hasOnly правила mediaOk; пределы — как в правиле', () {
      final m = RegExp(
        r'function mediaOk\(p\) \{[^}]*?d\.keys\(\)\.hasOnly\(\[([^\]]*)\]',
      ).firstMatch(rules);
      expect(m, isNotNull);
      final keys = RegExp(
        r"'([a-z_]+)'",
      ).allMatches(m!.group(1)!).map((x) => x.group(1)).toSet();
      expect(keys, kStaffMediaKeys.toSet());
      expect(rules, contains('d.photo_png.size() <= $kStaffPhotoMax'));
      expect(
        rules,
        contains('d.signature_png.size() < ${kStaffMediaSignatureMax + 1}'),
      );
      // Подпись, принятая профилем, пройдёт и в staff_media (двойная запись).
      expect(kFacsimileMaxBase64, lessThanOrEqualTo(kStaffMediaSignatureMax));
      final full = staffMediaData(
        clinicId: 'c',
        updatedBy: 'u',
        setPhoto: true,
        photoPng: 'p',
        setSignature: true,
        signaturePng: 's',
        serverTime: 0,
      );
      expect(kStaffMediaKeys.toSet().containsAll(full.keys), isTrue);
      // Фото без подписи — подпись не трогается.
      expect(
        staffMediaData(
          clinicId: 'c',
          updatedBy: 'u',
          setPhoto: true,
          serverTime: 0,
        ).containsKey('signature_png'),
        isFalse,
      );
    });

    test('своё факсимиле пишется в staff_media (merge, без фото)', () async {
      final db = FakeStaffDb();
      await StaffMediaRepository(
        () => db,
        uid: () => 'u1',
      ).setOwnSignature(clinicId: 'ibn-sina', signaturePng: ' AAA ');
      expect(db.writes, ['set staff_media/u1']);
      final d = db.writeData.single;
      expect(d['signature_png'], 'AAA');
      expect(d['clinic_id'], 'ibn-sina');
      expect(d['updated_by'], 'u1');
      expect(d.containsKey('photo_png'), isFalse);
    });

    test('исходник: «Моя подпись» пишет в ОБА места (до приёмки 5в)', () {
      final src = File(
        'lib/features/staff/data/staff_repository.dart',
      ).readAsStringSync();
      final i = src.indexOf('Future<void> setOwnSignature(');
      final body = src.substring(i, src.indexOf('Future<void> block(', i));
      expect(body, contains("'signature_png':"));
      expect(body, contains('_media.setOwnSignature('));
    });

    test('печать: staff_media, иначе профиль, иначе линия от руки', () async {
      Future<String?> none() async => null;
      final a = await lookupFacsimile(
        media: () async =>
            const StaffMediaRead(StaffMediaOutcome.found, signaturePng: 'M'),
        profile: () async => 'P',
      );
      expect((a.png, a.source), ('M', FacsimileSource.media));

      final b = await lookupFacsimile(
        media: () async => const StaffMediaRead(StaffMediaOutcome.absent),
        profile: () async => 'P',
      );
      expect((b.png, b.source, b.note), ('P', FacsimileSource.profile, null));

      final c = await lookupFacsimile(
        media: () async => const StaffMediaRead(StaffMediaOutcome.denied),
        profile: () async => throw StateError('permission-denied'),
      );
      expect(c.png, isNull);
      expect(c.note, kFacsimileNotMovedNote);

      final d = await lookupFacsimile(
        media: () async => const StaffMediaRead(StaffMediaOutcome.absent),
        profile: none,
      );
      expect((d.source, d.note), (FacsimileSource.none, null));
    });
  });

  group('журнал доступа: session_id', () {
    AccessLogRepository repo(
      List<Map<String, dynamic>> written,
      List<String> errors, {
      bool denyWithSid = false,
    }) => AccessLogRepository(
      () => throw StateError('база в тесте не нужна'),
      clinicId: () => 'default',
      uid: () => 'u1',
      sessionId: () async => 'u1__42',
      add: (e) async {
        if (denyWithSid && e.containsKey('session_id')) {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          );
        }
        written.add(e);
      },
      addAll: (es) async => written.addAll(es),
      report: (e, {required module, required operation, stack}) async =>
          errors.add('$module/$operation'),
    );

    test('запись несёт session_id текущего входа', () async {
      final w = <Map<String, dynamic>>[];
      await repo(w, []).log(patientId: 'p1', action: kAccessView);
      await pumpEventQueue();
      expect(w.single['session_id'], 'u1__42');
      expect(kAccessLogKeys, contains('session_id'));
    });

    test('отказ правил с session_id — повтор без него и строка в журнал '
        'ошибок', () async {
      final w = <Map<String, dynamic>>[];
      final errors = <String>[];
      await repo(w, errors, denyWithSid: true).log(
        patientId: 'p1',
        action: kAccessPrint,
        objectId: '${kAccessObjAttachment}a1',
      );
      await pumpEventQueue();
      expect(w.single.containsKey('session_id'), isFalse);
      expect(errors, contains('audit/session_retry'));
    });

    test('вложение и карта гасятся раздельно', () async {
      final w = <Map<String, dynamic>>[];
      final r = repo(w, []);
      await r.log(patientId: 'p1', action: kAccessView);
      await r.log(
        patientId: 'p1',
        action: kAccessView,
        objectId: '${kAccessObjAttachment}a1',
      );
      await r.log(
        patientId: 'p1',
        action: kAccessView,
        objectId: '${kAccessObjAttachment}a1',
      );
      await pumpEventQueue();
      expect(w, hasLength(2));
    });
  });
}
