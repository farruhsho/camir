import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_shell.dart' show allowedDestinations;
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import '../data/dashboard_repository.dart';

String _som(num v) => formatMoney(v.toString());

/// Сумма или прочерк: `null` — показатель не посчитан (раздел не
/// загрузился), и это НЕ ноль.
String _somOr(num? v) => v == null ? '—' : _som(v);

/// Короткая подпись дня недели (Пн…Вс) для оси графика.
String _weekday(DateTime d) =>
    const ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'][(d.weekday - 1) % 7];

/// Директорский дашборд «Цадмир»: сводка за сегодня (деньги, касса, поток
/// пациентов, лаборатория, склад) + график поступлений за 7 дней.
/// Доступ по праву `dashboard.view` (директор/супер-админ).
///
/// Деньги — из единого расчёта ([DashboardMoney] поверх `FinanceLedger`):
/// те же числа, что в «Финансах» и в кассе. Своих сумм экран не считает.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('dashboard.view') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('Дашборд')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для доступа к дашборду.',
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final data = ref.watch(dashboardProvider);
    // «Подробнее» ведёт в «Финансы» — только если раздел виден в меню.
    final modules = ref.watch(currentClinicProvider).valueOrNull?.modules;
    final financeReachable = allowedDestinations(
      user,
      modules,
    ).any((d) => d.route == '/finance');

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Дашборд'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(dashboardProvider),
          ),
        ],
      ),
      body: SafeArea(
        child: AsyncValueWidget<DashboardData>(
          value: data,
          onRetry: () => ref.invalidate(dashboardProvider),
          builder: (d) {
            final money = d.money.money;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (d.failedSections.isNotEmpty) ...[
                          _FailedBanner(sections: d.failedSections),
                          const SizedBox(height: 12),
                        ],
                        if (money != null && money.warnings.isNotEmpty) ...[
                          _MoneyWarnings(lines: money.warnings),
                          const SizedBox(height: 12),
                        ],
                        if (!d.off(kModPayments) && money == null) ...[
                          _MoneyUnavailable(result: d.money),
                          const SizedBox(height: 12),
                        ],
                        KpiGrid(cards: _kpiCards(d)),
                        // Карточки выключенных модулей не рисуются вовсе:
                        // их данные не запрашивались (см. offModules), и
                        // пустой график или «Сегодня приёмов ещё не было»
                        // утверждали бы то, чего никто не проверял.
                        if (money != null) ...[
                          const SizedBox(height: 16),
                          _RevenueChartCard(
                            money: money,
                            onMore: financeReachable
                                ? () => context.go('/finance')
                                : null,
                          ),
                          const SizedBox(height: 16),
                          _MethodsCard(money: money),
                        ],
                        if (!d.off(kModReception)) ...[
                          const SizedBox(height: 16),
                          _VisitsCard(data: d),
                        ],
                        if (!d.off(kModInventory)) ...[
                          const SizedBox(height: 16),
                          _InventoryCard(
                            low: d.inventoryLowCount,
                            expiring: d.inventoryExpiryCount,
                            failed: d.failed(DashboardRepository.sInventory),
                            onTap: () => context.go('/inventory'),
                          ),
                        ],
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
}

/// Подпись вместо данных раздела, который не прочитался.
///
/// Раньше под красной плашкой «Не загрузилось: склад, приёмы» стояли зелёное
/// «Всё в норме», «Сегодня приёмов ещё не было» и «Наличные: 0 сом» — экран
/// сам себе противоречил, и директор делал вывод по тому, чего не прочли.
const String _kNotLoaded = 'Не загрузилось — нажмите «Обновить»';

/// Плитки KPI для общей сетки [KpiGrid].
///
/// Сетка раньше жила здесь же приватным `_KpiGrid`; её вынесли в общий виджет,
/// чтобы Касса и Отчёты на телефоне тоже переносили плитки в две колонки, а не
/// сжимали суммы до нечитаемых.
List<Widget> _kpiCards(DashboardData data) {
  // Число, которого не удалось узнать, показывается прочерком.
  //
  // Ноль вместо неизвестности — это цифра, по которой директор делает вывод
  // «сегодня никто не приходил». Прочерк такого вывода не позволяет.
  String count(int? v) => v == null ? '—' : formatInt(v);

  final m = data.money.money;
  return <Widget>[
    // Денежные плитки — только когда деньги посчитаны. Почему их нет (касса
    // не ведётся, нет доступа, не загрузилось), говорит плашка над сеткой:
    // четыре прочерка без слов читались бы как «ещё грузится».
    if (m != null) ...[
      KpiCard(
        icon: Icons.payments_outlined,
        // ПОСТУПИЛО — все платежи дня, как «Поступило» в «Финансах» и
        // «Приход» в кассе. Возвраты — отдельной строкой ниже, не вычтены
        // здесь: иначе возврат считался бы дважды (так уже было).
        value: _somOr(m.receivedToday),
        // Пометки — в подписи, а не в плашке-тренде: плитка на телефоне
        // 130 px, и плашка длиннее «∑ 120» переполняла её строку (так было с
        // «продаж нет» и «смена не открыта»). Подпись ужимается под ширину.
        label: m.partialToday(LedgerMetric.received)
            ? 'Поступило сегодня (не меньше)'
            : 'Поступило сегодня',
        accent: true,
      ),
      // «В кассе» — остаток открытой смены той же формулой, что у кассира.
      // Без открытой смены остатка не существует: показываем движение
      // наличных за день и говорим, что смена не открыта. Но только если
      // это ИЗВЕСТНО: при сбое чтения кассы — «состояние неизвестно», а не
      // «смена не открыта» и не движение за день на месте остатка.
      // Слова — в подписи (она ужимается под ширину плитки), а не в
      // плашке-тренде: длинная плашка переполняла строку на телефоне.
      switch (m.cashState) {
        CashState.open => KpiCard(
          icon: Icons.account_balance_wallet_outlined,
          value: _somOr(m.cashOnHand),
          label: m.cashOnHand == null
              ? 'В кассе: не посчитан'
              : 'В кассе (наличные)',
        ),
        CashState.unknown => const KpiCard(
          icon: Icons.account_balance_wallet_outlined,
          value: '—',
          label: 'Касса: состояние неизвестно',
        ),
        CashState.closed => KpiCard(
          icon: Icons.account_balance_wallet_outlined,
          value: _somOr(m.cashMovementToday),
          label: 'Наличные за день · смена не открыта',
        ),
      },
      KpiCard(
        icon: Icons.receipt_long_outlined,
        value: count(m.paymentsCountToday),
        label: 'Платежей',
      ),
      KpiCard(
        icon: Icons.calculate_outlined,
        // Средний чек без чеков не «0», а «нет чеков» — делить было не на что.
        value: _somOr(m.averageCheckToday),
        label:
            (m.averageCheckToday == null &&
                !m.failedToday(LedgerMetric.averageCheck))
            ? 'Средний чек · продаж нет'
            : 'Средний чек',
      ),
    ],
    KpiCard(
      icon: Icons.person_add_alt_1_outlined,
      value: count(data.newPatientsToday),
      label: 'Новых пациентов',
      trend: '∑ ${count(data.totalPatients)}',
    ),
    if (!data.off(kModReception))
      KpiCard(
        icon: Icons.event_available_outlined,
        value: data.failed(DashboardRepository.sVisits)
            ? '—'
            : formatInt(data.visitsCountToday),
        label: 'Приёмов',
      ),
    if (!data.off(kModAnalyses))
      KpiCard(
        icon: Icons.bloodtype_outlined,
        value: count(data.analysesToday),
        label: 'Анализов',
      ),
    if (!data.off(kModFibroscan))
      KpiCard(
        icon: Icons.monitor_heart_outlined,
        value: count(data.fibroscanToday),
        label: 'Фибросканов',
      ),
  ];
}

/// Почему денежных плиток нет: нет доступа или не загрузилось — словами.
class _MoneyUnavailable extends StatelessWidget {
  const _MoneyUnavailable({required this.result});

  final DashboardMoneyResult result;

  @override
  Widget build(BuildContext context) {
    final denied = result.denied;
    final text = denied ?? result.problem ?? kDashboardMoneyFailed;
    final isDenied = denied != null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDenied ? AppColors.line2 : AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isDenied ? Icons.lock_outline : Icons.cloud_off_outlined,
            size: 18,
            color: isDenied ? AppColors.sub : AppColors.red,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: isDenied ? AppColors.sub : AppColors.red,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Неполнота денежных данных — фразами единого расчёта (те же, что в
/// «Финансах»): какой раздел не загрузился или прочитан не целиком.
class _MoneyWarnings extends StatelessWidget {
  const _MoneyWarnings({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.amberBg,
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
              style: const TextStyle(fontSize: 12.5, color: AppColors.amber),
            ),
          ),
      ],
    ),
  );
}

/// Карточка «Поступления за 7 дней» — столбчатый график (fl_chart) по
/// разрезу «по дням» единого расчёта. Сегодняшний столбец выделен тёмным.
class _RevenueChartCard extends StatelessWidget {
  const _RevenueChartCard({required this.money, this.onMore});

  final DashboardMoney money;

  /// Переход в «Финансы» за расшифровкой; `null` — раздел недоступен.
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final days = money.days;
    // Платежи не прочитались — столбцы были бы нулями, и семь пустых дней
    // читались бы как «неделя без поступлений». Пишем, что данных нет.
    final failed = days.isEmpty || days.any((b) => b.received == null);
    final title = Row(
      children: [
        const Expanded(child: _CardTitle('Поступления за 7 дней')),
        if (onMore != null)
          TextButton(
            onPressed: onMore,
            child: const Text('Подробнее в «Финансах»'),
          ),
      ],
    );
    if (failed) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, const SizedBox(height: 12), const _NotLoadedText()],
        ),
      );
    }

    final maxRev = days.fold<num>(
      0,
      (m, d) => (d.received ?? 0) > m ? d.received! : m,
    );
    final maxY = maxRev <= 0 ? 1.0 : maxRev.toDouble() * 1.25;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: 16),
          SizedBox(
            height: 220,
            child: BarChart(
              BarChartData(
                alignment: BarChartAlignment.spaceAround,
                maxY: maxY,
                gridData: const FlGridData(show: false),
                borderData: FlBorderData(show: false),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipColor: (_) => AppColors.tealDark,
                    getTooltipItem: (group, _, rod, _) {
                      final b = days[group.x];
                      final refunds = b.refunds ?? 0;
                      return BarTooltipItem(
                        '${b.label}\nпоступило ${_som(rod.toY)}'
                        '${refunds > 0 ? '\nвозвраты −${_som(refunds)}' : ''}',
                        const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      );
                    },
                  ),
                ),
                titlesData: FlTitlesData(
                  leftTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 26,
                      getTitlesWidget: (value, _) {
                        final i = value.toInt();
                        if (i < 0 || i >= days.length) {
                          return const SizedBox.shrink();
                        }
                        final date = DateTime.tryParse(days[i].key);
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            date == null ? days[i].key : _weekday(date),
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppColors.sub,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                barGroups: [
                  for (var i = 0; i < days.length; i++)
                    BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: (days[i].received ?? 0).toDouble(),
                          width: 18,
                          color: i == days.length - 1
                              ? AppColors.tealDark
                              : AppColors.accent,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(6),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// «Способы оплаты сегодня»: по способам из единого расчёта + строка
/// возвратов и чистых поступлений, если сегодня были возвраты.
class _MethodsCard extends StatelessWidget {
  const _MethodsCard({required this.money});

  final DashboardMoney money;

  @override
  Widget build(BuildContext context) {
    final by = money.receivedByMethodToday;
    // Платежи не прочитались: плашки «Наличные: 0 сом» напечатали бы ровно
    // тот ноль, которого не было.
    if (by == null) {
      return const AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle('Способы оплаты сегодня'),
            SizedBox(height: 12),
            _NotLoadedText(),
          ],
        ),
      );
    }
    final refunds = money.refundsToday;
    final net = money.netToday;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _CardTitle('Способы оплаты сегодня'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final m in kPayMethods)
                Pill(
                  label: '${kPayMethodLabels[m]}: ${_som(by.of(m))}',
                  color: AppColors.tealDark,
                  bg: AppColors.tealBg,
                ),
              // Сумма без распознанного способа — отдельной плашкой, а не
              // растворённой в «наличных».
              if (by.other != 0)
                Pill(
                  label: '$kPayUnknownLabel: ${_som(by.other)}',
                  color: AppColors.amber,
                  bg: AppColors.amberBg,
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            refunds == null
                ? 'Возвраты не загрузились — чистые поступления неизвестны.'
                : refunds > 0
                ? 'Возвраты: −${_som(refunds)}  ·  '
                      'Чистые поступления: ${_somOr(net)}'
                : 'Возвратов сегодня нет.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
        ],
      ),
    );
  }
}

/// «Приёмы сегодня»: количество по статусам приёма.
class _VisitsCard extends ConsumerWidget {
  const _VisitsCard({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Без кассы стадии оплаты нет: «ждёт оплаты» там значит просто
    // «зарегистрирован», а «Оплачено» всегда было бы нулём.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _CardTitle('Приёмы сегодня'),
          const SizedBox(height: 12),
          // Проверка сбоя — ДО проверки на ноль: при упавшем запросе счётчик
          // остаётся 0, и экран утверждал «приёмов ещё не было».
          if (data.failed(DashboardRepository.sVisits))
            const _NotLoadedText()
          else if (data.visitsCountToday == 0)
            const Text(
              'Сегодня приёмов ещё не было',
              style: TextStyle(color: AppColors.sub),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final st in [
                  kVisitAwaitingPayment,
                  if (paymentsOn) kVisitPaid,
                  kVisitDone,
                ])
                  Pill(
                    label:
                        '${st == kVisitAwaitingPayment && !paymentsOn ? 'Зарегистрирован' : kVisitStatusLabels[st]}: '
                        '${data.visitsByStatus[st] ?? 0}',
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Карточка «Склад» — сводка алертов (мало / истекает). Тап ведёт на /inventory.
class _InventoryCard extends StatelessWidget {
  const _InventoryCard({
    required this.low,
    required this.expiring,
    required this.failed,
    required this.onTap,
  });

  final int low;
  final int expiring;

  /// Склад не прочитался. Счётчики тогда равны нулю, и раньше карточка
  /// загоралась зелёным «Всё в норме» — под красной плашкой «Не загрузилось:
  /// склад». Ноль здесь означал бы «ничего не кончается и не истекает».
  final bool failed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasAlerts = !failed && (low > 0 || expiring > 0);
    final (Color iconColor, Color iconBg) = failed
        ? (AppColors.muted, AppColors.line2)
        : hasAlerts
        ? (AppColors.amber, AppColors.amberBg)
        : (AppColors.green, AppColors.greenBg);
    final status = failed
        ? _kNotLoaded
        : hasAlerts
        ? '$low мало · $expiring истекает'
        : 'Всё в норме';
    return AppCard(
      padding: const EdgeInsets.all(16),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(12),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.inventory_2_outlined, size: 22, color: iconColor),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Склад',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  status,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: AppColors.muted),
        ],
      ),
    );
  }
}

class _CardTitle extends StatelessWidget {
  const _CardTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontWeight: FontWeight.w700,
      fontSize: 15,
      color: AppColors.ink,
    ),
  );
}

/// Строка «раздел не загрузился» внутри карточки — вместо нулей и «пусто».
class _NotLoadedText extends StatelessWidget {
  const _NotLoadedText();

  @override
  Widget build(BuildContext context) => const Row(
    children: [
      Icon(Icons.cloud_off_outlined, size: 18, color: AppColors.muted),
      SizedBox(width: 8),
      Expanded(
        child: Text(_kNotLoaded, style: TextStyle(color: AppColors.sub)),
      ),
    ],
  );
}

/// Полоса «часть данных не загрузилась» (кроме денег — их полноту говорит
/// единый расчёт отдельной плашкой).
///
/// Прочерки вместо цифр сами по себе непонятны — их принимают за «ещё
/// грузится» и ждут. Здесь сказано прямо, чего не хватает и что делать.
class _FailedBanner extends StatelessWidget {
  const _FailedBanner({required this.sections});

  final Set<String> sections;

  static const Map<String, String> _labels = <String, String>{
    DashboardRepository.sVisits: 'приёмы',
    DashboardRepository.sInventory: 'склад',
    DashboardRepository.sCounts: 'счётчики пациентов и исследований',
  };

  @override
  Widget build(BuildContext context) {
    final named = sections.map((s) => _labels[s] ?? s).join(', ');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Text(
        'Не загрузилось: $named. Показатели по этим разделам помечены '
        'прочерком — это НЕ ноль. Обновите страницу; если прочерки остались, '
        'сообщите администратору.',
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: AppColors.red,
        ),
      ),
    );
  }
}
