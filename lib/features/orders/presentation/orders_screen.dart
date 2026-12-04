import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/app_shell.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../data/orders_repository.dart';
import '../domain/lab_order.dart';
import 'specimen_label_pdf.dart';
import 'specimen_style.dart';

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

  /// Поле для сканера штрихкодов. Сканер работает как HID-клавиатура: он
  /// «печатает» код в активное поле и жмёт Enter — поэтому отдельного
  /// плагина не нужно, достаточно обычного TextField с onSubmitted.
  final _scan = TextEditingController();
  final _scanFocus = FocusNode();

  @override
  void dispose() {
    _scan.dispose();
    _scanFocus.dispose();
    super.dispose();
  }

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
    // Переход на «Анализы» из пустого списка — только если этот раздел
    // реально есть в меню (права ∧ модули клиники): иначе роутер отбросил
    // бы человека на домашний экран без объяснений.
    final canOpenAnalyses = allowedDestinations(
      user,
      ref.watch(currentClinicProvider).valueOrNull?.modules,
    ).any((d) => d.route == '/analyses');

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Назначения'),
        actions: [
          IconButton(
            tooltip: 'Этикетки на пробирки',
            icon: const Icon(Icons.label_outline, size: 20),
            onPressed: () {
              // Печатаем то, что сейчас на экране (с учётом фильтра): у
              // пациента обычно 2–4 пробирки, и печать по одной гарантирует
              // путаницу, какая наклейка к какой.
              final visible = orders.valueOrNull?.orders ?? const <LabOrder>[];
              final items = _status == null
                  ? visible
                  : visible.where((o) => o.status == _status).toList();
              if (items.isEmpty) {
                _say('Печатать нечего: список пуст.', error: true);
                return;
              }
              _printLabels(items);
            },
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(openOrdersProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<OrdersWorklist>(
          value: orders,
          onRetry: () => ref.invalidate(openOrdersProvider),
          builder: (worklist) {
            final all = worklist.orders;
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
                // Упор в потолок — ДО списка. Пустое место внизу читается как
                // «вся работа кончилась», а открытых назначений может быть
                // больше: они копятся, когда пациент не дошёл или заказ
                // бросили.
                if (worklist.truncated)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.amberBg,
                        borderRadius: BorderRadius.circular(AppColors.rField),
                      ),
                      child: Text(
                        'Показаны ${all.length} самых свежих назначений — '
                        'открытых больше. Старые висящие заказы стоит '
                        'закрыть или отменить, иначе список будет расти.',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.amber,
                        ),
                      ),
                    ),
                  ),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _summary(all, counts),
                        const SizedBox(height: 12),
                        _scanField(canWrite),
                        const SizedBox(height: 12),
                        _filters(counts, all.length),
                        const SizedBox(height: 16),
                        if (items.isEmpty)
                          _empty(
                            shown: all.length,
                            truncated: worklist.truncated,
                            canOpenAnalyses: canOpenAnalyses,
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
      for (final st in <String>[
        kOrderOrdered,
        kOrderCollected,
        kOrderPaid,
        kOrderInProgress,
      ])
        // Выбранный фильтр остаётся и при нуле. Раньше, разобрав последнюю
        // оплаченную пробирку, лаборант терял чип «Оплачено» — фильтр
        // продолжал действовать невидимо, а экран писал «назначений нет»,
        // хотя «В работе» ещё были.
        if ((counts[st] ?? 0) > 0 || _status == st)
          ChoiceChip(
            label: Text('${kOrderStatusLabels[st] ?? st} · ${counts[st] ?? 0}'),
            selected: _status == st,
            onSelected: (_) =>
                setState(() => _status = _status == st ? null : st),
          ),
    ],
  );

  /// Пустой список объясняет, ПОЧЕМУ он пуст, и предлагает следующий шаг.
  ///
  /// Раньше и при фильтре, и без него экран писал «Открытых назначений нет» —
  /// лаборант с включённым «Оплачено» видел это при нескольких заказах
  /// «В работе». Под фильтром говорим о статусе и даём снять фильтр; при
  /// усечённой выборке — что проверены не все назначения.
  Widget _empty({
    required int shown,
    required bool truncated,
    required bool canOpenAnalyses,
  }) {
    final status = _status;
    final String text;
    final Widget? action;
    if (status != null) {
      final label = kOrderStatusLabels[status] ?? status;
      text = truncated
          ? 'Среди показанных $shown назначений в статусе «$label» нет — '
                'но загружены не все.'
          : 'В статусе «$label» ничего нет.';
      action = TextButton(
        onPressed: () => setState(() => _status = null),
        child: const Text('Показать все'),
      );
    } else {
      text =
          'Открытых назначений нет. Результат без назначения вносится на '
          'экране «Анализы».';
      action = canOpenAnalyses
          ? TextButton(
              onPressed: () => context.go('/analyses'),
              child: const Text('Перейти в «Анализы»'),
            )
          : null;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.sub),
          ),
          if (action != null) ...[const SizedBox(height: 8), action],
        ],
      ),
    );
  }

  /// Курсор в поле скана ставим только на широком экране: там стоит
  /// сканер-клавиатура. На телефоне фокус поднял бы экранную клавиатуру
  /// поверх списка после каждого нажатия.
  bool get _wideForScan => MediaQuery.sizeOf(context).width >= 840;

  /// Открыт ли диалог отмены назначения.
  ///
  /// ЗАЧЕМ. Пока шла запись «В работу» по одному заказу, лаборант открывал
  /// отмену другого. Запись завершалась, [_refocusScan] из `finally` уводил
  /// фокус в поле скана ПОД модальным барьером (страница под диалогом фокус
  /// принимает), и набранная причина уходила в невидимое поле: Enter давал
  /// «Это не код пробы», а диалог — «Укажите причину». Проверить «фокус
  /// ещё на странице?» нельзя: в момент закрытия диалога фокус ещё в нём, и
  /// ветка «передумал» перестала бы возвращать курсор к сканеру.
  bool _dialogOpen = false;

  /// Вернуть курсор в поле скана после действия: иначе фокус оставался на
  /// нажатой кнопке, и следующий скан пробирки уходил «в никуда». Пока открыт
  /// диалог отмены, фокус его — не трогаем.
  void _refocusScan() {
    if (mounted && _wideForScan && !_dialogOpen) _scanFocus.requestFocus();
  }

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
                  // Из «назначено» репозиторий сам проходит «материал
                  // взят»: в работу правила пускают только оттуда.
                  if (o.canTakeInWork)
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

  /// Поле приёма пробирки по штрихкоду.
  Widget _scanField(bool canWrite) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _scan,
          focusNode: _scanFocus,
          // Первый скан после открытия экрана раньше уходил «в никуда»:
          // курсора в поле не было, а сканер печатает в активное поле.
          autofocus: canWrite && _wideForScan,
          decoration: const InputDecoration(
            labelText: 'Сканировать пробирку',
            hintText: 'наведите сканер или введите код с этикетки',
            prefixIcon: Icon(Icons.qr_code_scanner, size: 20),
            isDense: true,
          ),
          textInputAction: TextInputAction.search,
          onSubmitted: (v) => _onScan(v, canWrite),
        ),
        const SizedBox(height: 6),
        const Text(
          'Сканер работает как клавиатура: код попадёт в это поле сам. '
          'Найденный заказ сразу берётся в работу.',
          style: TextStyle(fontSize: 11.5, color: AppColors.sub),
        ),
      ],
    ),
  );

  /// Обработка скана: код → заказ → взять в работу.
  ///
  /// Каждый отказ объясняется своей причиной. Свести их в одно «не найдено»
  /// значило бы оставить лаборанта с пробиркой в руке и без понимания, что
  /// с ней делать: чужая наклейка, вчерашняя проба и уже выполненный заказ —
  /// это три разные ситуации с тремя разными действиями.
  Future<void> _onScan(String raw, bool canWrite) async {
    final value = raw.trim();
    if (value.isEmpty) return;
    _scan.clear();
    // Фокус возвращаем сразу: лаборант сканирует пробирки одну за другой, и
    // потеря фокуса после первой означала бы, что вторая уедет «в никуда».
    _scanFocus.requestFocus();

    // Префикс — клиники сессии: у «Цадмир» `CDM-`, как всегда; у
    // лаборатории — её короткий код (фаза 3). Пока стиль неизвестен —
    // прежний разбор, а взятие в работу само скажет, что ждёт настроек.
    final style = ref.read(specimenStyleProvider);
    final id = parseClinicSpecimen(
      value,
      specimenScanPrefixes(style ?? const SpecimenLabelStyle()),
    );
    if (id == null) {
      _say(
        style == null
            ? kSpecimenStyleUnknownText
            : style.studyNumbers
            ? 'Это не код пробы этой клиники. Отсканирован чужой штрихкод — '
                  'проверьте, та ли наклейка.'
            : 'Это не код пробы «Цадмир». Отсканирован чужой штрихкод — '
                  'проверьте, та ли наклейка.',
        error: true,
      );
      return;
    }

    LabOrder? order;
    try {
      order = await ref.read(ordersRepositoryProvider).byId(id);
    } catch (e) {
      _say(friendlyError(e), error: true);
      return;
    }
    if (!mounted) return;

    if (order == null) {
      // Не различаем «нет документа» и «чужая клиника» намеренно: разный ответ
      // подтвердил бы существование чужой пробы.
      _say('Заказ по этой наклейке не найден.', error: true);
      return;
    }
    if (order.status == kOrderCancelled) {
      _say(
        'Назначение отменено${order.cancelReason != null ? ': ${order.cancelReason}' : ''}. '
        'Пробу не обрабатывайте.',
        error: true,
      );
      return;
    }
    if (order.status == kOrderResulted) {
      _say(
        'По этому заказу результат уже внесён (${order.patientName}). '
        'Возможно, наклейка от старой пробирки.',
        error: true,
      );
      return;
    }
    if (order.status == kOrderInProgress) {
      _say('${order.patientName} — уже в работе.');
      return;
    }
    if (!canWrite) {
      _say('${order.patientName} · ${order.analysisTypeName}');
      return;
    }
    await _takeInWork(order);
  }

  void _say(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.red : null,
      ),
    );
  }

  /// Печать этикеток на пробирки для выбранных заказов.
  Future<void> _printLabels(List<LabOrder> orders) async {
    final style = ref.read(specimenStyleProvider);
    if (style == null) {
      _say(kSpecimenStyleUnknownText, error: true);
      return;
    }
    try {
      await printSpecimenLabels(orders, style: style);
    } catch (e) {
      _say(friendlyError(e), error: true);
    }
  }

  Future<void> _act(
    LabOrder o,
    Future<void> Function() action,
    String ok,
  ) async {
    if (_busyId != null) {
      // Раньше здесь был молчаливый `return`: отмена с уже набранной причиной
      // или вторая отсканированная пробирка, пришедшие во время записи по
      // другому заказу, пропадали без следа, а лаборант считал их сделанными.
      _say(
        '«${o.patientName} · ${o.analysisTypeName}» не обработано: ещё '
        'выполняется предыдущее действие. Повторите через секунду.',
        error: true,
      );
      return;
    }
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
      _refocusScan();
    }
  }

  Future<void> _takeInWork(LabOrder o) => _act(
    o,
    () => ref.read(ordersRepositoryProvider).takeInWork(o),
    'Взято в работу',
  );

  /// Спрашивает причину отмены; пока диалог открыт, [_refocusScan] молчит.
  Future<String?> _askCancelReason() async {
    _dialogOpen = true;
    try {
      return await showDialog<String>(
        context: context,
        builder: (_) => const _CancelOrderDialog(),
      );
    } finally {
      _dialogOpen = false;
    }
  }

  Future<void> _cancel(LabOrder o) async {
    final reason = await _askCancelReason();
    if (reason == null) {
      // Передумал отменять — курсор всё равно возвращается к сканеру.
      _refocusScan();
      return;
    }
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
