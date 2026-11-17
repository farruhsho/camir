import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/reports_repository.dart';
import '../../service_costing/domain/service_material.dart';
import '../domain/period_report.dart';

String _som(num v) => formatMoney(v.toString());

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
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Отчёты')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к отчётам.',
              style: TextStyle(color: AppColors.sub),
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
      backgroundColor: AppColors.bg,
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
                      if (paymentsOn) ...[
                        _totals(r),
                        const SizedBox(height: 16),
                        _marginSection(r),
                      ],
                      _cogsNotice(r),
                      if (paymentsOn) ...[
                        _table('Выручка по услугам', r.byService, money: true),
                        _unlinkedNotice(r),
                        _table(
                          'Выработка специалистов',
                          r.byPerformer,
                          money: true,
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
    if (r.isComplete) return const SizedBox.shrink();
    final lines = <String>[
      if (r.truncatedSections.isNotEmpty)
        'Данных в периоде больше, чем удалось загрузить '
            '(${r.truncatedSections.join(', ')}). Суммы по этим разделам '
            'НЕПОЛНЫЕ — сузьте период.',
      if (r.failedSections.isNotEmpty)
        'Не загрузилось: ${r.failedSections.join(', ')}. По этим разделам '
            'показаны нули, но это НЕ значит, что данных не было — возможно, '
            'нет прав или не прошёл запрос.',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.redBg,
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
        style: const TextStyle(color: AppColors.sub),
      ),
    );
  }

  Widget _periodBar(PeriodReport r, {required bool paymentsOn}) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.insights_outlined,
              size: 20,
              color: AppColors.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Отчёт ${r.range.label}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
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

  Widget _totals(PeriodReport r) => Column(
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
            value: _som(r.revenue),
            // «Приход», а не «Выручка»: это ВАЛОВЫЙ приход, из которого
            // возвраты вычитает соседняя карточка. Так арифметика на
            // экране сходится глазами — директор складывает карточки, и
            // если итог с ними не бьётся, он перестаёт верить отчёту.
            label: 'Приход',
            accent: true,
          ),
          KpiCard(
            icon: Icons.undo_outlined,
            value: _som(r.refunds),
            label: 'Возвраты',
          ),
          KpiCard(
            icon: Icons.shopping_cart_checkout,
            value: _som(r.expenses),
            label: 'Расходы',
          ),
          KpiCard(
            icon: Icons.account_balance_outlined,
            value: _som(r.net),
            label: 'Итог',
          ),
        ],
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          Pill(label: 'Платежей: ${r.paymentsCount}'),
          Pill(label: 'Средний чек: ${_som(r.averageCheck)}'),
          if (r.discounts > 0)
            Pill(
              label:
                  'Скидки: ${_som(r.discounts)} '
                  '(${(r.discountShare * 100).toStringAsFixed(1)}% от прайса, '
                  'чеков: ${r.discountedChecks})',
            ),
        ],
      ),
    ],
  );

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
                const Expanded(
                  child: Text(
                    'Маржа по услугам',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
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
              style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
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
                  color: AppColors.amberBg,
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
              color: m.isLoss ? AppColors.red : AppColors.ink,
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
            const Text(
              'Себестоимость израсходованного',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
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
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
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
              style: const TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
        ),
      ),
    );
  }

  /// Честно показываем, какая часть выручки не разложена по прайсу.
  ///
  /// Молча «дорисовывать» такие строки в разрез по услугам нельзя: отчёт
  /// выглядел бы полным, а сумма не сходилась бы с прайс-листом.
  Widget _unlinkedNotice(PeriodReport r) {
    if (r.unlinkedRevenue <= 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Text(
          'Не разложено по прайсу: ${_som(r.unlinkedRevenue)} '
          '(${((1 - r.servicedShare) * 100).toStringAsFixed(0)}% выручки). '
          'Это строки «своя услуга» и платежи, созданные до появления ссылки '
          'на прайс-лист.',
          style: const TextStyle(fontSize: 12, color: AppColors.amber),
        ),
      ),
    );
  }

  Widget _table(String title, List<ReportLine> lines, {bool money = false}) {
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 10),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.label,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Text(
                      money
                          ? '${l.count} шт · ${_som(l.amount)}'
                          : '${l.count}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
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
    // Один плоский лист «раздел · показатель · количество · сумма»: бухгалтеру
    // нужна выгрузка, которую можно свести в своей таблице, а не наша вёрстка.
    //
    // Без «Кассы» денежных строк в файле нет вовсе: строка «Приход: 0»
    // уехала бы из системы и читалась бы как «денег не было».
    final rows = <List<Object?>>[
      if (paymentsOn) ...[
        <Object?>['Итоги', 'Приход (валовый)', r.paymentsCount, r.revenue],
        <Object?>['Итоги', 'Оказано (без возвращённых)', '', r.paidRevenue],
        <Object?>['Итоги', 'Возвраты', '', r.refunds],
        <Object?>['Итоги', 'Расходы', '', r.expenses],
        <Object?>['Итоги', 'Итог', '', r.net],
        if (r.discounts > 0) ...[
          <Object?>[
            'Итоги',
            'По прайсу (до скидок)',
            '',
            r.revenueBeforeDiscounts,
          ],
          <Object?>['Итоги', 'Скидки', r.discountedChecks, r.discounts],
        ],
        if (r.unlinkedRevenue > 0)
          <Object?>['Итоги', 'Не разложено по прайсу', '', r.unlinkedRevenue],
      ],
      if (r.costOfGoods > 0)
        <Object?>[
          'Итоги',
          'Себестоимость израсходованного (не входит в Итог)',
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
      if (paymentsOn) ...[
        for (final l in r.byService)
          <Object?>['Услуги', l.label, l.count, l.amount],
        for (final m in r.margins.where((x) => !x.cost.hasNoNorms))
          <Object?>[
            'Маржа по услугам',
            '${m.serviceName}${m.cost.complete ? '' : ' (с/с неполная)'}',
            m.count,
            m.margin,
          ],
        if (r.marginSummary.servicesWithoutNorms > 0)
          <Object?>[
            'Маржа по услугам',
            'Без норм расхода: ${r.marginSummary.servicesWithoutNorms} услуг',
            '',
            r.marginSummary.revenueWithoutNorms,
          ],
        for (final l in r.byPerformer)
          <Object?>['Специалисты', l.label, l.count, l.amount],
        for (final l in r.expensesByCategory)
          <Object?>['Расходы', l.label, l.count, l.amount],
      ],
      for (final l in r.visitsByStatus)
        <Object?>['Приёмы', l.label, l.count, ''],
      for (final l in r.ordersByStatus)
        <Object?>['Назначения', l.label, l.count, ''],
      for (final l in r.encountersByDoctor)
        <Object?>['Приёмы врачей', l.label, l.count, ''],
      // Оговорка о неполноте едет В ФАЙЛЕ. Выгрузку пересылают, печатают и
      // сверяют по ней деньги уже без экрана с полосой предупреждения; файл,
      // где часть года выглядит как год, опаснее отсутствия файла.
      if (r.truncatedSections.isNotEmpty)
        <Object?>[
          'ВНИМАНИЕ',
          'Данные НЕПОЛНЫЕ — загружено не всё: '
              '${r.truncatedSections.join(', ')}. Сузьте период.',
          '',
          '',
        ],
      if (r.failedSections.isNotEmpty)
        <Object?>[
          'ВНИМАНИЕ',
          'Не загрузилось: ${r.failedSections.join(', ')}. Нули по этим '
              'разделам не означают отсутствия данных.',
          '',
          '',
        ],
    ];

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
