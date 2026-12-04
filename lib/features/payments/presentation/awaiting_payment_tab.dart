/// Вкладка «К оплате» «Кассы» — посещения, ждущие оплаты, для отдельного
/// кассира (фаза 4б «Ибн Сина», K4).
///
/// ЗАЧЕМ. У «Ибн Сина» регистратор записывает, а деньги принимает кассир у
/// своего окна. Ждущие оплаты посещения были видны только в очереди
/// Регистратуры (и только за сегодня), а вчерашнее неоплаченное посещение
/// оплатить было неоткуда, кроме журнала. Здесь — список периода и
/// «Оплатить» тем же путём, что у Регистратуры
/// ([VisitPaymentController.charge]): те же строки, тот же пакет «платёж +
/// отметка», тот же чек, то же исключение «без смены», та же касса.
///
/// Вкладка есть только у клиник с `lab_reception` (решает экран «Кассы»
/// через `labReceptionEnabled`); у «Цадмир (основная)» «Касса» — прежняя.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../../core/auth/clinic_types.dart' show kModDebts;
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart' show currentClinicProvider;
import '../../reception/domain/reception_cash.dart'
    show visitLinkOfferText, visitNoSuffix, receptionPaymentRejectedText;
import '../../reception/domain/reception_pay_options.dart'
    show kVisitPartialPaymentEnabled, visitPartialPaymentAvailable;
import '../../visits/data/visit_repository.dart';
import '../../visits/domain/visit.dart';
import '../application/cash_providers.dart';
import '../application/visit_payment_controller.dart';
import '../data/awaiting_visits_repository.dart';
import '../data/payments_repository.dart';
import '../data/pending_payment_attempts.dart';
import 'payment_receipt_dialog.dart';
import 'pending_payments_banner.dart';
import 'visit_payment_dialog.dart';

/// Периоды вкладки (дней, включая сегодня) и подписи.
const Map<int, String> kAwaitingPeriods = <int, String>{
  1: 'Сегодня',
  3: '3 дня',
  7: 'Неделя',
  31: 'Месяц',
};

/// Слова об усечении выборки (см. [AwaitingVisitsPage.truncated]).
String awaitingTruncatedText(AwaitingVisitsPage p) =>
    'Прочитаны последние ${p.scanned} посещений периода — более ранние '
    'дни не проверены, и ждущие оплаты среди них могли не попасть в '
    'список. Сузьте период.';

/// Что сказать, когда ждущих оплаты в списке нет.
String awaitingEmptyText(AwaitingVisitsPage p, String period) => p.truncated
    ? 'Среди прочитанных посещений ждущих оплаты нет — но прочитаны не все '
          '(см. выше).'
    : 'Посещений, ждущих оплаты, за период «$period» нет.';

/// Можно ли сотруднику принимать оплату посещения: платёж И отметка
/// посещения (`payments.create` + `visits.update`) — как у Регистратуры.
bool canPayVisits(bool Function(String) can) =>
    can('payments.create') && can('visits.update');

class AwaitingPaymentTab extends ConsumerStatefulWidget {
  const AwaitingPaymentTab({super.key, this.withOptions = true});

  /// Скидка и разбивка в окне оплаты (K5). Вкладка есть только у клиник с
  /// `lab_reception`, поэтому по умолчанию — да.
  final bool withOptions;

  @override
  ConsumerState<AwaitingPaymentTab> createState() => _AwaitingPaymentTabState();
}

class _AwaitingPaymentTabState extends ConsumerState<AwaitingPaymentTab> {
  int _days = 1;

  /// Посещение, по которому идёт оплата (одна за раз — как слот
  /// Регистратуры: два окна оплаты сразу провели бы не тот платёж).
  String? _busyId;

  /// Оплаченные отсюда посещения — скрыты сразу, не дожидаясь перечитывания.
  final Set<String> _paid = <String>{};

  /// Ушедшие в очередь без связи: «Оплатить» у них выключена (повтор провёл
  /// бы деньги дважды).
  final Set<String> _queued = <String>{};

  /// Общий путь оплаты посещения (K3); незавершённые попытки — в хранилище
  /// рабочего места (K6): вкладка есть только у клиник с `lab_reception`.
  late final VisitPaymentController _controller = VisitPaymentController(
    newPaymentId: () => ref.read(paymentsRepositoryProvider).newPaymentId(),
    store: ref.read(pendingPaymentAttemptsStoreProvider),
    persist: () => true,
    clinicId: () => ClinicScope.current,
  );

  void _snack(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? AppColors.red : null,
      ),
    );
  }

  void _refresh() {
    ref.invalidate(awaitingVisitsProvider(_days));
    ref.invalidate(pendingVisitPaymentsProvider);
  }

  Future<void> _pay(Visit v) async {
    if (_busyId != null) {
      _snack('Дождитесь окончания оплаты другого посещения');
      return;
    }
    final plan = planVisitPayment(v, ref.read(cashAvailabilityProvider));
    if (plan.problem != null) {
      _snack(plan.problem!, error: true);
      return;
    }
    if (plan.cashClosed) {
      _snack(kAwaitingCashClosed, error: true);
      return;
    }
    setState(() => _busyId = v.id);
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      // Приём старого потока (до оплаты одним пакетом): деньги могли уже
      // взять — сначала спрашиваем сервер, как Регистратура.
      if (visitMayHavePaidPayment(v)) {
        final found = await container
            .read(visitRepositoryProvider)
            .findPaidPayments(v.id);
        if (!mounted) return;
        if (found.found) {
          await _link(v, found);
          return;
        }
      }
      if (!mounted) return;
      // Часть сейчас, остаток в долг (K2) — как у Регистратуры: строки
      // (вкладка есть только у них), «Долги» по документу клиники (не
      // «пока не знаем — да»: долг — это счёт) и карта пациента.
      final clinicDoc = ref.read(currentClinicProvider).valueOrNull;
      final choice = await askVisitPayChoice(
        context,
        ref,
        v,
        needsReason: plan.needsReason,
        withOptions: widget.withOptions,
        partialAllowed:
            widget.withOptions &&
            visitPartialPaymentAvailable(
              enabled: kVisitPartialPaymentEnabled,
              multi: widget.withOptions,
              debtsOn: clinicDoc?.has(kModDebts) ?? false,
              patientId: v.patientId,
            ),
      );
      if (choice == null || !mounted) return;
      final outcome = await _controller.charge(
        payments: container.read(paymentsRepositoryProvider),
        visit: v,
        choice: choice,
        onRejectedLater: (taken) => _rejectedLater(v, taken),
      );
      switch (outcome) {
        case VisitCharged(:final payment):
          container.read(lastPayMethodProvider.notifier).state = choice.method;
          if (mounted) setState(() => _paid.add(v.id));
          container.invalidate(awaitingVisitsProvider(_days));
          container.invalidate(todayVisitsProvider);
          container.invalidate(pendingVisitPaymentsProvider);
          if (mounted) {
            await showPaymentReceipt(context, payment, afterPayment: true);
          }
          // Часть посещения (K2): остаток — счётом в «Долгах»; сказать это
          // кассиру, а не только напечатать в чеке.
          _snack(
            'Оплата посещения${visitNoSuffix(v.queueNumber)} проведена: '
            '${formatMoney(payment.total.toString())}'
            '${payment.leftVisitDebt ? '. ${payment.note}' : ''}',
          );
        case VisitChargeQueued(:final error):
          container.read(lastPayMethodProvider.notifier).state = choice.method;
          if (mounted) setState(() => _queued.add(v.id));
          container.invalidate(pendingVisitPaymentsProvider);
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
              title: const Text('Оплата не подтверждена'),
              content: Text(error.toString()),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Понятно'),
                ),
              ],
            ),
          );
        case VisitChargeNoShift():
          _snack(kAwaitingCashClosed, error: true);
        case VisitChargeFailed(:final message):
          _snack(message, error: true);
      }
    } catch (e) {
      // Сбой окна или чтения уже после проведения — словами, а не молча.
      _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _link(Visit v, VisitPaidPayments found) async {
    final payment = found.toLink!;
    final ok = await confirmDialog(
      context,
      title: 'Оплата уже проведена',
      message: visitLinkOfferText(found),
      confirmLabel: 'Привязать оплату',
      danger: false,
    );
    if (!ok || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await container
          .read(visitRepositoryProvider)
          .linkExistingPayment(v, payment);
      _controller.finish(v.id);
      if (mounted) setState(() => _paid.add(v.id));
      container.invalidate(awaitingVisitsProvider(_days));
      _snack(
        'Посещение${visitNoSuffix(v.queueNumber)} отмечено оплаченным: '
        'привязана оплата ${formatMoney(payment.total.toString())}, деньги '
        'второй раз не брались.',
      );
    } on VisitException catch (e) {
      _snack(e.message, error: true);
    } catch (e) {
      _snack(friendlyError(e), error: true);
    }
  }

  /// Платёж из очереди сервер ПОЗЖЕ отклонил: деньги уже взяты.
  void _rejectedLater(Visit v, num taken) {
    if (!mounted) return;
    setState(() {
      _queued.remove(v.id);
      _paid.remove(v.id);
    });
    ref.invalidate(awaitingVisitsProvider(_days));
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Оплата не принята'),
        content: Text(
          receptionPaymentRejectedText(
            queueNumber: v.queueNumber,
            patientName: v.patientName,
            amount: taken,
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

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('visits.read') ?? false)) {
      // Без права читать посещения правила список не отдадут — говорим это,
      // а не показываем ошибку запроса.
      return const Padding(
        padding: EdgeInsets.all(24),
        child: _Note(
          'Посещения вашей роли не видны — список «К оплате» недоступен. '
          'Нужно право просмотра посещений.',
        ),
      );
    }
    final canPay = canPayVisits((p) => user?.can(p) ?? false);
    final cash = ref.watch(cashAvailabilityProvider);
    final plan = _cashPlan(cash);
    final page = ref.watch(awaitingVisitsProvider(_days));
    final period = kAwaitingPeriods[_days] ?? '';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PendingPaymentsBanner(onResolved: _refresh),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final e in kAwaitingPeriods.entries)
                            ChoiceChip(
                              key: Key('awaiting-period-${e.key}'),
                              label: Text(e.value),
                              selected: _days == e.key,
                              onSelected: (_) => setState(() => _days = e.key),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Обновить',
                      icon: const Icon(Icons.refresh, size: 20),
                      onPressed: _refresh,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (!canPay)
                  const _Note(
                    'Принимать оплату может сотрудник с правами на платёж и '
                    'на отметку посещения — у вашей роли их нет.',
                  )
                else if (plan == _CashPlan.closed)
                  const _Note(kAwaitingCashClosed)
                else if (plan == _CashPlan.override)
                  const _Note(
                    'Касса закрыта — оплата пройдёт как исключение «без '
                    'смены» с причиной.',
                  ),
                page.when(
                  skipLoadingOnReload: true,
                  loading: () => const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  // Причина — словами (friendlyError), а не текст исключения
                  // SDK: кассир у окна читает её, а не разработчик.
                  error: (e, _) => _Note(
                    'Список не загрузился: ${friendlyError(e)}. Ждущих '
                    'оплаты это НЕ ноль — нажмите «Обновить».',
                    error: true,
                  ),
                  data: (p) => _list(p, period, canPay: canPay, plan: plan),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _list(
    AwaitingVisitsPage p,
    String period, {
    required bool canPay,
    required _CashPlan plan,
  }) {
    final shown = [
      for (final v in p.visits)
        if (!_paid.contains(v.id)) v,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (p.truncated)
          _Note(awaitingTruncatedText(p), key: const Key('awaiting-truncated')),
        if (p.fromCache)
          const _Note(
            'Нет связи — список из памяти устройства: посещение, оплаченное '
            'на другом месте, может ещё значиться здесь.',
          ),
        if (p.unreadable > 0)
          _Note(
            'Не читается посещений: ${p.unreadable} — их в списке нет.',
            error: true,
          ),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              awaitingEmptyText(p, period),
              key: const Key('awaiting-empty'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
          ),
        for (final v in shown)
          _AwaitingTile(
            visit: v,
            busy: _busyId == v.id,
            queued: _queued.contains(v.id),
            onPay: canPay && plan != _CashPlan.closed && !_queued.contains(v.id)
                ? () => _pay(v)
                : null,
            overrideMode: plan == _CashPlan.override,
          ),
      ],
    );
  }
}

/// Почему в «К оплате» нет кнопки «Оплатить».
const String kAwaitingCashClosed =
    'Касса закрыта — откройте смену на вкладке «Касса», чтобы принимать '
    'оплату. Посещения ждут в списке.';

enum _CashPlan { open, override, closed }

/// Касса для вкладки: открыта / только исключением / закрыта.
_CashPlan _cashPlan(CashAvailability cash) {
  if (cash.blocksMoney) return _CashPlan.closed;
  if (cash.requiresOverrideReason) return _CashPlan.override;
  return _CashPlan.open;
}

class _Note extends StatelessWidget {
  const _Note(this.text, {super.key, this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: error ? AppColors.redBg : AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          color: error ? AppColors.red : AppColors.amber,
        ),
      ),
    ),
  );
}

class _AwaitingTile extends StatelessWidget {
  const _AwaitingTile({
    required this.visit,
    required this.busy,
    required this.queued,
    required this.onPay,
    required this.overrideMode,
  });

  final Visit visit;
  final bool busy;
  final bool queued;
  final VoidCallback? onPay;
  final bool overrideMode;

  @override
  Widget build(BuildContext context) {
    final v = visit;
    final price = formatMoney((v.servicePrice ?? 0).toString());
    final d = v.day.split('-');
    final day = d.length == 3 ? '${d[2]}.${d[1]}.${d[0]}' : v.day;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: Key('awaiting-visit-${v.id}'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              v.patientName,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (v.queueNumber > 0) 'Талон № ${v.queueNumber}',
                day,
                '№ карты ${v.mrn}',
              ].join('  ·  '),
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            const SizedBox(height: 6),
            Text(
              '${v.hasItems ? (v.serviceLabel ?? 'услуги не указаны') : (v.serviceName ?? 'Приём')} · $price',
              style: const TextStyle(fontSize: 13, color: AppColors.ink),
            ),
            for (final line in v.serviceLines)
              Text(
                line,
                style: const TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            if (queued)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Оплата отправлена без связи и ждёт сервера — повторно НЕ '
                  'проводить.',
                  style: TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ),
            if (onPay != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  key: Key('awaiting-pay-${v.id}'),
                  onPressed: busy ? null : onPay,
                  icon: const Icon(Icons.payments_outlined, size: 17),
                  label: Text(
                    overrideMode
                        ? 'Оплатить исключением · $price'
                        : 'Оплатить · $price',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
