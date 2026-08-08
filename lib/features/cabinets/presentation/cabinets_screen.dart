import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/cabinets_repository.dart';
import '../domain/cabinet.dart';

/// Кабинеты клиники и вход в режим табло.
class CabinetsScreen extends ConsumerWidget {
  const CabinetsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    final canManage = user?.can('services.manage') ?? false;
    final cabinets = ref.watch(cabinetsProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Кабинеты'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.tv, size: 18),
            label: const Text('Табло'),
            onPressed: () => context.push('/board'),
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(cabinetsProvider),
          ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: () => _add(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Кабинет'),
            )
          : null,
      body: SafeArea(
        child: AsyncValueWidget<List<Cabinet>>(
          value: cabinets,
          onRetry: () => ref.invalidate(cabinetsProvider),
          builder: (items) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Табло в зале ожидания',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.ink,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Откройте «Табло» на отдельном мониторе. На него '
                              'выводится только номер талона и кабинет: имени '
                              'пациента там нет и быть не может — экран видит '
                              'весь зал.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.sub,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (items.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text(
                              'Кабинеты не заведены.',
                              style: TextStyle(color: AppColors.sub),
                            ),
                          ),
                        )
                      else
                        for (final c in items)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: AppCard(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          c.displayName,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.ink,
                                          ),
                                        ),
                                        if (c.specialistName != null)
                                          Text(
                                            c.specialistName!,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              color: AppColors.sub,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (canManage)
                                    IconButton(
                                      tooltip: 'Убрать',
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 20,
                                        color: AppColors.red,
                                      ),
                                      onPressed: () =>
                                          _archive(context, ref, c),
                                    ),
                                ],
                              ),
                            ),
                          ),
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

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<({String name, String floor, String spec})>(
      context: context,
      builder: (_) => const _CabinetDialog(),
    );
    if (result == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(cabinetsRepositoryProvider)
          .add(
            name: result.name,
            floor: result.floor,
            specialistName: result.spec,
          );
      ref.invalidate(cabinetsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Кабинет добавлен')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _archive(BuildContext context, WidgetRef ref, Cabinet c) async {
    final ok = await confirmDialog(
      context,
      title: 'Убрать кабинет?',
      message:
          '«${c.name}» перестанет предлагаться при вызове. Уже сделанные '
          'вызовы останутся в истории.',
    );
    if (!ok || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(cabinetsRepositoryProvider).archive(c);
      ref.invalidate(cabinetsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Кабинет убран')));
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

class _CabinetDialog extends StatefulWidget {
  const _CabinetDialog();

  @override
  State<_CabinetDialog> createState() => _CabinetDialogState();
}

class _CabinetDialogState extends State<_CabinetDialog> {
  final _name = TextEditingController();
  final _floor = TextEditingController();
  final _spec = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _floor.dispose();
    _spec.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = validateCabinet(_name.text);
    return AlertDialog(
      title: const Text('Кабинет'),
      content: SizedBox(
        width: 400,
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
                hintText: 'Кабинет 3, Процедурный, УЗИ',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _floor,
              decoration: const InputDecoration(
                labelText: 'Этаж (необязательно)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _spec,
              decoration: const InputDecoration(
                labelText: 'Кто принимает (необязательно)',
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
          onPressed: error != null
              ? null
              : () => Navigator.pop(context, (
                  name: _name.text.trim(),
                  floor: _floor.text.trim(),
                  spec: _spec.text.trim(),
                )),
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}
