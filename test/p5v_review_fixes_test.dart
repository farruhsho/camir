import 'dart:io';

import 'package:cadmir/core/widgets/reason_dialog.dart';
import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/domain/staff_status.dart';
import 'package:cadmir/features/staff/presentation/staff_password_reset.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Находки ревью 5в (клиентская часть): плитка без истории входов не
/// утверждает «ещё не входил» (ТЗ 5.4); граница начала записи входов —
/// точное время, а не полночь; «Восстановить доступ» — галочка письма
/// сброса (ТЗ 5.5); комментарий о журнале доступа «Цадмир» — не устаревший.
final DateTime _now = DateTime(2027, 3, 1, 12);

StaffMember _m({
  String email = 'u1@clinic.kg',
  bool disabled = false,
  DateTime? created,
  DateTime? invited,
  DateTime? sent,
  DateTime? lastLogin,
}) => StaffMember(
  uid: 'u1',
  email: email,
  fullName: 'Асанова А.',
  role: 'Кассир',
  disabled: disabled,
  createdAt: created,
  invitedAt: invited,
  inviteSentAt: sent,
  lastLoginAt: lastLogin,
);

void main() {
  group('плитка без истории входов (historyRead: false)', () {
    StaffStatus tile(StaffMember m) => staffStatus(
      m,
      now: _now,
      historyRead: false,
      loginTrackingSince: DateTime(2026, 12, 9, 17, 5),
    );
    StaffStatus card(StaffMember m) => staffStatus(
      m,
      now: _now,
      loginTrackingSince: DateTime(2026, 12, 9, 17, 5),
    );

    test('приглашён, письмо ушло, last_login_at нет: плитка не пишет «не '
        'входил» и не предлагает «ещё раз»; карточка без входов — пишет', () {
      final m = _m(
        invited: DateTime(2026, 12, 12),
        sent: DateTime(2026, 12, 12),
        created: DateTime(2026, 12, 12),
      );
      final t = tile(m);
      expect(t.kind, StaffStatusKind.invited);
      expect(t.detail, isNot(contains('не входил')));
      expect(t.detail, 'Приглашение от 12.12 — входы видны в карточке');
      expect(t.canResendInvite, isFalse);
      final c = card(m);
      expect(c.detail, 'Ещё не входил (приглашение от 12.12)');
      expect(c.canResendInvite, isTrue);
    });

    test('приглашён, письмо НЕ ушло: и плитка предлагает «Отправить ещё '
        'раз»', () {
      final t = tile(_m(invited: DateTime(2026, 12, 12)));
      expect(t.inviteNotSent, isTrue);
      expect(t.canResendInvite, isTrue);
    });

    test('заведён после начала записи, last_login_at нет: плитка не пишет '
        '«не входил»; карточка без входов — пишет', () {
      final m = _m(created: DateTime(2026, 12, 20));
      expect(tile(m).detail, 'Заведён 20.12 — входы видны в карточке');
      expect(card(m).detail, 'Ещё не входил (заведён 20.12)');
    });

    test('last_login_at есть — плитка и карточка совпадают', () {
      final m = _m(lastLogin: DateTime(2027, 2, 27, 8));
      expect(tile(m).detail, card(m).detail);
      expect(tile(m).detail, 'Последний вход: 27.02.2027 08:00');
    });

    test('плитка зовёт staffStatus с historyRead: false', () {
      final src = File(
        'lib/features/staff/presentation/staff_tile.dart',
      ).readAsStringSync();
      final call = RegExp(
        r'staffStatus\(\s*staff,[^;]*?\);',
      ).firstMatch(src);
      expect(call, isNotNull);
      expect(call!.group(0), contains('historyRead: false'));
    });
  });

  group('начало записи входов — точное время выкатки', () {
    test('профиль, заведённый в день выкатки ДО неё, — «неизвестен», не '
        '«не входил»; после — «не входил»', () {
      final tracking = DateTime(2026, 12, 9, 17, 5);
      StaffStatus at(DateTime created) => staffStatus(
        _m(created: created),
        now: _now,
        loginTrackingSince: tracking,
      );
      expect(
        at(DateTime(2026, 12, 9, 10)).detail,
        startsWith('Последний вход неизвестен'),
      );
      expect(at(DateTime(2026, 12, 9, 17, 30)).detail, contains('не входил'));
      // Полночь дня выкатки (голая дата) дала бы ложное «не входил».
      expect(
        staffStatus(
          _m(created: DateTime(2026, 12, 9, 10)),
          now: _now,
          loginTrackingSince: DateTime(2026, 12, 9),
        ).detail,
        contains('не входил'),
      );
    });

    test('комментарий константы и PHASE5V.md велят ставить ТОЧНОЕ время', () {
      final src = File(
        'lib/features/staff/domain/staff_status.dart',
      ).readAsStringSync();
      expect(src, contains('ТОЧНОЕ ВРЕМЯ выкатки'));
      final doc = File('docs/ibn_sina/PHASE5V.md').readAsStringSync();
      expect(doc, contains('ТОЧНОЕ время выкатки'));
    });
  });

  group('«Восстановить доступ»: галочка письма сброса (ТЗ 5.5)', () {
    test('галочка — только при e-mail; отключённому (до разблокировки) — '
        'да, хотя обычный сброс ему не предлагается', () {
      final blocked = _m(disabled: true);
      expect(staffPasswordResetOffered(blocked), isFalse);
      expect(staffUnblockResetOffered(blocked), isTrue);
      expect(staffUnblockResetOffered(_m(email: '  ', disabled: true)), isFalse);
      expect(
        staffUnblockResetLabel(blocked),
        'Отправить письмо для смены пароля на u1@clinic.kg',
      );
    });

    Future<({String reason, bool option})?> open(
      WidgetTester tester, {
      required bool tick,
    }) async {
      ({String reason, bool option})? got;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => got = await askReasonWithOption(
                  context,
                  title: 'Разблокировать',
                  message: 'm',
                  optionLabel: 'Отправить письмо',
                  minLength: 3,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      final box = tester.widget<CheckboxListTile>(
        find.byKey(const Key('reason-dialog-option')),
      );
      expect(box.value, isFalse, reason: 'по умолчанию галочка выключена');
      await tester.enterText(
        find.byKey(const Key('reason-dialog-field')),
        '  вернулся из отпуска  ',
      );
      if (tick) await tester.tap(find.byKey(const Key('reason-dialog-option')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('reason-dialog-confirm')));
      await tester.pumpAndSettle();
      return got;
    }

    testWidgets('без галочки — option false', (tester) async {
      final r = await open(tester, tick: false);
      expect(r, isNotNull);
      expect(r!.reason, 'вернулся из отпуска');
      expect(r.option, isFalse);
    });

    testWidgets('с галочкой — option true', (tester) async {
      final r = await open(tester, tick: true);
      expect(r!.option, isTrue);
    });

    testWidgets('обычное окно причины галочки не показывает', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => askReason(context, title: 't', message: 'm'),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reason-dialog-option')), findsNothing);
    });

    test('разблокировка: письмо — ПОСЛЕ unblock и только по галочке', () {
      final src = File(
        'lib/features/staff/presentation/staff_tile.dart',
      ).readAsStringSync();
      final unblock = src.indexOf('await repo.unblock(');
      final mail = src.indexOf('sendStaffPasswordResetNow(context, ref, s)');
      expect(unblock, greaterThan(0));
      expect(mail, greaterThan(unblock));
      expect(src, contains('if (sendReset && context.mounted)'));
      expect(src, contains('staffUnblockResetOffered(s)'));
    });
  });

  test('журнал доступа: комментарий карты пациента не говорит, что у '
      '«Цадмир» запись не пишется', () {
    final src = File(
      'lib/features/patients/presentation/patients_screen.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('запись не пишется вовсе')));
    expect(src, contains('журнал доступа ведётся в КАЖДОЙ клинике'));
  });
}
