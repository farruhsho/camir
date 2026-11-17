import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/constants/period_scan.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../data/invoices_repository.dart';
import '../data/payments_repository.dart';
import '../domain/invoice.dart';
import '../domain/payment.dart';

String _som(num v) => formatMoney(v.toString());

/// Задолженности — незакрытые счета.
///
/// Порядок в списке: САМЫЕ СТАРЫЕ сверху, а не самые крупные. Чем дольше висит
/// долг, тем меньше шансов его вернуть, поэтому разбирать надо с хвоста; список
/// по убыванию суммы выглядел бы внушительнее, но работать по нему бесполезно.
class DebtsScreen extends ConsumerWidget {
  const DebtsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    // Модуль проверяем здесь же, а не только в роутере: экран, открытый без
    // «Долгов», запросил бы счета, правила отказали бы, и человек увидел бы
    // ошибку загрузки вместо простого «не подключено».
    final message = !ref.watch(moduleOnProvider(kModDebts))
        ? 'Раздел «Долги» у клиники не подключён.'
        : !(user?.can('payments.read') ?? false)
        ? 'Недостаточно прав.'
        : null;
    if (message != null) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Задолженности')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final canTake = user?.can('payments.create') ?? false;
    // Аннулирование долга — не то же, что приём оплаты. Экономически это
    // скидка сто процентов, и право для этого в проекте уже есть. Пока обе
    // кнопки стояли под одним флагом, любой кассир мог списать
    // задолженность пациента.
    final canForgive = user?.can('payments.discount') ?? false;
    final debts = ref.watch(debtsProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Задолженности'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(debtsProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<DebtsReport>(
          value: debts,
          onRetry: () => ref.invalidate(debtsProvider),
          builder: (report) {
            final items = report.items;
            final gaps = _gapsOf(report);
            if (items.isEmpty) {
              // «Задолженностей нет» — утверждение о всей кассе. Раньше оно
              // звучало и тогда, когда выборка упёрлась в потолок или пришла
              // из кэша без связи.
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Text(
                    gaps.isEmpty
                        ? 'Задолженностей нет.'
                        : 'Среди проверенных счетов долгов нет — но проверены '
                              'не все.\n${gaps.join('\n')}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: gaps.isEmpty ? AppColors.sub : AppColors.amber,
                    ),
                  ),
                ),
              );
            }
            final total = items.fold<num>(0, (s, b) => s + b.due);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AppCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      // Неполная выборка даёт нижнюю границу,
                                      // а не итог: так и подписываем.
                                      gaps.isEmpty
                                          ? 'Всего должны'
                                          : 'Всего должны — не меньше',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    _som(total),
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.red,
                                    ),
                                  ),
                                ],
                              ),
                              for (final g in gaps) ...[
                                const SizedBox(height: 6),
                                Text(
                                  g,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.amber,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        for (final b in items)
                          _DebtTile(
                            balance: b,
                            canTake: canTake,
                            canForgive: canForgive,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DebtTile extends ConsumerWidget {
  const _DebtTile({
    required this.balance,
    required this.canTake,
    required this.canForgive,
  });

  final InvoiceBalance balance;
  final bool canTake;

  /// Право списать долг. Отдельно от [canTake]: принять деньги и простить
  /// их — разные решения, и второе ближе к скидке, чем к оплате.
  final bool canForgive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inv = balance.invoice;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        inv.patientName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      if (balance.reopenedByRefund) ...[
                        const SizedBox(height: 2),
                        // Без этой строки кассир видит «оплаченный» счёт в
                        // списке долгов, решает, что система сбоит, и
                        // принимает оплату второй раз.
                        const Text(
                          'Счёт был закрыт оплатой, но платёж вернули — '
                          'услуга снова не оплачена',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.amber,
                          ),
                        ),
                      ],
                      const SizedBox(height: 2),
                      Text(
                        inv.itemsSummary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (inv.mrn != null) Pill(label: '№ ${inv.mrn}'),
                          Pill(label: 'счёт от ${_dmy(inv.day)}'),
                          Pill(label: 'оплачено ${_som(balance.paid)}'),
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
                      _som(balance.due),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: AppColors.red,
                      ),
                    ),
                    Text(
                      'из ${_som(inv.total)}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.sub,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: balance.paidShare,
                minHeight: 5,
                backgroundColor: AppColors.line2,
              ),
            ),
            if (canTake) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (balance.untouched && canForgive)
                    TextButton(
                      onPressed: () => _cancel(context, ref),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.red,
                      ),
                      child: const Text('Аннулировать'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _takePayment(context, ref),
                    icon: const Icon(Icons.payments_outlined, size: 18),
                    label: const Text('Принять оплату'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _takePayment(BuildContext context, WidgetRef ref) async {
    // Начальный способ — последний принятый в этой сессии: кассир, который
    // весь день берёт картой, иначе каждый раз переключал бы «Наличные», а
    // пропустив — проводил бы карту наличными, и касса не сходилась.
    // Контроллер берём ДО ожиданий: после оплаты плитка может исчезнуть из
    // списка, и обращение к её ref было бы ошибкой.
    final lastMethod = ref.read(lastPayMethodProvider.notifier);
    final result = await showDialog<({num amount, String method})>(
      context: context,
      builder: (_) =>
          _TakePaymentDialog(balance: balance, initialMethod: lastMethod.state),
    );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Остаток перечитываем ПЕРЕД проведением: пока диалог был открыт,
      // коллега на другом рабочем месте мог принять часть долга.
      final fresh = await ref
          .read(invoicesRepositoryProvider)
          .balanceOf(balance.invoice.id);
      final error = validateInvoicePayment(
        balance: fresh,
        amount: result.amount,
      );
      if (error != null) throw PaymentException(error);

      await ref
          .read(paymentsRepositoryProvider)
          .create(
            patientId: fresh.invoice.patientId,
            patientName: fresh.invoice.patientName,
            mrn: fresh.invoice.mrn,
            // Строка чека без ссылки на прайс: разложить частичную оплату по
            // услугам нечем, и отчёт честно покажет её в «не разложено».
            items: [
              PaymentItem(
                service: 'Оплата по счёту от ${_dmy(fresh.invoice.day)}',
                price: result.amount,
              ),
            ],
            method: result.method,
            invoiceId: fresh.invoice.id,
          );
      // Запоминаем способ только после проведения: отменённая или
      // упавшая оплата не должна менять выбор по умолчанию.
      lastMethod.state = result.method;
      await ref.read(invoicesRepositoryProvider).settleIfPaid(fresh.invoice.id);
      ref.invalidate(debtsProvider);
      ref.invalidate(todayPaymentsProvider);
      messenger.showSnackBar(
        SnackBar(content: Text('Принято ${_som(result.amount)}')),
      );
    } on WriteNotConfirmed catch (e) {
      // Диалог, а не всплывашка: текст длинный, и главное в нём — «не
      // проводите повторно». Всплывашка уедет раньше, чем её прочтут, и
      // кассир нажмёт «Принять» второй раз.
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Оплата не подтверждена'),
          content: Text(e.toString()),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Понятно'),
            ),
          ],
        ),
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

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Аннулировать счёт?'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Счёт перестанет числиться долгом. Причина останется в '
                'журнале — счёт это обязательство пациента, и снять его молча '
                'нельзя.',
                style: TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 160,
                decoration: const InputDecoration(
                  labelText: 'Причина',
                  hintText: 'ошибка оформления, пациент отказался…',
                  isDense: true,
                  counterText: '',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Аннулировать'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.isEmpty || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(invoicesRepositoryProvider)
          .cancel(balance.invoice.id, reason: reason);
      ref.invalidate(debtsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Счёт аннулирован')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }
}

/// Приём части долга: сумма и способ оплаты.
class _TakePaymentDialog extends StatefulWidget {
  const _TakePaymentDialog({
    required this.balance,
    required this.initialMethod,
  });

  final InvoiceBalance balance;

  /// Способ, выбранный при открытии, — последний из этой сессии.
  final String initialMethod;

  @override
  State<_TakePaymentDialog> createState() => _TakePaymentDialogState();
}

class _TakePaymentDialogState extends State<_TakePaymentDialog> {
  late final _amount = TextEditingController(
    // По умолчанию — весь остаток: чаще всего долг гасят целиком.
    text: widget.balance.due.toString(),
  );
  late String _method = kPayMethods.contains(widget.initialMethod)
      ? widget.initialMethod
      : kPayCash;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  num get _value => num.tryParse(_amount.text.trim().replaceAll(',', '.')) ?? 0;

  @override
  Widget build(BuildContext context) {
    final error = validateInvoicePayment(
      balance: widget.balance,
      amount: _value,
    );
    return AlertDialog(
      title: const Text('Оплата по счёту'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.balance.invoice.patientName} · '
              'остаток ${_som(widget.balance.due)}',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Сумма, сом',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            // Кнопки в ряд вместо выпадающего списка: одно нажатие, и
            // выбранный способ виден сразу, а не прячется в свёрнутом поле.
            PayMethodSelector(
              value: _method,
              onChanged: (v) => setState(() => _method = v),
            ),
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(
                error,
                style: const TextStyle(fontSize: 12, color: AppColors.red),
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
        FilledButton(
          onPressed: error != null
              ? null
              : () => Navigator.pop(context, (amount: _value, method: _method)),
          child: const Text('Принять'),
        ),
      ],
    );
  }
}

/// Чего экран долгов не увидел — по строке на причину; пусто, если выборка
/// полная.
///
/// Каждая строка говорит, что именно не проверено и что делать: без этого
/// кассир читает неполный список как полный и отпускает должника.
List<String> _gapsOf(DebtsReport r) => <String>[
  if (r.fromCache)
    'Нет связи с сервером — показано то, что сохранено на этом устройстве. '
        'Нажмите «Обновить», когда связь вернётся.',
  if (r.openTruncated)
    'Неоплаченных счетов больше $kPeriodScanCeiling — экран загрузил не все, '
        'список и сумма неполные.',
  if (r.refundsTruncated)
    'Возвратов больше $kPeriodScanCeiling — проверены только последние; '
        'долги после более старых возвратов здесь не видны.',
];

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
