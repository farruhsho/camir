import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../orders/domain/study_number.dart';
import '../../orders/presentation/specimen_label_pdf.dart';
import '../../patients/presentation/open_patient_card.dart';
import '../../orders/presentation/specimen_style.dart';
import '../domain/lab_queue.dart';
import '../domain/lab_search.dart';

/// Поиск назначения по номеру исследования или коду пробирки (фаза 3,
/// этап 3 «поиск по идентификатору»). Сканер работает как клавиатура: код
/// попадает в поле, Enter — поиск.
///
/// Возвращает назначение, по которому выбрали «Внести результат» (окно
/// ввода открывает экран под диалогом — у закрытого диалога контекста уже
/// нет), иначе `null`.
Future<LabOrder?> showLabSearchDialog(BuildContext context) =>
    showDialog<LabOrder>(
      context: context,
      builder: (_) => const _LabSearchDialog(),
    );

class _LabSearchDialog extends ConsumerStatefulWidget {
  const _LabSearchDialog();

  @override
  ConsumerState<_LabSearchDialog> createState() => _LabSearchDialogState();
}

class _LabSearchDialogState extends ConsumerState<_LabSearchDialog> {
  final _field = TextEditingController();
  bool _searching = false;
  String? _message;
  bool _messageIsError = false;
  List<LabOrder> _found = const <LabOrder>[];

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final style = ref.read(specimenStyleProvider);
    if (style == null) {
      setState(() {
        _message = kSpecimenStyleUnknownText;
        _messageIsError = true;
        _found = const <LabOrder>[];
      });
      return;
    }
    final q = classifyLabSearch(
      _field.text,
      tubePrefixes: specimenScanPrefixes(style),
      currentYear: studyYearFor(),
    );
    if (q is LabSearchInvalid) {
      setState(() {
        _message = q.message;
        _messageIsError = true;
        _found = const <LabOrder>[];
      });
      return;
    }
    setState(() {
      _searching = true;
      _message = null;
    });
    final repo = ref.read(ordersRepositoryProvider);
    try {
      final List<LabOrder> found = switch (q) {
        LabSearchTube(:final orderId) => [?await repo.byId(orderId)],
        LabSearchStudy(:final query) => await repo.findByStudyNumber(
          query.year,
          query.seq,
        ),
        LabSearchInvalid() => const <LabOrder>[],
      };
      if (!mounted) return;
      setState(() {
        _found = found;
        _messageIsError = found.isEmpty;
        _message = found.isEmpty
            ? labSearchNotFoundText(q)
            : found.length > 1
            ? 'Найдено назначений с этим номером: ${found.length} — номер '
                  'должен быть одним; сообщите администратору.'
            : (q is LabSearchStudy && q.query.yearAssumed)
            ? 'Искали в номерах ${q.query.year} года.'
            : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _found = const <LabOrder>[];
        _message = 'Поиск не выполнен: ${friendlyError(e)}';
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final style = ref.watch(specimenStyleProvider);
    final canWrite = user?.can('orders.write') ?? false;
    final canResults = user?.can('analyses.write') ?? false;
    // Поиск ПАЦИЕНТА по номеру исследования и коду пробирки (PLAN, фаза 3,
    // этап 3 «поиск по идентификатору»): найденное назначение открывает
    // карту своего пациента.
    final canCard = user?.can('patients.read') ?? false;
    return AlertDialog(
      title: const Text('Найти исследование'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('lab-search-field'),
              controller: _field,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Номер исследования или код пробирки',
                hintText: 'например 26-000123 или отсканируйте этикетку',
                prefixIcon: Icon(Icons.qr_code_scanner, size: 20),
                isDense: true,
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
            ),
            const SizedBox(height: 10),
            if (_searching) const LinearProgressIndicator(minHeight: 2),
            if (_message != null)
              Text(
                _message!,
                key: const Key('lab-search-message'),
                style: TextStyle(
                  fontSize: 12.5,
                  color: _messageIsError ? AppColors.amber : AppColors.sub,
                ),
              ),
            for (final o in _found) ...[
              const SizedBox(height: 8),
              _FoundCard(
                order: o,
                style: style,
                onCollect: canWrite && o.status == kOrderOrdered
                    ? () => _collect(o)
                    : null,
                onResult:
                    canResults &&
                        (o.status == kOrderCollected ||
                            o.status == kOrderInProgress)
                    ? () => Navigator.pop(context, o)
                    : null,
                onLabel: o.hasStudyNo && style != null
                    ? () => printSpecimenLabels([o], style: style)
                    : null,
                onCard: canCard && o.patientId.isNotEmpty
                    ? () => openPatientCard(context, ref, o.patientId)
                    : null,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        FilledButton(
          onPressed: _searching ? null : _search,
          child: const Text('Найти'),
        ),
      ],
    );
  }

  Future<void> _collect(LabOrder o) async {
    setState(() => _searching = true);
    try {
      final done = await ref.read(ordersRepositoryProvider).collectNumbered(o);
      if (!mounted) return;
      setState(() {
        _found = [done];
        _message = 'Материал взят.';
        _messageIsError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _message = friendlyError(e);
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }
}

class _FoundCard extends StatelessWidget {
  const _FoundCard({
    required this.order,
    required this.style,
    required this.onCollect,
    required this.onResult,
    required this.onLabel,
    this.onCard,
  });

  final LabOrder order;
  final SpecimenLabelStyle? style;
  final VoidCallback? onCollect;
  final VoidCallback? onResult;
  final VoidCallback? onLabel;
  final VoidCallback? onCard;

  @override
  Widget build(BuildContext context) {
    final o = order;
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  o.patientName,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              StatusBadge(o.statusLabel, kind: o.statusKind),
            ],
          ),
          const SizedBox(height: 4),
          Text(o.analysisTypeName),
          Text(
            [
              studyNoLabel(o, style),
              if (o.mrn != null) '№ карты ${o.mrn}',
              if (o.cancelReason != null) 'отменено: ${o.cancelReason}',
            ].join(' · '),
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          if (onCollect != null ||
              onResult != null ||
              onLabel != null ||
              onCard != null)
            Wrap(
              spacing: 8,
              children: [
                if (onCollect != null)
                  TextButton(
                    onPressed: onCollect,
                    child: const Text('Взять материал'),
                  ),
                if (onResult != null)
                  TextButton(
                    onPressed: onResult,
                    child: const Text('Внести результат'),
                  ),
                if (onLabel != null)
                  TextButton(onPressed: onLabel, child: const Text('Этикетка')),
                if (onCard != null)
                  TextButton(
                    key: Key('lab-search-card-${o.id}'),
                    onPressed: onCard,
                    child: const Text('Карта пациента'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
