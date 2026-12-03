import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/charts/chart_palette.dart';
import '../../../../core/utils/period_presets.dart';
import '../../application/finance_providers.dart';
import '../../data/finance_load.dart';
import '../../domain/finance_ledger.dart';
import '../finance_states.dart';
import 'breakdown_charts.dart';
import 'comparison_card.dart';
import 'kpi_cards.dart';
import 'overview_sheets.dart';
import 'time_charts.dart';

/// Ширина содержимого, с которой графики идут парами.
const double kOverviewTwoColumns = 900;

/// Подпись «в кассе …» клиники [clinicId] в карточке «По клиникам»
/// (владелец, «все клиники»); `null` — не показывать.
///
/// Остаток и состояние кассы — величины «на сейчас»: за период, не
/// доходящий до сегодня, кассу не читают, и состояние «закрыта» у такой
/// клиники — умолчание, а не прочитанный факт. Раньше за «Прошлый месяц» у
/// КАЖДОЙ клиники стояло «в кассе смена не открыта», хотя у одной смена была
/// открыта в ту минуту. Теперь за прошлое о кассе не говорится ничего (под
/// карточкой — «остаток в кассе — только для периода по сегодня»), а за
/// период по сегодня — словами: не посчитано, неизвестно или не открыта.
String? clinicCashDetail(FinanceLoad load, String clinicId) {
  if (!load.cashOnHandApplies) return null;
  final byClinic = load.cashOnHandByClinic;
  if (!byClinic.containsKey(clinicId)) return null;
  ClinicLoad? clinic;
  for (final c in load.clinics) {
    if (c.clinicId == clinicId) clinic = c;
  }
  if (clinic == null) return null;
  final empty = switch (clinic.input.cashState) {
    CashState.open => 'не посчитано',
    CashState.unknown => 'состояние кассы неизвестно',
    CashState.closed => 'смена не открыта',
  };
  return 'в кассе ${financeMoney(byClinic[clinicId], empty: empty)}';
}

/// Вкладка «Обзор» — показатели периода (PLAN.md §3) и графики (§4).
///
/// Все числа — из одного расчёта `FinanceLedger` выбранного периода
/// ([currentLedgerProvider]) и прошлого ([previousLedgerProvider]); своих
/// формул денег на вкладке нет. Каждая карточка и каждый столбец, точка,
/// сектор, строка рейтинга открывают расшифровку до операций, и сумма
/// расшифровки равна тому, по чему нажали.
///
/// Раскладка: телефон — одна колонка (карточки показателей — по две),
/// широкий экран — графики парами, карточки по три-четыре в ряд.
class FinanceOverviewTab extends ConsumerWidget {
  const FinanceOverviewTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FinanceLedgerScope(
      errorTitle: 'Обзор',
      skeleton: const FinanceSkeleton(tiles: 8, rows: 2),
      builder: (context, v) => _OverviewBody(view: v),
    );
  }
}

class _OverviewBody extends ConsumerWidget {
  const _OverviewBody({required this.view});

  final FinanceView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = view;
    final p = ChartPalette.of(context);
    final compare = ref.watch(financeCompareProvider);
    final current = v.current;
    final period = v.period;

    // Прошлый период берём, только если это ДЕЙСТВИТЕЛЬНО прошлый для
    // выбранного: при смене периода провайдер какое-то время держит расчёт
    // старого прошлого, и дельта считалась бы не к тому месяцу.
    final raw = v.previousLedger;
    final previous = raw != null && raw.range == period.previous.normalized()
        ? raw
        : null;
    String? deltaState;
    if (previous == null) {
      if (v.previousFailed) {
        deltaState = 'прошлый период не загрузился';
      } else if (v.previous.isLoading || raw != null) {
        deltaState = 'сравнение загружается…';
      }
    }
    final periodText = period.label;
    final previousText = periodLabel(period.previous, bare: true);
    final sheetData = OverviewSheetData(
      ledger: current,
      load: v.load,
      periodLabel: periodText,
    );
    final inputs = KpiInputs(
      range: current.range,
      today: v.load.today,
      cashOnHandApplies: v.load.cashOnHandApplies,
      multiClinic: v.load.isMultiClinic,
      hasOpenShift: v.load.input.openShift != null,
      cashState: v.load.isMultiClinic ? null : v.load.input.cashState,
      closedCash: v.load.isMultiClinic ? null : v.load.input.closedCash,
      fullyRefundedPaymentIds: <String>{
        for (final pay in v.load.input.payments)
          if (pay.isFullyRefunded) pay.id,
      },
      openSheetCash: () => showCashOnHandSheet(context, sheetData),
      openSheetReceivables: () => showReceivablesSheet(context, sheetData),
    );
    void retry() => refreshFinance(read: ref.read, invalidate: ref.invalidate);

    String? compareState;
    if (previous == null) {
      if (!compare) {
        compareState =
            'Сравнение выключено. Включите его, чтобы видеть, как изменились '
            'показатели к прошлому периоду.';
      } else if (v.previousFailed) {
        compareState =
            'Прошлый период не загрузился — сравнение не показано. Это не '
            'значит, что показатели не изменились.';
      } else if (deltaState != null) {
        compareState = 'Загружаю прошлый период…';
      } else {
        compareState = 'Прошлый период не загружен.';
      }
    }

    return LayoutBuilder(
      builder: (context, c) {
        final width = math.min(c.maxWidth, 1440.0) - 32;
        final two = width >= kOverviewTwoColumns;

        Widget pair(Widget a, Widget? b, {int fa = 1, int fb = 1}) {
          if (!two) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                a,
                if (b != null) ...[const SizedBox(height: 16), b],
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: fa, child: a),
              const SizedBox(width: 16),
              Expanded(flex: fb, child: b ?? const SizedBox()),
            ],
          );
        }

        final multi = v.load.isMultiClinic;

        final sections = <Widget>[
          FinanceIncompleteBanner(
            ledger: current,
            notes: v.load.allNotes,
            info: v.load.info,
          ),
          buildKpiView(
            context,
            current: current,
            inputs: inputs,
            previous: previous,
            deltaState: deltaState,
            periodLabel: periodText,
            deltaVersus: period.versusLabel,
          ),
          if (current.operations.isEmpty)
            FinanceEmpty(completeness: current.completeness),
          pair(
            RevenueTimeCard(
              current: current,
              previous: previous,
              periodLabel: periodText,
              previousLabel: previousText,
              today: v.load.today,
            ),
            MethodsCard(current: current, periodLabel: periodText),
            fa: 2,
          ),
          pair(
            FlowTimeCard(
              current: current,
              periodLabel: periodText,
              today: v.load.today,
            ),
            ComparisonCard(
              current: current,
              previous: previous,
              periodLabel: periodText,
              previousLabel: period.previousLabel,
              running: period.endsAfter(v.load.today),
              sameDays: period.sameDays,
              today: v.load.today,
              state: compareState,
              onEnable: compare
                  ? null
                  : () =>
                        ref.read(financeCompareProvider.notifier).state = true,
              onRetry: v.previousFailed ? retry : null,
            ),
          ),
          pair(
            PatientsTimeCard(
              current: current,
              previous: previous,
              periodLabel: periodText,
              previousLabel: previousText,
            ),
            RankedCard(
              key: const ValueKey<String>('chart-expenses'),
              title: 'Расходы по статьям',
              subtitle: 'сом · погашенные (сторно) не входят',
              ledger: current,
              group: LedgerGroup.expenseCategory,
              value: (b) => b.expenses,
              color: p.expense,
              sections: const <String>{kSecExpenses},
              periodLabel: periodText,
              emptyText: 'Расходов за период нет',
            ),
          ),
          pair(
            RankedCard(
              key: const ValueKey<String>('chart-services'),
              title: 'Доходность услуг',
              subtitle: 'начислено по услугам, сом · топ и «прочие»',
              ledger: current,
              group: LedgerGroup.service,
              value: (b) => b.accrued,
              color: p.accrued,
              sections: const <String>{kSecPayments, kSecInvoices},
              periodLabel: periodText,
              sortable: true,
              extraKey: kUnallocatedRefundKey,
              extraLabel:
                  'Возвраты без разбивки по услугам (частичные и по долгам)',
              emptyText: 'Оказанных услуг за период нет',
            ),
            RankedCard(
              key: const ValueKey<String>('chart-performers'),
              title: 'По врачам и исполнителям',
              subtitle: 'начислено по исполнителю услуги, сом',
              ledger: current,
              group: LedgerGroup.performer,
              value: (b) => b.accrued,
              color: p.accrued,
              sections: const <String>{kSecPayments, kSecInvoices},
              periodLabel: periodText,
              sortable: true,
              extraKey: kUnallocatedRefundKey,
              extraLabel: 'Возвраты без разбивки по исполнителям',
              emptyText: 'Оказанных услуг за период нет',
            ),
          ),
          pair(
            RankedCard(
              key: const ValueKey<String>('chart-cashiers'),
              title: 'По кассирам',
              subtitle: 'принято денег сотрудником, сом',
              ledger: current,
              group: LedgerGroup.cashier,
              value: (b) => b.received,
              color: p.income,
              sections: const <String>{kSecPayments},
              periodLabel: periodText,
              emptyText: 'Платежей за период нет',
              detail: (b) => <String>[
                'чеков: ${b.payments}',
                if ((b.expenses ?? 0) != 0)
                  'расходы ${financeMoney(b.expenses)}',
              ].join(' · '),
            ),
            multi
                ? RankedCard(
                    key: const ValueKey<String>('chart-clinics'),
                    title: 'По клиникам',
                    subtitle: v.load.cashOnHandApplies
                        ? 'поступило по клиникам, сом'
                        : 'поступило по клиникам, сом · остаток в кассе — '
                              'только для периода по сегодня',
                    ledger: current,
                    group: LedgerGroup.clinic,
                    value: (b) => b.received,
                    color: p.income,
                    sections: const <String>{kSecPayments},
                    periodLabel: periodText,
                    emptyText: 'Платежей за период нет',
                    detail: (b) => <String>[
                      'начислено ${financeMoney(b.accrued)}',
                      'расходы ${financeMoney(b.expenses)}',
                      'результат ${b.result == null ? '—' : financeMoneySigned(b.result!)}',
                      ?clinicCashDetail(v.load, b.key),
                    ].join(' · '),
                  )
                : null,
          ),
        ];

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final s in sections) ...[
                      s,
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
