import 'package:cadmir/features/staff/domain/staff_member.dart';
import 'package:cadmir/features/staff/domain/staff_status.dart';
import 'package:flutter_test/flutter_test.dart';

/// Статусы сотрудника вычисляются (фаза 5в, ТЗ 5.4; тексты — 5.12): каждая
/// строка таблицы, включая «до 5б», «до 5в» и «давно не входил».
final DateTime _tracking = DateTime(2026, 12, 9);
final DateTime _kindSince = DateTime(2026, 12, 8);
final DateTime _now = DateTime(2027, 3, 1, 12);

StaffMember _m({
  bool disabled = false,
  String? kind,
  String? reason,
  String? by,
  DateTime? at,
  DateTime? created,
  DateTime? invited,
  DateTime? sent,
  DateTime? lastLogin,
}) => StaffMember(
  uid: 'u1',
  email: 'u1@clinic.kg',
  fullName: 'Асанова А.',
  role: 'Кассир',
  disabled: disabled,
  disabledKind: kind,
  blockedReason: reason,
  blockedByName: by,
  blockedAt: at,
  createdAt: created,
  invitedAt: invited,
  inviteSentAt: sent,
  lastLoginAt: lastLogin,
);

StaffStatus _s(StaffMember m, {DateTime? lastEventAt}) => staffStatus(
  m,
  now: _now,
  lastEventAt: lastEventAt,
  loginTrackingSince: _tracking,
  blockKindSince: _kindSince,
);

void main() {
  group('все строки таблицы 5.4', () {
    test('заблокирован: причина, кем, когда', () {
      final s = _s(
        _m(
          disabled: true,
          kind: 'blocked',
          reason: 'недостача',
          by: 'Директор Д.',
          at: DateTime(2026, 12, 10, 9, 5),
        ),
      );
      expect(s.kind, StaffStatusKind.blocked);
      expect(s.label, 'Заблокирован');
      expect(
        s.detail,
        'причина: недостача; кем: Директор Д.; когда: 10.12.2026 09:05',
      );
    });

    test('деактивирован: «деактивирован: причина, кем, когда»', () {
      final s = _s(
        _m(
          disabled: true,
          kind: 'deactivated',
          reason: 'уволен',
          by: 'Директор Д.',
          at: DateTime(2026, 12, 10, 9, 5),
        ),
      );
      expect(s.label, 'Неактивен');
      expect(s.detail, startsWith('деактивирован: причина: уволен'));
    });

    test('отключён до 5б: вид и причина не записаны — без выдумки', () {
      final s = _s(_m(disabled: true));
      expect(s.kind, StaffStatusKind.disabled);
      expect(s.label, 'Отключён');
      expect(s.detail, 'вид и причина не записаны — отключён до 08.12.2026');
    });

    test('приглашён, письмо не ушло — «Отправить ещё раз»', () {
      final s = _s(_m(invited: DateTime(2026, 12, 12), created: _now));
      expect(s.kind, StaffStatusKind.invited);
      expect(s.inviteNotSent, isTrue);
      expect(s.canResendInvite, isTrue);
      expect(s.detail, contains('письмо не отправлено'));
      expect(s.detail, contains('Отправить ещё раз'));
    });

    test('приглашён, письмо ушло, не входил — «Ещё не входил (приглашение '
        'от ДД.ММ)», не «—»', () {
      final s = _s(
        _m(
          invited: DateTime(2026, 12, 12),
          sent: DateTime(2026, 12, 12),
          created: DateTime(2026, 12, 12),
        ),
      );
      expect(s.label, 'Приглашён');
      expect(s.detail, 'Ещё не входил (приглашение от 12.12)');
      expect(s.canResendInvite, isTrue);
      expect(s.inviteNotSent, isFalse);
    });

    test('приглашён, last_login_at не записался, но в истории вход есть — '
        'уже не «не входил»', () {
      final s = _s(
        _m(invited: DateTime(2026, 12, 12), sent: DateTime(2026, 12, 12)),
        lastEventAt: DateTime(2027, 2, 27, 8),
      );
      expect(s.kind, StaffStatusKind.active);
      expect(s.canResendInvite, isFalse);
      expect(s.detail, 'Последний вход: 27.02.2027 08:00');
    });

    test('заведён паролем после 5в, не входил — «Ещё не входил (заведён '
        'ДД.ММ)», не «Активен» без пояснения', () {
      final s = _s(_m(created: DateTime(2026, 12, 20)));
      expect(s.label, 'Активен');
      expect(s.detail, 'Ещё не входил (заведён 20.12)');
    });

    test('заведён до 5в, last_login_at нет — «последний вход неизвестен», '
        'не «никогда не входил»', () {
      final s = _s(_m(created: DateTime(2026, 6, 1)));
      expect(s.label, 'Активен');
      expect(
        s.detail,
        'Последний вход неизвестен — входы записываются с 09.12.2026',
      );
      expect(s.detail, isNot(contains('никогда')));
      // Без даты заведения (первый супер-админ из консоли) — так же.
      expect(_s(_m()).detail, startsWith('Последний вход неизвестен'));
    });

    test('иначе — активен; старше 30 дней — отметка «не входил N дней»', () {
      final fresh = _s(_m(lastLogin: DateTime(2027, 2, 20, 10)));
      expect(fresh.kind, StaffStatusKind.active);
      expect(fresh.longAbsent, isFalse);
      expect(fresh.detail, 'Последний вход: 20.02.2027 10:00');

      final old = _s(_m(lastLogin: DateTime(2027, 1, 1, 12)));
      expect(old.kind, StaffStatusKind.active, reason: 'отметка, не статус');
      expect(old.longAbsent, isTrue);
      expect(old.daysSinceLogin, 59);
      expect(old.detail, endsWith('не входил 59 дней'));
    });

    test('отключённый с давним входом — статус отключения, не «не входил»', () {
      final s = _s(
        _m(disabled: true, kind: 'blocked', lastLogin: DateTime(2026)),
      );
      expect(s.kind, StaffStatusKind.blocked);
      expect(s.longAbsent, isFalse);
    });
  });

  test('склонение дней', () {
    expect(staffDays(1), '1 день');
    expect(staffDays(2), '2 дня');
    expect(staffDays(5), '5 дней');
    expect(staffDays(11), '11 дней');
    expect(staffDays(21), '21 день');
    expect(staffDays(34), '34 дня');
    expect(staffDays(112), '112 дней');
  });

  test('константы сборки: дата 5б — 08.12.2026, дата 5в — не раньше 5б', () {
    expect(kBlockKindSince, DateTime(2026, 12, 8));
    expect(kLoginTrackingSince.isBefore(kBlockKindSince), isFalse);
  });

  test('StaffMember читает поля 5в', () {
    final m = StaffMember.fromMap(<String, dynamic>{
      'uid': 'u1',
      'phone': ' +996 555 000 111 ',
      'invited_at': DateTime(2026, 12, 12),
      'invite_sent_at': DateTime(2026, 12, 12, 0, 1),
      'last_login_at': DateTime(2026, 12, 13),
    });
    expect(m.phone, '+996 555 000 111');
    expect(m.invitedAt, DateTime(2026, 12, 12));
    expect(m.inviteSentAt, DateTime(2026, 12, 12, 0, 1));
    expect(m.lastLoginAt, DateTime(2026, 12, 13));
    expect(StaffMember.fromMap(<String, dynamic>{'phone': '  '}).phone, isNull);
  });
}
