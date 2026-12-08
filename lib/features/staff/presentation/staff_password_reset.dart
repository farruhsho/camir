import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session_checks.dart';
import '../../../core/theme/app_colors.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/data/auth_repository.dart';
import '../../auth/domain/password_reset.dart';
import '../domain/staff_member.dart';

/// Пункт меню сотрудника — одна подпись на меню и тесты.
const String kStaffPasswordResetAction = 'Отправить ссылку для сброса пароля';

/// Предлагать ли сброс пароля сотруднику [s].
///
/// * Нет e-mail — письмо слать некуда, а пункт, который ничего не сделает,
///   хуже его отсутствия.
/// * Отключённому — нет: войти он не сможет и с новым паролем (вход
///   проверяет `disabled` в профиле), а ссылка в почте уволенного — лишний
///   ключ от рабочей учётной записи. Сначала «Включить».
bool staffPasswordResetOffered(StaffMember s) =>
    s.email.trim().isNotEmpty && !s.disabled;

/// Текст подтверждения: КУДА уйдёт письмо и что администратор пароля не
/// увидит. Слова о почтовом ящике — те же, что на экране входа
/// ([kPasswordResetMailboxNote]).
String staffPasswordResetPrompt(StaffMember s) {
  final who = s.fullName.trim().isEmpty ? s.email.trim() : s.fullName.trim();
  return 'Письмо со ссылкой уйдёт на e-mail сотрудника «$who»: '
      '${s.email.trim()}. Новый пароль задаст тот, у кого есть доступ к этой '
      'почте, — вы его не увидите, и прежний пароль продолжит работать, пока '
      'по ссылке не зададут новый. $kPasswordResetMailboxNote '
      '${passwordResetOpenSessionsNote()}';
}

/// Строка окна сброса пароля об уже открытых входах (фаза 5г, ТЗ 5.5).
/// Пока не сделана проверка V2, обрыв чужих входов сменой пароля — «по
/// документации», а не обещание.
String passwordResetOpenSessionsNote() =>
    'Уже открытые сеансы могут продолжать работать '
    '(${passwordChangeEndsSessionsText()}) — завершите их кнопкой '
    '«Завершить все сеансы».';

/// «Отправить ссылку для сброса пароля» сотруднику [s] — тот же запрос,
/// что «Забыли пароль?» на экране входа (`AuthRepository
/// .requestPasswordReset`), и тот же ответ словами.
///
/// ЗАЧЕМ. Без сервера (Admin SDK нет, docs/ibn_sina/PLAN.md §2.9)
/// администратор не может задать пароль сотруднику сам; раньше забывший
/// пароль ждал, пока его учётную запись заведут заново. Письмо Firebase
/// работает и на Spark.
///
/// Ответ НЕ говорит больше, чем экран входа: «если адрес зарегистрирован,
/// письмо отправлено» — и при успехе, и при «нет такого пользователя».
/// Отправку пишет журнал клиники сотрудника: восстановление доступа — то,
/// что потом разбирают («кто и когда сбросил пароль кассиру»).
Future<void> sendStaffPasswordReset(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Сброс пароля'),
      content: SizedBox(width: 420, child: Text(staffPasswordResetPrompt(s))),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Отправить письмо'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  await sendStaffPasswordResetNow(context, ref, s);
}

/// Галочка в окне «Разблокировать» (ТЗ 5.5, «Восстановить доступ»): письмо
/// сброса — только при e-mail. Разблокируемый ещё отключён, поэтому не
/// [staffPasswordResetOffered]: письмо уйдёт ПОСЛЕ успешной разблокировки.
bool staffUnblockResetOffered(StaffMember s) => s.email.trim().isNotEmpty;

/// Подпись галочки — куда уйдёт письмо.
String staffUnblockResetLabel(StaffMember s) =>
    'Отправить письмо для смены пароля на ${s.email.trim()}';

/// Письмо сброса без окна подтверждения (подтверждением была галочка в окне
/// разблокировки): тот же запрос, тот же журнал и тот же ответ словами, что
/// у [sendStaffPasswordReset].
Future<void> sendStaffPasswordResetNow(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final repo = ref.read(authRepositoryProvider);
  final result = await repo.requestPasswordReset(s.email);
  if (result.sent) {
    await logAudit(
      module: 'staff',
      entity: 'staff',
      entityId: s.uid,
      action: 'update',
      summary:
          'Отправлена ссылка для сброса пароля сотруднику '
          '«${s.fullName.trim().isEmpty ? s.email.trim() : s.fullName.trim()}»',
      // Журнал клиники сотрудника: владелец платформы видит в «Сотрудниках»
      // все клиники сразу.
      clinicId: s.clinicId.isEmpty ? null : s.clinicId,
    );
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(result.sent ? 'Запрос принят' : 'Письмо не отправлено'),
      content: SizedBox(
        width: 420,
        child: Text(
          result.message,
          style: TextStyle(color: result.sent ? AppColors.ink : AppColors.red),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Понятно'),
        ),
      ],
    ),
  );
}
