import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/orders_repository.dart';
import '../domain/lab_order.dart';

/// Экран «Назначения» — рабочий список исследований.
///
/// Отвечает на вопросы, которых система раньше не понимала вообще: что
/// назначено, но не оплачено; что оплачено, но не выполнено; сколько
/// исследований в работе прямо сейчас. До появления заказов запись в `analyses`
/// была одновременно назначением и результатом, а «Результат ожидается»
/// вычислялось из пустого поля.
class OrdersScreen extends ConsumerStatefulWidget {
  const OrdersScreen({super.key});

  @override
  ConsumerState<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends ConsumerState<OrdersScreen> {
  /// Фильтр по статусу; `null` — все открытые.
  String? _status;
  String? _busyId;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('orders.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Назначения')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к назначениям.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final canWrite = user?.can('orders.write') ?? false;
    final orders = ref.watch(openOrdersProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Назначения'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(openOrdersProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<List<LabOrder>>(
          value: orders,
          onRetry: () => ref.invalidate(openOrdersProvider),
          builder: (all) {
            final counts = <String, int>{};
            for (final o in all) {
              counts[o.status] = (counts[o.status] ?? 0) + 1;
            }
            final items = _status == null
                ? all
                : all.where((o) => o.status == _status).toList();

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _summary(all, counts),
                        const SizedBox(height: 12),
                        _filters(counts, all.length),
                        const SizedBox(height: 16),
                        if (items.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Открытых назначений нет.',
                                style: TextStyle(color: AppColors.sub),
                              ),
                            ),
                          )
                        else
                          for (final o in items) _tile(o, canWrite: canWrite),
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

  Widget _summary(List<LabOrder> all, Map<String, int> counts) {
    final awaitingPayment = counts[kOrderOrdered] ?? 0;
    final cito = all.where((o) => o.isCito).length;
    return AppCard(
      child: Row(
        children: [
          const Icon(
            Icons.assignment_outlined,
            size: 22,
            color: AppColors.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Открытых назначений: ${all.length}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  // «Ждут оплаты» — это деньги, которые ещё не в кассе:
                  // назначено, но пациент не дошёл до кассира.
                  'Ждут оплаты: $awaitingPayment'
                  '${cito > 0 ? ' · срочных: $cito' : ''}',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filters(Map<String, int> counts, int total) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      ChoiceChip(
        label: Text('Все · $total'),
        selected: _status == null,
        onSelected: (_) => setState(() => _status = null),
      ),
      for (final st in <String>[kOrderOrdered, kOrderPaid, kOrderInProgress])
        if ((counts[st] ?? 0) > 0)
          ChoiceChip(
            label: Text('${kOrderStatusLabels[st]} · ${counts[st]}'),
            selected: _status == st,
            onSelected: (_) =>
                setState(() => _status = _status == st ? null : st),
          ),
    ],
  );

  Widget _tile(LabOrder o, {required bool canWrite}) {
    final busy = _busyId == o.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                InitialsAvatar(_initials(o.patientName), size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        o.patientName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        o.analysisTypeName,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                  ),
                ),
                if (o.isCito) const StatusBadge('CITO', kind: BadgeKind.danger),
                const SizedBox(width: 6),
                StatusBadge(o.statusLabel, kind: o.statusKind),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (o.mrn != null) Pill(label: '№ ${o.mrn}'),
                Pill(label: o.kindLabel),
                Pill(label: 'назначено ${_dmy(o.day)}'),
                if (o.orderedByName != null) Pill(label: o.orderedByName!),
              ],
            ),
            if (canWrite) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (o.canMoveTo(kOrderInProgress))
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => _takeInWork(o),
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: const Text('В работу'),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: busy ? null : () => _cancel(o),
                    child: const Text('Отменить'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _act(
    LabOrder o,
    Future<void> Function() action,
    String ok,
  ) async {
    if (_busyId != null) return;
    setState(() => _busyId = o.id);
    try {
      await action();
      ref.invalidate(openOrdersProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _takeInWork(LabOrder o) => _act(
    o,
    () => ref.read(ordersRepositoryProvider).takeInWork(o),
    'Взято в работу',
  );

  Future<void> _cancel(LabOrder o) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const _CancelOrderDialog(),
    );
    if (reason == null) return;
    await _act(
      o,
      () => ref.read(ordersRepositoryProvider).cancel(o, reason: reason),
      'Назначение отменено',
    );
  }

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '—';
    final l = parts.toList();
    return '${l[0][0]}${l.length > 1 ? l[1][0] : ''}'.toUpperCase();
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}

/// Отмена назначения: причина обязательна — иначе отмена станет способом
/// молча убрать назначение из отчётности.
class _CancelOrderDialog extends StatefulWidget {
  const _CancelOrderDialog();

  @override
  State<_CancelOrderDialog> createState() => _CancelOrderDialogState();
}

class _CancelOrderDialogState extends State<_CancelOrderDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reason = TextEditingController();

  static const List<String> _presets = <String>[
    'Пациент отказался',
    'Назначено ошибочно',
    'Дублирующее назначение',
    'Материал непригоден',
  ];

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Отменить назначение'),
      content: SizedBox(
        width: 360,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in _presets)
                    ActionChip(
                      label: Text(p),
                      onPressed: () => setState(() => _reason.text = p),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reason,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Причина'),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Укажите причину' : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Не отменять'),
        ),
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.pop(context, _reason.text.trim());
          },
          child: const Text('Отменить назначение'),
        ),
      ],
    );
  }
}
