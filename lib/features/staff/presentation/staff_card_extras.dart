import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/platform_med_access.dart';
import '../../../core/pdf/pdf_signature.dart' show decodeFacsimile;
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/facsimile_picker.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../audit/data/audit_repository.dart';
import '../../audit/data/audit_writer.dart' show isPermissionDenied;
import '../../audit/domain/audit_entry.dart';
import '../data/staff_media_repository.dart';
import '../data/staff_repository.dart';
import '../domain/login_history.dart';
import '../domain/staff_member.dart';
import '../domain/staff_status.dart';
import 'staff_sessions.dart';

/// Карточка сотрудника, фаза 5в (ТЗ 5.3, 5.4, 5.5, 5.7, 5.12): фото,
/// статус по истории входов, последнее действие в журнале, история входов
/// с подсказками; действия «Телефон…», «Фото…», «Отправить письмо ещё раз».

/// Ключ провайдеров карточки: сотрудник и его клиника (запрос истории
/// обязан фильтровать клинику — ТЗ 4.3).
typedef StaffKey = ({String uid, String clinicId});

StaffKey staffKeyOf(StaffMember s) => (uid: s.uid, clinicId: s.clinicId);

/// Последние входы сотрудника (новые сверху).
final staffLoginHistoryProvider = FutureProvider.autoDispose
    .family<List<LoginEvent>, StaffKey>((ref, k) {
      return ref
          .watch(staffRepositoryProvider)
          .loginHistory(
            StaffMember(
              uid: k.uid,
              email: '',
              fullName: '',
              role: '',
              clinicId: k.clinicId,
            ),
          );
    });

/// СВОИ последние входы («Моя подпись», проверка V0 — ТЗ раздел 6).
final myLoginHistoryProvider = FutureProvider.autoDispose
    .family<List<LoginEvent>, String>(
      (ref, uid) => ref.watch(staffRepositoryProvider).myLoginHistory(uid),
    );

/// История изменений сотрудника — журнал его клиники по `entity_id` (ТЗ 5.3).
///
/// Владелец платформы в клинике без разрешения на медданные (фаза 5ж): тот
/// же журнал, но только записи модуля `staff` (правило чтения `audit`
/// отдаёт ему без разрешения лишь записи о сотрудниках, ролях, клинике и
/// настройках) — [AuditRepository.staffHistoryOf].
final staffChangeHistoryProvider = FutureProvider.autoDispose
    .family<List<AuditEntry>, StaffKey>((ref, k) async {
      final repo = ref.watch(auditRepositoryProvider);
      final open = await ref.watch(
        platformMedReadableProvider(k.clinicId).future,
      );
      return open
          ? repo.historyOf(clinicId: k.clinicId, entityId: k.uid)
          : repo.staffHistoryOf(clinicId: k.clinicId, entityId: k.uid);
    });

/// Строка истории изменений: «что: кратко · когда · кто».
String staffChangeLine(AuditEntry e) {
  final summary = (e.summary ?? '').trim();
  final who = e.whoDisplay;
  return <String>[
    summary.isEmpty ? e.actionLabel : '${e.actionLabel}: $summary',
    e.whenDisplay,
    who,
  ].join(' · ');
}

/// Последнее действие сотрудника в журнале изменений его клиники.
final staffLastActionProvider = FutureProvider.autoDispose
    .family<AuditEntry?, StaffKey>((ref, k) async {
      // Владелец платформы без разрешения клиники на медданные (5ж):
      // последнее действие сотрудника может быть медицинским — правила его
      // не отдадут, и запрос не делается (текст — [staffLastActionText]).
      final open = await ref.watch(
        platformMedReadableProvider(k.clinicId).future,
      );
      if (!open) throw const PlatformMedClosed();
      return ref
          .read(auditRepositoryProvider)
          .lastByAuthor(clinicId: k.clinicId, uid: k.uid);
    });

/// Последнее действие у владельца платформы без разрешения клиники на
/// медданные (фаза 5ж): не «действий нет» — его просто не показали.
const String kStaffLastActionMedClosed =
    'Последнее действие: не показано — медданные этой клиники закрыты для '
    'владельца платформы, а последнее действие может быть медицинским';

/// Последнее действие словами (ТЗ 5.12): нет права — так и сказано, нет
/// записей — «действий нет (просмотры не записываются)», а не «не работал».
String staffLastActionText(AsyncValue<AuditEntry?> v) => v.when(
  data: (e) => e == null
      ? 'В журнале изменений действий нет (просмотры не записываются)'
      : '${e.actionLabel}'
            '${(e.summary ?? '').trim().isEmpty ? '' : ': ${e.summary!.trim()}'}'
            ' · ${e.whenDisplay}',
  loading: () => 'читаю журнал…',
  error: (e, _) => e is PlatformMedClosed
      ? kStaffLastActionMedClosed
      : isPermissionDenied(e)
      ? 'Последнее действие: нет права на журнал'
      : 'Последнее действие: не прочитано (${friendlyError(e)})',
);

/// Последний ПОДТВЕРЖДЁННЫЙ вход из истории (исход `ok`).
DateTime? lastOkLogin(List<LoginEvent> events) {
  for (final e in events) {
    if (!e.blocked && e.at != null) return e.at;
  }
  return null;
}

/// Строка истории: «ДД.ММ.ГГГГ ЧЧ:ММ · вход · Chrome · Windows · версия X».
String loginEventLine(LoginEvent e) {
  final at = e.at;
  return <String>[
    at == null ? 'время не подтверждено' : staffDateTime(at),
    e.blocked ? 'попытка (учётка отключена)' : 'вход',
    loginDeviceFamily(e.userAgent, platform: e.platform),
    if (e.buildId.isNotEmpty) 'версия ${e.buildId}',
  ].join(' · ');
}

/// Место блока 5в в карточке: блок читает базу через провайдеры, а карточку
/// показывают и без `ProviderScope` (тесты строк карточки, k7/lab_refs) —
/// там блока нет, строки карточки остаются как были. В приложении
/// `ProviderScope` есть всегда, и блок виден.
class StaffCardExtrasSlot extends StatelessWidget {
  const StaffCardExtrasSlot({
    super.key,
    required this.staff,
    this.canManage = false,
  });

  final StaffMember staff;

  /// Смотрящий управляет этим сотрудником (меню действий плитки) — в
  /// карточке есть «Завершить все сеансы» (5г).
  final bool canManage;

  @override
  Widget build(BuildContext context) {
    final scoped =
        context
            .getElementForInheritedWidgetOfExactType<
              UncontrolledProviderScope
            >() !=
        null;
    return scoped
        ? StaffCardExtras(staff: staff, canManage: canManage)
        : const SizedBox.shrink();
  }
}

/// Блок карточки сотрудника под строками.
class StaffCardExtras extends ConsumerWidget {
  const StaffCardExtras({
    super.key,
    required this.staff,
    this.canManage = false,
  });

  final StaffMember staff;

  /// «Завершить все сеансы» в карточке (5г) — тому, кто управляет
  /// сотрудником.
  final bool canManage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = staffKeyOf(staff);
    final media = ref.watch(staffMediaProvider(staff.uid));
    final history = ref.watch(staffLoginHistoryProvider(key));
    final lastAction = ref.watch(staffLastActionProvider(key));
    final changes = ref.watch(staffChangeHistoryProvider(key));
    final events = history.valueOrNull ?? const <LoginEvent>[];
    final status = staffStatus(
      staff,
      now: DateTime.now(),
      lastEventAt: lastOkLogin(events),
    );
    final photo = decodeFacsimile(media.valueOrNull?.photoPng);
    TextStyle sub([Color c = AppColors.sub]) =>
        TextStyle(fontSize: 12, color: c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (photo != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  photo,
                  width: 72,
                  height: 72,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  StatusBadge(status.label, kind: staffStatusBadge(status)),
                  const SizedBox(height: 4),
                  Text(status.detail, style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 6),
                  Text(staffLastActionText(lastAction), style: sub()),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        const _SectionTitle('История входов'),
        const SizedBox(height: 4),
        LoginHistoryBlock(history: history),
        const SizedBox(height: 14),
        // Фаза 5г (ТЗ 5.7): что из записанных входов ещё может действовать,
        // и «Завершить все сеансы» у администратора.
        const _SectionTitle(kActiveLoginsTitle),
        const SizedBox(height: 4),
        ActiveLoginsBlock(
          history: history,
          markSec: staff.sessionsValidAfterSec,
          markBroken:
              staff.sessionsMarkPresent && staff.sessionsValidAfterSec == null,
          maxHours: knownSessionMaxHours(ref, staff.clinicId),
          platformAdmin: staff.isPlatformAdmin,
        ),
        if (canManage) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const Key('card-end-sessions'),
              onPressed: () => endStaffSessions(context, ref, staff),
              icon: const Icon(Icons.logout, size: 18),
              label: const Text(kEndSessionsAction),
            ),
          ),
        ],
        const SizedBox(height: 14),
        const _SectionTitle('История изменений'),
        const SizedBox(height: 4),
        ...changes.when(
          data: (list) => list.isEmpty
              ? <Widget>[
                  Text('В журнале записей о сотруднике нет.', style: sub()),
                ]
              : <Widget>[
                  for (final e in list)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        staffChangeLine(e),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                ],
          loading: () => <Widget>[const LinearProgressIndicator(minHeight: 2)],
          error: (e, _) => <Widget>[
            Text(
              isPermissionDenied(e)
                  ? 'История изменений: нет права на журнал.'
                  : 'История изменений не прочитана: ${friendlyError(e)}',
              style: sub(AppColors.red),
            ),
          ],
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontWeight: FontWeight.w700,
      fontSize: 12.5,
      color: AppColors.sub,
    ),
  );
}

/// История входов с подсказками и подписью (ТЗ 5.7) — в карточке
/// сотрудника и в «Моя подпись» (свои входы).
class LoginHistoryBlock extends StatelessWidget {
  const LoginHistoryBlock({super.key, required this.history});

  final AsyncValue<List<LoginEvent>> history;

  @override
  Widget build(BuildContext context) {
    TextStyle sub([Color c = AppColors.sub]) =>
        TextStyle(fontSize: 12, color: c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...history.when(
          data: (list) {
            if (list.isEmpty) {
              return <Widget>[
                Text('Записанных входов нет.', style: sub(AppColors.ink)),
              ];
            }
            final hints = loginHints(list);
            return <Widget>[
              for (var i = 0; i < list.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text.rich(
                    TextSpan(
                      text: loginEventLine(list[i]),
                      style: TextStyle(
                        fontSize: 12.5,
                        color: list[i].blocked ? AppColors.red : AppColors.ink,
                      ),
                      children: [
                        if (hints[i].isNotEmpty)
                          TextSpan(
                            text:
                                ' — ${hints[i].map((h) => h.label).join(', ')}',
                            style: const TextStyle(
                              color: AppColors.amber,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              Text(kLoginHintsCaption, style: sub()),
            ];
          },
          loading: () => <Widget>[const LinearProgressIndicator(minHeight: 2)],
          error: (e, _) => <Widget>[
            Text(
              isPermissionDenied(e)
                  ? 'История входов: нет права на чтение.'
                  : 'История входов не прочитана: ${friendlyError(e)}',
              style: sub(AppColors.red),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(loginHistoryCaption(), style: sub()),
      ],
    );
  }
}

/// Цвет значка статуса.
BadgeKind staffStatusBadge(StaffStatus s) => switch (s.kind) {
  StaffStatusKind.blocked ||
  StaffStatusKind.inactive ||
  StaffStatusKind.disabled => BadgeKind.danger,
  StaffStatusKind.invited => BadgeKind.warning,
  StaffStatusKind.active =>
    s.longAbsent ? BadgeKind.warning : BadgeKind.success,
};

/// «Телефон…» — правкой с журналом (фаза 5в).
Future<void> editStaffPhone(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final controller = TextEditingController(text: s.phone ?? '');
  final value = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Телефон: ${s.fullName.isEmpty ? s.email : s.fullName}'),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.phone,
          maxLength: kStaffPhoneMax,
          decoration: const InputDecoration(
            labelText: 'Телефон',
            hintText: '+996 …',
            helperText: 'Пустое поле — стереть. Изменение попадёт в журнал.',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, controller.text),
          child: const Text('Сохранить'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (value == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(staffRepositoryProvider).updatePhone(s.uid, value);
    ref.invalidate(staffListProvider);
    messenger.showSnackBar(const SnackBar(content: Text('Телефон сохранён')));
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

/// Пункт меню плитки сотрудника (сверка 09.12.2026, §2 п. 5).
const String kEditStaffNameAction = 'ФИО и должность…';

/// «ФИО и должность…» ДРУГОГО сотрудника — правкой с журналом
/// ([StaffRepository.updateNameAndPosition]). Пункт показывает плитка
/// только там, где правила примут запись ([staffActionsAllowed]: не себе, не
/// профилю владельца платформы не владельцем, управляющему — не суперу).
/// Свою должность сотрудник правит в «Моей подписи», своё ФИО — нет
/// (ни там, ни здесь меню у себя нет).
Future<void> editStaffNameAndPosition(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final result = await showDialog<({String fullName, String position})>(
    context: context,
    builder: (_) => _StaffNameDialog(staff: s),
  );
  if (result == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final written = await ref
        .read(staffRepositoryProvider)
        .updateNameAndPosition(
          s.uid,
          fullName: result.fullName,
          position: result.position,
        );
    ref.invalidate(staffListProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(written ? 'ФИО и должность сохранены' : 'Изменений нет'),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

/// Окно «ФИО и должность…». Контроллеры живут вместе с окном (а не
/// освобождаются сразу после `showDialog`): иначе анимация закрытия
/// перестраивала бы поля с уже освобождённым контроллером.
class _StaffNameDialog extends StatefulWidget {
  const _StaffNameDialog({required this.staff});

  final StaffMember staff;

  @override
  State<_StaffNameDialog> createState() => _StaffNameDialogState();
}

class _StaffNameDialogState extends State<_StaffNameDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.staff.fullName,
  );
  late final TextEditingController _position = TextEditingController(
    text: widget.staff.position ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _position.dispose();
    super.dispose();
  }

  void _save() {
    final p = staffNameProblem(_name.text, _position.text);
    if (p != null) {
      setState(() => _error = p);
      return;
    }
    Navigator.pop(context, (fullName: _name.text, position: _position.text));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.staff;
    return AlertDialog(
      title: Text(
        'ФИО и должность: ${s.fullName.isEmpty ? s.email : s.fullName}',
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('staff_edit_full_name'),
              controller: _name,
              autofocus: true,
              maxLength: kStaffNameMax,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'ФИО'),
            ),
            TextField(
              key: const ValueKey('staff_edit_position'),
              controller: _position,
              maxLength: kStaffPositionMax,
              decoration: const InputDecoration(
                labelText: 'Должность',
                hintText: 'например, врач-лаборант',
                helperText:
                    'Пустое поле — стереть. Должность печатается на бланках. '
                    'Изменение попадёт в журнал.',
                helperMaxLines: 3,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12.5, color: AppColors.red),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(onPressed: _save, child: const Text('Сохранить')),
      ],
    );
  }
}

/// «Фото…» сотрудника — в `staff_media` (сам и администратор).
Future<void> editStaffPhoto(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final current = await ref.read(staffMediaRepositoryProvider).read(s.uid);
  if (!context.mounted) return;
  String? photo = current.photoPng;
  final save = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Фото: ${s.fullName.isEmpty ? s.email : s.fullName}'),
        content: SizedBox(
          width: 420,
          child: FacsimilePicker(
            label: 'Фото сотрудника',
            hint: 'PNG или JPG, лицо крупно. Видно в карточке сотрудника.',
            value: photo,
            maxBase64: kStaffPhotoMax,
            sizeAdvice: 'уменьшите до ~300×300',
            onChanged: (v) => setLocal(() => photo = v),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
  if (save != true || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(staffMediaRepositoryProvider)
        .setPhoto(uid: s.uid, clinicId: s.clinicId, photoPng: photo);
    ref.invalidate(staffMediaProvider(s.uid));
    messenger.showSnackBar(const SnackBar(content: Text('Фото сохранено')));
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}

/// Слова об исходе письма-приглашения.
String inviteOutcomeText(InviteResult r) {
  if (!r.mailSent) {
    return 'Письмо не отправлено: ${r.mail.message} Сотрудник — в статусе '
        '«Приглашён (письмо не отправлено)»; отправьте письмо ещё раз из его '
        'меню.';
  }
  if (r.sentMarkFailed) {
    return 'Письмо отправлено, но отметка об отправке не записалась — '
        'статус пока «письмо не отправлено». Повторите «Отправить письмо ещё '
        'раз».';
  }
  return 'Письмо отправлено. ${r.mail.message}';
}

/// «Отправить письмо ещё раз» (ТЗ 5.4, 5.5).
Future<void> resendStaffInvite(
  BuildContext context,
  WidgetRef ref,
  StaffMember s,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await ref.read(staffRepositoryProvider).resendInvite(s);
    ref.invalidate(staffListProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(inviteOutcomeText(r)),
        backgroundColor: r.mailSent && !r.sentMarkFailed ? null : AppColors.red,
        duration: const Duration(seconds: 8),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}
