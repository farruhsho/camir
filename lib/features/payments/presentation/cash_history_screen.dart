import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../finance/domain/finance_ledger.dart';
import '../../finance/domain/ledger_operation.dart';
import '../../finance/presentation/shifts/shifts_tab.dart'
    show attentionCompletenessOf, attentionEmptyText, attentionLabel;
import '../application/cash_providers.dart'
    show CashAvailability, cashAvailabilityProvider;
import '../data/cash_history_repository.dart';
import 'cash_dialogs.dart' show CashNote, CashTone;
import 'cash_operation_tile.dart';
import 'cash_refund_action.dart';
import 'cash_shift_line_card.dart';
import 'cash_shift_screen.dart';
import 'cash_ui_logic.dart';

/// Расчёт истории кассы: тот же `FinanceLedger`, что в «Финансах», над
/// документами периода из `cashHistoryProvider`.
///
/// ЗАЧЕМ ТОТ ЖЕ РАСЧЁТ. Раньше история считала итоги своей формулой, смены
/// показывала тремя числами из документа, а «Финансы» — пересчётом по
/// операциям: одна и та же смена выглядела по-разному в двух местах. Теперь
/// строки смен (снимок, пересчёт, расхождение, поправки после закрытия) и
/// итоги периода — одни.
FinanceLedger cashHistoryLedger(CashHistory h, {DateTime? now}) =>
    FinanceLedger.compute(
      LedgerInput(
        range: h.range,
        payments: h.payments,
        refundedPayments: h.refunds,
        refunds: h.refundDocs,
        invoices: h.invoices,
        expenses: h.expenses,
        withdrawals: h.withdrawals,
        adjustments: h.adjustments,
        shifts: h.shifts,
        // Поправки закрытых смен, внесённые после конца периода (M1): без
        // них у смены прошлой недели пропала бы поправка, сделанная сегодня.
        postCloseAdjustments: h.postCloseAdjustments,
        completeness: historyCompleteness(
          truncated: h.truncated,
          unreadable: h.unreadable,
        ).merge(h.postCloseCompleteness),
        today: now,
      ),
    );

/// «История кассы» — смены и операции за период.
///
/// ЗАЧЕМ ЭКРАН. Вопрос «что было во вторник» и «почему в той смене
/// недостача» задают постоянно. Порядок блоков повторяет порядок разбора:
/// итоги периода, СМЕНЫ (снимок закрытия, расхождение снимка с пересчётом,
/// поправки после закрытия — то, из-за чего обычно и приходят), затем
/// операции по дням. Тап по смене — карточка с полным отчётом, перепечаткой
/// и корректировкой закрытой смены.
class CashHistoryScreen extends ConsumerStatefulWidget {
  const CashHistoryScreen({super.key});

  @override
  ConsumerState<CashHistoryScreen> createState() => _CashHistoryScreenState();
}

class _CashHistoryScreenState extends ConsumerState<CashHistoryScreen> {
  late DateRange _range = _lastDays(7);
  bool _onlyProblems = false;

  /// Право `payments.refund` вошедшего и состояние кассы (обновляются в
  /// `build`): от них зависит кнопка «Возврат» у платежей истории.
  bool _canRefund = false;
  CashAvailability _cash = const CashAvailability.notUsed();

  /// Модуль «ККМ» клиники: без него у смен нет пометок «без чека ККМ».
  bool _kkm = false;

  static DateRange _lastDays(int days) {
    final now = DateTime.now();
    return DateRange(now.subtract(Duration(days: days - 1)), now);
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('payments.read') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text('История кассы')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Раздел доступен сотрудникам с правом на просмотр кассы.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final async = ref.watch(cashHistoryProvider(_range));
    final names = cashStaffNames(ref, user);
    _canRefund = user?.can('payments.refund') ?? false;
    _cash = ref.watch(cashAvailabilityProvider);
    _kkm = ref.watch(kkmEnabledProvider);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('История кассы'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(cashHistoryProvider(_range)),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _periodBar(),
            Expanded(
              child: AsyncValueWidget<CashHistory>(
                value: async,
                onRetry: () => ref.invalidate(cashHistoryProvider(_range)),
                builder: (h) => _body(h, names),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(CashHistory h, Map<String, String> names) {
    final ledger = cashHistoryLedger(h);
    final lines = ledger.shiftLines;
    final problems = <ShiftLine>[
      for (final l in lines)
        if (l.hasDrift ||
            l.postCloseCount > 0 ||
            ((l.shift?.difference ?? 0).abs() >= 0.005) ||
            (l.shift?.isLongOpen(DateTime.now()) ?? false))
          l,
    ];
    final shown = _onlyProblems ? problems : lines;
    final wide = MediaQuery.sizeOf(context).width >= 1100;

    final shiftsBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                cashListTitle(
                  'Смены',
                  lines.where((l) => l.shift != null).length,
                  ledger.completeness,
                  const <String>[kSecShifts],
                ),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  color: AppColors.ink,
                ),
              ),
            ),
            // Число и пустой отбор — те же, что во вкладке «Смены»
            // «Финансов». Раньше здесь стояло точное «Требуют внимания: N»,
            // а пустой отбор утверждал «смен с расхождением… нет» даже
            // тогда, когда пересчёт со снимком не строился (данные периода
            // неполные, hasDrift = false): «ничего не найдено» без поиска.
            FilterChip(
              label: Text(
                attentionLabel(
                  problems.length,
                  attentionCompletenessOf(lines, ledger.completeness),
                ),
              ),
              selected: _onlyProblems,
              onSelected: (v) => setState(() => _onlyProblems = v),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (shown.isEmpty)
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Text(
              _onlyProblems
                  ? attentionEmptyText(lines, ledger.completeness)
                  : ledger.completeness.isPartial(kSecShifts)
                  ? 'Среди прочитанных смен за период нет — но прочитаны не '
                        'все.'
                  : 'За ${h.range.label} смен не открывали.',
              style: const TextStyle(color: AppColors.sub, fontSize: 13),
            ),
          )
        else
          for (final l in shown) ...[
            ShiftLineCard(
              line: l,
              kkm: _kkm,
              onOpen: l.shift == null
                  ? null
                  : () => openShiftCard(context, l.shift!.id),
              onOperations: () => showCashOperationsSheet(
                context,
                title: l.shift == null ? 'Операции вне смен' : l.label,
                operations: ledger.drill(LedgerGroup.shift, l.key).operations,
                names: names,
                actionFor: _refundAction,
                note: _refundBlockedNote(h),
              ),
            ),
            const SizedBox(height: 10),
          ],
        const Text(
          'Смены — по дню открытия в выбранном периоде. Смена, выходящая за '
          'границы периода, сверяется в своей карточке.',
          style: TextStyle(fontSize: 11.5, color: AppColors.muted),
        ),
      ],
    );

    final opsBlock = _operationsBlock(h, ledger, names);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: wide ? 1300 : 900),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            if (!ledger.completeness.isComplete) _incompleteBanner(ledger),
            _summaryCard(h, ledger),
            const SizedBox(height: 16),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: shiftsBlock),
                  const SizedBox(width: 16),
                  Expanded(flex: 6, child: opsBlock),
                ],
              )
            else ...[
              shiftsBlock,
              const SizedBox(height: 16),
              opsBlock,
            ],
          ],
        ),
      ),
    );
  }

  Widget _periodBar() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final p in const <({String label, int days})>[
              (label: 'Сегодня', days: 1),
              (label: '7 дней', days: 7),
              (label: '30 дней', days: 30),
            ]) ...[
              ChoiceChip(
                label: Text(p.label),
                selected: _isLastDays(p.days),
                onSelected: (_) => setState(() => _range = _lastDays(p.days)),
              ),
              const SizedBox(width: 8),
            ],
            ActionChip(
              avatar: const Icon(Icons.date_range, size: 16),
              label: Text(_isCustom() ? _range.label : 'Период…'),
              onPressed: _pickRange,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _incompleteBanner(FinanceLedger ledger) {
    final parts = completenessProblems(ledger.completeness);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.redBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Text(
          'Данные неполные: ${parts.join('; ')}. Суммы ниже — не меньше '
          'показанных; по этой истории кассу сверять нельзя — сузьте период.',
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.red,
          ),
        ),
      ),
    );
  }

  Widget _summaryCard(CashHistory h, FinanceLedger ledger) {
    final t = ledger.totals;
    String m(num? v) => v == null ? '—' : cashMoney(v);
    final rows = <(String, String, bool)>[
      ('Поступило (все способы)', m(t.receivedTotal), false),
      ('Возвраты', m(t.refundsTotal), false),
      ('Чистые поступления', m(t.netReceipts), true),
      ('Расходы', m(t.expensesTotal), false),
      ('Кассовый результат', m(t.result), true),
    ];
    final cash = <(String, String)>[
      ('Изъятия', m(t.withdrawals)),
      ('Внесения', m(t.deposits)),
      if ((t.correctionsIn ?? 0) > 0 || (t.correctionsOut ?? 0) > 0)
        ('Корректировки', '+${m(t.correctionsIn)} / −${m(t.correctionsOut)}'),
    ];
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Итоги за ${h.range.label}',
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 15,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 10),
          for (final (label, value, strong) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        color: strong ? AppColors.ink : AppColors.sub,
                        fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                  ),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final (label, value) in cash) Pill(label: '$label: $value'),
              if (t.received != null)
                for (final e in t.received!.toBreakdown().entries)
                  Pill(
                    label: '${_methodLabel(e.key)}: ${cashMoney(e.value)}',
                    color: AppColors.tealDark,
                    bg: AppColors.tealBg,
                  ),
              Pill(
                label:
                    'Чеков: ${t.paymentsCount ?? '—'} · средний '
                    '${t.averageCheck == null ? '—' : cashMoney(t.averageCheck!)}',
              ),
              if (t.overrideCount > 0)
                Pill(
                  label: 'Без смены (исключения): ${t.overrideCount}',
                  color: AppColors.amber,
                  bg: AppColors.amberBg,
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Выручка, кассовый результат и остаток в ящике — разные числа: '
            'остаток наличных смотрите по сменам.',
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  static String _methodLabel(String key) => switch (key) {
    'cash' => 'Наличные',
    'card' => 'Карта',
    'transfer' => 'Перевод',
    _ => 'Способ не распознан',
  };

  Widget _operationsBlock(
    CashHistory h,
    FinanceLedger ledger,
    Map<String, String> names,
  ) {
    // Операции по дням: разбор идёт «что было в этот день».
    final byDay = <String, List<LedgerOperation>>{};
    for (final op in ledger.operations) {
      (byDay[op.day] ??= <LedgerOperation>[]).add(op);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    final refundNote = _refundBlockedNote(h);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          cashListTitle(
            'Операции',
            ledger.operations.length,
            ledger.completeness,
            <String>[kSecPayments, ...kCashOpsSections],
          ),
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 15,
            color: AppColors.ink,
          ),
        ),
        if (refundNote != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: CashNote(text: refundNote, tone: CashTone.warning),
          ),
        if (days.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AppCard(
              padding: const EdgeInsets.all(16),
              child: Text(
                ledger.completeness.isComplete
                    ? 'За ${h.range.label} операций не было.'
                    : 'Среди прочитанных операций за период нет — но '
                          'прочитаны не все.',
                style: const TextStyle(color: AppColors.sub, fontSize: 13),
              ),
            ),
          ),
        for (final day in days) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
            child: Text(
              '${_dmy(day)} · ${byDay[day]!.length} '
              '${ruPlural(byDay[day]!.length, 'операция', 'операции', 'операций')}',
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: AppColors.sub,
              ),
            ),
          ),
          for (final op in byDay[day]!)
            CashOperationTile(op: op, names: names, action: _refundAction(op)),
        ],
      ],
    );
  }

  /// Кнопка «Возврат» у платежа из истории — прошлой смены или прошлого дня.
  ///
  /// ЗАЧЕМ. Раньше вернуть деньги можно было только у платежа ТЕКУЩЕЙ смены
  /// на экране кассы: пациент, пришедший за возвратом на следующий день,
  /// оставался без денег. Деньги выдаются из текущей открытой смены (или
  /// исключением), решает `refundAccess`.
  ///
  /// Платёж берётся из СВЕЖЕЙ истории (подписка на тот же провайдер), а не
  /// из снимка в момент открытия листа: после возврата история
  /// перечитывается, и полностью возвращённый платёж теряет кнопку прямо в
  /// открытом листе.
  Widget? _refundAction(LedgerOperation op) {
    if (!_canRefund || !isPaymentOperation(op)) return null;
    final range = _range;
    return Consumer(
      builder: (context, ref, _) {
        final p = ref
            .watch(cashHistoryProvider(range))
            .valueOrNull
            ?.payments
            .where((x) => x.id == op.docId)
            .firstOrNull;
        if (p == null) return const SizedBox.shrink();
        final access = refundAccess(
          payment: p,
          canRefund: true,
          cash: ref.watch(cashAvailabilityProvider),
        );
        return CashRefundButton(
          payment: p,
          access: access,
          onPressed: () async {
            final done = await startCashRefund(context, ref, p, access);
            if (done != null && context.mounted) {
              ref.invalidate(cashHistoryProvider(range));
            }
          },
        );
      },
    );
  }

  /// Пояснение, почему «Возврат» неактивен: касса закрыта, а исключения нет.
  /// `null` — объяснять нечего.
  String? _refundBlockedNote(CashHistory h) {
    if (!_canRefund) return null;
    final cash = _cash;
    if (!cash.blocksMoney) return null;
    final any = h.payments.any(
      (p) => refundAccess(payment: p, canRefund: true, cash: cash).visible,
    );
    return any ? kRefundNeedsOpenShift : null;
  }

  bool _isLastDays(int days) {
    final want = _lastDays(days);
    return _range.fromIso == want.fromIso && _range.toIso == want.toIso;
  }

  bool _isCustom() => !_isLastDays(1) && !_isLastDays(7) && !_isLastDays(30);

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _range.from, end: _range.to),
      helpText: 'Период истории кассы',
      saveText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() => _range = DateRange(picked.start, picked.end));
  }

  static String _dmy(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
  }
}
