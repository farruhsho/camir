import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/date_range.dart';
import '../../../auth/application/auth_controller.dart';
import '../../../patients/presentation/open_patient_card.dart';
import '../../../payments/domain/cash_shift.dart';
import '../../../payments/domain/invoice.dart';
import '../../../visits/domain/visit.dart';
import '../../data/finance_load.dart';
import '../../domain/finance_ledger.dart';
import '../../domain/shift_report.dart';
import '../finance_states.dart';
import '../operations_sheet.dart';
import 'kpi_cards.dart' show closedCashNote, receivablesAsOf;
import 'overview_palette.dart';
import 'overview_widgets.dart';

/// Расшифровки показателей, у которых нет «операций периода»: дебиторская
/// задолженность (снимок на дату) и остаток наличных (открытая смена).
///
/// Оба листа строятся из того же расчёта, что и карточка: задолженность — из
/// `ReceivablesSummary` и снимка загрузчика, остаток — из `ShiftReport` той
/// же смены. Своих формул здесь нет.

/// Что нужно листам.
class OverviewSheetData {
  const OverviewSheetData({
    required this.ledger,
    required this.load,
    required this.periodLabel,
  });

  final FinanceLedger ledger;
  final FinanceLoad load;
  final String periodLabel;
}

Future<void> showReceivablesSheet(
  BuildContext context,
  OverviewSheetData data,
) => showOverviewSheet(context, builder: (_) => ReceivablesView(data: data));

Future<void> showCashOnHandSheet(
  BuildContext context,
  OverviewSheetData data,
) => showOverviewSheet(context, builder: (_) => CashOnHandView(data: data));

/// Приёмы «ждёт оплаты», вошедшие в задолженность на конец периода, — тем
/// же отбором, что и `receivablesOf`.
List<Visit> awaitingVisitsOf(FinanceLoad load, DateRange range) {
  final snap = load.input.receivables;
  if (snap == null || !load.input.paymentsModuleOn) return const <Visit>[];
  final asOf = range.normalized().toIso;
  return <Visit>[
    for (final v in snap.awaitingVisits)
      if (v.isAwaitingPayment && v.day.compareTo(asOf) <= 0) v,
  ];
}

/// Приёмы «ждёт оплаты», по которым уже есть проведённый платёж, — на конец
/// периода. В задолженность они НЕ входят (см.
/// `ReceivablesSnapshot.paidAwaitingVisits`), а показываются отдельным
/// списком: приём надо отметить, но долга нет.
List<Visit> paidAwaitingVisitsOf(FinanceLoad load, DateRange range) {
  final snap = load.input.receivables;
  if (snap == null || !load.input.paymentsModuleOn) return const <Visit>[];
  final asOf = range.normalized().toIso;
  return <Visit>[
    for (final v in snap.paidAwaitingVisits)
      if (v.day.compareTo(asOf) <= 0) v,
  ];
}

/// Дебиторская задолженность: счета с остатком и приёмы «ждёт оплаты».
class ReceivablesView extends ConsumerStatefulWidget {
  const ReceivablesView({super.key, required this.data});

  final OverviewSheetData data;

  @override
  ConsumerState<ReceivablesView> createState() => _ReceivablesViewState();
}

class _ReceivablesViewState extends ConsumerState<ReceivablesView> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _match(String name) {
    final q = _query.trim().toLowerCase();
    return q.isEmpty || name.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final d = widget.data;
    final r = d.ledger.totals.receivables;
    final user = ref.watch(authControllerProvider).user;
    final canOpenCard = user?.can('patients.read') ?? false;
    final asOf = receivablesAsOf(d.ledger.range, d.load.today);
    final partial = d.ledger.isPartial(LedgerMetric.receivables);
    final visits = awaitingVisitsOf(d.load, d.ledger.range);
    final paidWaiting = paidAwaitingVisitsOf(d.load, d.ledger.range);
    final debts = <InvoiceBalance>[
      for (final b in r?.debts ?? const <InvoiceBalance>[])
        if (_match(b.invoice.patientName)) b,
    ];
    final shownVisits = <Visit>[
      for (final v in visits)
        if (_match(v.patientName)) v,
    ];

    VoidCallback? open(String? patientId) =>
        canOpenCard && patientId != null && patientId.isNotEmpty
        ? () => openPatientCard(context, ref, patientId)
        : null;

    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            title: 'Дебиторская задолженность',
            subtitle: 'на $asOf · ${d.periodLabel}',
          ),
          if (r == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: ChartMessage(
                'Задолженность не посчитана: её данные не загрузились. Это '
                'не ноль.',
                problem: true,
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _Chip(
                    label: r.isExact && !partial ? 'Всего' : 'Всего, не меньше',
                    value: financeMoney(r.total),
                  ),
                  _Chip(
                    label: 'По счетам · ${r.invoicesCount}',
                    value: financeMoney(r.invoicesDue),
                  ),
                  _Chip(
                    label: 'Ждут оплаты · ${r.visitsCount}',
                    value: financeMoney(r.visitsDue),
                  ),
                  if (r.unpricedVisits > 0)
                    _Chip(
                      label: 'Без цены',
                      value: 'приёмов: ${r.unpricedVisits}',
                      warn: true,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              child: Text(
                'Это не выручка: денег ещё нет. Оплата долга попадёт в '
                '«Поступило» в день оплаты.',
                style: TextStyle(fontSize: 12, color: p.sub),
              ),
            ),
            if (partial)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: PartialNote(
                  'Задолженность прочитана не полностью — суммы не меньше '
                  'показанных.',
                ),
              ),
            if (r.visitsUnchecked)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: PartialNote(
                  'Не удалось проверить, оплачены ли приёмы «ждёт оплаты»: '
                  'среди них могут быть уже оплаченные — долг по приёмам '
                  'может оказаться меньше показанного.',
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: TextField(
                controller: _search,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 20),
                  hintText: 'Пациент',
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Очистить',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() {
                            _search.clear();
                            _query = '';
                          }),
                        ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                children: [
                  _SectionTitle('Счета с остатком: ${r.invoicesCount}'),
                  if (r.debts.isEmpty)
                    _Empty(
                      partial
                          ? 'Среди прочитанных счетов долгов нет — но '
                                'прочитаны не все.'
                          : 'Открытых долгов по счетам нет.',
                    )
                  else if (debts.isEmpty)
                    const _Empty('По запросу среди счетов никого нет.')
                  else
                    for (final b in debts)
                      _Row(
                        title: b.invoice.patientName.trim().isEmpty
                            ? 'Без карты пациента'
                            : b.invoice.patientName.trim(),
                        details:
                            'счёт от ${_dmy(b.invoice.day)} · '
                            '${b.invoice.itemsSummary}',
                        amount: financeMoney(b.due),
                        under: b.paid > 0
                            ? 'из ${financeMoney(b.invoice.total)}'
                            : null,
                        onTap: open(b.invoice.patientId),
                      ),
                  const SizedBox(height: 12),
                  _SectionTitle('Приёмы «ждёт оплаты»: ${r.visitsCount}'),
                  if (visits.isEmpty)
                    _Empty(
                      partial
                          ? 'Среди прочитанных приёмов неоплаченных нет — но '
                                'прочитаны не все.'
                          : 'Неоплаченных приёмов нет.',
                    )
                  else if (shownVisits.isEmpty)
                    const _Empty('По запросу среди приёмов никого нет.')
                  else
                    for (final v in shownVisits)
                      _Row(
                        title: v.patientName.trim().isEmpty
                            ? 'Без имени'
                            : v.patientName.trim(),
                        details:
                            '${_dmy(v.day)} · '
                            '${_visitService(v)}',
                        amount: financeMoney(
                          v.servicePrice,
                          empty: 'цена не указана',
                        ),
                        onTap: open(v.patientId),
                      ),
                  if (paidWaiting.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _SectionTitle(
                      'Оплачено, но приём не отмечен: ${paidWaiting.length}',
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                      child: Text(
                        'По этим приёмам «ждёт оплаты» уже есть проведённый '
                        'платёж — деньги в кассе, а приём так и не отмечен '
                        'оплаченным. Это не долг: в задолженность и «Не '
                        'оплачено услуг» они не входят. Повторно не '
                        'принимайте оплату.',
                        style: TextStyle(fontSize: 12, color: p.sub),
                      ),
                    ),
                    for (final v in paidWaiting)
                      if (_match(v.patientName))
                        _Row(
                          title: v.patientName.trim().isEmpty
                              ? 'Без имени'
                              : v.patientName.trim(),
                          details:
                              '${_dmy(v.day)} · '
                              '${_visitService(v)}',
                          amount: 'оплачено',
                          onTap: open(v.patientId),
                        ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _dmy(String iso) {
  final d = DateTime.tryParse(iso);
  return d == null ? iso : DateRange.dmy(d);
}

/// Закрытая касса — словами: пересчёт при закрытии или «неизвестен».
String _closedDetails(ClosedCash? cc) {
  if (cc == null) return 'смена кассы не открыта';
  if (cc.lastCounted == null) {
    return 'смена не открыта · пересчёт при закрытии неизвестен';
  }
  return '${closedCashNote(cc)}: ${financeMoney(cc.lastCounted)}';
}

String _hm(DateTime d) =>
    '${DateRange.dmy(d)} ${d.hour.toString().padLeft(2, '0')}:'
    '${d.minute.toString().padLeft(2, '0')}';

/// Почему в листе «Остаток наличных» нет разбивки, хотя сумма есть, — или
/// `null`, если объяснять нечего (разбивка показана, суммы нет, смены нет).
///
/// ЗАЧЕМ. Открытая смена внутри периода, разделы периода усечены: остаток
/// считается по прочитанной части, и карточка «Финансов» пишет «по
/// неполным данным», а лист разбивку молча прятал — человек видел одну
/// сумму без слагаемых и без причины.
String? cashOnHandBreakdownNote({
  required CashShift? shift,
  required ShiftReport? breakdown,
  required num? value,
  required bool partial,
}) {
  if (shift == null || breakdown != null || value == null) return null;
  if (partial) {
    return 'Остаток посчитан по неполным данным: документы периода '
        'прочитаны не все (потолок выборки или нечитаемые записи), сумма '
        'может измениться. Разбивку не показываем — по прочитанной части '
        'она была бы неверной. Чтобы увидеть её, выберите период «Сегодня»: '
        'за один день документы обычно прочитываются полностью.';
  }
  return 'Разбивку не показываем: по документам периода слагаемые этой '
      'смены были бы неполными.';
}

/// Остаток наличных открытой смены — из чего он сложился. У нескольких
/// клиник — по каждой: остатки разных касс в одно число не складываются.
class CashOnHandView extends StatelessWidget {
  const CashOnHandView({super.key, required this.data});

  final OverviewSheetData data;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final d = data;
    final load = d.load;
    if (load.isMultiClinic) {
      final byClinic = load.cashOnHandByClinic;
      return Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHeader(
              title: 'Остаток наличных по клиникам',
              subtitle: 'ожидается в ящиках открытых смен сейчас',
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                children: [
                  for (final c in load.clinics)
                    _Row(
                      title: c.clinicName,
                      details: switch (c.input.cashState) {
                        CashState.unknown => 'состояние кассы неизвестно',
                        CashState.closed => _closedDetails(c.input.closedCash),
                        CashState.open =>
                          'открыта '
                              '${c.input.openShift!.openedAt == null ? 'время не подтверждено' : _hm(c.input.openShift!.openedAt!)}',
                      },
                      amount: financeMoney(
                        byClinic[c.clinicId],
                        empty: c.input.openShift == null ? '—' : 'не посчитан',
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                    child: Text(
                      'Безналичный остаток (карта, перевод) система не ведёт.',
                      style: TextStyle(fontSize: 12, color: p.sub),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final shift = load.input.openShift;
    final value = d.ledger.totals.cashOnHand;
    ShiftReport? report;
    if (shift != null) {
      report = load.input.openShiftDocs?.reportFor(shift);
      // Пересчёт по документам периода годится, только если смена целиком в
      // периоде и данные полные: иначе разбивка была бы неполной, а остаток
      // — «не посчитан».
      if (report == null && !load.input.openShiftDocsMissing) {
        for (final l in d.ledger.shiftLines) {
          if (l.key == shift.id) report = l.fullRecomputed;
        }
      }
    }
    final note = cashOnHandBreakdownNote(
      shift: shift,
      breakdown: report,
      value: value,
      partial: d.ledger.isPartial(LedgerMetric.cashOnHand),
    );
    final startedBefore =
        shift != null &&
        (shift.openedAt != null ? DateRange.iso(shift.openedAt!) : shift.day)
                .compareTo(d.ledger.range.fromIso) <
            0;
    final lines = <(String, num, int)>[
      if (report != null) ...[
        ('Остаток на начало смены', report.opening, 0),
        ('Приход наличными', report.income.cash, 1),
        ('Возвраты наличными', report.refunds.cash, -1),
        ('Расходы наличными', report.expenses.cash, -1),
        ('Изъятия', report.withdrawals.total, -1),
        ('Внесения', report.deposits.total, 1),
        ('Корректировки в плюс', report.adjustmentsIn, 1),
        ('Корректировки в минус', report.adjustmentsOut, -1),
      ],
    ];
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            title: 'Остаток наличных',
            subtitle: switch (load.input.cashState) {
              CashState.unknown => 'состояние кассы неизвестно',
              CashState.closed => _closedDetails(load.input.closedCash),
              CashState.open =>
                'смена открыта '
                    '${shift!.openedAt == null ? 'время не подтверждено' : _hm(shift.openedAt!)}',
            },
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                for (final (label, amount, sign) in lines)
                  if (sign == 0 || amount != 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(label, style: TextStyle(color: p.ink)),
                          ),
                          Text(
                            sign == 0
                                ? financeMoney(amount)
                                : financeMoneySigned(sign * amount),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: p.ink,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                if (note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                    child: Text(
                      note,
                      style: TextStyle(fontSize: 12.5, color: p.ink),
                    ),
                  ),
                Divider(color: p.line, height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Ожидается в ящике',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: p.ink,
                        ),
                      ),
                    ),
                    Text(
                      financeMoney(value, empty: 'не посчитан'),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: p.ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                if (report != null &&
                    (report.income.card + report.income.transfer) != 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Картой и переводом за смену: '
                      '${financeMoney(report.income.card + report.income.transfer)} '
                      '— эти деньги на счёте, в ящик не входят.',
                      style: TextStyle(fontSize: 12, color: p.sub),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Безналичный остаток (карта, перевод) система не ведёт. '
                    'Пересчёт денег в ящике и закрытие смены — в «Кассе».',
                    style: TextStyle(fontSize: 12, color: p.sub),
                  ),
                ),
                if (shift != null) ...[
                  const SizedBox(height: 14),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.list_alt, size: 18),
                      label: const Text('Операции смены'),
                      onPressed: () => showOperations(
                        context,
                        d.ledger.drill(LedgerGroup.shift, shift.id),
                        subtitle: startedBefore
                            ? 'смена открыта до начала периода — показаны '
                                  'операции периода'
                            : d.periodLabel,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.value, this.warn = false});

  final String label;
  final String value;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: warn ? p.warnBg : p.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: warn ? p.warn : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: p.sub)),
          Text(
            value,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: p.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
    child: Text(
      text,
      style: TextStyle(
        fontWeight: FontWeight.w800,
        color: FinancePalette.of(context).ink,
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
    child: Text(text, style: TextStyle(color: FinancePalette.of(context).sub)),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    required this.details,
    required this.amount,
    this.under,
    this.onTap,
  });

  final String title;
  final String details;
  final String amount;
  final String? under;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = FinancePalette.of(context);
    final tile = Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: p.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: FontWeight.w700, color: p.ink),
                ),
                Text(
                  details,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.sub),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                amount,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (under != null)
                Text(under!, style: TextStyle(fontSize: 11, color: p.muted)),
              if (onTap != null)
                Icon(Icons.chevron_right, size: 18, color: p.muted),
            ],
          ),
        ],
      ),
    );
    if (onTap == null) return tile;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppColors.rField),
        onTap: onTap,
        child: tile,
      ),
    );
  }
}

/// Что показать в строке приёма вместо услуги: название услуги, а у
/// посещения из нескольких услуг — сводка «ОАК, Глюкоза крови +3»
/// (`Visit.serviceLabel`). Нет ни того ни другого — словами, а не пусто.
String _visitService(Visit v) =>
    v.serviceLabel ?? (v.hasItems ? 'услуги не указаны' : 'услуга не указана');
