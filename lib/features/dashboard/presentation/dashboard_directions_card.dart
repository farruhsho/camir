import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/charts/charts.dart';
import '../../../core/export/xlsx_export.dart' show saveXlsxBytes;
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../audit/data/audit_repository.dart' show logAudit;
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../finance/data/service_kpi_load.dart';
import '../../finance/domain/service_contribution.dart' show KpiSourceState;
import '../../finance/presentation/finance_states.dart' show financeMoney;
import '../../finance/presentation/reports/report_view.dart'
    show directionSourcesOf;
import '../../finance/reports/report_engine.dart' show ReportRow;
import '../../finance/reports/report_income_direction.dart';
import '../../referrals/data/referral_kinds_repository.dart'
    show allReferralKindsProvider;
import '../domain/dashboard_directions.dart';
import '../domain/dashboard_money.dart';

String _som(num v) => financeMoney(v);

/// Прайс читать можно: то же условие, что у правил `services` и у
/// [planServiceKpi] (`services.read` или приём оплаты).
bool canReadPriceList(AuthUser? user) =>
    (user?.can('services.read') ?? false) ||
    (user?.can('payments.create') ?? false);

/// Источники направлений для карточки дашборда.
///
/// Без права на прайс НИЧЕГО не читается — ни прайс, ни справочник:
/// правила отказали бы, а разбивка без прайса всё равно невозможна; карточка
/// говорит это словами ([directionsUnavailableReason]).
final dashboardDirectionSourcesProvider =
    Provider.autoDispose<DirectionSources>((ref) {
      final user = ref.watch(authControllerProvider).user;
      if (!canReadPriceList(user)) {
        return const DirectionSources(catalog: KpiSourceState.denied);
      }
      return directionSourcesOf(
        ref.watch(
          serviceKpiSourcesProvider(
            ServiceKpiQuery(
              clinicId: ClinicScope.current ?? '',
              catalogOnly: true,
            ),
          ),
        ),
        ref.watch(allReferralKindsProvider),
      );
    });

/// Карточка «Выручка по направлениям» дашборда: строки разреза «Доходы →
/// По направлениям» за сегодня или за неделю дашборда, доли, возвраты,
/// итог со сверкой с главной цифрой и выгрузка в Excel.
///
/// Показывается тем, кто видит деньги дашборда (её рисуют только при
/// посчитанном [DashboardMoney]); группировки своей нет —
/// [dashboardDirectionsOf].
class DashboardDirectionsCard extends ConsumerStatefulWidget {
  const DashboardDirectionsCard({
    super.key,
    required this.money,
    this.clinicLabel = '',
    this.onOpenReport,
  });

  final DashboardMoney money;
  final String clinicLabel;

  /// Открыть «Доходы → По направлениям» за тот же период; `null` —
  /// «Финансы» недоступны (нет права или раздела в меню).
  final ValueChanged<DashboardDirPeriod>? onOpenReport;

  @override
  ConsumerState<DashboardDirectionsCard> createState() =>
      _DashboardDirectionsCardState();
}

class _DashboardDirectionsCardState
    extends ConsumerState<DashboardDirectionsCard> {
  DashboardDirPeriod _period = DashboardDirPeriod.today;
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final user = ref.watch(authControllerProvider).user;
    final sources = ref.watch(dashboardDirectionSourcesProvider);
    final d = dashboardDirectionsOf(
      widget.money,
      sources,
      period: _period,
      clinicLabel: widget.clinicLabel,
    );
    final canExport = user?.can('finance.export') ?? false;
    final empty = d.emptyText;
    final onOpen = widget.onOpenReport;
    final actions = <Widget>[
      ChartSegmented<DashboardDirPeriod>(
        semanticLabel: 'Период разбивки по направлениям',
        options: <(DashboardDirPeriod, String)>[
          for (final e in kDashboardDirPeriodLabels.entries) (e.key, e.value),
        ],
        value: _period,
        onChanged: (v) => setState(() => _period = v),
      ),
      // Выгрузка — только когда есть строки: файл «разбивка недоступна»
      // никому не нужен, а пустой лист выглядел бы как «ничего не было».
      if (canExport && empty == null)
        TextButton.icon(
          key: const ValueKey<String>('dash-dir-excel'),
          onPressed: _busy ? null : () => _export(d, user),
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.grid_on_outlined, size: 18),
          label: const Text('Excel'),
        ),
      if (onOpen != null)
        TextButton(
          onPressed: () => onOpen(_period),
          child: const Text('Подробнее в «Доходах»'),
        ),
    ];

    // Неполнота словами. То, что уже сказано жёлтой плашкой вверху экрана,
    // не повторяется: одна и та же фраза дважды читается как два сбоя.
    final top = widget.money.warnings.toSet();
    final own = <String>[
      for (final w in d.data.warnings)
        if (!top.contains(w) && w != d.unavailable) w,
    ];
    final skipped = d.data.warnings.any(top.contains);
    final kind = d.hasFailed ? ChartNoteKind.failed : ChartNoteKind.partial;
    final notes = d.unavailable != null
        ? const <ChartNoteData>[]
        : <ChartNoteData>[
            for (final w in own) ChartNoteData(w, kind: kind),
            if (skipped)
              ChartNoteData(
                'Данные неполные — что именно не прочитано, сказано в '
                'плашке вверху экрана.',
                kind: kind,
              ),
          ];

    return ChartCard(
      title: kDashboardDirTitle,
      subtitle:
          '${_period == DashboardDirPeriod.today ? 'сегодня' : 'за $kDashboardWindowDays дней'}'
          ' (${d.periodText}) · начислено по строкам чеков и счетов',
      actions: actions,
      compact: narrow,
      notes: notes,
      footer: empty == null ? d.reconciliation(_som) : null,
      child: empty != null
          ? _Message(text: empty, sources: sources, failed: d.hasFailed)
          : _Rows(d: d, palette: p),
    );
  }

  Future<void> _export(DashboardDirections d, AuthUser? user) async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    final who = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : (user?.email ?? 'Сотрудник');
    setState(() => _busy = true);
    try {
      final meta = d.exportMeta(
        generatedAt: DateTime.now(),
        generatedBy: who,
        som: _som,
      );
      await saveXlsxBytes(
        fileName: d.fileName,
        bytes: d.workbook(
          generatedAt: meta.generatedAt,
          generatedBy: who,
          som: _som,
        ),
      );
      // Финансовая выгрузка уходит из системы — кто и что выгрузил, в
      // журнал (как у выгрузки отчётов «Финансов»).
      unawaited(
        logAudit(
          module: 'finance',
          entity: 'report',
          entityId: 'dashboard_directions',
          action: 'export',
          summary:
              'Выгрузка «$kDashboardDirTitle» за ${d.periodText} — Excel, '
              'строк: ${d.table.rowCount}',
        ),
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            meta.incomplete
                ? 'Файл сформирован с пометкой «данные неполные».'
                : 'Файл сформирован.',
          ),
        ),
      );
    } catch (e, st) {
      unawaited(
        reportError(
          e,
          module: 'dashboard',
          operation: 'directions_export',
          stack: st,
        ),
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Выгрузка не удалась: ${friendlyError(e)}')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// Вместо строк — почему их нет: грузится, нет права, не загрузилось или
/// за период действительно пусто.
class _Message extends StatelessWidget {
  const _Message({
    required this.text,
    required this.sources,
    required this.failed,
  });

  final String text;
  final DirectionSources sources;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final Widget icon;
    if (sources.loading) {
      icon = const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else {
      icon = Icon(
        sources.catalog == KpiSourceState.denied
            ? Icons.lock_outline
            : (failed || !sources.catalogUsable)
            ? Icons.cloud_off_outlined
            : Icons.bar_chart_outlined,
        size: 18,
        color: p.sub,
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 1), child: icon),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: ChartText.body(13.5, color: p.sub)),
        ),
      ],
    );
  }
}

/// Строки разреза в порядке отчёта и итог.
class _Rows extends StatelessWidget {
  const _Rows({required this.d, required this.palette});

  final DashboardDirections d;
  final ChartPalette palette;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final accrued = d.accrued;
    final refunds = d.refunds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in d.rows) _line(r),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Итого по направлениям',
                  style: ChartText.body(
                    13.5,
                    color: p.ink,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                accrued == null
                    ? '—'
                    : '${d.accruedPartial ? 'не менее ' : ''}${_som(accrued)}',
                key: const ValueKey<String>('dash-dir-total'),
                style: ChartText.number(15, color: p.ink),
              ),
            ],
          ),
        ),
        if (refunds == null || refunds != 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              refunds == null
                  ? 'Возвраты не загрузились — «за вычетом возвратов» '
                        'неизвестно.'
                  : 'Возвраты: −${d.refundsPartial ? 'не менее ' : ''}'
                        '${_som(refunds)}  ·  за вычетом возвратов: '
                        '${financeMoney(d.net)}',
              style: ChartText.body(12.5, color: p.sub),
            ),
          ),
      ],
    );
  }

  Widget _line(ReportRow r) {
    final p = palette;
    final name = r['name']?.toString() ?? '';
    final accrued = r['accrued'] as num?;
    final share = r['share'] as num?;
    final refunds = r['refunds'] as num?;
    final direction = isDirectionKey(r.id);
    // «Возвраты без разбивки» — только возвраты: начислений в этой строке
    // не бывает по устройству разреза, и «0 сом» на месте суммы читалось
    // бы как «направление без выручки».
    final refundsOnly = r.id == kDirRefundsKey;
    final amount = refundsOnly
        ? (refunds == null ? '—' : '−${_som(refunds)}')
        : (accrued == null ? '—' : _som(accrued));
    return Container(
      key: ValueKey<String>('dash-dir-row-${r.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.grid)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  name,
                  style: ChartText.body(
                    13.5,
                    color: direction ? p.ink : p.sub,
                    weight: direction ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (share != null && !refundsOnly)
                SizedBox(
                  width: 64,
                  child: Text(
                    chartPercent(share.toDouble()),
                    textAlign: TextAlign.right,
                    style: ChartText.body(12.5, color: p.sub, tabular: true),
                  ),
                ),
              const SizedBox(width: 12),
              Text(amount, style: ChartText.number(13.5, color: p.ink)),
            ],
          ),
          if (direction && share != null && share > 0) ...[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 4,
                child: Stack(
                  children: [
                    Positioned.fill(child: ColoredBox(color: p.track)),
                    FractionallySizedBox(
                      widthFactor: (share / 100).clamp(0, 1).toDouble(),
                      child: ColoredBox(color: p.accrued),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (!refundsOnly && (refunds == null || refunds > 0))
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                refunds == null
                    ? 'возвраты — не загрузились'
                    : 'возвраты −${_som(refunds)}',
                style: ChartText.body(12, color: p.sub),
              ),
            ),
        ],
      ),
    );
  }
}
