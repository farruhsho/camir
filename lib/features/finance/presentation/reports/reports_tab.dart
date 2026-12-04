import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/auth/clinic_types.dart' show moduleInfo;
import '../../../../core/auth/module_access.dart';
import '../../../../core/charts/charts.dart';
import '../../../../core/theme/app_typography.dart';
import '../finance_colors.dart';
import '../../../../core/utils/period_presets.dart' show periodLabel;
import '../../../auth/application/auth_controller.dart';
import '../../../staff/presentation/staff_tile.dart' show kPermissionLabels;
import '../../domain/finance_ledger.dart';
import '../../reports/report_definitions.dart';
import '../../reports/report_engine.dart';
import '../finance_states.dart';
import 'report_view.dart';
import 'report_visual_view.dart' show ReportVisualPrefs;

/// Вкладка «Отчёты» — центр бухгалтерских отчётов (PLAN.md §5).
///
/// Список из 15 отчётов карточками → открытый отчёт с отбором, поиском,
/// сортировкой, группировкой, итогами, расшифровкой строки и выгрузкой в
/// Excel, PDF и на печать. Период — общий для «Финансов» (полоса сверху):
/// сменили период — пересчитались и список, и открытый отчёт.
///
/// Данные — тот же расчёт ([FinanceLedger]), что у «Обзора» и «Смен»:
/// отчёт ничего не читает сам, кроме журнала изменений для «Аудита
/// действий», и тот — только когда этот отчёт открыт.
class FinanceReportsTab extends ConsumerStatefulWidget {
  const FinanceReportsTab({
    super.key,
    this.initialReport,
    this.initialFilters = const <String, String?>{},
  });

  /// Отчёт, открытый сразу (переход с дашборда по адресу
  /// `/finance?report=…`).
  final String? initialReport;

  /// Его отбор с самого начала — например, `view: direction`.
  final Map<String, String?> initialFilters;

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
  void initState() {
    super.initState();
    final r = widget.initialReport;
    if (r != null) {
      // Недоступный отчёт build не откроет: _open сверяется со списком
      // доступных, как и при нажатии на карточку.
      _open = r;
      if (widget.initialFilters.isNotEmpty) {
        _views[r] = ReportViewState(filters: widget.initialFilters);
      }
    }
  }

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
        hidden.add(reportHiddenReason(d, moduleOff: false));
        continue;
      }
      if (mod != null && !ref.watch(moduleOnProvider(mod))) {
        hidden.add(reportHiddenReason(d, moduleOff: true));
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

/// Почему отчёт [d] скрыт — его СВОИМИ словами ([ReportDefinition.deniedReason],
/// [ReportDefinition.moduleOffReason]).
///
/// Раньше причина была зашита одна на всех: «нет права на журнал
/// изменений» и «выключен модуль журнала» — правда только для «Аудита
/// действий». Отчёт с другим правом или модулем получил бы чужую причину,
/// и человек просил бы у администратора не то право.
///
/// Без своих слов — названия права и модуля по-русски, как в карточке
/// сотрудника и в списке модулей клиники: «нет права «inventory.read»»
/// человеку ничего не говорит, и просить у администратора нечего.
String reportHiddenReason(ReportDefinition d, {required bool moduleOff}) {
  final module = d.module;
  final permission = d.permission;
  final moduleName =
      (module == null ? null : moduleInfo(module)?.label) ?? module;
  final permissionName = kPermissionLabels[permission] ?? permission;
  final why = moduleOff
      ? (d.moduleOffReason ?? 'у клиники выключен модуль «$moduleName»')
      : (d.deniedReason ?? 'нет права «$permissionName»');
  return '«${d.title}» — $why.';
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
        // Пятнадцать карточек — строим все сразу, а не лениво: список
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
              // Ось wght вместе с весом: Golos Text переменный, и без оси
              // заголовок рисовался обычным начертанием с дорисованной
              // жирностью (см. AppTypography).
              Text(
                'Бухгалтерские отчёты',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  fontVariations: AppTypography.weight(FontWeight.w800),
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
                      fontVariations: AppTypography.weight(FontWeight.w800),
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
/// «не посчитано», и карточка так и пишет. Посчитана по неполным данным —
/// оговорка в `hint` ([_partialHint]) едет вместе с цифрой.
ReportFigure? _figureOf(ReportDefinition d, FinanceLedger l, FinanceView v) {
  final f = _baseFigureOf(d, l, v);
  if (f == null || f.value == null) return f;
  final hint = _partialHint(d.id, l);
  return hint == null
      ? f
      : ReportFigure(
          f.label,
          f.value,
          type: f.type,
          signed: f.signed,
          hint: hint,
        );
}

/// Оговорка к цифре карточки, посчитанной по неполным данным; `null` —
/// данные полные.
///
/// ЗАЧЕМ. Цифра карточки стала крупной, а при усечённых платежах
/// печаталась без оговорки — «1 120 600 сом» читалось как полный итог, и
/// только полоса над списком говорила, что это не так. Суммы и счётчики по
/// неполным данным — «не менее»; разности (чистые поступления, движение
/// наличных) по неполным данным сдвигаются в любую сторону.
String? _partialHint(String id, FinanceLedger l) {
  const atLeast = 'не менее — данные неполные';
  const approx = 'по неполным данным — может измениться';
  final c = l.completeness;
  return switch (id) {
    'income' ||
    'performers' ||
    'services' ||
    'service_kpi' => l.isPartial(LedgerMetric.accrued) ? atLeast : null,
    'expenses' => l.isPartial(LedgerMetric.expenses) ? atLeast : null,
    'methods' ||
    'cashiers' => l.isPartial(LedgerMetric.received) ? atLeast : null,
    'refunds' => l.isPartial(LedgerMetric.refunds) ? atLeast : null,
    'receivables' => l.isPartial(LedgerMetric.receivables) ? atLeast : null,
    'cashflow' => l.isPartial(LedgerMetric.netReceipts) ? approx : null,
    'cashbook' => l.isPartial(LedgerMetric.cashMovement) ? approx : null,
    'shifts' => c.isPartial(kSecShifts) ? atLeast : null,
    'registry' => c.isComplete ? null : atLeast,
    _ => null,
  };
}

ReportFigure? _baseFigureOf(
  ReportDefinition d,
  FinanceLedger l,
  FinanceView v,
) {
  final t = l.totals;
  return switch (d.id) {
    'income' => ReportFigure('Начислено', t.accrued),
    // Подпись цифры не повторяет название карточки: цифра теперь стоит
    // отдельной строкой, и «Расходы» над «Расходы» читались бы как дубль.
    'expenses' => ReportFigure('Сумма расходов', t.expensesTotal),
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
    'refunds' => ReportFigure('Возвращено', t.refundsTotal),
    'receivables' =>
      v.load.input.receivables == null
          ? null
          : ReportFigure('Задолженность', t.receivablesTotal),
    'performers' || 'services' => ReportFigure('Начислено', t.accrued),
    // Вклад на карточке не печатается: для него нужны нормы, цены и ставки,
    // а они читаются, только когда отчёт открыт. Цифра карточки — то, что
    // уже загружено: начислено, из которого вклад и считается.
    'service_kpi' => ReportFigure('Начислено', t.accrued),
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

/// Цвет значка отчёта: по СМЫСЛУ, если отчёт о величине с закреплённым
/// цветом, иначе — цвет его группы ([reportGroupColor]).
///
/// ЗАЧЕМ. Раньше цвет давала группа по порядку категориальных слотов, и
/// «Касса» получала терракоту — цвет, закреплённый в графиках за
/// «Расходами», — а сама карточка «Расходы» стояла бирюзовой (слот группы
/// «Деньги»). Человек, привыкший к терракоте расходов на графиках, искал бы
/// расходы в кассе. Теперь закреплённый цвет стоит только там, где он и
/// значит то же самое, что на графиках этого отчёта:
/// * «Доходы» — синий «Начислено» (цифра карточки — начислено);
/// * «Расходы» — терракота;
/// * «Движение денежных средств», «По способам оплаты» — бирюза
///   «Поступило»;
/// * «Возвраты» — серо-зелёный возвратов;
/// * «Кассовый отчёт», «По каждой смене» — бирюза наличных (касса — это
///   ящик наличных).
Color reportAccent(ReportDefinition d, ChartPalette p) => switch (d.id) {
  'income' => p.accrued,
  'expenses' => p.expense,
  'cashflow' || 'methods' => p.income,
  'refunds' => p.refunds,
  'cashbook' || 'shifts' => p.cash,
  _ => reportGroupColor(d.group, p),
};

/// Цвет группы для отчётов без закреплённого смысла — только из слотов
/// категориальной палитры, за которыми смысла нет: малиновый, зелёный,
/// голубой (бирюза, терракота, синий, фиолетовый и коричневый — это
/// «Поступило», «Расходы», «Начислено», «Результат/карта» и «Перевод»).
/// «Деньги» и «Касса» целиком раскрашены по смыслу ([reportAccent]); новый
/// отчёт в них без смысла получит нейтральный цвет, а не чужой. Цвет здесь
/// только узнаётся (значок карточки), «хорошо/плохо» в нём нет.
Color reportGroupColor(String group, ChartPalette p) => switch (group) {
  kReportGroupDebts => p.tone(ChartTone.cat4),
  kReportGroupSlices => p.tone(ChartTone.cat5),
  kReportGroupJournals => p.tone(ChartTone.cat8),
  _ => p.sub,
};

/// Значок отчёта — по тому, о чём он.
IconData reportIcon(String id) => switch (id) {
  'income' => Icons.trending_up,
  'expenses' => Icons.shopping_cart_outlined,
  'cashflow' => Icons.swap_vert,
  'cashbook' => Icons.account_balance_wallet_outlined,
  'shifts' => Icons.schedule,
  'methods' => Icons.credit_card,
  'refunds' => Icons.undo,
  'receivables' => Icons.request_quote_outlined,
  'performers' => Icons.medical_services_outlined,
  'services' => Icons.list_alt,
  'clinics' => Icons.apartment,
  'cashiers' => Icons.badge_outlined,
  'registry' => Icons.receipt_long_outlined,
  'audit' => Icons.history,
  'service_kpi' => Icons.savings_outlined,
  'price_deviation' => Icons.price_check,
  _ => Icons.insert_chart_outlined,
};

/// Карточка отчёта в списке: значок цвета группы, название, номер,
/// описание и ключевая цифра крупно.
///
/// Раньше цифра стояла мелкой строкой «Начислено: …» под описанием, и
/// четырнадцать карточек (теперь пятнадцать) читались как оглавление. Цифра — та же
/// (`_figureOf`, из итогов того же расчёта); не посчитана — «не посчитано»
/// словами, а не ноль.
class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.def, required this.onTap, this.figure});

  final ReportDefinition def;
  final ReportFigure? figure;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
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
    final accent = reportAccent(def, p);
    // Тень — на внешней рамке под непрозрачной поверхностью: тень на самой
    // карточке без заливки просвечивала сквозь неё серым пятном.
    return Semantics(
      button: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: p.shadow,
        ),
        child: Material(
          color: context.fc.surface,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            hoverColor: context.fc.accentBg,
            child: Container(
              constraints: const BoxConstraints(minHeight: 150),
              padding: const EdgeInsets.fromLTRB(16, 16, 12, 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: context.fc.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: p.dark ? 0.22 : 0.12),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          reportIcon(def.id),
                          size: 20,
                          color: accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Text(
                            def.title,
                            style: ChartText.title(15.5, color: context.fc.ink),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '№ ${def.number}',
                          style: ChartText.body(
                            11.5,
                            color: context.fc.muted,
                            weight: FontWeight.w600,
                            tabular: true,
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
                    style: ChartText.body(
                      12.5,
                      color: context.fc.sub,
                      height: 1.35,
                    ),
                  ),
                  if (f != null && value != null) ...[
                    const SizedBox(height: 12),
                    Container(height: 1, color: p.grid),
                    const SizedBox(height: 10),
                    Text(
                      f.label,
                      style: ChartText.body(
                        12,
                        color: context.fc.sub,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: f.value == null
                            ? ChartText.body(
                                15,
                                color: context.fc.muted,
                                weight: FontWeight.w700,
                              )
                            : ChartText.number(20, color: context.fc.ink),
                      ),
                    ),
                    if (f.value != null && f.hint != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1, right: 4),
                              child: Icon(
                                Icons.error_outline,
                                size: 14,
                                color: p.warn,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                f.hint!,
                                style: ChartText.body(
                                  12,
                                  color: context.fc.ink,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
