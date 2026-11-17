import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/module_access.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../payments/domain/payment.dart';
import '../../visits/domain/visit.dart';
import '../data/dashboard_repository.dart';

String _som(num v) => formatMoney(v.toString());

/// Короткая подпись дня недели (Пн…Вс) для оси графика выручки.
String _weekday(DateTime d) =>
    const ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'][(d.weekday - 1) % 7];

/// Директорский дашборд «Цадмир»: сводка бизнеса за сегодня (выручка, касса,
/// поток пациентов, лаборатория, склад) + график выручки за 7 дней.
/// Доступ по праву `dashboard.view` (директор/супер-админ).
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
          builder: (d) => ListView(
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
                      KpiGrid(cards: _kpiCards(d)),
                      // Карточки выключенных модулей не рисуются вовсе:
                      // их данные не запрашивались (см. offModules), и
                      // пустой график или «Сегодня приёмов ещё не было»
                      // утверждали бы то, чего никто не проверял.
                      if (!d.off(kModPayments)) ...[
                        const SizedBox(height: 16),
                        _RevenueChartCard(
                          days: d.last7,
                          failed: d.failed(DashboardRepository.sRevenue),
                        ),
                        const SizedBox(height: 16),
                        _MethodsCard(data: d),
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
          ),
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

  // Значение раздела, который не загрузился.
  String money(num v, String section) => data.failed(section) ? '—' : _som(v);

  // Плитки выключенного модуля не показываются: ни «0 сом», ни прочерк —
  // клиника эту функцию не подключала, данных по ней нет и быть не может.
  final paymentsOn = !data.off(kModPayments);

  return <Widget>[
    if (paymentsOn) ...[
      KpiCard(
        icon: Icons.payments_outlined,
        // ПРИХОД, а не «оплаченное»: та же величина, что «Приход» в отчёте за
        // период. С экраном кассы совпадает, пока смена за день одна: касса
        // при открытой смене показывает смену, а дашборд — весь день. Раньше здесь
        // показывалась сумма только неотменённых платежей, а «Чистая выручка»
        // ниже считалась от ВАЛОВОГО прихода минус возвраты — две разные базы
        // рядом. Директор видел «3 000», кассир за тот же день «8 000», и
        // сверить их было нельзя.
        value: money(data.grossToday, DashboardRepository.sRevenue),
        label: 'Приход сегодня',
        accent: true,
      ),
      // Эти три показателя тоже считаются из выручки и кассы. Плашка внизу
      // обещает дословно: «показатели по этим разделам помечены прочерком —
      // это НЕ ноль», а прочерк стоял только у прихода: остальные печатали
      // число по непрочитанным данным и тем самым обесценивали саму плашку.
      // Остаток в кассе считается и из платежей с возвратами дня (CashSummary),
      // а не только из смены и изъятий: при упавшей выручке он выходил
      // заниженным ровно на непрочитанный приход, хотя касса «загрузилась».
      KpiCard(
        icon: Icons.account_balance_wallet_outlined,
        value: data.failed(DashboardRepository.sRevenue)
            ? '—'
            : money(data.inDrawer, DashboardRepository.sCash),
        label: data.hasOpenShift ? 'В кассе (наличные)' : 'Наличные за день',
      ),
      KpiCard(
        icon: Icons.receipt_long_outlined,
        value: data.failed(DashboardRepository.sRevenue)
            ? '—'
            : formatInt(data.paymentsCountToday),
        label: 'Платежей',
      ),
      KpiCard(
        icon: Icons.calculate_outlined,
        value: money(data.averageCheck, DashboardRepository.sRevenue),
        label: 'Средний чек',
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

/// Карточка «Выручка за 7 дней» — столбчатый график (fl_chart). Сегодняшний
/// столбец выделен тёмным тоном.
class _RevenueChartCard extends StatelessWidget {
  const _RevenueChartCard({required this.days, required this.failed});

  final List<DayRevenue> days;

  /// Платежи не прочитались. Скелет графика при этом заполнен нулями, и семь
  /// пустых дней читались бы как «неделя без выручки» — поэтому вместо
  /// столбцов пишем, что данных нет.
  final bool failed;

  @override
  Widget build(BuildContext context) {
    if (failed) {
      return const AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardTitle('Выручка за 7 дней'),
            SizedBox(height: 12),
            _NotLoadedText(),
          ],
        ),
      );
    }

    final maxRev = days.fold<num>(0, (m, d) => d.revenue > m ? d.revenue : m);
    final maxY = maxRev <= 0 ? 1.0 : maxRev.toDouble() * 1.25;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _CardTitle('Выручка за 7 дней'),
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
                    getTooltipItem: (group, _, rod, _) => BarTooltipItem(
                      _som(rod.toY),
                      const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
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
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            _weekday(days[i].date),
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
                          toY: days[i].revenue.toDouble(),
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

/// «Способы оплаты сегодня»: Pill на каждый способ + строка возвратов/чистой
/// выручки, если сегодня были возвраты.
class _MethodsCard extends StatelessWidget {
  const _MethodsCard({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    // Разбивка по способам заполнена нулями заранее, и при упавшем запросе
    // плашки печатали «Наличные: 0 сом» — ровно тот ноль, которого не было.
    if (data.failed(DashboardRepository.sRevenue)) {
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
                  label:
                      '${kPayMethodLabels[m]}: ${_som(data.methodTotals[m] ?? 0)}',
                  color: AppColors.tealDark,
                  bg: AppColors.tealBg,
                ),
            ],
          ),
          if (data.refundsToday > 0) ...[
            const SizedBox(height: 12),
            Text(
              'Возвраты: −${_som(data.refundsToday)}  ·  '
              'Чистая выручка: ${_som(data.netToday)}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
          ],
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

/// Полоса «часть данных не загрузилась».
///
/// Прочерки вместо цифр сами по себе непонятны — их принимают за «ещё
/// грузится» и ждут. Здесь сказано прямо, чего не хватает и что делать: иначе
/// директор сверяет выручку по экрану, на котором её просто не прочитали.
class _FailedBanner extends StatelessWidget {
  const _FailedBanner({required this.sections});

  final Set<String> sections;

  static const Map<String, String> _labels = <String, String>{
    DashboardRepository.sRevenue: 'выручка и возвраты',
    DashboardRepository.sCash: 'касса',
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
