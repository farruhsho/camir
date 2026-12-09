import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/platform_med_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../auth/application/auth_controller.dart';
import '../../staff/data/staff_repository.dart';
import '../data/clinic_settings_repository.dart';

/// Блок «Доступ владельца платформы к медданным» в «Настройках клиники»
/// (фаза 5ж, ТЗ 5.11).
///
/// У супер-админа САМОЙ клиники: состояние «закрыт / открыт до ДД.ММ ЧЧ:ММ»
/// и кнопки «Открыть на 24 часа», «На 7 дней», «Закрыть»; каждое нажатие —
/// запись настроек одной транзакцией с записью журнала клиники. У
/// остальных (владелец платформы, держатель права на настройки) — только
/// состояние и кто его меняет: правила запишут разрешение только от
/// супер-админа самой клиники.

/// Честная граница меры — под кнопками (ТЗ 0, «Чего правила не могут»).
const String kPlatformMedHonestNote =
    'Это мера с журналом, а не стена. Владелец платформы — владелец проекта '
    'Firebase: через консоль Firebase он читает данные без этого '
    'разрешения, и приложение этого не видит. Если он заведёт себе учётную '
    'запись в клинике или повысит сотрудника до супер-админа, это будет в '
    'журнале клиники и полосой в «Сотрудниках» — пока у клиники включён '
    'модуль «Журнал изменений» (его включает и выключает владелец '
    'платформы).';

/// Что доступ открыт и до какого срока — пишется в журнал клиники.
const String kPlatformMedGrantNote =
    'Пока доступ открыт, владелец платформы в приложении видит карты, '
    'приёмы, анализы, счета и весь журнал клиники. Каждое открытие и '
    'закрытие записывается в журнал клиники. Срок — не дольше 31 дня; по '
    'его окончании доступ закрывается сам.';

/// Владелец платформы — сотрудник этой клиники: для него она домашняя.
const String kPlatformMedHomeNote =
    'Владелец платформы — сотрудник этой клиники: её медданные он видит как '
    'сотрудник, и это разрешение на него не действует.';

class PlatformMedAccessCard extends ConsumerStatefulWidget {
  const PlatformMedAccessCard({super.key, required this.clinicId});

  final String clinicId;

  @override
  ConsumerState<PlatformMedAccessCard> createState() =>
      _PlatformMedAccessCardState();
}

class _PlatformMedAccessCardState extends ConsumerState<PlatformMedAccessCard> {
  bool _busy = false;
  String? _error;
  Timer? _expiry;

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  /// Перерисовать в момент истечения срока: «открыт до …» не должно
  /// висеть после срока.
  void _armExpiry(DateTime? until, DateTime now) {
    _expiry?.cancel();
    _expiry = null;
    if (until == null || !now.isBefore(until)) return;
    var wait = until.difference(now) + const Duration(seconds: 1);
    if (wait > const Duration(days: 1)) wait = const Duration(days: 1);
    _expiry = Timer(wait, () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _set(DateTime? until) async {
    if (until != null) {
      final ok = await confirmDialog(
        context,
        title: 'Открыть доступ к медданным?',
        message:
            'Владелец платформы сможет видеть медданные клиники до '
            '${platformMedFmt(until)}. $kPlatformMedGrantNote',
        confirmLabel: 'Открыть',
        danger: false,
      );
      if (!ok || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final wrote = await ref
          .read(clinicSettingsRepositoryProvider)
          .setPlatformMedGrant(clinicId: widget.clinicId, until: until);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !wrote
                ? 'Доступ уже закрыт — ничего не записано'
                : until == null
                ? 'Доступ владельца платформы к медданным закрыт; запись — в '
                      'журнале клиники'
                : 'Доступ открыт до ${platformMedFmt(until)}; запись — в '
                      'журнале клиники',
          ),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final saved = ref.watch(clinicSettingsProvider).valueOrNull;
    final until = saved?.clinicId == widget.clinicId
        ? saved?.platformMedicalReadUntil
        : null;
    final now = platformMedNow();
    _armExpiry(until, now);
    final open = until != null && now.isBefore(until);
    final canGrant = platformMedGrantAllowed(
      isSuperuser: user?.isSuperuser ?? false,
      isPlatformAdmin: user?.isPlatformAdmin ?? false,
      clinicId: widget.clinicId,
      homeClinic: ClinicScope.homeClinic,
    );
    final isOwner = user?.isPlatformAdmin ?? false;
    final ownerHome = isOwner && widget.clinicId == ClinicScope.homeClinic;
    // Владелец платформы среди сотрудников этой клиники — для него она
    // домашняя, разрешение его не касается (правила: sameClinic()).
    final ownerIsStaff =
        canGrant &&
        (ref
                .watch(staffListProvider)
                .valueOrNull
                ?.any((s) => s.isPlatformAdmin && !s.disabled) ??
            false);

    final String who;
    if (canGrant) {
      who = '';
    } else if (ownerHome) {
      who =
          'Это ваша домашняя клиника: её медданные вы видите как сотрудник, '
          'разрешение не требуется.';
    } else if (isOwner) {
      who =
          'Открывает и закрывает супер-админ клиники — вы как владелец '
          'платформы разрешение себе выдать не можете.';
    } else {
      who = 'Меняет только супер-админ клиники.';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                open ? Icons.lock_open : Icons.lock_outline,
                size: 18,
                color: open ? AppColors.amber : AppColors.sub,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  platformMedStatusText(until, now),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              ),
            ],
          ),
          if (ownerIsStaff) ...[
            const SizedBox(height: 6),
            const Text(
              kPlatformMedHomeNote,
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
          if (who.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              who,
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
          if (canGrant) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in kPlatformMedGrantPresets)
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _set(platformMedNow().add(p.duration)),
                    child: Text(p.label),
                  ),
                FilledButton.tonal(
                  onPressed: _busy || !open ? null : () => _set(null),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              kPlatformMedGrantNote,
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
          const SizedBox(height: 6),
          const Text(
            kPlatformMedHonestNote,
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: AppColors.red)),
          ],
        ],
      ),
    );
  }
}
