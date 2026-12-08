import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/application/auth_controller.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../features/clinics/data/clinics_repository.dart';
import '../auth/session_checks.dart';
import '../auth/session_clock.dart';
import '../auth/session_verdict.dart';
import '../theme/app_colors.dart';
import '../utils/error_messages.dart';

/// Полоса срока сеанса (фаза 5г, docs/ibn_sina/PHASE5_TZ.md 5.7, 5.12).
///
/// Работает, только если у клиники сессии задан срок
/// (`clinics.session_max_hours`) и сотрудник не владелец платформы (срок
/// его не ограничивает, ТЗ 4.0 п. 6). У «Цадмир» срока нет — полоса пуста,
/// таймера нет, денежный запрет не действует.
///
/// * За 30 минут до конца — «Сеанс закончится в ЧЧ:ММ — Продлить (ввести
///   пароль)»; продление — `reauthenticateWithCredential`, без выхода и без
///   потери введённого.
/// * За 5 минут — денежные операции не начинаются ([SessionGuard],
///   `lockForMoney`).
/// * Срок вышел — выход с причиной «Сеанс истёк: вход был …».
///
/// «Сейчас» — серверное ([SessionClock.serverNow]): часы компьютера плюс
/// поправка из свежего токена. Поправки нет — полоса молчит и сама не
/// выходит (решают правила), а поправку узнаёт принудительным обновлением
/// токена не чаще раза в [kSkewRetryEvery].
class SessionExpiryBar extends ConsumerStatefulWidget {
  const SessionExpiryBar({super.key, this.tick = kSessionBarTick});

  /// Шаг пересчёта.
  final Duration tick;

  @override
  ConsumerState<SessionExpiryBar> createState() => _SessionExpiryBarState();
}

/// Шаг пересчёта полосы.
const Duration kSessionBarTick = Duration(seconds: 20);

/// Как часто пробовать узнать поправку часов, если её нет.
const Duration kSkewRetryEvery = Duration(minutes: 5);

class _SessionExpiryBarState extends ConsumerState<SessionExpiryBar> {
  Timer? _ticker;
  DateTime? _skewTriedAt;
  bool _ending = false;

  @override
  void dispose() {
    _ticker?.cancel();
    SessionGuard.deadline = null;
    super.dispose();
  }

  void _setTicker(bool on) {
    if (on && _ticker == null) {
      _ticker = Timer.periodic(widget.tick, (_) {
        if (mounted) setState(() {});
      });
    } else if (!on && _ticker != null) {
      _ticker!.cancel();
      _ticker = null;
    }
  }

  /// Поправки часов нет — принудительное обновление токена (в фоне, без
  /// таймера ожидания: без связи ответ просто не придёт).
  void _maybeLearnSkew(String uid) {
    final now = DateTime.now();
    final last = _skewTriedAt;
    if (last != null && now.difference(last) < kSkewRetryEvery) return;
    _skewTriedAt = now;
    unawaited(() async {
      try {
        final t = await ref
            .read(authRepositoryProvider)
            .currentTokenClaims(forceRefresh: true);
        if (t == null || t.uid != uid) return;
        SessionClock.note(t.claims, forUid: uid, fresh: true);
        if (mounted) setState(() {});
      } catch (_) {
        // Нет связи — следующая попытка через kSkewRetryEvery.
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final hours = ref.watch(currentClinicProvider).valueOrNull?.sessionMaxHours;
    if (user == null || user.isPlatformAdmin || hours == null) {
      SessionGuard.deadline = null;
      _setTicker(false);
      return const SizedBox.shrink();
    }
    _setTicker(true);
    final authTime = SessionClock.uid == user.id
        ? SessionClock.authTimeSec
        : null;
    final deadline = sessionDeadline(
      authTimeSec: authTime,
      sessionMaxHours: hours,
    );
    SessionGuard.deadline = deadline;
    if (deadline != null && SessionClock.skew == null) {
      _maybeLearnSkew(user.id);
    }
    final phase = sessionPhase(
      deadline: deadline,
      serverNow: SessionClock.serverNow(),
    );
    if (phase == SessionPhase.expired && !_ending && authTime != null) {
      _ending = true;
      final v = SessionExpired(
        loginAt: DateTime.fromMillisecondsSinceEpoch(authTime * 1000),
        hours: hours,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          ref.read(authControllerProvider.notifier).endExpiredSession(v),
        );
      });
    }
    return SessionExpiryBanner(
      phase: phase,
      deadline: deadline,
      onRenew: () => renewSessionFlow(context, ref),
    );
  }
}

/// Текст полосы по фазе (`null` — полосы нет).
String? sessionBannerText(SessionPhase phase, DateTime? deadline) {
  if (deadline == null) return null;
  String two(int v) => v.toString().padLeft(2, '0');
  final at = '${two(deadline.hour)}:${two(deadline.minute)}';
  final note = sessionLimitHeldByAppNote();
  final tail = note == null ? '' : ' $note';
  return switch (phase) {
    SessionPhase.renewSoon =>
      'Сеанс закончится в $at — продлите его, введя пароль.$tail',
    SessionPhase.moneyStopped =>
      'Сеанс закончится в $at — денежные операции не начинаются, пока сеанс '
          'не продлён. Продлите его, введя пароль.$tail',
    _ => null,
  };
}

/// Полоса «Сеанс закончится в ЧЧ:ММ — Продлить» — без логики, для тестов.
class SessionExpiryBanner extends StatelessWidget {
  const SessionExpiryBanner({
    super.key,
    required this.phase,
    required this.deadline,
    required this.onRenew,
  });

  final SessionPhase phase;
  final DateTime? deadline;
  final VoidCallback onRenew;

  @override
  Widget build(BuildContext context) {
    final text = sessionBannerText(phase, deadline);
    if (text == null) return const SizedBox.shrink();
    final danger = phase == SessionPhase.moneyStopped;
    final fg = danger ? AppColors.red : AppColors.amber;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        key: const Key('session-expiry-bar'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: danger ? AppColors.redBg : AppColors.amberBg,
          border: Border(left: BorderSide(color: fg, width: 4)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
        child: Row(
          children: [
            Icon(Icons.timer_outlined, size: 19, color: fg),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(
                  color: AppColors.ink,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const Key('session-renew'),
              onPressed: onRenew,
              child: const Text('Продлить'),
            ),
          ],
        ),
      ),
    );
  }
}

/// «Продлить» — повторный ввод пароля (`reauthenticateWithCredential`).
/// Открытый экран и введённое на нём не трогаются.
Future<void> renewSessionFlow(BuildContext context, WidgetRef ref) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => const RenewSessionDialog(),
  );
  if (ok == true && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Сеанс продлён.')));
  }
}

class RenewSessionDialog extends ConsumerStatefulWidget {
  const RenewSessionDialog({super.key});

  @override
  ConsumerState<RenewSessionDialog> createState() => _RenewSessionDialogState();
}

class _RenewSessionDialogState extends ConsumerState<RenewSessionDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_password.text.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final claims = await ref
          .read(authRepositoryProvider)
          .reauthenticate(_password.text);
      ref.read(authControllerProvider.notifier).noteRenewedToken(claims);
      if (mounted) Navigator.of(context).pop(true);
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
    return AlertDialog(
      title: const Text('Продлить сеанс'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Введите свой пароль: сеанс продлится на срок клиники от этого '
              'момента. Открытый экран и введённое на нём не пропадут.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              autofocus: true,
              obscureText: true,
              enabled: !_busy,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Пароль',
                errorText: _error,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: const Text('Продлить'),
        ),
      ],
    );
  }
}
