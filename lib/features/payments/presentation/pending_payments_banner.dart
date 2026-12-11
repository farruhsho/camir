/// Незавершённые оплаты посещений этого рабочего места — словами и с
/// «Проверить» (фаза 4б «Ибн Сина», K6).
///
/// ЗАЧЕМ. Оплата, отправленная без ответа сервера, лежит в очереди SDK, а
/// её id — в хранилище (`PendingPaymentAttemptsStore`). После перезагрузки
/// страницы кассир не знал, что такая оплата была: экран молчал, и он
/// принимал деньги второй раз. Теперь при открытии «К оплате» (и
/// Регистратуры клиники с `lab_reception`) такие оплаты перечислены, а
/// «Проверить» спрашивает СЕРВЕР: «проведена» (и запись уходит), «не дошла»
/// (оплатить заново — тем же id, второго платежа не будет), «нет связи».
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/theme/app_colors.dart';
import '../data/payments_repository.dart';
import '../data/pending_payment_attempts.dart';
import 'cash_dialogs.dart' show CashNote, CashTone;

/// Незавершённые попытки клиники сессии (autoDispose: читается при
/// открытии экрана).
final pendingVisitPaymentsProvider =
    FutureProvider.autoDispose<PendingAttemptsLoad>((ref) {
      final clinic = ClinicScope.current;
      if (clinic == null || clinic.isEmpty) {
        return const PendingAttemptsLoad(<PendingVisitPayment>[]);
      }
      return ref.watch(pendingPaymentAttemptsStoreProvider).load(clinic);
    });

/// Список незавершённых оплат с «Проверить». Пусто — ничего не рисует.
///
/// [onResolved] — оплата оказалась проведённой (вызывающий перечитывает
/// свой список «к оплате»).
class PendingPaymentsBanner extends ConsumerStatefulWidget {
  const PendingPaymentsBanner({super.key, this.onResolved});

  final VoidCallback? onResolved;

  @override
  ConsumerState<PendingPaymentsBanner> createState() =>
      _PendingPaymentsBannerState();
}

class _PendingPaymentsBannerState extends ConsumerState<PendingPaymentsBanner> {
  final Map<String, PendingCheck> _results = <String, PendingCheck>{};
  final Set<String> _checking = <String>{};

  Future<void> _check(PendingVisitPayment p) async {
    if (_checking.contains(p.visitId)) return;
    setState(() => _checking.add(p.visitId));
    final payments = ref.read(paymentsRepositoryProvider);
    final store = ref.read(pendingPaymentAttemptsStoreProvider);
    final r = await checkPendingVisitPayment(
      p,
      (id) => payments.byId(id, fromServer: true),
    );
    if (r.status == PendingCheckStatus.landed) {
      await store.remove(p.clinicId, p.visitId);
    }
    if (!mounted) return;
    setState(() {
      _checking.remove(p.visitId);
      _results[p.visitId] = r;
    });
    if (r.status == PendingCheckStatus.landed) widget.onResolved?.call();
  }

  Future<void> _forget(PendingVisitPayment p) async {
    await ref
        .read(pendingPaymentAttemptsStoreProvider)
        .remove(p.clinicId, p.visitId);
    if (!mounted) return;
    setState(() => _results.remove(p.visitId));
    ref.invalidate(pendingVisitPaymentsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final load = ref.watch(pendingVisitPaymentsProvider).valueOrNull;
    if (load == null) return const SizedBox.shrink();
    if (load.failed) {
      return const Padding(
        padding: EdgeInsets.only(bottom: 12),
        child: CashNote(
          key: Key('pending-payments-unknown'),
          tone: CashTone.warning,
          text:
              'Список оплат, не подтверждённых сервером, на этом компьютере '
              'не прочитался — неизвестно, были ли такие. Если оплата '
              'уходила без связи, проверьте посещение в «К оплате» или в '
              'кассе, прежде чем брать деньги снова.',
        ),
      );
    }
    if (load.items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        key: const Key('pending-payments'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Оплаты, отправленные без ответа сервера: ${load.items.length}',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.amber,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Эти оплаты уходили с этого компьютера, но подтверждения '
              'сервера не было. Прежде чем брать деньги снова, нажмите '
              '«Проверить».',
              style: TextStyle(fontSize: 12.5, color: AppColors.ink),
            ),
            if (load.unreadable > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Не читается записей: ${load.unreadable} — их проверить '
                  'нельзя.',
                  style: const TextStyle(fontSize: 12, color: AppColors.red),
                ),
              ),
            for (final p in load.items) _row(p),
          ],
        ),
      ),
    );
  }

  Widget _row(PendingVisitPayment p) {
    final r = _results[p.visitId];
    final busy = _checking.contains(p.visitId);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p.label,
                  style: const TextStyle(fontSize: 13, color: AppColors.ink),
                ),
              ),
              if (r?.status != PendingCheckStatus.landed)
                TextButton(
                  key: Key('pending-check-${p.visitId}'),
                  onPressed: busy ? null : () => _check(p),
                  child: busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Проверить'),
                ),
              if (r?.status == PendingCheckStatus.notLanded)
                TextButton(
                  key: Key('pending-forget-${p.visitId}'),
                  onPressed: () => _forget(p),
                  child: const Text('Убрать'),
                ),
            ],
          ),
          if (r != null)
            Text(
              r.textFor(p),
              key: Key('pending-result-${p.visitId}'),
              style: TextStyle(
                fontSize: 12.5,
                color: r.status == PendingCheckStatus.landed
                    ? AppColors.green
                    : AppColors.amber,
              ),
            ),
        ],
      ),
    );
  }
}
