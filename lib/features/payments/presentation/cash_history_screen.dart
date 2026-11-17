import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/cash_history_repository.dart';
import '../domain/cash_shift.dart';
import '../domain/payment.dart';

/// «История кассы» — операции и смены за произвольный период.
///
/// ЗАЧЕМ ЭКРАН. Касса умела ровно «сегодня», а отчёт за период даёт только
/// агрегаты. Поэтому вопрос «что было во вторник» и «почему в той смене
/// недостача» не имел ответа НИГДЕ: ни операций, ни смен за прошлые дни
/// посмотреть было нельзя. Этот экран — то место, куда идут с таким вопросом.
///
/// Порядок блоков повторяет порядок разбора: сначала сводка за период, потом
/// СМЕНЫ с расхождениями (то, из-за чего обычно и приходят), потом операции по
/// дням.
class CashHistoryScreen extends ConsumerStatefulWidget {
  const CashHistoryScreen({super.key});

  @override
  ConsumerState<CashHistoryScreen> createState() => _CashHistoryScreenState();
}

class _CashHistoryScreenState extends ConsumerState<CashHistoryScreen> {
  late DateRange _range = _lastDays(7);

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
                builder: (h) => Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 900),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                      children: [
                        if (!h.isComplete) _truncatedBanner(h),
                        _summaryCard(h),
                        const SizedBox(height: 16),
                        _shiftsBlock(h),
                        const SizedBox(height: 16),
                        _operationsBlock(h),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _periodBar() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in const <({String label, int days})>[
              (label: 'Сегодня', days: 1),
              (label: '7 дней', days: 7),
              (label: '30 дней', days: 30),
            ])
              ChoiceChip(
                label: Text(p.label),
                selected: _isLastDays(p.days),
                onSelected: (_) => setState(() => _range = _lastDays(p.days)),
              ),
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

  Widget _truncatedBanner(CashHistory h) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Text(
        'Прочитано не всё: ${h.truncated.join(', ')}. Суммы ниже ЗАНИЖЕНЫ — '
        'по этой истории кассу сверять нельзя, сузьте период.',
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: AppColors.red,
        ),
      ),
    ),
  );

  Widget _summaryCard(CashHistory h) {
    final s = h.summary;
    return AppCard(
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
          // Оборот и наличные — ОТДЕЛЬНО, как в печатном отчёте: приход по
          // всем способам и наличный ящик складываются разными формулами, и
          // смешивать их в одном столбике значит получить цифру, которая ни с
          // чем не сходится.
          _row('Приход (все способы)', s.grossIncome),
          _row('Возвраты', -s.refunds),
          _row('Расходы', -s.expenses),
          const Divider(height: 18),
          _row('Оборот за вычетом возвратов и расходов', s.net, strong: true),
          const SizedBox(height: 12),
          const Text(
            'Наличные',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: AppColors.sub,
            ),
          ),
          const SizedBox(height: 6),
          _row('Приход наличными', s.cashIncome),
          _row('Возвраты наличными', -s.cashRefunds),
          _row('Изъятия', -s.withdrawals),
          _row('Расходы наличными', -s.cashExpenses),
          const SizedBox(height: 10),
          Text(
            'Чеков: ${s.paymentsCount} · средний: ${_som(s.averageCheck)}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, num value, {bool strong = false}) => Padding(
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
          _som(value),
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
            color: value < 0 ? AppColors.red : AppColors.ink,
          ),
        ),
      ],
    ),
  );

  Widget _shiftsBlock(CashHistory h) {
    if (h.shifts.isEmpty) {
      return AppCard(
        child: Text(
          'За ${h.range.label} смен не открывали.',
          style: const TextStyle(color: AppColors.sub, fontSize: 13),
        ),
      );
    }
    final problem = h.shiftsWithDifference;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Смены',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (problem.isNotEmpty)
                StatusBadge(
                  'с расхождением: ${problem.length}',
                  kind: BadgeKind.danger,
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (final sh in h.shifts) _shiftRow(sh),
        ],
      ),
    );
  }

  Widget _shiftRow(CashShift sh) {
    final diff = sh.difference ?? 0;
    final closed = !sh.isOpen;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _dmy(sh.day),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  closed
                      ? 'на начало ${_som(sh.openingAmount)} · '
                            'ожидалось ${_som(sh.expectedAmount ?? 0)} · '
                            'пересчитано ${_som(sh.countedAmount ?? 0)}'
                      : 'смена ещё открыта · на начало '
                            '${_som(sh.openingAmount)}',
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
                if (closed && (sh.fiscalGapReason ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'разрыв ККМ: ${sh.fiscalGapReason}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.amber,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (closed)
            StatusBadge(
              diff == 0 ? 'сходится' : '${diff > 0 ? '+' : ''}${_som(diff)}',
              kind: diff == 0 ? BadgeKind.success : BadgeKind.danger,
            )
          else
            const StatusBadge('открыта', kind: BadgeKind.info),
        ],
      ),
    );
  }

  Widget _operationsBlock(CashHistory h) {
    // Платежи по дням: разбор идёт «что было в этот день», и плоская лента на
    // несколько сотен строк этому мешает.
    final byDay = <String, List<Payment>>{};
    for (final p in h.payments) {
      (byDay[p.day] ??= <Payment>[]).add(p);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));

    if (days.isEmpty) {
      return AppCard(
        child: Text(
          'За ${h.range.label} платежей не проводили.',
          style: const TextStyle(color: AppColors.sub, fontSize: 13),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final day in days) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
            child: Text(
              '${_dmy(day)} · ${byDay[day]!.length} чеков · '
              '${_som(byDay[day]!.where((p) => !p.isRefunded).fold<num>(0, (a, p) => a + p.total))}',
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: AppColors.sub,
              ),
            ),
          ),
          for (final p in byDay[day]!) _paymentRow(p),
        ],
      ],
    );
  }

  Widget _paymentRow(Payment p) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: AppCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.patientName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${p.itemsSummary} · '
                  '${kPayMethodLabels[p.method] ?? p.method}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.sub),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _som(p.total),
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                  // Возвращённый чек зачёркнут и красный: он виден в истории,
                  // но деньгами периода не является.
                  color: p.isRefunded ? AppColors.red : AppColors.ink,
                  decoration: p.isRefunded
                      ? TextDecoration.lineThrough
                      : TextDecoration.none,
                ),
              ),
              if (p.isRefunded)
                const Text(
                  'возврат',
                  style: TextStyle(fontSize: 11, color: AppColors.red),
                ),
            ],
          ),
        ],
      ),
    ),
  );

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

  static String _som(num v) => formatMoney(v.toString());

  static String _dmy(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
  }
}
