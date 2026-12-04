import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/module_access.dart';
import 'finance_colors.dart';
import '../../auth/application/auth_controller.dart';
import '../application/finance_providers.dart';
import 'kkm/kkm_screen.dart';
import 'overview/overview_tab.dart';
import 'period_bar.dart';
import 'reports/reports_tab.dart';
import 'shifts/shifts_tab.dart';

/// Ширина, ниже которой вкладки «Финансов» прокручиваются.
const double kFinanceTabsNarrow = 600;

/// Вкладка раздела и её права.
class _FinanceTab {
  const _FinanceTab(this.label, this.icon, this.body, {this.periodBar = true});

  final String label;
  final IconData icon;
  final Widget body;

  /// Показывать ли полосу периода: у ККМ свой список смен, и полоса,
  /// которая на него не влияет, была бы неработающим фильтром.
  final bool periodBar;
}

/// Адрес «Финансов» с открытым отчётом [reportId] (и разрезом [view]):
/// `/finance?report=income&view=direction`.
///
/// ЗАЧЕМ. «Подробнее» на дашборде раньше вело на «Обзор», и отчёт с
/// нужным разрезом приходилось искать руками — «Доходы», затем «Разрез»,
/// затем «По направлениям». Параметры адреса, а не общее состояние: адрес
/// ничего не помнит после выхода и не требует сброса при смене клиники.
String financeReportLocation(String reportId, {String? view}) => Uri(
  path: '/finance',
  queryParameters: <String, String>{'report': reportId, 'view': ?view},
).toString();

/// Раздел «Финансы и аналитика» (`/finance`, модуль `finance`).
///
/// Вкладки по правам: «Обзор», «Смены», «Отчёты» — `finance.view`; «ККМ» —
/// `kkm.manage` или `finance.view`, и только при модуле «ККМ»
/// ([kkmEnabledProvider]): клиника без кассового аппарата вкладки не видит.
/// Период — общий для вкладок ([financePeriodProvider]); вкладки берут его
/// сами.
///
/// [openReport] — открыть сразу вкладку «Отчёты» с этим отчётом
/// ([financeReportLocation]); [reportView] — его разрез. Отчёт, которого
/// нет в списке (нет права, выключен модуль, неизвестный id), не
/// открывается — показывается список с причинами, как обычно.
class FinanceScreen extends ConsumerWidget {
  const FinanceScreen({super.key, this.openReport, this.reportView});

  final String? openReport;
  final String? reportView;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authControllerProvider).user;
    final canView = user?.can('finance.view') ?? false;
    final canKkm =
        ref.watch(kkmEnabledProvider) &&
        (canView || (user?.can('kkm.manage') ?? false));
    if (!canView && !canKkm) {
      return Scaffold(
        backgroundColor: context.fc.canvas,
        appBar: AppBar(title: const Text('Финансы')),
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен сотрудникам с правом на финансовую аналитику.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.fc.sub),
            ),
          ),
        ),
      );
    }

    // Расчёт периода держим живым, пока открыт раздел: вкладки строятся и
    // уничтожаются при переключении, и без слушателя autoDispose-провайдер
    // перечитывал бы весь период при каждом переходе между вкладками.
    if (canView) {
      ref.listen(currentLedgerProvider, (_, _) {});
      ref.listen(previousLedgerProvider, (_, _) {});
    }

    final tabs = <_FinanceTab>[
      if (canView)
        const _FinanceTab(
          'Обзор',
          Icons.insights_outlined,
          FinanceOverviewTab(),
        ),
      if (canView)
        const _FinanceTab(
          'Смены',
          Icons.point_of_sale_outlined,
          FinanceShiftsTab(),
        ),
      if (canKkm)
        const _FinanceTab(
          'ККМ',
          Icons.receipt_long_outlined,
          KkmScreen(embedded: true),
          periodBar: false,
        ),
      if (canView)
        _FinanceTab(
          'Отчёты',
          Icons.table_chart_outlined,
          FinanceReportsTab(
            initialReport: openReport,
            initialFilters: <String, String?>{
              if (reportView != null) 'view': reportView,
            },
          ),
        ),
    ];
    final reportsIndex = tabs.indexWhere((t) => t.label == 'Отчёты');
    final narrow = MediaQuery.sizeOf(context).width < kFinanceTabsNarrow;

    return DefaultTabController(
      // Набор вкладок зависит от прав: другой набор — другой контроллер,
      // иначе индекс выбранной вкладки указал бы не туда.
      // Отчёт из адреса — в ключе: переход с дашборда на уже открытые
      // «Финансы» иначе сохранил бы прежнюю вкладку.
      key: ValueKey<String>(
        '${tabs.map((t) => t.label).join('|')}#${openReport ?? ''}'
        '#${reportView ?? ''}',
      ),
      length: tabs.length,
      initialIndex: openReport != null && reportsIndex >= 0 ? reportsIndex : 0,
      child: Scaffold(
        backgroundColor: context.fc.canvas,
        appBar: AppBar(
          title: const Text('Финансы и аналитика'),
          bottom: TabBar(
            isScrollable: narrow,
            tabAlignment: narrow ? TabAlignment.start : TabAlignment.fill,
            tabs: <Widget>[
              // На телефоне — без значков: полоса периода и так забирает
              // высоту, а подпись вкладки понятна и без картинки.
              for (final t in tabs)
                Tab(icon: narrow ? null : Icon(t.icon), text: t.label),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: Builder(
            builder: (context) {
              final controller = DefaultTabController.of(context);
              return Column(
                children: [
                  AnimatedBuilder(
                    animation: controller,
                    builder: (context, _) => tabs[controller.index].periodBar
                        ? const FinancePeriodBar()
                        : const SizedBox.shrink(),
                  ),
                  Expanded(
                    child: TabBarView(
                      children: <Widget>[for (final t in tabs) t.body],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
