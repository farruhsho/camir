import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../analyses/presentation/lab_result_entry.dart';
import '../../auth/application/auth_controller.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../orders/domain/order_collection.dart';
import '../../orders/presentation/specimen_label_pdf.dart';
import '../../orders/presentation/specimen_style.dart';
import '../../visits/domain/visit.dart';
import '../data/lab_work_providers.dart';
import '../domain/lab_queue.dart';
import 'lab_direction_pdf.dart';

/// «Этикетки» группы, у которой ни одно назначение не получило номер
/// исследования (материал взят прежним путём, до модуля): этикетку без
/// номера лаборатория не печатает — и говорит это, а не молчит.
const String kNoNumberedLabelsText =
    'Этикеток нет: ни у одного анализа этого посещения нет номера '
    'исследования (материал взят до включения «Лабораторного процесса»). '
    'Подпишите пробирки вручную.';

/// Вкладка «Взятие материала» экрана «Лаборатория» (фаза 3 «Ибн Сина»,
/// контракт P2).
///
/// Два списка одной вкладки:
///  * «Ждут взятия» — назначения `ordered` за период, по посещениям. У
///    каждого посещения словами — оплачено ли оно: брать материал правила
///    разрешают только у оплаченного (или в клинике без «Кассы»), и кнопки
///    у неоплаченного нет вовсе, а не серая без объяснения.
///  * «Материал взят» — `collected` / `in_progress`: номер исследования,
///    этикетки, направление и переход к вводу результата.
///
/// Каждое взятие — своя транзакция со своим номером. «Взять все анализы
/// пациента» идёт по ним по очереди и говорит итог словами: сколько взято и
/// что не взято — с причиной у каждого.
class LabCollectionTab extends ConsumerStatefulWidget {
  const LabCollectionTab({super.key});

  @override
  ConsumerState<LabCollectionTab> createState() => _LabCollectionTabState();
}

class _LabCollectionTabState extends ConsumerState<LabCollectionTab> {
  LabPeriod _period = LabPeriod.today;
  bool _collectedMode = false;

  /// Назначения, по которым идёт запись (кнопки их строк заблокированы).
  final Set<String> _busy = <String>{};

  /// Ход «взять все» — словами над группой; `null` — не идёт.
  String? _progressGroup;
  String? _progress;

  LabQueueKey get _key {
    final r = labPeriodRange(_period).normalized();
    return (
      from: r.fromIso,
      to: r.toIso,
      statuses: (_collectedMode ? kLabCollectedStatuses : kLabAwaitingStatuses)
          .join(','),
    );
  }

  void _say(String text, {bool error = false, SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? AppColors.red : null,
        action: action,
        duration: Duration(seconds: error ? 8 : 6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final ordersOn = ref.watch(moduleOnProvider(kModOrders));
    if (!ordersOn) {
      return const _Words(
        'У клиники выключен модуль «Назначения» — назначений в лабораторию '
        'нет, брать материал не по чему. Модуль включает владелец платформы.',
      );
    }
    if (!(user?.can('orders.read') ?? false)) {
      return const _Words(
        'Нет права «Назначения: просмотр» — список взятия материала закрыт.',
      );
    }
    final canWrite = user?.can('orders.write') ?? false;
    final canResults = user?.can('analyses.write') ?? false;
    final canVisits = user?.can('visits.read') ?? false;
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    final style = ref.watch(specimenStyleProvider);
    final queue = ref.watch(labQueueProvider(_key));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _filters(queue.valueOrNull),
                const SizedBox(height: 12),
                ...queue.when(
                  loading: () => const [
                    Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ],
                  error: (e, _) => [
                    _Banner(
                      text:
                          'Назначения не загрузились: ${friendlyError(e)} '
                          'Это не значит, что их нет.',
                      danger: true,
                      action: TextButton(
                        onPressed: () => ref.invalidate(labQueueProvider(_key)),
                        child: const Text('Повторить'),
                      ),
                    ),
                  ],
                  data: (w) => _list(
                    w,
                    canWrite: canWrite,
                    canResults: canResults,
                    canVisits: canVisits,
                    paymentsOn: paymentsOn,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _filters(OrdersWorklist? w) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: false, label: Text('Ждут взятия')),
          ButtonSegment(value: true, label: Text('Материал взят')),
        ],
        selected: {_collectedMode},
        onSelectionChanged: (v) => setState(() => _collectedMode = v.first),
      ),
      const SizedBox(width: 8),
      for (final p in LabPeriod.values)
        ChoiceChip(
          label: Text(kLabPeriodLabels[p]!),
          selected: _period == p,
          onSelected: (_) => setState(() => _period = p),
        ),
    ],
  );

  List<Widget> _list(
    OrdersWorklist w, {
    required bool canWrite,
    required bool canResults,
    required bool canVisits,
    required bool paymentsOn,
    required SpecimenLabelStyle? style,
  }) {
    final groups = groupOrdersByVisit(w.orders);
    final period = kLabPeriodLabels[_period]!.toLowerCase();
    return [
      if (w.truncated)
        _Banner(
          text:
              'Показаны ${w.orders.length} самых свежих назначений — за этот '
              'период их больше. Сузьте период или разберите старые.',
        ),
      if (groups.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Text(
            _collectedMode
                ? 'За период «$period» нет назначений со взятым материалом, '
                      'ждущих результата.'
                : 'За период «$period» нет назначений, ждущих взятия '
                      'материала.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.sub),
          ),
        )
      else
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Пациентов: ${groups.length} · назначений: ${w.orders.length}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
        ),
      for (final g in groups)
        _GroupCard(
          key: ValueKey(g.key),
          group: g,
          collectedMode: _collectedMode,
          canWrite: canWrite,
          canResults: canResults,
          // Без «Кассы» оплату не проверяем вовсе; без права читать приёмы
          // её не узнать — решают правила, и экран говорит «не проверена».
          watchVisit: paymentsOn && canVisits && g.visitId != null,
          paymentsOn: paymentsOn,
          style: style,
          busy: _busy,
          progress: _progressGroup == g.key ? _progress : null,
          onCollect: (o) => _collectOne(o, style),
          onCollectAll: (orders) => _collectAll(g, orders, style),
          onCancel: _cancel,
          onLabels: (orders) => _printLabels(orders, style),
          onDirection: () => _printDirection(g, style),
          onResult: (o) => openLabResultEntry(context, ref, order: o),
        ),
    ];
  }

  Future<void> _collectOne(LabOrder o, SpecimenLabelStyle? style) async {
    if (_busy.isNotEmpty) {
      _say(
        '«${o.analysisTypeName}» не отмечено: ещё идёт предыдущее взятие. '
        'Повторите через секунду.',
        error: true,
      );
      return;
    }
    setState(() => _busy.add(o.id));
    try {
      final done = await ref.read(ordersRepositoryProvider).collectNumbered(o);
      _say(
        'Материал взят: «${done.analysisTypeName}» · '
        '${studyNoLabel(done, style)}',
        action: style == null
            ? null
            : SnackBarAction(
                label: 'Этикетка',
                onPressed: () => _printLabels([done], style),
              ),
      );
    } catch (e) {
      _say(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy.remove(o.id));
    }
  }

  /// «Взять все анализы пациента»: по очереди, по транзакции на каждый —
  /// номер у каждого свой. Отказ одного не останавливает остальные (у
  /// каждого своя причина), но сбой связи останавливает: следующие упали бы
  /// так же.
  Future<void> _collectAll(
    LabVisitGroup g,
    List<LabOrder> orders,
    SpecimenLabelStyle? style,
  ) async {
    if (_busy.isNotEmpty) {
      _say('Ещё идёт предыдущее взятие — повторите через секунду.');
      return;
    }
    final repo = ref.read(ordersRepositoryProvider);
    final done = <LabOrder>[];
    final failed = <({LabOrder order, String reason})>[];
    setState(() {
      _busy.addAll(orders.map((o) => o.id));
      _progressGroup = g.key;
    });
    try {
      for (var i = 0; i < orders.length; i++) {
        if (!mounted) break;
        setState(
          () => _progress = 'Взятие материала: ${i + 1} из ${orders.length}…',
        );
        try {
          done.add(await repo.collectNumbered(orders[i]));
        } catch (e) {
          final reason = friendlyError(e);
          failed.add((order: orders[i], reason: reason));
          if (_isConnectionFailure(e)) break;
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy.removeAll(orders.map((o) => o.id));
          _progressGroup = null;
          _progress = null;
        });
      }
    }
    if (!mounted) return;
    final report = BatchCollectReport(
      total: orders.length,
      done: done,
      failed: failed,
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(g.patientName),
        content: Text(
          batchCollectText(report),
          key: const Key('lab-collect-all-report'),
        ),
        actions: [
          if (done.isNotEmpty && style != null)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _printLabels(done, style);
              },
              child: Text('Печать этикеток (${done.length})'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  static bool _isConnectionFailure(Object e) {
    final t = e.toString().toLowerCase();
    return t.contains('unavailable') ||
        t.contains('network') ||
        t.contains('deadline-exceeded');
  }

  Future<void> _cancel(LabOrder o) async {
    final reason = await askReason(
      context,
      title: 'Отменить назначение',
      message:
          '«${o.analysisTypeName}» — ${o.patientName}. Отменённое назначение '
          'остаётся в истории со своей причиной; деньги этим не возвращаются '
          '(возврат — в Кассе).',
      hint: 'пациент отказался, материал непригоден, назначено ошибочно…',
      confirmText: 'Отменить назначение',
    );
    if (reason == null || !mounted) return;
    setState(() => _busy.add(o.id));
    try {
      await ref.read(ordersRepositoryProvider).cancel(o, reason: reason);
      _say('Назначение «${o.analysisTypeName}» отменено.');
    } catch (e) {
      _say(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy.remove(o.id));
    }
  }

  Future<void> _printLabels(
    List<LabOrder> orders,
    SpecimenLabelStyle? style,
  ) async {
    if (style == null) {
      _say(kSpecimenStyleUnknownText, error: true);
      return;
    }
    if (orders.isEmpty) {
      _say(kNoNumberedLabelsText, error: true);
      return;
    }
    try {
      await printSpecimenLabels(orders, style: style);
    } catch (e) {
      _say(friendlyError(e), error: true);
    }
  }

  Future<void> _printDirection(
    LabVisitGroup g,
    SpecimenLabelStyle? style,
  ) async {
    if (style == null) {
      _say(kSpecimenStyleUnknownText, error: true);
      return;
    }
    // Все назначения посещения, а не только взятые из этой вкладки: иначе
    // направление молча теряло не взятые и отменённые (labDirectionContent).
    List<LabOrder>? all;
    final vid = g.visitId;
    if (vid != null) {
      try {
        all = await ref.read(ordersRepositoryProvider).listForVisit(vid);
      } catch (e) {
        all = null;
        unawaited(
          reportError(e, module: 'orders', operation: 'lab_direction_orders'),
        );
      }
    }
    if (!mounted) return;
    final content = labDirectionContent(g, all);
    try {
      await printLabDirection(
        brand: ref.read(pdfBrandProvider),
        group: content.group,
        style: style,
        note: content.note,
      );
    } catch (e) {
      _say(friendlyError(e), error: true);
    }
  }
}

/// Карточка посещения: пациент, оплата, назначения и действия.
class _GroupCard extends ConsumerWidget {
  const _GroupCard({
    super.key,
    required this.group,
    required this.collectedMode,
    required this.canWrite,
    required this.canResults,
    required this.watchVisit,
    required this.paymentsOn,
    required this.style,
    required this.busy,
    required this.progress,
    required this.onCollect,
    required this.onCollectAll,
    required this.onCancel,
    required this.onLabels,
    required this.onDirection,
    required this.onResult,
  });

  final LabVisitGroup group;
  final bool collectedMode;
  final bool canWrite;
  final bool canResults;
  final bool watchVisit;
  final bool paymentsOn;
  final SpecimenLabelStyle? style;
  final Set<String> busy;
  final String? progress;
  final ValueChanged<LabOrder> onCollect;
  final ValueChanged<List<LabOrder>> onCollectAll;
  final ValueChanged<LabOrder> onCancel;
  final ValueChanged<List<LabOrder>> onLabels;
  final VoidCallback onDirection;
  final ValueChanged<LabOrder> onResult;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final g = group;
    final AsyncValue<Visit?>? visit = watchVisit
        ? ref.watch(labVisitProvider(g.visitId!))
        : null;
    final gate = collectGateFor(
      paymentsOn: paymentsOn,
      visitId: g.visitId,
      visit: visit?.valueOrNull,
      visitLoaded: visit?.hasValue ?? false,
    );
    final visitFailed = visit?.hasError ?? false;
    final gateText = visitFailed
        ? 'оплата не проверена — приём не прочитался; решит сервер'
        : (gate == CollectGate.unknown && !watchVisit)
        ? 'оплата не проверена — нет права читать приёмы; решит сервер'
        : collectGateText(gate);
    final allowed = collectAllowed(gate);
    final anyBusy = busy.isNotEmpty;
    final awaiting = [
      for (final o in g.orders)
        if (o.status == kOrderOrdered) o,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        g.patientName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (g.mrn != null) '№ карты ${g.mrn}',
                          'посещение ${_dmy(g.day)}',
                        ].join(' · '),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppColors.sub,
                        ),
                      ),
                    ],
                  ),
                ),
                if (g.hasCito) ...[
                  const StatusBadge('CITO', kind: BadgeKind.danger),
                  const SizedBox(width: 6),
                ],
                if (!collectedMode)
                  Flexible(
                    child: Pill(
                      key: Key('lab-gate-${g.key}'),
                      label: gateText,
                      color: allowed && gate != CollectGate.unknown
                          ? AppColors.tealDark
                          : AppColors.amber,
                      bg: allowed && gate != CollectGate.unknown
                          ? AppColors.tealBg
                          : AppColors.amberBg,
                    ),
                  ),
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 8),
              Text(
                progress!,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              const LinearProgressIndicator(minHeight: 2),
            ],
            const SizedBox(height: 8),
            for (final o in g.orders)
              _OrderRow(
                order: o,
                style: style,
                busy: busy.contains(o.id),
                anyBusy: anyBusy,
                onCollect: !collectedMode && canWrite && allowed
                    ? () => onCollect(o)
                    : null,
                onCancel: canWrite && o.isOpen ? () => onCancel(o) : null,
                onResult: collectedMode && canResults
                    ? () => onResult(o)
                    : null,
                onLabel: collectedMode && o.hasStudyNo
                    ? () => onLabels([o])
                    : null,
              ),
            if (!collectedMode && canWrite && allowed && awaiting.length > 1)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  key: Key('lab-collect-all-${g.key}'),
                  onPressed: anyBusy ? null : () => onCollectAll(awaiting),
                  icon: const Icon(Icons.science_outlined, size: 18),
                  label: Text(
                    'Взять все анализы пациента (${awaiting.length})',
                  ),
                ),
              ),
            if (collectedMode)
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    // Без номера этикетка не печатается; если номера нет
                    // ни у одного (материал взят до модуля), слова — а не
                    // кнопка, которая молча ничего не делает.
                    onPressed: () => onLabels([
                      for (final o in g.orders)
                        if (o.hasStudyNo) o,
                    ]),
                    icon: const Icon(Icons.label_outline, size: 18),
                    label: const Text('Этикетки'),
                  ),
                  TextButton.icon(
                    onPressed: onDirection,
                    icon: const Icon(Icons.description_outlined, size: 18),
                    label: const Text('Направление в лабораторию'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _OrderRow extends StatelessWidget {
  const _OrderRow({
    required this.order,
    required this.style,
    required this.busy,
    required this.anyBusy,
    required this.onCollect,
    required this.onCancel,
    required this.onResult,
    required this.onLabel,
  });

  final LabOrder order;
  final SpecimenLabelStyle? style;
  final bool busy;
  final bool anyBusy;
  final VoidCallback? onCollect;
  final VoidCallback? onCancel;
  final VoidCallback? onResult;
  final VoidCallback? onLabel;

  @override
  Widget build(BuildContext context) {
    final o = order;
    final sub = <String>[
      if (o.hasStudyNo) studyNoLabel(o, style),
      if (o.collectedByName != null) 'взял(а): ${o.collectedByName}',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  o.analysisTypeName,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub.join(' · '),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.tealDark,
                    ),
                  ),
              ],
            ),
          ),
          StatusBadge(o.statusLabel, kind: o.statusKind),
          const SizedBox(width: 8),
          if (busy)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          if (onCollect != null)
            OutlinedButton(
              key: Key('lab-collect-${o.id}'),
              onPressed: anyBusy ? null : onCollect,
              child: const Text('Взять материал'),
            ),
          if (onResult != null)
            OutlinedButton(
              key: Key('lab-result-${o.id}'),
              onPressed: busy ? null : onResult,
              child: const Text('Внести результат'),
            ),
          if (onLabel != null)
            IconButton(
              tooltip: 'Этикетка',
              onPressed: onLabel,
              icon: const Icon(Icons.label_outline, size: 18),
            ),
          if (onCancel != null)
            IconButton(
              tooltip: 'Отменить назначение',
              onPressed: busy || anyBusy ? null : onCancel,
              icon: const Icon(Icons.cancel_outlined, size: 18),
            ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, this.danger = false, this.action});

  final String text;
  final bool danger;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: danger ? AppColors.redBg : AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                color: danger ? AppColors.red : AppColors.amber,
              ),
            ),
          ),
          ?action,
        ],
      ),
    ),
  );
}

class _Words extends StatelessWidget {
  const _Words(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: AppColors.sub),
      ),
    ),
  );
}

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
