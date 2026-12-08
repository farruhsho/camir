import 'staff_member.dart';

/// Статусы сотрудника — вычисляются, не хранятся (фаза 5в, ТЗ 5.4, 5.12).
///
/// Хранить статус значило бы держать второе место правды рядом с
/// `disabled`, `invited_at` и историей входов — и однажды они разошлись бы.
/// Статусов четыре: «Активен», «Приглашён», «Заблокирован», «Неактивен»
/// (деактивирован), плюс «Отключён» — отключённые до 5б, у которых вид не
/// записан. «Давно не входил» — отметка, а не статус.

/// День выкатки 5б (08.12.2026): с него у отключения пишутся вид и причина.
/// Отключённые раньше — «вид и причина не записаны (до этой даты)».
final DateTime kBlockKindSince = DateTime(2026, 12, 8);

/// День выкатки 5в: с него приложение записывает входы. Профиль, заведённый
/// раньше, без записи о входе — «последний вход неизвестен», а не «никогда
/// не входил».
///
/// ВЫСТАВЛЯЕТСЯ ПРИ ВЫКАТКЕ 5в — ТОЧНОЕ ВРЕМЯ выкатки, с часами и минутами
/// (по Бишкеку): `DateTime(Г, М, Д, ЧЧ, ММ)`. Не раньше: иначе профиль,
/// заведённый до выкатки (и входивший старым клиентом), получил бы ложное
/// «ещё не входил». Голая дата `DateTime(Г, М, Д)` — ПОЛНОЧЬ дня выкатки,
/// то есть раньше неё (ревью 5в): профиль, заведённый в тот же день до
/// выкатки, попал бы под «ещё не входил». Следующий день тоже не годится:
/// пометка «входы записываются с …» спрятала бы входы дня выкатки.
final DateTime kLoginTrackingSince = DateTime(2026, 12, 8, 23, 30);

/// Через сколько дней без входа ставится отметка «не входил N дней».
const int kLongAbsentDays = 30;

/// Вид статуса.
enum StaffStatusKind {
  active('Активен'),
  invited('Приглашён'),
  blocked('Заблокирован'),
  inactive('Неактивен'),

  /// Отключён до 5б: вид не записан.
  disabled('Отключён');

  const StaffStatusKind(this.label);

  final String label;
}

/// Статус и строка пояснения.
class StaffStatus {
  const StaffStatus(
    this.kind,
    this.detail, {
    this.inviteNotSent = false,
    this.canResendInvite = false,
    this.daysSinceLogin,
    this.lastLogin,
  });

  final StaffStatusKind kind;

  /// Пояснение для плитки и карточки (ТЗ 5.4, тексты — 5.12).
  final String detail;

  /// Приглашён, а письмо не ушло (`invited_at` есть, `invite_sent_at` нет).
  final bool inviteNotSent;

  /// Можно «Отправить письмо ещё раз»: приглашён и ещё не входил.
  final bool canResendInvite;

  /// Дней с последнего входа (если он известен).
  final int? daysSinceLogin;

  /// Последний вход: позднее из `last_login_at` и истории входов.
  final DateTime? lastLogin;

  String get label => kind.label;

  /// Отметка «давно не входил» (старше [kLongAbsentDays] дней).
  bool get longAbsent =>
      kind == StaffStatusKind.active && (daysSinceLogin ?? 0) > kLongAbsentDays;
}

String _two(int v) => v.toString().padLeft(2, '0');

/// «ДД.ММ».
String staffDayMonth(DateTime d) => '${_two(d.day)}.${_two(d.month)}';

/// «ДД.ММ.ГГГГ».
String staffDate(DateTime d) => '${staffDayMonth(d)}.${d.year}';

/// «ДД.ММ.ГГГГ ЧЧ:ММ».
String staffDateTime(DateTime d) =>
    '${staffDate(d)} ${_two(d.hour)}:${_two(d.minute)}';

/// «N день/дня/дней».
String staffDays(int n) {
  final m10 = n % 10;
  final m100 = n % 100;
  final word = (m10 == 1 && m100 != 11)
      ? 'день'
      : (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14))
      ? 'дня'
      : 'дней';
  return '$n $word';
}

/// Статус сотрудника [m] на момент [now] — все строки таблицы ТЗ 5.4.
///
/// [lastEventAt] — последняя запись `login_events` (карточка её читает;
/// `null` — записей нет или история не читалась, как на плитке).
/// `last_login_at` пишется без гарантии, поэтому «не входил» требует ещё и
/// отсутствия записей истории.
///
/// [historyRead] — читалась ли история входов. Плитка её не читает (лишние
/// чтения на каждого сотрудника) и передаёт `false`: тогда при пустом
/// `last_login_at` статус «ещё не входил» НЕ утверждается (ревью 5в, ТЗ
/// 5.4) — вход мог записаться в историю, а `last_login_at` нет. Вместо него
/// — «входы — в карточке», а «Отправить письмо ещё раз» предлагается только
/// при неотправленном письме (иначе в меню — обычный сброс пароля, то же
/// письмо).
StaffStatus staffStatus(
  StaffMember m, {
  required DateTime now,
  DateTime? lastEventAt,
  bool historyRead = true,
  DateTime? loginTrackingSince,
  DateTime? blockKindSince,
}) {
  final tracking = loginTrackingSince ?? kLoginTrackingSince;
  final kindSince = blockKindSince ?? kBlockKindSince;
  if (m.disabled) {
    String who() => <String>[
      if ((m.blockedReason ?? '').trim().isNotEmpty)
        'причина: ${m.blockedReason!.trim()}',
      if ((m.blockedByName ?? '').trim().isNotEmpty)
        'кем: ${m.blockedByName!.trim()}',
      if (m.blockedAt != null) 'когда: ${staffDateTime(m.blockedAt!)}',
    ].join('; ');
    switch (m.disabledKind) {
      case 'blocked':
        return StaffStatus(StaffStatusKind.blocked, who());
      case 'deactivated':
        final w = who();
        return StaffStatus(
          StaffStatusKind.inactive,
          w.isEmpty ? 'деактивирован' : 'деактивирован: $w',
        );
      default:
        return StaffStatus(
          StaffStatusKind.disabled,
          'вид и причина не записаны — отключён до ${staffDate(kindSince)}',
        );
    }
  }
  DateTime? last = m.lastLoginAt;
  if (lastEventAt != null && (last == null || lastEventAt.isAfter(last))) {
    last = lastEventAt;
  }
  final invited = m.invitedAt;
  if (invited != null && last == null) {
    if (m.inviteSentAt == null) {
      return const StaffStatus(
        StaffStatusKind.invited,
        'письмо не отправлено — «Отправить ещё раз»',
        inviteNotSent: true,
        canResendInvite: true,
      );
    }
    if (!historyRead) {
      return StaffStatus(
        StaffStatusKind.invited,
        'Приглашение от ${staffDayMonth(invited)} — входы видны в карточке',
      );
    }
    return StaffStatus(
      StaffStatusKind.invited,
      'Ещё не входил (приглашение от ${staffDayMonth(invited)})',
      canResendInvite: true,
    );
  }
  if (last == null) {
    final created = m.createdAt;
    if (created != null && !created.isBefore(tracking)) {
      if (!historyRead) {
        return StaffStatus(
          StaffStatusKind.active,
          'Заведён ${staffDayMonth(created)} — входы видны в карточке',
        );
      }
      return StaffStatus(
        StaffStatusKind.active,
        'Ещё не входил (заведён ${staffDayMonth(created)})',
      );
    }
    return StaffStatus(
      StaffStatusKind.active,
      'Последний вход неизвестен — входы записываются с '
      '${staffDate(tracking)}',
    );
  }
  final days = now.difference(last).inDays;
  final base = 'Последний вход: ${staffDateTime(last)}';
  return StaffStatus(
    StaffStatusKind.active,
    days > kLongAbsentDays ? '$base · не входил ${staffDays(days)}' : base,
    daysSinceLogin: days,
    lastLogin: last,
  );
}
