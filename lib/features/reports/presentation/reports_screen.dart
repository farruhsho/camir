import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/theme/app_colors.dart';
import '../../finance/presentation/finance_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../audit/data/audit_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../finance/domain/finance_ledger.dart' show LedgerMetric;
import '../data/reports_repository.dart';
import '../../service_costing/domain/service_material.dart';
import '../domain/period_report.dart';

String _som(num v) => formatMoney(v.toString());

/// Сумма или прочерк: `null` — не посчитано, и это НЕ ноль.
String _somOr(num? v) => v == null ? '—' : _som(v);

/// Экран «Отчёты» — сводка за произвольный период.
///
/// До появления периодного слоя вся система жила одним днём: единственным
/// срезом был график выручки за 7 дней, и вопрос «сколько заработали за месяц»
/// был неотвечаем в принципе.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  late DateRange _range = DateRange.month(DateTime.now());

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('reports.view') ?? false)) {
      return Scaffold(
        backgroundColor: context.fc.canvas,
        appBar: AppBar(title: const Text('Отчёты')),
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к отчётам.',
              style: TextStyle(color: context.fc.sub),
            ),
          ),
        ),
      );
    }

    final report = ref.watch(periodReportProvider(_range));
    // Без «Кассы» денежных разделов в отчёте нет вовсе: репозиторий их не
    // запрашивает, и карточки «Приход: 0 сом» утверждали бы, что денег за
    // период не было, — а их просто не учитывают в этой системе.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));

    return Scaffold(
      backgroundColor: context.fc.canvas,
      appBar: AppBar(
        title: const Text('Отчёты'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(periodReportProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<PeriodReport>(
          value: report,
          onRetry: () => ref.invalidate(periodReportProvider(_range)),
          builder: (r) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 980),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _periodBar(r, paymentsOn: paymentsOn),
                      const SizedBox(height: 16),
                      // Полоса неполноты идёт ДО цифр: по этому отчёту
                      // сверяют выручку и считают процент врачам, и узнать о
                      // неполноте надо раньше, чем глаз зацепится за сумму.
                      _completenessNotice(r),
                      // Деньги — из единого расчёта (тот же, что «Финансы»
                      // и касса). Нет расчёта при включённой кассе — нет
                      // доступа или не загрузилось: говорим это словами
                      // вместо карточек с нулями.
                      if (paymentsOn && r.ledger == null) _moneyUnavailable(r),
                      if (r.ledger != null) ...[
                        _totals(r),
                        const SizedBox(height: 16),
                        _marginSection(r),
                      ],
                      _cogsNotice(r),
                      if (r.ledger != null) ...[
                        _table(
                          'Начислено по услугам',
                          r.byService,
                          money: true,
                          note:
                              'Начислено — до возвратов; возвраты по услуге — '
                              'там, где известно, за какую услугу вернули '
                              'деньги. Частичные возвраты — строкой «Возвраты '
                              'без разбивки».',
                        ),
                        _unlinkedNotice(r),
                        _table(
                          'Выработка специалистов (начислено)',
                          r.byPerformer,
                          money: true,
                          note:
                              'Это начисленное по строкам чеков. Сумма к '
                              'выплате процента — в разделе «Выработка»: там '
                              'частичные возвраты распределены по строкам.',
                        ),
                        _table(
                          'Расходы по статьям',
                          r.expensesByCategory,
                          money: true,
                        ),
                      ],
                      _table('Приёмы по статусам', r.visitsByStatus),
                      _table('Назначения по статусам', r.ordersByStatus),
                      _table(
                        'Приёмы врачей (подписанные)',
                        r.encountersByDoctor,
                      ),
                      _emptyNotice(r, paymentsOn: paymentsOn),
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

  /// Полоса «числам нельзя доверять как полным».
  ///
  /// Молчание здесь — это утверждение, что отчёт полный. Раньше упавший или
  /// запрещённый раздел деградировал в пустой список, и «Назначений: 0»
  /// читалось как «исследований не назначали». А потолок выборки показал бы
  /// часть года как год.
  Widget _completenessNotice(PeriodReport r) {
    final lines = periodReportIncompleteLines(r);
    final denied = periodReportDeniedLine(r);
    if (lines.isEmpty && denied == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (lines.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.fc.redBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final l in lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        l,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.red,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          // «Нет доступа» — не сбой: серым, отдельно от красного «не
          // загрузилось». Раньше это было одно сообщение, и бухгалтер
          // искал неполадку там, где её нет.
          if (denied != null) ...[
            if (lines.isNotEmpty) const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.fc.line2,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 16, color: context.fc.sub),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      denied,
                      style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Денег в отчёте нет при включённой кассе — причина словами.
  Widget _moneyUnavailable(PeriodReport r) {
    final denied = r.denied(ReportsRepository.sMoney);
    final text =
        r.moneyUnavailable ??
        'Денежные показатели не посчитаны — нажмите «Обновить».';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              denied ? Icons.lock_outline : Icons.cloud_off_outlined,
              size: 20,
              color: denied ? context.fc.sub : AppColors.red,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  color: denied ? context.fc.sub : AppColors.red,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Отчёт без «Кассы», в котором и остальные разделы пусты.
  ///
  /// Без этой строки экран под выбором периода оставался бы пустым, и не
  /// понять, загрузился отчёт или нет. Говорим ровно то, что проверено:
  /// записей нет в ПОДКЛЮЧЁННЫХ разделах, а если часть не загрузилась —
  /// что проверено не всё.
  Widget _emptyNotice(PeriodReport r, {required bool paymentsOn}) {
    final hasAny =
        paymentsOn ||
        r.visitsByStatus.isNotEmpty ||
        r.ordersByStatus.isNotEmpty ||
        r.encountersByDoctor.isNotEmpty ||
        r.costOfGoods > 0 ||
        r.uncostedWriteOffQty > 0;
    if (hasAny) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Text(
        r.isComplete
            ? 'За период записей нет в подключённых разделах.'
            : 'Среди загруженного записей нет — но загружено не всё '
                  '(см. выше).',
        textAlign: TextAlign.center,
        style: TextStyle(color: context.fc.sub),
      ),
    );
  }

  Widget _periodBar(PeriodReport r, {required bool paymentsOn}) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.insights_outlined, size: 20, color: context.fc.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Отчёт ${r.range.label}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: context.fc.ink,
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () => _export(r, paymentsOn: paymentsOn),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('Excel'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _preset('Сегодня', DateRange.today()),
            _preset('7 дней', DateRange.lastDays(7)),
            _preset('30 дней', DateRange.lastDays(30)),
            _preset('Этот месяц', DateRange.month(DateTime.now())),
            _preset(
              'Прошлый месяц',
              DateRange.month(
                DateTime(DateTime.now().year, DateTime.now().month - 1, 1),
              ),
            ),
            ActionChip(
              avatar: const Icon(Icons.date_range, size: 16),
              label: const Text('Свой период'),
              onPressed: _pickRange,
            ),
          ],
        ),
      ],
    ),
  );

  Widget _preset(String label, DateRange range) => ChoiceChip(
    label: Text(label),
    selected: _range == range,
    onSelected: (_) => setState(() => _range = range),
  );

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
    );
    if (picked != null) {
      setState(() => _range = DateRange(picked.start, picked.end));
    }
  }

  /// Денежные итоги — показатели единого расчёта, те же, что в «Финансах».
  ///
  /// Арифметика карточек СХОДИТСЯ глазами: поступило − возвраты − расходы =
  /// результат. Начислено (выручка по оказанию), остаток кассы и долги — это
  /// другие величины, и они не смешиваются с поступлениями: начисление в
  /// долг денег не приносит, а оплата долга не начисляет услугу второй раз.
  Widget _totals(PeriodReport r) {
    final ledger = r.ledger!;
    // Показатель, чей раздел не загрузился, — прочерк; посчитанный по
    // неполным данным — с пометкой «не меньше».
    String value(num? v, LedgerMetric m) =>
        ledger.isFailed(m) ? '—' : _somOr(v);
    String? partial(LedgerMetric m) => ledger.isPartial(m) ? 'не меньше' : null;
    final debts = r.debtCollected ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Общая сетка плиток, а не Row из четырёх Expanded: на телефоне четыре
        // плитки вставали в строку по ~85 px, и «1 245 300 сом» сжималось до
        // нечитаемых 8–9 px. Сетка на узком экране переносит их в две колонки.
        KpiGrid(
          height: 116,
          cards: [
            KpiCard(
              icon: Icons.payments_outlined,
              value: value(r.received, LedgerMetric.received),
              // «Поступило», как в «Финансах» и «Приход» в кассе: все платежи
              // периода, включая позже возвращённые, — возвраты вычитает
              // соседняя карточка, ровно один раз.
              label: 'Поступило',
              trend: partial(LedgerMetric.received),
              accent: true,
            ),
            KpiCard(
              icon: Icons.undo_outlined,
              value: value(r.refunds, LedgerMetric.refunds),
              label: 'Возвраты',
              trend: partial(LedgerMetric.refunds),
            ),
            KpiCard(
              icon: Icons.shopping_cart_checkout,
              value: value(r.expenses, LedgerMetric.expenses),
              label: 'Расходы',
              trend: partial(LedgerMetric.expenses),
            ),
            KpiCard(
              icon: Icons.account_balance_outlined,
              value: value(r.result, LedgerMetric.result),
              label: 'Результат (кассовый)',
              trend: partial(LedgerMetric.result),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Pill(
              label:
                  'Начислено (оказано): '
                  '${value(r.accrued, LedgerMetric.accrued)}',
            ),
            Pill(
              label:
                  'Платежей: '
                  '${r.paymentsCount ?? '—'}',
            ),
            Pill(
              label:
                  'Средний чек: '
                  '${r.averageCheck == null ? (ledger.isFailed(LedgerMetric.averageCheck) ? '—' : 'продаж нет') : _som(r.averageCheck!)}',
            ),
            if (debts > 0)
              Pill(label: 'Из поступившего — оплата долгов: ${_som(debts)}'),
            if ((r.discounts ?? 0) > 0)
              Pill(
                label:
                    'Скидки: ${_som(r.discounts!)} '
                    '(${((r.discountShare ?? 0) * 100).toStringAsFixed(1)}% '
                    'от прайса, чеков: ${r.discountedChecks ?? 0})',
              ),
          ],
        ),
      ],
    );
  }

  /// Маржа по услугам — по НОРМАМ расхода.
  ///
  /// Себестоимость здесь нормативная, а не фактическая: списание со склада не
  /// знает, на какую услугу пошло, поэтому привязать конкретные израсходованные
  /// партии к услуге нечем. Это сказано в подписи прямо — «маржа» без оговорки
  /// читалась бы как прибыль, а в ней нет ни зарплат, ни аренды.
  Widget _marginSection(PeriodReport r) {
    if (r.margins.isEmpty) return const SizedBox.shrink();
    final s = r.marginSummary;
    final withNorms = r.margins.where((m) => !m.cost.hasNoNorms).toList();
    if (withNorms.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Маржа по услугам',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: context.fc.ink,
                    ),
                  ),
                ),
                Text(
                  _som(s.margin),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: s.margin < 0 ? AppColors.red : AppColors.green,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Выручка ${_som(s.revenueCovered)} − расходники '
              '${_som(s.costCovered)}. Зарплаты, аренда и оборудование сюда '
              'НЕ входят: это маржа по расходным материалам, а не прибыль.',
              style: TextStyle(fontSize: 11.5, color: context.fc.sub),
            ),
            const SizedBox(height: 10),
            for (final m in withNorms) _marginRow(m),
            // Пока охват неполный, отчёт описывает лишь часть бизнеса, и
            // молчать об этом нельзя: директор иначе примет долю за целое.
            if (s.servicesWithoutNorms > 0) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.fc.amberBg,
                  borderRadius: BorderRadius.circular(AppColors.rField),
                ),
                child: Text(
                  'Нормы расхода заданы не для всех услуг: '
                  '${s.servicesWithoutNorms} без норм на '
                  '${_som(s.revenueWithoutNorms)} выручки. Расчёт охватывает '
                  '${(s.coverage * 100).toStringAsFixed(0)}% выручки периода — '
                  'остальное в маржу не попало вовсе, а не посчитано с нулевой '
                  'себестоимостью.',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.amber,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _marginRow(ServiceMargin m) {
    final margin = m.margin;
    final pct = m.marginPercent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          if (m.isLoss) ...[
            const Icon(Icons.trending_down, size: 16, color: AppColors.red),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              '${m.serviceName}  ×${m.count}',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          // Неполная норма помечается прямо в строке: иначе заниженная
          // себестоимость выглядела бы как высокая маржа.
          if (!m.cost.complete)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Text(
                'с/с неполная',
                style: TextStyle(fontSize: 11, color: AppColors.amber),
              ),
            ),
          Text(
            margin == null
                ? '—'
                : '${_som(margin)}${pct == null ? '' : '  ${pct.toStringAsFixed(0)}%'}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: m.isLoss ? AppColors.red : context.fc.ink,
            ),
          ),
        ],
      ),
    );
  }

  /// Себестоимость израсходованного — отдельным блоком, а не строкой в итоге.
  ///
  /// Складывать её с расходами нельзя: закупку обычно проводят и кассовым
  /// расходом тоже, и вычесть оба значило бы посчитать одни деньги дважды.
  Widget _cogsNotice(PeriodReport r) {
    if (r.costOfGoods <= 0 && r.uncostedWriteOffQty <= 0) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Себестоимость израсходованного',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: context.fc.ink,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Списано со склада по ценам партий',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                Text(
                  _som(r.costOfGoods),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.fc.ink,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'В «Итог» не входит: закупку обычно проводят ещё и кассовым '
              'расходом, и вычесть оба значило бы посчитать одни деньги дважды.'
              '${r.cogsComplete ? '' : ' Для '
                        '${r.uncostedWriteOffQty} ед. цена неизвестна — эта часть '
                        'в сумму не попала.'}',
              style: TextStyle(fontSize: 12, color: context.fc.sub),
            ),
          ],
        ),
      ),
    );
  }

  /// Честно показываем, какая часть начисленного не разложена по прайсу.
  ///
  /// Молча «дорисовывать» такие строки в разрез по услугам нельзя: отчёт
  /// выглядел бы полным, а сумма не сходилась бы с прайс-листом.
  Widget _unlinkedNotice(PeriodReport r) {
    final unlinked = r.unlinkedAccrued;
    final share = r.servicedShare;
    if (unlinked == null || unlinked <= 0 || share == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.fc.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Text(
          'Не разложено по прайсу: ${_som(unlinked)} '
          '(${((1 - share) * 100).toStringAsFixed(0)}% начисленного). '
          'Это строки «своя услуга», платежи, созданные до появления ссылки '
          'на прайс-лист, и расхождение суммы чека с суммой его строк.',
          style: const TextStyle(fontSize: 12, color: AppColors.amber),
        ),
      ),
    );
  }

  /// Таблица разреза. [money] — строки с суммой (и возвратами, если они
  /// отнесены к строке); [note] — пояснение под заголовком, что именно
  /// считается.
  Widget _table(
    String title,
    List<ReportLine> lines, {
    bool money = false,
    String? note,
  }) {
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: context.fc.ink,
              ),
            ),
            if (note != null) ...[
              const SizedBox(height: 4),
              Text(
                note,
                style: TextStyle(fontSize: 11.5, color: context.fc.sub),
              ),
            ],
            const SizedBox(height: 10),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        l.label,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          money
                              ? '${l.count} шт · ${_somOr(l.amount)}'
                              : '${l.count}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: context.fc.ink,
                          ),
                        ),
                        // Сумма не посчитана (раздел не загрузился) — словами
                        // под прочерком, а не «0 сом».
                        if (money && l.amount == null)
                          Text(
                            'не посчитано',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.fc.muted,
                            ),
                          ),
                        if (money && (l.refunds ?? 0) > 0)
                          Text(
                            'возвраты −${_som(l.refunds!)}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.red,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _export(PeriodReport r, {required bool paymentsOn}) async {
    final rows = periodReportXlsxRows(r, paymentsOn: paymentsOn);
    try {
      await exportRowsToXlsx(
        fileName: 'Отчёт_${r.range.fromIso}_${r.range.toIso}',
        sheetName: 'Отчёт',
        title: r.isComplete
            ? 'Отчёт ${r.range.label}'
            : 'Отчёт ${r.range.label} — ДАННЫЕ НЕПОЛНЫЕ',
        headers: const <String>['Раздел', 'Показатель', 'Кол-во', 'Сумма, сом'],
        rows: rows,
      );
      // Кто и что выгрузил — в журнал, как выгрузки «Финансов»: файл с
      // деньгами уходит из системы, и вопрос «откуда у них эти цифры» без
      // следа не разобрать.
      unawaited(
        logAudit(
          module: 'reports',
          entity: 'report',
          entityId: 'period',
          action: 'export',
          summary:
              'Выгрузка «Отчёт ${r.range.label}» — Excel, строк: '
              '${rows.length}${r.isComplete ? '' : ' (данные неполные)'}',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }
}

/// Неполнота отчёта — фразами: усечение, сбои, предупреждения единого
/// расчёта денег (те же, что в «Финансах») и несчитанные суммы разрезов.
/// Эти же строки едут в Excel.
List<String> periodReportIncompleteLines(PeriodReport r) => <String>[
  if (r.truncatedSections.isNotEmpty)
    'Данных в периоде больше, чем удалось загрузить '
        '(${r.truncatedSections.join(', ')}). Суммы по этим разделам '
        'НЕПОЛНЫЕ — сузьте период.',
  if (r.failedSections.isNotEmpty)
    'Не загрузилось: ${r.failedSections.join(', ')}. Данных по этим '
        'разделам на экране нет, но это НЕ значит, что их не было — не '
        'прошёл запрос.',
  ...?r.ledger?.warnings,
  ...r.sliceGaps,
  ...r.moneyNotes,
];

/// Разделы без доступа — одной строкой; `null` — таких нет.
String? periodReportDeniedLine(PeriodReport r) => r.deniedSections.isEmpty
    ? null
    : 'Нет доступа: ${r.deniedSections.join(', ')}. Эти разделы в отчёт '
          'не вошли — их видят сотрудники с соответствующим правом.';

/// Строки выгрузки отчёта в Excel: «раздел · показатель · кол-во · сумма».
///
/// Один плоский лист: бухгалтеру нужна выгрузка, которую можно свести в
/// своей таблице, а не наша вёрстка. Деньги — те же показатели единого
/// расчёта, что на экране и в «Финансах». Без расчёта (касса не ведётся, нет
/// доступа, сбой) денежных строк в файле нет вовсе: строка «Поступило: 0»
/// уехала бы из системы и читалась бы как «денег не было». Не посчитанная
/// сумма — ПУСТАЯ ячейка (а не 0), и в конце файла — строка «ВНИМАНИЕ» с
/// причиной.
List<List<Object?>> periodReportXlsxRows(
  PeriodReport r, {
  required bool paymentsOn,
}) {
  final ledger = r.ledger;
  final debts = r.debtCollected ?? 0;
  Object money(num? v) => v ?? '';
  return <List<Object?>>[
    if (ledger != null) ...[
      <Object?>['Итоги', 'Поступило', r.paymentsCount ?? '', money(r.received)],
      if (debts > 0) <Object?>['Итоги', 'в т. ч. оплата долгов', '', debts],
      <Object?>['Итоги', 'Возвраты', '', money(r.refunds)],
      <Object?>['Итоги', 'Расходы', '', money(r.expenses)],
      <Object?>[
        'Итоги',
        'Результат (поступило − возвраты − расходы)',
        '',
        money(r.result),
      ],
      <Object?>['Итоги', 'Начислено (оказано)', '', money(r.accrued)],
      <Object?>['Итоги', 'Средний чек', '', money(r.averageCheck)],
      if ((r.discounts ?? 0) > 0) ...[
        <Object?>[
          'Итоги',
          'Начислено по прайсу (до скидок)',
          '',
          money(r.accruedBeforeDiscounts),
        ],
        <Object?>['Итоги', 'Скидки', r.discountedChecks ?? '', r.discounts],
      ],
      if ((r.unlinkedAccrued ?? 0) > 0)
        <Object?>['Итоги', 'Не разложено по прайсу', '', r.unlinkedAccrued],
    ],
    if (r.costOfGoods > 0)
      <Object?>[
        'Итоги',
        'Себестоимость израсходованного (не входит в результат)',
        '',
        r.costOfGoods,
      ],
    if (!r.cogsComplete)
      <Object?>[
        'Итоги',
        'Списано без известной цены, ед.',
        r.uncostedWriteOffQty,
        '',
      ],
    if (ledger != null) ...[
      for (final l in r.byService) ...[
        <Object?>['Начислено по услугам', l.label, l.count, money(l.amount)],
        if ((l.refunds ?? 0) > 0)
          <Object?>['Возвраты по услугам', l.label, '', l.refunds],
      ],
      for (final m in r.margins.where((x) => !x.cost.hasNoNorms))
        <Object?>[
          'Маржа по услугам',
          '${m.serviceName}${m.cost.complete ? '' : ' (с/с неполная)'}',
          m.count,
          m.margin ?? '',
        ],
      if (r.marginSummary.servicesWithoutNorms > 0)
        <Object?>[
          'Маржа по услугам',
          'Без норм расхода: ${r.marginSummary.servicesWithoutNorms} услуг',
          '',
          r.marginSummary.revenueWithoutNorms,
        ],
      for (final l in r.byPerformer)
        <Object?>['Специалисты (начислено)', l.label, l.count, money(l.amount)],
      for (final l in r.expensesByCategory)
        <Object?>['Расходы', l.label, l.count, money(l.amount)],
    ],
    for (final l in r.visitsByStatus) <Object?>['Приёмы', l.label, l.count, ''],
    for (final l in r.ordersByStatus)
      <Object?>['Назначения', l.label, l.count, ''],
    for (final l in r.encountersByDoctor)
      <Object?>['Приёмы врачей', l.label, l.count, ''],
    // Оговорки едут В ФАЙЛЕ. Выгрузку пересылают, печатают и сверяют по ней
    // деньги уже без экрана с полосой предупреждения; файл, где часть года
    // выглядит как год, опаснее отсутствия файла.
    if (paymentsOn && ledger == null)
      <Object?>[
        'ВНИМАНИЕ',
        r.moneyUnavailable ?? 'Денежные показатели не посчитаны.',
        '',
        '',
      ],
    for (final l in periodReportIncompleteLines(r))
      <Object?>['ВНИМАНИЕ', l, '', ''],
    if (periodReportDeniedLine(r) != null)
      <Object?>['ВНИМАНИЕ', periodReportDeniedLine(r), '', ''],
  ];
}
