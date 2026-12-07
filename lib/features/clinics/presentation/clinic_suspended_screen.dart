import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/cadmir_logo.dart';
import '../../../core/widgets/logout_progress.dart';
import '../../auth/application/auth_controller.dart';
import '../data/clinics_repository.dart';

/// Экран сотрудника приостановленной клиники (`clinics/{id}.active == false`).
///
/// Сюда уводит роутер, а правила закрывают данные клиники на сервере. Раньше
/// флаг `active` на доступ не влиял вовсе: диалог деактивации обещал, что
/// работа остановится, а сотрудники продолжали работать как ни в чём не
/// бывало.
///
/// Обратно роутер возвращает сам: документ клиники — живая подписка
/// (`currentClinicProvider` над `clinics/{id}.snapshots()`), а правила дают
/// сотруднику приостановленной клиники читать свой `clinics/{id}` (через
/// `staffOk()`, без проверки активности). Возобновление приходит снимком, и
/// роутер уводит отсюда без единого нажатия.
///
/// «Проверить снова» нужна на случай, когда подписка оборвалась ошибкой — это
/// видно строкой «Не удалось проверить состояние клиники». Слушатель Firestore
/// после ошибки не восстанавливается сам, и без кнопки до перезагрузки или
/// повторного входа экран так и не узнал бы о возобновлении: `invalidate`
/// подписывается заново. Не убирать кнопку и не заменять подписку разовым
/// чтением или опросом по таймеру.
class ClinicSuspendedScreen extends ConsumerWidget {
  const ClinicSuspendedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clinicAsync = ref.watch(currentClinicProvider);
    final name = (clinicAsync.valueOrNull?.name ?? '').trim();
    final checking = clinicAsync.isLoading;
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CadmirLogo(size: 56),
                  const SizedBox(height: 24),
                  const Icon(
                    Icons.pause_circle_outline,
                    size: 40,
                    color: AppColors.red,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Доступ клиники приостановлен',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (name.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '«$name»',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Обратитесь к владельцу платформы.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Данные клиники не удалены — после возобновления доступа '
                    'работа продолжится.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  // Проверка не удалась — так и говорим. Это не значит, что
                  // клиника снова работает, и не значит, что она закрыта
                  // навсегда: только то, что узнать сейчас не вышло.
                  if (clinicAsync.hasError && !checking) ...[
                    const SizedBox(height: 14),
                    Text(
                      'Не удалось проверить состояние клиники: '
                      '${friendlyError(clinicAsync.error)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AppColors.red,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 28),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      OutlinedButton.icon(
                        onPressed: checking
                            ? null
                            : () => ref.invalidate(currentClinicProvider),
                        icon: checking
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh, size: 18),
                        label: const Text('Проверить снова'),
                      ),
                      FilledButton.icon(
                        // Выход ждёт очередь записей до 5 с — окно
                        // «Выходим…» на это время (logout_progress.dart).
                        onPressed: () => runLogoutWithProgress(
                          context,
                          ref.read(authControllerProvider.notifier).logout,
                        ),
                        icon: const Icon(Icons.logout, size: 18),
                        label: const Text('Выйти'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
