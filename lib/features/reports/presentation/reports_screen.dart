import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/export/xlsx_export.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/reports_repository.dart';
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
                      _periodBar(r),
                      const SizedBox(height: 16),
                      _totals(r),
                      const SizedBox(height: 16),
                      _cogsNotice(r),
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
                      _table('Приёмы по статусам', r.visitsByStatus),
                      _table('Назначения по статусам', r.ordersByStatus),
                      _table(
                        'Приёмы врачей (подписанные)',
                        r.encountersByDoctor,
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

  Widget _periodBar(PeriodReport r) => AppCard(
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
              onPressed: () => _export(r),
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
      SizedBox(
        height: 116,
        child: Row(
          children: [
            Expanded(
              child: KpiCard(
                icon: Icons.payments_outlined,
                value: _som(r.revenue),
                // «Приход», а не «Выручка»: это ВАЛОВЫЙ приход, из которого
                // возвраты вычитает соседняя карточка. Так арифметика на
                // экране сходится глазами — директор складывает карточки, и
                // если итог с ними не бьётся, он перестаёт верить отчёту.
                label: 'Приход',
                accent: true,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: KpiCard(
                icon: Icons.undo_outlined,
                value: _som(r.refunds),
                label: 'Возвраты',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: KpiCard(
                icon: Icons.shopping_cart_checkout,
                value: _som(r.expenses),
                label: 'Расходы',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: KpiCard(
                icon: Icons.account_balance_outlined,
                value: _som(r.net),
                label: 'Итог',
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          Pill(label: 'Платежей: ${r.paymentsCount}'),
          Pill(label: 'Средний чек: ${_som(r.averageCheck)}'),
        ],
      ),
    ],
  );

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

  Future<void> _export(PeriodReport r) async {
    // Один плоский лист «раздел · показатель · количество · сумма»: бухгалтеру
    // нужна выгрузка, которую можно свести в своей таблице, а не наша вёрстка.
    final rows = <List<Object?>>[
      <Object?>['Итоги', 'Приход (валовый)', r.paymentsCount, r.revenue],
      <Object?>['Итоги', 'Оказано (без возвращённых)', '', r.paidRevenue],
      <Object?>['Итоги', 'Возвраты', '', r.refunds],
      <Object?>['Итоги', 'Расходы', '', r.expenses],
      <Object?>['Итоги', 'Итог', '', r.net],
      if (r.unlinkedRevenue > 0)
        <Object?>['Итоги', 'Не разложено по прайсу', '', r.unlinkedRevenue],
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
      for (final l in r.byService)
        <Object?>['Услуги', l.label, l.count, l.amount],
      for (final l in r.byPerformer)
        <Object?>['Специалисты', l.label, l.count, l.amount],
      for (final l in r.expensesByCategory)
        <Object?>['Расходы', l.label, l.count, l.amount],
      for (final l in r.visitsByStatus)
        <Object?>['Приёмы', l.label, l.count, ''],
      for (final l in r.ordersByStatus)
        <Object?>['Назначения', l.label, l.count, ''],
      for (final l in r.encountersByDoctor)
        <Object?>['Приёмы врачей', l.label, l.count, ''],
    ];

    try {
      await exportRowsToXlsx(
        fileName: 'Отчёт_${r.range.fromIso}_${r.range.toIso}',
        sheetName: 'Отчёт',
        title: 'Отчёт ${r.range.label}',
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
