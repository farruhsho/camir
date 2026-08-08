import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/devices_repository.dart';
import '../domain/device.dart';

/// Оборудование клиники и контроль поверки.
///
/// Экран открывают не ради паспорта прибора, а ради СРОКА: результат с прибора
/// с просроченной поверкой формально недействителен. Поэтому просроченное и
/// неизвестное вынесено наверх отдельным блоком, а не спрятано в общий список.
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('inventory.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Оборудование')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }
    final canManage = user?.can('inventory.manage') ?? false;
    final devices = ref.watch(devicesProvider);
    final today = DateTime.now();

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Оборудование'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(devicesProvider),
          ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: () => _add(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Прибор'),
            )
          : null,
      body: SafeArea(
        child: AsyncValueWidget<List<Device>>(
          value: devices,
          onRetry: () => ref.invalidate(devicesProvider),
          builder: (items) {
            final attention = devicesNeedingAttention(items, today);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (attention.isNotEmpty) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.amberBg,
                              borderRadius: BorderRadius.circular(
                                AppColors.rField,
                              ),
                            ),
                            child: Text(
                              'Требуют внимания: ${attention.length}. '
                              'Результат, полученный на приборе с просроченной '
                              'поверкой, формально недействителен — его нечем '
                              'защитить при проверке.',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.amber,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (items.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Text(
                                'Приборы не заведены.',
                                style: TextStyle(color: AppColors.sub),
                              ),
                            ),
                          )
                        else
                          for (final d in items)
                            _tile(context, ref, d, today, canManage),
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

  Widget _tile(
    BuildContext context,
    WidgetRef ref,
    Device d,
    DateTime today,
    bool canManage,
  ) {
    final (String label, BadgeKind kind) = d.isRetired
        ? ('списан', BadgeKind.neutral)
        : d.verificationExpired(today)
        ? ('поверка просрочена', BadgeKind.danger)
        // «Не знаем» — отдельное состояние, а не «в порядке»: показывать такой
        // прибор зелёным значит утверждать то, чего мы не проверяли.
        : d.verificationUnknown
        ? ('поверка не указана', BadgeKind.warning)
        : d.verificationSoon(today)
        ? ('поверка истекает', BadgeKind.warning)
        : ('поверен', BadgeKind.success);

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
                        d.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (d.model != null) d.model!,
                          if (d.serialNo != null) 'с/н ${d.serialNo}',
                          if (d.cabinetName != null) d.cabinetName!,
                        ].join('  ·  '),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                  ),
                ),
                StatusBadge(label, kind: kind),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              d.verificationDueIso == null
                  ? 'Срок поверки не рассчитан: нужны дата последней поверки и '
                        'межповерочный интервал.'
                  : 'Поверка до ${_dmy(d.verificationDueIso!)}'
                        '${d.verifiedIso != null ? ' (последняя ${_dmy(d.verifiedIso!)})' : ''}',
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
            if (canManage && !d.isRetired) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => ref
                        .read(devicesRepositoryProvider)
                        .setStatus(
                          d,
                          d.status == kDeviceRepair
                              ? kDeviceWorking
                              : kDeviceRepair,
                        )
                        .then((_) => ref.invalidate(devicesProvider)),
                    child: Text(
                      d.status == kDeviceRepair
                          ? 'Вернуть в работу'
                          : 'В ремонт',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => _verify(context, ref, d),
                    child: const Text('Отметить поверку'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _verify(BuildContext context, WidgetRef ref, Device d) async {
    final result = await showDialog<({String iso, int? months})>(
      context: context,
      builder: (_) => _VerifyDialog(device: d),
    );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(devicesRepositoryProvider)
          .markVerified(
            d,
            verifiedIso: result.iso,
            verificationMonths: result.months,
          );
      ref.invalidate(devicesProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Поверка отмечена')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => const _DeviceDialog(),
    );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(devicesRepositoryProvider)
          .add(
            name: result['name'] ?? '',
            model: result['model'],
            serialNo: result['serial'],
            inventoryNo: result['inv'],
            cabinetName: result['cabinet'],
          );
      ref.invalidate(devicesProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Прибор добавлен')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}

class _VerifyDialog extends StatefulWidget {
  const _VerifyDialog({required this.device});

  final Device device;

  @override
  State<_VerifyDialog> createState() => _VerifyDialogState();
}

class _VerifyDialogState extends State<_VerifyDialog> {
  DateTime _date = DateTime.now();
  late final _months = TextEditingController(
    text: widget.device.verificationMonths?.toString() ?? '12',
  );

  @override
  void dispose() {
    _months.dispose();
    super.dispose();
  }

  String get _iso =>
      '${_date.year.toString().padLeft(4, '0')}-'
      '${_date.month.toString().padLeft(2, '0')}-'
      '${_date.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Поверка пройдена'),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.device.name,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.calendar_today, size: 16),
            label: Text('Дата поверки: ${DevicesScreen._dmy(_iso)}'),
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _date,
                firstDate: DateTime(2015),
                // Будущую дату не предлагаем вовсе: «поверим в следующем
                // месяце» это не «поверено».
                lastDate: DateTime.now(),
              );
              if (picked != null) setState(() => _date = picked);
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _months,
            keyboardType: TextInputType.number,
            inputFormatters: digitsOnly(3),
            decoration: const InputDecoration(
              labelText: 'Межповерочный интервал, месяцев',
              isDense: true,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (
          iso: _iso,
          months: int.tryParse(_months.text.trim()),
        )),
        child: const Text('Сохранить'),
      ),
    ],
  );
}

class _DeviceDialog extends StatefulWidget {
  const _DeviceDialog();

  @override
  State<_DeviceDialog> createState() => _DeviceDialogState();
}

class _DeviceDialogState extends State<_DeviceDialog> {
  final _name = TextEditingController();
  final _model = TextEditingController();
  final _serial = TextEditingController();
  final _inv = TextEditingController();
  final _cabinet = TextEditingController();

  @override
  void dispose() {
    for (final c in [_name, _model, _serial, _inv, _cabinet]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Прибор'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Название',
                hintText: 'Фиброскан, гематологический анализатор',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _model,
              decoration: const InputDecoration(
                labelText: 'Модель',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _serial,
              decoration: const InputDecoration(
                labelText: 'Серийный номер',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _inv,
              decoration: const InputDecoration(
                labelText: 'Инвентарный номер',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _cabinet,
              decoration: const InputDecoration(
                labelText: 'Где стоит',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Поверку отметите отдельной кнопкой после добавления — она '
              'событие с датой, от которой считается срок.',
              style: TextStyle(fontSize: 11.5, color: AppColors.sub),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _name.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, <String, String>{
                'name': _name.text.trim(),
                'model': _model.text.trim(),
                'serial': _serial.text.trim(),
                'inv': _inv.text.trim(),
                'cabinet': _cabinet.text.trim(),
              }),
        child: const Text('Добавить'),
      ),
    ],
  );
}
