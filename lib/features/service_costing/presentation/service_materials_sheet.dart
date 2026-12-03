import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../inventory/data/warehouse_repository.dart';
import '../../inventory/domain/stock_math.dart';
import '../../inventory/domain/warehouse_product.dart';
import '../../payments/domain/service_item.dart';
import '../data/service_materials_repository.dart';
import '../domain/service_material.dart';

/// Нормы расхода на одну услугу — что и сколько уходит на одно оказание.
///
/// Это мост между прайсом и складом: без него вопрос «сколько мы зарабатываем
/// на ОАК» неотвечаем, потому что списание со склада не знает, на какую услугу
/// пошло, а выводить связь из совпадения дат — выдумка, а не учёт.
Future<void> showServiceMaterialsSheet(
  BuildContext context,
  ServiceItem service,
) => showDialog<void>(
  context: context,
  builder: (_) => _MaterialsDialog(service: service),
);

class _MaterialsDialog extends ConsumerStatefulWidget {
  const _MaterialsDialog({required this.service});

  final ServiceItem service;

  @override
  ConsumerState<_MaterialsDialog> createState() => _MaterialsDialogState();
}

class _MaterialsDialogState extends ConsumerState<_MaterialsDialog> {
  late Future<List<ServiceMaterial>> _future = _load();
  String? _error;

  Future<List<ServiceMaterial>> _load() => ref
      .read(serviceMaterialsRepositoryProvider)
      .forService(widget.service.id);

  void _reload() => setState(() => _future = _load());

  @override
  Widget build(BuildContext context) {
    final costs =
        ref.watch(unitCostsProvider).valueOrNull ?? const <String, num>{};

    return AlertDialog(
      title: Text('Нормы расхода · ${widget.service.name}'),
      content: SizedBox(
        width: 520,
        child: FutureBuilder<List<ServiceMaterial>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snap.hasError) {
              return Text(
                friendlyError(snap.error!),
                style: const TextStyle(color: AppColors.red),
              );
            }
            final items = snap.data ?? const <ServiceMaterial>[];
            final cost = costOfService(
              serviceId: widget.service.id,
              materials: items,
              unitCostOf: (id) => costs[id],
            );

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Норм нет. Пока они не заданы, услуга не попадает в отчёт '
                      'по марже — и это правильнее, чем показать её с нулевой '
                      'себестоимостью и стопроцентной прибылью.',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    ),
                  )
                else ...[
                  for (final m in items) _row(m, costs[m.productId]),
                  const Divider(height: 24),
                  _summary(cost),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(color: AppColors.red, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Добавить расходник'),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _row(ServiceMaterial m, num? unitCost) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(m.productName, style: const TextStyle(fontSize: 13)),
              Text(
                unitCost == null
                    // Цену берём из партий; без неё позиция в себестоимость
                    // не попадает вовсе — ноль означал бы «бесплатно».
                    ? 'цена не известна — оприходуйте партию с ценой'
                    : '${formatMoney(unitCost.toString())} × '
                          '${formatStock(m.qtyPerService)}'
                          '${m.unit != null ? ' ${m.unit}' : ''}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: unitCost == null ? AppColors.amber : AppColors.sub,
                ),
              ),
            ],
          ),
        ),
        Text(
          unitCost == null
              ? '—'
              : formatMoney((unitCost * m.qtyPerService).toString()),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        IconButton(
          tooltip: 'Убрать норму (в архив)',
          icon: const Icon(Icons.archive_outlined, size: 18),
          onPressed: () => _archive(m),
        ),
      ],
    ),
  );

  Widget _summary(ServiceCost cost) {
    final price = widget.service.price;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Себестоимость по нормам',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            Text(
              formatMoney(cost.knownCost.toString()),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Цена услуги',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
            // Цены нет — так и пишем, а маржу не считаем: «цена 0 → маржа
            // минус себестоимость» выглядела бы убытком услуги, которого нет.
            Text(
              price == null
                  ? kServiceNoPriceLabel
                  : formatMoney(price.toString()),
              style: price == null
                  ? const TextStyle(color: AppColors.amber)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Маржа на одном оказании',
                style: TextStyle(color: AppColors.sub),
              ),
            ),
            Text(
              price == null
                  ? '—'
                  : formatMoney((price - cost.knownCost).toString()),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: price == null
                    ? AppColors.sub
                    : price < cost.knownCost
                    ? AppColors.red
                    : AppColors.green,
              ),
            ),
          ],
        ),
        if (!cost.complete) ...[
          const SizedBox(height: 8),
          Text(
            'У ${cost.unpricedLines} позиций нет цены — себестоимость посчитана '
            'НЕ полностью и на деле выше. Оприходуйте партии с ценой.',
            style: const TextStyle(fontSize: 11.5, color: AppColors.amber),
          ),
        ],
      ],
    );
  }

  Future<void> _add() async {
    final products =
        ref.read(warehouseStockProvider).valueOrNull ?? const <ProductStock>[];
    if (products.isEmpty) {
      setState(() => _error = 'Сначала заведите товары на складе.');
      return;
    }
    final result = await showDialog<({WarehouseProduct product, num qty})>(
      context: context,
      builder: (_) => _AddMaterialDialog(products: products),
    );
    if (result == null) return;
    setState(() => _error = null);
    try {
      await ref
          .read(serviceMaterialsRepositoryProvider)
          .add(
            serviceId: widget.service.id,
            serviceName: widget.service.name,
            productId: result.product.id,
            productName: result.product.name,
            qtyPerService: result.qty,
            unit: result.product.unit,
          );
      _reload();
    } catch (e) {
      setState(() => _error = friendlyError(e));
    }
  }

  /// Норму не удаляют, а убирают в архив с причиной (фаза 0 «Ибн Сина»):
  /// раньше она исчезала без следа, и маржа прошлых периодов молча
  /// пересчитывалась по другому составу услуги.
  Future<void> _archive(ServiceMaterial m) async {
    final reason = await askReason(
      context,
      title: 'Убрать норму «${m.productName}»',
      message:
          'Расходник перестанет учитываться в себестоимости и автосписании '
          'этой услуги. Норма останется в базе в архиве с причиной.',
      hint: 'больше не расходуется, заведена ошибочно…',
      confirmText: 'В архив',
      minLength: 3,
    );
    if (reason == null) return;
    try {
      await ref
          .read(serviceMaterialsRepositoryProvider)
          .archive(m, reason: reason);
      _reload();
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }
}

/// Выбор товара и нормы расхода на одно оказание.
class _AddMaterialDialog extends StatefulWidget {
  const _AddMaterialDialog({required this.products});

  final List<ProductStock> products;

  @override
  State<_AddMaterialDialog> createState() => _AddMaterialDialogState();
}

class _AddMaterialDialogState extends State<_AddMaterialDialog> {
  final _formKey = GlobalKey<FormState>();
  final _qty = TextEditingController(text: '1');
  WarehouseProduct? _product;

  @override
  void dispose() {
    _qty.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Расходник на услугу'),
    content: SizedBox(
      width: 420,
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<WarehouseProduct>(
              initialValue: _product,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Товар'),
              items: [
                for (final p in widget.products)
                  DropdownMenuItem<WarehouseProduct>(
                    value: p.product,
                    child: Text(
                      '${p.product.name} (${p.product.unit})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => _product = v),
              validator: (v) => v == null ? 'Выберите товар' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _qty,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText:
                    'Расход на одно оказание'
                    '${_product != null ? ', ${_product!.unit}' : ''}',
                helperText: 'дробное допустимо: 0.5',
              ),
              validator: (v) {
                final n = num.tryParse((v ?? '').trim().replaceAll(',', '.'));
                if (n == null || n <= 0) return 'Больше нуля';
                return null;
              },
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
        onPressed: () {
          if (!_formKey.currentState!.validate()) return;
          Navigator.pop(context, (
            product: _product!,
            qty: num.parse(_qty.text.trim().replaceAll(',', '.')),
          ));
        },
        child: const Text('Добавить'),
      ),
    ],
  );
}
