import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/module_access.dart';
import '../../../../core/theme/app_colors.dart';
import '../finance_colors.dart';
import '../../../../core/utils/period_presets.dart' show periodLabel;
import '../../../auth/application/auth_controller.dart';
import '../../domain/finance_ledger.dart';
import '../../reports/report_definitions.dart';
import '../../reports/report_engine.dart';
import '../finance_states.dart';
import 'report_view.dart';
import 'report_visual_view.dart' show ReportVisualPrefs;

/// Вкладка «Отчёты» — центр бухгалтерских отчётов (PLAN.md §5).
///
/// Список из 14 отчётов карточками → открытый отчёт с отбором, поиском,
/// сортировкой, группировкой, итогами, расшифровкой строки и выгрузкой в
/// Excel, PDF и на печать. Период — общий для «Финансов» (полоса сверху):
/// сменили период — пересчитались и список, и открытый отчёт.
///
/// Данные — тот же расчёт ([FinanceLedger]), что у «Обзора» и «Смен»:
/// отчёт ничего не читает сам, кроме журнала изменений для «Аудита
/// действий», и тот — только когда этот отчёт открыт.
class FinanceReportsTab extends ConsumerStatefulWidget {
  const FinanceReportsTab({super.key});

  @override
  ConsumerState<FinanceReportsTab> createState() => _FinanceReportsTabState();
}

class _FinanceReportsTabState extends ConsumerState<FinanceReportsTab>
    with AutomaticKeepAliveClientMixin {
  String? _open;

  /// Вид каждого отчёта (отбор, поиск, сортировка, группировка) — здесь, а
  /// не в самом отчёте.
  ///
  /// ЗАЧЕМ. Открытый отчёт рисуется внутри [FinanceLedgerScope], и при смене
  /// периода тот на время загрузки показывает скелет вместо отчёта —
  /// состояние отчёта уничтожалось, и бухгалтер, сменив «Этот месяц» на
  /// «Прошлый», заново выставлял отбор, группировку и поиск. То же было при
  /// переходе на «Обзор» и обратно: вкладки в TabBarView строятся заново.
  /// Вкладка держится живой ([wantKeepAlive]), а вид отчётов — на её уровне.
  final Map<String, ReportViewState> _views = <String, ReportViewState>{};

  /// Выбор на графиках каждого отчёта («График | Таблица», вариант) —
  /// здесь же и по той же причине.
  final Map<String, ReportVisualPrefs> _visuals = <String, ReportVisualPrefs>{};

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final user = ref.watch(authControllerProvider).user;
    // Отчёт с правом или модулем, которых нет, не показывается и НЕ
    // запрашивается; почему его нет — сказано словами под списком.
    final available = <ReportDefinition>[];
    final hidden = <String>[];
    for (final d in kFinanceReports) {
      final perm = d.permission;
      final mod = d.module;
      if (perm != null && !(user?.can(perm) ?? false)) {
        hidden.add('«${d.title}» — нет права на журнал изменений.');
        continue;
      }
      if (mod != null && !ref.watch(moduleOnProvider(mod))) {
        hidden.add('«${d.title}» — у клиники выключен модуль журнала.');
        continue;
      }
      available.add(d);
    }
    ReportDefinition? open;
    for (final d in available) {
      if (d.id == _open) open = d;
    }

    return FinanceLedgerScope(
      errorTitle: 'Отчёты',
      skeleton: const FinanceSkeleton(tiles: 6, chart: false, rows: 2),
      builder: (context, v) {
        if (open != null) {
          final id = open.id;
          return ReportView(
            key: ValueKey<String>(id),
            def: open,
            view: v,
            initialState: _views[id],
            onStateChanged: (s) => _views[id] = s,
            initialVisualPrefs: _visuals[id],
            onVisualPrefsChanged: (p) => _visuals[id] = p,
            onBack: () => setState(() => _open = null),
          );
        }
        return _ReportList(
          view: v,
          reports: available,
          hidden: hidden,
          onOpen: (id) => setState(() => _open = id),
        );
      },
    );
  }
}

class _ReportList extends StatelessWidget {
  const _ReportList({
    required this.view,
    required this.reports,
    required this.hidden,
    required this.onOpen,
  });

  final FinanceView view;
  final List<ReportDefinition> reports;
  final List<String> hidden;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context) {
    final l = view.current;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth - 32;
        final perRow = w >= 1100 ? 3 : (w >= 680 ? 2 : 1);
        final cardW = (w - (perRow - 1) * 12) / perRow;
        // Четырнадцать карточек — строим все сразу, а не лениво: список
        // короткий, а поиск глазами (и тестом) по невидимой ещё карточке
        // иначе ничего бы не находил.
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FinanceIncompleteBanner(
                ledger: l,
                notes: view.load.allNotes,
                info: view.load.info,
              ),
              const SizedBox(height: 4),
              Text(
                'Бухгалтерские отчёты',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: context.fc.ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Период: ${periodLabel(l.range, bare: true)}. Откройте отчёт — '
                'в нём отбор, поиск, сортировка, группировка, расшифровка строк '
                'и выгрузка.',
                style: TextStyle(fontSize: 13, color: context.fc.sub),
              ),
              for (final g in kReportGroups)
                if (reports.any((r) => r.group == g)) ...[
                  const SizedBox(height: 18),
                  Text(
                    g.toUpperCase(),
                    style: TextStyle(
                      fontSize: 11.5,
                      letterSpacing: .6,
                      fontWeight: FontWeight.w800,
                      color: context.fc.sub,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final r in reports.where((r) => r.group == g))
                        SizedBox(
                          width: cardW,
                          child: _ReportCard(
                            def: r,
                            figure: _figureOf(r, l, view),
                            onTap: () => onOpen(r.id),
                          ),
                        ),
                    ],
                  ),
                ],
              if (hidden.isNotEmpty) ...[
                const SizedBox(height: 16),
                for (final h in hidden)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline,
                          size: 15,
                          color: context.fc.muted,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Недоступен отчёт $h',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: context.fc.sub,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Ключевая цифра карточки — из итогов того же расчёта. `null` в значении —
/// «не посчитано», и карточка так и пишет.
ReportFigure? _figureOf(ReportDefinition d, FinanceLedger l, FinanceView v) {
  final t = l.totals;
  return switch (d.id) {
    'income' => ReportFigure('Начислено', t.accrued),
    'expenses' => ReportFigure('Расходы', t.expensesTotal),
    'cashflow' => ReportFigure('Чистые поступления', t.netReceipts),
    'cashbook' => ReportFigure(
      'Движение наличных',
      t.cashMovement,
      signed: true,
    ),
    'shifts' => ReportFigure(
      'Смен',
      l.completeness.isFailed(kSecShifts)
          ? null
          : l.shiftLines.where((s) => s.shift != null).length,
      type: ReportValueType.number,
    ),
    'methods' => ReportFigure('Поступило', t.receivedTotal),
    'refunds' => ReportFigure('Возвраты', t.refundsTotal),
    'receivables' =>
      v.load.input.receivables == null
          ? null
          : ReportFigure('Задолженность', t.receivablesTotal),
    'performers' || 'services' => ReportFigure('Начислено', t.accrued),
    'clinics' => ReportFigure(
      'Клиник',
      v.load.clinics.length,
      type: ReportValueType.number,
    ),
    'cashiers' => ReportFigure(
      'Платежей',
      t.paymentsCount,
      type: ReportValueType.number,
    ),
    'registry' => ReportFigure(
      'Операций',
      l.operations.length,
      type: ReportValueType.number,
    ),
    _ => null,
  };
}

class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.def, required this.onTap, this.figure});

  final ReportDefinition def;
  final ReportFigure? figure;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final f = figure;
    String? value;
    if (f != null) {
      final x = f.value;
      value = x == null
          ? 'не посчитано'
          : (f.type == ReportValueType.money
                ? reportMoney(x, currency: true, signed: f.signed)
                : reportNumber(x));
    }
    return Semantics(
      button: true,
      child: Material(
        color: context.fc.surface,
        borderRadius: BorderRadius.circular(AppColors.rCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppColors.rCard),
          onTap: onTap,
          hoverColor: context.fc.accentBg,
          child: Container(
            constraints: const BoxConstraints(minHeight: 132),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppColors.rCard),
              border: Border.all(color: context.fc.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ReportNumberBadge(number: def.number),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        def.title,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: context.fc.ink,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: context.fc.muted,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  def.description,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    color: context.fc.sub,
                  ),
                ),
                if (f != null && value != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text(
                        '${f.label}: ',
                        style: TextStyle(fontSize: 12.5, color: context.fc.sub),
                      ),
                      Flexible(
                        child: Text(
                          value,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: f.value == null
                                ? context.fc.muted
                                : context.fc.ink,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
