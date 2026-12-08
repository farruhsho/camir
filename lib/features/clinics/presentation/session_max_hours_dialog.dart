import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/session_checks.dart';
import '../../../core/auth/session_clock.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/login_history.dart';
import '../data/clinics_repository.dart';
import '../domain/clinic.dart';

/// «Срок сеанса» клиники в окне «Клиники» (фаза 5г, ТЗ 3.4, 5.7; вопрос 1
/// раздела 9: «Ибн Сина» — 14 ч, «Цадмир» — без срока). Ведёт только
/// владелец платформы.
///
/// Срок действует ЗАДНИМ ЧИСЛОМ: правила сравнивают время входа каждого
/// запроса со сроком, поэтому задать или уменьшить его — значит сразу
/// завершить все входы старше N часов, в том числе посреди очереди. Поэтому
/// перед такой записью — подтверждение с числом входов по истории
/// («по истории входов: K») и словами «только при закрытой клинике».
/// Увеличить или снять срок никого не выкидывает — без подтверждения.

/// Нужно ли подтверждение: срок задаётся впервые или уменьшается.
bool sessionLimitNeedsConfirm({required int? was, required int? next}) =>
    next != null && (was == null || next < was);

/// Текст подтверждения (ТЗ 5.7). [k] — число входов старше срока по
/// истории; `null` — историю прочитать не удалось.
String sessionLimitConfirmText({required int hours, required int? k}) {
  final count = k == null
      ? 'по истории входов: не прочитано'
      : 'по истории входов: $k';
  final note = sessionLimitHeldByAppNote();
  return 'Все входы старше $hours ч в этой клинике завершатся сразу '
      '($count). Срок действует задним числом: сотрудник, вошедший раньше, '
      'получит отказ посреди работы, в том числе на записях, ждущих отправки. '
      'Задавайте и уменьшайте срок только при закрытой клинике.\n\n'
      'Число — по входам, записанным приложением; добровольные выходы не '
      'учитываются. Владельца платформы срок не ограничивает.'
      '${note == null ? '' : '\n\n$note'}';
}

/// Окно срока сеанса клиники [clinic]. Возвращает `true` — записано,
/// `false` — записывать было нечего, `null` — отмена.
class SessionMaxHoursDialog extends ConsumerStatefulWidget {
  const SessionMaxHoursDialog({super.key, required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<SessionMaxHoursDialog> createState() =>
      _SessionMaxHoursDialogState();
}

class _SessionMaxHoursDialogState extends ConsumerState<SessionMaxHoursDialog> {
  late final TextEditingController _hours;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final h = widget.clinic.sessionMaxHours;
    _hours = TextEditingController(text: h == null ? '' : '$h');
  }

  @override
  void dispose() {
    _hours.dispose();
    super.dispose();
  }

  /// Пусто — без срока; иначе целое 8–72 или текст ошибки.
  ({int? hours, String? error}) _parse() {
    final t = _hours.text.trim();
    if (t.isEmpty) return (hours: null, error: null);
    final v = int.tryParse(t);
    if (v == null || v < kSessionMaxHoursMin || v > kSessionMaxHoursMax) {
      return (
        hours: null,
        error:
            'Целое число часов от $kSessionMaxHoursMin до '
            '$kSessionMaxHoursMax или пусто (без срока).',
      );
    }
    return (hours: v, error: null);
  }

  Future<int?> _countOlder(int hours) async {
    try {
      final events = await ref
          .read(staffRepositoryProvider)
          .clinicLoginHistory(widget.clinic.id);
      return loginsOlderThan(
        events,
        hours: hours,
        now: SessionClock.serverNow() ?? DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _save() async {
    final p = _parse();
    if (p.error != null) {
      setState(() => _error = p.error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(clinicsRepositoryProvider);
      // «Было» — как записано в базе сейчас, а не как на карточке.
      final was = await repo.readSessionMaxHours(widget.clinic.id);
      final next = p.hours;
      if (sessionLimitNeedsConfirm(was: was, next: next)) {
        final k = await _countOlder(next!);
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Срок сеанса $next ч — «${widget.clinic.name}»'),
            content: SizedBox(
              width: 460,
              child: Text(
                sessionLimitConfirmText(hours: next, k: k),
                key: const Key('session-limit-confirm-text'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Задать срок'),
              ),
            ],
          ),
        );
        if (ok != true) {
          if (mounted) setState(() => _busy = false);
          return;
        }
      }
      final written = await repo.setSessionMaxHours(widget.clinic.id, next);
      if (mounted) Navigator.of(context).pop(written);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.clinic.sessionMaxHours;
    return AlertDialog(
      title: Text('Срок сеанса — «${widget.clinic.name}»'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              h == null
                  ? 'Сейчас: без срока — вход живёт, пока не выйдут вручную '
                        'или не завершат сеансы.'
                  : 'Сейчас: $h ч от входа.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Со сроком раз в смену все сотрудники входят заново; за 30 '
              'минут приложение предлагает продлить сеанс паролем, за 5 '
              'минут не начинает денежные операции. Владельца платформы срок '
              'не ограничивает.',
              style: TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('session-max-hours-field'),
              controller: _hours,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText:
                    'Часов от входа ($kSessionMaxHoursMin–'
                    '$kSessionMaxHoursMax; пусто — без срока)',
                errorText: _error,
                errorMaxLines: 4,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const Key('session-max-hours-save'),
          onPressed: _busy ? null : _save,
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
