import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/role_catalog.dart';
import '../../../core/auth/temp_rights.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../auth/application/auth_controller.dart';
import '../data/staff_repository.dart';
import '../domain/staff_member.dart';
import 'staff_roles_ui.dart';
import 'staff_tile.dart' show kPermissionLabels;

/// Временные права на экране (фаза 5е, docs/ibn_sina/PHASE5_TZ.md 5.9):
/// окно «Временные права…» у администратора, строка на плитке сотрудника
/// и полоса «у вас временные права» у самого сотрудника.
///
/// Что держат правила (4.6) и что здесь вторят:
/// * срок — не дальше 31 дня, не больше 5 кодов сразу;
/// * управление персоналом, настройками и клиниками временно не выдаются;
/// * управляющий клиникой выдаёт и продлевает только свои ПОСТОЯННЫЕ коды
///   вне запрещённых ему (утверждение, исключения кассы) — их выдаёт
///   супер-админ или владелец платформы; снять может любой код;
/// * право снимается само: база перестаёт его давать в момент срока, без
///   записи.

/// Пункт меню плитки.
const String kTempRightsAction = 'Временные права…';

/// Что окно обещает — и только то, что правда держат правила и приложение.
/// Слово при числе дней склоняется по числу ([tempDaysWord]) — поэтому
/// `final`, а не `const`.
final String kTempRightsDialogNote =
    'Право действует до указанного срока и снимается само: в этот момент '
    'база перестаёт его давать, а кнопки на экране сотрудника пропадают '
    '(по часам его компьютера, сверенным с сервером при входе). Не дольше '
    '$kTempRightsDays ${tempDaysWord(kTempRightsDays)}, не больше '
    '$kTempRightsMax прав сразу. Выдача и отзыв записываются в журнал.';

/// Оговорка о денежных кодах (ТЗ 5.9, В6).
String tempMoneyNote() =>
    'Денежную операцию по временному праву приложение не начинает за '
    '${kTempMoneyStop.inMinutes} минут до конца срока: запись без связи, '
    'дошедшая до сервера после срока, будет им отклонена.';

/// Оговорка управляющему.
const String kTempManagerNote =
    'Вы выдаёте временно только свои постоянные права. Утверждение '
    'результатов и норм и исключения кассы временно выдаёт супер-админ.';

/// Подпись кода.
String tempCodeLabel(String code) => kPermissionLabels[code] ?? code;

/// Строка плитки: действующие временные права с их сроком — «Временно:
/// Касса: приём оплаты до 12.12 18:00» — или `null`. Истёкшие не
/// показываются: прав они уже не дают (из карты их уберёт следующая
/// запись).
String? tempRightsTileLine(StaffMember s, {DateTime? now}) {
  final active = activeTempRights(s.tempUntil, now ?? tempNow());
  if (active.isEmpty) return null;
  final items = active.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  return 'Временно: ${items.map((e) => '${tempCodeLabel(e.key)} до '
      '${formatTempUntil(e.value)}').join(', ')}';
}

/// Есть ли у [s] код [code] постоянно (список или супер-флаг; явные коды
/// утверждения супер-флагом не даются) — временно выдавать его незачем.
bool staffHoldsPermanently(StaffMember s, String code) =>
    s.permissions.contains(code) ||
    (s.isSuperuser && !kExplicitOnlyPermissions.contains(code));

/// Коды, которые [viewer] может выдать или продлить сотруднику [s]
/// временно: [tempGrantableCodes] (у управляющего — свои постоянные), без
/// скрытых кодов выключенных модулей ([hidden]) и без тех, что у [s] и так
/// есть постоянно.
List<String> tempCodesOffered(
  StaffMember s,
  StaffViewer viewer, {
  Set<String> hidden = const <String>{},
}) => [
  for (final c in tempGrantableCodes(
    managerPermanent: viewer.managerPermissions,
  ))
    if (!hidden.contains(c) && !staffHoldsPermanently(s, c)) c,
];

/// Окно «Временные права» сотрудника [s].
Future<void> editStaffTempRights(
  BuildContext context,
  WidgetRef ref,
  StaffMember s, {
  Set<String> hidden = const <String>{},
}) async {
  final viewer = StaffViewer.of(ref.read(authControllerProvider).user);
  final done = await showDialog<String>(
    context: context,
    builder: (_) => TempRightsDialog(
      staff: s,
      offered: tempCodesOffered(s, viewer, hidden: hidden),
      managerOnly: viewer.managerOnly,
      write: ({grant = const {}, revoke = const {}}) => ref
          .read(staffRepositoryProvider)
          .updateTempRights(
            s.uid,
            grant: grant,
            revoke: revoke,
            label: tempCodeLabel,
          ),
    ),
  );
  if (done == null || !context.mounted) return;
  ref.invalidate(staffListProvider);
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
}

/// Запись временных прав — подменяется в тестах окна.
typedef TempRightsWrite =
    Future<bool> Function({Map<String, DateTime> grant, Set<String> revoke});

class TempRightsDialog extends StatefulWidget {
  const TempRightsDialog({
    super.key,
    required this.staff,
    required this.offered,
    required this.write,
    this.managerOnly = false,
    this.now,
  });

  final StaffMember staff;
  final List<String> offered;
  final TempRightsWrite write;
  final bool managerOnly;

  /// «Сейчас» — для тестов; по умолчанию [tempNow].
  final DateTime Function()? now;

  @override
  State<TempRightsDialog> createState() => _TempRightsDialogState();
}

class _TempRightsDialogState extends State<TempRightsDialog> {
  String? _code;
  DateTime? _day;
  TimeOfDay _time = const TimeOfDay(hour: 18, minute: 0);
  bool _busy = false;
  String? _error;

  DateTime _now() => (widget.now ?? tempNow)();

  DateTime? get _until {
    final d = _day;
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day, _time.hour, _time.minute);
  }

  Future<void> _run(Future<bool> Function() action, String doneText) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final written = await action();
      if (!mounted) return;
      Navigator.of(context).pop(written ? doneText : 'Изменений нет.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyError(e);
      });
    }
  }

  Future<void> _pickDay() async {
    final now = _now();
    final last = now.add(const Duration(days: kTempRightsDays));
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(last.year, last.month, last.day),
      initialDate: _day ?? DateTime(now.year, now.month, now.day),
      helpText: 'Действует до (дата)',
    );
    if (picked != null && mounted) setState(() => _day = picked);
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      helpText: 'Действует до (время)',
    );
    if (picked != null && mounted) setState(() => _time = picked);
  }

  @override
  Widget build(BuildContext context) {
    final now = _now();
    final s = widget.staff;
    final entries = s.tempUntil.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final activeCount = entries.where((e) => now.isBefore(e.value)).length;
    final until = _until;
    final code = _code;
    final problem = (code == null || until == null)
        ? null
        : tempGrantProblem(
            grant: {code: until},
            mapAfter: tempMapToWrite(
              current: s.tempUntil,
              grant: {code: until},
              now: now,
            ),
            now: now,
          );
    final who = s.fullName.trim().isEmpty ? s.email : s.fullName.trim();
    return AlertDialog(
      title: Text('Временные права — $who'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                kTempRightsDialogNote,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              if (widget.managerOnly) ...[
                const SizedBox(height: 6),
                const Text(
                  kTempManagerNote,
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Сейчас: $activeCount из $kTempRightsMax',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text('Временных прав нет.'),
                ),
              for (final e in entries)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        now.isBefore(e.value)
                            ? '${tempCodeLabel(e.key)} — до '
                                  '${formatTempUntil(e.value)}'
                            : '${tempCodeLabel(e.key)} — срок истёк '
                                  '${formatTempUntil(e.value)}, права не даёт',
                        style: TextStyle(
                          color: now.isBefore(e.value)
                              ? AppColors.ink
                              : AppColors.sub,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => widget.write(revoke: {e.key}),
                              'Временное право «${tempCodeLabel(e.key)}» '
                              'снято.',
                            ),
                      child: const Text('Снять'),
                    ),
                  ],
                ),
              const Divider(height: 24),
              const Text(
                'Выдать или продлить',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              if (widget.offered.isEmpty)
                const Text(
                  'Нечего выдать: у сотрудника уже есть все права, которые '
                  'вы можете выдать временно.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                )
              else ...[
                DropdownButton<String>(
                  isExpanded: true,
                  value: code,
                  hint: const Text('Право'),
                  items: [
                    for (final c in widget.offered)
                      DropdownMenuItem(
                        value: c,
                        child: Text(
                          s.tempUntil.containsKey(c)
                              ? '${tempCodeLabel(c)} (продлить)'
                              : tempCodeLabel(c),
                        ),
                      ),
                  ],
                  onChanged: _busy ? null : (v) => setState(() => _code = v),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickDay,
                      icon: const Icon(Icons.event, size: 18),
                      label: Text(
                        _day == null
                            ? 'Дата'
                            : '${_day!.day.toString().padLeft(2, '0')}.'
                                  '${_day!.month.toString().padLeft(2, '0')}.'
                                  '${_day!.year}',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickTime,
                      icon: const Icon(Icons.schedule, size: 18),
                      label: Text(
                        '${_time.hour.toString().padLeft(2, '0')}:'
                        '${_time.minute.toString().padLeft(2, '0')}',
                      ),
                    ),
                  ],
                ),
                if (code != null && isMoneyPermission(code)) ...[
                  const SizedBox(height: 6),
                  Text(
                    tempMoneyNote(),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.amber,
                    ),
                  ),
                ],
                if (problem != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    problem,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.red,
                    ),
                  ),
                ],
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: AppColors.red)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
        FilledButton(
          onPressed: (_busy || code == null || until == null || problem != null)
              ? null
              : () => _run(
                  () => widget.write(grant: {code: until}),
                  'Временное право «${tempCodeLabel(code)}» — до '
                  '${formatTempUntil(until)}.',
                ),
          child: Text(
            until == null ? 'Выдать' : 'Выдать до ${formatTempUntil(until)}',
          ),
        ),
      ],
    );
  }
}

/// Полоса «у вас временные права» в оболочке (ТЗ 5.9): сотрудник видит,
/// какие права у него до какого срока, — пустая, если временных нет.
class TempRightsBar extends ConsumerWidget {
  const TempRightsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final temp = ref.watch(
      authControllerProvider.select((s) => s.user?.tempUntil),
    );
    final text = tempRightsBarText(temp);
    if (text == null) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      color: AppColors.blueBg,
      padding: const EdgeInsets.fromLTRB(14, 6, 16, 6),
      child: Text(
        text,
        style: const TextStyle(fontSize: 12.5, color: AppColors.blue),
      ),
    );
  }
}

/// Текст полосы или `null`.
String? tempRightsBarText(Map<String, DateTime>? temp) {
  if (temp == null || temp.isEmpty) return null;
  final items = temp.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  final money = temp.keys.any(isMoneyPermission);
  return 'Временные права: ${items.map((e) => '${tempCodeLabel(e.key)} до '
          '${formatTempUntil(e.value)}').join('; ')}. Снимаются сами в срок.'
      '${money ? ' Денежную операцию по ним приложение не начинает за '
                '${kTempMoneyStop.inMinutes} минут до конца срока.' : ''}';
}
