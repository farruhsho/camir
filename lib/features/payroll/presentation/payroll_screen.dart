import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../payments/domain/payment.dart';
import '../data/payroll_repository.dart';
import '../domain/doctor_payout.dart';

String _som(num v) => formatMoney(v.toString());

/// Выработка специалистов и начисление процента.
///
/// Начисление за период делается ОДИН РАЗ: идентификатор документа собран из
/// клиники, специалиста и периода, поэтому повторно заплатить за тот же месяц
/// нельзя даже при двойном нажатии или параллельной работе двух директоров.
class PayrollScreen extends ConsumerStatefulWidget {
  const PayrollScreen({super.key});

  @override
  ConsumerState<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends ConsumerState<PayrollScreen> {
  // Месяц, а не произвольный период: процент считают помесячно, и свободный
  // диапазон только провоцировал бы начислить за пересекающиеся отрезки.
  late DateRange _range = DateRange.month(DateTime.now());

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('dashboard.view') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Выработка и процент')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен руководителю.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final data = ref.watch(payrollProvider(_range));
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Выработка и процент'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(payrollProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<PayrollPeriod>(
          value: data,
          onRetry: () => ref.invalidate(payrollProvider(_range)),
          builder: (p) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _monthBar(p),
                      const SizedBox(height: 16),
                      // Неполнота данных — ДО цифр: по этому экрану
                      // необратимо начисляют деньги.
                      if (p.truncated)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.redBg,
                              borderRadius: BorderRadius.circular(
                                AppColors.rField,
                              ),
                            ),
                            child: const Text(
                              'Платежей за период больше, чем удалось '
                              'прочитать — выработка ЗАНИЖЕНА. Начисление '
                              'заблокировано: сузьте период и начислите '
                              'по частям.',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.red,
                              ),
                            ),
                          ),
                        ),
                      if (p.earnings.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text(
                              // Пустой экран читался как «специалисты ничего
                              // не принесли». На деле исполнитель просто не
                              // указан — это другое, и сумма называется.
                              p.unassignedRevenue > 0
                                  ? 'Ни у одной услуги периода не указан '
                                        'исполнитель. Выручка за период — '
                                        '${_som(p.unassignedRevenue)} '
                                        '(чеков: ${p.unassignedChecks}), но '
                                        'кому её зачесть, система не знает. '
                                        'Специалист выбирается при оплате.'
                                  : 'За период нет услуг с указанным '
                                        'исполнителем.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: AppColors.sub),
                            ),
                          ),
                        )
                      else
                        for (final e in p.earnings)
                          _row(e, p.runs[e.performerId]),
                      if (p.unassignedRevenue > 0 && p.earnings.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.amberBg,
                              borderRadius: BorderRadius.circular(
                                AppColors.rField,
                              ),
                            ),
                            child: Text(
                              'Без исполнителя: '
                              '${_som(p.unassignedRevenue)} в '
                              '${p.unassignedChecks} чеках. Эта выручка '
                              'никому не зачтена — при оплате специалист не '
                              'был выбран, и суммы выше её НЕ включают.',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.amber,
                              ),
                            ),
                          ),
                        ),
                      if (p.withoutRate > 0) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.amberBg,
                            borderRadius: BorderRadius.circular(
                              AppColors.rField,
                            ),
                          ),
                          child: Text(
                            'У ${p.withoutRate} специалистов не задана ставка '
                            'процента — их выработка видна, но начисление не '
                            'считается. Ставка задаётся в разделе «Сотрудники». '
                            'Ноль там означает оклад, отсутствие — «не решили».',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.amber,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _monthBar(PayrollPeriod p) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left),
              onPressed: () => setState(() => _range = _shift(-1)),
            ),
            Expanded(
              child: Text(
                _range.label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right),
              onPressed: () => setState(() => _range = _shift(1)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Pill(label: 'Выработка: ${_som(p.totalRevenue)}'),
            Pill(label: 'К начислению: ${_som(p.totalAccrued)}'),
          ],
        ),
      ],
    ),
  );

  DateRange _shift(int months) {
    final base = DateTime(_range.from.year, _range.from.month + months, 1);
    return DateRange.month(base);
  }

  Widget _row(PerformerEarnings e, PayoutRun? run) {
    final accrued = e.accrued;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.performerName,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Pill(label: 'выработка ${_som(e.revenue)}'),
                      Pill(label: 'услуг ${e.itemsCount}'),
                      if (e.hasRate)
                        Pill(label: 'ставка ${e.percent}%')
                      else
                        const StatusBadge(
                          'ставка не задана',
                          kind: BadgeKind.warning,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  // Прочерк, а не ноль: без ставки начисления НЕ существует,
                  // и ноль читался бы как «посчитали и вышло ничего».
                  accrued == null ? '—' : _som(accrued),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                if (run != null) ...[
                  StatusBadge(
                    run.isPaid ? 'выплачено' : 'начислено, не выплачено',
                    kind: run.isPaid ? BadgeKind.success : BadgeKind.warning,
                  ),
                  // Без этой кнопки «начислено, не выплачено» было тупиком:
                  // повторить начисление нельзя (идентификатор занят), а
                  // довести выплату было нечем.
                  if (!run.isPaid) ...[
                    const SizedBox(height: 6),
                    FilledButton(
                      onPressed: () => _payExisting(run),
                      child: const Text('Выплатить'),
                    ),
                  ],
                ] else if (e.hasRate && (accrued ?? 0) > 0)
                  FilledButton(
                    onPressed: () => _pay(e),
                    child: const Text('Начислить'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _payExisting(PayoutRun run) async {
    final ok = await confirmDialog(
      context,
      title: 'Выплатить ${_som(run.amount)}?',
      message:
          '${run.performerName}: сумма уйдёт расходом из кассы. Если расход по '
          'этому начислению уже записан, второй не создастся — поставится '
          'только отметка «выплачено».',
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(payrollRepositoryProvider)
          .payExisting(run, method: kPayCash);
      ref.invalidate(payrollProvider(_range));
      messenger.showSnackBar(
        const SnackBar(content: Text('Выплата проведена')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _pay(PerformerEarnings e) async {
    final amount = e.accrued ?? 0;
    final ok = await confirmDialog(
      context,
      title: 'Начислить ${_som(amount)}?',
      message:
          '${e.performerName}, ${e.percent}% от выработки '
          '${_som(e.revenue)} за ${_range.label}.\n\n'
          'Сумма уйдёт расходом из кассы. Начисление за этот период делается '
          'один раз — переиграть его будет нельзя.',
      confirmLabel: 'Начислить',
      danger: false,
    );
    if (!ok || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(payrollRepositoryProvider)
          .accrueAndPay(
            earnings: e,
            range: _range,
            method: kPayCash,
            // Признак неполноты передаём явно: репозиторий откажет в
            // начислении, а не предупредит. Выплата необратима — она сразу
            // пишет расход кассы, и доплатить разницу потом никто не вспомнит.
            truncated:
                ref.read(payrollProvider(_range)).valueOrNull?.truncated ??
                false,
          );
      ref.invalidate(payrollProvider(_range));
      messenger.showSnackBar(
        SnackBar(content: Text('Начислено ${_som(amount)}')),
      );
    } catch (err) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(err)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}
