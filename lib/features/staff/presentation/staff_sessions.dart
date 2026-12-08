import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/session_checks.dart';
import '../../../core/auth/session_clock.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/staff_repository.dart';
import '../domain/login_history.dart';
import '../domain/staff_member.dart';
import '../domain/staff_status.dart' show staffDateTime;
import 'staff_password_reset.dart';

/// Сеансы сотрудника, фаза 5г (docs/ibn_sina/PHASE5_TZ.md 4.4, 5.7, 5.12):
/// «Завершить все сеансы» у администратора, «Выйти на всех устройствах,
/// включая это» у самого сотрудника и «Входы, которые ещё могут
/// действовать» по истории входов.
///
/// Чего здесь нет и почему: точного списка открытых сеансов и «завершить
/// ОДИН сеанс» — их без сервера не бывает (ТЗ раздел 0, раздел 10 п. 1).

/// Пункт меню и кнопка карточки.
const String kEndSessionsAction = 'Завершить все сеансы…';

/// Кнопка в «Моя подпись».
const String kEndMySessionsAction = 'Выйти на всех устройствах, включая это';

/// Заголовок списка.
const String kActiveLoginsTitle = 'Входы, которые ещё могут действовать';

/// Подпись галочки «вместе со сменой пароля» (вариант (а) вопроса 4).
String endSessionsResetLabel(StaffMember s) =>
    'Отправить письмо для смены пароля на ${s.email.trim()}';

/// Предлагать ли в окне «Завершить все сеансы» письмо смены пароля: только
/// при e-mail и пока база не держит «завершить» сама при любом новом входе
/// (итог V1 не «держит»): тогда при утечке пароля нужен и новый пароль
/// (раздел 9, вопрос 4, вариант (а)).
bool endSessionsResetOffered(
  StaffMember s, {
  AuthTimeCheck v1 = kAuthTimeCheckV1,
}) => s.email.trim().isNotEmpty && v1 != AuthTimeCheck.keeps;

/// «Завершить все сеансы» сотрудника [s] (администратор). Окно
/// подтверждения говорит, что это даёт и чего не даёт (итог V1), и — пока
/// V1 не «держит» — предлагает письмо смены пароля.
Future<void> endStaffSessions(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final who = s.fullName.trim().isEmpty ? s.email.trim() : s.fullName.trim();
  final offerReset = endSessionsResetOffered(s);
  final answer = await showDialog<({bool sendReset})>(
    context: context,
    builder: (_) => EndSessionsDialog(
      title: 'Завершить все сеансы «$who»?',
      text: endSessionsEffectText(self: false),
      confirmLabel: 'Завершить все сеансы',
      resetLabel: offerReset ? endSessionsResetLabel(s) : null,
    ),
  );
  if (answer == null || !context.mounted) return;
  try {
    await ref.read(staffRepositoryProvider).endSessionsOf(s.uid);
    ref.invalidate(staffListProvider);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(endSessionsDoneText(who)),
      ),
    );
    if (answer.sendReset && context.mounted) {
      await sendStaffPasswordResetNow(context, ref, s);
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// «Выйти на всех устройствах, включая это» — своя метка. После записи
/// приложение перечитывает свой профиль и выходит с причиной «Вы вышли на
/// всех устройствах …» (вердикт 5г), не дожидаясь события подписки.
Future<void> endMySessionsFlow(BuildContext context, WidgetRef ref) async {
  final answer = await showDialog<({bool sendReset})>(
    context: context,
    builder: (_) => EndSessionsDialog(
      title: 'Выйти на всех устройствах?',
      text: endSessionsEffectText(self: true),
      confirmLabel: 'Выйти везде',
    ),
  );
  if (answer == null || !context.mounted) return;
  try {
    await ref.read(staffRepositoryProvider).endMySessions();
    await ref.read(authControllerProvider.notifier).refresh();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// Окно подтверждения «Завершить все сеансы»: текст и — по [resetLabel] —
/// галочка письма смены пароля. Отмена — `null`.
class EndSessionsDialog extends StatefulWidget {
  const EndSessionsDialog({
    super.key,
    required this.title,
    required this.text,
    required this.confirmLabel,
    this.resetLabel,
  });

  final String title;
  final String text;
  final String confirmLabel;
  final String? resetLabel;

  @override
  State<EndSessionsDialog> createState() => _EndSessionsDialogState();
}

class _EndSessionsDialogState extends State<EndSessionsDialog> {
  bool _reset = false;

  @override
  Widget build(BuildContext context) {
    final label = widget.resetLabel;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.text),
              if (label != null) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const Key('end-sessions-reset'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _reset,
                  onChanged: (v) => setState(() => _reset = v ?? false),
                  title: Text(label),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((sendReset: _reset)),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// Срок сеанса клиники [clinicId], если он известен этому экрану: своя
/// (открытая) клиника — из её документа; чужая — из реестра, если он уже
/// прочитан (владелец платформы). `null` — срока нет ИЛИ не известен.
int? knownSessionMaxHours(WidgetRef ref, String clinicId) {
  if (clinicId == ClinicScope.current) {
    return ref.watch(currentClinicProvider).valueOrNull?.sessionMaxHours;
  }
  final user = ref.watch(authControllerProvider).user;
  if (user == null || !user.isPlatformAdmin) return null;
  for (final c in ref.watch(clinicsProvider).valueOrNull ?? const []) {
    if (c.id == clinicId) return c.sessionMaxHours;
  }
  return null;
}

/// «Входы, которые ещё могут действовать» по истории входов [history]
/// (ТЗ 5.7): после метки [markSec] и не старше срока [maxHours]. Полоса
/// «Список неполный» и подписи — всегда, где положено (ТЗ 5.12).
class ActiveLoginsBlock extends StatelessWidget {
  const ActiveLoginsBlock({
    super.key,
    required this.history,
    required this.markSec,
    this.markBroken = false,
    this.maxHours,
    this.platformAdmin = false,
  });

  final AsyncValue<List<LoginEvent>> history;
  final int? markSec;
  final bool markBroken;
  final int? maxHours;

  /// Сотрудник — владелец платформы: срок клиники его не ограничивает.
  final bool platformAdmin;

  @override
  Widget build(BuildContext context) {
    TextStyle sub([Color c = AppColors.sub]) =>
        TextStyle(fontSize: 12, color: c);
    final hours = platformAdmin ? null : maxHours;
    final list = history.valueOrNull;
    final children = <Widget>[];
    if (markBroken) {
      children.add(
        Text(
          'Отметка «сеансы завершены» в профиле записана неверно: база не '
          'пускает ни один вход сотрудника. Нажмите «Завершить все сеансы» — '
          'это запишет её заново.',
          style: sub(AppColors.red),
        ),
      );
    } else if (activeLoginsIncomplete(markSec: markSec)) {
      children.add(
        Text(
          activeLoginsIncompleteText(),
          key: const Key('active-logins-incomplete'),
          style: sub(AppColors.amber),
        ),
      );
    }
    if (markSec != null && !markBroken) {
      children.add(
        Text(
          'Сеансы завершены: ${staffDateTime(DateTime.fromMillisecondsSinceEpoch(markSec! * 1000))} '
          '— входы до этого момента не действуют.',
          style: sub(),
        ),
      );
    }
    if (history.isLoading) {
      children.add(const LinearProgressIndicator(minHeight: 2));
    } else if (history.hasError) {
      children.add(
        Text('Не прочитано: история входов недоступна.', style: sub()),
      );
    } else if (list != null) {
      final active = possiblyActiveLogins(
        list,
        markSec: markSec,
        markBroken: markBroken,
        maxHours: hours,
        now: SessionClock.serverNow() ?? DateTime.now(),
      );
      if (active.isEmpty) {
        children.add(
          Text(
            'Среди записанных входов действующих нет.',
            style: sub(AppColors.ink),
          ),
        );
      }
      for (final e in active) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              <String>[
                'вход ${staffDateTime(DateTime.fromMillisecondsSinceEpoch(e.authTime! * 1000))}',
                loginDeviceFamily(e.userAgent, platform: e.platform),
                if (e.buildId.isNotEmpty) 'версия ${e.buildId}',
              ].join(' · '),
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
            ),
          ),
        );
      }
      if (hours != null) {
        children.add(Text('Срок сеанса клиники — $hours ч.', style: sub()));
      }
    }
    children.add(const SizedBox(height: 4));
    for (final n in activeLoginsNotes(
      authTimeCaveat: authTimeCaveat(),
      passwordChangeText: passwordChangeEndsSessionsText(),
    )) {
      children.add(Text(n, style: sub()));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
