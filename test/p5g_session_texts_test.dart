import 'package:cadmir/core/auth/session_checks.dart';
import 'package:cadmir/core/auth/session_clock.dart';
import 'package:cadmir/core/widgets/session_expiry_bar.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/presentation/staff_password_reset.dart';
import 'package:cadmir/features/staff/presentation/staff_sessions.dart';
import 'package:flutter_test/flutter_test.dart';

/// Тексты 5г при каждом исходе проверок V1 и V2 (docs/ibn_sina/PHASE5_TZ.md:
/// раздел 6, раздел 9 вопрос 4 — вариант (а), раздел 10 п. 11). Пока
/// проверки не сделаны, экран не обещает того, что держится только при
/// одном исходе, и говорит «на нашем проекте не проверено».
void main() {
  test('сейчас: V1 и V2 не сделаны — вариант (а)', () {
    expect(kAuthTimeCheckV1, AuthTimeCheck.notDone);
    expect(kPasswordChangeEndsSessionsCheckedV2, isFalse);
    expect(sessionsHeldByRules, isFalse);
  });

  group('V2 — смена пароля', () {
    test('не проверено — «по документации, на нашем проекте не проверено»', () {
      final t = passwordChangeEndsSessionsText(checkedV2: false);
      expect(t, contains('по документации'));
      expect(t, contains('на нашем проекте не проверено'));
    });

    test('проверено — без оговорки', () {
      final t = passwordChangeEndsSessionsText(checkedV2: true);
      expect(t, isNot(contains('не проверено')));
      expect(t, contains('в течение часа'));
    });

    test('окно смены пароля говорит про открытые сеансы', () {
      final t = passwordResetOpenSessionsNote();
      expect(t, contains('могут продолжать работать'));
      expect(t, contains('не проверено'));
      expect(t, contains('Завершить все сеансы'));
    });
  });

  group('V1 — время входа при входе на другом компьютере', () {
    test('оговорка времени входа', () {
      expect(authTimeCaveat(v1: AuthTimeCheck.keeps), isNull);
      expect(
        authTimeCaveat(v1: AuthTimeCheck.moves),
        contains('другом компьютере'),
      );
      expect(
        authTimeCaveat(v1: AuthTimeCheck.notDone),
        contains('ещё не проверено'),
      );
    });

    test('«Завершить все сеансы»: «держит» — без «Важно»', () {
      for (final self in [true, false]) {
        final t = endSessionsEffectText(self: self, v1: AuthTimeCheck.keeps);
        expect(t, isNot(contains('Важно')));
        expect(t, contains('перестанут работать'));
      }
    });

    test('«Завершить все сеансы»: не проверено — честно про оживление', () {
      final t = endSessionsEffectText(self: false, v1: AuthTimeCheck.notDone);
      expect(t, contains('может снова заработать'));
      expect(t, contains('ещё не проверено'));
      expect(t, contains('смените'));
      expect(t, contains('отключить учётную запись'));
      expect(t, contains('на нашем проекте не проверено'));
      final self = endSessionsEffectText(self: true, v1: AuthTimeCheck.notDone);
      expect(self, contains('включая этот'));
      expect(self, contains('вы (или тот, кто знает ваш пароль)'));
    });

    test('«Завершить все сеансы»: «переносится» — так ведёт себя проект', () {
      final t = endSessionsEffectText(
        self: false,
        v1: AuthTimeCheck.moves,
        checkedV2: true,
      );
      expect(t, contains('так ведёт себя наш проект'));
      expect(t, isNot(contains('не проверено')));
    });

    test('срок сеанса: подпись «соблюдает приложение», кроме «держит»', () {
      expect(sessionLimitHeldByAppNote(v1: AuthTimeCheck.keeps), isNull);
      expect(
        sessionLimitHeldByAppNote(v1: AuthTimeCheck.moves),
        startsWith('Срок сеанса соблюдает приложение'),
      );
      expect(
        sessionLimitHeldByAppNote(v1: AuthTimeCheck.notDone),
        contains('ещё не проверено'),
      );
    });

    // Окно разблокировки и сообщение после «Завершить все сеансы» — тоже
    // из session_checks.dart: при «не проверено» и «переносится» они не
    // обещают, что старые входы не оживут (раздел 2 п. 12; раздел 9,
    // вопрос 4, обещание 3), и советуют сменить пароль письмом.
    test('окно разблокировки: оговорка и совет — при каждом исходе V1', () {
      final keeps = unblockEffectText(v1: AuthTimeCheck.keeps);
      expect(keeps, contains('база будет отказывать'));
      expect(keeps, isNot(contains('Важно')));
      expect(keeps, isNot(contains('не оживут')));

      final notDone = unblockEffectText(v1: AuthTimeCheck.notDone);
      expect(notDone, contains('база будет отказывать'));
      expect(notDone, contains('может снова заработать'));
      expect(notDone, contains('ещё не проверено (проверка V1)'));
      expect(notDone, contains('смените его письмом'));
      expect(notDone, contains(passwordChangeEndsSessionsText()));
      expect(notDone, contains('на нашем проекте не проверено'));
      expect(notDone, contains('отключить учётную запись'));
      expect(notDone, isNot(contains('не оживут')));

      final moves = unblockEffectText(v1: AuthTimeCheck.moves, checkedV2: true);
      expect(moves, contains('может снова заработать'));
      expect(moves, contains('так ведёт себя наш проект'));
      expect(moves, contains('смените его письмом'));
      expect(moves, isNot(contains('не проверено')));

      // По умолчанию — текущий итог V1 (сейчас «не проверено»).
      expect(unblockEffectText(), notDone);
    });

    test('журнал разблокировки — нейтрально, без обещания на будущее', () {
      expect(
        kUnblockAuditTail,
        'поставлена отметка: входы до этого момента завершены',
      );
      expect(kUnblockAuditTail, isNot(contains('недействительны')));
    });

    test('после «Завершить все сеансы»: оговорка, кроме «держит»', () {
      final keeps = endSessionsDoneText('Иванова', v1: AuthTimeCheck.keeps);
      expect(keeps, startsWith('Сеансы «Иванова» завершены'));
      expect(keeps, isNot(contains('оживить')));
      for (final v1 in [AuthTimeCheck.notDone, AuthTimeCheck.moves]) {
        final t = endSessionsDoneText('Иванова', v1: v1);
        expect(t, contains('может оживить старый'));
        expect(t, contains('смените его письмом'));
      }
      expect(endSessionsDoneText('Иванова'),
          endSessionsDoneText('Иванова', v1: AuthTimeCheck.notDone));
    });

    test('письмо смены пароля предлагается, пока V1 не «держит»', () {
      final s = StaffMember.fromMap(const <String, dynamic>{
        'uid': 'k1',
        'email': 'k@clinic.kg',
      });
      expect(endSessionsResetOffered(s, v1: AuthTimeCheck.notDone), isTrue);
      expect(endSessionsResetOffered(s, v1: AuthTimeCheck.moves), isTrue);
      expect(endSessionsResetOffered(s, v1: AuthTimeCheck.keeps), isFalse);
      final noMail = StaffMember.fromMap(const <String, dynamic>{'uid': 'k2'});
      expect(endSessionsResetOffered(noMail), isFalse);
    });
  });

  group('полоса срока сеанса', () {
    final deadline = DateTime(2026, 12, 9, 22, 0);

    test('за 30 минут — «продлите»; за 5 — денежные операции стоят', () {
      final soon = sessionBannerText(SessionPhase.renewSoon, deadline)!;
      expect(soon, startsWith('Сеанс закончится в 22:00 — продлите его'));
      final stop = sessionBannerText(SessionPhase.moneyStopped, deadline)!;
      expect(stop, contains('денежные операции не начинаются'));
      // Пока V1 не «держит» — подпись, что срок соблюдает приложение.
      expect(stop, contains('Срок сеанса соблюдает приложение'));
    });

    test('ok / неизвестно / без срока — полосы нет', () {
      expect(sessionBannerText(SessionPhase.ok, deadline), isNull);
      expect(sessionBannerText(SessionPhase.unknown, deadline), isNull);
      expect(sessionBannerText(SessionPhase.renewSoon, null), isNull);
    });
  });
}
