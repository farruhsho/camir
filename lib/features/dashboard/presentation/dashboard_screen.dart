import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/charts/charts.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/period_presets.dart'
    show PeriodPreset, PeriodSelection;
import '../../../core/widgets/app_shell.dart' show allowedDestinations;
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../finance/application/finance_providers.dart'
    show financePeriodProvider;
import '../../finance/data/service_kpi_load.dart'
    show serviceKpiSourcesProvider;
import '../../finance/domain/finance_ledger.dart';
import '../../finance/presentation/finance_screen.dart'
    show financeReportLocation;
import '../../finance/presentation/finance_states.dart' show financeMoney;
import '../../finance/reports/report_definitions.dart' show kReportIncome;
import '../../finance/reports/report_income_direction.dart'
    show kIncomeViewDirection;
import '../../payments/domain/payment.dart';
import '../../referrals/data/referral_kinds_repository.dart'
    show allReferralKindsProvider;
import '../../visits/domain/visit.dart';
import '../data/dashboard_repository.dart';
import '../domain/dashboard_directions.dart' show DashboardDirPeriod;
import 'dashboard_directions_card.dart';

/// Сумма для экрана — до тыйына ([financeMoney]). Раньше здесь стоял
/// `formatMoney(v.toString())`, и дробная сумма печаталась с тремя знаками
/// после запятой.
String _som(num v) => financeMoney(v);

/// Сумма или прочерк: `null` — показатель не посчитан (раздел не
/// загрузился), и это НЕ ноль. [whole] — целым сомом (средний чек).
String _somOr(num? v, {bool whole = false}) => financeMoney(v, whole: whole);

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
    final clinic = ref.watch(currentClinicProvider).valueOrNull;
    final modules = clinic?.modules;
    final clinicName = clinic?.name;
    final financeReachable = allowedDestinations(
      user,
      modules,
    ).any((d) => d.route == '/finance');
    // Вкладка «Отчёты» — по `finance.view`; «Финансы» в меню бывают и по
    // одному `kkm.manage` (только ККМ), и тогда открывать нечего.
    final reportsReachable =
        financeReachable && (user?.can('finance.view') ?? false);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Дашборд'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () {
              ref.invalidate(dashboardProvider);
              // Прайс и направления карточки «Выручка по направлениям» —
              // тоже: иначе «прайс не загрузился» оставалось бы до
              // перезахода на экран, сколько ни нажимай «Обновить».
              ref.invalidate(serviceKpiSourcesProvider);
              ref.invalidate(allReferralKindsProvider);
            },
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
                        _TopTiles(data: d),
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
                          // Выручка по направлениям — сразу под
                          // поступлениями: та же сумма, разложенная по
                          // «Фиброскан», «Приём», «Анализы»… (просьба
                          // владельца). Тем же, кто видит деньги выше.
                          DashboardDirectionsCard(
                            money: money,
                            clinicLabel: clinicName ?? '',
                            onOpenReport: reportsReachable
                                ? (period) => _openIncomeByDirection(
                                    context,
                                    ref,
                                    period,
                                  )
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

/// «Подробнее в «Доходах»» карточки направлений: «Финансы» за тот же
/// период, сразу отчёт «Доходы» в разрезе «По направлениям».
///
/// Период «Финансов» общий для всех вкладок ([financePeriodProvider]):
/// без его смены отчёт открылся бы за «Этот месяц», и цифры не совпали бы
/// с карточкой, с которой пришли.
void _openIncomeByDirection(
  BuildContext context,
  WidgetRef ref,
  DashboardDirPeriod period,
) {
  ref.read(financePeriodProvider.notifier).state = PeriodSelection.of(
    period == DashboardDirPeriod.today
        ? PeriodPreset.today
        : PeriodPreset.last7,
  );
  context.go(
    financeReportLocation(kReportIncome.id, view: kIncomeViewDirection),
  );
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
    // «Поступило сегодня» — главная цифра ([_TodayHero]) над сеткой, а не
    // плитка в ней.
    if (m != null) ...[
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
        // Целым сомом: «1 000,333 сом» точнее сома никто не читает.
        value: _somOr(m.averageCheckToday, whole: true),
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
      // Словом, а не знаком «∑»: в Golos Text его нет, и на месте знака
      // рисовался пустой квадрат. «из 1 840», а не «всего 1 840»: на самой
      // узкой телефонной сетке в две колонки плашке остаётся ~80 px, и
      // «всего 1 840» (≈ 88 px в Golos) переполняло строку плитки; «из
      // 12 840» (≈ 75 px) помещается (тест на 344 px с настоящим шрифтом).
      trend: 'из ${count(data.totalPatients)}',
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
                fontVariations: AppTypography.weight(FontWeight.w600),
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

/// Главная цифра дашборда и плитки рядом: на широком экране «Поступило
/// сегодня» — тёмная плитка слева во всю высоту сетки, на телефоне — над
/// сеткой во всю ширину.
///
/// Раньше «Поступило сегодня» была одной из восьми одинаковых плиток (только
/// темнее); теперь у неё линия за 7 дней — та же, что столбцы ниже, — и
/// видно, сегодня «как обычно» или нет.
class _TopTiles extends StatelessWidget {
  const _TopTiles({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final tiles = _kpiCards(data);
    final m = data.money.money;
    if (m == null) return KpiGrid(cards: tiles);
    final hero = _TodayHero(money: m);
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 760) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              hero,
              const SizedBox(height: KpiGrid.gap),
              KpiGrid(cards: tiles),
            ],
          );
        }
        final heroW = (c.maxWidth * 0.34).clamp(300.0, 420.0);
        final gridW = c.maxWidth - heroW - KpiGrid.gap;
        final cols = KpiGrid.columnsFor(tiles.length, gridW);
        final rows = (tiles.length / cols).ceil();
        const tileH = 118.0;
        final h = rows * tileH + (rows - 1) * KpiGrid.gap;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: heroW, height: h, child: hero),
            const SizedBox(width: KpiGrid.gap),
            Expanded(
              child: KpiGrid(cards: tiles, height: tileH),
            ),
          ],
        );
      },
    );
  }
}

/// «Поступило сегодня» — главная цифра: все платежи дня из единого расчёта
/// (`DashboardMoney.receivedToday`), спарклайн — «Поступило» тех же семи
/// дней, что на графике ниже.
///
/// Сравнения с тем же днём прошлой недели нет: дашборд читает только семь
/// дней, а изменение «к чему-то», чего не загружали, было бы выдумкой.
class _TodayHero extends StatelessWidget {
  const _TodayHero({required this.money});

  final DashboardMoney money;

  @override
  Widget build(BuildContext context) {
    final days = money.days;
    final failed = money.failedToday(LedgerMetric.received);
    final value = money.receivedToday;
    final full = value == null ? '—' : _som(value);
    const unit = ' сом';
    final number = full.endsWith(unit)
        ? full.substring(0, full.length - unit.length)
        : full;
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final partial = money.partialToday(LedgerMetric.received);
    final spark = <num?>[for (final b in days) b.received];
    return Semantics(
      container: true,
      label:
          'Поступило сегодня: ${value == null ? 'не посчитано' : '${partial ? 'не менее ' : ''}$full'}',
      child: ExcludeSemantics(
        child: Container(
          padding: narrow
              ? const EdgeInsets.fromLTRB(18, 16, 18, 16)
              : const EdgeInsets.fromLTRB(22, 20, 22, 18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[ChartHex.heroTop, ChartHex.heroBottom],
            ),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Поступило сегодня',
                style: ChartText.body(
                  13,
                  color: ChartHex.heroLabel,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (value != null && partial)
                        TextSpan(
                          text: 'не менее ',
                          style: ChartText.body(
                            16,
                            color: ChartHex.heroLabel,
                            weight: FontWeight.w600,
                          ),
                        ),
                      TextSpan(
                        text: number,
                        style: value == null
                            ? ChartText.body(
                                30,
                                color: ChartHex.heroLabel,
                                weight: FontWeight.w700,
                              )
                            : ChartText.number(
                                narrow ? 36 : 42,
                                color: Colors.white,
                                tabular: false,
                                height: 1.05,
                              ),
                      ),
                      if (value != null)
                        TextSpan(
                          text: unit,
                          style: ChartText.number(
                            narrow ? 18 : 20,
                            color: ChartHex.heroLabel,
                            tabular: false,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                failed
                    ? 'не посчитано — платежи не загрузились, это НЕ ноль'
                    : 'все платежи дня, включая оплату долгов; возвраты — '
                          'отдельно',
                style: ChartText.body(12.5, color: ChartHex.heroLabel),
              ),
              if (!narrow) const Spacer() else const SizedBox(height: 10),
              if (spark.whereType<num>().length >= 2) ...[
                Sparkline(
                  values: spark,
                  color: ChartHex.heroAccent,
                  height: narrow ? 30 : 40,
                ),
                const SizedBox(height: 4),
                Text(
                  'линия — последние $kDashboardWindowDays дней',
                  style: ChartText.body(11.5, color: ChartHex.heroLabel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Карточка «Поступления за 7 дней» — столбцы общего набора графиков по
/// разрезу «по дням» единого расчёта.
///
/// Сегодня ещё идёт — столбец заштрихован (полный столбец рядом со
/// вчерашним читался бы как провал); подписаны максимум и сегодня, остальное
/// — в подсказке и в таблице; возвраты — вниз от нуля, а не вычтены из
/// столбца.
///
/// «График | Таблица»: подписаны только максимум и сегодня, и остальные пять
/// дней раньше читались лишь из подсказки — на телефоне о ней не узнать.
/// Таблица — те же строки расчёта (`money.days`), своих сумм у неё нет.
class _RevenueChartCard extends StatefulWidget {
  const _RevenueChartCard({required this.money, this.onMore});

  final DashboardMoney money;

  /// Переход в «Финансы» за расшифровкой; `null` — раздел недоступен.
  final VoidCallback? onMore;

  @override
  State<_RevenueChartCard> createState() => _RevenueChartCardState();
}

class _RevenueChartCardState extends State<_RevenueChartCard> {
  bool _table = false;

  @override
  Widget build(BuildContext context) {
    final money = widget.money;
    final onMore = widget.onMore;
    final p = ChartPalette.of(context);
    final days = money.days;
    final narrow = MediaQuery.sizeOf(context).width < 760;
    // Платежи не прочитались — столбцы были бы нулями, и семь пустых дней
    // читались бы как «неделя без поступлений». Пишем, что данных нет.
    final failed = days.isEmpty || days.any((b) => b.received == null);
    final actions = <Widget>[
      if (onMore != null)
        TextButton(
          onPressed: onMore,
          child: const Text('Подробнее в «Финансах»'),
        ),
    ];
    if (failed) {
      return ChartCard(
        title: 'Поступления за 7 дней',
        actions: actions,
        compact: narrow,
        child: const ChartStateMessage(
          kind: ChartStateKind.failed,
          title: 'Поступления не загрузились',
          message: _kNotLoaded,
        ),
      );
    }
    // «Сегодня» — день, на который посчитан дневной расчёт, а не часы
    // экрана: данные, прочитанные в 23:59 и перерисованные после полуночи,
    // иначе теряли штриховку «ещё идёт» у своего последнего дня.
    final todayIso = DateRange.iso(money.today.range.from);
    final cols = <ColumnDatum>[
      for (final b in days)
        ColumnDatum(
          label: _dayLabel(b.key),
          above: <num?>[b.received],
          below: <num?>[b.refunds],
          running: b.key == todayIso,
        ),
    ];
    final refundsUnknown = days.any((b) => b.refunds == null);
    final partial = money.week.isPartial(LedgerMetric.received);
    final toggle = ChartSegmented<bool>(
      semanticLabel: 'Вид: график или таблица',
      options: const <(bool, String)>[(false, 'График'), (true, 'Таблица')],
      value: _table,
      onChanged: (v) => setState(() => _table = v),
    );
    return ChartCard(
      title: 'Поступления за 7 дней',
      subtitle: 'по дням, сом · возвраты — вниз от нуля',
      actions: <Widget>[toggle, ...actions],
      compact: narrow,
      legend: <ChartLegendItem>[
        ChartLegendItem('Поступило', p.income),
        ChartLegendItem('Возвраты', p.refunds),
        if (cols.any((c) => c.running))
          ChartLegendItem(
            'сегодня, ещё идёт',
            p.income,
            kind: ChartLegendKind.running,
          ),
        if (refundsUnknown)
          ChartLegendItem(
            'не загрузилось',
            p.unknownStripe,
            kind: ChartLegendKind.unknown,
          ),
      ],
      notes: <ChartNoteData>[
        if (partial)
          const ChartNoteData(
            'Платежи прочитаны не все — суммы не меньше показанных.',
          ),
        if (refundsUnknown)
          const ChartNoteData(
            'Возвраты не загрузились — под нулём «—», это НЕ ноль.',
            kind: ChartNoteKind.failed,
          ),
      ],
      child: _table
          ? _DaysTable(days: days, todayIso: todayIso)
          : ColumnChart(
              series: <ColumnSeries>[ColumnSeries('Поступило', p.income)],
              below: <ColumnSeries>[ColumnSeries('Возвраты', p.refunds)],
              columns: cols,
              height: narrow ? 200 : 230,
              tipOf: (i) {
                final b = days[i];
                return ChartTip(b.label, <ChartTipLine>[
                  ChartTipLine(
                    'поступило ${_somOr(b.received)}',
                    strong: true,
                    swatch: p.income,
                  ),
                  ChartTipLine(
                    b.refunds == null
                        ? 'возвраты — не загрузились'
                        : 'возвраты −${_som(b.refunds!)}',
                    swatch: p.refunds,
                  ),
                  if (cols[i].running)
                    const ChartTipLine('сегодня, день ещё идёт'),
                ]);
              },
            ),
    );
  }
}

/// Таблица «Поступления за 7 дней»: день, поступило, возвраты — те же
/// строки расчёта, что столбцы. Свежие сверху; неизвестное — «—», не ноль.
class _DaysTable extends StatelessWidget {
  const _DaysTable({required this.days, required this.todayIso});

  final List<LedgerBucket> days;
  final String todayIso;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final cell = ChartText.body(13, color: p.ink, tabular: true);
    final head = ChartText.body(11.5, color: p.sub, weight: FontWeight.w700);
    Widget row(Widget day, Widget received, Widget refunds, {Key? key}) =>
        Container(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.grid)),
          ),
          child: Row(
            children: [
              Expanded(child: day),
              SizedBox(width: 120, child: received),
              SizedBox(width: 110, child: refunds),
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row(
          Text('День', style: head),
          Text('Поступило', textAlign: TextAlign.right, style: head),
          Text('Возвраты', textAlign: TextAlign.right, style: head),
        ),
        for (final b in days.reversed)
          row(
            key: ValueKey<String>('dash-day-row-${b.key}'),
            Text(
              b.key == todayIso
                  ? '${_dayLabel(b.key)} · ещё идёт'
                  : _dayLabel(b.key),
              style: ChartText.body(13, color: p.ink, weight: FontWeight.w600),
            ),
            Text(_somOr(b.received), textAlign: TextAlign.right, style: cell),
            // Неизвестно — «—»; нуль при полных данных — «0 сом»: это
            // разные вещи, и таблица их не смешивает.
            Text(
              b.refunds == null
                  ? '—'
                  : (b.refunds! > 0 ? '−${_som(b.refunds!)}' : _som(0)),
              textAlign: TextAlign.right,
              style: cell.copyWith(color: p.sub),
            ),
          ),
      ],
    );
  }
}

/// Подпись дня на оси: «Пн 01».
String _dayLabel(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  return '${_weekday(d)} ${d.day.toString().padLeft(2, '0')}';
}

/// «Способы оплаты сегодня»: тонкая полоса долей в постоянном порядке
/// способов и строки с суммами + строка возвратов и чистых поступлений.
/// Цвета способов — общие с «Финансами» и отчётами (наличные — бирюза,
/// карта — фиолетовый, перевод — охра, не распознан — серый).
class _MethodsCard extends StatelessWidget {
  const _MethodsCard({required this.money});

  final DashboardMoney money;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final by = money.receivedByMethodToday;
    // Платежи не прочитались: плашки «Наличные: 0 сом» напечатали бы ровно
    // тот ноль, которого не было.
    if (by == null) {
      return ChartCard(
        title: 'Способы оплаты сегодня',
        compact: narrow,
        child: const _NotLoadedText(),
      );
    }
    final refunds = money.refundsToday;
    final net = money.netToday;
    final parts = <(String, String, num)>[
      for (final m in kPayMethods) (m, kPayMethodLabels[m]!, by.of(m)),
      // Сумма без распознанного способа — отдельной строкой, а не
      // растворённой в «наличных».
      if (by.other != 0) (kPayUnknownMethod, kPayUnknownLabel, by.other),
    ];
    final total = parts.fold<num>(0, (s, x) => s + (x.$3 > 0 ? x.$3 : 0));
    return ChartCard(
      title: 'Способы оплаты сегодня',
      compact: narrow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (total > 0) ...[
            SegmentedBar(
              tall: false,
              segments: <BarSegment>[
                for (final (key, label, v) in parts)
                  BarSegment(label, v, p.tone(methodTone(key))),
              ],
            ),
            const SizedBox(height: 6),
          ],
          for (final (key, label, v) in parts)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.grid)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: p.tone(methodTone(key)),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      total > 0 && v > 0
                          ? '$label · ${chartPercent(v / total * 100)}'
                          : label,
                      style: ChartText.body(13.5, color: p.ink),
                    ),
                  ),
                  Text(_som(v), style: ChartText.number(13.5, color: p.ink)),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Text(
            refunds == null
                ? 'Возвраты не загрузились — чистые поступления неизвестны.'
                : refunds > 0
                ? 'Возвраты: −${_som(refunds)}  ·  '
                      'Чистые поступления: ${_somOr(net)}'
                : 'Возвратов сегодня нет.',
            style: ChartText.body(12.5, color: p.sub),
          ),
        ],
      ),
    );
  }
}

/// Порядок статусов приёма — по ходу работы, а не по числу: регистрация →
/// оплата → завершение, затем отменённые и неявки.
const List<String> kVisitWorkflow = <String>[
  kVisitAwaitingPayment,
  kVisitPaid,
  kVisitDone,
  kVisitCancelled,
  kVisitNoShow,
];

/// Цвет и значок статуса приёма. Это СОСТОЯНИЯ, поэтому цвета состояний
/// (ждёт — янтарь, завершён — зелёный, неявка — красный), и всегда со
/// значком и словом рядом.
(Color, IconData) visitStatusStyle(String status) => switch (status) {
  kVisitAwaitingPayment => (ChartHex.warn, Icons.hourglass_bottom),
  kVisitPaid => (ChartHex.accrued, Icons.payments_outlined),
  kVisitDone => (ChartHex.good, Icons.check_circle_outline),
  kVisitNoShow => (ChartHex.bad, Icons.person_off_outlined),
  _ => (ChartHex.other, Icons.block),
};

/// «Приёмы сегодня»: высокая полоса по статусам в порядке работы и строки
/// со значком, числом и долей. Части складываются в «Приёмов» плитки:
/// отменённые и неявки — тоже частями полосы, а не пропадают.
class _VisitsCard extends ConsumerWidget {
  const _VisitsCard({required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ChartPalette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 760;
    // Без кассы стадии оплаты нет: «ждёт оплаты» там значит просто
    // «зарегистрирован», а «Оплачено» всегда было бы нулём.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    String label(String st) => st == kVisitAwaitingPayment && !paymentsOn
        ? 'Зарегистрирован'
        : (kVisitStatusLabels[st] ?? st);
    final by = data.visitsByStatus;
    final order = <String>[
      for (final st in kVisitWorkflow)
        if (st == kVisitAwaitingPayment ||
            st == kVisitDone ||
            (st == kVisitPaid && paymentsOn) ||
            (by[st] ?? 0) > 0)
          st,
      for (final st in by.keys)
        if (!kVisitWorkflow.contains(st) && (by[st] ?? 0) > 0) st,
    ];
    final total = data.visitsCountToday;
    Widget body;
    // Проверка сбоя — ДО проверки на ноль: при упавшем запросе счётчик
    // остаётся 0, и экран утверждал «приёмов ещё не было».
    if (data.failed(DashboardRepository.sVisits)) {
      body = const _NotLoadedText();
    } else if (total == 0) {
      body = Text(
        'Сегодня приёмов ещё не было',
        style: ChartText.body(13.5, color: p.sub),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedBar(
            format: (v) => formatInt(v.round()),
            semanticLabel:
                'Приёмов $total: ${order.map((st) => '${label(st)} ${by[st] ?? 0}').join(', ')}',
            segments: <BarSegment>[
              for (final st in order)
                BarSegment(
                  label(st),
                  by[st] ?? 0,
                  visitStatusStyle(st).$1,
                  text: '${by[st] ?? 0}',
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              for (final st in order)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      visitStatusStyle(st).$2,
                      size: 16,
                      color: visitStatusStyle(st).$1,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${label(st)}: ${by[st] ?? 0}',
                      style: ChartText.body(
                        13,
                        color: p.ink,
                        weight: FontWeight.w600,
                        tabular: true,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
      );
    }
    return ChartCard(
      title: 'Приёмы сегодня',
      subtitle: total > 0 && !data.failed(DashboardRepository.sVisits)
          ? 'всего ${formatInt(total)} · по ходу работы'
          : null,
      compact: narrow,
      child: body,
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
                Text(
                  'Склад',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontVariations: AppTypography.weight(FontWeight.w700),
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
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          fontVariations: AppTypography.weight(FontWeight.w600),
          color: AppColors.red,
        ),
      ),
    );
  }
}
